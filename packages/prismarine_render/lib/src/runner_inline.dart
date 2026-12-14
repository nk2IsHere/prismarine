part of 'frame_runner.dart';

/// The repacking of inline vertices for one vertex shader, its dropped
/// inputs, the stride of the vertices and their registers. Each input that
/// the shader reads gets as many floats as it declares, the missing ones
/// filled with the (0, 0, 0, 1) of Direct3D, since the engine fetches the
/// declared width.
final class _InlinePack {
  _InlinePack(
    this.layout,
    this.stride,
    this.inputStride,
    this.steps,
    this.droppedCount,
  );

  final gpu.VertexLayout layout;

  /// The bytes of a packed vertex.
  final int stride;

  /// The bytes of a vertex of the inline geometry that this packing reads,
  /// which differs from [stride] whenever the shader reads more floats than
  /// the vertices have or the vertices have inputs it drops.
  final int inputStride;

  /// Five numbers per input: 1 for unsigned normalized bytes and 0 for
  /// floats, the floats that the vertices have, the byte offset of the input
  /// in a vertex, the floats that the shader reads and their byte offset in a
  /// packed vertex.
  final Int32List steps;

  final int droppedCount;
}

/// The inline packing that the runner keeps.
final class _InlineState {
  /// The packings by vertex shader, then by register key.
  final packs = <String, Map<String, List<_InlinePack>>>{};

  /// The packed vertices of a bytes object that came again, by packing.
  final owned = Expando<Map<_InlinePack, Uint8List>>('packed inline vertices');

  /// The bytes objects that were packed into [_arena] once.
  final seen = Expando<bool>('inline vertices seen');

  /// The vertices of draws whose bytes are new in a frame, packed into one
  /// buffer that the next frame packs over. The ring copies them as they are
  /// recorded.
  Uint8List _arena = Uint8List(64 << 10);
  int _at = 0, _run = -1;

  /// Whether the last [FrameRunner._inlineVertices] packed into the arena.
  bool fromArena = false;

  /// The vertices of a geometry by role as last packed, before they go into
  /// the uniform ring.
  Uint8List framePacked = Uint8List(16 << 10);

  /// Returns [n] bytes of the arena for the run [run].
  Uint8List take(int run, int n) {
    if (run != _run) {
      _run = run;
      _at = 0;
    }
    if (_at + n > _arena.length) {
      // Views taken before keep the buffer that they were taken from.
      final grown = _arena.length * 2;
      // alloc: a frame with more new inline vertices than any before
      _arena = Uint8List(grown > n ? grown : n);
      _at = 0;
    }
    // alloc: a view per draw of new vertices
    final out = Uint8List.sublistView(_arena, _at, _at + n);
    _at += n;
    return out;
  }
}

extension _RunnerInline on FrameRunner {
  /// Returns the packing of [g] for the vertex shader [vertex] without the
  /// inputs [dropped]. [registers] is the key of the registers of [g].
  _InlinePack _inlinePackOf(
    String vertex,
    Set<String> dropped,
    InlineGeometry g,
    String registers,
  ) {
    final byShader = _inlineState.packs[vertex];
    final list = byShader?[registers];
    if (list != null) {
      for (var i = 0; i < list.length; i++) {
        final p = list[i];
        if (p.droppedCount == dropped.length && p.inputStride == g.stride) {
          return p;
        }
      }
    }
    return _newInlinePack(vertex, dropped, g, registers);
  }

  // alloc-cold: a vertex shader's first draw of inline vertices of a shape.
  _InlinePack _newInlinePack(
    String vertex,
    Set<String> dropped,
    InlineGeometry g,
    String registers,
  ) {
    final shader = assets.shaderRecord(vertex)!;
    final steps = <int>[];
    final attrs = <gpu.VertexAttribute>[];
    var at = 0;
    for (final a in shader.attributes) {
      if (dropped.contains(a.name)) continue;
      final r = g.registers[a.register];
      if (r == null) continue;
      final (f, offset) = r;
      final (have, bytes) = switch (f) {
        'R32_FLOAT' => (1, false),
        'R32G32_FLOAT' => (2, false),
        'R32G32B32_FLOAT' => (3, false),
        'R32G32B32A32_FLOAT' => (4, false),
        'R8G8B8A8_UNORM' => (4, true),
        _ => throw UnsupportedError('no vertex format for $f'),
      };
      final n = switch (a.type) {
        'float' => 1,
        'vec2' => 2,
        'vec3' => 3,
        _ => 4,
      };
      steps.addAll([bytes ? 1 : 0, have, offset, n, at]);
      attrs.add(
        gpu.VertexAttribute(
          name: a.name,
          format: switch (n) {
            1 => gpu.VertexFormat.float32,
            2 => gpu.VertexFormat.float32x2,
            3 => gpu.VertexFormat.float32x3,
            _ => gpu.VertexFormat.float32x4,
          },
          offsetInBytes: at,
        ),
      );
      at += n * 4;
    }
    final p = _InlinePack(
      gpu.VertexLayout(
        buffers: [gpu.VertexBuffer(strideInBytes: at, attributes: attrs)],
      ),
      at,
      g.stride,
      Int32List.fromList(steps),
      dropped.length,
    );
    ((_inlineState.packs[vertex] ??= {})[registers] ??= []).add(p);
    return p;
  }

  /// Returns the vertices of [g] packed by [p]. Bytes that a recording
  /// frame sees for the first time are packed into the arena, which the
  /// next frame packs over. Bytes that come again are packed once into a
  /// list of their own. [_InlineState.fromArena] tells which.
  Uint8List _inlineVertices(
    _InlinePack p,
    InlineGeometry g, {
    required bool recording,
  }) {
    final have = _inlineState.owned[g.bytes]?[p];
    if (have != null) {
      _inlineState.fromArena = false;
      return have;
    }
    final vertices = g.bytes.length ~/ g.stride;
    final n = p.stride * vertices;
    if (recording && _inlineState.seen[g.bytes] == null) {
      _inlineState.seen[g.bytes] = true;
      final out = _inlineState.take(_runs, n);
      _packInline(p, g.bytes, g.stride, out, vertices);
      _inlineState.fromArena = true;
      return out;
    }
    // alloc: vertices that come again, packed once per packing
    final out = Uint8List(n);
    _packInline(p, g.bytes, g.stride, out, vertices);
    (_inlineState.owned[g.bytes] ??= {})[p] = out;
    _inlineState.fromArena = false;
    return out;
  }

  /// Returns this frame's vertices of [g], a geometry by role, packed by [p]
  /// into the uniform ring of this run. Their bytes change from run to run,
  /// so a record that binds them is not sent again.
  gpu.BufferView _roleVertices(
    _InlinePack p,
    InlineGeometry g,
    UniformRing host,
  ) {
    final src = _frameBlocks[g.bytes] ?? g.bytes;
    final vertices = src.length ~/ g.stride;
    final n = p.stride * vertices;
    var out = _inlineState.framePacked;
    if (out.length < n) {
      // alloc: more vertices by role in one draw than any before
      out = _inlineState.framePacked = Uint8List(n + (n >> 1));
    }
    _packInline(p, src, g.stride, out, vertices);
    _kept.unsteadyBy(8);
    // The engine binds no empty view.
    return host.emplaceFirst(out, n == 0 ? 16 : n);
  }

  /// Packs [vertices] vertices of [srcStride] bytes from [src] into [out] by
  /// [p].
  static void _packInline(
    _InlinePack p,
    Uint8List src,
    int srcStride,
    Uint8List out,
    int vertices,
  ) {
    // The float inputs of aligned vertices are copied through float views,
    // which read and write each value as the ByteData calls do.
    final aligned = src.offsetInBytes % 4 == 0 && srcStride % 4 == 0;
    final srcFloats = aligned
        // alloc: a view of the vertices of a draw by role in each run
        ? Float32List.view(src.buffer, src.offsetInBytes, src.length ~/ 4)
        : null;
    // alloc: as above
    final outFloats = Float32List.view(
      // alloc: as above
      out.buffer,
      out.offsetInBytes,
      out.length ~/ 4,
    );
    final steps = p.steps, stride = p.stride;
    for (var i = 0; i < steps.length; i += 5) {
      final bytes = steps[i] == 1, have = steps[i + 1];
      final offset = steps[i + 2], n = steps[i + 3], at = steps[i + 4];
      if (bytes) {
        _packUnorm(
          src,
          outFloats,
          vertices,
          srcStride,
          offset,
          stride ~/ 4,
          at ~/ 4,
          n,
        );
      } else if (srcFloats != null && offset % 4 == 0) {
        _packFloats(
          srcFloats,
          outFloats,
          vertices,
          srcStride ~/ 4,
          offset ~/ 4,
          stride ~/ 4,
          at ~/ 4,
          have,
          n,
        );
      } else {
        final m = have < n ? have : n;
        _packUnaligned(src, out, vertices, srcStride, offset, stride, at, m);
        _packTail(outFloats, vertices, stride ~/ 4, at ~/ 4, have, n);
      }
    }
  }

  /// Copies [have] floats of an input at byte [srcAt] of each of [vertices]
  /// vertices of [src] ([srcStride] bytes a vertex) to byte [outAt] of each
  /// vertex of [out] ([outStride] bytes a vertex).
  static void _packUnaligned(
    Uint8List src,
    Uint8List out,
    int vertices,
    int srcStride,
    int srcAt,
    int outStride,
    int outAt,
    int have,
  ) {
    // alloc: views of unaligned vertices, which no builder makes by role now
    final s = ByteData.sublistView(src), o = ByteData.sublistView(out);
    for (var v = 0; v < vertices; v++) {
      for (var k = 0; k < have; k++) {
        o.setFloat32(
          v * outStride + outAt + 4 * k,
          s.getFloat32(v * srcStride + srcAt + 4 * k, Endian.little),
          Endian.little,
        );
      }
    }
  }

  /// Fills the floats [have] to [n] of an input at [outAt] of each vertex of
  /// [out] ([outStride] floats a vertex) with 0, or 1 for w.
  static void _packTail(
    Float32List out,
    int vertices,
    int outStride,
    int outAt,
    int have,
    int n,
  ) {
    if (have >= n) return;
    for (var v = 0; v < vertices; v++) {
      final to = v * outStride + outAt;
      for (var k = have; k < n; k++) {
        out[to + k] = k == 3 ? 1.0 : 0.0;
      }
    }
  }

  /// Copies [have] floats of an input from each of [vertices] vertices of
  /// [src] ([srcStride] floats a vertex, the input at [srcAt]) into [n]
  /// floats at [outAt] of each vertex of [out] ([outStride] floats a vertex),
  /// with 0 for the missing x, y and z and 1 for a missing w.
  static void _packFloats(
    Float32List src,
    Float32List out,
    int vertices,
    int srcStride,
    int srcAt,
    int outStride,
    int outAt,
    int have,
    int n,
  ) {
    // An input of four floats that has them all, such as a particle's
    // position, copied without a test per float.
    if (n == 4 && have >= 4) {
      for (var v = 0; v < vertices; v++) {
        final from = v * srcStride + srcAt, to = v * outStride + outAt;
        out[to] = src[from];
        out[to + 1] = src[from + 1];
        out[to + 2] = src[from + 2];
        out[to + 3] = src[from + 3];
      }
      return;
    }
    for (var v = 0; v < vertices; v++) {
      final from = v * srcStride + srcAt, to = v * outStride + outAt;
      for (var k = 0; k < n; k++) {
        out[to + k] = k < have ? src[from + k] : (k == 3 ? 1.0 : 0.0);
      }
    }
  }

  /// Copies [n] unsigned normalized bytes of an input from each of
  /// [vertices] vertices of [src] ([srcStride] bytes a vertex, the input at
  /// byte [srcAt]) into [n] floats at [outAt] of each vertex of [out]
  /// ([outStride] floats a vertex), each byte over 255.
  static void _packUnorm(
    Uint8List src,
    Float32List out,
    int vertices,
    int srcStride,
    int srcAt,
    int outStride,
    int outAt,
    int n,
  ) {
    for (var v = 0; v < vertices; v++) {
      final from = v * srcStride + srcAt, to = v * outStride + outAt;
      for (var k = 0; k < n; k++) {
        out[to + k] = src[from + k] / 255;
      }
    }
  }
}
