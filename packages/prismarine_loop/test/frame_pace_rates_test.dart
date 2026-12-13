import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';

/// Late steps per second of one scene at 4K on an RTX 4060 Ti at 120 Hz, by
/// divisor, from run traces of a game. A second at 120 has about 100 steps, at
/// 60 has 60, at 40 has 40 and at 30 has 30. The scene steps late more often at
/// 30 than at 40 in its heavier views. Its GPU took 12 to 13 ms at 40 and 15 to
/// 20 ms at 30.
const scene = <int, List<int>>{
  1: [8, 8, 10, 12, 15, 18, 24, 21, 22, 22, 20, 22, 22, 23, 23, 22, 23, 24],
  2: [5, 2, 10, 1, 2, 3, 3, 3, 0, 1, 0],
  3: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 2, 1, 12],
  4: [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 2, 2, 2, 0, 2, 4, 1, 0, 0, //
    0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 3, 0, 0, 0, 0, 1, 2, 0, 1, 0, 2, 0, 2, 1,
    1, 0, 0, 0, 0, 1, 1, 0, 3, 2, 3, 0, 2, 1, 1, 0, 1, 0, 0, 0, 3, 2, 2, 1,
    0, 0, 0, 2, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 3, 0, 0, 1, 1, 0, 0, 0,
    0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 7, 4, 4, 2, 1, 0, 0, 0, 2, 1, 1, 3,
  ],
};

/// The heavier views of the same scene at 40 and at 30, one step in 60 late
/// at 40 and one in nine at 30.
const heavierViews = <int, List<int>>{
  1: [8, 8, 10, 12, 15, 18, 24, 21, 22, 22, 20, 22, 22, 23, 23, 22, 23, 24],
  2: [5, 2, 10, 1, 2, 3, 3, 3, 0, 1, 0],
  3: [1, 0, 0, 0, 0, 1, 0, 2, 3, 2, 0, 2, 0, 0, 0, 2, 0, 0, 1, 2, 0, 0, 0, 2],
  4: [
    0, 0, 3, 0, 0, 0, 0, 2, 6, 7, 7, 5, 1, 2, 2, 0, 3, 0, 7, 12, 9, 12, 6, 0, //
    1, 0, 1, 0, 1, 4, 2, 1, 1, 2, 2, 5, 2, 2, 7, 16, 12, 6, 6, 14, 14, 13, 9,
    8, 10, 1, 4, 2, 1, 1, 0, 1, 2, 0, 0, 10, 16, 15, 9, 7, 6, 4, 2, 6, 3, 1,
  ],
};

/// The display time spent at each divisor and the late steps of a play.
class Play {
  int now = 0, shown = 0, late = 0, steps = 0;
  final at = List<int>.filled(5, 0);
  int second = -1, inSecond = 0, busyUntil = 0;

  double share(int divisor) => at[divisor] / at.fold(0, (a, b) => a + b);
}

/// Plays [seconds] of 120 Hz display frames. Each second of the play takes
/// the count of [lates] for that second at the divisor in use, the lists
/// repeated, and spreads that many late steps over the second. A late step takes one display frame more than the
/// divisor. Every step gets its picture.
void play(FramePace p, Map<int, List<int>> lates, double seconds, Play s) {
  const frame = 8333;
  final end = s.now + (seconds * 1e6).round();
  while (s.now < end) {
    s.now += frame;
    if (s.now < s.busyUntil) continue;
    final step = p.begin(s.now);
    if (step < 0) continue;
    final d = p.divisor;
    if (s.now ~/ 1000000 != s.second) {
      s.second = s.now ~/ 1000000;
      s.inSecond = 0;
    }
    final list = lates[d]!;
    final k = list[s.second % list.length], n = 120 ~/ d;
    final i = s.inSecond++;
    final late = i < n && (i + 1) * k ~/ n > i * k ~/ n;
    if (late) {
      s.busyUntil = s.now + d * frame + 1;
      s.late++;
    }
    s.steps++;
    s.at[d] += step;
    s.shown++;
    p.end(
      s.now + 1000,
      presented: true,
      shown: s.shown,
      simMs: 4,
      uiMs: 3,
      buildMs: 5,
      gpuMs: switch (d) {
        1 => 8,
        2 => 11,
        3 => i % 5 == 0 ? 18 : 13,
        _ => 17,
      },
    );
  }
}

void main() {
  FramePace pace(int divisor) => FramePace()
    ..intervalUs = 8333
    ..divisor = divisor;

  test('a scene that holds a third of 120 Hz settles there from the '
      'quarter rate', () {
    final p = pace(4), s = Play();
    play(p, scene, 10, s);
    expect(p.divisor, 3, reason: 'late steps at 30 do not keep 30');
    play(p, scene, 600, s);
    expect(s.share(3), greaterThan(0.8));
    expect(s.share(1), lessThan(0.02));
  });

  test('a scene late more often at 30 than at 40 stays at 40', () {
    final p = pace(4), s = Play();
    play(p, heavierViews, 600, s);
    expect(s.share(3), greaterThan(0.75));
    expect(s.share(4), lessThan(0.15));
    expect(s.share(1), lessThan(0.02));
  });

  test('one step in five late at 120 Hz goes down in two seconds and stays '
      'down', () {
    final p = pace(1), s = Play();
    play(p, scene, 3, s);
    expect(p.divisor, greaterThan(1));
    play(p, scene, 300, s);
    expect(s.share(1), lessThan(0.02));
    expect(s.late / s.steps, lessThan(0.03));
  });

  test('a try of a faster rate is judged against the slower one', () {
    // Two late steps a second at 40 and at 30. The faster rate is no worse.
    final p = pace(4), s = Play();
    final even = {
      1: [20],
      2: [10],
      3: [2],
      4: [2],
    };
    play(p, even, 60, s);
    expect(p.divisor, 3);
    expect(s.share(3), greaterThan(0.8));
    // The same two late steps at 40 against none at 30 do not hold 40.
    final q = pace(4), t = Play();
    play(
      q,
      {
        ...even,
        4: const [0],
      },
      60,
      t,
    );
    expect(q.divisor, 4);
    expect(t.share(4), greaterThan(0.8));
  });

  test('a single late step in a second at 30 does not hold off a try', () {
    final p = pace(4), s = Play();
    play(
      p,
      {
        ...scene,
        3: const [0],
        4: const [1, 0, 1, 1, 0, 1, 1, 1],
      },
      8,
      s,
    );
    expect(p.divisor, 3);
    final t = Play()
      ..now = s.now
      ..shown = s.shown;
    play(
      p,
      {
        ...scene,
        3: const [0],
      },
      60,
      t,
    );
    expect(t.share(3), greaterThan(0.8));
    expect(t.share(4), lessThan(0.05));
  });
}
