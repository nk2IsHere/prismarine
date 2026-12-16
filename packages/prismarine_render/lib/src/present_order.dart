/// The picture that `FrameRunner.takePicture` gives a screen frame.
enum PictureChoice {
  /// Each finished picture in turn. Of two pictures that finished since the
  /// last screen frame the older one shows and the newer one waits for the
  /// next. No picture is skipped, and a picture shows a screen frame later at
  /// times.
  inTurn,

  /// The newest finished picture. A picture that finishes just after a
  /// screen frame starts is skipped when the next one finishes before the
  /// next screen frame starts.
  newest,
}

/// The presentation copies of a runner by slot. [next] gives the slot that
/// the next frame writes and [latest] the slot of the newest finished frame.
///
/// Vulkan may complete a later frame before an earlier one. An older
/// completion leaves [latest] as it is.
///
/// The engine's raster thread reads a copy that screen frame `s` painted
/// until screen frame `s + 2` starts [flutter shell/common/animator.cc, a
/// pipeline of two layer trees]. [next] gives no copy that the screen still
/// reads, no copy of an unfinished frame, not [latest] and not the copy that
/// [take] keeps for the next screen frame.
final class PresentOrder {
  /// The most copies. With every copy in use the next frame writes the copy
  /// with the oldest frame.
  static const maxCopies = 8;

  /// The screen frames after the one that paints a copy during which it is
  /// still read.
  static const screenDepth = 2;

  int _submitted = 0, _taken = 0, _screen = 0;

  /// The slot of the newest finished frame's picture, -1 before the first.
  int latest = -1;

  /// The slot of a finished picture that [take] gives to the next screen
  /// frame, older than [latest] and not painted yet, else -1.
  int _kept = -1;

  /// The frame of the picture that [take] gave last, and whether the last
  /// call took the pictures in turn. A caller that paints [latest] keeps no
  /// older picture.
  int _painted = 0;
  bool _taking = false;

  /// The number of slots made.
  int get length => _frameOf.length;

  // Per slot the frame that wrote it last, whether that frame finished and
  // the screen frame from which it is no longer painted.
  final _frameOf = <int>[];
  final _done = <bool>[];
  final _heldUntil = <int>[];

  /// Returns the free slot with the oldest frame, or [length] for a new slot.
  /// A free slot has a finished frame, is not [latest] and is no longer
  /// painted.
  int next() {
    var best = -1;
    for (var k = 0; k < _frameOf.length; k++) {
      if (!_free(k)) continue;
      if (best < 0 || _frameOf[k] < _frameOf[best]) best = k;
    }
    if (best >= 0) return best;
    if (_frameOf.length < maxCopies) return _frameOf.length;
    var oldest = 0;
    for (var k = 1; k < _frameOf.length; k++) {
      if (_frameOf[k] < _frameOf[oldest]) oldest = k;
    }
    return oldest;
  }

  bool _free(int k) =>
      _done[k] && k != latest && k != _kept && _screen >= _heldUntil[k];

  /// Numbers the next frame, counting from 1, which writes [slot], a slot
  /// from [next].
  int submit(int slot) {
    final frame = ++_submitted;
    if (slot == _frameOf.length) {
      // alloc-cold: a new copy, at most maxCopies
      _frameOf.add(frame);
      _done.add(false);
      _heldUntil.add(0);
    } else {
      _frameOf[slot] = frame;
      _done[slot] = false;
    }
    return frame;
  }

  /// Marks the frame numbered [frame] in [slot] as finished. Its slot
  /// becomes [latest] when it [shows] and is newer than the frame of
  /// [latest]. A frame that failed on the GPU shows nothing.
  void finished(int frame, int slot, {bool shows = true}) {
    if (_frameOf[slot] == frame) _done[slot] = true;
    if (!shows || frame <= _taken) return;
    // The picture before it waits for [take] while no screen frame painted
    // it. An older waiting picture is given up.
    _kept = _taking && latest >= 0 && _frameOf[latest] > _painted ? latest : -1;
    _taken = frame;
    latest = slot;
  }

  /// Returns the slot of the picture for the next screen frame, -1 before
  /// the first. [PictureChoice.inTurn] gives the older of the two newest
  /// pictures that no screen frame took, else the newest. A picture that
  /// finishes just after a screen frame starts, followed by one that
  /// finishes just before the next, then shows in turn, where the newest
  /// alone would skip the first. [PictureChoice.newest] gives [latest].
  int take([PictureChoice choice = PictureChoice.inTurn]) {
    _taking = choice == PictureChoice.inTurn;
    final k = _taking && _kept >= 0 ? _kept : latest;
    _kept = -1;
    if (k >= 0 && _frameOf[k] > _painted) _painted = _frameOf[k];
    return k;
  }

  /// A screen frame starts that paints the copy in [slot], or none for -1.
  void shown(int slot) {
    _screen++;
    if (slot >= 0 && slot < _heldUntil.length) {
      _heldUntil[slot] = _screen + screenDepth;
    }
  }
}
