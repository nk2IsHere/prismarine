import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math_64.dart';

/// The triangles of one material as the voxel copy of a scene takes them.
class GiMesh {
  GiMesh({
    required this.positions,
    required this.indices,
    this.normals,
    this.uvs,
    this.texture,
    List<double>? color,
    this.alphaCutoff = 0,
    this.doubleSided = false,
    this.emission,
  }) : color = color ?? const [1, 1, 1, 1];

  /// Three floats per vertex in world units, and the triangles.
  final Float32List positions;
  final Uint32List indices;

  /// The normal of each vertex, whose side is the front of a triangle, or
  /// null for counter-clockwise fronts.
  final Float32List? normals;

  /// Two floats per vertex for [texture], or null.
  final Float32List? uvs;
  final GiTexture? texture;

  /// The factor of the texture in linear light with its alpha.
  final List<double> color;

  /// The alpha under which a texel is a hole, 0 for none.
  final double alphaCutoff;
  final bool doubleSided;

  /// Returns the emission of a texel of the linear colour [r], [g], [b] as a
  /// factor of that colour, up to 16. Null for a surface that emits nothing.
  final double Function(double r, double g, double b)? emission;

  /// Moves [lo] and [hi] to hold the vertices.
  void bounds(Vector3 lo, Vector3 hi) {
    final p = Vector3.zero();
    for (var i = 0; i + 2 < positions.length; i += 3) {
      p.setValues(positions[i], positions[i + 1], positions[i + 2]);
      Vector3.min(lo, p, lo);
      Vector3.max(hi, p, hi);
    }
  }
}

/// A base colour texture at a small mip level, four floats per texel in
/// linear light with the alpha.
class GiTexture {
  GiTexture(this.width, this.height, this.rgba);

  /// Reads [bytes], four per texel with the colour in the sRGB encoding.
  factory GiTexture.srgb(int width, int height, Uint8List bytes) {
    final out = Float32List(width * height * 4);
    for (var i = 0; i < width * height; i++) {
      for (var c = 0; c < 3; c++) {
        out[i * 4 + c] = _linear[bytes[i * 4 + c]];
      }
      out[i * 4 + 3] = bytes[i * 4 + 3] / 255;
    }
    return GiTexture(width, height, out);
  }

  final int width, height;
  final Float32List rgba;

  /// The texel at [u], [v] with wrapping, its first channel at the index
  /// that it returns.
  int at(double u, double v) {
    var x = (u * width).floor() % width;
    var y = (v * height).floor() % height;
    if (x < 0) x += width;
    if (y < 0) y += height;
    return (x + y * width) * 4;
  }

  static final _linear = Float32List.fromList([
    for (var i = 0; i < 256; i++)
      i / 255 <= 0.04045
          ? i / 255 / 12.92
          : math.pow((i / 255 + 0.055) / 1.055, 2.4).toDouble(),
  ]);
}
