import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

/// A pool of [n] vertices whose stream `P` holds each vertex's number as a
/// float and whose indices are [indices].
PoolParts _pool(int n, List<int> indices) => (
  indices: Uint32List.fromList(indices).buffer.asUint8List(),
  streams: {
    'P': Float32List.fromList([
      for (var i = 0; i < n; i++) i.toDouble(),
    ]).buffer.asUint8List(),
  },
);

/// The vertex numbers that a batch at [first] of [count] indices with base
/// [base] reads in [parts].
List<int> _read(PoolParts parts, int first, int count, int base) {
  final idx = parts.indices.buffer.asUint32List(parts.indices.offsetInBytes);
  final p = parts.streams['P']!.buffer.asFloat32List();
  return [
    for (var i = first; i < first + count; i++)
      p[(base + idx[i]) & 0xffffffff].toInt(),
  ];
}

void main() {
  test('keeps only the ranges that batches read, in order', () {
    // Two primitives, each with a copy of a mesh's 10 vertices, read
    // vertices 2..4 and 6..7 of their copies.
    final parts = _pool(20, [2, 3, 4, 6, 7, 6]);
    final batches = Int64List.fromList([0, 3, 0, 3, 3, 10]);
    final before = [_read(parts, 0, 3, 0), _read(parts, 3, 3, 10)];
    final c = compactPoolParts(parts, 20, batches);
    expect(c.parts.streams['P']!.length, 5 * 4);
    final b0 = c.bases[0]!, b1 = c.bases[10]!;
    expect([_read(c.parts, 0, 3, b0), _read(c.parts, 3, 3, b1)], before);
    expect(identical(c.parts.indices, parts.indices), isTrue);
  });

  test('a pool whose vertices are all read stays as it is', () {
    final parts = _pool(4, [0, 1, 2, 1, 2, 3]);
    final c = compactPoolParts(parts, 4, Int64List.fromList([0, 6, 0]));
    expect(identical(c.parts, parts), isTrue);
    expect(c.bases, isEmpty);
  });

  test('batches of one base share its range', () {
    final parts = _pool(12, [1, 2, 3, 5]);
    final batches = Int64List.fromList([0, 2, 4, 2, 2, 4]);
    final c = compactPoolParts(parts, 12, batches);
    expect(c.parts.streams['P']!.length, 5 * 4);
    expect(_read(c.parts, 0, 2, c.bases[4]!), [5, 6]);
    expect(_read(c.parts, 2, 2, c.bases[4]!), [7, 9]);
  });
}
