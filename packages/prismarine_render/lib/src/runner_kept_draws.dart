// Kept draws: a draw that the last run recorded in the same pass and that
// binds the same things is sent again from the engine's record of it, in one
// call for a run of such draws (flutter_gpu G21).
part of 'frame_runner.dart';

/// `PRISMARINE_KEPT_DRAWS`: `off` records every draw, `check` records every
/// draw and compares each draw that it would have sent again with its
/// record, `log` keeps draws and logs their counts every 240 runs.
final _keptMode = envVar('KEPT_DRAWS');

/// The places of a frame table: the buffer of the role places of the frame,
/// the pulled buffers of a pass and the plan's buffers by the order of first
/// use.
const _tableRoles = 1, _tablePulled = 5;

/// The places of the frame table. Each per-caster plan buffer takes one: a
/// heavy scene names over 500, and the draws that bind a buffer without a
/// place are recorded anew in every frame. An engine that makes the table for
/// every pass keeps 512.
final _tableMax = gpu.prismarineFrameTableVersionsSupported ? 4096 : 512;

/// The passes of a draw whose records it keeps.
const _entriesPerDraw = 6;

/// True when the log of kept draws counts the passes whose every draw was
/// sent again.
final _keptTally = _keptMode == 'log';

/// `PRISMARINE_KEPT_PASSES`: `off` sends the records of a pass whose every
/// draw is sent again as replays. By default such a pass of at least
/// [_wholeMin] records is sent as one kept unit where the engine keeps them.
final _wholePasses =
    envVar('KEPT_PASSES') != 'off' && gpu.prismarinePassRecordsSupported;

/// The fewest records of a pass sent as one kept unit.
const _wholeMin = 16;

/// The runs between two log lines of the modes `check` and `log`.
const _logRuns = 240;

/// The bytes of role places past which the places start over.
const _placesLimit = 1 << 20;

/// The records that a run makes beyond the draws that it sends again.
const _recordBudget = 64;

/// The state of a runner's kept draws: whether this run keeps them, the frame
/// table that its passes share with the pointers of a table and the places of
/// the plan's buffers, the parts of the frame stamp and the counts of the log.
final class _KeptState {
  bool keeping = false;
  final table = KeptList<gpu.DeviceBuffer?>();
  final tableScratch = Uint64List(_tableMax);

  /// The places of the plan buffers that recorded draws bind, or -1 for such
  /// a buffer that waits for a place. A buffer that only dispatches bind has
  /// no entry and no place.
  final tablePlanBuffers = <String, int>{};

  /// The places of the table made for plan buffers, used or free.
  int tablePlaced = 0;

  /// The plan buffers that the runner let go of while they had a place. Such
  /// a buffer keeps its place when the plan names it again. Another buffer
  /// takes the place when the table is full. Each such reuse moves the frame
  /// stamp and [placesReused] counts them.
  final droppedPlaced = KeptList<String>();
  int placesReused = 0;

  /// The records of each pass by its name, which a pass that the plan sends
  /// anew under the same name and with the same formats takes over.
  final byName = <String, _KeptPass>{};
  final stamps = Int64List(6)..fillRange(0, 6, -2);
  int stamp = 0;

  /// True when a draw being recorded bound something that changes from run
  /// to run.
  bool unsteady = false;

  /// The version of [table] for the engine, new whenever a place may hold
  /// another buffer.
  int tableVersion = 0;

  /// The binds that made a record unsteady, by kind, for the log: a role's
  /// texel bytes, a plan buffer without a place, a pulled role's texel bytes,
  /// a grown inline block, a new inline block, a role in the ring, a block of
  /// the ring bound again, a new block in the ring, a role outside the
  /// places.
  final unsteadyWhy = List<int>.filled(10, 0);

  /// Marks the draw being recorded unsteady for the reason [why].
  void unsteadyBy(int why) {
    unsteady = true;
    if (_keptMode == 'log') unsteadyWhy[why]++;
  }

  /// True while a draw is recorded. A draw without a record skips the
  /// bookkeeping of its binds.
  bool recordingDraw = false;

  /// The inline buffers that the draw being recorded bound from the runner's
  /// buffers of earlier runs.
  final bound = KeptList<_InlineBuffer>();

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
  /// whose place, arrays or table changed.
  int roleMisses = 0, bucketMoves = 0;

  /// The records that this run may still make and the draws sent again in
  /// the last run.
  int budget = 0, sentRun = 0;

  /// The counts of the last run: the draws sent again, recorded and drawn
  /// without a record, the draws new to their pass, those whose entry another
  /// pass took, those whose records went stale and the unsteady records.
  final runCounts = Int32List(7);
  final counts = Int32List(7);

  /// The moves of each part of the stamp: targets, reused table places, block
  /// store, role places, cooked scenes let go and cooked scenes closed.
  final moves = Int32List(6);

  /// For the log, the render passes that kept records, those whose every
  /// draw was sent again and the draws sent again in those.
  int passes = 0, passesWhole = 0, sentWhole = 0;

  /// For the log, the ticks of the passes and of their draws, of all passes
  /// and of the whole ones.
  int passTicks = 0, passWholeTicks = 0, drawTicks = 0, drawWholeTicks = 0;

  /// The ticks at the start of the pass being recorded and of its draws.
  int passAt = 0, drawsAt = 0;

  /// The passes sent as one kept unit.
  int wholes = 0;

  /// The first three [counts] at the start of the draws of the pass.
  final countsAt = Int32List(3);
}

/// The records of a render pass: the list of the last run, which draws are
/// sent from, and the list of this run.
final class _KeptPass {
  // alloc-cold: a pass's first run with kept draws.
  _KeptPass(this.shape);

  /// The formats of the attachments that the records were made for.
  final _PassShape? shape;

  /// The run that last recorded into the pass.
  int run = -1;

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
  final entries = KeptList<_KeptEntry>();

  /// The pulled frame of the pass in this run.
  _PulledPrepared? prepared;

  /// The plan buffers that [kept] binds to their end, with their sizes then.
  final sizeNames = KeptList<String>();
  final sizes = KeptList<int>();

  /// The names of [sizeNames], looked up once a bind of a recorded draw:
  /// a scan of the names with string compares took about a twentieth of the
  /// UI thread in a heavy scene on the RTX.
  final sizeNamed = KeptSet<String>();

  /// True once the check mode reported a difference in this pass.
  bool reported = false;

  /// True while the pass appends the draws that it sends to [next].
  bool on = false;

  /// The kept units of the pass, made at its first whole replay.
  gpu.PassRecords? whole;
}

// alloc-cold: a draw's first record that binds inline buffers.
KeptList<_InlineBuffer> _newInlineList() => KeptList<_InlineBuffer>();

/// The record of a draw or a bucket in the list of a pass.
final class _KeptEntry {
  _KeptPass? pass;
  int gen = -1, at = 0;

  /// The run that last recorded or sent the draw through this entry.
  int run = -1;
  bool steady = false;

  /// A bucket's place, arrays, the version of its table, the sizes of the
  /// pulled buffers that it binds whole and the offset of its cluster view
  /// when it was recorded.
  Object? arrays;
  int index = 0, tableVersion = 0;
  int instances = 0, objects = 0, materials = 0, clusters = 0;
  int clusterOffset = 0;

  /// The inline buffers that the record binds. The record is sent again only
  /// while the runner keeps all of them.
  KeptList<_InlineBuffer>? inline;
}

extension _RunnerKeptDraws on FrameRunner {
  /// Keeps the counts of this run and logs the counts of kept draws of the
  /// last [_logRuns] runs in the modes `check` and `log`.
  void _keptLog() {
    _kept.runCounts.setAll(0, _kept.counts);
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
      '${_keptMs(_kept.placeTicks)} ms in role places; unsteady binds by '
      'kind ${_kept.unsteadyWhy.join(' ')}; the table holds '
      '${_kept.tablePlaced} plan buffers, unplaced '
      '${_kept.tablePlanBuffers.entries.where((e) => e.value < 0).map((e) => e.key).take(12).join(' ')}; '
      'GPU objects made: ${gpu.GpuMemory.takeMade()}; passes a run: '
      '${(_kept.passes / _logRuns).toStringAsFixed(1)}, every draw sent '
      'again in ${(_kept.passesWhole / _logRuns).toStringAsFixed(1)} with '
      '${(_kept.sentWhole / _logRuns).toStringAsFixed(0)} draws; '
      '${_keptMs(_kept.passTicks)} ms in passes, '
      '${_keptMs(_kept.passWholeTicks)} ms in whole ones, '
      '${_keptMs(_kept.drawTicks)} ms in their draws, '
      '${_keptMs(_kept.drawWholeTicks)} ms in those of whole ones; '
      '${(_kept.wholes / _logRuns).toStringAsFixed(1)} sent as kept units',
    );
    _kept
      ..wholes = 0
      ..passes = 0
      ..passesWhole = 0
      ..sentWhole = 0
      ..passTicks = 0
      ..passWholeTicks = 0
      ..drawTicks = 0
      ..drawWholeTicks = 0;
    _kept.unsteadyWhy.fillRange(0, _kept.unsteadyWhy.length, 0);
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

  /// Notes the start of the draws of a render pass for the log.
  void _keptTallyDraws() {
    final c = _kept.counts;
    _kept
      ..drawsAt = _kept.clock.elapsedTicks
      ..countsAt[0] = c[0]
      ..countsAt[1] = c[1]
      ..countsAt[2] = c[2];
  }

  /// Counts a render pass with kept records for the log. A pass is whole
  /// when every draw that it sent was sent again.
  void _keptTallyPass() {
    final now = _kept.clock.elapsedTicks;
    final c = _kept.counts, at = _kept.countsAt;
    _kept
      ..passes += 1
      ..passTicks += now - _kept.passAt
      ..drawTicks += now - _kept.drawsAt;
    if (c[0] > at[0] && c[1] == at[1] && c[2] == at[2]) {
      _kept
        ..passesWhole += 1
        ..sentWhole += c[0] - at[0]
        ..passWholeTicks += now - _kept.passAt
        ..drawWholeTicks += now - _kept.drawsAt;
    }
  }

  /// Returns the frame stamp, raised whenever a draw that is the same object
  /// may bind other textures, buffers or blocks than its record holds.
  int _keptStampNow() {
    final k = _kept.stamps;
    final epoch = _store?.epoch ?? -1;
    final places = _host?.placesGen ?? -1;
    final scenes = pulled?._scenes.epoch ?? -1;
    final reused = _kept.placesReused;
    if (k[0] != _texGen ||
        k[1] != reused ||
        k[2] != epoch ||
        k[3] != places ||
        k[4] != _pulledScenesFreed ||
        k[5] != scenes) {
      final m = _kept.moves;
      if (k[0] != _texGen) m[0]++;
      if (k[1] != reused) m[1]++;
      if (k[2] != epoch) m[2]++;
      if (k[3] != places) m[3]++;
      if (k[4] != _pulledScenesFreed) m[4]++;
      if (k[5] != scenes) m[5]++;
      k
        ..[0] = _texGen
        ..[1] = reused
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
  /// the buffer of the role places and the plan's buffers.
  void _keptTable(FramePlan plan, UniformRing host) {
    _kept.tableVersion++;
    _kept
      ..counts.fillRange(0, 7, 0)
      ..budget = _recordBudget + _kept.sentRun
      ..sentRun = 0;
    final t = _kept.table;
    if (t.length < _tableRoles + _tablePulled) {
      t.length = _tableRoles + _tablePulled;
    }
    t[0] = host.placeBuffer;
    for (var i = 0; i < _tablePulled; i++) {
      t[_tableRoles + i] = null;
    }
    t.length = _tableRoles + _tablePulled + _kept.tablePlaced;
    for (var i = _tableRoles + _tablePulled; i < t.length; i++) {
      t[i] = null;
    }
    for (final name in plan.buffers.keys) {
      var at = _kept.tablePlanBuffers[name];
      if (at == null) continue;
      if (at < 0) at = _placeFor(name, t);
      if (at >= 0) t[at] = _current[name];
    }
  }

  /// Gives the plan buffer [name] a place in the table [t]: a new one while
  /// the table has room, else the place of a buffer that the runner let go
  /// of and the plan has not named since. The records made before then bind
  /// another buffer at a reused place, and the frame stamp moves. Returns -1
  /// when no place is free.
  int _placeFor(String name, KeptList<gpu.DeviceBuffer?> t) {
    final made = _tableRoles + _tablePulled + _kept.tablePlaced;
    if (made < _tableMax) {
      _kept.tablePlaced++;
      // alloc: a plan buffer's first place in the table
      t.add(null);
      return _kept.tablePlanBuffers[name] = made;
    }
    final dropped = _kept.droppedPlaced;
    while (dropped.isNotEmpty) {
      final old = dropped.removeLast();
      if (_bufferRun.containsKey(old)) continue;
      final at = _kept.tablePlanBuffers.remove(old);
      if (at == null || at < 0) continue;
      _kept.placesReused++;
      return _kept.tablePlanBuffers[name] = at;
    }
    return -1;
  }

  /// Notes that the draw being recorded binds the plan buffer [name] without
  /// a place in the frame table. The record binds another buffer in the next
  /// run. The buffer gets a place in the next run's table.
  void _keptUnplaced(String name) {
    _kept.unsteadyBy(1);
    // alloc: a plan buffer's first bind by a recorded draw
    _kept.tablePlanBuffers[name] ??= -1;
  }

  /// Notes that the runner let go of the plan buffer [name]. Its place stays
  /// its own until another buffer needs it.
  void _freePlace(String name) {
    final at = _kept.tablePlanBuffers[name];
    if (at == null) return;
    if (at < 0) {
      _kept.tablePlanBuffers.remove(name);
      return;
    }
    _kept.droppedPlaced.add(name);
  }

  /// Starts the records of [p], the pass named [name], in [pass] for this run,
  /// with the pulled buffers of [prepared]. Returns null when the pass keeps
  /// no records, as a second pass of the run with the records of another.
  _KeptPass? _keptBegin(
    gpu.RenderPass pass,
    _PassCache p,
    _PulledPrepared? prepared,
    String name,
  ) {
    if (!_kept.keeping) return null;
    final k = p.kept ??= _keptPassOf(p, name);
    if (k.run == _runs) return null;
    k.run = _runs;
    final t = _kept.table;
    if (prepared != null) {
      _keptPlace(t, 0, prepared.instances.buffer);
      _keptPlace(t, 1, prepared.objects.buffer);
      _keptPlace(t, 2, prepared.materials.buffer);
      _keptPlace(t, 3, prepared.args.buffer);
      _keptPlace(t, 4, prepared.clusters);
    } else {
      for (var i = 0; i < _tablePulled; i++) {
        _keptPlace(t, i, null);
      }
    }
    // The passes of a run share the table while its places hold the same
    // buffers: only the pulled passes change their five places.
    pass
      ..setFrameTableVersion(t, _kept.tableScratch, _kept.tableVersion)
      ..record(k.next..clear());
    k
      ..on = true
      ..length = 0
      ..first = -1
      ..prepared = prepared;
    k.draws.clear();
    k.buckets.clear();
    k.entries.clear();
    // The sizes that the records depend on stay while the records do.
    if (k.stamp != _keptStampNow() || !_keptSizesHold(k)) {
      k.gen++;
      k.sizeNames.clear();
      k.sizes.clear();
      k.sizeNamed.clear();
    }
    _kept.recording = k;
    return k;
  }

  /// Puts [b] at the pulled place [i] of [t], with a new table version when
  /// the place held another buffer.
  void _keptPlace(KeptList<gpu.DeviceBuffer?> t, int i, gpu.DeviceBuffer? b) {
    if (identical(t[_tableRoles + i], b)) return;
    t[_tableRoles + i] = b;
    _kept.tableVersion++;
  }

  /// Returns the records of a pass named [name] that the last run recorded
  /// with the formats of [p] and that this run has not, else new records.
  /// The draws that the plan keeps then go on being sent again while it sends
  /// their pass anew.
  _KeptPass _keptPassOf(_PassCache p, String name) {
    final had = _kept.byName[name];
    if (had != null && had.run == _runs - 1 && had.shape == p.shape) {
      return had;
    }
    // alloc: a pass's first run with kept draws or with other formats
    return _kept.byName[name] = _KeptPass(p.shape);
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
    if (k == null || !_kept.recordingDraw) return;
    if (!k.sizeNamed.add(name)) return;
    k.sizeNames.add(name);
    k.sizes.add(_bufferSizes[name] ?? -1);
  }

  /// Sends the waiting records, ends the recording and makes this run's list
  /// the one that the next run sends from.
  void _keptEnd(gpu.RenderPass pass, _KeptPass k, UniformRing host) {
    _keptFlush(pass, k, host, end: true);
    _kept.recording = null;
    pass.stopRecording();
    k.on = false;
    if (_keptTally) _keptTallyPass();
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
    final c = _cacheOf(d);
    if (_keptNew(c)) {
      _keptFlush(pass, k, host);
      _keptOff(pass, k);
      _drawOne(pass, d, host, state);
      return;
    }
    // Vertices by role are new bytes in each run, which a record cannot send
    // again. The draw keeps its setup and goes without a record.
    if (d.geometry case InlineGeometry(:final bytes) when bytes.isEmpty) {
      _kept.counts[2]++;
      _keptFlush(pass, k, host);
      _keptOff(pass, k);
      _drawOne(pass, d, host, state);
      return;
    }
    final e = _entryOf(c, k);
    _keptWhy(e, k);
    if (identical(e.pass, k) &&
        e.gen == k.gen &&
        e.steady &&
        _keptInlineHeld(e)) {
      if (_keptMode == 'check') {
        _keptFlush(pass, k, host);
        final at = e.at;
        _keptRecordDraw(pass, d, host, state, k, e);
        _keptCompare(k, e, at, d.label);
        return;
      }
      _keptWait(pass, k, host, e, d, -1);
      return;
    }
    _keptFlush(pass, k, host);
    if (_keptLazy(c, e, k)) {
      _keptOff(pass, k);
      _drawOne(pass, d, host, state);
      _keptSeen(e, k);
      return;
    }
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
    final c = _cacheOf(b.first);
    if (_keptNew(c)) {
      _keptFlush(pass, k, host);
      _keptOff(pass, k);
      _pulledRecordOne(pass, p, i, host);
      return;
    }
    // alloc: a bucket's first record
    final e = c.bucketKept ??= _KeptEntry();
    _keptWhy(e, k);
    final held = _keptInlineHeld(e);
    final holds =
        identical(e.pass, k) &&
        e.gen == k.gen &&
        e.steady &&
        held &&
        e.index == b.index &&
        identical(e.arrays, b.arrays) &&
        e.tableVersion == b.tableVersion &&
        e.instances == p.instances.lengthInBytes &&
        e.objects == p.objects.lengthInBytes &&
        e.materials == p.materials.lengthInBytes &&
        e.clusters == p.clusterView.lengthInBytes &&
        e.clusterOffset == _pulledClusterOffset(b);
    if (!holds && identical(e.pass, k) && e.gen == k.gen && e.steady && held) {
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
      _keptWait(pass, k, host, e, null, i);
      return;
    }
    _keptFlush(pass, k, host);
    if (_keptLazy(c, e, k)) {
      _keptOff(pass, k);
      _pulledRecordOne(pass, p, i, host);
      _keptSeen(e, k);
      return;
    }
    _keptRecordBucket(pass, p, i, host, k);
  }

  /// Returns true when the draw of [c] is drawn first in this run. It then
  /// goes to its pass without a record and without entries, since a draw that
  /// the plan makes again in each run is not drawn twice.
  bool _keptNew(_DrawCache c) {
    if (c.keptFirst < 0) c.keptFirst = _runs;
    if (c.keptFirst != _runs) return false;
    _kept.counts[2]++;
    _kept.counts[3]++;
    return true;
  }

  /// Returns true when the draw of [c] with the entry [e] goes to [k]'s pass
  /// without a record: the last run did not draw it in that pass, or this run
  /// made as many records as it may. The records after a stamp moved then
  /// spread over several runs.
  bool _keptLazy(_DrawCache c, _KeptEntry e, _KeptPass k) {
    // A draw of the last run without an entry in this pass yet counts as one
    // that the last run drew in it.
    final last = identical(e.pass, k)
        ? e.run == _runs - 1
        : e.pass == null && c.keptFirst == _runs - 1;
    if (!last || _kept.budget <= 0) {
      _kept.counts[2]++;
      return true;
    }
    _kept.budget--;
    return false;
  }

  /// Notes that the draw of [e] went to [k]'s pass in this run without a
  /// record.
  void _keptSeen(_KeptEntry e, _KeptPass k) {
    e
      ..pass = k
      ..run = _runs
      ..gen = -1
      ..steady = false;
  }

  /// Stops the pass of [k] from appending the draws that it sends.
  void _keptOff(gpu.RenderPass pass, _KeptPass k) {
    if (!k.on) return;
    pass.stopRecording();
    k.on = false;
  }

  /// Makes the pass of [k] append the draws that it sends to [_KeptPass.next].
  void _keptOn(gpu.RenderPass pass, _KeptPass k) {
    if (k.on) return;
    pass.record(k.next);
    k.on = true;
  }

  /// Returns [ticks] of the kept clock as ms a run of the log.
  String _keptMs(int ticks) =>
      (ticks / _kept.clock.frequency * 1000 / _logRuns).toStringAsFixed(2);

  /// Returns the record entry of the draw of [c] in the pass of [k]. A draw
  /// keeps an entry for each of up to [_entriesPerDraw] passes, such as a
  /// mesh in its shadow, depth and main passes. Another pass takes the entry
  /// that was used longest ago.
  _KeptEntry _entryOf(_DrawCache c, _KeptPass k) {
    // alloc: a draw's first record
    final entries = c.kept ??= List<_KeptEntry?>.filled(_entriesPerDraw, null);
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
      _kept.counts[e.pass == null ? 3 : 4]++;
    } else if (e.gen != k.gen) {
      _kept.stale++;
      _kept.counts[5]++;
    } else if (!e.steady) {
      _kept.unsteadyRecords++;
      _kept.counts[6]++;
    } else if (!_keptInlineHeld(e)) {
      _kept.stale++;
      _kept.counts[5]++;
    }
  }

  /// Returns true while the runner keeps every inline buffer that the record
  /// of [e] binds. The records of a pass that the plan retains for more runs
  /// than the runner keeps an unbound buffer are then made again.
  bool _keptInlineHeld(_KeptEntry e) {
    final bound = e.inline;
    if (bound == null) return true;
    for (var i = 0; i < bound.length; i++) {
      if (bound[i].gone) return false;
    }
    return true;
  }

  /// Adds the record of the entry [e] in the last list to the run waiting to
  /// be sent, for the draw [d] or the bucket [bucket]. A record that does not
  /// follow the run sends the run first.
  void _keptWait(
    gpu.RenderPass pass,
    _KeptPass k,
    UniformRing host,
    _KeptEntry e,
    DrawPlan? d,
    int bucket,
  ) {
    final at = e.at;
    if (k.first >= 0 && at != k.first + k.draws.length) {
      _keptFlush(pass, k, host);
    }
    if (k.first < 0) k.first = at;
    k.draws.add(d);
    k.buckets.add(bucket);
    k.entries.add(e);
  }

  /// Sends the waiting run. A record that the engine could not send, and
  /// those after it, are recorded as new draws. At the [end] of the pass a
  /// run that is the whole pass may go as one kept unit.
  void _keptFlush(
    gpu.RenderPass pass,
    _KeptPass k,
    UniformRing host, {
    bool end = false,
  }) {
    final n = k.draws.length;
    if (n == 0) return;
    final from = k.length;
    _keptOn(pass, k);
    final t0 = _kept.clock.elapsedTicks;
    final sent = end && _keptWhole(pass, k, from, n)
        ? n
        : pass.replay(k.kept, k.first, n);
    _kept.replayTicks += _kept.clock.elapsedTicks - t0;
    k.length += sent;
    for (var j = 0; j < sent; j++) {
      final e = k.entries[j]
        ..run = _runs
        ..gen = k.gen + 1
        ..at = from + j;
      // A record sent again binds its inline buffers in this run.
      if (e.inline case final bound?) {
        for (var i = 0; i < bound.length; i++) {
          bound[i].run = _runs;
        }
      }
    }
    k.first = -1;
    if (sent < n) {
      _kept.missed += n - sent;
      for (var j = sent; j < n; j++) {
        final d = k.draws[j];
        if (d != null) {
          _keptRecordDraw(pass, d, host, _passState, k, k.entries[j]);
        } else {
          _keptRecordBucket(pass, k.prepared!, k.buckets[j], host, k);
        }
      }
    }
    _kept.sent += sent;
    _kept.sentRun += sent;
    _kept.counts[0] += sent;
    k.draws.clear();
    k.buckets.clear();
    k.entries.clear();
  }

  /// Returns true when the pass of [k] sent the waiting run of [n] records
  /// as one kept unit. The run must be the whole list of the last run, of at
  /// least [_wholeMin] records, with nothing sent to the pass before it.
  bool _keptWhole(gpu.RenderPass pass, _KeptPass k, int from, int n) {
    if (!_wholePasses || from != 0 || k.first != 0 || n < _wholeMin) {
      return false;
    }
    if (n != k.kept.length) return false;
    // alloc-cold: a pass's first whole replay
    final units = k.whole ??= gpu.PassRecords();
    if (!pass.replayWhole(k.kept, units)) return false;
    _kept.wholes++;
    return true;
  }

  void _keptRecordDraw(
    gpu.RenderPass pass,
    DrawPlan d,
    UniformRing host,
    _PassState state,
    _KeptPass k,
    _KeptEntry e,
  ) {
    final before = _keptBefore(pass, k);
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
    // alloc: a bucket's first record
    final e = _cacheOf(b.first).bucketKept ??= _KeptEntry();
    final before = _keptBefore(pass, k);
    _pulledRecordOne(pass, p, i, host);
    _keptAfter(k, e, before);
    e
      ..arrays = b.arrays
      ..index = b.index
      ..tableVersion = b.tableVersion
      ..instances = p.instances.lengthInBytes
      ..objects = p.objects.lengthInBytes
      ..materials = p.materials.lengthInBytes
      ..clusters = p.clusterView.lengthInBytes
      ..clusterOffset = _pulledClusterOffset(b);
  }

  /// Starts the record of one draw. Returns the length of this run's list.
  int _keptBefore(gpu.RenderPass pass, _KeptPass k) {
    _keptOn(pass, k);
    _kept
      ..unsteady = false
      ..recordingDraw = true
      ..recordStart = _kept.clock.elapsedTicks
      ..bound.clear();
    return k.length;
  }

  /// Notes the place of the draw just recorded in this run's list. The
  /// record is steady when the draw made one engine draw and bound nothing
  /// that changes from run to run.
  void _keptAfter(_KeptPass k, _KeptEntry e, int before) {
    _kept
      ..recordingDraw = false
      ..recordTicks += _kept.clock.elapsedTicks - _kept.recordStart;
    final after = k.next.length;
    k.length = after;
    e
      ..pass = k
      ..run = _runs
      ..gen = k.gen + 1
      ..at = before
      ..steady = after == before + 1 && !_kept.unsteady;
    final bound = _kept.bound;
    if (bound.isNotEmpty) {
      final into = e.inline ??= _newInlineList();
      into.clear();
      for (var i = 0; i < bound.length; i++) {
        into.add(bound[i]);
      }
    } else {
      e.inline?.clear();
    }
    _kept.recorded++;
    _kept.counts[1]++;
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
