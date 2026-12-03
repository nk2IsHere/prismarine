part of 'frame_runner.dart';

/// Receives the programs that one recorded draw of [pass] took. With
/// [pulled] they are the pulled forms of the cooked programs, else the
/// plan's own programs of [draw]. [refusal] is the reason that a draw of a
/// pulled pass has no pulled form, null in a pass that is not pulled.
typedef ProgramUse =
    void Function(
      String pass,
      DrawPlan draw,
      String vertex,
      String? pixel, {
      required bool pulled,
      String? refusal,
    });

extension _RunnerPrograms on FrameRunner {
  // alloc-cold: runs with FrameRunner.onProgram set only.
  /// Gives [use] the programs of each draw of [r] that the pass records.
  /// [prepared] is the pulled frame of the pass, null when it records every
  /// draw with its own programs.
  void _usePrograms(
    ProgramUse use,
    RenderPassPlan r,
    _PulledPrepared? prepared,
  ) {
    final cooked = pulled;
    final draws = r.allDraws;
    if (cooked == null || !cooked.pulls(r.name)) {
      for (var i = 0; i < draws.length; i++) {
        final d = draws[i];
        use(r.name, d, d.vertex, d.pixel, pulled: false);
      }
      return;
    }
    // The rows of a cascade pass without a pulled form are not drawn.
    final cascadeRows = prepared != null && r.rows?.bounds != null
        ? r.rows!.plans.length
        : 0;
    for (var i = 0; i < draws.length; i++) {
      final d = draws[i];
      final reason = _pulledOf(d).reason;
      if (prepared != null && reason == null) {
        final v = _pulledVertexOf(cooked, d), f = _pulledPixelOf(cooked, d);
        use(r.name, d, v, f, pulled: true);
      } else if (i >= cascadeRows) {
        // A pass whose draws made no bucket records them all.
        final why = reason ?? 'pass not pulled';
        use(r.name, d, d.vertex, d.pixel, pulled: false, refusal: why);
      }
    }
  }
}
