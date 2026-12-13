part of 'frame_runner.dart';

/// A program that draws the present target into the presentation copy in
/// place of a copy of its texels, such as an output pass that maps the
/// picture for a display of a high dynamic range.
///
/// The vertex stage [vertex] covers the target with three vertices from the
/// vertex index and reads no buffers. The pixel stage [pixel] samples the
/// texture `source` through the sampler `s0`, the present target, and reads the uniform block [block]
/// from [values]. The copy has the format [format].
final class PresentProgram {
  PresentProgram({
    required this.vertex,
    required this.pixel,
    required this.block,
    required this.values,
    this.format = 'R16G16B16A16_FLOAT',
  });

  final String vertex, pixel, block, format;

  /// The bytes of [block], read when a frame records. The caller may change
  /// them between frames.
  final Uint8List values;
}

/// The copies of the present target that a frame ends with, by slot.
extension _RunnerPresent on FrameRunner {
  /// Records the end of a frame into the next presentation copy of [t]: a
  /// copy of its texels, or a draw of [program]. Returns the copy.
  gpu.Texture _present(
    gpu.CommandBuffer cb,
    gpu.Texture t,
    UniformRing host,
    PresentProgram? program,
  ) {
    if (program == null) {
      final copy = _presentCopy(t, t.format);
      cb.copyTextureToTexture(
        gpu.TextureRegion(t),
        gpu.TextureDestinationRegion(copy),
      );
      return copy;
    }
    final copy = _presentCopy(t, pixelFormat(program.format));
    final vs = assets.shader(program.vertex);
    final fs = assets.shader(program.pixel);
    final pipeline = _presentPipeline(vs, fs);
    final pass = cb.createRenderPass(_presentTarget(copy));
    pass
      ..bindPipeline(pipeline)
      ..setCullMode(gpu.CullMode.none)
      ..bindSeparateTexture(fs.getSeparateTextureSlot('source'), t)
      ..bindSeparateSampler(fs.getSeparateSamplerSlot('s0'), _presentSampler)
      ..bindUniform(
        fs.getUniformSlot(program.block),
        host.emplace(program.values),
      )
      ..draw(3);
    return copy;
  }

  gpu.RenderPipeline _presentPipeline(gpu.Shader vs, gpu.Shader fs) {
    final had = _presentPipelineMade;
    if (had != null && identical(had.$1, vs) && identical(had.$2, fs)) {
      return had.$3;
    }
    return _newPresentPipeline(vs, fs);
  }

  // alloc-cold: a present program's first frame
  gpu.RenderPipeline _newPresentPipeline(gpu.Shader vs, gpu.Shader fs) {
    final made = gpu.gpuContext.createRenderPipeline(vs, fs);
    _presentPipelineMade = (vs, fs, made);
    return made;
  }

  /// Returns the render target of the presentation copy [copy], made once
  /// per copy.
  gpu.RenderTarget _presentTarget(gpu.Texture copy) {
    final k = _presented.indexOf(copy);
    if (k < _presentTargets.length && identical(_presentTargets[k].$1, copy)) {
      return _presentTargets[k].$2;
    }
    return _newPresentTarget(k, copy);
  }

  // alloc-cold: a new presentation copy
  gpu.RenderTarget _newPresentTarget(int k, gpu.Texture copy) {
    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: copy, loadAction: gpu.LoadAction.dontCare),
    );
    while (_presentTargets.length <= k) {
      _presentTargets.add((copy, target));
    }
    _presentTargets[k] = (copy, target);
    return target;
  }

  /// The copy that this frame writes, in the slot that [PresentOrder.next]
  /// gives, which [_presentSlot] then holds.
  gpu.Texture _presentCopy(gpu.Texture t, gpu.PixelFormat format) {
    final k = _presentSlot = _presentOrder.next();
    if (k < _presented.length) {
      final had = _presented[k];
      if (had.width == t.width &&
          had.height == t.height &&
          had.format == format) {
        return had;
      }
    }
    // alloc-cold: a presentation copy of a new size or format
    final copy = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      t.width,
      t.height,
      format: format,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    if (k < _presented.length) {
      _presented[k] = copy;
    } else {
      _presented.add(copy);
    }
    return copy;
  }
}

/// The present program's stages and pipeline, made at its first frame.
(gpu.Shader, gpu.Shader, gpu.RenderPipeline)? _presentPipelineMade;

/// The render target of each presentation copy, by the copy's turn.
final _presentTargets = <(gpu.Texture, gpu.RenderTarget)>[];

/// The copy has the size of the present target and is read texel for texel.
final _presentSampler = sampler(
  const SamplerState(minLinear: false, magLinear: false),
);
