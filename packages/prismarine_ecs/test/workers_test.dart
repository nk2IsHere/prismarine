import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';
import 'support/systems.dart';

const _pools = {'Skin.joints': 40000, 'Skin.weights': 16};

/// A writer of [entities] entities over chunks of several archetypes, with
/// its schedule over [shapeSystems] on [workers] workers or none.
final class _World {
  _World(this.store, this.t, this.schedule, this.pool, this.entities);

  static Future<_World> make(int workers, int entities) async {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 4096,
      pools: _pools,
      checked: true,
    );
    final pool = workers == 0
        ? null
        : await WorkerPool.spawn(store, workers: workers, setup: shapeSystems);
    final systems = pool?.systems ?? shapeSystems(store, null);
    final t = ShapesTables(store);
    return _World(
      store,
      t,
      Schedule(store, systems, pool: pool),
      pool,
      entities,
    );
  }

  final FrameWriter store;
  final ShapesTables t;
  final Schedule schedule;
  final WorkerPool? pool;
  final int entities;

  /// Runs [frame] with the same writes on every world. Returns the bytes of
  /// the slot and the change logs before publish, as text.
  (Uint8List, String) frame(int frame) {
    store.begin(frame);
    final t = this.t;
    if (frame == 1) {
      for (var i = 0; i < entities; i++) {
        final id = store.spawn();
        t.body.add(id);
        t.body.setMass(id, i * 0.25);
        if (i % 3 != 0) t.tag.add(id);
        if (i % 2 == 0) {
          t.skin.add(id);
          t.skin.resizeJoints(id, 3 + i % 9);
        }
        if (i % 7 == 0) t.clock.add(id);
      }
    } else {
      // Structure and values that change between the frames.
      for (var id = frame; id < entities; id += 37) {
        if (t.clock.has(id)) {
          t.clock.remove(id);
        } else {
          t.clock.add(id);
        }
        t.body.setMass(id, frame * 1.5);
      }
    }
    schedule.run();
    final logs = [
      for (final table in <Table>[t.body, t.skin, t.tag])
        table.track.log.sublist(0, table.track.length).join(','),
    ].join(' | ');
    final bytes = Uint8List.fromList(t.body.rawU8);
    store.publish();
    return (bytes, logs);
  }
}

void main() {
  for (final entities in [3000, 200]) {
    test('chunk systems on workers give the bytes and logs of one isolate, '
        '$entities entities', () async {
      final serial = await _World.make(0, entities);
      final worlds = [
        for (final n in [1, 2, 4]) await _World.make(n, entities),
      ];
      for (var f = 1; f <= 6; f++) {
        final (bytes, logs) = serial.frame(f);
        for (final w in worlds) {
          final (b, l) = w.frame(f);
          final n = w.pool!.workers;
          expect(l, logs, reason: 'logs of frame $f on $n workers');
          expect(
            _firstDifference(b, bytes),
            -1,
            reason: 'bytes of frame $f on $n workers',
          );
          expect(w.store.copiedBytes, serial.store.copiedBytes);
        }
      }
      for (final w in worlds) {
        expect(w.pool!.stages, greaterThan(0));
        await w.store.close();
        expect(w.pool!.isClosed, isTrue);
      }
      await serial.store.close();
    });
  }

  test('a stage of few rows without bit fields splits at any row', () async {
    Future<(FrameWriter, Schedule, WorkerPool?)> make(int workers) async {
      final store = FrameWriter.create(
        shapesSchema,
        capacity: 4096,
        pools: _pools,
        checked: true,
      );
      final pool = workers == 0
          ? null
          : await WorkerPool.spawn(store, workers: workers, setup: _few);
      final systems = pool?.systems ?? _few(store, null);
      return (store, Schedule(store, systems, pool: pool), pool);
    }

    (Uint8List, String) frame(FrameWriter store, Schedule s, int f) {
      store.begin(f);
      final t = ShapesTables(store);
      if (f == 1) {
        for (var i = 0; i < 40; i++) {
          final id = store.spawn();
          t.body.add(id);
          t.body.setMass(id, i * 0.25);
        }
      }
      s.run();
      final log = t.body.track.log.sublist(0, t.body.track.length).join(',');
      final bytes = Uint8List.fromList(t.body.rawU8);
      store.publish();
      return (bytes, log);
    }

    final (serial, ss, _) = await make(0);
    final (store, s, pool) = await make(4);
    for (var f = 1; f <= 4; f++) {
      final (bytes, log) = frame(serial, ss, f);
      final (b, l) = frame(store, s, f);
      expect(l, log, reason: 'log of frame $f');
      expect(_firstDifference(b, bytes), -1, reason: 'bytes of frame $f');
    }
    expect(pool!.stages, 4);
    await store.close();
    await serial.close();
  });

  test('a schedule groups chunk systems into stages', () {
    final store = FrameWriter.create(shapesSchema, capacity: 64, pools: _pools);
    final t = ShapesTables(store);
    final plain = _Plain();
    final s = Schedule(store, [
      Spin(t),
      Pose(t),
      Follow(t),
      plain,
      _Echo(t),
      Spin(t),
    ]);
    expect(s.stageCount, 5);
    expect([for (var i = 0; i < 6; i++) s.stageOf(i)], [0, 0, 1, 2, 3, 4]);
    expect(s.runsOnWorkers(0), isFalse);
    store.begin(1);
    store.spawn();
    t.body.add(0);
    s.run();
    store.publish();
    expect(plain.runs, 1);
  });

  test('a stage refuses writes outside its chunks and declarations', () {
    final store = FrameWriter.create(shapesSchema, capacity: 64, pools: _pools);
    final t = ShapesTables(store);
    store.begin(1);
    for (var i = 0; i < 4; i++) {
      t.body.add(store.spawn());
    }
    t.tag.add(3);
    store.publish();
    store.begin(2);
    expect(
      () => _Bad(t, _Fault.foreign).run(0),
      throwsA(_message(contains('does not run over'))),
    );
    expect(
      () => _Bad(t, _Fault.undeclared).run(0),
      throwsA(_message(contains('lists in its writes'))),
    );
    expect(
      () => _Bad(t, _Fault.spawn).run(0),
      throwsA(_message(contains('no structural change'))),
    );
    expect(
      () => _Bad(t, _Fault.single).run(0),
      throwsA(_message(contains('single component'))),
    );
    // The store takes writes again after a refused stage.
    t.body.setSpeed(3, 2);
    store.publish();
  });

  test('a worker error fails its stage and the pool runs on', () async {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 4096,
      pools: _pools,
    );
    final pool = await WorkerPool.spawn(store, workers: 2, setup: _failing);
    final s = Schedule(store, pool.systems, pool: pool);
    final t = ShapesTables(store);
    store.begin(1);
    for (var i = 0; i < 2000; i++) {
      t.body.add(store.spawn());
    }
    t.body.setMass(1999, 13);
    expect(
      s.run,
      throwsA(_message(allOf(contains('Worker 1'), contains('unlucky')))),
    );
    store.publish();
    store.begin(2);
    t.body.setMass(1999, 0);
    s.run();
    store.publish();
    expect(pool.stages, 2);
    await store.close();
  });

  test('a store closed with its workers attached closes the pool', () async {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 4096,
      pools: _pools,
    );
    final pool = await WorkerPool.spawn(
      store,
      workers: 3,
      setup: shapeSystems,
      park: const Duration(milliseconds: 1),
    );
    final s = Schedule(store, pool.systems, pool: pool);
    final t = ShapesTables(store);
    store.begin(1);
    for (var i = 0; i < 2000; i++) {
      t.body.add(store.spawn());
    }
    s.run();
    store.publish();
    // The workers have left their condition variables for their event loops.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.begin(2);
    s.run();
    store.publish();
    final closing = store.close();
    expect(pool.isClosed, isTrue);
    await closing.timeout(const Duration(seconds: 5));
    expect(pool.close(), completes);
  });

  test('a store refuses to close during a stage', () async {
    final store = FrameWriter.create(
      shapesSchema,
      capacity: 4096,
      pools: _pools,
    );
    final pool = await WorkerPool.spawn(store, workers: 2, setup: _closing);
    final s = Schedule(store, pool.systems, pool: pool);
    final t = ShapesTables(store);
    store.begin(1);
    for (var i = 0; i < 2000; i++) {
      t.body.add(store.spawn());
    }
    expect(s.run, throwsA(_message(contains('closed during a stage'))));
    expect(pool.isClosed, isFalse);
    store.publish();
    await store.close();
    expect(pool.isClosed, isTrue);
  });

  test('a setup that fails on a worker fails the spawn', () async {
    final store = FrameWriter.create(shapesSchema, capacity: 64, pools: _pools);
    await expectLater(
      WorkerPool.spawn(store, workers: 2, setup: _setupFails),
      throwsA(_message(contains('failed in its setup'))),
    );
    await store.close();
  });

  test(
    'a pool over a reader runs read-only systems into an asset table',
    () async {
      final store = FrameWriter.create(
        shapesSchema,
        capacity: 4096,
        pools: _pools,
      );
      final t = ShapesTables(store);
      final out = AssetTable.create(
        'sums',
        rows: 4096,
        fields: const [FieldDef('sum', FieldType.f64)],
      );
      final reader = FrameReader.attach(shapesSchema, store.describe());
      final pool = await WorkerPool.spawn(
        reader,
        workers: 3,
        setup: _summing,
        context: out.describe(),
      );
      final s = Schedule(reader, pool.systems, pool: pool);
      reader.listen((frame) => s.run());
      store.begin(1);
      for (var i = 0; i < 3000; i++) {
        final id = store.spawn();
        t.body.add(id);
        t.body.setSpeed(id, i * 0.5);
      }
      store.publish();
      final sums = out.f64(out.field('sum'));
      expect(sums[2999], 2998.5);
      expect(sums[10], 9.5);
      expect(pool.stages, 1);
      reader.close();
      await store.close();
      out.close();
    },
  );

  test('an asset table reads the same on another isolate', () async {
    final table = AssetTable.create(
      'clips',
      rows: 3,
      fields: const [
        FieldDef('length', FieldType.f32),
        FieldDef('flags', FieldType.bit),
        FieldDef('keys', FieldType.f32, count: 4, pool: true),
      ],
      pools: {'keys': 10},
    );
    final length = table.f32(table.field('length'));
    final keys = table.field('keys');
    for (var row = 0; row < 3; row++) {
      length[row] = row + 0.5;
      table.setBit(table.field('flags'), row, row == 1);
      final first = table.place(keys, row, row + 1);
      for (var i = 0; i < 4 * (row + 1); i++) {
        table.f32(keys)[first + i] = row * 100.0 + i;
      }
    }
    final d = table.describe();
    final read = await Isolate.run(() {
      final t = AssetTable.attach(d);
      final k = t.field('keys');
      return [
        for (var row = 0; row < 3; row++)
          '${t.f32(0)[row]} ${t.bit(1, row)} ${t.lengths(k)[row]} '
              '${t.f32(k)[t.offsets(k)[row] + 3]}',
      ];
    });
    expect(read, ['0.5 false 1 3.0', '1.5 true 2 103.0', '2.5 false 3 203.0']);
    expect(() => table.u32(0), throwsArgumentError);
    table.close();
  });
}

int _firstDifference(Uint8List a, Uint8List b) {
  if (a.length != b.length) return 0;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return i;
  }
  return -1;
}

Matcher _message(Matcher m) =>
    isA<StateError>().having((e) => e.message, 'message', m);

final class _Plain extends System {
  _Plain() : super('plain');
  int runs = 0;

  @override
  void run(int since) => runs++;
}

/// Reads the speeds of other bodies and writes them, a stage of its own.
final class _Echo extends ChunkSystem {
  _Echo(this.t)
    : super(
        'echo',
        Query(t.body.store, all: [t.body]),
        writes: [t.body],
        readsOthers: [t.body],
      );
  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {}
}

enum _Fault { foreign, undeclared, spawn, single }

final class _Bad extends ChunkSystem {
  _Bad(this.t, this.fault)
    : super('bad', Query(t.body.store, all: [t.tag]), writes: [t.body]);
  final ShapesTables t;
  final _Fault fault;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    switch (fault) {
      case _Fault.foreign:
        t.body.setSpeed(0, 9);
      case _Fault.undeclared:
        t.tag.setCount(3, 9);
      case _Fault.spawn:
        (t.body.store as FrameWriter).spawn();
      case _Fault.single:
        t.sky.time = 9;
    }
  }
}

/// Fails on the worker that runs the entity of mass 13.
final class _Unlucky extends ChunkSystem {
  _Unlucky(this.t)
    : super('unlucky', Query(t.body.store, all: [t.body]), writes: [t.body]);
  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final b = t.body..view(chunk);
    for (var r = from; r < to; r++) {
      if (b.massAt(r) == 13) throw StateError('mass 13 is unlucky');
      b.setSpeedAt(r, r.toDouble());
    }
  }
}

List<ChunkSystem> _failing(FrameStore store, Object? context) => [
  _Unlucky(ShapesTables(store)),
];

/// Closes its store on the writer's isolate from within a stage.
final class _Closer extends ChunkSystem {
  _Closer(ShapesTables t) : super('closer', Query(t.body.store, all: [t.body]));

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final store = query.store;
    if (store is FrameWriter) unawaited(store.close());
  }
}

List<ChunkSystem> _closing(FrameStore store, Object? context) => [
  _Closer(ShapesTables(store)),
];

List<ChunkSystem> _setupFails(FrameStore store, Object? context) {
  if (store is! FrameWriter) throw StateError('no systems here');
  return shapeSystems(store, context);
}

/// Adds the speed of each body and of the body before it into an asset
/// table, one row per id.
final class _Sum extends ChunkSystem {
  _Sum(this.t, AssetTable out)
    : sums = out.f64(out.field('sum')),
      super('sum', Query(t.body.store, all: [t.body]), readsOthers: [t.body]);
  final ShapesTables t;
  final Float64List sums;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final b = t.body..view(chunk);
    for (var r = from; r < to; r++) {
      final id = b.idAt(r);
      sums[id] = b.speedAt(r) + (id > 0 ? t.body.speed(id - 1) : 0);
    }
  }
}

/// Moves each body as [Spin] does, on the workers from 8 rows on.
final class _FewSpin extends ChunkSystem {
  _FewSpin(this.t)
    : super(
        'few',
        Query(t.body.store, all: [t.body]),
        writes: [t.body],
        parallelRows: 8,
      );

  final ShapesTables t;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final b = t.body..view(chunk);
    final f = t.body.store.frame;
    for (var r = from; r < to; r++) {
      final s = b.speedAt(r) * 0.75 + b.idAt(r) * 0.001 + f;
      b.setSpeedAt(r, s);
      b.setWorldAt(r, 0, s - b.massAt(r));
    }
  }
}

List<ChunkSystem> _few(FrameStore store, Object? context) => [
  _FewSpin(ShapesTables(store)),
];

List<ChunkSystem> _summing(FrameStore store, Object? context) => [
  _Sum(ShapesTables(store), AssetTable.attach(context! as AssetDescriptor)),
];
