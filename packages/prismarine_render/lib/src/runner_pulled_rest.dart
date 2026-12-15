part of 'frame_runner.dart';

/// The state of a walk of a pulled pass after its rows. While the rows of
/// the plan are the same set, a pass whose other draws changed is walked
/// from it over those draws alone ([_RunnerPulledRest]).
final class _RowsMark {
  /// The rows and the walk of the table that the mark holds, null rows for
  /// no mark.
  RowSet? rows;
  int walk = -1;

  /// The members, buckets and draws left to their records after the rows.
  int members = 0, ranges = 0, rest = 0;
  _PulledDraw? lastForm;
  Object? lastRun;
  bool ordered = false;
  Uint8List? camera;

  /// The clusters and table places of each bucket after the rows.
  final counts = KeptList<int>(), tables = KeptList<int>();
  final restAfter = KeptList<int>();
  final why = KeptMap<String, int>();
  final tableKeys = KeptMap<Object, Object>();
}

/// The walk of a pulled pass's draws after its rows.
extension _RunnerPulledRest on FrameRunner {
  /// Marks the state of the walk into [f] after the rows [rows] of its pass,
  /// [members] members in.
  void _markRows(_PulledFrame f, RowSet rows, int members) {
    final k = f.mark;
    k
      ..rows = rows
      ..walk = f.table.walk
      ..members = members
      ..ranges = f.ranges.length
      ..rest = f.rest.length
      ..lastForm = f.lastForm
      ..lastRun = f.lastRun
      ..ordered = f.ordered
      ..camera = f.cameraSource;
    k.counts.clear();
    k.tables.clear();
    for (var i = 0; i < f.ranges.length; i++) {
      k.counts.add(f.ranges[i].count);
      k.tables.add(f.ranges[i].tableCount);
    }
    k.restAfter
      ..clear()
      ..addAll(f.restAfter);
    _copyInto(k.why, f.why);
    _copyInto(k.tableKeys, f.tableKeys);
    f.restKeys.clear();
  }

  /// Returns true when [plan]'s walk into [f] may start from the mark of its
  /// rows.
  bool _restWalks(_PulledFrame f, RenderPassPlan plan) {
    final k = f.mark;
    return k.rows != null &&
        identical(plan.rows, k.rows) &&
        k.walk == f.table.walk &&
        f.table.pass != null;
  }

  /// Walks the draws of [draws] after its [rowCount] rows into the buckets
  /// and members of [f], from the state that the walk had after the rows.
  /// The rows keep their places and members. The draws after the rows that
  /// left the pass let go of their places.
  void _pulledWalkRest(
    _PulledFrame f,
    RenderPassPlan plan,
    List<DrawPlan> draws,
    Float32List? bounds,
    int rowCount,
  ) {
    final t = f.table, k = f.mark;
    for (var i = 0; i < f.restKeys.length; i++) {
      f.buckets.remove(f.restKeys[i]);
    }
    f.restKeys.clear();
    for (var i = 0; i < k.ranges; i++) {
      f.ranges[i]
        ..count = k.counts[i]
        ..tableCount = k.tables[i];
    }
    f.ranges.length = k.ranges;
    f.rest.length = k.rest;
    f.restAfter
      ..clear()
      ..addAll(k.restAfter);
    _copyInto(f.why, k.why);
    _copyInto(f.tableKeys, k.tableKeys);
    f
      ..lastForm = k.lastForm
      ..lastRun = k.lastRun
      ..ordered = k.ordered
      ..cameraSource = k.camera;
    // The slots of the last walk's draws after the rows are seen again only
    // where this walk finds their draws.
    final had = f.restSlots;
    f.restSlots = f.spareSlots..clear();
    f.spareSlots = had;
    for (var i = 0; i < had.length; i++) {
      had[i].seen = -1;
    }
    var m = k.members;
    for (var i = rowCount; i < draws.length; i++) {
      if (_pulledAdd(f, draws, i, bounds, rowCount, m)) m++;
    }
    final shared = _sharedRows;
    for (var i = 0; i < had.length; i++) {
      final s = had[i];
      if (s.draw != null && s.seen != t.walk) t.leave(s, shared);
    }
    had.clear();
    t
      ..memberCount = m
      ..rolesAgain()
      ..walked(plan, draws);
  }

  static void _copyInto<K extends Object, V>(
    KeptMap<K, V> to,
    KeptMap<K, V> from,
  ) {
    to.clear();
    _into = to;
    from.forEach(_putOne);
    _into = null;
  }

  static KeptMap<Object, Object?>? _into;
  static void _putOne(Object key, Object? value) => _into![key] = value;
}
