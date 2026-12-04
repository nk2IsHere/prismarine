//! An archive of one entry of an open archive, with the entry's local header
//! and packed bytes at the start and its central record without a ZIP64
//! field.
//!
//! The raw copy of the zip crate 9.7.3 keeps the source's ZIP64 field beside
//! the one that the writer makes. Its reader applies both in turn. An entry
//! past 4 GB that is copied to a new place past 4 GB then reads its old
//! offset. A copy from this archive has no ZIP64 field to keep.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::Arc;

use zip::ZipArchive;

use crate::archive::{local_len, read_at, seek, Archive, LOCAL};

/// The fixed part of a central directory record.
const CENTRAL: usize = 46;

/// The tag of the ZIP64 extra field.
const ZIP64: u16 = 0x0001;

/// The archive that holds entry `i` of `from` alone. Fails on an entry of
/// 4 GB or more, which needs a ZIP64 field for its sizes.
pub fn lone(from: &Archive, i: usize) -> Result<ZipArchive<Lone>, String> {
    let e = from.meta_entry(i)?;
    let (head, central, packed) = (
        e.header_start(),
        e.central_header_start(),
        e.compressed_size(),
    );
    let fail = |m: &str| from.entry_err(i, m);
    let file = from.file();
    let mut h = [0u8; LOCAL];
    read_at(file, &mut h, head).map_err(|x| fail(&x.to_string()))?;
    let body = local_len(&h).map_err(|x| fail(&x.to_string()))? as u64 + packed;
    let mut fixed = [0u8; CENTRAL];
    read_at(file, &mut fixed, central).map_err(|x| fail(&x.to_string()))?;
    let u16_at = |k: usize| u16::from_le_bytes([fixed[k], fixed[k + 1]]) as usize;
    let (n, m, c) = (u16_at(28), u16_at(30), u16_at(32));
    let mut rest = vec![0u8; n + m + c];
    read_at(file, &mut rest, central + CENTRAL as u64).map_err(|x| fail(&x.to_string()))?;
    let (size, packed32) = match (u32::try_from(e.size()), u32::try_from(packed)) {
        (Ok(s), Ok(p)) if s != u32::MAX && p != u32::MAX && body < u32::MAX as u64 => (s, p),
        _ => return Err(fail("an entry of 4 GB or more is not copied")),
    };
    let extra = without_zip64(&rest[n..n + m]);
    // The record keeps its fields with its sizes in place, offset 0 and the
    // shorter extra field.
    let mut tail = Vec::with_capacity(CENTRAL + rest.len() + 22);
    tail.extend_from_slice(&fixed[..20]);
    tail.extend_from_slice(&packed32.to_le_bytes());
    tail.extend_from_slice(&size.to_le_bytes());
    tail.extend_from_slice(&fixed[28..30]);
    tail.extend_from_slice(&(extra.len() as u16).to_le_bytes());
    tail.extend_from_slice(&fixed[32..42]);
    tail.extend_from_slice(&0u32.to_le_bytes());
    tail.extend_from_slice(&rest[..n]);
    tail.extend_from_slice(&extra);
    tail.extend_from_slice(&rest[n + m..]);
    let records = tail.len() as u32;
    tail.extend_from_slice(&[0x50, 0x4b, 0x05, 0x06, 0, 0, 0, 0, 1, 0, 1, 0]);
    tail.extend_from_slice(&records.to_le_bytes());
    tail.extend_from_slice(&(body as u32).to_le_bytes());
    tail.extend_from_slice(&[0, 0]);
    let len = body + tail.len() as u64;
    let r = Lone {
        file: file.clone(),
        head,
        body,
        tail,
        len,
        pos: 0,
    };
    ZipArchive::new(r).map_err(|x| fail(&x.to_string()))
}

/// The fields of an extra field without its ZIP64 fields.
fn without_zip64(extra: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(extra.len());
    let mut k = 0;
    while k + 4 <= extra.len() {
        let tag = u16::from_le_bytes([extra[k], extra[k + 1]]);
        let n = u16::from_le_bytes([extra[k + 2], extra[k + 3]]) as usize;
        let end = (k + 4 + n).min(extra.len());
        if tag != ZIP64 {
            out.extend_from_slice(&extra[k..end]);
        }
        k = end;
    }
    out
}

/// A reader of the one entry's archive. Its first `body` bytes are the
/// source file's from `head` on, then come `tail`'s.
pub struct Lone {
    file: Arc<File>,
    head: u64,
    body: u64,
    tail: Vec<u8>,
    len: u64,
    pos: u64,
}

impl Read for Lone {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let n = if self.pos < self.body {
            let n = out.len().min((self.body - self.pos) as usize);
            read_at(&self.file, &mut out[..n], self.head + self.pos)?;
            n
        } else {
            let at = ((self.pos - self.body) as usize).min(self.tail.len());
            let n = out.len().min(self.tail.len() - at);
            out[..n].copy_from_slice(&self.tail[at..at + n]);
            n
        };
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for Lone {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = seek(self.pos, self.len, to)?;
        Ok(self.pos)
    }
}

#[cfg(test)]
mod tests {
    use super::without_zip64;

    #[test]
    fn drops_only_zip64_fields() {
        let extra = [
            0x01, 0x00, 0x08, 0x00, 1, 2, 3, 4, 5, 6, 7, 8, 0x55, 0x54, 0x05, 0x00, 1, 9, 9, 9, 9,
            0x01, 0x00, 0x08, 0x00, 8, 7, 6, 5, 4, 3, 2, 1,
        ];
        assert_eq!(
            without_zip64(&extra),
            [0x55, 0x54, 0x05, 0x00, 1, 9, 9, 9, 9]
        );
    }
}
