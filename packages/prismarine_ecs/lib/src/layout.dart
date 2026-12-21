import 'dart:typed_data';

import 'schema.dart';

/// The largest entity capacity of a store. A ref packs an id into 20 bits.
const maxCapacity = 1 << 20;

/// The bytes of one chunk. A slot is copied forward in pages of this size.
const chunkBytes = 1 << chunkShift;
const chunkShift = 14;

/// The bits of the row in a location. A chunk holds up to 4,096 rows.
const rowBits = 12;
const rowMask = (1 << rowBits) - 1;
const maxRows = 1 << rowBits;

/// The largest chunk count of a store. A location packs the chunk into 20
/// bits.
const maxChunks = 1 << 20;

/// The words of a slot's header, as indices of 32-bit words.
abstract final class Header {
  /// One of [writing], [published] or the poison of a checked store.
  static const state = 0;
  static const frame = 1;

  /// The frame of the slot that this slot was copied from, 0 for none.
  static const prevFrame = 2;

  /// One past the highest id that the store has given out.
  static const highWater = 3;

  /// The number of live entities.
  static const live = 4;

  /// The number of archetypes, the void one included.
  static const archetypes = 5;

  /// 1 when the change logs keep the order of their writes. A slot that no
  /// reader received at its publish has such logs.
  static const unsortedLogs = 6;

  /// The first of the change log lengths, one per component.
  static const logLengths = 8;

  static const writing = 1;
  static const published = 2;
}

/// The words of a chunk's entry in the chunk table. A chunk of archetype 0
/// is free.
abstract final class ChunkWord {
  static const archetype = 0;
  static const rows = 1;

  /// The next and the previous chunk of the archetype, 0 for none.
  static const next = 2;
  static const prev = 3;
  static const firstId = 4;
  static const lastId = 5;

  /// The frame of the last change of the chunk's rows, their number or
  /// order.
  static const built = 6;

  /// The words of one entry.
  static const size = 8;
}

/// The words of an archetype's entry in the archetype table. The mask of its
/// components and the column of each slot follow these words.
abstract final class ArchetypeWord {
  /// The rows of one chunk.
  static const cap = 0;

  /// The first and the last chunk, 0 for none.
  static const first = 1;
  static const last = 2;
  static const chunks = 3;
  static const rows = 4;

  /// The column of the entity ids, in 32-bit words from the slot's start
  /// for chunk 0.
  static const ids = 5;
  static const mask = 6;
}

/// The kind of a column slot.
enum SlotKind { version, value, poolOffset, poolLength }

/// The columns that a chunk can hold, numbered over the schema. Each
/// component that is not single has a version slot, then one slot per field
/// and two per pool field, its offset and its length. An archetype's entry
/// holds for each slot the place of its column in chunk 0, in elements of
/// the slot from the slot's start, or 0 where the archetype lacks the
/// component. Chunk `k` adds `k << (chunkShift - shift)` elements.
final class ColumnSlots {
  factory ColumnSlots(Schema schema) {
    final component = <int>[], field = <int>[], shift = <int>[];
    final perRow = <int>[], kind = <SlotKind>[];
    final versions = <int>[];
    final ends = <int>[];
    final fields = <List<int>>[];
    void add(int c, int f, int s, int n, SlotKind k) {
      component.add(c);
      field.add(f);
      shift.add(s);
      perRow.add(n);
      kind.add(k);
    }

    for (var c = 0; c < schema.components.length; c++) {
      final def = schema.components[c];
      final mine = List.filled(def.fields.length, -1);
      if (def.single) {
        versions.add(-1);
        ends.add(-1);
        fields.add(List.unmodifiable(mine));
        continue;
      }
      versions.add(component.length);
      add(c, -1, 2, 1, SlotKind.version);
      for (var f = 0; f < def.fields.length; f++) {
        final d = def.fields[f];
        mine[f] = component.length;
        if (d.pool) {
          add(c, f, 2, 1, SlotKind.poolOffset);
          add(c, f, 2, 1, SlotKind.poolLength);
        } else if (d.type == FieldType.bit) {
          add(c, f, 2, 0, SlotKind.value);
        } else {
          add(c, f, shiftOf(d.type.bytes), d.count, SlotKind.value);
        }
      }
      fields.add(List.unmodifiable(mine));
      ends.add(component.length);
    }
    final words = (schema.components.length + 31) >> 5;
    return ColumnSlots._(
      schema.components.length,
      words,
      List.unmodifiable(component),
      List.unmodifiable(field),
      List.unmodifiable(shift),
      List.unmodifiable(perRow),
      List.unmodifiable(kind),
      List.unmodifiable(versions),
      List.unmodifiable(ends),
      List.unmodifiable(fields),
    );
  }

  ColumnSlots._(
    this.components,
    this.maskWords,
    this.component,
    this.field,
    this.shift,
    this.perRow,
    this.kind,
    this.versionSlot,
    this.slotsEnd,
    this.fieldSlots,
  ) : columnsAt = ArchetypeWord.mask + maskWords,
      entryWords = ArchetypeWord.mask + maskWords + component.length;

  final int components;

  /// The 32-bit words of an archetype's mask.
  final int maskWords;

  /// The word of an archetype's entry that holds the column of slot 0.
  final int columnsAt;

  /// The words of one archetype's entry.
  final int entryWords;

  /// The component and the field of each slot. A version slot has field -1.
  final List<int> component;
  final List<int> field;

  /// The log2 of the bytes of an element of each slot. A bit field counts
  /// in 32-bit words.
  final List<int> shift;

  /// The elements of one row in each slot, 0 for a bit.
  final List<int> perRow;
  final List<SlotKind> kind;

  /// The version slot of each component, -1 for a single one. The slots of
  /// a component run from its version slot to its end in [slotsEnd].
  final List<int> versionSlot;
  final List<int> slotsEnd;

  /// The slot of each field of each component. A pool field has its offset
  /// slot here and its length slot after it.
  final List<List<int>> fieldSlots;

  int get length => component.length;

  /// Returns the log2 of [bytes].
  static int shiftOf(int bytes) => switch (bytes) {
    8 => 3,
    4 => 2,
    2 => 1,
    _ => 0,
  };
}

/// The rows of one chunk of an archetype and the byte offset of each column
/// within the chunk, 0 for a slot that the archetype lacks.
final class ChunkPlan {
  ChunkPlan(this.rows, this.ids, this.offsets);

  final int rows;
  final int ids;
  final List<int> offsets;
}

/// The sizes that a [Layout] places its regions for, at least its own
/// sizes. A store whose layout has room grows in place up to them.
final class Room {
  /// Room for [capacity] entities, [pools] records in each pool field in
  /// the order of [Schema.pools] and [chunks] chunks. A [chunks] of 0 takes
  /// room for the capacity in the archetype of every component.
  const Room(this.capacity, this.pools, {this.chunks = 0});

  final int capacity;
  final List<int> pools;
  final int chunks;
}

/// The places of every region in the arena of one slot, in bytes from its
/// start. The layout follows from the schema and the capacities alone. A
/// reader computes the same layout as the writer.
///
/// The header and the change logs come first. They hold the slot's own
/// frame and are not copied forward. Every region after them starts at a
/// multiple of 64 bytes. The chunks start at a multiple of [chunkBytes].
///
/// A layout with a [room] places its regions for the room's sizes. Each
/// layout of the same schema and room places them at the same offsets, and
/// only the first bytes of each region up to the layout's own sizes are in
/// use.
final class Layout {
  /// Lays out [schema] for [capacity] entities, [pools] records in each pool
  /// field in the order of [Schema.pools], [chunks] chunks and up to
  /// [archetypes] archetypes. A [chunks] of 0 takes room for the capacity
  /// in the archetype of every component. A [room] places the regions for
  /// its sizes.
  factory Layout(
    Schema schema,
    int capacity,
    List<int> pools, {
    int chunks = 0,
    int archetypes = 256,
    Room? room,
  }) {
    _checkCapacity(capacity, 'capacity');
    final poolFields = schema.pools;
    _checkPools(pools, poolFields.length, 'pools');
    if (archetypes < 2 || archetypes > 1 << 16) {
      throw ArgumentError.value(archetypes, 'archetypes', 'not in 2 to 65536');
    }
    final slots = ColumnSlots(schema);
    final n = schema.components.length;
    final header = _align(4 * (Header.logLengths + n));
    for (var c = 0; c < n; c++) {
      final def = schema.components[c];
      if (def.single) {
        if (def.fields.isEmpty || def.fields.any((f) => f.pool)) {
          throw ArgumentError(
            'The single component ${def.name} needs fields and has no pool '
            'field.',
          );
        }
        continue;
      }
      final one = _plan(slots, header, [c]);
      if (one.rows < 1) {
        throw ArgumentError(
          'A row of ${def.name} does not fit a chunk of $chunkBytes bytes.',
        );
      }
    }
    if (chunks == 0) {
      chunks = _chunksFor(schema, slots, header, capacity, archetypes);
    }
    _checkChunks(chunks, 'chunks');
    var roomCapacity = capacity, roomPools = pools, roomChunks = chunks;
    Room? placed;
    if (room != null) {
      _checkCapacity(room.capacity, 'room.capacity');
      _checkPools(room.pools, poolFields.length, 'room.pools');
      roomCapacity = room.capacity;
      roomPools = room.pools;
      roomChunks = room.chunks == 0
          ? _chunksFor(schema, slots, header, roomCapacity, archetypes)
          : room.chunks;
      _checkChunks(roomChunks, 'room.chunks');
      if (roomCapacity < capacity || roomChunks < chunks) {
        throw ArgumentError(
          'The room of $roomCapacity entities and $roomChunks chunks is '
          'below the layout of $capacity entities and $chunks chunks.',
        );
      }
      for (var p = 0; p < pools.length; p++) {
        if (roomPools[p] < pools[p]) {
          throw ArgumentError.value(
            roomPools[p],
            'room.pools',
            'below ${pools[p]} records of pool $p',
          );
        }
      }
      placed = Room(
        roomCapacity,
        List.unmodifiable(roomPools),
        chunks: roomChunks,
      );
    }
    final words = (capacity + 31) >> 5;
    final roomWords = (roomCapacity + 31) >> 5;
    var at = header;
    int take(int bytes) {
      final start = at;
      at = _align(at + bytes);
      return start;
    }

    final logs = [
      for (final c in schema.components) c.single ? -1 : take(4 * roomCapacity),
    ];
    at = _page(at);
    final persistent = at;
    final generations = take(4 * roomCapacity);
    final alive = take(4 * roomWords);
    final locations = take(8 * roomCapacity);
    final blocks = (capacity + 255) >> 8;
    final roomBlocks = (roomCapacity + 255) >> 8;
    final lost = [
      for (final c in schema.components) c.single ? -1 : take(4 * roomCapacity),
    ];
    final lostBlocks = [
      for (final c in schema.components) c.single ? -1 : take(4 * roomBlocks),
    ];
    final chunkTable = take(4 * ChunkWord.size * roomChunks);
    final archetypeTable = take(4 * slots.entryWords * archetypes);
    final singles = <int>[];
    final singleFields = <List<int>>[];
    for (final c in schema.components) {
      if (!c.single) {
        singles.add(-1);
        singleFields.add(const []);
        continue;
      }
      final start = at;
      var inner = 8;
      final offsets = <int>[];
      for (final f in c.fields) {
        final bytes = f.type == FieldType.bit ? 4 : f.type.bytes * f.count;
        offsets.add(start + inner);
        inner = (inner + bytes + 7) & ~7;
      }
      take(inner);
      singles.add(start);
      singleFields.add(List.unmodifiable(offsets));
    }
    final poolData = <int>[];
    final poolElements = <int>[];
    for (var p = 0; p < poolFields.length; p++) {
      final (c, f) = poolFields[p];
      final field = schema.components[c].fields[f];
      poolElements.add(pools[p] * field.count);
      poolData.add(take(roomPools[p] * field.count * field.type.bytes));
    }
    at = _page(at);
    final chunkStart = at;
    at += roomChunks * chunkBytes;
    return Layout._(
      schema,
      slots,
      capacity,
      words,
      List.unmodifiable(pools),
      chunks,
      archetypes,
      at,
      header,
      persistent,
      List.unmodifiable(logs),
      generations,
      alive,
      locations,
      blocks,
      List.unmodifiable(lost),
      List.unmodifiable(lostBlocks),
      chunkTable,
      archetypeTable,
      List.unmodifiable(singles),
      List.unmodifiable(singleFields),
      List.unmodifiable(poolData),
      List.unmodifiable(poolElements),
      chunkStart,
      placed,
    );
  }

  Layout._(
    this.schema,
    this.slots,
    this.capacity,
    this.words,
    this.pools,
    this.chunks,
    this.archetypes,
    this.size,
    this.header,
    this.persistent,
    this.logs,
    this.generations,
    this.alive,
    this.locations,
    this.blocks,
    this.lost,
    this.lostBlocks,
    this.chunkTable,
    this.archetypeTable,
    this.singles,
    this.singleFields,
    this.poolData,
    this.poolElements,
    this.chunkStart,
    this.room,
  );

  final Schema schema;
  final ColumnSlots slots;
  final int capacity;

  /// The 32-bit words of one bit set over the entities.
  final int words;

  /// The records of each pool field, in the order of [Schema.pools].
  final List<int> pools;
  final int chunks;

  /// The largest number of archetypes, the void one included.
  final int archetypes;

  /// The bytes of one slot's arena, a multiple of [chunkBytes].
  final int size;

  /// The bytes of the header.
  final int header;

  /// The first byte that is copied forward, a multiple of [chunkBytes].
  final int persistent;

  /// The change log of each component, one 32-bit word per entity, -1 for a
  /// single component.
  final List<int> logs;

  /// The generation of each entity, one 32-bit word each.
  final int generations;

  /// The live bits of the entities.
  final int alive;

  /// The location of each entity, one 64-bit word with its archetype in the
  /// high 32 bits, then its chunk and its row.
  final int locations;

  /// The number of blocks of 256 entities.
  final int blocks;

  /// The frame in which each entity last lost each component, one 32-bit
  /// word per entity. [lostBlocks] holds the highest of them per block of 256
  /// entities.
  final List<int> lost;
  final List<int> lostBlocks;

  /// The chunk table, [ChunkWord.size] words per chunk.
  final int chunkTable;

  /// The archetype table, [ColumnSlots.entryWords] words per archetype.
  final int archetypeTable;

  /// The record of each single component, its version first, or -1. The
  /// byte offset of each field of a single component.
  final List<int> singles;
  final List<List<int>> singleFields;

  /// The data of each pool field and its number of elements.
  final List<int> poolData;
  final List<int> poolElements;

  /// The first chunk. Chunk 0 is void and holds no rows.
  final int chunkStart;

  /// The sizes that the regions are placed for, or null for the layout's
  /// own sizes.
  final Room? room;

  /// Returns true when a layout of [capacity] entities, [pools] records and
  /// [chunks] chunks fits the [room] of this one.
  bool roomFor(int capacity, List<int> pools, int chunks) {
    final r = room;
    if (r == null || capacity > r.capacity || chunks > r.chunks) return false;
    for (var p = 0; p < pools.length; p++) {
      if (pools[p] > r.pools[p]) return false;
    }
    return true;
  }

  /// Returns the start and the end of each region up to the layout's own
  /// sizes, as pairs of byte offsets.
  // alloc-cold: once per store and per grow
  List<int> spans() {
    final out = <int>[0, header];
    void add(int start, int bytes) {
      if (start >= 0 && bytes > 0) out.addAll([start, start + bytes]);
    }

    for (final at in logs) {
      add(at, 4 * capacity);
    }
    add(generations, 4 * capacity);
    add(alive, 4 * words);
    add(locations, 8 * capacity);
    for (final at in lost) {
      add(at, 4 * capacity);
    }
    for (final at in lostBlocks) {
      add(at, 4 * blocks);
    }
    add(chunkTable, 4 * ChunkWord.size * chunks);
    final first = poolData.isEmpty ? chunkStart : poolData.first;
    // The archetype table and the singles.
    add(archetypeTable, first - archetypeTable);
    for (var p = 0; p < poolData.length; p++) {
      final (c, f) = schema.pools[p];
      add(
        poolData[p],
        poolElements[p] * schema.components[c].fields[f].type.bytes,
      );
    }
    add(chunkStart, chunks * chunkBytes);
    return out;
  }

  /// Plans a chunk of the archetype of the components in [mask].
  ChunkPlan plan(Uint32List mask) => _plan(slots, header, [
    for (var c = 0; c < slots.components; c++)
      if ((mask[c >> 5] >> (c & 31)) & 1 != 0) c,
  ]);
}

/// Returns the plan of a chunk of [components], with the most rows that fit
/// [chunkBytes] and [maxRows].
ChunkPlan _plan(ColumnSlots s, int header, List<int> components) {
  final inside = List.filled(s.components, false);
  for (final c in components) {
    inside[c] = true;
  }
  int bytes(int slot, int n) => s.perRow[slot] == 0
      ? 4 * ((n + 31) >> 5)
      : (n * s.perRow[slot]) << s.shift[slot];
  int total(int n) {
    var at = header + _align(4 * n);
    for (var i = 0; i < s.length; i++) {
      if (inside[s.component[i]]) at += _align(bytes(i, n));
    }
    return at;
  }

  var lo = 0, hi = maxRows;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (total(mid) <= chunkBytes) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  final rows = lo;
  final offsets = List.filled(s.length, 0);
  final ids = header;
  var at = header + _align(4 * rows);
  for (var i = 0; i < s.length; i++) {
    if (!inside[s.component[i]]) continue;
    offsets[i] = at;
    at += _align(bytes(i, rows));
  }
  return ChunkPlan(rows, ids, List.unmodifiable(offsets));
}

/// Returns the default chunk count of [capacity] entities, room for them in
/// the archetype of every component.
int _chunksFor(
  Schema schema,
  ColumnSlots slots,
  int header,
  int capacity,
  int archetypes,
) {
  final all = [
    for (var c = 0; c < schema.components.length; c++)
      if (!schema.components[c].single) c,
  ];
  final full = _plan(slots, header, all).rows;
  final perChunk = full < 1 ? 1 : full;
  return 1 +
      (3 * capacity + perChunk - 1) ~/ perChunk +
      (archetypes < capacity ? archetypes : capacity);
}

void _checkCapacity(int capacity, String name) {
  if (capacity < 1 || capacity > maxCapacity) {
    throw ArgumentError.value(capacity, name, 'not in 1 to 1048576');
  }
}

void _checkPools(List<int> pools, int fields, String name) {
  if (pools.length != fields) {
    throw ArgumentError.value(
      pools.length,
      name,
      'the schema has $fields pool fields',
    );
  }
  for (final n in pools) {
    if (n < 0) throw ArgumentError.value(n, name, 'negative');
  }
}

void _checkChunks(int chunks, String name) {
  if (chunks < 2 || chunks > maxChunks) {
    throw ArgumentError.value(chunks, name, 'not in 2 to 1048576');
  }
}

int _align(int n) => (n + 63) & ~63;
int _page(int n) => (n + chunkBytes - 1) & ~(chunkBytes - 1);
