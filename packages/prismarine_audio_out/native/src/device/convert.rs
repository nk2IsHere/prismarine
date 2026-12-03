//! The conversion from the 48 kHz stereo float32 mix to the format of the
//! device. [Source] renders the mix and resamples it to the rate of the
//! device. [Mapper] maps the stereo frames to the channels of the device and
//! writes them in its sample format. Neither allocates once made.

use std::f32::consts::FRAC_1_SQRT_2;

use cpal::{FromSample, SizedSample};
use rubato::audioadapter_buffers::direct::InterleavedSlice;
use rubato::{Fft, FixedSync, Resampler};

use super::Render;

/// The rate of the mix.
pub const MIX_RATE: u32 = 48000;

/// The frames that a render without resampling makes at most at once.
const BLOCK: usize = 1024;

/// The size hint of the resampler's chunks of input, 10 ms of the mix.
const CHUNK: usize = 480;

/// The mix at the rate of the device, rendered ahead in chunks.
pub struct Source {
    resampler: Option<Fft<f32>>,
    /// One chunk of the mix, interleaved stereo.
    input: Vec<f32>,
    /// Frames at the rate of the device, interleaved stereo, read from
    /// [Source::at] up to [Source::len].
    ready: Vec<f32>,
    at: usize,
    len: usize,
}

impl Source {
    /// Makes the source for a device at [rate].
    pub fn new(rate: u32) -> Source {
        if rate == MIX_RATE {
            return Source {
                resampler: None,
                input: Vec::new(),
                ready: vec![0.0; 2 * BLOCK],
                at: 0,
                len: 0,
            };
        }
        let r = Fft::<f32>::new(MIX_RATE as usize, rate as usize, CHUNK, 2, FixedSync::Both)
            .expect("the FFT resampler takes any two positive rates");
        Source {
            input: vec![0.0; 2 * r.input_frames_max()],
            ready: vec![0.0; 2 * r.output_frames_max()],
            resampler: Some(r),
            at: 0,
            len: 0,
        }
    }

    /// Returns up to [frames] interleaved stereo frames at the rate of the
    /// device, rendering more of the mix with [render] when none are left.
    pub fn next(&mut self, render: &mut dyn Render, frames: usize) -> &mut [f32] {
        if self.at == self.len {
            self.fill(render, frames);
        }
        let n = (self.len - self.at).min(frames);
        let s = &mut self.ready[2 * self.at..2 * (self.at + n)];
        self.at += n;
        s
    }

    fn fill(&mut self, render: &mut dyn Render, frames: usize) {
        self.at = 0;
        let Some(r) = &mut self.resampler else {
            self.len = frames.min(BLOCK);
            render.render(&mut self.ready[..2 * self.len]);
            return;
        };
        let (fin, fout) = (r.input_frames_next(), r.output_frames_next());
        render.render(&mut self.input[..2 * fin]);
        let (ni, no) = (self.input.len() / 2, self.ready.len() / 2);
        let done = match (
            InterleavedSlice::new(&self.input[..], 2, ni),
            InterleavedSlice::new_mut(&mut self.ready[..], 2, no),
        ) {
            (Ok(i), Ok(mut o)) => r.process_into_buffer(&i, &mut o, None).map(|(_, n)| n),
            _ => Ok(0),
        };
        self.len = match done {
            Ok(n) => n,
            // A resampler that fails plays its chunk as silence.
            Err(_) => {
                self.ready[..2 * fout].fill(0.0);
                fout
            }
        };
    }
}

/// The delay of the surrounds of the upmix, 15 ms at the rate of the device.
const UPMIX_DELAY_S: f32 = 0.015;

/// The cut-off of the lowpass of the surrounds of the upmix.
const UPMIX_LOWPASS_HZ: f32 = 7000.0;

/// The upmix of stereo to a centre and surrounds, the passive matrix decode
/// of Dolby Surround [Dolby Laboratories, Dolby Surround Mixing Manual,
/// passive decoder]. The centre is the sum of the sides and the surrounds
/// are their difference, each 3 dB down. The surrounds are delayed and band
/// limited by a one-pole lowpass. The front left and right channels are not
/// changed.
pub struct Upmix {
    ring: Vec<f32>,
    at: usize,
    low: f32,
    coef: f32,
}

impl Upmix {
    pub fn new(rate: u32) -> Upmix {
        let n = ((UPMIX_DELAY_S * rate as f32) as usize).max(1);
        // The one-pole lowpass y += a (x − y) with a = 1 − e^(−2π fc / fs).
        let coef = (1.0
            - libm::exp(
                -2.0 * std::f64::consts::PI * f64::from(UPMIX_LOWPASS_HZ) / f64::from(rate),
            )) as f32;
        Upmix {
            ring: vec![0.0; n],
            at: 0,
            low: 0.0,
            coef,
        }
    }

    /// Returns the centre and the surround of one stereo frame. The right
    /// surround is the negated surround.
    pub fn frame(&mut self, l: f32, r: f32) -> (f32, f32) {
        let centre = (l + r) * 0.5 * FRAC_1_SQRT_2;
        let side = (l - r) * FRAC_1_SQRT_2;
        self.low += self.coef * (side - self.low);
        let out = self.ring[self.at];
        self.ring[self.at] = self.low;
        self.at = (self.at + 1) % self.ring.len();
        (centre, out)
    }
}

/// A sample type that the output writes.
pub trait OutSample: SizedSample + FromSample<f32> + Send + 'static {
    /// The stereo float32 buffer of the device itself, for the identity
    /// path. Only float32 has one.
    fn identity(out: &mut [Self]) -> Option<&mut [f32]> {
        let _ = out;
        None
    }

    /// Converts a sample of the mix, clipped to −1…1 for integer formats.
    fn put(x: f32) -> Self;
}

impl OutSample for f32 {
    fn identity(out: &mut [f32]) -> Option<&mut [f32]> {
        Some(out)
    }

    fn put(x: f32) -> f32 {
        x
    }
}

impl OutSample for f64 {
    fn put(x: f32) -> f64 {
        f64::from(x)
    }
}

macro_rules! int_sample {
    ($($t:ty),*) => {$(
        impl OutSample for $t {
            fn put(x: f32) -> $t {
                <$t as FromSample<f32>>::from_sample_(x.clamp(-1.0, 1.0))
            }
        }
    )*};
}
int_sample!(i8, i16, cpal::I24, i32, i64, u8, u16, cpal::U24, u32, u64);

/// Maps stereo frames to the channels of the device. Mono gets the mean of
/// both sides. Two or more channels get the sides on the first two, front
/// left and right, and silence on the rest, or the [Upmix] on the channels
/// of 5.1 and 7.1 in the order of WAVEFORMATEXTENSIBLE: FL FR FC LFE BL BR
/// and then SL SR.
pub struct Mapper {
    pub channels: usize,
    upmix: Upmix,
}

impl Mapper {
    pub fn new(channels: u16, rate: u32) -> Mapper {
        Mapper {
            channels: usize::from(channels.max(1)),
            upmix: Upmix::new(rate),
        }
    }

    /// Writes the interleaved stereo [frames] into [out], which holds as
    /// many frames of the device. Upmixes when [upmix] and the device has
    /// 5.1 or 7.1 channels.
    pub fn write<T: OutSample>(&mut self, frames: &[f32], out: &mut [T], upmix: bool) {
        let ch = self.channels;
        let up = upmix && (ch == 6 || ch == 8);
        for (s, o) in frames.chunks_exact(2).zip(out.chunks_exact_mut(ch)) {
            let (l, r) = (s[0], s[1]);
            if ch == 1 {
                o[0] = T::put((l + r) * 0.5);
                continue;
            }
            o[0] = T::put(l);
            o[1] = T::put(r);
            if !up {
                o[2..].fill(T::EQUILIBRIUM);
                continue;
            }
            let (c, sur) = self.upmix.frame(l, r);
            o[2] = T::put(c);
            o[3] = T::EQUILIBRIUM;
            o[4] = T::put(sur);
            o[5] = T::put(-sur);
            if ch == 8 {
                o[6] = T::put(sur);
                o[7] = T::put(-sur);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A mix of a counter, the left side n and the right side −n for frame
    /// n, which shows the order of the frames.
    struct Ramp(f32);

    impl Render for Ramp {
        fn render(&mut self, out: &mut [f32]) {
            for f in out.chunks_exact_mut(2) {
                f[0] = self.0;
                f[1] = -self.0;
                self.0 += 1.0;
            }
        }
    }

    #[test]
    fn at_the_mix_rate_the_source_passes_the_mix_unchanged() {
        let mut s = Source::new(MIX_RATE);
        let mut r = Ramp(0.0);
        let mut got = Vec::new();
        while got.len() < 2 * 3000 {
            got.extend_from_slice(s.next(&mut r, 700));
        }
        got.truncate(2 * 3000);
        let mut want = vec![0.0; 2 * 3000];
        Ramp(0.0).render(&mut want);
        assert_eq!(got, want);
    }

    /// A sine of [hz] at 48 kHz on both sides.
    struct Sine(f64, f64);

    impl Render for Sine {
        fn render(&mut self, out: &mut [f32]) {
            for f in out.chunks_exact_mut(2) {
                let v = libm::sin(self.0 * std::f64::consts::TAU * self.1 / 48000.0) as f32 * 0.5;
                f[0] = v;
                f[1] = v;
                self.0 += 1.0;
            }
        }
    }

    #[test]
    #[cfg_attr(miri, ignore = "the FFT resampler runs too long under Miri")]
    fn the_source_resamples_a_sine_to_the_rate_of_the_device() {
        for rate in [44100u32, 96000, 22050] {
            let mut s = Source::new(rate);
            let mut r = Sine(0.0, 1000.0);
            let mut got = Vec::new();
            while got.len() < 2 * rate as usize {
                got.extend_from_slice(s.next(&mut r, 512));
            }
            // A second of the mix gives a second at the rate of the device.
            // Past the delay of the resampler the level is the sine's.
            let left: Vec<f32> = got.chunks_exact(2).map(|f| f[0]).collect();
            let tail = &left[left.len() / 2..];
            let peak = tail.iter().fold(0.0f32, |m, &v| m.max(v.abs()));
            assert!((peak - 0.5).abs() < 0.01, "{rate} Hz: peak {peak}");
            let crossings = tail
                .windows(2)
                .filter(|w| w[0] < 0.0 && w[1] >= 0.0)
                .count();
            let want = 1000 * tail.len() / rate as usize;
            assert!(
                crossings.abs_diff(want) <= 1,
                "{rate} Hz: {crossings} cycles"
            );
        }
    }

    #[test]
    #[cfg_attr(miri, ignore = "the FFT resampler runs too long under Miri")]
    fn the_resampler_does_not_allocate_while_it_runs() {
        let mut s = Source::new(44100);
        let mut r = Ramp(0.0);
        s.next(&mut r, 512);
        assert_no_alloc::assert_no_alloc(|| {
            for _ in 0..100 {
                s.next(&mut r, 512);
            }
        });
    }

    #[test]
    fn stereo_maps_to_the_front_and_mono_to_the_mean() {
        let frames = [0.5f32, -0.25, 1.5, 0.0];
        let mut m = Mapper::new(6, 48000);
        let mut out = [9.0f32; 12];
        m.write(&frames, &mut out, false);
        assert_eq!(
            out,
            [0.5, -0.25, 0.0, 0.0, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 0.0, 0.0]
        );
        let mut mono = Mapper::new(1, 48000);
        let mut out = [0.0f32; 2];
        mono.write(&frames, &mut out, true);
        assert_eq!(out, [0.125, 0.75]);
        // Stereo stays bit for bit, also with upmix asked.
        let mut st = Mapper::new(2, 48000);
        let mut out = [0.0f32; 4];
        st.write(&frames, &mut out, true);
        assert_eq!(out, frames);
    }

    #[test]
    fn integer_formats_are_clipped_and_scaled() {
        let mut m = Mapper::new(2, 48000);
        let mut out = [0i16; 4];
        m.write(&[1.5, -2.0, 0.5, 0.0], &mut out, false);
        assert_eq!(out, [i16::MAX, i16::MIN, 16384, 0]);
        let mut out = [0u8; 2];
        m.write(&[0.0, 1.0], &mut out, false);
        assert_eq!(out, [128, 255]);
    }

    #[test]
    fn the_upmix_gives_the_centre_and_the_delayed_surrounds() {
        let rate = 48000;
        let delay = (UPMIX_DELAY_S * rate as f32) as usize;
        assert_eq!(delay, 720);
        let mut m = Mapper::new(8, rate);
        // A constant left side alone: the centre is half of it 3 dB down
        // at once, the surrounds are its difference 3 dB down after the
        // delay, once the lowpass has settled.
        let n = 4000;
        let frames: Vec<f32> = (0..n).flat_map(|_| [1.0f32, 0.0]).collect();
        let mut out = vec![0.0f32; 8 * n];
        m.write(&frames, &mut out, true);
        let at = |f: usize, c: usize| out[8 * f + c];
        let h = FRAC_1_SQRT_2;
        assert_eq!((at(0, 0), at(0, 1)), (1.0, 0.0));
        assert_eq!(at(0, 2), 0.5 * h);
        assert_eq!(at(0, 3), 0.0);
        for c in 4..8 {
            assert_eq!(at(delay - 1, c), 0.0);
        }
        assert!(at(delay, 4) > 0.0);
        let s = at(n - 1, 4);
        assert!((s - h).abs() < 1e-4, "surround {s}");
        assert_eq!((at(n - 1, 5), at(n - 1, 6), at(n - 1, 7)), (-s, s, -s));
        // The same signal on both sides is centre alone.
        let mut m = Mapper::new(6, rate);
        let frames: Vec<f32> = (0..n).flat_map(|_| [0.5f32, 0.5]).collect();
        let mut out = vec![0.0f32; 6 * n];
        m.write(&frames, &mut out, true);
        assert_eq!(out[6 * (n - 1) + 2], 0.5 * h);
        assert!(out.chunks_exact(6).all(|f| f[4] == 0.0 && f[5] == 0.0));
    }
}
