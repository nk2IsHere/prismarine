//! Archives written by the writer and read back through the open archives.

use std::sync::Arc;

use prismarine_archive::{archive, close, open, Job, Mode, Writer};

fn scratch(name: &str) -> String {
    let d = std::env::temp_dir().join(format!("prismarine_archive_{}_{name}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d.to_str().unwrap().to_string()
}

fn text(n: usize) -> Vec<u8> {
    (0..n)
        .map(|i| b"abcdefgh"[i % 7 + (i / 1000) % 2])
        .collect()
}

fn noise(n: usize) -> Vec<u8> {
    let mut x: u32 = 1;
    (0..n)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            x as u8
        })
        .collect()
}

fn bytes(name: &str, data: Vec<u8>, store: bool) -> Job {
    Job::Bytes {
        name: name.into(),
        data,
        time: 1_764_676_800,
        store,
    }
}

#[test]
fn writes_and_reads_entries() {
    let d = scratch("rw");
    let out = format!("{d}/a.zip");
    let w = Writer::new(&out, 9, Mode::Streaming, 1).unwrap();
    w.add(bytes("records/Big.json", text(300_000), false))
        .unwrap();
    w.add(bytes("audio/x.ogg", text(5_000), true)).unwrap();
    w.add(bytes("noise.bin", noise(70_000), false)).unwrap();
    w.add(bytes("empty", Vec::new(), false)).unwrap();
    assert!(w.add(bytes("RECORDS/big.JSON", text(3), false)).is_err());
    w.finish().unwrap();
    assert!(!std::path::Path::new(&format!("{out}.new")).exists());

    let h = open(&out).unwrap();
    let a = archive(h).unwrap();
    assert_eq!(a.count(), 4);
    let big = a.find("records/big.json").unwrap();
    assert_eq!(a.find("Records/BIG.json"), Some(big));
    assert_eq!(a.find("records/other.json"), None);
    let info = a.info(big).unwrap();
    assert_eq!(
        (info.method, info.size, info.time),
        (93, 300_000, 1_764_676_800)
    );
    assert!(info.packed < 30_000);
    assert_eq!(a.info(a.find("audio/x.ogg").unwrap()).unwrap().method, 0);
    // Noise does not shrink by a tenth and is stored.
    let n = a.find("noise.bin").unwrap();
    assert_eq!(a.info(n).unwrap().method, 0);

    let mut whole = vec![0u8; 300_000];
    a.read(big, 0, &mut whole).unwrap();
    assert_eq!(whole, text(300_000));
    let mut part = vec![0u8; 1_000];
    a.read(big, 150_000, &mut part).unwrap();
    assert_eq!(part, text(300_000)[150_000..151_000]);
    a.read(n, 69_000, &mut part).unwrap();
    assert_eq!(part, noise(70_000)[69_000..70_000]);
    assert!(a.read(n, 69_500, &mut part).is_err());

    let order = [n as u32, big as u32, a.find("empty").unwrap() as u32];
    let (mut x, mut y, mut z) = (vec![0u8; 70_000], vec![0u8; 300_000], vec![]);
    a.read_many(&order, &mut [&mut x[..], &mut y[..], &mut z[..]])
        .unwrap();
    assert_eq!((x, y), (noise(70_000), text(300_000)));

    // The same file opens to the same handle until it is written again.
    assert_eq!(open(&out).unwrap(), h);
    close(h);
    close(h);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn copies_entries_raw_in_order() {
    let d = scratch("copy");
    let src = format!("{d}/src.zip");
    let w = Writer::new(&src, 3, Mode::Streaming, 1).unwrap();
    for k in 0..20 {
        w.add(bytes(&format!("f{k:02}.txt"), text(10_000 + k), false))
            .unwrap();
    }
    w.finish().unwrap();
    let from = archive(open(&src).unwrap()).unwrap();

    std::fs::write(format!("{d}/loose.txt"), text(777)).unwrap();
    let out = format!("{d}/out.zip");
    let w = Writer::new(&out, 9, Mode::Ordered, 4).unwrap();
    for k in (0..20).rev() {
        w.add(Job::Copy {
            from: Arc::clone(&from),
            index: from.find(&format!("f{k:02}.txt")).unwrap(),
        })
        .unwrap();
    }
    w.add(Job::File {
        name: "dir/loose.txt".into(),
        path: format!("{d}/loose.txt"),
        store: false,
    })
    .unwrap();
    w.finish().unwrap();

    let a = archive(open(&out).unwrap()).unwrap();
    let names: Vec<&[u8]> = a
        .names
        .split(|&b| b == 0)
        .filter(|s| !s.is_empty())
        .collect();
    assert_eq!(names[0], b"f19.txt");
    assert_eq!(names[20], b"dir/loose.txt");
    for k in 0..20 {
        let i = a.find(&format!("f{k:02}.txt")).unwrap();
        let j = from.find(&format!("f{k:02}.txt")).unwrap();
        let (ai, fi) = (a.info(i).unwrap(), from.info(j).unwrap());
        assert_eq!((ai.packed, ai.crc, ai.time), (fi.packed, fi.crc, fi.time));
        let mut b = vec![0u8; ai.size as usize];
        a.read(i, 0, &mut b).unwrap();
        assert_eq!(b, text(10_000 + k));
    }
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn holds_more_entries_than_zip32() {
    let d = scratch("many");
    let out = format!("{d}/many.zip");
    let w = Writer::new(&out, 1, Mode::Streaming, 1).unwrap();
    for k in 0..70_000 {
        w.add(bytes(
            &format!("d{}/f{k}.txt", k % 97),
            vec![(k % 251) as u8; 3],
            false,
        ))
        .unwrap();
    }
    w.finish().unwrap();
    let a = archive(open(&out).unwrap()).unwrap();
    assert_eq!(a.count(), 70_000);
    let i = a.find("D3/F69843.TXT").unwrap();
    let mut b = [0u8; 3];
    a.read(i, 0, &mut b).unwrap();
    assert_eq!(b, [(69_843 % 251) as u8; 3]);
    std::fs::remove_dir_all(d).unwrap();
}

fn big_dir() -> String {
    std::env::var("PRISMARINE_ARCHIVE_BIG").expect("PRISMARINE_ARCHIVE_BIG")
}

/// Writes an archive of 196,004 entries into `PRISMARINE_ARCHIVE_BIG` and
/// prints the open's time. Run with `cargo test --release -- --ignored`.
#[test]
#[ignore]
fn large_index() {
    let d = big_dir();
    let out = format!("{d}/index.zip");
    let w = Writer::new(&out, 1, Mode::Streaming, 1).unwrap();
    for k in 0..196_004 {
        let name = format!("animations/sk_villager_male/clip_{k:07}_ending.glb");
        w.add(bytes(&name, vec![1; 40], true)).unwrap();
    }
    w.finish().unwrap();
    let t = std::time::Instant::now();
    let a = archive(open(&out).unwrap()).unwrap();
    println!("{} entries opened in {:?}", a.count(), t.elapsed());
    std::fs::remove_file(&out).unwrap();
}

/// Writes an archive past 4 GB into `PRISMARINE_ARCHIVE_BIG`.
#[test]
#[ignore]
fn large_offsets() {
    let out = format!("{}/big.zip", big_dir());
    let w = Writer::new(&out, 1, Mode::Streaming, 1).unwrap();
    let chunk = vec![7u8; 1 << 30];
    for k in 0..5 {
        w.add(bytes(&format!("part{k}"), chunk.clone(), true))
            .unwrap();
    }
    w.add(bytes("tail.txt", text(100_000), false)).unwrap();
    w.finish().unwrap();
    let a = archive(open(&out).unwrap()).unwrap();
    let i = a.find("tail.txt").unwrap();
    assert!(a.data_offset(i).unwrap() > 5 << 30);
    let mut b = vec![0u8; 100_000];
    a.read(i, 0, &mut b).unwrap();
    assert_eq!(b, text(100_000));
    let mut c = [0u8; 16];
    a.read(a.find("part4").unwrap(), (1 << 30) - 16, &mut c)
        .unwrap();
    assert_eq!(c, [7u8; 16]);
    std::fs::remove_file(&out).unwrap();
}

fn listed(rec: &[u8]) -> Vec<(u32, String)> {
    let mut out = Vec::new();
    let mut at = 0;
    while at < rec.len() {
        let e = u32::from_le_bytes(rec[at..at + 4].try_into().unwrap());
        let n = u32::from_le_bytes(rec[at + 4..at + 8].try_into().unwrap()) as usize;
        out.push((
            e,
            String::from_utf8(rec[at + 8..at + 8 + n].to_vec()).unwrap(),
        ));
        at += 8 + n;
    }
    out
}

#[test]
fn lists_folders_without_case() {
    let d = scratch("list");
    let out = format!("{d}/a.zip");
    let w = Writer::new(&out, 9, Mode::Streaming, 1).unwrap();
    for n in [
        "top.txt",
        "Meshes/a.glb",
        "meshes/Sub/b.glb",
        "MESHES/c.glb",
        "x/y/z.bin",
    ] {
        w.add(bytes(n, text(10), false)).unwrap();
    }
    w.finish().unwrap();
    let h = open(&out).unwrap();
    let a = archive(h).unwrap();
    let m = u32::MAX;
    assert_eq!(
        listed(&a.list("").unwrap()),
        vec![(m, "Meshes".into()), (m, "x".into()), (0, "top.txt".into())]
    );
    assert_eq!(
        listed(&a.list("meshes").unwrap()),
        vec![
            (m, "meshes/Sub".into()),
            (1, "Meshes/a.glb".into()),
            (3, "MESHES/c.glb".into())
        ]
    );
    assert_eq!(
        listed(&a.list("X/Y").unwrap()),
        vec![(4, "x/y/z.bin".into())]
    );
    assert!(a.list("nothing").is_none());
    close(h);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn queued_writes_the_bytes_of_streamed_in_the_order_of_adding() {
    let d = scratch("queued");
    let write = |path: &str, mode: Mode| {
        let w = Writer::new(path, 9, mode, 3).unwrap();
        for k in 0..60 {
            let data = if k % 3 == 0 {
                noise(5_000 + k)
            } else {
                text(5_000 + 13 * k)
            };
            w.add(bytes(&format!("e{k:02}.bin"), data, k % 7 == 0))
                .unwrap();
        }
        assert!(w.add(bytes("E00.BIN", text(1), false)).is_err());
        // A file deleted once it was added goes in whole.
        let loose = format!("{path}.loose");
        std::fs::write(&loose, text(9_000)).unwrap();
        let at = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_764_676_800);
        std::fs::File::options()
            .write(true)
            .open(&loose)
            .and_then(|f| f.set_modified(at))
            .unwrap();
        w.add(Job::File {
            name: "loose.txt".into(),
            path: loose.clone(),
            store: false,
        })
        .unwrap();
        std::fs::remove_file(&loose).unwrap();
        w.finish().unwrap();
        std::fs::read(path).unwrap()
    };
    let streamed = write(&format!("{d}/streamed.zip"), Mode::Streaming);
    let queued = write(&format!("{d}/queued.zip"), Mode::Queued);
    assert_eq!(queued, streamed);
}

#[test]
fn reads_deflated_entries_whole_and_in_part() {
    use std::io::Write;
    let d = scratch("deflate");
    let out = format!("{d}/d.zip");
    let mut z = zip::ZipWriter::new(std::fs::File::create(&out).unwrap());
    let o = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    let (a_bytes, b_bytes) = (text(200_000), noise(9_000));
    z.start_file("a.txt", o).unwrap();
    z.write_all(&a_bytes).unwrap();
    z.start_file("b.bin", o).unwrap();
    z.write_all(&b_bytes).unwrap();
    z.finish().unwrap();

    let h = open(&out).unwrap();
    let a = archive(h).unwrap();
    let i = a.find("a.txt").unwrap();
    assert_eq!(a.info(i).unwrap().method, 8);
    let mut whole = vec![0u8; a_bytes.len()];
    a.read(i, 0, &mut whole).unwrap();
    assert_eq!(whole, a_bytes);
    let mut part = vec![0u8; 1_000];
    a.read(i, 150_000, &mut part).unwrap();
    assert_eq!(part, a_bytes[150_000..151_000]);
    let j = a.find("b.bin").unwrap();
    let (mut x, mut y) = (vec![0u8; a_bytes.len()], vec![0u8; b_bytes.len()]);
    a.read_many(&[j as u32, i as u32], &mut [&mut y, &mut x])
        .unwrap();
    assert_eq!((x, y), (a_bytes, b_bytes));
    close(h);
}
