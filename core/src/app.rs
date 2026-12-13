//! The phone-facing session. Commands are rare. QR frames go through
//! `next_qr` and `ingest_luma`, which never open the network.

use crate::ceremony::{self, Produced, Receiving, Showing};
use crate::chat::Chat;
use crate::net;
use crate::proto::{self, *};
use fs2::FileExt;
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use zeroize::Zeroize;

enum Ritual {
    Idle,
    Show(Showing),
    Recv(Receiving),
}

struct Inner {
    root: PathBuf,
    key: [u8; 32],
    _lock: std::fs::File,
    agent: ureq::Agent,
    server: String,
    ritual: Ritual,
}

pub struct Core {
    inner: Mutex<Inner>,
}

impl Core {
    pub fn open(root: &Path, key: &[u8; 32]) -> Result<Self, String> {
        fs::create_dir_all(root).map_err(|err| err.to_string())?;
        fs::create_dir_all(root.join("chats")).map_err(|err| err.to_string())?;
        let lock = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .open(root.join("luar.lock"))
            .map_err(|err| err.to_string())?;
        lock.try_lock_exclusive().map_err(|_| "Luar is already running. Close the other window and try again.".to_string())?;
        let server = include_str!("server.txt").trim().to_string();
        Ok(Self {
            inner: Mutex::new(Inner {
                root: root.to_path_buf(),
                key: *key,
                _lock: lock,
                agent: net::agent(),
                server,
                ritual: Ritual::Idle,
            }),
        })
    }

    pub fn command(&self, request: &Value) -> Value {
        let mut inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        match dispatch(&mut inner, request) {
            Ok(value) => value,
            Err(err) => json!({"ok": false, "error": err}),
        }
    }

    pub fn next_qr(&self, out: &mut [u8]) -> Result<(i32, i32, i32, i32), String> {
        let mut inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        let Ritual::Show(show) = &mut inner.ritual else {
            return Err("Nothing is being shown.".into());
        };
        let tick = show.next_qr()?;
        if tick.modules.len() > out.len() {
            return Err("The QR buffer is too small.".into());
        }
        out[..tick.modules.len()].copy_from_slice(&tick.modules);
        Ok((tick.width as i32, tick.segment as i32, tick.total as i32, tick.round as i32))
    }

    pub fn ingest_luma(&self, luma: &[u8], width: i32, height: i32, stride: i32) -> Result<(i32, i32, i32), String> {
        let mut inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        let Ritual::Recv(recv) = &mut inner.ritual else {
            return Err("The camera is not in a meeting.".into());
        };
        let progress = recv.ingest_luma(luma, width as usize, height as usize, stride as usize)?;
        Ok((progress.done as i32, progress.total as i32, if progress.complete { 1 } else { 0 }))
    }
}

impl Drop for Inner {
    fn drop(&mut self) {
        self.key.zeroize();
    }
}

fn dispatch(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let op = request.get("op").and_then(|v| v.as_str()).unwrap_or("");
    match op {
        "list" => Ok(json!({"ok": true, "chats": list_chats(inner)?})),
        "preview" => {
            let conv = need_str(request, "conv")?;
            let kind = kind_of(need_str(request, "kind")?)?;
            let len = request.get("len").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            let chat = open_chat(inner, conv)?;
            let mut value = chat.preview(kind, len);
            value["ok"] = json!(value.get("ok").and_then(|v| v.as_bool()).unwrap_or(false));
            Ok(value)
        }
        "send" => {
            let conv = need_str(request, "conv")?;
            let kind = kind_of(need_str(request, "kind")?)?;
            let body = if kind == KIND_IMAGE {
                net::base64_decode(need_str(request, "body_b64")?)?
            } else {
                need_str(request, "text")?.as_bytes().to_vec()
            };
            let mut chat = open_chat(inner, conv)?;
            let sent = chat.send(kind, &body)?;
            Ok(json!({"ok": true, "cost": sent.cost, "balance": chat.balance_json()}))
        }
        "messages" => {
            let conv = need_str(request, "conv")?;
            let limit = request.get("limit").and_then(|v| v.as_u64()).unwrap_or(50) as usize;
            let chat = open_chat(inner, conv)?;
            let mut value = chat.messages_json(limit);
            value["ok"] = json!(true);
            value["balance"] = chat.balance_json();
            Ok(value)
        }
        "media" => {
            let conv = need_str(request, "conv")?;
            let id = need_str(request, "id")?;
            let dest = need_str(request, "dest")?;
            let chat = open_chat(inner, conv)?;
            chat.export_media(id, Path::new(dest))?;
            Ok(json!({"ok": true, "path": dest}))
        }
        "rename" => {
            let mut chat = open_chat(inner, need_str(request, "conv")?)?;
            chat.set_name(need_str(request, "name")?)?;
            Ok(json!({"ok": true, "balance": chat.balance_json()}))
        }
        "read" => {
            let mut chat = open_chat(inner, need_str(request, "conv")?)?;
            chat.mark_read()?;
            Ok(json!({"ok": true}))
        }
        "gift" => {
            let mut chat = open_chat(inner, need_str(request, "conv")?)?;
            let sent = chat.gift_block()?;
            Ok(json!({"ok": true, "cost": sent.cost, "balance": chat.balance_json()}))
        }
        "sync" => {
            let conv = request.get("conv").and_then(|v| v.as_str()).unwrap_or("");
            if conv.is_empty() {
                sync_all(inner)
            } else {
                let mut chat = open_chat(inner, conv)?;
                net::sync_chat(&mut chat, &inner.agent, &inner.server)
            }
        }
        "health" => {
            let ok = net::health(&inner.agent, &inner.server).unwrap_or(false);
            Ok(json!({"ok": true, "up": ok}))
        }
        "server" => Ok(json!({"ok": true, "url": inner.server})),
        "set_server" => {
            let url = need_str(request, "url")?;
            if !url.starts_with("https://") {
                return Err("The mailbox address has to be https.".into());
            }
            inner.server = url.trim_end_matches('/').to_string();
            Ok(json!({"ok": true}))
        }
        "start_receive" => {
            let size = request.get("size").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
            let conv = match request.get("conv").and_then(|v| v.as_str()) {
                Some(text) if !text.is_empty() => decode_hex_16(text)?,
                _ => [0u8; 16],
            };
            let (recv, _request, width, modules) = Receiving::start(size, conv)?;
            let seconds = ceremony::normalize_size(size).map(|size| estimate_secs(size as u64)).unwrap_or(0);
            inner.ritual = Ritual::Recv(recv);
            Ok(json!({
                "ok": true,
                "width": width,
                "modules_b64": net::base64_encode(&modules),
                "seconds": seconds,
                "bytes": size,
            }))
        }
        "start_show" => {
            let request_bytes = net::base64_decode(need_str(request, "request_b64")?)?;
            let entropy = net::base64_decode(request.get("entropy_b64").and_then(|v| v.as_str()).unwrap_or(""))?;
            let show = Showing::start(&request_bytes, &entropy)?;
            let summary = show.summary();
            inner.ritual = Ritual::Show(show);
            Ok(json!({"ok": true, "summary": summary}))
        }
        "finish_show" => finish_show(inner),
        "finish_receive" => finish_receive(inner),
        "cancel" => {
            inner.ritual = Ritual::Idle;
            Ok(json!({"ok": true}))
        }
        "presets" => Ok(json!({
            "ok": true,
            "presets": presets(),
        })),
        _ => Err("Unknown command.".into()),
    }
}

fn presets() -> Vec<Value> {
    [256 * 1024u32, 1024 * 1024, 5 * 1024 * 1024, 25 * 1024 * 1024]
        .into_iter()
        .map(|size| {
            let notes = size as u64 / cost_of(40) as u64;
            json!({
                "bytes": size,
                "seconds": estimate_secs(size as u64),
                "notes": notes,
                "label": match size {
                    262144 => "Quick",
                    1048576 => "1 MB",
                    5242880 => "5 MB",
                    _ => "25 MB",
                }
            })
        })
        .collect()
}

fn list_chats(inner: &Inner) -> Result<Vec<Value>, String> {
    let mut rows = Vec::new();
    let dir = inner.root.join("chats");
    let entries = fs::read_dir(&dir).map_err(|err| err.to_string())?;
    for entry in entries.flatten() {
        if entry.file_type().map(|kind| kind.is_dir()).unwrap_or(false) {
            if let Ok(row) = Chat::peek(&entry.path(), &inner.key) {
                rows.push(row);
            }
        }
    }
    rows.sort_by(|a, b| b.get("at").and_then(|v| v.as_u64()).unwrap_or(0).cmp(&a.get("at").and_then(|v| v.as_u64()).unwrap_or(0)));
    Ok(rows)
}

fn open_chat(inner: &Inner, conv: &str) -> Result<Chat, String> {
    if conv.len() != 32 || !conv.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("That chat id is not valid.".into());
    }
    Chat::open(&inner.root.join("chats").join(conv), &inner.key)
}

fn sync_all(inner: &Inner) -> Result<Value, String> {
    let mut sent = 0;
    let mut got = 0;
    let mut errors = Vec::new();
    for row in list_chats(inner)? {
        let Some(conv) = row.get("conv").and_then(|v| v.as_str()) else { continue };
        let mut chat = open_chat(inner, conv)?;
        match net::sync_chat(&mut chat, &inner.agent, &inner.server) {
            Ok(value) => {
                sent += value.get("sent").and_then(|v| v.as_u64()).unwrap_or(0);
                got += value.get("got").and_then(|v| v.as_u64()).unwrap_or(0);
            }
            Err(err) => errors.push(err),
        }
    }
    Ok(json!({"ok": errors.is_empty(), "sent": sent, "got": got, "error": errors.first().cloned().unwrap_or_default()}))
}

fn finish_show(inner: &mut Inner) -> Result<Value, String> {
    let ritual = std::mem::replace(&mut inner.ritual, Ritual::Idle);
    let Ritual::Show(show) = ritual else {
        return Err("There is no screen to finish.".into());
    };
    match show.finish() {
        Produced::New(pair) => {
            let conv = hex::encode(pair.conv);
            let dir = inner.root.join("chats").join(&conv);
            Chat::create(&dir, &inner.key, 0, &pair)?;
            let mut chat = Chat::open(&dir, &inner.key)?;
            let _ = chat.send(KIND_SERVICE, b"Luarzinho matches.");
            Ok(json!({"ok": true, "conv": conv, "name": "In person"}))
        }
        Produced::Extension { conv, bytes } => {
            let id = hex::encode(conv);
            let mut chat = open_chat(inner, &id)?;
            chat.append_pad(&bytes)?;
            Ok(json!({"ok": true, "conv": id, "added": bytes.len()}))
        }
    }
}

fn finish_receive(inner: &mut Inner) -> Result<Value, String> {
    let ritual = std::mem::replace(&mut inner.ritual, Ritual::Idle);
    let Ritual::Recv(recv) = ritual else {
        return Err("There is no camera meeting to finish.".into());
    };
    match recv.finish()? {
        Produced::New(pair) => {
            let conv = hex::encode(pair.conv);
            Chat::create(&inner.root.join("chats").join(&conv), &inner.key, 1, &pair)?;
            Ok(json!({"ok": true, "conv": conv, "name": "In person"}))
        }
        Produced::Extension { conv, bytes } => {
            let id = hex::encode(conv);
            let mut chat = open_chat(inner, &id)?;
            chat.append_pad(&bytes)?;
            Ok(json!({"ok": true, "conv": id, "added": bytes.len()}))
        }
    }
}

fn kind_of(name: &str) -> Result<u8, String> {
    match name {
        "text" => Ok(KIND_TEXT),
        "reaction" => Ok(KIND_REACTION),
        "sticker" => Ok(KIND_STICKER),
        "image" => Ok(KIND_IMAGE),
        "service" => Ok(KIND_SERVICE),
        _ => Err("Unknown note type.".into()),
    }
}

fn need_str<'a>(value: &'a Value, key: &str) -> Result<&'a str, String> {
    value.get(key).and_then(|v| v.as_str()).ok_or_else(|| format!("Missing {key}."))
}

fn decode_hex_16(text: &str) -> Result<[u8; 16], String> {
    let bytes = hex::decode(text).map_err(|_| "That chat id is not valid.".to_string())?;
    let mut out = [0u8; 16];
    if bytes.len() != 16 {
        return Err("That chat id is not valid.".into());
    }
    out.copy_from_slice(&bytes);
    Ok(out)
}

// Silence unused import if a future edit drops a direct proto call.
#[allow(dead_code)]
fn _pow_bits() -> u32 {
    proto::POW_BITS
}
