import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

import '../native.dart';

/// Maps the sound file [path] to [length] bytes of the file [file] from
/// [offset], for every isolate of the process. The decoders, the cache, the
/// streams and the native engine then read that range for [path], such as
/// a stored entry of an archive. Paths compare without case. A path mapped
/// again takes the new range.
void mapSoundRange(String path, String file, int offset, int length) =>
    using((a) {
      soundMap(
        path.toNativeUtf8(allocator: a).cast(),
        file.toNativeUtf8(allocator: a).cast(),
        offset,
        length,
      );
    });

/// Forgets every range that [mapSoundRange] mapped.
void unmapSoundRanges() => soundUnmapAll();

/// Returns true when the sound file [path] is mapped or is a file on disk.
bool soundExists(String path) =>
    using((a) => soundExistsNative(path.toNativeUtf8(allocator: a).cast())) !=
    0;

/// Reads the sound file [path] whole into native memory, which the caller
/// frees with `audioFree`. Returns the pointer and the length, or null when
/// it cannot be read.
(ffi.Pointer<ffi.Uint8>, int)? readSoundNative(String path) => using((a) {
  final len = a<ffi.Int64>();
  final p = soundRead(path.toNativeUtf8(allocator: a).cast(), len);
  return p == ffi.nullptr ? null : (p, len.value);
});
