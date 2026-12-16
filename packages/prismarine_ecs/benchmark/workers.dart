// Times a stage of two chunk systems over 4,096 and over 256 agents with
// skeletons of 32 to 64 joints, on this isolate alone and on 1, 2, 4 and 8
// workers. The
// first system samples each agent's clip from an asset table into its local
// pose and the second composes the world pose by the skeleton's parents.
// Every frame changes every pose. It also times the round trip of an empty
// stage and checks that every run gives the bytes of the run on one isolate.
// Compile it with dart compile exe for the numbers of an AOT build. The
// first argument sets the counts of workers, such as 1,2,4,8, and the
// second the counts of agents, such as 4096,256.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';

import 'agents.g.dart';

const clipCount = 64;
const skeletonCount = 16;
const keysPerJoint = 30;
const warmFrames = 20;
const frames = 200;

/// Samples each agent's clip at its time into its local pose.
final class Sample extends ChunkSystem {
  Sample(this.t, AssetTable clips)
    : _keys = clips.u32(clips.field('keys')),
      _offsets = clips.offsets(clips.field('data')),
      _data = clips.f32(clips.field('data')),
      super(
        'sample',
        Query(t.agent.store, all: [t.agent, t.local]),
        writes: [t.local],
      );

  final AgentsTables t;
  final Uint32List _keys;
  final Uint32List _offsets;
  final Float32List _data;

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final a = t.agent..view(chunk);
    final l = t.local..view(chunk);
    final f = t.agent.store.frame;
    final data = _data;
    for (var r = from; r < to; r++) {
      final clip = a.clipAt(r);
      final nk = _keys[clip];
      final time = (a.phaseAt(r) + f * a.speedAt(r)) % nk;
      final k0 = time.floor() % nk, k1 = (k0 + 1) % nk;
      final w = time - time.floor();
      final base = _offsets[clip];
      final n = l.jointsLengthAt(r);
      for (var j = 0; j < n; j++) {
        final p = base + (j * nk + k0) * 7, q = base + (j * nk + k1) * 7;
        var sign = 1.0;
        if (data[p] * data[q] +
                data[p + 1] * data[q + 1] +
                data[p + 2] * data[q + 2] +
                data[p + 3] * data[q + 3] <
            0) {
          sign = -1.0;
        }
        final x = data[p] * (1 - w) + sign * data[q] * w;
        final y = data[p + 1] * (1 - w) + sign * data[q + 1] * w;
        final z = data[p + 2] * (1 - w) + sign * data[q + 2] * w;
        final s = data[p + 3] * (1 - w) + sign * data[q + 3] * w;
        final inv = 1 / sqrt(x * x + y * y + z * z + s * s);
        l
          ..setJointsAt(r, j, 0, x * inv)
          ..setJointsAt(r, j, 1, y * inv)
          ..setJointsAt(r, j, 2, z * inv)
          ..setJointsAt(r, j, 3, s * inv);
        for (var k = 4; k < 7; k++) {
          l.setJointsAt(r, j, k, data[p + k] * (1 - w) + data[q + k] * w);
        }
      }
    }
  }
}

/// Composes each agent's world pose from its local pose and the parents of
/// its skeleton.
final class Compose extends ChunkSystem {
  Compose(this.t, AssetTable skeletons)
    : _parentsAt = skeletons.offsets(skeletons.field('parents')),
      _parents = skeletons.i32(skeletons.field('parents')),
      super(
        'compose',
        Query(t.agent.store, all: [t.agent, t.local, t.world]),
        writes: [t.world],
      );

  final AgentsTables t;
  final Uint32List _parentsAt;
  final Int32List _parents;
  final _m = Float64List(12);

  @override
  void runChunk(int chunk, int from, int to, int since) {
    final a = t.agent..view(chunk);
    final l = t.local..view(chunk);
    final o = t.world..view(chunk);
    final m = _m;
    for (var r = from; r < to; r++) {
      final first = _parentsAt[a.skeletonAt(r)];
      final n = l.jointsLengthAt(r);
      for (var j = 0; j < n; j++) {
        final x = l.jointsAt(r, j, 0), y = l.jointsAt(r, j, 1);
        final z = l.jointsAt(r, j, 2), s = l.jointsAt(r, j, 3);
        m[0] = 1 - 2 * (y * y + z * z);
        m[1] = 2 * (x * y - z * s);
        m[2] = 2 * (x * z + y * s);
        m[3] = l.jointsAt(r, j, 4);
        m[4] = 2 * (x * y + z * s);
        m[5] = 1 - 2 * (x * x + z * z);
        m[6] = 2 * (y * z - x * s);
        m[7] = l.jointsAt(r, j, 5);
        m[8] = 2 * (x * z - y * s);
        m[9] = 2 * (y * z + x * s);
        m[10] = 1 - 2 * (x * x + y * y);
        m[11] = l.jointsAt(r, j, 6);
        final p = _parents[first + j];
        if (p < 0) {
          for (var k = 0; k < 12; k++) {
            o.setJointsAt(r, j, k, m[k]);
          }
          continue;
        }
        for (var row = 0; row < 3; row++) {
          final a0 = o.jointsAt(r, p, row * 4);
          final a1 = o.jointsAt(r, p, row * 4 + 1);
          final a2 = o.jointsAt(r, p, row * 4 + 2);
          for (var c = 0; c < 4; c++) {
            var v = a0 * m[c] + a1 * m[4 + c] + a2 * m[8 + c];
            if (c == 3) v += o.jointsAt(r, p, row * 4 + 3);
            o.setJointsAt(r, j, row * 4 + c, v);
          }
        }
      }
    }
  }
}

/// Visits the chunks of the markers and does nothing.
final class Noop extends ChunkSystem {
  Noop(AgentsTables t) : super('noop', Query(t.agent.store, all: [t.marker]));

  @override
  void runChunk(int chunk, int from, int to, int since) {}
}

/// The systems of the benchmark over [store]. [context] holds the
/// descriptors of the clips and the skeletons.
List<ChunkSystem> setup(FrameStore store, Object? context) {
  final (clips, skeletons) = context! as (AssetDescriptor, AssetDescriptor);
  final t = AgentsTables(store);
  return [
    Sample(t, AssetTable.attach(clips)),
    Compose(t, AssetTable.attach(skeletons)),
    Noop(t),
  ];
}

/// Returns the skeletons with the parent of each joint, which comes before
/// it. Writes the joint count of each skeleton into [joints].
AssetTable makeSkeletons(Random rand, Uint32List joints) {
  var total = 0;
  for (var s = 0; s < skeletonCount; s++) {
    joints[s] = 32 + rand.nextInt(33);
    total += joints[s];
  }
  final t = AssetTable.create(
    'skeletons',
    rows: skeletonCount,
    fields: const [FieldDef('parents', FieldType.i32, pool: true)],
    pools: {'parents': total},
  );
  final parents = t.i32(0);
  for (var s = 0; s < skeletonCount; s++) {
    final first = t.place(0, s, joints[s]);
    for (var j = 0; j < joints[s]; j++) {
      parents[first + j] = j == 0 ? -1 : rand.nextInt(j);
    }
  }
  return t;
}

/// Returns the clips with their keys per joint and a rotation and a
/// translation per joint and key. Clip c plays on skeleton c % 16.
AssetTable makeClips(Random rand, Uint32List joints) {
  var total = 0;
  for (var c = 0; c < clipCount; c++) {
    total += joints[c % skeletonCount] * keysPerJoint;
  }
  final t = AssetTable.create(
    'clips',
    rows: clipCount,
    fields: const [
      FieldDef('keys', FieldType.u32),
      FieldDef('data', FieldType.f32, count: 7, pool: true),
    ],
    pools: {'data': total},
  );
  final keys = t.u32(0), data = t.f32(1);
  for (var c = 0; c < clipCount; c++) {
    keys[c] = keysPerJoint;
    final n = joints[c % skeletonCount] * keysPerJoint;
    final first = t.place(1, c, n);
    for (var i = 0; i < n; i++) {
      final q = [for (var k = 0; k < 4; k++) rand.nextDouble() * 2 - 1];
      final len = sqrt(q.fold(0.0, (s, v) => s + v * v));
      for (var k = 0; k < 4; k++) {
        data[first + i * 7 + k] = q[k] / len;
      }
      for (var k = 4; k < 7; k++) {
        data[first + i * 7 + k] = rand.nextDouble() * 0.2;
      }
    }
  }
  return t;
}

/// One run of the benchmark on [workers] workers, 0 for none.
final class Run {
  Run(this.workers);

  final int workers;
  final times = <int>[];
  final hashes = <int>[];
  final trips = <String, List<int>>{};
  int stages = 0;
}

int _ns(Stopwatch w) => w.elapsedTicks * 1000000000 ~/ w.frequency;

/// Returns a 64-bit hash of the words of [w].
int hashOf(Int64List w) {
  var h = 0x84222325;
  for (var i = 0; i < w.length; i++) {
    h = (h ^ w[i]) * 0x100000001b3;
  }
  return h;
}

Future<Run> run(
  int workers,
  int agents,
  Object context,
  Uint32List joints,
) async {
  final store = FrameWriter.create(
    agentsSchema,
    capacity: agents,
    pools: {'Local.joints': agents * 64, 'World.joints': agents * 64},
  );
  final pool = workers == 0
      ? null
      : await WorkerPool.spawn(
          store,
          workers: workers,
          setup: setup,
          context: context,
        );
  final systems = pool?.systems ?? setup(store, context);
  final work = Schedule(store, systems.sublist(0, 2), pool: pool);
  final empty = Schedule(store, systems.sublist(2), pool: pool);
  final t = AgentsTables(store);
  final rand = Random(11);
  store.begin(1);
  for (var i = 0; i < agents; i++) {
    final id = store.spawn();
    t.agent.add(id);
    t.local.add(id);
    t.world.add(id);
    t.marker.add(id);
    final clip = rand.nextInt(clipCount);
    t.agent
      ..setClip(id, clip)
      ..setSkeleton(id, clip % skeletonCount)
      ..setPhase(id, rand.nextDouble() * keysPerJoint)
      ..setSpeed(id, 0.5 + rand.nextDouble());
    t.local.resizeJoints(id, joints[clip % skeletonCount]);
    t.world.resizeJoints(id, joints[clip % skeletonCount]);
  }
  store.publish();
  final r = Run(workers);
  final watch = Stopwatch()..start();
  for (var f = 2; f < 2 + warmFrames + frames; f++) {
    store.begin(f);
    watch.reset();
    work.run();
    final ns = _ns(watch);
    if (f >= 2 + warmFrames) r.times.add(ns);
    if (f % 50 == 0) r.hashes.add(hashOf(t.world.rawI64));
    store.publish();
  }
  var f = 2 + warmFrames + frames;
  void trips(String key, int count, Duration gap) {
    final list = r.trips[key] = [];
    store.begin(f++);
    for (var i = 0; i < count; i++) {
      if (gap > Duration.zero) sleep(gap);
      watch.reset();
      empty.run();
      list.add(_ns(watch));
    }
    store.publish();
  }

  trips('back to back', 400, Duration.zero);
  trips('after 1 ms', 100, const Duration(milliseconds: 1));
  trips('after 200 ms', 8, const Duration(milliseconds: 200));
  r.stages = pool?.stages ?? 0;
  await store.close();
  return r;
}

int pct(List<int> xs, int p) {
  final s = [...xs]..sort();
  return s[(s.length - 1) * p ~/ 100];
}

String ms(int ns) => (ns / 1e6).toStringAsFixed(2);
String us(int ns) => (ns / 1e3).toStringAsFixed(1);

Future<void> main(List<String> args) async {
  final counts = args.isEmpty
      ? const [1, 2, 4, 8]
      : [for (final s in args.first.split(',')) int.parse(s)];
  final rand = Random(7);
  final joints = Uint32List(skeletonCount);
  final skeletons = makeSkeletons(rand, joints);
  final clips = makeClips(rand, joints);
  final context = (clips.describe(), skeletons.describe());
  final sizes = args.length < 2
      ? const [4096, 256]
      : [for (final s in args[1].split(',')) int.parse(s)];
  for (final agents in sizes) {
    var poseJoints = 0;
    final pick = Random(11);
    for (var i = 0; i < agents; i++) {
      final clip = pick.nextInt(clipCount);
      pick
        ..nextDouble()
        ..nextDouble();
      poseJoints += joints[clip % skeletonCount];
    }
    stdout.writeln(
      '$agents agents, $poseJoints joints, ${Platform.numberOfProcessors} '
      'processors, $frames frames after $warmFrames',
    );
    final serial = await run(0, agents, context, joints);
    final base = pct(serial.times, 50);
    stdout.writeln(
      'workers  p50 ms  p90 ms  speed-up  same bytes  '
      'empty stage p50/p90 us: back to back, after 1 ms, after 200 ms',
    );
    final runs = [
      serial,
      for (final n in counts) await run(n, agents, context, joints),
    ];
    for (final r in runs) {
      final same =
          r.hashes.length == serial.hashes.length &&
          [
            for (var i = 0; i < r.hashes.length; i++)
              r.hashes[i] == serial.hashes[i],
          ].every((x) => x);
      final trips = [
        for (final e in r.trips.entries)
          '${us(pct(e.value, 50))}/${us(pct(e.value, 90))}',
      ].join(', ');
      stdout.writeln(
        '${r.workers.toString().padLeft(7)}  '
        '${ms(pct(r.times, 50)).padLeft(6)}  '
        '${ms(pct(r.times, 90)).padLeft(6)}  '
        '${(base / pct(r.times, 50)).toStringAsFixed(2).padLeft(8)}  '
        '${(same ? 'yes' : 'no').padLeft(10)}  $trips',
      );
    }
  }
  clips.close();
  skeletons.close();
}
