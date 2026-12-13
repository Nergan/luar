//! Luar core.
//!
//! Hot path, per tick or event:
//! - screen tick: one fountain symbol of the current 64 KiB segment, then one QR matrix
//! - camera tick: one grayscale frame, at most one QR, at most one symbol
//! - send: one note, bytes taken from the sender's own blocks only
//! - poll: envelopes newer than the last sequence number
//!
//! The pad is not scanned to draw a frame, and a frame does not touch the network.

mod app;
mod ceremony;
mod chat;
mod disk;
mod ffi;
mod net;
mod proto;
mod qr;

pub use app::Core;
