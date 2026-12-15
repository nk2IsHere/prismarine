import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'layout.dart';
import 'schema.dart';

part 'copy.dart';
part 'pool.dart';
part 'query.dart';
part 'reader.dart';
part 'rows.dart';
part 'table.dart';
part 'track.dart';
part 'views.dart';
part 'writer.dart';

/// The message to a reader that the writer closes the store.
const _closeCode = 0xFF;

/// A handle of an entity that holds its id and the generation of the id. A
/// handle of a despawned entity is stale. [FrameStore.idOf] detects it.
extension type const Entity(int bits) {
  int get id => bits & 0xFFFFFFFF;
  int get generation => bits >>> 32;
}

/// The data a reader needs to attach to a store on another isolate. It holds
/// only numbers and a port.
final class StoreDescriptor {
  const StoreDescriptor._(
    this.hash,
    this.capacity,
    this.pools,
    this.chunks,
    this.archetypes,
    this.addresses,
    this.checked,
    this.port,
  );

  /// The hash of the writer's schema.
  final int hash;
  final int capacity;

  /// The records of each pool field, in schema order.
  final List<int> pools;
  final int chunks;
  final int archetypes;

  /// The address of each slot's arena.
  final List<int> addresses;
  final bool checked;

  /// The writer's port for subscriptions and releases.
  final SendPort port;
}

/// The views of one slot's arena. The last slot of a store has views of
/// length 0, which a store binds while it holds no slot.
final class _Slot {
  _Slot(Layout l, this.address, {required bool empty})
    : bytes = Pointer<Uint8>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size),
      u16 = Pointer<Uint16>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 1),
      words = _u32(address, empty ? 0 : l.size >> 2),
      i32 = Pointer<Int32>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 2),
      f32 = Pointer<Float>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 2),
      f64 = Pointer<Double>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 3),
      i64 = Pointer<Int64>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 3),
      locations = Pointer<Uint64>.fromAddress(
        address + l.locations,
      ).asTypedList(empty ? 0 : l.capacity),
      generations = _u32(address + l.generations, empty ? 0 : l.capacity),
      alive = _u32(address + l.alive, empty ? 0 : l.words),
      chunkInfo = _u32(
        address + l.chunkTable,
        empty ? 0 : ChunkWord.size * l.chunks,
      ),
      archetypeInfo = _u32(
        address + l.archetypeTable,
        empty ? 0 : l.slots.entryWords * l.archetypes,
      ),
      lost = [
        for (final at in l.lost)
          _u32(address + (at < 0 ? 0 : at), empty || at < 0 ? 0 : l.capacity),
      ],
      lostBlocks = [
        for (final at in l.lostBlocks)
          _u32(address + (at < 0 ? 0 : at), empty || at < 0 ? 0 : l.blocks),
      ],
      tracks = [
        for (var c = 0; c < l.logs.length; c++)
          Track._(
            c,
            _u32(
              address + (l.logs[c] < 0 ? 0 : l.logs[c]),
              empty || l.logs[c] < 0 ? 0 : l.capacity,
            ),
          ),
      ];

  final int address;
  final Uint8List bytes;
  final Uint16List u16;

  /// The arena as 32-bit words. The header is its first words.
  final Uint32List words;
  final Int32List i32;
  final Float32List f32;
  final Float64List f64;
  final Int64List i64;
  final Uint64List locations;
  final Uint32List generations;
  final Uint32List alive;
  final Uint32List chunkInfo;
  final Uint32List archetypeInfo;
  final List<Uint32List> lost;
  final List<Uint32List> lostBlocks;
  final List<Track> tracks;

  /// The frame that the writer writes into the slot, or -1 where the slot is
  /// read only.
  int frame = -1;
}

Uint32List _u32(int address, int length) =>
    Pointer<Uint32>.fromAddress(address).asTypedList(length);

/// An entity-component store whose columns are in native memory, one arena
/// per slot. A [FrameWriter] writes it on one isolate and [FrameReader]s read
/// it on others. Tables, queries and systems work on both. They see the slot
/// that the store has bound. That is the slot being written on the writer and
/// the slot held on a reader.
///
/// The entities that have the same components share an archetype. Its rows
/// are in chunks of [chunkBytes] with one packed column per field, in
/// ascending entity order. Chunk and archetype numbers below are those of
/// the bound slot. A chunk or an archetype of -1 is none.
abstract base class FrameStore {
  FrameStore._(
    Layout layout,
    bool checked,
    List<int> addresses,
    Uint32List pages,
  ) : this._with(layout, checked, pages, [
        for (final a in addresses) _Slot(layout, a, empty: false),
        _Slot(layout, addresses.first, empty: true),
      ]);

  FrameStore._with(this.layout, this.checked, this._pages, this._slots)
    : _bound = _slots.length - 1,
      _hdr0 = layout.chunkStart >> 2,
      _chunkPage = layout.chunkStart >> chunkShift,
      _e = layout.slots.entryWords,
      aliveBits = _slots.last.alive,
      generations = _slots.last.generations,
      locations = _slots.last.locations,
      chunkInfo = _slots.last.chunkInfo,
      archetypeInfo = _slots.last.archetypeInfo,
      _words = _slots.last.words;

  final Layout layout;

  /// Poisons the slots that no one holds and checks every release.
  final bool checked;
  final List<_Slot> _slots;
  final _tables = <TableBase>[];
  int _bound;

  /// The frame of the last change of each page of a slot, on the writer.
  final Uint32List _pages;

  /// The word of the chunk versions of chunk 0 and the page of chunk 0.
  final int _hdr0;
  final int _chunkPage;

  /// The words of one archetype's entry.
  final int _e;

  /// The frame of the bound slot, or of the last one bound.
  int frame = 0;

  /// The frame of the slot that the bound slot was copied from.
  int prevFrame = 0;

  /// One past the highest id given out.
  int highWater = 0;

  /// The number of live entities.
  int live = 0;

  /// The number of archetypes, the void archetype 0 included.
  int archetypes = 0;

  /// The count of the moves of rows, which a query checks in a build with
  /// asserts.
  int structure = 0;

  /// The live bits of the bound slot.
  Uint32List aliveBits;

  /// The generations of the bound slot.
  Uint32List generations;

  /// The location of each entity in the bound slot, its archetype in the
  /// high 32 bits, then its chunk and its row.
  Uint64List locations;

  /// The chunk table and the archetype table of the bound slot.
  Uint32List chunkInfo;
  Uint32List archetypeInfo;

  Uint32List _words;

  Schema get schema => layout.schema;
  int get slots => _slots.length - 1;

  /// The slot bound now, or -1 while the store holds none.
  int get slot => _bound == _slots.length - 1 ? -1 : _bound;

  int get _empty => _slots.length - 1;

  void _bind(int s) {
    _bound = s;
    final v = _slots[s];
    aliveBits = v.alive;
    generations = v.generations;
    locations = v.locations;
    chunkInfo = v.chunkInfo;
    archetypeInfo = v.archetypeInfo;
    _words = v.words;
    final tables = _tables;
    for (var i = 0; i < tables.length; i++) {
      tables[i]._bind(v, s);
    }
  }

  // alloc-cold: a table is made once per store
  /// Returns the views of the data of the pool field [pool], an index of
  /// [Schema.pools], in every slot.
  PoolViews poolViews(int pool) => PoolViews._(this, pool);

  bool isAlive(int id) =>
      id >= 0 && id < highWater && (aliveBits[id >> 5] >> (id & 31)) & 1 != 0;

  /// Returns the handle of the live entity [id].
  Entity entity(int id) => Entity(generations[id] << 32 | id);

  /// Returns true while [e] is live and of the current generation of its id.
  bool isCurrent(Entity e) =>
      isAlive(e.id) && generations[e.id] == e.generation;

  /// Returns the id of [e]. Throws a [StateError] if [e] is stale.
  int idOf(Entity e) {
    if (!isCurrent(e)) _stale(e);
    return e.id;
  }

  /// Returns the archetype of [id], 0 for an id that is not live.
  int archetypeOf(int id) => locations[id] >>> 32;

  int chunkOf(int id) => (locations[id] >>> rowBits) & (maxChunks - 1);
  int rowOf(int id) => locations[id] & rowMask;

  /// Returns true when the entities of [archetype] have [component].
  bool archetypeHas(int archetype, int component) =>
      (archetypeInfo[archetype * _e + ArchetypeWord.mask + (component >> 5)] >>
              (component & 31)) &
          1 !=
      0;

  /// Returns the first chunk of [archetype] in entity order.
  int firstChunk(int archetype) {
    final k = archetypeInfo[archetype * _e + ArchetypeWord.first];
    return k == 0 ? -1 : k;
  }

  /// Returns the chunk after [chunk] in its archetype.
  int nextChunk(int chunk) {
    final k = chunkInfo[chunk * ChunkWord.size + ChunkWord.next];
    return k == 0 ? -1 : k;
  }

  int chunkArchetype(int chunk) =>
      chunkInfo[chunk * ChunkWord.size + ChunkWord.archetype];

  int rowsOf(int chunk) => chunkInfo[chunk * ChunkWord.size + ChunkWord.rows];

  /// Returns the id of the entity in [row] of [chunk].
  int idAt(int chunk, int row) =>
      _words[(chunk << rowBits) +
          archetypeInfo[chunkArchetype(chunk) * _e + ArchetypeWord.ids] +
          row];

  /// Gives [id] the [component], with every field zero.
  void addComponent(int component, int id) => _readOnly(component, id);

  /// Takes the [component] from [id] and frees its pool ranges.
  void removeComponent(int component, int id) => _readOnly(component, id);

  /// Sets the record count of [id] in the pool field [pool], an index of
  /// [Schema.pools]. Keeps the records that fit and zeroes the new ones.
  void resizePool(int pool, int id, int records) => _readOnlyPool(pool, id);

  /// Puts the change log of [component] in the order of the store. A
  /// reader's logs are in that order when they arrive.
  void _ensureSorted(int component) {}

  /// Stamps the row version at word [vi] of [component] in [chunk], the
  /// chunk's version of it and its page with the frame, and logs [id].
  @pragma('vm:never-inline')
  void _mark(int component, int vi, int chunk, int id) {
    final v = _slots[_bound];
    final f = v.frame;
    if (f < 0) _readOnly(component, id);
    final w = v.words;
    w[vi] = f;
    w[_hdr0 + (chunk << rowBits) + component] = f;
    _pages[_chunkPage + chunk] = f;
    v.tracks[component]._add(id);
  }

  /// Stamps the page that holds [byte] with the frame being written.
  @pragma('vm:prefer-inline')
  void _stampByte(int byte, int frame) {
    final p = byte >> chunkShift;
    if (_pages[p] != frame) _pages[p] = frame;
  }
}

// alloc-cold: the error of a stale handle
Never _stale(Entity e) => throw StateError(
  'Entity ${e.id} of generation ${e.generation} is stale. '
  'Its id was despawned or never spawned.',
);

// alloc-cold: the error of a write on a reader
Never _readOnly(int component, int id) => throw StateError(
  'A reader wrote component $component of entity $id. '
  'Only the writer of a store writes it.',
);

// alloc-cold: the error of a write on a reader
Never _readOnlySingle(int component) => throw StateError(
  'A reader wrote the single component $component. '
  'Only the writer of a store writes it.',
);

// alloc-cold: the error of a write on a reader
Never _readOnlyPool(int pool, int id) => throw StateError(
  'A reader resized pool $pool of entity $id. '
  'Only the writer of a store writes it.',
);

// alloc-cold: the error of a write of a component that an entity lacks
Never _absent(int component, int id) =>
    throw StateError('Entity $id does not have component $component.');
