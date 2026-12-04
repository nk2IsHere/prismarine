import 'dart:typed_data';

/// A specialization constant of a shader, as its source declares it with
/// `layout(constant_id = <id>) const float <name> = <default>;`. [values] are
/// the values that a cook with constants as defines makes a form for.
class ShaderConstant {
  const ShaderConstant(this.name, this.id, this.defaultValue, this.values);
  final String name;
  final int id;
  final double defaultValue;
  final List<int> values;

  // alloc-cold: a record's constants, read once
  /// Reads the JSON form `{name, id, default, values}` of a record.
  factory ShaderConstant.fromJson(Map<Object?, Object?> j) => ShaderConstant(
    j['name']! as String,
    j['id']! as int,
    (j['default']! as num).toDouble(),
    [
      for (final v in (j['values'] as List? ?? const [0, 1])) v as int,
    ],
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'id': id,
    'default': defaultValue,
    'values': values,
  };
}

// alloc-cold: a program's form, found once for a draw or a builder's program
/// Returns the id of the form of program [id] with the features of [values]
/// set, in their order, such as `post/grade.TONEMAP_2.frag` for `TONEMAP` 2
/// of `post/grade.frag`. A feature at 0 is left out, so the form with every
/// feature at 0 has the id of the program. Values are whole numbers from 0.
String programFormId(String id, Iterable<(String, int)> values) {
  final dot = id.lastIndexOf('.');
  final slash = id.lastIndexOf('/');
  final at = dot > slash ? dot : id.length;
  final b = StringBuffer(id.substring(0, at));
  for (final (name, value) in values) {
    if (value == 0) continue;
    if (value < 0) {
      throw ArgumentError.value(value, name, 'a form value is 0 or more');
    }
    b.write('.${name}_$value');
  }
  b.write(id.substring(at));
  return b.toString();
}

// alloc-cold: a draw's form, found once when its pipeline is made
/// Returns the id of the form of [id] that a cook with constants as defines
/// made for the constant [values] by constant id. A constant that [values]
/// does not reach takes its default. Throws an [ArgumentError] for a value
/// that is not a whole number from 0.
String constantFormId(
  String id,
  List<ShaderConstant> constants,
  Float32List? values,
) {
  if (constants.isEmpty) return id;
  final picked = <(String, int)>[];
  for (final c in constants) {
    final v = values != null && c.id < values.length
        ? values[c.id]
        : c.defaultValue;
    if (v != v.truncateToDouble() || v < 0) {
      throw ArgumentError.value(v, c.name, 'a defined constant is whole');
    }
    picked.add((c.name, v.toInt()));
  }
  return programFormId(id, picked);
}
