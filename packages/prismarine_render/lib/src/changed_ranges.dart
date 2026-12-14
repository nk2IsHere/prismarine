import 'dart:typed_data';

/// The byte ranges of a table that changed in its recent prepares. Each
/// frame in flight has a copy of the table on the GPU. A copy that was last
/// filled some prepares ago takes the ranges changed since then.
///
/// A prepare calls [begin] with its number, then [add] for each range that it
/// writes. A copy asks [whole] and then reads the ranges of [count] whose
/// prepare is past its own.
final class ChangedRanges {
  /// Keeps the ranges of the last [history] prepares. A prepare that adds
  /// more than [limit] ranges keeps one range from the least to the greatest
  /// byte it wrote.
  ChangedRanges({this.history = 4, this.limit = 48});

  final int history, limit;

  /// The number of the current prepare.
  int prepare = -1;

  /// The count of [reset]s. A copy filled under another epoch takes the
  /// whole table.
  int epoch = 0;

  var _from = Int32List(64), _to = Int32List(64), _at = Int32List(64);
  int _count = 0;

  /// The index of the first range of the current prepare and whether its
  /// ranges were joined into one.
  int _first = 0;
  bool _joined = false;

  int get count => _count;
  int from(int i) => _from[i];
  int to(int i) => _to[i];

  /// The prepare that changed range [i].
  int at(int i) => _at[i];

  /// Starts prepare [n] and lets go of the ranges older than [history]
  /// prepares.
  void begin(int n) {
    prepare = n;
    var keep = 0;
    while (keep < _count && _at[keep] <= n - history) {
      keep++;
    }
    if (keep > 0) {
      final left = _count - keep;
      _from.setRange(0, left, _from, keep);
      _to.setRange(0, left, _to, keep);
      _at.setRange(0, left, _at, keep);
      _count = left;
    }
    _first = _count;
    _joined = false;
  }

  /// Notes that bytes [from] to [to] changed in the current prepare. A range
  /// that touches the last one of the prepare joins it.
  void add(int from, int to) {
    if (_count > _first) {
      final last = _count - 1;
      if (from <= _to[last] && to >= _from[last]) {
        if (from < _from[last]) _from[last] = from;
        if (to > _to[last]) _to[last] = to;
        return;
      }
    }
    if (_joined || _count - _first >= limit) {
      if (!_joined) _collapse();
      final last = _count - 1;
      if (from < _from[last]) _from[last] = from;
      if (to > _to[last]) _to[last] = to;
      return;
    }
    if (_count == _from.length) _grow();
    _from[_count] = from;
    _to[_count] = to;
    _at[_count] = prepare;
    _count++;
  }

  /// Joins the ranges of the current prepare into one.
  void _collapse() {
    var lo = _from[_first], hi = _to[_first];
    for (var i = _first + 1; i < _count; i++) {
      if (_from[i] < lo) lo = _from[i];
      if (_to[i] > hi) hi = _to[i];
    }
    _from[_first] = lo;
    _to[_first] = hi;
    _count = _first + 1;
    _joined = true;
  }

  // alloc-cold: more ranges than any prepare kept before.
  void _grow() {
    final n = _from.length * 2;
    _from = Int32List(n)..setRange(0, _count, _from);
    _to = Int32List(n)..setRange(0, _count, _to);
    _at = Int32List(n)..setRange(0, _count, _at);
  }

  /// Returns true when a copy filled at prepare [filled] under [filledEpoch]
  /// needs the whole table. A copy that was never filled needs it, as does
  /// one filled before a reset or one that lacks ranges no longer kept.
  bool whole(int filledEpoch, int filled) =>
      filled < 0 || filledEpoch != epoch || filled < prepare - history;

  /// Forgets every range and raises [epoch]. Every copy then takes the whole
  /// table.
  void reset() {
    _count = 0;
    _first = 0;
    _joined = false;
    epoch++;
  }
}
