import '../layout.dart';
import '../schema.dart';
import 'names.dart';

/// The pragma of the accessors, which a loop inlines.
const inline = "  @pragma('vm:prefer-inline')";

/// The Dart type of a value of a field type, the raw list of its values, the
/// raw list of its bits and the scratch value and bits of a float.
typedef Forms = (String, String, String, String?, String?);

Forms forms(FieldType t) => switch (t) {
  FieldType.f32 => ('double', 'Float32List', 'rawF32', 'scratchF', 'scratchU'),
  FieldType.f64 => ('double', 'Float64List', 'rawF64', 'scratchD', 'scratchL'),
  FieldType.i32 => ('int', 'Int32List', 'rawI32', null, null),
  FieldType.u32 => ('int', 'Uint32List', 'rawU32', null, null),
  FieldType.u16 => ('int', 'Uint16List', 'rawU16', null, null),
  FieldType.u8 => ('int', 'Uint8List', 'rawU8', null, null),
  FieldType.bit => ('bool', 'Uint32List', 'rawU32', null, null),
};

/// The raw list of the bits of a float type, or the list of its values.
String bitsList(FieldType t) => switch (t) {
  FieldType.f32 => 'rawU32',
  FieldType.f64 => 'rawI64',
  _ => forms(t).$3,
};

/// The range check of a value [v] of an integer type.
String range(FieldType t, String v) => switch (t) {
  FieldType.i32 => '$v >= -0x80000000 && $v <= 0x7FFFFFFF',
  FieldType.u32 => '$v >= 0 && $v <= 0xFFFFFFFF',
  FieldType.u16 => '$v >= 0 && $v <= 0xFFFF',
  FieldType.u8 => '$v >= 0 && $v <= 0xFF',
  _ => '',
};

String _and(List<String> checks) =>
    checks.where((c) => c.isNotEmpty).join(' && ');

/// The index of element [k] of the row of the location `l` in a column of
/// elements of `1 << shift` bytes that starts at [col] for chunk 0, with
/// [count] elements per row.
String _index(int shift, String col, int count, String k) {
  final row = count == 1 ? '(l & 0xFFF)' : '(l & 0xFFF) * $count';
  final kPart = count == 1 ? '' : ' + $k';
  if (shift == 2 && count == 1) return '(l & 0xFFFFFFFF) + $col';
  final chunk = switch (shift) {
    3 => '((l & 0xFFFFF000) >>> 1)',
    2 => '(l & 0xFFFFF000)',
    1 => '((l & 0xFFFFF000) << 1)',
    _ => '((l & 0xFFFFF000) << 2)',
  };
  return '$chunk + $col + $row$kPart';
}

/// Writes the code that stores [value] at index [at] of a field of type [t]
/// and runs [mark] first when the stored bits differ. [values] and [bits]
/// are the lists of the values and of the bits of a float.
void writeStore(
  StringBuffer b,
  FieldType t,
  String bits,
  String at,
  String value,
  String mark, {
  String indent = '    ',
}) {
  final (_, _, _, scratch, scratchBits) = forms(t);
  if (scratch != null) {
    b
      ..writeln('$indent$scratch[0] = $value;')
      ..writeln('${indent}final b = $scratchBits[0];')
      ..writeln('${indent}if ($bits[$at] != b) {')
      ..writeln('$indent  $mark;')
      ..writeln('$indent  $bits[$at] = b;')
      ..writeln('$indent}');
  } else {
    b
      ..writeln('${indent}if ($bits[$at] != $value) {')
      ..writeln('$indent  $mark;')
      ..writeln('$indent  $bits[$at] = $value;')
      ..writeln('$indent}');
  }
}

/// The opening of a setter by id. It finds the entity's archetype entry `e`
/// and its column `c` at word [o] of the entry, which must not be 0.
void _locate(StringBuffer b, int o) {
  b
    ..writeln('    final l = locations[id];')
    ..writeln('    final e = (l >>> 32) * _e;')
    ..writeln('    final c = archetypeInfo[e + $o];')
    ..writeln('    if (c == 0) absent(id);');
}

/// Writes the accessors of a field of one value per entity, at word [o] of
/// an archetype's entry.
void writeScalar(StringBuffer b, FieldDef f, int o) {
  final n = f.name, u = upper(n);
  final (value, _, list, _, _) = forms(f.type);
  final shift = ColumnSlots.shiftOf(f.type.bytes);
  final check = range(f.type, 'v');
  b
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value $n(int id) {')
    ..writeln('    final l = locations[id];')
    ..writeln(
      '    return $list[${_index(shift, 'archetypeInfo[(l >>> 32) * _e + $o]', 1, '')}];',
    )
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set$u(int id, $value v) {');
  if (check.isNotEmpty) b.writeln('    assert($check);');
  _locate(b, o);
  b.writeln('    final i = ${_index(shift, 'c', 1, '')};');
  writeStore(b, f.type, bitsList(f.type), 'i', 'v', 'changedIn(e, l, id)');
  b
    ..writeln('  }')
    ..writeln()
    ..writeln('  int get ${n}Base => _$n\$b;')
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value ${n}At(int row) => $list[_$n\$b + row];')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set${u}At(int row, $value v) {');
  if (check.isNotEmpty) b.writeln('    assert($check);');
  b.writeln('    final i = _$n\$b + row;');
  writeStore(b, f.type, bitsList(f.type), 'i', 'v', 'changedRow(row)');
  b.writeln('  }');
}

/// Writes the accessors of a bool field, one bit per entity.
void writeBit(StringBuffer b, FieldDef f, int o) {
  final n = f.name, u = upper(n);
  b
    ..writeln()
    ..writeln(inline)
    ..writeln('  bool $n(int id) {')
    ..writeln('    final l = locations[id];')
    ..writeln(
      '    final w = (l & 0xFFFFF000) + archetypeInfo[(l >>> 32) * _e + $o] + '
      '((l & 0xFFF) >> 5);',
    )
    ..writeln('    return (rawU32[w] >> (l & 31)) & 1 != 0;')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set$u(int id, bool v) {');
  _locate(b, o);
  b
    ..writeln('    final w = (l & 0xFFFFF000) + c + ((l & 0xFFF) >> 5);')
    ..writeln('    final m = 1 << (l & 31);')
    ..writeln('    final o = rawU32[w];')
    ..writeln('    final n = v ? o | m : o & ~m;')
    ..writeln('    if (n != o) {')
    ..writeln('      changedIn(e, l, id);')
    ..writeln('      rawU32[w] = n;')
    ..writeln('    }')
    ..writeln('  }')
    ..writeln()
    ..writeln('  int get ${n}Base => _$n\$b;')
    ..writeln()
    ..writeln(inline)
    ..writeln('  bool ${n}At(int row) =>')
    ..writeln('      (rawU32[_$n\$b + (row >> 5)] >> (row & 31)) & 1 != 0;')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set${u}At(int row, bool v) {')
    ..writeln('    final w = _$n\$b + (row >> 5), m = 1 << (row & 31);')
    ..writeln('    final o = rawU32[w];')
    ..writeln('    final n = v ? o | m : o & ~m;')
    ..writeln('    if (n != o) {')
    ..writeln('      changedRow(row);')
    ..writeln('      rawU32[w] = n;')
    ..writeln('    }')
    ..writeln('  }');
}

/// Writes the accessors of a fixed array field.
void writeArray(StringBuffer b, FieldDef f, int o) {
  final n = f.name, u = upper(n), s = '${n}Stride';
  final (value, listType, list, _, _) = forms(f.type);
  final shift = ColumnSlots.shiftOf(f.type.bytes);
  final check = _and(['k >= 0 && k < $s', range(f.type, 'v')]);
  final bits = bitsList(f.type);
  b
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value $n(int id, int k) {')
    ..writeln('    assert(k >= 0 && k < $s);')
    ..writeln('    final l = locations[id];')
    ..writeln(
      '    return $list[${_index(shift, 'archetypeInfo[(l >>> 32) * _e + $o]', f.count, 'k')}];',
    )
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set$u(int id, int k, $value v) {')
    ..writeln('    assert($check);');
  _locate(b, o);
  b.writeln('    final i = ${_index(shift, 'c', f.count, 'k')};');
  writeStore(b, f.type, bits, 'i', 'v', 'changedIn(e, l, id)');
  b
    ..writeln('  }')
    ..writeln()
    ..writeln('  void read$u(int id, $listType out, [int at = 0]) {')
    ..writeln('    final l = locations[id];')
    ..writeln(
      '    final i = ${_index(shift, 'archetypeInfo[(l >>> 32) * _e + $o]', f.count, '0')};',
    )
    ..writeln('    out.setRange(at, at + $s, $list, i);')
    ..writeln('  }')
    ..writeln()
    ..writeln('  void write$u(int id, $listType src, [int at = 0]) {');
  _locate(b, o);
  b
    ..writeln('    final i = ${_index(shift, 'c', f.count, '0')};')
    ..writeln('    for (var k = 0; k < $s; k++) {');
  writeStore(
    b,
    f.type,
    bits,
    'i + k',
    'src[at + k]',
    'changedIn(e, l, id)',
    indent: '      ',
  );
  b
    ..writeln('    }')
    ..writeln('  }')
    ..writeln()
    ..writeln('  int get ${n}Base => _$n\$b;')
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value ${n}At(int row, int k) {')
    ..writeln('    assert(k >= 0 && k < $s);')
    ..writeln('    return $list[_$n\$b + row * $s + k];')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set${u}At(int row, int k, $value v) {')
    ..writeln('    assert($check);')
    ..writeln('    final i = _$n\$b + row * $s + k;');
  writeStore(b, f.type, bits, 'i', 'v', 'changedRow(row)');
  b.writeln('  }');
}

/// Writes the accessors of a pool field, whose offset column is at word [o]
/// of an archetype's entry and its length column after it.
void writePool(StringBuffer b, FieldDef f, int o) {
  final n = f.name, u = upper(n), s = '${n}Stride';
  final (value, listType, _, scratch, _) = forms(f.type);
  final k = f.count > 1;
  final kParam = k ? ', int k' : '';
  final kCheck = k ? 'k >= 0 && k < $s' : '';
  final kAt = k ? ' + i * $s + k' : ' + i';
  final bits = scratch == null ? '_$n' : '_$n\$u';
  final check = _and(['i >= 0', kCheck, range(f.type, 'v')]);
  final bytes = f.type.bytes;
  b
    ..writeln()
    ..writeln('  $listType get ${n}Data => _$n;')
    ..writeln()
    ..writeln(inline)
    ..writeln('  int ${n}Length(int id) {')
    ..writeln('    final l = locations[id];')
    ..writeln('    final c = archetypeInfo[(l >>> 32) * _e + ${o + 1}];')
    ..writeln('    return c == 0 ? 0 : rawU32[(l & 0xFFFFFFFF) + c];')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  int ${n}Offset(int id) {')
    ..writeln('    final l = locations[id];')
    ..writeln('    final c = archetypeInfo[(l >>> 32) * _e + $o];')
    ..writeln('    return c == 0 ? 0 : rawU32[(l & 0xFFFFFFFF) + c];')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value $n(int id, int i$kParam) {')
    ..writeln('    assert(${_and(['i >= 0 && i < ${n}Length(id)', kCheck])});')
    ..writeln('    return _$n[${n}Offset(id)$kAt];')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set$u(int id, int i$kParam, $value v) {')
    ..writeln('    assert($check && i < ${n}Length(id));');
  _locate(b, o);
  b.writeln('    final at = rawU32[(l & 0xFFFFFFFF) + c]$kAt;');
  writeStore(
    b,
    f.type,
    bits,
    'at',
    'v',
    'poolChanged(e, l, id, _$n\$at + at * $bytes)',
  );
  b
    ..writeln('  }')
    ..writeln()
    ..writeln('  void resize$u(int id, int length) =>')
    ..writeln('      store.resizePool(_$n\$pool, id, length);')
    ..writeln()
    ..writeln('  void write$u(int id, $listType src) {')
    ..writeln('    final n = src.length ~/ $s;')
    ..writeln('    resize$u(id, n);');
  _locate(b, o);
  b
    ..writeln('    final o = rawU32[(l & 0xFFFFFFFF) + c];')
    ..writeln('    for (var j = 0; j < n * $s; j++) {')
    ..writeln('      final at = o + j;');
  writeStore(
    b,
    f.type,
    bits,
    'at',
    'src[j]',
    'poolChanged(e, l, id, _$n\$at + at * $bytes)',
    indent: '      ',
  );
  b
    ..writeln('    }')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  int ${n}LengthAt(int row) => rawU32[_$n\$n + row];')
    ..writeln()
    ..writeln(inline)
    ..writeln('  int ${n}OffsetAt(int row) => rawU32[_$n\$o + row];')
    ..writeln()
    ..writeln(inline)
    ..writeln('  $value ${n}At(int row, int i$kParam) {')
    ..writeln(
      '    assert(${_and(['i >= 0 && i < ${n}LengthAt(row)', kCheck])});',
    )
    ..writeln('    return _$n[rawU32[_$n\$o + row]$kAt];')
    ..writeln('  }')
    ..writeln()
    ..writeln(inline)
    ..writeln('  void set${u}At(int row, int i$kParam, $value v) {')
    ..writeln('    assert($check && i < ${n}LengthAt(row));')
    ..writeln('    final at = rawU32[_$n\$o + row]$kAt;');
  writeStore(
    b,
    f.type,
    bits,
    'at',
    'v',
    'poolChangedRow(row, _$n\$at + at * $bytes)',
  );
  b.writeln('  }');
}

/// Writes the accessors of a field of a single component, whose first
/// element is at index `_name` of its raw list.
void writeSingle(StringBuffer b, FieldDef f) {
  final n = f.name, u = upper(n), s = '${n}Stride';
  final (value, _, list, _, _) = forms(f.type);
  final shift = ColumnSlots.shiftOf(f.type.bytes);
  b.writeln();
  if (f.type == FieldType.bit) {
    b
      ..writeln('  bool get $n => rawU32[_$n] != 0;')
      ..writeln()
      ..writeln('  set $n(bool v) {')
      ..writeln('    final n = v ? 1 : 0;')
      ..writeln('    if (rawU32[_$n] != n) {')
      ..writeln('      changedAt(_$n << 2);')
      ..writeln('      rawU32[_$n] = n;')
      ..writeln('    }')
      ..writeln('  }');
    return;
  }
  final check = range(f.type, 'v');
  if (f.count == 1) {
    b
      ..writeln('  $value get $n => $list[_$n];')
      ..writeln()
      ..writeln('  set $n($value v) {');
    if (check.isNotEmpty) b.writeln('    assert($check);');
    writeStore(
      b,
      f.type,
      bitsList(f.type),
      '_$n',
      'v',
      'changedAt(_$n << $shift)',
    );
    b.writeln('  }');
    return;
  }
  b
    ..writeln('  $value $n(int k) {')
    ..writeln('    assert(k >= 0 && k < $s);')
    ..writeln('    return $list[_$n + k];')
    ..writeln('  }')
    ..writeln()
    ..writeln('  void set$u(int k, $value v) {')
    ..writeln('    assert(${_and(['k >= 0 && k < $s', check])});')
    ..writeln('    final i = _$n + k;');
  writeStore(b, f.type, bitsList(f.type), 'i', 'v', 'changedAt(i << $shift)');
  b.writeln('  }');
}
