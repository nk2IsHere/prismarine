part of 'frame_runner.dart';

/// A growable byte buffer reused from frame to frame.
class _Bytes {
  Uint8List bytes = Uint8List(4096);
  int length = 0;
  late ByteData _data = ByteData.sublistView(bytes);

  void reset() => length = 0;

  /// Makes room for [end] bytes and raises the length to it.
  void ensure(int end) {
    if (end > bytes.length) _grow(end - length);
    if (end > length) length = end;
  }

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

  /// The views of [view] by their first byte, of the bytes as they are now.
  final _views = KeptMap<int, ByteData>();
  Uint8List? _viewsOf;

  /// Returns a view of bytes [from] to [to], kept for the next call with the
  /// same range while the bytes are not grown.
  ByteData view(int from, int to) {
    if (!identical(_viewsOf, bytes) || _views.length > 4096) {
      _views.clear();
      _viewsOf = bytes;
    }
    final had = _views[from];
    if (had != null && had.lengthInBytes == to - from) return had;
    return _views[from] = _newView(from, to);
  }

  // alloc-cold: a range of the bytes viewed for the first time.
  ByteData _newView(int from, int to) => ByteData.sublistView(bytes, from, to);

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
/// p90 time, the number of new pulled forms of draws and the counts of
/// [_pulledCounts] over them.
class _PulledStats {
  static final on = envVar('PULLED_STATS') == '1';
  final _us = <int>[];
  int made = 0;
  final _counts = List<int>.filled(5, 0);

  void add(int us, void Function(String)? warn) {
    if (!on) return;
    _us.add(us);
    for (var k = 0; k < _counts.length; k++) {
      _counts[k] = _pulledCounts[k];
    }
    if (_us.length < 120) return;
    _report(warn);
  }

  // alloc-cold: PRISMARINE_PULLED_STATS runs, every 120 prepares.
  void _report(void Function(String)? warn) {
    _us.sort();
    warn?.call(
      'renderer: pulled stats: prepare p50 ${_us[60] / 1000} ms p90 '
      '${_us[108] / 1000} ms max ${_us.last / 1000} ms; $made forms made; '
      'in the last run ${_counts[0]} walks of ${_counts[1]} draws, '
      '${_counts[2]} rows of new draws, ${_counts[3]} role rows, '
      '${_counts[4]} bytes copied',
    );
    _us.clear();
    made = 0;
  }
}

final _pulledStats = _PulledStats();

/// The counts of the pulled prepares of a run. They are the walks, the draws
/// walked, the rows that draws new to a pass took, the rows bound by role
/// written again, the bytes copied to the frame buffers and the time of the
/// prepares in µs.
final _pulledCounts = List<int>.filled(6, 0);

/// The walk of a pulled prepare ([_RunnerPulled._pulledPrepareTimed]) over the
/// draws of a pass whose draws changed, through methods over the state of the
/// pass.
extension _RunnerPulledAdd on FrameRunner {
  /// Walks [draws], the draws of [plan], into the buckets and members of [f].
  /// A draw new to the pass takes places in the tables of [f]. The places of
  /// the draws that left the pass are let go. The first [rowCount] draws
  /// are rows. [bounds] holds the bounds of the rows of a cascade pass.
  void _pulledWalk(
    _PulledFrame f,
    RenderPassPlan plan,
    List<DrawPlan> draws,
    Float32List? bounds,
    int rowCount,
  ) {
    final t = f.table;
    t.walk++;
    f.rest.clear();
    f.restAfter.clear();
    f.why.clear();
    f.buckets.clear();
    f.tableKeys.clear();
    f.ranges.clear();
    f
      ..lastForm = null
      ..lastRun = null
      ..ordered = false
      ..cameraSource = null;
    f.mark.rows = null;
    f.restSlots.clear();
    f.restKeys.clear();
    final rows = plan.rows;
    final marks = _marksPlan(plan) ? f.marks : null;
    f.marks.walk = marks == null ? -1 : t.walk;
    var m = 0;
    for (var i = 0; i < draws.length; i++) {
      if (i == rowCount && rows != null) _markRows(f, rows, m);
      marks?.put(i, f, m);
      if (_pulledAdd(f, draws, i, bounds, rowCount, m)) m++;
    }
    if (draws.length == rowCount && rows != null) _markRows(f, rows, m);
    marks?.put(draws.length, f, m);
    t
      ..memberCount = m
      ..leaveUnseen(_sharedRows, keep: marks == null ? 0 : _keptSlotWalks)
      ..walked(plan, draws);
  }

  /// Adds the draw [i] of [draws] to the buckets of [f] as member [m], or to
  /// its rest when it has no pulled form. Returns true for a member.
  bool _pulledAdd(
    _PulledFrame f,
    List<DrawPlan> draws,
    int i,
    Float32List? bounds,
    int rowCount,
    int m,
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
        return false;
      }
      f.rest.add(d);
      f.restAfter.add(f.ranges.length);
      // With keepOrder the draw ends the run before it: the next pulled
      // draw starts a bucket drawn after it.
      f
        ..lastForm = null
        ..lastRun = null;
      return false;
    }
    final layout = pulled!.layout;
    // alloc: a pulled pass's first prepare
    f.offsets ??= _InstanceOffsets(layout);
    final buckets = f.buckets;
    // A blended draw's place in the pass changes the picture: from the
    // first, the pass keeps the plan's order. The draws left to their
    // records before it go after the buckets made so far, as a pass that
    // groups its draws draws them.
    if (!layout.keepOrder && !f.ordered && c.blended) {
      f.ordered = true;
      final after = f.restAfter;
      for (var k = 0; k < after.length; k++) {
        after[k] = f.ranges.length;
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
    // The marks hold the last bucket alone. A draw that the pass holds twice
    // can add to an earlier one.
    if (inOrder &&
        bucket != null &&
        !identical(bucket, f.ranges[f.ranges.length - 1])) {
      f.marks.walk = -1;
    }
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
      // The bucket of the key from the last walk while it holds the same
      // draws, with its views kept.
      final had = f.bucketPool[key];
      if (had != null &&
          identical(had.first, d) &&
          identical(had.scene, c.scene) &&
          had.pool == c.batch!.pool &&
          (c.tableSize > 0 || identical(had.arrays, c.arrays)) &&
          had.table.length == c.tableSize &&
          had.index == f.ranges.length) {
        bucket = had
          ..count = 0
          ..clusters = 0
          ..start = 0
          ..tableCount = 0;
      } else {
        if (f.bucketPool.length > 4096) f.bucketPool.clear();
        // alloc: a bucket that the last walk did not have
        bucket = f.bucketPool[key] = _PulledBucket(
          d,
          c.scene!,
          c.batch!.pool,
          c.arrays,
          f.ranges.length,
          c.tableSize,
        );
      }
      buckets[key] = bucket;
      f.ranges.add(bucket);
      if (i >= rowCount) f.restKeys.add(key);
    }
    f.cameraSource ??= c.blocks.camera;
    final t = f.table;
    final at = t.slotOf[d];
    var slot = at == null ? null : t.slots[at];
    if (slot != null && !identical(slot.form, c)) {
      t.leave(slot, _sharedRows);
      slot = null;
    }
    if (slot == null) {
      slot = _pulledJoin(f, d, c, i < rowCount ? i : -1, bounds);
    } else {
      slot.seen = t.walk;
    }
    if (i >= rowCount) f.restSlots.add(slot);
    if (c.tableSize > 0) _tablePlace(bucket, c, _sharedRows, slot.layers);
    t.member(
      m,
      slot.index,
      bucket.index,
      // A bucket that keeps the plan's order places each member's clusters
      // after the ones before it, as atomic appends would not.
      inOrder ? bucket.count : noClusterBase,
    );
    bucket.count += (c.batch!.indexCount + 191) ~/ 192;
    return true;
  }

  /// Gives draw [d] of pulled form [c] places in the tables of [f] and writes
  /// its rows. [row] is its place among the rows of a cascade pass with
  /// [bounds], or -1.
  _Slot _pulledJoin(
    _PulledFrame f,
    DrawPlan d,
    _PulledDraw c,
    int row,
    Float32List? bounds,
  ) {
    final t = f.table;
    final layout = pulled!.layout;
    final o = f.offsets!;
    final stride = layout.instanceRow.stride;
    final _Slot slot;
    if (t.freeSlots.isNotEmpty) {
      slot = t.slots[t.freeSlots.removeLast()];
    } else {
      // alloc: a pass holds more draws than before
      slot = _Slot(t.slots.length);
      t.slots.add(slot);
    }
    t.slotOf[d] = slot.index;
    slot
      ..draw = d
      ..form = c
      ..seen = t.walk;
    final at = slot.index * stride;
    t.instances.ensure(at + stride);
    final rows = t.instances.bytes..setRange(at, at + stride, c.row);
    final data = t.instances._data;
    if (bounds != null && row >= 0) {
      // The sphere of the mesh as the caster test takes it and its box.
      for (var k = 0; k < 4; k++) {
        data.setFloat32(
          at + o.sphere + k * 4,
          bounds[row * 10 + k],
          Endian.little,
        );
      }
      final b = slot.index * 32;
      t.boxes.ensure(b + 32);
      final box = t.boxes._data;
      for (var k = 0; k < 8; k++) {
        box.setFloat32(
          b + k * 4,
          k < 6 ? bounds[row * 10 + 4 + k] : 0,
          Endian.little,
        );
      }
      t.boxRanges.add(b, b + 32);
    }
    // The row of the draw's object: its vertex stage's block, or its pixel
    // stage's where only that one binds it (a skinned draw's vertex stage
    // reads positions skinning put in the world, its pixel stage the
    // object's colours).
    final blocks = c.blocks, shared = _sharedRows;
    final source = blocks.object ?? _emptyObject;
    final object = slot.object = shared.object(
      source,
      source.isEmpty ? _frameBlocks[source] ?? source : source,
      layout.objectRow.stride,
    );
    final base = slot.base = _pulledMaterial(shared, blocks.materialBase);
    final main = slot.main = _pulledMaterial(shared, blocks.materialMain);
    final layers = c.layers;
    slot
      ..layerBytes = layers.length
      ..layers = layers.isEmpty ? 0 : shared.putLayers(layers);
    // An instance block bound by role changes per frame. A kept block is in
    // the cached row already.
    final ib = blocks.instance;
    if (ib != null && ib.isEmpty) {
      final bytes = _frameBlocks[ib] ?? ib;
      _putInstanceRole(rows, at, bytes, o);
      slot
        ..role = ib
        ..roleBytes = bytes;
    }
    data
      ..setUint32(at + o.object, object.at ~/ object.bytes, Endian.little)
      ..setUint32(at + o.materialBase, (base?.at ?? 0) >> 2, Endian.little)
      ..setUint32(at + o.materialMain, (main?.at ?? 0) >> 2, Endian.little)
      ..setUint32(at + o.materialTextures, slot.layers >> 2, Endian.little);
    t.instanceRanges.add(at, at + stride);
    _pulledCounts[2]++;
    return slot;
  }

  /// Returns the material row of [block] in [t], made when new. A role takes
  /// its bytes of this frame.
  _BlockPlace? _pulledMaterial(_SharedRows t, Uint8List? block) {
    if (block == null) return null;
    return t.material(
      block,
      block.isEmpty ? _frameBlocks[block] ?? block : block,
    );
  }

  /// Writes the instance rows of [f] bound by role whose bytes this frame are
  /// not the bytes that they hold. With [every] it writes every one, for a
  /// plan whose blocks may change in place.
  void _pulledRoles(_PulledFrame f, bool every) {
    final t = f.table, frame = _frameBlocks, o = f.offsets;
    final counts = _pulledCounts;
    if (o != null) {
      final stride = pulled!.layout.instanceRow.stride;
      final rows = t.instances.bytes;
      final slots = t.roleSlots;
      for (var k = 0; k < slots.length; k++) {
        final s = slots[k];
        final role = s.role!;
        final bytes = frame[role] ?? role;
        if (!every && identical(bytes, s.roleBytes)) continue;
        final at = s.index * stride;
        // The cached row first, since the role's bytes of the last frame may
        // have been longer.
        rows.setRange(at, at + o.object, s.form!.row);
        _putInstanceRole(rows, at, bytes, o);
        s.roleBytes = bytes;
        t.instanceRanges.add(at, at + o.object);
        counts[3]++;
      }
    }
  }

  /// Writes the shared rows [t] bound by role whose bytes this frame are not
  /// the bytes that they hold. With [every] it writes every role row and
  /// every object row, for a plan whose blocks may change in place.
  void _sharedRoles(_SharedRows t, bool every) {
    final frame = _frameBlocks, counts = _pulledCounts;
    final objects = every ? t.objectPlaces : t.roleObjects;
    for (var k = 0; k < objects.length; k++) {
      final p = objects[k];
      final source = p.source;
      final bytes = source.isEmpty ? frame[source] ?? source : source;
      if (!every && identical(bytes, p.written)) continue;
      t.writeObject(p, bytes);
      counts[3]++;
    }
    final materials = t.roleMaterials;
    for (var k = 0; k < materials.length; k++) {
      final p = materials[k];
      final bytes = frame[p.source] ?? p.source;
      if (!every && identical(bytes, p.written)) continue;
      t.writeMaterial(p, bytes);
      counts[3]++;
    }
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
