/// The presentation copies of a runner by slot. [next] gives the slot that
/// the next frame writes and [latest] the slot of the newest finished frame.
///
/// Vulkan may complete a later frame before an earlier one. An older
/// completion leaves [latest] as it is.
///
/// The engine's raster thread reads a copy that screen frame `s` painted
/// until screen frame `s + 2` starts [flutter shell/common/animator.cc, a
/// pipeline of two layer trees]. [next] gives no copy that the screen still
/// reads, no copy of an unfinished frame and not [latest].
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

  bool _free(int k) => _done[k] && k != latest && _screen >= _heldUntil[k];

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
    _taken = frame;
    latest = slot;
  }

  /// A screen frame starts that paints the copy in [slot], or none for -1.
  void shown(int slot) {
    _screen++;
    if (slot >= 0 && slot < _heldUntil.length) {
      _heldUntil[slot] = _screen + screenDepth;
    }
  }
}
