//! An open archive with the crate's central directory, a lookup without case and
//! reads of entries at positions of one file handle.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};

use zip::read::ZipArchiveMetadata;
use zip::result::ZipError;
use zip::{CompressionMethod, ZipArchive};

use crate::decode;
use crate::folders::Folders;

/// The largest read of one run. A longer run is read in parts.
const RUN_MAX: u64 = 64 << 20;

/// Neighbouring entries closer than this are read in one run.
const RUN_GAP: u64 = 256 << 10;

/// An entry's numbers, as the central directory holds them.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct EntryInfo {
    /// The bytes of the entry's file.
    pub size: u64,
    /// The bytes of its data in the archive.
    pub packed: u64,
    /// Seconds since 1970 in UTC, in steps of two seconds.
    pub time: i64,
    pub crc: u32,
    /// The zip method, 0 for stored, 8 for deflate and 93 for zstd.
    pub method: u16,
    pub reserved: u16,
}

/// The numbers of an entry that a read needs.
#[derive(Clone, Copy)]
struct Ent {
    head: u64,
    packed: u64,
    size: u64,
    crc: u32,
    method: u16,
}

/// The fixed part of a local header.
pub(crate) const LOCAL: usize = 30;

pub struct Archive {
    pub path: String,
    file: Arc<File>,
    len: u64,
    meta: Arc<ZipArchiveMetadata>,
    ents: Vec<Ent>,
    /// The start of each entry's data once a read found it, else 0.
    data_at: Vec<AtomicU64>,
    /// The hash of each lower-cased name and its entry, sorted.
    by_name: Vec<(u64, u32)>,
    /// The start of every entry's local header in file order, then the
    /// start of the central directory.
    starts: Vec<u64>,
    /// Every name in entry order, each followed by a zero byte.
    pub names: Vec<u8>,
    /// The start of each name in `names`, then the end of the last.
    name_at: Vec<usize>,
    folders: OnceLock<Folders>,
}

fn err(path: &str, e: impl std::fmt::Display) -> String {
    format!("{path}: {e}")
}

/// FNV-1a over the bytes, 64 bits.
fn hash(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in bytes {
        h = (h ^ b as u64).wrapping_mul(0x100000001b3);
    }
    h
}

fn lower(raw: &[u8]) -> String {
    String::from_utf8_lossy(raw).to_lowercase()
}

/// The hash of a name without case. An ASCII name is folded byte by byte
/// without a copy and gives the hash of its lower-cased string.
fn key(raw: &[u8]) -> u64 {
    if !raw.is_ascii() {
        return hash(lower(raw).as_bytes());
    }
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in raw {
        h = (h ^ b.to_ascii_lowercase() as u64).wrapping_mul(0x100000001b3);
    }
    h
}

/// Whether two names are equal without case.
fn same(a: &[u8], b: &[u8]) -> bool {
    if a.is_ascii() && b.is_ascii() {
        a.eq_ignore_ascii_case(b)
    } else {
        lower(a) == lower(b)
    }
}

impl Archive {
    /// Reads the central directory of the zip at `path`. Fails on two names
    /// that differ only in case.
    pub fn open(path: &str) -> Result<Archive, String> {
        let file = Arc::new(File::open(path).map_err(|e| err(path, e))?);
        let len = file.metadata().map_err(|e| err(path, e))?.len();
        let z = ZipArchive::new(At::new(file.clone(), len)).map_err(|e| err(path, e))?;
        let meta = z.metadata();
        let n = z.len();
        let mut by_name = Vec::with_capacity(n);
        let mut ents = Vec::with_capacity(n);
        let mut starts = Vec::with_capacity(n + 1);
        let mut names = Vec::new();
        let mut name_at = Vec::with_capacity(n + 1);
        for i in 0..n {
            let e = meta.entry(i).map_err(|e| err(path, e))?;
            let raw = e.name_raw();
            by_name.push((key(raw), i as u32));
            starts.push(e.header_start());
            ents.push(Ent {
                head: e.header_start(),
                packed: e.compressed_size(),
                size: e.size(),
                crc: e.crc32(),
                method: method_number(e.compression()),
            });
            name_at.push(names.len());
            names.extend_from_slice(raw);
            names.push(0);
        }
        name_at.push(names.len());
        by_name.sort_unstable();
        starts.sort_unstable();
        starts.push(z.central_directory_start());
        let a = Archive {
            path: path.to_string(),
            file,
            len,
            meta,
            data_at: (0..n).map(|_| AtomicU64::new(0)).collect(),
            ents,
            by_name,
            starts,
            names,
            name_at,
            folders: OnceLock::new(),
        };
        for w in a.by_name.windows(2) {
            if w[0].0 == w[1].0 {
                let (x, y) = (a.name(w[0].1 as usize), a.name(w[1].1 as usize));
                if same(x, y) {
                    return Err(err(
                        path,
                        format!(
                            "two entries differ only in case: {} and {}",
                            String::from_utf8_lossy(x),
                            String::from_utf8_lossy(y)
                        ),
                    ));
                }
            }
        }
        Ok(a)
    }

    pub fn count(&self) -> usize {
        self.meta.len()
    }

    pub fn name(&self, i: usize) -> &[u8] {
        &self.names[self.name_at[i]..self.name_at[i + 1] - 1]
    }

    fn folders(&self) -> &Folders {
        self.folders
            .get_or_init(|| Folders::new(self.count(), |i| self.name(i), key, same))
    }

    /// The subfolders and files of the folder `path`, compared without case,
    /// as `Folders::list` gives them, or None when no entry is in it. The
    /// folders are made on the first call.
    pub fn list(&self, path: &str) -> Option<Vec<u8>> {
        let f = self.folders();
        let name = |i| self.name(i);
        let d = f.find(&name, &key, &same, path.as_bytes())?;
        Some(f.list(&name, d))
    }

    /// Whether an entry is in the folder `path`, compared without case.
    pub fn has_folder(&self, path: &str) -> bool {
        let name = |i| self.name(i);
        self.folders()
            .find(&name, &key, &same, path.as_bytes())
            .is_some()
    }

    pub fn entry_name(&self, i: usize) -> String {
        String::from_utf8_lossy(self.name(i)).into_owned()
    }

    /// The entry of `name`, compared without case.
    pub fn find(&self, name: &str) -> Option<usize> {
        let want = name.as_bytes();
        let h = key(want);
        let mut k = self.by_name.partition_point(|e| e.0 < h);
        while k < self.by_name.len() && self.by_name[k].0 == h {
            let i = self.by_name[k].1 as usize;
            if same(self.name(i), want) {
                return Some(i);
            }
            k += 1;
        }
        None
    }

    pub fn info(&self, i: usize) -> Result<EntryInfo, String> {
        let e = self.meta.entry(i).map_err(|e| err(&self.path, e))?;
        Ok(EntryInfo {
            size: e.size(),
            packed: e.compressed_size(),
            time: e.last_modified().map_or(0, crate::times::to_unix),
            crc: e.crc32(),
            method: method_number(e.compression()),
            reserved: 0,
        })
    }

    /// A view of the archive for one read. Views share the central directory.
    pub fn view(&self) -> ZipArchive<At> {
        // SAFETY: the metadata is the central directory that `open` read from
        // this file, which the archive keeps open.
        unsafe {
            ZipArchive::unsafe_new_with_metadata(
                At::new(self.file.clone(), self.len),
                self.meta.clone(),
            )
        }
    }

    /// The offset of a stored entry's data in the archive file. Reads its
    /// local header the first time.
    pub fn data_offset(&self, i: usize) -> Result<u64, String> {
        let mut z = self.view();
        let f = z.by_index_raw(i).map_err(|e| self.entry_err(i, e))?;
        f.data_start()
            .ok_or_else(|| self.entry_err(i, "no data offset"))
    }

    pub(crate) fn entry_err(&self, i: usize, e: impl std::fmt::Display) -> String {
        format!(
            "{} {}: {e}",
            self.path,
            String::from_utf8_lossy(self.name(i))
        )
    }

    pub(crate) fn file(&self) -> &Arc<File> {
        &self.file
    }

    /// The central directory's entry `i`.
    pub(crate) fn meta_entry(&self, i: usize) -> Result<zip::read::ZipFileEntry<'_>, String> {
        self.meta.entry(i).map_err(|e| err(&self.path, e))
    }

    fn ent(&self, i: usize) -> Result<Ent, String> {
        self.ents
            .get(i)
            .copied()
            .ok_or_else(|| err(&self.path, format!("no entry {i}")))
    }

    /// The start of entry `i`'s data, read from its local header once.
    fn data_start(&self, i: usize, e: Ent) -> io::Result<u64> {
        let at = self.data_at[i].load(Ordering::Relaxed);
        if at != 0 {
            return Ok(at);
        }
        let mut h = [0u8; LOCAL];
        read_at(&self.file, &mut h, e.head)?;
        let at = e.head + local_len(&h)? as u64;
        self.data_at[i].store(at, Ordering::Relaxed);
        Ok(at)
    }

    /// Reads `out.len()` bytes of entry `i` from byte `start` of its file.
    /// A read of the whole entry checks its CRC.
    pub fn read(&self, i: usize, start: u64, out: &mut [u8]) -> Result<(), String> {
        let e = self.ent(i)?;
        if start + out.len() as u64 > e.size {
            return Err(self.entry_err(i, "read past the end of the entry"));
        }
        let whole = start == 0 && out.len() as u64 == e.size;
        let r = match e.method {
            0 => self
                .data_start(i, e)
                .and_then(|d| read_at(&self.file, out, d + start))
                .map_err(|x| x.to_string()),
            93 if whole => self
                .data_start(i, e)
                .map_err(|x| x.to_string())
                .and_then(|d| {
                    decode::with_packed(e.packed as usize, |src| {
                        read_at(&self.file, src, d).map_err(|x| x.to_string())?;
                        decode::zstd_whole(src, out)
                    })
                }),
            93 => self
                .data_start(i, e)
                .map_err(|x| x.to_string())
                .and_then(|d| {
                    let (mut at, end) = (d, d + e.packed);
                    let more = |buf: &mut [u8]| {
                        let n = buf.len().min((end - at) as usize);
                        read_at(&self.file, &mut buf[..n], at)?;
                        at += n as u64;
                        Ok(n)
                    };
                    decode::zstd_part(more, start, out)
                }),
            _ => {
                return read_entry(&mut self.view(), i, start, out)
                    .map_err(|x| self.entry_err(i, x))
            }
        };
        r.and_then(|()| if whole { check(e, out) } else { Ok(()) })
            .map_err(|x| self.entry_err(i, x))
    }

    /// Reads whole entries into `outs`, one buffer of each entry's size per
    /// entry. Entries close to each other in the file are read in one run.
    pub fn read_many(&self, entries: &[u32], outs: &mut [&mut [u8]]) -> Result<(), String> {
        let mut want: Vec<(u64, u64, usize)> = Vec::with_capacity(entries.len());
        for (k, &i) in entries.iter().enumerate() {
            let s = self.ent(i as usize)?.head;
            let e = self.starts[self.starts.partition_point(|&x| x <= s)];
            want.push((s, e, k));
        }
        want.sort_unstable();
        let mut k = 0;
        while k < want.len() {
            let mut j = k + 1;
            while j < want.len()
                && want[j].0 < want[j - 1].1 + RUN_GAP
                && want[j].1 - want[k].0 <= RUN_MAX
            {
                j += 1;
            }
            let (base, end) = (want[k].0, want[j - 1].1);
            let mut buf = vec![0u8; (end - base) as usize];
            read_at(&self.file, &mut buf, base).map_err(|e| err(&self.path, e))?;
            for w in &want[k..j] {
                let i = entries[w.2] as usize;
                let at = (w.0 - base) as usize;
                self.decode_run(i, &buf[at..(w.1 - base) as usize], outs[w.2])
                    .map_err(|e| self.entry_err(i, e))?;
            }
            k = j;
        }
        Ok(())
    }

    /// Decodes entry `i` from `span`, the bytes from its local header to the
    /// next entry's.
    fn decode_run(&self, i: usize, span: &[u8], out: &mut [u8]) -> Result<(), String> {
        let e = self.ent(i)?;
        let d = local_len(span).map_err(|x| x.to_string())?;
        let src = span
            .get(d..d + e.packed as usize)
            .ok_or("the entry's data runs past the next entry")?;
        match e.method {
            0 => out.copy_from_slice(src),
            93 => decode::zstd_whole(src, out)?,
            _ => {
                // SAFETY: the metadata is the central directory of this
                // archive. The window holds the entry's bytes.
                let mut z = unsafe {
                    ZipArchive::unsafe_new_with_metadata(
                        Window {
                            base: e.head,
                            buf: span.to_vec(),
                            pos: e.head,
                        },
                        self.meta.clone(),
                    )
                };
                return read_entry(&mut z, i, 0, out).map_err(|x| x.to_string());
            }
        }
        check(e, out)
    }
}

/// The length of a local header with its name and extra field.
pub(crate) fn local_len(h: &[u8]) -> io::Result<usize> {
    if h.len() < LOCAL || h[..4] != [0x50, 0x4b, 0x03, 0x04] {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "no local header",
        ));
    }
    let n = u16::from_le_bytes([h[26], h[27]]) as usize;
    let m = u16::from_le_bytes([h[28], h[29]]) as usize;
    Ok(LOCAL + n + m)
}

fn check(e: Ent, out: &[u8]) -> Result<(), String> {
    if crc32fast::hash(out) != e.crc {
        return Err("the CRC of the bytes is not the entry's".into());
    }
    Ok(())
}

pub fn method_number(m: CompressionMethod) -> u16 {
    match m {
        CompressionMethod::Stored => 0,
        CompressionMethod::Deflated => 8,
        CompressionMethod::Zstd => 93,
        _ => 0xffff,
    }
}

fn read_entry<R: Read + Seek>(
    z: &mut ZipArchive<R>,
    i: usize,
    start: u64,
    out: &mut [u8],
) -> Result<(), ZipError> {
    let size = z.by_index_data(i)?.size();
    if start + out.len() as u64 > size {
        return Err(ZipError::InvalidArchive(
            "read past the end of the entry".into(),
        ));
    }
    if z.by_index_data(i)?.compression() == CompressionMethod::Stored && start > 0 {
        let mut f = z.by_index_seek(i)?;
        f.seek(SeekFrom::Start(start))?;
        f.read_exact(out)?;
        return Ok(());
    }
    let mut f = z.by_index(i)?;
    io::copy(&mut (&mut f).take(start), &mut io::sink())?;
    f.read_exact(out)?;
    if start == 0 && out.len() as u64 == size {
        // The reader checks the CRC once it reads to the entry's end.
        let mut end = [0u8; 1];
        if f.read(&mut end)? != 0 {
            return Err(ZipError::InvalidArchive(
                "entry longer than its size".into(),
            ));
        }
    }
    Ok(())
}

#[cfg(unix)]
pub(crate) fn read_at(f: &File, buf: &mut [u8], at: u64) -> io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(f, buf, at)
}

#[cfg(windows)]
pub(crate) fn read_at(f: &File, mut buf: &mut [u8], mut at: u64) -> io::Result<()> {
    while !buf.is_empty() {
        match std::os::windows::fs::FileExt::seek_read(f, buf, at)? {
            0 => return Err(io::ErrorKind::UnexpectedEof.into()),
            n => {
                buf = &mut buf[n..];
                at += n as u64;
            }
        }
    }
    Ok(())
}

/// A reader of a file at positions of its own. Readers of one file share
/// its handle and no cursor.
#[derive(Clone)]
pub struct At {
    file: Arc<File>,
    len: u64,
    pos: u64,
}

impl At {
    pub fn new(file: Arc<File>, len: u64) -> At {
        At { file, len, pos: 0 }
    }
}

impl Read for At {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = buf.len().min(self.len.saturating_sub(self.pos) as usize);
        read_at(&self.file, &mut buf[..n], self.pos)?;
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for At {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = seek(self.pos, self.len, to)?;
        Ok(self.pos)
    }
}

pub(crate) fn seek(pos: u64, len: u64, to: SeekFrom) -> io::Result<u64> {
    let p = match to {
        SeekFrom::Start(p) => Some(p),
        SeekFrom::Current(d) => pos.checked_add_signed(d),
        SeekFrom::End(d) => len.checked_add_signed(d),
    };
    p.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "seek before the start"))
}

/// A reader of the bytes of an archive from `base` on, held in a buffer.
struct Window {
    base: u64,
    buf: Vec<u8>,
    pos: u64,
}

impl Read for Window {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let Some(at) = self.pos.checked_sub(self.base) else {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "read before the run",
            ));
        };
        let at = at as usize;
        let n = out.len().min(self.buf.len().saturating_sub(at));
        out[..n].copy_from_slice(&self.buf[at..at + n]);
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for Window {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = seek(self.pos, self.base + self.buf.len() as u64, to)?;
        Ok(self.pos)
    }
}
