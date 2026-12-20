import 'dart:math';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';
import 'support/structure.dart';

/// The state of every live entity of [store] as text, which two stores with
/// the same history share.
String stateOf(FrameStore store, ShapesTables t) {
  final b = StringBuffer('live ${store.live} high ${store.highWater}\n');
  for (var id = 0; id < store.highWater; id++) {
    if (!store.isAlive(id)) continue;
    b.write('$id g${store.entity(id).generation}');
    if (t.body.has(id)) {
      b.write(' body ${t.body.speed(id)} ${t.body.world(id, 3)}');
    }
    if (t.tag.has(id)) b.write(' tag ${t.tag.count(id)} ${t.tag.shown(id)}');
    if (t.hidden.has(id)) b.write(' hidden');
    if (t.clock.has(id)) b.write(' clock ${t.clock.time(id)}');
    if (t.skin.has(id)) {
      final n = t.skin.jointsLength(id), m = t.skin.weightsLength(id);
      b.write(' skin');
      for (var i = 0; i < n; i++) {
        b.write(' ${t.skin.joints(id, i, 2)}');
      }
      for (var i = 0; i < m; i++) {
        b.write(' w${t.skin.weights(id, i)}');
      }
    }
    b.writeln();
  }
  b.write('sky ${t.sky.time} ${t.sky.sun(1)} ${t.sky.lit}');
  return b.toString();
}

/// Runs [ops] random changes on [store] with [t] by a generator seeded with
/// [seed]. Returns false at the first change that does not fit the store.
bool change(FrameWriter store, ShapesTables t, int seed, int ops) {
  final rand = Random(seed);
  for (var op = 0; op < ops; op++) {
    final id = rand.nextInt(300);
    final kind = rand.nextInt(9);
    final n = 1 + rand.nextInt(6);
    if (!store.isAlive(id)) {
      if (store.live == store.layout.capacity) return false;
      final e = store.spawn();
      t.body.add(e);
      t.body.setSpeed(e, e / 2);
      continue;
    }
    switch (kind) {
      case 0:
        t.hidden.has(id) ? t.hidden.remove(id) : t.hidden.add(id);
      case 1:
        t.skin.has(id) ? t.skin.remove(id) : t.skin.add(id);
      case 2:
        if (!t.skin.has(id)) break;
        if (!store.fitsPool(0, id, n)) return false;
        t.skin.resizeJoints(id, n);
        t.skin.setJoints(id, n - 1, 2, op.toDouble());
      case 3:
        if (!t.skin.has(id)) break;
        if (!store.fitsPool(1, id, n)) return false;
        t.skin.writeWeights(
          id,
          Uint8List.fromList([for (var i = 0; i < n; i++) op & 0xFF]),
        );
      case 4:
        if (rand.nextInt(3) == 0) store.despawn(id);
      case 5:
        t.clock.has(id) ? t.clock.setTime(id, op / 3) : t.clock.add(id);
      case 6:
        if (!t.tag.has(id)) t.tag.add(id);
        t.tag
          ..setCount(id, op)
          ..setShown(id, op.isEven);
      case 7:
        t.sky
          ..time = op.toDouble()
          ..setSun(1, op / 7);
      default:
        t.body.setWorld(id, 3, op / 5);
    }
  }
  return true;
}

FrameWriter makeStore(int capacity, int joints, int weights) =>
    FrameWriter.create(
      shapesSchema,
      capacity: capacity,
      pools: {'Skin.joints': joints, 'Skin.weights': weights},
      checked: true,
    );

void main() {
  test('a grown store holds the same entities and goes on like the old', () {
    final big = makeStore(512, 4096, 4096);
    final bt = ShapesTables(big);
    var small = makeStore(16, 8, 8);
    var st = ShapesTables(small);
    big.begin(1);
    small.begin(1);
    var grown = 0;
    for (var round = 0; round < 60; round++) {
      // A round that does not fit the small store runs again on a grown one
      // from the state before it. The big store runs each round once.
      final seed = 1000 + round;
      while (true) {
        final copy = FrameWriter.grown(small, capacity: small.layout.capacity);
        final ct = ShapesTables(copy);
        if (change(copy, ct, seed, 40)) {
          small.close();
          small = copy;
          st = ct;
          break;
        }
        copy.close();
        final l = small.layout;
        final next = FrameWriter.grown(
          small,
          capacity: l.capacity * 2,
          pools: {
            'Skin.joints': l.pools[0] * 2,
            'Skin.weights': l.pools[1] * 2,
          },
        );
        small.close();
        small = next;
        st = ShapesTables(small);
        grown++;
      }
      expect(change(big, bt, seed, 40), isTrue);
      expect(stateOf(small, st), stateOf(big, bt), reason: 'round $round');
      expect(
        structureFault(small, [st.body, st.tag, st.skin, st.hidden, st.clock]),
        isNull,
      );
    }
    expect(grown, greaterThan(3));
    small
      ..publish()
      ..close();
    big
      ..publish()
      ..close();
  });

  test('a grown store refuses smaller sizes and a store with readers', () {
    final s = makeStore(16, 8, 8)..begin(1);
    expect(() => FrameWriter.grown(s, capacity: 8), throwsArgumentError);
    expect(
      () => FrameWriter.grown(s, capacity: 16, pools: {'Skin.joints': 4}),
      throwsArgumentError,
    );
    expect(
      () => FrameWriter.grown(s, capacity: 16, pools: {'Body.speed': 4}),
      throwsArgumentError,
    );
    s.publish();
    expect(() => FrameWriter.grown(s, capacity: 32), throwsStateError);
    s.close();
  });

  test('a store of one slot writes and grows until its first publish', () {
    final s = FrameWriter.create(
      shapesSchema,
      capacity: 8,
      pools: {'Skin.joints': 8, 'Skin.weights': 8},
      slots: 1,
    );
    final t = ShapesTables(s);
    expect(s.begin(1), isTrue);
    final id = s.spawn();
    t.body
      ..add(id)
      ..setSpeed(id, 2);
    final g = FrameWriter.grown(s, capacity: 16);
    final gt = ShapesTables(g);
    s.close();
    expect(gt.body.speed(id), 2);
    expect(g.slots, 1);
    g.publish();
    expect(g.begin(2), isFalse);
    g.close();
  });
}
