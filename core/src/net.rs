//! One mailbox poll per call. The QR tick never reaches this module.
//! Tokens stay here; the UI receives statuses and plaintext only.

use crate::chat::Chat;
use crate::proto::{self, size_class};
use serde_json::{json, Value};
use std::time::Duration;

pub fn sync_chat(chat: &mut Chat, agent: &ureq::Agent, server: &str) -> Result<Value, String> {
    if !chat.registered() {
        for (id, read, write) in chat.both_mailboxes()? {
            create_mailbox(agent, server, &id, &read, &write)?;
        }
        chat.set_registered()?;
    }
    let mut sent = 0;
    let (out_box, out_token) = chat.outbox_token()?;
    for (id, wire, on_server, _) in chat.take_outbox() {
        if on_server || wire.is_empty() {
            continue;
        }
        let seq = put_envelope(agent, server, &out_box, &out_token, &wire)?;
        chat.mark_on_server(&id, seq)?;
        sent += 1;
    }
    let (in_box, in_token) = chat.inbox_token()?;
    let envelopes = get_envelopes(agent, server, &in_box, &in_token, chat.last_seq())?;
    let mut got = 0;
    let mut last = chat.last_seq();
    for item in envelopes {
        let seq = item.get("seq").and_then(|v| v.as_u64()).unwrap_or(0);
        let wire = item.get("wire").and_then(|v| v.as_str()).unwrap_or("");
        let bytes = base64_decode(wire)?;
        if !bytes.is_empty() {
            chat.accept(&bytes)?;
            got += 1;
            ack_envelope(agent, server, &in_box, &in_token, seq)?;
        }
        last = last.max(seq);
    }
    chat.set_last_seq(last)?;
    Ok(json!({"ok": true, "sent": sent, "got": got, "warning": chat.warning()}))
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

fn put_envelope(agent: &ureq::Agent, server: &str, mailbox: &[u8; 16], token: &[u8; 32], wire: &[u8]) -> Result<u64, String> {
    let body = json!({
        "wire": base64_encode(wire),
        "size_class": size_class(wire.len()),
    });
    let url = format!("{server}/v1/mailboxes/{}/envelopes", hex::encode(mailbox));
    let response = agent
        .put(&url)
        .set("Authorization", &format!("Bearer {}", hex::encode(token)))
        .send_json(body)
        .map_err(|err| http_err(err))?;
    let parsed: Value = response.into_json().map_err(|err| err.to_string())?;
    parsed.get("seq").and_then(|v| v.as_u64()).ok_or_else(|| "The mailbox did not accept the note.".to_string())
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
                (_, "quota") => "The mailbox is full. The other phone needs to open Luar.".into(),
                _ => format!("The mailbox answered {code}."),
            }
        }
        _ => "Luar cannot reach the mailbox. The note stays on this phone until it can.".into(),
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
    ureq::AgentBuilder::new().timeout(Duration::from_secs(20)).build()
}
