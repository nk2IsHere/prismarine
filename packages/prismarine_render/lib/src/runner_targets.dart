// The render targets of the plans of a runner, made again when their specs
// change.
part of 'frame_runner.dart';

extension _RunnerTargets on FrameRunner {
  void _ensureTargets(FramePlan plan) {
    // The same map as in the last run has nothing to make. The codec gives it
    // again while the targets hold.
    if (identical(plan.targets, _ensured)) return;
    _ensured = plan.targets;
    _makeTargets(plan);
  }

  // alloc-cold: a plan with another map of targets.
  /// Makes the targets of [plan] that are new or changed.
  void _makeTargets(FramePlan plan) {
    for (final name in plan.targets.keys) {
      final s = plan.targets[name]!;
      if (_namedAt[name] != _targetEpoch) _namedAt[name] = _targetEpoch;
      final had = _specs[name];
      if (had != null &&
          had.width == s.width &&
          had.height == s.height &&
          had.format == s.format &&
          had.layers == s.layers &&
          had.mips == s.mips &&
          had.samples == s.samples &&
          had.storage == s.storage &&
          had.volume == s.volume) {
        continue;
      }
      final f = pixelFormat(s.format);
      final old = targets[name];
      try {
        targets[name] = _create(s, f);
      } catch (e) {
        throw StateError(
          'target $name (${s.width}x${s.height} ${s.format}, ${s.layers} '
          'layers, ${s.mips} mips, ${s.samples} samples'
          '${s.storage ? ', storage' : ''}${s.volume ? ', 3D' : ''}): $e',
        );
      }
      _specs[name] = s;
      if (FrameRunner.firstUses) {
        warn?.call(
          'target made ${Timeline.now} $name ${s.width}x${s.height} '
          '${s.format} ${s.layers} layers ${s.mips} mips ${s.samples} samples',
        );
      }
      if (old != null) _releaseTarget(name, old);
      _texGen++;
    }
  }

  // alloc-cold: a target made again or dropped.
  /// Lets go at once of the texture [old] of target [name] and of its views.
  /// A texture's GPU memory has no external size, and a replaced target
  /// waited for a mark-sweep of the old space: on the RTX at 3840 x 2160 the
  /// targets of the view's sizes before its resize held 360 MB.
  void _releaseTarget(String name, gpu.Texture old) {
    _views.removeWhere((k, v) {
      if (!k.startsWith('$name|')) return false;
      if (!identical(v, old)) v.prismarineRelease();
      return true;
    });
    final twin = _srgbViews[name];
    if (twin != null && identical(twin.$1, old)) {
      _srgbViews.remove(name);
      twin.$2.prismarineRelease();
    }
    old.prismarineRelease();
  }

  gpu.Texture _create(TargetSpec s, gpu.PixelFormat f) =>
      gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        s.width,
        s.height,
        format: f,
        sampleCount: s.samples,
        textureType: s.samples > 1
            ? gpu.TextureType.texture2DMultisample
            : s.volume
            ? gpu.TextureType.texture3D
            : (s.layers > 1 ? gpu.TextureType.texture2DArray : null),
        layers: s.volume ? 1 : s.layers,
        depth: s.volume ? s.layers : 1,
        mipLevelCount: s.mips,
        enableShaderWriteUsage: s.storage,
        // Only compute writes a 3D texture.
        enableRenderTargetUsage: !s.volume,
      );
}
