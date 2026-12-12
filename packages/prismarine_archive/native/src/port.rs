//! Reads that run on the pool and post their end to a receive port of the
//! isolate that asked.
//!
//! A read posts the message `[token, bytes]`, `[token, [bytes, ...]]` or
//! `[token, error]` with `Dart_PostCObject` of `dart_native_api.h`. The bytes
//! go as external typed data, which the VM frees with
//! `prismarine_archive_free` after the isolate drops them. The VM drops a
//! message to a closed port and the read frees its bytes itself.
//!
//! `Dart_PostCObject` may be called only while the VM runs. A port stops
//! posting when its isolate group frees it and when the process exits. Each
//! post holds [`GATE`] for reading and each stop holds it for writing. After a
//! stop returns, no thread of the pool calls into the VM for that port.

use std::ffi::{c_char, c_int, c_void, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Once, OnceLock, RwLock};

use crate::{alloc_out, archive, fail, pool, prismarine_archive_free, status, Archive};

/// `Dart_PostCObject` of `dart_native_api.h`.
pub type Post = unsafe extern "C" fn(port: i64, message: *mut CObject) -> bool;

/// `Dart_HandleFinalizer` of `dart_api.h`.
type Finalizer = unsafe extern "C" fn(isolate_data: *mut c_void, peer: *mut c_void);

// Values of `Dart_CObject_Type` and `Dart_TypedData_Type`.
const K_INT64: i32 = 3;
const K_STRING: i32 = 5;
const K_ARRAY: i32 = 6;
const K_EXTERNAL_TYPED_DATA: i32 = 8;
const K_UINT8: i32 = 2;

/// `Dart_CObject` of `dart_native_api.h`, with the members of its union that
/// the reads post.
#[repr(C)]
pub struct CObject {
    kind: i32,
    value: Value,
}

#[repr(C)]
union Value {
    int64: i64,
    string: *const c_char,
    array: Array,
    external: External,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Array {
    length: isize,
    values: *mut *mut CObject,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct External {
    kind: i32,
    length: isize,
    data: *mut u8,
    peer: *mut c_void,
    callback: Finalizer,
}

/// True once the process exits.
static GATE: RwLock<bool> = RwLock::new(false);
static POST: OnceLock<Post> = OnceLock::new();
static AT_EXIT: Once = Once::new();

extern "C" {
    fn atexit(f: extern "C" fn()) -> c_int;
}

extern "C" fn exiting() {
    *GATE.write().unwrap_or_else(|e| e.into_inner()) = true;
}

/// The receive port of an isolate that gets the ends of its reads.
pub struct Port {
    id: i64,
    open: AtomicBool,
}

impl Port {
    /// Posts `message`. Returns false when the VM did not take it. The caller
    /// then still owns the bytes in it.
    fn post(&self, message: &mut CObject) -> bool {
        let exiting = GATE.read().unwrap_or_else(|e| e.into_inner());
        if *exiting || !self.open.load(Ordering::Relaxed) {
            return false;
        }
        let Some(post) = POST.get() else {
            return false;
        };
        // SAFETY: the VM runs while the gate is held and the port is open.
        // The message and its items stay valid during the call.
        unsafe { post(self.id, message) }
    }

    /// Posts `[token, payload]`. Returns whether the VM took it.
    fn send(&self, token: u64, payload: &mut CObject) -> bool {
        let mut t = CObject {
            kind: K_INT64,
            value: Value {
                int64: token as i64,
            },
        };
        let mut items = [&mut t as *mut CObject, payload as *mut CObject];
        self.post(&mut array(&mut items))
    }

    /// Posts `[token, [address, length]]` of the buffer `p` of `n` bytes,
    /// which the isolate then owns and frees. Returns whether the VM took it.
    pub(crate) fn send_owned(&self, token: u64, p: *mut u8, n: usize) -> bool {
        let int = |v: i64| CObject {
            kind: K_INT64,
            value: Value { int64: v },
        };
        let (mut a, mut l) = (int(p as i64), int(n as i64));
        let mut parts = [&mut a as *mut CObject, &mut l as *mut CObject];
        self.send(token, &mut array(&mut parts))
    }

    pub(crate) fn send_error(&self, token: u64, e: &str) {
        let text = CString::new(e.replace('\0', " ")).unwrap_or_default();
        let mut s = CObject {
            kind: K_STRING,
            value: Value {
                string: text.as_ptr(),
            },
        };
        self.send(token, &mut s);
    }
}

fn array(items: &mut [*mut CObject]) -> CObject {
    CObject {
        kind: K_ARRAY,
        value: Value {
            array: Array {
                length: items.len() as isize,
                values: items.as_mut_ptr(),
            },
        },
    }
}

/// Frees bytes of a message that the VM took.
unsafe extern "C" fn free_bytes(_isolate_data: *mut c_void, peer: *mut c_void) {
    // SAFETY: the peer is a buffer of alloc_out that the VM frees once.
    unsafe { prismarine_archive_free(peer.cast()) };
}

/// The `n` bytes at `p`, a buffer of `alloc_out`, as external typed data.
fn bytes(p: *mut u8, n: usize) -> CObject {
    CObject {
        kind: K_EXTERNAL_TYPED_DATA,
        value: Value {
            external: External {
                kind: K_UINT8,
                length: n as isize,
                data: p,
                peer: p.cast(),
                callback: free_bytes,
            },
        },
    }
}

fn free_all(items: &[CObject]) {
    for c in items {
        // SAFETY: every item is external typed data made by `bytes` from a
        // buffer of alloc_out that the VM did not take.
        unsafe { prismarine_archive_free(c.value.external.data) };
    }
}

/// Makes the port of the isolate's receive port `id`, with `post` as
/// `Dart_PostCObject`. Returns the port for the reads and for
/// `prismarine_archive_port_close`.
#[no_mangle]
pub extern "C" fn prismarine_archive_port_new(post: Post, id: i64) -> *const Port {
    POST.get_or_init(|| post);
    AT_EXIT.call_once(|| {
        // SAFETY: registers a function without arguments that only takes the
        // gate.
        unsafe { atexit(exiting) };
    });
    Arc::into_raw(Arc::new(Port {
        id,
        open: AtomicBool::new(true),
    }))
}

/// Stops the posts to `port` and drops the isolate's hold of it. Returns
/// after a post to it in flight has ended.
///
/// # Safety
/// `port` came from `prismarine_archive_port_new` and is closed once.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_port_close(port: *mut c_void) {
    // SAFETY: the caller's contract.
    let port = unsafe { Arc::from_raw(port as *const Port) };
    let _gate = GATE.write().unwrap_or_else(|e| e.into_inner());
    port.open.store(false, Ordering::Relaxed);
}

/// A hold of `port` for a read.
///
/// # Safety
/// `port` came from `prismarine_archive_port_new` and is not closed.
pub(crate) unsafe fn hold(port: *const Port) -> Arc<Port> {
    // SAFETY: the caller's contract.
    unsafe {
        Arc::increment_strong_count(port);
        Arc::from_raw(port)
    }
}

fn read_one(a: &Archive, i: u64, start: u64, len: u64) -> Result<(*mut u8, usize), String> {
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
}

/// Reads whole entries into new buffers, each pushed to `items` as it is
/// made. The caller frees the buffers of `items` on failure.
fn read_many(a: &Archive, list: &[u32], items: &mut Vec<CObject>) -> Result<(), String> {
    let mut bufs = Vec::with_capacity(list.len());
    for &i in list {
        let size = a.info(i as usize)?.size as usize;
        let p = alloc_out(size);
        if p.is_null() {
            return Err(format!("{}: no memory for {size} bytes", a.path));
        }
        items.push(bytes(p, size));
        // SAFETY: alloc_out returned `size` writable bytes. Each buffer is a
        // separate allocation.
        bufs.push(unsafe { std::slice::from_raw_parts_mut(p, size) });
    }
    a.read_many(list, &mut bufs)
}

/// Reads `len` bytes of entry `i` from byte `start` on a thread of the pool,
/// or the rest of the entry when `len` is `u64::MAX`, then posts the end with
/// `token` to `port`. Returns 0, or -1 when no archive has the handle.
///
/// # Safety
/// `port` came from `prismarine_archive_port_new` and is not closed.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_read_async(
    h: u64,
    i: u64,
    start: u64,
    len: u64,
    port: *const Port,
    token: u64,
) -> i32 {
    let a = match archive(h) {
        Ok(a) => a,
        Err(e) => return fail(e, -1),
    };
    // SAFETY: the caller's contract.
    let port = unsafe { hold(port) };
    status(pool::spawn(move || match read_one(&a, i, start, len) {
        Ok((p, n)) => {
            if !port.send(token, &mut bytes(p, n)) {
                // SAFETY: the VM did not take p, a buffer of alloc_out.
                unsafe { prismarine_archive_free(p) };
            }
        }
        Err(e) => port.send_error(token, &e),
    }))
}

/// Reads `n` whole entries on a thread of the pool as
/// `prismarine_archive_read_many` does, then posts the end with `token` to
/// `port`. Returns 0, or -1 when no archive has the handle.
///
/// # Safety
/// `entries` points to `n` readable u32. `port` came from
/// `prismarine_archive_port_new` and is not closed.
#[no_mangle]
pub unsafe extern "C" fn prismarine_archive_read_many_async(
    h: u64,
    entries: *const u32,
    n: usize,
    port: *const Port,
    token: u64,
) -> i32 {
    let a = match archive(h) {
        Ok(a) => a,
        Err(e) => return fail(e, -1),
    };
    // SAFETY: the caller's contract.
    let (list, port) = unsafe { (std::slice::from_raw_parts(entries, n).to_vec(), hold(port)) };
    status(pool::spawn(move || {
        let mut items = Vec::with_capacity(list.len());
        match read_many(&a, &list, &mut items) {
            Ok(()) => {
                let mut ptrs: Vec<*mut CObject> = items.iter_mut().map(|c| c as *mut _).collect();
                if !port.send(token, &mut array(&mut ptrs)) {
                    free_all(&items);
                }
            }
            Err(e) => {
                free_all(&items);
                port.send_error(token, &e);
            }
        }
    }))
}
