part of 'frame_runner.dart';

/// One pipeline bucket of a pulled pass. It holds the draws that share
/// programs, pool, state, arrays and samplers, drawn as one instanced draw
/// of their clusters.
class _PulledBucket {
  // alloc-cold: a bucket that the last frame did not have.
  _PulledBucket(
    this.first,
    this.scene,
    this.pool,
    this.arrays,
    this.index,
    int tableSize,
  ) : table = List<Object?>.filled(tableSize, null),
      tableVersion = ++_tableVersions;
  final DrawPlan first;
  final _CookedSceneGpu scene;
  final int pool;

  /// The array of each material texture input, by input name.
  final Map<String, gpu.Texture> arrays;

  /// The place of the bucket and of its indirect draw in the buckets of the
  /// frame.
  final int index;

  /// The arrays of the draws of a bucket whose programs read a table
  /// ([_RunnerPulledTables]): a texture or a [_TableTarget] per place, the
  /// places filled in this frame and the version of the table
  /// ([_tableVersions]).
  final List<Object?> table;
  int tableCount = 0, tableVersion;

  /// The clusters of this frame and the first of them, the first instance
  /// of its indirect draw. The prepare of [_RunnerPulled] sets them and its
  /// record reads them right after.
  int clusters = 0, start = 0;

  /// The recent views of its arguments, taken again by [view] while they
  /// hold. The buffers of the frames take turns.
  final argViews = List<gpu.BufferView?>.filled(4, null);
  int _viewTurn = 0;

  /// Returns a view of [buffer] from [offset] for [length]. A matching view
  /// of [kept] is returned again.
  gpu.BufferView view(
    List<gpu.BufferView?> kept,
    gpu.DeviceBuffer buffer,
    int offset,
    int length,
  ) {
    for (var i = 0; i < kept.length; i++) {
      final had = kept[i];
      if (had != null &&
          identical(had.buffer, buffer) &&
          had.offsetInBytes == offset &&
          had.lengthInBytes == length) {
        return had;
      }
    }
    // alloc: a buffer, offset or length that the last views did not have
    return kept[_viewTurn++ & 3] = gpu.BufferView(
      buffer,
      offsetInBytes: offset,
      lengthInBytes: length,
    );
  }
}

/// The frame of a pulled pass, made before the pass begins ([_RunnerPulled]).
class _PulledPrepared {
  _PulledPrepared(
    this.rest,
    this.restAfter,
    this.ranges,
    this.instances,
    this.objects,
    this.materials,
    this.args,
    this.clusters,
    this.clusterView,
  );

  /// The draws left to their own records.
  final List<DrawPlan> rest;

  /// With [PulledLayout.keepOrder], the buckets drawn before each draw of
  /// [rest]; null otherwise, when [rest] follows every bucket.
  final List<int>? restAfter;

  /// The buckets, each with its first cluster in [_PulledBucket.start].
  final List<_PulledBucket> ranges;
  final gpu.BufferView instances, objects, materials, args;
  final gpu.DeviceBuffer clusters;

  /// The view of the whole of [clusters], which every bucket binds.
  final gpu.BufferView clusterView;
}

/// The bits of InstanceRow.flags that carry the output stride in words and
/// the normal count of a skinned instance, as the cooked programs read them.
const _skinStrideShift = 8, _skinNormalsShift = 16;

/// The shader id of the culling stage in the cooked tree.
const _pulledCull = 'PulledCull/cull.comp';

/// The pulled form of a draw, made once per draw object. It holds the
/// bucket key, the cooked batch, the arrays, the texture layers and the
/// instance row up to its per-frame fields. A draw that cannot be pulled
/// keeps the reason.
class _PulledDraw {
  _PulledDraw.refused(this.reason)
    : key = null,
      keyHash = 0,
      scene = null,
      batch = null,
      arrays = const {},
      entries = const [],
      head = 0,
      tableSize = 0,
      layers = Uint8List(0),
      row = Uint8List(0),
      blocks = const _PulledBlocks(null, null, null, null, null);
  _PulledDraw(
    this.key,
    this.scene,
    this.batch,
    this.arrays,
    this.entries,
    this.head,
    this.tableSize,
    this.layers,
    this.row,
    this.blocks,
  ) : keyHash = key.hashCode,
      reason = null;
  final String? reason;

  /// The bucket key, the same object for the forms with equal keys while
  /// [_bucketKeys] holds fewer than its limit, and its hash.
  final Object? key;
  final int keyHash;

  /// The blocks that a prepare reads for each row of the draw.
  final _PulledBlocks blocks;
  final _CookedSceneGpu? scene;
  final CookedBatch? batch;
  final Map<String, gpu.Texture> arrays;

  /// The array of each layer slot for a table, a texture or a
  /// [_TableTarget], null for a slot without a texture.
  final List<Object?> entries;

  /// The bytes of the merged header before the layers, and the number of
  /// places of the table of its pixel program, 0 when it reads no table.
  final int head, tableSize;

  /// The array layers of the material inputs, a uint each, after [head],
  /// padded to 16 bytes.
  final Uint8List layers;

  /// The instance row with the bytes of the instance block with the texcoord
  /// transforms at identity and the pool range of the batch. The object and
  /// material offsets are filled per frame.
  final Uint8List row;
}

/// Whether [a] and [b] have the same bucket key.
bool _sameKey(_PulledDraw a, _PulledDraw b) =>
    identical(a.key, b.key) || (a.keyHash == b.keyHash && a.key == b.key);

/// The bucket keys made so far, each the one object of its value, up to
/// [_bucketKeyLimit] keys. A key past the limit stays an object of its own.
final _bucketKeys = <Object, Object>{};
const _bucketKeyLimit = 16384;

/// The blocks of a draw that a prepare reads for each row, looked up once
/// when its pulled form is made: the object block of its vertex stage, else
/// of its pixel stage, the instance and camera blocks of its vertex stage and
/// the two material blocks of its pixel stage, else of its vertex stage.
class _PulledBlocks {
  const _PulledBlocks(
    this.object,
    this.instance,
    this.camera,
    this.materialBase,
    this.materialMain,
  );
  final Uint8List? object, instance, camera, materialBase, materialMain;
}

/// The offsets of the instance row's fields that a prepare writes for each
/// row, read once per layout.
class _InstanceOffsets {
  _InstanceOffsets(PulledLayout layout)
    : object = layout.instanceRow['object'],
      materialBase = layout.instanceRow['materialBase'],
      materialMain = layout.instanceRow['materialMain'],
      materialTextures = layout.instanceRow['materialTextures'],
      bucket = layout.instanceRow['bucket'],
      clusterBase = layout.instanceRow['clusterBase'],
      sphere = layout.instanceRow['sphere'],
      uvFirst = layout.instanceRow[layout.uvTransforms.first],
      uvPast = layout.instanceRow[layout.uvTransforms.last] + 16;
  final int object, materialBase, materialMain, materialTextures;
  final int bucket, clusterBase, sphere, uvFirst, uvPast;
}
