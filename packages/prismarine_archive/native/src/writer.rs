//! The writer of a new archive. It writes `<out>.new` and renames it over
//! `<out>` when it finishes.
//!
//! A streaming writer compresses each entry on the thread that adds it and
//! appends it at once. Isolates that add entries side by side compress in
//! parallel. An ordered writer keeps the entries and writes them at the end
//! in the order they were added, compressed on a pool of threads. A queued
//! writer hands each entry to a pool of threads as it comes and appends the
//! entries in the order they were added, while the caller goes on.

use std::collections::{BTreeMap, HashSet};
use std::fs::File;
use std::io::{BufWriter, Write};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Condvar, Mutex};
use std::thread::JoinHandle;

use zip::write::{FullFileOptions, SimpleFileOptions};
use zip::{CompressionMethod, ExtraField, PreparedZipFile, ZipWriter};

use crate::archive::Archive;
use crate::lone::lone;
use crate::times;

/// Entries that an ordered writer compresses ahead of the next one it writes.
const WINDOW: usize = 64;

/// One entry to write.
pub enum Job {
    /// A file on disk, with its own time.
    File {
        name: String,
        path: String,
        store: bool,
    },
    Bytes {
        name: String,
        data: Vec<u8>,
        time: i64,
        store: bool,
    },
    /// An entry of an open archive, copied with its packed bytes.
    Copy { from: Arc<Archive>, index: usize },
}

enum Prepared {
    Zip(PreparedZipFile),
    Copy(Arc<Archive>, usize),
}

struct State {
    zip: Option<ZipWriter<BufWriter<File>>>,
    names: HashSet<String>,
    jobs: Vec<Job>,
    /// A queued writer's entries compressed ahead of the next to append, by
    /// their place in the order of adding.
    ready: BTreeMap<usize, Result<Prepared, String>>,
    /// A queued writer's count of entries appended.
    appended: usize,
    /// A queued writer's first failure, which every later call returns.
    failed: Option<String>,
}

/// How a writer compresses and appends its entries.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Streaming,
    Ordered,
    Queued,
}

impl Mode {
    pub fn of(code: u8) -> Mode {
        match code {
            1 => Mode::Ordered,
            2 => Mode::Queued,
            _ => Mode::Streaming,
        }
    }
}

/// The threads of a queued writer and the channel that feeds them.
struct Queue {
    tx: Mutex<Option<mpsc::SyncSender<(usize, Job)>>>,
    threads: Mutex<Vec<JoinHandle<()>>>,
    next: AtomicUsize,
}

pub struct Writer {
    out: String,
    tmp: String,
    level: i64,
    mode: Mode,
    threads: usize,
    state: Arc<Mutex<State>>,
    queue: Option<Queue>,
}

impl Writer {
    pub fn new(out: &str, level: i64, mode: Mode, threads: usize) -> Result<Writer, String> {
        let tmp = format!("{out}.new");
        let f = File::create(&tmp).map_err(|e| format!("{tmp}: {e}"))?;
        let zip = ZipWriter::new(BufWriter::with_capacity(1 << 20, f)).set_auto_large_file();
        let threads = threads.max(1);
        let state = Arc::new(Mutex::new(State {
            zip: Some(zip),
            names: HashSet::new(),
            jobs: Vec::new(),
            ready: BTreeMap::new(),
            appended: 0,
            failed: None,
        }));
        let queue = (mode == Mode::Queued).then(|| Self::start_queue(&state, level, threads));
        Ok(Writer {
            out: out.to_string(),
            tmp,
            level,
            mode,
            threads,
            state,
            queue,
        })
    }

    /// Starts the threads of a queued writer. Each compresses the entries it
    /// takes and appends every entry that is ready in the order of adding.
    /// The channel holds at most two entries a thread, which holds the
    /// caller back while the threads are behind.
    fn start_queue(state: &Arc<Mutex<State>>, level: i64, threads: usize) -> Queue {
        let (tx, rx) = mpsc::sync_channel::<(usize, Job)>(2 * threads);
        let rx = Arc::new(Mutex::new(rx));
        let handles = (0..threads)
            .map(|_| {
                let (rx, state) = (rx.clone(), state.clone());
                std::thread::spawn(move || loop {
                    let next = rx.lock().unwrap_or_else(|e| e.into_inner()).recv();
                    let Ok((k, job)) = next else { return };
                    let p = prepare(job, level);
                    let mut s = state.lock().unwrap_or_else(|e| e.into_inner());
                    s.ready.insert(k, p);
                    loop {
                        let at = s.appended;
                        let Some(p) = s.ready.remove(&at) else { break };
                        s.appended += 1;
                        if s.failed.is_some() {
                            continue;
                        }
                        let r = match s.zip.as_mut() {
                            Some(zip) => p.and_then(|p| append(zip, p)),
                            None => Err("the writer is finished".to_string()),
                        };
                        if let Err(e) = r {
                            s.failed = Some(e);
                        }
                    }
                })
            })
            .collect();
        Queue {
            tx: Mutex::new(Some(tx)),
            threads: Mutex::new(handles),
            next: AtomicUsize::new(0),
        }
    }

    /// Ends the threads of a queued writer once they appended every entry.
    fn drain(&self) {
        let Some(q) = &self.queue else { return };
        drop(q.tx.lock().unwrap_or_else(|e| e.into_inner()).take());
        for h in std::mem::take(&mut *q.threads.lock().unwrap_or_else(|e| e.into_inner())) {
            let _ = h.join();
        }
    }

    fn name_of(job: &Job) -> String {
        match job {
            Job::File { name, .. } | Job::Bytes { name, .. } => name.clone(),
            Job::Copy { from, index } => from.entry_name(*index),
        }
    }

    /// Adds one entry. Fails on a name that an earlier entry has, compared
    /// without case.
    pub fn add(&self, job: Job) -> Result<(), String> {
        let name = Self::name_of(&job);
        if !self.lock().names.insert(name.to_lowercase()) {
            return Err(format!(
                "{}: two entries named {name}, compared without case",
                self.out
            ));
        }
        match self.mode {
            Mode::Ordered => {
                self.lock().jobs.push(job);
                return Ok(());
            }
            Mode::Queued => return self.enqueue(job),
            Mode::Streaming => {}
        }
        let p = prepare(job, self.level)?;
        let mut s = self.lock();
        let zip = s.zip.as_mut().ok_or("the writer is finished")?;
        append(zip, p).map_err(|e| format!("{}: {name}: {e}", self.out))
    }

    /// Hands [job] to a queued writer's threads, after its first failure
    /// that failure. A file is read here, as the caller may change or delete
    /// it once the call returns.
    fn enqueue(&self, job: Job) -> Result<(), String> {
        if let Some(e) = &self.lock().failed {
            return Err(format!("{}: {e}", self.out));
        }
        let job = match job {
            Job::File { name, path, store } => {
                let (data, time) = read_file(&path)?;
                Job::Bytes {
                    name,
                    data,
                    time,
                    store,
                }
            }
            other => other,
        };
        let q = self.queue.as_ref().ok_or("the writer has no queue")?;
        let k = q.next.fetch_add(1, Ordering::SeqCst);
        let tx = q.tx.lock().unwrap_or_else(|e| e.into_inner()).clone();
        tx.ok_or("the writer is finished")?
            .send((k, job))
            .map_err(|_| "the writer's threads have ended".to_string())
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Writes what is left and the central directory, then renames the archive
    /// over its final path.
    pub fn finish(&self) -> Result<(), String> {
        self.drain();
        let lost = self
            .queue
            .as_ref()
            .map_or(0, |q| q.next.load(Ordering::SeqCst))
            - self.lock().appended;
        let failed = self.lock().failed.take();
        if let Some(e) = failed.or_else(|| {
            (self.queue.is_some() && lost != 0).then(|| format!("{lost} entries were not written"))
        }) {
            self.abort();
            return Err(format!("{}: {e}", self.out));
        }
        let (mut zip, jobs) = {
            let mut s = self.lock();
            let zip = s.zip.take().ok_or("the writer is finished")?;
            (zip, std::mem::take(&mut s.jobs))
        };
        let result = self
            .write_ordered(&mut zip, jobs)
            .and_then(|_| {
                let w = zip.finish().map_err(|e| e.to_string())?;
                let f = w.into_inner().map_err(|e| e.to_string())?;
                f.sync_all().map_err(|e| e.to_string())
            })
            .and_then(|_| std::fs::rename(&self.tmp, &self.out).map_err(|e| e.to_string()));
        if let Err(e) = result {
            let _ = std::fs::remove_file(&self.tmp);
            return Err(format!("{}: {e}", self.out));
        }
        Ok(())
    }

    /// Drops the archive written so far.
    pub fn abort(&self) {
        self.drain();
        self.lock().zip = None;
        let _ = std::fs::remove_file(&self.tmp);
    }

    fn write_ordered(
        &self,
        zip: &mut ZipWriter<BufWriter<File>>,
        jobs: Vec<Job>,
    ) -> Result<(), String> {
        if jobs.is_empty() {
            return Ok(());
        }
        let n = jobs.len();
        let jobs: Vec<Mutex<Option<Job>>> = jobs.into_iter().map(|j| Mutex::new(Some(j))).collect();
        let next = AtomicUsize::new(0);
        // The count of entries written, which holds the workers back while
        // they are WINDOW entries ahead.
        let written = (Mutex::new(0usize), Condvar::new());
        let failed = std::sync::atomic::AtomicBool::new(false);
        let (tx, rx) = mpsc::channel::<(usize, Result<Prepared, String>)>();
        std::thread::scope(|scope| {
            for _ in 0..self.threads.min(n) {
                let tx = tx.clone();
                let (jobs, next, written, failed) = (&jobs, &next, &written, &failed);
                scope.spawn(move || loop {
                    let k = next.fetch_add(1, Ordering::Relaxed);
                    if k >= n || failed.load(Ordering::Relaxed) {
                        return;
                    }
                    {
                        let mut w = written.0.lock().unwrap_or_else(|e| e.into_inner());
                        while k >= *w + WINDOW && !failed.load(Ordering::Relaxed) {
                            w = written.1.wait(w).unwrap_or_else(|e| e.into_inner());
                        }
                    }
                    let job = jobs[k].lock().unwrap_or_else(|e| e.into_inner()).take();
                    let p = job.ok_or_else(|| "job taken twice".to_string());
                    if tx
                        .send((k, p.and_then(|j| prepare(j, self.level))))
                        .is_err()
                    {
                        return;
                    }
                });
            }
            drop(tx);
            let mut ready = BTreeMap::new();
            let mut at = 0;
            let mut result = Ok(());
            for (k, p) in rx {
                ready.insert(k, p);
                while let Some(p) = ready.remove(&at) {
                    result = p.and_then(|p| append(zip, p).map_err(|e| e.to_string()));
                    if result.is_err() {
                        failed.store(true, Ordering::Relaxed);
                        break;
                    }
                    at += 1;
                    *written.0.lock().unwrap_or_else(|e| e.into_inner()) = at;
                    written.1.notify_all();
                }
                if result.is_err() {
                    written.1.notify_all();
                    break;
                }
            }
            result
        })
    }
}

fn options(
    method: CompressionMethod,
    level: i64,
    time: i64,
    size: usize,
) -> FullFileOptions<'static, 'static> {
    let o = SimpleFileOptions::default()
        .compression_method(method)
        .compression_level((method != CompressionMethod::Stored).then_some(level))
        .last_modified_time(times::from_unix(time))
        .large_file(size as u64 >= u32::MAX as u64)
        .into_full_options();
    // The extended timestamp holds the time to the second for other tools.
    match u32::try_from(time) {
        Ok(t) => o
            .clone()
            .with_extended_timestamp(Some(t), None, None)
            .unwrap_or(o),
        Err(_) => o,
    }
}

/// Compresses an entry with zstd, or stores it when asked or when zstd saves
/// less than a tenth.
fn prepare(job: Job, level: i64) -> Result<Prepared, String> {
    let (name, data, time, store) = match job {
        Job::Copy { from, index } => return Ok(Prepared::Copy(from, index)),
        Job::Bytes {
            name,
            data,
            time,
            store,
        } => (name, data, time, store),
        Job::File { name, path, store } => {
            let (data, time) = read_file(&path)?;
            (name, data, time, store)
        }
    };
    let e = |e: zip::result::ZipError| format!("{name}: {e}");
    if !store {
        let o = options(CompressionMethod::Zstd, level, time, data.len());
        let p = PreparedZipFile::from_data(&name, o, &data).map_err(e)?;
        if p.compressed_size() * 10 <= p.uncompressed_size() * 9 {
            return Ok(Prepared::Zip(p));
        }
    }
    let o = options(CompressionMethod::Stored, level, time, data.len());
    Ok(Prepared::Zip(
        PreparedZipFile::from_data(&name, o, &data).map_err(e)?,
    ))
}

/// The bytes of the file at [path] and its time in seconds since 1970.
fn read_file(path: &str) -> Result<(Vec<u8>, i64), String> {
    let data = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    let time = std::fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs() as i64);
    Ok((data, time))
}

fn append<W: Write + std::io::Seek>(zip: &mut ZipWriter<W>, p: Prepared) -> Result<(), String> {
    match p {
        Prepared::Zip(p) => zip.add_prepared_file(p).map_err(|e| e.to_string()),
        Prepared::Copy(from, index) => {
            let mut view = from.view()?;
            let f = view
                .by_index_raw(index)
                .map_err(|e| format!("{}: {e}", from.path))?;
            if !f
                .extra_data_fields()
                .any(|x| matches!(x, ExtraField::Zip64ExtendedInformation(_)))
            {
                return zip.raw_copy_file(f).map_err(|e| e.to_string());
            }
            let mut one = lone(&from, index)?;
            let f = one
                .by_index_raw(0)
                .map_err(|e| format!("{}: {e}", from.path))?;
            zip.raw_copy_file(f).map_err(|e| e.to_string())
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::{self, Read, Seek, SeekFrom, Write};
    use std::sync::Arc;

    use zip::write::SimpleFileOptions;
    use zip::{CompressionMethod, ExtraField, ZipArchive, ZipWriter};

    use super::{append, Prepared};
    use crate::archive::Archive;

    /// A file in memory whose bytes start at `base`. The bytes before it
    /// read as zeros and are not kept.
    struct Far {
        base: u64,
        buf: Vec<u8>,
        pos: u64,
    }

    impl Write for Far {
        fn write(&mut self, b: &[u8]) -> io::Result<usize> {
            let at = (self.pos - self.base) as usize;
            if self.buf.len() < at + b.len() {
                self.buf.resize(at + b.len(), 0);
            }
            self.buf[at..at + b.len()].copy_from_slice(b);
            self.pos += b.len() as u64;
            Ok(b.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl Read for Far {
        fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
            let end = self.base + self.buf.len() as u64;
            let n = out.len().min(end.saturating_sub(self.pos) as usize);
            for (k, o) in out[..n].iter_mut().enumerate() {
                let p = self.pos + k as u64;
                *o = if p < self.base {
                    0
                } else {
                    self.buf[(p - self.base) as usize]
                };
            }
            self.pos += n as u64;
            Ok(n)
        }
    }

    impl Seek for Far {
        fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
            let end = self.base + self.buf.len() as u64;
            self.pos = crate::archive::seek(self.pos, end, to)?;
            Ok(self.pos)
        }
    }

    fn data(k: usize) -> Vec<u8> {
        (0..5_000 + k).map(|i| b"abcdefgh"[(i + k) % 8]).collect()
    }

    /// Entries whose central records carry a ZIP64 field, copied to places
    /// past 4 GB, read from their new places.
    #[test]
    fn copies_zip64_entries_past_4_gb() {
        let dir =
            std::env::temp_dir().join(format!("prismarine_archive_{}_z64", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("src.zip");
        let mut w = ZipWriter::new(std::fs::File::create(&src).unwrap());
        for k in 0..4 {
            let method = [CompressionMethod::Stored, CompressionMethod::Zstd][k % 2];
            let o = SimpleFileOptions::default()
                .compression_method(method)
                .large_file(true);
            w.start_file(format!("e{k}.txt"), o).unwrap();
            w.write_all(&data(k)).unwrap();
        }
        w.finish().unwrap();
        let from = Arc::new(Archive::open(src.to_str().unwrap()).unwrap());

        let base = 5u64 << 30;
        let far = Far {
            base,
            buf: Vec::new(),
            pos: base,
        };
        let mut zip = ZipWriter::new(far).set_auto_large_file();
        for k in 0..4 {
            append(&mut zip, Prepared::Copy(from.clone(), k)).unwrap();
        }
        let mut z = ZipArchive::new(zip.finish().unwrap()).unwrap();
        for k in 0..4 {
            let mut f = z.by_index(k).unwrap();
            assert!(f.header_start() >= base);
            let zip64 = f
                .extra_data_fields()
                .filter(|x| matches!(x, ExtraField::Zip64ExtendedInformation(_)))
                .count();
            assert_eq!(zip64, 1);
            let mut b = Vec::new();
            f.read_to_end(&mut b).unwrap();
            assert_eq!(b, data(k));
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
