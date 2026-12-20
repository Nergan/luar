//! One mailbox poll per call. The QR tick never reaches this module.
//! One poll uploads the notes that are waiting, reads one inbox page, then
//! receipts, read cursors, and presence. Each of those is one request, at
//! most 20 notes, and the deadline stops the rest. `with_chat` is the only
//! time the pad is open, so a send can seal while a request is in flight.
//! Tokens stay here; the UI receives statuses and plaintext only.

use crate::chat::Chat;
use crate::proto::{self, now_secs, size_class, RELAY_SECS};
use serde_json::{json, Value};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Opens one chat for a short critical section. Network calls stay outside it.
pub trait OpenChat {
    fn with_chat<R>(&mut self, f: impl FnOnce(&mut Chat) -> Result<R, String>) -> Result<R, String>;
}

pub fn sync_releasing(touch: &mut impl OpenChat, agent: &ureq::Agent, server: &str, deadline: Instant) -> Result<Value, String> {
    if deadline_passed(deadline) {
        return touch.with_chat(|chat| Ok(poll_result(chat, 0, 0, false)));
    }
    let closing = touch.with_chat(|chat| {
        if !chat.is_closing() {
            return Ok(None);
        }
        let (out_box, out_token) = chat.outbox_token()?;
        Ok(Some((out_box, out_token, chat.warning().to_string())))
    })?;
    if let Some((out_box, out_token, warning)) = closing {
        let drop_it = retry_busy(|| post_gone(agent, server, &out_box, &out_token)).is_ok();
        return Ok(json!({"ok": true, "sent": 0, "got": 0, "drop": drop_it, "warning": warning}));
    }
    let (registered, boxes) = touch.with_chat(|chat| Ok((chat.registered(), chat.both_mailboxes()?)))?;
    if !registered {
        let mut failed: Option<String> = None;
        for (id, read, write) in boxes {
            if deadline_passed(deadline) {
                break;
            }
            if let Err(err) = retry_busy(|| create_mailbox(agent, server, &id, &read, &write)) {
                failed = Some(err);
            }
        }
        if let Some(err) = failed {
            // The other phone may already have created the box. Try the note anyway.
            touch.with_chat(|chat| remember_upload_failure(chat, &err))?;
        } else if !deadline_passed(deadline) {
            touch.with_chat(|chat| chat.set_registered())?;
        }
    }
    let mut sent = 0u64;
    let mut got = 0u64;
    let now = now_secs();
    // The note leaves, and the inbox is read, before presence and receipts.
    // Those extra calls used to spend the whole deadline, so a note stayed on
    // this phone and the other phone never reached the download.
    let (out_box, out_token, uploads) = touch.with_chat(|chat| {
        let (out_box, out_token) = chat.outbox_token()?;
        Ok((out_box, out_token, chat.due_uploads(now, false)))
    })?;
    for (id, wire) in uploads {
        if deadline_passed(deadline) {
            break;
        }
        match retry_busy(|| put_envelope(agent, server, &out_box, &out_token, &wire)) {
            Ok((seq, until)) => {
                touch.with_chat(|chat| chat.mark_on_relay(&id, seq, until))?;
                sent += 1;
            }
            Err(err) => {
                touch.with_chat(|chat| chat.note_fail(&id, &err))?;
            }
        }
    }
    let (in_box, in_token, after) = touch.with_chat(|chat| {
        let (in_box, in_token) = chat.inbox_token()?;
        Ok((in_box, in_token, chat.last_seq()))
    })?;
    if let Ok(envelopes) = retry_busy(|| get_envelopes(agent, server, &in_box, &in_token, after)) {
        let mut pending = Vec::new();
        for item in envelopes {
            let seq = item.get("seq").and_then(|v| v.as_u64()).unwrap_or(0);
            let wire = item.get("wire").and_then(|v| v.as_str()).unwrap_or("");
            pending.push((seq, base64_decode(wire)?));
        }
        // Accept the page once, then ack outside the pad. Acks stop at the
        // deadline so a stuck mailbox cannot hold the next poll for minutes.
        let accepted = touch.with_chat(|chat| {
            let mut count = 0u64;
            for (_, bytes) in &pending {
                if !bytes.is_empty() {
                    chat.accept(bytes)?;
                    count += 1;
                }
            }
            Ok(count)
        })?;
        got += accepted;
        let mut last = after;
        for (seq, bytes) in pending {
            if bytes.is_empty() {
                last = last.max(seq);
                continue;
            }
            if deadline_passed(deadline) {
                break;
            }
            if ack_envelope(agent, server, &in_box, &in_token, seq).is_err() {
                break;
            }
            last = last.max(seq);
        }
        touch.with_chat(|chat| chat.set_last_seq(last))?;
    }
    if !deadline_passed(deadline) {
        if let Ok(receipts) = list_receipts(agent, server, &out_box, &out_token) {
            touch.with_chat(|chat| chat.settle_outbox(&receipts))?;
            if !receipts.is_empty() && !deadline_passed(deadline) {
                let _ = forget_receipts(agent, server, &out_box, &out_token, &receipts);
            }
        }
    }
    if !deadline_passed(deadline) {
        let cursor = touch.with_chat(|chat| Ok(chat.saw_to_publish()))?;
        if let Some(cursor) = cursor {
            if let Ok(true) = post_saw(agent, server, &in_box, &in_token, cursor) {
                touch.with_chat(|chat| chat.mark_saw_published(cursor))?;
            }
        }
        if let Ok(Some(cursor)) = get_saw(agent, server, &out_box, &out_token) {
            touch.with_chat(|chat| chat.raise_peer_saw(cursor))?;
        }
        if let Ok(true) = get_gone(agent, server, &in_box, &in_token) {
            touch.with_chat(|chat| chat.mark_peer_gone())?;
        }
    }
    let mut fresh = false;
    if !deadline_passed(deadline) {
        let _ = stamp_presence(agent, server, &out_box, &out_token);
        if let Ok((is_fresh, online)) = presence_of(agent, server, &in_box, &in_token) {
            fresh = is_fresh;
            touch.with_chat(|chat| chat.set_peer_online(online))?;
        }
    }
    if fresh && !deadline_passed(deadline) {
        let again = touch.with_chat(|chat| Ok(chat.due_uploads(now_secs(), true)))?;
        for (id, wire) in again {
            if deadline_passed(deadline) {
                break;
            }
            match retry_busy(|| put_envelope(agent, server, &out_box, &out_token, &wire)) {
                Ok((seq, until)) => {
                    touch.with_chat(|chat| chat.mark_on_relay(&id, seq, until))?;
                    sent += 1;
                }
                Err(err) => {
                    touch.with_chat(|chat| chat.note_fail(&id, &err))?;
                }
            }
        }
    }
    touch.with_chat(|chat| {
        chat.settle_outbox(&[])?;
        Ok(poll_result(chat, sent, got, false))
    })
}

fn poll_result(chat: &Chat, sent: u64, got: u64, drop_it: bool) -> Value {
    json!({"ok": true, "sent": sent, "got": got, "drop": drop_it, "warning": chat.warning()})
}

fn remember_upload_failure(chat: &mut Chat, message: &str) -> Result<(), String> {
    let ids: Vec<String> = chat.due_uploads(now_secs(), false).into_iter().map(|(id, _)| id).collect();
    for id in ids {
        chat.note_fail(&id, message)?;
    }
    Ok(())
}

/// A 503 is a fast answer, so one extra try stays inside this poll.
/// A timeout is left for the next poll: retrying it would spend the whole deadline.
fn retry_busy<T>(op: impl Fn() -> Result<T, String>) -> Result<T, String> {
    match op() {
        Err(err) if err.contains("busy") => op(),
        other => other,
    }
}

pub fn health(agent: &ureq::Agent, server: &str) -> Result<bool, String> {
    let response = agent.get(&format!("{server}/v1/health")).call().map_err(|err| http_err(err))?;
    let body: Value = response.into_json().map_err(|err| err.to_string())?;
    Ok(body.get("ok").and_then(|v| v.as_bool()).unwrap_or(false))
}

fn create_mailbox(agent: &ureq::Agent, server: &str, id: &[u8; 16], read: &[u8; 32], write: &[u8; 32]) -> Result<(), String> {
    let nonce = proto::solve_pow(id, proto::POW_BITS)?;
    let body = json!({
        "mailbox_id": hex::encode(id),
        "read_hash": hex::encode(blake3::hash(read).as_bytes()),
        "write_hash": hex::encode(blake3::hash(write).as_bytes()),
        "nonce": nonce,
    });
    match agent.post(&format!("{server}/v1/mailboxes")).send_json(body) {
        Ok(response) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(())
        }
        Err(ureq::Error::Status(409, _)) => Ok(()),
        Err(ureq::Error::Status(200, response)) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(())
        }
        Err(err) => Err(http_err(err)),
    }
}

fn put_envelope(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], wire: &[u8]) -> Result<(u64, u64), String> {
    let body = json!({
        "wire": base64_encode(wire),
        "size_class": size_class(wire.len()),
    });
    let url = format!("{server}/v1/mailboxes/{}/envelopes", hex::encode(mailbox));
    let response = agent
        .put(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(token)))
        .set("X-Luar-Relay", "outbox")
        .send_json(body)
        .map_err(|err| http_err(err))?;
    let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
    let seq = parsed.get("seq").and_then(|v| v.as_u64()).ok_or_else(|| "The mailbox did not accept the note.".to_string())?;
    let fallback = now_secs().saturating_add(RELAY_SECS);
    let until = parsed.get("expires_at").and_then(|v| v.as_u64()).map(|ms| ms / 1000).unwrap_or(fallback);
    Ok((seq, until.max(now_secs())))
}

fn stamp_presence(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<(), String> {
    let url = format!("{server}/v1/mailboxes/{}/presence", hex::encode(mailbox));
    match agent.post(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).send_json(json!({})) {
        Ok(response) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(())
        }
        Err(ureq::Error::Status(404, _)) => Ok(()),
        Err(err) => Err(http_err(err)),
    }
}

fn presence_of(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<(bool, bool), String> {
    let url = format!("{server}/v1/mailboxes/{}/presence", hex::encode(mailbox));
    match agent.get(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).call() {
        Ok(response) => {
            let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
            let fresh = parsed.get("fresh").and_then(|v| v.as_bool()).unwrap_or(false);
            let seen_at = parsed.get("seen_at").and_then(|v| v.as_u64()).unwrap_or(0);
            let now = now_ms();
            let age = now.saturating_sub(seen_at);
            let online = seen_at > 0 && now + 5_000 >= seen_at && age <= 50_000;
            Ok((fresh, online))
        }
        Err(ureq::Error::Status(404, _)) => Ok((false, false)),
        Err(err) => Err(http_err(err)),
    }
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn deadline_passed(deadline: Instant) -> bool {
    Instant::now() >= deadline
}

fn post_saw(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], cursor: u64) -> Result<bool, String> {
    let url = format!("{server}/v1/mailboxes/{}/saw", hex::encode(mailbox));
    match agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(token)))
        .send_json(json!({"cursor": cursor}))
    {
        Ok(response) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(true)
        }
        Err(ureq::Error::Status(404, _)) => Ok(false),
        Err(err) => Err(http_err(err)),
    }
}

fn get_saw(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<Option<u64>, String> {
    let url = format!("{server}/v1/mailboxes/{}/saw", hex::encode(mailbox));
    match agent.get(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).call() {
        Ok(response) => {
            let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
            Ok(Some(parsed.get("cursor").and_then(|v| v.as_u64()).unwrap_or(0)))
        }
        Err(ureq::Error::Status(404, _)) => Ok(None),
        Err(err) => Err(http_err(err)),
    }
}

fn list_receipts(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<Vec<String>, String> {
    let url = format!("{server}/v1/mailboxes/{}/receipts", hex::encode(mailbox));
    match agent.get(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).call() {
        Ok(response) => {
            let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
            Ok(parsed
                .get("digests")
                .and_then(|v| v.as_array())
                .map(|rows| rows.iter().filter_map(|v| v.as_str().map(str::to_string)).collect())
                .unwrap_or_default())
        }
        Err(ureq::Error::Status(404, _)) => Ok(Vec::new()),
        Err(err) => Err(http_err(err)),
    }
}

fn forget_receipts(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], digests: &[String]) -> Result<(), String> {
    let url = format!("{server}/v1/mailboxes/{}/receipts", hex::encode(mailbox));
    match agent.post(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).send_json(json!({"digests": digests})) {
        Ok(response) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(())
        }
        Err(ureq::Error::Status(404, _)) => Ok(()),
        Err(err) => Err(http_err(err)),
    }
}

fn get_envelopes(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], after: u64) -> Result<Vec<Value>, String> {
    let url = format!("{server}/v1/mailboxes/{}/envelopes?after={after}", hex::encode(mailbox));
    let response = agent
        .get(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(token)))
        .call()
        .map_err(|err| http_err(err))?;
    let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
    Ok(parsed.get("envelopes").and_then(|v| v.as_array()).cloned().unwrap_or_default())
}

fn ack_envelope(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], seq: u64) -> Result<(), String> {
    let url = format!("{server}/v1/mailboxes/{}/envelopes/{seq}/ack", hex::encode(mailbox));
    agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(token)))
        .send_json(json!({}))
        .map(|_| ())
        .map_err(|err| http_err(err))
}

fn http_err(err: ureq::Error) -> String {
    match err {
        ureq::Error::Status(code, response) => {
            let body = response.into_string().unwrap_or_default();
            let parsed: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
            let reason = parsed.get("error").and_then(|v| v.as_str()).unwrap_or("");
            match (code, reason) {
                (401, _) => "The mailbox refused this phone.".into(),
                (413, _) => "That note is larger than the mailbox allows.".into(),
                (429, _) => "Too many tries. Wait a moment and Luar will retry.".into(),
                (503, _) => "The mailbox is busy. The note stays on this phone and Luar will try again.".into(),
                (_, "quota") => "The mailbox is full. The other phone needs to open Luar.".into(),
                _ => format!("The mailbox answered {code}."),
            }
        }
        _ => "Luar cannot reach the mailbox. The note stays on this phone until it can.".into(),
    }
}

pub fn post_gone(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<bool, String> {
    let url = format!("{server}/v1/mailboxes/{}/gone", hex::encode(mailbox));
    match agent.post(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).send_json(json!({})) {
        Ok(response) => {
            let _ = response.into_string().unwrap_or_default();
            Ok(true)
        }
        Err(ureq::Error::Status(404, _)) => Ok(false),
        Err(err) => Err(http_err(err)),
    }
}

fn get_gone(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32]) -> Result<bool, String> {
    let url = format!("{server}/v1/mailboxes/{}/gone", hex::encode(mailbox));
    match agent.get(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).call() {
        Ok(response) => {
            let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
            Ok(parsed.get("gone").and_then(|v| v.as_bool()).unwrap_or(false))
        }
        Err(ureq::Error::Status(404, _)) => Ok(false),
        Err(err) => Err(http_err(err)),
    }
}

/// `true` when the mailbox copy is gone and this phone may forget the note.
/// `false` when the other phone already took it.
pub fn withdraw(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], digest: &str) -> Result<bool, String> {
    let url = format!("{server}/v1/mailboxes/{}/withdraw", hex::encode(mailbox));
    match agent.post(&url).set("Authorization", &format!("Bearer {}", hex::encode(token))).send_json(json!({"digest": digest})) {
        Ok(response) => {
            let parsed: Value = response.into_json().unwrap_or(Value::Null);
            Ok(!parsed.get("kept").and_then(|v| v.as_bool()).unwrap_or(false))
        }
        Err(ureq::Error::Status(404, _)) => Ok(true),
        Err(ureq::Error::Status(409, response)) => {
            let body = response.into_string().unwrap_or_default();
            if body.contains("kept") {
                Ok(false)
            } else {
                Err("The mailbox refused to take the note back.".into())
            }
        }
        Err(err) => Err(http_err(err)),
    }
}

pub(crate) fn base64_encode(bytes: &[u8]) -> String {
    const TABLE: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    let mut i = 0;
    while i + 3 <= bytes.len() {
        let n = ((bytes[i] as u32) << 16) | ((bytes[i + 1] as u32) << 8) | bytes[i + 2] as u32;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push(TABLE[((n >> 6) & 63) as usize] as char);
        out.push(TABLE[(n & 63) as usize] as char);
        i += 3;
    }
    if i < bytes.len() {
        let left = bytes.len() - i;
        let mut n = (bytes[i] as u32) << 16;
        if left == 2 {
            n |= (bytes[i + 1] as u32) << 8;
        }
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if left == 2 {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
            out.push('=');
        } else {
            out.push('=');
            out.push('=');
        }
    }
    out
}

pub(crate) fn base64_decode(text: &str) -> Result<Vec<u8>, String> {
    fn val(byte: u8) -> Result<u8, String> {
        match byte {
            b'A'..=b'Z' => Ok(byte - b'A'),
            b'a'..=b'z' => Ok(byte - b'a' + 26),
            b'0'..=b'9' => Ok(byte - b'0' + 52),
            b'+' => Ok(62),
            b'/' => Ok(63),
            _ => Err("The mailbox returned a damaged note.".into()),
        }
    }
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'=' {
            break;
        }
        let remain = bytes[i..].iter().take(4).take_while(|b| **b != b'=').count();
        if remain < 2 {
            break;
        }
        let a = val(bytes[i])?;
        let b = val(bytes[i + 1])?;
        let c = if remain > 2 { val(bytes[i + 2])? } else { 0 };
        let d = if remain > 3 { val(bytes[i + 3])? } else { 0 };
        let n = ((a as u32) << 18) | ((b as u32) << 12) | ((c as u32) << 6) | d as u32;
        out.push((n >> 16) as u8);
        if remain > 2 {
            out.push((n >> 8) as u8);
        }
        if remain > 3 {
            out.push(n as u8);
        }
        i += 4;
    }
    Ok(out)
}

pub fn agent() -> ureq::Agent {
    ureq::AgentBuilder::new().timeout(Duration::from_secs(6)).build()
}
