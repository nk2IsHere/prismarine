part of 'frame_runner.dart';

/// What a pulled bucket's stage binds and where, made once per stage program
/// ([_RunnerPulledBinds._pulledStagePlan]): the slots of its blocks, storage
/// buffers, textures and samplers in the order of its shader record.
final class _PulledStagePlan {
  _PulledStagePlan(this.info);
  final ShaderRecord info;
  final uniformSlots = <gpu.UniformSlot>[];
  final uniformNames = <String>[];
  final uniformSizes = <int>[];
  final storageSlots = <gpu.StorageSlot>[];

  /// The kind of each storage buffer ([_PulledStorage]) and, for a stream of
  /// the pool, its name as `pool<name>`.
  final storageKinds = <int>[];
  final storagePool = <String>[];
  final storageNames = <String>[];
  final textureSlots = <gpu.StorageSlot>[];
  final textureNames = <String>[];
  final textureTypes = <String>[];

  /// The kind of each texture ([_PulledTexture]) and the place in the table
  /// of a table's texture.
  final textureKinds = <int>[];
  final tablePlaces = <int>[];
  final samplerSlots = <gpu.StorageSlot>[];

  /// The key in the draw's samplers of each sampler slot, and whether it
  /// compares.
  final samplerKeys = <int?>[];
  final samplerCompare = <bool>[];
}

/// The storage buffers of a pulled stage by what binds them.
abstract final class _PulledStorage {
  static const clusters = 0, indices = 1, instances = 2, objects = 3;
  static const materials = 4, skinOutput = 5, poolStream = 6;
}

/// The textures of a pulled stage by what binds them.
abstract final class _PulledTexture {
  static const material = 0, texel = 1, frame = 2, table = 3;
}

/// The plans of the pulled stages by program id, one map for the programs
/// of merged draws (whose samplers go through the merged slots).
final _stagePlans = <String, _PulledStagePlan>{};
final _mergedStagePlans = <String, _PulledStagePlan>{};

extension _RunnerPulledBinds on FrameRunner {
  /// Returns the plan of the stage [id] with [shader], made on its first
  /// bucket.
  _PulledStagePlan _pulledStagePlan(gpu.Shader shader, String id, DrawPlan d) {
    final merged = pulled!.merged[d.pixel];
    final plans = merged == null ? _stagePlans : _mergedStagePlans;
    return plans[id] ??= _makeStagePlan(shader, id, merged);
  }

  // alloc-cold: a pulled stage program's first bucket.
  _PulledStagePlan _makeStagePlan(
    gpu.Shader shader,
    String id,
    MergedForm? merged,
  ) {
    final p = pulled!;
    final info = p.shaders.shaderRecord(id)!;
    final plan = _PulledStagePlan(info);
    for (final block in info.blocks) {
      plan.uniformSlots.add(_uniformSlot(shader, block.name));
      plan.uniformNames.add(block.name);
      plan.uniformSizes.add(block.rows * 16);
    }
    for (final name in info.storage.keys) {
      // `Raw<Name>` as the cooked programs declare them.
      final n = name.toLowerCase().replaceFirst('raw', '');
      final kind = switch (n) {
        'pulledclusters' => _PulledStorage.clusters,
        'poolindices' => _PulledStorage.indices,
        'pulledinstances' => _PulledStorage.instances,
        'pulledobjects' => _PulledStorage.objects,
        'pulledmaterials' => _PulledStorage.materials,
        'skinout' => _PulledStorage.skinOutput,
        _ when n.startsWith('pool') => _PulledStorage.poolStream,
        _ => throw StateError('$id: unknown storage $name'),
      };
      plan.storageSlots.add(_bufferSlot(shader, name));
      plan.storageKinds.add(kind);
      plan.storagePool.add(n);
      plan.storageNames.add(name);
    }
    final prefix = p.layout.tablePrefix;
    for (final t in info.textures) {
      final table = prefix != null && t.name.startsWith(prefix);
      plan.tablePlaces.add(
        table ? int.parse(t.name.substring(prefix.length)) : -1,
      );
      final kind = table
          ? _PulledTexture.table
          : p.layout.isMaterialTexture(t.name)
          ? _PulledTexture.material
          : t.type.contains('Buffer')
          ? _PulledTexture.texel
          : _PulledTexture.frame;
      plan.textureSlots.add(
        kind == _PulledTexture.texel
            ? _texelSlot(shader, t.name)
            : _textureSlot(shader, t.name),
      );
      plan.textureNames.add(t.name);
      plan.textureTypes.add(t.type);
      plan.textureKinds.add(kind);
    }
    // A merged program's slots are named by their texture; the draw's own
    // slot holds its sampler.
    final own = merged == null
        ? null
        : id == merged.pixel
        ? merged.pixelSamplers
        : merged.vertexSamplers;
    for (final (slot, compare) in info.samplers) {
      plan.samplerSlots.add(_samplerSlot(shader, slot));
      plan.samplerKeys.add(own == null ? slot : own[slot]);
      plan.samplerCompare.add(compare);
    }
    return plan;
  }

  /// Returns the inputs of the stage [plan] for the draw [d] in [res], found
  /// once per draw and stage. The resources of a plan do not change once
  /// made.
  _PulledInputs _pulledInputs(
    DrawPlan d,
    _PulledStagePlan plan,
    String id,
    StageResources res,
    bool pixel,
  ) {
    final cache = _cacheOf(d);
    final had = pixel ? cache.pulledPixel : cache.pulledVertex;
    if (had != null && identical(had.plan, plan)) return had;
    // alloc: the first bucket of a draw with this stage program
    final made = _PulledInputs(this, plan, id, res, d);
    if (!pixel) {
      cache.pulledVertex = made;
    } else {
      cache.pulledPixel = made;
    }
    return made;
  }

  /// Binds the inputs of the stage [id] with [shader] for the draw [d] of
  /// the bucket [b], its pixel stage with [pixel].
  void _pulledStage(
    gpu.RenderPass pass,
    UniformRing host,
    _PulledBucket b,
    _PoolGpu pool,
    DrawPlan d,
    gpu.Shader shader,
    String id,
    StageResources res, {
    required bool pixel,
  }) {
    final plan = _pulledStagePlan(shader, id, d);
    final inputs = _pulledInputs(d, plan, id, res, pixel);
    final c = inputs.stage;
    final views = _stageViews;
    for (var k = 0; k < plan.uniformSlots.length; k++) {
      pass.bindUniform(plan.uniformSlots[k], _stageUniform(host, c, k));
    }
    for (var k = 0; k < plan.storageSlots.length; k++) {
      final view = switch (plan.storageKinds[k]) {
        _PulledStorage.clusters => views[0]!,
        _PulledStorage.indices => pool.indices,
        _PulledStorage.instances => views[1]!,
        _PulledStorage.objects => views[2]!,
        _PulledStorage.materials => views[3]!,
        // A program that can read a skinning output draws a draw without
        // one too (its skin stride 0 in the instance row): a stand-in,
        // unread. Skinned and unskinned draws never share a bucket.
        _PulledStorage.skinOutput => switch (inputs.skinOutput) {
          final r? => _bufferView(r),
          null => _inline(_noSkinOutput),
        },
        _ => _poolStream(pool, plan.storagePool[k], id, plan.storageNames[k]),
      };
      pass.bindStorageBuffer(plan.storageSlots[k], view);
    }
    for (var k = 0; k < plan.textureSlots.length; k++) {
      final name = plan.textureNames[k];
      switch (plan.textureKinds[k]) {
        case _PulledTexture.material:
          final own = inputs.own[k];
          final tex = own is TargetTexture
              ? _texture(own, 'texture2DArray')
              : b.arrays[name];
          if (tex == null) {
            throw StateError('$id: no array for $name');
          }
          pass.bindSeparateTexture(plan.textureSlots[k], tex);
        case _PulledTexture.table:
          pass.bindSeparateTexture(
            plan.textureSlots[k],
            _tableTexture(b, plan.tablePlaces[k]),
          );
        case _PulledTexture.texel:
          // A frame texel buffer, as the own record of the draw binds it.
          // Two locals, not a record per texel bind.
          final ref = c.textures[k];
          final gpu.BufferView view;
          final String format;
          if (ref is BufferTexture) {
            final bytes = ref.bytes;
            // The bytes of a role change buffer from run to run.
            if (bytes.isEmpty) _kept.unsteady = true;
            view = _inline(
              bytes.isEmpty ? _frameBlocks[bytes] ?? bytes : bytes,
            );
            format = ref.format;
          } else if (ref is BufferTextureRef) {
            view = _bufferView(ref.ref);
            format = ref.ref.format ?? 'R32G32B32A32_FLOAT';
          } else {
            view = _inline(_zeroTexel);
            format = _zeroTexelFormat(plan.textureTypes[k]);
          }
          pass.bindTexelBuffer(plan.textureSlots[k], view, _formatOf(format));
        default:
          // A frame texture, as the own record of the draw binds it.
          pass.bindSeparateTexture(
            plan.textureSlots[k],
            _texture(c.textures[k], plan.textureTypes[k]),
          );
      }
    }
    final samplers = inputs.samplers;
    for (var k = 0; k < plan.samplerSlots.length; k++) {
      pass.bindSeparateSampler(plan.samplerSlots[k], samplers[k]);
    }
  }
}

/// The inputs of a pulled stage for one draw [d]: its blocks and textures in
/// the order of the stage's record, with the entries of its blocks among the
/// views of the runner, its sampler objects in the order of the stage's
/// sampler slots, the draw's own pixel textures by the stage's texture slots
/// and the buffer of its skinning output.
final class _PulledInputs {
  // alloc-cold: the first bucket of a draw with a stage program.
  _PulledInputs(
    FrameRunner runner,
    this.plan,
    String id,
    StageResources res,
    DrawPlan d,
  ) : stage = _StageInputs(runner, id, plan.info, res),
      own = [
        for (final name in plan.textureNames) d.pixelResources.textures[name],
      ],
      skinOutput = switch (d.geometry) {
        DrawMeshGeometry(:final streams) when streams.isNotEmpty => BufferRef(
          streams.values.first.$1.buffer,
        ),
        _ => null,
      },
      samplers = [
        for (var k = 0; k < plan.samplerSlots.length; k++)
          runner._sampler(
            res.samplers[plan.samplerKeys[k]] ??
                (plan.samplerCompare[k]
                    ? defaultCompareSampler
                    : defaultSampler),
          ),
      ];
  final _PulledStagePlan plan;
  final _StageInputs stage;
  final List<gpu.PrismarineSampler> samplers;
  final List<TextureRef?> own;
  final BufferRef? skinOutput;
}
