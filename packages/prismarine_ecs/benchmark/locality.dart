// Times the reads of the store by chunk and by id over 16,384 entities with a
// Body and a Tag, a tenth of them with a Clock. It counts the bytes that
// begin copies forward with 1 %, 10 % and 30 % of the entities changed in
// each frame. A reader on the same isolate reads the changed entities of each
// published frame. Compile it with dart compile exe for the numbers of an AOT
// build.
import 'dart:math';
import 'dart:typed_data';

import 'package:prismarine_ecs/prismarine_ecs.dart';

import '../test/gen/shapes.g.dart';

const n = 16384;
const frames = 200;

/// The shares of the entities changed in each frame, in percent.
const shares = [1, 10, 30];

var sink = 0.0;

/// Returns the best of 3 runs of [run], each the nanoseconds per unit that
/// it returns as (nanoseconds, units).
double best((int, int) Function() run) {
  var b = double.infinity;
  for (var i = 0; i < 3; i++) {
    final (ns, units) = run();
    final per = ns / units;
    if (per < b) b = per;
  }
  return b;
}

String f2(double v) => v.toStringAsFixed(2);

int _ns(Stopwatch w) => w.elapsedTicks * 1000000000 ~/ w.frequency;

Future<void> main() async {
  final store = FrameWriter.create(
    shapesSchema,
    capacity: n,
    pools: {'Skin.joints': 16, 'Skin.weights': 16},
  );
  final w = ShapesTables(store);
  final body = w.body, tag = w.tag, clock = w.clock;
  var frame = 1;
  store.begin(frame);
  for (var i = 0; i < n; i++) {
    final id = store.spawn();
    body.add(id);
    tag.add(id);
    body.setSpeed(id, id.toDouble());
    tag.setKind(id, id & 0xFFFF);
    if (id % 10 == 0) {
      clock.add(id);
      clock.setTime(id, id / 3);
    }
  }
  store.publish();
  final rand = Random(3);
  final changes = [
    for (final share in shares)
      [
        for (var f = 0; f < frames; f++)
          Int32List.fromList([
            for (var i = 0; i < n * share ~/ 100; i++) rand.nextInt(n),
          ]),
      ],
  ];
  final order = Int32List.fromList(
    [for (var i = 0; i < n; i++) i]..shuffle(rand),
  );
  final all = Query(store, all: [body]);
  final reader = FrameReader.attach(shapesSchema, store.describe());
  final rt = ShapesTables(reader);
  final rb = rt.body, rg = rt.tag, rc = rt.clock;
  final changed = Query(reader, all: [rb, rg], changed: rb);
  var held = 0;
  reader.listen((f) => held = f);
  await Future<void>.delayed(const Duration(milliseconds: 5));
  final watch = Stopwatch();
  print('ns per entity, $n entities, a tenth with a Clock, best of 3 runs');
  print('slot bytes ${store.layout.size}');

  var copied = 0, copyNs = 0, begins = 0;

  /// Writes [frames] frames that change the entities of [c] and returns the
  /// time of the reads on the reader. [mode] 0 reads by chunk, 1 by id and 2
  /// by the log.
  Future<(int, int)> reads(int c, int mode) async {
    var ns = 0, units = 0;
    for (var f = 0; f < frames; f++) {
      watch
        ..reset()
        ..start();
      while (!store.begin(++frame)) {
        await store.waitForSlot(const Duration(seconds: 5));
      }
      watch.stop();
      copyNs += _ns(watch);
      copied += store.copiedBytes;
      begins++;
      final ids = changes[c][f];
      for (var i = 0; i < ids.length; i++) {
        body.setSpeed(ids[i], frame + i.toDouble());
      }
      store.publish();
      for (var i = 0; i < 1000 && held != frame; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      watch
        ..reset()
        ..start();
      var s = 0.0;
      if (mode == 0) {
        for (
          var k = changed.firstChunk(since: frame - 1);
          k >= 0;
          k = changed.nextChunk()
        ) {
          rb.view(k);
          rg.view(k);
          final timed = rc.view(k);
          for (var r = changed.firstRow(); r >= 0; r = changed.nextRow()) {
            s += rb.speedAt(r) + rb.worldAt(r, 12) + rg.kindAt(r);
            if (timed) s += rc.timeAt(r);
            units++;
          }
        }
      } else if (mode == 1) {
        for (
          var id = changed.first(since: frame - 1);
          id >= 0;
          id = changed.next()
        ) {
          s += rb.speed(id) + rb.world(id, 12) + rg.kind(id);
          if (rc.has(id)) s += rc.time(id);
          units++;
        }
      } else {
        final t = rb.track;
        for (var i = 0; i < t.length; i++) {
          final id = t.log[i];
          s += rb.speed(id) + rb.world(id, 12) + rg.kind(id);
          if (rc.has(id)) s += rc.time(id);
          units++;
        }
      }
      watch.stop();
      sink += s;
      ns += _ns(watch);
      reader.release();
    }
    return (ns, units);
  }

  Future<double> best3(int c, int mode) async {
    var b = double.infinity;
    for (var i = 0; i < 3; i++) {
      final (ns, units) = await reads(c, mode);
      if (ns / units < b) b = ns / units;
    }
    return b;
  }

  for (var c = 0; c < shares.length; c++) {
    final share = '${shares[c]} %';
    copied = copyNs = begins = 0;
    final byChunk = await best3(c, 0);
    final byId = await best3(c, 1);
    final byLog = await best3(c, 2);
    print(
      'changed $share: read of the changed by chunk ${f2(byChunk)}, '
      'by id ${f2(byId)}, by the log ${f2(byLog)}; '
      '${changes[c][0].length} written a frame',
    );
    print(
      'changed $share: copied ${copied ~/ begins} bytes a frame, '
      'begin ${f2(copyNs / begins / 1000)} us',
    );
  }

  store.begin(++frame);
  final sweepChunk = best(() {
    watch
      ..reset()
      ..start();
    var units = 0;
    for (var round = 0; round < 50; round++) {
      var s = 0.0;
      for (var k = all.firstChunk(); k >= 0; k = all.nextChunk()) {
        body.view(k);
        final f32 = body.rawF32, b = body.speedBase, rows = all.rows;
        for (var r = 0; r < rows; r++) {
          s += f32[b + r];
        }
        units += rows;
      }
      sink += s;
    }
    watch.stop();
    return (_ns(watch), units);
  });
  final sweepAt = best(() {
    watch
      ..reset()
      ..start();
    var units = 0;
    for (var round = 0; round < 50; round++) {
      var s = 0.0;
      for (var k = all.firstChunk(); k >= 0; k = all.nextChunk()) {
        body.view(k);
        for (var r = all.firstRow(); r >= 0; r = all.nextRow()) {
          s += body.speedAt(r);
        }
        units += all.rows;
      }
      sink += s;
    }
    watch.stop();
    return (_ns(watch), units);
  });
  final sweepId = best(() {
    watch
      ..reset()
      ..start();
    for (var round = 0; round < 50; round++) {
      var s = 0.0;
      for (var id = 0; id < n; id++) {
        s += body.speed(id);
      }
      sink += s;
    }
    watch.stop();
    return (_ns(watch), 50 * n);
  });
  print(
    'sweep of one field: by chunk ${f2(sweepChunk)}, '
    'by chunk and row ${f2(sweepAt)}, by id ${f2(sweepId)}',
  );
  final random = best(() {
    watch
      ..reset()
      ..start();
    for (var round = 0; round < 50; round++) {
      var s = 0.0;
      for (var i = 0; i < n; i++) {
        final id = order[i];
        s += body.speed(id) + tag.kind(id);
      }
      sink += s;
    }
    watch.stop();
    return (_ns(watch), 50 * n);
  });
  print('random access by id, two components: ${f2(random)}');
  store.publish();
  print('sink $sink');
  reader.close();
  await store.close();
}
