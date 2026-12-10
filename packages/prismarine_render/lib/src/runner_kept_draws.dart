// Kept draws: a draw that the last run recorded in the same pass and that
// binds the same things is sent again from the engine's record of it, in one
// call for a run of such draws (flutter_gpu G21).
part of 'frame_runner.dart';

/// `PRISMARINE_KEPT_DRAWS`: `off` records every draw, `check` records every
/// draw and compares each draw that it would have sent again with its
/// record, `log` keeps draws and logs their counts every 240 runs.
final _keptMode = envVar('KEPT_DRAWS');

/// The places of a frame table: the ring's blocks of the frame, the pulled
/// buffers of a pass and the plan's buffers by the order of first use.
const _tableRing = 8, _tablePulled = 5, _tableMax = 256;

/// The passes of a draw whose records it keeps.
const _entriesPerDraw = 6;

/// The runs between two log lines of the modes `check` and `log`.
const _logRuns = 240;

/// The bytes of role places past which the places start over.
const _placesLimit = 1 << 20;

/// The state of a runner's kept draws: whether this run keeps them, the frame
/// table that its passes share with the pointers of a table and the places of
/// the plan's buffers, the parts of the frame stamp and the counts of the log.
final class _KeptState {
  bool keeping = false;
  final table = KeptList<gpu.DeviceBuffer?>();
  final tableScratch = Uint64List(_tableMax);
  final tablePlanBuffers = <String, int>{};

  /// The plan buffers with a place in the table.
  int tablePlaced = 0;
  final stamps = Int64List(6)..fillRange(0, 6, -2);
  int stamp = 0;

  /// True when a draw being recorded bound something that changes from run
  /// to run.
  bool unsteady = false;

  /// The pass whose draws are being recorded.
  _KeptPass? recording;

  /// The time in the engine's replays, in the records of draws and in the
  /// writes of the role places, for the log.
  final clock = Stopwatch()..start();
  int replayTicks = 0, recordTicks = 0, placeTicks = 0, recordStart = 0;

  /// The draws sent again from their records, recorded, not sent, compared
  /// and found different.
  int sent = 0, recorded = 0, missed = 0, checked = 0, differ = 0;

  /// The draws recorded since their pass's records were made in another
  /// stamp or generation, or had none, and since their record was unsteady.
  int stale = 0, fresh = 0, unsteadyRecords = 0, stampMoves = 0;

  /// The binds of a role that found no room in the places, and the buckets
  /// whose place, first cluster, cluster count or views changed.
  int roleMisses = 0, bucketMoves = 0;

  /// The moves of each part of the stamp: targets, none, block store, role
  /// places, cooked scenes let go and cooked scenes closed.
  final moves = Int32List(6);
}

/// The records of a render pass: the list of the last run, which draws are
/// sent from, and the list of this run.
final class _KeptPass {
  // alloc-cold: a pass's first run with kept draws.
  _KeptPass();

  var kept = gpu.DrawRecords(), next = gpu.DrawRecords();

  /// The generation of [kept] and the frame stamp of the run that made it.
  int gen = 0, stamp = -1;

  /// The length of [next] as this run made it so far.
  int length = 0;

  /// The run of records waiting to be sent: their first place in [kept],
  /// their count and the draws or bucket indices that they record.
  int first = -1;
  final draws = KeptList<DrawPlan?>();
  final buckets = KeptList<int>();

  /// The pulled frame of the pass in this run.
  _PulledPrepared? prepared;

  /// The plan buffers that [kept] binds to their end, with their sizes then.
  final sizeNames = KeptList<String>();
  final sizes = KeptList<int>();

  /// True once the check mode reported a difference in this pass.
  bool reported = false;
}

/// The record of a draw or a bucket in the list of a pass.
final class _KeptEntry {
  _KeptPass? pass;
  int gen = -1, at = 0;

  /// The run that last recorded or sent the draw through this entry.
  int run = -1;
  bool steady = false;

  /// A bucket's place, arrays, first cluster and the lengths of the pulled
  /// views and of its cluster view when it was recorded.
  Object? arrays;
  int index = 0, start = 0;
  int instances = 0, objects = 0, materials = 0, clusterBytes = 0;
}

extension _RunnerKeptDraws on FrameRunner {
  /// Logs the counts of kept draws of the last [_logRuns] runs in the modes `check`
  /// and `log`.
  void _keptLog() {
    if (_runs % _logRuns != 0 || (_keptMode != 'check' && _keptMode != 'log')) {
      return;
    }
    _keptLogNow();
  }

  // alloc-cold: every 240 runs in the modes check and log.
  void _keptLogNow() {
    warn?.call(
      'renderer: kept draws in $_logRuns runs: ${_kept.sent} sent again, '
      '${_kept.recorded} recorded, ${_kept.missed} not sent, '
      '${_kept.checked} compared, ${_kept.differ} differ; not sent: '
      '${_kept.fresh} new, ${_kept.stale} stale, ${_kept.unsteadyRecords} '
      'unsteady, the stamp moved ${_kept.stampMoves} times '
      '(${_kept.moves.join(' ')}), ${_kept.roleMisses} roles outside the '
      'places, ${_kept.bucketMoves} buckets moved; a run: '
      '${_keptMs(_kept.replayTicks)} ms in replays, '
      '${_keptMs(_kept.recordTicks)} ms in records, '
      '${_keptMs(_kept.placeTicks)} ms in role places',
    );
    _kept
      ..sent = 0
      ..recorded = 0
      ..missed = 0
      ..checked = 0
      ..differ = 0
      ..fresh = 0
      ..stale = 0
      ..unsteadyRecords = 0
      ..stampMoves = 0
      ..roleMisses = 0
      ..bucketMoves = 0
      ..replayTicks = 0
      ..recordTicks = 0
      ..placeTicks = 0
      ..moves.fillRange(0, 6, 0);
  }

  /// Returns the frame stamp, raised whenever a draw that is the same object
  /// may bind other textures, buffers or blocks than its record holds.
  int _keptStampNow() {
    final k = _kept.stamps;
    final epoch = _store?.epoch ?? -1;
    final places = _host?.placesGen ?? -1;
    final scenes = pulled?._scenes.epoch ?? -1;
    if (k[0] != _texGen ||
        k[1] != 0 ||
        k[2] != epoch ||
        k[3] != places ||
        k[4] != _pulledScenesFreed ||
        k[5] != scenes) {
      final m = _kept.moves;
      if (k[0] != _texGen) m[0]++;
      if (k[1] != 0) m[1]++;
      if (k[2] != epoch) m[2]++;
      if (k[3] != places) m[3]++;
      if (k[4] != _pulledScenesFreed) m[4]++;
      if (k[5] != scenes) m[5]++;
      k
        ..[0] = _texGen
        ..[1] = 0
        ..[2] = epoch
        ..[3] = places
        ..[4] = _pulledScenesFreed
        ..[5] = scenes;
      _kept.stamp++;
      _kept.stampMoves++;
    }
    return _kept.stamp;
  }

  /// Returns true when the draws of [plan] may be kept: the engine keeps
  /// draws, the plan's blocks do not change once made and no trace logs each
  /// draw.
  bool _keepsDraws(FramePlan plan) =>
      _keptMode != 'off' &&
      plan.fixedBlocks &&
      keepBlocks &&
      !FrameRunner.trace &&
      gpu.prismarineKeptDrawsSupported;

  /// Fills the places of the frame table that every pass of this run shares:
  /// the ring's blocks and the plan's buffers.
  void _keptTable(FramePlan plan, UniformRing host) {
    final t = _kept.table;
    if (t.length < _tableRing + _tablePulled) {
      t.length = _tableRing + _tablePulled;
    }
    final blocks = host.frameBlocks;
    for (var i = 0; i < _tableRing; i++) {
      t[i] = i < blocks.length ? blocks[i] : null;
    }
    for (var i = 0; i < _tablePulled; i++) {
      t[_tableRing + i] = null;
    }
    t.length = _tableRing + _tablePulled + _kept.tablePlaced;
    for (var i = _tableRing + _tablePulled; i < t.length; i++) {
      t[i] = null;
    }
    for (final name in plan.buffers.keys) {
      final at = _kept.tablePlanBuffers[name] ?? _newTablePlace(name, t);
      if (at >= 0) t[at] = _current[name];
    }
  }

  // alloc-cold: a plan buffer's first run.
  int _newTablePlace(String name, KeptList<gpu.DeviceBuffer?> t) {
    final at = _tableRing + _tablePulled + _kept.tablePlaced;
    if (at >= _tableMax) return _kept.tablePlanBuffers[name] = -1;
    _kept.tablePlanBuffers[name] = at;
    _kept.tablePlaced++;
    t.add(null);
    return at;
  }

  /// Starts the records of [p] in [pass] for this run, with the pulled
  /// buffers of [prepared]. Returns null when the pass keeps no records.
  _KeptPass? _keptBegin(
    gpu.RenderPass pass,
    _PassCache p,
    _PulledPrepared? prepared,
  ) {
    if (!_kept.keeping) return null;
    // alloc: a pass's first run with kept draws
    final k = p.kept ??= _KeptPass();
    final t = _kept.table;
    if (prepared != null) {
      t
        ..[_tableRing] = prepared.instances.buffer
        ..[_tableRing + 1] = prepared.objects.buffer
        ..[_tableRing + 2] = prepared.materials.buffer
        ..[_tableRing + 3] = prepared.args.buffer
        ..[_tableRing + 4] = prepared.clusters;
    } else {
      for (var i = 0; i < _tablePulled; i++) {
        t[_tableRing + i] = null;
      }
    }
    pass
      ..setFrameTable(t, _kept.tableScratch)
      ..record(k.next..clear());
    k
      ..length = 0
      ..first = -1
      ..prepared = prepared;
    k.draws.clear();
    k.buckets.clear();
    // The sizes that the records depend on stay while the records do.
    if (k.stamp != _keptStampNow() || !_keptSizesHold(k)) {
      k.gen++;
      k.sizeNames.clear();
      k.sizes.clear();
    }
    _kept.recording = k;
    return k;
  }

  /// Returns true when the plan buffers that the records of [k] bind to their
  /// end have the sizes they had.
  bool _keptSizesHold(_KeptPass k) {
    for (var i = 0; i < k.sizeNames.length; i++) {
      if (_bufferSizes[k.sizeNames[i]] != k.sizes[i]) return false;
    }
    return true;
  }

  /// Notes that the pass being recorded binds the plan buffer [name] to its
  /// end, which its records depend on.
  void _keptSize(String name) {
    final k = _kept.recording;
    if (k == null) return;
    final names = k.sizeNames;
    for (var i = 0; i < names.length; i++) {
      if (identical(names[i], name) || names[i] == name) return;
    }
    names.add(name);
    k.sizes.add(_bufferSizes[name] ?? -1);
  }

  /// Sends the waiting records, ends the recording and makes this run's list
  /// the one that the next run sends from.
  void _keptEnd(gpu.RenderPass pass, _KeptPass k, UniformRing host) {
    _keptFlush(pass, k, host);
    _kept.recording = null;
    pass.stopRecording();
    final made = k.next;
    k
      ..next = k.kept
      ..kept = made
      ..gen = k.gen + 1
      ..stamp = _kept.stamp;
  }

  /// Records [d] into [pass], or sends its record again when it holds.
  void _keptDraw(
    gpu.RenderPass pass,
    DrawPlan d,
    UniformRing host,
    _PassState state,
    _KeptPass k,
  ) {
    final e = _entryOf(_cacheOf(d), k);
    _keptWhy(e, k);
    if (identical(e.pass, k) && e.gen == k.gen && e.steady) {
      if (_keptMode == 'check') {
        _keptFlush(pass, k, host);
        final at = e.at;
        _keptRecordDraw(pass, d, host, state, k, e);
        _keptCompare(k, e, at, d.label);
        return;
      }
      _keptWait(pass, k, host, e.at, d, -1);
      return;
    }
    _keptFlush(pass, k, host);
    _keptRecordDraw(pass, d, host, state, k, e);
  }

  /// Records bucket [i] of [p] into [pass], or sends its record again when
  /// it holds.
  void _keptBucket(
    gpu.RenderPass pass,
    _PulledPrepared p,
    int i,
    UniformRing host,
    _KeptPass k,
  ) {
    final b = p.ranges[i];
    if (b.clusters == 0) return;
    final e = _cacheOf(b.first).bucketKept;
    _keptWhy(e, k);
    final holds =
        identical(e.pass, k) &&
        e.gen == k.gen &&
        e.steady &&
        e.index == b.index &&
        identical(e.arrays, b.arrays) &&
        e.start == b.start &&
        e.instances == p.instances.lengthInBytes &&
        e.objects == p.objects.lengthInBytes &&
        e.materials == p.materials.lengthInBytes &&
        e.clusterBytes == _clusterViewBytes(p, b);
    if (!holds && identical(e.pass, k) && e.gen == k.gen && e.steady) {
      _kept.bucketMoves++;
    }
    if (holds) {
      if (_keptMode == 'check') {
        _keptFlush(pass, k, host);
        final at = e.at;
        _keptRecordBucket(pass, p, i, host, k);
        _keptCompare(k, e, at, b.first.label);
        return;
      }
      _keptWait(pass, k, host, e.at, null, i);
      return;
    }
    _keptFlush(pass, k, host);
    _keptRecordBucket(pass, p, i, host, k);
  }

  /// Returns [ticks] of the kept clock as ms a run of the log.
  String _keptMs(int ticks) =>
      (ticks / _kept.clock.frequency * 1000 / _logRuns).toStringAsFixed(2);

  /// Returns the record entry of the draw of [c] in the pass of [k]. A draw
  /// keeps an entry for each of up to [_entriesPerDraw] passes, such as a
  /// mesh in its shadow, depth and main passes. Another pass takes the entry
  /// that was used longest ago.
  _KeptEntry _entryOf(_DrawCache c, _KeptPass k) {
    final entries = c.kept;
    var oldest = 0;
    for (var i = 0; i < c.keptCount; i++) {
      final e = entries[i]!;
      if (identical(e.pass, k)) return e;
      if (e.run < entries[oldest]!.run) oldest = i;
    }
    if (c.keptCount < _entriesPerDraw) {
      // alloc: a draw's first record in another pass
      return entries[c.keptCount++] = _KeptEntry();
    }
    return entries[oldest]!;
  }

  /// Counts the reason that [e] is not sent again, for the log.
  void _keptWhy(_KeptEntry e, _KeptPass k) {
    if (!identical(e.pass, k)) {
      _kept.fresh++;
    } else if (e.gen != k.gen) {
      _kept.stale++;
    } else if (!e.steady) {
      _kept.unsteadyRecords++;
    }
  }

  /// Returns the length of the cluster view of bucket [b] of [p], as
  /// [_pulledRecordOne] binds it. The cluster buffers of the frames may
  /// differ in size.
  int _clusterViewBytes(_PulledPrepared p, _PulledBucket b) =>
      (b.capacity * 8).clamp(8, p.clusters.sizeInBytes - b.start * 8);

  /// Adds the record at [at] of the last list to the run waiting to be sent,
  /// for the draw [d] or the bucket [bucket]. A record that does not follow
  /// the run sends the run first.
  void _keptWait(
    gpu.RenderPass pass,
    _KeptPass k,
    UniformRing host,
    int at,
    DrawPlan? d,
    int bucket,
  ) {
    if (k.first >= 0 && at != k.first + k.draws.length) {
      _keptFlush(pass, k, host);
    }
    if (k.first < 0) k.first = at;
    k.draws.add(d);
    k.buckets.add(bucket);
  }

  /// Sends the waiting run. A record that the engine could not send, and
  /// those after it, are recorded as new draws.
  void _keptFlush(gpu.RenderPass pass, _KeptPass k, UniformRing host) {
    final n = k.draws.length;
    if (n == 0) return;
    final from = k.length;
    final t0 = _kept.clock.elapsedTicks;
    final sent = pass.replay(k.kept, k.first, n);
    _kept.replayTicks += _kept.clock.elapsedTicks - t0;
    k.length += sent;
    for (var j = 0; j < sent; j++) {
      final d = k.draws[j];
      final e = d != null
          ? _entryOf(_cacheOf(d), k)
          : _cacheOf(k.prepared!.ranges[k.buckets[j]].first).bucketKept;
      e
        ..run = _runs
        ..gen = k.gen + 1
        ..at = from + j;
    }
    k.first = -1;
    if (sent < n) {
      _kept.missed += n - sent;
      for (var j = sent; j < n; j++) {
        final d = k.draws[j];
        if (d != null) {
          _keptRecordDraw(
            pass,
            d,
            host,
            _passState,
            k,
            _entryOf(_cacheOf(d), k),
          );
        } else {
          _keptRecordBucket(pass, k.prepared!, k.buckets[j], host, k);
        }
      }
    }
    _kept.sent += sent;
    k.draws.clear();
    k.buckets.clear();
  }

  void _keptRecordDraw(
    gpu.RenderPass pass,
    DrawPlan d,
    UniformRing host,
    _PassState state,
    _KeptPass k,
    _KeptEntry e,
  ) {
    final before = _keptBefore(k);
    _drawOne(pass, d, host, state);
    _keptAfter(k, e, before);
  }

  void _keptRecordBucket(
    gpu.RenderPass pass,
    _PulledPrepared p,
    int i,
    UniformRing host,
    _KeptPass k,
  ) {
    final b = p.ranges[i];
    final e = _cacheOf(b.first).bucketKept;
    final before = _keptBefore(k);
    _pulledRecordOne(pass, p, i, host);
    _keptAfter(k, e, before);
    e
      ..arrays = b.arrays
      ..index = b.index
      ..start = b.start
      ..instances = p.instances.lengthInBytes
      ..objects = p.objects.lengthInBytes
      ..materials = p.materials.lengthInBytes
      ..clusterBytes = _clusterViewBytes(p, b);
  }

  /// Starts the record of one draw. Returns the length of this run's list.
  int _keptBefore(_KeptPass k) {
    _kept.unsteady = false;
    _kept.recordStart = _kept.clock.elapsedTicks;
    return k.length;
  }

  /// Notes the place of the draw just recorded in this run's list. The
  /// record is steady when the draw made one engine draw and bound nothing
  /// that changes from run to run.
  void _keptAfter(_KeptPass k, _KeptEntry e, int before) {
    _kept.recordTicks += _kept.clock.elapsedTicks - _kept.recordStart;
    final after = k.next.length;
    k.length = after;
    e
      ..pass = k
      ..run = _runs
      ..gen = k.gen + 1
      ..at = before
      ..steady = after == before + 1 && !_kept.unsteady;
    _kept.recorded++;
  }

  /// Compares the record just made for [e] with the one at [at] of the last
  /// list and reports the first difference of the pass once.
  void _keptCompare(_KeptPass k, _KeptEntry e, int at, String label) {
    if (e.at != k.length - 1) return;
    final part = k.next.same(e.at, k.kept, at);
    _kept.checked++;
    if (part == 0) return;
    _kept.differ++;
    if (k.reported) return;
    k.reported = true;
    _keptReport(label, part);
  }

  // alloc-cold: once per pass whose records differ in the check mode.
  void _keptReport(String label, int part) {
    warn?.call(
      'renderer: kept draws: the record of $label differs in part $part '
      'from the one it would have sent again',
    );
  }
}
