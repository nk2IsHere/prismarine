part of 'frame_runner.dart';

/// A growable byte buffer reused from frame to frame.
class _Bytes {
  Uint8List bytes = Uint8List(4096);
  int length = 0;
  late ByteData _data = ByteData.sublistView(bytes);

  void reset() => length = 0;

  void _room(int n) {
    if (length + n <= bytes.length) return;
    _grow(n);
  }

  // alloc-cold: the bytes grow past the most of any frame before.
  void _grow(int n) {
    var size = bytes.length * 2;
    while (size < length + n) {
      size *= 2;
    }
    bytes = Uint8List(size)..setRange(0, length, bytes);
    _data = ByteData.sublistView(bytes);
  }

  /// Appends [b] at the end, then zeros up to a 16-byte boundary.
  void add(Uint8List b, [int? count]) {
    final n = count ?? b.length;
    _room(n + 16);
    bytes.setRange(length, length + n, b);
    length += n;
    while (length % 16 != 0) {
      bytes[length++] = 0;
    }
  }

  void setUint32(int at, int v) => _data.setUint32(at, v, Endian.little);

  /// Appends [n] floats of [src] from [from], then zeros up to [total]
  /// floats and a 16-byte boundary, as [add] does without a list.
  void addFloats(Float32List src, int from, int n, int total) {
    _room(total * 4 + 16);
    final d = _data;
    for (var j = 0; j < n; j++) {
      d.setFloat32(length + j * 4, src[from + j], Endian.little);
    }
    for (var j = n; j < total; j++) {
      d.setFloat32(length + j * 4, 0, Endian.little);
    }
    length += total * 4;
    while (length % 16 != 0) {
      bytes[length++] = 0;
    }
  }

  void addUint32Pair(int a, int b) {
    _room(8);
    _data
      ..setUint32(length, a, Endian.little)
      ..setUint32(length + 4, b, Endian.little);
    length += 8;
  }
}

/// A list compared by the identity of its items and its strings by value,
/// such as the frame blocks of a draw.
class _IdentityKey {
  _IdentityKey(this.items)
    : hashCode = Object.hashAll([
        for (final i in items) i is String ? i.hashCode : identityHashCode(i),
      ]);
  final List<Object?> items;
  @override
  final int hashCode;
  @override
  bool operator ==(Object other) {
    if (other is! _IdentityKey || other.items.length != items.length) {
      return false;
    }
    for (var i = 0; i < items.length; i++) {
      final (a, b) = (items[i], other.items[i]);
      if (a is String ? a != b : !identical(a, b)) return false;
    }
    return true;
  }
}

/// Logs with `PRISMARINE_PULLED_STATS=1` every 120 prepares their p50 and
/// p90 time and the number of new pulled forms of draws.
class _PulledStats {
  static final on = envVar('PULLED_STATS') == '1';
  final _us = <int>[];
  int made = 0;

  /// The prepares by pass and path (whole, kept rows, every row added) and
  /// the draws that went through the add, rows and the rest apart.
  final paths = <String, List<int>>{};

  // alloc-cold: PRISMARINE_PULLED_STATS runs, a pass's first prepare.
  List<int> of(String pass) => paths[pass] ??= List<int>.filled(11, 0);

  void add(int us, void Function(String)? warn) {
    if (!on) return;
    _us.add(us);
    if (_us.length < 120) return;
    _report(warn);
  }

  // alloc-cold: PRISMARINE_PULLED_STATS runs, every 120 prepares.
  void _report(void Function(String)? warn) {
    _us.sort();
    warn?.call(
      'renderer: pulled stats: prepare p50 ${_us[60] / 1000} ms p90 '
      '${_us[108] / 1000} ms max ${_us.last / 1000} ms; $made forms made; '
      'by pass whole/kept/added prepares, rows added, rest added, then whole missed for none/pass/version/rows/freed/roles: '
      '${paths.entries.map((e) => '${e.key} ${e.value.join('/')}').join(', ')}',
    );
    _us.clear();
    paths.clear();
    made = 0;
  }
}

final _pulledStats = _PulledStats();

/// Adds the draws of a pulled prepare ([_RunnerPulled._pulledPrepareTimed])
/// through methods over the state of the frame.
extension _RunnerPulledAdd on FrameRunner {
  /// Returns the material row of [block] in [f], added when new. A role
  /// takes its bytes for this frame.
  int _pulledMaterial(_PulledFrame f, Uint8List? block) {
    if (block == null) return 0;
    final bytes = block.isEmpty ? _frameBlocks[block] ?? block : block;
    final had = f.materialAt[bytes];
    if (had != null) return had;
    final at = f.materials.length ~/ 4;
    if (block.isEmpty) {
      f.materialRoleAt.add(f.materials.length);
      f.materialRoles.add(block);
    }
    f.materials.add(bytes);
    return f.materialAt[bytes] = at;
  }

  /// Returns [b], a material block of a draw. With [row] a role makes the
  /// rows of [f] not keepable.
  Uint8List? _pulledBlock(_PulledFrame f, Uint8List? b, bool row) {
    if (b != null && b.isEmpty && row) f.keepable = false;
    return b;
  }

  /// Adds the draw [i] of [draws] to the buckets of [f], or to its rest when
  /// it has no pulled form. The first [rowCount] draws are rows. [bounds]
  /// holds the bounds of the rows of a cascade pass.
  void _pulledAdd(
    _PulledFrame f,
    List<DrawPlan> draws,
    int i,
    Float32List? bounds,
    int rowCount,
  ) {
    final d = draws[i];
    final c = _pulledOf(d);
    if (c.reason case final r?) {
      f.why[r] = (f.why[r] ?? 0) + 1;
      // A cascade row has no record form without a caster cull of its own.
      // The failure is loud, for the cook to take the row.
      if (bounds != null && i < rowCount) {
        // alloc: a cascade row without a pulled form
        if (_failedDraws.add('${d.label}: cascade row not pulled: $r')) {
          // alloc: once per cascade row without a pulled form
          warn?.call('renderer: cascade row not pulled: ${d.label}: $r');
        }
        return;
      }
      f.rest.add(d);
      f.restAfter.add(f.buckets.length);
      // With keepOrder the draw ends the run before it: the next pulled
      // draw starts a bucket drawn after it.
      f
        ..lastForm = null
        ..lastRun = null;
      return;
    }
    final layout = pulled!.layout;
    final objectRow = layout.objectRow;
    // alloc: a pulled pass's first prepare
    final at0 = f.offsets ??= _InstanceOffsets(layout);
    final blocks = c.blocks;
    final buckets = f.buckets;
    // A blended draw's place in the pass changes the picture: from the
    // first, the pass keeps the plan's order. The draws left to their
    // records before it go after the buckets made so far, as a pass that
    // groups its draws draws them.
    if (!layout.keepOrder && !f.ordered && c.blended) {
      f.ordered = true;
      final after = f.restAfter;
      for (var k = 0; k < after.length; k++) {
        after[k] = buckets.length;
      }
    }
    // With keepOrder a bucket holds one run of draws with the same key, so
    // the buckets draw in the plan's order; a run's bucket is keyed by the
    // pulled form of its first draw, kept from frame to frame.
    Object key;
    final inOrder = layout.keepOrder || f.ordered;
    if (inOrder) {
      final last = f.lastForm;
      final same = f.lastRun != null && last != null && _sameKey(last, c);
      f.lastForm = c;
      key = same ? f.lastRun! : c;
      f.lastRun = key;
    } else {
      key = f.tableKeys[c.key!] ?? c.key!;
    }
    var bucket = buckets[key];
    // A draw whose arrays do not fit the table of its bucket starts a bucket:
    // a run of its own in the plan's order, else the next bucket of its key.
    while (bucket != null && c.tableSize > 0 && !_tableFits(bucket, c)) {
      if (inOrder) {
        key = c;
        f.lastRun = c;
      } else {
        final had = key;
        // alloc: a bucket past a full table
        key = _TableKey(c.key!, had is _TableKey ? had.n + 1 : 1);
        f.tableKeys[c.key!] = key;
      }
      bucket = buckets[key];
    }
    if (bucket == null) {
      // The bucket of the key from the last frame while it holds the same
      // draws, with its views kept.
      final had = f.bucketPool[key];
      if (had != null &&
          identical(had.first, d) &&
          identical(had.scene, c.scene) &&
          had.pool == c.batch!.pool &&
          (c.tableSize > 0 || identical(had.arrays, c.arrays)) &&
          had.table.length == c.tableSize &&
          had.index == buckets.length) {
        bucket = had
          ..clusters = 0
          ..start = 0
          ..tableCount = 0;
      } else {
        if (f.bucketPool.length > 4096) f.bucketPool.clear();
        // alloc: a bucket that the last frame did not have
        bucket = f.bucketPool[key] = _PulledBucket(
          d,
          c.scene!,
          c.batch!.pool,
          c.arrays,
          buckets.length,
          c.tableSize,
        );
      }
      buckets[key] = bucket;
    }
    if (f.camera == null) {
      final cb0 = blocks.camera;
      f
        ..camera = cb0 == null ? null : _frameBlocks[cb0] ?? cb0
        ..cameraSource = cb0;
    }
    // The row of the draw's object: its vertex stage's block, or its pixel
    // stage's where only that one binds it (a skinned draw's vertex stage
    // reads positions skinning put in the world, its pixel stage the
    // object's colours).
    final objectBlock = blocks.object;
    final ob = objectBlock == null
        ? _emptyObject
        : objectBlock.isEmpty
        ? _frameBlocks[objectBlock] ?? objectBlock
        : objectBlock;
    var object = f.objectAt[ob];
    if (object == null) {
      f.objectSources.add(objectBlock ?? _emptyObject);
      object = f.objects.length ~/ objectRow.stride;
      f.objects.add(ob, ob.length.clamp(0, objectRow.stride));
      while (f.objects.length % objectRow.stride != 0) {
        f.objects.add(_zero16);
      }
      f.objectAt[ob] = object;
    }
    // An instance block bound by role changes per frame. A kept block is in
    // the cached row already.
    final at = f.instances.length;
    f.instances.add(c.row);
    if (bounds != null && i < rowCount) {
      _cascadeRow(f, at, bounds, i, at0.sphere);
    }
    final ib = blocks.instance;
    if (ib != null && ib.isEmpty) {
      if (i < rowCount) f.keepable = false;
      f.instanceRoleAt.add(at);
      f.instanceRoles.add(ib);
      _putInstanceRole(f.instances.bytes, at, _frameBlocks[ib] ?? ib, at0);
    }
    final row = i < rowCount;
    final layerAt = f.materials.length ~/ 4;
    f.materials.add(c.layers);
    if (c.tableSize > 0) _tablePlace(bucket, c, f.materials, layerAt * 4);
    f.instances
      ..setUint32(at + at0.object, object)
      ..setUint32(
        at + at0.materialBase,
        _pulledMaterial(f, _pulledBlock(f, blocks.materialBase, row)),
      )
      ..setUint32(
        at + at0.materialMain,
        _pulledMaterial(f, _pulledBlock(f, blocks.materialMain, row)),
      )
      ..setUint32(at + at0.materialTextures, layerAt)
      ..setUint32(at + at0.bucket, bucket.index)
      // A bucket that keeps the plan's order places each instance's
      // clusters after the ones before it, as atomic appends would not.
      ..setUint32(
        at + at0.clusterBase,
        layout.keepOrder || f.ordered ? bucket.clusters : noClusterBase,
      );
    f.instanceCount++;
    bucket.clusters += (c.batch!.indexCount + 191) ~/ 192;
    f.indexCounts.add(c.batch!.indexCount);
  }
}

/// Puts [bytes], an instance block bound by role, into the instance row at
/// [at] of [rows]: all of it but its texcoord transforms, which stay at
/// identity in the cached row.
void _putInstanceRole(
  Uint8List rows,
  int at,
  Uint8List bytes,
  _InstanceOffsets o,
) {
  final uv = o.uvFirst, past = o.uvPast, end = o.object;
  rows
    ..setRange(at, at + bytes.length.clamp(0, uv), bytes)
    ..setRange(at + past, at + bytes.length.clamp(past, end), bytes, past);
}

/// Whether [s] blends into any attachment, without a closure (every draw of
/// a pulled pass asks it).
bool _blended(DrawState s) {
  final blends = s.blends;
  for (var i = 0; i < blends.length; i++) {
    if (blends[i].enabled) return true;
  }
  return false;
}
