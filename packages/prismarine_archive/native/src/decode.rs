//! Decodes the zstd data of entries. A whole entry decodes with one context
//! per thread, which keeps no window buffer, and a part of one with a context
//! of its own. Each thread also keeps a buffer for the packed bytes of an
//! entry.

use std::cell::RefCell;
use std::io;

use zstd::zstd_safe::{get_error_name, DCtx, InBuffer, OutBuffer, ResetDirective};

/// Packed bytes up to this size are read into the thread's own buffer,
/// which a thread keeps for its next read. A larger entry reads into a
/// buffer of its own.
const KEPT: usize = 4 << 20;

/// The input read at once by a decode of part of an entry.
const CHUNK: usize = 128 << 10;

thread_local! {
    static DCTX: RefCell<Option<DCtx<'static>>> = const { RefCell::new(None) };
    static PACKED: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn code(e: usize) -> String {
    format!("zstd: {}", get_error_name(e))
}

fn with_dctx<T>(f: impl FnOnce(&mut DCtx<'static>) -> Result<T, String>) -> Result<T, String> {
    DCTX.with(|c| {
        let mut c = c.borrow_mut();
        if c.is_none() {
            *c = Some(DCtx::try_create().ok_or("zstd: no memory for a context")?);
        }
        let d = c.as_mut().ok_or("zstd: no context")?;
        d.reset(ResetDirective::SessionOnly).map_err(code)?;
        f(d)
    })
}

/// Calls `f` with a buffer of `len` bytes, the thread's own for a small one.
pub fn with_packed<T>(len: usize, f: impl FnOnce(&mut [u8]) -> T) -> T {
    if len > KEPT {
        return f(&mut vec![0u8; len]);
    }
    PACKED.with(|b| {
        let mut b = b.borrow_mut();
        if b.len() < len {
            b.resize(len, 0);
        }
        f(&mut b[..len])
    })
}

/// Decodes the whole zstd data `src` into `out`, which has the size of the
/// entry's file.
pub fn zstd_whole(src: &[u8], out: &mut [u8]) -> Result<(), String> {
    with_dctx(|d| {
        let n = d.decompress(out, src).map_err(code)?;
        if n != out.len() {
            return Err(format!(
                "zstd: {n} bytes decoded where the entry holds {}",
                out.len()
            ));
        }
        Ok(())
    })
}

/// Decodes `out.len()` bytes from byte `skip` of an entry's file. `more`
/// fills a buffer with the next packed bytes and returns their count, 0 at
/// the end of the entry's data.
pub fn zstd_part(
    mut more: impl FnMut(&mut [u8]) -> io::Result<usize>,
    mut skip: u64,
    out: &mut [u8],
) -> Result<(), String> {
    if out.is_empty() {
        return Ok(());
    }
    // A context of its own, dropped after the read: a streamed decode keeps
    // a buffer of the frame's window, several MB, that a whole decode does
    // not need.
    let mut own = DCtx::try_create().ok_or("zstd: no memory for a context")?;
    let d = &mut own;
    {
        let mut chunk = vec![0u8; CHUNK];
        let mut discard = vec![0u8; if skip > 0 { CHUNK } else { 0 }];
        let (mut filled, want) = (0, out.len());
        loop {
            let n = more(&mut chunk).map_err(|e| e.to_string())?;
            if n == 0 {
                return Err("zstd: the data ends before the range".into());
            }
            let mut input = InBuffer::around(&chunk[..n]);
            loop {
                let made = if skip > 0 {
                    let k = skip.min(discard.len() as u64) as usize;
                    let mut o = OutBuffer::around(&mut discard[..k]);
                    d.decompress_stream(&mut o, &mut input).map_err(code)?;
                    skip -= o.pos() as u64;
                    o.pos()
                } else {
                    let mut o = OutBuffer::around(&mut out[filled..]);
                    d.decompress_stream(&mut o, &mut input).map_err(code)?;
                    let made = o.pos();
                    filled += made;
                    if filled == want {
                        return Ok(());
                    }
                    made
                };
                if input.pos() == n && made == 0 {
                    break;
                }
            }
        }
    }
}
