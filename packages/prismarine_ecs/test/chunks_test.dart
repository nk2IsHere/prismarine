import 'dart:ffi';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';
import 'support/structure.dart';

const pools = {'Skin.joints': 8192, 'Skin.weights': 8192};

List<int> idWalk(Query q, {int since = 0}) => [
  for (var id = q.first(since: since); id >= 0; id = q.next()) id,
];

/// The bytes of slot [s] of [store] from its first byte that is copied
/// forward.
Uint64List persistent(FrameWriter store, int s) {
  final l = store.layout;
  final at = store.describe().addresses[s] + l.persistent;
  return Pointer<Uint64>.fromAddress(
    at,
  ).asTypedList((l.size - l.persistent) >> 3);
}

void main() {
  test('moves between archetypes keep each archetype in entity order', () {
    final rand = Random(5);
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 3000,
      pools: pools,
    );
    final w = ShapesTables(store);
    final tables = [w.body, w.tag, w.skin, w.hidden, w.clock];
    final speed = <int, double>{};
    final joints = <int, int>{};
    for (var frame = 1; frame <= 40; frame++) {
      store.begin(frame);
      for (var op = 0; op < 300; op++) {
        final id = rand.nextInt(3000);
        if (!store.isAlive(id)) {
          if (store.highWater < 3000) store.spawn();
          continue;
        }
        final t = tables[rand.nextInt(tables.length)];
        switch (rand.nextInt(5)) {
          case 0:
            if (!t.has(id)) {
              t.add(id);
              if (t == w.body) speed[id] = 0;
              if (t == w.skin) joints[id] = 0;
            }
          case 1:
            t.remove(id);
            if (t == w.body) speed.remove(id);
            if (t == w.skin) joints.remove(id);
          case 2:
            if (rand.nextInt(6) == 0) {
              store.despawn(id);
              speed.remove(id);
              joints.remove(id);
            }
          default:
            if (w.body.has(id)) {
              final v = (Float32List(1)..[0] = rand.nextDouble())[0];
              w.body.setSpeed(id, v);
              speed[id] = v;
            }
            if (w.skin.has(id)) {
              final n = 1 + rand.nextInt(4);
              w.skin.writeJoints(
                id,
                Float32List.fromList([
                  for (var j = 0; j < 4 * n; j++) (id + j).toDouble(),
                ]),
              );
              joints[id] = n;
            }
        }
      }
      expect(structureFault(store, tables), isNull, reason: 'frame $frame');
      for (var id = 0; id < store.highWater; id++) {
        if (w.body.has(id)) {
          expect(w.body.speed(id), speed[id] ?? 0, reason: 'speed of $id');
        } else {
          speed.remove(id);
        }
        if (w.skin.has(id)) {
          final n = joints[id] ?? 0;
          expect(w.skin.jointsLength(id), n);
          for (var j = 0; j < 4 * n; j++) {
            expect(w.skin.joints(id, j >> 2, j & 3), id + j);
          }
        } else {
          joints.remove(id);
        }
      }
      store.publish();
    }
    expect(store.archetypes, greaterThan(10));
    return store.close();
  });

  test('copying forward is exact after frames that a slot skipped', () async {
    final rand = Random(9);
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 800,
      pools: pools,
      slots: 4,
    );
    final w = ShapesTables(store);
    // A subscriber that holds the slot of every seventh frame for eleven
    // frames and releases the others at once.
    final held = <int, int>{};
    var index = -1;
    late final SendPort control;
    var frame = 0;
    final port = RawReceivePort((Object? m) {
      if (m is int && m < 0) index = -m - 1;
      if (m is! int || m < 0 || m >= 8) return;
      if (frame % 7 == 0) {
        held[m] = frame + 11;
      } else {
        control.send(index << 8 | m);
      }
    });
    control = store.describe().port..send(port.sendPort);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    var latest = -1, partial = 0, skipped = 0;
    final own = <int, int>{};
    for (frame = 1; frame <= 200; frame++) {
      for (final e in held.entries.toList()) {
        if (e.value <= frame) {
          held.remove(e.key);
          control.send(index << 8 | e.key);
        }
      }
      while (!store.begin(frame)) {
        expect(await store.waitForSlot(const Duration(seconds: 5)), isTrue);
      }
      if (latest >= 0) {
        final a = persistent(store, latest), b = persistent(store, store.slot);
        for (var i = 0; i < a.length; i++) {
          if (a[i] != b[i]) {
            fail(
              'frame $frame: byte ${store.layout.persistent + 8 * i} '
              'differs from the slot of frame ${frame - 1}',
            );
          }
        }
        if (store.copiedBytes < store.layout.size ~/ 4) partial++;
      }
      if ((own[store.slot] ?? frame) < frame - 4) skipped++;
      own[store.slot] = frame;
      for (var op = 0; op < (frame < 10 ? 200 : 20); op++) {
        final id = rand.nextInt(800);
        if (!store.isAlive(id)) {
          if (store.highWater < 800) {
            final n = store.spawn();
            w.body.add(n);
            w.tag.add(n);
          }
          continue;
        }
        switch (rand.nextInt(9)) {
          case 0:
            w.hidden.has(id) ? w.hidden.remove(id) : w.hidden.add(id);
          case 1:
            w.skin.has(id) ? w.skin.remove(id) : w.skin.add(id);
          case 2:
            if (w.skin.has(id)) {
              w.skin.writeWeights(id, Uint8List.fromList([id, frame, op]));
            }
          case 3:
            if (rand.nextInt(4) == 0) store.despawn(id);
          case 4:
            w.clock.has(id) ? w.clock.setTime(id, frame / 3) : w.clock.add(id);
          case 5:
            w.sky.setSun(rand.nextInt(3), frame.toDouble());
          case 6:
            if (w.tag.has(id)) w.tag.setShown(id, rand.nextBool());
          default:
            if (w.body.has(id)) {
              w.body.setWorld(id, rand.nextInt(16), rand.nextDouble());
            }
        }
      }
      latest = store.slot;
      store.publish();
      await Future<void>.delayed(Duration.zero);
    }
    expect(partial, greaterThan(150));
    expect(skipped, greaterThan(5));
    port.close();
    control.send(-(index + 1));
    await store.close();
  });

  test('a sparse component takes room only in its own archetype', () {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 1000,
      pools: pools,
    );
    final w = ShapesTables(store);
    store.begin(1);
    for (var i = 0; i < 1000; i++) {
      final id = store.spawn();
      w.body.add(id);
      w.tag.add(id);
      if (id % 10 == 0) {
        w.clock.add(id);
        w.clock.setTime(id, id / 3);
      }
    }
    final dense = store.archetypeOf(1), sparse = store.archetypeOf(0);
    expect(store.archetypeHas(dense, ClockTable.index), isFalse);
    expect(store.archetypeHas(sparse, ClockTable.index), isTrue);
    var rows = 0, chunks = 0;
    for (var k = store.firstChunk(sparse); k >= 0; k = store.nextChunk(k)) {
      rows += store.rowsOf(k);
      chunks++;
      expect(w.clock.view(k), isTrue);
      for (var r = 0; r < store.rowsOf(k); r++) {
        expect(w.clock.timeAt(r), w.clock.idAt(r) / 3);
      }
    }
    expect(rows, 100);
    final cap = store.rowsOf(store.firstChunk(dense));
    var denseChunks = 0;
    for (var k = store.firstChunk(dense); k >= 0; k = store.nextChunk(k)) {
      denseChunks++;
      expect(w.clock.view(k), isFalse);
      if (store.nextChunk(k) >= 0) expect(store.rowsOf(k), cap);
    }
    expect(denseChunks, (900 + cap - 1) ~/ cap);
    expect(store.chunksInUse, denseChunks + chunks);
    expect(structureFault(store, [w.body, w.tag, w.clock]), isNull);
    store.publish();
    return store.close();
  });

  test(
    'a single component has one record that every slot and reader sees',
    () async {
      final store = FrameWriter.create(shapesSchema, capacity: 8, pools: pools);
      final w = ShapesTables(store);
      final reader = FrameReader.attach(shapesSchema, store.describe());
      final r = ShapesTables(reader);
      final seen = <String>[];
      reader.listen((frame) {
        seen.add(
          '$frame ${r.sky.time} ${r.sky.sun(1)} ${r.sky.lit} '
          '${r.sky.turn} ${r.sky.version}',
        );
        try {
          r.sky.time = 1;
          seen.add('a reader wrote');
        } on StateError {
          // A reader does not write.
        }
        reader.release();
      });
      await Future<void>.delayed(const Duration(milliseconds: 5));
      store.begin(1);
      w.sky
        ..time = 1 / 3
        ..setSun(1, 2)
        ..lit = true
        ..turn = 7;
      expect(w.sky.version, 1);
      expect(
        () => store.addComponent(SkyTable.index, store.spawn()),
        throwsStateError,
      );
      store.publish();
      for (var f = 2; f <= 6; f++) {
        store.begin(f);
        if (f == 4) w.sky.touch();
        if (f == 5) w.sky.time = 0.5;
        store.publish();
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(seen, [
        '1 ${1 / 3} 2.0 true 7 1',
        '2 ${1 / 3} 2.0 true 7 1',
        '3 ${1 / 3} 2.0 true 7 1',
        '4 ${1 / 3} 2.0 true 7 4',
        '5 0.5 2.0 true 7 5',
        '6 0.5 2.0 true 7 5',
      ]);
      await store.close();
    },
  );

  test('a change filter skips the chunks and the rows that did not change', () {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 2000,
      pools: pools,
    );
    final w = ShapesTables(store);
    final q = Query(store, all: [w.body], changed: w.body);
    final lost = Query(store, all: [w.tag], changed: w.body);
    store.begin(1);
    for (var i = 0; i < 2000; i++) {
      final id = store.spawn();
      w.body.add(id);
      w.tag.add(id);
    }
    store.publish();
    store.begin(2);
    const ids = [5, 700, 701, 1999];
    for (final id in ids) {
      w.body.setSpeed(id, id.toDouble());
    }
    final chunks = <int>[];
    final rows = <int>[];
    for (var k = q.firstChunk(since: 1); k >= 0; k = q.nextChunk()) {
      chunks.add(k);
      expect(w.body.view(k), isTrue);
      for (var r = q.firstRow(); r >= 0; r = q.nextRow()) {
        rows.add(q.idAt(r));
        expect(w.body.speedAt(r), q.idAt(r));
        expect(w.body.versionAt(r), 2);
      }
    }
    expect(chunks, {for (final id in ids) store.chunkOf(id)}.toList());
    expect(rows, ids);
    expect(idWalk(q, since: 1), ids);
    expect(idWalk(q, since: 0), hasLength(2000));
    var all = 0;
    for (var k = q.firstChunk(); k >= 0; k = q.nextChunk()) {
      all++;
    }
    expect(all, greaterThan(chunks.length + 5));
    store.publish();
    store.begin(3);
    w.body.remove(701);
    final k = store.chunkOf(5);
    w.body.view(k);
    w.body.setSpeedAt(store.rowOf(5), 0.5);
    expect(w.body.version(5), 3);
    expect(w.body.version(701), 3);
    final scanned = <int>[], scannedRows = <int>[];
    for (var k = q.firstChunk(since: 1); k >= 0; k = q.nextChunk()) {
      scanned.add(k);
      for (var r = q.firstRow(); r >= 0; r = q.nextRow()) {
        scannedRows.add(q.idAt(r));
      }
    }
    expect(scannedRows, [5, 700, 1999]);
    expect(scanned, {for (final id in scannedRows) store.chunkOf(id)}.toList());
    expect(idWalk(q, since: 2), [5]);
    expect(idWalk(lost, since: 2), [5, 701]);
    expect(idWalk(lost, since: 1), [5, 700, 1999, 701]);
    store.publish();
    store.begin(4);
    store.despawn(1999);
    expect(idWalk(Query(store, changed: w.body), since: 3), [1999]);
    expect(idWalk(lost, since: 3), isEmpty);
    expect(() {
      for (var id = q.first(); id >= 0; id = q.next()) {
        if (id == 10) w.hidden.add(id);
      }
    }, throwsA(isA<AssertionError>()));
    store.publish();
    return store.close();
  });
}
