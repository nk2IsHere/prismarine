//! Replays a parity session that prismarine_audio's `writeParitySession`
//! wrote on the native engine and compares the bits with the Dart render.
//! The decoded PCM comes from the files that the session lists. A session
//! with aside starts that play silent is replayed again without them and
//! must give the same bits.
//!
//! Run it with `cargo run --release --example parity -- <dir>`.

use std::collections::HashMap;
use std::ffi::CString;
use std::sync::Mutex;

use prismarine_audio_out::decode::{cache, codec::Pcm};
use prismarine_audio_out::mix::*;

/// The decoded f32 file, the channels and the rate of each path, from the
/// pcm.tsv of the session.
type PcmFiles = HashMap<String, (String, i32, i32)>;

static PCM: Mutex<Option<PcmFiles>> = Mutex::new(None);

/// Loads the PCM of the session that the Dart render played, in place of the
/// vendored decoders.
fn load(path: &str) -> Option<Pcm> {
    let (file, channels, rate) = PCM.lock().unwrap().as_ref().unwrap().get(path)?.clone();
    let b = std::fs::read(file).ok()?;
    let samples: Vec<f32> = b
        .chunks_exact(4)
        .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
        .collect();
    let frames = samples.len() as i64 / channels as i64;
    Some(Pcm {
        samples,
        frames,
        channels,
        rate,
    })
}

/// The engine settings of a session, from its meta.txt and model.bin.
struct Session {
    blob: Vec<u8>,
    seed: i64,
    total: i64,
    report_lag: i64,
    late_min: f64,
    whole_ms: i32,
}

/// Renders [script] on a new engine. Returns the render and the sorted
/// problems.
fn replay(s: &Session, script: &[&Vec<String>]) -> (Vec<f32>, Vec<String>) {
    let t0 = std::time::Instant::now();
    // SAFETY: the blob is a live slice of its length.
    let e = unsafe {
        prismarine_mix_create(
            s.blob.as_ptr(),
            s.blob.len() as i64,
            s.seed,
            0,
            s.report_lag,
            s.late_min,
            s.whole_ms,
        )
    };
    assert!(!e.is_null(), "bad blob");
    println!("model loaded in {} ms", t0.elapsed().as_millis());
    let total = s.total;
    let mut out = vec![0f32; (total * 2) as usize];
    let mut next = 0;
    let mut pos = 0i64;
    let t1 = std::time::Instant::now();
    while pos < total {
        let n = (total - pos).min(1024);
        while next < script.len() {
            let f = script[next];
            let at: i64 = f[0].parse().unwrap();
            if at >= pos + n + 100000 {
                break;
            }
            // The fields are at, op, id, value, seek, has_late, late, flag,
            // keep_tail, name, sound and via.
            let text = |k: usize| CString::new(f[k].clone()).unwrap();
            let (name, sound, via) = (text(9), text(10), text(11));
            let ptr = |k: usize, c: &CString| {
                if f[k] == "-" {
                    std::ptr::null()
                } else {
                    c.as_ptr()
                }
            };
            // SAFETY: `e` is live; the strings are NUL-terminated and outlive the call.
            let r = unsafe {
                prismarine_mix_post(
                    e,
                    f[1].parse().unwrap(),
                    f[2].parse().unwrap(),
                    at,
                    f[3].parse().unwrap(),
                    f[4].parse().unwrap(),
                    f[5].parse().unwrap(),
                    f[6].parse().unwrap(),
                    f[7].parse().unwrap(),
                    f[8].parse().unwrap(),
                    ptr(9, &name),
                    ptr(10, &sound),
                    ptr(11, &via),
                )
            };
            assert_eq!(r, 0, "ring full");
            next += 1;
        }
        // SAFETY: `e` is live; `out` has room for n frames from pos.
        unsafe { prismarine_mix_render(e, out[(pos * 2) as usize..].as_mut_ptr(), n) };
        pos += n;
    }
    println!(
        "native render: {:.1} s in {} ms",
        total as f64 / 48000.0,
        t1.elapsed().as_millis()
    );
    let mut buf = [0u8; 256];
    let mut problems = Vec::new();
    loop {
        // SAFETY: `e` is live; `buf` holds 256 bytes.
        let n = unsafe { prismarine_mix_problem(e, buf.as_mut_ptr(), 256) };
        if n == 0 {
            break;
        }
        problems.push(String::from_utf8_lossy(&buf[..n as usize]).into_owned());
    }
    problems.sort();
    // SAFETY: `e` is live and not used after.
    unsafe { prismarine_mix_destroy(e) };
    (out, problems)
}

/// Returns the samples of [a] and [b] that differ, the first sample that
/// differs and the largest difference.
fn compare(a: &[f32], b: &[f32]) -> (usize, Option<usize>, f32) {
    let mut first = None;
    let mut diffs = 0usize;
    let mut maxd = 0f32;
    for i in 0..a.len() {
        if a[i].to_bits() != b[i].to_bits() {
            diffs += 1;
            maxd = maxd.max((a[i] - b[i]).abs());
            if first.is_none() {
                first = Some(i);
            }
        }
    }
    (diffs, first, maxd)
}

fn main() {
    let dir = std::env::args().nth(1).expect("dir");
    let mut map = HashMap::new();
    for l in std::fs::read_to_string(format!("{dir}/pcm.tsv"))
        .unwrap()
        .lines()
    {
        let f: Vec<&str> = l.split('\t').collect();
        if f.len() == 4 {
            map.insert(
                f[0].to_string(),
                (
                    f[1].to_string(),
                    f[2].parse().unwrap(),
                    f[3].parse().unwrap(),
                ),
            );
        }
    }
    *PCM.lock().unwrap() = Some(map);
    let meta = std::fs::read_to_string(format!("{dir}/meta.txt")).unwrap();
    let mut it = meta.split_whitespace();
    let session = Session {
        seed: it.next().unwrap().parse().unwrap(),
        total: it.next().unwrap().parse().unwrap(),
        // The rules of the engine, the report lag, the late start minimum
        // and whole-ms lengths.
        report_lag: it.next().map_or(0, |v| v.parse().unwrap()),
        late_min: it.next().map_or(0.0, |v| v.parse().unwrap()),
        whole_ms: it.next().map_or(0, |v| v.parse().unwrap()),
        blob: std::fs::read(format!("{dir}/model.bin")).unwrap(),
    };
    cache::set_loader(load);
    let script: Vec<Vec<String>> = std::fs::read_to_string(format!("{dir}/script.tsv"))
        .unwrap()
        .lines()
        .map(|l| l.split('\t').map(|s| s.to_string()).collect())
        .collect();
    let expected: Vec<f32> = std::fs::read(format!("{dir}/dart.f32"))
        .unwrap()
        .chunks_exact(4)
        .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
        .collect();
    let (out, problems) = replay(&session, &script.iter().collect::<Vec<_>>());
    assert_eq!(out.len(), expected.len(), "render length");
    std::fs::write(format!("{dir}/native_problems.txt"), problems.join("\n")).unwrap();
    std::fs::write(
        format!("{dir}/native.f32"),
        out.iter()
            .flat_map(|v| v.to_le_bytes())
            .collect::<Vec<u8>>(),
    )
    .unwrap();
    match compare(&expected, &out) {
        (_, None, _) => println!("IDENTICAL: {} samples", expected.len()),
        (diffs, Some(i), maxd) => {
            println!(
                "DIFFER: {diffs} samples, first at frame {} ({:.3} s), max |d| {maxd:e}",
                i / 2,
                (i / 2) as f64 / 48000.0
            );
            std::process::exit(1);
        }
    }
    // The ids of the aside starts, op 1 with the flag set.
    let aside: Vec<&String> = script
        .iter()
        .filter(|f| f[1] == "1" && f[7] == "1")
        .map(|f| &f[2])
        .collect();
    if aside.is_empty() {
        return;
    }
    let game: Vec<&Vec<String>> = script.iter().filter(|f| !aside.contains(&&f[2])).collect();
    let (alone, _) = replay(&session, &game);
    match compare(&out, &alone) {
        (_, None, _) => println!(
            "ASIDE IDENTICAL: {} samples with and without {} aside start(s)",
            out.len(),
            aside.len()
        ),
        (diffs, Some(i), _) => {
            println!(
                "ASIDE DIFFER: {diffs} samples without the aside starts, first at frame {}",
                i / 2
            );
            std::process::exit(1);
        }
    }
}
