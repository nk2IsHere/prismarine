import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'native.dart';

/// How long the encoder searches for each block.
enum Bc7Quality { fast, basic, slow }

/// The bytes of the BC7 blocks of an image of [width] by [height] pixels.
int bc7Length(int width, int height) =>
    ((width + 3) ~/ 4) * ((height + 3) ~/ 4) * 16;

/// Encodes the RGBA pixels [rgba], one byte a channel, as BC7 blocks. A
/// block holds 4 by 4 pixels, and a side that is no multiple of 4 repeats its
/// last pixel to fill the blocks. The call runs on [threads] threads, by
/// default one for each processor, and the calling isolate waits for them.
/// The number of threads does not change the result.
Uint8List encodeBc7(
  Uint8List rgba,
  int width,
  int height, {
  Bc7Quality quality = Bc7Quality.basic,
  int? threads,
}) {
  _check(width, height, rgba.length, width * height * 4, 'pixels');
  return _run(
    rgba,
    bc7Length(width, height),
    (from, to, length) => bc7Encode(
      from,
      rgba.length,
      width,
      height,
      quality.index,
      threads ?? Platform.numberOfProcessors,
      to,
      length,
    ),
  );
}

/// Decodes the BC7 [blocks] of an image of [width] by [height] pixels to
/// RGBA pixels, one byte a channel.
Uint8List decodeBc7(Uint8List blocks, int width, int height) {
  _check(width, height, blocks.length, bc7Length(width, height), 'blocks');
  return _run(
    blocks,
    width * height * 4,
    (from, to, length) =>
        bc7Decode(from, blocks.length, width, height, to, length),
  );
}

void _check(int width, int height, int length, int expected, String what) {
  if (width <= 0 || height <= 0 || length != expected) {
    throw ArgumentError(
      'The $what of ${width}x$height take $expected bytes, not $length',
    );
  }
}

Uint8List _run(
  Uint8List input,
  int length,
  int Function(NativeBytes from, NativeBytes to, int length) call,
) {
  final from = malloc<ffi.Uint8>(input.length);
  final to = malloc<ffi.Uint8>(length);
  try {
    from.asTypedList(input.length).setAll(0, input);
    if (call(from, to, length) != 1) throw StateError('BC7 failed');
    return Uint8List.fromList(to.asTypedList(length));
  } finally {
    malloc
      ..free(from)
      ..free(to);
  }
}
