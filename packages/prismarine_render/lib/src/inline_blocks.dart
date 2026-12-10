import 'dart:typed_data';

/// The buffers that a runner made for inline byte blocks, one per bytes
/// object. A buffer holds the bytes that its block had when the buffer was
/// made.
final class InlineBlocks<B> {
  InlineBlocks(this._release);
  final void Function(B buffer) _release;

  /// The buffers by their block.
  final byBlock = Map<Uint8List, B>.identity();

  final _retired = <B>[];
  final _retiredIn = <int>[];
  int _run = 0;

  // The walk of a run's blocks, torn off once so that a run makes no closure.
  late final _forgetOne = _forget;

  /// Begins run [run] of a plan with the role blocks [frameBlocks]. Unless
  /// the plan has [FramePlan.fixedBlocks], the buffers of its role blocks
  /// are made again at their next bind, from the bytes that the blocks hold
  /// now. An old buffer is released three runs later, after the runs in
  /// flight that bound it.
  void begin(
    int run,
    Map<Uint8List, Uint8List> frameBlocks, {
    required bool fixedBlocks,
  }) {
    _run = run;
    var kept = 0;
    for (var i = 0; i < _retired.length; i++) {
      if (_retiredIn[i] <= run - 3) {
        _release(_retired[i]);
        continue;
      }
      _retired[kept] = _retired[i];
      _retiredIn[kept++] = _retiredIn[i];
    }
    _retired.length = kept;
    _retiredIn.length = kept;
    if (!fixedBlocks) frameBlocks.forEach(_forgetOne);
  }

  void _forget(Uint8List _, Uint8List bytes) {
    final had = byBlock.remove(bytes);
    if (had == null) return;
    // alloc: a role block bound by its identity in the last runs
    _retired.add(had);
    _retiredIn.add(_run);
  }
}
