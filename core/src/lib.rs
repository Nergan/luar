//! Luar core.
//!
//! Hot path, per tick or event:
//! - screen tick: one fountain symbol of the current 64 KiB segment, reused until the hold passes, then one QR matrix
//! - camera tick: one grayscale frame, a center crop then the full frame, at most one Luar payload and one symbol
//! - send: one note, bytes taken from the sender's own blocks only
//! - poll: one presence stamp, one presence read, one receipt page,
//!   at most 20 uploads from this chat's outbox, then at most 20
//!   envelopes newer than the saved cursor
//!
//! The pad is not scanned to draw a frame, and a frame does not touch the network.

mod app;
mod ceremony;
mod chat;
mod disk;
mod ffi;
mod near;
mod net;
mod proto;
mod qr;

pub use app::Core;
