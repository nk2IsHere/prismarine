part of 'store.dart';

/// A system that runs over the chunks of the bound slot, one chunk at a
/// time. Its [query] gives the archetypes that it visits. The query's
/// `changed` table skips each chunk whose version of that component is not
/// above the frame of the system's last run.
///
/// [writes] lists the components that the system writes, each only in the
/// rows of the chunk that it runs over. [readsOthers] lists the components
/// that it reads of other entities, by id. It reads its own rows, single
/// components and asset tables without a declaration. It writes no single
/// component and makes no structural change. A [Schedule] runs chunk
/// systems in stages, on the workers of a [WorkerPool] when it has one.
///
/// A stage runs on the workers from [parallelRows] rows on, the least of its
/// systems. Few rows of much work each, such as the skeletons of a scene,
/// take a lower count than the default of 64.
abstract base class ChunkSystem extends System {
  // alloc-cold: a system is made once
  ChunkSystem(
    super.name,
    this.query, {
    List<Table> writes = const [],
    List<Table> readsOthers = const [],
    this.parallelRows = 64,
  }) : writes = Query._maskOf(query.store, writes),
       readsOthers = Query._maskOf(query.store, readsOthers) {
    for (final t in [...writes, ...readsOthers]) {
      if (!identical(t.store, query.store)) {
        throw ArgumentError('A table of the system $name is of another store.');
      }
    }
  }

  final Query query;

  /// The least rows of a stage that runs on the workers of a pool.
  final int parallelRows;

  /// The masks of the components that the system writes and of those that
  /// it reads of other entities.
  final Uint32List writes;
  final Uint32List readsOthers;

  _Stage? _alone;

  /// Runs the system over the rows from [from] to [to] of [chunk] of the
  /// bound slot. [since] is the frame of the system's last run. A pool may
  /// split a chunk between isolates at multiples of 32 rows.
  void runChunk(int chunk, int from, int to, int since);

  /// Runs the system alone over its chunks on this isolate.
  @override
  void run(int since) {
    // alloc: the stage of a system that runs alone is made once
    final st = _alone ??= _Stage(query.store, [this], serial: true);
    st.sinces[0] = since;
    st.run(null);
  }
}

/// Chunk systems that run chunk by chunk, each chunk's systems in order. A
/// pool splits the rows of a stage into parts that run the same way.
final class _Stage {
  // alloc-cold: a stage is made once
  _Stage(this.store, this.systems, {required this.serial, WorkerPool? pool})
    : writes = Uint32List(store.layout.slots.maskWords),
      readsOthers = Uint32List(store.layout.slots.maskWords),
      sinces = Uint32List(systems.length),
      indices = Int32List(systems.length) {
    var least = 1 << 30;
    for (var j = 0; j < systems.length; j++) {
      final s = systems[j];
      if (s.parallelRows < least) least = s.parallelRows;
      for (var w = 0; w < writes.length; w++) {
        writes[w] |= s.writes[w];
        readsOthers[w] |= s.readsOthers[w];
      }

      if (pool == null) continue;
      final at = pool.systems.indexOf(s);
      if (at < 0 && !serial) {
        throw ArgumentError(
          'The chunk system ${s.name} is not one of the systems of the pool. '
          'Use the systems that the pool made with its setup.',
        );
      }
      indices[j] = at;
    }
    written = Int32List.fromList([
      for (var c = 0; c < store.layout.slots.components; c++)
        if ((writes[c >> 5] >> (c & 31)) & 1 != 0) c,
    ]);
    parallelRows = least < 1 ? 1 : least;
    final components = store.layout.schema.components;
    grain =
        written.any(
          (c) => components[c].fields.any((f) => f.type == FieldType.bit),
        )
        ? 32
        : 1;
  }

  final FrameStore store;
  final List<ChunkSystem> systems;

  /// True for a system that reads of other entities a component that it
  /// writes. It runs on its store's isolate alone.
  final bool serial;
  final Uint32List writes;
  final Uint32List readsOthers;

  /// The components that the stage writes, in ascending order.
  late final Int32List written;

  /// The least rows of the stage that runs on the workers.
  late final int parallelRows;

  /// A part of the stage starts at a multiple of this many rows within a
  /// chunk. A stage that writes a bit field keeps each word of its column
  /// within one part.
  late final int grain;

  /// The frame of each system's last run, set before each run.
  final Uint32List sinces;

  /// The index of each system in the systems of the pool.
  final Int32List indices;

  /// Runs the stage over the bound slot, on the workers of [pool] when it
  /// has one and the stage has 64 rows or more.
  void run(WorkerPool? pool) {
    final list = pool?._chunkList ?? store._localList();
    final rows = store._localRows();
    final n = _collect(list, rows);
    if (n == 0) return;
    if (pool != null &&
        !serial &&
        rows[n] >= parallelRows &&
        pool.workers > 0) {
      pool._run(this, list, rows, n);
      return;
    }
    final chunks = store._chunksOf();
    for (var i = 0; i < n; i++) {
      chunks[list[i]] = (rows[i] + 1) << 1;
    }
    store
      .._stageChunks = chunks
      .._rowFrom = 0
      .._rowTo = rows[n]
      .._stageWrites = writes;
    try {
      _runRange(store, systems, sinces, systems.length, list, 0, 0, n, 0);
    } finally {
      for (var i = 0; i < n; i++) {
        chunks[list[i]] = 0;
      }
      store
        .._stageChunks = null
        .._stageWrites = _noWrites;
    }
  }

  /// Writes the chunks of the archetypes that a system of the stage matches
  /// into [list] archetype by archetype and chunk by chunk. Writes the rows
  /// before each chunk into [rows]. Returns the count of chunks.
  int _collect(Uint32List list, Uint32List rows) {
    final ss = systems;
    for (var j = 0; j < ss.length; j++) {
      ss[j].query._refresh();
    }
    final ai = store.archetypeInfo, ci = store.chunkInfo, e = store._e;
    final na = store.archetypes;
    var n = 0, total = 0;
    for (var a = 1; a < na; a++) {
      var any = false;
      for (var j = 0; j < ss.length && !any; j++) {
        any = ss[j].query._matches(a);
      }
      if (!any) continue;
      for (
        var k = ai[a * e + ArchetypeWord.first];
        k != 0;
        k = ci[k * ChunkWord.size + ChunkWord.next]
      ) {
        rows[n] = total;
        list[n++] = k;
        total += ci[k * ChunkWord.size + ChunkWord.rows];
      }
    }
    rows[n] = total;
    return n;
  }
}

/// Runs the first [n] of [systems] over the bound slot of [store], from row
/// [fromRow] of chunk [from] of [list] to row [toRow] of chunk [to]. For
/// each chunk it runs each system in order whose query matches the chunk's
/// archetype and whose change filter keeps the chunk. [sinces] holds the
/// frame of each system's last run.
void _runRange(
  FrameStore store,
  List<ChunkSystem?> systems,
  Uint32List sinces,
  int n,
  Uint32List list,
  int from,
  int fromRow,
  int to,
  int toRow,
) {
  final ci = store.chunkInfo, ai = store.archetypeInfo, w = store._words;
  final e = store._e, hdr = store._hdr0;
  final last = toRow > 0 ? to : to - 1;
  for (var i = from; i <= last; i++) {
    final k = list[i];
    final a = ci[k * ChunkWord.size + ChunkWord.archetype];
    final r0 = i == from ? fromRow : 0;
    final r1 = i == to ? toRow : ci[k * ChunkWord.size + ChunkWord.rows];
    for (var j = 0; j < n; j++) {
      final s = systems[j]!;
      final q = s.query;
      if (!q._matches(a)) continue;
      final since = sinces[j];
      if (q.changed != null &&
          (ai[a * e + q._vo] == 0 || w[hdr + (k << rowBits) + q._c] <= since)) {
        continue;
      }
      store._system = j;
      s.runChunk(k, r0, r1, since);
    }
  }
}
