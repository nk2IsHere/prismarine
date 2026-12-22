import 'dart:typed_data';

import 'package:vector_math/vector_math_64.dart';

/// The bytes of the `Indirect` block of the shaders in the std140 layout,
/// written in place. Offsets count floats.
class IndirectBlock {
  /// Two matrices and 8 vectors.
  static const floatCount = 32 + 8 * 4;

  final bytes = Uint8List(floatCount * 4);
  late final _f = bytes.buffer.asFloat32List();

  /// Offsets of the rows that the builder writes.
  static const inverseViewProjection = 0,
      previousViewProjection = 16,
      view = 32,
      switches = 36,
      skyParams = 40,
      aoParams = 44,
      ssrParams = 48,
      misc = 52,
      cameraForward = 56;

  void matrix(int at, Matrix4 m) {
    final s = m.storage;
    for (var i = 0; i < 16; i++) {
      _f[at + i] = s[i];
    }
  }

  void floats(int at, double x, double y, double z, double w) {
    _f[at] = x;
    _f[at + 1] = y;
    _f[at + 2] = z;
    _f[at + 3] = w;
  }
}
