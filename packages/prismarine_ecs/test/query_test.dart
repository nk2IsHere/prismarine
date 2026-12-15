import 'dart:math';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

List<int> walk(Query q, {int since = 0}) => [
  for (var id = q.first(since: since); id >= 0; id = q.next()) id,
];

/// The ids that a query visits in its order, through the chunks of each
/// archetype, then the entities that lost [changed] by ascending id.
List<int> inOrder(
  FrameStore store,
  List<Table> all,
  List<Table> none,
  Table? changed,
  int since,
) {
  if (changed != null && since >= store.frame) return [];
  final out = <int>[];
  for (var a = 1; a < store.archetypes; a++) {
    if (!all.every((t) => store.archetypeHas(a, t.component)) ||
        none.any((t) => store.archetypeHas(a, t.component)) ||
        changed != null && !store.archetypeHas(a, changed.component)) {
      continue;
    }
    for (var k = store.firstChunk(a); k >= 0; k = store.nextChunk(k)) {
      for (var r = 0; r < store.rowsOf(k); r++) {
        final id = store.idAt(k, r);
        if (changed == null || changed.version(id) > since) out.add(id);
      }
    }
  }
  if (changed != null && !all.contains(changed)) {
    for (var id = 0; id < store.highWater; id++) {
      if (!changed.has(id) &&
          changed.version(id) > since &&
          all.every((t) => t.has(id)) &&
          !none.any((t) => t.has(id))) {
        out.add(id);
      }
    }
  }
  return out;
}

final class Slow extends System {
  Slow(this.w, this.seen)
    : moving = Query(w.body.store, all: [w.body]),
      super('slow');

  final ShapesTables w;
  final Query moving;
  final List<int> seen;

  @override
  void run(int since) {
    seen.add(since);
    for (var id = moving.first(); id >= 0; id = moving.next()) {
      w.body.setSpeed(id, w.body.speed(id) * 0.5);
    }
  }
}

final class Changes extends System {
  Changes(this.w, this.counts)
    : changed = Query(w.body.store, all: [w.body], changed: w.body),
      super('changes');

  final ShapesTables w;
  final Query changed;
  final List<int> counts;

  @override
  void run(int since) => counts.add(changed.count(since: since));
}

void main() {
  test('queries visit the ids of a walk of every id, in archetype order', () {
    final rand = Random(11);
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 300,
      pools: {'Skin.joints': 8, 'Skin.weights': 8},
    );
    final w = ShapesTables(store);
    final tables = [w.body, w.tag, w.skin, w.hidden];
    final queries = <(Query, List<Table>, List<Table>, Table?)>[];
    for (var i = 0; i < 12; i++) {
      final all = [
        for (final t in tables)
          if (rand.nextInt(3) == 0) t,
      ];
      final none = [
        for (final t in tables)
          if (!all.contains(t) && rand.nextInt(4) == 0) t,
      ];
      final changed = rand.nextBool() ? tables[rand.nextInt(4)] : null;
      queries.add((
        Query(store, all: all, none: none, changed: changed),
        all,
        none,
        changed,
      ));
    }
    for (var frame = 1; frame <= 60; frame++) {
      store.begin(frame);
      for (var op = 0; op < 40; op++) {
        final id = rand.nextInt(300);
        final t = tables[rand.nextInt(4)];
        if (!store.isAlive(id)) {
          if (store.highWater < 300 && rand.nextInt(3) == 0) store.spawn();
          continue;
        }
        switch (rand.nextInt(6)) {
          case 0:
            t.add(id);
          case 1:
            t.remove(id);
          case 2:
            if (rand.nextInt(4) == 0) store.despawn(id);
          default:
            if (t.has(id)) t.touch(id);
        }
      }
      for (final (q, all, none, changed) in queries) {
        for (final since in [0, frame - 1, frame - 3, frame]) {
          final want = [
            for (var id = 0; id < store.highWater; id++)
              if ((changed == null
                      ? store.isAlive(id)
                      : changed.version(id) > since) &&
                  all.every((t) => t.has(id)) &&
                  !none.any((t) => t.has(id)))
                id,
          ];
          final got = walk(q, since: since);
          expect(
            got,
            inOrder(store, all, none, changed, since),
            reason: 'frame $frame since $since',
          );
          expect(
            got.toList()..sort(),
            want,
            reason: 'frame $frame since $since',
          );
        }
      }
      store.publish();
    }
    return store.close();
  });

  test(
    'a schedule runs its systems in order with the frame of their last run',
    () {
      final store = FrameWriter.create(
        shapesSchema,
        capacity: 16,
        pools: {'Skin.joints': 8, 'Skin.weights': 8},
      );
      final w = ShapesTables(store);
      final seen = <int>[], counts = <int>[];
      final schedule = Schedule(store, [Slow(w, seen), Changes(w, counts)]);
      store.begin(1);
      for (var i = 0; i < 4; i++) {
        final id = store.spawn();
        w.body.add(id);
        w.body.setSpeed(id, 8);
      }
      schedule.run();
      store.publish();
      store.begin(2);
      w.body.setSpeed(2, 0);
      schedule.run();
      store.publish();
      store.begin(5);
      schedule.run();
      expect(seen, [0, 1, 2]);
      expect(counts, [4, 4, 3]);
      expect(w.body.speed(0), 1);
      expect(schedule.micros, hasLength(2));
      store.publish();
      expect(schedule.run, throwsStateError);
      return store.close();
    },
  );
}
