// Times the reads and writes of the generated tables against plain typed
// lists, in nanoseconds per access. Compile it with dart compile exe for the
// numbers of an AOT build.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:prismarine_ecs/prismarine_ecs.dart';

import '../test/gen/shapes.g.dart';

const n = 4096;
const rounds = 2000;

var sink = 0.0;

/// Runs [body] once per round and returns the best time per access of 5
/// runs, in nanoseconds. [perRound] is the number of accesses in one round.
double best(void Function(int round) body, {int perRound = n}) {
  var bestNs = double.infinity;
  final watch = Stopwatch();
  for (var run = 0; run < 5; run++) {
    watch
      ..reset()
      ..start();
    for (var r = 0; r < rounds; r++) {
      body(r);
    }
    watch.stop();
    final ns = watch.elapsedMicroseconds * 1000 / (rounds * perRound);
    if (ns < bestNs) bestNs = ns;
  }
  return bestNs;
}

void row(String what, double plain, double table, [double? ref]) {
  final r = ref == null ? '' : ', ref ${ref.toStringAsFixed(2)}';
  print(
    '${what.padRight(28)} plain ${plain.toStringAsFixed(2)}, '
    'table ${table.toStringAsFixed(2)}$r',
  );
}

Future<void> main() async {
  final store = FrameWriter.create(
    shapesSchema,
    capacity: n,
    pools: {'Skin.joints': 16, 'Skin.weights': 16},
  );
  final w = ShapesTables(store);
  store.begin(1);
  for (var i = 0; i < n; i++) {
    final id = store.spawn();
    w.body.add(id);
    w.tag.add(id);
    w.body.setSpeed(id, id.toDouble());
  }
  final heap = Float32List(n);
  final heapWorld = Float32List(16 * n);
  final heapBits = Uint32List(n >> 5);
  final native = malloc<Float>(n).asTypedList(n);
  for (var i = 0; i < n; i++) {
    heap[i] = i.toDouble();
    native[i] = i.toDouble();
  }
  final body = w.body, tag = w.tag;
  final out = Float32List(16);
  final all = Query(store, all: [w.body]);

  print('ns per access over $n entities, best of 5 runs of $rounds rounds');
  row(
    'f32 read',
    best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        s += heap[id];
      }
      sink += s;
    }),
    best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        s += body.speed(id);
      }
      sink += s;
    }),
    best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        s += body.ref(id).speed;
      }
      sink += s;
    }),
  );
  print(
    'f32 read, native list         '
    '${best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        s += native[id];
      }
      sink += s;
    }).toStringAsFixed(2)}',
  );
  row(
    'f32 write, same value',
    best((r) {
      for (var id = 0; id < n; id++) {
        heap[id] = id.toDouble();
      }
    }),
    best((r) {
      for (var id = 0; id < n; id++) {
        body.setSpeed(id, id.toDouble());
      }
    }),
    best((r) {
      for (var id = 0; id < n; id++) {
        body.ref(id).speed = id.toDouble();
      }
    }),
  );
  store.publish();
  var frame = 2;
  // Each round is a frame and each write changes its value and marks the
  // entity. The begin and publish of a round are not timed.
  final watch = Stopwatch();
  double changing(bool viaRef) {
    var bestNs = double.infinity;
    for (var run = 0; run < 5; run++) {
      watch.reset();
      for (var r = 0; r < rounds; r++) {
        store.begin(frame++);
        final v = frame.toDouble();
        watch.start();
        if (viaRef) {
          for (var id = 0; id < n; id++) {
            body.ref(id).speed = v + id;
          }
        } else {
          for (var id = 0; id < n; id++) {
            body.setSpeed(id, v + id);
          }
        }
        watch.stop();
        store.publish();
      }
      final ns = watch.elapsedMicroseconds * 1000 / (rounds * n);
      if (ns < bestNs) bestNs = ns;
    }
    return bestNs;
  }

  final plainChanging = best((r) {
    final v = r.toDouble();
    for (var id = 0; id < n; id++) {
      heap[id] = v + id;
    }
  });
  row('f32 write, new value', plainChanging, changing(false), changing(true));
  store.begin(frame++);
  row(
    'matrix read, 16 floats',
    best((_) {
      for (var id = 0; id < n; id++) {
        out.setRange(0, 16, heapWorld, id * 16);
      }
      sink += out[3];
    }),
    best((_) {
      for (var id = 0; id < n; id++) {
        body.readWorld(id, out);
      }
      sink += out[3];
    }),
  );
  row(
    'matrix element read',
    best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        for (var k = 0; k < 16; k++) {
          s += heapWorld[id * 16 + k];
        }
      }
      sink += s;
    }, perRound: 16 * n),
    best((_) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        for (var k = 0; k < 16; k++) {
          s += body.world(id, k);
        }
      }
      sink += s;
    }, perRound: 16 * n),
  );
  row(
    'bool read',
    best((_) {
      var c = 0;
      for (var id = 0; id < n; id++) {
        if ((heapBits[id >> 5] >> (id & 31)) & 1 != 0) c++;
      }
      sink += c;
    }),
    best((_) {
      var c = 0;
      for (var id = 0; id < n; id++) {
        if (tag.shown(id)) c++;
      }
      sink += c;
    }),
  );
  row(
    'bool write, same value',
    best((r) {
      for (var id = 0; id < n; id++) {
        heapBits[id >> 5] |= 1 << (id & 31);
      }
    }),
    best((r) {
      for (var id = 0; id < n; id++) {
        tag.setShown(id, false);
      }
    }),
  );
  row(
    'walk of all ids',
    best((_) {
      var s = 0;
      for (var id = 0; id < n; id++) {
        if (heap[id] >= 0) s += id;
      }
      sink += s;
    }),
    best((_) {
      var s = 0;
      for (var id = all.first(); id >= 0; id = all.next()) {
        s += id;
      }
      sink += s;
    }),
  );
  store.publish();
  print('sink $sink');
  await store.close();
}
