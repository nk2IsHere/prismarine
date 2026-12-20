part of 'store.dart';

/// Makes the store of [FrameWriter.grown]. The regions of the slot that
/// [old] writes are copied in blocks to the same entities, chunks and pool
/// records of the larger layout, and the writer's free lists with them.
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
  final w = FrameWriter.create(
    schema,
    capacity: capacity,
    pools: sizes,
    slots: old.slots,
    chunks: fit.chunks < ol.chunks ? ol.chunks : fit.chunks,
    archetypes: ol.archetypes,
    checked: old.checked,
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
    b._start.setRange(0, a._count, a._start);
    b._size.setRange(0, a._count, a._size);
    b
      .._count = a._count
      .._top = a._top;
  }
  copy(
    ol.chunkStart + chunkBytes,
    nl.chunkStart + chunkBytes,
    (old._chunkTop - 1) * chunkBytes,
  );
  w
    ..highWater = old.highWater
    ..live = old.live
    ..structure = old.structure
    ..archetypes = old.archetypes
    .._chunkTop = old._chunkTop
    .._freeChunkCount = old._freeChunkCount
    .._freeCount = old._freeCount;
  w._freeChunks.setRange(0, old._freeChunkCount, old._freeChunks);
  w._free.setRange(0, old._freeCount, old._free);
  w._addEdge.setAll(0, old._addEdge);
  w._removeEdge.setAll(0, old._removeEdge);
  w._pages.fillRange(0, w._pages.length, old.frame);
  return w;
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
