// Makes the new draws of a frame ready ahead of their record. [prepare]
// takes the potential draws of a frame. [prepareSome] takes the draws of a
// background warm-up a few at a time.
part of 'frame_runner.dart';

extension RunnerPrepare on FrameRunner {
  /// Makes the needs of [draws] ready before a frame records them, with the
  /// libraries of their shaders, pipelines, meshes and textures. The frame
  /// that first records one, such as a cut, then does not stall on them. A
  /// draw that the assets cannot feed is left to the frame, which reports
  /// the problem. With [stepMs] the work goes in steps of about that many
  /// ms of this isolate's time, each ended by a return to the event loop,
  /// so that the frames of other views on this isolate, such as a menu over
  /// a scene being made ready, are not held. [lastPrepareMs] counts the
  /// steps' own time.
  Future<void> prepare(List<DrawPlan> draws, {double? stepMs}) async {
    if (draws.isEmpty) {
      lastPrepareMs = lastPrepareLoadMs = lastPreparePipelineMs = 0;
      lastPrepareLayoutMs = lastPrepareFailedMs = lastPrepareTextureMs = 0;
      lastPrepareErrors = 0;
      return;
    }
    final sw = Stopwatch()..start();
    final loads0 = assets.loadMs;
    await assets.loadShaders({
      for (final d in draws)
        if (_bundled(d)) ...[
          _formOf(d.vertex, d),
          d.pixel == null ? _depthOnly(d) : _formOf(d.pixel!, d),
        ],
    });
    final pipelines0 = _pipelineMs;
    final layouts0 = _layoutMs, failed0 = _failedPipelineMs;
    var textureUs = 0, errors = 0, waitedUs = 0;
    final stepUs = stepMs == null ? null : (stepMs * 1000).round();
    var stepFrom = sw.elapsedMicroseconds;
    assets.phase = 'prepare';
    for (final d in draws) {
      final (us, ok, _) = _prepareOne(d, sw);
      textureUs += us;
      if (!ok) errors++;
      if (stepUs != null && sw.elapsedMicroseconds - stepFrom >= stepUs) {
        // A record that runs meanwhile loads as a record.
        assets.phase = 'record';
        final at = sw.elapsedMicroseconds;
        await Future<void>.delayed(Duration.zero);
        waitedUs += sw.elapsedMicroseconds - at;
        stepFrom = sw.elapsedMicroseconds;
        assets.phase = 'prepare';
      }
    }
    assets.phase = 'record';
    lastPrepareErrors = errors;
    lastPrepareMs = (sw.elapsedMicroseconds - waitedUs) / 1000;
    lastPrepareLoadMs = assets.loadMs - loads0;
    lastPreparePipelineMs = _pipelineMs - pipelines0;
    lastPrepareLayoutMs = _layoutMs - layouts0;
    lastPrepareFailedMs = _failedPipelineMs - failed0;
    lastPrepareTextureMs = textureUs / 1000;
  }

  bool _bundled(DrawPlan d) {
    bool bundled(String id) => assets.shaderRecord(id)?.shard != null;
    return bundled(d.vertex) && bundled(d.pixel ?? _depthOnly(d));
  }

  /// Makes the pipeline, mesh and textures of [d] ready once its shader
  /// libraries are loaded. Returns the texture time in microseconds of [sw],
  /// true when the assets could feed it and its setup when made.
  (int, bool, _DrawSetup?) _prepareOne(DrawPlan d, Stopwatch sw) {
    final from = sw.elapsedMicroseconds;
    if (!_bundled(d)) {
      // Such a draw has a pulled form alone, which reads these files.
      for (final t in _replacedOf(d)) {
        _texture(t, 'texture2D');
      }
      return (sw.elapsedMicroseconds - from, true, null);
    }
    try {
      final vs = assets.shader(_formOf(d.vertex, d));
      final fs = d.pixel == null ? null : assets.shader(_formOf(d.pixel!, d));
      final setup = _drawWith(
        null,
        d,
        _host ??= UniformRing(),
        vs,
        fs,
        d.geometry,
      );
      final at = sw.elapsedMicroseconds;
      for (final (id, res) in [
        (d.vertex, d.vertexResources),
        (d.pixel, d.pixelResources),
      ]) {
        if (id == null) continue;
        for (final t in assets.shaderRecord(id)!.textures) {
          if (res.textures[t.name] case final FileTexture f) {
            _texture(f, t.type);
          }
        }
      }
      final us = sw.elapsedMicroseconds;
      if (us - from > slowLoadMs * 1000) {
        assets.onSlow?.call(
          'draw ${d.label}',
          (us - from) / 1000,
          0,
          assets.phase,
        );
      }
      return (us - at, true, setup);
    } on StateError {
      return (0, false, null);
    } on Exception {
      return (0, false, null);
    }
  }

  /// Runs [prepare] on the first of [draws] until [budgetMs] has passed, at
  /// least on one. A scene added in the background is made ready a little
  /// each frame. Returns the number of draws taken.
  ///
  /// [tag] is the scene, not open yet, that [draws] are for
  /// (RenderAssets.tag). Its loads alone can be forgotten. [owner] is the
  /// open scene that the draws are for (RenderAssets.warmFor). Their loads
  /// belong to that scene too.
  Future<int> prepareSome(
    List<DrawPlan> draws,
    double budgetMs, {
    String? tag,
    String? owner,
  }) async {
    final sw = Stopwatch()..start();
    var n = 0;
    while (n < draws.length) {
      final d = draws[n++];
      if (_bundled(d)) {
        await assets.loadShaders([d.vertex, d.pixel ?? _depthOnly(d)]);
      }
      await _replacedAhead(d, budgetMs);
      // Set around the synchronous part only. The record of a frame runs
      // between the awaits.
      assets
        ..tag = tag
        ..warmFor = owner
        ..phase = 'warm';
      _warm.pulledScene = tag ?? owner;
      try {
        final (_, _, setup) = _prepareOne(d, sw);
        // The first-frame work of the draw follows the warm-up (warmSome),
        // newest first. The scene listed last is the one coming.
        _warm.queue.addFirst((d, setup, tag ?? owner));
      } finally {
        assets
          ..tag = null
          ..warmFor = null
          ..phase = 'record';
        _warm.pulledScene = null;
      }
      if (sw.elapsedMicroseconds >= budgetMs * 1000) break;
    }
    return n;
  }
}
