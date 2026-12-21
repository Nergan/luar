//! Local files sealed with the phone key.
//!
//! `state.bin`, `pad.bin`, and saved photos all use XChaCha20-Poly1305.
//! The pad used to be raw bytes in the app-private folder. A raw pad is
//! still read once and then rewritten in the sealed form.

use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use std::fs::{self, File, OpenOptions};
use std::io::{Write, Read};
use std::path::Path;
use zeroize::Zeroize;

pub fn seal(key: &[u8; 32], plain: &[u8]) -> Result<Vec<u8>, String> {
    let mut nonce = [0u8; 24];
    getrandom::getrandom(&mut nonce).map_err(|err| err.to_string())?;
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(|err| err.to_string())?;
    let encrypted = cipher
        .encrypt(XNonce::from_slice(&nonce), plain)
        .map_err(|_| "Could not seal a local file.".to_string())?;
    let mut out = nonce.to_vec();
    out.extend_from_slice(&encrypted);
    Ok(out)
}

pub fn open_sealed(key: &[u8; 32], packed: &[u8]) -> Result<Vec<u8>, String> {
    if packed.len() < 24 + 16 {
        return Err("A local file is too short to be a Luar record.".into());
    }
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(|err| err.to_string())?;
    cipher
        .decrypt(XNonce::from_slice(&packed[..24]), &packed[24..])
        .map_err(|_| "A local file could not be opened. The phone key does not match.".to_string())
}

pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|err| err.to_string())?;
    }
    let tmp = path.with_extension("tmp");
    {
        let mut file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&tmp)
            .map_err(|err| err.to_string())?;
        file.write_all(bytes).map_err(|err| err.to_string())?;
        file.sync_all().map_err(|err| err.to_string())?;
    }
    fs::rename(&tmp, path).map_err(|err| err.to_string())
}

pub fn read_file(path: &Path) -> Result<Vec<u8>, String> {
    let mut file = File::open(path).map_err(|err| err.to_string())?;
    let mut buf = Vec::new();
    file.read_to_end(&mut buf).map_err(|err| err.to_string())?;
    Ok(buf)
}

pub fn write_pad(path: &Path, key: &[u8; 32], pad: &[u8]) -> Result<(), String> {
    let sealed = seal(key, pad)?;
    write_atomic(path, &sealed)
}

/// Opens a pad. The second value is true when the file was still raw bytes,
/// so the caller can replace it with the sealed form.
pub fn read_pad(path: &Path, key: &[u8; 32], block: usize) -> Result<(Vec<u8>, bool), String> {
    if block == 0 {
        return Err("The Luarzinho file does not match its blocks.".into());
    }
    let packed = read_file(path)?;
    if packed.len() >= 40 && (packed.len() - 40) % block == 0 && packed.len() % block != 0 {
        return Ok((open_sealed(key, &packed)?, false));
    }
    if !packed.is_empty() && packed.len() % block == 0 {
        return Ok((packed, true));
    }
    Err("The Luarzinho file does not match its blocks.".into())
}

pub fn wipe(buf: &mut [u8]) {
    buf.zeroize();
}
