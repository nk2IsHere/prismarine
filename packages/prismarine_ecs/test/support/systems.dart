import 'package:prismarine_ecs/prismarine_ecs.dart';

import '../gen/shapes.g.dart';

/// Moves each body by a speed that depends on its id and the frame, and
/// writes its world matrix from the speed.
final class Spin extends ChunkSystem {
  Spin(this.t)
    : super('spin', Query(t.body.store, all: [t.body]), writes: [t.body]);

  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final b = t.body..view(chunk);
    final f = t.body.store.frame;
    for (var r = from; r < to; r++) {
      final id = b.idAt(r);
      if ((id + f) % 3 == 0) continue;
      final s = b.speedAt(r) * 0.75 + id * 0.001 + f;
      b.setSpeedAt(r, s);
      for (var k = 0; k < 16; k++) {
        b.setWorldAt(r, k, s * (k + 1) - b.massAt(r));
      }
    }
  }
}

/// Writes the joints of each skin from its id, the frame and its body's
/// speed, which [Spin] wrote before it in the same stage.
final class Pose extends ChunkSystem {
  Pose(this.t)
    : super(
        'pose',
        Query(t.body.store, all: [t.skin, t.body]),
        writes: [t.skin],
      );

  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final s = t.skin..view(chunk);
    final b = t.body..view(chunk);
    final f = t.body.store.frame;
    for (var r = from; r < to; r++) {
      if ((s.idAt(r) + f) % 4 == 0) continue;
      final speed = b.speedAt(r);
      final n = s.jointsLengthAt(r);
      for (var i = 0; i < n; i++) {
        for (var k = 0; k < 4; k++) {
          s.setJointsAt(r, i, k, speed * 0.5 + i * k + f);
        }
      }
    }
  }
}

/// Counts in each tag the speed of the body of the entity before it, which
/// is another entity, in the rows whose body changed since its last run.
final class Follow extends ChunkSystem {
  Follow(this.t)
    : super(
        'follow',
        Query(t.body.store, all: [t.tag, t.body], changed: t.body),
        writes: [t.tag],
        readsOthers: [t.body],
      );

  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final g = t.tag..view(chunk);
    final b = t.body..view(chunk);
    for (var r = from; r < to; r++) {
      if (b.versionAt(r) <= since) continue;
      final other = g.idAt(r) - 1;
      final v = other >= 0 && t.body.has(other) ? t.body.speed(other) : 0.0;
      g.setCountAt(r, v.toInt() & 0xFFFF);
      g.setShownAt(r, v.toInt().isOdd);
    }
  }
}

/// The systems of the tests, made the same way on every isolate.
List<ChunkSystem> shapeSystems(FrameStore store, Object? context) {
  final t = ShapesTables(store);
  return [Spin(t), Pose(t), Follow(t)];
}
