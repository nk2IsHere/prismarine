//! The output device through `cpal`, CoreAudio on macOS, WASAPI on Windows
//! and PulseAudio or ALSA on Linux ([host]), rendering inside its callback.
//! It is the device that the player chose ([choice]) or the system default.
//! It opens in the default config of the device, or in the layout that the
//! player chose ([negotiate]), and converts the 48 kHz stereo float32 mix to
//! that format ([convert]). On a 48 kHz stereo float32 device the mix
//! reaches the device unchanged.
//!
//! A thread of the device watches for a change of the choice, a lost device,
//! a device that the sound server removed or added again ([Host::index])
//! and, while it plays on the system default, a change of the default. It
//! then fades the stream out, opens the device again and fades in. The
//! [Render] moves from stream to stream. The callback of the stream is the
//! only place that reaches it while a stream runs.
//!
//! The output fades in over [RAMP_FRAMES] when the stream starts and fades
//! out to silence before it stops. It stops when the [Device] is dropped or
//! when the process exits, where an `atexit` hook fades every live device.
//! The speakers then do not click on the step from or to silence. The fade
//! is applied after the render, at the device only. The output of the
//! [Render] is unchanged.

pub mod choice;
pub mod convert;
pub mod host;
pub mod negotiate;

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Once};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{BufferSize, SampleFormat, StreamConfig, SupportedBufferSize};

use choice::{Opened, ANY_CHANNELS, GENERATION, UPMIX};
use convert::{Mapper, OutSample, Source, MIX_RATE};
use host::Host;
use negotiate::{negotiate, Format};

/// The source that fills the buffers of the device, on the thread of the
/// device.
pub trait Render: Send + 'static {
    /// Fills [out] with interleaved stereo frames at 48 kHz.
    fn render(&mut self, out: &mut [f32]);
}

/// The reason that the device did not start, a negative code and the
/// message of the platform.
pub struct StartError {
    pub code: i32,
    pub message: String,
}

fn fail(code: i32, message: impl std::fmt::Display) -> StartError {
    StartError {
        code,
        message: message.to_string(),
    }
}

/// The length of the declick fade, 10 ms at 48 kHz.
pub const RAMP_FRAMES: u32 = 480;

/// The time that a stop waits for the fade-out before it lets the stream go
/// anyway. A device that stopped calling back does not finish the fade.
const FADE_WAIT: Duration = Duration::from_millis(100);

/// The fade state of a stream, shared between its callback and the code
/// that stops it.
#[derive(Default)]
struct Gate {
    /// Set to fade out. The callback then renders down to silence.
    closing: AtomicBool,
    /// Set by the callback once the output is silent after [closing].
    silent: AtomicBool,
}

impl Gate {
    /// Asks for the fade-out and waits, bounded, until it is done.
    fn fade_out(&self) {
        self.closing.store(true, Ordering::Release);
        let t = Instant::now();
        while !self.silent.load(Ordering::Acquire) && t.elapsed() < FADE_WAIT {
            std::thread::sleep(Duration::from_millis(1));
        }
    }
}

/// The output gain of the declick fade, stepped per frame toward 1 while
/// playing and toward 0 once closing.
pub struct Declick {
    gain: f32,
}

impl Declick {
    pub fn new() -> Declick {
        Declick { gain: 0.0 }
    }

    /// Returns true when the output is silent for good, closing and fully
    /// faded.
    pub fn silent(&self, closing: bool) -> bool {
        closing && self.gain == 0.0
    }

    /// Scales the interleaved stereo [out] by the fade. Returns true once it
    /// is [closing] and the gain has reached 0.
    pub fn apply(&mut self, out: &mut [f32], closing: bool) -> bool {
        let target = if closing { 0.0 } else { 1.0 };
        if self.gain == target {
            if closing {
                out.fill(0.0);
            }
            return closing;
        }
        let step = 1.0 / RAMP_FRAMES as f32;
        for frame in out.chunks_exact_mut(2) {
            self.gain = if closing {
                (self.gain - step).max(0.0)
            } else {
                (self.gain + step).min(1.0)
            };
            frame[0] *= self.gain;
            frame[1] *= self.gain;
        }
        self.silent(closing)
    }
}

impl Default for Declick {
    fn default() -> Self {
        Declick::new()
    }
}

/// The gate of every running stream, for the exit hook.
static LIVE: Mutex<Vec<Arc<Gate>>> = Mutex::new(Vec::new());
static EXIT_HOOK: Once = Once::new();

extern "C" {
    fn atexit(f: extern "C" fn()) -> std::os::raw::c_int;
}

/// Fades every live device to silence at process exit, where no device is
/// dropped. The streams play silence until the end of the process.
extern "C" fn fade_all_at_exit() {
    let live: Vec<Arc<Gate>> = LIVE.lock().unwrap_or_else(|e| e.into_inner()).clone();
    for g in &live {
        g.closing.store(true, Ordering::Release);
    }
    for g in &live {
        g.fade_out();
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// The time between two checks of the watcher of a device.
const POLL: Duration = Duration::from_millis(250);

/// The checks between two tries to open a device that did not open, and
/// between two looks for a chosen device that is missing.
const RETRY_POLLS: u32 = 4;

/// The format of the mix, which the device takes unchanged.
const MIX: Format = Format {
    channels: 2,
    rate: MIX_RATE,
    sample: SampleFormat::F32,
};

/// The render and the converters to the format of the open stream.
struct Stage {
    render: Box<dyn Render>,
    source: Source,
    mapper: Mapper,
}

impl Stage {
    /// Fills the buffer [out] of the device. The identity path renders into
    /// it directly. Returns true once the stream is [closing] and silent.
    fn fill<T: OutSample>(
        &mut self,
        out: &mut [T],
        declick: &mut Declick,
        closing: bool,
        identity: bool,
        upmix: bool,
    ) -> bool {
        if identity {
            if let Some(o) = T::identity(out) {
                self.render.render(o);
                return declick.apply(o, closing);
            }
        }
        let Stage {
            render,
            source,
            mapper,
        } = self;
        let ch = mapper.channels;
        let frames = out.len() / ch;
        let (mut done, mut quiet) = (0, false);
        while done < frames {
            let s = source.next(&mut **render, frames - done);
            let n = s.len() / 2;
            if n == 0 {
                break;
            }
            quiet = declick.apply(s, closing);
            mapper.write(s, &mut out[done * ch..(done + n) * ch], upmix);
            done += n;
        }
        out[done * ch..].fill(T::EQUILIBRIUM);
        quiet
    }
}

/// The callback of a stream in the sample type [T].
fn callback<T: OutSample>(
    stage: Arc<Mutex<Stage>>,
    gate: Arc<Gate>,
    identity: bool,
) -> impl FnMut(&mut [T], &cpal::OutputCallbackInfo) + Send + 'static {
    let mut declick = Declick::new();
    move |out: &mut [T], _| {
        let closing = gate.closing.load(Ordering::Acquire);
        // Faded out. The output is silence and the renderer is left alone.
        if declick.silent(closing) {
            out.fill(T::EQUILIBRIUM);
            return;
        }
        // The stage is locked elsewhere only between two streams.
        let Ok(mut st) = stage.try_lock() else {
            out.fill(T::EQUILIBRIUM);
            return;
        };
        let upmix = UPMIX.load(Ordering::Relaxed);
        if st.fill(out, &mut declick, closing, identity, upmix) {
            gate.silent.store(true, Ordering::Release);
        }
    }
}

/// A running stream and its fade.
struct Live {
    stream: cpal::Stream,
    gate: Arc<Gate>,
    /// The index of the device at the open, from [Host::index].
    index: Option<u32>,
}

impl Live {
    /// Fades the stream out, then stops it.
    fn close(self) {
        self.gate.fade_out();
        lock(&LIVE).retain(|g| !Arc::ptr_eq(g, &self.gate));
        drop(self.stream);
    }
}

/// The state of a device, shared with its watcher.
struct Ctl {
    stage: Arc<Mutex<Stage>>,
    live: Mutex<Option<Live>>,
    period: u32,
    run: AtomicBool,
    /// Set by the error callback of the stream when the device is gone.
    lost: Arc<AtomicBool>,
    opened: Mutex<Opened>,
}

pub struct Device {
    /// Plays while it exists. Dropping it stops the watcher, fades out, then
    /// stops the callback and frees the renderer.
    ctl: Arc<Ctl>,
    watcher: Option<JoinHandle<()>>,
}

impl Device {
    /// Starts the chosen output with [render] and asks for buffers of
    /// [period] frames when the device allows it.
    pub fn start<R: Render>(render: Box<R>, period: u32) -> Result<Device, StartError> {
        let ctl = Arc::new(Ctl {
            stage: Arc::new(Mutex::new(Stage {
                render,
                source: Source::new(MIX_RATE),
                mapper: Mapper::new(2, MIX_RATE),
            })),
            live: Mutex::new(None),
            period,
            run: AtomicBool::new(true),
            lost: Arc::new(AtomicBool::new(false)),
            opened: Mutex::new(Opened::default()),
        });
        let gen = GENERATION.load(Ordering::Acquire);
        let (live, opened) = open(&ctl)?;
        *lock(&ctl.live) = Some(live);
        *lock(&ctl.opened) = opened.clone();
        choice::set_opened(opened);
        EXIT_HOOK.call_once(|| {
            // SAFETY: atexit of the C library only records the function
            // pointer, a plain extern "C" fn without arguments that exists
            // for the whole program.
            unsafe { atexit(fade_all_at_exit) };
        });
        let w = ctl.clone();
        let watcher = std::thread::Builder::new()
            .name("prismarine-audio-device".into())
            .spawn(move || watch(w, gen))
            .ok();
        Ok(Device { ctl, watcher })
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        self.ctl.run.store(false, Ordering::Release);
        if let Some(w) = self.watcher.take() {
            w.thread().unpark();
            let _ = w.join();
        }
        if let Some(l) = lock(&self.ctl.live).take() {
            l.close();
        }
    }
}

/// Builds a stream of [config] in the sample format [sample].
fn build(
    device: &cpal::Device,
    config: &StreamConfig,
    sample: SampleFormat,
    stage: Arc<Mutex<Stage>>,
    gate: Arc<Gate>,
    identity: bool,
    lost: Arc<AtomicBool>,
) -> Result<cpal::Stream, cpal::Error> {
    // A lost device is opened again by the watcher. Other errors, such as
    // an underrun, keep the stream.
    let err = move |e: cpal::Error| {
        use cpal::ErrorKind::*;
        if matches!(
            e.kind(),
            DeviceNotAvailable | StreamInvalidated | DeviceChanged
        ) {
            lost.store(true, Ordering::Release);
        }
    };
    macro_rules! with {
        ($t:ty) => {
            device.build_output_stream::<$t, _, _>(
                *config,
                callback::<$t>(stage, gate, identity),
                err,
                None,
            )
        };
    }
    use SampleFormat::*;
    match sample {
        I8 => with!(i8),
        I16 => with!(i16),
        I24 => with!(cpal::I24),
        I32 => with!(i32),
        I64 => with!(i64),
        U8 => with!(u8),
        U16 => with!(u16),
        U24 => with!(cpal::U24),
        U32 => with!(u32),
        U64 => with!(u64),
        F64 => with!(f64),
        _ => with!(f32),
    }
}

/// Opens the chosen device, or the system default when none is chosen or
/// the chosen one is missing, and starts its stream. On Linux an open that
/// fails connects to the sound server again and tries once more.
fn open(ctl: &Ctl) -> Result<(Live, Opened), StartError> {
    let h = host::get();
    let first = open_on(ctl, &h);
    if cfg!(target_os = "linux") && first.is_err() {
        host::forget(&h);
        return open_on(ctl, &host::get());
    }
    first
}

fn open_on(ctl: &Ctl, h: &Host) -> Result<(Live, Opened), StartError> {
    let c = choice::choice();
    let wanted = c.device.as_deref().filter(|id| !h.foreign(id));
    // The index is read before the device. A device replaced in between
    // then differs at the next check of the watcher and opens again.
    let index = wanted.and_then(|id| h.index(id));
    let chosen = wanted.and_then(|id| h.find(id));
    let missing = wanted.is_some() && chosen.is_none();
    let (device, index) = match chosen {
        Some(d) => (d, index),
        None => {
            let d = h
                .cpal
                .default_output_device()
                .ok_or_else(|| fail(-1, "no default output device"))?;
            let index = choice::id_of(&d).and_then(|id| h.index(&id));
            (d, index)
        }
    };
    let (mut default, supported) =
        choice::formats(&device).ok_or_else(|| fail(-2, "the output device gives no config"))?;
    if h.converts() {
        default.rate = MIX_RATE;
        default.sample = SampleFormat::F32;
    }
    let fmt = negotiate(default, &supported, c.layout, ANY_CHANNELS);
    // The buffer as asked when the range of the device holds it, else the
    // own buffer of the device. The render takes any length.
    let period = ctl.period;
    let fits = device.supported_output_configs().is_ok_and(|mut cs| {
        cs.any(|c| {
            c.channels() == fmt.channels
                && matches!(c.buffer_size(), SupportedBufferSize::Range { min, max } if (*min..=*max).contains(&period))
        })
    });
    let config = StreamConfig {
        channels: fmt.channels,
        sample_rate: fmt.rate,
        buffer_size: if fits {
            BufferSize::Fixed(period)
        } else {
            BufferSize::Default
        },
    };
    {
        let mut st = lock(&ctl.stage);
        st.source = Source::new(fmt.rate);
        st.mapper = Mapper::new(fmt.channels, fmt.rate);
    }
    let gate = Arc::new(Gate::default());
    let stream = build(
        &device,
        &config,
        fmt.sample,
        ctl.stage.clone(),
        gate.clone(),
        fmt == MIX,
        ctl.lost.clone(),
    )
    .map_err(|e| fail(-5, e))?;
    stream.play().map_err(|e| fail(-6, e))?;
    lock(&LIVE).push(gate.clone());
    let opened = Opened {
        id: choice::id_of(&device).unwrap_or_default(),
        name: choice::name_of(&device),
        format: Some(fmt),
        missing,
        follows: wanted.is_none() || missing,
        foreign: c.device.is_some() && wanted.is_none(),
        error: String::new(),
    };
    Ok((
        Live {
            stream,
            gate,
            index,
        },
        opened,
    ))
}

/// Closes the stream of [ctl] and opens the chosen device again. Returns
/// false when it did not open. The device then plays nothing until a later
/// try opens it.
fn reopen(ctl: &Ctl) -> bool {
    let mut live = lock(&ctl.live);
    if let Some(l) = live.take() {
        l.close();
    }
    match open(ctl) {
        Ok((l, o)) => {
            *live = Some(l);
            *lock(&ctl.opened) = o.clone();
            choice::set_opened(o);
            true
        }
        Err(e) => {
            let mut o = lock(&ctl.opened);
            o.error = e.message;
            choice::set_opened(o.clone());
            false
        }
    }
}

/// Watches the choice, the device and the system default for [ctl] until
/// the device is dropped.
fn watch(ctl: Arc<Ctl>, mut gen: u64) {
    let (mut polls, mut retry) = (0u32, false);
    while ctl.run.load(Ordering::Acquire) {
        std::thread::park_timeout(POLL);
        if !ctl.run.load(Ordering::Acquire) {
            break;
        }
        polls = polls.wrapping_add(1);
        let now = GENERATION.load(Ordering::Acquire);
        let slow = polls % RETRY_POLLS == 0;
        let mut again = now != gen || ctl.lost.swap(false, Ordering::AcqRel) || (retry && slow);
        let (follows, missing, id) = {
            let o = lock(&ctl.opened);
            (o.follows, o.missing, o.id.clone())
        };
        if !again && follows {
            again = host::get().default_id().is_some_and(|d| d != id);
        }
        if !again && missing && slow {
            again = choice::choice()
                .device
                .is_some_and(|want| host::get().find(&want).is_some());
        }
        // The server moves a stream whose device went away to its default
        // device and keeps it there when the device comes back under a new
        // index. Both cases open again here.
        if !again && slow {
            let index = lock(&ctl.live).as_ref().and_then(|l| l.index);
            again = index.is_some() && host::get().index(&id) != index;
        }
        if again {
            gen = now;
            retry = !reopen(&ctl);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use cpal::FromSample;

    #[test]
    fn fades_in_over_the_ramp_then_passes_through() {
        let mut d = Declick::new();
        let mut out = vec![1.0f32; 2 * 1024];
        assert!(!d.apply(&mut out, false));
        assert_eq!(out[0], 1.0 / RAMP_FRAMES as f32);
        assert!(out[1] == out[0]);
        let last_ramp = 2 * (RAMP_FRAMES as usize - 1);
        assert_eq!(out[last_ramp], 1.0);
        assert!(out[2 * 600..].iter().all(|&s| s == 1.0));
        // Fully open, the next buffer is untouched.
        let mut next = vec![0.25f32; 64];
        assert!(!d.apply(&mut next, false));
        assert!(next.iter().all(|&s| s == 0.25));
    }

    #[test]
    fn fades_out_to_silence_and_reports_it() {
        let mut d = Declick::new();
        let mut warm = vec![1.0f32; 2 * 1024];
        d.apply(&mut warm, false);
        let mut out = vec![1.0f32; 2 * 256];
        assert!(!d.apply(&mut out, true));
        assert!(out[0] < 1.0 && out[0] > 0.99);
        assert!(out
            .chunks_exact(2)
            .collect::<Vec<_>>()
            .windows(2)
            .all(|w| w[0][0] >= w[1][0]));
        let mut rest = vec![1.0f32; 2 * 256];
        assert!(d.apply(&mut rest, true));
        assert!(rest[2 * 230..].iter().all(|&s| s == 0.0));
        assert!(d.silent(true));
        // Silent for good, later buffers are zeroed.
        let mut after = vec![0.5f32; 16];
        assert!(d.apply(&mut after, true));
        assert!(after.iter().all(|&s| s == 0.0));
    }

    #[test]
    fn a_stop_before_the_fade_in_ends_fades_from_where_it_was() {
        let mut d = Declick::new();
        let mut out = vec![1.0f32; 2 * 100];
        d.apply(&mut out, false);
        let at = out[2 * 99];
        let mut down = vec![1.0f32; 2 * 200];
        assert!(d.apply(&mut down, true));
        assert!(down[0] < at);
        assert!(down[2 * 150..].iter().all(|&s| s == 0.0));
    }

    /// A mix of a counter, the left side n / 4096 and the right side its
    /// negation for frame n.
    struct Ramp(f32);

    impl Render for Ramp {
        fn render(&mut self, out: &mut [f32]) {
            for f in out.chunks_exact_mut(2) {
                f[0] = self.0 / 4096.0;
                f[1] = -self.0 / 4096.0;
                self.0 += 1.0;
            }
        }
    }

    fn stage(channels: u16, rate: u32) -> Stage {
        Stage {
            render: Box::new(Ramp(0.0)),
            source: Source::new(rate),
            mapper: Mapper::new(channels, rate),
        }
    }

    #[test]
    fn a_stereo_float_device_at_48_khz_gets_the_mix_bit_for_bit() {
        let mut want = vec![0.0f32; 2 * 4000];
        Ramp(0.0).render(&mut want);
        Declick::new().apply(&mut want, false);
        for identity in [true, false] {
            let mut st = stage(2, MIX_RATE);
            let mut d = Declick::new();
            let mut got = vec![9.0f32; 2 * 4000];
            for chunk in got.chunks_mut(2 * 1000) {
                st.fill(chunk, &mut d, false, identity, true);
            }
            assert_eq!(got, want, "identity {identity}");
        }
    }

    #[test]
    #[cfg_attr(miri, ignore = "the FFT resampler runs too long under Miri")]
    fn other_formats_get_the_mix_mapped_and_converted() {
        let mut st = stage(6, MIX_RATE);
        let mut d = Declick::new();
        let mut warm = vec![0i16; 6 * 1024];
        st.fill(&mut warm, &mut d, false, false, false);
        let mut out = vec![0i16; 6 * 4];
        st.fill(&mut out, &mut d, false, false, false);
        let v = |n: f32| <i16 as FromSample<f32>>::from_sample_(n / 4096.0);
        assert_eq!(&out[..6], &[v(1024.0), v(-1024.0), 0, 0, 0, 0]);
        // At 44.1 kHz the whole buffer is filled from the resampled mix.
        let mut st = stage(2, 44100);
        let mut out = vec![9.0f32; 2 * 3000];
        st.fill(&mut out, &mut d, false, false, false);
        assert!(out.iter().all(|&s| s != 9.0));
        // Closing fades to silence and says so.
        let mut d = Declick::new();
        st.fill(&mut out, &mut d, false, false, false);
        assert!(st.fill(&mut out, &mut d, true, false, false));
        assert!(out[2 * 600..].iter().all(|&s| s == 0.0));
    }
}
