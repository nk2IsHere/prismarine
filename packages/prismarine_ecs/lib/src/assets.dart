import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'schema.dart';

/// The data that [AssetTable.attach] takes on another isolate. It holds the
/// table's name, rows, fields, pool sizes and address.
final class AssetDescriptor {
  const AssetDescriptor._(
    this.name,
    this.rows,
    this.fields,
    this.records,
    this.address,
  );

  final String name;
  final int rows;
  final List<FieldDef> fields;

  /// The records of each pool field, 0 for a field that is not one.
  final List<int> records;
  final int address;
}

/// A read-only table of static data in native memory, one row per id, such
/// as the clips or the skeletons of a scene. Every isolate that attaches
/// reads the same memory by id.
///
/// The isolate that makes a table fills it through the same views, places
/// each row's run of a pool field with [place] and then sends [describe] to
/// the other isolates. A field of one value has `count` elements per row in
/// its column, such as 16 for a matrix. A bit field has one bit per element
/// in 32-bit words. A pool field has an offset and a length per row and its
/// records of `count` elements in its data. The views of a column are made
/// once. Keep them in a field for the hot loops.
final class AssetTable {
  // alloc-cold: a table is made at load
  /// Makes a table of [rows] rows with [fields], all zero. [pools] gives the
  /// records of each pool field by its name.
  factory AssetTable.create(
    String name, {
    required int rows,
    required List<FieldDef> fields,
    Map<String, int> pools = const {},
  }) {
    if (rows < 0) throw ArgumentError.value(rows, 'rows', 'negative');
    final records = [
      for (final f in fields)
        if (f.pool) pools[f.name] ?? _noPool(name, f.name) else 0,
    ];
    for (final key in pools.keys) {
      if (!fields.any((f) => f.pool && f.name == key)) {
        throw ArgumentError('$key in pools is not a pool field of $name.');
      }
    }
    final size = _place(rows, fields, records, null);
    final raw = calloc<Uint8>(size + 64);
    final address = (raw.address + 63) & ~63;
    return AssetTable._(name, rows, List.unmodifiable(fields), records, address)
      .._raw = raw;
  }

  // alloc-cold: a table is attached at load
  /// Returns the table of [d] over the same memory.
  factory AssetTable.attach(AssetDescriptor d) =>
      AssetTable._(d.name, d.rows, d.fields, d.records, d.address);

  AssetTable._(this.name, this.rows, this.fields, this._records, this._address)
    : _offsets = List.filled(fields.length * 3, 0) {
    _place(rows, fields, _records, _offsets);
    _views = [
      for (var f = 0; f < fields.length; f++) _view(f, _offsets[3 * f + 2]),
    ];
    _starts = [
      for (var f = 0; f < fields.length; f++)
        fields[f].pool ? _u32(_offsets[3 * f], rows) : null,
    ];
    _lengths = [
      for (var f = 0; f < fields.length; f++)
        fields[f].pool ? _u32(_offsets[3 * f + 1], rows) : null,
    ];
    _tops = List.filled(fields.length, 0);
  }

  final String name;
  final int rows;
  final List<FieldDef> fields;
  final List<int> _records;
  final int _address;

  /// Per field the byte offsets of its offsets, its lengths and its data.
  final List<int> _offsets;
  late final List<TypedData> _views;
  late final List<Uint32List?> _starts;
  late final List<Uint32List?> _lengths;

  /// The records of each pool field that [place] has given out.
  late final List<int> _tops;

  /// The memory of the table on the isolate that made it.
  Pointer<Uint8>? _raw;

  /// Returns the index of the field [field].
  int field(String field) {
    final i = fields.indexWhere((f) => f.name == field);
    if (i < 0) throw ArgumentError('$name has no field $field.');
    return i;
  }

  Float32List f32(int field) => _as<Float32List>(field, FieldType.f32);
  Float64List f64(int field) => _as<Float64List>(field, FieldType.f64);
  Int32List i32(int field) => _as<Int32List>(field, FieldType.i32);
  Uint32List u32(int field) => _as<Uint32List>(field, FieldType.u32);
  Uint16List u16(int field) => _as<Uint16List>(field, FieldType.u16);
  Uint8List u8(int field) => _as<Uint8List>(field, FieldType.u8);

  /// Returns the words of the bit field [field], one bit per element.
  Uint32List bits(int field) => _as<Uint32List>(field, FieldType.bit);

  /// Returns element [k] of [row] of the bit field [field].
  bool bit(int field, int row, [int k = 0]) {
    final i = row * fields[field].count + k;
    return (bits(field)[i >> 5] >> (i & 31)) & 1 != 0;
  }

  /// Sets element [k] of [row] of the bit field [field], on the isolate
  /// that made the table.
  void setBit(int field, int row, bool v, [int k = 0]) {
    final i = row * fields[field].count + k;
    final w = bits(field);
    w[i >> 5] = v ? w[i >> 5] | 1 << (i & 31) : w[i >> 5] & ~(1 << (i & 31));
  }

  /// Returns the first element of each row's run in the pool field [field].
  Uint32List offsets(int field) => _starts[field] ?? _notPool(field);

  /// Returns the records of each row's run in the pool field [field].
  Uint32List lengths(int field) => _lengths[field] ?? _notPool(field);

  /// Gives [row] a run of [records] records in the pool field [field] and
  /// returns its first element. Only the isolate that made the table places
  /// runs, each row once.
  int place(int field, int row, int records) {
    if (_raw == null) {
      throw StateError('Only the isolate that made $name places its runs.');
    }
    final starts = offsets(field);
    final top = _tops[field];
    if (top + records > _records[field]) {
      throw StateError(
        'The pool ${fields[field].name} of $name has no room for $records '
        'records. Make the table with a larger pool.',
      );
    }
    final first = top * fields[field].count;
    starts[row] = first;
    lengths(field)[row] = records;
    _tops[field] = top + records;
    return first;
  }

  /// Returns the descriptor that [AssetTable.attach] takes.
  AssetDescriptor describe() =>
      AssetDescriptor._(name, rows, fields, _records, _address);

  /// Frees the table on the isolate that made it. No isolate reads it after.
  void close() {
    final raw = _raw;
    if (raw == null) return;
    _raw = null;
    calloc.free(raw);
  }

  T _as<T>(int field, FieldType type) {
    final v = _views[field];
    if (fields[field].type != type) {
      throw ArgumentError(
        'The field ${fields[field].name} of $name is '
        '${fields[field].type.word}, not ${type.word}.',
      );
    }
    return v as T;
  }

  TypedData _view(int f, int at) {
    final d = fields[f];
    final n = d.pool ? _records[f] * d.count : rows * d.count;
    final a = _address + at;
    return switch (d.type) {
      FieldType.f32 => Pointer<Float>.fromAddress(a).asTypedList(n),
      FieldType.f64 => Pointer<Double>.fromAddress(a).asTypedList(n),
      FieldType.i32 => Pointer<Int32>.fromAddress(a).asTypedList(n),
      FieldType.u32 => Pointer<Uint32>.fromAddress(a).asTypedList(n),
      FieldType.u16 => Pointer<Uint16>.fromAddress(a).asTypedList(n),
      FieldType.u8 => Pointer<Uint8>.fromAddress(a).asTypedList(n),
      FieldType.bit => Pointer<Uint32>.fromAddress(
        a,
      ).asTypedList((n + 31) >> 5),
    };
  }

  Uint32List _u32(int at, int n) =>
      Pointer<Uint32>.fromAddress(_address + at).asTypedList(n);

  Never _notPool(int field) =>
      throw ArgumentError('The field ${fields[field].name} is not a pool.');
}

/// Places the regions of a table of [rows] with [fields] and [records].
/// Writes per field the offsets of its offsets, lengths and data into [out]
/// when it is given. Returns the bytes of the table.
int _place(int rows, List<FieldDef> fields, List<int> records, List<int>? out) {
  var at = 0;
  int take(int bytes) {
    final start = at;
    at = (at + bytes + 63) & ~63;
    return start;
  }

  for (var f = 0; f < fields.length; f++) {
    final d = fields[f];
    if (d.pool && d.type == FieldType.bit) {
      throw ArgumentError('The pool field ${d.name} holds bits.');
    }
    final starts = d.pool ? take(4 * rows) : 0;
    final lengths = d.pool ? take(4 * rows) : 0;
    final n = d.pool ? records[f] * d.count : rows * d.count;
    final data = take(
      d.type == FieldType.bit ? 4 * ((n + 31) >> 5) : n * d.type.bytes,
    );
    if (out != null) {
      out[3 * f] = starts;
      out[3 * f + 1] = lengths;
      out[3 * f + 2] = data;
    }
  }
  return at;
}

Never _noPool(String table, String field) => throw ArgumentError(
  'The pool field $field of $table has no size in pools.',
);
