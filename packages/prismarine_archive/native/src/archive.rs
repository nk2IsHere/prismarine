//! An open archive with the crate's central directory, a lookup without case and
//! reads of entries at positions of one file handle.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::Arc;

use zip::read::ZipArchiveMetadata;
use zip::result::ZipError;
use zip::{CompressionMethod, ZipArchive};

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

pub struct Archive {
    pub path: String,
    file: Arc<File>,
    len: u64,
    meta: Arc<ZipArchiveMetadata>,
    /// The hash of each lower-cased name and its entry, sorted.
    by_name: Vec<(u64, u32)>,
    /// The start of every entry's local header in file order, then the
    /// start of the central directory.
    starts: Vec<u64>,
    /// Every name in entry order, each followed by a zero byte.
    pub names: Vec<u8>,
    /// The start of each name in `names`, then the end of the last.
    name_at: Vec<usize>,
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
        let mut starts = Vec::with_capacity(n + 1);
        let mut names = Vec::new();
        let mut name_at = Vec::with_capacity(n + 1);
        for i in 0..n {
            let e = meta.entry(i).map_err(|e| err(path, e))?;
            let raw = e.name_raw();
            by_name.push((hash(lower(raw).as_bytes()), i as u32));
            starts.push(e.header_start());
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
            by_name,
            starts,
            names,
            name_at,
        };
        for w in a.by_name.windows(2) {
            if w[0].0 == w[1].0 {
                let (x, y) = (a.name(w[0].1 as usize), a.name(w[1].1 as usize));
                if lower(x) == lower(y) {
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

    fn name(&self, i: usize) -> &[u8] {
        &self.names[self.name_at[i]..self.name_at[i + 1] - 1]
    }

    pub fn entry_name(&self, i: usize) -> String {
        String::from_utf8_lossy(self.name(i)).into_owned()
    }

    /// The entry of `name`, compared without case.
    pub fn find(&self, name: &str) -> Option<usize> {
        let want = name.to_lowercase();
        let h = hash(want.as_bytes());
        let mut k = self.by_name.partition_point(|e| e.0 < h);
        while k < self.by_name.len() && self.by_name[k].0 == h {
            let i = self.by_name[k].1 as usize;
            if lower(self.name(i)) == want {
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

    fn entry_err(&self, i: usize, e: impl std::fmt::Display) -> String {
        format!(
            "{} {}: {e}",
            self.path,
            String::from_utf8_lossy(self.name(i))
        )
    }

    /// Reads `out.len()` bytes of entry `i` from byte `start` of its file.
    /// A read of the whole entry checks its CRC.
    pub fn read(&self, i: usize, start: u64, out: &mut [u8]) -> Result<(), String> {
        read_entry(&mut self.view(), i, start, out).map_err(|e| self.entry_err(i, e))
    }

    /// Reads whole entries into `outs`, one buffer of each entry's size per
    /// entry. Entries close to each other in the file are read in one run.
    pub fn read_many(&self, entries: &[u32], outs: &mut [&mut [u8]]) -> Result<(), String> {
        let mut want: Vec<(u64, u64, usize)> = Vec::with_capacity(entries.len());
        for (k, &i) in entries.iter().enumerate() {
            let s = self
                .meta
                .entry(i as usize)
                .map_err(|e| err(&self.path, e))?
                .header_start();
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
            // SAFETY: the metadata is the central directory of this archive,
            // and the window holds its bytes from `base` to `end`.
            let mut z = unsafe {
                ZipArchive::unsafe_new_with_metadata(
                    Window {
                        base,
                        buf,
                        pos: base,
                    },
                    self.meta.clone(),
                )
            };
            for w in &want[k..j] {
                let i = entries[w.2] as usize;
                read_entry(&mut z, i, 0, outs[w.2]).map_err(|e| self.entry_err(i, e))?;
            }
            k = j;
        }
        Ok(())
    }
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
fn read_at(f: &File, buf: &mut [u8], at: u64) -> io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(f, buf, at)
}

#[cfg(windows)]
fn read_at(f: &File, mut buf: &mut [u8], mut at: u64) -> io::Result<()> {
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

fn seek(pos: u64, len: u64, to: SeekFrom) -> io::Result<u64> {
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
