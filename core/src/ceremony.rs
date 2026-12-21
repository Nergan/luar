//! The in-person transfer.
//!
//! One phone shows the fountain. The other reads it. There is no still code
//! at the start: every symbol carries the pad size, and the first one that
//! does not match the reader's slider is refused. The shower keeps one 64 KiB
//! segment encoded at a time and emits one symbol per hold. A lost frame adds
//! nothing; the fountain loops. Neither phone writes a chat until the reader
//! has every segment, shows a check, and then reads the shower's saved mark.

use crate::chat::Pair;
use crate::proto::*;
use crate::qr;
use raptorq::{Decoder, Encoder, EncodingPacket, ObjectTransmissionInformation};
use std::collections::HashSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::time::{Duration, Instant};

#[derive(Clone, Debug)]
pub enum Frame {
    #[allow(dead_code)]
    Request { session: [u8; 16], size: u32, conv: [u8; 16] },
    Symbol { session: [u8; 16], segment: u16, transfer_len: u32, total: u32, mtu: u16, packet: Vec<u8> },
    Check { session: [u8; 16], hash: [u8; 32], nick: String },
    Kept { session: [u8; 16] },
}

pub fn normalize_size(size: u32) -> Result<u32, String> {
    let pair = BLOCK * 2;
    if size < pair || size > 25 * 1024 * 1024 || size % pair != 0 {
        return Err("Choose a size in whole pairs of 256 KB, from 256 KB up to 25 MB.".into());
    }
    Ok(size)
}

/// `free == 0` means the phone could not measure its disk. The slider already
/// stops at 25 MB in that case. A measured disk keeps a fifth aside, and at
/// most 256 MB, so the pad cannot fill the phone.
pub fn room_for(size: u32, free: u64) -> Result<u32, String> {
    let size = normalize_size(size)?;
    if free == 0 {
        return Ok(size);
    }
    let reserve = (free / 5).min(256 * 1024 * 1024);
    if free.saturating_sub(reserve) < u64::from(size) {
        return Err("This phone does not have room for that much Luarzinho. Choose less and leave some free space.".into());
    }
    Ok(size)
}

pub fn parse_frame(bytes: &[u8]) -> Result<Frame, String> {
    if bytes.len() < 6 || &bytes[..4] != b"LUAR" || bytes[4] != VERSION {
        return Err("This is not a Luar code.".into());
    }
    match bytes[5] {
        0 => {
            if bytes.len() != 42 {
                return Err("The request code is the wrong length.".into());
            }
            let mut session = [0u8; 16];
            session.copy_from_slice(&bytes[6..22]);
            let size = u32::from_le_bytes(bytes[22..26].try_into().unwrap());
            let mut conv = [0u8; 16];
            conv.copy_from_slice(&bytes[26..42]);
            Ok(Frame::Request { session, size, conv })
        }
        1 => {
            if bytes.len() < 34 {
                return Err("A Luarzinho frame is too short.".into());
            }
            let mut session = [0u8; 16];
            session.copy_from_slice(&bytes[6..22]);
            let segment = u16::from_le_bytes(bytes[22..24].try_into().unwrap());
            let transfer_len = u32::from_le_bytes(bytes[24..28].try_into().unwrap());
            let mtu = u16::from_le_bytes(bytes[28..30].try_into().unwrap());
            let total = u32::from_le_bytes(bytes[30..34].try_into().unwrap());
            Ok(Frame::Symbol { session, segment, transfer_len, total, mtu, packet: bytes[34..].to_vec() })
        }
        2 => {
            if bytes.len() < 55 {
                return Err("That check is too short.".into());
            }
            let mut session = [0u8; 16];
            session.copy_from_slice(&bytes[6..22]);
            let mut hash = [0u8; 32];
            hash.copy_from_slice(&bytes[22..54]);
            let nick_len = bytes[54] as usize;
            if bytes.len() != 55 + nick_len {
                return Err("That check is the wrong length.".into());
            }
            let nick = if nick_len == 0 {
                String::new()
            } else {
                String::from_utf8_lossy(&bytes[55..55 + nick_len]).into_owned()
            };
            Ok(Frame::Check { session, hash, nick: clean_nick(&nick)? })
        }
        3 => {
            if bytes.len() != 22 {
                return Err("That saved mark is the wrong length.".into());
            }
            let mut session = [0u8; 16];
            session.copy_from_slice(&bytes[6..22]);
            Ok(Frame::Kept { session })
        }
        _ => Err("Unknown Luar code.".into()),
    }
}

fn write_nick(out: &mut [u8], nick: &str) {
    let bytes = nick.as_bytes();
    let n = bytes.len().min(40);
    out[212] = n as u8;
    if n > 0 {
        out[213..213 + n].copy_from_slice(&bytes[..n]);
    }
}

fn read_nick(bytes: &[u8]) -> String {
    if bytes.len() < 213 {
        return String::new();
    }
    let n = bytes[212] as usize;
    if n == 0 || 213 + n > bytes.len() {
        return String::new();
    }
    clean_nick(&String::from_utf8_lossy(&bytes[213..213 + n])).unwrap_or_default()
}

pub(crate) fn pack_secrets(pair: &Pair, nick: &str) -> Vec<u8> {
    let mut out = vec![0u8; SECRETS_LEN];
    out[..16].copy_from_slice(&pair.conv);
    out[16..32].copy_from_slice(&pair.shower_box);
    out[32..64].copy_from_slice(&pair.shower_read);
    out[64..96].copy_from_slice(&pair.shower_write);
    out[96..112].copy_from_slice(&pair.peer_box);
    out[112..144].copy_from_slice(&pair.peer_read);
    out[144..176].copy_from_slice(&pair.peer_write);
    out[176..180].copy_from_slice(&(pair.role_shower_pad.len() as u32).to_le_bytes());
    out[180..212].copy_from_slice(blake3::hash(&pair.role_shower_pad).as_bytes());
    write_nick(&mut out, nick);
    out
}

pub(crate) fn pack_extension(conv: &[u8; 16], pad: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; 64];
    out[..4].copy_from_slice(b"EXT1");
    out[4..8].copy_from_slice(&(pad.len() as u32).to_le_bytes());
    out[8..24].copy_from_slice(conv);
    out[24..56].copy_from_slice(blake3::hash(pad).as_bytes());
    out
}

fn amount(bytes: u32) -> String {
    const KB: u32 = 1024;
    const MB: u32 = 1024 * 1024;
    if bytes >= MB && bytes % MB == 0 {
        format!("{} MB", bytes / MB)
    } else if bytes >= KB && bytes % KB == 0 {
        format!("{} KB", bytes / KB)
    } else {
        format!("{bytes} B")
    }
}

struct LiveSegment {
    encoder: Encoder,
    source: Vec<Vec<u8>>,
    transfer_len: u32,
    pass: u32,
}

pub struct Showing {
    session: [u8; 16],
    total: usize,
    segment: usize,
    packet_i: u32,
    rounds: u32,
    emitted: usize,
    live: Option<LiveSegment>,
    secrets: Vec<u8>,
    pad: Vec<u8>,
    pair: Option<Pair>,
    conv: [u8; 16],
    refill: bool,
    nick: String,
    hold_ms: u64,
    held: Option<(Instant, QrTick)>,
}

#[derive(Clone)]
pub struct QrTick {
    pub width: usize,
    pub modules: Vec<u8>,
    pub segment: usize,
    pub total: usize,
    pub round: u32,
    /// Thousandths of the pad shown on this first lap. 1000 once a lap has finished.
    pub part: u32,
}

impl Showing {
    pub fn start(size: u32, entropy: &[u8], nick: &str, conv: [u8; 16], free: u64) -> Result<Self, String> {
        let size = room_for(size, free)?;
        let nick = clean_nick(nick).unwrap_or_default();
        let session = random_array()?;
        let pad = mix_pad(size as usize, entropy)?;
        let refill = conv != [0u8; 16];
        let (secrets, pair) = if refill {
            (pack_extension(&conv, &pad), None)
        } else {
            let pair = Pair::generate(pad.clone())?;
            (pack_secrets(&pair, &nick), Some(pair))
        };
        let total = 1 + pad.len() / BLOCK as usize;
        Ok(Self {
            session,
            total,
            segment: 0,
            packet_i: 0,
            rounds: 0,
            emitted: 0,
            live: None,
            secrets,
            pad,
            pair,
            conv,
            refill,
            nick,
            hold_ms: SYMBOL_HOLD_MS,
            held: None,
        })
    }

    pub fn set_hold(&mut self, ms: u64) {
        self.hold_ms = ms.clamp(160, 800);
    }

    pub fn our_nick(&self) -> &str {
        &self.nick
    }

    pub fn summary(&self) -> serde_json::Value {
        serde_json::json!({
            "bytes": self.pad.len(),
            "seconds": estimate_secs(self.pad.len() as u64),
            "refill": self.refill,
            "conv": hex::encode(self.conv),
        })
    }

    fn open_segment(&mut self) {
        if self.live.is_some() {
            return;
        }
        let data = if self.segment == 0 {
            self.secrets.clone()
        } else {
            let start = (self.segment - 1) * BLOCK as usize;
            self.pad[start..start + BLOCK as usize].to_vec()
        };
        let encoder = Encoder::with_defaults(&data, MTU);
        let mut source = Vec::new();
        for block in encoder.get_block_encoders() {
            for packet in block.source_packets() {
                source.push(packet.serialize());
            }
        }
        // A one-symbol header would otherwise flash past before the camera starts.
        let pass = (source.len() as u32 + source.len() as u32 / 5 + 2).max(8);
        self.live = Some(LiveSegment { encoder, source, transfer_len: data.len() as u32, pass });
        self.packet_i = 0;
    }

    /// One fountain packet. This is the per-tick bound: one cached symbol, or one repair.
    fn next_packet(&mut self) -> Result<(u16, u32, Vec<u8>), String> {
        self.open_segment();
        let segment = self.segment as u16;
        let packet = {
            let live = self.live.as_ref().ok_or("The animation has no segment loaded.")?;
            if (self.packet_i as usize) < live.source.len() {
                live.source[self.packet_i as usize].clone()
            } else {
                let repair_i = self.packet_i - live.source.len() as u32;
                let blocks = live.encoder.get_block_encoders();
                if blocks.is_empty() {
                    return Err("The fountain encoder has no block.".into());
                }
                let index = (repair_i as usize) % blocks.len();
                let id = repair_i / blocks.len() as u32;
                let made = blocks[index].repair_packets(id, 1);
                let Some(packet) = made.into_iter().next() else {
                    return Err("The fountain encoder did not emit a repair packet.".into());
                };
                packet.serialize()
            }
        };
        let transfer_len = self.live.as_ref().unwrap().transfer_len;
        let pass = self.live.as_ref().unwrap().pass;
        self.emitted = segment as usize;
        self.packet_i += 1;
        if self.packet_i >= pass {
            self.segment += 1;
            if self.segment >= self.total {
                self.segment = 0;
                self.rounds += 1;
            }
            self.live = None;
        }
        Ok((segment, transfer_len, packet))
    }

    pub fn next_frame_bytes(&mut self) -> Result<Vec<u8>, String> {
        let (segment, transfer_len, packet) = self.next_packet()?;
        let mut frame = Vec::with_capacity(34 + packet.len());
        frame.extend_from_slice(b"LUAR");
        frame.push(VERSION);
        frame.push(1);
        frame.extend_from_slice(&self.session);
        frame.extend_from_slice(&segment.to_le_bytes());
        frame.extend_from_slice(&transfer_len.to_le_bytes());
        frame.extend_from_slice(&MTU.to_le_bytes());
        frame.extend_from_slice(&(self.pad.len() as u32).to_le_bytes());
        frame.extend_from_slice(&packet);
        Ok(frame)
    }

    /// One QR matrix. The same matrix is returned until the hold passes, so a
    /// fast timer cannot outrun the camera.
    pub fn next_qr(&mut self) -> Result<QrTick, String> {
        if let Some((at, tick)) = &self.held {
            if at.elapsed() < Duration::from_millis(self.hold_ms) {
                return Ok(tick.clone());
            }
        }
        let frame = self.next_frame_bytes()?;
        let (width, modules) = qr::encode_modules(&frame, QR_VERSION)?;
        let tick = QrTick { width, modules, segment: self.emitted, total: self.total, round: self.rounds, part: self.shown_part() };
        self.held = Some((Instant::now(), tick.clone()));
        Ok(tick)
    }

    fn shown_part(&self) -> u32 {
        if self.rounds > 0 || self.total == 0 {
            return 1000;
        }
        // When a segment just closed, `live` is gone and `segment` already
        // points at the next one. Using the stale packet index would jump
        // the meter forward and then back.
        let Some(live) = self.live.as_ref() else {
            return ((self.segment as u64 * 1000) / self.total as u64).min(1000) as u32;
        };
        let pass = u64::from(live.pass.max(1));
        let into = (u64::from(self.packet_i) * 1000 / pass).min(1000);
        let whole = (self.segment as u64 * 1000 + into) / self.total as u64;
        whole.min(1000) as u32
    }

    pub fn accept_check(&self, bytes: &[u8]) -> Result<String, String> {
        let Frame::Check { session, hash, nick } = parse_frame(bytes)
            .map_err(|_| "That is not their check. Keep the camera on the code they are holding still.".to_string())?
        else {
            return Err("That is not their check. Keep the camera on the code they are holding still.".into());
        };
        if session != self.session {
            return Err("That check belongs to a different meeting.".into());
        }
        if hash != *blake3::hash(&self.pad).as_bytes() {
            return Err("The other phone built a different Luarzinho. Start again.".into());
        }
        Ok(nick)
    }

    pub fn kept_frame(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(22);
        out.extend_from_slice(b"LUAR");
        out.push(VERSION);
        out.push(3);
        out.extend_from_slice(&self.session);
        out
    }

    pub fn finish(self) -> Produced {
        if self.refill {
            Produced::Extension { conv: self.conv, bytes: self.pad }
        } else {
            Produced::New(self.pair.expect("a new meeting has a pair"))
        }
    }
}

pub enum Produced {
    New(Pair),
    Extension { conv: [u8; 16], bytes: Vec<u8> },
}

pub struct Receiving {
    session: Option<[u8; 16]>,
    size: u32,
    conv: [u8; 16],
    nick: String,
    parts: Vec<Option<Vec<u8>>>,
    decoders: Vec<Option<Decoder>>,
    seen: Vec<HashSet<u32>>,
    symbols: u32,
}

#[derive(Clone, Copy, Debug)]
pub struct Progress {
    pub done: usize,
    pub total: usize,
    pub symbols: u32,
    pub complete: bool,
}

impl Receiving {
    pub fn start(size: u32, conv: [u8; 16], free: u64, nick: &str) -> Result<Self, String> {
        let size = room_for(size, free)?;
        let nick = clean_nick(nick).unwrap_or_default();
        let total = 1 + size as usize / BLOCK as usize;
        Ok(Self {
            session: None,
            size,
            conv,
            nick,
            parts: vec![None; total],
            decoders: (0..total).map(|_| None).collect(),
            seen: (0..total).map(|_| HashSet::new()).collect(),
            symbols: 0,
        })
    }

    pub fn our_nick(&self) -> &str {
        &self.nick
    }

    pub fn peer_nick(&self) -> String {
        match self.parts.first() {
            Some(Some(head)) => read_nick(head),
            _ => String::new(),
        }
    }

    pub fn progress(&self) -> Progress {
        Progress {
            done: self.parts.iter().filter(|part| part.is_some()).count(),
            total: self.parts.len(),
            symbols: self.symbols,
            complete: self.parts.iter().all(|part| part.is_some()),
        }
    }

    /// One camera payload. A different meeting adds nothing. A different size
    /// stops the meeting before any block is kept. A repeated symbol does not
    /// touch the decoder again.
    pub fn ingest(&mut self, bytes: &[u8]) -> Result<Progress, String> {
        if bytes.len() >= 5 && bytes.starts_with(b"LUAR") && bytes[4] != VERSION {
            return Err("This code is from a different Luar. Update both phones and start again.".into());
        }
        let frame = match parse_frame(bytes) {
            Ok(frame) => frame,
            Err(_) => return Ok(self.progress()),
        };
        let Frame::Symbol { session, segment, transfer_len, total, mtu, packet } = frame else {
            return Ok(self.progress());
        };
        if total != self.size {
            return Err(format!(
                "These phones picked different amounts. This one set aside {}. The other set aside {}. Set both sliders to the same mark, then start again.",
                amount(self.size),
                amount(total),
            ));
        }
        match self.session {
            None => self.session = Some(session),
            Some(current) if current != session => return Ok(self.progress()),
            Some(_) => {}
        }
        if mtu != MTU {
            return Err("This code is from a different Luar. Update both phones and start again.".into());
        }
        let index = segment as usize;
        if index >= self.parts.len() || self.parts[index].is_some() {
            return Ok(self.progress());
        }
        let config = ObjectTransmissionInformation::with_defaults(transfer_len as u64, mtu);
        let symbol = config.symbol_size() as usize;
        if packet.len() != 4 + symbol || packet[0] >= config.source_blocks() {
            return Ok(self.progress());
        }
        let esi = u32::from_le_bytes(packet[0..4].try_into().unwrap());
        if !self.seen[index].insert(esi) {
            return Ok(self.progress());
        }
        if self.decoders[index].is_none() {
            self.decoders[index] = Some(Decoder::new(config));
        }
        let mut decoder = self.decoders[index].take().unwrap();
        let decoded = catch_unwind(AssertUnwindSafe(|| decoder.decode(EncodingPacket::deserialize(&packet))));
        self.symbols += 1;
        match decoded {
            Ok(Some(data)) if data.len() == transfer_len as usize => {
                self.parts[index] = Some(data);
            }
            Ok(_) => self.decoders[index] = Some(decoder),
            Err(_) => self.decoders[index] = Some(decoder),
        }
        Ok(self.progress())
    }

    pub fn ingest_luma(&mut self, luma: &[u8], width: usize, height: usize, stride: usize) -> Result<Progress, String> {
        let bytes = qr::decode_luma(luma, width, height, stride);
        if bytes.is_empty() {
            return Ok(self.progress());
        }
        self.ingest(&bytes)
    }

    pub fn check_frame(&self) -> Result<Vec<u8>, String> {
        self.verify()?;
        let session = self.session.ok_or("This meeting has no code yet.")?;
        let (_head, pad) = self.assembled()?;
        let mut out = Vec::new();
        out.extend_from_slice(b"LUAR");
        out.push(VERSION);
        out.push(2);
        out.extend_from_slice(&session);
        out.extend_from_slice(blake3::hash(&pad).as_bytes());
        out.push(self.nick.len() as u8);
        out.extend_from_slice(self.nick.as_bytes());
        Ok(out)
    }

    pub fn accept_kept(&self, bytes: &[u8]) -> Result<(), String> {
        let Frame::Kept { session } = parse_frame(bytes).map_err(|_| "That is not their saved mark.".to_string())? else {
            return Err("That is not their saved mark.".into());
        };
        let ours = self.session.ok_or("This meeting has no code yet.")?;
        if session != ours {
            return Err("That saved mark belongs to a different meeting.".into());
        }
        self.verify()
    }

    fn assembled(&self) -> Result<(Vec<u8>, Vec<u8>), String> {
        if self.parts.iter().any(|part| part.is_none()) {
            return Err("The bar is not full yet. Keep the camera on their screen.".into());
        }
        let mut parts = self.parts.iter().map(|part| part.clone().unwrap()).collect::<Vec<_>>();
        let head = parts.remove(0);
        let mut pad = Vec::new();
        for part in parts {
            if part.len() != BLOCK as usize {
                return Err("A Luarzinho block arrived at the wrong size.".into());
            }
            pad.extend_from_slice(&part);
        }
        if pad.len() != self.size as usize {
            return Err("The received Luarzinho is the wrong length.".into());
        }
        Ok((head, pad))
    }

    pub fn verify(&self) -> Result<(), String> {
        let (head, pad) = self.assembled()?;
        if self.conv == [0u8; 16] {
            if head.len() != SECRETS_LEN {
                return Err("The meeting header is the wrong size.".into());
            }
            let declared = u32::from_le_bytes(head[176..180].try_into().unwrap()) as usize;
            if declared != pad.len() || blake3::hash(&pad).as_bytes() != &head[180..212] {
                return Err("The Luarzinho hash does not match. Meet again.".into());
            }
        } else {
            if head.len() < 56 || &head[..4] != b"EXT1" {
                return Err("This animation is not an addition to the current chat.".into());
            }
            let declared = u32::from_le_bytes(head[4..8].try_into().unwrap()) as usize;
            if head[8..24] != self.conv || declared != pad.len() || blake3::hash(&pad).as_bytes() != &head[24..56] {
                return Err("The added Luarzinho does not match this chat.".into());
            }
        }
        Ok(())
    }

    pub fn finish(self) -> Result<Produced, String> {
        let (head, pad) = self.assembled()?;
        produced_from(&head, pad, self.conv)
    }
}

pub(crate) fn produced_from(head: &[u8], pad: Vec<u8>, conv: [u8; 16]) -> Result<Produced, String> {
    if conv == [0u8; 16] {
        if head.len() != SECRETS_LEN {
            return Err("The meeting header is the wrong size.".into());
        }
        let declared = u32::from_le_bytes(head[176..180].try_into().unwrap()) as usize;
        if declared != pad.len() || blake3::hash(&pad).as_bytes() != &head[180..212] {
            return Err("The Luarzinho hash does not match. Meet again.".into());
        }
        return Ok(Produced::New(Pair {
            role_shower_pad: pad,
            conv: head[..16].try_into().unwrap(),
            shower_box: head[16..32].try_into().unwrap(),
            shower_read: head[32..64].try_into().unwrap(),
            shower_write: head[64..96].try_into().unwrap(),
            peer_box: head[96..112].try_into().unwrap(),
            peer_read: head[112..144].try_into().unwrap(),
            peer_write: head[144..176].try_into().unwrap(),
        }));
    }
    if head.len() < 56 || &head[..4] != b"EXT1" {
        return Err("This animation is not an addition to the current chat.".into());
    }
    let declared = u32::from_le_bytes(head[4..8].try_into().unwrap()) as usize;
    if head[8..24] != conv || declared != pad.len() || blake3::hash(&pad).as_bytes() != &head[24..56] {
        return Err("The added Luarzinho does not match this chat.".into());
    }
    let mut found = [0u8; 16];
    found.copy_from_slice(&head[8..24]);
    Ok(Produced::Extension { conv: found, bytes: pad })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_lossy_stream_still_rebuilds_both_copies() {
        let mut recv = Receiving::start(256 * 1024, [0u8; 16], 0, "Bea").unwrap();
        let mut show = Showing::start(256 * 1024, b"camera-and-motion", "Ada", [0u8; 16], 0).unwrap();
        let first = show.next_frame_bytes().unwrap();
        for _ in 0..6 {
            let progress = recv.ingest(&first).unwrap();
            assert_eq!(progress.symbols, 1);
        }
        let mut steps = 0;
        while !recv.progress().complete {
            let frame = show.next_frame_bytes().unwrap();
            steps += 1;
            if steps % 5 != 0 {
                recv.ingest(&frame).unwrap();
                recv.ingest(&frame).unwrap();
            }
            assert!(steps < 20_000, "the fountain loop did not finish");
        }
        assert_eq!(recv.peer_nick(), "Ada");
        let check = recv.check_frame().unwrap();
        assert_eq!(show.accept_check(&check).unwrap(), "Bea");
        let kept = show.kept_frame();
        recv.accept_kept(&kept).unwrap();
        let Produced::New(left) = show.finish() else { panic!("expected a new pad"); };
        let Produced::New(right) = recv.finish().unwrap() else { panic!("expected a new pad"); };
        assert_eq!(left.role_shower_pad, right.role_shower_pad);
        assert_eq!(left.conv, right.conv);
        assert_eq!(left.shower_read, right.shower_read);
    }

    #[test]
    fn a_different_size_stops_on_the_first_symbol() {
        let mut show = Showing::start(256 * 1024, b"size", "Ada", [0u8; 16], 0).unwrap();
        let frame = show.next_frame_bytes().unwrap();
        let Frame::Symbol { total, .. } = parse_frame(&frame).unwrap() else { panic!("symbol"); };
        assert_eq!(total, 256 * 1024);
        let mut recv = Receiving::start(1024 * 1024, [0u8; 16], 0, "Bea").unwrap();
        let err = recv.ingest(&frame).unwrap_err();
        assert!(err.contains("1 MB"), "{err}");
        assert!(err.contains("256 KB"), "{err}");
        assert_eq!(recv.progress().symbols, 0);
        assert!(recv.progress().done == 0);
    }

    #[test]
    fn a_tight_disk_refuses_before_the_pad_exists() {
        match Showing::start(256 * 1024, b"disk", "", [0u8; 16], 300 * 1024) {
            Err(err) => assert!(err.contains("does not have room"), "{err}"),
            Ok(_) => panic!("a tight disk should refuse before the pad exists"),
        }
        assert!(Receiving::start(256 * 1024, [0u8; 16], 50 * 1024 * 1024, "").is_ok());
    }

    #[test]
    fn the_same_symbol_stays_up_for_the_hold() {
        let mut show = Showing::start(256 * 1024, b"hold", "", [0u8; 16], 0).unwrap();
        let first = show.next_qr().unwrap();
        let second = show.next_qr().unwrap();
        assert_eq!(first.modules, second.modules);
        assert_eq!(first.segment, second.segment);
        show.set_hold(160);
        std::thread::sleep(std::time::Duration::from_millis(180));
        let third = show.next_qr().unwrap();
        assert_ne!(first.modules, third.modules);
        assert!(third.part >= first.part);
    }

    #[test]
    fn a_full_block_symbol_fits_the_code() {
        let mut show = Showing::start(256 * 1024, b"fit", "", [0u8; 16], 0).unwrap();
        let mut frame = Vec::new();
        for _ in 0..40 {
            frame = show.next_frame_bytes().unwrap();
            if frame.len() > 1000 {
                break;
            }
        }
        assert_eq!(frame.len(), 854, "a full symbol should fill the code, got {} bytes", frame.len());
        assert!(qr::encode_modules(&frame, QR_VERSION).is_ok(), "a {} byte symbol did not fit", frame.len());
    }

    #[test]
    fn one_qr_roundtrip_reads_the_same_bytes() {
        let mut recv = Receiving::start(256 * 1024, [0u8; 16], 0, "").unwrap();
        let mut show = Showing::start(256 * 1024, b"qr", "", [0u8; 16], 0).unwrap();
        let frame = show.next_frame_bytes().unwrap();
        let (width, modules) = qr::encode_modules(&frame, QR_VERSION).unwrap();
        let (side, luma) = qr::modules_to_luma(&modules, width, 6, 24);
        let back = qr::decode_luma(&luma, side, side, side);
        assert_eq!(back, frame);
        let progress = recv.ingest(&back).unwrap();
        assert_eq!(progress.symbols, 1);
    }

    #[test]
    fn finish_without_a_check_is_not_a_matching_hash() {
        let show = Showing::start(256 * 1024, b"nope", "Ada", [0u8; 16], 0).unwrap();
        let err = show.accept_check(b"LUAR").unwrap_err();
        assert!(err.contains("check"), "{err}");
    }
}
