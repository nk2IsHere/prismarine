part of 'store.dart';

/// A query over the bound slot of a store. It visits the entities that have
/// every component of `all` and none of `none`, by archetype in the order
/// they were made, then by chunk and row in ascending entity order. With
/// `changed`, it visits the rows whose component `changed` changed after a
/// given frame, from the change log or from the versions of chunks and rows.
/// Unless `all` lists `changed`, the walk by id then visits the entities that
/// lost `changed` after that frame, by ascending id.
///
/// A query keeps one cursor and walks by id with [first] and [next] or by
/// chunk with [firstChunk], [nextChunk], [firstRow] and [nextRow]. A move of
/// an entity between archetypes ends a walk, which asserts check.
final class Query {
  Query(
    this.store, {
    List<Table> all = const [],
    List<Table> none = const [],
    this.changed,
  }) : _all = _maskOf(store, all),
       _none = _maskOf(store, none),
       _matched = Uint32List(store.layout.archetypes),
       _isMatched = Uint32List((store.layout.archetypes + 31) >> 5),
       _lostWalk = changed != null && !all.contains(changed),
       _c = changed?.component ?? 0,
       _vo = changed == null
           ? 0
           : store.layout.slots.columnsAt +
                 store.layout.slots.versionSlot[changed.component],
       _log = store._slots.last.words {
    for (final t in [...all, ...none, ?changed]) {
      if (!identical(t.store, store)) {
        throw ArgumentError('A table of the query is of another store.');
      }
    }
  }

  final FrameStore store;
  final Table? changed;
  final Uint32List _all;
  final Uint32List _none;

  /// The archetypes that match, in ascending order, as a list and as bits,
  /// and the archetypes checked so far.
  final Uint32List _matched;
  final Uint32List _isMatched;
  int _count = 0;
  int _checked = 1;

  final bool _lostWalk;
  final int _c;
  final int _vo;

  int _since = 0;
  bool _filter = false;
  bool _byLog = false;

  /// True for a walk that visits every row, without a filter or the log.
  bool _plain = false;
  int _structure = 0;

  /// The cursor of a walk of the chunks of the matching archetypes.
  int _m = -1;
  int _chunk = 0;
  int _rows = 0;
  int _row = -1;
  int _versions = 0;
  int _ids = 0;
  int _vcol = 0;

  /// The next entry of a walk of the change log, its end, the first entry
  /// of the current chunk and the entry of the current row.
  Uint32List _log;
  int _pos = 0;
  int _end = 0;
  int _runStart = 0;
  int _rowPos = 0;

  /// 0 while the walk by id visits chunks, 1 while it visits lost entities,
  /// 2 at its end and 3 while it reads the change log.
  int _phase = 2;
  int _lost = 0;

  /// The chunk of the chunk walk and its row count.
  int get chunk => _chunk;
  int get rows => _rows;

  // alloc-cold: a query is made once
  static Uint32List _maskOf(FrameStore store, List<Table> tables) {
    final m = Uint32List(store.layout.slots.maskWords);
    for (final t in tables) {
      m[t.component >> 5] |= 1 << (t.component & 31);
    }
    return m;
  }

  /// Starts a walk from the frame [since]. Returns false when it visits
  /// nothing.
  bool _begin(int since) {
    _refresh();
    _since = since;
    _filter = changed != null;
    _structure = store.structure;
    _m = -1;
    _chunk = 0;
    _rows = 0;
    _row = -1;
    _byLog = false;
    _plain = !_filter;
    if (!_filter) return true;
    if (since >= store.frame) return false;
    if (since < store.prevFrame || !store._logsReadable) return true;
    store._ensureSorted(_c);
    final t = changed!.track;
    _byLog = true;
    _log = t.log;
    _pos = 0;
    _end = t.length;
    return true;
  }

  /// Starts the chunk walk and returns its first chunk, or -1. With
  /// `changed`, the walk visits the chunks whose component changed after
  /// the frame [since].
  int firstChunk({int since = 0}) {
    if (!_begin(since)) {
      _m = _count;
      _byLog = false;
      return -1;
    }
    return nextChunk();
  }

  /// Returns the next chunk of the walk, or -1 after the last.
  int nextChunk() {
    assert(_structure == store.structure, 'An entity moved during the walk.');
    return _byLog ? _nextLogChunk() : _nextScanChunk();
  }

  int _nextScanChunk() {
    final ci = store.chunkInfo, ai = store.archetypeInfo, w = store._words;
    var k = _chunk == 0 ? 0 : ci[_chunk * ChunkWord.size + ChunkWord.next];
    final hdr = store._hdr0 + _c;
    var icol = 0;
    if (k != 0) icol = _ids - (_chunk << rowBits);
    while (true) {
      if (k == 0) {
        if (++_m >= _count) break;
        final a = _matched[_m];
        if (a >= store.archetypes) {
          _m = _count;
          break;
        }
        final e = a * store._e;
        _vcol = _filter ? ai[e + _vo] : 0;
        if (_filter && _vcol == 0) continue;
        icol = ai[e + ArchetypeWord.ids];
        k = ai[e + ArchetypeWord.first];
        continue;
      }
      if (!_filter || w[hdr + (k << rowBits)] > _since) {
        _chunk = k;
        _rows = ci[k * ChunkWord.size + ChunkWord.rows];
        _row = -1;
        _versions = (k << rowBits) + _vcol;
        _ids = (k << rowBits) + icol;
        return k;
      }
      k = ci[k * ChunkWord.size + ChunkWord.next];
    }
    _chunk = 0;
    _rows = 0;
    return -1;
  }

  int _nextLogChunk() {
    final log = _log, loc = store.locations;
    var p = _pos;
    if (_chunk != 0) {
      while (p < _end &&
          (loc[log[p]] >>> rowBits) & (maxChunks - 1) == _chunk) {
        p++;
      }
    }
    final ai = store.archetypeInfo, e = store._e;
    while (p < _end) {
      final l = loc[log[p]];
      final a = l >>> 32;
      if (ai[a * e + _vo] == 0) break;
      if ((_isMatched[a >> 5] >> (a & 31)) & 1 == 0) {
        p++;
        continue;
      }
      final k = (l >>> rowBits) & (maxChunks - 1);
      _pos = _runStart = p;
      _rowPos = p - 1;
      _chunk = k;
      _rows = store.chunkInfo[k * ChunkWord.size + ChunkWord.rows];
      _ids = (k << rowBits) + ai[a * e + ArchetypeWord.ids];
      return k;
    }
    _pos = p;
    _chunk = 0;
    _rows = 0;
    return -1;
  }

  /// Starts the walk of the rows of the current chunk and returns its first
  /// row, or -1.
  int firstRow() {
    _row = -1;
    _rowPos = _runStart - 1;
    return nextRow();
  }

  /// Returns the next row of the current chunk in ascending order, or -1
  /// after the last. With `changed`, it skips the rows whose component did
  /// not change after the frame of the walk.
  @pragma('vm:prefer-inline')
  int nextRow() {
    final r = _row + 1;
    if (_plain && r < _rows) return _row = r;
    return _nextRow();
  }

  int _nextRow() {
    assert(_structure == store.structure, 'An entity moved during the walk.');
    if (_byLog) return _nextLogRow();
    var r = _row + 1;
    if (_filter) {
      final w = store._words;
      while (r < _rows && w[_versions + r] <= _since) {
        r++;
      }
    }
    if (r >= _rows) {
      _row = _rows;
      return -1;
    }
    return _row = r;
  }

  int _nextLogRow() {
    final p = ++_rowPos;
    if (p < _end) {
      final l = store.locations[_log[p]];
      if ((l >>> rowBits) & (maxChunks - 1) == _chunk) return l & rowMask;
    }
    _rowPos = _end;
    return -1;
  }

  /// Returns the id in [row] of the current chunk.
  @pragma('vm:prefer-inline')
  int idAt(int row) => store._words[_ids + row];

  /// Starts the walk by id and returns its first id, or -1. With `changed`,
  /// the walk visits the entities changed after the frame [since].
  int first({int since = 0}) {
    if (!_begin(since)) {
      _phase = 2;
      return -1;
    }
    if (_byLog) {
      _phase = 3;
      return _nextLog();
    }
    _phase = 0;
    if (_nextScanChunk() < 0) return _startLost();
    return next();
  }

  /// Returns the next id, or -1 after the last.
  @pragma('vm:prefer-inline')
  int next() {
    if (_phase == 0) {
      final r = nextRow();
      if (r >= 0) return store._words[_ids + r];
    }
    return _next();
  }

  int _next() {
    while (_phase == 0) {
      if (nextChunk() < 0) return _startLost();
      final r = nextRow();
      if (r >= 0) return store._words[_ids + r];
    }
    return switch (_phase) {
      1 => _nextLost(),
      3 => _nextLog(),
      _ => -1,
    };
  }

  int _nextLog() {
    assert(_structure == store.structure, 'An entity moved during the walk.');
    final log = _log, loc = store.locations;
    final ai = store.archetypeInfo, e = store._e;
    while (_pos < _end) {
      final id = log[_pos++];
      final a = loc[id] >>> 32;
      if (ai[a * e + _vo] != 0) {
        if ((_isMatched[a >> 5] >> (a & 31)) & 1 != 0) return id;
      } else if (_lostWalk && _lostMatches(id)) {
        return id;
      }
    }
    _phase = 2;
    return -1;
  }

  int _startLost() {
    if (!_lostWalk) {
      _phase = 2;
      return -1;
    }
    _phase = 1;
    _lost = -1;
    return _nextLost();
  }

  int _nextLost() {
    final v = store._slots[store._bound];
    final lost = v.lost[_c], blocks = v.lostBlocks[_c];
    final hw = store.highWater;
    var id = _lost + 1;
    while (id < hw) {
      if (id & 255 == 0 && blocks[id >> 8] <= _since) {
        id += 256;
        continue;
      }
      if (lost[id] > _since && _lostMatches(id)) return _lost = id;
      id++;
    }
    _phase = 2;
    return -1;
  }

  /// Returns true when [id], which lost the component, lacks it now and
  /// matches `all` and `none`.
  bool _lostMatches(int id) {
    final at = (store.locations[id] >>> 32) * store._e + ArchetypeWord.mask;
    final ai = store.archetypeInfo;
    if ((ai[at + (_c >> 5)] >> (_c & 31)) & 1 != 0) return false;
    for (var w = 0; w < _all.length; w++) {
      final m = ai[at + w];
      if (m & _all[w] != _all[w] || m & _none[w] != 0) return false;
    }
    return true;
  }

  /// Returns the number of ids that a walk from [first] visits.
  int count({int since = 0}) {
    var n = 0;
    for (var id = first(since: since); id >= 0; id = next()) {
      n++;
    }
    return n;
  }

  /// Returns true when archetype [a] matches, after [_refresh].
  @pragma('vm:prefer-inline')
  bool _matches(int a) => (_isMatched[a >> 5] >> (a & 31)) & 1 != 0;

  /// Adds the archetypes made since the last walk that match.
  void _refresh() {
    final n = store.archetypes;
    final ai = store.archetypeInfo;
    for (var a = _checked; a < n; a++) {
      final at = a * store._e + ArchetypeWord.mask;
      var ok = true;
      for (var w = 0; w < _all.length && ok; w++) {
        final m = ai[at + w];
        ok = m & _all[w] == _all[w] && m & _none[w] == 0;
      }
      if (ok) {
        _matched[_count++] = a;
        _isMatched[a >> 5] |= 1 << (a & 31);
      }
    }
    if (n > _checked) _checked = n;
  }
}
