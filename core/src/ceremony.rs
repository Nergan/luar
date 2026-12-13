//! The in-person transfer.
//!
//! The shower keeps one 64 KiB segment encoded at a time. Each tick emits one
//! fountain packet and one QR matrix. The camera side ingests one packet and,
//! when that segment completes, drops the decoder. A lost frame is just a
//! missing packet; the shower loops until Finish.

use crate::chat::Pair;
use crate::proto::*;
use crate::qr;
use raptorq::{Decoder, Encoder, EncodingPacket, ObjectTransmissionInformation};
use std::panic::{catch_unwind, AssertUnwindSafe};

#[derive(Clone, Debug)]
pub enum Frame {
    Request { session: [u8; 16], size: u32, conv: [u8; 16] },
    Symbol { session: [u8; 16], segment: u16, transfer_len: u32, mtu: u16, packet: Vec<u8> },
}

pub fn request_bytes(session: &[u8; 16], size: u32, conv: &[u8; 16]) -> Vec<u8> {
    let mut out = Vec::with_capacity(42);
    out.extend_from_slice(b"LUAR");
    out.push(VERSION);
    out.push(0);
    out.extend_from_slice(session);
    out.extend_from_slice(&size.to_le_bytes());
    out.extend_from_slice(conv);
    out
}

pub fn normalize_size(size: u32) -> Result<u32, String> {
    let pair = BLOCK * 2;
    if size < pair || size > 25 * 1024 * 1024 || size % pair != 0 {
        return Err("Choose 256 KB, 1 MB, 5 MB, 25 MB, or a custom size in whole pairs of 128 KB, up to 25 MB.".into());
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
            if bytes.len() < 30 {
                return Err("A Luarzinho frame is too short.".into());
            }
            let mut session = [0u8; 16];
            session.copy_from_slice(&bytes[6..22]);
            let segment = u16::from_le_bytes(bytes[22..24].try_into().unwrap());
            let transfer_len = u32::from_le_bytes(bytes[24..28].try_into().unwrap());
            let mtu = u16::from_le_bytes(bytes[28..30].try_into().unwrap());
            Ok(Frame::Symbol { session, segment, transfer_len, mtu, packet: bytes[30..].to_vec() })
        }
        _ => Err("Unknown Luar code.".into()),
    }
}

fn pack_secrets(pair: &Pair) -> Vec<u8> {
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
    out
}

fn pack_extension(conv: &[u8; 16], pad: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; 64];
    out[..4].copy_from_slice(b"EXT1");
    out[4..8].copy_from_slice(&(pad.len() as u32).to_le_bytes());
    out[8..24].copy_from_slice(conv);
    out[24..56].copy_from_slice(blake3::hash(pad).as_bytes());
    out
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
}

pub struct QrTick {
    pub width: usize,
    pub modules: Vec<u8>,
    pub segment: usize,
    pub total: usize,
    pub round: u32,
}

impl Showing {
    pub fn start(request: &[u8], entropy: &[u8]) -> Result<Self, String> {
        let Frame::Request { session, size, conv } = parse_frame(request)? else {
            return Err("Scan the request code first. It is the still one, not the animation.".into());
        };
        let size = normalize_size(size)?;
        let pad = mix_pad(size as usize, entropy)?;
        let refill = conv != [0u8; 16];
        let (secrets, pair) = if refill {
            (pack_extension(&conv, &pad), None)
        } else {
            let pair = Pair::generate(pad.clone())?;
            (pack_secrets(&pair), Some(pair))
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
        })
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
        let pass = (source.len() + source.len() / 5 + 2).max(1) as u32;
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
        let mut frame = Vec::with_capacity(30 + packet.len());
        frame.extend_from_slice(b"LUAR");
        frame.push(VERSION);
        frame.push(1);
        frame.extend_from_slice(&self.session);
        frame.extend_from_slice(&segment.to_le_bytes());
        frame.extend_from_slice(&transfer_len.to_le_bytes());
        frame.extend_from_slice(&MTU.to_le_bytes());
        frame.extend_from_slice(&packet);
        Ok(frame)
    }

    /// One QR matrix for the screen. No network, no other segment.
    pub fn next_qr(&mut self) -> Result<QrTick, String> {
        let frame = self.next_frame_bytes()?;
        let (width, modules) = qr::encode_modules(&frame, QR_VERSION)?;
        Ok(QrTick { width, modules, segment: self.emitted, total: self.total, round: self.rounds })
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
    session: [u8; 16],
    size: u32,
    conv: [u8; 16],
    parts: Vec<Option<Vec<u8>>>,
    decoders: Vec<Option<Decoder>>,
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
    pub fn start(size: u32, conv: [u8; 16]) -> Result<(Self, Vec<u8>, usize, Vec<u8>), String> {
        let size = normalize_size(size)?;
        let session = random_array()?;
        let request = request_bytes(&session, size, &conv);
        let (width, modules) = qr::encode_auto(&request)?;
        let total = 1 + size as usize / BLOCK as usize;
        let recv = Self {
            session,
            size,
            conv,
            parts: vec![None; total],
            decoders: (0..total).map(|_| None).collect(),
            symbols: 0,
        };
        Ok((recv, request, width, modules))
    }

    pub fn progress(&self) -> Progress {
        Progress {
            done: self.parts.iter().filter(|part| part.is_some()).count(),
            total: self.parts.len(),
            symbols: self.symbols,
            complete: self.parts.iter().all(|part| part.is_some()),
        }
    }

    /// One camera payload. Ignores frames from a different meeting.
    pub fn ingest(&mut self, bytes: &[u8]) -> Result<Progress, String> {
        let Frame::Symbol { session, segment, transfer_len, mtu, packet } = parse_frame(bytes)? else {
            return Ok(self.progress());
        };
        if session != self.session || mtu != MTU {
            return Ok(self.progress());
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
        if self.decoders[index].is_none() {
            self.decoders[index] = Some(Decoder::new(config));
        }
        let mut decoder = self.decoders[index].take().unwrap();
        let decoded = catch_unwind(AssertUnwindSafe(|| {
            decoder.decode(EncodingPacket::deserialize(&packet))
        }));
        self.symbols += 1;
        match decoded {
            Ok(Some(data)) if data.len() == transfer_len as usize => {
                self.parts[index] = Some(data);
            }
            Ok(_) => self.decoders[index] = Some(decoder),
            Err(_) => {}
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

    pub fn finish(self) -> Result<Produced, String> {
        if self.parts.iter().any(|part| part.is_none()) {
            return Err("The bar is not full yet. Keep the camera on their screen.".into());
        }
        let mut parts = self.parts.into_iter().map(|part| part.unwrap()).collect::<Vec<_>>();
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
        if self.conv == [0u8; 16] {
            if head.len() != SECRETS_LEN {
                return Err("The meeting header is the wrong size.".into());
            }
            let pair = Pair {
                role_shower_pad: pad,
                conv: head[..16].try_into().unwrap(),
                shower_box: head[16..32].try_into().unwrap(),
                shower_read: head[32..64].try_into().unwrap(),
                shower_write: head[64..96].try_into().unwrap(),
                peer_box: head[96..112].try_into().unwrap(),
                peer_read: head[112..144].try_into().unwrap(),
                peer_write: head[144..176].try_into().unwrap(),
            };
            let declared = u32::from_le_bytes(head[176..180].try_into().unwrap()) as usize;
            let mut expect = [0u8; 32];
            expect.copy_from_slice(&head[180..212]);
            if declared != pair.role_shower_pad.len() || blake3::hash(&pair.role_shower_pad).as_bytes() != &expect {
                return Err("The Luarzinho hash does not match. Meet again.".into());
            }
            let _ = pair.role_shower_pad.len();
            Ok(Produced::New(pair))
        } else {
            if head.len() < 56 || &head[..4] != b"EXT1" {
                return Err("This animation is not an addition to the current chat.".into());
            }
            let declared = u32::from_le_bytes(head[4..8].try_into().unwrap()) as usize;
            let mut conv = [0u8; 16];
            conv.copy_from_slice(&head[8..24]);
            let mut expect = [0u8; 32];
            expect.copy_from_slice(&head[24..56]);
            if conv != self.conv || declared != pad.len() || blake3::hash(&pad).as_bytes() != &expect {
                return Err("The added Luarzinho does not match this chat.".into());
            }
            Ok(Produced::Extension { conv, bytes: pad })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_lossy_stream_still_rebuilds_both_copies() {
        let (mut recv, request, _, _) = Receiving::start(256 * 1024, [0u8; 16]).unwrap();
        let mut show = Showing::start(&request, b"camera-and-motion").unwrap();
        let mut steps = 0;
        while !recv.progress().complete {
            let frame = show.next_frame_bytes().unwrap();
            steps += 1;
            if steps % 5 != 0 {
                recv.ingest(&frame).unwrap();
            }
            assert!(steps < 20_000, "the fountain loop did not finish");
        }
        let Produced::New(left) = show.finish() else { panic!("expected a new pad"); };
        let Produced::New(right) = recv.finish().unwrap() else { panic!("expected a new pad"); };
        assert_eq!(left.role_shower_pad, right.role_shower_pad);
        assert_eq!(left.conv, right.conv);
        assert_eq!(left.shower_read, right.shower_read);
    }

    #[test]
    fn one_qr_roundtrip_reads_the_same_bytes() {
        let (mut recv, request, _, _) = Receiving::start(256 * 1024, [0u8; 16]).unwrap();
        let mut show = Showing::start(&request, b"qr").unwrap();
        let frame = show.next_frame_bytes().unwrap();
        let (width, modules) = qr::encode_modules(&frame, QR_VERSION).unwrap();
        let (side, luma) = qr::modules_to_luma(&modules, width, 6, 24);
        let back = qr::decode_luma(&luma, side, side, side);
        assert_eq!(back, frame);
        let progress = recv.ingest(&back).unwrap();
        assert_eq!(progress.symbols, 1);
    }
}
