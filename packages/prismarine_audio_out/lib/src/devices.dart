import 'dart:convert';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

import 'native.dart';

/// The format of an output, its channels, its rate in Hz and the name of
/// its sample format, such as `F32` or `I16`.
final class AudioFormat {
  const AudioFormat(this.channels, this.rate, this.sample);

  factory AudioFormat.fromJson(Map<String, Object?> j) => AudioFormat(
    j['channels']! as int,
    j['rate']! as int,
    j['sample']! as String,
  );

  final int channels, rate;
  final String sample;

  @override
  String toString() => '$rate Hz, $channels channels, $sample';
}

/// An output device of the system.
final class AudioDevice {
  const AudioDevice({
    required this.id,
    required this.name,
    required this.shortName,
    required this.isDefault,
    required this.format,
    required this.layouts,
  });

  factory AudioDevice.fromJson(Map<String, Object?> j) => AudioDevice(
    id: j['id']! as String,
    name: j['name']! as String,
    shortName: j['short']! as String,
    isDefault: j['default']! as bool,
    format: switch (j['format']) {
      final Map<String, Object?> f => AudioFormat.fromJson(f),
      _ => null,
    },
    layouts: [for (final c in j['layouts']! as List<Object?>) c! as int],
  );

  /// The id that [AudioDevices.choose] takes. It stays the same across
  /// runs.
  final String id;
  final String name;

  /// The name without the adapter that the system adds, such as `LG TV`
  /// for `LG TV (NVIDIA High Definition Audio)`.
  final String shortName;

  /// True for the system default output.
  final bool isDefault;

  /// The format that the device opens in by default, null when it gives
  /// none.
  final AudioFormat? format;

  /// The channels of each layout that the device opens, of 2, 6 and 8.
  final List<int> layouts;
}

/// The output device that a stream opened last.
final class AudioOpened {
  const AudioOpened({
    required this.id,
    required this.name,
    required this.format,
    required this.missing,
    required this.follows,
    this.foreign = false,
    required this.error,
  });

  factory AudioOpened.fromJson(Map<String, Object?> j) => AudioOpened(
    id: j['id']! as String,
    name: j['name']! as String,
    format: switch (j['format']) {
      final Map<String, Object?> f => AudioFormat.fromJson(f),
      _ => null,
    },
    missing: j['missing']! as bool,
    follows: j['follows']! as bool,
    foreign: j['foreign'] == true,
    error: j['error']! as String,
  );

  final String id, name;
  final AudioFormat? format;

  /// The chosen device was not found and the system default plays.
  final bool missing;

  /// The device plays the system default and follows it when it changes.
  final bool follows;

  /// The chosen id belongs to another audio system, such as an ALSA id
  /// where PulseAudio plays, and the system default plays.
  final bool foreign;

  /// The error of the last open that failed, empty when the device opened.
  final String error;
}

/// The output devices of the system and the choice of the one that every
/// output stream of the process plays on.
abstract final class AudioDevices {
  // alloc-cold: a call of a settings page or an output start.
  static String _text(int Function(ffi.Pointer<ffi.Uint8>, int) read) {
    var cap = 4096;
    while (true) {
      final buf = malloc<ffi.Uint8>(cap);
      try {
        final n = read(buf, cap);
        if (n < cap) return utf8.decode(buf.asTypedList(n));
        cap = n + 1;
      } finally {
        malloc.free(buf);
      }
    }
  }

  /// Lists the output devices.
  static List<AudioDevice> list() => [
    for (final d in jsonDecode(_text(audioDevices)) as List<Object?>)
      AudioDevice.fromJson(d! as Map<String, Object?>),
  ];

  /// The device that an output stream opened last, or null before the
  /// first.
  static AudioOpened? opened() => switch (jsonDecode(_text(audioOpened))) {
    final Map<String, Object?> j => AudioOpened.fromJson(j),
    _ => null,
  };

  /// Chooses the device with [id], or the system default when null, and
  /// the layout by its [channels], 2, 6 or 8, or 0 for the layout of the
  /// device. Running streams fade out and open again on a change. A device
  /// that is not there plays the system default until it is.
  static void choose({String? id, int channels = 0}) {
    if (id == null) {
      audioChoose(ffi.nullptr, channels);
      return;
    }
    final s = id.toNativeUtf8();
    try {
      audioChoose(s.cast(), channels);
    } finally {
      malloc.free(s);
    }
  }

  /// Plays the stereo mix also on the centre and surrounds of a 5.1 or 7.1
  /// output, at once on running streams.
  static set upmix(bool on) => audioSetUpmix(on ? 1 : 0);
}
