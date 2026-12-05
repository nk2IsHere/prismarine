// The bindings of a draw of nothing that makes pipeline states ahead on
// Vulkan (runner_warm.dart). Vulkan checks the descriptors of every draw,
// also of a draw of nothing. Each input that a stage of the draw declares
// gets a small kept stand-in of its kind. Blocks, storage, texel and vertex
// buffers get zeros. A texture gets a 4 × 4 texture of the declared type, or
// a depth texture for a depth target.
part of 'frame_runner.dart';

/// The stand-ins of the draws of nothing on Vulkan.
final class _WarmStandIns {
  /// The bytes of the zero buffer, the largest uniform block that Vulkan
  /// guarantees.
  static const zeroBytes = 65536;

  gpu.DeviceBuffer? _zeros;
  final _zeroViews = <int, gpu.BufferView>{};
  final _depths = <String, gpu.Texture>{};

  /// The number of draws that declare an input without a stand-in, such as a
  /// cube texture. Their first frame makes their states.
  int unbound = 0;
}

extension _RunnerWarmBinds on FrameRunner {
  // alloc-cold: while a scene is predicted, not in a steady frame.
  /// Binds a stand-in to every input that the stages of [d] declare, in
  /// pulled form with [pulledForm], after the bindings of the draw before
  /// are cleared. Returns false when an input has no stand-in. The draw is
  /// then not recorded.
  bool _warmBinds(
    gpu.RenderPass pass,
    DrawPlan d,
    _DrawSetup setup,
    bool pulledForm,
  ) {
    final p = pulled;
    final String vertex;
    final String? pixel;
    final ShaderRecord? Function(String) record;
    if (pulledForm && p != null) {
      vertex = _pulledVertexOf(p, d);
      pixel = _pulledPixelOf(p, d);
      record = p.shaders.shaderRecord;
    } else {
      vertex = d.vertex;
      pixel = d.pixel;
      record = assets.shaderRecord;
    }
    final vi = record(vertex);
    final pi = pixel == null ? null : record(pixel);
    if (vi == null || (pixel != null && pi == null)) return false;
    pass.clearBindings();
    if (!_warmStage(pass, setup.vs, vi, d.vertexResources)) return false;
    // A draw without a pixel program binds nothing to the depth-only stage.
    final fs = setup.fs;
    if (pi != null && fs != null) {
      if (!_warmStage(pass, fs, pi, d.pixelResources)) return false;
    }
    // A draw without vertex buffers binds one, unread. The engine binds the
    // buffers of each draw, and a bind of none after a draw with some is not
    // valid on Vulkan.
    final g = d.geometry;
    final buffers = switch (g) {
      DrawMeshGeometry() when !pulledForm =>
        setup.slots.length + g.streams.length,
      _ => 1,
    };
    final zeros = _warmZeros(_WarmStandIns.zeroBytes);
    for (var k = 0; k < buffers || k == 0; k++) {
      pass.bindVertexBuffer(zeros, slot: k);
    }
    return true;
  }

  // alloc-cold: while a scene is predicted.
  /// Binds stand-ins to the blocks, storage buffers, textures and samplers
  /// of [info] with [shader]. [res] gives the targets that the stage reads.
  bool _warmStage(
    gpu.RenderPass pass,
    gpu.Shader shader,
    ShaderRecord info,
    StageResources res,
  ) {
    for (final b in info.blocks) {
      pass.bindUniform(
        _uniformSlot(shader, b.name),
        _warmZeros(b.rows < 1 ? 16 : b.rows * 16),
      );
    }
    for (final MapEntry(key: name, value: kind) in info.storage.entries) {
      if (kind != 'buffer') return false;
      pass.bindStorageBuffer(
        _bufferSlot(shader, name),
        _warmZeros(_WarmStandIns.zeroBytes),
      );
    }
    for (final t in info.textures) {
      if (t.type == 'textureBuffer' || t.type == 'utextureBuffer') {
        pass.bindTexelBuffer(
          _texelSlot(shader, t.name),
          _warmZeros(16),
          _formatOf(
            t.type == 'utextureBuffer'
                ? 'R32G32B32A32_UINT'
                : 'R32G32B32A32_FLOAT',
          ),
        );
        continue;
      }
      final texture = _warmTexture(t.type, res.textures[t.name]);
      if (texture == null) return false;
      pass.bindSeparateTexture(_textureSlot(shader, t.name), texture);
    }
    for (final (slot, compare) in info.samplers) {
      pass.bindSeparateSampler(
        _samplerSlot(shader, slot),
        _sampler(compare ? defaultCompareSampler : defaultSampler),
      );
    }
    return true;
  }

  // alloc-cold: once per type and depth format.
  /// Returns the stand-in for a texture of the shader type [type] that the
  /// plan fills with [ref], or null for a type without one. A target of a
  /// depth format gets a depth texture of that format, as Vulkan allows a
  /// depth comparison only on depth formats.
  gpu.Texture? _warmTexture(String type, TextureRef? ref) {
    final unsigned = type.startsWith('u');
    final array = switch (unsigned ? type.substring(1) : type) {
      'texture2D' || 'texture3D' => false,
      'texture2DArray' => true,
      _ => null,
    };
    if (array == null) return null;
    if (!unsigned && type != 'texture3D' && ref is TargetTexture) {
      if (_specs[ref.target] case final spec?) {
        final f = pixelFormat(spec.format);
        if (isDepth(f)) return _warmDepth(f, array: array);
      }
    }
    return _texture(null, type);
  }

  // alloc-cold: once per depth format and type.
  /// Returns a 4 × 4 depth texture of [f], cleared once by a pass of its own
  /// that leaves it in the layout of a sampled texture.
  gpu.Texture _warmDepth(gpu.PixelFormat f, {required bool array}) {
    final s = _warm.standIns;
    return s._depths['${f.index}|$array'] ??= () {
      final t = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        4,
        4,
        format: f,
        textureType: array
            ? gpu.TextureType.texture2DArray
            : gpu.TextureType.texture2D,
      );
      final cb = gpu.gpuContext.createCommandBuffer();
      cb.createRenderPass(
        gpu.RenderTarget(
          depthStencilAttachment: gpu.DepthStencilAttachment(
            texture: t,
            depthClearValue: 1,
            depthStoreAction: gpu.StoreAction.store,
            stencilStoreAction: gpu.StoreAction.store,
          ),
        ),
      );
      gpuSubmitted();
      cb.submit();
      return t;
    }();
  }

  // alloc-cold: once per length.
  /// Returns a view of the first [bytes] of the kept buffer of zeros.
  gpu.BufferView _warmZeros(int bytes) {
    final s = _warm.standIns;
    return s._zeroViews[bytes] ??= () {
      final zeros = s._zeros ??= gpu.gpuContext.createDeviceBufferWithCopy(
        ByteData(_WarmStandIns.zeroBytes),
      );
      return gpu.BufferView(
        zeros,
        offsetInBytes: 0,
        lengthInBytes: bytes.clamp(16, _WarmStandIns.zeroBytes),
      );
    }();
  }
}
