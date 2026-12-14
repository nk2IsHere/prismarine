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

  /// The clusters of the draws of the last walk, once per cascade.
  int count = 0;

  /// The clusters of this frame and the first of them, the first instance
  /// of its indirect draw. The prepare of [_RunnerPulled] sets them and its
  /// record reads them right after.
  int clusters = 0, start = 0;

  /// The recent views of its arguments and of its clusters, taken again by
  /// [view] while they hold. The buffers of the frames take turns.
  final argViews = List<gpu.BufferView?>.filled(4, null);
  final clusterViews = List<gpu.BufferView?>.filled(4, null);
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
      blended = false,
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
    this.blended,
  ) : keyHash = key.hashCode,
      reason = null;
  final String? reason;

  /// Whether the draw blends into any attachment, read once from its state:
  /// a prepare asks it for every draw of a pass that does not keep the
  /// plan's order, and the walk to the blend list behind the draw's state
  /// missed the caches (about 3 % of the UI thread in a heavy scene on the
  /// RTX).
  final bool blended;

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

/// A bucket key with its hash taken once. The value is a record of a dozen
/// fields with strings and lists, and the buckets of a frame look up their
/// key once a draw: hashing the record each time took about a twentieth of
/// the UI thread in a heavy scene.
final class _BucketKey {
  _BucketKey(this.value) : hashCode = value.hashCode;
  final Record value;
  @override
  final int hashCode;
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _BucketKey &&
          other.hashCode == hashCode &&
          other.value == value);
}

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

/// The pulled buffers of a frame, kept and overwritten. One set exists per
/// frame in flight, as the runner keeps the plan buffers of three frames.
class _PulledFrameBuffers {
  _PulledFrameBuffers(this.sizes);

  /// The sizes that the sets of a pass share ([_PulledFrame.sizes]).
  final List<int> sizes;
  gpu.DeviceBuffer? instances, objects, materials, clusters, args, bases;
  gpu.DeviceBuffer? boxes, members;

  /// The prepare of its table whose bytes each buffer holds, with the epoch
  /// of the table then ([ChangedRanges]).
  final _filled = List<int>.filled(8, -1),
      _filledEpoch = List<int>.filled(8, 0);

  /// A view of the whole of [clusters].
  gpu.BufferView? clusterView;

  /// The kinds of the buffers that [put] fills.
  static const instancesKind = 0, objectsKind = 1, argsKind = 2;
  static const basesKind = 3, materialsKind = 4, boxesKind = 5;
  static const clustersKind = 6, membersKind = 7;

  gpu.DeviceBuffer? _of(int kind) => switch (kind) {
    instancesKind => instances,
    objectsKind => objects,
    argsKind => args,
    basesKind => bases,
    materialsKind => materials,
    membersKind => members,
    _ => boxes,
  };

  void _setOf(int kind, gpu.DeviceBuffer b) => switch (kind) {
    instancesKind => instances = b,
    objectsKind => objects = b,
    argsKind => args = b,
    basesKind => bases = b,
    materialsKind => materials = b,
    membersKind => members = b,
    _ => boxes = b,
  };

  /// The views of the whole buffer of each kind.
  final _views = List<gpu.BufferView?>.filled(8, null);

  /// Returns the size of the buffers of [kind] for at least [want] bytes:
  /// twice [want] when the shared size is too small.
  int _size(int kind, int want) {
    if (sizes[kind] < want) sizes[kind] = want * 2;
    return sizes[kind];
  }

  /// Puts the first [length] of [bytes] into the buffer of [kind], grown to
  /// the shared size of its kind. Returns the view of the buffer for that
  /// size, the same object while the buffer and the size stay.
  gpu.BufferView put(int kind, Uint8List bytes, int length) {
    var b = _of(kind);
    final size = _size(kind, length < 16 ? 16 : length);
    if (b == null || b.sizeInBytes < size) {
      gpu.GpuMemory.tag = 'buffer.pulledRows';
      b = gpu.gpuContext.createDeviceBuffer(gpu.StorageMode.hostVisible, size);
      gpu.GpuMemory.tag = null;
      _setOf(kind, b);
    }
    b.overwrite(ByteData.sublistView(bytes, 0, length));
    final had = _views[kind];
    if (had != null && identical(had.buffer, b) && had.lengthInBytes == size) {
      return had;
    }
    // alloc: a new buffer or size of the kind
    return _views[kind] = gpu.BufferView(
      b,
      offsetInBytes: 0,
      lengthInBytes: size,
    );
  }

  /// Brings the buffer of [kind] up to the bytes of [table], the kept table
  /// of a pass with its changes in [ranges]. It copies the ranges changed
  /// since the buffer was last filled, or the whole table into a new buffer.
  /// Adds the bytes copied to `counts[4]`. Returns the view as [put] does.
  gpu.BufferView sync(
    int kind,
    _Bytes table,
    ChangedRanges ranges,
    List<int> counts,
  ) {
    var b = _of(kind);
    final length = table.length;
    final size = _size(kind, length < 16 ? 16 : length);
    if (b == null || b.sizeInBytes < size) {
      gpu.GpuMemory.tag = 'buffer.pulledRows';
      b = gpu.gpuContext.createDeviceBuffer(gpu.StorageMode.hostVisible, size);
      gpu.GpuMemory.tag = null;
      _setOf(kind, b);
      _filled[kind] = -1;
    }
    if (ranges.whole(_filledEpoch[kind], _filled[kind])) {
      if (length > 0) {
        b.overwrite(table.view(0, length));
        counts[4] += length;
      }
    } else {
      final since = _filled[kind];
      for (var i = 0; i < ranges.count; i++) {
        if (ranges.at(i) <= since) continue;
        final from = ranges.from(i);
        final to = ranges.to(i) < length ? ranges.to(i) : length;
        if (to <= from) continue;
        b.overwrite(table.view(from, to), destinationOffsetInBytes: from);
        counts[4] += to - from;
      }
    }
    _filled[kind] = ranges.prepare;
    _filledEpoch[kind] = ranges.epoch;
    final had = _views[kind];
    if (had != null && identical(had.buffer, b) && had.lengthInBytes == size) {
      return had;
    }
    // alloc: a new buffer or size of the kind
    return _views[kind] = gpu.BufferView(
      b,
      offsetInBytes: 0,
      lengthInBytes: size,
    );
  }

  /// Returns the view of the cluster buffer for [bytes] of clusters, grown to
  /// the shared size of the cluster buffers.
  gpu.BufferView clusterBuffer(int bytes) {
    var c = clusters;
    final size = _size(clustersKind, bytes + 8);
    if (c == null || c.sizeInBytes < size) {
      gpu.GpuMemory.tag = 'buffer.pulledRows';
      c = clusters = gpu.gpuContext.createDeviceBuffer(
        gpu.StorageMode.devicePrivate,
        size,
      );
      gpu.GpuMemory.tag = null;
    }
    final had = clusterView;
    if (had != null && identical(had.buffer, c) && had.lengthInBytes == size) {
      return had;
    }
    // alloc: a new cluster buffer or size
    return clusterView = gpu.BufferView(
      c,
      offsetInBytes: 0,
      lengthInBytes: size,
    );
  }
}
