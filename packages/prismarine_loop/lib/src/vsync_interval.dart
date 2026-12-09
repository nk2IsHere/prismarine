/// The interval of the engine's vsync, measured from the start times of its
/// frames. The engine's frames can come at another rate than the refresh rate
/// that the display reports. The Linux embedder of an engine without a vsync
/// of its own paces its frames by a 60 Hz timer on a 120 Hz monitor. A
/// headless compositor reports no display at all.
///
/// The start times of frames lie on the grid of the vsync. A slow frame skips
/// whole intervals and never shortens one. The interval is the time of the
/// gaps of one window over the vsync intervals that they span, counted from
/// its shortest gap. A gap that lies more than a tenth of an interval off the
/// grid does not count.
class VsyncInterval {
  /// The measured interval in microseconds, 0 before the first window ends.
  double measuredUs = 0;

  /// The gaps of one measurement.
  static const window = 120;

  // Two frames less than this apart came from one vsync.
  static const _shortestUs = 2000;

  int _lastUs = -1, _count = 0;
  final _gaps = List<int>.filled(window, 0);

  /// Adds the start time of a frame in microseconds, on the clock of the
  /// engine's frame time stamps.
  void add(int frameUs) {
    final last = _lastUs;
    _lastUs = frameUs;
    if (last < 0) return;
    final gap = frameUs - last;
    if (gap < _shortestUs) return;
    _gaps[_count++] = gap;
    if (_count < window) return;
    _count = 0;
    var shortest = _gaps[0];
    for (final g in _gaps) {
      if (g < shortest) shortest = g;
    }
    var sum = 0, n = 0;
    for (final g in _gaps) {
      final frames = (g / shortest).round();
      if ((g - frames * shortest).abs() * 10 <= shortest) {
        sum += g;
        n += frames;
      }
    }
    measuredUs = sum / n;
  }

  /// Returns the frame interval in seconds. It is [displaySeconds], the
  /// interval of the display's refresh rate, unless the measured interval
  /// differs from it by more than a quarter. A rate under 24 Hz is unknown.
  /// The interval is 1/60 s while neither is known.
  double intervalSeconds(double displaySeconds) {
    final m = measuredUs / 1e6;
    final known = displaySeconds > 0 && displaySeconds <= 1 / 24;
    if (m <= 0) return known ? displaySeconds : 1 / 60;
    if (!known) return m;
    final off = (m - displaySeconds).abs();
    return off * 4 > displaySeconds ? m : displaySeconds;
  }
}
