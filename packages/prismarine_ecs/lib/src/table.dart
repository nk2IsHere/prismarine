part of 'store.dart';

/// The base of the tables that `prismarine_ecs:gen` writes, one per component.
/// A table reads and writes the component in the slot that its store has
/// bound. It keeps its object across frames, and the store points it to each
/// slot that it binds.
abstract base class Table {
  // alloc-cold: a table is made once per store
  Table(FrameStore store, int component)
    : this._(store, component, Float32List(1));

  // alloc-cold: a table is made once per store
  Table._(this.store, this.component, this.scratchF)
    : scratchU = Uint32List.view(scratchF.buffer),
      track = store._slots.last.tracks[component],
      versions = store._slots.last.tracks[component].versions,
      bits = store._slots.last.tracks[component].presence {
    store._tables.add(this);
    _bind(store._slots[store._bound], store._bound);
  }

  final FrameStore store;

  /// The index of the component in the schema.
  final int component;

  /// A float and its bits, for setters that compare the bits of a new value.
  final Float32List scratchF;
  final Uint32List scratchU;

  /// The track of the bound slot.
  Track track;

  /// The versions of the bound slot.
  Uint32List versions;

  /// The presence bits of the bound slot.
  Uint32List bits;

  /// The frame that the writer writes, or -1 where the slot is read only.
  int frame = -1;

  void _bind(_Slot v, int slot) {
    final t = v.tracks[component];
    track = t;
    versions = t.versions;
    bits = t.presence;
    frame = t.frame;
    bindColumns(slot);
  }

  /// Points the column views to those of [slot].
  void bindColumns(int slot);

  /// Frees the index of the table among the open tables of its component.
  void closeRefs();

  bool has(int id) => (bits[id >> 5] >> (id & 31)) & 1 != 0;

  /// Gives [id] the component, with every field zero.
  void add(int id) => store.addComponent(component, id);

  /// Takes the component from [id].
  void remove(int id) => store.removeComponent(component, id);

  /// Returns the frame of the last change of the component of [id].
  int version(int id) => versions[id];

  /// Marks the component of [id] changed in this frame.
  void touch(int id) => changed(id);

  /// Marks the component of [id] changed in this frame unless it is already.
  @pragma('vm:prefer-inline')
  void changed(int id) {
    if (versions[id] != frame) track.mark(id);
  }
}

/// The open tables of one component on this isolate. A ref holds the index of
/// its table here.
final class RefSlots<T extends Table> {
  final tables = <T>[];
  final _free = <int>[];

  // alloc-cold: a table is made once per store
  /// Adds [t] and returns its index.
  int open(T t) {
    if (_free.isNotEmpty) {
      final i = _free.removeLast();
      tables[i] = t;
      return i;
    }
    if (tables.length == 1 << 10) {
      throw StateError(
        'This isolate has 1024 open tables of one component. '
        'Close the stores that are no longer used.',
      );
    }
    tables.add(t);
    return tables.length - 1;
  }

  /// Frees the index [i] for the next table.
  void close(int i) => _free.add(i);
}
