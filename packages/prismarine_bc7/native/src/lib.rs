//! BC7 blocks from RGBA8 pixels and back, on threads of the call.

use intel_tex_2::{bc7, RgbaSurface};
use std::panic::catch_unwind;

/// How long the encoder searches for each block.
#[derive(Copy, Clone)]
pub enum Quality {
    Fast,
    Basic,
    Slow,
}

/// The bytes of the BC7 blocks of an image, or None for an empty image or
/// one whose bytes do not fit the address space.
pub fn block_bytes(width: usize, height: usize) -> Option<usize> {
    if width == 0 || height == 0 {
        return None;
    }
    width
        .div_ceil(4)
        .checked_mul(height.div_ceil(4))?
        .checked_mul(16)
}

fn pixel_bytes(width: usize, height: usize) -> Option<usize> {
    width.checked_mul(height)?.checked_mul(4)
}

fn settings(quality: Quality, alpha: bool) -> bc7::EncodeSettings {
    match (quality, alpha) {
        (Quality::Fast, false) => bc7::opaque_fast_settings(),
        (Quality::Fast, true) => bc7::alpha_fast_settings(),
        (Quality::Basic, false) => bc7::opaque_basic_settings(),
        (Quality::Basic, true) => bc7::alpha_basic_settings(),
        (Quality::Slow, false) => bc7::opaque_slow_settings(),
        (Quality::Slow, true) => bc7::alpha_slow_settings(),
    }
}

/// The share of each thread, in rows of blocks.
fn rows_per_thread(rows: usize, threads: usize) -> usize {
    rows.div_ceil(threads.clamp(1, rows.max(1)))
}

/// Encodes `rgba` into `out`. A side that is no multiple of 4 repeats its
/// last pixel to fill the blocks. Returns false if a length does not fit.
pub fn encode(
    rgba: &[u8],
    width: usize,
    height: usize,
    quality: Quality,
    threads: usize,
    out: &mut [u8],
) -> bool {
    if pixel_bytes(width, height) != Some(rgba.len())
        || block_bytes(width, height) != Some(out.len())
    {
        return false;
    }
    let alpha = rgba.chunks_exact(4).any(|p| p[3] != 255);
    let set = settings(quality, alpha);
    let row_bytes = width.div_ceil(4) * 16;
    let share = rows_per_thread(height.div_ceil(4), threads);
    std::thread::scope(|scope| {
        for (i, part) in out.chunks_mut(share * row_bytes).enumerate() {
            let set = &set;
            scope.spawn(move || {
                let mut strip = vec![0u8; width.div_ceil(4) * 4 * 4 * 4];
                for (j, blocks) in part.chunks_exact_mut(row_bytes).enumerate() {
                    fill_strip(rgba, width, height, (i * share + j) * 4, &mut strip);
                    let surface = RgbaSurface {
                        data: &strip,
                        width: (width.div_ceil(4) * 4) as u32,
                        height: 4,
                        stride: (width.div_ceil(4) * 16) as u32,
                    };
                    bc7::compress_blocks_into(set, &surface, blocks);
                }
            });
        }
    });
    true
}

/// Copies four rows of pixels from row `top` into `strip`, whose width is
/// the next multiple of 4. Pixels past an edge repeat the last one.
fn fill_strip(rgba: &[u8], width: usize, height: usize, top: usize, strip: &mut [u8]) {
    let line = width * 4;
    for (y, to) in strip.chunks_exact_mut(width.div_ceil(4) * 16).enumerate() {
        let from = &rgba[(top + y).min(height - 1) * line..][..line];
        let (pixels, rest) = to.split_at_mut(line);
        pixels.copy_from_slice(from);
        for p in rest.chunks_exact_mut(4) {
            p.copy_from_slice(&from[line - 4..]);
        }
    }
}

/// Decodes `blocks` into the RGBA8 pixels of `out`. Returns false if a
/// length does not fit.
pub fn decode(blocks: &[u8], width: usize, height: usize, out: &mut [u8]) -> bool {
    if pixel_bytes(width, height) != Some(out.len())
        || block_bytes(width, height) != Some(blocks.len())
    {
        return false;
    }
    let across = width.div_ceil(4);
    let line = width * 4;
    for (i, block) in blocks.chunks_exact(16).enumerate() {
        let mut texels = [0u8; 64];
        bcdec_rs::bc7(block, &mut texels, 16);
        let (x, y) = (i % across * 4, i / across * 4);
        let bytes = (width - x).min(4) * 4;
        for row in 0..(height - y).min(4) {
            let at = (y + row) * line + x * 4;
            out[at..at + bytes].copy_from_slice(&texels[row * 16..][..bytes]);
        }
    }
    true
}

/// Encodes `width * height` RGBA8 pixels at `rgba` into the blocks at `out`,
/// of `out_len` bytes. `quality` is 0 for fast, 1 for basic and 2 for slow.
/// Returns 1, or 0 if a length does not fit or the encoder fails.
///
/// # Safety
/// `rgba` points at `rgba_len` readable bytes and `out` at `out_len`
/// writable bytes that do not overlap them.
#[no_mangle]
pub unsafe extern "C" fn prismarine_bc7_encode(
    rgba: *const u8,
    rgba_len: usize,
    width: u32,
    height: u32,
    quality: u32,
    threads: u32,
    out: *mut u8,
    out_len: usize,
) -> i32 {
    if rgba.is_null() || out.is_null() {
        return 0;
    }
    // SAFETY: the caller gives rgba_len readable bytes for the whole call.
    let rgba = unsafe { std::slice::from_raw_parts(rgba, rgba_len) };
    // SAFETY: the caller gives out_len writable bytes apart from the pixels.
    let out = unsafe { std::slice::from_raw_parts_mut(out, out_len) };
    let quality = match quality {
        0 => Quality::Fast,
        1 => Quality::Basic,
        _ => Quality::Slow,
    };
    let run = std::panic::AssertUnwindSafe(|| {
        encode(
            rgba,
            width as usize,
            height as usize,
            quality,
            threads as usize,
            out,
        )
    });
    i32::from(catch_unwind(run).unwrap_or(false))
}

/// Decodes the blocks at `blocks` into `width * height` RGBA8 pixels at
/// `out`. Returns 1, or 0 if a length does not fit.
///
/// # Safety
/// `blocks` points at `blocks_len` readable bytes and `out` at `out_len`
/// writable bytes that do not overlap them.
#[no_mangle]
pub unsafe extern "C" fn prismarine_bc7_decode(
    blocks: *const u8,
    blocks_len: usize,
    width: u32,
    height: u32,
    out: *mut u8,
    out_len: usize,
) -> i32 {
    if blocks.is_null() || out.is_null() {
        return 0;
    }
    // SAFETY: the caller gives blocks_len readable bytes for the whole call.
    let blocks = unsafe { std::slice::from_raw_parts(blocks, blocks_len) };
    // SAFETY: the caller gives out_len writable bytes apart from the blocks.
    let out = unsafe { std::slice::from_raw_parts_mut(out, out_len) };
    let run = std::panic::AssertUnwindSafe(|| decode(blocks, width as usize, height as usize, out));
    i32::from(catch_unwind(run).unwrap_or(false))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn smooth(width: usize, height: usize, alpha: bool) -> Vec<u8> {
        let mut v = Vec::new();
        for y in 0..height {
            for x in 0..width {
                let a = if alpha { 255 - (x * 3) as u8 } else { 255 };
                v.extend([(x * 5) as u8, (y * 5) as u8, ((x + y) * 2) as u8, a]);
            }
        }
        v
    }

    fn worst(a: &[u8], b: &[u8]) -> u8 {
        a.iter()
            .zip(b)
            .map(|(a, b)| a.abs_diff(*b))
            .max()
            .unwrap_or(0)
    }

    fn round(width: usize, height: usize, alpha: bool, threads: usize) -> u8 {
        let rgba = smooth(width, height, alpha);
        let mut blocks = vec![0; block_bytes(width, height).unwrap()];
        assert!(encode(
            &rgba,
            width,
            height,
            Quality::Basic,
            threads,
            &mut blocks
        ));
        let mut back = vec![0; rgba.len()];
        assert!(decode(&blocks, width, height, &mut back));
        worst(&rgba, &back)
    }

    #[test]
    fn a_smooth_picture_comes_back() {
        assert!(round(32, 32, false, 1) <= 12);
        assert!(round(32, 32, true, 4) <= 12);
    }

    #[test]
    fn sides_that_are_no_multiple_of_four() {
        for (w, h) in [(1, 1), (2, 1), (5, 3), (7, 9)] {
            assert!(round(w, h, false, 3) <= 12, "{w}x{h}");
        }
    }

    #[test]
    fn opaque_pixels_stay_opaque() {
        let rgba = smooth(16, 16, false);
        let mut blocks = vec![0; 256];
        assert!(encode(&rgba, 16, 16, Quality::Fast, 1, &mut blocks));
        let mut back = vec![0; rgba.len()];
        assert!(decode(&blocks, 16, 16, &mut back));
        assert!(back.chunks_exact(4).all(|p| p[3] == 255));
    }

    #[test]
    fn the_threads_do_not_change_the_blocks() {
        let rgba = smooth(40, 36, true);
        let size = block_bytes(40, 36).unwrap();
        let (mut one, mut many) = (vec![0; size], vec![0; size]);
        assert!(encode(&rgba, 40, 36, Quality::Basic, 1, &mut one));
        assert!(encode(&rgba, 40, 36, Quality::Basic, 7, &mut many));
        assert_eq!(one, many);
    }

    #[test]
    fn a_wrong_length_is_refused() {
        assert!(!encode(&[0; 63], 4, 4, Quality::Basic, 1, &mut [0; 16]));
        assert!(!encode(&[0; 64], 4, 4, Quality::Basic, 1, &mut [0; 15]));
        assert!(!decode(&[0; 15], 4, 4, &mut [0; 64]));
        assert!(!encode(&[], 0, 4, Quality::Basic, 1, &mut []));
    }
}
