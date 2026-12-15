part of 'store.dart';

/// The archetypes, the chunks and the rows of the writer. Each write here
/// stamps the pages that it changes with the frame. Rows of an archetype
/// stay in ascending entity order over its chunks. A chunk has no gaps: an
/// insert shifts the rows after it, and a removal shifts them back.
extension _Rows on FrameWriter {
  // alloc-cold: the first frame of a store
  /// Makes archetype 0, which is void, and archetype 1 of no components.
  void _start() {
    archetypes = 1;
    _mask.fillRange(0, _mask.length, 0);
    _archetypeFor(_mask);
  }

  void _stampRange(int from, int to) {
    for (var p = from >> chunkShift; p <= (to - 1) >> chunkShift; p++) {
      _pages[p] = frame;
    }
  }

  void _setChunk(int k, int word, int value) {
    final i = k * ChunkWord.size + word;
    chunkInfo[i] = value;
    _stampByte(layout.chunkTable + 4 * i, frame);
  }

  void _setArchetype(int a, int word, int value) {
    final i = a * _e + word;
    archetypeInfo[i] = value;
    _stampByte(layout.archetypeTable + 4 * i, frame);
  }

  /// Sets the location of [id] to archetype [a] and [at], the chunk and the
  /// row as `chunk << rowBits | row`.
  void _locate(int id, int a, int at) {
    locations[id] = a << 32 | at;
    _stampByte(layout.locations + 8 * id, frame);
  }

  /// Returns the archetype of the components of [a] with [component] added
  /// or removed.
  int _edge(int a, int component, bool add) {
    final edges = add ? _addEdge : _removeEdge;
    final i = a * layout.slots.components + component;
    var b = edges[i];
    if (b < 0) edges[i] = b = _lookup(a, component, add);
    return b;
  }

  // alloc-cold: an archetype is looked up once per component added or removed
  int _lookup(int a, int component, bool add) {
    final m = _mask;
    final at = a * _e + ArchetypeWord.mask;
    for (var w = 0; w < m.length; w++) {
      m[w] = archetypeInfo[at + w];
    }
    final bit = 1 << (component & 31);
    m[component >> 5] = add
        ? m[component >> 5] | bit
        : m[component >> 5] & ~bit;
    return _archetypeFor(m);
  }

  // alloc-cold: an archetype is made once per set of components
  /// Returns the archetype of the components in [m], made when new.
  int _archetypeFor(Uint32List m) {
    final words = m.length;
    for (var a = 1; a < archetypes; a++) {
      final at = a * _e + ArchetypeWord.mask;
      var same = true;
      for (var w = 0; w < words && same; w++) {
        same = archetypeInfo[at + w] == m[w];
      }
      if (same) return a;
    }
    if (archetypes == layout.archetypes) _noArchetype(layout.archetypes);
    final plan = layout.plan(m);
    if (plan.rows < 1) _rowTooLarge();
    final a = archetypes++;
    final s = layout.slots;
    _setArchetype(a, ArchetypeWord.cap, plan.rows);
    _setArchetype(a, ArchetypeWord.ids, (layout.chunkStart + plan.ids) >> 2);
    for (var w = 0; w < words; w++) {
      _setArchetype(a, ArchetypeWord.mask + w, m[w]);
    }
    for (var i = 0; i < s.length; i++) {
      final o = plan.offsets[i];
      if (o != 0) {
        _setArchetype(a, _ce + i, (layout.chunkStart + o) >> s.shift[i]);
      }
    }
    return a;
  }

  /// Takes a free chunk for archetype [a], the lowest one.
  int _newChunk(int a) {
    final int k;
    if (_freeChunkCount > 0) {
      k = _freeChunks[0];
      _freeChunkCount = _heapPop(_freeChunks, _freeChunkCount);
    } else {
      if (_chunkTop == layout.chunks) _noChunk(layout.chunks);
      k = _chunkTop++;
    }
    for (var w = 0; w < ChunkWord.size; w++) {
      _setChunk(k, w, 0);
    }
    _setChunk(k, ChunkWord.archetype, a);
    _setChunk(k, ChunkWord.built, frame);
    final h = _hdr0 + (k << rowBits);
    _words.fillRange(h, h + layout.slots.components, 0);
    _pages[_chunkPage + k] = frame;
    final e = a * _e + ArchetypeWord.chunks;
    _setArchetype(a, ArchetypeWord.chunks, archetypeInfo[e] + 1);
    return k;
  }

  /// Unlinks the empty chunk [k] from archetype [a] and frees it.
  void _dropChunk(int a, int k) {
    final c = k * ChunkWord.size;
    final prev = chunkInfo[c + ChunkWord.prev];
    final next = chunkInfo[c + ChunkWord.next];
    if (prev == 0) {
      _setArchetype(a, ArchetypeWord.first, next);
    } else {
      _setChunk(prev, ChunkWord.next, next);
    }
    if (next == 0) {
      _setArchetype(a, ArchetypeWord.last, prev);
    } else {
      _setChunk(next, ChunkWord.prev, prev);
    }
    _setChunk(k, ChunkWord.archetype, 0);
    _setChunk(k, ChunkWord.rows, 0);
    _setChunk(k, ChunkWord.built, frame);
    _pages[_chunkPage + k] = frame;
    final e = a * _e + ArchetypeWord.chunks;
    _setArchetype(a, ArchetypeWord.chunks, archetypeInfo[e] - 1);
    _freeChunkCount = _heapPush(_freeChunks, _freeChunkCount, k);
  }

  /// Links the new chunk [k] after [prev] in archetype [a], first when
  /// [prev] is 0.
  void _link(int a, int prev, int k) {
    final next = prev == 0
        ? archetypeInfo[a * _e + ArchetypeWord.first]
        : chunkInfo[prev * ChunkWord.size + ChunkWord.next];
    _setChunk(k, ChunkWord.prev, prev);
    _setChunk(k, ChunkWord.next, next);
    if (prev == 0) {
      _setArchetype(a, ArchetypeWord.first, k);
    } else {
      _setChunk(prev, ChunkWord.next, k);
    }
    if (next == 0) {
      _setArchetype(a, ArchetypeWord.last, k);
    } else {
      _setChunk(next, ChunkWord.prev, k);
    }
  }

  int _rows(int k) => chunkInfo[k * ChunkWord.size + ChunkWord.rows];

  /// Inserts [id] into archetype [a] in entity order. Returns its chunk and
  /// row as `chunk << rowBits | row`. The new row holds its id. Its other
  /// columns hold the values of a shifted row, which the caller writes.
  int _insert(int a, int id) {
    final e = a * _e;
    final cap = archetypeInfo[e + ArchetypeWord.cap];
    final last = archetypeInfo[e + ArchetypeWord.last];
    const cw = ChunkWord.size;
    if (last == 0) {
      final k = _newChunk(a);
      _link(a, 0, k);
      return _place(a, k, 0, id);
    }
    if (id > chunkInfo[last * cw + ChunkWord.lastId]) {
      var k = last;
      if (_rows(k) == cap) {
        k = _newChunk(a);
        _link(a, last, k);
      }
      return _place(a, k, _rows(k), id);
    }
    var k = archetypeInfo[e + ArchetypeWord.first];
    while (chunkInfo[k * cw + ChunkWord.lastId] < id) {
      k = chunkInfo[k * cw + ChunkWord.next];
    }
    if (_rows(k) == cap) {
      final prev = chunkInfo[k * cw + ChunkWord.prev];
      if (prev != 0 &&
          _rows(prev) < cap &&
          id < chunkInfo[k * cw + ChunkWord.firstId]) {
        return _place(a, prev, _rows(prev), id);
      }
      _split(a, k);
      if (id > chunkInfo[k * cw + ChunkWord.lastId]) {
        k = chunkInfo[k * cw + ChunkWord.next];
      }
    }
    final ids = (k << rowBits) + archetypeInfo[e + ArchetypeWord.ids];
    var lo = 0, hi = _rows(k);
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_words[ids + mid] < id) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return _place(a, k, lo, id);
  }

  /// Opens row [r] of chunk [k] of archetype [a] for [id].
  int _place(int a, int k, int r, int id) {
    final n = _rows(k);
    if (r < n) _moveRows(a, k, r, k, r + 1, n - r);
    _words[(k << rowBits) + archetypeInfo[a * _e + ArchetypeWord.ids] + r] = id;
    _setChunk(k, ChunkWord.rows, n + 1);
    if (r == 0) _setChunk(k, ChunkWord.firstId, id);
    if (r == n) _setChunk(k, ChunkWord.lastId, id);
    _built(k);
    final e = a * _e + ArchetypeWord.rows;
    _setArchetype(a, ArchetypeWord.rows, archetypeInfo[e] + 1);
    _relocate(a, k, r + 1, n + 1);
    return k << rowBits | r;
  }

  /// Removes row [r] of chunk [k] of archetype [a]. Frees the chunk when it
  /// empties and merges it with a neighbour when both fit three quarters of
  /// a chunk.
  void _removeRow(int a, int k, int r) {
    final n = _rows(k);
    final e = a * _e;
    _setArchetype(
      a,
      ArchetypeWord.rows,
      archetypeInfo[e + ArchetypeWord.rows] - 1,
    );
    if (n == 1) {
      _dropChunk(a, k);
      return;
    }
    if (r < n - 1) _moveRows(a, k, r + 1, k, r, n - 1 - r);
    _setChunk(k, ChunkWord.rows, n - 1);
    final ids = (k << rowBits) + archetypeInfo[e + ArchetypeWord.ids];
    if (r == 0) _setChunk(k, ChunkWord.firstId, _words[ids]);
    if (r == n - 1) _setChunk(k, ChunkWord.lastId, _words[ids + n - 2]);
    _built(k);
    _relocate(a, k, r, n - 1);
    final cap = archetypeInfo[e + ArchetypeWord.cap];
    final limit = cap - (cap >> 2);
    final prev = chunkInfo[k * ChunkWord.size + ChunkWord.prev];
    if (prev != 0 && _rows(prev) + n - 1 <= limit) {
      _append(a, prev, k);
      return;
    }
    final next = chunkInfo[k * ChunkWord.size + ChunkWord.next];
    if (next != 0 && n - 1 + _rows(next) <= limit) _append(a, k, next);
  }

  /// Moves the rows of [src] to the end of [dst], the chunk before it, and
  /// frees [src].
  void _append(int a, int dst, int src) {
    final nd = _rows(dst), ns = _rows(src);
    _moveRows(a, src, 0, dst, nd, ns);
    final hd = _hdr0 + (dst << rowBits), hs = _hdr0 + (src << rowBits);
    for (var c = 0; c < layout.slots.components; c++) {
      if (_words[hs + c] > _words[hd + c]) _words[hd + c] = _words[hs + c];
    }
    _setChunk(dst, ChunkWord.rows, nd + ns);
    _setChunk(
      dst,
      ChunkWord.lastId,
      chunkInfo[src * ChunkWord.size + ChunkWord.lastId],
    );
    _built(dst);
    _relocate(a, dst, nd, nd + ns);
    _dropChunk(a, src);
  }

  /// Moves the upper half of the rows of the full chunk [k] to a new chunk
  /// after it.
  void _split(int a, int k) {
    final n = _rows(k), h = n >> 1;
    final m = _newChunk(a);
    _link(a, k, m);
    _moveRows(a, k, h, m, 0, n - h);
    final hk = _hdr0 + (k << rowBits), hm = _hdr0 + (m << rowBits);
    _words.setRange(hm, hm + layout.slots.components, _words, hk);
    final ids = archetypeInfo[a * _e + ArchetypeWord.ids];
    _setChunk(m, ChunkWord.rows, n - h);
    _setChunk(m, ChunkWord.firstId, _words[(m << rowBits) + ids]);
    _setChunk(
      m,
      ChunkWord.lastId,
      chunkInfo[k * ChunkWord.size + ChunkWord.lastId],
    );
    _setChunk(k, ChunkWord.rows, h);
    _setChunk(k, ChunkWord.lastId, _words[(k << rowBits) + ids + h - 1]);
    _built(k);
    _built(m);
    _relocate(a, m, 0, n - h);
  }

  void _built(int k) {
    _setChunk(k, ChunkWord.built, frame);
    _pages[_chunkPage + k] = frame;
  }

  /// Sets the location of the entities in rows [from] to [to] of chunk [k]
  /// of archetype [a].
  void _relocate(int a, int k, int from, int to) {
    final ids = (k << rowBits) + archetypeInfo[a * _e + ArchetypeWord.ids];
    final base = a << 32 | k << rowBits;
    for (var r = from; r < to; r++) {
      final id = _words[ids + r];
      locations[id] = base | r;
      _stampByte(layout.locations + 8 * id, frame);
    }
  }

  /// Copies [count] rows of every column of archetype [a] from row [rf] of
  /// chunk [kf] to row [rt] of chunk [kt]. The ranges may overlap within a
  /// chunk.
  void _moveRows(int a, int kf, int rf, int kt, int rt, int count) {
    final e = a * _e;
    final s = layout.slots;
    final bytes = _slots[_writing].bytes;
    for (var i = -1; i < s.length; i++) {
      final col = archetypeInfo[e + (i < 0 ? ArchetypeWord.ids : _ce + i)];
      if (col == 0) continue;
      final per = i < 0 ? 1 : s.perRow[i];
      if (per == 0) {
        _moveBits(col, kf, rf, col, kt, rt, count);
        continue;
      }
      final shift = i < 0 ? 2 : s.shift[i];
      final rowBytes = per << shift;
      final start = col << shift;
      final from = (kf << chunkShift) + start + rf * rowBytes;
      final to = (kt << chunkShift) + start + rt * rowBytes;
      bytes.setRange(to, to + count * rowBytes, bytes, from);
    }
  }

  /// Copies [count] bits from row [rf] of the bit column at word [cf] of
  /// chunk [kf] to row [rt] of the column at word [ct] of chunk [kt]. A
  /// column's word is that of chunk 0.
  void _moveBits(int cf, int kf, int rf, int ct, int kt, int rt, int count) {
    final w = _words;
    final bf = (kf << rowBits) + cf, bt = (kt << rowBits) + ct;
    final down = kf == kt && rt > rf;
    for (var j = 0; j < count; j++) {
      final i = down ? count - 1 - j : j;
      final from = rf + i, to = rt + i;
      final bit = (w[bf + (from >> 5)] >> (from & 31)) & 1;
      final wi = bt + (to >> 5), m = 1 << (to & 31);
      w[wi] = bit != 0 ? w[wi] | m : w[wi] & ~m;
    }
  }

  /// Moves [id] at location [l] from archetype [a] to [b]. The components of
  /// both keep their values and versions. The component [added] of [b]
  /// starts at zero, changed in this frame.
  void _move(int id, int l, int a, int b, int added) {
    final at = _insert(b, id);
    final k2 = at >>> rowBits, r2 = at & rowMask;
    final k1 = (l >>> rowBits) & (maxChunks - 1), r1 = l & rowMask;
    final s = layout.slots;
    final ae = a * _e, be = b * _e;
    final bytes = _slots[_writing].bytes;
    final w = _words;
    for (var i = 0; i < s.length; i++) {
      final to = archetypeInfo[be + _ce + i];
      if (to == 0) continue;
      final c = s.component[i];
      final per = s.perRow[i], shift = s.shift[i];
      final version = s.kind[i] == SlotKind.version;
      if (c == added) {
        if (version) {
          w[(k2 << rowBits) + to + r2] = frame;
          w[_hdr0 + (k2 << rowBits) + c] = frame;
        } else if (per == 0) {
          w[(k2 << rowBits) + to + (r2 >> 5)] &= ~(1 << (r2 & 31));
        } else {
          final rb = per << shift;
          final x = (k2 << chunkShift) + (to << shift) + r2 * rb;
          bytes.fillRange(x, x + rb, 0);
        }
        continue;
      }
      final from = archetypeInfo[ae + _ce + i];
      if (per == 0) {
        _moveBits(from, k1, r1, to, k2, r2, 1);
      } else {
        final rb = per << shift;
        final src = (k1 << chunkShift) + (from << shift) + r1 * rb;
        final dst = (k2 << chunkShift) + (to << shift) + r2 * rb;
        bytes.setRange(dst, dst + rb, bytes, src);
      }
      if (version) {
        final v = w[(k2 << rowBits) + to + r2];
        final h = _hdr0 + (k2 << rowBits) + c;
        if (v > w[h]) w[h] = v;
      }
    }
    _locate(id, b, at);
    _removeRow(a, k1, r1);
  }
}

// alloc-cold: the error of a store out of chunks
Never _noChunk(int chunks) => throw StateError(
  'The store has no free chunk of its $chunks. '
  'Make it again with more chunks.',
);

// alloc-cold: the error of a store out of archetypes
Never _noArchetype(int archetypes) => throw StateError(
  'The store has no room for archetype ${archetypes + 1}. '
  'Make it again with more archetypes.',
);

// alloc-cold: the error of an archetype whose row does not fit a chunk
Never _rowTooLarge() => throw StateError(
  'A row of these components does not fit a chunk of $chunkBytes bytes. '
  'Split the components or make their arrays smaller.',
);
