import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

void main() {
  const pools = [100, 300];

  test(
    'each region starts at a multiple of 64 bytes in the arena without overlap',
    () {
      final l = Layout(shapesSchema, 1000, pools);
      final regions = <(int, int)>[
        (l.generations, 4 * 1000),
        (l.alive, 4 * l.words),
      ];
      for (var c = 0; c < l.components.length; c++) {
        final p = l.components[c];
        regions
          ..add((p.presence, 4 * l.words))
          ..add((p.versions, 4 * 1000))
          ..add((p.log, 4 * 1000));
        final fields = shapesSchema.components[c].fields;
        for (var f = 0; f < fields.length; f++) {
          final bytes = fields[f].type == FieldType.bit
              ? 4
              : fields[f].type.bytes;
          regions.add((p.columns[f], p.lengths[f] * bytes));
          if (fields[f].pool) {
            regions
              ..add((p.poolOffsets[f], 4 * 1000))
              ..add((p.poolLengths[f], 4 * 1000));
          }
        }
      }
      regions.sort((a, b) => a.$1 - b.$1);
      var end = 4 * (Header.logLengths + shapesSchema.components.length);
      for (final (at, n) in regions) {
        expect(at % 64, 0);
        expect(at, greaterThanOrEqualTo(end));
        end = at + n;
      }
      expect(end, lessThanOrEqualTo(l.size));
      expect(l.size % 64, 0);
    },
  );

  test('columns hold capacity times count elements, bits and pools theirs', () {
    final l = Layout(shapesSchema, 1000, pools);
    expect(l.words, 32);
    final body = l.components[BodyTable.index];
    expect(body.lengths, [16000, 1000, 1000]);
    final tag = l.components[TagTable.index];
    expect(tag.lengths, [1000, 1000, 1000, 1000, 32, 32]);
    final skin = l.components[SkinTable.index];
    expect(skin.lengths, [400, 300]);
    expect(skin.pools, [0, 1]);
    expect(l.components[HiddenTable.index].columns, isEmpty);
    expect(l.components[ClockTable.index].lengths, [1000, 2000]);
  });

  test('the same schema and capacities give the same layout', () {
    final a = Layout(shapesSchema, 777, pools);
    final b = Layout(shapesSchema, 777, pools);
    expect(b.size, a.size);
    for (var c = 0; c < a.components.length; c++) {
      expect(b.components[c].columns, a.components[c].columns);
    }
  });

  test('a capacity out of range or a wrong pool count is refused', () {
    expect(() => Layout(shapesSchema, 0, pools), throwsArgumentError);
    expect(
      () => Layout(shapesSchema, maxCapacity + 1, pools),
      throwsArgumentError,
    );
    expect(() => Layout(shapesSchema, 10, [1]), throwsArgumentError);
  });

  test('the hash follows the text of the schema', () {
    expect(shapesSchema.hash, shapesSchema.hash);
    const other = Schema('shapes', [
      ComponentDef('Body', [FieldDef('speed', FieldType.f32)]),
    ]);
    expect(other.hash, isNot(shapesSchema.hash));
    expect(
      shapesSchema.text.split('\n').first,
      startsWith('Body(world:f32[16]'),
    );
  });
}
