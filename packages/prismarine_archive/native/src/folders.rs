//! The folders of an archive, each with its subfolders and files, made from
//! the entries' names once per process.

use std::collections::HashMap;

/// One folder. Its path is the first `len` bytes of entry `at`'s name.
struct Folder {
    at: u32,
    len: u32,
    subs: Vec<u32>,
    files: Vec<u32>,
}

/// The number that a listing gives a folder in place of an entry's number.
pub const FOLDER: u32 = u32::MAX;

pub struct Folders {
    /// The folders by the hash of their path without case. The root is ''.
    by_key: HashMap<u64, Vec<u32>>,
    all: Vec<Folder>,
}

impl Folders {
    /// The folders of the `count` entries whose names `name` gives. `key`
    /// hashes a path without case and `same` compares two without case.
    pub fn new<'a>(
        count: usize,
        name: impl Fn(usize) -> &'a [u8],
        key: impl Fn(&[u8]) -> u64,
        same: impl Fn(&[u8], &[u8]) -> bool,
    ) -> Folders {
        let mut f = Folders {
            by_key: HashMap::new(),
            all: Vec::new(),
        };
        f.add(&key, &same, &name, 0, 0, None);
        for i in 0..count {
            let n = name(i);
            let mut parent = 0;
            for (k, &b) in n.iter().enumerate() {
                if b == b'/' {
                    parent = f.add(&key, &same, &name, i as u32, k as u32, Some(parent));
                }
            }
            f.all[parent as usize].files.push(i as u32);
        }
        f
    }

    fn path<'a>(&self, name: &impl Fn(usize) -> &'a [u8], d: u32) -> &'a [u8] {
        let d = &self.all[d as usize];
        if d.len == 0 {
            return &[];
        }
        &name(d.at as usize)[..d.len as usize]
    }

    /// The folder of the path `len` bytes of entry `at`'s name, added under
    /// `parent` when new.
    fn add<'a>(
        &mut self,
        key: &impl Fn(&[u8]) -> u64,
        same: &impl Fn(&[u8], &[u8]) -> bool,
        name: &impl Fn(usize) -> &'a [u8],
        at: u32,
        len: u32,
        parent: Option<u32>,
    ) -> u32 {
        let p = if len == 0 {
            &[][..]
        } else {
            &name(at as usize)[..len as usize]
        };
        if let Some(d) = self.find(name, key, same, p) {
            return d;
        }
        let d = self.all.len() as u32;
        self.all.push(Folder {
            at,
            len,
            subs: Vec::new(),
            files: Vec::new(),
        });
        self.by_key.entry(key(p)).or_default().push(d);
        if let Some(parent) = parent {
            self.all[parent as usize].subs.push(d);
        }
        d
    }

    /// The folder of `path` without case, '' for the root.
    pub fn find<'a>(
        &self,
        name: &impl Fn(usize) -> &'a [u8],
        key: &impl Fn(&[u8]) -> u64,
        same: &impl Fn(&[u8], &[u8]) -> bool,
        path: &[u8],
    ) -> Option<u32> {
        self.by_key
            .get(&key(path))?
            .iter()
            .copied()
            .find(|&d| same(self.path(name, d), path))
    }

    /// The subfolders of folder `d` with their paths, then its files with
    /// their names, as records of the entry's number or [`FOLDER`], the
    /// path's length in bytes and the path.
    pub fn list<'a>(&self, name: &impl Fn(usize) -> &'a [u8], d: u32) -> Vec<u8> {
        let f = &self.all[d as usize];
        let mut out = Vec::new();
        let mut put = |e: u32, p: &[u8]| {
            out.extend_from_slice(&e.to_le_bytes());
            out.extend_from_slice(&(p.len() as u32).to_le_bytes());
            out.extend_from_slice(p);
        };
        for &s in &f.subs {
            put(FOLDER, self.path(name, s));
        }
        for &e in &f.files {
            put(e, name(e as usize));
        }
        out
    }
}
