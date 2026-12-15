import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'layout.dart';
import 'schema.dart';

part 'columns.dart';
part 'pool.dart';
part 'reader.dart';
part 'table.dart';
part 'track.dart';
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
/// only numbers and a port, and it is sent once.
final class StoreDescriptor {
  const StoreDescriptor._(
    this.hash,
    this.capacity,
    this.pools,
    this.addresses,
    this.checked,
    this.port,
  );

  /// The hash of the writer's schema.
  final int hash;
  final int capacity;

  /// The records of each pool field, in schema order.
  final List<int> pools;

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
      words = Pointer<Uint32>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 2),
      longs = Pointer<Uint64>.fromAddress(
        address,
      ).asTypedList(empty ? 0 : l.size >> 3),
      generations = _u32(address + l.generations, empty ? 0 : l.capacity),
      alive = _u32(address + l.alive, empty ? 0 : l.words),
      tracks = [
        for (var c = 0; c < l.components.length; c++)
          Track._(
            c,
            _u32(address + l.components[c].presence, empty ? 0 : l.words),
            _u32(address + l.components[c].versions, empty ? 0 : l.capacity),
            _u32(address + l.components[c].log, empty ? 0 : l.capacity),
          ),
      ];

  final int address;
  final Uint8List bytes;

  /// The arena as 32-bit words. The header is its first words.
  final Uint32List words;
  final Uint64List longs;
  final Uint32List generations;
  final Uint32List alive;
  final List<Track> tracks;
}

Uint32List _u32(int address, int length) =>
    Pointer<Uint32>.fromAddress(address).asTypedList(length);

/// An entity-component store whose columns are in native memory, one arena
/// per slot. A [FrameWriter] writes it on one isolate and [FrameReader]s read
/// it on others. Tables, queries and systems work on both. They see the slot
/// that the store has bound: the slot being written on the writer and the
/// slot held on a reader.
abstract base class FrameStore {
  FrameStore._(Layout layout, bool checked, List<int> addresses)
    : this._with(layout, checked, [
        for (final a in addresses) _Slot(layout, a, empty: false),
        _Slot(layout, addresses.first, empty: true),
      ]);

  FrameStore._with(this.layout, this.checked, this._slots)
    : _bound = _slots.length - 1,
      aliveBits = _slots.last.alive,
      generations = _slots.last.generations;

  final Layout layout;

  /// Poisons the slots that no one holds and checks every release.
  final bool checked;
  final List<_Slot> _slots;
  final _tables = <Table>[];
  int _bound;

  /// The frame of the bound slot, or of the last one bound.
  int frame = 0;

  /// The frame of the slot that the bound slot was copied from.
  int prevFrame = 0;

  /// One past the highest id given out.
  int highWater = 0;

  /// The number of live entities.
  int live = 0;

  /// The live bits of the bound slot.
  Uint32List aliveBits;

  /// The generations of the bound slot.
  Uint32List generations;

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
    final tables = _tables;
    for (var i = 0; i < tables.length; i++) {
      tables[i]._bind(v, s);
    }
  }

  // alloc-cold: a table is made once per store
  /// Returns the views of [component]'s columns in every slot.
  Columns columns(int component) => Columns._(this, component);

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

  /// Gives [id] the [component], with every field zero.
  void addComponent(int component, int id) => _readOnly(component, id);

  /// Takes the [component] from [id] and frees its pool ranges.
  void removeComponent(int component, int id) => _readOnly(component, id);

  /// Sets the record count of [id] in the pool field [pool], an index of
  /// [Schema.pools]. Keeps the records that fit and zeroes the new ones.
  void resizePool(int pool, int id, int records) => _readOnlyPool(pool, id);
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
Never _readOnlyPool(int pool, int id) => throw StateError(
  'A reader resized pool $pool of entity $id. '
  'Only the writer of a store writes it.',
);
