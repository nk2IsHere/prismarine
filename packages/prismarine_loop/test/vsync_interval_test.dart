import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';

/// Adds [n] frames from [fromUs], each [periodNs] apart on the grid, with
/// every [skipEvery]-th frame a whole interval late.
int _frames(VsyncInterval v, int fromUs, int n, int periodNs, int skipEvery) {
  var ns = fromUs * 1000;
  for (var i = 0; i < n; i++) {
    ns += periodNs * (skipEvery > 0 && i % skipEvery == 0 ? 2 : 1);
    v.add(ns ~/ 1000);
  }
  return ns ~/ 1000;
}

void main() {
  test('a 60 Hz engine on a 120 Hz display gives 1/60 s', () {
    final v = VsyncInterval();
    expect(v.intervalSeconds(1 / 120), 1 / 120);
    _frames(v, 0, VsyncInterval.window + 1, 16666667, 5);
    expect(v.intervalSeconds(1 / 120), closeTo(1 / 60, 2e-8));
  });

  test('a display that reports no rate takes the measured one', () {
    final v = VsyncInterval();
    expect(v.intervalSeconds(0), 1 / 60);
    _frames(v, 0, VsyncInterval.window + 1, 8333333, 0);
    expect(v.intervalSeconds(0), closeTo(1 / 120, 2e-8));
  });

  test('slow frames on a matching engine keep the display rate', () {
    final v = VsyncInterval();
    _frames(v, 0, VsyncInterval.window + 1, 8333333, 2);
    expect(v.intervalSeconds(1 / 120), 1 / 120);
    expect(v.intervalSeconds(1 / 119.88), 1 / 119.88);
  });

  test('two frames of one vsync do not count', () {
    final v = VsyncInterval();
    var us = 0;
    for (var i = 0; i <= VsyncInterval.window; i++) {
      us += 16667;
      v.add(us);
      v.add(us + 500);
    }
    expect(v.measuredUs, greaterThan(16000));
  });

  // A run on a 120 Hz display had one gap of 6.25 ms in a
  // window of 120 frames, which made the interval 6.23 ms before.
  test('one frame off the grid keeps the interval', () {
    final v = VsyncInterval();
    final at = _frames(v, 0, VsyncInterval.window ~/ 2, 8333333, 3);
    v.add(at + 6250);
    _frames(v, at + 6250 + 2083, VsyncInterval.window ~/ 2, 8333333, 3);
    expect(v.measuredUs, closeTo(8333, 2));
    expect(v.intervalSeconds(1 / 120), 1 / 120);
  });

  test('a gap of a quarter interval does not make a grid', () {
    final v = VsyncInterval();
    final at = _frames(v, 0, VsyncInterval.window ~/ 2, 8333333, 3);
    v.add(at + 2083);
    _frames(v, at + 8333, VsyncInterval.window ~/ 2, 8333333, 3);
    expect(v.measuredUs, closeTo(8333, 2));
  });

  test('a window without a grid keeps the interval measured before', () {
    final v = VsyncInterval();
    var us = _frames(v, 0, VsyncInterval.window + 1, 8333333, 0);
    for (var i = 0; i < VsyncInterval.window; i++) {
      us += 2100 + (i * 7919) % 30000;
      v.add(us);
    }
    expect(v.measuredUs, closeTo(8333, 2));
  });

  test('a measured interval shorter than the display one does not count', () {
    final v = VsyncInterval();
    _frames(v, 0, VsyncInterval.window + 1, 5555556, 0);
    expect(v.intervalSeconds(1 / 120), 1 / 120);
  });
}
