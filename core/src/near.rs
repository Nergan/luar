//! A Bluetooth meeting.
//!
//! Both phones mix the same seed from the two entropy values, then this side
//! fills the pad in 256 KB steps. One step is one command. The chat is written
//! only after the other phone's hash matches.

use crate::ceremony::{room_for, Produced};
use crate::chat::Pair;
use zeroize::Zeroize;

const CHUNK: usize = 256 * 1024;

pub struct NearMeet {
    seed: [u8; 32],
    pad: Vec<u8>,
    filled: usize,
    role: u8,
    conv: [u8; 16],
    peer: String,
    ours: String,
}

impl Drop for NearMeet {
    fn drop(&mut self) {
        self.seed.zeroize();
        self.pad.zeroize();
    }
}

impl NearMeet {
    pub fn open(
        size: u32,
        role: u8,
        mine: &[u8; 32],
        peer_entropy: &[u8; 32],
        conv: [u8; 16],
        peer: &str,
        ours: &str,
        free: u64,
    ) -> Result<Self, String> {
        if role > 1 {
            return Err("Unknown role.".into());
        }
        let size = room_for(size, free)?;
        Ok(Self {
            seed: near_seed(mine, peer_entropy, size, &conv),
            pad: vec![0u8; size as usize],
            filled: 0,
            role,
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

    /// Fills at most one chunk. Returns bytes filled, the full length, and whether it is done.
    pub fn step(&mut self) -> (usize, usize, bool) {
        if self.filled < self.pad.len() {
            let end = (self.filled + CHUNK).min(self.pad.len());
            let mut hasher = blake3::Hasher::new_derive_key("luar-near-pad-v1");
            hasher.update(&self.seed);
            let mut reader = hasher.finalize_xof();
            reader.set_position(self.filled as u64);
            reader.fill(&mut self.pad[self.filled..end]);
            self.filled = end;
        }
        (self.filled, self.pad.len(), self.filled == self.pad.len())
    }

    pub fn complete(&self) -> bool {
        self.filled == self.pad.len() && !self.pad.is_empty()
    }

    pub fn hash(&self) -> [u8; 32] {
        *blake3::hash(&self.pad).as_bytes()
    }

    pub fn commit(mut self) -> Result<Produced, String> {
        if !self.complete() {
            return Err("The Luarzinho is not ready.".into());
        }
        let pad = std::mem::take(&mut self.pad);
        if self.conv != [0u8; 16] {
            return Ok(Produced::Extension { conv: self.conv, bytes: pad });
        }
        Ok(Produced::New(pair_from(&self.seed, pad)))
    }
}

pub fn near_seed(mine: &[u8; 32], peer: &[u8; 32], size: u32, conv: &[u8; 16]) -> [u8; 32] {
    let (first, second) = if mine <= peer { (mine, peer) } else { (peer, mine) };
    let mut hasher = blake3::Hasher::new_derive_key("luar-near-seed-v1");
    hasher.update(first);
    hasher.update(second);
    hasher.update(&size.to_le_bytes());
    hasher.update(conv);
    *hasher.finalize().as_bytes()
}

fn pair_from(seed: &[u8; 32], pad: Vec<u8>) -> Pair {
    let mut hasher = blake3::Hasher::new_derive_key("luar-near-pair-v1");
    hasher.update(seed);
    let mut raw = [0u8; 176];
    hasher.finalize_xof().fill(&mut raw);
    Pair {
        role_shower_pad: pad,
        conv: raw[0..16].try_into().unwrap(),
        shower_box: raw[16..32].try_into().unwrap(),
        shower_read: raw[32..64].try_into().unwrap(),
        shower_write: raw[64..96].try_into().unwrap(),
        peer_box: raw[96..112].try_into().unwrap(),
        peer_read: raw[112..144].try_into().unwrap(),
        peer_write: raw[144..176].try_into().unwrap(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn swapped_entropy_builds_the_same_pad() {
        let mine = [1u8; 32];
        let peer = [2u8; 32];
        let mut left = NearMeet::open(256 * 1024, 0, &mine, &peer, [0u8; 16], "Bea", "Ada", 0).unwrap();
        let mut right = NearMeet::open(256 * 1024, 1, &peer, &mine, [0u8; 16], "Ada", "Bea", 0).unwrap();
        let (filled, total, done) = left.step();
        assert!(done);
        assert_eq!(filled, total);
        right.step();
        assert_eq!(left.hash(), right.hash());
        let Produced::New(a) = left.commit().unwrap() else { panic!("new"); };
        let Produced::New(b) = right.commit().unwrap() else { panic!("new"); };
        assert_eq!(a.conv, b.conv);
        assert_eq!(a.role_shower_pad, b.role_shower_pad);
        assert_eq!(a.shower_write, b.shower_write);
        assert_eq!(a.peer_write, b.peer_write);
    }
}
