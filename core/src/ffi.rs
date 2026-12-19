//! The Dart side sends commands and, on the hot path, one frame at a time.

use crate::app::Core;
use std::cell::RefCell;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int};
use std::ptr;
use std::slice;

thread_local! {
    static OPEN_ERROR: RefCell<CString> = RefCell::new(CString::new("").expect("empty"));
}

fn remember_open_error(err: &str) {
    let text = CString::new(err.replace('\0', " ")).unwrap_or_else(|_| CString::new("Luar could not open its files.").expect("fallback"));
    OPEN_ERROR.with(|slot| *slot.borrow_mut() = text);
}

fn ok_core<'a>(core: *mut Core) -> Result<&'a Core, i32> {
    if core.is_null() {
        Err(-1)
    } else {
        Ok(unsafe { &*core })
    }
}

/// # Safety
/// `root` is a NUL-terminated UTF-8 path. `key` points at `key_len` bytes, which must be 32.
#[no_mangle]
pub unsafe extern "C" fn luar_open(root: *const c_char, key: *const u8, key_len: usize) -> *mut Core {
    if root.is_null() || key.is_null() || key_len != 32 {
        remember_open_error("Luar could not open its files.");
        return ptr::null_mut();
    }
    let path = match unsafe { CStr::from_ptr(root) }.to_str() {
        Ok(path) => path,
        Err(_) => {
            remember_open_error("Luar could not open its files.");
            return ptr::null_mut();
        }
    };
    let key = unsafe { slice::from_raw_parts(key, 32) };
    let mut key_arr = [0u8; 32];
    key_arr.copy_from_slice(key);
    match Core::open(std::path::Path::new(path), &key_arr) {
        Ok(core) => {
            remember_open_error("");
            Box::into_raw(Box::new(core))
        }
        Err(err) => {
            remember_open_error(&err);
            ptr::null_mut()
        }
    }
}

/// # Safety
/// The pointer is valid until the next `luar_open` on this thread. Copy it immediately.
#[no_mangle]
pub unsafe extern "C" fn luar_last_error() -> *const c_char {
    OPEN_ERROR.with(|slot| slot.borrow().as_ptr())
}

/// # Safety
/// `core` came from `luar_open`, or it is null.
#[no_mangle]
pub unsafe extern "C" fn luar_close(core: *mut Core) {
    if !core.is_null() {
        drop(unsafe { Box::from_raw(core) });
    }
}

/// # Safety
/// `req` and `out` are buffers of the given lengths. Returns the JSON length, or -1.
#[no_mangle]
pub unsafe extern "C" fn luar_command(core: *mut Core, req: *const u8, req_len: usize, out: *mut u8, out_cap: usize) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    if req.is_null() || out.is_null() {
        return -1;
    }
    let bytes = unsafe { slice::from_raw_parts(req, req_len) };
    let request: serde_json::Value = match serde_json::from_slice(bytes) {
        Ok(value) => value,
        Err(_) => serde_json::json!({"op": ""}),
    };
    let response = core.command(&request);
    let encoded = serde_json::to_vec(&response).unwrap_or_else(|_| b"{\"ok\":false,\"error\":\"Could not encode the reply.\"}".to_vec());
    if encoded.len() > out_cap {
        return -1;
    }
    unsafe { ptr::copy_nonoverlapping(encoded.as_ptr(), out, encoded.len()) };
    encoded.len() as c_int
}

/// # Safety
/// `modules` has room for `cap` bytes. Width and the counters are out-params.
/// Returns the module count, or -1.
#[no_mangle]
pub unsafe extern "C" fn luar_next_frame(
    core: *mut Core,
    modules: *mut u8,
    cap: usize,
    width: *mut c_int,
    segment: *mut c_int,
    total: *mut c_int,
    round: *mut c_int,
    part: *mut c_int,
) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    if modules.is_null() || width.is_null() || segment.is_null() || total.is_null() || round.is_null() || part.is_null() {
        return -1;
    }
    let buffer = unsafe { slice::from_raw_parts_mut(modules, cap) };
    match core.next_qr(buffer) {
        Ok((w, seg, tot, rnd, shown)) => {
            unsafe {
                *width = w;
                *segment = seg;
                *total = tot;
                *round = rnd;
                *part = shown;
            }
            (w as usize).saturating_mul(w as usize) as c_int
        }
        Err(_) => -1,
    }
}

/// # Safety
/// `luma` is one grayscale frame. Copies one Luar payload into `out`, or returns 0.
#[no_mangle]
pub unsafe extern "C" fn luar_read_qr(luma: *const u8, width: c_int, height: c_int, stride: c_int, out: *mut u8, cap: usize) -> c_int {
    if luma.is_null() || out.is_null() || width <= 0 || height <= 0 || stride < width {
        return -1;
    }
    let len = stride as usize * height as usize;
    let frame = unsafe { slice::from_raw_parts(luma, len) };
    let bytes = crate::qr::decode_luma(frame, width as usize, height as usize, stride as usize);
    if bytes.is_empty() {
        return 0;
    }
    if bytes.len() > cap {
        return -1;
    }
    unsafe { ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len()) };
    bytes.len() as c_int
}

/// # Safety
/// `luma` points at `luma_len` bytes. Copies the frame and returns at once.
/// The finder runs on one background thread. `ingest` is 1 while a pad is being read.
#[no_mangle]
pub unsafe extern "C" fn luar_submit_frame(
    core: *mut Core,
    luma: *const u8,
    luma_len: usize,
    width: c_int,
    height: c_int,
    stride: c_int,
    pixel: c_int,
    ingest: c_int,
) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    if luma.is_null() || width <= 0 || height <= 0 || stride <= 0 || luma_len == 0 || luma_len > 8 * 1024 * 1024 {
        return -1;
    }
    let frame = unsafe { slice::from_raw_parts(luma, luma_len) };
    core.submit_frame(frame, width as usize, height as usize, stride as usize, pixel.max(1) as usize, ingest != 0);
    0
}

/// # Safety
/// Writes the latest pad progress. A check or a saved mark is copied into `out`.
/// `complete` is 1 when every block is in memory, 0 while reading, and -1 when the meeting stopped.
/// Returns 0 when there is no payload waiting, and -1 on error.
#[no_mangle]
pub unsafe extern "C" fn luar_poll_scan(
    core: *mut Core,
    done: *mut c_int,
    total: *mut c_int,
    complete: *mut c_int,
    symbols: *mut c_int,
    out: *mut u8,
    cap: usize,
) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    if done.is_null() || total.is_null() || complete.is_null() {
        return -1;
    }
    let view = core.poll_scan();
    unsafe {
        *done = view.done;
        *total = view.total;
        *complete = if view.fault { -1 } else if view.complete { 1 } else { 0 };
        if !symbols.is_null() {
            *symbols = view.symbols;
        }
    }
    if view.payload.is_empty() || out.is_null() {
        return 0;
    }
    if view.payload.len() > cap {
        return -1;
    }
    unsafe { ptr::copy_nonoverlapping(view.payload.as_ptr(), out, view.payload.len()) };
    view.payload.len() as c_int
}

/// # Safety
/// `core` came from `luar_open`. Drops a queued frame and the last still request.
#[no_mangle]
pub unsafe extern "C" fn luar_scan_reset(core: *mut Core) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    core.reset_scan();
    0
}

/// # Safety
/// `luma` holds one grayscale frame of `height` rows and `stride` bytes each.
/// Returns 1 when the pad is complete, 0 while it is still filling, and -1 on error.
#[no_mangle]
pub unsafe extern "C" fn luar_ingest(
    core: *mut Core,
    luma: *const u8,
    width: c_int,
    height: c_int,
    stride: c_int,
    done: *mut c_int,
    total: *mut c_int,
) -> c_int {
    let core = match ok_core(core) {
        Ok(core) => core,
        Err(code) => return code,
    };
    if luma.is_null() || width <= 0 || height <= 0 || stride < width || done.is_null() || total.is_null() {
        return -1;
    }
    let len = stride as usize * height as usize;
    let frame = unsafe { slice::from_raw_parts(luma, len) };
    match core.ingest_luma(frame, width, height, stride) {
        Ok((got, all, complete)) => {
            unsafe {
                *done = got;
                *total = all;
            }
            complete
        }
        Err(_) => -1,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn last_error_names_a_second_open() {
        let dir = std::env::temp_dir().join(format!("luar-ffi-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = CString::new(dir.to_string_lossy().as_bytes()).unwrap();
        let key = [7u8; 32];
        let first = unsafe { luar_open(path.as_ptr(), key.as_ptr(), key.len()) };
        assert!(!first.is_null());
        let second = unsafe { luar_open(path.as_ptr(), key.as_ptr(), key.len()) };
        assert!(second.is_null());
        let msg = unsafe { CStr::from_ptr(luar_last_error()) }.to_str().unwrap();
        assert!(msg.contains("already running"), "{msg}");
        unsafe { luar_close(first) };
        let _ = std::fs::remove_dir_all(&dir);
    }
}
