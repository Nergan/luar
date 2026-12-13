//! One QR per call.
//!
//! Encoding paints a single matrix. Decoding looks at a single camera frame
//! and keeps at most four candidate grids. Neither side walks the pad.

use qrcode::{Color, EcLevel, QrCode, Version};
use rqrr::PreparedImage;

pub fn encode_modules(payload: &[u8], version: i16) -> Result<(usize, Vec<u8>), String> {
    let code = QrCode::with_version(payload, Version::Normal(version), EcLevel::L)
        .map_err(|err| format!("This frame does not fit in a QR code ({err})."))?;
    let width = code.width();
    let mut modules = vec![0u8; width * width];
    for y in 0..width {
        for x in 0..width {
            if code[(x, y)] == Color::Dark {
                modules[y * width + x] = 1;
            }
        }
    }
    Ok((width, modules))
}

pub fn encode_auto(payload: &[u8]) -> Result<(usize, Vec<u8>), String> {
    let code = QrCode::new(payload).map_err(|err| format!("Could not draw the request code ({err})."))?;
    let width = code.width();
    let mut modules = vec![0u8; width * width];
    for y in 0..width {
        for x in 0..width {
            if code[(x, y)] == Color::Dark {
                modules[y * width + x] = 1;
            }
        }
    }
    Ok((width, modules))
}

/// Decode at most one Luar payload from one grayscale frame.
pub fn decode_luma(luma: &[u8], width: usize, height: usize, stride: usize) -> Vec<u8> {
    if width == 0 || height == 0 || stride < width || luma.len() < stride.saturating_mul(height) {
        return Vec::new();
    }
    let mut prepared = PreparedImage::prepare_from_greyscale(width, height, |x, y| luma[y * stride + x]);
    let grids = prepared.detect_grids();
    for grid in grids.iter().take(4) {
        let mut bytes = Vec::new();
        if grid.decode_to(&mut bytes).is_ok() && bytes.starts_with(b"LUAR") {
            return bytes;
        }
    }
    Vec::new()
}

pub fn modules_to_luma(modules: &[u8], width: usize, scale: usize, quiet: usize) -> (usize, Vec<u8>) {
    let side = width * scale + quiet * 2;
    let mut luma = vec![255u8; side * side];
    for y in 0..width {
        for x in 0..width {
            if modules[y * width + x] == 0 {
                continue;
            }
            for dy in 0..scale {
                for dx in 0..scale {
                    let px = quiet + x * scale + dx;
                    let py = quiet + y * scale + dy;
                    luma[py * side + px] = 0;
                }
            }
        }
    }
    (side, luma)
}
