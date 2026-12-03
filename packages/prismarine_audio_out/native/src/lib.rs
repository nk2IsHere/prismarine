//! The native library of prismarine_audio_out. It holds the decoders, the
//! decoded-audio cache and streams ([decode]), the output device ([device])
//! and the ring that feeds the device PCM rendered elsewhere ([push]). A
//! crate that links it uses the cache, streams and device directly.
//!
//! `unsafe` is only at the FFI edge, in the `extern "C"` functions here and
//! in decode/ffi.rs, the calls of the decoders and the thread role calls in
//! decode/os.rs.

pub mod decode;
pub mod device;
pub mod mix;
pub mod push;

use std::panic::catch_unwind;

/// Opens the chosen output device fed from a new PCM ring ([push]).
/// Returns null when no device opens. [err], when not null, gets the code
/// of the [device::StartError], or −7 when the start panicked.
///
/// # Safety
/// [err] is null or writable.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_start(err: *mut i32) -> *mut push::PushStream {
    let (stream, code) = match catch_unwind(|| push::PushStream::start(1024)) {
        Ok(Ok(s)) => (Box::into_raw(Box::new(s)), 0),
        Ok(Err(e)) => (std::ptr::null_mut(), e.code),
        Err(_) => (std::ptr::null_mut(), -7),
    };
    if !err.is_null() {
        // SAFETY: the caller's contract.
        unsafe { *err = code };
    }
    stream
}

/// Stops the device and frees the stream.
///
/// # Safety
/// [s] came from [prismarine_push_start] and is not used again.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_destroy(s: *mut push::PushStream) {
    if !s.is_null() {
        // SAFETY: the caller's contract.
        drop(unsafe { Box::from_raw(s) });
    }
}

/// Queues [frames] interleaved stereo frames from [pcm]. Returns the frames
/// taken.
///
/// # Safety
/// [s] is a live stream. [pcm] holds 2 × [frames] floats.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_pcm(
    s: *const push::PushStream,
    pcm: *const f32,
    frames: i64,
) -> i64 {
    if pcm.is_null() || frames <= 0 {
        return 0;
    }
    // SAFETY: the caller's contract.
    let (s, pcm) = unsafe { (&*s, std::slice::from_raw_parts(pcm, frames as usize * 2)) };
    s.push(pcm) as i64
}

/// Returns the frames that the device has taken from the stream so far,
/// the audio clock.
///
/// # Safety
/// [s] is a live stream.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_consumed(s: *const push::PushStream) -> i64 {
    // SAFETY: the caller's contract.
    unsafe { &*s }.consumed()
}

/// # Safety
/// [s] is a live stream.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_set_paused(s: *const push::PushStream, paused: i32) {
    // SAFETY: the caller's contract.
    unsafe { &*s }.set_paused(paused != 0);
}

/// # Safety
/// [s] is a live stream.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_set_muted(s: *const push::PushStream, muted: i32) {
    // SAFETY: the caller's contract.
    unsafe { &*s }.set_muted(muted != 0);
}

/// Returns the underruns, the times the ring ran dry, since the last call.
///
/// # Safety
/// [s] is a live stream.
#[no_mangle]
pub unsafe extern "C" fn prismarine_push_underruns(s: *const push::PushStream) -> i64 {
    // SAFETY: the caller's contract.
    unsafe { &*s }.take_underruns()
}

/// Copies [text] into [out] with a NUL at its end when it fits in [cap]
/// bytes. Returns the length of [text] in bytes.
///
/// # Safety
/// [out] is null or has room for [cap] bytes.
unsafe fn copy_text(text: &str, out: *mut u8, cap: i32) -> i32 {
    let n = text.len();
    if !out.is_null() && n < cap.max(0) as usize {
        // SAFETY: the caller's contract, n + 1 ≤ cap bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(text.as_ptr(), out, n);
            *out.add(n) = 0;
        }
    }
    n as i32
}

/// Writes the output devices as a JSON array into [out]
/// ([device::choice::list_json]). Returns the length of the text. A length
/// of [cap] or more means that [out] was too small and holds nothing.
///
/// # Safety
/// [out] is null or has room for [cap] bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_audio_devices(out: *mut u8, cap: i32) -> i32 {
    let text = catch_unwind(device::choice::list_json).unwrap_or_else(|_| "[]".into());
    // SAFETY: the caller's contract.
    unsafe { copy_text(&text, out, cap) }
}

/// Writes the device that opened last as a JSON object, or `null`, into
/// [out] as [prismarine_audio_devices] does.
///
/// # Safety
/// [out] is null or has room for [cap] bytes.
#[no_mangle]
pub unsafe extern "C" fn prismarine_audio_opened(out: *mut u8, cap: i32) -> i32 {
    let text = device::choice::opened_json();
    // SAFETY: the caller's contract.
    unsafe { copy_text(&text, out, cap) }
}

/// Chooses the output device by its id, or the system default when [id] is
/// null, and the layout by its channels, 2, 6 or 8, or 0 for the layout of
/// the device. Running devices open again on a change.
///
/// # Safety
/// [id] is null or a NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn prismarine_audio_choose(id: *const std::ffi::c_char, channels: i32) {
    let device = if id.is_null() {
        None
    } else {
        // SAFETY: the caller's contract.
        let s = unsafe { std::ffi::CStr::from_ptr(id) };
        Some(s.to_string_lossy().into_owned())
    };
    device::choice::set_choice(device::choice::Choice {
        device,
        layout: device::negotiate::Layout::from_channels(channels),
    });
}

/// Turns the upmix of stereo to the centre and surrounds of 5.1 and 7.1
/// outputs on or off, at once on running devices.
#[no_mangle]
pub extern "C" fn prismarine_audio_set_upmix(on: i32) {
    device::choice::UPMIX.store(on != 0, std::sync::atomic::Ordering::Release);
}
