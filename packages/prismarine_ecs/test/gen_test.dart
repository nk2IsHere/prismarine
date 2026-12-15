import 'dart:io';

import 'package:prismarine_ecs/gen.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

void main() {
  test('the generated tables of the test schema are current', () async {
    final code = await generateFile(
      'test/schema/shapes.yaml',
      'test/gen/shapes.g.dart',
    );
    expect(code, File('test/gen/shapes.g.dart').readAsStringSync());
  });

  test('the schema file reads as the generated schema', () {
    final s = parseSchema(File('test/schema/shapes.yaml').readAsStringSync());
    expect(s.text, shapesSchema.text);
    expect(s.hash, shapesSchema.hash);
  });

  test('a schema that the generator cannot write is refused', () {
    const bad = {
      'no name': 'components: {A: {x: f32}}',
      'a field of no type': 'name: s\ncomponents: {A: {x: f16}}',
      'a bool array': 'name: s\ncomponents: {A: {x: "bool[2]"}}',
      'a bool pool': 'name: s\ncomponents: {A: {x: pool bool}}',
      'a reserved field': 'name: s\ncomponents: {A: {has: f32}}',
      'a field that repeats a member':
          'name: s\ncomponents: '
          '{A: {x: "f32[2]", xStride: f32}}',
      'a lower case component': 'name: s\ncomponents: {a: {x: f32}}',
      'an empty array': 'name: s\ncomponents: {A: {x: "f32[0]"}}',
      'a single that is false': 'name: s\ncomponents: {A: {single: no}}',
      'a single with a pool':
          'name: s\ncomponents: {A: {single: true, x: pool f32}}',
      'a single without fields': 'name: s\ncomponents: {A: {single: true}}',
      'a field of a chunk view': 'name: s\ncomponents: {A: {x: f32, xAt: f32}}',
    };
    for (final e in bad.entries) {
      expect(() => parseSchema(e.value), throwsFormatException, reason: e.key);
    }
  });

  test('a component with single: true has one record', () {
    final s = parseSchema(
      'name: s\ncomponents:\n  A: {x: f32}\n  B: {single: true, t: f64}\n',
    );
    expect([for (final c in s.components) c.single], [false, true]);
    expect(generate(s, source: 's.yaml'), contains('extends SingleTable'));
  });

  test('a component without fields is a tag', () {
    final s = parseSchema('name: s\ncomponents:\n  A:\n  B: {}\n');
    expect([for (final c in s.components) c.fields.length], [0, 0]);
    expect(generate(s, source: 's.yaml'), contains('final class BTable'));
  });
}
