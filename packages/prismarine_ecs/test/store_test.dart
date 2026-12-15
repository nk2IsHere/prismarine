import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

FrameWriter makeStore({int capacity = 64, int joints = 64}) =>
    FrameWriter.create(
      shapesSchema,
      capacity: capacity,
      pools: {'Skin.joints': joints, 'Skin.weights': 64},
      checked: true,
    );

List<int> logOf(Table t) => [
  for (var i = 0; i < t.track.length; i++) t.track.log[i],
];

void main() {
  late FrameWriter store;
  late ShapesTables w;

  setUp(() {
    store = makeStore();
    w = ShapesTables(store);
  });
  tearDown(() => store.close());

  test('spawn gives ascending ids and reuses the lowest free one', () {
    store.begin(1);
    expect([for (var i = 0; i < 5; i++) store.spawn()], [0, 1, 2, 3, 4]);
    store
      ..despawn(3)
      ..despawn(1);
    expect(store.live, 3);
    expect(store.spawn(), 1);
    expect(store.spawn(), 3);
    expect(store.spawn(), 5);
    expect(store.highWater, 6);
  });

  test('a despawn raises the generation and a stale handle is refused', () {
    store.begin(1);
    final id = store.spawn();
    final e = store.entity(id);
    expect(store.idOf(e), id);
    store.despawn(id);
    expect(store.isCurrent(e), isFalse);
    expect(() => store.idOf(e), throwsStateError);
    expect(store.spawn(), id);
    expect(store.entity(id).generation, e.generation + 1);
    expect(store.isCurrent(e), isFalse);
  });

  test('add zeroes the fields and marks the component changed', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    w.body.setSpeed(id, 3);
    w.body.remove(id);
    store.publish();
    store.begin(2);
    expect(w.body.has(id), isFalse);
    w.body.add(id);
    expect(w.body.speed(id), 0);
    expect(w.body.version(id), 2);
    expect(logOf(w.body), [id]);
  });

  test('a setter marks the entity only when the stored bits differ', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    w.body.setSpeed(id, 0.0);
    store.publish();
    store.begin(2);
    w.body.setSpeed(id, 0.0);
    w.tag.add(id);
    expect(w.body.version(id), 1);
    w.body.setSpeed(id, -0.0);
    expect(w.body.version(id), 2);
    store.publish();
    store.begin(3);
    w.body.setSpeed(id, double.nan);
    store.publish();
    store.begin(4);
    w.body.setSpeed(id, double.nan);
    expect(w.body.version(id), 3);
    w.tag.setKind(id, 0);
    w.tag.setShown(id, false);
    expect(w.tag.version(id), 2);
    w.tag.setShown(id, true);
    expect(w.tag.version(id), 4);
    expect(w.tag.shown(id), isTrue);
    expect(w.tag.pinned(id), isFalse);
  });

  test('an f64 field keeps a double whole and compares its bits', () {
    store.begin(1);
    final id = store.spawn();
    w.clock.add(id);
    const third = 1 / 3;
    w.clock.setTime(id, third);
    w.clock.setSpan(id, 1, -0.0);
    store.publish();
    store.begin(2);
    expect(w.clock.time(id), third);
    expect(w.clock.time(id), isNot(Float32List.fromList([third])[0]));
    w.clock.setTime(id, third);
    w.clock.setSpan(id, 1, -0.0);
    expect(w.clock.version(id), 1);
    w.clock.setSpan(id, 1, 0.0);
    expect(w.clock.version(id), 2);
    expect(w.clock.span(id, 1).isNegative, isFalse);
    w.clock.ref(id).time = double.nan;
    store.publish();
    store.begin(3);
    w.clock.setTime(id, double.nan);
    expect(w.clock.version(id), 2);
    expect(w.clock.time(id).isNaN, isTrue);
  });

  test('the change log holds each id once, sorted at publish', () {
    store.begin(1);
    for (var i = 0; i < 40; i++) {
      w.body.add(store.spawn());
    }
    store.publish();
    store.begin(2);
    for (final id in [33, 2, 17, 2, 33, 5]) {
      w.body.setMass(id, id + 0.5);
    }
    expect(logOf(w.body), [33, 2, 17, 5]);
    store.publish();
    expect(logOf(w.body), isEmpty);
    store.begin(3);
    expect(logOf(w.body), isEmpty);
    w.body.touch(9);
    expect(logOf(w.body), [9]);
    expect(w.body.mass(17), 17.5);
  });

  test('a new slot starts as a copy of the last published one', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    w.body.setSpeed(id, 7);
    store.publish();
    final first = store.frame;
    expect(store.begin(2), isTrue);
    expect(store.prevFrame, first);
    expect(w.body.speed(id), 7);
    w.body.setSpeed(id, 8);
    store.publish();
    store.begin(3);
    expect(w.body.speed(id), 8);
    expect(w.body.version(id), 2);
  });

  test('arrays, ints and bits read back what was written', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    w.tag.add(id);
    final m = Float32List.fromList([for (var k = 0; k < 16; k++) k * 1.5]);
    w.body.writeWorld(id, m);
    final out = Float32List(16);
    w.body.readWorld(id, out);
    expect(out, m);
    expect(w.body.world(id, 15), 22.5);
    w.tag
      ..setKind(id, 0xFFFF)
      ..setLayer(id, 200)
      ..setCount(id, -5)
      ..setSerial(id, 0xFFFFFFFF)
      ..setPinned(id, true);
    expect(w.tag.kind(id), 0xFFFF);
    expect(w.tag.layer(id), 200);
    expect(w.tag.count(id), -5);
    expect(w.tag.serial(id), 0xFFFFFFFF);
    expect(w.tag.pinned(id), isTrue);
    expect(w.tag.shown(id), isFalse);
    expect(() => w.tag.setLayer(id, 256), throwsA(isA<AssertionError>()));
  });

  test('a ref reads and writes the fields of its table', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    final b = w.body.ref(id);
    b.speed = 4;
    b.setWorld(3, 2);
    expect(b.id, id);
    expect(b.has, isTrue);
    expect(w.body.speed(id), 4);
    expect(b.world(3), 2);
    final other = makeStore();
    final o = ShapesTables(other);
    other.begin(1);
    final oid = other.spawn();
    o.body.add(oid);
    o.body.ref(oid).speed = 9;
    expect(b.speed, 4);
    expect(o.body.ref(oid).speed, 9);
    other.publish();
    return other.close();
  });

  test('a pool resize keeps the records that fit and zeroes the new ones', () {
    store.begin(1);
    final a = store.spawn(), b = store.spawn();
    w.skin
      ..add(a)
      ..add(b)
      ..writeJoints(a, Float32List.fromList([1, 2, 3, 4, 5, 6, 7, 8]));
    expect(w.skin.jointsLength(a), 2);
    w.skin.resizeJoints(b, 3);
    final before = w.skin.jointsOffset(a);
    w.skin.resizeJoints(a, 5);
    expect(w.skin.jointsOffset(a), isNot(before));
    expect([for (var k = 0; k < 4; k++) w.skin.joints(a, 1, k)], [5, 6, 7, 8]);
    expect(w.skin.joints(a, 4, 3), 0);
    w.skin.resizeJoints(a, 1);
    w.skin.resizeJoints(a, 2);
    expect(w.skin.joints(a, 1, 0), 0);
    w.skin.remove(b);
    w.skin.add(b);
    w.skin.resizeJoints(b, 2);
    expect(w.skin.jointsOffset(b), 0);
    w.skin.writeWeights(a, Uint8List.fromList([9, 8, 7]));
    expect(w.skin.weights(a, 2), 7);
  });

  test('a full pool and a full store are refused', () {
    final small = makeStore(capacity: 2, joints: 4);
    final t = ShapesTables(small);
    small.begin(1);
    final a = small.spawn();
    small.spawn();
    expect(small.spawn, throwsStateError);
    t.skin.add(a);
    expect(small.fitsPool(0, a, 4), isTrue);
    expect(small.fitsPool(0, a, 5), isFalse);
    t.skin.resizeJoints(a, 4);
    expect(small.fitsPool(0, a, 3), isTrue);
    expect(small.fitsPool(0, a, 5), isFalse);
    expect(() => t.skin.resizeJoints(a, 5), throwsStateError);
    expect(() => t.skin.resizeJoints(a, -1), throwsArgumentError);
    small.publish();
    return small.close();
  });

  test('writes outside a frame and frames out of order are refused', () {
    expect(store.spawn, throwsStateError);
    store.begin(5);
    expect(() => store.begin(6), throwsStateError);
    final id = store.spawn();
    w.body.add(id);
    store.publish();
    expect(() => w.body.setSpeed(id, 1), throwsRangeError);
    expect(() => store.begin(5), throwsStateError);
    expect(store.begin(6), isTrue);
    store.publish();
  });

  test('despawn takes every component and marks each changed', () {
    store.begin(1);
    final id = store.spawn();
    w.body.add(id);
    w.hidden.add(id);
    w.skin.add(id);
    w.skin.resizeJoints(id, 2);
    store.publish();
    store.begin(2);
    store.despawn(id);
    expect(w.body.has(id), isFalse);
    expect(w.hidden.has(id), isFalse);
    expect(logOf(w.body), [id]);
    expect(logOf(w.skin), [id]);
    expect(logOf(w.tag), isEmpty);
    expect(w.skin.jointsLength(id), 0);
  });
}
