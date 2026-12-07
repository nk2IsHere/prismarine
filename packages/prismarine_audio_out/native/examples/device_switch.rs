//! Plays a quiet tone on the output through a list of device choices, each
//! for some seconds, and prints the device that each step opened. An empty
//! id is the system default. On Linux `wpctl status` or `pw-dump` shows the
//! sink of the stream during each step.
//!
//! `cargo run --release --example device_switch -- <seconds> <id> [<id>…]`
//!
//! The first id is set before the output opens. Each later id is a switch
//! of the running output.

use std::time::Duration;

use prismarine_audio_out::device::choice::{opened_json, set_choice, Choice};
use prismarine_audio_out::device::negotiate::Layout;
use prismarine_audio_out::device::{Device, Render};

/// A 440 Hz sine at -30 dBFS on both channels.
struct Tone {
    phase: f32,
}

impl Render for Tone {
    fn render(&mut self, out: &mut [f32]) {
        let step = 440.0 * std::f32::consts::TAU / 48_000.0;
        for frame in out.chunks_exact_mut(2) {
            let v = 0.03 * libm::sinf(self.phase);
            frame[0] = v;
            frame[1] = v;
            self.phase = (self.phase + step) % std::f32::consts::TAU;
        }
    }
}

fn choose(id: &str) {
    set_choice(Choice {
        device: (!id.is_empty()).then(|| id.to_string()),
        layout: Layout::Auto,
    });
}

fn main() {
    let mut args = std::env::args().skip(1);
    let secs: u64 = args.next().and_then(|a| a.parse().ok()).unwrap_or(5);
    let ids: Vec<String> = args.collect();
    let Some((first, rest)) = ids.split_first() else {
        eprintln!("device_switch <seconds> <id> [<id>…]");
        std::process::exit(2);
    };
    choose(first);
    let device = match Device::start(Box::new(Tone { phase: 0.0 }), 1024) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("open: error {} ({})", e.code, e.message);
            std::process::exit(1);
        }
    };
    println!("step 0 {first:?}: {}", opened_json());
    std::thread::sleep(Duration::from_secs(secs));
    for (i, id) in rest.iter().enumerate() {
        choose(id);
        // The watcher of the device polls the choice.
        std::thread::sleep(Duration::from_millis(500));
        println!("step {} {id:?}: {}", i + 1, opened_json());
        std::thread::sleep(Duration::from_secs(secs));
    }
    drop(device);
}
