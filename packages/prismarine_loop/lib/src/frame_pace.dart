/// Frame pacing. The game steps on every [divisor]-th display frame. A scene
/// that the machine cannot draw at the rate of the display then plays at an
/// even half, third or quarter of it, not at an uneven rate in between. A
/// display without variable refresh shows each picture for whole frames
/// only.
///
/// The pace decides once per [window] from the steps in it. It goes down a rate
/// when more than one step in 30 came late or fewer than nine in ten got a
/// picture: each late step of a smooth motion shows as a jolt. It tries the
/// faster rate after two windows that held when nineteen in twenty steps of
/// every stage took at most 0.85 of the faster interval. A rate that the stages
/// fill does not hold its steps, and each try of it shakes. Without that
/// headroom it tries after eight windows at the earliest, since stage times
/// measured at a slower rate can read longer than the same work at the faster
/// one. A try that does not hold goes back at its first bad window and doubles
/// the wait, up to [maxWait] windows. The wait starts over once a rate held for
/// 30 s or the stages got much lighter than before the last failed try. A slow
/// stretch, a pause, a window drag or a suspend then does not keep the slower
/// rate. A replay of recorded frames steps one recorded frame each tick and
/// leaves pacing off.
class FramePace {
  FramePace({this.enabled = true, int? fixed, this.maxDivisor = 4})
    : _fixed = fixed,
      divisor = fixed ?? 1;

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
    _badWindows = _fitWindows = 0;
    _upHold = _firstHold;
    _failLoadMs = 0;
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
  int _simOver = 0, _uiOver = 0, _buildOver = 0, _gpuOver = 0, _chainOver = 0;
  int _badWindows = 0, _fitWindows = 0;

  /// The number of windows that held before a try of the faster rate when
  /// the stages fit it. It doubles when the faster rate did not hold.
  int _upHold = _firstHold;
  int _upAtUs = -1;
  static const _firstHold = 2;

  /// The longest wait before a try, in windows.
  static const maxWait = 32;

  /// The windows since the last step up, and those of them in which a bad
  /// window ends the try at once.
  int _sinceUp = 0;
  static const _tryWindows = 3;

  /// A faster rate that held this long does not count as a failed try.
  static const _heldUs = 30000000;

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
    // The limits of the next faster rate. Every stage, the GPU too, must
    // leave headroom in its interval: a stage that fills it misses a display
    // frame whenever it runs a little long. The plan of a step is built after
    // its simulation tick and recorded on the UI isolate while the next tick
    // waits for the simulation. That tick is late unless the three stages
    // together fit well inside two intervals.
    final faster = (divisor > 1 ? divisor - 1 : 1) * intervalUs / 1000;
    final limit = _headroom * faster;
    if (simMs > limit) _simOver++;
    if (uiMs > limit) _uiOver++;
    if (buildMs > limit) _buildOver++;
    if (gpuMs > limit) _gpuOver++;
    if (simMs + buildMs + uiMs > 1.6 * faster) _chainOver++;
  }

  /// The share of the faster interval that a stage may take for a try.
  static const _headroom = 0.85;

  void _open(int nowUs, int shown) {
    _windowStartUs = nowUs;
    _shownAtStart = shown;
    _steps = _late = _frames = 0;
    _loadMs = 0;
    _simOver = _uiOver = _buildOver = _gpuOver = _chainOver = 0;
  }

  bool _decide(int nowUs, int pictures) {
    // A window of loads, holds or a pause does not measure the rate. The
    // steps that count must cover half of the window's display frames, which
    // a quarter rate of a 60 Hz display does with 15 steps.
    if (_steps < 8 || 2 * _frames * intervalUs < window) return false;
    if (_upAtUs >= 0 && nowUs - _upAtUs > _heldUs) {
      _upAtUs = -1;
      _upHold = _firstHold;
    }
    final load = _loadMs / _steps;
    _sinceUp++;
    // A late step in 30 is four a second at 120 Hz. A camera pan at 4K on an
    // RTX 4060 Ti with one step in ten late shook, while a scene that holds
    // 120 on an M2 Pro is late about once in 160 steps.
    final bad = 30 * _late > _steps || 10 * pictures < 9 * _steps;
    final veryBad = 8 * _late > _steps || 4 * pictures < 3 * _steps;
    if (bad) {
      _fitWindows = 0;
      _badWindows++;
      // A try goes back at a bad window among its first ones.
      final trying = _upAtUs >= 0 && _sinceUp <= _tryWindows;
      if (divisor < maxDivisor && (veryBad || trying || _badWindows >= 2)) {
        divisor++;
        downs++;
        _badWindows = 0;
        if (_upAtUs >= 0) {
          _upAtUs = -1;
          _upHold = _upHold * 2 > maxWait ? maxWait : _upHold * 2;
          _failLoadMs = _tryLoadMs;
        }
        return true;
      }
      return false;
    }
    _badWindows = 0;
    // Stages much lighter than before the last failed try start the waits
    // over. The scene that did not hold the faster rate has passed.
    if (_failLoadMs > 0 && load < 0.6 * _failLoadMs) {
      _failLoadMs = 0;
      _upHold = _firstHold;
    }
    if (divisor == 1) {
      _fitWindows = 0;
      return false;
    }
    final most = _steps ~/ 20;
    final stagesFit =
        _simOver <= most &&
        _uiOver <= most &&
        _buildOver <= most &&
        _gpuOver <= most &&
        _chainOver <= most;
    final wait = stagesFit
        ? _upHold
        : (_upHold * 4 > maxWait ? maxWait : _upHold * 4);
    if (++_fitWindows < wait) return false;
    divisor--;
    ups++;
    _fitWindows = _sinceUp = 0;
    _tryLoadMs = load;
    _upAtUs = nowUs;
    return true;
  }

  /// The summary line of the run.
  String get summary => !enabled
      ? 'frame pacing: off'
      : 'frame pacing: every ${divisor == 1 ? '' : '$divisor. '}display '
            'frame at the end, $downs down, $ups up';
}
