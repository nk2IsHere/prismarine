import 'dart:typed_data';

/// Frame pacing. The game steps on every [divisor]-th display frame. A scene
/// that the machine cannot draw at the rate of the display then plays at an
/// even half, third or quarter of it, not at an uneven rate in between.
///
/// The pace decides once per [window]. It goes down a rate when the rate adds
/// late steps or missing pictures over the next slower rate. After windows that
/// held it tries the fastest rate in whose interval the stages leave headroom,
/// or the next faster one after a longer wait. The slowest rate tries a faster
/// one past single late steps. `docs/areas/loop.md` gives the limits. A replay
/// of recorded frames steps one recorded frame each tick and leaves pacing off.
class FramePace {
  FramePace({this.enabled = true, int? fixed, this.maxDivisor = 4})
    : _fixed = fixed,
      divisor = fixed ?? 1,
      _holds = Int32List(maxDivisor + 1),
      _fits = Int32List(maxDivisor + 1),
      _rolls = Int32List((maxDivisor + 1) * _rollWindows * 3),
      _rollCount = Int32List(maxDivisor + 1),
      _rollNext = Int32List(maxDivisor + 1),
      _seenUs = List<int>.filled(maxDivisor + 1, -1) {
    _holds.fillRange(0, maxDivisor + 1, _firstHold);
  }

  /// False when every display frame steps.
  final bool enabled;

  /// The fixed divisor of `--pace=<n>` or of a player's frame rate limit.
  int? _fixed;
  final int maxDivisor;

  /// The number of display frames per game step.
  int divisor;

  /// The fixed divisor, or null while the pace picks it.
  int? get fixed => _fixed;

  /// Fixes the divisor at [n], from 1 to [maxDivisor], from the next step on.
  /// Null lets the pace pick it again, starting from the divisor in use with
  /// a fresh window and the shortest wait before a try.
  set fixed(int? n) {
    final f = n?.clamp(1, maxDivisor);
    if (f == _fixed) return;
    _fixed = f;
    if (f != null) divisor = f;
    _windowStartUs = _upAtUs = -1;
    _fitWindows = 0;
    _wasBad = false;
    _holds.fillRange(0, maxDivisor + 1, _firstHold);
    _failLoadMs = 0;
    _forget();
  }

  /// The frame interval of the display in microseconds.
  int intervalUs = 16667;

  /// The frame interval of the display in seconds, 1 / refresh rate without
  /// rounding. [stepSeconds] counts in it.
  double intervalSeconds = 1 / 60;

  /// The step of the last [begin] in seconds, its display frames times
  /// [intervalSeconds]. A clock must sum this value and not whole
  /// microseconds. Two 120 Hz frames are 16,666 µs and fall 0.67 µs short of
  /// a 60 Hz frame, which makes a key on the time of a frame come a frame
  /// late.
  double stepSeconds = 0;

  /// Sets [intervalUs] and [intervalSeconds] from an interval in seconds. A
  /// changed interval keeps the rate of the steps. The divisor scales by the
  /// ratio of the old interval to the new one, unless `--pace=<n>` fixed it.
  void setInterval(double seconds) {
    final us = (seconds * 1e6).round();
    if (us != intervalUs && _fixed == null) {
      divisor = (divisor * intervalUs / us).round().clamp(1, maxDivisor);
      _forget();
    }
    intervalUs = us;
    intervalSeconds = seconds;
  }

  /// The span of one decision in microseconds.
  static const window = 1000000;

  /// A gap this long is a load or a pause and not an effect of the rate.
  static const _hitchUs = 100000;

  /// The rate changes so far.
  int downs = 0, ups = 0;

  int _windowStartUs = -1;
  int _steps = 0, _late = 0, _frames = 0, _shownAtStart = 0;
  int _fitWindows = 0;

  /// The steps of the window whose stages leave headroom at each divisor.
  final Int32List _fits;

  /// Whether the window before was late although most of its steps fit.
  bool _wasBad = false;

  /// The number of windows that held before a try of each divisor when the
  /// stages fit it. It doubles when that rate did not hold.
  final Int32List _holds;
  int _upAtUs = -1;
  static const _firstHold = 2;

  /// The steps, late steps and missing pictures of the last [_rollWindows]
  /// windows of each divisor since the pace came to it, in a ring, and the
  /// time of the last one.
  final Int32List _rolls, _rollCount, _rollNext;
  final List<int> _seenUs;
  static const _rollWindows = 4;

  /// The windows of a slower rate older than this do not judge a faster one.
  static const _slowerUs = 60000000;

  /// The sums of [_sum].
  int _sumSteps = 0, _sumLate = 0, _sumMissing = 0;

  /// The longest wait before a try, in windows.
  static const maxWait = 32;

  /// The windows since the last step up, and those of them in which a bad
  /// window ends the try at once.
  int _sinceUp = 0;
  static const _tryWindows = 3;

  /// A faster rate that held this long does not count as a failed try.
  static const _heldUs = 10000000;

  /// The mean summed stage time of a step in the window, in ms, and that of
  /// the window before the last try and before the last failed one.
  double _loadMs = 0, _tryLoadMs = 0, _failLoadMs = 0;

  /// The display frames of the step that [begin] returned last.
  int _stepFrames = 0;

  /// Begins the display frame of the tick that starts at [nowUs]. Returns
  /// the game time that it steps in microseconds, or -1 when it steps nothing
  /// at this pace.
  ///
  /// A tick starts some milliseconds after its display frame and later when the
  /// UI isolate was busy. The distances of ticks are therefore uneven where
  /// those of the pictures are not. Steps are counted in display frames
  /// instead. A grid of frame starts follows the earliest ticks. A tick belongs
  /// to the frame of its start. A step is as long as the frames since the last
  /// step. The steps add up to the time of the clock.
  int begin(int nowUs) {
    final grid = _gridUs;
    if (grid < 0) {
      _gridUs = nowUs;
      return 0;
    }
    final frames = (nowUs - grid + intervalUs ~/ 10) ~/ intervalUs;
    if (frames < divisor) return -1;
    final stepUs = frames * intervalUs;
    stepSeconds = frames * intervalSeconds;
    _stepFrames = stepUs < _hitchUs ? frames : 0;
    // The start of the frame is the start of this tick when it came earlier
    // than the grid. Otherwise the grid moves a little toward the tick. A
    // display that runs slower than [intervalUs] then does not leave the grid
    // behind.
    final at = grid + stepUs, ahead = nowUs - at;
    _gridUs = ahead < 0 ? nowUs : at + (ahead < _leakUs ? ahead : _leakUs);
    return stepUs;
  }

  int _gridUs = -1;
  static const _leakUs = 20;

  /// Ends a step. [presented] is false for a step that owes no new picture,
  /// such as a held frame, a frame of a hidden scene or a frame of a window
  /// that is not on screen. Such a step and a step after a gap of a load or a
  /// pause measure nothing. [shown] counts the pictures so far. The stage
  /// times of the step in ms are the tick of the simulation, the work of the
  /// UI isolate with the record, the build of the plan and the time of the
  /// frame on the GPU. Decides at the end of a window and returns true when
  /// the divisor changed.
  bool end(
    int nowUs, {
    required bool presented,
    required int shown,
    required double simMs,
    required double uiMs,
    required double buildMs,
    required double gpuMs,
  }) {
    if (!enabled || _fixed != null) return false;
    if (_windowStartUs < 0) _open(nowUs, shown);
    final frames = _stepFrames;
    _stepFrames = 0;
    if (presented && frames > 0) _count(frames, simMs, uiMs, buildMs, gpuMs);
    if (nowUs - _windowStartUs < window) return false;
    final changed = _decide(nowUs, shown - _shownAtStart);
    _open(nowUs, shown);
    return changed;
  }

  void _count(
    int frames,
    double simMs,
    double uiMs,
    double buildMs,
    double gpuMs,
  ) {
    _steps++;
    _frames += frames;
    _loadMs += simMs + uiMs + buildMs + gpuMs;
    if (frames > divisor) _late++;
    // The rates that the step fits. Every stage, the GPU too, must leave
    // headroom in the interval: a stage that fills it misses a display frame
    // whenever it runs a little long. The plan of a step is built after its
    // simulation tick and recorded on the UI isolate while the next tick waits
    // for the simulation. That tick is late unless the three stages together fit
    // well inside two intervals.
    final chain = simMs + buildMs + uiMs;
    for (var d = maxDivisor; d > 0; d--) {
      final interval = d * intervalUs / 1000, limit = _headroom * interval;
      if (simMs > limit || uiMs > limit || buildMs > limit || gpuMs > limit) {
        break;
      }
      if (chain > 1.6 * interval) break;
      _fits[d]++;
    }
  }

  /// The share of an interval that a stage may take at its rate.
  static const _headroom = 0.85;

  void _open(int nowUs, int shown) {
    _windowStartUs = nowUs;
    _shownAtStart = shown;
    _steps = _late = _frames = 0;
    _loadMs = 0;
    _fits.fillRange(0, maxDivisor + 1, 0);
  }

  bool _decide(int nowUs, int pictures) {
    // A window of loads, holds or a pause does not measure the rate. The
    // steps that count must cover half of the window's display frames, which
    // a quarter rate of a 60 Hz display does with 15 steps.
    if (_steps < 8 || 2 * _frames * intervalUs < window) return false;
    final d = divisor;
    if (_upAtUs >= 0 && nowUs - _upAtUs > _heldUs) {
      _upAtUs = -1;
      _holds[d] = _firstHold;
    }
    final load = _loadMs / _steps;
    _sinceUp++;
    final missing = _steps - pictures;
    _record(d, missing, nowUs);
    var slowerLate = 0.0, slowerMissing = 0.0;
    if (d < maxDivisor &&
        _rollCount[d + 1] >= 3 &&
        nowUs - _seenUs[d + 1] <= _slowerUs) {
      // A burst of the slower rate does not lower the bar for the faster one.
      _sum(d + 1, withoutWorst: true);
      slowerLate = _sumLate / _sumSteps;
      slowerMissing = _sumMissing > 0 ? _sumMissing / _sumSteps : 0;
    }
    // A late step in 30 is four a second at 120 Hz. A camera pan at 4K on an
    // RTX 4060 Ti with one step in ten late shook, while a scene that holds
    // 120 on an M2 Pro is late about once in 160 steps.
    final trying = _upAtUs >= 0 && _sinceUp <= _tryWindows;
    var bad =
        _worse(_late, slowerLate, _steps, 8, 16) ||
        _worse(missing, slowerMissing, _steps, 4, 8);
    final sudden = bad;
    if (!bad &&
        d < maxDivisor &&
        (_worse(_late, slowerLate, _steps, 30, 60) ||
            _worse(missing, slowerMissing, _steps, 10, 20))) {
      // A try goes back at a bad window among its first ones. A rate that
      // held is judged over its last windows, which one late step more or
      // less does not swing.
      _sum(d);
      bad =
          trying ||
          _rollCount[d] >= 2 &&
              (_worse(_sumLate, slowerLate, _sumSteps, 30, 60) ||
                  _worse(_sumMissing, slowerMissing, _sumSteps, 10, 20));
    }
    if (bad) {
      _fitWindows = 0;
      if (d == maxDivisor) return false;
      // A few long steps among many that fit are the end of a load, such as that
      // of a scene that has just opened. A slower rate would not help them.
      if (sudden && !_wasBad && !trying && 4 * _fits[d] >= 3 * _steps) {
        _wasBad = true;
        return false;
      }
      _wasBad = false;
      divisor++;
      downs++;
      _clear(divisor);
      if (_upAtUs >= 0) {
        _upAtUs = -1;
        _holds[d] = _holds[d] * 2 > maxWait ? maxWait : _holds[d] * 2;
        _failLoadMs = _tryLoadMs;
      }
      return true;
    }
    _wasBad = false;
    // Stages much lighter than before the last failed try start the waits
    // over. The scene that did not hold the faster rate has passed.
    if (_failLoadMs > 0 && load < 0.6 * _failLoadMs) {
      _failLoadMs = 0;
      _holds.fillRange(0, maxDivisor + 1, _firstHold);
    }
    // A window with more than one late step in 30 or fewer than nine pictures
    // in ten does not count toward a try. At the slowest rate it does.
    if (d == 1 ||
        d < maxDivisor && (30 * _late > _steps || 10 * missing > _steps)) {
      _fitWindows = 0;
      return false;
    }
    _fitWindows++;
    final target = _targetFrom(d);
    if (target == d) return false;
    divisor = target;
    ups++;
    _fitWindows = _sinceUp = 0;
    _tryLoadMs = load;
    _upAtUs = nowUs;
    _clear(divisor);
    return true;
  }

  /// Returns the fastest divisor whose wait is over, or [d] when none is. One in
  /// 20 steps may be longer than a rate allows. The next faster rate gets a try
  /// without room for the stages too, after four times the wait.
  int _targetFrom(int d) {
    final most = _steps ~/ 20;
    for (var to = 1; to < d; to++) {
      final hold = _holds[to];
      final int wait;
      if (_steps - _fits[to] <= most) {
        wait = hold;
      } else if (to == d - 1) {
        wait = hold * 4 > maxWait ? maxWait : hold * 4;
      } else {
        continue;
      }
      if (_fitWindows >= wait) return to;
    }
    return d;
  }

  /// True when [n] of [count] is more than one in [whole] and more than the
  /// share [slower] of the next slower rate by one in [beyond].
  static bool _worse(int n, double slower, int count, int whole, int beyond) =>
      whole * n > count && beyond * (n - slower * count) > count;

  /// Adds the window that ends to the ring of divisor [d].
  void _record(int d, int missing, int nowUs) {
    final at = (d * _rollWindows + _rollNext[d]) * 3;
    _rolls[at] = _steps;
    _rolls[at + 1] = _late;
    _rolls[at + 2] = missing;
    _rollNext[d] = (_rollNext[d] + 1) % _rollWindows;
    if (_rollCount[d] < _rollWindows) _rollCount[d]++;
    _seenUs[d] = nowUs;
  }

  /// Sums the ring of divisor [d] into [_sumSteps], [_sumLate] and
  /// [_sumMissing]. With [withoutWorst] the window with the largest share of
  /// late steps and missing pictures is left out of a ring of two or more.
  void _sum(int d, {bool withoutWorst = false}) {
    final n = _rollCount[d];
    var worst = -1;
    if (withoutWorst && n >= 2) {
      var most = -1.0;
      for (var i = 0; i < n; i++) {
        final at = (d * _rollWindows + i) * 3;
        final share = (_rolls[at + 1] + _rolls[at + 2]) / _rolls[at];
        if (share > most) {
          most = share;
          worst = i;
        }
      }
    }
    _sumSteps = _sumLate = _sumMissing = 0;
    for (var i = 0; i < n; i++) {
      if (i == worst) continue;
      final at = (d * _rollWindows + i) * 3;
      _sumSteps += _rolls[at];
      _sumLate += _rolls[at + 1];
      _sumMissing += _rolls[at + 2];
    }
  }

  void _clear(int d) {
    _rollCount[d] = _rollNext[d] = 0;
    _seenUs[d] = -1;
  }

  void _forget() {
    for (var d = 0; d <= maxDivisor; d++) {
      _clear(d);
    }
  }

  /// The summary line of the run.
  String get summary => !enabled
      ? 'frame pacing: off'
      : 'frame pacing: every ${divisor == 1 ? '' : '$divisor. '}display '
            'frame at the end, $downs down, $ups up';
}
