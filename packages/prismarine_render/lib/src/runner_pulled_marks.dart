part of 'frame_runner.dart';

/// The state of the last walk of a pulled pass before each of its draws and
/// after its last one. A pass in the plan's order without rows whose draws
/// changed after the first few is walked again from the state before the
/// first draw that changed ([_RunnerPulledMarks]). Only the last bucket of
/// such a walk grows. The state is a few numbers a draw.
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

/// The walk of a pass from the mark before its first changed draw.
extension _RunnerPulledMarks on FrameRunner {
  /// Returns true when the walks of [plan] keep marks. They do in a layout
  /// in the plan's order, for a pass without rows and without the trace,
  /// which counts the reasons of every draw left to its record.
  bool _marksPlan(RenderPassPlan plan) =>
      plan.rows == null && pulled!.layout.keepOrder && !FrameRunner.trace;

  /// Walks [draws] of [plan] into [f] from the state before the first draw
  /// that is not the draw of the last walk at its place. The buckets made
  /// after that state go and the last bucket takes its count and table
  /// places then. The draws before it keep their places. Returns the draws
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
    for (var i = p; i < draws.length; i++) {
      k.put(i, f, m);
      if (_pulledAdd(f, draws, i, null, 0, m)) m++;
    }
    k.put(draws.length, f, m);
    t
      ..memberCount = m
      ..leaveUnseen(_sharedRows, keep: _keptSlotWalks)
      ..walked(plan, draws);
    return draws.length - p;
  }
}
