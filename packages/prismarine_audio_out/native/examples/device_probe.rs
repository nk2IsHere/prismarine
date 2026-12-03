//! Lists the output devices as the player lists them, then opens the output
//! as the player opens it for each layout and for each device that it is
//! given, plays a quiet tone for a second and prints the format that opened
//! and the frames that the device took.
//!
//! `cargo run --release --example device_probe -- [--silent] [<device id> …]`

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

use prismarine_audio_out::device::choice::{list_json, opened_json, set_choice, Choice};
use prismarine_audio_out::device::negotiate::Layout;
use prismarine_audio_out::device::{Device, Render};

/// A 440 Hz tone at −40 dBFS, or silence, counting the frames it renders.
struct Tone {
    n: u64,
    level: f32,
    frames: Arc<AtomicU64>,
}

impl Render for Tone {
    fn render(&mut self, out: &mut [f32]) {
        for f in out.chunks_exact_mut(2) {
            let v = libm::sin(self.n as f64 * std::f64::consts::TAU * 440.0 / 48000.0) as f32;
            f[0] = v * self.level;
            f[1] = v * self.level;
            self.n += 1;
        }
        self.frames
            .fetch_add(out.len() as u64 / 2, Ordering::Relaxed);
    }
}

fn play(device: Option<String>, layout: Layout, level: f32) {
    set_choice(Choice {
        device: device.clone(),
        layout,
    });
    let frames = Arc::new(AtomicU64::new(0));
    let tone = Box::new(Tone {
        n: 0,
        level,
        frames: frames.clone(),
    });
    let what = device.as_deref().unwrap_or("system default");
    match Device::start(tone, 1024) {
        Ok(d) => {
            std::thread::sleep(Duration::from_secs(1));
            drop(d);
            println!(
                "{what}, {layout:?}: {} mix frames in 1 s, opened {}",
                frames.load(Ordering::Relaxed),
                opened_json()
            );
        }
        Err(e) => println!("{what}, {layout:?}: error {} ({})", e.code, e.message),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let level = if args.iter().any(|a| a == "--silent") {
        0.0
    } else {
        0.01
    };
    println!("devices {}", list_json());
    for layout in [
        Layout::Auto,
        Layout::Stereo,
        Layout::Surround51,
        Layout::Surround71,
    ] {
        play(None, layout, level);
    }
    for id in args.iter().filter(|a| !a.starts_with("--")) {
        play(Some(id.clone()), Layout::Auto, level);
    }
}
