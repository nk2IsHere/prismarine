/// The type of the elements of one field.
enum FieldType {
  f32(4, 'f32'),
  f64(8, 'f64'),
  i32(4, 'i32'),
  u32(4, 'u32'),
  u16(2, 'u16'),
  u8(1, 'u8'),

  /// One bit per entity, `bool` in a schema file.
  bit(0, 'bool');

  const FieldType(this.bytes, this.word);

  /// The bytes of one element, 0 for a bit.
  final int bytes;

  /// The word of the type in a schema file.
  final String word;
}

/// One field of a component. A field holds [count] elements per entity, such
/// as 16 for a 4 × 4 matrix. A pool field holds a range of records of [count]
/// elements per entity in a pool, with the size of the pool given when a store
/// is made.
final class FieldDef {
  const FieldDef(this.name, this.type, {this.count = 1, this.pool = false});

  final String name;
  final FieldType type;
  final int count;
  final bool pool;

  /// The type of the field as a schema file has it, such as `pool f32[4]`.
  String get spec =>
      '${pool ? 'pool ' : ''}${type.word}${count > 1 ? '[$count]' : ''}';
}

/// A component, a record of fields that an entity has or has not. A [single]
/// component has one record in the store and no entity, such as the camera
/// of a frame.
final class ComponentDef {
  const ComponentDef(this.name, this.fields, {this.single = false});

  final String name;
  final List<FieldDef> fields;
  final bool single;
}

/// The components of a store, in the order of their indices.
final class Schema {
  const Schema(this.name, this.components);

  final String name;
  final List<ComponentDef> components;

  /// The schema as text, one line per component with its fields in order.
  String get text => [
    for (final c in components)
      '${c.single ? 'single ' : ''}${c.name}'
          '(${[for (final f in c.fields) '${f.name}:${f.spec}'].join(',')})',
  ].join('\n');

  /// The 64-bit FNV-1a hash of [text]. A reader attaches only to a store of the
  /// same hash.
  int get hash {
    var h = 0xcbf29ce484222325;
    for (final unit in text.codeUnits) {
      h = (h ^ unit) * 0x100000001b3;
    }
    return h;
  }

  /// The pool fields in schema order, each as its component and field index.
  List<(int, int)> get pools => [
    for (var c = 0; c < components.length; c++)
      for (var f = 0; f < components[c].fields.length; f++)
        if (components[c].fields[f].pool) (c, f),
  ];
}
