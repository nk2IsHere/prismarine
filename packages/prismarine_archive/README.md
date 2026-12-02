# prismarine_archive

prismarine_archive reads and writes zip archives whose entries are compressed with zstd. Every isolate and isolate
group of a process reads an archive through one index in native memory. Several isolates can add entries to one new
archive at the same time. The Rust crates `zip` and `zstd` do the format and the compression in a small library that
the package's build hook builds. The details are on [the area page](../../docs/areas/archive.md).

## Usage

`Archive.open` opens a zip. `find` gives an entry's number by its name, compared without case. `read` gives the bytes
of an entry or of a range of it. `readMany` gives the bytes of several entries, read in long runs of the file.
`readAsync` and `readManyAsync` do the same on threads of the library while the isolate goes on, as `dart:io` reads a
file. `entry` gives an entry's size, packed size, method, CRC and time. `name` gives its spelling. `list` gives the
subfolders and files of one folder. `hasFolder` tells whether a folder holds an entry. `names` lists every entry.
`Archive.holds` tells whether a zip holds a name without opening it in the isolate. Call `close` once for each
`open`.

`ArchiveWriter` writes a new archive. `addFile`, `addBytes` and `copy` add entries. `finish` writes the archive
and renames it over its path. An entry is compressed with zstd at level 9 unless that saves less than a tenth or the
caller asks to store it. `copy` adds an entry of an open archive with its packed bytes, which is how an archive is
written again in another order without compressing anything again.

The build hook builds the C library of zstd, which needs a C compiler on every OS.

## Licences

| Crate | Licence |
|---|---|
| `zip` 9.7.3 | MIT |
| `zstd` 0.14.5, `zstd-safe`, `zstd-sys` with libzstd | BSD-3-Clause, BSD-2-Clause |
| `zlib-rs` | Zlib |
| `time` | MIT or Apache-2.0 |

`Cargo.lock` in `native/` pins every crate.
