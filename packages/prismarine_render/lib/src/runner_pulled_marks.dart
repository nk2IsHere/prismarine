part of 'frame_runner.dart';

/// The state of the last walk of a pulled pass before each of its draws and
/// after its last one. A pass in the plan's order without rows whose draws
/// changed after the first few is walked again from the state before the
/// first draw that changed. Its draws at the end that did not change are the
/// last walk's from the first of them that starts a bucket in the same state
/// ([_RunnerPulledMarks]). Only the last bucket of such a walk grows. The
/// state is a few numbers a draw.
final class _WalkMarks {
  /// The walk of the table whose state the marks hold, or -1 for none.
  int walk = -1;

  /// The marks held, one more than the draws of the walk.
  int length = 0;

  /// Per mark the members, the buckets and the draws left to their records
  /// before the draw, with the clusters and table places of the last bucket.
  var _ints = Int32List(0);

  /// Per mark the pulled form and the bucket key of the run before the draw
  /// and the camera block of the walk so far.
  var _refs = List<Object?>.filled(0, null);

  static const _intsPer = 5, _refsPer = 3;

  /// The tail of the last walk, the draws after the last one that changed,
  /// which a walk takes again when it reaches them in the state that the last
  /// walk had there. Its buckets with their keys, clusters and table places,
  /// its draws left to their records with the buckets before them, its slots
  /// and its marks.
  final tailRanges = KeptList<_PulledBucket>();
  final tailKeys = KeptList<Object>();
  final tailCounts = KeptList<int>();
  final tailRest = KeptList<DrawPlan>();
  final tailAfter = KeptList<int>();
  final tailSlots = KeptList<_Slot>();
  var _tailInts = Int32List(0);
  var _tailRefs = List<Object?>.filled(0, null);
  int tailMarks = 0;

  /// Notes the tail of the walk of [f] from mark [from] to its end.
  void saveTail(_PulledFrame f, int from) {
    final at = from * _intsPer;
    final members = _ints[at], ranges = _ints[at + 1], rest = _ints[at + 2];
    tailRanges.clear();
    tailKeys.clear();
    tailCounts.clear();
    for (var i = ranges; i < f.ranges.length; i++) {
      final b = f.ranges[i];
      tailRanges.add(b);
      tailKeys.add(f.restKeys[i]);
      tailCounts
        ..add(b.count)
        ..add(b.tableCount);
    }
    tailRest.clear();
    tailAfter.clear();
    for (var i = rest; i < f.rest.length; i++) {
      tailRest.add(f.rest[i]);
      tailAfter.add(f.restAfter[i]);
    }
    tailSlots.clear();
    for (var i = members; i < f.restSlots.length; i++) {
      tailSlots.add(f.restSlots[i]);
    }
    tailMarks = length - from;
    if (tailMarks * _intsPer > _tailInts.length) _growTail(tailMarks);
    _tailInts.setRange(0, tailMarks * _intsPer, _ints, at);
    _tailRefs.setRange(0, tailMarks * _refsPer, _refs, from * _refsPer);
  }

  // alloc-cold: a tail longer than any before.
  void _growTail(int marks) {
    var size = 64;
    while (size < marks) {
      size *= 2;
    }
    _tailInts = Int32List(size * _intsPer);
    _tailRefs = List<Object?>.filled(size * _refsPer, null);
  }

  /// Notes the state of [f] before draw [i] with [members] members.
  void put(int i, _PulledFrame f, int members) {
    if ((i + 1) * _intsPer > _ints.length) _grow(i + 1);
    final ranges = f.ranges;
    final last = ranges.isEmpty ? null : ranges[ranges.length - 1];
    final at = i * _intsPer;
    _ints
      ..[at] = members
      ..[at + 1] = ranges.length
      ..[at + 2] = f.rest.length
      ..[at + 3] = last?.count ?? 0
      ..[at + 4] = last?.tableCount ?? 0;
    final r = i * _refsPer;
    _refs
      ..[r] = f.lastForm
      ..[r + 1] = f.lastRun
      ..[r + 2] = f.cameraSource;
    length = i + 1;
  }

  // alloc-cold: a pass with more draws than any walk before.
  void _grow(int marks) {
    var size = _ints.length ~/ _intsPer;
    if (size < 64) size = 64;
    while (size < marks) {
      size *= 2;
    }
    _ints = Int32List(size * _intsPer)..setRange(0, _ints.length, _ints);
    _refs = List<Object?>.filled(size * _refsPer, null)
      ..setRange(0, _refs.length, _refs);
  }
}

/// The walks for which a pass with marks keeps the places of a draw that
/// left it. Draws that go out of view and come back in, as a camera turns,
/// then write no rows.
const _keptSlotWalks = 120;

/// The walk of a pass from the mark before its first changed draw to the
/// tail that is the last walk's.
extension _RunnerPulledMarks on FrameRunner {
  /// Returns true when the walks of [plan] keep marks. They do in a layout
  /// in the plan's order, for a pass without rows and without the trace,
  /// which counts the reasons of every draw left to its record.
  bool _marksPlan(RenderPassPlan plan) =>
      plan.rows == null && pulled!.layout.keepOrder && !FrameRunner.trace;

  /// Walks [draws] of [plan] into [f] from the state before the first draw
  /// that is not the draw of the last walk at its place. The buckets made
  /// after that state go and the last bucket takes its count and table
  /// places then. The draws before it keep their places. The draws at the
  /// end that are the last walk's are walked until one of them starts a
  /// bucket in the state that the last walk had there. From it on they add
  /// the buckets, records and members of the last walk. Returns the draws
  /// walked, or -1 when the marks do not hold the last walk or no draw at
  /// the start is the same. [f] is then as it was.
  int _pulledWalkFrom(
    _PulledFrame f,
    RenderPassPlan plan,
    List<DrawPlan> draws,
  ) {
    final t = f.table, k = f.marks;
    if (t.pass == null || k.walk != t.walk || !_marksPlan(plan)) return -1;
    final had = t.draws;
    final n = had.length < draws.length ? had.length : draws.length;
    var p = 0;
    while (p < n && identical(had[p], draws[p])) {
      p++;
    }
    if (p == 0 || p >= k.length) return -1;
    // The draws at the end that are the last walk's, after those that
    // changed.
    final o = had.length;
    final room = (o < draws.length ? o : draws.length) - p;
    var s = 0;
    while (s < room && identical(had[o - 1 - s], draws[draws.length - 1 - s])) {
      s++;
    }
    if (s > 0) k.saveTail(f, o - s);
    final ints = k._ints, refs = k._refs;
    final at = p * _WalkMarks._intsPer, r = p * _WalkMarks._refsPer;
    final members = ints[at], ranges = ints[at + 1], rest = ints[at + 2];
    for (var i = ranges; i < f.ranges.length; i++) {
      f.buckets.remove(f.restKeys[i]);
    }
    f.restKeys.length = ranges;
    f.ranges.length = ranges;
    if (ranges > 0) {
      f.ranges[ranges - 1]
        ..count = ints[at + 3]
        ..tableCount = ints[at + 4];
    }
    f.rest.length = rest;
    f.restAfter.length = rest;
    f
      ..lastForm = refs[r] as _PulledDraw?
      ..lastRun = refs[r + 1]
      ..cameraSource = refs[r + 2] as Uint8List?;
    // The draws before [p] keep their slots in this walk.
    t.walk++;
    final slots = f.restSlots;
    for (var i = 0; i < members; i++) {
      slots[i].seen = t.walk;
    }
    slots.length = members;
    k.walk = t.walk;
    var m = members;
    final end = draws.length - s;
    for (var i = p; i < end; i++) {
      k.put(i, f, m);
      if (_pulledAdd(f, draws, i, null, 0, m)) m++;
    }
    // The tail is walked until it reaches a draw that starts a bucket in the
    // state that the last walk had there. The rest of the tail is then the
    // last walk's.
    var walked = draws.length - p;
    for (var i = end; i < draws.length; i++) {
      if (k.walk == t.walk && _tailHolds(f, draws[i], m, i - end)) {
        m = _takeTail(f, i, i - end);
        walked = i - p;
        break;
      }
      k.put(i, f, m);
      if (_pulledAdd(f, draws, i, null, 0, m)) m++;
      if (i == draws.length - 1) k.put(draws.length, f, m);
    }
    if (end == draws.length) k.put(draws.length, f, m);
    t
      ..memberCount = m
      ..leaveUnseen(_sharedRows, keep: _keptSlotWalks)
      ..walked(plan, draws);
    return walked;
  }

  /// Returns true when the walk of [f] with [members] members reached mark
  /// [q] of the tail of the last walk, whose draw is [first], in the state
  /// that the last walk had there, and [first] starts a bucket of its own or
  /// is left to its record. The tail from [q] on then adds what it added in
  /// the last walk.
  bool _tailHolds(_PulledFrame f, DrawPlan first, int members, int q) {
    final k = f.marks, ints = k._tailInts, refs = k._tailRefs;
    final at = q * _WalkMarks._intsPer, r = q * _WalkMarks._refsPer;
    // The last walk started a bucket or left the draw to its record here.
    if (ints[at + 5 + 1] == ints[at + 1] && ints[at + 5 + 2] == ints[at + 2]) {
      return false;
    }
    if (ints[at] != members ||
        ints[at + 1] != f.ranges.length ||
        ints[at + 2] != f.rest.length ||
        !identical(refs[r], f.lastForm) ||
        !identical(refs[r + 1], f.lastRun) ||
        !identical(refs[r + 2], f.cameraSource)) {
      return false;
    }
    final c = _pulledOf(first);
    if (c.reason != null) return true;
    final last = f.lastForm;
    if (f.lastRun != null && last != null && _sameKey(last, c)) return false;
    return !f.buckets.containsKey(c);
  }

  /// Adds the tail of the last walk from its mark [q] on to [f] from draw
  /// [at] of this walk on, as the last walk added it. Returns the members of
  /// the walk.
  int _takeTail(_PulledFrame f, int at, int q) {
    final k = f.marks, walk = f.table.walk;
    final ints = k._tailInts;
    final from = q * _WalkMarks._intsPer;
    final ranges = ints[from + 1] - ints[1];
    final rest = ints[from + 2] - ints[2];
    final members = ints[from] - ints[0];
    for (var i = ranges; i < k.tailRanges.length; i++) {
      final b = k.tailRanges[i]
        ..count = k.tailCounts[i * 2]
        ..tableCount = k.tailCounts[i * 2 + 1];
      final key = k.tailKeys[i];
      f.ranges.add(b);
      f.restKeys.add(key);
      f.buckets[key] = b;
    }
    for (var i = rest; i < k.tailRest.length; i++) {
      f.rest.add(k.tailRest[i]);
      f.restAfter.add(k.tailAfter[i]);
    }
    for (var i = members; i < k.tailSlots.length; i++) {
      f.restSlots.add(k.tailSlots[i]..seen = walk);
    }
    final n = k.tailMarks - q;
    if ((at + n) * _WalkMarks._intsPer > k._ints.length) k._grow(at + n);
    k._ints.setRange(
      at * _WalkMarks._intsPer,
      (at + n) * _WalkMarks._intsPer,
      ints,
      from,
    );
    k._refs.setRange(
      at * _WalkMarks._refsPer,
      (at + n) * _WalkMarks._refsPer,
      k._tailRefs,
      q * _WalkMarks._refsPer,
    );
    k.length = at + n;
    final last = (k.tailMarks - 1) * _WalkMarks._refsPer;
    f
      ..lastForm = k._tailRefs[last] as _PulledDraw?
      ..lastRun = k._tailRefs[last + 1]
      ..cameraSource = k._tailRefs[last + 2] as Uint8List?;
    return ints[(k.tailMarks - 1) * _WalkMarks._intsPer];
  }
}
