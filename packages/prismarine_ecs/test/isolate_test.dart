// One writer and two readers on separate isolates for many frames. The
// writer's values follow from the frame of each write and the id. Each reader
// checks every live entity against the version of its components, the change
// logs against the versions and the queries against a walk of every id. Set
// PRISMARINE_ECS_FRAMES for the number of frames, 3,000 by default.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

const capacity = 4096;
const pools = {'Skin.joints': 65536, 'Skin.weights': 65536};

double body(int v, int id) => (v * 4096 + id).toDouble();
int skinLength(int v, int id) => 1 + (v + id) % 5;

void writeBody(ShapesTables w, int id, int f) {
  final b = w.body.ref(id);
  b
    ..speed = body(f, id)
    ..mass = f.toDouble();
  for (var k = 0; k < 16; k++) {
    b.setWorld(k, body(f, id) + k);
  }
}

void writeTag(ShapesTables w, int id, int f) {
  w.tag.ref(id)
    ..kind = (f + id) & 0xFFFF
    ..layer = (f * 7 + id) & 0xFF
    ..count = -(f * 3 + id)
    ..serial = f * 65536 + id
    ..shown = (f + id).isEven
    ..pinned = (f + id) % 3 == 0;
}

void writeSkin(ShapesTables w, int id, int f) {
  final n = skinLength(f, id);
  w.skin.writeJoints(
    id,
    Float32List.fromList([for (var j = 0; j < 4 * n; j++) body(f, id) + j]),
  );
  w.skin.writeWeights(
    id,
    Uint8List.fromList([for (var i = 0; i < n; i++) (f + id + i) & 0xFF]),
  );
}

void spawnOne(FrameWriter s, ShapesTables w, int f) {
  final id = s.spawn();
  w.body.add(id);
  w.tag.add(id);
  writeBody(w, id, f);
  writeTag(w, id, f);
  if (id % 3 == 0) {
    w.skin.add(id);
    writeSkin(w, id, f);
  }
}

/// Writes frame [f] of the run.
void step(FrameWriter s, ShapesTables w, Query bodies, int f) {
  if (f > 50) {
    for (var id = 0; id < s.highWater; id++) {
      if (s.isAlive(id) && (id * 7 + f) % 97 == 0) s.despawn(id);
    }
  }
  for (var i = 0; i < (f <= 50 ? 40 : 20); i++) {
    spawnOne(s, w, f);
  }
  for (var id = bodies.first(); id >= 0; id = bodies.next()) {
    if ((id + f) % 5 == 0) writeBody(w, id, f);
    if ((id + f) % 7 == 0) writeTag(w, id, f);
    if (w.skin.has(id) && (id + f) % 11 == 0) writeSkin(w, id, f);
    if ((id * 3 + f) % 13 == 0) {
      w.hidden.has(id) ? w.hidden.remove(id) : w.hidden.add(id);
    }
  }
}

/// The checks of one reader, frame by frame.
final class Checker {
  Checker(this.store, this.w)
    : queries = [
        for (final t in [w.body, w.tag, w.skin, w.hidden])
          Query(store, all: [w.body], none: [w.hidden], changed: t),
      ],
      generations = Uint32List(capacity);

  final FrameReader store;
  final ShapesTables w;
  final List<Query> queries;
  final Uint32List generations;
  int frames = 0, entities = 0, last = 0;
  String? error;

  void fail(String what) => error ??= 'frame ${store.frame}: $what';

  void frame(int f) {
    if (f != last + 1) fail('came after frame $last');
    last = f;
    frames++;
    var live = 0;
    for (var id = 0; id < store.highWater; id++) {
      final g = store.generations[id];
      if (g < generations[id]) fail('the generation of $id fell');
      generations[id] = g;
      if (!store.isAlive(id)) {
        for (final t in [w.body, w.tag, w.skin, w.hidden]) {
          if (t.has(id)) fail('dead $id has component ${t.component}');
        }
        continue;
      }
      live++;
      entities++;
      if (!w.body.has(id) || !w.tag.has(id)) fail('$id lacks body or tag');
      checkBody(id);
      checkTag(id);
      if (w.skin.has(id)) checkSkin(id);
    }
    if (live != store.live) {
      fail('$live live ids, the header has ${store.live}');
    }
    for (final t in [w.body, w.tag, w.skin, w.hidden]) {
      checkLog(t);
    }
    for (final q in queries) {
      for (final since in [f - 1, f - 3]) {
        final got = [
          for (var id = q.first(since: since); id >= 0; id = q.next()) id,
        ];
        final want = [
          for (var id = 0; id < store.highWater; id++)
            if (q.changed!.version(id) > since &&
                w.body.has(id) &&
                !w.hidden.has(id))
              id,
        ];
        if ('$got' != '$want') fail('query since $since gave $got, not $want');
      }
    }
  }

  void checkBody(int id) {
    final b = w.body.ref(id), v = w.body.version(id);
    var ok = b.speed == body(v, id) && b.mass == v;
    for (var k = 0; k < 16; k++) {
      ok = ok && b.world(k) == body(v, id) + k;
    }
    if (!ok) fail('body of $id differs from its version $v');
  }

  void checkTag(int id) {
    final t = w.tag.ref(id), v = w.tag.version(id);
    if (t.kind != (v + id) & 0xFFFF ||
        t.layer != (v * 7 + id) & 0xFF ||
        t.count != -(v * 3 + id) ||
        t.serial != v * 65536 + id ||
        t.shown != (v + id).isEven ||
        t.pinned != ((v + id) % 3 == 0)) {
      fail('tag of $id differs from its version $v');
    }
  }

  void checkSkin(int id) {
    final s = w.skin.ref(id), v = w.skin.version(id);
    final n = skinLength(v, id);
    var ok = s.jointsLength == n && s.weightsLength == n;
    for (var i = 0; ok && i < n; i++) {
      ok = s.weights(i) == (v + id + i) & 0xFF;
      for (var k = 0; ok && k < 4; k++) {
        ok = s.joints(i, k) == body(v, id) + 4 * i + k;
      }
    }
    if (!ok) fail('skin of $id differs from its version $v');
  }

  void checkLog(Table t) {
    final log = t.track.log, n = t.track.length;
    for (var i = 0; i < n; i++) {
      if (i > 0 && log[i] <= log[i - 1]) fail('log of ${t.component} unsorted');
      if (t.version(log[i]) != store.frame) fail('log id ${log[i]} is old');
    }
    var changed = 0;
    for (var id = 0; id < store.highWater; id++) {
      if (t.version(id) == store.frame) changed++;
    }
    if (changed != n) fail('log of ${t.component} has $n of $changed ids');
  }
}

/// A reader isolate. Mode 0 releases each slot at once. Mode 1 holds some
/// slots until a later event and others until the next slot arrives.
void readerMain((StoreDescriptor, SendPort, int) args) {
  final (descriptor, out, mode) = args;
  final store = FrameReader.attach(shapesSchema, descriptor);
  final check = Checker(store, ShapesTables(store));
  var unbound = 0;
  store
    ..onClose = () {
      out.send([check.frames, check.entities, unbound, check.error]);
    }
    ..listen((frame) {
      check.frame(frame);
      if (mode == 0 || frame % 3 == 0) {
        store.release();
        try {
          check.w.body.speed(0);
          check.fail('a read after release did not throw');
        } on RangeError {
          unbound++;
        }
      } else if (frame % 3 == 1) {
        Timer.run(store.release);
      }
    });
  out.send('ready');
}

void main() {
  final frames =
      int.tryParse(Platform.environment['PRISMARINE_ECS_FRAMES'] ?? '') ?? 3000;

  test('one writer and two readers agree on every frame', () async {
    final writer = FrameWriter.create(
      shapesSchema,
      capacity: capacity,
      pools: pools,
      checked: true,
    );
    final w = ShapesTables(writer);
    final bodies = Query(writer, all: [w.body]);
    final reports = ReceivePort();
    final events = StreamIterator(reports);
    for (var mode = 0; mode < 2; mode++) {
      await Isolate.spawn(readerMain, (
        writer.describe(),
        reports.sendPort,
        mode,
      ));
    }
    for (var i = 0; i < 2; i++) {
      expect(await events.moveNext(), isTrue);
      expect(events.current, 'ready');
    }
    for (
      var i = 0;
      i < 100 && writer.describeHolds().split(',').length < 2;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(writer.describeHolds(), 'reader 0: , reader 1: ');
    for (var f = 1; f <= frames; f++) {
      while (!writer.begin(f)) {
        final free = await writer.waitForSlot(const Duration(seconds: 10));
        expect(free, isTrue, reason: 'frame $f: ${writer.describeHolds()}');
      }
      step(writer, w, bodies, f);
      writer.publish();
      if (f % 4 != 0) await Future<void>.delayed(Duration.zero);
    }
    await writer.close(timeout: const Duration(seconds: 30));
    final got = <List<Object?>>[];
    for (var i = 0; i < 2; i++) {
      expect(await events.moveNext(), isTrue);
      got.add(events.current as List<Object?>);
    }
    await events.cancel();
    print(
      'frames $frames, waits ${writer.slotWaits}, '
      'readers ${[for (final r in got) '${r[0]} frames ${r[1]} entities ${r[2]} unbound']}',
    );
    for (final r in got) {
      expect(r[3], isNull);
      expect(r[0], frames);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
