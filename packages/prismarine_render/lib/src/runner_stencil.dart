part of 'frame_runner.dart';

// alloc-cold: a pulled pass's first stencil writes.
KeptList<int> _newStencilWrites() => KeptList<int>();

/// Stencil reads. A plan may read a depth target's stencil through a uint
/// view, such as a depth reduction that counts drawn pixels. The engine
/// cannot make that view. Before a dispatch reads one, the runner therefore
/// copies the stencil into an R8G8_UINT texture, the value in .y as
/// Direct3D's view of D32S8 has it. A uint read gives the same values as
/// Direct3D's 32-bit view, at a quarter of the bytes that a full-window copy
/// writes. The copy is one full-screen draw per value the stencil can hold,
/// each testing for its value and writing it. The values it can hold follow
/// from the passes since the stencil's clear (StencilValues).
extension _RunnerStencil on FrameRunner {
  /// Returns the values that the stencil of the depth attachment [d] can
  /// hold, which take the stencil writes of a render pass. A stencil clear
  /// starts them over.
  StencilValues _stencilWrites(Attachment d) {
    // alloc: the first stencil write of a target
    final v = _stencilValues[d.target] ??= StencilValues();
    if (d.clearStencil case final clear?) v.reset(clear);
    return v;
  }

  /// Returns the distinct stencil writes of the draws of [r], kept with the
  /// pass while its version and rows hold.
  List<int> _stencilWritesOf(RenderPassPlan r) {
    final c = _passOf(r);
    final out = c.stencilWrites ??= _newStencilWrites();
    if (c.stencilFound && identical(c.stencilRows, r.rows)) return out;
    out.clear();
    final draws = r.allDraws;
    for (var i = 0; i < draws.length; i++) {
      final w = StencilValues.writeOf(draws[i]);
      if (w >= 0 && !out.contains(w)) out.add(w);
    }
    c
      ..stencilRows = r.rows
      ..stencilFound = true;
    return out;
  }

  /// Records into [cb], before a pass of the one draw [c], the stencil
  /// copies of the depth targets that its pixel stage reads through a uint
  /// view, when their stencil changed since the last copy. Such a pass is a
  /// full-screen pass, such as the first step of a depth reduction. The
  /// answer per shader is kept, since most shaders read none.
  void _stencilDraw(gpu.CommandBuffer cb, DrawPlan c, UniformRing host) {
    final shader = c.pixel;
    if (shader == null) return;
    var reads = _stencilReaders[shader];
    if (reads == null) {
      reads = const [];
      final info = assets.shaderRecord(shader);
      if (info != null) {
        for (final t in info.textures) {
          // alloc: the first pass of one draw with this pixel shader
          if (t.type.startsWith('utexture2D')) reads = [...reads!, t.name];
        }
      }
      _stencilReaders[shader] = reads!;
    }
    for (var i = 0; i < reads.length; i++) {
      final ref = c.pixelResources.textures[reads[i]];
      if (ref is! TargetTexture) continue;
      final values = _stencilValues[ref.target];
      if (values == null || !values.stale) continue;
      _stencilCopy(cb, ref.target, values, host);
    }
  }

  /// Records into [cb], before the dispatch [c], the stencil copies of the
  /// depth targets that it reads through a uint view, when their stencil
  /// changed since the last copy.
  void _stencilCompute(gpu.CommandBuffer cb, DispatchPlan c, UniformRing host) {
    final info = assets.shaderRecord(c.shader);
    if (info == null) return;
    for (final t in info.textures) {
      if (!t.type.startsWith('utexture2D')) continue;
      final ref = c.resources.textures[t.name];
      if (ref is! TargetTexture) continue;
      final values = _stencilValues[ref.target];
      if (values == null || !values.stale) continue;
      _stencilCopy(cb, ref.target, values, host);
    }
  }

  void _stencilCopy(
    gpu.CommandBuffer cb,
    String target,
    StencilValues values,
    UniformRing host,
  ) {
    if (_stencilCopyShaders.isEmpty) return;
    values.stale = false;
    final depth = targets[target]!;
    final w = depth.width, h = depth.height;
    var copy = _stencilCopies[target];
    if (copy == null || copy.width != w || copy.height != h) {
      _texGen++;
      copy = _stencilCopies[target] = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        w,
        h,
        format: gpu.PixelFormat.r8g8UInt,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );
    }
    // A copy recorded between dispatches makes the next dispatch open its own
    // compute pass.
    _copies++;
    // alloc: PRISMARINE_RENDER_PASS_LOG runs only
    _passLog?.add('render stencilCopy $target');
    final pass = cb.createRenderPass(
      gpu.RenderTarget(
        colorAttachments: [
          gpu.ColorAttachment(
            texture: copy,
            loadAction: gpu.LoadAction.clear,
            clearValue: Vector4.zero(),
          ),
        ],
        depthStencilAttachment: gpu.DepthStencilAttachment(
          texture: depth,
          depthLoadAction: gpu.LoadAction.load,
          depthStoreAction: gpu.StoreAction.store,
          stencilLoadAction: gpu.LoadAction.load,
          stencilStoreAction: gpu.StoreAction.store,
        ),
      ),
    );
    final state = _PassState();
    final held = values.held();
    // Zero is the copy's clear.
    for (var v = 1; v < 256; v++) {
      if (held[v] == 0) continue;
      _draw(pass, _stencilCopyDraw(v, w, h), host, state);
    }
  }

  /// Returns the draw of the copy for the stencil value [v] over a [w] × [h]
  /// target.
  DrawPlan _stencilCopyDraw(int v, int w, int h) {
    final had = _stencilDraws[v];
    if (had != null && had.viewport[2] == w && had.viewport[3] == h) {
      return had;
    }
    return _stencilDraws[v] = _newStencilCopyDraw(v, w, h);
  }

  // alloc-cold: the first copy of a stencil value at a target size.
  DrawPlan _newStencilCopyDraw(int v, int w, int h) {
    return DrawPlan(
      label: 'stencilCopy $v',
      vertex: shaders.stencilCopyVertex,
      pixel: shaders.stencilCopyPixel,
      geometry: _copyTriangle,
      state: const DrawState(
        cull: 'none',
        depthTest: false,
        depthWrite: false,
        stencil: Stencil(func: 'equal', writeMask: 0),
      ),
      stencilRef: v,
      viewport: [0, 0, w.toDouble(), h.toDouble(), 0, 1],
      vertexResources: StageResources(),
      pixelResources: StageResources(
        blocks: {
          'StencilCopy': Uint8List(16)
            ..buffer.asByteData().setUint32(0, v, Endian.little),
        },
      ),
    );
  }
}

/// The triangle of the copy, with clip-space corners that cover the target.
final _copyTriangle = InlineGeometry(
  Float32List.fromList([-1, -1, 3, -1, -1, 3]).buffer.asUint8List(),
  8,
  const {0: ('R32G32_FLOAT', 0)},
  3,
);
