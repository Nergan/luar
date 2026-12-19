//! One QR per call.
//!
//! Encoding paints a single matrix. Decoding looks at one camera frame: the
//! center, then the whole frame. Each try keeps at most four grids and stops
//! at the first Luar payload. Neither side walks the pad.

use qrcode::{Color, EcLevel, QrCode, Version};
use rqrr::PreparedImage;
use std::panic::{catch_unwind, AssertUnwindSafe};

/// Longest side fed to the finder. One camera frame, then at most six tries.
const MAX_SIDE: usize = 1280;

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
    decode_camera(luma, width, height, stride, 1)
}

/// One photographed frame.
///
/// The camera buffer may pad each row (`stride`) and each pixel (`pixel_stride`).
/// The code sits in the middle of the other phone, with chrome above and below.
/// This tries that center first, then the whole frame. Each try is at most 1280
/// on the long side and at most six grid searches. It stops at the first Luar payload.
pub fn decode_camera(luma: &[u8], width: usize, height: usize, stride: usize, pixel_stride: usize) -> Vec<u8> {
    let Some((image, w, h)) = pack_frame(luma, width, height, stride, pixel_stride) else {
        return Vec::new();
    };
    if let Some((crop, cw, ch)) = center_box(&image, w, h) {
        let (fitted, fw, fh) = fit_longest(&crop, cw, ch, MAX_SIDE);
        if let Some(bytes) = search_scales(&fitted, fw, fh) {
            return bytes;
        }
    }
    let (fitted, fw, fh) = fit_longest(&image, w, h, MAX_SIDE);
    search_scales(&fitted, fw, fh).unwrap_or_default()
}

/// Central 70 percent. Skipped on a frame that is already a tight crop.
fn center_box(src: &[u8], width: usize, height: usize) -> Option<(Vec<u8>, usize, usize)> {
    if width < 96 || height < 96 {
        return None;
    }
    let cw = (width * 7 / 10).max(1);
    let ch = (height * 7 / 10).max(1);
    if cw < 64 || ch < 64 {
        return None;
    }
    let x0 = (width - cw) / 2;
    let y0 = (height - ch) / 2;
    let mut out = Vec::with_capacity(cw * ch);
    for y in 0..ch {
        let row = (y0 + y) * width + x0;
        out.extend_from_slice(&src[row..row + cw]);
    }
    Some((out, cw, ch))
}

/// Full resolution, then one half-size copy for modules that were too wide for the window.
/// At most six grid searches.
fn search_scales(image: &[u8], width: usize, height: usize) -> Option<Vec<u8>> {
    if let Some(bytes) = search_windows(image, width, height) {
        return Some(bytes);
    }
    let long = width.max(height);
    if long < 96 {
        return None;
    }
    let (half, hw, hh) = fit_longest(image, width, height, long / 2);
    for radius in [2usize, 3] {
        let binary = binarize(&half, hw, hh, radius);
        if let Some(bytes) = search(&binary, hw, hh) {
            return Some(bytes);
        }
    }
    None
}

fn search_windows(image: &[u8], width: usize, height: usize) -> Option<Vec<u8>> {
    if let Some(bytes) = search(image, width, height) {
        return Some(bytes);
    }
    for radius in [2usize, 3, 6] {
        let binary = binarize(image, width, height, radius);
        if let Some(bytes) = search(&binary, width, height) {
            return Some(bytes);
        }
    }
    None
}

fn search(luma: &[u8], width: usize, height: usize) -> Option<Vec<u8>> {
    let found = catch_unwind(AssertUnwindSafe(|| {
        let mut prepared = PreparedImage::prepare_from_greyscale(width, height, |x, y| luma[y * width + x]);
        let grids = prepared.detect_grids();
        for grid in grids.iter().take(4) {
            let mut bytes = Vec::new();
            if grid.decode_to(&mut bytes).is_ok() && bytes.starts_with(b"LUAR") {
                return bytes;
            }
        }
        Vec::new()
    }));
    match found {
        Ok(bytes) if !bytes.is_empty() => Some(bytes),
        _ => None,
    }
}

fn pack_frame(luma: &[u8], width: usize, height: usize, stride: usize, pixel_stride: usize) -> Option<(Vec<u8>, usize, usize)> {
    let pixel = pixel_stride.max(1);
    if width == 0 || height == 0 || stride < width.saturating_mul(pixel) {
        return None;
    }
    let mut rows = height;
    while rows > 0 && luma.len() < stride.saturating_mul(rows - 1).saturating_add(width.saturating_mul(pixel)) {
        rows -= 1;
    }
    if rows == 0 {
        return None;
    }
    let mut packed = Vec::with_capacity(width * rows);
    for y in 0..rows {
        let row = y * stride;
        for x in 0..width {
            packed.push(luma[row + x * pixel]);
        }
    }
    Some((packed, width, rows))
}

fn fit_longest(src: &[u8], width: usize, height: usize, max_side: usize) -> (Vec<u8>, usize, usize) {
    let long = width.max(height);
    if long <= max_side || width == 0 || height == 0 {
        return (src.to_vec(), width, height);
    }
    let nw = (width * max_side / long).max(1);
    let nh = (height * max_side / long).max(1);
    let mut out = Vec::with_capacity(nw * nh);
    for y in 0..nh {
        let sy = y * height / nh;
        for x in 0..nw {
            let sx = x * width / nw;
            out.push(src[sy * width + sx]);
        }
    }
    (out, nw, nh)
}

fn binarize(src: &[u8], width: usize, height: usize, radius: usize) -> Vec<u8> {
    let stride = width + 1;
    let mut sat = vec![0u64; stride * (height + 1)];
    for y in 0..height {
        let mut row = 0u64;
        for x in 0..width {
            row += src[y * width + x] as u64;
            sat[(y + 1) * stride + (x + 1)] = sat[y * stride + (x + 1)] + row;
        }
    }
    let radius = radius.max(1);
    let mut out = vec![255u8; width * height];
    for y in 0..height {
        let y0 = y.saturating_sub(radius);
        let y1 = (y + radius).min(height - 1);
        for x in 0..width {
            let x0 = x.saturating_sub(radius);
            let x1 = (x + radius).min(width - 1);
            let area = ((x1 - x0 + 1) * (y1 - y0 + 1)) as u64;
            let sum = sat[(y1 + 1) * stride + (x1 + 1)] + sat[y0 * stride + x0]
                - sat[y0 * stride + (x1 + 1)]
                - sat[(y1 + 1) * stride + x0];
            if (src[y * width + x] as u64) + 8 < sum / area.max(1) {
                out[y * width + x] = 0;
            }
        }
    }
    out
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ceremony::Showing;
    use std::time::Instant;

    fn paint(modules: &[u8], width: usize, scale: usize) -> (usize, Vec<u8>) {
        let quiet = scale * 4;
        let side = width * scale + quiet * 2;
        let mut luma = vec![255u8; side * side];
        for y in 0..width {
            for x in 0..width {
                if modules[y * width + x] == 0 {
                    continue;
                }
                for dy in 0..scale {
                    for dx in 0..scale {
                        luma[(quiet + y * scale + dy) * side + quiet + x * scale + dx] = 0;
                    }
                }
            }
        }
        (side, luma)
    }

    fn blur3(src: &[u8], side: usize) -> Vec<u8> {
        let mut out = vec![0u8; side * side];
        for y in 0..side {
            for x in 0..side {
                let mut sum = 0u16;
                for dy in 0..3 {
                    for dx in 0..3 {
                        let xx = x as i32 + dx as i32 - 1;
                        let yy = y as i32 + dy as i32 - 1;
                        let px = if xx >= 0 && yy >= 0 && (xx as usize) < side && (yy as usize) < side {
                            src[yy as usize * side + xx as usize]
                        } else {
                            255
                        };
                        sum += px as u16;
                    }
                }
                out[y * side + x] = (sum / 9) as u8;
            }
        }
        out
    }

    fn place(qr: &[u8], qr_side: usize, frame_w: usize, frame_h: usize, stride_pad: usize, pixel: usize) -> (usize, usize, usize, Vec<u8>) {
        let stride = (frame_w * pixel) + stride_pad;
        let mut luma = vec![0u8; stride * frame_h];
        let ox = (frame_w - qr_side) / 2;
        let oy = (frame_h - qr_side) / 2;
        for y in 0..qr_side {
            for x in 0..qr_side {
                let at = (oy + y) * stride + (ox + x) * pixel;
                luma[at] = qr[y * qr_side + x];
                if pixel == 2 {
                    luma[at + 1] = 0x5a;
                }
            }
        }
        (frame_w, frame_h, stride, luma)
    }

    fn symbol(salt: u8) -> Vec<u8> {
        let entropy = vec![salt; 24];
        let mut show = Showing::start(256 * 1024, &entropy, "", [0u8; 16], 0).unwrap();
        show.next_frame_bytes().unwrap()
    }

    #[test]
    fn a_blurred_code_on_a_dark_frame_is_read_with_stride() {
        for salt in [1u8, 4, 9] {
            let frame = symbol(salt);
            let (mw, modules) = encode_modules(&frame, crate::proto::QR_VERSION).unwrap();
            for scale in [4usize, 6] {
                let (side, qr) = paint(&modules, mw, scale);
                let blurred = blur3(&qr, side);
                let frame_w = side + 80;
                let frame_h = side + 48;
                let (w, h, stride, luma) = place(&blurred, side, frame_w, frame_h, 64, 1);
                let back = decode_camera(&luma, w, h, stride, 1);
                assert_eq!(back, frame, "salt {salt} scale {scale}");
                let shrunk = stride * (h - 1) + w;
                let back = decode_camera(&luma[..shrunk], w, h, stride, 1);
                assert_eq!(back, frame, "short last row salt {salt} scale {scale}");
            }
        }
    }

    #[test]
    fn pixel_stride_and_a_sideways_frame_still_read() {
        let frame = symbol(2);
        let (mw, modules) = encode_modules(&frame, crate::proto::QR_VERSION).unwrap();
        let (side, qr) = paint(&modules, mw, 4);
        let blurred = blur3(&qr, side);
        let (w, h, stride, luma) = place(&blurred, side, side + 32, side + 32, 32, 2);
        assert_eq!(decode_camera(&luma, w, h, stride, 2), frame);

        let mut turned = vec![0u8; h * w];
        for y in 0..h {
            for x in 0..w {
                turned[x * h + (h - 1 - y)] = luma[y * stride + x * 2];
            }
        }
        assert_eq!(decode_camera(&turned, h, w, h, 1), frame);
    }

    #[test]
    fn padding_is_not_read_as_pixels() {
        let frame = symbol(6);
        let (mw, modules) = encode_modules(&frame, crate::proto::QR_VERSION).unwrap();
        let (side, qr) = paint(&modules, mw, 4);
        let (w, h, stride, luma) = place(&qr, side, side + 16, side + 16, 64, 1);
        assert_eq!(decode_camera(&luma, w, h, stride, 1), frame);
        let ignored = decode_camera(&luma, w, h, w, 1);
        assert!(ignored.is_empty());
    }

    #[test]
    fn ink_modules_on_a_lime_field_still_read() {
        let frame = symbol(3);
        let (mw, modules) = encode_modules(&frame, crate::proto::QR_VERSION).unwrap();
        let (side, qr) = paint(&modules, mw, 4);
        let blurred = blur3(&qr, side);
        let (w, h, stride, mut luma) = place(&blurred, side, side + 40, side + 40, 16, 1);
        for px in &mut luma {
            *px = (0x1e + (*px as u16) * (0xde - 0x1e) / 255) as u8;
        }
        assert_eq!(decode_camera(&luma, w, h, stride, 1), frame);
    }

    #[test]
    fn a_code_between_bars_is_read_from_the_center() {
        let frame = symbol(8);
        let (mw, modules) = encode_modules(&frame, crate::proto::QR_VERSION).unwrap();
        let (side, qr) = paint(&modules, mw, 4);
        let frame_w = side + 64;
        let frame_h = side * 3;
        let mut luma = vec![0x20u8; frame_w * frame_h];
        let ox = (frame_w - side) / 2;
        let oy = (frame_h - side) / 2;
        for y in 0..side {
            for x in 0..side {
                luma[(oy + y) * frame_w + ox + x] = qr[y * side + x];
            }
        }
        assert_eq!(decode_camera(&luma, frame_w, frame_h, frame_w, 1), frame);
    }

    #[test]
    fn noise_does_not_hang() {
        let mut noise = vec![0u8; 180 * 120];
        for (i, cell) in noise.iter_mut().enumerate() {
            *cell = ((i * 17) % 251) as u8;
        }
        let started = Instant::now();
        assert!(decode_camera(&noise, 180, 120, 180, 1).is_empty());
        assert!(started.elapsed().as_secs() < 3);
    }
}
