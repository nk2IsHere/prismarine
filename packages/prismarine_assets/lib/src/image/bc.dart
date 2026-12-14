import 'dart:typed_data';

int _expand5(int v) => (v << 3) | (v >> 2);
int _expand6(int v) => (v << 2) | (v >> 4);

void _endpoint(Uint8List pal, int at, int c) {
  pal[at] = _expand5((c >> 11) & 0x1f);
  pal[at + 1] = _expand6((c >> 5) & 0x3f);
  pal[at + 2] = _expand5(c & 0x1f);
  pal[at + 3] = 255;
}

/// Fills [pal] with the four RGBA colours of a block's endpoints [c0] and
/// [c1].
void _palette(Uint8List pal, int c0, int c1, {required bool forceFour}) {
  _endpoint(pal, 0, c0);
  _endpoint(pal, 4, c1);
  if (forceFour || c0 > c1) {
    for (var i = 0; i < 3; i++) {
      pal[8 + i] = (2 * pal[i] + pal[4 + i] + 1) ~/ 3;
      pal[12 + i] = (pal[i] + 2 * pal[4 + i] + 1) ~/ 3;
    }
    pal[11] = 255;
    pal[15] = 255;
  } else {
    for (var i = 0; i < 3; i++) {
      pal[8 + i] = (pal[i] + pal[4 + i] + 1) ~/ 2;
      pal[12 + i] = 0;
    }
    pal[11] = 255;
    pal[15] = 0;
  }
}

void _colorBlock(
  ByteData bd,
  int at,
  Uint8List out,
  Uint8List pal,
  int w,
  int h,
  int bx,
  int by, {
  required bool bc3,
}) {
  final c0 = bd.getUint16(at, Endian.little),
      c1 = bd.getUint16(at + 2, Endian.little);
  final idx = bd.getUint32(at + 4, Endian.little);
  _palette(pal, c0, c1, forceFour: bc3);
  for (var p = 0; p < 16; p++) {
    final x = bx * 4 + (p & 3), y = by * 4 + (p >> 2);
    if (x >= w || y >= h) continue;
    final c = ((idx >> (2 * p)) & 3) * 4;
    final o = (y * w + x) * 4;
    out[o] = pal[c];
    out[o + 1] = pal[c + 1];
    out[o + 2] = pal[c + 2];
    if (!bc3) out[o + 3] = pal[c + 3];
  }
}

/// Decodes the BC1 [blocks] of an image of [width] by [height] to RGBA8.
/// Pixels of a partial block outside the image are dropped.
Uint8List decodeBc1(Uint8List blocks, int width, int height) {
  final bw = (width + 3) ~/ 4, bh = (height + 3) ~/ 4;
  if (blocks.length < bw * bh * 8) throw ArgumentError('BC1 data too short');
  final out = Uint8List(width * height * 4), pal = Uint8List(16);
  final bd = ByteData.sublistView(blocks);
  for (var by = 0; by < bh; by++) {
    for (var bx = 0; bx < bw; bx++) {
      _colorBlock(
        bd,
        (by * bw + bx) * 8,
        out,
        pal,
        width,
        height,
        bx,
        by,
        bc3: false,
      );
    }
  }
  return out;
}

/// Decodes the BC3 [blocks] of an image of [width] by [height] to RGBA8.
Uint8List decodeBc3(Uint8List blocks, int width, int height) {
  final bw = (width + 3) ~/ 4, bh = (height + 3) ~/ 4;
  if (blocks.length < bw * bh * 16) throw ArgumentError('BC3 data too short');
  final out = Uint8List(width * height * 4), pal = Uint8List(16);
  final alphas = Uint8List(8);
  final bd = ByteData.sublistView(blocks);
  for (var by = 0; by < bh; by++) {
    for (var bx = 0; bx < bw; bx++) {
      final at = (by * bw + bx) * 16;
      final a0 = blocks[at], a1 = blocks[at + 1];
      var bits = 0;
      for (var i = 0; i < 6; i++) {
        bits |= blocks[at + 2 + i] << (8 * i);
      }
      alphas
        ..[0] = a0
        ..[1] = a1;
      if (a0 > a1) {
        for (var i = 1; i < 7; i++) {
          alphas[i + 1] = ((7 - i) * a0 + i * a1 + 3) ~/ 7;
        }
      } else {
        for (var i = 1; i < 5; i++) {
          alphas[i + 1] = ((5 - i) * a0 + i * a1 + 2) ~/ 5;
        }
        alphas
          ..[6] = 0
          ..[7] = 255;
      }
      _colorBlock(bd, at + 8, out, pal, width, height, bx, by, bc3: true);
      for (var p = 0; p < 16; p++) {
        final x = bx * 4 + (p & 3), y = by * 4 + (p >> 2);
        if (x >= width || y >= height) continue;
        out[(y * width + x) * 4 + 3] = alphas[(bits >> (3 * p)) & 7];
      }
    }
  }
  return out;
}
