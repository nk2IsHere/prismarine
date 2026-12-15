part of 'store.dart';

/// The base of the tables that `prismarine_ecs:gen` writes, one per component.
/// A table reads and writes the component in the slot that its store has
/// bound. A table lasts as long as its store. The store points it to each slot
/// that it binds.
abstract base class Table {
  // alloc-cold: a table is made once per store
  Table(FrameStore store, int component)
    : this._(store, component, Float32List(1), Float64List(1));

  // alloc-cold: a table is made once per store
  Table._(this.store, this.component, this.scratchF, this.scratchD)
    : scratchU = Uint32List.view(scratchF.buffer),
      scratchL = Int64List.view(scratchD.buffer),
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

  /// A double and its bits, for setters of `f64` fields.
  final Float64List scratchD;
  final Int64List scratchL;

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

  @pragma('vm:prefer-inline')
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

/// The indices of the open tables of one component on this isolate. A ref
/// holds the index of its table.
final class RefSlots {
  final _free = <int>[];
  int _next = 0;

  // alloc-cold: a table is made once per store
  /// Returns a free index.
  int open() {
    if (_free.isNotEmpty) return _free.removeLast();
    if (_next == 1 << 10) {
      throw StateError(
        'This isolate has 1024 open tables of one component. '
        'Close the stores that are no longer used.',
      );
    }
    return _next++;
  }

  /// Frees the index [i] for the next table.
  void close(int i) => _free.add(i);

  // alloc-cold: a table is made once per store
  /// Returns an unmodifiable copy of [tables] with [t] at index [i].
  static List<T> place<T>(List<T> tables, int i, T t) {
    final out = List<T>.filled(i < tables.length ? tables.length : i + 1, t);
    for (var k = 0; k < tables.length; k++) {
      if (k != i) out[k] = tables[k];
    }
    return List.unmodifiable(out);
  }
}
