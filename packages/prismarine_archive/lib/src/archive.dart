import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'native.dart';

/// A failed call of the archive library, with its message.
final class ArchiveException implements Exception {
  ArchiveException(this.message);
  final String message;

  @override
  String toString() => 'ArchiveException: $message';
}

/// The numbers of one entry of an archive.
final class ArchiveEntry {
  const ArchiveEntry({
    required this.index,
    required this.size,
    required this.packed,
    required this.time,
    required this.crc,
    required this.method,
  });

  final int index;

  /// The bytes of the entry's file.
  final int size;

  /// The bytes of its data in the archive.
  final int packed;

  /// Seconds since 1970 in UTC, in steps of two seconds.
  final int time;
  final int crc;

  /// The zip method, 0 for stored, 8 for deflate and 93 for zstd.
  final int method;

  bool get stored => method == 0;
}

/// The library's last message on this thread.
String _message() {
  final buf = malloc<Uint8>(1024);
  try {
    final n = archiveError(buf, 1024);
    return utf8.decode(
      buf.asTypedList(n < 1024 ? n : 1024),
      allowMalformed: true,
    );
  } finally {
    malloc.free(buf);
  }
}

Never _throw() => throw ArchiveException(_message());

/// Calls [f] with [bytes] copied to native memory.
R _with<R>(List<int> bytes, R Function(Pointer<Uint8> p, int length) f) {
  final p = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  try {
    p.asTypedList(bytes.length).setAll(0, bytes);
    return f(p, bytes.length);
  } finally {
    malloc.free(p);
  }
}

final _free = Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(
  archiveFree,
);

Uint8List _view(Pointer<Uint8> p, int length) =>
    p.asTypedList(length, finalizer: _free, token: p.cast());

/// A zip archive open in this process. The archive opens once per file.
/// Every isolate and isolate group that opens the same unchanged file gets
/// the same [handle]. Reads share one index in native memory. Each
/// [open] needs its own [close].
final class Archive {
  Archive._(this.path, this.handle);

  final String path;

  /// The number of the open archive in the process.
  final int handle;

  /// Opens the zip at [path]. Throws [ArchiveException] when the file is no
  /// zip or holds two names that differ only in case.
  static Archive open(String path) {
    final h = _with(utf8.encode(path), archiveOpen);
    if (h == 0) _throw();
    return Archive._(path, h);
  }

  /// The archive of [handle], which this or another isolate of the process
  /// opened. It stays valid while an opening of it is not closed, and it
  /// needs no [close] of its own.
  Archive.ofHandle(this.path, this.handle);

  void close() => archiveClose(handle);

  int get count {
    final n = archiveCount(handle);
    return n < 0 ? _throw() : n;
  }

  /// The entry of [name], compared without case, or null.
  int? find(String name) {
    final i = _with(utf8.encode(name), (p, n) => archiveFind(handle, p, n));
    if (i == -2) _throw();
    return i < 0 ? null : i;
  }

  ArchiveEntry entry(int i) {
    final out = malloc<NativeEntryInfo>();
    try {
      if (archiveInfo(handle, i, out) != 0) _throw();
      final e = out.ref;
      return ArchiveEntry(
        index: i,
        size: e.size,
        packed: e.packed,
        time: e.time,
        crc: e.crc,
        method: e.method,
      );
    } finally {
      malloc.free(out);
    }
  }

  /// The offset of a stored entry's data in the archive file, for a reader
  /// of the file's bytes in place.
  int dataOffset(int i) {
    final o = archiveDataOffset(handle, i);
    return o < 0 ? _throw() : o;
  }

  /// Every entry's name in entry order.
  List<String> names() {
    final len = malloc<Uint64>();
    try {
      final p = archiveNames(handle, len);
      if (p == nullptr) _throw();
      final all = p.asTypedList(len.value);
      final out = <String>[];
      var start = 0;
      for (var k = 0; k < all.length; k++) {
        if (all[k] != 0) continue;
        out.add(utf8.decode(Uint8List.sublistView(all, start, k)));
        start = k + 1;
      }
      return out;
    } finally {
      malloc.free(len);
    }
  }

  /// Reads entry [i], or [length] bytes of it from [start]. The bytes are
  /// native memory that is freed with the list or when the isolate ends. A
  /// copy goes to another isolate. A read of the whole entry checks its CRC.
  Uint8List read(int i, [int start = 0, int? length]) {
    final n = length ?? entry(i).size - start;
    final p = archiveRead(handle, i, start, n);
    if (p == nullptr) _throw();
    return _view(p, n);
  }

  /// Reads whole entries, entries close to each other in the file in one
  /// read. Returns their bytes in the order of [entries].
  List<Uint8List> readMany(List<int> entries) {
    final n = entries.length;
    final idx = malloc<Uint32>(n == 0 ? 1 : n);
    final outs = malloc<Pointer<Uint8>>(n == 0 ? 1 : n);
    try {
      idx.asTypedList(n).setAll(0, entries);
      if (archiveReadMany(handle, idx, n, outs) != 0) _throw();
      return [
        for (var k = 0; k < n; k++) _view(outs[k], entry(entries[k]).size),
      ];
    } finally {
      malloc.free(idx);
      malloc.free(outs);
    }
  }
}

/// A new archive, written to `<path>.new` and renamed over [path] by
/// [finish]. A streaming writer compresses each entry on the calling thread
/// and appends it at once. Isolates may add to it side by side by its
/// [handle]. An ordered writer writes its entries at [finish] in the order
/// they were added, compressed on [threads] threads. An entry is compressed
/// with zstd at [level] and stored when asked or when zstd saves less than a
/// tenth.
final class ArchiveWriter {
  ArchiveWriter._(this.path, this.handle);

  /// Starts the archive at [path].
  factory ArchiveWriter(
    String path, {
    int level = 9,
    bool ordered = false,
    int? threads,
  }) {
    final h = _with(
      utf8.encode(path),
      (p, n) => writerNew(
        p,
        n,
        level,
        ordered ? 1 : 0,
        threads ?? Platform.numberOfProcessors,
      ),
    );
    if (h == 0) _throw();
    return ArchiveWriter._(path, h);
  }

  /// A writer that another isolate of the process started.
  ArchiveWriter.ofHandle(this.path, this.handle);

  final String path;
  final int handle;

  /// Adds the file at [file] as the entry [name], with the file's time.
  void addFile(String name, String file, {bool store = false}) {
    final r = _with(
      utf8.encode(name),
      (n, nl) => _with(
        utf8.encode(file),
        (f, fl) => writerAddFile(handle, n, nl, f, fl, store ? 1 : 0),
      ),
    );
    if (r != 0) _throw();
  }

  /// Adds [bytes] as the entry [name] with [time] in seconds since 1970.
  void addBytes(
    String name,
    List<int> bytes, {
    required int time,
    bool store = false,
  }) {
    final r = _with(
      utf8.encode(name),
      (n, nl) => _with(
        bytes,
        (d, dl) => writerAddBytes(handle, n, nl, d, dl, time, store ? 1 : 0),
      ),
    );
    if (r != 0) _throw();
  }

  /// Adds entry [i] of [from] with its packed bytes, its name and its time.
  void copy(Archive from, int i) {
    if (writerCopy(handle, from.handle, i) != 0) _throw();
  }

  /// Writes the rest and the central directory, then renames the archive
  /// over [path].
  void finish() {
    if (writerFinish(handle) != 0) _throw();
  }

  /// Deletes the archive written so far.
  void abort() => writerAbort(handle);
}
