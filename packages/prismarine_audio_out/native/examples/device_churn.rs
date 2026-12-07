//! Lists the output devices and opens the output many times, as a player
//! does while its menu shows, and prints the free thread-local storage keys
//! and the threads of the process before and after. A leak of either shows
//! as a count that falls with each round.
//!
//! `cargo run --release --example device_churn -- [<lists> [<opens>]]`

use std::time::{Duration, Instant};

use prismarine_audio_out::device::choice::{list_json, opened_json};
use prismarine_audio_out::device::{Device, Render};

struct Silence;

impl Render for Silence {
    fn render(&mut self, out: &mut [f32]) {
        out.fill(0.0);
    }
}

/// Returns the thread-local storage keys that the process can still create,
/// by creating keys until the system refuses and deleting them again.
#[cfg(target_os = "linux")]
fn free_keys() -> usize {
    let mut keys = Vec::new();
    loop {
        let mut k: libc::pthread_key_t = 0;
        // SAFETY: k is a valid place for the key and no destructor is given.
        if unsafe { libc::pthread_key_create(&mut k, None) } != 0 {
            break;
        }
        keys.push(k);
    }
    for k in &keys {
        // SAFETY: each key was created above and is deleted once.
        unsafe { libc::pthread_key_delete(*k) };
    }
    keys.len()
}

#[cfg(not(target_os = "linux"))]
fn free_keys() -> usize {
    0
}

fn threads() -> usize {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines()
                .find_map(|l| l.strip_prefix("Threads:"))
                .and_then(|n| n.trim().parse().ok())
        })
        .unwrap_or(0)
}

fn report(what: &str) {
    println!("{what}: {} free keys, {} threads", free_keys(), threads());
}

fn main() {
    let mut args = std::env::args().skip(1);
    let lists: usize = args.next().and_then(|a| a.parse().ok()).unwrap_or(50);
    let opens: usize = args.next().and_then(|a| a.parse().ok()).unwrap_or(20);
    report("start");
    let t = Instant::now();
    let first = list_json();
    println!("devices: {first}");
    // Each list on a thread of its own, as a player lists on a worker
    // isolate.
    for _ in 1..lists {
        let _ = std::thread::spawn(list_json).join();
    }
    println!(
        "{lists} lists in {:.0} ms",
        t.elapsed().as_secs_f64() * 1000.0
    );
    report("after the lists");
    for i in 0..opens {
        match Device::start(Box::new(Silence), 1024) {
            Ok(d) => {
                std::thread::sleep(Duration::from_millis(100));
                if i == 0 {
                    println!("opened: {}", opened_json());
                }
                drop(d);
            }
            Err(e) => println!("open {i}: error {} ({})", e.code, e.message),
        }
    }
    report("after the opens");
}
