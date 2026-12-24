//! Sizes, buckets, and the one-time Poly1305 wire format.
//!
//! A send spends bytes from one owner's blocks only. The cost is a pure
//! function of the body length, so the preview and the seal cannot disagree.

use poly1305::universal_hash::KeyInit;
use poly1305::{Key, Poly1305};
use zeroize::Zeroize;

pub const BLOCK: u32 = 64 * 1024;
pub const VERSION: u8 = 2;
/// How long one fountain symbol stays on screen. A phone camera needs longer
/// than one exposure, and the screen asks again every 80 ms. The showing
/// phone can move this between 160 and 800 ms.
pub const SYMBOL_HOLD_MS: u64 = 280;
pub const POW_BITS: u32 = 16;
/// How long a sealed copy may sit on the relay. The phone keeps its own copy.
pub const RELAY_SECS: u64 = 7 * 24 * 60 * 60;
/// Symbol size for a version-20 code. The code can hold this, and a larger
/// symbol means fewer codes for the same pad. The squares stay the same count;
/// the phone draws them as large as the screen allows.
pub const MTU: u16 = 816;
pub const QR_VERSION: i16 = 20;
pub const SECRETS_LEN: usize = 256;

pub const KIND_TEXT: u8 = 1;
pub const KIND_REACTION: u8 = 2;
pub const KIND_STICKER: u8 = 3;
pub const KIND_IMAGE: u8 = 4;
pub const KIND_SERVICE: u8 = 5;
pub const KIND_BUNDLE: u8 = 6;
pub const BUNDLE_MAX_PHOTOS: usize = 10;
pub const BUNDLE_MAX_PARTS: usize = 10;
/// Body cap so the sealed envelope still fits the 4 MiB mailbox class.
/// A 3.5 MB body pads to 4 MiB, and the wire then needs an 8 MiB class.
pub const BUNDLE_MAX_BYTES: usize = 2_000_000;
pub const MAIL_WIRE_MAX: usize = 4 * 1024 * 1024;
pub const PART_PHOTO: u8 = 1;
pub const PART_VIDEO: u8 = 2;
pub const PART_VOICE: u8 = 3;
pub const PART_CIRCLE: u8 = 4;
pub const PART_FILE: u8 = 5;
pub const PART_AUDIO: u8 = 6;
pub const PART_FORWARD: u8 = 7;
pub const PART_NAME_MAX: usize = 120;
const BUNDLE_V2: &[u8; 4] = b"LB2\0";
const FORWARD_V1: &[u8; 4] = b"LF1\0";
const FORWARD_DEPTH: u8 = 4;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BundlePart {
    pub kind: u8,
    pub name: String,
    pub secs: u16,
    pub bytes: Vec<u8>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Range {
    pub block: u32,
    pub start: u32,
    pub len: u32,
}

pub fn bucket(len: usize) -> usize {
    let mut size = 32usize;
    while size < len {
        size = size.saturating_mul(2);
        if size > 8 * 1024 * 1024 {
            return len.max(32);
        }
    }
    size
}

/// Plaintext overhead: id, kind, ack cursor, and an explicit body length.
/// Padding zeros are not part of the body, so a photo may end in zero bytes.
pub const PLAIN_HEAD: usize = 16 + 1 + 8 + 4;

pub fn padded_plain_len(body_len: usize) -> usize {
    bucket(PLAIN_HEAD + body_len)
}

pub fn cost_of(body_len: usize) -> u32 {
    (32 + padded_plain_len(body_len)) as u32
}

pub fn kind_limit(kind: u8) -> usize {
    match kind {
        KIND_TEXT => 4_000,
        KIND_REACTION | KIND_STICKER => 32,
        KIND_IMAGE => 1_500_000,
        KIND_SERVICE => 1_200,
        KIND_BUNDLE => BUNDLE_MAX_BYTES,
        _ => 0,
    }
}

pub fn part_limit(kind: u8) -> usize {
    match kind {
        PART_PHOTO => 1_500_000,
        PART_VOICE => 800_000,
        PART_VIDEO | PART_CIRCLE | PART_FILE | PART_AUDIO | PART_FORWARD => BUNDLE_MAX_BYTES,
        _ => 0,
    }
}

pub fn part_name(kind: u8) -> &'static str {
    match kind {
        PART_PHOTO => "photo",
        PART_VIDEO => "video",
        PART_VOICE => "voice",
        PART_CIRCLE => "circle",
        PART_FILE => "file",
        PART_AUDIO => "audio",
        PART_FORWARD => "forward",
        _ => "file",
    }
}

pub fn part_kind(name: &str) -> Option<u8> {
    match name {
        "photo" => Some(PART_PHOTO),
        "video" => Some(PART_VIDEO),
        "voice" => Some(PART_VOICE),
        "circle" => Some(PART_CIRCLE),
        "file" => Some(PART_FILE),
        "audio" => Some(PART_AUDIO),
        "forward" => Some(PART_FORWARD),
        _ => None,
    }
}

pub fn allows_reserve(kind: u8) -> bool {
    kind != KIND_IMAGE && kind != KIND_BUNDLE
}

/// True when a sealed note of this body can sit in one mailbox envelope.
pub fn mail_fits_body(body_len: usize) -> bool {
    let padded = padded_plain_len(body_len);
    let need = 32 + padded;
    let ranges = (need / BLOCK as usize + 2).clamp(1, 255);
    let header = 2 + ranges * 12;
    let wire = 2 + header + padded + 16;
    wire <= MAIL_WIRE_MAX && size_class(wire) as usize <= MAIL_WIRE_MAX
}

fn check_part(part: &BundlePart) -> Result<(), String> {
    let limit = part_limit(part.kind);
    if limit == 0 {
        return Err("That attachment type is unknown.".into());
    }
    if part.bytes.is_empty() || part.bytes.len() > limit {
        return Err(match part.kind {
            PART_PHOTO => "Luar can send a photo up to 1.5 MB.".into(),
            PART_VOICE => "That voice message is too large for one send.".into(),
            _ => "That attachment is too large for one send.".into(),
        });
    }
    if part.name.len() > PART_NAME_MAX {
        return Err("That file name is too long.".into());
    }
    if part.secs > 3600 {
        return Err("That recording is too long.".into());
    }
    if part.kind == PART_FORWARD {
        decode_forward(&part.bytes, 1)?;
    }
    Ok(())
}

/// Nested notes inside one forwarded message. The original sender is not stored.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ForwardNote {
    pub kind: u8,
    pub body: Vec<u8>,
}

pub fn encode_forward(text: &str, notes: &[ForwardNote]) -> Result<Vec<u8>, String> {
    if notes.is_empty() {
        return Err("A forwarded message needs at least one note.".into());
    }
    if notes.len() > 40 {
        return Err("Keep a forward to forty notes.".into());
    }
    let text_bytes = text.as_bytes();
    if text_bytes.len() > 4_000 {
        return Err("This note is too large for one send.".into());
    }
    let mut out = Vec::new();
    out.extend_from_slice(FORWARD_V1);
    out.extend_from_slice(&(text_bytes.len() as u32).to_le_bytes());
    out.extend_from_slice(text_bytes);
    out.extend_from_slice(&(notes.len() as u16).to_le_bytes());
    for note in notes {
        if note.kind != KIND_TEXT && note.kind != KIND_BUNDLE {
            return Err("That forwarded note cannot travel.".into());
        }
        if note.body.is_empty() || note.body.len() > BUNDLE_MAX_BYTES {
            return Err("That forwarded note is too large for one send.".into());
        }
        if note.kind == KIND_TEXT && std::str::from_utf8(&note.body).is_err() {
            return Err("Text notes have to be UTF-8.".into());
        }
        if note.kind == KIND_BUNDLE {
            decode_bundle(&note.body)?;
        }
        out.push(note.kind);
        out.extend_from_slice(&(note.body.len() as u32).to_le_bytes());
        out.extend_from_slice(&note.body);
    }
    if out.len() > BUNDLE_MAX_BYTES {
        return Err("Those forwarded notes together are too large for one send.".into());
    }
    decode_forward(&out, 1)?;
    Ok(out)
}

pub fn decode_forward(body: &[u8], depth: u8) -> Result<(String, Vec<ForwardNote>), String> {
    if depth > FORWARD_DEPTH {
        return Err("That forward is nested too deeply.".into());
    }
    if body.len() < 10 || &body[..4] != FORWARD_V1 {
        return Err("That forwarded message is cut off.".into());
    }
    let text_len = u32::from_le_bytes(body[4..8].try_into().unwrap()) as usize;
    if text_len > 4_000 || body.len() < 10 + text_len {
        return Err("That forwarded message is cut off.".into());
    }
    let text = String::from_utf8(body[8..8 + text_len].to_vec()).map_err(|_| "Text notes have to be UTF-8.".to_string())?;
    let count = u16::from_le_bytes(body[8 + text_len..10 + text_len].try_into().unwrap()) as usize;
    if count == 0 || count > 40 {
        return Err("That forwarded message has the wrong number of notes.".into());
    }
    let mut at = 10 + text_len;
    let mut notes = Vec::with_capacity(count);
    for _ in 0..count {
        if body.len() < at + 5 {
            return Err("That forwarded message is cut off.".into());
        }
        let kind = body[at];
        at += 1;
        let len = u32::from_le_bytes(body[at..at + 4].try_into().unwrap()) as usize;
        at += 4;
        if len == 0 || body.len() < at + len {
            return Err("That forwarded message is cut off.".into());
        }
        let note_body = body[at..at + len].to_vec();
        at += len;
        if kind == KIND_TEXT {
            std::str::from_utf8(&note_body).map_err(|_| "Text notes have to be UTF-8.".to_string())?;
        } else if kind == KIND_BUNDLE {
            let (_, parts) = decode_bundle(&note_body)?;
            for part in parts {
                if part.kind == PART_FORWARD {
                    decode_forward(&part.bytes, depth + 1)?;
                }
            }
        } else {
            return Err("That forwarded note cannot travel.".into());
        }
        notes.push(ForwardNote { kind, body: note_body });
    }
    if at != body.len() {
        return Err("That forwarded message has extra bytes.".into());
    }
    Ok((text, notes))
}

/// One composed message: optional text, then typed parts in the order the person set.
pub fn encode_bundle(text: &str, parts: &[BundlePart]) -> Result<Vec<u8>, String> {
    if parts.is_empty() {
        return Err("A bundle needs at least one attachment.".into());
    }
    if parts.len() > BUNDLE_MAX_PARTS {
        return Err("Keep a message to ten attachments.".into());
    }
    let text_bytes = text.as_bytes();
    if text_bytes.len() > 4_000 {
        return Err("This note is too large for one send.".into());
    }
    let mut out = Vec::new();
    out.extend_from_slice(BUNDLE_V2);
    out.extend_from_slice(&(text_bytes.len() as u32).to_le_bytes());
    out.extend_from_slice(text_bytes);
    out.extend_from_slice(&(parts.len() as u16).to_le_bytes());
    for part in parts {
        check_part(part)?;
        let name = part.name.as_bytes();
        out.push(part.kind);
        out.extend_from_slice(&(name.len() as u16).to_le_bytes());
        out.extend_from_slice(name);
        out.extend_from_slice(&part.secs.to_le_bytes());
        out.extend_from_slice(&(part.bytes.len() as u32).to_le_bytes());
        out.extend_from_slice(&part.bytes);
    }
    if out.len() > BUNDLE_MAX_BYTES || !mail_fits_body(out.len()) {
        return Err("Those attachments together are too large for one send.".into());
    }
    Ok(out)
}

pub fn decode_bundle(body: &[u8]) -> Result<(String, Vec<BundlePart>), String> {
    if body.len() >= 4 && &body[..4] == BUNDLE_V2 {
        return decode_bundle_v2(body);
    }
    decode_bundle_v1(body)
}

fn decode_bundle_v2(body: &[u8]) -> Result<(String, Vec<BundlePart>), String> {
    if body.len() < 10 {
        return Err("That message is cut off.".into());
    }
    let text_len = u32::from_le_bytes(body[4..8].try_into().unwrap()) as usize;
    if body.len() < 10 + text_len {
        return Err("That message is cut off.".into());
    }
    let text = String::from_utf8(body[8..8 + text_len].to_vec()).map_err(|_| "Text notes have to be UTF-8.".to_string())?;
    let count = u16::from_le_bytes(body[8 + text_len..10 + text_len].try_into().unwrap()) as usize;
    if count == 0 || count > BUNDLE_MAX_PARTS {
        return Err("That message has the wrong number of attachments.".into());
    }
    let mut at = 10 + text_len;
    let mut parts = Vec::with_capacity(count);
    for _ in 0..count {
        if body.len() < at + 1 + 2 {
            return Err("That message is cut off.".into());
        }
        let kind = body[at];
        at += 1;
        let name_len = u16::from_le_bytes(body[at..at + 2].try_into().unwrap()) as usize;
        at += 2;
        if name_len > PART_NAME_MAX || body.len() < at + name_len + 2 + 4 {
            return Err("That message is cut off.".into());
        }
        let name = String::from_utf8(body[at..at + name_len].to_vec()).map_err(|_| "File names have to be UTF-8.".to_string())?;
        at += name_len;
        let secs = u16::from_le_bytes(body[at..at + 2].try_into().unwrap());
        at += 2;
        let len = u32::from_le_bytes(body[at..at + 4].try_into().unwrap()) as usize;
        at += 4;
        if body.len() < at + len {
            return Err("That message is cut off.".into());
        }
        let part = BundlePart { kind, name, secs, bytes: body[at..at + len].to_vec() };
        check_part(&part)?;
        parts.push(part);
        at += len;
    }
    if at != body.len() {
        return Err("That message has extra bytes.".into());
    }
    Ok((text, parts))
}

fn decode_bundle_v1(body: &[u8]) -> Result<(String, Vec<BundlePart>), String> {
    if body.len() < 6 {
        return Err("That message is cut off.".into());
    }
    let text_len = u32::from_le_bytes(body[..4].try_into().unwrap()) as usize;
    if body.len() < 6 + text_len {
        return Err("That message is cut off.".into());
    }
    let text = String::from_utf8(body[4..4 + text_len].to_vec()).map_err(|_| "Text notes have to be UTF-8.".to_string())?;
    let count = u16::from_le_bytes(body[4 + text_len..6 + text_len].try_into().unwrap()) as usize;
    if count == 0 || count > BUNDLE_MAX_PHOTOS {
        return Err("That message has the wrong number of photos.".into());
    }
    let mut at = 6 + text_len;
    let mut parts = Vec::with_capacity(count);
    for _ in 0..count {
        if body.len() < at + 4 {
            return Err("That message is cut off.".into());
        }
        let len = u32::from_le_bytes(body[at..at + 4].try_into().unwrap()) as usize;
        at += 4;
        if len == 0 || len > 1_500_000 || body.len() < at + len {
            return Err("That message is cut off.".into());
        }
        parts.push(BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes: body[at..at + len].to_vec() });
        at += len;
    }
    if at != body.len() {
        return Err("That message has extra bytes.".into());
    }
    Ok((text, parts))
}

pub fn encode_plain(id: &[u8; 16], kind: u8, ack_got: u64, body: &[u8]) -> Vec<u8> {
    let padded = padded_plain_len(body.len());
    let mut out = Vec::with_capacity(padded);
    out.extend_from_slice(id);
    out.push(kind);
    out.extend_from_slice(&ack_got.to_le_bytes());
    out.extend_from_slice(&(body.len() as u32).to_le_bytes());
    out.extend_from_slice(body);
    out.resize(padded, 0);
    out
}

pub fn decode_plain(plain: &[u8]) -> Result<([u8; 16], u8, u64, Vec<u8>), String> {
    if plain.len() < PLAIN_HEAD {
        return Err("The note is shorter than its header.".into());
    }
    let mut id = [0u8; 16];
    id.copy_from_slice(&plain[..16]);
    let kind = plain[16];
    if kind_limit(kind) == 0 {
        return Err("Unknown note type.".into());
    }
    let mut ack_bytes = [0u8; 8];
    ack_bytes.copy_from_slice(&plain[17..25]);
    let ack_got = u64::from_le_bytes(ack_bytes);
    let body_len = u32::from_le_bytes(plain[25..29].try_into().unwrap()) as usize;
    if PLAIN_HEAD + body_len > plain.len() || body_len > kind_limit(kind) {
        return Err("The note body does not fit.".into());
    }
    Ok((id, kind, ack_got, plain[PLAIN_HEAD..PLAIN_HEAD + body_len].to_vec()))
}

pub fn encode_header(ranges: &[Range]) -> Result<Vec<u8>, String> {
    if ranges.is_empty() || ranges.len() > 255 {
        return Err("A note must name the bytes it spends.".into());
    }
    let mut header = Vec::with_capacity(2 + ranges.len() * 12);
    header.push(VERSION);
    header.push(ranges.len() as u8);
    for range in ranges {
        header.extend_from_slice(&range.block.to_le_bytes());
        header.extend_from_slice(&range.start.to_le_bytes());
        header.extend_from_slice(&range.len.to_le_bytes());
    }
    Ok(header)
}

pub fn decode_header(header: &[u8]) -> Result<Vec<Range>, String> {
    if header.len() < 2 || header[0] != VERSION {
        return Err("This note uses a Luar version this app does not read.".into());
    }
    let count = header[1] as usize;
    if header.len() != 2 + count * 12 || count == 0 {
        return Err("The note header is the wrong length.".into());
    }
    let mut ranges = Vec::with_capacity(count);
    for i in 0..count {
        let at = 2 + i * 12;
        let block = u32::from_le_bytes(header[at..at + 4].try_into().unwrap());
        let start = u32::from_le_bytes(header[at + 4..at + 8].try_into().unwrap());
        let len = u32::from_le_bytes(header[at + 8..at + 12].try_into().unwrap());
        if len == 0 {
            return Err("A note named an empty stretch of Luarzinho.".into());
        }
        ranges.push(Range { block, start, len });
    }
    Ok(ranges)
}

fn poly_tag(key_bytes: &[u8], message: &[u8]) -> [u8; 16] {
    let mut key_copy = [0u8; 32];
    key_copy.copy_from_slice(&key_bytes[..32]);
    let tag = Poly1305::new(Key::from_slice(&key_copy)).compute_unpadded(message);
    key_copy.zeroize();
    let mut out = [0u8; 16];
    out.copy_from_slice(&tag);
    out
}

fn tags_match(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut diff = 0u8;
    for (a, b) in left.iter().zip(right) {
        diff |= a ^ b;
    }
    diff == 0
}

pub fn seal(material: &[u8], ranges: &[Range], plain: &[u8]) -> Result<Vec<u8>, String> {
    if material.len() != 32 + plain.len() {
        return Err("The Luarzinho stretch does not match the note.".into());
    }
    let header = encode_header(ranges)?;
    let mut cipher = plain.to_vec();
    for (cell, gamma) in cipher.iter_mut().zip(&material[32..]) {
        *cell ^= gamma;
    }
    let mut mac_input = header.clone();
    mac_input.extend_from_slice(&cipher);
    let tag = poly_tag(&material[..32], &mac_input);
    let mut wire = Vec::with_capacity(2 + header.len() + cipher.len() + 16);
    wire.extend_from_slice(&(header.len() as u16).to_le_bytes());
    wire.extend_from_slice(&header);
    wire.extend_from_slice(&cipher);
    wire.extend_from_slice(&tag);
    Ok(wire)
}

pub struct Opened {
    pub id: [u8; 16],
    pub kind: u8,
    pub ack_got: u64,
    pub body: Vec<u8>,
    pub ranges: Vec<Range>,
}

pub fn open_wire(material_of: impl Fn(&[Range]) -> Result<Vec<u8>, String>, wire: &[u8]) -> Result<Opened, String> {
    if wire.len() < 2 + 16 {
        return Err("The envelope is too short.".into());
    }
    let header_len = u16::from_le_bytes(wire[..2].try_into().unwrap()) as usize;
    if wire.len() < 2 + header_len + 16 {
        return Err("The envelope is cut off.".into());
    }
    let header = &wire[2..2 + header_len];
    let tag = &wire[wire.len() - 16..];
    let cipher = &wire[2 + header_len..wire.len() - 16];
    let ranges = decode_header(header)?;
    let material = material_of(&ranges)?;
    if material.len() != 32 + cipher.len() {
        return Err("The named Luarzinho does not cover this note.".into());
    }
    let mut mac_input = header.to_vec();
    mac_input.extend_from_slice(cipher);
    let expect = poly_tag(&material[..32], &mac_input);
    if !tags_match(&expect, tag) {
        return Err("The one-time tag does not match. Nothing was erased.".into());
    }
    let mut plain = cipher.to_vec();
    for (cell, gamma) in plain.iter_mut().zip(&material[32..]) {
        *cell ^= gamma;
    }
    let (id, kind, ack_got, body) = decode_plain(&plain)?;
    Ok(Opened { id, kind, ack_got, body, ranges })
}

pub fn size_class(len: usize) -> u32 {
    bucket(len.max(1)) as u32
}

pub fn leading_zero_bits(hash: &[u8]) -> u32 {
    let mut bits = 0u32;
    for &byte in hash {
        if byte == 0 {
            bits += 8;
            continue;
        }
        bits += byte.leading_zeros();
        break;
    }
    bits
}

pub fn pow_hash(mailbox: &[u8; 16], nonce: u64) -> blake3::Hash {
    let mut hasher = blake3::Hasher::new();
    hasher.update(mailbox);
    hasher.update(&nonce.to_le_bytes());
    hasher.finalize()
}

pub fn solve_pow(mailbox: &[u8; 16], bits: u32) -> Result<u64, String> {
    for nonce in 0..8_000_000u64 {
        if leading_zero_bits(pow_hash(mailbox, nonce).as_bytes()) >= bits {
            return Ok(nonce);
        }
    }
    Err("Proof of work did not finish. Try again.".into())
}

pub fn random(len: usize) -> Result<Vec<u8>, String> {
    let mut buf = vec![0u8; len];
    getrandom::getrandom(&mut buf).map_err(|err| err.to_string())?;
    Ok(buf)
}

pub fn random_array<const N: usize>() -> Result<[u8; N], String> {
    let mut buf = [0u8; N];
    getrandom::getrandom(&mut buf).map_err(|err| err.to_string())?;
    Ok(buf)
}

pub fn mix_pad(len: usize, sensor: &[u8]) -> Result<Vec<u8>, String> {
    let mut pad = random(len)?;
    let mut hasher = blake3::Hasher::new();
    hasher.update(b"luar-sensor-v1");
    hasher.update(sensor);
    hasher.update(&(len as u64).to_le_bytes());
    let mut stream = vec![0u8; len];
    hasher.finalize_xof().fill(&mut stream);
    for (cell, extra) in pad.iter_mut().zip(stream) {
        *cell ^= extra;
    }
    Ok(pad)
}

pub fn clean_nick(raw: &str) -> Result<String, String> {
    let nick = raw.trim();
    if nick.len() > 40 {
        return Err("Keep the name short. Forty letters is the limit, and emoji count for more.".into());
    }
    if nick.chars().any(|ch| ch.is_control()) {
        return Err("A name cannot contain a line break.".into());
    }
    Ok(nick.to_string())
}

/// Source symbols in one 64 KB block, plus a fifth for repairs and two extra.
/// Dart's `symbolsPerSegment` matches this.
pub fn symbols_per_segment() -> u64 {
    let symbol = u64::from(MTU - MTU % 8);
    let kt = (u64::from(BLOCK) + symbol - 1) / symbol;
    kt + kt / 5 + 2
}

pub fn estimate_secs(size: u64) -> u64 {
    let segments = 1 + size / u64::from(BLOCK);
    // The screen polls every 80 ms and the core holds the symbol for 280 ms,
    // so a symbol stays up for about 320 ms. Dart's meetingSeconds matches this.
    let dwell = SYMBOL_HOLD_MS + 40;
    segments * symbols_per_segment() * dwell / 1000 + 15
}

pub fn now_secs() -> u64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

pub fn today() -> u32 {
    (now_secs() / 86_400) as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_reaction_costs_one_small_bucket() {
        assert_eq!(cost_of(1), 64);
        assert_eq!(cost_of(60), 160);
    }

    fn photo_part(bytes: Vec<u8>) -> BundlePart {
        BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes }
    }

    #[test]
    fn a_bundle_keeps_text_and_photo_order() {
        let packed = encode_bundle("hello", &[photo_part(vec![1, 2, 3]), photo_part(vec![9, 8])]).unwrap();
        let (text, parts) = decode_bundle(&packed).unwrap();
        assert_eq!(text, "hello");
        assert_eq!(parts.iter().map(|part| part.bytes.clone()).collect::<Vec<_>>(), vec![vec![1, 2, 3], vec![9, 8]]);
        assert!(parts.iter().all(|part| part.kind == PART_PHOTO));
    }

    #[test]
    fn a_mixed_bundle_keeps_every_part_in_one_note() {
        let parts = vec![
            BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes: vec![1, 2] },
            BundlePart { kind: PART_VIDEO, name: "clip.mp4".into(), secs: 4, bytes: vec![3, 4, 5] },
            BundlePart { kind: PART_VOICE, name: String::new(), secs: 2, bytes: vec![6] },
            BundlePart { kind: PART_CIRCLE, name: String::new(), secs: 3, bytes: vec![7, 8] },
            BundlePart { kind: PART_FILE, name: "notes.pdf".into(), secs: 0, bytes: vec![9, 9] },
            BundlePart { kind: PART_AUDIO, name: "song.mp3".into(), secs: 12, bytes: vec![4, 4] },
        ];
        let packed = encode_bundle("see these", &parts).unwrap();
        let (text, back) = decode_bundle(&packed).unwrap();
        assert_eq!(text, "see these");
        assert_eq!(back, parts);
        assert!(mail_fits_body(packed.len()));
    }

    #[test]
    fn a_forward_keeps_nested_notes_without_a_sender() {
        let inner = encode_bundle("hello", &[photo_part(vec![1, 2, 3])]).unwrap();
        let packed = encode_forward("", &[
            ForwardNote { kind: KIND_TEXT, body: b"one".to_vec() },
            ForwardNote { kind: KIND_BUNDLE, body: inner },
        ]).unwrap();
        let (text, notes) = decode_forward(&packed, 1).unwrap();
        assert_eq!(text, "");
        assert_eq!(notes.len(), 2);
        assert_eq!(notes[0].body, b"one");
        let again = encode_forward("more", &[ForwardNote { kind: KIND_BUNDLE, body: encode_bundle("", &[BundlePart {
            kind: PART_FORWARD,
            name: String::new(),
            secs: 0,
            bytes: packed,
        }]).unwrap() }]).unwrap();
        let (_, nested) = decode_forward(&again, 1).unwrap();
        assert_eq!(nested.len(), 1);
    }

    #[test]
    fn an_old_photo_bundle_still_opens() {
        let mut packed = Vec::new();
        packed.extend_from_slice(&5u32.to_le_bytes());
        packed.extend_from_slice(b"hello");
        packed.extend_from_slice(&2u16.to_le_bytes());
        packed.extend_from_slice(&3u32.to_le_bytes());
        packed.extend_from_slice(&[1, 2, 3]);
        packed.extend_from_slice(&2u32.to_le_bytes());
        packed.extend_from_slice(&[9, 8]);
        let (text, parts) = decode_bundle(&packed).unwrap();
        assert_eq!(text, "hello");
        assert_eq!(parts.len(), 2);
        assert_eq!(parts[0].bytes, vec![1, 2, 3]);
        assert_eq!(parts[1].bytes, vec![9, 8]);
    }

    #[test]
    fn a_full_bundle_still_fits_the_mailbox() {
        assert!(mail_fits_body(1_500_000));
        assert!(mail_fits_body(BUNDLE_MAX_BYTES));
        assert!(!mail_fits_body(3_500_000));
    }

    #[test]
    fn tag_rejects_a_flipped_bit_without_needing_the_pad_twice() {
        let id = [9u8; 16];
        let plain = encode_plain(&id, KIND_TEXT, 0, b"hello");
        let ranges = vec![Range { block: 0, start: 0, len: plain.len() as u32 + 32 }];
        let material = random(32 + plain.len()).unwrap();
        let mut wire = seal(&material, &ranges, &plain).unwrap();
        let last = wire.len() - 1;
        wire[last] ^= 0x01;
        let opened = open_wire(|_| Ok(material.clone()), &wire);
        assert!(opened.is_err());
    }

    #[test]
    fn the_meeting_estimate_uses_the_camera_hold() {
        assert_eq!(symbols_per_segment(), 99);
        assert_eq!(estimate_secs(256 * 1024), 173);
        assert_eq!(estimate_secs(5 * 1024 * 1024), 2581);
        assert_eq!(SYMBOL_HOLD_MS, 280);
    }

    #[test]
    fn pow_nonce_verifies() {
        let id = [0u8; 16];
        let nonce = solve_pow(&id, 8).unwrap();
        assert!(leading_zero_bits(pow_hash(&id, nonce).as_bytes()) >= 8);
    }
}
