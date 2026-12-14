import 'package:flutter_test/flutter_test.dart';
// The ranges and places are the renderer's own, not part of the package's
// API.
// ignore: implementation_imports
import 'package:prismarine_render/src/changed_ranges.dart';
// ignore: implementation_imports
import 'package:prismarine_render/src/row_space.dart';

/// The ranges that a copy filled at prepare [filled] takes.
List<(int, int)> since(ChangedRanges r, int filled) => [
  for (var i = 0; i < r.count; i++)
    if (r.at(i) > filled) (r.from(i), r.to(i)),
];

void main() {
  test('a copy takes the ranges of the prepares since it was filled', () {
    final r = ChangedRanges()
      ..begin(1)
      ..add(0, 16)
      ..add(16, 32)
      ..add(64, 80)
      ..begin(2)
      ..add(100, 116);
    expect(since(r, 0), [(0, 32), (64, 80), (100, 116)]);
    expect(since(r, 1), [(100, 116)]);
    expect(r.whole(r.epoch, 1), isFalse);
  });

  test('a copy older than the history or a reset takes the whole table', () {
    final r = ChangedRanges(history: 2)
      ..begin(1)
      ..add(0, 16)
      ..begin(2)
      ..begin(3)
      ..begin(4);
    expect(r.count, 0);
    expect(r.whole(r.epoch, 2), isFalse);
    expect(r.whole(r.epoch, 1), isTrue);
    expect(r.whole(r.epoch, -1), isTrue);
    final epoch = r.epoch;
    r.reset();
    expect(r.whole(epoch, 4), isTrue);
  });

  test('a prepare past its limit keeps one range over all its bytes', () {
    final r = ChangedRanges(limit: 2)
      ..begin(1)
      ..add(0, 16)
      ..add(32, 48)
      ..add(96, 112)
      ..add(200, 216);
    expect(since(r, 0), [(0, 216)]);
  });

  test('a place let go is given to the next row of its size', () {
    final s = RowSpace();
    final a = s.take(32), b = s.take(16), c = s.take(2048);
    expect([a, b, c], [0, 32, 48]);
    s
      ..give(a, 32)
      ..give(c, 2048);
    expect(s.take(16), 2096);
    expect(s.take(32), a);
    expect(s.take(2048), c);
    expect(s.take(32), 2112);
    s.clear();
    expect(s.take(16), 0);
  });
}
