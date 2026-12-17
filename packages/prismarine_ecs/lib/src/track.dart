part of 'store.dart';

/// The change log of one component in one slot. The log holds each id whose
/// component changed in the slot's frame once. `publish` sorts it in the
/// order of the store when a reader receives the slot. The entities that
/// have the component come first, by archetype and then by id. The entities
/// that lost it follow by id.
final class Track {
  Track._(this.component, this.log);

  final int component;
  final Uint32List log;

  /// The number of ids in [log].
  int length = 0;

  /// The log is in order while [_sorted] holds and the store has moved no
  /// entity since the count [_sortedAt].
  bool _sorted = true;
  int _sortedAt = 0;

  void _reset() {
    length = 0;
    _sorted = true;
  }

  void _add(int id) {
    log[length++] = id;
    _sorted = false;
  }
}

/// The group of the entities that lost a component, after every archetype.
const _lostGroup = 1 << 17;

extension _Sort on FrameWriter {
  /// Puts the log of [component] in the order of the store, unless it is in
  /// that order already.
  void _sortLog(int component) {
    final t = _slots[_writing].tracks[component];
    if (t._sorted && t._sortedAt == structure) return;
    final n = t.length, log = t.log, keys = _keys;
    final at = layout.slots.columnsAt + layout.slots.versionSlot[component];
    for (var i = 0; i < n; i++) {
      final id = log[i];
      final a = locations[id] >>> 32;
      final group = archetypeInfo[a * _e + at] != 0 ? a : _lostGroup;
      keys[i] = group << 20 | id;
    }
    if (n <= 32) {
      for (var i = 1; i < n; i++) {
        final k = keys[i];
        var j = i - 1;
        while (j >= 0 && keys[j] > k) {
          keys[j + 1] = keys[j];
          j--;
        }
        keys[j + 1] = k;
      }
    } else {
      _pass(keys, _keys2, n, 0, _sortCounts);
      _pass(_keys2, keys, n, 10, _sortCounts);
      _pass(keys, _keys2, n, 20, _sortCounts);
      _pass(_keys2, keys, n, 30, _sortCounts);
    }
    for (var i = 0; i < n; i++) {
      log[i] = keys[i] & 0xFFFFF;
    }
    t._sorted = true;
    t._sortedAt = structure;
  }
}

/// Copies the [n] keys of [from] to [to] in the order of their 10 bits from
/// [shift], keeping the order of equal ones.
void _pass(
  Uint64List from,
  Uint64List to,
  int n,
  int shift,
  Uint32List counts,
) {
  counts.fillRange(0, 1024, 0);
  for (var i = 0; i < n; i++) {
    counts[(from[i] >> shift) & 1023]++;
  }
  var sum = 0;
  for (var d = 0; d < 1024; d++) {
    final c = counts[d];
    counts[d] = sum;
    sum += c;
  }
  for (var i = 0; i < n; i++) {
    final k = from[i];
    to[counts[(k >> shift) & 1023]++] = k;
  }
}
