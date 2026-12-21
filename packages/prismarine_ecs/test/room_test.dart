import 'dart:async';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';
import 'grow_test.dart' show change, stateOf;
import 'support/structure.dart';

FrameWriter makeStore(
  int capacity,
  int joints,
  int weights, {
  int slots = 3,
  ({int capacity, Map<String, int> pools})? room,
}) => FrameWriter.create(
  shapesSchema,
  capacity: capacity,
  pools: {'Skin.joints': joints, 'Skin.weights': weights},
  slots: slots,
  room: room,
);

/// Returns [s] grown to twice its capacity and pools.
FrameWriter twice(FrameWriter s) {
  final l = s.layout;
  return FrameWriter.grown(
    s,
    capacity: l.capacity * 2,
    pools: {'Skin.joints': l.pools[0] * 2, 'Skin.weights': l.pools[1] * 2},
  );
}

List<Table> tablesOf(ShapesTables t) => [
  t.body,
  t.tag,
  t.skin,
  t.hidden,
  t.clock,
];

void main() {
  test(
    'a store grown in its room keeps its arenas and the state of a copy',
    () {
      // The same changes run on a store with room and on one without. Both
      // grow at the same change, in place and by a copy.
      const room = (
        capacity: 512,
        pools: {'Skin.joints': 4096, 'Skin.weights': 4096},
      );
      var a = makeStore(16, 8, 8, slots: 1, room: room);
      var b = makeStore(16, 8, 8, slots: 1);
      var at = ShapesTables(a), bt = ShapesTables(b);
      a.begin(1);
      b.begin(1);
      final arena = a.describe().addresses;
      var grown = 0;
      for (var round = 0; round < 60; round++) {
        final seed = 2000 + round;
        while (true) {
          final fits = change(a, at, seed, 40);
          expect(change(b, bt, seed, 40), fits);
          if (fits) break;
          final na = twice(a), nb = twice(b);
          unawaited(a.close());
          unawaited(b.close());
          a = na;
          b = nb;
          at = ShapesTables(a);
          bt = ShapesTables(b);
          grown++;
        }
        expect(stateOf(a, at), stateOf(b, bt), reason: 'round $round');
        expect(structureFault(a, tablesOf(at)), isNull);
      }
      expect(grown, greaterThan(3));
      expect(a.layout.room, isNotNull);
      expect(a.describe().addresses, arena);
      a
        ..publish()
        ..close();
      b
        ..publish()
        ..close();
    },
  );

  test('a store grown past its room gets a copy and a wider room', () {
    final s = makeStore(
      16,
      16,
      8,
      slots: 1,
      room: (capacity: 32, pools: {'Skin.joints': 32}),
    )..begin(1);
    final t = ShapesTables(s);
    final ids = [for (var i = 0; i < 16; i++) s.spawn()];
    for (final id in ids) {
      t.body
        ..add(id)
        ..setSpeed(id, id * 3.0);
      t.skin
        ..add(id)
        ..resizeJoints(id, 1)
        ..setJoints(id, 0, 1, id + 0.5);
    }
    final inPlace = FrameWriter.grown(s, capacity: 32);
    expect(inPlace.describe().addresses, s.describe().addresses);
    unawaited(s.close());
    final past = FrameWriter.grown(
      inPlace,
      capacity: 64,
      pools: {'Skin.joints': 64, 'Skin.weights': 16},
    );
    unawaited(inPlace.close());
    final room = past.layout.room!;
    expect(room.capacity, 64);
    expect(room.pools, [64, 16]);
    final pt = ShapesTables(past);
    for (final id in ids) {
      expect(pt.body.speed(id), id * 3.0);
      expect(pt.skin.joints(id, 0, 1), id + 0.5);
    }
    final again = FrameWriter.grown(past, capacity: 64);
    expect(again.describe().addresses, past.describe().addresses);
    unawaited(past.close());
    again
      ..publish()
      ..close();
  });

  test('a store of three slots grown in its room copies forward', () async {
    // A store with room and one without run the same frames and grow at the
    // same change. A reader attaches after the grows.
    const room = (
      capacity: 256,
      pools: {'Skin.joints': 1024, 'Skin.weights': 1024},
    );
    var a = makeStore(16, 8, 8, room: room);
    var b = makeStore(16, 8, 8);
    var at = ShapesTables(a), bt = ShapesTables(b);
    var frame = 1;
    a.begin(frame);
    b.begin(frame);
    for (var round = 0; round < 30; round++) {
      final seed = 3000 + round;
      while (true) {
        final fits = change(a, at, seed, 30);
        expect(change(b, bt, seed, 30), fits);
        if (fits) break;
        final na = twice(a), nb = twice(b);
        unawaited(a.close());
        unawaited(b.close());
        a = na;
        b = nb;
        at = ShapesTables(a);
        bt = ShapesTables(b);
      }
      a.publish();
      b.publish();
      frame++;
      expect(a.begin(frame), isTrue);
      expect(b.begin(frame), isTrue);
      expect(stateOf(a, at), stateOf(b, bt), reason: 'round $round');
    }
    expect(a.layout.capacity, greaterThan(16));
    final want = stateOf(b, bt);
    a.publish();
    b.publish();
    final reader = FrameReader.attach(shapesSchema, a.describe());
    final rt = ShapesTables(reader);
    var read = '';
    reader.listen((_) {
      read = stateOf(reader, rt);
      reader.release();
    });
    await Future<void>.delayed(const Duration(milliseconds: 5));
    a
      ..begin(frame + 1)
      ..publish();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(read, want);
    await a.close();
    await b.close();
  });

  test('a checked store has no room', () {
    expect(
      () => FrameWriter.create(
        shapesSchema,
        capacity: 8,
        pools: {'Skin.joints': 8, 'Skin.weights': 8},
        checked: true,
        room: (capacity: 16, pools: const {}),
      ),
      throwsArgumentError,
    );
  });
}
