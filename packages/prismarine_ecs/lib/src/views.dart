part of 'store.dart';

/// The views of the data of one pool field in each slot of a store. Each
/// list holds one view per slot and an empty view last, which a table uses
/// while its store holds no slot. A float field's bits are its data as
/// `u32`, or as `i64` for an `f64` field.
final class PoolViews {
  PoolViews._(this._store, int pool)
    : _at = _store.layout.poolData[pool],
      _n = _store.layout.poolElements[pool];

  final FrameStore _store;
  final int _at;
  final int _n;

  // alloc-cold: the views are made once per table
  List<int> _addresses() => [
    for (var s = 0; s < _store.slots; s++) _store._slots[s].address + _at,
    _store._slots.last.address,
  ];

  int _length(int s) => s < _store.slots ? _n : 0;

  // alloc-cold: the views are made once per table
  List<Float32List> f32() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Float>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Float64List> f64() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Double>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Int64List> i64() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Int64>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Int32List> i32() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Int32>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Uint32List> u32() {
    final a = _addresses();
    return [for (var s = 0; s < a.length; s++) _u32(a[s], _length(s))];
  }

  // alloc-cold: the views are made once per table
  List<Uint16List> u16() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Uint16>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }

  // alloc-cold: the views are made once per table
  List<Uint8List> u8() {
    final a = _addresses();
    return [
      for (var s = 0; s < a.length; s++)
        Pointer<Uint8>.fromAddress(a[s]).asTypedList(_length(s)),
    ];
  }
}
