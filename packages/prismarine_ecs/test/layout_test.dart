import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

Uint32List maskOf(List<int> components) {
  final m = Uint32List(1);
  for (final c in components) {
    m[0] |= 1 << c;
  }
  return m;
}

void main() {
  const pools = [100, 300];

  test('regions start at multiples of 64 bytes without overlap', () {
    final l = Layout(shapesSchema, 1000, pools);
    final regions = <(int, int)>[
      (0, l.header),
      (l.generations, 4 * 1000),
      (l.alive, 4 * l.words),
      (l.locations, 8 * 1000),
      (l.chunkTable, 32 * l.chunks),
      (l.archetypeTable, 4 * l.slots.entryWords * l.archetypes),
      (l.chunkStart, l.chunks * chunkBytes),
    ];
    for (var c = 0; c < shapesSchema.components.length; c++) {
      if (shapesSchema.components[c].single) {
        expect(l.logs[c], -1);
        regions.add((l.singles[c], 4));
        continue;
      }
      regions
        ..add((l.logs[c], 4 * 1000))
        ..add((l.lost[c], 4 * 1000))
        ..add((l.lostBlocks[c], 4 * l.blocks));
    }
    for (var p = 0; p < pools.length; p++) {
      regions.add((l.poolData[p], l.poolElements[p] * const [4, 1][p]));
    }
    regions.sort((a, b) => a.$1 - b.$1);
    var end = 0;
    for (final (at, n) in regions) {
      expect(at % 64, 0);
      expect(at, greaterThanOrEqualTo(end));
      end = at + n;
    }
    expect(end, l.size);
    expect(l.persistent % chunkBytes, 0);
    expect(l.persistent, greaterThan(l.logs[0]));
    expect(l.chunkStart % chunkBytes, 0);
  });

  test('column slots cover each field and pool field of the schema', () {
    final s = Layout(shapesSchema, 10, pools).slots;
    expect(s.length, 4 + 7 + 5 + 1 + 3);
    expect(s.entryWords, 6 + 1 + s.length);
    expect(s.versionSlot, [0, 4, 11, 16, 17, -1]);
    expect(s.fieldSlots[SkinTable.index], [12, 14]);
    expect(s.kind[13], SlotKind.poolLength);
    expect(s.perRow[s.fieldSlots[TagTable.index][4]], 0);
    expect(s.shift[s.fieldSlots[ClockTable.index][0]], 3);
    expect(s.slotsEnd[BodyTable.index], 4);
  });

  test('a chunk plan fits its columns into one chunk, one per slot', () {
    final l = Layout(shapesSchema, 10, pools);
    for (final components in [
      [BodyTable.index],
      [BodyTable.index, TagTable.index],
      [HiddenTable.index],
      [0, 1, 2, 3, 4],
    ]) {
      final p = l.plan(maskOf(components));
      expect(p.rows, inInclusiveRange(1, maxRows));
      final columns = <(int, int)>[(p.ids, 4 * p.rows)];
      for (var i = 0; i < l.slots.length; i++) {
        final inside = components.contains(l.slots.component[i]);
        expect(p.offsets[i] != 0, inside);
        if (!inside) continue;
        final per = l.slots.perRow[i];
        columns.add((
          p.offsets[i],
          per == 0
              ? 4 * ((p.rows + 31) >> 5)
              : (p.rows * per) << l.slots.shift[i],
        ));
      }
      var end = l.header;
      for (final (at, n) in columns) {
        expect(at % 64, 0);
        expect(at, greaterThanOrEqualTo(end));
        end = at + n;
      }
      expect(end, lessThanOrEqualTo(chunkBytes));
    }
    expect(l.plan(maskOf([HiddenTable.index])).rows, greaterThan(1000));
  });

  test('the same schema and capacities give the same layout', () {
    final a = Layout(shapesSchema, 777, pools);
    final b = Layout(shapesSchema, 777, pools);
    expect(b.size, a.size);
    expect(b.chunks, a.chunks);
    expect(b.chunkStart, a.chunkStart);
    expect(b.poolData, a.poolData);
  });

  test('capacities out of range and rows larger than a chunk are refused', () {
    expect(() => Layout(shapesSchema, 0, pools), throwsArgumentError);
    expect(
      () => Layout(shapesSchema, maxCapacity + 1, pools),
      throwsArgumentError,
    );
    expect(() => Layout(shapesSchema, 10, [1]), throwsArgumentError);
    expect(
      () => Layout(shapesSchema, 10, pools, chunks: 1),
      throwsArgumentError,
    );
    expect(
      () => Layout(shapesSchema, 10, pools, archetypes: 1),
      throwsArgumentError,
    );
    const big = Schema('big', [
      ComponentDef('Huge', [FieldDef('m', FieldType.f32, count: 4096)]),
    ]);
    expect(() => Layout(big, 10, []), throwsArgumentError);
    const pooled = Schema('pooled', [
      ComponentDef('One', [
        FieldDef('p', FieldType.f32, pool: true),
      ], single: true),
    ]);
    expect(() => Layout(pooled, 10, [4]), throwsArgumentError);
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
    expect(shapesSchema.text.split('\n').last, startsWith('single Sky('));
  });
}
