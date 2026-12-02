# prismarine_archive

The package reads and writes zip archives with zstd entries for every isolate of a process. The `zip` crate 9.7.3
reads the central directory and the entries and writes new archives, with zstd through the `zstd` crate and deflate
through `zlib-rs`. It is the last release of the crate that builds with Rust 1.88.

## Open archives

An archive opens once per file in the process. Its handle is a number that every isolate and isolate group of the
process can use: `Archive.open` of the same unchanged file in another isolate returns the same handle. A file written
again since it opened opens anew, while the holders of the old handle keep reading the old file. Each `open` needs a
`close`. The archive closes after the last one.

Opening keeps the crate's central directory, about 250 bytes an entry with its name, with a table of the lower-cased
names' 64-bit hashes for lookups without case and a table of each entry's place, sizes, CRC and method. An archive of
196,004 entries opened in 0.3 s on the Mac and 0.5 s on the workstation. An archive that holds two names that differ
only in case does not open. A lookup folds an ASCII name byte by byte and allocates nothing. The first `list` or
`hasFolder` makes the archive's folders, each with its subfolders and files, once for the process. A listing then
costs what it returns. `Archive.holds` answers for an archive that the process has not opened by reading it once and
closing it again. It keeps the answer until the file changes.

Each read is a read at a position of the archive's one file handle, `pread` on macOS and Linux and a read with an
offset on Windows. Isolates that read side by side share no cursor. A stored entry is read straight into its buffer.
The packed bytes of a zstd entry are read in one call and decoded with a zstd context that each thread keeps. A part of
a zstd entry from its start, such as the head of a glTF binary, decodes only as far as the part. A read of a whole
entry checks its CRC. Entries of other methods go through the crate's reader.

`readMany` sorts the entries by their place in the file and reads neighbours less than 256 KB apart in one read of at
most 64 MB. Each entry is then decoded from that buffer.

`readAsync` and `readManyAsync` run on a pool of threads of the library, half the machine's processors and at least
two. The isolate that asked gets the bytes through a listener of its own, which keeps the isolate alive while a read
runs. The isolate's other work goes on meanwhile.

The bytes of a read are native memory that a finalizer frees with the list. The finalizer also runs when the isolate
ends. A list that goes to another isolate is copied first.

## Writing

`ArchiveWriter` writes `<path>.new` and renames it over `<path>` in `finish`. `abort` deletes it.

A streaming writer compresses each entry on the thread that adds it and appends it at once. Isolates that hold its
handle (`ArchiveWriter.ofHandle`) add entries side by side and compress in parallel. Entries then come in the order
they were added.

An ordered writer keeps its entries and writes them in `finish` in the order they were added. A pool of threads
compresses up to 64 entries ahead of the one being written.

An entry is compressed with zstd at the writer's level and stored when the caller asks or when zstd saves less than a
tenth. Its time is zip's date and time in UTC, in steps of two seconds. The extended timestamp field holds the
second for other tools. `copy` adds an entry of an open archive with its packed bytes and its time. Two entries whose
names differ only in case fail the second `add`. Archives of more than 65,535 entries or past 4 GB are zip64.

Python 3.14's `zipfile` reads and tests the archives. Info-ZIP's `unzip` 6.0 and macOS's `bsdtar` list zstd entries
but do not extract them.

## Checks

- `dart test` in `packages/prismarine_archive`, with Python 3.14 for the test against `zipfile`.
- `cargo test` in `packages/prismarine_archive/native`.
- `cargo test --release -- --ignored` with `PRISMARINE_ARCHIVE_BIG` set to a folder with 6 GB free writes an archive
  of 196,004 entries and one past 4 GB.
- `cargo clippy --all-targets` denies an undocumented `unsafe` block.
