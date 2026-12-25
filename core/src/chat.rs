//! One conversation and the bytes it is allowed to spend.
//!
//! Even blocks belong to the original shower, odd blocks to the receiver.
//! A send reads a contiguous stretch, seals it, then advances the cursor and
//! only afterwards is the envelope allowed onto the network. A dirty flag
//! left by a crash skips the rest of the open block so those bytes cannot
//! be used twice. Opening the chat also punches bytes the state already
//! counts as spent or erased, when the file still holds them.

use crate::disk;
use crate::proto::*;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use zeroize::Zeroize;

#[derive(Clone, Serialize, Deserialize)]
struct BlockState {
    owner: u8,
    send_at: u32,
    erased: Vec<(u32, u32)>,
}

#[derive(Clone, Serialize, Deserialize)]
struct Hist {
    id: String,
    dir: u8,
    kind: u8,
    text: String,
    media: String,
    #[serde(default)]
    photos: Vec<String>,
    #[serde(default)]
    parts: Vec<PartMeta>,
    at: u64,
    cost: u32,
    sent_after: u64,
}

#[derive(Clone, Serialize, Deserialize)]
struct Outgoing {
    id: String,
    kind: u8,
    text: String,
    media: String,
    #[serde(default)]
    photos: Vec<String>,
    #[serde(default)]
    parts: Vec<PartMeta>,
    wire: Vec<u8>,
    on_server: bool,
    seq: u64,
    cost: u32,
    sent_after: u64,
    #[serde(default)]
    digest: String,
    #[serde(default)]
    relay_until: u64,
    /// When an accepted copy may be sent again if the other phone has not opened it.
    #[serde(default)]
    retry_at: u64,
    #[serde(default)]
    delivered: bool,
    /// Why the last upload failed. Empty while the note is still a draft or already accepted.
    #[serde(default)]
    fail: String,
}

#[derive(Clone, Serialize, Deserialize)]
struct PartMeta {
    id: String,
    kind: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    secs: u16,
}

#[derive(Clone, Serialize, Deserialize)]
struct State {
    dirty: bool,
    role: u8,
    conv: String,
    name: String,
    #[serde(default)]
    announced: String,
    shower_box: String,
    shower_read: String,
    shower_write: String,
    peer_box: String,
    peer_read: String,
    peer_write: String,
    sent_bytes: u64,
    got_peer: u64,
    peer_saw: u64,
    last_seq: u64,
    registered: bool,
    blocks: Vec<BlockState>,
    history: Vec<Hist>,
    outbox: Vec<Outgoing>,
    seen: Vec<String>,
    garbage: u32,
    warning: String,
    spent_days: Vec<(u32, u32)>,
    read_upto: usize,
    asked_gift: bool,
    gift_nudge: bool,
    bs: u32,
    #[serde(default)]
    peer_online: bool,
    /// Message ids removed for both phones. A late copy of one of these is not shown again.
    #[serde(default)]
    tomb: Vec<String>,
    /// How much of the other phone's pad this phone has already told them it opened.
    #[serde(default)]
    saw_sent: u64,
    /// This phone asked to delete the chat. It stays hidden here until the mailbox has been told.
    #[serde(default)]
    closing: bool,
    /// The other phone deleted the chat. This copy stays until someone here opens it and leaves.
    #[serde(default)]
    peer_gone: bool,
    /// The other phone has stamped the mailbox recently enough to accept another copy.
    #[serde(default)]
    peer_relay: bool,
    /// Envelope seqs already saved here, still waiting for the next poll to ack them.
    #[serde(default)]
    pending_ack: Vec<u64>,
    /// Receipt digests already applied here, forgotten on the next poll.
    #[serde(default)]
    pending_forget: Vec<String>,
    /// Peer already consumed our pad up to here, but this phone had not saved that yet.
    /// Open finishes the skip before any new note can reuse those bytes.
    #[serde(default)]
    skip_until: u64,
    /// When this phone first wrote the chat. Zero on chats saved before this field.
    #[serde(default)]
    born: u64,
    /// The other phone's nick from the meeting or a later rename. The chat title can differ.
    #[serde(default)]
    peer: String,
    /// Unused pad right after the chat opened or after luarzinho was added. The bar treats this as full.
    #[serde(default)]
    bar_base: u64,
}

pub struct Chat {
    dir: PathBuf,
    key: [u8; 32],
    pad: Vec<u8>,
    state: State,
}

#[derive(Clone, Debug)]
pub struct Sent {
    pub wire: Vec<u8>,
    pub cost: u32,
    pub ranges: Vec<Range>,
}

pub struct Pair {
    pub role_shower_pad: Vec<u8>,
    pub conv: [u8; 16],
    pub shower_box: [u8; 16],
    pub shower_read: [u8; 32],
    pub shower_write: [u8; 32],
    pub peer_box: [u8; 16],
    pub peer_read: [u8; 32],
    pub peer_write: [u8; 32],
}

impl Pair {
    pub fn generate(pad: Vec<u8>) -> Result<Self, String> {
        Ok(Self {
            role_shower_pad: pad,
            conv: random_array()?,
            shower_box: random_array()?,
            shower_read: random_array()?,
            shower_write: random_array()?,
            peer_box: random_array()?,
            peer_read: random_array()?,
            peer_write: random_array()?,
        })
    }
}

fn mark_erased(iv: &mut Vec<(u32, u32)>, start: u32, len: u32) {
    iv.push((start, start + len));
    iv.sort_unstable();
    let mut merged = Vec::new();
    for (start, end) in iv.drain(..) {
        if let Some((_, last_end)) = merged.last_mut() {
            if start <= *last_end {
                *last_end = (*last_end).max(end);
                continue;
            }
        }
        merged.push((start, end));
    }
    *iv = merged;
}

fn overlaps(iv: &[(u32, u32)], start: u32, len: u32) -> bool {
    let end = start + len;
    iv.iter().any(|&(s, e)| start < e && s < end)
}

/// Bytes this state has already committed: the spent prefix and erased ranges.
fn committed_intervals(block: &BlockState, bs: u32) -> Vec<(u32, u32)> {
    let mut iv = block.erased.clone();
    if block.send_at > 0 {
        iv.push((0, block.send_at.min(bs)));
    }
    iv.retain(|(start, end)| *start < *end && *start < bs);
    for (_, end) in iv.iter_mut() {
        *end = (*end).min(bs);
    }
    iv.sort_unstable();
    let mut merged = Vec::new();
    for (start, end) in iv {
        if let Some((_, last_end)) = merged.last_mut() {
            if start <= *last_end {
                *last_end = (*last_end).max(end);
                continue;
            }
        }
        merged.push((start, end));
    }
    merged
}

fn hex_id(bytes: &[u8]) -> String {
    hex::encode(bytes)
}

fn stored_bs(bs: u32) -> u32 {
    if bs == 0 { BLOCK } else { bs }
}

fn unused_in(block: &BlockState, bs: u32) -> u64 {
    let used: u64 = committed_intervals(block, bs).iter().map(|(start, end)| u64::from(end - start)).sum();
    u64::from(bs).saturating_sub(used)
}

fn unused_pad(state: &State) -> u64 {
    let bs = stored_bs(state.bs);
    state.blocks.iter().map(|block| unused_in(block, bs)).sum()
}

/// A slow or busy mailbox is still trying. Only a real refusal is "not delivered".
fn transient_failure(message: &str) -> bool {
    message.contains("cannot reach")
        || message.contains("is busy")
        || message.contains("Too many tries")
        || message.contains("answered 5")
}

fn note_status(state: &State, item: &Hist) -> &'static str {
    if item.dir == 1 {
        return "in";
    }
    let seen = item.sent_after > 0 && state.peer_saw >= item.sent_after;
    if seen {
        return "read";
    }
    let Some(out) = state.outbox.iter().find(|out| out.id == item.id) else {
        return "sent";
    };
    if out.delivered {
        return "sent";
    }
    if !out.on_server && !out.fail.is_empty() && !transient_failure(&out.fail) {
        return "error";
    }
    if out.on_server {
        return "mailbox";
    }
    "sending"
}

fn preview_cost(state: &State) -> u32 {
    let Some(item) = state.history.iter().rev().find(|item| item.kind != KIND_SERVICE) else {
        return 0;
    };
    if item.dir != 0 {
        return 0;
    }
    item.cost
}

fn preview_status(state: &State) -> &'static str {
    let Some(item) = state.history.iter().rev().find(|item| item.kind != KIND_SERVICE) else {
        return "";
    };
    if item.dir != 0 {
        return "";
    }
    note_status(state, item)
}

impl Chat {
    pub fn create(dir: &Path, key: &[u8; 32], role: u8, pair: &Pair) -> Result<Self, String> {
        Self::create_sized(dir, key, role, pair, BLOCK)
    }

    pub fn create_sized(dir: &Path, key: &[u8; 32], role: u8, pair: &Pair, bs: u32) -> Result<Self, String> {
        if bs == 0 || pair.role_shower_pad.len() % bs as usize != 0 || pair.role_shower_pad.is_empty() {
            return Err("Luarzinho length must be a whole number of blocks.".into());
        }
        if role > 1 {
            return Err("Unknown role.".into());
        }
        let blocks = pair.role_shower_pad.len() / bs as usize;
        if blocks < 2 || blocks % 2 != 0 {
            return Err("Both people need at least one block.".into());
        }
        std::fs::create_dir_all(dir).map_err(|err| err.to_string())?;
        disk::write_pad(&dir.join("pad.bin"), key, &pair.role_shower_pad)?;
        let state = State {
            dirty: false,
            role,
            conv: hex_id(&pair.conv),
            name: "In person".into(),
            announced: String::new(),
            shower_box: hex_id(&pair.shower_box),
            shower_read: hex_id(&pair.shower_read),
            shower_write: hex_id(&pair.shower_write),
            peer_box: hex_id(&pair.peer_box),
            peer_read: hex_id(&pair.peer_read),
            peer_write: hex_id(&pair.peer_write),
            sent_bytes: 0,
            got_peer: 0,
            peer_saw: 0,
            last_seq: 0,
            registered: false,
            blocks: (0..blocks)
                .map(|i| BlockState { owner: (i % 2) as u8, send_at: 0, erased: Vec::new() })
                .collect(),
            history: Vec::new(),
            outbox: Vec::new(),
            seen: Vec::new(),
            garbage: 0,
            warning: String::new(),
            spent_days: Vec::new(),
            read_upto: 0,
            asked_gift: false,
            gift_nudge: false,
            bs,
            peer_online: false,
            tomb: Vec::new(),
            saw_sent: 0,
            closing: false,
            peer_gone: false,
            peer_relay: false,
            pending_ack: Vec::new(),
            pending_forget: Vec::new(),
            skip_until: 0,
            born: now_secs(),
            peer: String::new(),
            bar_base: pair.role_shower_pad.len() as u64,
        };
        let chat = Chat { dir: dir.to_path_buf(), key: *key, pad: pair.role_shower_pad.clone(), state };
        chat.save_state()?;
        Ok(chat)
    }

    pub fn peek(dir: &Path, key: &[u8; 32]) -> Result<serde_json::Value, String> {
        let packed = disk::read_file(&dir.join("state.bin"))?;
        let plain = disk::open_sealed(key, &packed)?;
        let state: State = serde_json::from_slice(&plain).map_err(|err| err.to_string())?;
        let shown = state.history.iter().rev().find(|item| item.kind != KIND_SERVICE);
        let preview = match shown {
            Some(item) if item.kind == KIND_IMAGE || item.kind == KIND_BUNDLE => {
                bundle_preview(&item.text, &item.parts, item.kind)
            }
            Some(item) if item.kind == KIND_STICKER => format!("Sticker {}", item.text),
            Some(item) => item.text.clone(),
            None => String::new(),
        };
        let last = state.history.last();
        let bs = stored_bs(state.bs);
        let mine: u64 = {
            let reserve = state.blocks.iter().enumerate().rev().find(|(_, block)| block.owner == state.role).map(|(i, _)| i);
            state.blocks.iter().enumerate().filter(|(i, block)| block.owner == state.role && Some(*i) != reserve).map(|(_, block)| (bs - block.send_at.min(bs)) as u64).sum::<u64>()
                + reserve.map(|i| (bs - state.blocks[i].send_at.min(bs)) as u64).unwrap_or(0)
        };
        let left = unused_pad(&state);
        let cap = state.blocks.len() as u64 * u64::from(bs);
        Ok(json!({
            "conv": state.conv,
            "name": state.name,
            "peer": if state.peer.is_empty() { state.name.clone() } else { state.peer.clone() },
            "preview": preview,
            "preview_status": preview_status(&state),
            "preview_cost": preview_cost(&state),
            "closing": state.closing,
            "peer_gone": state.peer_gone,
            "born": chat_born(&state),
            "left": left,
            "send_left": mine,
            "cap": cap,
            "bar_base": if state.bar_base == 0 { cap } else { state.bar_base },
            "unit": 1,
            "notes": left,
            "unread": state.history.len().saturating_sub(state.read_upto),
            "warning": state.warning,
            "peer_online": state.peer_online,
            "at": last.map(|item| item.at).unwrap_or(0),
        }))
    }

    pub fn open(dir: &Path, key: &[u8; 32]) -> Result<Self, String> {
        let packed = disk::read_file(&dir.join("state.bin"))?;
        let plain = disk::open_sealed(key, &packed)?;
        let mut state: State = serde_json::from_slice(&plain).map_err(|err| err.to_string())?;
        let bs = if state.bs == 0 { BLOCK } else { state.bs };
        let (pad, legacy) = disk::read_pad(&dir.join("pad.bin"), key, bs as usize)?;
        let mut repaired = false;
        if state.bs == 0 {
            state.bs = BLOCK;
            repaired = true;
        }
        if state.blocks.is_empty() && !pad.is_empty() && pad.len() % BLOCK as usize == 0 {
            let blocks = pad.len() / BLOCK as usize;
            if blocks >= 2 && blocks % 2 == 0 {
                state.blocks = (0..blocks).map(|i| BlockState { owner: (i % 2) as u8, send_at: 0, erased: Vec::new() }).collect();
                state.bs = BLOCK;
                repaired = true;
            }
        }
        let mut chat = Chat { dir: dir.to_path_buf(), key: *key, pad, state };
        if repaired {
            chat.save_state()?;
        }
        if chat.pad.len() != chat.state.blocks.len() * chat.bs() as usize {
            return Err("The Luarzinho file does not match its blocks.".into());
        }
        let mut spans = Vec::new();
        if chat.state.dirty {
            spans.extend(chat.burn_active_tail());
            chat.state.dirty = false;
            chat.state.warning = "Luar closed while a note was being sealed. The rest of that block was skipped so it cannot be used twice.".into();
            chat.save_state()?;
        }
        spans.extend(chat.nonzero_committed_spans());
        if !spans.is_empty() {
            for (offset, len) in &spans {
                let start = *offset as usize;
                let end = start + *len;
                if end <= chat.pad.len() {
                    chat.pad[start..end].fill(0);
                }
            }
        }
        if !spans.is_empty() || legacy {
            chat.store_pad()?;
        }
        chat.catch_up()?;
        Ok(chat)
    }

    /// One pass over bytes this state already spent or erased. The unused tail stays.
    fn nonzero_committed_spans(&self) -> Vec<(u64, usize)> {
        let bs = self.bs();
        let width = bs as usize;
        let mut spans = Vec::new();
        for (index, block) in self.state.blocks.iter().enumerate() {
            let base = index * width;
            for (start, end) in committed_intervals(block, bs) {
                let mut i = start as usize;
                let stop = end as usize;
                while i < stop {
                    if self.pad.get(base + i).copied().unwrap_or(0) != 0 {
                        let run = i;
                        i += 1;
                        while i < stop && self.pad.get(base + i).copied().unwrap_or(0) != 0 {
                            i += 1;
                        }
                        spans.push(((base + run) as u64, i - run));
                    } else {
                        i += 1;
                    }
                }
            }
        }
        spans
    }

    fn bs(&self) -> u32 {
        stored_bs(self.state.bs)
    }

    fn save_state(&self) -> Result<(), String> {
        let plain = serde_json::to_vec(&self.state).map_err(|err| err.to_string())?;
        let sealed = disk::seal(&self.key, &plain)?;
        disk::write_atomic(&self.dir.join("state.bin"), &sealed)
    }

    fn store_pad(&self) -> Result<(), String> {
        disk::write_pad(&self.dir.join("pad.bin"), &self.key, &self.pad)
    }

    pub fn conv(&self) -> &str {
        &self.state.conv
    }

    pub fn role(&self) -> u8 {
        self.state.role
    }

    pub fn warning(&self) -> &str {
        &self.state.warning
    }

    pub fn set_name(&mut self, name: &str) -> Result<(), String> {
        let trimmed = clean_nick(name)?;
        if trimmed.is_empty() {
            return Err("Use a name of 1 to 40 characters.".into());
        }
        self.state.name = trimmed;
        self.save_state()
    }

    pub fn set_peer(&mut self, name: &str) -> Result<(), String> {
        let trimmed = clean_nick(name)?;
        if trimmed.is_empty() {
            return Ok(());
        }
        self.state.peer = trimmed;
        self.save_state()
    }

    pub fn set_announced(&mut self, nick: &str) -> Result<(), String> {
        self.state.announced = clean_nick(nick)?;
        self.save_state()
    }

    pub fn mark_read(&mut self) -> Result<(), String> {
        let len = self.state.history.len();
        if self.state.read_upto == len {
            return Ok(());
        }
        self.state.read_upto = len;
        self.save_state()
    }

    /// The cursor to tell the other phone, once this chat has been opened.
    /// Nothing is published for notes that are still sitting in the list.
    pub fn saw_to_publish(&self) -> Option<u64> {
        if self.state.read_upto < self.state.history.len() {
            return None;
        }
        let cursor = self.state.got_peer;
        if self.state.saw_sent >= cursor {
            return None;
        }
        Some(cursor)
    }

    pub fn mark_saw_published(&mut self, cursor: u64) -> Result<(), String> {
        if cursor <= self.state.saw_sent {
            return Ok(());
        }
        self.state.saw_sent = cursor;
        self.save_state()
    }

    pub fn raise_peer_saw(&mut self, cursor: u64) -> Result<(), String> {
        if cursor <= self.state.peer_saw {
            return Ok(());
        }
        self.state.peer_saw = cursor;
        self.save_state()
    }

    fn reserve_index(&self, owner: u8) -> Option<usize> {
        self.state.blocks.iter().enumerate().rev().find(|(_, block)| block.owner == owner).map(|(i, _)| i)
    }

    fn active_index(&self) -> Option<usize> {
        let bs = self.bs();
        self.state
            .blocks
            .iter()
            .enumerate()
            .find(|(_, block)| block.owner == self.state.role && block.send_at < bs)
            .map(|(i, _)| i)
    }

    fn remaining_of(&self, owner: u8, media: bool) -> u64 {
        let reserve = self.reserve_index(owner);
        let bs = self.bs();
        self.state
            .blocks
            .iter()
            .enumerate()
            .filter(|(i, block)| block.owner == owner && !(media && Some(*i) == reserve))
            .map(|(_, block)| (bs - block.send_at.min(bs)) as u64)
            .sum()
    }

    pub fn preview_as(&self, kind: u8, body_len: usize, nick: &str) -> serde_json::Value {
        if kind_limit(kind) == 0 || body_len > kind_limit(kind) {
            return json!({"ok": false, "error": "This note is too large for one send."});
        }
        let nick = clean_nick(nick).unwrap_or_default();
        let rename = kind != KIND_SERVICE && !nick.is_empty() && nick != self.state.announced;
        let mut cost = cost_of(body_len);
        if rename {
            cost = cost.saturating_add(cost_of(format!("nick:{nick}").len()));
        }
        let mine = self.remaining_of(self.state.role, false);
        let media_left = self.remaining_of(self.state.role, true);
        let pool = if allows_reserve(kind) { mine } else { media_left };
        let ok = pool >= cost as u64;
        let percent = if mine == 0 { 100 } else { ((cost as u64) * 100 / mine).max(if cost > 0 { 1 } else { 0 }) };
        json!({
            "ok": ok,
            "cost": cost,
            "percent": percent,
            "rename": rename,
            "left": mine,
            "media_left": media_left,
            "error": if ok { "" } else if kind == KIND_IMAGE || kind == KIND_BUNDLE {
                "not enough luarzinho for these attachments. send smaller ones, or meet again and add more."
            } else {
                "not enough luarzinho for this note. meet again and add more."
            }
        })
    }

    fn allocate(&self, need: u32, allow_reserve: bool) -> Result<Vec<Range>, String> {
        let bs = self.bs();
        let reserve = self.reserve_index(self.state.role);
        let mut left = need;
        let mut cursor: Vec<u32> = self.state.blocks.iter().map(|block| block.send_at).collect();
        let mut out = Vec::new();
        for (i, block) in self.state.blocks.iter().enumerate() {
            if block.owner != self.state.role || (!allow_reserve && Some(i) == reserve) || cursor[i] >= bs {
                continue;
            }
            let take = (bs - cursor[i]).min(left);
            if take == 0 {
                continue;
            }
            out.push(Range { block: i as u32, start: cursor[i], len: take });
            cursor[i] += take;
            left -= take;
            if left == 0 {
                return Ok(out);
            }
        }
        Err(if allow_reserve {
            "Not enough Luarzinho for this note. Meet again and add more.".into()
        } else {
            "Not enough Luarzinho outside the text reserve. Send a smaller photo, or meet again.".into()
        })
    }

    fn read_ranges(&self, ranges: &[Range]) -> Result<Vec<u8>, String> {
        let bs = self.bs() as usize;
        let mut out = Vec::new();
        for range in ranges {
            let end = range.start as usize + range.len as usize;
            if end > bs {
                return Err("A note pointed past the end of a block.".into());
            }
            let offset = range.block as usize * bs + range.start as usize;
            let last = offset + range.len as usize;
            if last > self.pad.len() {
                return Err("A note pointed past the Luarzinho file.".into());
            }
            out.extend_from_slice(&self.pad[offset..last]);
        }
        Ok(out)
    }

    fn commit_and_zero(&mut self, ranges: &[Range]) -> Vec<(u64, usize)> {
        let bs = self.bs() as usize;
        let mut spans = Vec::new();
        for range in ranges {
            let block = &mut self.state.blocks[range.block as usize];
            block.send_at = range.start + range.len;
            self.state.sent_bytes += range.len as u64;
            let offset = range.block as usize * bs + range.start as usize;
            self.pad[offset..offset + range.len as usize].fill(0);
            spans.push((offset as u64, range.len as usize));
        }
        spans
    }

    /// Skip the unused tail of the open block. Returns file spans to overwrite.
    fn burn_active_tail(&mut self) -> Vec<(u64, usize)> {
        let Some(index) = self.active_index() else {
            return Vec::new();
        };
        let bs = self.bs();
        let start = self.state.blocks[index].send_at;
        if start >= bs {
            return Vec::new();
        }
        let len = bs - start;
        let range = Range { block: index as u32, start, len };
        self.commit_and_zero(&[range])
    }

    fn remember_spend(&mut self, cost: u32) {
        let day = today();
        if let Some((found, total)) = self.state.spent_days.iter_mut().find(|(d, _)| *d == day) {
            let _ = found;
            *total += cost;
        } else {
            self.state.spent_days.push((day, cost));
        }
        if self.state.spent_days.len() > 14 {
            let drain = self.state.spent_days.len() - 14;
            self.state.spent_days.drain(0..drain);
        }
    }

    pub fn send(&mut self, kind: u8, body: &[u8]) -> Result<Sent, String> {
        self.deliver(kind, body)
    }

    /// A changed name goes out as its own sealed note, then the message.
    /// The returned cost is both. The wire is the message the person wrote.
    pub fn send_as(&mut self, kind: u8, body: &[u8], nick: &str) -> Result<Sent, String> {
        let nick = clean_nick(nick)?;
        let mut extra = 0u32;
        if kind != KIND_SERVICE && !nick.is_empty() && nick != self.state.announced {
            let sent = self.deliver(KIND_SERVICE, format!("nick:{nick}").as_bytes())?;
            extra = sent.cost;
            self.state.announced = nick;
            self.save_state()?;
        }
        let sent = self.deliver(kind, body)?;
        Ok(Sent { wire: sent.wire, cost: sent.cost.saturating_add(extra), ranges: sent.ranges })
    }

    fn deliver(&mut self, kind: u8, body: &[u8]) -> Result<Sent, String> {
        if kind_limit(kind) == 0 || body.len() > kind_limit(kind) || !mail_fits_body(body.len()) {
            return Err("This note is too large for one send.".into());
        }
        if kind != KIND_IMAGE && kind != KIND_BUNDLE && std::str::from_utf8(body).is_err() {
            return Err("Text notes have to be UTF-8.".into());
        }
        if kind == KIND_BUNDLE {
            decode_bundle(body)?;
        }
        let plain_len = padded_plain_len(body.len());
        let need = 32 + plain_len as u32;
        let ranges = self.allocate(need, allows_reserve(kind))?;
        let material = self.read_ranges(&ranges)?;
        let id: [u8; 16] = random_array()?;
        let plain = encode_plain(&id, kind, self.state.got_peer, body);
        let wire = seal(&material, &ranges, &plain)?;
        let cost = need;

        self.state.dirty = true;
        self.save_state()?;

        self.commit_and_zero(&ranges);
        let sent_after = self.state.sent_bytes;
        let id_hex = hex_id(&id);
        let (text, media, photos, parts) = if kind == KIND_IMAGE {
            let media = id_hex.clone();
            disk::write_atomic(&self.dir.join("media").join(format!("{media}.bin")), &disk::seal(&self.key, body)?)?;
            (String::new(), media, Vec::new(), Vec::new())
        } else if kind == KIND_BUNDLE {
            let (text, photos, parts) = self.store_bundle(&id_hex, body)?;
            (text, String::new(), photos, parts)
        } else {
            (String::from_utf8(body.to_vec()).unwrap_or_default(), String::new(), Vec::new(), Vec::new())
        };
        self.state.outbox.push(Outgoing {
            id: id_hex.clone(),
            kind,
            text: text.clone(),
            media: media.clone(),
            photos: photos.clone(),
            parts: parts.clone(),
            wire: wire.clone(),
            on_server: false,
            seq: 0,
            cost,
            sent_after,
            digest: hex_id(blake3::hash(&wire).as_bytes()),
            relay_until: 0,
            retry_at: 0,
            delivered: false,
            fail: String::new(),
        });
        self.state.history.push(Hist {
            id: id_hex,
            dir: 0,
            kind,
            text,
            media,
            photos,
            parts,
            at: now_secs(),
            cost,
            sent_after,
        });
        self.remember_spend(cost);
        self.state.dirty = false;
        self.save_state()?;
        self.store_pad()?;

        if kind != KIND_SERVICE {
            let _ = self.maybe_nudge();
        }
        Ok(Sent { wire, cost, ranges })
    }

    fn maybe_nudge(&mut self) -> Result<(), String> {
        if self.state.asked_gift {
            return Ok(());
        }
        let mine = self.remaining_of(self.state.role, false);
        let peer = self.remaining_of(1 - self.state.role, false);
        if mine < self.bs() as u64 * 2 && peer > mine.saturating_mul(2) && mine > cost_of(9) as u64 {
            self.state.asked_gift = true;
            self.send(KIND_SERVICE, b"need-gift")?;
        }
        Ok(())
    }

    pub fn gift_block(&mut self) -> Result<Sent, String> {
        let reserve = self.reserve_index(self.state.role);
        let spare = self.state.blocks.iter().enumerate().find(|(i, block)| {
            block.owner == self.state.role && block.send_at == 0 && block.erased.is_empty() && Some(*i) != reserve
        });
        let Some((index, _)) = spare else {
            return Err("There is no untouched block to give. The last block stays reserved for text.".into());
        };
        self.state.dirty = true;
        self.save_state()?;
        self.state.blocks[index].owner = 1 - self.state.role;
        self.state.dirty = false;
        self.state.gift_nudge = false;
        self.save_state()?;
        match self.send(KIND_SERVICE, format!("gift:{index}").as_bytes()) {
            Ok(sent) => Ok(sent),
            Err(err) => {
                self.state.blocks[index].owner = self.state.role;
                self.save_state()?;
                Err(err)
            }
        }
    }

    pub fn accept(&mut self, wire: &[u8]) -> Result<&'static str, String> {
        let digest = hex_id(blake3::hash(wire).as_bytes());
        if self.state.seen.iter().any(|item| item == &digest) {
            return Ok("dup");
        }
        let header_ranges = peek_ranges(wire)?;
        if header_ranges.iter().any(|range| self.range_overlaps(range)) {
            self.state.garbage = self.state.garbage.saturating_add(1);
            self.push_seen(digest);
            if self.state.garbage >= 3 {
                self.state.warning = "Some envelopes were discarded because those bytes were already used. The chat stays open.".into();
            }
            self.save_state()?;
            return Ok("garbage");
        }
        let opened = match open_wire(|ranges| self.read_ranges(ranges), wire) {
            Ok(opened) => opened,
            Err(err) => {
                if err.contains("tag") {
                    self.state.garbage = self.state.garbage.saturating_add(1);
                    if self.state.garbage >= 3 {
                        self.state.warning = "Some envelopes failed their one-time tag and were ignored.".into();
                    }
                    self.push_seen(digest);
                    self.save_state()?;
                    return Ok("bad-tag");
                }
                return Err(err);
            }
        };
        if opened.ack_got > self.state.sent_bytes {
            self.rollback(opened.ack_got)?;
        }
        self.state.peer_saw = self.state.peer_saw.max(opened.ack_got);
        self.erase_ranges(&opened.ranges);
        self.state.got_peer += opened.ranges.iter().map(|range| range.len as u64).sum::<u64>();
        let id_hex = hex_id(&opened.id);
        let hidden = self.state.tomb.iter().any(|item| item == &id_hex) || self.state.history.iter().any(|item| item.id == id_hex);
        let (text, media, photos, parts) = if hidden {
            (String::new(), String::new(), Vec::new(), Vec::new())
        } else if opened.kind == KIND_IMAGE {
            disk::write_atomic(
                &self.dir.join("media").join(format!("{id_hex}.bin")),
                &disk::seal(&self.key, &opened.body)?,
            )?;
            (String::new(), id_hex.clone(), Vec::new(), Vec::new())
        } else if opened.kind == KIND_BUNDLE {
            let (text, photos, parts) = self.store_bundle(&id_hex, &opened.body)?;
            (text, String::new(), photos, parts)
        } else {
            let text = String::from_utf8(opened.body.clone()).unwrap_or_default();
            if text.starts_with("gift:") {
                self.apply_gift(text.trim_start_matches("gift:"));
            }
            if let Some(raw) = text.strip_prefix("nick:") {
                if let Ok(name) = clean_nick(raw) {
                    if !name.is_empty() {
                        self.state.name = name.clone();
                        self.state.peer = name;
                    }
                }
            }
            if text == "need-gift" {
                self.state.gift_nudge = true;
            }
            (text, String::new(), Vec::new(), Vec::new())
        };
        if !hidden {
            let drop_ids = text.strip_prefix("drop:").map(|list| {
                list.split(',').map(|part| part.trim().to_string()).filter(|part| !part.is_empty()).collect::<Vec<_>>()
            });
            if let Some(ids) = drop_ids {
                self.remove_ids(&ids)?;
            }
            self.state.history.push(Hist {
                id: id_hex,
                dir: 1,
                kind: opened.kind,
                text,
                media,
                photos,
                parts,
                at: now_secs(),
                cost: opened.ranges.iter().map(|range| range.len).sum(),
                sent_after: 0,
            });
        }
        self.push_seen(digest);
        self.save_state()?;
        self.store_pad()?;
        Ok("ok")
    }

    fn push_seen(&mut self, digest: String) {
        self.state.seen.push(digest);
        if self.state.seen.len() > 1024 {
            let extra = self.state.seen.len() - 1024;
            self.state.seen.drain(0..extra);
        }
    }

    fn range_overlaps(&self, range: &Range) -> bool {
        let Some(block) = self.state.blocks.get(range.block as usize) else {
            return true;
        };
        overlaps(&block.erased, range.start, range.len)
    }

    fn erase_ranges(&mut self, ranges: &[Range]) -> Vec<(u64, usize)> {
        let bs = self.bs() as usize;
        let mut spans = Vec::new();
        for range in ranges {
            let block = &mut self.state.blocks[range.block as usize];
            mark_erased(&mut block.erased, range.start, range.len);
            let offset = range.block as usize * bs + range.start as usize;
            self.pad[offset..offset + range.len as usize].fill(0);
            spans.push((offset as u64, range.len as usize));
        }
        spans
    }

    fn apply_gift(&mut self, list: &str) {
        for part in list.split(',') {
            let Ok(index) = part.trim().parse::<usize>() else { continue };
            let Some(block) = self.state.blocks.get_mut(index) else { continue };
            if block.owner != self.state.role && block.send_at == 0 && block.erased.is_empty() {
                block.owner = self.state.role;
            }
        }
        self.state.gift_nudge = false;
    }

    fn rollback(&mut self, ack_got: u64) -> Result<(), String> {
        if ack_got > self.state.skip_until {
            self.state.skip_until = ack_got;
            self.save_state()?;
        }
        self.catch_up()
    }

    /// Finish a skip that was saved before the bytes were burned. A crash in
    /// between opens here and still refuses to spend those bytes again.
    fn catch_up(&mut self) -> Result<(), String> {
        let target = self.state.skip_until;
        if target == 0 {
            return Ok(());
        }
        if target > self.state.sent_bytes {
            let mut left = target - self.state.sent_bytes;
            while left > 0 {
                let Some(index) = self.active_index() else { break };
                let room = (self.bs() - self.state.blocks[index].send_at) as u64;
                let take = room.min(left);
                let start = self.state.blocks[index].send_at;
                let range = Range { block: index as u32, start, len: take as u32 };
                self.commit_and_zero(&[range]);
                left -= take;
            }
            self.state.warning = "This phone was behind the other one, so the overlapping Luarzinho was skipped. Unsent notes were sealed again.".into();
            self.save_state()?;
            self.store_pad()?;
        }
        self.reseal_behind()?;
        self.state.skip_until = 0;
        self.save_state()?;
        Ok(())
    }

    fn reseal_behind(&mut self) -> Result<(), String> {
        let limit = self.state.skip_until;
        let pending: Vec<Outgoing> = self
            .state
            .outbox
            .iter()
            .filter(|item| !item.on_server && item.sent_after <= limit)
            .cloned()
            .collect();
        for item in pending {
            let twin = self.state.outbox.iter().any(|row| row.id != item.id && row.kind == item.kind && row.text == item.text && row.on_server);
            self.state.outbox.retain(|row| row.id != item.id);
            self.state.history.retain(|row| row.id != item.id);
            if twin {
                continue;
            }
            let body = if item.kind == KIND_IMAGE {
                let packed = disk::read_file(&self.dir.join("media").join(format!("{}.bin", item.media)))?;
                disk::open_sealed(&self.key, &packed)?
            } else if item.kind == KIND_BUNDLE {
                self.bundle_body(&item)?
            } else {
                item.text.into_bytes()
            };
            if self.send(item.kind, &body).is_err() {
                self.state.warning = "This phone was behind, and there is not enough Luarzinho left to seal the unsent notes again.".into();
                self.save_state()?;
            }
        }
        Ok(())
    }

    pub fn set_peer_online(&mut self, online: bool) -> Result<(), String> {
        if self.state.peer_online == online {
            return Ok(());
        }
        self.state.peer_online = online;
        self.save_state()
    }

    /// Remove these notes here and seal one service note so the other phone removes them too.
    pub fn drop_notes(&mut self, ids: &[String]) -> Result<(), String> {
        let known: Vec<String> = ids
            .iter()
            .filter(|id| {
                self.state.history.iter().any(|item| item.id == **id && item.kind != KIND_SERVICE)
                    || self.state.outbox.iter().any(|item| item.id == **id && item.kind != KIND_SERVICE)
            })
            .take(40)
            .cloned()
            .collect();
        if known.is_empty() {
            return Ok(());
        }
        let mut body = String::from("drop:");
        let mut listed = Vec::new();
        for id in &known {
            let extra = if listed.is_empty() { id.len() } else { id.len() + 1 };
            if body.len() + extra > 1100 {
                break;
            }
            if !listed.is_empty() {
                body.push(',');
            }
            body.push_str(id);
            listed.push(id.clone());
        }
        self.deliver(KIND_SERVICE, body.as_bytes())?;
        self.remove_ids(&listed)
    }

    fn remove_ids(&mut self, ids: &[String]) -> Result<(), String> {
        if ids.is_empty() {
            return Ok(());
        }
        let set: HashSet<&str> = ids.iter().map(|id| id.as_str()).collect();
        self.state.history.retain(|item| !set.contains(item.id.as_str()));
        self.state.outbox.retain(|item| !set.contains(item.id.as_str()));
        for id in ids {
            if !self.state.tomb.iter().any(|item| item == id) {
                self.state.tomb.push(id.clone());
            }
            self.forget_media(id);
        }
        if self.state.tomb.len() > 4000 {
            let extra = self.state.tomb.len() - 4000;
            self.state.tomb.drain(0..extra);
        }
        self.state.read_upto = self.state.read_upto.min(self.state.history.len());
        self.save_state()
    }

    pub fn append_pad(&mut self, extra: &[u8]) -> Result<(), String> {
        let bs = self.bs() as usize;
        if extra.is_empty() || extra.len() % bs != 0 || (extra.len() / bs) % 2 != 0 {
            return Err("Added Luarzinho must come in pairs of blocks.".into());
        }
        let old_blocks = self.state.blocks.len();
        self.pad.extend_from_slice(extra);
        for i in 0..(extra.len() / bs) {
            self.state.blocks.push(BlockState { owner: ((old_blocks + i) % 2) as u8, send_at: 0, erased: Vec::new() });
        }
        self.state.asked_gift = false;
        self.state.bar_base = unused_pad(&self.state);
        self.store_pad()?;
        self.save_state()
    }

    pub fn still_queued(&self, id: &str) -> bool {
        self.state.outbox.iter().any(|item| item.id == id)
    }

    fn forget_media(&self, id: &str) {
        let path = self.dir.join("media").join(format!("{id}.bin"));
        if path.is_file() {
            let _ = std::fs::remove_file(&path);
        }
        for index in 0..BUNDLE_MAX_PARTS {
            let extra = self.dir.join("media").join(format!("{id}-{index}.bin"));
            if extra.is_file() {
                let _ = std::fs::remove_file(&extra);
            }
        }
    }

    /// Notes this poll may upload. First sends go out immediately. A copy whose
    /// relay day has ended is uploaded again only when the other phone is here.
    /// At most 20, the same cap as one inbox page. The pad is not scanned.
    pub fn due_uploads(&self, now: u64, peer_fresh: bool) -> Vec<(String, Vec<u8>)> {
        self.state
            .outbox
            .iter()
            .filter(|item| self.upload_due(item, now, peer_fresh))
            .take(20)
            .map(|item| (item.id.clone(), item.wire.clone()))
            .collect()
    }

    fn upload_due(&self, item: &Outgoing, now: u64, peer_fresh: bool) -> bool {
        if item.delivered || item.wire.is_empty() {
            return false;
        }
        if !item.on_server {
            return true;
        }
        if !peer_fresh {
            return false;
        }
        // A copy that is already on the mailbox is sent again while the other
        // phone is here, so a missing chunk can be finished. The first retry
        // for an older note is immediate.
        if item.retry_at == 0 || now >= item.retry_at {
            return true;
        }
        now >= item.relay_until
    }

    /// The relay accepted this copy. The wire stays until the other phone acks.
    pub fn mark_on_relay(&mut self, id: &str, seq: u64, relay_until: u64) -> Result<(), String> {
        if let Some(item) = self.state.outbox.iter_mut().find(|item| item.id == id) {
            item.on_server = true;
            item.seq = seq;
            item.relay_until = relay_until;
            item.retry_at = relay_until.saturating_sub(RELAY_SECS).saturating_add(45);
            item.fail.clear();
        }
        self.save_state()
    }

    /// The mailbox refused this copy. The note stays local and the next poll tries again.
    pub fn note_fail(&mut self, id: &str, message: &str) -> Result<(), String> {
        let Some(item) = self.state.outbox.iter_mut().find(|item| item.id == id) else {
            return Ok(());
        };
        if item.on_server || item.delivered {
            return Ok(());
        }
        // A timeout or a busy mailbox is not a refusal. Leave the note sending.
        let next = if transient_failure(message) { String::new() } else { message.to_string() };
        if item.fail == next {
            return Ok(());
        }
        item.fail = next;
        self.save_state()
    }

    /// `None` when the copy is only on this phone. `Some(digest)` when the mailbox still has it.
    pub fn recall_plan(&self, id: &str) -> Result<Option<String>, String> {
        let Some(item) = self.state.outbox.iter().find(|item| item.id == id) else {
            return Err("That note is already gone.".into());
        };
        if item.delivered {
            return Err("They already have this note.".into());
        }
        if item.kind == KIND_SERVICE {
            return Err("That note cannot be cancelled.".into());
        }
        if item.on_server {
            if item.digest.is_empty() {
                return Err("Luar cannot find that note on the mailbox.".into());
            }
            return Ok(Some(item.digest.clone()));
        }
        Ok(None)
    }

    /// Drops the local note. The pad bytes stay spent.
    pub fn recall_commit(&mut self, id: &str) -> Result<(), String> {
        let before = self.state.history.len();
        self.state.history.retain(|item| item.id != id);
        self.state.outbox.retain(|item| item.id != id);
        if self.state.history.len() == before {
            return Err("That note is already gone.".into());
        }
        if !self.state.tomb.iter().any(|item| item == id) {
            self.state.tomb.push(id.to_string());
        }
        self.forget_media(id);
        if self.state.read_upto > self.state.history.len() {
            self.state.read_upto = self.state.history.len();
        }
        self.save_state()
    }

    pub fn is_closing(&self) -> bool {
        self.state.closing
    }

    pub fn mark_closing(&mut self) -> Result<(), String> {
        if !self.state.closing {
            self.state.closing = true;
            self.save_state()?;
        }
        Ok(())
    }

    pub fn mark_peer_gone(&mut self) -> Result<(), String> {
        if !self.state.peer_gone {
            self.state.peer_gone = true;
            self.save_state()?;
        }
        Ok(())
    }

    /// Drop local wires the other phone has already opened. Receipts are wire
    /// digests. A piggybacked cursor covers the same fact for later notes.
    pub fn settle_outbox(&mut self, digests: &[String]) -> Result<(), String> {
        let mut changed = false;
        for item in &mut self.state.outbox {
            if item.delivered {
                continue;
            }
            let acked = !item.digest.is_empty() && digests.iter().any(|digest| digest == &item.digest);
            let seen = item.sent_after > 0 && self.state.peer_saw >= item.sent_after;
            if acked || seen {
                item.delivered = true;
                item.wire.clear();
                changed = true;
            }
        }
        if changed {
            self.save_state()?;
        }
        Ok(())
    }

    pub fn inbox_token(&self) -> Result<([u8; 16], [u8; 32]), String> {
        self.box_and_token(true)
    }

    pub fn outbox_token(&self) -> Result<([u8; 16], [u8; 32]), String> {
        self.box_and_token(false)
    }

    fn box_and_token(&self, inbox: bool) -> Result<([u8; 16], [u8; 32]), String> {
        let (box_hex, token_hex) = if self.state.role == 0 {
            if inbox { (&self.state.shower_box, &self.state.shower_read) } else { (&self.state.peer_box, &self.state.peer_write) }
        } else if inbox {
            (&self.state.peer_box, &self.state.peer_read)
        } else {
            (&self.state.shower_box, &self.state.shower_write)
        };
        Ok((decode_16(box_hex)?, decode_32(token_hex)?))
    }

    pub fn both_mailboxes(&self) -> Result<Vec<([u8; 16], [u8; 32], [u8; 32])>, String> {
        Ok(vec![
            (decode_16(&self.state.shower_box)?, decode_32(&self.state.shower_read)?, decode_32(&self.state.shower_write)?),
            (decode_16(&self.state.peer_box)?, decode_32(&self.state.peer_read)?, decode_32(&self.state.peer_write)?),
        ])
    }

    pub fn set_registered(&mut self) -> Result<(), String> {
        self.state.registered = true;
        self.save_state()
    }

    pub fn registered(&self) -> bool {
        self.state.registered
    }

    pub fn last_seq(&self) -> u64 {
        self.state.last_seq
    }

    pub fn set_last_seq(&mut self, seq: u64) -> Result<(), String> {
        if seq > self.state.last_seq {
            self.state.last_seq = seq;
            self.save_state()?;
        }
        Ok(())
    }

    pub fn relay_ready(&self) -> bool {
        self.state.peer_relay
    }

    pub fn queued_acks(&self) -> Vec<u64> {
        self.state.pending_ack.clone()
    }

    pub fn queued_forgets(&self) -> Vec<String> {
        self.state.pending_forget.clone()
    }

    /// One save for the poll cursor, the acks still owed, and the receipts to forget next time.
    pub fn finish_poll(&mut self, last: u64, acks: &[u64], forgets: &[String], relay: bool) -> Result<(), String> {
        let changed = last > self.state.last_seq
            || self.state.pending_ack.as_slice() != acks
            || self.state.pending_forget.as_slice() != forgets.as_ref()
            || self.state.peer_relay != relay;
        if last > self.state.last_seq {
            self.state.last_seq = last;
        }
        if self.state.pending_ack.as_slice() != acks {
            self.state.pending_ack = acks.to_vec();
        }
        if self.state.pending_forget.as_slice() != forgets.as_ref() {
            self.state.pending_forget = forgets.to_vec();
        }
        self.state.peer_relay = relay;
        if changed {
            self.save_state()?;
        }
        Ok(())
    }

    fn store_bundle(&self, id_hex: &str, body: &[u8]) -> Result<(String, Vec<String>, Vec<PartMeta>), String> {
        let (text, decoded) = decode_bundle(body)?;
        let mut photos = Vec::new();
        let mut parts = Vec::new();
        for (index, part) in decoded.iter().enumerate() {
            let media = format!("{id_hex}-{index}");
            disk::write_atomic(&self.dir.join("media").join(format!("{media}.bin")), &disk::seal(&self.key, &part.bytes)?)?;
            if part.kind == PART_PHOTO {
                photos.push(media.clone());
            }
            parts.push(PartMeta {
                id: media,
                kind: part_name(part.kind).to_string(),
                name: part.name.clone(),
                secs: part.secs,
            });
        }
        Ok((text, photos, parts))
    }

    fn bundle_body(&self, item: &Outgoing) -> Result<Vec<u8>, String> {
        let mut parts = Vec::new();
        if !item.parts.is_empty() {
            for part in &item.parts {
                let packed = disk::read_file(&self.dir.join("media").join(format!("{}.bin", part.id)))?;
                parts.push(BundlePart {
                    kind: part_kind(&part.kind).ok_or_else(|| "That attachment type is unknown.".to_string())?,
                    name: part.name.clone(),
                    secs: part.secs,
                    bytes: disk::open_sealed(&self.key, &packed)?,
                });
            }
        } else {
            for media in &item.photos {
                let packed = disk::read_file(&self.dir.join("media").join(format!("{media}.bin")))?;
                parts.push(BundlePart {
                    kind: PART_PHOTO,
                    name: String::new(),
                    secs: 0,
                    bytes: disk::open_sealed(&self.key, &packed)?,
                });
            }
        }
        encode_bundle(&item.text, &parts)
    }

    pub fn export_media(&self, id: &str, dest: &Path) -> Result<(), String> {
        if !self.state.history.iter().any(|item| {
            item.media == id || item.photos.iter().any(|photo| photo == id) || item.parts.iter().any(|part| part.id == id)
        }) {
            return Err("That attachment is not in this chat.".into());
        }
        let packed = disk::read_file(&self.dir.join("media").join(format!("{id}.bin")))?;
        let jpeg = disk::open_sealed(&self.key, &packed)?;
        disk::write_atomic(dest, &jpeg)
    }

    pub fn balance_json(&self) -> serde_json::Value {
        let mine = self.remaining_of(self.state.role, false);
        let media = self.remaining_of(self.state.role, true);
        let left = unused_pad(&self.state);
        let cap = self.state.blocks.len() as u64 * u64::from(self.bs());
        let recent: u64 = self.state.spent_days.iter().map(|(_, n)| *n as u64).sum();
        let days = self.state.spent_days.len().max(1) as u64;
        let pace = if self.state.spent_days.len() >= 2 && recent > 0 {
            Some(mine / (recent / days) / 7)
        } else {
            None
        };
        json!({
            "left": left,
            "send_left": mine,
            "media_left": media,
            "cap": cap,
            "bar_base": if self.state.bar_base == 0 { cap } else { self.state.bar_base },
            "unit": 1,
            "notes": left,
            "weeks": pace,
            "warning": self.state.warning,
            "garbage": self.state.garbage,
            "gift_nudge": self.state.gift_nudge,
            "name": self.state.name,
            "peer": if self.state.peer.is_empty() { self.state.name.clone() } else { self.state.peer.clone() },
            "conv": self.state.conv,
            "role": if self.state.role == 0 { "shower" } else { "receiver" },
            "unread": self.state.history.len().saturating_sub(self.state.read_upto),
            "peer_online": self.state.peer_online,
            "closing": self.state.closing,
            "peer_gone": self.state.peer_gone,
            "born": self.born(),
        })
    }

    pub fn born(&self) -> u64 {
        chat_born(&self.state)
    }

    pub fn summary_json(&self) -> serde_json::Value {
        let shown = self.state.history.iter().rev().find(|item| item.kind != KIND_SERVICE);
        let preview = match shown {
            Some(item) if item.kind == KIND_IMAGE || item.kind == KIND_BUNDLE => {
                bundle_preview(&item.text, &item.parts, item.kind)
            }
            Some(item) if item.kind == KIND_STICKER => format!("Sticker {}", item.text),
            Some(item) => item.text.clone(),
            None => String::new(),
        };
        let last = self.state.history.last();
        let mut value = self.balance_json();
        value["preview"] = json!(preview);
        value["preview_status"] = json!(preview_status(&self.state));
        value["preview_cost"] = json!(preview_cost(&self.state));
        value["at"] = json!(last.map(|item| item.at).unwrap_or(0));
        value
    }

    pub fn messages_json(&self, limit: usize) -> serde_json::Value {
        self.messages_around(limit, "")
    }

    /// A window of history. `around` keeps that note inside the window so a search can jump to it.
    pub fn messages_around(&self, limit: usize, around: &str) -> serde_json::Value {
        let limit = limit.clamp(1, 400);
        let len = self.state.history.len();
        let mut end = len;
        let mut start = len.saturating_sub(limit);
        if !around.is_empty() {
            if let Some(index) = self.state.history.iter().position(|item| item.id == around) {
                if index < start {
                    start = index.saturating_sub(limit / 4);
                    end = (start + limit).min(len);
                    if end - start < limit {
                        start = end.saturating_sub(limit);
                    }
                }
            }
        }
        let rows: Vec<_> = self.state.history[start..end].iter().map(|item| self.row(item)).collect();
        json!({"messages": rows, "total": len, "start": start})
    }

    /// Text and attachment hits in this chat. Scans history once, newest first, and stops at `limit`.
    pub fn search_json(&self, query: &str, kind: &str, limit: usize) -> serde_json::Value {
        let limit = limit.clamp(1, 80);
        let needle = query.trim().to_lowercase();
        let mut hits = Vec::new();
        for item in self.state.history.iter().rev() {
            if item.kind == KIND_SERVICE {
                continue;
            }
            if !kind.is_empty() && kind != "all" && !self.item_has_kind(item, kind) {
                continue;
            }
            if !needle.is_empty() && !self.item_matches(item, &needle) {
                continue;
            }
            if needle.is_empty() && (kind.is_empty() || kind == "all") && item.text.is_empty() && item.parts.is_empty() && item.photos.is_empty() {
                continue;
            }
            hits.push(self.row(item));
            if hits.len() >= limit {
                break;
            }
        }
        json!({"hits": hits, "born": self.born()})
    }

    /// Notes whose local time falls in `[from, to]`, newest first.
    pub fn search_when(&self, from: u64, to: u64, limit: usize) -> serde_json::Value {
        let limit = limit.clamp(1, 80);
        let mut hits = Vec::new();
        for item in self.state.history.iter().rev() {
            if item.kind == KIND_SERVICE {
                continue;
            }
            if item.at < from || item.at > to {
                continue;
            }
            hits.push(self.row(item));
            if hits.len() >= limit {
                break;
            }
        }
        json!({"hits": hits, "born": self.born()})
    }

    pub fn attachments_json(&self, kind: &str, limit: usize) -> serde_json::Value {
        let limit = limit.clamp(1, 120);
        let mut rows = Vec::new();
        for item in self.state.history.iter().rev() {
            if item.kind == KIND_SERVICE {
                continue;
            }
            for part in row_parts(item) {
                let part_kind = part.get("kind").and_then(|v| v.as_str()).unwrap_or("");
                if !kind.is_empty() && kind != "all" && part_kind != kind {
                    continue;
                }
                rows.push(json!({
                    "message": item.id,
                    "at": item.at,
                    "part": part,
                }));
                if rows.len() >= limit {
                    return json!({"items": rows});
                }
            }
        }
        json!({"items": rows})
    }

    /// One stored note, with attachment bytes, for a forward or a download.
    pub fn piece_json(&self, id: &str, flat: bool) -> Result<serde_json::Value, String> {
        let item = self.state.history.iter().find(|item| item.id == id).ok_or_else(|| "That note is not in this chat.".to_string())?;
        if item.kind == KIND_SERVICE {
            return Err("That note cannot be forwarded.".into());
        }
        let mut notes = Vec::new();
        self.collect_piece(item, flat, 0, &mut notes)?;
        Ok(json!({"ok": true, "notes": notes}))
    }

    fn collect_piece(&self, item: &Hist, flat: bool, depth: u8, notes: &mut Vec<serde_json::Value>) -> Result<(), String> {
        if depth > 4 {
            return Err("That forward is nested too deeply.".into());
        }
        if item.kind == KIND_TEXT || item.kind == KIND_STICKER || item.kind == KIND_REACTION {
            notes.push(json!({"kind": "text", "text": item.text, "parts": []}));
            return Ok(());
        }
        let mut parts = Vec::new();
        let mut nested_text = item.text.clone();
        for part in &item.parts {
            if part.kind == "forward" {
                let packed = disk::read_file(&self.dir.join("media").join(format!("{}.bin", part.id)))?;
                let bytes = disk::open_sealed(&self.key, &packed)?;
                let (inner_text, inner) = decode_forward(&bytes, 1)?;
                if flat {
                    if !inner_text.is_empty() {
                        if !nested_text.is_empty() {
                            nested_text.push('\n');
                        }
                        nested_text.push_str(&inner_text);
                    }
                    for note in inner {
                        if note.kind == KIND_TEXT {
                            let text = String::from_utf8(note.body).unwrap_or_default();
                            notes.push(json!({"kind": "text", "text": text, "parts": []}));
                        } else {
                            let (text, decoded) = decode_bundle(&note.body)?;
                            let mut flat_parts = Vec::new();
                            for piece in decoded {
                                if piece.kind == PART_FORWARD {
                                    let (more, more_notes) = decode_forward(&piece.bytes, 2)?;
                                    if !more.is_empty() {
                                        notes.push(json!({"kind": "text", "text": more, "parts": []}));
                                    }
                                    for nested in more_notes {
                                        if nested.kind == KIND_TEXT {
                                            notes.push(json!({"kind": "text", "text": String::from_utf8(nested.body).unwrap_or_default(), "parts": []}));
                                        } else {
                                            let (nested_text, nested_parts) = decode_bundle(&nested.body)?;
                                            notes.push(json!({
                                                "kind": "bundle",
                                                "text": nested_text,
                                                "parts": nested_parts.iter().filter(|part| part.kind != PART_FORWARD).map(part_json).collect::<Vec<_>>(),
                                            }));
                                        }
                                    }
                                } else {
                                    flat_parts.push(part_json(&piece));
                                }
                            }
                            notes.push(json!({"kind": "bundle", "text": text, "parts": flat_parts}));
                        }
                    }
                    continue;
                }
                parts.push(json!({
                    "kind": "forward",
                    "name": "",
                    "secs": 0,
                    "body_b64": crate::net::base64_encode(&bytes),
                    "text": inner_text,
                }));
                continue;
            }
            let packed = disk::read_file(&self.dir.join("media").join(format!("{}.bin", part.id)))?;
            let bytes = disk::open_sealed(&self.key, &packed)?;
            parts.push(json!({
                "kind": part.kind,
                "name": part.name,
                "secs": part.secs,
                "body_b64": crate::net::base64_encode(&bytes),
            }));
        }
        if item.parts.is_empty() {
            for photo in &item.photos {
                let packed = disk::read_file(&self.dir.join("media").join(format!("{photo}.bin")))?;
                let bytes = disk::open_sealed(&self.key, &packed)?;
                parts.push(json!({"kind": "photo", "name": "", "secs": 0, "body_b64": crate::net::base64_encode(&bytes)}));
            }
        }
        notes.push(json!({"kind": if parts.is_empty() { "text" } else { "bundle" }, "text": nested_text, "parts": parts}));
        Ok(())
    }

    fn item_has_kind(&self, item: &Hist, kind: &str) -> bool {
        if kind == "text" {
            return !item.text.is_empty() || item.kind == KIND_TEXT;
        }
        row_parts(item).iter().any(|part| part.get("kind").and_then(|v| v.as_str()) == Some(kind))
    }

    fn item_matches(&self, item: &Hist, needle: &str) -> bool {
        if item.text.to_lowercase().contains(needle) {
            return true;
        }
        item.parts.iter().any(|part| part.name.to_lowercase().contains(needle))
    }

    fn row(&self, item: &Hist) -> serde_json::Value {
        let status = note_status(&self.state, item);
        json!({
            "id": item.id,
            "dir": if item.dir == 0 { "out" } else { "in" },
            "kind": kind_name(item.kind),
            "text": item.text,
            "media": item.media,
            "photos": item.photos,
            "parts": row_parts(item),
            "at": item.at,
            "cost": item.cost,
            "status": status,
        })
    }

    pub fn used_offsets(&self) -> HashSet<(u32, u32)> {
        let mut used = HashSet::new();
        for (i, block) in self.state.blocks.iter().enumerate() {
            if block.owner == self.state.role {
                for offset in 0..block.send_at {
                    used.insert((i as u32, offset));
                }
            }
            for (start, end) in &block.erased {
                for offset in *start..*end {
                    used.insert((i as u32, offset));
                }
            }
        }
        used
    }
}

impl Drop for Chat {
    fn drop(&mut self) {
        self.key.zeroize();
        self.pad.zeroize();
    }
}

fn bundle_preview(text: &str, parts: &[PartMeta], kind: u8) -> String {
    if !text.is_empty() {
        return text.to_string();
    }
    if kind == KIND_IMAGE {
        return "photo".into();
    }
    match parts.first().map(|part| part.kind.as_str()) {
        Some("video") => "video".into(),
        Some("voice") => "voice".into(),
        Some("circle") => "circle".into(),
        Some("file") => "file".into(),
        Some("audio") => "audio".into(),
        Some("forward") => "forward".into(),
        _ => "photo".into(),
    }
}

fn chat_born(state: &State) -> u64 {
    if state.born > 0 {
        return state.born;
    }
    state.history.first().map(|item| item.at).unwrap_or(0)
}

fn part_json(part: &BundlePart) -> serde_json::Value {
    json!({
        "kind": part_name(part.kind),
        "name": part.name,
        "secs": part.secs,
        "body_b64": crate::net::base64_encode(&part.bytes),
    })
}

fn row_parts(item: &Hist) -> Vec<serde_json::Value> {
    if !item.parts.is_empty() {
        return item
            .parts
            .iter()
            .map(|part| json!({"id": part.id, "kind": part.kind, "name": part.name, "secs": part.secs}))
            .collect();
    }
    item.photos.iter().map(|id| json!({"id": id, "kind": "photo", "name": "", "secs": 0})).collect()
}

fn kind_name(kind: u8) -> &'static str {
    match kind {
        KIND_TEXT => "text",
        KIND_REACTION => "reaction",
        KIND_STICKER => "sticker",
        KIND_IMAGE => "image",
        KIND_SERVICE => "service",
        KIND_BUNDLE => "bundle",
        _ => "unknown",
    }
}

fn peek_ranges(wire: &[u8]) -> Result<Vec<Range>, String> {
    if wire.len() < 2 {
        return Err("The envelope is too short.".into());
    }
    let header_len = u16::from_le_bytes(wire[..2].try_into().unwrap()) as usize;
    if wire.len() < 2 + header_len {
        return Err("The envelope is cut off.".into());
    }
    decode_header(&wire[2..2 + header_len])
}

fn decode_16(hex_text: &str) -> Result<[u8; 16], String> {
    let bytes = hex::decode(hex_text).map_err(|_| "A stored id is damaged.".to_string())?;
    let mut out = [0u8; 16];
    if bytes.len() != 16 {
        return Err("A stored id is damaged.".into());
    }
    out.copy_from_slice(&bytes);
    Ok(out)
}

fn decode_32(hex_text: &str) -> Result<[u8; 32], String> {
    let bytes = hex::decode(hex_text).map_err(|_| "A stored token is damaged.".to_string())?;
    let mut out = [0u8; 32];
    if bytes.len() != 32 {
        return Err("A stored token is damaged.".into());
    }
    out.copy_from_slice(&bytes);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch() -> PathBuf {
        use std::sync::atomic::{AtomicU64, Ordering};
        static TICK: AtomicU64 = AtomicU64::new(0);
        let n = TICK.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("luar-chat-{}-{n}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn pair_chats(root: &Path, bytes: usize) -> (Chat, Chat) {
        let pad = mix_pad(bytes, b"sensor").unwrap();
        let pair = Pair::generate(pad).unwrap();
        let a = Chat::create(&root.join("a"), &[4u8; 32], 0, &pair).unwrap();
        let b = Chat::create(&root.join("b"), &[5u8; 32], 1, &pair).unwrap();
        (a, b)
    }

    #[test]
    fn bytes_are_not_spent_twice_and_a_bad_tag_erases_nothing() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 1024 * 1024);
        let mut used = HashSet::new();
        for n in 0..30 {
            let sent = a.send(KIND_TEXT, format!("hello {n}").as_bytes()).unwrap();
            for range in &sent.ranges {
                for offset in range.start..range.start + range.len {
                    assert!(used.insert((range.block, offset)), "reused block {} offset {}", range.block, offset);
                }
            }
            assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
            assert_eq!(b.accept(&sent.wire).unwrap(), "dup");
        }
        let sent = a.send(KIND_TEXT, b"tail").unwrap();
        let mut bad = sent.wire.clone();
        let last = bad.len() - 1;
        bad[last] ^= 1;
        let before = b.used_offsets().len();
        assert_eq!(b.accept(&bad).unwrap(), "bad-tag");
        assert_eq!(b.used_offsets().len(), before);
        let image = vec![7u8; 90_000];
        let photo = a.send(KIND_IMAGE, &image).unwrap();
        assert!(photo.cost >= 80_000);
        assert_eq!(b.accept(&photo.wire).unwrap(), "ok");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn dirty_flag_skips_the_rest_of_the_block() {
        let root = scratch();
        let pad = mix_pad(256 * 1024, b"sensor").unwrap();
        let pair = Pair::generate(pad).unwrap();
        let mut chat = Chat::create(&root.join("a"), &[4u8; 32], 0, &pair).unwrap();
        chat.send(KIND_TEXT, b"before crash").unwrap();
        let block = chat.active_index().unwrap();
        let at = chat.state.blocks[block].send_at;
        chat.state.dirty = true;
        chat.save_state().unwrap();
        drop(chat);
        let chat = Chat::open(&root.join("a"), &[4u8; 32]).unwrap();
        assert!(chat.state.blocks[block].send_at == chat.bs() || chat.active_index() != Some(block));
        assert!(chat.state.blocks[block].send_at > at);
        assert!(chat.warning().contains("skipped"));
        let (pad, legacy) = disk::read_pad(&root.join("a").join("pad.bin"), &[4u8; 32], chat.bs() as usize).unwrap();
        assert!(!legacy);
        let width = chat.bs() as usize;
        let base = block * width;
        for i in at as usize..width {
            assert_eq!(pad[base + i], 0, "burned tail byte {i} stayed in the file");
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn open_punches_bytes_the_cursor_already_spent() {
        let root = scratch();
        let pad_bytes = mix_pad(256 * 1024, b"sensor").unwrap();
        let pair = Pair::generate(pad_bytes).unwrap();
        let mut chat = Chat::create(&root.join("a"), &[4u8; 32], 0, &pair).unwrap();
        let sent = chat.send(KIND_TEXT, b"before the crash").unwrap();
        let range = sent.ranges[0];
        let width = chat.bs() as usize;
        let kept = chat.state.blocks[range.block as usize].send_at;
        assert!(kept < chat.bs());
        let spent = range.block as usize * width + range.start as usize;
        let unused = range.block as usize * width + kept as usize;
        drop(chat);
        let file = root.join("a").join("pad.bin");
        let (mut pad, _) = disk::read_pad(&file, &[4u8; 32], width).unwrap();
        assert_eq!(pad[spent], 0);
        pad[spent] = 0x11;
        pad[unused] = 0x5A;
        disk::write_pad(&file, &[4u8; 32], &pad).unwrap();
        let chat = Chat::open(&root.join("a"), &[4u8; 32]).unwrap();
        let (pad, legacy) = disk::read_pad(&file, &[4u8; 32], width).unwrap();
        assert!(!legacy);
        assert_eq!(pad[spent], 0);
        assert_eq!(pad[unused], 0x5A);
        assert_eq!(chat.state.blocks[range.block as usize].send_at, kept);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn ten_thousand_dirty_recoveries_do_not_reuse_a_byte() {
        let root = scratch();
        let bs = 32u32;
        let blocks = 20_000usize;
        let pad = vec![9u8; bs as usize * blocks];
        let pair = Pair::generate(pad).unwrap();
        let mut chat = Chat::create_sized(&root.join("a"), &[4u8; 32], 0, &pair, bs).unwrap();
        let mut used = HashSet::new();
        for _ in 0..10_000 {
            chat.state.dirty = true;
            let spans = chat.burn_active_tail();
            assert!(!spans.is_empty());
            for (offset, len) in spans {
                let start = offset as u32;
                for byte in 0..len as u32 {
                    let absolute = start + byte;
                    let block = absolute / bs;
                    let at = absolute % bs;
                    assert!(used.insert((block, at)));
                }
            }
        }
        assert_eq!(used.len(), 10_000 * bs as usize);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn rollback_moves_the_cursor_past_the_peer_ack() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let first = a.send(KIND_TEXT, b"one").unwrap();
        assert_eq!(b.accept(&first.wire).unwrap(), "ok");
        let sent_bytes = a.state.sent_bytes;
        a.state.sent_bytes = 0;
        a.state.blocks.iter_mut().for_each(|block| {
            if block.owner == 0 {
                block.send_at = 0;
            }
        });
        let reply = b.send(KIND_TEXT, b"two").unwrap();
        assert_eq!(a.accept(&reply.wire).unwrap(), "ok");
        assert!(a.state.sent_bytes >= sent_bytes);
        assert!(a.warning().contains("behind"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_saved_skip_is_finished_when_the_phone_opens_again() {
        let root = scratch();
        let (mut a, _b) = pair_chats(&root, 256 * 1024);
        a.pad[..128].fill(0x5a);
        disk::write_atomic(&a.dir.join("pad.bin"), &a.pad).unwrap();
        a.state.skip_until = 128;
        a.save_state().unwrap();
        let dir = a.dir.clone();
        let key = a.key;
        drop(a);
        let opened = Chat::open(&dir, &key).unwrap();
        assert!(opened.state.sent_bytes >= 128);
        assert_eq!(opened.state.skip_until, 0);
        assert!(opened.pad[..128].iter().all(|byte| *byte == 0));
        let (_, legacy) = disk::read_pad(&dir.join("pad.bin"), &key, opened.bs() as usize).unwrap();
        assert!(!legacy);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_note_stays_local_and_is_sent_again_only_when_the_other_phone_is_here() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let sent = a.send(KIND_TEXT, b"later").unwrap();
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("sending"));
        let now = 1_700_000_000u64;
        let id = a.state.outbox[0].id.clone();
        let digest = a.state.outbox[0].digest.clone();
        assert_eq!(a.due_uploads(now, false).len(), 1);
        a.mark_on_relay(&id, 1, now + RELAY_SECS).unwrap();
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("mailbox"));
        assert!(a.due_uploads(now + 10, true).is_empty());
        assert_eq!(a.due_uploads(now + 45, true).len(), 1);
        assert!(!a.state.outbox[0].wire.is_empty());
        assert!(a.due_uploads(now + RELAY_SECS, false).is_empty());
        let again = a.due_uploads(now + RELAY_SECS, true);
        assert_eq!(again.len(), 1);
        assert_eq!(again[0].1, sent.wire);
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        assert_eq!(b.accept(&again[0].1).unwrap(), "dup");
        a.settle_outbox(&[digest]).unwrap();
        assert!(a.state.outbox[0].delivered);
        assert!(a.state.outbox[0].wire.is_empty());
        assert!(a.due_uploads(now + RELAY_SECS + 5, true).is_empty());
        let status = a.messages_json(5)["messages"][0]["status"].as_str().unwrap().to_string();
        assert_eq!(status, "sent");
        a.state.peer_saw = a.state.sent_bytes;
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("read"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn opening_a_chat_is_what_marks_a_note_seen() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let sent = a.send(KIND_TEXT, b"hello").unwrap();
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        assert!(b.saw_to_publish().is_none());
        let stock = a.balance_json();
        assert!(stock["cap"].as_u64().unwrap() >= stock["left"].as_u64().unwrap());
        assert_eq!(stock["unit"].as_u64(), Some(1));
        assert_eq!(a.summary_json()["preview_status"].as_str(), Some("sending"));
        b.mark_read().unwrap();
        let cursor = b.saw_to_publish().unwrap();
        assert!(cursor > 0);
        b.mark_saw_published(cursor).unwrap();
        assert!(b.saw_to_publish().is_none());
        a.raise_peer_saw(cursor).unwrap();
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("read"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn added_pad_makes_the_bar_full_again() {
        let root = scratch();
        let (mut a, _) = pair_chats(&root, 256 * 1024);
        a.send(KIND_TEXT, b"hello").unwrap();
        let spent = a.balance_json();
        assert!(spent["left"].as_u64().unwrap() < spent["bar_base"].as_u64().unwrap());
        a.append_pad(&vec![7u8; 256 * 1024]).unwrap();
        let filled = a.balance_json();
        assert_eq!(filled["left"].as_u64(), filled["bar_base"].as_u64());
        assert!(filled["cap"].as_u64().unwrap() > spent["cap"].as_u64().unwrap());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_new_name_rides_the_next_note_and_becomes_the_title() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let plain = a.preview_as(KIND_TEXT, 4, "Ada");
        assert_eq!(plain["rename"], true);
        assert!(plain["cost"].as_u64().unwrap() > u64::from(cost_of(4)));
        let before = a.balance_json()["left"].as_u64().unwrap();
        let sent = a.send_as(KIND_TEXT, b"ping", "Ada").unwrap();
        let after = a.balance_json()["left"].as_u64().unwrap();
        assert!(before - after > u64::from(cost_of(4)));
        assert_eq!(a.preview_as(KIND_TEXT, 4, "Ada")["cost"].as_u64().unwrap(), u64::from(cost_of(4)));
        let announced = a.state.outbox.iter().find(|item| item.text.starts_with("nick:")).unwrap();
        assert_eq!(b.accept(&announced.wire).unwrap(), "ok");
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        assert_eq!(b.balance_json()["name"], "Ada");
        drop(a);
        let a = Chat::open(&root.join("a"), &[4u8; 32]).unwrap();
        assert_eq!(a.preview_as(KIND_TEXT, 4, "Ada")["rename"], false);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_missing_block_size_still_counts_the_pad() {
        let root = scratch();
        let (mut a, _) = pair_chats(&root, 256 * 1024);
        let before = a.balance_json()["left"].as_u64().unwrap();
        a.state.bs = 0;
        a.save_state().unwrap();
        drop(a);
        let a = Chat::open(&root.join("a"), &[4u8; 32]).unwrap();
        assert_eq!(a.balance_json()["left"].as_u64().unwrap(), before);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn dropping_a_note_hides_it_for_both_and_a_late_copy_stays_hidden() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let sent = a.send(KIND_TEXT, b"hello").unwrap();
        let id = a.state.history.last().unwrap().id.clone();
        a.drop_notes(std::slice::from_ref(&id)).unwrap();
        assert!(a.state.history.iter().all(|item| item.text != "hello"));
        let drop_wire = a.state.outbox.iter().find(|item| item.text.starts_with("drop:")).unwrap().wire.clone();
        assert_eq!(b.accept(&drop_wire).unwrap(), "ok");
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        assert!(b.state.history.iter().all(|item| item.text != "hello"));
        assert_eq!(b.accept(&sent.wire).unwrap(), "dup");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_failed_upload_is_not_delivered_and_cancel_does_not_refund_the_pad() {
        let root = scratch();
        let (mut a, _) = pair_chats(&root, 256 * 1024);
        let before = a.balance_json()["left"].as_u64().unwrap();
        a.send(KIND_TEXT, b"later").unwrap();
        let after = a.balance_json()["left"].as_u64().unwrap();
        assert!(before > after);
        let id = a.state.outbox[0].id.clone();
        let cost = a.summary_json()["preview_cost"].as_u64().unwrap();
        assert!(cost > 0);
        a.note_fail(&id, "Luar cannot reach the mailbox. The note stays on this phone until it can.").unwrap();
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("sending"));
        a.note_fail(&id, "The mailbox refused this phone.").unwrap();
        assert_eq!(a.messages_json(5)["messages"][0]["status"].as_str(), Some("error"));
        assert!(a.due_uploads(1, false).len() == 1);
        assert!(a.recall_plan(&id).unwrap().is_none());
        a.recall_commit(&id).unwrap();
        assert!(a.messages_json(5)["messages"].as_array().unwrap().is_empty());
        assert_eq!(a.balance_json()["left"].as_u64().unwrap(), after);
        a.send(KIND_TEXT, b"again").unwrap();
        let id = a.state.outbox[0].id.clone();
        a.mark_on_relay(&id, 4, 1_700_000_000).unwrap();
        assert!(a.recall_plan(&id).unwrap().is_some());
        a.mark_peer_gone().unwrap();
        assert_eq!(a.balance_json()["peer_gone"], true);
        a.mark_closing().unwrap();
        assert!(a.is_closing());
        assert_eq!(a.balance_json()["closing"], true);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn reading_erases_the_sender_bytes_and_keeps_the_reader_stock() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let sender_before = a.balance_json()["left"].as_u64().unwrap();
        let reader_before = b.balance_json()["left"].as_u64().unwrap();
        let sent = a.send(KIND_TEXT, b"hello").unwrap();
        assert_eq!(sender_before - a.balance_json()["left"].as_u64().unwrap(), u64::from(sent.cost));
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        assert_eq!(reader_before - b.balance_json()["left"].as_u64().unwrap(), u64::from(sent.cost));
        assert_eq!(a.balance_json()["left"].as_u64(), b.balance_json()["left"].as_u64());
        let width = b.bs() as usize;
        for range in &sent.ranges {
            let offset = range.block as usize * width + range.start as usize;
            assert!(b.pad[offset..offset + range.len as usize].iter().all(|byte| *byte == 0));
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_bundle_arrives_as_one_note_with_photos_in_order() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let body = encode_bundle(
            "hello",
            &[
                BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes: vec![1, 2, 3] },
                BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes: vec![9, 8, 7] },
            ],
        )
        .unwrap();
        let sent = a.send(KIND_BUNDLE, &body).unwrap();
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        let row = &b.messages_json(5)["messages"][0];
        assert_eq!(row["kind"].as_str(), Some("bundle"));
        assert_eq!(row["text"].as_str(), Some("hello"));
        assert_eq!(row["photos"].as_array().unwrap().len(), 2);
        assert_eq!(row["parts"].as_array().unwrap().len(), 2);
        assert_eq!(a.balance_json()["left"].as_u64(), b.balance_json()["left"].as_u64());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn mixed_attachments_arrive_as_one_note() {
        let root = scratch();
        let (mut a, mut b) = pair_chats(&root, 256 * 1024);
        let body = encode_bundle(
            "together",
            &[
                BundlePart { kind: PART_PHOTO, name: String::new(), secs: 0, bytes: vec![1] },
                BundlePart { kind: PART_VOICE, name: String::new(), secs: 2, bytes: vec![2, 2] },
                BundlePart { kind: PART_FILE, name: "a.txt".into(), secs: 0, bytes: vec![3] },
            ],
        )
        .unwrap();
        let sent = a.send(KIND_BUNDLE, &body).unwrap();
        assert_eq!(b.accept(&sent.wire).unwrap(), "ok");
        let row = &b.messages_json(5)["messages"][0];
        assert_eq!(row["kind"].as_str(), Some("bundle"));
        assert_eq!(row["text"].as_str(), Some("together"));
        let parts = row["parts"].as_array().unwrap();
        assert_eq!(parts.len(), 3);
        assert_eq!(parts[0]["kind"].as_str(), Some("photo"));
        assert_eq!(parts[1]["kind"].as_str(), Some("voice"));
        assert_eq!(parts[2]["kind"].as_str(), Some("file"));
        assert_eq!(parts[2]["name"].as_str(), Some("a.txt"));
        assert_eq!(b.messages_json(5)["messages"].as_array().unwrap().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_recalled_note_is_no_longer_queued() {
        let root = scratch();
        let (mut a, _) = pair_chats(&root, 256 * 1024);
        a.send(KIND_TEXT, b"later").unwrap();
        let id = a.state.outbox[0].id.clone();
        assert!(a.still_queued(&id));
        a.recall_commit(&id).unwrap();
        assert!(!a.still_queued(&id));
        assert!(a.due_uploads(1, false).is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }
}
