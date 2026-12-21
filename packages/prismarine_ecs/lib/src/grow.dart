part of 'store.dart';

/// Makes the store of [FrameWriter.grown]. Within [old]'s room the store
/// takes over [old]'s arenas. Else the regions of the slot that [old] writes
/// are copied in blocks to the same entities, chunks and pool records of
/// the larger layout. The writer's free lists go with them.
// alloc-cold: a store that outgrew its layout
FrameWriter _grown(FrameWriter old, int capacity, Map<String, int> pools) {
  if (old._writing < 0) _noFrame('grown');
  if (old._stageChunks != null) _structureInStage('grown');
  if (old._hasReader || old._workerPools.isNotEmpty) {
    throw StateError(
      'A store with readers or worker pools cannot grow. Detach them first.',
    );
  }
  final ol = old.layout, schema = ol.schema;
  if (capacity < ol.capacity) {
    throw ArgumentError.value(capacity, 'capacity', 'below ${ol.capacity}');
  }
  final sizes = <String, int>{};
  final records = <int>[];
  for (var p = 0; p < schema.pools.length; p++) {
    final (c, f) = schema.pools[p];
    final def = schema.components[c];
    final key = '${def.name}.${def.fields[f].name}';
    final n = pools[key] ?? ol.pools[p];
    if (n < ol.pools[p]) {
      throw ArgumentError.value(n, key, 'below ${ol.pools[p]} records');
    }
    sizes[key] = n;
    records.add(n);
  }
  for (final key in pools.keys) {
    if (!sizes.containsKey(key)) {
      throw ArgumentError(
        '$key in pools is not a pool field of the schema ${schema.name}.',
      );
    }
  }
  final fit = Layout(schema, capacity, records, archetypes: ol.archetypes);
  final chunks = fit.chunks < ol.chunks ? ol.chunks : fit.chunks;
  if (ol.roomFor(capacity, records, chunks)) {
    return _grownInPlace(
      old,
      Layout(
        schema,
        capacity,
        records,
        chunks: chunks,
        archetypes: ol.archetypes,
        room: ol.room,
      ),
    );
  }
  final room = ol.room;
  final w = _make(
    Layout(
      schema,
      capacity,
      records,
      chunks: chunks,
      archetypes: ol.archetypes,
      room: room == null ? null : _wider(schema, room, fit, chunks),
    ),
    old.slots,
    old.checked,
  )..begin(old.frame);
  final nl = w.layout;
  final src = old._slots[old._writing], dst = w._slots[w._writing];
  final from = src.bytes, to = dst.bytes;
  void copy(int a, int b, int n) => to.setRange(b, b + n, from, a);

  copy(ol.generations, nl.generations, 4 * ol.capacity);
  copy(ol.alive, nl.alive, 4 * ol.words);
  copy(ol.locations, nl.locations, 8 * ol.capacity);
  for (var c = 0; c < ol.lost.length; c++) {
    if (ol.lost[c] < 0) continue;
    copy(ol.lost[c], nl.lost[c], 4 * ol.capacity);
    copy(ol.lostBlocks[c], nl.lostBlocks[c], 4 * ol.blocks);
    final t = src.tracks[c], u = dst.tracks[c];
    copy(ol.logs[c], nl.logs[c], 4 * t.length);
    u
      ..length = t.length
      .._sorted = t._sorted
      .._sortedAt = t._sortedAt;
  }
  copy(ol.chunkTable, nl.chunkTable, 4 * ChunkWord.size * old._chunkTop);
  copy(ol.archetypeTable, nl.archetypeTable, 4 * old._e * old.archetypes);
  _rebaseColumns(w, old.archetypes, nl.chunkStart - ol.chunkStart);
  for (var c = 0; c < ol.singles.length; c++) {
    if (ol.singles[c] >= 0) {
      copy(ol.singles[c], nl.singles[c], _singleBytes(schema.components[c]));
    }
  }
  for (var p = 0; p < old._pools.length; p++) {
    final a = old._pools[p], b = w._pools[p];
    copy(ol.poolData[p], nl.poolData[p], a._top * a.stride * a.bytes);
    b.reserved.setRange(0, ol.capacity, a.reserved);
    b
      .._start = Uint32List.fromList(a._start)
      .._size = Uint32List.fromList(a._size)
      .._count = a._count
      .._top = a._top;
  }
  copy(
    ol.chunkStart + chunkBytes,
    nl.chunkStart + chunkBytes,
    (old._chunkTop - 1) * chunkBytes,
  );
  _takeState(old, w);
  _stampSpans(w, old.frame);
  return w;
}

/// Makes the store of [layout], which has [old]'s room, over [old]'s arenas.
/// The slot that [old] writes becomes the new store's slot 0.
FrameWriter _grownInPlace(FrameWriter old, Layout layout) {
  final ol = old.layout;
  final n = old.slots, first = old._writing;
  final raw = [for (var s = 0; s < n; s++) old._raw[(first + s) % n]];
  final addresses = [
    for (var s = 0; s < n; s++) old._slots[(first + s) % n].address,
  ];
  _commit(layout, addresses, old._side);
  FrameWriter._finalizer.detach(old);
  FrameWriter._roomFinalizer.detach(old);
  old._givenAway = true;
  final w = FrameWriter._(
    layout,
    old.checked,
    raw,
    addresses,
    reserved: old._reserved,
    side: old._side,
  )..archetypes = old.archetypes;
  w.begin(old.frame);
  final src = old._slots[first], dst = w._slots[w._writing];
  for (var c = 0; c < ol.lost.length; c++) {
    if (ol.lost[c] < 0) continue;
    final t = src.tracks[c];
    dst.tracks[c]
      ..length = t.length
      .._sorted = t._sorted
      .._sortedAt = t._sortedAt;
  }
  for (var p = 0; p < old._pools.length; p++) {
    final a = old._pools[p];
    w._pools[p]
      .._start = a._start
      .._size = a._size
      .._count = a._count
      .._top = a._top;
  }
  _takeState(old, w, lists: false);
  _stampSpans(w, old.frame);
  return w;
}

/// Gives [w] the counts, the free lists and the edges of [old]. Without
/// [lists] the free ids are in the writer's lists that [w] took over.
void _takeState(FrameWriter old, FrameWriter w, {bool lists = true}) {
  w
    ..highWater = old.highWater
    ..live = old.live
    ..structure = old.structure
    ..archetypes = old.archetypes
    .._chunkTop = old._chunkTop
    .._freeChunkCount = old._freeChunkCount
    .._freeCount = old._freeCount;
  w._freeChunks.setRange(0, old._freeChunkCount, old._freeChunks);
  if (lists) w._free.setRange(0, old._freeCount, old._free);
  w._addEdge.setAll(0, old._addEdge);
  w._removeEdge.setAll(0, old._removeEdge);
}

/// Stamps the pages of [w]'s regions up to its sizes with [frame]. A store
/// with room leaves the pages beyond them unstamped, which are not
/// committed on Windows.
void _stampSpans(FrameWriter w, int frame) {
  final pages = w._pages;
  if (w.layout.room == null) {
    pages.fillRange(0, pages.length, frame);
    return;
  }
  final spans = w.layout.spans();
  for (var i = 0; i < spans.length; i += 2) {
    final from = spans[i] >> chunkShift;
    final to = (spans[i + 1] + chunkBytes - 1) >> chunkShift;
    pages.fillRange(from, to, frame);
  }
}

/// Returns [room] with each size that [fit] and [chunks] pass doubled until
/// it holds them.
Room _wider(Schema schema, Room room, Layout fit, int chunks) {
  int twice(int size, int need, int most) {
    var n = size < 1 ? 1 : size;
    while (n < need) {
      n *= 2;
    }
    return n > most ? most : n;
  }

  final capacity = twice(room.capacity, fit.capacity, maxCapacity);
  final roomChunks = Layout(
    schema,
    capacity,
    room.pools,
    archetypes: fit.archetypes,
  ).chunks;
  return Room(
    capacity,
    [
      for (var p = 0; p < fit.pools.length; p++)
        twice(room.pools[p], fit.pools[p], 1 << 62),
    ],
    chunks: roomChunks < chunks
        ? twice(room.chunks, chunks, maxChunks)
        : roomChunks,
  );
}

/// Moves the column places of [w]'s first [archetypes] archetypes by
/// [delta] bytes, the shift of the first chunk between two layouts.
void _rebaseColumns(FrameWriter w, int archetypes, int delta) {
  final info = w.archetypeInfo, s = w.layout.slots;
  for (var a = 1; a < archetypes; a++) {
    final e = a * w._e;
    info[e + ArchetypeWord.ids] += delta >> 2;
    for (var i = 0; i < s.length; i++) {
      final at = e + w._ce + i;
      if (info[at] != 0) info[at] += delta >> s.shift[i];
    }
  }
}

/// The bytes of the record of the single component [def], as [Layout]
/// places it.
int _singleBytes(ComponentDef def) {
  var inner = 8;
  for (final f in def.fields) {
    final bytes = f.type == FieldType.bit ? 4 : f.type.bytes * f.count;
    inner = (inner + bytes + 7) & ~7;
  }
  return inner;
}
