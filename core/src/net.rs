//! One mailbox poll per call. The QR tick never reaches this module.
//! Puts, the inbox, receipts, and presence share one round trip.
//! Acks are for the page saved on the previous poll, so a lost reply
//! cannot delete a note this phone has not stored yet. `with_chat` is
//! the only time the pad is open. Tokens stay here.

use crate::chat::Chat;
use crate::proto::{self, now_secs, size_class, RELAY_SECS};
use serde_json::{json, Value};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Opens one chat for a short critical section. Network calls stay outside it.
pub trait OpenChat {
    fn with_chat<R>(&mut self, f: impl FnOnce(&mut Chat) -> Result<R, String>) -> Result<R, String>;
}

pub fn sync_releasing(touch: &mut impl OpenChat, agent: &ureq::Agent, server: &str, deadline: Instant, wait_ms: u64) -> Result<Value, String> {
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
            touch.with_chat(|chat| remember_upload_failure(chat, &err))?;
        } else if !deadline_passed(deadline) {
            touch.with_chat(|chat| chat.set_registered())?;
        }
    }
    let snap = touch.with_chat(|chat| {
        let (out_box, out_token) = chat.outbox_token()?;
        let (in_box, in_token) = chat.inbox_token()?;
        let now = now_secs();
        Ok((
            out_box,
            out_token,
            in_box,
            in_token,
            fit_uploads(chat.due_uploads(now, chat.relay_ready())),
            chat.last_seq(),
            chat.saw_to_publish(),
            chat.queued_acks(),
            chat.queued_forgets(),
        ))
    })?;
    let (out_box, out_token, in_box, in_token, mut uploads, after, cursor, queued_acks, queued_forgets) = snap;
    uploads = touch.with_chat(|chat| {
        Ok(uploads.into_iter().filter(|(id, _)| chat.still_queued(id)).collect::<Vec<_>>())
    })?;
    // Acks leave on the next poll. Waiting again would hide the receipt.
    let wait = if queued_acks.is_empty() { wait_ms } else { 0 };
    let page = match retry_busy(|| poll_once(agent, server, &out_box, &out_token, &in_box, &in_token, &uploads, after, &queued_acks, &queued_forgets, cursor, wait)) {
        Ok(page) => page,
        Err(err) if err.contains("answered 404") => return sync_separate(touch, agent, server, deadline),
        Err(err) => return Err(err),
    };
    let mut sent = 0u64;
    for (index, (id, wire)) in uploads.iter().enumerate() {
        match page.puts.get(index).map(interpret_put).unwrap_or(Err("The mailbox did not accept the note.".into())) {
            Ok((seq, until)) => {
                if finish_put(touch, agent, server, &out_box, &out_token, id, wire, seq, until)? {
                    sent += 1;
                }
            }
            Err(err) => {
                touch.with_chat(|chat| chat.note_fail(id, &err))?;
            }
        }
    }
    if !page.receipts.is_empty() {
        touch.with_chat(|chat| chat.settle_outbox(&page.receipts))?;
    }
    if page.saw_posted {
        if let Some(cursor) = cursor {
            touch.with_chat(|chat| chat.mark_saw_published(cursor))?;
        }
    }
    if let Some(peer) = page.saw {
        touch.with_chat(|chat| chat.raise_peer_saw(peer))?;
    }
    if page.gone {
        touch.with_chat(|chat| chat.mark_peer_gone())?;
    }
    touch.with_chat(|chat| chat.set_peer_online(page.online))?;
    let previous_done = queued_acks.iter().all(|seq| page.acked.contains(seq));
    let mut last = after;
    let mut next_acks = Vec::new();
    if previous_done {
        if let Some(max) = queued_acks.iter().copied().max() {
            last = last.max(max);
        }
    } else {
        next_acks = queued_acks;
    }
    let mut got = 0u64;
    let accepted = page_wires(&page.envelopes)?;
    let stored = touch.with_chat(|chat| {
        let mut count = 0u64;
        for (_, bytes) in &accepted {
            chat.accept(bytes)?;
            count += 1;
        }
        Ok(count)
    })?;
    got += stored;
    if previous_done {
        for (seq, _) in &accepted {
            next_acks.push(*seq);
        }
    }
    touch.with_chat(|chat| {
        chat.finish_poll(last, &next_acks, &page.receipts, page.fresh)?;
        chat.settle_outbox(&[])?;
        Ok(poll_result(chat, sent, got, false))
    })
}

struct PollPage {
    puts: Vec<Value>,
    acked: Vec<u64>,
    envelopes: Vec<Value>,
    receipts: Vec<String>,
    saw: Option<u64>,
    saw_posted: bool,
    gone: bool,
    fresh: bool,
    online: bool,
}

/// Puts waiting notes without waiting for the inbox poll. The chat screen can
/// call this while a long poll is already in flight, so a new note leaves at once.
pub fn flush_uploads(touch: &mut impl OpenChat, agent: &ureq::Agent, server: &str, deadline: Instant) -> Result<Value, String> {
    if deadline_passed(deadline) {
        return touch.with_chat(|chat| Ok(poll_result(chat, 0, 0, false)));
    }
    let registered = touch.with_chat(|chat| Ok(chat.registered()))?;
    if !registered {
        return touch.with_chat(|chat| Ok(poll_result(chat, 0, 0, false)));
    }
    let now = now_secs();
    let snap = touch.with_chat(|chat| {
        let (out_box, out_token) = chat.outbox_token()?;
        Ok((out_box, out_token, fit_uploads(chat.due_uploads(now, chat.relay_ready()))))
    })?;
    let (out_box, out_token, mut uploads) = snap;
    uploads = touch.with_chat(|chat| {
        Ok(uploads.into_iter().filter(|(id, _)| chat.still_queued(id)).collect::<Vec<_>>())
    })?;
    let mut sent = 0u64;
    for (id, wire) in uploads {
        if deadline_passed(deadline) {
            break;
        }
        match retry_busy(|| put_envelope(agent, server, &out_box, &out_token, &wire)) {
            Ok((seq, until)) => {
                if finish_put(touch, agent, server, &out_box, &out_token, &id, &wire, seq, until)? {
                    sent += 1;
                }
            }
            Err(err) => {
                touch.with_chat(|chat| chat.note_fail(&id, &err))?;
            }
        }
    }
    touch.with_chat(|chat| Ok(poll_result(chat, sent, 0, false)))
}

fn fit_uploads(uploads: Vec<(String, Vec<u8>)>) -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    let mut bytes = 0usize;
    for item in uploads {
        let next = bytes + item.1.len() / 3 * 4 + 128;
        if !out.is_empty() && next > 4_500_000 {
            break;
        }
        bytes = next;
        out.push(item);
    }
    out
}

fn interpret_put(item: &Value) -> Result<(u64, u64), String> {
    if item.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        let reason = item.get("error").and_then(|v| v.as_str()).unwrap_or("");
        return Err(match reason {
            "quota" => "The mailbox is full. The other phone needs to open Luar.".into(),
            "rate" => "Too many tries. Wait a moment and Luar will try again.".into(),
            "size" => "That note is larger than the mailbox allows.".into(),
            _ => "The mailbox did not accept the note.".into(),
        });
    }
    let seq = item.get("seq").and_then(|v| v.as_u64()).ok_or_else(|| "The mailbox did not accept the note.".to_string())?;
    let fallback = now_secs().saturating_add(RELAY_SECS);
    let until = item.get("expires_at").and_then(|v| v.as_u64()).map(|ms| ms / 1000).unwrap_or(fallback);
    Ok((seq, until.max(now_secs())))
}

fn poll_once(
    agent: &ureq::Agent,
    server: &str,
    out_box: &[u8; 16],
    out_token: &[u8; 32],
    in_box: &[u8; 16],
    in_token: &[u8; 32],
    uploads: &[(String, Vec<u8>)],
    after: u64,
    acks: &[u64],
    forgets: &[String],
    cursor: Option<u64>,
    wait_ms: u64,
) -> Result<PollPage, String> {
    let puts: Vec<Value> = uploads
        .iter()
        .map(|(_, wire)| json!({"wire": base64_encode(wire), "size_class": size_class(wire.len())}))
        .collect();
    let body = json!({
        "inbox": hex::encode(in_box),
        "read_token": hex::encode(in_token),
        "puts": puts,
        "after": after,
        "acks": acks,
        "forget": forgets,
        "saw": cursor,
        "wait_ms": wait_ms,
    });
    let url = format!("{server}/v1/mailboxes/{}/poll", hex::encode(out_box));
    let response = agent
        .post(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(out_token)))
        .send_json(body)
        .map_err(http_err)?;
    let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
    let puts = parsed.get("puts").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let acked = parsed
        .get("acked")
        .and_then(|v| v.as_array())
        .map(|rows| rows.iter().filter_map(|v| v.as_u64()).collect())
        .unwrap_or_default();
    let envelopes = parsed.get("envelopes").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let receipts = parsed
        .get("receipts")
        .and_then(|v| v.as_array())
        .map(|rows| rows.iter().filter_map(|v| v.as_str().map(str::to_string)).collect())
        .unwrap_or_default();
    let saw = parsed.get("saw").and_then(|v| v.as_u64());
    let saw_posted = parsed.get("saw_posted").and_then(|v| v.as_bool()).unwrap_or(false);
    let gone = parsed.get("gone").and_then(|v| v.as_bool()).unwrap_or(false);
    let fresh = parsed.get("fresh").and_then(|v| v.as_bool()).unwrap_or(false);
    let seen_at = parsed.get("seen_at").and_then(|v| v.as_u64()).unwrap_or(0);
    let online = peer_is_here(seen_at, now_ms());
    Ok(PollPage { puts, acked, envelopes, receipts, saw, saw_posted, gone, fresh, online })
}

fn sync_separate(touch: &mut impl OpenChat, agent: &ureq::Agent, server: &str, deadline: Instant) -> Result<Value, String> {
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
    let snap = touch.with_chat(|chat| {
        let (out_box, out_token) = chat.outbox_token()?;
        let (in_box, in_token) = chat.inbox_token()?;
        Ok((
            out_box,
            out_token,
            in_box,
            in_token,
            chat.due_uploads(now, false),
            chat.last_seq(),
            chat.saw_to_publish(),
        ))
    })?;
    let (out_box, out_token, in_box, in_token, uploads, after, cursor) = snap;
    let uploads = touch.with_chat(|chat| {
        Ok(uploads.into_iter().filter(|(id, _)| chat.still_queued(id)).collect::<Vec<_>>())
    })?;
    let upload_wires = uploads.clone();
    let server_put = server.to_string();
    let server_get = server.to_string();
    let server_rest = server.to_string();
    // One open chat polls about once a second. This wave is a handful of
    // mailbox calls, at most 20 notes, run together. The pad is not open.
    let wave = std::thread::scope(|scope| {
        let agent_put = agent.clone();
        let puts = scope.spawn(move || {
            let mut done = Vec::new();
            for (id, wire) in uploads {
                if deadline_passed(deadline) {
                    break;
                }
                let result = retry_busy(|| put_envelope(&agent_put, &server_put, &out_box, &out_token, &wire));
                done.push((id, result));
            }
            done
        });
        let agent_get = agent.clone();
        let inbox = scope.spawn(move || retry_busy(|| get_envelopes(&agent_get, &server_get, &in_box, &in_token, after)));
        let reach = "Luar cannot reach the mailbox. The note stays on this phone until it can.";
        let agent_receipts = agent.clone();
        let server_receipts = server_rest.clone();
        let receipts = scope.spawn(move || list_receipts(&agent_receipts, &server_receipts, &out_box, &out_token));
        let agent_post = agent.clone();
        let server_post = server_rest.clone();
        let posted = scope.spawn(move || {
            if let Some(cursor) = cursor { post_saw(&agent_post, &server_post, &in_box, &in_token, cursor) } else { Ok(false) }
        });
        let agent_saw = agent.clone();
        let server_saw = server_rest.clone();
        let saw = scope.spawn(move || get_saw(&agent_saw, &server_saw, &out_box, &out_token));
        let agent_gone = agent.clone();
        let server_gone = server_rest.clone();
        let gone = scope.spawn(move || get_gone(&agent_gone, &server_gone, &in_box, &in_token));
        let agent_here = agent.clone();
        let server_here = server_rest;
        let here = scope.spawn(move || {
            let _ = stamp_presence(&agent_here, &server_here, &out_box, &out_token);
            presence_of(&agent_here, &server_here, &in_box, &in_token)
        });
        let uploaded = puts.join().unwrap_or_default();
        let fetched = inbox.join().unwrap_or(Err(reach.into()));
        let delivery = (
            receipts.join().unwrap_or(Err(reach.into())),
            posted.join().unwrap_or(Ok(false)),
            saw.join().unwrap_or(Ok(None)),
            gone.join().unwrap_or(Ok(false)),
            here.join().unwrap_or(Ok((false, false))),
        );
        (uploaded, fetched, delivery)
    });
    let (uploaded, fetched, (receipts, posted_saw, peer_saw, gone, presence)) = wave;
    for (id, result) in uploaded {
        match result {
            Ok((seq, until)) => {
                let wire = upload_wires.iter().find(|(row, _)| row == &id).map(|(_, wire)| wire.as_slice()).unwrap_or(&[]);
                if finish_put(touch, agent, server, &out_box, &out_token, &id, wire, seq, until)? {
                    sent += 1;
                }
            }
            Err(err) => {
                touch.with_chat(|chat| chat.note_fail(&id, &err))?;
            }
        }
    }
    let mut pending = Vec::new();
    if let Ok(envelopes) = fetched {
        for item in envelopes {
            let seq = item.get("seq").and_then(|v| v.as_u64()).unwrap_or(0);
            let wire = item.get("wire").and_then(|v| v.as_str()).unwrap_or("");
            pending.push((seq, base64_decode(wire)?));
        }
        if pending.iter().any(|(_, bytes)| bytes.is_empty()) {
            return Err("The mailbox returned an unfinished envelope.".into());
        }
        let accepted = touch.with_chat(|chat| {
            let mut count = 0u64;
            for (_, bytes) in &pending {
                chat.accept(bytes)?;
                count += 1;
            }
            Ok(count)
        })?;
        got += accepted;
    }
    if let Ok(digests) = receipts {
        touch.with_chat(|chat| chat.settle_outbox(&digests))?;
        if !digests.is_empty() {
            let _ = forget_receipts(agent, server, &out_box, &out_token, &digests);
        }
    }
    if posted_saw.unwrap_or(false) {
        if let Some(cursor) = cursor {
            touch.with_chat(|chat| chat.mark_saw_published(cursor))?;
        }
    }
    if let Ok(Some(cursor)) = peer_saw {
        touch.with_chat(|chat| chat.raise_peer_saw(cursor))?;
    }
    if gone.unwrap_or(false) {
        touch.with_chat(|chat| chat.mark_peer_gone())?;
    }
    if let Ok((fresh, online)) = presence {
        touch.with_chat(|chat| chat.set_peer_online(online))?;
        if fresh && !deadline_passed(deadline) {
            let again = touch.with_chat(|chat| Ok(chat.due_uploads(now_secs(), true)))?;
            for (id, wire) in again {
                if deadline_passed(deadline) {
                    break;
                }
                match retry_busy(|| put_envelope(agent, server, &out_box, &out_token, &wire)) {
                    Ok((seq, until)) => {
                        if finish_put(touch, agent, server, &out_box, &out_token, &id, &wire, seq, until)? {
                            sent += 1;
                        }
                    }
                    Err(err) => {
                        touch.with_chat(|chat| chat.note_fail(&id, &err))?;
                    }
                }
            }
        }
    }
    // The receiver already shows the note once it is accepted. The ack is what
    // lets the sender leave "sending", so it is not dropped when the download
    // used the deadline. One wave, at most one page.
    let ack_ids: Vec<u64> = pending.iter().map(|(seq, _)| *seq).collect();
    let acked = std::thread::scope(|scope| {
        let mut handles = Vec::new();
        for seq in ack_ids {
            let agent_ack = agent.clone();
            let server_ack = server.to_string();
            handles.push(scope.spawn(move || ack_envelope(&agent_ack, &server_ack, &in_box, &in_token, seq).is_ok()));
        }
        handles.into_iter().map(|handle| handle.join().unwrap_or(false)).collect::<Vec<_>>()
    });
    let mut last = after;
    let mut ack_at = 0usize;
    for (seq, _) in &pending {
        if ack_at >= acked.len() || !acked[ack_at] {
            break;
        }
        ack_at += 1;
        last = last.max(*seq);
    }
    touch.with_chat(|chat| {
        chat.set_last_seq(last)?;
        chat.settle_outbox(&[])?;
        Ok(poll_result(chat, sent, got, false))
    })
}

fn poll_result(chat: &Chat, sent: u64, got: u64, drop_it: bool) -> Value {
    json!({"ok": true, "sent": sent, "got": got, "drop": drop_it, "warning": chat.warning()})
}

/// An empty wire is an unfinished envelope, not a hole the cursor may cross.
fn page_wires(envelopes: &[Value]) -> Result<Vec<(u64, Vec<u8>)>, String> {
    let mut accepted = Vec::new();
    for item in envelopes {
        let seq = item.get("seq").and_then(|v| v.as_u64()).unwrap_or(0);
        let wire = item.get("wire").and_then(|v| v.as_str()).unwrap_or("");
        let bytes = base64_decode(wire)?;
        if bytes.is_empty() {
            return Err("The mailbox returned an unfinished envelope.".into());
        }
        accepted.push((seq, bytes));
    }
    Ok(accepted)
}

/// After the mailbox accepts a copy, drop it again if this phone already cancelled the note.
fn finish_put(
    touch: &mut impl OpenChat,
    agent: &ureq::Agent,
    server: &str,
    mailbox: &[u8; 16],
    token: &[u8; 32],
    id: &str,
    wire: &[u8],
    seq: u64,
    until: u64,
) -> Result<bool, String> {
    let alive = touch.with_chat(|chat| Ok(chat.still_queued(id)))?;
    if !alive {
        if !wire.is_empty() {
            let digest = hex::encode(blake3::hash(wire).as_bytes());
            let _ = retry_busy(|| withdraw(agent, server, mailbox, token, &digest));
        }
        return Ok(false);
    }
    touch.with_chat(|chat| chat.mark_on_relay(id, seq, until))?;
    Ok(true)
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
            Ok((fresh, peer_is_here(seen_at, now_ms())))
        }
        Err(ureq::Error::Status(404, _)) => Ok((false, false)),
        Err(err) => Err(http_err(err)),
    }
}

/// The other phone counts as here when it touched its mailbox within the last
/// 90 seconds. A background check is 20 seconds apart, so one slow or missed
/// check does not paint the dot empty.
pub fn peer_is_here(seen_at: u64, now: u64) -> bool {
    seen_at > 0 && now.saturating_add(5_000) >= seen_at && now.saturating_sub(seen_at) <= 90_000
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

#[cfg(test)]
mod tests {
    use super::{page_wires, peer_is_here};
    use serde_json::json;

    #[test]
    fn a_recent_mailbox_touch_counts_as_here() {
        let now = 1_000_000;
        assert!(peer_is_here(now - 20_000, now));
        assert!(peer_is_here(now - 90_000, now));
        assert!(!peer_is_here(now - 90_001, now));
        assert!(!peer_is_here(0, now));
        assert!(!peer_is_here(now + 6_000, now));
    }

    #[test]
    fn an_unfinished_envelope_does_not_become_a_page() {
        let page = vec![json!({"seq": 4, "wire": ""})];
        let err = page_wires(&page).unwrap_err();
        assert!(err.contains("unfinished"), "{err}");
        let full = vec![json!({"seq": 5, "wire": "YQ=="})];
        assert_eq!(page_wires(&full).unwrap(), vec![(5, b"a".to_vec())]);
    }
}

pub fn agent() -> ureq::Agent {
    // A cold mailbox opens Mongo before it can answer. Three seconds gave up
    // while that was still happening, and the note looked refused.
    // A poll may wait for the next note. Ten seconds cut that wait off
    // while the mailbox was still holding the request.
    ureq::AgentBuilder::new().timeout(Duration::from_secs(16)).build()
}
