// Gzip files inflated by the library into native memory that the caller
// owns.
part of 'archive.dart';

/// Copies [gz] into a buffer of the library.
Pointer<Uint8> _copyIn(Uint8List gz) {
  final p = archiveAlloc(gz.length);
  if (p == nullptr) _throw();
  p.asTypedList(gz.length).setAll(0, gz);
  return p;
}

OwnedBytes _ownedOf(List<Object?> m) {
  final p = Pointer<Uint8>.fromAddress(m[0]! as int);
  return OwnedBytes._(p.asTypedList(m[1]! as int), p);
}

// alloc-cold: a gzip file inflated once by its reader.
/// Inflates the gzip file [gz] on this thread into native memory, which
/// [OwnedBytes.free] frees once the caller is done with it. Throws
/// [ArchiveException] for data that is not gzip or fails its check.
OwnedBytes gunzipOwned(Uint8List gz) {
  final src = _copyIn(gz);
  final n = _Scratch.it.length;
  try {
    final p = archiveGunzip(src, gz.length, n);
    if (p == nullptr) _throw();
    return OwnedBytes._(p.asTypedList(n.value), p);
  } finally {
    archiveFree(src.cast());
  }
}

// alloc-cold: a gzip file inflated once by its reader.
/// Inflates the gzip file [gz] as [gunzipOwned] does, on a thread of the
/// library while this isolate goes on. The bytes stay on this isolate.
Future<OwnedBytes> gunzipOwnedAsync(Uint8List gz) {
  final src = _copyIn(gz);
  final token = ++_Reads._next;
  final c = _Reads._owned[token] = Completer<OwnedBytes>();
  if (archiveGunzipAsync(src, gz.length, _Reads._port(), token) != 0) {
    _Reads._owned.remove(token);
    _Reads._idle();
    return Future.error(ArchiveException(_message()));
  }
  return c.future;
}
