import 'dart:async';
import 'dart:isolate';

import 'package:prismarine_ecs/prismarine_ecs.dart';

import 'particles.g.dart';

/// Moves every particle that is not frozen by its velocity.
final class Move extends System {
  Move(this.t)
    : moving = Query(t.motion.store, all: [t.motion], none: [t.frozen]),
      super('move');

  final ParticlesTables t;
  final Query moving;

  @override
  void run(int since) {
    for (var id = moving.first(); id >= 0; id = moving.next()) {
      final m = t.motion.ref(id);
      m.x += m.vx;
    }
  }
}

/// Prints the particles that moved in each frame, on its own isolate.
void reader((StoreDescriptor, SendPort) args) {
  final store = FrameReader.attach(particlesSchema, args.$1);
  final t = ParticlesTables(store);
  final moved = Query(store, all: [t.motion], changed: t.motion);
  store
    ..onClose = (() => args.$2.send(null))
    ..listen((frame) {
      final xs = [
        for (var id = moved.first(since: frame - 1); id >= 0; id = moved.next())
          t.motion.x(id),
      ];
      print('frame $frame moved $xs');
      store.release();
    });
}

Future<void> main() async {
  final store = FrameWriter.create(particlesSchema, capacity: 64);
  final t = ParticlesTables(store);
  final schedule = Schedule(store, [Move(t)]);
  final done = ReceivePort();
  await Isolate.spawn(reader, (store.describe(), done.sendPort));
  await Future<void>.delayed(const Duration(milliseconds: 100));
  for (var frame = 1; frame <= 3; frame++) {
    while (!store.begin(frame)) {
      await store.waitForSlot(const Duration(seconds: 1));
    }
    if (frame == 1) {
      for (var i = 0; i < 3; i++) {
        final id = store.spawn();
        t.motion.add(id);
        t.motion.ref(id).vx = i.toDouble();
      }
      t.frozen.add(2);
    }
    schedule.run();
    store.publish();
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  await store.close();
  await done.first;
}
