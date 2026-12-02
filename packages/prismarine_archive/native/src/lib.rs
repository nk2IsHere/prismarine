//! Zip archives with zstd entries for every isolate of a process.
//!
//! An archive opens once per file in the process and is found by a handle,
//! a number that every isolate and isolate group of the process can use.
//! The `zip` crate reads the central directory and the entries and writes new
//! archives. A read returns memory of this library that the caller frees with
//! `prismarine_archive_free`. A call that fails returns its failure value and
//! keeps a message for `prismarine_archive_error` on the calling thread.

mod archive;
mod decode;
mod folders;
mod pool;
mod times;
mod writer;

use std::alloc::{alloc, dealloc, Layout};
use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::SystemTime;

pub use archive::{Archive, EntryInfo};
pub use writer::{Job, Writer};

thread_local! {
    static ERROR: RefCell<String> = const { RefCell::new(String::new()) };
}

fn fail<T>(e: String, value: T) -> T {
    ERROR.with(|m| *m.borrow_mut() = e);
    value
}

/// A file's size and time.
type Stamp = (u64, Option<SystemTime>);

struct Open {
    archive: Arc<Archive>,
    refs: usize,
    /// The size and time of the file when it was opened.
    stamp: Stamp,
}

#[derive(Default)]
struct Registry {
    next: u64,
    open: HashMap<u64, Open>,
    by_path: HashMap<String, u64>,
    writers: HashMap<u64, Arc<Writer>>,
    /// The answers of [`holds`] by the archive's path and the asked name,
    /// with the file's size and time at the look.
    held: HashMap<(String, String), (Stamp, bool)>,
}

static REGISTRY: Mutex<Option<Registry>> = Mutex::new(None);

fn registry() -> MutexGuard<'static, Option<Registry>> {
    REGISTRY.lock().unwrap_or_else(|e| e.into_inner())
}

fn with_registry<T>(f: impl FnOnce(&mut Registry) -> T) -> T {
    f(registry().get_or_insert_with(Registry::default))
}

fn stamp(path: &str) -> Stamp {
    std::fs::metadata(path).map_or((0, None), |m| (m.len(), m.modified().ok()))
}

/// Opens the archive at `path`, or returns the handle of the one open
/// already when the file did not change since. A file written again opens
/// anew, while the holders of the old handle keep reading the old file.
pub fn open(path: &str) -> Result<u64, String> {
    let now = stamp(path);
    let had = with_registry(|r| {
        let h = *r.by_path.get(path)?;
        let o = r.open.get_mut(&h)?;
        (o.stamp == now).then(|| {
            o.refs += 1;
            h
        })
    });
    if let Some(h) = had {
        return Ok(h);
    }
    let archive = Arc::new(Archive::open(path)?);
    Ok(with_registry(|r| {
        r.next += 1;
        let h = r.next;
        r.open.insert(
            h,
            Open {
                archive,
                refs: 1,
                stamp: now,
            },
        );
        r.by_path.insert(path.to_string(), h);
        h
    }))
}

/// Whether the archive at `path` holds an entry `name`, compared without
/// case. An archive open in the process answers from its index. Another is
/// read once for the look and closed again. The answer is kept for the
/// process until the file changes.
pub fn holds(path: &str, name: &str) -> Result<bool, String> {
    let now = stamp(path);
    let key = (path.to_string(), name.to_lowercase());
    let open = with_registry(|r| {
        if let Some((s, b)) = r.held.get(&key) {
            if *s == now {
                return Some(Ok(*b));
            }
        }
        let h = *r.by_path.get(path)?;
        let o = r.open.get(&h)?;
        (o.stamp == now).then(|| Err(o.archive.clone()))
    });
    let b = match open {
        Some(Ok(b)) => return Ok(b),
        Some(Err(a)) => a.find(name).is_some(),
        None => Archive::open(path)?.find(name).is_some(),
    };
    with_registry(|r| r.held.insert(key, (now, b)));
    Ok(b)
}

/// Gives back one opening of the handle. The archive closes after the last.
pub fn close(h: u64) {
    with_registry(|r| {
        let Some(o) = r.open.get_mut(&h) else { return };
        o.refs -= 1;
        if o.refs == 0 {
            let path = o.archive.path.clone();
            r.open.remove(&h);
            if r.by_path.get(&path) == Some(&h) {
                r.by_path.remove(&path);
            }
        }
    })
}

pub fn archive(h: u64) -> Result<Arc<Archive>, String> {
    with_registry(|r| r.open.get(&h).map(|o| o.archive.clone()))
        .ok_or_else(|| format!("no open archive has the handle {h}"))
}

fn writer(w: u64) -> Result<Arc<Writer>, String> {
    with_registry(|r| r.writers.get(&w).cloned())
        .ok_or_else(|| format!("no writer has the handle {w}"))
}

/// Bytes before each returned buffer that hold its length.
const HEAD: usize = 16;

fn layout(len: usize) -> Option<Layout> {
    Layout::from_size_align(len.checked_add(HEAD)?, HEAD).ok()
}

/// A buffer of `len` bytes aligned to 16 for the caller, or null.
fn alloc_out(len: usize) -> *mut u8 {
    let Some(l) = layout(len) else {
        return std::ptr::null_mut();
    };
    // SAFETY: the layout has a size of at least HEAD bytes.
    let base = unsafe { alloc(l) };
    if base.is_null() {
        return base;
    }
    // SAFETY: the allocation holds HEAD bytes before the caller's part, and
    // its alignment of 16 suits a u64.
    unsafe {
        (base as *mut u64).write(len as u64);
        base.add(HEAD)
    }
}

/// Frees a buffer that a read returned. Null does nothing.
///
/// # Safety
/// `p` is null or a buffer of this library's reads, freed once.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_free(p: *mut u8) {
    if p.is_null() {
        return;
    }
    // SAFETY: the caller passes a pointer that alloc_out returned, which is
    // HEAD bytes after the allocation that holds its length.
    unsafe {
        let base = p.sub(HEAD);
        let len = (base as *const u64).read() as usize;
        if let Some(l) = layout(len) {
            dealloc(base, l);
        }
    }
}

/// The UTF-8 string of `len` bytes at `p`.
///
/// # Safety
/// `p` points to `len` readable bytes.
unsafe fn text<'a>(p: *const u8, len: usize) -> Result<&'a str, String> {
    if len == 0 {
        return Ok("");
    }
    // SAFETY: the caller passes `len` readable bytes at `p`.
    let b = unsafe { std::slice::from_raw_parts(p, len) };
    std::str::from_utf8(b).map_err(|e| format!("a name that is not UTF-8: {e}"))
}

/// Copies the calling thread's last message into `buf` and returns its full
/// length in bytes.
///
/// # Safety
/// `buf` points to `cap` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_error(buf: *mut u8, cap: usize) -> usize {
    ERROR.with(|m| {
        let m = m.borrow();
        let n = m.len().min(cap);
        // SAFETY: the caller passes `cap` writable bytes at `buf`. n is at
        // most cap.
        unsafe { std::ptr::copy_nonoverlapping(m.as_ptr(), buf, n) };
        m.len()
    })
}

/// Opens the archive at the UTF-8 path. Returns its handle, or 0.
///
/// # Safety
/// `path` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_open(path: *const u8, len: usize) -> u64 {
    // SAFETY: the caller's contract.
    match unsafe { text(path, len) }.and_then(open) {
        Ok(h) => h,
        Err(e) => fail(e, 0),
    }
}

#[no_mangle]
pub extern "C" fn prismarine_archive_close(h: u64) {
    close(h)
}

/// 1 when the archive at the UTF-8 path holds an entry of the UTF-8 name,
/// compared without case, 0 when not, -1 on a failure ([`holds`]).
///
/// # Safety
/// `path` and `name` point to their lengths of readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_holds(
    path: *const u8,
    path_len: usize,
    name: *const u8,
    name_len: usize,
) -> i32 {
    // SAFETY: the caller's contract.
    let r = unsafe { text(path, path_len).and_then(|p| holds(p, text(name, name_len)?)) };
    match r {
        Ok(b) => b as i32,
        Err(e) => fail(e, -1),
    }
}

/// The count of entries, or -1.
#[no_mangle]
pub extern "C" fn prismarine_archive_count(h: u64) -> i64 {
    archive(h).map_or_else(|e| fail(e, -1), |a| a.count() as i64)
}

/// The entry of a name compared without case, -1 for none, -2 on a failure.
///
/// # Safety
/// `name` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_find(h: u64, name: *const u8, len: usize) -> i64 {
    // SAFETY: the caller's contract.
    let r = archive(h).and_then(|a| Ok(a.find(unsafe { text(name, len) }?)));
    match r {
        Ok(Some(i)) => i as i64,
        Ok(None) => -1,
        Err(e) => fail(e, -2),
    }
}

/// Fills `out` with entry `i`'s numbers. Returns 0, or -1.
///
/// # Safety
/// `out` points to a writable `EntryInfo`.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_info(h: u64, i: u64, out: *mut EntryInfo) -> i32 {
    match archive(h).and_then(|a| a.info(i as usize)) {
        Ok(info) => {
            // SAFETY: the caller passes a writable EntryInfo.
            unsafe { out.write(info) };
            0
        }
        Err(e) => fail(e, -1),
    }
}

/// The offset of entry `i`'s data in the archive file, or -1.
#[no_mangle]
pub extern "C" fn prismarine_archive_data_offset(h: u64, i: u64) -> i64 {
    archive(h)
        .and_then(|a| a.data_offset(i as usize))
        .map_or_else(|e| fail(e, -1), |o| o as i64)
}

/// Every name in entry order, each followed by a zero byte. The bytes stay
/// valid while the handle is open. Null on a failure.
///
/// # Safety
/// `len` points to a writable u64.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_names(h: u64, len: *mut u64) -> *const u8 {
    match archive(h) {
        Ok(a) => {
            // SAFETY: the caller passes a writable u64.
            unsafe { len.write(a.names.len() as u64) };
            a.names.as_ptr()
        }
        Err(e) => fail(e, std::ptr::null()),
    }
}

/// The subfolders and files of the folder at the UTF-8 path, compared
/// without case, '' for the root. Each is a record of its entry's number
/// (u32::MAX for a folder), its path's length in bytes (u32) and its path.
/// Returns a buffer of `*len` bytes, empty when no entry is in the folder,
/// or null.
///
/// # Safety
/// `path` points to `path_len` readable bytes and `len` to a writable u64.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_list(
    h: u64,
    path: *const u8,
    path_len: usize,
    len: *mut u64,
) -> *mut u8 {
    // SAFETY: the caller's contract.
    let r =
        archive(h).and_then(|a| Ok(a.list(unsafe { text(path, path_len) }?).unwrap_or_default()));
    let bytes = match r {
        Ok(b) => b,
        Err(e) => return fail(e, std::ptr::null_mut()),
    };
    let p = alloc_out(bytes.len());
    if p.is_null() {
        return fail(format!("no memory for {} bytes", bytes.len()), p);
    }
    // SAFETY: alloc_out returned bytes.len() writable bytes at p. The
    // caller passes a writable u64.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len());
        len.write(bytes.len() as u64);
    }
    p
}

/// 1 when an entry is in the folder at the UTF-8 path, compared without
/// case, 0 when none is, -1 on a failure.
///
/// # Safety
/// `path` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_has_folder(h: u64, path: *const u8, len: usize) -> i32 {
    // SAFETY: the caller's contract.
    match archive(h).and_then(|a| Ok(a.has_folder(unsafe { text(path, len) }?))) {
        Ok(b) => b as i32,
        Err(e) => fail(e, -1),
    }
}

/// Entry `i`'s name as the archive spells it, without a zero byte. The
/// bytes stay valid while the handle is open. Null on a failure.
///
/// # Safety
/// `len` points to a writable u64.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_name(h: u64, i: u64, len: *mut u64) -> *const u8 {
    let r = archive(h).and_then(|a| {
        if i as usize >= a.count() {
            return Err(format!("{}: no entry {i}", a.path));
        }
        let n = a.name(i as usize);
        Ok((n.as_ptr(), n.len()))
    });
    match r {
        Ok((p, n)) => {
            // SAFETY: the caller passes a writable u64.
            unsafe { len.write(n as u64) };
            p
        }
        Err(e) => fail(e, std::ptr::null()),
    }
}

/// Reads `len` bytes of entry `i` from byte `start` of its file into a new
/// buffer, or returns null. A read of the whole entry checks its CRC.
#[no_mangle]
pub extern "C" fn prismarine_archive_read(h: u64, i: u64, start: u64, len: u64) -> *mut u8 {
    let a = match archive(h) {
        Ok(a) => a,
        Err(e) => return fail(e, std::ptr::null_mut()),
    };
    let p = alloc_out(len as usize);
    if p.is_null() {
        return fail(format!("{}: no memory for {len} bytes", a.path), p);
    }
    // SAFETY: alloc_out returned `len` writable bytes at p.
    let out = unsafe { std::slice::from_raw_parts_mut(p, len as usize) };
    match a.read(i as usize, start, out) {
        Ok(()) => p,
        Err(e) => {
            // SAFETY: p came from alloc_out and is freed once.
            unsafe { prismarine_archive_free(p) };
            fail(e, std::ptr::null_mut())
        }
    }
}

/// Reads `n` whole entries into new buffers, one per entry in `outs`, reading
/// entries close to each other in one run. Returns 0, or -1 with every
/// buffer null.
///
/// # Safety
/// `entries` points to `n` readable u32 and `outs` to `n` writable pointers.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_read_many(
    h: u64,
    entries: *const u32,
    n: usize,
    outs: *mut *mut u8,
) -> i32 {
    // SAFETY: the caller's contract.
    let (entries, outs) = unsafe {
        (
            std::slice::from_raw_parts(entries, n),
            std::slice::from_raw_parts_mut(outs, n),
        )
    };
    outs.fill(std::ptr::null_mut());
    let r = archive(h).and_then(|a| {
        let mut bufs = Vec::with_capacity(n);
        for (k, &i) in entries.iter().enumerate() {
            let size = a.info(i as usize)?.size as usize;
            outs[k] = alloc_out(size);
            if outs[k].is_null() {
                return Err(format!("{}: no memory for {size} bytes", a.path));
            }
            // SAFETY: alloc_out returned `size` writable bytes. Each
            // buffer is a separate allocation.
            bufs.push(unsafe { std::slice::from_raw_parts_mut(outs[k], size) });
        }
        a.read_many(entries, &mut bufs)
    });
    match r {
        Ok(()) => 0,
        Err(e) => {
            for p in outs.iter_mut() {
                // SAFETY: each pointer is null or came from alloc_out.
                unsafe { prismarine_archive_free(*p) };
                *p = std::ptr::null_mut();
            }
            fail(e, -1)
        }
    }
}

/// The function that receives the end of an asynchronous read. It gets the
/// read's token, then the bytes and their count. A failed read gives a
/// message of `-len` bytes in place of the bytes, which the receiver frees
/// as it frees bytes.
pub type Done = extern "C" fn(token: u64, data: *mut u8, len: i64);

/// Calls `done` with the end of a read, the error as a message.
fn finish(done: Done, token: u64, r: Result<(*mut u8, usize), String>) {
    match r {
        Ok((p, n)) => done(token, p, n as i64),
        Err(e) => {
            let p = alloc_out(e.len().max(1));
            if !p.is_null() {
                // SAFETY: alloc_out returned at least e.len() writable bytes.
                unsafe { std::ptr::copy_nonoverlapping(e.as_ptr(), p, e.len()) };
            }
            done(token, p, -(e.len().max(1) as i64));
        }
    }
}

/// Reads `len` bytes of entry `i` from byte `start` on a thread of the
/// pool, or the rest of the entry when `len` is `u64::MAX`, then calls
/// `done` with `token` on that thread. Returns 0, or -1 when no archive has
/// the handle.
#[no_mangle]
pub extern "C" fn prismarine_archive_read_async(
    h: u64,
    i: u64,
    start: u64,
    len: u64,
    done: Done,
    token: u64,
) -> i32 {
    let a = match archive(h) {
        Ok(a) => a,
        Err(e) => return fail(e, -1),
    };
    status(pool::spawn(move || {
        let r = (|| {
            let n = if len == u64::MAX {
                a.info(i as usize)?.size.saturating_sub(start)
            } else {
                len
            } as usize;
            let p = alloc_out(n);
            if p.is_null() {
                return Err(format!("{}: no memory for {n} bytes", a.path));
            }
            // SAFETY: alloc_out returned `n` writable bytes at p.
            let out = unsafe { std::slice::from_raw_parts_mut(p, n) };
            match a.read(i as usize, start, out) {
                Ok(()) => Ok((p, n)),
                Err(e) => {
                    // SAFETY: p came from alloc_out and is freed once.
                    unsafe { prismarine_archive_free(p) };
                    Err(e)
                }
            }
        })();
        finish(done, token, r);
    }))
}

/// A pointer that the caller keeps valid until its read ends.
struct Kept<T>(*mut T);

// SAFETY: the caller of the asynchronous read keeps the memory valid and
// does not touch it until `done` runs, so one thread at a time uses it.
unsafe impl<T> Send for Kept<T> {}

/// Reads `n` whole entries on a thread of the pool as
/// `prismarine_archive_read_many` does, filling `outs` with the buffers and
/// `lens` with their sizes, then calls `done` with `token` and a null
/// pointer of length 0. Returns 0, or -1 when no archive has the handle.
///
/// # Safety
/// `entries` points to `n` readable u32. `outs` and `lens` point to `n`
/// writable items each and stay valid until `done` runs.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_read_many_async(
    h: u64,
    entries: *const u32,
    n: usize,
    outs: *mut *mut u8,
    lens: *mut u64,
    done: Done,
    token: u64,
) -> i32 {
    if let Err(e) = archive(h) {
        return fail(e, -1);
    }
    // SAFETY: the caller passes `n` readable u32 at `entries`.
    let list = unsafe { std::slice::from_raw_parts(entries, n) }.to_vec();
    let (outs, lens) = (Kept(outs), Kept(lens));
    status(pool::spawn(move || {
        let (outs, lens) = (outs, lens);
        // SAFETY: the caller keeps `n` writable pointers at outs.0 and
        // entries for lens.0 until `done`.
        let r = unsafe { prismarine_archive_read_many(h, list.as_ptr(), n, outs.0) };
        let a = archive(h);
        if let (0, Ok(a)) = (r, a) {
            for (k, &i) in list.iter().enumerate() {
                let size = a.info(i as usize).map_or(0, |e| e.size);
                // SAFETY: k < n. The caller's lens holds n items.
                unsafe { lens.0.add(k).write(size) };
            }
            finish(done, token, Ok((std::ptr::null_mut(), 0)));
        } else {
            let e = ERROR.with(|m| m.borrow().clone());
            finish(done, token, Err(e));
        }
    }))
}

/// Starts a new archive at the UTF-8 path, written to `<path>.new` until it
/// finishes. An ordered writer writes its entries at the end in the order
/// they were added, on `threads` threads. Returns its handle, or 0.
///
/// # Safety
/// `path` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_writer_new(
    path: *const u8,
    len: usize,
    level: i32,
    ordered: u8,
    threads: u32,
) -> u64 {
    // SAFETY: the caller's contract.
    let w = unsafe { text(path, len) }
        .and_then(|p| Writer::new(p, level as i64, ordered != 0, threads as usize));
    match w {
        Ok(w) => with_registry(|r| {
            r.next += 1;
            r.writers.insert(r.next, Arc::new(w));
            r.next
        }),
        Err(e) => fail(e, 0),
    }
}

fn status(r: Result<(), String>) -> i32 {
    r.map_or_else(|e| fail(e, -1), |()| 0)
}

/// Adds the file at `path` as the entry `name`, stored when `store` is 1.
///
/// # Safety
/// `name` and `path` point to their lengths of readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_writer_add_file(
    w: u64,
    name: *const u8,
    name_len: usize,
    path: *const u8,
    path_len: usize,
    store: u8,
) -> i32 {
    status((|| {
        // SAFETY: the caller's contract.
        let (name, path) = unsafe { (text(name, name_len)?, text(path, path_len)?) };
        writer(w)?.add(Job::File {
            name: name.to_string(),
            path: path.to_string(),
            store: store != 0,
        })
    })())
}

/// Adds `len` bytes at `data` as the entry `name` with the time `time` in
/// seconds since 1970, stored when `store` is 1. The bytes are copied.
///
/// # Safety
/// `name` points to `name_len` and `data` to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_writer_add_bytes(
    w: u64,
    name: *const u8,
    name_len: usize,
    data: *const u8,
    len: usize,
    time: i64,
    store: u8,
) -> i32 {
    status((|| {
        // SAFETY: the caller's contract.
        let name = unsafe { text(name, name_len)? };
        let data = if len == 0 {
            Vec::new()
        } else {
            // SAFETY: the caller passes `len` readable bytes at `data`.
            unsafe { std::slice::from_raw_parts(data, len) }.to_vec()
        };
        writer(w)?.add(Job::Bytes {
            name: name.to_string(),
            data,
            time,
            store: store != 0,
        })
    })())
}

/// Adds entry `i` of the open archive `h` with its packed bytes, its name and
/// its time.
#[no_mangle]
pub extern "C" fn prismarine_archive_writer_copy(w: u64, h: u64, i: u64) -> i32 {
    status((|| {
        let from = archive(h)?;
        if i as usize >= from.count() {
            return Err(format!("{}: no entry {i}", from.path));
        }
        writer(w)?.add(Job::Copy {
            from,
            index: i as usize,
        })
    })())
}

fn take_writer(w: u64) -> Result<Arc<Writer>, String> {
    with_registry(|r| r.writers.remove(&w)).ok_or_else(|| format!("no writer has the handle {w}"))
}

/// Writes the rest and the central directory and renames the archive over
/// its path. The handle ends. Returns 0, or -1.
#[no_mangle]
pub extern "C" fn prismarine_archive_writer_finish(w: u64) -> i32 {
    status(take_writer(w).and_then(|w| w.finish()))
}

/// Deletes the archive written so far. The handle ends.
#[no_mangle]
pub extern "C" fn prismarine_archive_writer_abort(w: u64) {
    if let Ok(w) = take_writer(w) {
        w.abort();
    }
}
