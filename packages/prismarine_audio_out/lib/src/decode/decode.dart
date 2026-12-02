import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:prismarine_audio/prismarine_audio.dart';

import '../native.dart';
import 'files.dart';

/// Decodes an audio file, `.mp3` or `.ogg`, into memory, read as
/// [mapSoundRange] maps it. A missing or undecodable file throws a
/// [FormatException] with its path.
MemoryPcmSource decodeAudioFile(String path) {
  final read = readSoundNative(path);
  if (read == null) throw FormatException('$path: missing audio file');
  final (data, length) = read;
  final mp3 = path.toLowerCase().endsWith('.mp3');
  try {
    return using((arena) {
      final out = arena<ffi.Pointer<ffi.Float>>();
      final channels = arena<ffi.Int32>(), rate = arena<ffi.Int32>();
      final frames = (mp3 ? mp3Decode : oggDecode)(
        data,
        length,
        out,
        channels,
        rate,
      );
      if (frames < 0) throw FormatException('$path: cannot decode');
      try {
        final n = frames * channels.value;
        return MemoryPcmSource(
          Float32List.fromList(out.value.asTypedList(n)),
          channels: channels.value,
          sampleRate: rate.value,
        );
      } finally {
        audioFree(out.value.cast());
      }
    });
  } finally {
    audioFree(data.cast());
  }
}
