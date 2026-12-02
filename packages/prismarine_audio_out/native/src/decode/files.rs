//! The bytes of sound files by path: a file on disk, or a range of another
//! file that the application maps to the path, such as a stored entry of an
//! archive. The decoders, the cache, the streams and the mixer read every
//! sound through [read] and look through [exists].

use std::collections::HashMap;
use std::fs::File;
use std::sync::{Arc, RwLock};

struct Range {
    file: Arc<str>,
    offset: u64,
    len: u64,
}

/// The mapped paths, lower-cased: a sound's name compares without case, as
/// a file of a folder on macOS and Windows does. Many paths share one file
/// and its name.
#[derive(Default)]
struct Table {
    paths: HashMap<String, Range>,
    files: HashMap<String, Arc<str>>,
}

static RANGES: RwLock<Option<Table>> = RwLock::new(None);

/// Maps [path] to [len] bytes of [file] from [offset]. A path mapped again
/// takes the new range.
pub fn map(path: &str, file: &str, offset: u64, len: u64) {
    let mut r = RANGES.write().unwrap_or_else(|e| e.into_inner());
    let t = r.get_or_insert_with(Table::default);
    let file = t
        .files
        .entry(file.to_string())
        .or_insert_with(|| Arc::from(file))
        .clone();
    t.paths
        .insert(path.to_lowercase(), Range { file, offset, len });
}

/// Forgets every mapped path.
pub fn clear() {
    *RANGES.write().unwrap_or_else(|e| e.into_inner()) = None;
}

fn range(path: &str) -> Option<(Arc<str>, u64, u64)> {
    let r = RANGES.read().unwrap_or_else(|e| e.into_inner());
    let m = r.as_ref()?.paths.get(&path.to_lowercase())?;
    Some((m.file.clone(), m.offset, m.len))
}

/// Returns true when [path] is mapped or is a file on disk.
pub fn exists(path: &str) -> bool {
    range(path).is_some() || std::path::Path::new(path).exists()
}

/// Reads the sound at [path] whole: its mapped range, else the file. Returns
/// None when it cannot be read.
pub fn read(path: &str) -> Option<Vec<u8>> {
    match range(path) {
        Some((file, offset, len)) => read_at(&file, offset, len).ok(),
        None => std::fs::read(path).ok(),
    }
}

/// Reads [len] bytes of [file] from [offset] at that position, with no
/// cursor that two threads could share.
fn read_at(file: &str, offset: u64, len: u64) -> std::io::Result<Vec<u8>> {
    let f = File::open(file)?;
    let mut buf = vec![0u8; len as usize];
    #[cfg(unix)]
    {
        use std::os::unix::fs::FileExt;
        f.read_exact_at(&mut buf, offset)?;
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::FileExt;
        let mut at = 0usize;
        while at < buf.len() {
            let n = f.seek_read(&mut buf[at..], offset + at as u64)?;
            if n == 0 {
                return Err(std::io::ErrorKind::UnexpectedEof.into());
            }
            at += n;
        }
    }
    Ok(buf)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_mapped_path_reads_its_range() {
        let dir = std::env::temp_dir().join(format!("pao_files_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("pack.bin");
        std::fs::write(&file, b"headDATAtail").unwrap();
        let virt = dir.join("voice/Line.ogg");
        let virt = virt.to_str().unwrap();
        assert!(!exists(virt));
        map(virt, file.to_str().unwrap(), 4, 4);
        assert!(exists(&virt.to_uppercase()));
        assert_eq!(read(virt).unwrap(), b"DATA");
        map(virt, file.to_str().unwrap(), 8, 8);
        assert!(read(virt).is_none());
        clear();
        assert!(!exists(virt));
        assert_eq!(read(file.to_str().unwrap()).unwrap(), b"headDATAtail");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
