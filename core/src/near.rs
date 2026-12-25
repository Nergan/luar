//! A Bluetooth meeting.
//!
//! The phone that asked builds a real pad from the operating system's random
//! bytes, 256 KB at a time, then hands that pad to the other phone in pieces
//! of up to 16 KiB. Nothing is expanded from a short seed. The chat is written
//! only after the received bytes hash to the same mark.

use crate::ceremony::{pack_extension, pack_secrets, produced_from, room_for, Produced};
use crate::chat::Pair;
use crate::proto::SECRETS_LEN;
use zeroize::Zeroize;

const GEN: usize = 256 * 1024;
const CHUNK: usize = 16 * 1024;

pub struct NearMeet {
    role: u8,
    pad: Vec<u8>,
    generated: usize,
    header: Vec<u8>,
    /// Next byte of `header || pad` the sender should hand to the link.
    cursor: usize,
    /// Covered ranges of `header || pad`, receiver only.
    got: Vec<(usize, usize)>,
    sensor: Vec<u8>,
    conv: [u8; 16],
    peer: String,
    ours: String,
}

impl Drop for NearMeet {
    fn drop(&mut self) {
        self.pad.zeroize();
        self.header.zeroize();
        self.sensor.zeroize();
    }
}

impl NearMeet {
    pub fn open(size: u32, role: u8, sensor: &[u8], conv: [u8; 16], peer: &str, ours: &str, free: u64) -> Result<Self, String> {
        if role > 1 {
            return Err("Unknown role.".into());
        }
        let size = room_for(size, free)?;
        Ok(Self {
            role,
            pad: vec![0u8; size as usize],
            generated: if role == 0 { 0 } else { size as usize },
            header: Vec::new(),
            cursor: 0,
            got: Vec::new(),
            sensor: sensor.to_vec(),
            conv,
            peer: peer.to_string(),
            ours: ours.to_string(),
        })
    }

    pub fn role(&self) -> u8 {
        self.role
    }

    pub fn peer(&self) -> &str {
        &self.peer
    }

    pub fn ours(&self) -> &str {
        &self.ours
    }

    pub fn ready(&self) -> bool {
        self.sealed() && (self.role == 0 || self.prefix() == self.span())
    }

    /// Pad bytes already drawn on the sending phone.
    pub fn generated(&self) -> usize {
        if self.role == 0 {
            self.generated
        } else {
            self.pad.len()
        }
    }

    /// Keep a shorter pad that both phones already agreed to stop at.
    /// The kept random prefix stays as it is. Only the header is rebuilt,
    /// because it names the new length. Pad bytes the receiver already holds
    /// stay covered, so they do not have to cross the link again.
    pub fn cut_to(&mut self, size: usize) -> Result<(), String> {
        let size = crate::ceremony::normalize_size(size as u32)? as usize;
        if size > self.pad.len() {
            return Err("That size is past the agreed pad.".into());
        }
        if self.role == 0 && self.generated < size {
            return Err("That much of the pad is not ready yet.".into());
        }
        let head = self.header_len();
        if size < self.pad.len() {
            self.pad[size..].zeroize();
            self.pad.truncate(size);
        }
        self.generated = size;
        if self.role == 1 {
            self.keep_pad_coverage(head, size);
        } else {
            self.got.clear();
        }
        self.header.zeroize();
        self.header.clear();
        self.cursor = 0;
        if self.role == 0 {
            self.produce()?;
        }
        Ok(())
    }

    /// Pad bytes already held, not counting the meeting header.
    pub fn held_pad(&self) -> usize {
        let head = self.header_len();
        if self.role == 0 {
            return self.cursor.saturating_sub(head).min(self.pad.len());
        }
        let mut at = head;
        for &(start, end) in &self.got {
            if start > at {
                break;
            }
            if end > at {
                at = end;
            }
        }
        at.saturating_sub(head).min(self.pad.len())
    }

    /// Pad bytes already generated, or already handed across, out of the pad length.
    pub fn meter(&self) -> (usize, usize) {
        if self.role == 0 && self.generated < self.pad.len() {
            return (self.generated, self.pad.len());
        }
        let cursor = if self.role == 0 { self.cursor } else { self.prefix() };
        let into_pad = cursor.saturating_sub(self.header_len());
        (into_pad.min(self.pad.len()), self.pad.len())
    }

    /// Contiguous bytes of the whole transfer, including the header.
    pub fn got(&self) -> usize {
        if self.role == 0 {
            self.cursor
        } else {
            self.prefix()
        }
    }

    /// One piece for the link. An empty piece means this call only filled more
    /// of the local pad. `done` means every byte has been handed to the link.
    pub fn pull(&mut self) -> Result<(usize, Vec<u8>, bool), String> {
        if self.role != 0 {
            return Err("This phone is receiving the pad.".into());
        }
        self.produce()?;
        if !self.sealed() {
            return Ok((0, Vec::new(), false));
        }
        let span = self.span();
        if self.cursor >= span {
            return Ok((self.cursor, Vec::new(), true));
        }
        let start = self.cursor;
        let end = (start + CHUNK).min(span);
        let bytes = self.copy_range(start, end);
        self.cursor = end;
        Ok((start, bytes, self.cursor == span))
    }

    pub fn rewind(&mut self, offset: usize) -> Result<(), String> {
        if self.role != 0 {
            return Err("This phone is receiving the pad.".into());
        }
        if !self.sealed() {
            return Err("The Luarzinho is not ready.".into());
        }
        if offset > self.span() {
            return Err("That resume point is past the pad.".into());
        }
        self.cursor = offset;
        Ok(())
    }

    pub fn push(&mut self, offset: usize, data: &[u8]) -> Result<bool, String> {
        if self.role != 1 {
            return Err("This phone is sending the pad.".into());
        }
        let Some(end) = offset.checked_add(data.len()) else {
            return Err("That piece sits past the end of the pad.".into());
        };
        if end > self.span() {
            return Err("That piece sits past the end of the pad.".into());
        }
        if data.is_empty() {
            return Ok(self.ready());
        }
        if self.conflicts(offset, data) {
            return Err("A pad piece arrived changed. Start the meeting again.".into());
        }
        self.write_range(offset, data);
        self.cover(offset, end);
        Ok(self.ready())
    }

    pub fn hash(&self) -> Result<[u8; 32], String> {
        if !self.sealed() || (self.role == 1 && !self.ready()) {
            return Err("The Luarzinho is not ready.".into());
        }
        Ok(*blake3::hash(&self.pad).as_bytes())
    }

    pub fn commit(mut self) -> Result<Produced, String> {
        if !self.ready() {
            return Err("The Luarzinho is not ready.".into());
        }
        let header = std::mem::take(&mut self.header);
        let pad = std::mem::take(&mut self.pad);
        produced_from(&header, pad, self.conv)
    }

    fn header_len(&self) -> usize {
        if !self.header.is_empty() {
            return self.header.len();
        }
        if self.conv == [0u8; 16] { SECRETS_LEN } else { 64 }
    }

    pub fn span(&self) -> usize {
        self.header_len() + self.pad.len()
    }

    pub fn header_bytes(&self) -> usize {
        self.header_len()
    }

    fn sealed(&self) -> bool {
        self.generated == self.pad.len() && !self.header.is_empty() && !self.pad.is_empty()
    }

    fn produce(&mut self) -> Result<(), String> {
        if self.generated < self.pad.len() {
            let end = (self.generated + GEN).min(self.pad.len());
            fill_random(&mut self.pad[self.generated..end], &self.sensor, self.generated as u64)?;
            self.generated = end;
        }
        if self.generated == self.pad.len() && self.header.is_empty() {
            self.header = if self.conv == [0u8; 16] {
                let pair = Pair::generate(self.pad.clone())?;
                pack_secrets(&pair, &self.ours)
            } else {
                pack_extension(&self.conv, &self.pad)
            };
        }
        Ok(())
    }

    fn copy_range(&self, start: usize, end: usize) -> Vec<u8> {
        let mut out = vec![0u8; end - start];
        let head = self.header_len();
        if start < head {
            let n = (end.min(head) - start).min(out.len());
            let have = self.header.len().saturating_sub(start).min(n);
            if have > 0 {
                out[..have].copy_from_slice(&self.header[start..start + have]);
            }
        }
        if end > head {
            let from = start.max(head);
            let n = end - from;
            let at = from - head;
            out[from - start..from - start + n].copy_from_slice(&self.pad[at..at + n]);
        }
        out
    }

    fn write_range(&mut self, offset: usize, data: &[u8]) {
        let head = self.header_len();
        if self.header.len() < head {
            self.header.resize(head, 0);
        }
        let end = offset + data.len();
        if offset < head {
            let n = end.min(head) - offset;
            self.header[offset..offset + n].copy_from_slice(&data[..n]);
        }
        if end > head {
            let from = offset.max(head);
            let n = end - from;
            let at = from - head;
            self.pad[at..at + n].copy_from_slice(&data[from - offset..from - offset + n]);
        }
    }

    fn prefix(&self) -> usize {
        match self.got.first() {
            Some((0, end)) => *end,
            _ => 0,
        }
    }

    fn keep_pad_coverage(&mut self, head: usize, size: usize) {
        let end_pad = head + size;
        let kept: Vec<(usize, usize)> = self
            .got
            .iter()
            .filter_map(|&(start, end)| {
                let from = start.max(head);
                let to = end.min(end_pad);
                if from < to { Some((from, to)) } else { None }
            })
            .collect();
        self.got = kept;
        self.merge_ranges();
    }

    fn cover(&mut self, start: usize, end: usize) {
        self.got.push((start, end));
        self.merge_ranges();
    }

    fn merge_ranges(&mut self) {
        self.got.sort_unstable();
        let mut merged = Vec::new();
        for (start, end) in self.got.drain(..) {
            if let Some((_, last)) = merged.last_mut() {
                if start <= *last {
                    *last = (*last).max(end);
                    continue;
                }
            }
            merged.push((start, end));
        }
        self.got = merged;
    }

    fn conflicts(&self, offset: usize, data: &[u8]) -> bool {
        let end = offset + data.len();
        for &(start, stop) in &self.got {
            let left = offset.max(start);
            let right = end.min(stop);
            if left >= right {
                continue;
            }
            let have = self.copy_range(left, right);
            let from = left - offset;
            if data[from..from + have.len()] != have {
                return true;
            }
        }
        false
    }
}

fn fill_random(dst: &mut [u8], sensor: &[u8], at: u64) -> Result<(), String> {
    getrandom::getrandom(dst).map_err(|err| err.to_string())?;
    let mut hasher = blake3::Hasher::new();
    hasher.update(b"luar-sensor-v1");
    hasher.update(sensor);
    let mut extra = vec![0u8; dst.len()];
    let mut reader = hasher.finalize_xof();
    reader.set_position(at);
    reader.fill(&mut extra);
    for (cell, byte) in dst.iter_mut().zip(extra.iter()) {
        *cell ^= byte;
    }
    extra.zeroize();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_received_pad_matches_byte_for_byte() {
        let sensor = [7u8; 32];
        let mut left = NearMeet::open(256 * 1024, 0, &sensor, [0u8; 16], "Bea", "Ada", 0).unwrap();
        let mut right = NearMeet::open(256 * 1024, 1, &sensor, [0u8; 16], "Ada", "Bea", 0).unwrap();
        assert!(right.hash().is_err());
        let mut steps = 0;
        loop {
            let (offset, bytes, done) = left.pull().unwrap();
            steps += 1;
            if bytes.is_empty() {
                assert!(done);
                break;
            }
            if steps % 7 == 0 {
                continue;
            }
            assert!(right.push(offset, &bytes).is_ok());
            if done {
                break;
            }
            assert!(steps < 20_000, "the pad transfer did not finish");
        }
        assert!(!right.ready());
        left.rewind(0).unwrap();
        loop {
            let (offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                break;
            }
            right.push(offset, &bytes).unwrap();
            if done {
                break;
            }
        }
        assert_eq!(left.hash().unwrap(), right.hash().unwrap());
        let Produced::New(a) = left.commit().unwrap() else { panic!("new"); };
        let Produced::New(b) = right.commit().unwrap() else { panic!("new"); };
        assert_eq!(a.role_shower_pad, b.role_shower_pad);
        assert_eq!(a.conv, b.conv);
        assert_eq!(a.shower_write, b.shower_write);
        assert_eq!(a.peer_write, b.peer_write);
    }

    #[test]
    fn a_ready_pad_is_handed_over_in_large_pieces() {
        let mut left = NearMeet::open(256 * 1024, 0, b"sensor", [0u8; 16], "", "", 0).unwrap();
        let mut saw_piece = false;
        loop {
            let (_offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                assert!(done);
                break;
            }
            saw_piece = true;
            assert!(bytes.len() <= CHUNK);
            if !done {
                assert!(bytes.len() > 160, "a Bluetooth piece should not stay at the old 160-byte cap");
            }
            if done {
                break;
            }
        }
        assert!(saw_piece);
    }

    #[test]
    fn four_megabytes_are_ready_without_expanding_a_seed() {
        let started = std::time::Instant::now();
        let mut left = NearMeet::open(4 * 1024 * 1024, 0, b"sensor", [0u8; 16], "", "", 0).unwrap();
        let mut pieces = 0usize;
        loop {
            let (_offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                if done {
                    break;
                }
                continue;
            }
            pieces += 1;
            if done {
                break;
            }
        }
        assert!(pieces > 0);
        assert!(
            started.elapsed() < std::time::Duration::from_secs(5),
            "building a 4 MB pad took {:?}",
            started.elapsed()
        );
    }

    #[test]
    fn a_changed_piece_is_refused() {
        let mut left = NearMeet::open(256 * 1024, 0, b"sensor", [0u8; 16], "", "", 0).unwrap();
        let mut right = NearMeet::open(256 * 1024, 1, b"", [0u8; 16], "", "", 0).unwrap();
        let (offset, mut bytes, _) = left.pull().unwrap();
        right.push(offset, &bytes).unwrap();
        bytes[0] ^= 0xff;
        assert!(right.push(offset, &bytes).is_err());
    }

    #[test]
    fn enough_keeps_the_generated_prefix() {
        let sensor = [3u8; 32];
        let mut left = NearMeet::open(512 * 1024, 0, &sensor, [0u8; 16], "Bea", "Ada", 0).unwrap();
        let mut right = NearMeet::open(512 * 1024, 1, &sensor, [0u8; 16], "Ada", "Bea", 0).unwrap();
        let (_offset, bytes, _) = left.pull().unwrap();
        assert!(bytes.is_empty());
        assert_eq!(left.generated(), 256 * 1024);
        left.cut_to(256 * 1024).unwrap();
        right.cut_to(256 * 1024).unwrap();
        loop {
            let (offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                assert!(done);
                break;
            }
            right.push(offset, &bytes).unwrap();
            if done {
                break;
            }
        }
        assert_eq!(left.hash().unwrap(), right.hash().unwrap());
        let Produced::New(a) = left.commit().unwrap() else { panic!("new"); };
        assert_eq!(a.role_shower_pad.len(), 256 * 1024);
    }

    #[test]
    fn enough_can_shorten_a_sealed_pad() {
        let sensor = [5u8; 32];
        let mut left = NearMeet::open(512 * 1024, 0, &sensor, [0u8; 16], "Bea", "Ada", 0).unwrap();
        let mut right = NearMeet::open(512 * 1024, 1, &sensor, [0u8; 16], "Ada", "Bea", 0).unwrap();
        loop {
            let (_offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() && !done {
                continue;
            }
            if done {
                break;
            }
        }
        assert_eq!(left.generated(), 512 * 1024);
        left.cut_to(256 * 1024).unwrap();
        right.cut_to(256 * 1024).unwrap();
        loop {
            let (offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                assert!(done);
                break;
            }
            right.push(offset, &bytes).unwrap();
            if done {
                break;
            }
        }
        assert_eq!(left.hash().unwrap(), right.hash().unwrap());
        let Produced::New(a) = left.commit().unwrap() else { panic!("new"); };
        assert_eq!(a.role_shower_pad.len(), 256 * 1024);
    }

    #[test]
    fn enough_keeps_pad_bytes_the_other_phone_already_holds() {
        let sensor = [9u8; 32];
        let mut left = NearMeet::open(512 * 1024, 0, &sensor, [0u8; 16], "Bea", "Ada", 0).unwrap();
        let mut right = NearMeet::open(512 * 1024, 1, &sensor, [0u8; 16], "Ada", "Bea", 0).unwrap();
        loop {
            let (offset, bytes, done) = left.pull().unwrap();
            if bytes.is_empty() {
                continue;
            }
            right.push(offset, &bytes).unwrap();
            if right.held_pad() >= 256 * 1024 || done {
                break;
            }
        }
        assert!(right.held_pad() >= 256 * 1024);
        let prefix = left.pad[..256 * 1024].to_vec();
        assert_eq!(right.pad[..256 * 1024], prefix);
        left.cut_to(256 * 1024).unwrap();
        right.cut_to(256 * 1024).unwrap();
        assert_eq!(left.pad, prefix);
        assert_eq!(right.pad, prefix);
        assert_eq!(right.held_pad(), 256 * 1024);
        let head = left.header_bytes();
        let mut sent = 0usize;
        loop {
            let (_offset, bytes, done) = left.pull().unwrap();
            assert!(!done || bytes.is_empty());
            if bytes.is_empty() {
                break;
            }
            sent += bytes.len();
            right.push(_offset, &bytes).unwrap();
            if right.prefix() >= head {
                break;
            }
            assert!(sent <= CHUNK, "the new header should arrive in the first piece");
        }
        assert_eq!(right.held_pad(), 256 * 1024);
        assert_eq!(right.prefix(), head + 256 * 1024);
        left.rewind(right.prefix()).unwrap();
        let (_offset, bytes, done) = left.pull().unwrap();
        assert!(bytes.is_empty() && done);
        assert!(sent < 256 * 1024, "the kept pad must not cross the link again");
        assert_eq!(left.hash().unwrap(), right.hash().unwrap());
    }
}
