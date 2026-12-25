//! The phone-facing session. Commands are rare. QR frames go through
//! `next_qr` and `ingest_luma`, which never open the network.

use crate::ceremony::{self, Produced, Receiving, Showing};
use crate::near::NearMeet;
use crate::chat::Chat;
use crate::net;
use crate::proto::{self, *};
use fs2::FileExt;
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;
use std::time::SystemTime;
use zeroize::Zeroize;

enum Ritual {
    Idle,
    Show(Showing),
    Recv(Receiving),
    Near(NearMeet),
}

struct HeldChat {
    conv: String,
    chat: Chat,
    state_modified: Option<SystemTime>,
    pad_modified: Option<SystemTime>,
}

struct Inner {
    root: PathBuf,
    key: [u8; 32],
    _lock: std::fs::File,
    agent: ureq::Agent,
    server: String,
    ritual: Ritual,
    /// The chat currently on screen. Its pad stays in memory until the screen closes.
    hold: Option<String>,
    cached: Option<HeldChat>,
}

struct Job {
    luma: Vec<u8>,
    width: usize,
    height: usize,
    stride: usize,
    pixel: usize,
    ingest: bool,
    generation: u64,
}

#[derive(Default)]
struct Published {
    done: i32,
    total: i32,
    symbols: i32,
    complete: bool,
    fault: bool,
    payload: Vec<u8>,
}

struct Scan {
    stop: AtomicBool,
    generation: AtomicU64,
    job: Mutex<Option<Job>>,
    wake: Condvar,
    published: Mutex<Published>,
}

pub struct ScanView {
    pub done: i32,
    pub total: i32,
    pub symbols: i32,
    pub complete: bool,
    pub fault: bool,
    pub payload: Vec<u8>,
}

pub struct Core {
    inner: Arc<Mutex<Inner>>,
    scan: Arc<Scan>,
    worker: Mutex<Option<JoinHandle<()>>>,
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
        drop_leftover_chats(root)?;
        sweep_unused_pads(root)?;
        let server = include_str!("server.txt").trim().to_string();
        Ok(Self {
            inner: Arc::new(Mutex::new(Inner {
                root: root.to_path_buf(),
                key: *key,
                _lock: lock,
                agent: net::agent(),
                server,
                ritual: Ritual::Idle,
                hold: None,
                cached: None,
            })),
            scan: Arc::new(Scan {
                stop: AtomicBool::new(false),
                generation: AtomicU64::new(1),
                job: Mutex::new(None),
                wake: Condvar::new(),
                published: Mutex::new(Published::default()),
            }),
            worker: Mutex::new(None),
        })
    }

    pub fn command(&self, request: &Value) -> Value {
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.command_inner(request))) {
            Ok(value) => value,
            Err(_) => json!({"ok": false, "error": "Luar hit an unexpected error and stopped that step."}),
        }
    }

    fn command_inner(&self, request: &Value) -> Value {
        let op = request.get("op").and_then(|value| value.as_str()).unwrap_or("");
        if op == "health" {
            let (agent, server) = {
                let inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
                (inner.agent.clone(), inner.server.clone())
            };
            let ok = net::health(&agent, &server).unwrap_or(false);
            return json!({"ok": true, "up": ok});
        }
        if op == "sync" {
            return sync_op(&self.inner, request);
        }
        if op == "flush" {
            return flush_op(&self.inner, request);
        }
        let mut inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        if op == "start_receive" || op == "cancel" {
            self.scan.reset();
        }
        match dispatch(&mut inner, request) {
            Ok(value) => value,
            Err(err) => json!({"ok": false, "error": err}),
        }
    }

    /// Queue one camera frame and return. The finder runs on one background thread.
    pub fn submit_frame(&self, luma: &[u8], width: usize, height: usize, stride: usize, pixel: usize, ingest: bool) {
        if luma.len() > 8 * 1024 * 1024 || width == 0 || height == 0 {
            return;
        }
        self.ensure_worker();
        let generation = self.scan.generation.load(Ordering::SeqCst);
        let mut slot = self.scan.job.lock().unwrap_or_else(|err| err.into_inner());
        *slot = Some(Job {
            luma: luma.to_vec(),
            width,
            height,
            stride,
            pixel: pixel.max(1),
            ingest,
            generation,
        });
        self.scan.wake.notify_one();
    }

    pub fn poll_scan(&self) -> ScanView {
        let mut published = self.scan.published.lock().unwrap_or_else(|err| err.into_inner());
        ScanView {
            done: published.done,
            total: published.total,
            symbols: published.symbols,
            complete: published.complete,
            fault: published.fault,
            payload: if published.fault { published.payload.clone() } else { std::mem::take(&mut published.payload) },
        }
    }

    fn ensure_worker(&self) {
        let mut worker = self.worker.lock().unwrap_or_else(|err| err.into_inner());
        if worker.is_some() {
            return;
        }
        let inner = Arc::clone(&self.inner);
        let scan = Arc::clone(&self.scan);
        *worker = Some(std::thread::spawn(move || scan_loop(inner, scan)));
    }

    pub fn reset_scan(&self) {
        let _guard = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        self.scan.reset();
    }

    pub fn next_qr(&self, out: &mut [u8]) -> Result<(i32, i32, i32, i32, i32), String> {
        let mut inner = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        let Ritual::Show(show) = &mut inner.ritual else {
            return Err("Nothing is being shown.".into());
        };
        let tick = show.next_qr()?;
        if tick.modules.len() > out.len() {
            return Err("The QR buffer is too small.".into());
        }
        out[..tick.modules.len()].copy_from_slice(&tick.modules);
        Ok((tick.width as i32, tick.segment as i32, tick.total as i32, tick.round as i32, tick.part as i32))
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

impl Drop for Core {
    fn drop(&mut self) {
        self.scan.shutdown();
        if let Some(handle) = self.worker.lock().unwrap_or_else(|err| err.into_inner()).take() {
            let _ = handle.join();
        }
    }
}

impl Scan {
    /// Caller holds the session mutex, so a frame cannot publish between the bump and the clear.
    fn reset(&self) {
        let mut published = self.published.lock().unwrap_or_else(|err| err.into_inner());
        let mut job = self.job.lock().unwrap_or_else(|err| err.into_inner());
        self.generation.fetch_add(1, Ordering::SeqCst);
        *job = None;
        *published = Published::default();
    }

    fn shutdown(&self) {
        let _job = self.job.lock().unwrap_or_else(|err| err.into_inner());
        self.stop.store(true, Ordering::SeqCst);
        self.wake.notify_all();
    }
}

fn scan_loop(inner: Arc<Mutex<Inner>>, scan: Arc<Scan>) {
    loop {
        let job = {
            let mut slot = scan.job.lock().unwrap_or_else(|err| err.into_inner());
            loop {
                if scan.stop.load(Ordering::SeqCst) {
                    return;
                }
                if let Some(job) = slot.take() {
                    break job;
                }
                slot = scan.wake.wait(slot).unwrap_or_else(|err| err.into_inner());
            }
        };
        let decoded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            crate::qr::decode_camera(&job.luma, job.width, job.height, job.stride, job.pixel)
        }));
        let bytes = decoded.unwrap_or_default();
        if scan.stop.load(Ordering::SeqCst) {
            return;
        }
        let mut guard = inner.lock().unwrap_or_else(|err| err.into_inner());
        let mut published = scan.published.lock().unwrap_or_else(|err| err.into_inner());
        if scan.generation.load(Ordering::SeqCst) != job.generation {
            continue;
        }
        if published.fault {
            continue;
        }
        if job.ingest {
            let Ritual::Recv(recv) = &mut guard.ritual else { continue };
            if bytes.is_empty() {
                continue;
            }
            match recv.ingest(&bytes) {
                Ok(progress) => {
                    published.done = progress.done as i32;
                    published.total = progress.total as i32;
                    published.symbols = progress.symbols as i32;
                    published.complete = progress.complete;
                }
                Err(err) => {
                    published.fault = true;
                    published.complete = false;
                    published.payload = err.into_bytes();
                }
            }
        } else if let Ok(frame) = ceremony::parse_frame(&bytes) {
            if matches!(frame, ceremony::Frame::Check { .. } | ceremony::Frame::Kept { .. }) {
                published.payload = bytes;
            }
        }
    }
}

fn dispatch(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let op = request.get("op").and_then(|v| v.as_str()).unwrap_or("");
    match op {
        "list" => Ok(json!({"ok": true, "chats": list_chats(inner)?})),
        "hold" => {
            let conv = need_str(request, "conv")?;
            check_conv(conv)?;
            if inner.hold.as_deref() != Some(conv) {
                inner.cached = None;
                inner.hold = Some(conv.to_string());
            }
            Ok(json!({"ok": true}))
        }
        "release" => {
            let conv = need_str(request, "conv")?;
            if inner.hold.as_deref() == Some(conv) {
                inner.hold = None;
                inner.cached = None;
            }
            Ok(json!({"ok": true}))
        }
        "preview" => {
            let conv = need_str(request, "conv")?;
            let kind = kind_of(need_str(request, "kind")?)?;
            let len = request.get("len").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            let nick = profile_nick(inner);
            with_local_chat(inner, conv, |chat| {
                let mut value = chat.preview_as(kind, len, &nick);
                value["ok"] = json!(value.get("ok").and_then(|v| v.as_bool()).unwrap_or(false));
                Ok(value)
            })
        }
        "send" => {
            let conv = need_str(request, "conv")?;
            let kind = kind_of(need_str(request, "kind")?)?;
            let body = if kind == KIND_IMAGE {
                net::base64_decode(need_str(request, "body_b64")?)?
            } else if kind == KIND_BUNDLE {
                let text = request.get("text").and_then(|v| v.as_str()).unwrap_or("");
                let parts = if let Some(items) = request.get("parts").and_then(|v| v.as_array()) {
                    let mut parts = Vec::new();
                    for item in items {
                        let kind_name = item.get("kind").and_then(|v| v.as_str()).unwrap_or("photo");
                        let kind = part_kind(kind_name).ok_or_else(|| "That attachment type is unknown.".to_string())?;
                        let name = item.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let secs = item.get("secs").and_then(|v| v.as_u64()).unwrap_or(0).min(3600) as u16;
                        let bytes = net::base64_decode(item.get("body_b64").and_then(|v| v.as_str()).unwrap_or(""))?;
                        parts.push(BundlePart { kind, name, secs, bytes });
                    }
                    parts
                } else {
                    request
                        .get("photos_b64")
                        .and_then(|v| v.as_array())
                        .ok_or_else(|| "Missing attachments.".to_string())?
                        .iter()
                        .map(|item| {
                            Ok(BundlePart {
                                kind: PART_PHOTO,
                                name: String::new(),
                                secs: 0,
                                bytes: net::base64_decode(item.as_str().unwrap_or(""))?,
                            })
                        })
                        .collect::<Result<Vec<_>, String>>()?
                };
                encode_bundle(text, &parts)?
            } else {
                need_str(request, "text")?.as_bytes().to_vec()
            };
            let nick = profile_nick(inner);
            with_local_chat(inner, conv, |chat| {
                let sent = chat.send_as(kind, &body, &nick)?;
                Ok(json!({"ok": true, "cost": sent.cost, "balance": chat.balance_json()}))
            })
        }
        "messages" => {
            let conv = need_str(request, "conv")?;
            let limit = request.get("limit").and_then(|v| v.as_u64()).unwrap_or(200) as usize;
            let around = request.get("around").and_then(|v| v.as_str()).unwrap_or("");
            with_local_chat(inner, conv, |chat| {
                let mut value = chat.messages_around(limit, around);
                value["ok"] = json!(true);
                value["balance"] = chat.balance_json();
                Ok(value)
            })
        }
        "search" => {
            let conv = need_str(request, "conv")?;
            let query = request.get("query").and_then(|v| v.as_str()).unwrap_or("");
            let kind = request.get("kind").and_then(|v| v.as_str()).unwrap_or("all");
            let limit = request.get("limit").and_then(|v| v.as_u64()).unwrap_or(40) as usize;
            with_local_chat(inner, conv, |chat| {
                let mut value = chat.search_json(query, kind, limit);
                value["ok"] = json!(true);
                Ok(value)
            })
        }
        "search_when" => {
            let conv = need_str(request, "conv")?;
            let from = request.get("from").and_then(|v| v.as_u64()).unwrap_or(0);
            let to = request.get("to").and_then(|v| v.as_u64()).unwrap_or(u64::MAX);
            let limit = request.get("limit").and_then(|v| v.as_u64()).unwrap_or(40) as usize;
            with_local_chat(inner, conv, |chat| {
                let born = chat.born();
                let now = proto::now_secs();
                if from > now {
                    return Err("That time has not happened yet.".into());
                }
                if born > 0 && to < born {
                    return Err("That time is older than this chat.".into());
                }
                let to = to.min(now);
                let mut value = chat.search_when(from, to, limit);
                value["ok"] = json!(true);
                Ok(value)
            })
        }
        "attachments" => {
            let conv = need_str(request, "conv")?;
            let kind = request.get("kind").and_then(|v| v.as_str()).unwrap_or("all");
            let limit = request.get("limit").and_then(|v| v.as_u64()).unwrap_or(80) as usize;
            with_local_chat(inner, conv, |chat| {
                let mut value = chat.attachments_json(kind, limit);
                value["ok"] = json!(true);
                value["born"] = json!(chat.born());
                Ok(value)
            })
        }
        "piece" => {
            let conv = need_str(request, "conv")?;
            let id = need_str(request, "id")?;
            let flat = request.get("flat").and_then(|v| v.as_bool()).unwrap_or(false);
            with_local_chat(inner, conv, |chat| chat.piece_json(id, flat))
        }
        "find" => find_notes(inner, request),
        "pack_forward" => pack_forward(request),
        "media" => {
            let conv = need_str(request, "conv")?;
            let id = need_str(request, "id")?;
            let dest = need_str(request, "dest")?.to_string();
            with_local_chat(inner, conv, |chat| {
                chat.export_media(id, Path::new(&dest))?;
                Ok(json!({"ok": true, "path": dest}))
            })
        }
        "rename" => {
            let conv = need_str(request, "conv")?;
            let name = need_str(request, "name")?.to_string();
            with_local_chat(inner, conv, |chat| {
                chat.set_name(&name)?;
                Ok(json!({"ok": true, "balance": chat.balance_json()}))
            })
        }
        "read" => {
            let conv = need_str(request, "conv")?;
            with_local_chat(inner, conv, |chat| {
                chat.mark_read()?;
                Ok(json!({"ok": true}))
            })
        }
        "delete" => {
            let conv = need_str(request, "conv")?;
            match take_chat(inner, conv) {
                Ok(mut chat) => {
                    let result = chat.mark_closing();
                    put_chat(inner, conv, chat);
                    result?;
                    Ok(json!({"ok": true}))
                }
                Err(_) => {
                    delete_chat(inner, conv)?;
                    Ok(json!({"ok": true}))
                }
            }
        }
        "recall" => {
            let conv = need_str(request, "conv")?;
            let id = need_str(request, "id")?.to_string();
            let agent = inner.agent.clone();
            let server = inner.server.clone();
            let mut chat = take_chat(inner, conv)?;
            let result = (|| {
                if let Some(digest) = chat.recall_plan(&id)? {
                    let (mailbox, token) = chat.outbox_token()?;
                    if !net::withdraw(&agent, &server, &mailbox, &token, &digest)? {
                        return Err("They already have this note.".into());
                    }
                }
                chat.recall_commit(&id)?;
                Ok(json!({"ok": true, "balance": chat.balance_json()}))
            })();
            put_chat(inner, conv, chat);
            result
        }
        "drop" => {
            let conv = need_str(request, "conv")?;
            let ids = request
                .get("ids")
                .and_then(|v| v.as_array())
                .map(|rows| rows.iter().filter_map(|v| v.as_str().map(str::to_string)).take(40).collect::<Vec<_>>())
                .unwrap_or_default();
            with_local_chat(inner, conv, |chat| {
                chat.drop_notes(&ids)?;
                Ok(json!({"ok": true, "balance": chat.balance_json()}))
            })
        }
        "gift" => {
            let conv = need_str(request, "conv")?;
            with_local_chat(inner, conv, |chat| {
                let sent = chat.gift_block()?;
                Ok(json!({"ok": true, "cost": sent.cost, "balance": chat.balance_json()}))
            })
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
        "profile" => Ok(json!({"ok": true, "nick": profile_nick(inner)})),
        "set_profile" => {
            let nick = clean_nick(need_str(request, "nick")?)?;
            fs::write(inner.root.join("nick.txt"), nick.as_bytes()).map_err(|err| err.to_string())?;
            Ok(json!({"ok": true, "nick": nick}))
        }
        "start_receive" => {
            let size = request.get("size").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
            let conv = conv_of(request)?;
            let free = request.get("free").and_then(|v| v.as_u64()).unwrap_or(0);
            let recv = Receiving::start(size, conv, free, &requested_nick(inner, request)?)?;
            let seconds = estimate_secs(u64::from(size));
            let total = recv.progress().total;
            inner.ritual = Ritual::Recv(recv);
            Ok(json!({
                "ok": true,
                "seconds": seconds,
                "bytes": size,
                "total": total,
            }))
        }
        "start_show" => {
            let size = request.get("size").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
            let conv = conv_of(request)?;
            let free = request.get("free").and_then(|v| v.as_u64()).unwrap_or(0);
            let entropy = match request.get("entropy_b64").and_then(|v| v.as_str()) {
                Some(text) if !text.is_empty() => net::base64_decode(text)?,
                _ => Vec::new(),
            };
            let show = Showing::start(size, &entropy, &requested_nick(inner, request)?, conv, free)?;
            let summary = show.summary();
            inner.ritual = Ritual::Show(show);
            Ok(json!({"ok": true, "summary": summary}))
        }
        "check_qr" => {
            let Ritual::Recv(recv) = &inner.ritual else {
                return Err("The pad is not ready to check.".into());
            };
            let frame = recv.check_frame()?;
            let (width, modules) = crate::qr::encode_auto(&frame)?;
            Ok(json!({"ok": true, "width": width, "modules_b64": net::base64_encode(&modules)}))
        }
        "finish_show" => finish_show(inner, request),
        "finish_receive" => finish_receive(inner, request),
        "cancel" => {
            inner.ritual = Ritual::Idle;
            Ok(json!({"ok": true}))
        }
        "meet_open" => meet_open(inner, request),
        "meet_step" | "meet_pull" => meet_pull(inner),
        "meet_push" => meet_push(inner, request),
        "meet_rewind" => meet_rewind(inner, request),
        "meet_cut" => meet_cut(inner, request),
        "meet_commit" => meet_commit(inner, request),
        "set_hold" => {
            let Ritual::Show(show) = &mut inner.ritual else {
                return Err("Nothing is being shown.".into());
            };
            let ms = request.get("ms").and_then(|v| v.as_u64()).unwrap_or(SYMBOL_HOLD_MS);
            show.set_hold(ms);
            Ok(json!({"ok": true, "ms": ms.clamp(160, 800)}))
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
            json!({
                "bytes": size,
                "seconds": estimate_secs(size as u64),
                "notes": size,
                "label": match size {
                    262144 => "quick",
                    1048576 => "1 mb",
                    5242880 => "5 mb",
                    _ => "25 mb",
                }
            })
        })
        .collect()
}

fn chat_named(inner: &Inner, peer: &str) -> Result<Option<String>, String> {
    let want = peer.trim().to_lowercase();
    if want.is_empty() {
        return Ok(None);
    }
    for row in list_chats(inner)? {
        let name = row.get("name").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
        let known = row.get("peer").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
        if name == want || known == want {
            return Ok(Some(row.get("name").and_then(|v| v.as_str()).unwrap_or(peer).to_string()));
        }
    }
    Ok(None)
}

fn find_notes(inner: &Inner, request: &Value) -> Result<Value, String> {
    let query = request.get("query").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
    if query.is_empty() {
        return Ok(json!({"ok": true, "hits": []}));
    }
    let mut hits = Vec::new();
    // Newest chats first. Each chat is opened once and scanned newest-first, then closed.
    for row in list_chats(inner)? {
        if hits.len() >= 40 {
            break;
        }
        let Some(conv) = row.get("conv").and_then(|v| v.as_str()) else { continue };
        let name = row.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let chat = Chat::open(&inner.root.join("chats").join(conv), &inner.key)?;
        let found = chat.search_json(&query, "all", 8);
        if let Some(items) = found.get("hits").and_then(|v| v.as_array()) {
            for item in items {
                hits.push(json!({
                    "conv": conv,
                    "name": name,
                    "id": item.get("id"),
                    "text": item.get("text"),
                    "at": item.get("at"),
                    "kind": item.get("kind"),
                }));
                if hits.len() >= 40 {
                    break;
                }
            }
        }
    }
    Ok(json!({"ok": true, "hits": hits}))
}

fn pack_forward(request: &Value) -> Result<Value, String> {
    let text = request.get("text").and_then(|v| v.as_str()).unwrap_or("");
    let items = request.get("notes").and_then(|v| v.as_array()).ok_or_else(|| "Missing forwarded notes.".to_string())?;
    let mut notes = Vec::new();
    for item in items {
        let kind_name = item.get("kind").and_then(|v| v.as_str()).unwrap_or("text");
        if kind_name == "text" {
            let body = item.get("text").and_then(|v| v.as_str()).unwrap_or("").as_bytes().to_vec();
            if body.is_empty() {
                continue;
            }
            notes.push(ForwardNote { kind: KIND_TEXT, body });
        } else {
            let inner_text = item.get("text").and_then(|v| v.as_str()).unwrap_or("");
            let parts = parts_from(item)?;
            let body = if parts.is_empty() {
                if inner_text.is_empty() {
                    continue;
                }
                notes.push(ForwardNote { kind: KIND_TEXT, body: inner_text.as_bytes().to_vec() });
                continue;
            } else {
                encode_bundle(inner_text, &parts)?
            };
            notes.push(ForwardNote { kind: KIND_BUNDLE, body });
        }
    }
    let packed = encode_forward(text, &notes)?;
    Ok(json!({"ok": true, "body_b64": net::base64_encode(&packed), "len": packed.len()}))
}

fn parts_from(item: &Value) -> Result<Vec<BundlePart>, String> {
    let mut parts = Vec::new();
    let Some(list) = item.get("parts").and_then(|v| v.as_array()) else {
        return Ok(parts);
    };
    for part in list {
        let kind_name = part.get("kind").and_then(|v| v.as_str()).unwrap_or("file");
        let kind = part_kind(kind_name).ok_or_else(|| "That attachment type is unknown.".to_string())?;
        let name = part.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let secs = part.get("secs").and_then(|v| v.as_u64()).unwrap_or(0).min(3600) as u16;
        let bytes = net::base64_decode(part.get("body_b64").and_then(|v| v.as_str()).unwrap_or(""))?;
        parts.push(BundlePart { kind, name, secs, bytes });
    }
    Ok(parts)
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

/// Older builds could leave a chat behind after a failed meeting.
/// The first open of this build removes those directories once.
fn drop_leftover_chats(root: &Path) -> Result<(), String> {
    let marker = root.join("ghosts-cleared");
    if marker.is_file() {
        return Ok(());
    }
    let chats = root.join("chats");
    if chats.is_dir() {
        for entry in fs::read_dir(&chats).map_err(|err| err.to_string())? {
            let path = entry.map_err(|err| err.to_string())?.path();
            if path.is_dir() {
                fs::remove_dir_all(&path).map_err(|err| err.to_string())?;
            } else {
                fs::remove_file(&path).map_err(|err| err.to_string())?;
            }
        }
    }
    fs::write(&marker, b"1").map_err(|err| err.to_string())?;
    Ok(())
}

/// Removes chat folders the app can no longer open, and leftover write files.
/// A folder whose state still opens is kept, even when the pad is missing.
fn sweep_unused_pads(root: &Path) -> Result<(), String> {
    let chats = root.join("chats");
    if !chats.is_dir() {
        return Ok(());
    }
    for entry in fs::read_dir(&chats).map_err(|err| err.to_string())? {
        let path = entry.map_err(|err| err.to_string())?.path();
        let name = path.file_name().and_then(|item| item.to_str()).unwrap_or("");
        if !path.is_dir() || check_conv(name).is_err() {
            if path.is_dir() {
                fs::remove_dir_all(&path).map_err(|err| err.to_string())?;
            } else {
                fs::remove_file(&path).map_err(|err| err.to_string())?;
            }
            continue;
        }
        let _ = fs::remove_file(path.join("pad.tmp"));
        let _ = fs::remove_file(path.join("state.tmp"));
        let media = path.join("media");
        if media.is_dir() {
            if let Ok(files) = fs::read_dir(&media) {
                for file in files.flatten() {
                    if file.file_name().to_string_lossy().ends_with(".tmp") {
                        let _ = fs::remove_file(file.path());
                    }
                }
            }
        }
        let state = path.join("state.bin");
        if !state.is_file() {
            fs::remove_dir_all(&path).map_err(|err| err.to_string())?;
            continue;
        }
    }
    Ok(())
}

fn delete_chat(inner: &mut Inner, conv: &str) -> Result<(), String> {
    check_conv(conv)?;
    if inner.hold.as_deref() == Some(conv) {
        inner.hold = None;
        inner.cached = None;
    }
    let dir = inner.root.join("chats").join(conv);
    if dir.is_dir() {
        fs::remove_dir_all(&dir).map_err(|err| err.to_string())?;
    }
    Ok(())
}

fn check_conv(conv: &str) -> Result<(), String> {
    if conv.len() != 32 || !conv.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("That chat id is not valid.".into());
    }
    Ok(())
}

fn file_modified(path: &Path) -> Option<SystemTime> {
    fs::metadata(path).and_then(|meta| meta.modified()).ok()
}

fn chat_stamps(root: &Path, conv: &str) -> (Option<SystemTime>, Option<SystemTime>) {
    let dir = root.join("chats").join(conv);
    (file_modified(&dir.join("state.bin")), file_modified(&dir.join("pad.bin")))
}

fn take_chat(inner: &mut Inner, conv: &str) -> Result<Chat, String> {
    check_conv(conv)?;
    if inner.hold.as_deref() == Some(conv) {
        let stamps = chat_stamps(&inner.root, conv);
        let fresh = inner.cached.as_ref().is_some_and(|held| held.conv == conv && (held.state_modified, held.pad_modified) == stamps);
        if fresh {
            return Ok(inner.cached.take().unwrap().chat);
        }
        inner.cached = None;
    }
    Chat::open(&inner.root.join("chats").join(conv), &inner.key)
}

fn put_chat(inner: &mut Inner, conv: &str, chat: Chat) {
    if inner.hold.as_deref() != Some(conv) {
        return;
    }
    let (state_modified, pad_modified) = chat_stamps(&inner.root, conv);
    inner.cached = Some(HeldChat { conv: conv.to_string(), chat, state_modified, pad_modified });
}

fn with_local_chat<R>(inner: &mut Inner, conv: &str, f: impl FnOnce(&mut Chat) -> Result<R, String>) -> Result<R, String> {
    let mut chat = take_chat(inner, conv)?;
    let result = f(&mut chat);
    put_chat(inner, conv, chat);
    result
}

struct ChatGate<'a> {
    lock: &'a Mutex<Inner>,
    conv: &'a str,
}

impl net::OpenChat for ChatGate<'_> {
    fn with_chat<R>(&mut self, f: impl FnOnce(&mut Chat) -> Result<R, String>) -> Result<R, String> {
        let mut guard = self.lock.lock().unwrap_or_else(|err| err.into_inner());
        let conv = self.conv.to_string();
        let mut chat = take_chat(&mut guard, &conv)?;
        let result = f(&mut chat);
        put_chat(&mut guard, &conv, chat);
        result
    }
}

fn agent_of(lock: &Mutex<Inner>) -> (ureq::Agent, String) {
    let guard = lock.lock().unwrap_or_else(|err| err.into_inner());
    (guard.agent.clone(), guard.server.clone())
}

fn sync_op(lock: &Mutex<Inner>, request: &Value) -> Value {
    let conv = request.get("conv").and_then(|v| v.as_str()).unwrap_or("");
    let wait_ms = request.get("wait_ms").and_then(|v| v.as_u64()).unwrap_or(0).min(7000);
    let result = if conv.is_empty() {
        sync_all_live(lock, wait_ms)
    } else {
        // Sixteen seconds covers a cold mailbox and one wait for the next note.
        sync_one(lock, conv, std::time::Instant::now() + std::time::Duration::from_secs(16), wait_ms)
    };
    match result {
        Ok(value) => value,
        Err(err) => json!({"ok": false, "error": err}),
    }
}

fn flush_op(lock: &Mutex<Inner>, request: &Value) -> Value {
    let conv = request.get("conv").and_then(|v| v.as_str()).unwrap_or("");
    if conv.is_empty() {
        return json!({"ok": false, "error": "Missing chat."});
    }
    let (agent, server) = agent_of(lock);
    let mut gate = ChatGate { lock, conv };
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(16);
    match net::flush_uploads(&mut gate, &agent, &server, deadline) {
        Ok(value) => value,
        Err(err) => json!({"ok": false, "error": err}),
    }
}

fn sync_one(lock: &Mutex<Inner>, conv: &str, deadline: std::time::Instant, wait_ms: u64) -> Result<Value, String> {
    let (agent, server) = agent_of(lock);
    let mut gate = ChatGate { lock, conv };
    let value = net::sync_releasing(&mut gate, &agent, &server, deadline, wait_ms)?;
    if value.get("drop").and_then(|v| v.as_bool()).unwrap_or(false) {
        let mut guard = lock.lock().unwrap_or_else(|err| err.into_inner());
        delete_chat(&mut guard, conv)?;
    }
    Ok(value)
}

fn sync_all_live(lock: &Mutex<Inner>, wait_ms: u64) -> Result<Value, String> {
    let mut sent = 0u64;
    let mut got = 0u64;
    let mut errors = Vec::new();
    // One budget for the whole pass, so a background check cannot hold the
    // files for a minute per chat. The next poll continues the rest.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(20);
    let convs = {
        let guard = lock.lock().unwrap_or_else(|err| err.into_inner());
        list_chats(&guard)?
    };
    for row in convs {
        if std::time::Instant::now() >= deadline {
            break;
        }
        let Some(conv) = row.get("conv").and_then(|v| v.as_str()) else { continue };
        let conv = conv.to_string();
        match sync_one(lock, &conv, deadline, wait_ms) {
            Ok(value) => {
                sent += value.get("sent").and_then(|v| v.as_u64()).unwrap_or(0);
                got += value.get("got").and_then(|v| v.as_u64()).unwrap_or(0);
            }
            Err(err) => errors.push(err),
        }
    }
    Ok(json!({"ok": errors.is_empty(), "sent": sent, "got": got, "error": errors.first().cloned().unwrap_or_default()}))
}

fn finish_show(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let Some(text) = request.get("check_b64").and_then(|v| v.as_str()) else {
        return Err("Scan their check before saving. A tap alone does not write a chat.".into());
    };
    let bytes = net::base64_decode(text)?;
    let (peer, ours, kept) = match &inner.ritual {
        Ritual::Show(show) => (show.accept_check(&bytes)?, show.our_nick().to_string(), show.kept_frame()),
        _ => return Err("There is no screen to finish.".into()),
    };
    let (width, modules) = crate::qr::encode_auto(&kept)?;
    let ritual = std::mem::replace(&mut inner.ritual, Ritual::Idle);
    let Ritual::Show(show) = ritual else {
        return Err("There is no screen to finish.".into());
    };
    let value = store_produced(inner, show.finish(), 0, &peer, &ours)?;
    let mut value = value;
    value["width"] = json!(width);
    value["modules_b64"] = json!(net::base64_encode(&modules));
    Ok(value)
}

fn finish_receive(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let Some(text) = request.get("kept_b64").and_then(|v| v.as_str()) else {
        return Err("Scan their saved mark before this phone writes the chat.".into());
    };
    let bytes = net::base64_decode(text)?;
    let (peer, ours) = match &inner.ritual {
        Ritual::Recv(recv) => {
            recv.accept_kept(&bytes)?;
            (recv.peer_nick(), recv.our_nick().to_string())
        }
        _ => return Err("There is no camera meeting to finish.".into()),
    };
    let ritual = std::mem::replace(&mut inner.ritual, Ritual::Idle);
    let Ritual::Recv(recv) = ritual else {
        return Err("There is no camera meeting to finish.".into());
    };
    store_produced(inner, recv.finish()?, 1, &peer, &ours)
}

fn store_produced(inner: &mut Inner, produced: Produced, role: u8, peer: &str, ours: &str) -> Result<Value, String> {
    match produced {
        Produced::New(pair) => {
            let conv = hex::encode(pair.conv);
            if let Some(existing) = chat_named(inner, peer)? {
                return Err(format!("You already have a chat with {existing}. Open it and add luarzinho there."));
            }
            let dir = inner.root.join("chats").join(&conv);
            if let Err(err) = Chat::create(&dir, &inner.key, role, &pair) {
                let _ = fs::remove_dir_all(&dir);
                return Err(err);
            }
            let mut chat = match Chat::open(&dir, &inner.key) {
                Ok(chat) => chat,
                Err(err) => {
                    let _ = fs::remove_dir_all(&dir);
                    return Err(err);
                }
            };
            stamp_names(&mut chat, peer, ours)?;
            Ok(json!({"ok": true, "conv": conv, "name": chat_title(peer)}))
        }
        Produced::Extension { conv, bytes } => {
            let id = hex::encode(conv);
            let peer_name = peer.to_string();
            let our_name = ours.to_string();
            let added = bytes.len();
            let title = with_local_chat(inner, &id, |chat| {
                chat.append_pad(&bytes)?;
                stamp_names(chat, &peer_name, &our_name)?;
                Ok(chat_title(&peer_name))
            })?;
            Ok(json!({"ok": true, "conv": id, "added": added, "name": title}))
        }
    }
}

fn entropy32(request: &Value, key: &str) -> Result<[u8; 32], String> {
    let text = need_str(request, key)?;
    let bytes = net::base64_decode(text)?;
    bytes.try_into().map_err(|_| format!("{key} must be 32 bytes."))
}

fn meet_open(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let size = request.get("size").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
    let role = request.get("role").and_then(|v| v.as_u64()).unwrap_or(0) as u8;
    let mine = entropy32(request, "mine_b64").unwrap_or([0u8; 32]);
    let conv = conv_of(request)?;
    if conv != [0u8; 16] {
        let id = hex::encode(conv);
        with_local_chat(inner, &id, |_| Ok(()))?;
    }
    let free = request.get("free").and_then(|v| v.as_u64()).unwrap_or(0);
    let peer = clean_nick(request.get("peer").and_then(|v| v.as_str()).unwrap_or(""))?;
    let ours = requested_nick(inner, request)?;
    let meet = NearMeet::open(size, role, &mine, conv, &peer, &ours, free)?;
    let total = size;
    inner.ritual = Ritual::Near(meet);
    Ok(json!({"ok": true, "total": total}))
}

fn meet_pull(inner: &mut Inner) -> Result<Value, String> {
    let Ritual::Near(meet) = &mut inner.ritual else {
        return Err("There is no Bluetooth meeting.".into());
    };
    let (offset, bytes, done) = meet.pull()?;
    let (filled, total) = meet.meter();
    let mut value = json!({
        "ok": true,
        "offset": offset,
        "data_b64": net::base64_encode(&bytes),
        "got": meet.got(),
        "filled": filled,
        "total": total,
        "generated": meet.generated(),
        "span": meet.span(),
        "header": meet.header_bytes(),
        "done": done
    });
    if done {
        value["hash_b64"] = json!(net::base64_encode(&meet.hash()?));
    }
    Ok(value)
}

fn meet_cut(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let Ritual::Near(meet) = &mut inner.ritual else {
        return Err("There is no Bluetooth meeting.".into());
    };
    let size = request.get("size").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
    meet.cut_to(size)?;
    let (filled, total) = meet.meter();
    Ok(json!({"ok": true, "filled": filled, "total": total, "held": meet.held_pad(), "generated": meet.generated(), "span": meet.span(), "header": meet.header_bytes()}))
}

fn meet_push(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let Ritual::Near(meet) = &mut inner.ritual else {
        return Err("There is no Bluetooth meeting.".into());
    };
    let offset = request.get("offset").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
    let bytes = net::base64_decode(need_str(request, "data_b64")?)?;
    let done = meet.push(offset, &bytes)?;
    let (filled, total) = meet.meter();
    let mut value = json!({"ok": true, "got": meet.got(), "filled": filled, "total": total, "span": meet.span(), "done": done});
    if done {
        value["hash_b64"] = json!(net::base64_encode(&meet.hash()?));
    }
    Ok(value)
}

fn meet_rewind(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let Ritual::Near(meet) = &mut inner.ritual else {
        return Err("There is no Bluetooth meeting.".into());
    };
    let offset = request.get("offset").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
    meet.rewind(offset)?;
    Ok(json!({"ok": true, "got": meet.got()}))
}

fn meet_commit(inner: &mut Inner, request: &Value) -> Result<Value, String> {
    let got = net::base64_decode(need_str(request, "hash_b64")?)?;
    let (role, peer, ours) = {
        let Ritual::Near(meet) = &inner.ritual else {
            return Err("There is no Bluetooth meeting to save.".into());
        };
        if !meet.ready() {
            return Err("The Luarzinho is not ready.".into());
        }
        if got.as_slice() != meet.hash()? {
            return Err("The two phones built different Luarzinho. Start again.".into());
        }
        (meet.role(), meet.peer().to_string(), meet.ours().to_string())
    };
    let ritual = std::mem::replace(&mut inner.ritual, Ritual::Idle);
    let Ritual::Near(meet) = ritual else {
        return Err("There is no Bluetooth meeting to save.".into());
    };
    store_produced(inner, meet.commit()?, role, &peer, &ours)
}

fn stamp_names(chat: &mut Chat, peer: &str, ours: &str) -> Result<(), String> {
    if !peer.is_empty() {
        let _ = chat.set_name(peer);
        let _ = chat.set_peer(peer);
    }
    if !ours.is_empty() {
        chat.set_announced(ours)?;
    }
    Ok(())
}

fn chat_title(peer: &str) -> String {
    if peer.is_empty() { "In person".into() } else { peer.to_string() }
}

fn profile_nick(inner: &Inner) -> String {
    fs::read_to_string(inner.root.join("nick.txt")).ok().and_then(|text| clean_nick(&text).ok()).unwrap_or_default()
}

fn requested_nick(inner: &Inner, request: &Value) -> Result<String, String> {
    match request.get("nick").and_then(|v| v.as_str()) {
        Some(text) => clean_nick(text),
        None => Ok(profile_nick(inner)),
    }
}

fn conv_of(request: &Value) -> Result<[u8; 16], String> {
    match request.get("conv").and_then(|v| v.as_str()) {
        Some(text) if !text.is_empty() => decode_hex_16(text),
        _ => Ok([0u8; 16]),
    }
}

fn kind_of(name: &str) -> Result<u8, String> {
    match name {
        "text" => Ok(KIND_TEXT),
        "reaction" => Ok(KIND_REACTION),
        "sticker" => Ok(KIND_STICKER),
        "image" => Ok(KIND_IMAGE),
        "bundle" => Ok(KIND_BUNDLE),
        "service" => Ok(KIND_SERVICE),
        _ => Err("Unknown note type.".into()),
    }
}

fn need_str<'a>(value: &'a Value, key: &str) -> Result<&'a str, String> {
    value.get(key).and_then(|v| v.as_str()).ok_or_else(|| format!("Missing {key}."))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("luar-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_second_open_fails_without_waiting() {
        let dir = scratch("lock");
        let key = [9u8; 32];
        let first = Core::open(&dir, &key).unwrap();
        let started = Instant::now();
        let err = match Core::open(&dir, &key) {
            Ok(_) => panic!("a second open should fail while the first still holds the lock"),
            Err(err) => err,
        };
        assert!(err.contains("already running"), "{err}");
        assert!(started.elapsed() < Duration::from_secs(1));
        drop(first);
        assert!(Core::open(&dir, &key).is_ok());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn submit_returns_before_the_finder_finishes() {
        let dir = scratch("scan");
        let core = Core::open(&dir, &[3u8; 32]).unwrap();
        let started = core.command(&json!({"op": "start_receive", "size": 262144}));
        assert_eq!(started.get("ok").and_then(|value| value.as_bool()), Some(true));
        let frame = vec![80u8; 420 * 300];
        let started_at = Instant::now();
        core.submit_frame(&frame, 420, 300, 420, 1, true);
        assert!(started_at.elapsed() < Duration::from_millis(200), "submit blocked for {:?}", started_at.elapsed());
        drop(core);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_bluetooth_meeting_writes_only_after_the_same_hash() {
        let dir = scratch("near");
        let core = Core::open(&dir, &[4u8; 32]).unwrap();
        let opened = core.command(&json!({
            "op": "meet_open",
            "size": 262144,
            "role": 0,
            "mine_b64": net::base64_encode(&[1u8; 32]),
            "peer_b64": net::base64_encode(&[2u8; 32]),
            "nick": "Ada",
            "peer": "Bea",
            "free": 0
        }));
        assert_eq!(opened.get("ok").and_then(|value| value.as_bool()), Some(true), "{opened}");
        let mut hash = String::new();
        for _ in 0..20_000 {
            let step = core.command(&json!({"op": "meet_pull"}));
            assert_eq!(step.get("ok").and_then(|value| value.as_bool()), Some(true), "{step}");
            if step.get("done").and_then(|value| value.as_bool()) == Some(true) {
                hash = step.get("hash_b64").and_then(|value| value.as_str()).unwrap().to_string();
                break;
            }
        }
        assert!(!hash.is_empty());
        let bad = core.command(&json!({"op": "meet_commit", "hash_b64": net::base64_encode(&[9u8; 32])}));
        assert_eq!(bad.get("ok").and_then(|value| value.as_bool()), Some(false), "{bad}");
        let list = core.command(&json!({"op": "list"}));
        assert!(list["chats"].as_array().unwrap().is_empty(), "{list}");
        let saved = core.command(&json!({"op": "meet_commit", "hash_b64": hash}));
        assert_eq!(saved.get("ok").and_then(|value| value.as_bool()), Some(true), "{saved}");
        assert_eq!(saved.get("name").and_then(|value| value.as_str()), Some("Bea"));
        let conv = saved.get("conv").and_then(|value| value.as_str()).unwrap();
        let opened = core.command(&json!({"op": "messages", "conv": conv}));
        let left = opened["balance"]["left"].as_u64().unwrap_or(0);
        assert!(left > 0, "a new chat should still have Luarzinho, got {opened}");
        drop(core);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn finish_without_a_check_writes_no_chat() {
        let dir = scratch("ghost");
        let core = Core::open(&dir, &[7u8; 32]).unwrap();
        let started = core.command(&json!({"op": "start_show", "size": 262144}));
        assert_eq!(started.get("ok").and_then(|value| value.as_bool()), Some(true), "{started}");
        let finished = core.command(&json!({"op": "finish_show"}));
        assert_eq!(finished.get("ok").and_then(|value| value.as_bool()), Some(false), "{finished}");
        let list = core.command(&json!({"op": "list"}));
        assert!(list["chats"].as_array().unwrap().is_empty(), "{list}");
        drop(core);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_first_open_drops_leftover_chats_and_delete_removes_one() {
        let dir = scratch("forget");
        let key = [7u8; 32];
        let conv = "ab".repeat(16);
        let planted = dir.join("chats").join(&conv);
        fs::create_dir_all(&planted).unwrap();
        fs::write(planted.join("marker"), b"ghost").unwrap();
        let core = Core::open(&dir, &key).unwrap();
        assert!(!planted.exists());
        assert!(dir.join("ghosts-cleared").is_file());
        fs::create_dir_all(&planted).unwrap();
        let removed = core.command(&json!({"op": "delete", "conv": conv}));
        assert_eq!(removed.get("ok").and_then(|value| value.as_bool()), Some(true), "{removed}");
        assert!(!planted.exists());
        let rejected = core.command(&json!({"op": "delete", "conv": "../chats"}));
        assert_eq!(rejected.get("ok").and_then(|value| value.as_bool()), Some(false), "{rejected}");
        drop(core);
        fs::create_dir_all(&planted).unwrap();
        fs::write(planted.join("pad.bin"), [7u8; 64]).unwrap();
        let again = Core::open(&dir, &key).unwrap();
        assert!(!planted.exists());
        drop(again);
        let _ = fs::remove_dir_all(&dir);
    }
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
