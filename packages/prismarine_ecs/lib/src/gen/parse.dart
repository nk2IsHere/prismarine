import 'package:yaml/yaml.dart';

import '../schema.dart';
import 'names.dart';

final _lower = RegExp(r'^[a-z][A-Za-z0-9]*$');
final _upper = RegExp(r'^[A-Z][A-Za-z0-9]*$');
final _type = RegExp(
  r'^(pool\s+)?(f32|f64|i32|u32|u16|u8|bool)(?:\[(\d+)\])?$',
);

/// Reads a schema file, which is YAML with a `name` and a map of
/// `components`. Each component maps its fields to their types, such as
/// `f32`, `f64`, `f32[16]`, `bool` or `pool f32[4]`. A component with
/// `single: true` has one record and no entity. [source] is the path of the
/// file in error messages. Throws a [FormatException] for a schema that the
/// generator cannot write.
Schema parseSchema(String text, {String source = 'schema'}) {
  final Object? y;
  try {
    y = loadYaml(text);
  } on YamlException catch (e) {
    throw FormatException('$source is not valid YAML. ${e.message}');
  }
  if (y is! YamlMap) {
    throw FormatException('$source must be a map with name and components.');
  }
  final name = y['name'];
  if (name is! String || !_lower.hasMatch(name)) {
    throw FormatException(
      '$source needs a name in lowerCamelCase, such as shapes.',
    );
  }
  final list = y['components'];
  if (list is! YamlMap || list.isEmpty) {
    throw FormatException('$source needs a map of components.');
  }
  final components = <ComponentDef>[];
  for (final e in list.entries) {
    final c = '${e.key}';
    if (!_upper.hasMatch(c)) {
      throw FormatException(
        '$source: the component $c needs a name in UpperCamelCase.',
      );
    }
    final body = e.value;
    if (body != null && body is! YamlMap) {
      throw FormatException('$source: the component $c must map fields.');
    }
    final fields = <FieldDef>[];
    var single = false;
    for (final f in (body as YamlMap?)?.entries ?? const <MapEntry>[]) {
      if (f.key == 'single') {
        if (f.value != true) {
          throw FormatException(
            '$source: the component $c has single: ${f.value}. Write '
            'single: true for a component with one record, or leave it out.',
          );
        }
        single = true;
        continue;
      }
      fields.add(_field(source, c, '${f.key}', '${f.value}'));
    }
    _checkMembers(source, c, fields);
    if (single && (fields.isEmpty || fields.any((f) => f.pool))) {
      throw FormatException(
        '$source: the single component $c needs fields and has no pool field.',
      );
    }
    components.add(ComponentDef(c, fields, single: single));
  }
  return Schema(name, components);
}

FieldDef _field(String source, String component, String name, String spec) {
  final at = '$source: the field $component.$name';
  if (!_lower.hasMatch(name)) {
    throw FormatException('$at needs a name in lowerCamelCase.');
  }
  final m = _type.firstMatch(spec.trim());
  if (m == null) {
    throw FormatException(
      '$at has the type $spec. A type is f32, f64, i32, u32, u16, u8 or bool, '
      'with [n] for n elements and pool before it for a pool.',
    );
  }
  final pool = m[1] != null;
  final type = FieldType.values.firstWhere((t) => t.word == m[2]);
  final count = m[3] == null ? 1 : int.parse(m[3]!);
  if (count < 1 || count > 4096) {
    throw FormatException('$at has $count elements. A field has 1 to 4096.');
  }
  if (type == FieldType.bit && (pool || count > 1)) {
    throw FormatException('$at is a bool array or pool. A bool is one bit.');
  }
  return FieldDef(name, type, count: count, pool: pool);
}

void _checkMembers(String source, String component, List<FieldDef> fields) {
  final seen = <String>{};
  for (final f in fields) {
    for (final m in memberNames(f)) {
      if (reservedNames.contains(m) || !seen.add(m)) {
        throw FormatException(
          '$source: the field $component.${f.name} gives the member $m, '
          'which the table already has. Choose another name.',
        );
      }
    }
  }
}
