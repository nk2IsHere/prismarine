//! Inflates gzip files into buffers of the library, on the calling thread or
//! on a thread of the pool.

use std::ffi::c_void;
use std::io::Read;

use flate2::read::MultiGzDecoder;

use crate::port::{hold, Port};
use crate::{alloc_out, fail, pool, prismarine_archive_free, status};

/// The size of the file in a one-member gzip file, the last 4 bytes of the
/// member (RFC 1952 ISIZE), or None for data too short to be gzip.
fn stated_size(gz: &[u8]) -> Option<usize> {
    let n = gz.len();
    if n < 18 {
        return None;
    }
    let mut b = [0u8; 4];
    b.copy_from_slice(&gz[n - 4..]);
    Some(u32::from_le_bytes(b) as usize)
}

/// Copies `bytes` into a new buffer of the library.
fn buffer_of(bytes: &[u8]) -> Result<(*mut u8, usize), String> {
    let n = bytes.len();
    let p = alloc_out(n);
    if p.is_null() {
        return Err(format!("gzip: no memory for {n} bytes"));
    }
    // SAFETY: alloc_out returned `n` writable bytes at p, which do not
    // overlap `bytes`.
    unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, n) };
    Ok((p, n))
}

/// Inflates the gzip file `gz` into a new buffer of the library and returns
/// it with its length. The decoder checks each member's CRC and size. A file
/// of more than one member or of 4 GB or more inflates through a growing
/// buffer and is copied once.
pub fn gunzip(gz: &[u8]) -> Result<(*mut u8, usize), String> {
    let mut d = MultiGzDecoder::new(gz);
    if let Some(n) = stated_size(gz) {
        let p = alloc_out(n);
        if p.is_null() {
            return Err(format!("gzip: no memory for {n} bytes"));
        }
        // SAFETY: alloc_out returned `n` writable bytes at p.
        let out = unsafe { std::slice::from_raw_parts_mut(p, n) };
        let mut more = [0u8; 1];
        match d.read_exact(out).and_then(|()| d.read(&mut more)) {
            Ok(0) => return Ok((p, n)),
            Ok(_) | Err(_) => {
                // SAFETY: p came from alloc_out and is freed once.
                unsafe { prismarine_archive_free(p) };
                d = MultiGzDecoder::new(gz);
            }
        }
    }
    let mut all = Vec::new();
    d.read_to_end(&mut all).map_err(|e| format!("gzip: {e}"))?;
    buffer_of(&all)
}

/// Returns a new buffer of `len` bytes of the library, or null. The caller
/// fills it and hands it to `prismarine_archive_gunzip_async` or frees it
/// with `prismarine_archive_free`.
#[no_mangle]
pub extern "C" fn prismarine_archive_alloc(len: u64) -> *mut u8 {
    let p = alloc_out(len as usize);
    if p.is_null() {
        return fail(format!("no memory for {len} bytes"), p);
    }
    p
}

/// Inflates the gzip file of `len` bytes at `gz` into a new buffer and
/// writes its length to `out_len`. Returns the buffer, or null.
///
/// # Safety
/// `gz` points to `len` readable bytes and `out_len` to a writable u64.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_gunzip(
    gz: *const u8,
    len: u64,
    out_len: *mut u64,
) -> *mut u8 {
    // SAFETY: the caller passes `len` readable bytes at `gz`.
    let src = unsafe { std::slice::from_raw_parts(gz, len as usize) };
    match gunzip(src) {
        Ok((p, n)) => {
            // SAFETY: the caller passes a writable u64 at out_len.
            unsafe { out_len.write(n as u64) };
            p
        }
        Err(e) => fail(e, std::ptr::null_mut()),
    }
}

/// Inflates the gzip file of `len` bytes in `gz`, a buffer of
/// `prismarine_archive_alloc` that this call takes and frees, on a thread of
/// the pool. Posts `[token, [address, length]]` of the new buffer to `port`,
/// whose isolate frees it, or `[token, error]`. Returns 0, or -1 when the
/// pool does not run. The buffer `gz` is freed in either case.
///
/// # Safety
/// `gz` came from `prismarine_archive_alloc` with at least `len` bytes and is
/// not used by the caller after the call. `port` came from
/// `prismarine_archive_port_new` and is not closed.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_gunzip_async(
    gz: *mut u8,
    len: u64,
    port: *const Port,
    token: u64,
) -> i32 {
    // SAFETY: the caller's contract.
    let port = unsafe { hold(port) };
    let src = Taken(gz.cast());
    let r = pool::spawn(move || {
        let src = src;
        // SAFETY: the buffer holds `len` bytes and only this job reads it
        // before it frees it below.
        let bytes = unsafe { std::slice::from_raw_parts(src.0 as *const u8, len as usize) };
        let made = gunzip(bytes);
        // SAFETY: the buffer came from alloc_out and is freed once, after its
        // last read.
        unsafe { prismarine_archive_free(src.0.cast()) };
        match made {
            Ok((p, n)) => {
                if !port.send_owned(token, p, n) {
                    // SAFETY: the VM did not take the message, so no isolate
                    // frees p, a buffer of alloc_out.
                    unsafe { prismarine_archive_free(p) };
                }
            }
            Err(e) => port.send_error(token, &e),
        }
    });
    if r.is_err() {
        // SAFETY: the job did not run, so the buffer is freed here once.
        unsafe { prismarine_archive_free(gz) };
    }
    status(r)
}

/// A buffer that the job of `prismarine_archive_gunzip_async` takes.
struct Taken(*mut c_void);

// SAFETY: the buffer is read and freed only by the one job that takes it.
unsafe impl Send for Taken {}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::io::Write;

    fn gz(data: &[u8]) -> Vec<u8> {
        let mut e = GzEncoder::new(Vec::new(), Compression::default());
        e.write_all(data).unwrap();
        e.finish().unwrap()
    }

    fn take(r: (*mut u8, usize)) -> Vec<u8> {
        // SAFETY: the buffer of gunzip holds r.1 bytes and is freed once.
        unsafe {
            let v = std::slice::from_raw_parts(r.0, r.1).to_vec();
            prismarine_archive_free(r.0);
            v
        }
    }

    #[test]
    fn inflates_one_member() {
        let data: Vec<u8> = (0..300_000u32).map(|i| (i * 7 % 251) as u8).collect();
        assert_eq!(take(gunzip(&gz(&data)).unwrap()), data);
        assert_eq!(take(gunzip(&gz(&[])).unwrap()), Vec::<u8>::new());
    }

    #[test]
    fn inflates_two_members_through_the_growing_buffer() {
        let (a, b) = (vec![1u8; 5000], vec![2u8; 70]);
        let mut both = gz(&a);
        both.extend(gz(&b));
        // The last member's size is not the file's, and the file inflates
        // through the growing buffer.
        let mut ab = a.clone();
        ab.extend(&b);
        assert_eq!(take(gunzip(&both).unwrap()), ab);
    }

    #[test]
    fn refuses_damaged_data() {
        let mut g = gz(&vec![9u8; 4000]);
        let k = g.len() - 6;
        g[k] ^= 0xff;
        assert!(gunzip(&g).is_err());
        assert!(gunzip(b"not gzip at all, but long enough").is_err());
    }
}
