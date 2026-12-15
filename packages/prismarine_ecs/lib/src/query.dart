import 'dart:typed_data';

import 'store.dart';

/// A query over the bound slot of a store. It visits, in ascending id order,
/// the entities that have every component of `all` and none of `none`. With
/// `changed`, it visits only the entities whose component `changed` changed
/// after a given frame, present or removed. Add it to `all` to leave out the
/// removed ones.
///
/// A query keeps one cursor. Make it once and walk it each frame, as below.
///
/// ```dart
/// for (var id = q.first(); id >= 0; id = q.next()) { ... }
/// ```
final class Query {
  Query(
    this.store, {
    List<Table> all = const [],
    List<Table> none = const [],
    this.changed,
  }) : _all = List.of(all, growable: false),
       _none = List.of(none, growable: false),
       _list = store.aliveBits;

  final FrameStore store;
  final Table? changed;
  final List<Table> _all;
  final List<Table> _none;

  int _mode = _done;
  int _word = 0;
  int _bits = 0;
  int _base = 0;
  int _words = 0;
  int _pos = 0;
  int _end = 0;
  int _since = 0;
  Uint32List _list;

  static const _done = 0, _byBits = 1, _byLog = 2, _byVersion = 3;

  /// Starts the walk and returns the first id, or -1. With `changed`, the
  /// walk visits the entities changed after the frame [since]. It reads the
  /// slot's change log when [since] is at least [FrameStore.prevFrame].
  /// Otherwise it reads the versions of every id.
  int first({int since = 0}) {
    final c = changed;
    _bits = 0;
    if (c == null) {
      _mode = _byBits;
      _word = -1;
      _words = (store.highWater + 31) >> 5;
    } else if (since >= store.frame) {
      _mode = _done;
    } else if (since >= store.prevFrame) {
      final t = c.track;
      t.sort(store.highWater);
      _mode = _byLog;
      _list = t.log;
      _pos = 0;
      _end = t.length;
    } else {
      _mode = _byVersion;
      _list = c.versions;
      _since = since;
      _pos = 0;
      _end = store.highWater;
    }
    return next();
  }

  /// Returns the next id, or -1 after the last.
  @pragma('vm:prefer-inline')
  int next() {
    final b = _bits;
    if (b == 0) return _next();
    final low = b & -b;
    _bits = b ^ low;
    return _base + low.bitLength - 1;
  }

  int _next() {
    switch (_mode) {
      case _byBits:
        while (_bits == 0) {
          if (++_word >= _words) {
            _mode = _done;
            return -1;
          }
          _bits = _wordAt(_word);
        }
        _base = _word << 5;
        return next();
      case _byLog:
        while (_pos < _end) {
          final id = _list[_pos++];
          if (_matches(id)) return id;
        }
      case _byVersion:
        while (_pos < _end) {
          final id = _pos++;
          if (_list[id] > _since && _matches(id)) return id;
        }
    }
    _mode = _done;
    return -1;
  }

  /// Returns the number of ids that a walk from [first] visits.
  int count({int since = 0}) {
    var n = 0;
    for (var id = first(since: since); id >= 0; id = next()) {
      n++;
    }
    return n;
  }

  int _wordAt(int w) {
    final all = _all;
    var m = all.isEmpty ? store.aliveBits[w] : all[0].bits[w];
    for (var i = 1; i < all.length; i++) {
      m &= all[i].bits[w];
    }
    final none = _none;
    for (var i = 0; i < none.length; i++) {
      m &= ~none[i].bits[w];
    }
    return m;
  }

  bool _matches(int id) {
    final w = id >> 5, b = id & 31;
    final all = _all;
    for (var i = 0; i < all.length; i++) {
      if ((all[i].bits[w] >> b) & 1 == 0) return false;
    }
    final none = _none;
    for (var i = 0; i < none.length; i++) {
      if ((none[i].bits[w] >> b) & 1 != 0) return false;
    }
    return true;
  }
}
