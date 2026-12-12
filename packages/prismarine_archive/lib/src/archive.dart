import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'native.dart';

part 'gunzip.dart';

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

/// Native memory of this isolate for the arguments of lookups, freed when
/// the isolate ends.
final class _Scratch implements Finalizable {
  _Scratch() {
    _finalizer.attach(this, info.cast(), detach: this);
    _finalizer.attach(_lengthHolder, length.cast(), detach: _lengthHolder);
  }

  static final _finalizer = NativeFinalizer(malloc.nativeFree);
  static final _nameFinalizer = NativeFinalizer(malloc.nativeFree);

  final info = malloc<NativeEntryInfo>();
  final length = malloc<Uint64>();
  Pointer<Uint8> _name = nullptr;
  int _cap = 0;

  static final it = _Scratch();

  /// Copies [s] as UTF-8 into the name buffer. Returns its length in bytes.
  int name(String s) {
    var ascii = true;
    for (var k = 0; k < s.length; k++) {
      if (s.codeUnitAt(k) > 0x7f) {
        ascii = false;
        break;
      }
    }
    final bytes = ascii ? null : utf8.encode(s);
    final n = bytes?.length ?? s.length;
    if (n > _cap) {
      if (_cap > 0) {
        _nameFinalizer.detach(_holder);
        malloc.free(_name);
      }
      _cap = n < 256 ? 256 : n;
      _name = malloc<Uint8>(_cap);
      _nameFinalizer.attach(_holder, _name.cast(), detach: _holder);
    }
    if (bytes != null) {
      _name.asTypedList(n).setAll(0, bytes);
    } else {
      for (var k = 0; k < n; k++) {
        _name[k] = s.codeUnitAt(k);
      }
    }
    return n;
  }

  Pointer<Uint8> get namePtr => _name;

  final _holder = _Holder();
  final _lengthHolder = _Holder();
}

final class _Holder implements Finalizable {}

/// The reads of this isolate that native threads run. Each ends with a
/// message to one receive port of the isolate, which keeps the isolate alive
/// while a read runs. The library posts to the port until the isolate group
/// frees [_holder].
final class _Reads {
  static final _one = <int, Completer<Uint8List>>{};
  static final _many = <int, Completer<List<Uint8List>>>{};
  static final _owned = <int, Completer<OwnedBytes>>{};
  static var _next = 0;
  static RawReceivePort? _receive;
  static Pointer<NativePort> _native = nullptr;
  static final _holder = _Holder();
  static final _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(
      archivePortClose,
    ),
  );

  static Pointer<NativePort> _port() {
    var r = _receive;
    if (r == null) {
      r = _receive = RawReceivePort(_land, 'prismarine_archive reads');
      _native = archivePortNew(NativeApi.postCObject, r.sendPort.nativePort);
      _finalizer.attach(_holder, _native.cast());
    }
    r.keepIsolateAlive = true;
    return _native;
  }

  static Future<Uint8List> one(int handle, int i, int start, int length) {
    final token = ++_next;
    final c = _one[token] = Completer<Uint8List>();
    if (archiveReadAsync(handle, i, start, length, _port(), token) != 0) {
      _one.remove(token);
      _idle();
      return Future.error(ArchiveException(_message()));
    }
    return c.future;
  }

  static Future<List<Uint8List>> many(int handle, List<int> entries) {
    final n = entries.length;
    if (n == 0) return Future.value(const []);
    final idx = malloc<Uint32>(n);
    try {
      idx.asTypedList(n).setAll(0, entries);
      final token = ++_next;
      final c = _many[token] = Completer<List<Uint8List>>();
      if (archiveReadManyAsync(handle, idx, n, _port(), token) != 0) {
        _many.remove(token);
        _idle();
        return Future.error(ArchiveException(_message()));
      }
      return c.future;
    } finally {
      malloc.free(idx);
    }
  }

  /// Receives `[token, bytes]`, `[token, [bytes, ...]]`, `[token, [address,
  /// length]]` of a gunzip or `[token, error]`.
  static void _land(Object? message) {
    final m = message as List<Object?>;
    final token = m[0] as int;
    final payload = m[1];
    final failure = payload is String ? ArchiveException(payload) : null;
    if (_one.remove(token) case final c?) {
      failure == null
          ? c.complete(payload as Uint8List)
          : c.completeError(failure);
    } else if (_many.remove(token) case final c?) {
      if (failure != null) {
        c.completeError(failure);
      } else {
        c.complete([for (final b in payload as List<Object?>) b as Uint8List]);
      }
    } else if (_owned.remove(token) case final c?) {
      failure == null
          ? c.complete(_ownedOf(payload as List<Object?>))
          : c.completeError(failure);
    }
    _idle();
  }

  static void _idle() {
    if (_one.isEmpty && _many.isEmpty && _owned.isEmpty) {
      _receive?.keepIsolateAlive = false;
    }
  }
}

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

  /// Whether the zip at [path] holds an entry [name], compared without case,
  /// without opening it for this isolate. The process reads an archive that
  /// is not open once for the look and keeps the answer until the file
  /// changes.
  static bool holds(String path, String name) {
    final r = _with(
      utf8.encode(path),
      (p, pl) =>
          _with(utf8.encode(name), (n, nl) => archiveHolds(p, pl, n, nl)),
    );
    if (r < 0) _throw();
    return r == 1;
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
    final s = _Scratch.it;
    final n = s.name(name);
    final i = archiveFind(handle, s.namePtr, n);
    if (i == -2) _throw();
    return i < 0 ? null : i;
  }

  /// Whether an entry is in the folder [folder], compared without case. The
  /// root is ''.
  bool hasFolder(String folder) {
    final s = _Scratch.it;
    final n = s.name(folder);
    final r = archiveHasFolder(handle, s.namePtr, n);
    if (r < 0) _throw();
    return r == 1;
  }

  /// Entry [i]'s name as the archive spells it.
  String name(int i) {
    final len = _Scratch.it.length;
    final p = archiveName(handle, i, len);
    if (p == nullptr) _throw();
    return utf8.decode(p.asTypedList(len.value));
  }

  ArchiveEntry entry(int i) {
    final out = _Scratch.it.info;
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
  }

  /// The size of entry [i]'s file.
  int size(int i) {
    final out = _Scratch.it.info;
    if (archiveInfo(handle, i, out) != 0) _throw();
    return out.ref.size;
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

  /// The subfolders of the folder [folder], compared without case, then its
  /// files, each with its path in the archive and a file with its entry.
  /// The root is ''. A folder that holds no entry gives an empty list. The
  /// first listing makes the archive's folders for the process.
  List<({String path, int? entry})> list(String folder) {
    final s = _Scratch.it;
    final n = s.name(folder);
    final len = s.length;
    final p = archiveList(handle, s.namePtr, n, len);
    if (p == nullptr) _throw();
    try {
      final all = p.asTypedList(len.value);
      final at = ByteData.sublistView(all);
      final out = <({String path, int? entry})>[];
      for (var k = 0; k < all.length;) {
        final e = at.getUint32(k, Endian.little);
        final l = at.getUint32(k + 4, Endian.little);
        out.add((
          path: utf8.decode(Uint8List.sublistView(all, k + 8, k + 8 + l)),
          entry: e == 0xffffffff ? null : e,
        ));
        k += 8 + l;
      }
      return out;
    } finally {
      archiveFree(p.cast());
    }
  }

  /// Reads entry [i], or [length] bytes of it from [start]. The bytes are
  /// native memory that is freed with the list or when the isolate ends. A
  /// copy goes to another isolate. A read of the whole entry checks its CRC.
  Uint8List read(int i, [int start = 0, int? length]) {
    final n = length ?? size(i) - start;
    final p = archiveRead(handle, i, start, n);
    if (p == nullptr) _throw();
    return _view(p, n);
  }

  /// Reads entry [i] whole into native memory that the caller frees with
  /// [OwnedBytes.free] once it is done with the bytes. The read checks the
  /// CRC.
  OwnedBytes readOwned(int i) {
    final n = size(i);
    final p = archiveRead(handle, i, 0, n);
    if (p == nullptr) _throw();
    return OwnedBytes._(p.asTypedList(n), p);
  }

  /// Reads entry [i], or [length] bytes of it from [start], on a thread of
  /// the library while this isolate goes on. The bytes are native memory as
  /// [read] gives them.
  Future<Uint8List> readAsync(int i, [int start = 0, int? length]) =>
      _Reads.one(handle, i, start, length ?? -1);

  /// Reads whole entries as [readMany] does, on a thread of the library
  /// while this isolate goes on.
  Future<List<Uint8List>> readManyAsync(List<int> entries) =>
      _Reads.many(handle, entries);

  /// Reads whole entries, entries close to each other in the file in one
  /// read. Returns their bytes in the order of [entries].
  List<Uint8List> readMany(List<int> entries) {
    final n = entries.length;
    final idx = malloc<Uint32>(n == 0 ? 1 : n);
    final outs = malloc<Pointer<Uint8>>(n == 0 ? 1 : n);
    try {
      idx.asTypedList(n).setAll(0, entries);
      if (archiveReadMany(handle, idx, n, outs) != 0) _throw();
      return [for (var k = 0; k < n; k++) _view(outs[k], size(entries[k]))];
    } finally {
      malloc.free(idx);
      malloc.free(outs);
    }
  }
}

/// Bytes that their reader frees, in native memory or in the Dart heap.
final class OwnedBytes {
  OwnedBytes._(this.bytes, this._p);

  /// Wraps [bytes] of the Dart heap. [free] leaves them to the collector.
  OwnedBytes.heap(this.bytes) : _p = nullptr;

  /// The bytes. They are not read after [free].
  final Uint8List bytes;
  Pointer<Uint8> _p;

  /// The address of the native memory of [bytes] for another isolate of the
  /// process, which reads it only before [free]. 0 for bytes of the Dart heap
  /// and after [free].
  int get address => _p.address;

  /// Frees the native memory of [bytes]. A second call does nothing.
  void free() {
    final p = _p;
    if (p == nullptr) return;
    _p = nullptr;
    archiveFree(p.cast());
  }
}

/// A new archive, written to `<path>.new` and renamed over [path] by
/// [finish]. A streaming writer compresses each entry on the calling thread
/// and appends it at once. Isolates may add to it side by side by its
/// [handle]. An ordered writer writes its entries at [finish] in the order
/// they were added, compressed on [threads] threads. A queued writer hands
/// each entry to [threads] threads, which append the entries in the order
/// they were added while the caller goes on. It holds the caller back while
/// two entries a thread wait, and a failure of an entry is thrown by a later
/// add or by [finish]. An entry is compressed with zstd at [level] and stored
/// when asked or when zstd saves less than a tenth.
final class ArchiveWriter {
  ArchiveWriter._(this.path, this.handle);

  /// Starts the archive at [path].
  factory ArchiveWriter(
    String path, {
    int level = 9,
    bool ordered = false,
    bool queued = false,
    int? threads,
  }) {
    assert(!(ordered && queued), 'a writer is ordered or queued');
    final h = _with(
      utf8.encode(path),
      (p, n) => writerNew(
        p,
        n,
        level,
        ordered
            ? 1
            : queued
            ? 2
            : 0,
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
