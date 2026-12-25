import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';

/// Runs [seconds] of display frames of [frame] µs, 120 Hz by default. A step
/// takes [stepFrames] display frames when the pace allows fewer. Every
/// [dropEvery]-th step gets no picture, and every [lateEvery]-th step takes
/// two display frames at least. The stages take [stageMs], and the GPU
/// [slowGpuMs] on every [slowEvery]-th step. Steps that are not [presented]
/// owe no picture and get none.
({int now, int shown}) _run(
  FramePace p, {
  required int from,
  required int shown,
  required double seconds,
  int stepFrames = 1,
  int dropEvery = 0,
  int lateEvery = 0,
  double stageMs = 4,
  bool presented = true,
  int frame = 8333,
  int slowEvery = 0,
  double slowGpuMs = 0,
}) {
  var now = from, steps = 0, busyUntil = from;
  final end = from + (seconds * 1e6).round();
  while (now < end) {
    now += frame;
    if (now < busyUntil) continue;
    if (p.begin(now) < 0) continue;
    steps++;
    final frames = lateEvery > 0 && steps % lateEvery == 0 && stepFrames < 2
        ? 2
        : stepFrames;
    busyUntil = now + (frames - 1) * frame + 1;
    if (presented && (dropEvery == 0 || steps % dropEvery != 0)) shown++;
    p.end(
      now + 1000,
      presented: presented,
      shown: shown,
      simMs: stageMs,
      uiMs: stageMs,
      buildMs: stageMs,
      gpuMs: slowEvery > 0 && steps % slowEvery == 0 ? slowGpuMs : stageMs,
    );
  }
  return (now: now, shown: shown);
}

void main() {
  FramePace pace() => FramePace()..intervalUs = 8333;

  test('a scene that holds the display rate stays on it', () {
    final p = pace();
    _run(p, from: 0, shown: 0, seconds: 10);
    expect(p.divisor, 1);
    expect(p.downs, 0);
  });

  test('nineteen pictures in twenty still count as the display rate', () {
    final p = pace();
    _run(p, from: 0, shown: 0, seconds: 10, dropEvery: 20, stageMs: 9);
    expect(p.divisor, 1);
  });

  test('four pictures in five take the pace down', () {
    final p = pace();
    _run(p, from: 0, shown: 0, seconds: 3, dropEvery: 5, stageMs: 4);
    expect(p.divisor, 2);
  });

  test('one late step in ten at 120 Hz takes the pace down for good', () {
    // A camera pan at 4K on an RTX 4060 Ti: the GPU fits 8.3 ms
    // on most steps but not all, and every missed display frame jolts the
    // camera's pan. At pace 2 the same GPU time is on time.
    final p = pace();
    var s = _run(p, from: 0, shown: 0, seconds: 3, lateEvery: 10, stageMs: 4);
    expect(p.divisor, 2);
    // The GPU's 8 ms fill the faster interval: no try for eight windows.
    s = _run(
      p,
      from: s.now,
      shown: s.shown,
      seconds: 6,
      slowEvery: 1,
      slowGpuMs: 8,
    );
    expect(p.divisor, 2);
    expect(p.ups, 0);
  });

  test('a GPU with headroom in the faster interval tries it soon', () {
    final p = pace();
    final s = _run(p, from: 0, shown: 0, seconds: 3, lateEvery: 10, stageMs: 4);
    expect(p.divisor, 2);
    _run(
      p,
      from: s.now,
      shown: s.shown,
      seconds: 3,
      slowEvery: 1,
      slowGpuMs: 6.5,
    );
    expect(p.ups, 1);
  });

  test('late steps take the pace down and the slower pace steps evenly', () {
    final p = pace();
    // Every step takes two display frames and every step is late at pace 1.
    final a = _run(
      p,
      from: 0,
      shown: 0,
      seconds: 3,
      stepFrames: 2,
      stageMs: 14,
    );
    expect(p.divisor, 2);
    expect(p.downs, 1);
    // At pace 2 the steps are on time. A try of the display rate goes back
    // at its first window.
    _run(
      p,
      from: a.now,
      shown: a.shown,
      seconds: 10,
      stepFrames: 2,
      stageMs: 14,
    );
    expect(p.divisor, 2);
    expect(p.ups, 1);
    expect(p.downs, 2);
  });

  test('too few pictures take the pace down after two windows', () {
    final p = pace();
    final a = _run(
      p,
      from: 0,
      shown: 0,
      seconds: 1.5,
      dropEvery: 6,
      stageMs: 4,
    );
    expect(p.divisor, 1, reason: 'one bad window is not enough');
    _run(
      p,
      from: a.now,
      shown: a.shown,
      seconds: 1.5,
      dropEvery: 6,
      stageMs: 4,
    );
    expect(p.divisor, 2);
  });

  test('a lighter scene takes the pace back up', () {
    final p = pace();
    final a = _run(
      p,
      from: 0,
      shown: 0,
      seconds: 3,
      stepFrames: 2,
      stageMs: 14,
    );
    expect(p.divisor, 2);
    _run(p, from: a.now, shown: a.shown, seconds: 4, stageMs: 4);
    expect(p.divisor, 1);
    expect(p.ups, 1);
  });

  test('stages that do not fit the faster rate wait longer for a try', () {
    int upAfter(double stageMs) {
      final p = pace();
      var s = (now: 0, shown: 0);
      while (p.divisor == 1) {
        s = _run(
          p,
          from: s.now,
          shown: s.shown,
          seconds: 0.1,
          stepFrames: 2,
          stageMs: stageMs,
        );
      }
      for (var w = 1; w <= 150; w++) {
        s = _run(
          p,
          from: s.now,
          shown: s.shown,
          seconds: 0.1,
          stageMs: stageMs,
        );
        if (p.divisor == 1) return w;
      }
      return -1;
    }

    // The simulation, the build and the record take 6.5 ms each and 19.5 ms
    // in a row, over the chain's limit.
    final slow = upAfter(6.5), fit = upAfter(4);
    // In tenths of a second: two windows, or eight.
    expect(fit, inInclusiveRange(11, 30));
    expect(slow, inInclusiveRange(fit + 50, 100));
  });

  test('one late second of stages that fit is the end of a load', () {
    final p = pace();
    var s = _run(p, from: 0, shown: 0, seconds: 3.2);
    s = _run(p, from: s.now, shown: s.shown, seconds: 0.9, lateEvery: 5);
    _run(p, from: s.now, shown: s.shown, seconds: 4);
    expect(p.downs, 0);
  });

  test('the pace goes straight to the fastest rate that the stages fit', () {
    final p = pace();
    var s = (now: 0, shown: 0);
    while (p.divisor < 4) {
      s = _run(
        p,
        from: s.now,
        shown: s.shown,
        seconds: 0.5,
        stepFrames: 5,
        stageMs: 40,
      );
    }
    // 7 ms fit two display frames and not one.
    s = _run(p, from: s.now, shown: s.shown, seconds: 3.2, stageMs: 7.5);
    expect(p.divisor, 2);
    expect(p.ups, 1);
    _run(p, from: s.now, shown: s.shown, seconds: 3.2, stageMs: 2);
    expect(p.divisor, 1);
  });

  test('a rate that does not hold is tried again after longer waits', () {
    final p = pace();
    // The stages read as fitting, but at the display rate steps come late.
    var s = _run(p, from: 0, shown: 0, seconds: 3, stepFrames: 2, stageMs: 4);
    expect(p.divisor, 2);
    final tries = <int>[];
    var ups = 0;
    for (var i = 0; i < 400; i++) {
      s = _run(
        p,
        from: s.now,
        shown: s.shown,
        seconds: 0.25,
        stepFrames: 2,
        stageMs: 4,
      );
      if (p.ups != ups) {
        ups = p.ups;
        tries.add(s.now);
      }
    }
    expect(tries.length, greaterThan(2));
    final gaps = [
      for (var i = 1; i < tries.length; i++) tries[i] - tries[i - 1],
    ];
    expect(gaps.last, greaterThan(gaps.first));
  });

  test('ticks that start late still step whole, even display frames', () {
    final p = FramePace(fixed: 2)..intervalUs = 8333;
    const delays = [300, 5200, 400, 6100, 900, 300, 7000, 350, 2500, 4100];
    final steps = <int>[], at = <int>[];
    for (var frame = 0; frame < 400; frame++) {
      final now = frame * 8333 + delays[frame % delays.length];
      final step = p.begin(now);
      if (step < 0) continue;
      steps.add(step);
      at.add(frame);
    }
    expect(steps.skip(1).toSet(), {2 * 8333});
    expect(at.every((f) => f.isEven), isTrue);
    // At the rate of the display a tick that a busy isolate held back steps
    // its own frame. The tick after a missed frame steps two.
    final q = FramePace()..intervalUs = 8333;
    final got = <int>[];
    for (final (frame, delay) in [(0, 300), (1, 6000), (2, 400), (4, 500)]) {
      got.add(q.begin(frame * 8333 + delay));
    }
    expect(got, [0, 8333, 8333, 2 * 8333]);
  });

  test('a fixed pace never changes; loads and pauses decide nothing', () {
    final f = FramePace(fixed: 2)..intervalUs = 8333;
    _run(f, from: 0, shown: 0, seconds: 5, stepFrames: 3, stageMs: 30);
    expect(f.divisor, 2);
    final p = pace();
    // Steps 150 ms apart are hitches and not a rate.
    var now = 0;
    for (var i = 0; i < 100; i++) {
      now += 150000;
      p.begin(now);
      p.end(
        now,
        presented: false,
        shown: 0,
        simMs: 1,
        uiMs: 1,
        buildMs: 1,
        gpuMs: 1,
      );
    }
    expect(p.divisor, 1);
  });

  test('a long stretch that owes no pictures keeps the pace', () {
    final p = pace();
    var s = _run(p, from: 0, shown: 0, seconds: 40, stageMs: 6);
    expect(p.divisor, 1);
    // A pause menu over a hidden scene for 30 s: late steps, slow stages
    // and no pictures.
    s = _run(
      p,
      from: s.now,
      shown: s.shown,
      seconds: 30,
      stepFrames: 3,
      stageMs: 30,
      presented: false,
    );
    expect(p.divisor, 1);
    expect(p.downs, 0);
    _run(p, from: s.now, shown: s.shown, seconds: 10, stageMs: 6);
    expect(p.divisor, 1);
    expect(p.downs, 0);
  });

  /// Plays [seconds] at 60 Hz of a scene that holds the rate but does not
  /// fit it by the stage times: the GPU takes 22 ms on one step in five.
  ({int now, int shown}) holds(
    FramePace p,
    ({int now, int shown}) s,
    double seconds,
  ) => _run(
    p,
    from: s.now,
    shown: s.shown,
    seconds: seconds,
    frame: 16667,
    stageMs: 6,
    slowEvery: 5,
    slowGpuMs: 22,
  );

  /// Plays [seconds] at 60 Hz in which every step takes [stepFrames] display
  /// frames.
  ({int now, int shown}) slow(
    FramePace p,
    ({int now, int shown}) s,
    double seconds, {
    int stepFrames = 2,
    double stageMs = 6,
  }) => _run(
    p,
    from: s.now,
    shown: s.shown,
    seconds: seconds,
    stepFrames: stepFrames,
    frame: 16667,
    stageMs: stageMs,
  );

  test('a burst does not keep a slower rate', () {
    final p = FramePace()..intervalUs = 16667;
    var s = holds(p, (now: 0, shown: 0), 40);
    expect(p.divisor, 1);
    // A window drag: three seconds of late steps.
    s = slow(p, s, 3);
    expect(p.divisor, 2);
    // The GPU's 22 ms leave no headroom: eight windows before the try.
    s = holds(p, s, 10);
    expect(p.divisor, 1);
    expect(p.ups, 1);
    // Another burst soon after the try. The next try waits longer.
    s = slow(p, s, 3);
    expect(p.divisor, 2);
    s = holds(p, s, 10);
    expect(p.divisor, 2);
    holds(p, s, 10);
    expect(p.divisor, 1);
    expect(p.ups, 2);
  });

  test(
    'after a slow stretch of real frames fast frames bring the rate back',
    () {
      final p = FramePace()..intervalUs = 16667;
      var s = holds(p, (now: 0, shown: 0), 10);
      expect(p.divisor, 1);
      // A heavy shot for 40 s: every step takes three display frames, about
      // 20 steps a second, and its tries of faster rates fail.
      s = slow(p, s, 40, stepFrames: 3, stageMs: 12);
      expect(p.divisor, 3);
      expect(p.ups, greaterThan(1));
      // Fast frames again, with stage times that do not fit the display rate.
      final from = s.now;
      for (var i = 0; i < 30 && p.divisor > 1; i++) {
        s = holds(p, s, 1);
      }
      expect(p.divisor, 1);
      expect(s.now - from, lessThanOrEqualTo(15000000));
      holds(p, s, 60);
      expect(p.divisor, 1);
    },
  );

  test('a rate that no longer holds is tried less often', () {
    final p = FramePace()..intervalUs = 16667;
    var s = holds(p, (now: 0, shown: 0), 40);
    expect(p.divisor, 1);
    // From here on every step takes two display frames.
    final ups = <int>[];
    for (var i = 0; i < 300; i++) {
      s = slow(p, s, 1, stageMs: 22);
      ups.add(p.ups);
    }
    expect(p.divisor, 2);
    final tries = [
      for (var i = 1; i < ups.length; i++)
        if (ups[i] > ups[i - 1]) i,
    ];
    expect(tries.length, inInclusiveRange(5, 12));
    final gaps = [
      for (var i = 1; i < tries.length; i++) tries[i] - tries[i - 1],
    ];
    expect(gaps.last, greaterThanOrEqualTo(FramePace.maxWait));
  });

  test('a quarter rate of a 60 Hz display still decides', () {
    final p = FramePace()..intervalUs = 16667;
    final s = _run(
      p,
      from: 0,
      shown: 0,
      seconds: 6,
      stepFrames: 4,
      frame: 16667,
      stageMs: 60,
    );
    expect(p.divisor, 4);
    _run(p, from: s.now, shown: s.shown, seconds: 20, frame: 16667, stageMs: 4);
    expect(p.divisor, 1);
  });

  test('a step is its display frames in seconds, unrounded', () {
    final p = FramePace(fixed: 2)
      ..intervalUs = 8333
      ..intervalSeconds = 1 / 120;
    p.begin(0);
    // The ticks are a little late in their display frames.
    expect(p.begin(16900), 16666);
    expect(p.stepSeconds, 2 / 120);
    // Steps of exactly 1/60 s reach a key at 1/30 s in two frames, as a
    // fixed 1/60 s step does. Whole microseconds stop 0.7 µs short.
    var clock = 0.0;
    for (var i = 0; i < 2; i++) {
      clock = (clock + p.stepSeconds).toDouble();
    }
    expect(clock >= 1 / 30 - 1e-12, isTrue);
  });

  test('a new interval keeps the rate of the steps', () {
    final p = FramePace()
      ..intervalUs = 8333
      ..divisor = 2;
    p.setInterval(1 / 60);
    expect(p.intervalUs, 16667);
    expect(p.divisor, 1);
    p.setInterval(1 / 120);
    expect(p.divisor, 2);
    final fixed = FramePace(fixed: 2)..setInterval(1 / 60);
    expect(fixed.divisor, 2);
  });

  test('a fixed divisor set in play holds, and null gives the pick back', () {
    final p = pace();
    var s = _run(p, from: 0, shown: 0, seconds: 3);
    expect(p.divisor, 1);
    // A frame rate limit of 60 on a 120 Hz display.
    p.fixed = 2;
    expect(p.fixed, 2);
    expect(p.divisor, 2);
    s = _run(p, from: s.now, shown: s.shown, seconds: 10);
    expect(p.divisor, 2);
    expect(p.ups + p.downs, 0);
    // Even late steps do not move a fixed divisor.
    s = _run(p, from: s.now, shown: s.shown, seconds: 3, stepFrames: 3);
    expect(p.divisor, 2);
    // Auto again: the stages fit the display rate, a try after two windows.
    p.fixed = null;
    expect(p.fixed, isNull);
    _run(p, from: s.now, shown: s.shown, seconds: 4);
    expect(p.divisor, 1);
    expect(p.ups, 1);
    p.fixed = 9;
    expect(p.divisor, p.maxDivisor);
  });
}
