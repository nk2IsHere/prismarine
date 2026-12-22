import 'dart:typed_data';

import 'package:prismarine_bc7/prismarine_bc7.dart';
import 'package:test/test.dart';

Uint8List _picture(int width, int height) => Uint8List.fromList([
  for (var y = 0; y < height; y++)
    for (var x = 0; x < width; x++) ...[x * 6, y * 6, 90, 255 - x * 4],
]);

void main() {
  test('a smooth picture comes back near its pixels', () {
    for (final quality in Bc7Quality.values) {
      final rgba = _picture(32, 20);
      final blocks = encodeBc7(rgba, 32, 20, quality: quality, threads: 2);
      expect(blocks.length, 8 * 5 * 16);
      final back = decodeBc7(blocks, 32, 20);
      for (var i = 0; i < rgba.length; i++) {
        expect((back[i] - rgba[i]).abs(), lessThanOrEqualTo(12));
      }
    }
  });

  test('the small levels of a chain take one block each', () {
    for (final (w, h) in [(1, 1), (2, 1), (4, 2)]) {
      expect(encodeBc7(_picture(w, h), w, h), hasLength(16));
    }
  });

  test('a wrong length is refused', () {
    expect(() => encodeBc7(Uint8List(3), 1, 1), throwsArgumentError);
    expect(() => decodeBc7(Uint8List(16), 8, 8), throwsArgumentError);
  });
}
