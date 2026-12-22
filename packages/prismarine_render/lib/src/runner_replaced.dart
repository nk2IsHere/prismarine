// The textures that a host draws from files of its own in place of the
// cooked arrays ([Pulled.replaced]), loaded before the frame that draws
// them first.
part of 'frame_runner.dart';

extension _RunnerReplaced on FrameRunner {
  // alloc-cold: a draw's first load.
  /// The material textures of [d] that the host replaced and has a file
  /// for.
  Iterable<FileTexture> _replacedOf(DrawPlan d) sync* {
    final p = pulled;
    if (p == null || p.replaced.isEmpty) return;
    for (final MapEntry(:key, :value) in d.pixelResources.textures.entries) {
      if (value is FileTexture &&
          p.replaced.contains(value.stem) &&
          p.layout.isMaterialTexture(key) &&
          assets.hasTexture(value.stem)) {
        yield value;
      }
    }
  }

  // alloc-cold: a draw made ready ahead.
  /// Loads the replaced textures of [d] in steps of about [budgetMs], each
  /// ended by a return to the event loop.
  Future<void> _replacedAhead(DrawPlan d, double budgetMs) async {
    for (final t in _replacedOf(d)) {
      while (!await assets.textureSome(
        t.stem,
        srgb: t.srgb,
        budgetMs: budgetMs,
      )) {
        await Future<void>.delayed(Duration.zero);
      }
    }
  }
}
