# prismarine_archive

The package reads and writes zip archives with zstd entries for every isolate of a process. The `zip` crate 9.7.3
reads the central directory and the entries and writes new archives, with zstd through the `zstd` crate and deflate
through `zlib-rs`. It is the last release of the crate that builds with Rust 1.88.

## Open archives

An archive opens once per file in the process. Its handle is a number that every isolate and isolate group of the
process can use: `Archive.open` of the same unchanged file in another isolate returns the same handle. A file written
again since it opened opens anew, while the holders of the old handle keep reading the old file. Each `open` needs a
`close`. The archive closes after the last one.

Opening reads the crate's central directory and keeps a table of each entry's places, sizes, time, CRC and method,
its name and a table of the lower-cased names' 64-bit hashes for lookups without case, about 150 bytes an entry. The
crate's central directory takes about 370 bytes an entry and is read again only for the first raw copy of an entry
into a new archive. An archive of
196,004 entries opened in 0.3 s on the Mac and 0.5 s on the workstation. An archive that holds two names that differ
only in case does not open. A lookup folds an ASCII name byte by byte and allocates nothing. The first `list` or
`hasFolder` makes the archive's folders, each with its subfolders and files, once for the process. A listing then
costs what it returns. `Archive.holds` answers for an archive that the process has not opened by reading it once and
closing it again. It keeps the answer until the file changes.

Each read is a read at a position of the archive's one file handle, `pread` on macOS and Linux and a read with an
offset on Windows. Isolates that read side by side share no cursor. A stored entry is read straight into its buffer.
The packed bytes of a zstd entry are read in one call and decoded with a zstd context that each thread keeps. A part of
a zstd entry from its start, such as the head of a glTF binary, decodes only as far as the part, with a context of its
own that goes after the read: a streamed decode's context holds a buffer of the frame's window, several MB. Deflate data decodes through `flate2` with `zlib-rs`. A read of a whole entry
checks its CRC. Entries of other methods are not read.

`readMany` sorts the entries by their place in the file and reads neighbours less than 256 KB apart in one read of at
most 64 MB. Each entry is then decoded from that buffer.

`readAsync` and `readManyAsync` run on a pool of threads of the library, half the machine's processors and at least
two. The isolate's other work goes on meanwhile. Each isolate has one receive port for its reads, which keeps the
isolate alive while a read runs. A finished read posts its bytes to that port with `Dart_PostCObject` as external typed
data. The VM frees them after the isolate drops the list.

An isolate can end with reads in flight, when it is killed or when a test runner ends it. A read must then not call
into the VM. A `NativeCallable.listener` does not allow this: a call after the callable is closed is undefined
behaviour by the dart:ffi docs of `NativeCallable.listener`. The VM of Dart 3.13.5 then aborts in
`DLRT_GetFfiCallbackMetadata` of `runtime/vm/runtime_entry.cc` with "Callback invoked after it has been deleted", or
with a pthread error at the exit of the process. `Dart_PostCObject` drops a message to a closed port and returns
false, by its docs in `dart_native_api.h` and `PortMap::PostMessage` in `runtime/vm/port.cc`. The read then frees its
bytes itself.

`Dart_PostCObject` may be called only while the VM runs, before `Dart_Cleanup`. The library stops the posts to an
isolate's port in a native finalizer of the isolate. By the dart:ffi docs of `NativeFinalizer` it runs at the latest
when the isolate group shuts down. `Dart_Cleanup` shuts the groups down first. An exit handler of the library stops
all posts when the process calls `exit` without `Dart_Cleanup`. It runs before the VM's static destructors on macOS and
Linux. On Windows the exit handler of a library runs when the library unloads, after those of the program. Each post
holds a lock for reading and each stop holds it for writing. No post is in flight after a stop returns.

The bytes of a read are native memory that a finalizer frees with the list. The finalizer also runs when the isolate
ends. A list that goes to another isolate is copied first.

## Gzip files

`gunzipOwned` inflates a gzip file into native memory that you free with `OwnedBytes.free` once you are done with the
bytes, such as a pool of a cooked scene after its upload to the GPU. `gunzipOwnedAsync` does the same on a thread of
the library's pool while the isolate goes on. Its bytes stay on that isolate. `OwnedBytes.address` gives their native
address to a worker isolate of the process, which reads them through a pointer of its own before the owner frees
them. The runner compacts a cooked pool on a worker in this way. Both inflate through the `flate2`
and `zlib-rs` crates that the `zip` crate builds with. The decoder checks each member's CRC and size. A one-member file
inflates straight into a buffer of the size that its last four bytes give. A file of several members or of 4 GB or
more inflates through a growing buffer and is copied once. The bytes are those of Dart's `gzip.decode`.

## Writing

`ArchiveWriter` writes `<path>.new` and renames it over `<path>` in `finish`. `abort` deletes it.

A streaming writer compresses each entry on the thread that adds it and appends it at once. Isolates that hold its
handle (`ArchiveWriter.ofHandle`) add entries side by side and compress in parallel. Entries then come in the order
they were added.

An ordered writer keeps its entries and writes them in `finish` in the order they were added. A pool of threads
compresses up to 64 entries ahead of the one being written.

A queued writer (`queued: true`) hands each entry to a pool of threads as it is added and returns at once. The threads
append the entries in the order they were added and hold the caller back while two entries a thread wait. A file is
read when it is added, so the caller may delete it afterwards. The failure of an entry comes back from a later add or
from `finish`. Its archive holds the same bytes as a streaming writer's with the same entries.

An entry is compressed with zstd at the writer's level and stored when the caller asks or when zstd saves less than a
tenth. Its time is zip's date and time in UTC, in steps of two seconds. The extended timestamp field holds the
second for other tools. `copy` adds an entry of an open archive with its packed bytes and its time. Two entries whose
names differ only in case fail the second `add`. Archives of more than 65,535 entries or past 4 GB are zip64.

A copied entry has only the ZIP64 field of its new place. The raw copy of the zip crate 9.7.3 keeps the source's ZIP64
field beside the one that the writer makes. The crate's reader applies the last of them. An entry past 4 GB that is
copied to a new place past 4 GB then reads its old offset, where no local header is. An entry whose central record has
a ZIP64 field is therefore copied from an archive that holds this entry alone, with a record without the field. An
entry of 4 GB or more is not copied.

Python 3.14's `zipfile` reads and tests the archives. Info-ZIP's `unzip` 6.0 and macOS's `bsdtar` list zstd entries
but do not extract them.

## Checks

- `dart test` in `packages/prismarine_archive`, with Python 3.14 for the test against `zipfile`. It kills isolates
  and ends processes with reads in flight.
- `cargo test` in `packages/prismarine_archive/native`.
- `cargo test --release -- --ignored` with `PRISMARINE_ARCHIVE_BIG` set to a folder with 6 GB free writes an archive
  of 196,004 entries and one past 4 GB.
- `cargo clippy --all-targets` denies an undocumented `unsafe` block.
