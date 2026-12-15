part of 'store.dart';

/// The views of one component's columns in each slot of a store. Each list
/// holds one view per slot and an empty view last, which a table uses while
/// its store holds no slot. A float field's bits are its column as `u32`, or
/// as `i64` for an `f64` field.
final class Columns {
  Columns._(this._store, int component)
    : _places = _store.layout.components[component];

  final FrameStore _store;
  final ComponentPlaces _places;

  // alloc-cold: the views are made once per table
  List<int> _addresses(int offset) => [
    for (var s = 0; s < _store.slots; s++) _store._slots[s].address + offset,
    _store._slots.last.address,
  ];

  int _length(int s, int n) => s < _store.slots ? n : 0;

  // alloc-cold: the views are made once per table
  List<Float32List> f32(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Float>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Float64List> f64(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Double>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  /// The bits of a field of 64-bit elements, such as an `f64` field.
  List<Int64List> i64(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Int64>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Int32List> i32(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Int32>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Uint32List> u32(int field) =>
      _words(_places.columns[field], _places.lengths[field]);

  // alloc-cold: the views are made once per table
  List<Uint16List> u16(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Uint16>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Uint8List> u8(int field) {
    final a = _addresses(_places.columns[field]);
    final n = _places.lengths[field];
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Uint8>.fromAddress(a[s]).asTypedList(_length(s, n)),
    ];
  }

  // alloc-cold: the views are made once per table
  /// The element offset of each entity's first record in the pool [field].
  List<Uint32List> poolOffsets(int field) =>
      _words(_places.poolOffsets[field], _store.layout.capacity);

  // alloc-cold: the views are made once per table
  /// The record count of each entity in the pool [field].
  List<Uint32List> poolLengths(int field) =>
      _words(_places.poolLengths[field], _store.layout.capacity);

  // alloc-cold: the views are made once per table
  List<Uint32List> _words(int offset, int n) {
    final a = _addresses(offset);
    return [for (var s = 0; s < a.length; s++) _u32(a[s], _length(s, n))];
  }
}
