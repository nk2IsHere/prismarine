/// The picture of the newest submitted frame that the GPU finished.
///
/// Vulkan orders the fence of a submission only after the work of that
/// submission, not after the work submitted before it, so with two frames on
/// the GPU the later frame's completion can come first. A completion older
/// than the picture already taken leaves it, as the screen would otherwise
/// go back to an earlier frame's picture for a frame.
final class PresentOrder<T extends Object> {
  int _submitted = 0, _taken = 0;

  /// The picture of the newest finished frame, null before the first.
  T? latest;

  /// The number of the next submitted frame, counting from 1.
  int submit() => ++_submitted;

  /// Takes [picture] of the frame numbered [frame] when it is newer than
  /// [latest]'s frame.
  void finished(int frame, T picture) {
    if (frame <= _taken) return;
    _taken = frame;
    latest = picture;
  }
}
