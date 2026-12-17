import 'dart:ffi';
import 'dart:isolate';

import 'package:prismarine_ecs/prismarine_ecs.dart';
import 'package:test/test.dart';

import 'gen/shapes.g.dart';

/// Lets the port messages of this isolate through.
Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  test('a writer left open does not keep its isolate alive', () async {
    final exits = ReceivePort();
    await Isolate.spawn(_openWriter, null, onExit: exits.sendPort);
    await exits.first.timeout(const Duration(seconds: 10));
    exits.close();
  });

  late FrameWriter writer;
  late ShapesTables w;

  setUp(() {
    writer = FrameWriter.create(
      shapesSchema,
      capacity: 32,
      pools: {'Skin.joints': 8, 'Skin.weights': 8},
      checked: true,
    );
    w = ShapesTables(writer);
  });

  test('a reader sees each published frame and its changes', () async {
    final reader = FrameReader.attach(shapesSchema, writer.describe());
    final r = ShapesTables(reader);
    final changed = Query(reader, changed: r.body);
    final seen = <String>[];
    reader.listen((frame) {
      final ids = [
        for (
          var id = changed.first(since: frame - 1);
          id >= 0;
          id = changed.next()
        )
          id,
      ];
      seen.add('$frame ${r.body.speed(0)} $ids');
      reader.release();
    });
    await settle();
    writer.begin(1);
    for (var i = 0; i < 3; i++) {
      w.body.add(writer.spawn());
    }
    w.body.setSpeed(0, 1.5);
    writer.publish();
    await settle();
    writer.begin(2);
    w.body.setSpeed(2, 4);
    writer.publish();
    await settle();
    expect(seen, ['1 1.5 [0, 1, 2]', '2 1.5 [2]']);
    expect(reader.highWater, 3);
    await writer.close();
    expect(() => r.body.speed(0), throwsRangeError);
  });

  test('a reader that attaches after frames without readers sees the changes '
      'of the slot it gets first', () async {
    writer.begin(1);
    for (var i = 0; i < 20; i++) {
      w.body.add(writer.spawn());
    }
    writer.publish();
    writer.begin(2);
    for (final id in [17, 2, 11, 5]) {
      w.body.setSpeed(id, id + 0.5);
    }
    writer.publish();
    final reader = FrameReader.attach(shapesSchema, writer.describe());
    final r = ShapesTables(reader);
    final changed = Query(reader, changed: r.body);
    final seen = <String>[];
    reader.listen((frame) {
      final ids = [
        for (
          var id = changed.first(since: frame - 1);
          id >= 0;
          id = changed.next()
        )
          id,
      ];
      seen.add('$frame $ids');
      reader.release();
    });
    await settle();
    writer.begin(3);
    for (final id in [9, 1]) {
      w.body.setSpeed(id, 2);
    }
    writer.publish();
    await settle();
    expect(seen, ['2 [2, 5, 11, 17]', '3 [1, 9]']);
    await writer.close();
  });

  test(
    'a released slot is unbound on the reader and poisoned on the writer',
    () async {
      final reader = FrameReader.attach(shapesSchema, writer.describe());
      final r = ShapesTables(reader);
      var slot = -1;
      reader.listen((frame) => slot = reader.slot);
      await settle();
      writer.begin(1);
      w.body.add(writer.spawn());
      writer.publish();
      await settle();
      expect(r.body.has(0), isTrue);
      expect(() => r.body.setSpeed(0, 2), throwsStateError);
      expect(() => r.body.add(0), throwsStateError);
      final first = slot;
      final address = writer.describe().addresses[first];
      writer.begin(2);
      writer.publish();
      await settle();
      expect(reader.slot, isNot(first));
      final words = Pointer<Uint32>.fromAddress(address).asTypedList(8);
      expect(words[Header.state], 0xFFFFFFFF);
      reader.release();
      expect(() => r.body.has(0), throwsRangeError);
      await writer.close();
    },
  );

  test('the writer waits while readers hold every slot', () async {
    // A subscriber that holds every slot it gets until the test releases it.
    final held = <int>[];
    var index = -1;
    final port = RawReceivePort((Object? m) {
      if (m is int && m < 0) index = -m - 1;
      if (m is int && m >= 0 && m < 8) held.add(m);
    });
    final control = writer.describe().port..send(port.sendPort);
    await settle();
    for (var f = 1; f <= 3; f++) {
      expect(writer.begin(f), isTrue);
      writer.publish();
    }
    expect(writer.begin(4), isFalse);
    expect(writer.slotWaits, 1);
    await settle();
    expect(held, [0, 1, 2]);
    expect(writer.describeHolds(), 'reader 0: 0 1 2');
    expect(await writer.waitForSlot(const Duration(milliseconds: 20)), isFalse);
    final wait = writer.waitForSlot(const Duration(seconds: 5));
    control.send(index << 8 | 0);
    expect(await wait, isTrue);
    expect(writer.begin(4), isTrue);
    writer.publish();
    control.send(-(index + 1));
    port.close();
    await writer.close();
  });

  test('a reader on the writer\'s isolate gets each slot in publish', () {
    final reader = FrameReader.attach(shapesSchema, writer.describe());
    final r = ShapesTables(reader);
    final seen = <String>[];
    reader.listen((frame) => seen.add('$frame ${r.body.speed(0)}'));
    writer.begin(1);
    w.body.add(writer.spawn());
    w.body.setSpeed(0, 2);
    writer.publish();
    expect(seen, ['1 2.0']);
    writer.begin(2);
    w.body.setSpeed(0, 3);
    writer.publish();
    expect(seen, ['1 2.0', '2 3.0']);
    expect(writer.describeHolds(), 'reader 0: ${reader.slot}');
    return writer.close();
  });

  test('a reader that keeps its slots binds the frame it asks for', () async {
    final reader = FrameReader.attach(shapesSchema, writer.describe());
    final r = ShapesTables(reader);
    final changed = Query(reader, changed: r.body);
    final arrived = <int>[];
    reader.listen(arrived.add, keep: true);
    writer.begin(1);
    w.body.add(writer.spawn());
    w.body.add(writer.spawn());
    writer.publish();
    for (var f = 2; f <= 3; f++) {
      writer.begin(f);
      w.body.setSpeed(f - 2, f.toDouble());
      writer.publish();
    }
    expect(arrived, [1, 2, 3]);
    expect(reader.kept, 3);
    expect(reader.slot, -1);
    expect(reader.bindFrame(2), isTrue);
    expect(reader.frame, 2);
    expect(reader.kept, 1);
    expect(r.body.speed(0), 2);
    expect(
      [for (var id = changed.first(since: 1); id >= 0; id = changed.next()) id],
      [0],
    );
    // Frame 1's slot is free for the writer again.
    expect(writer.describeHolds(), 'reader 0: 1 2');
    expect(reader.bindFrame(5), isFalse);
    expect(reader.frame, 2);
    expect(reader.bindFrame(3), isTrue);
    expect(r.body.speed(1), 3);
    expect(reader.kept, 0);
    expect(writer.describeHolds(), 'reader 0: 2');
    await writer.close();
    expect(reader.slot, -1);
  });

  test('a reader that keeps its slots gets the slots that are still whole', () {
    final plain = FrameWriter.create(
      shapesSchema,
      capacity: 32,
      pools: {'Skin.joints': 8, 'Skin.weights': 8},
    );
    final p = ShapesTables(plain);
    for (var f = 1; f <= 4; f++) {
      plain.begin(f);
      if (f == 1) p.body.add(plain.spawn());
      p.body.setSpeed(0, f.toDouble());
      plain.publish();
    }
    final reader = FrameReader.attach(shapesSchema, plain.describe());
    final r = ShapesTables(reader);
    final arrived = <int>[];
    reader.listen(arrived.add, keep: true);
    // Frame 1's slot was taken again for frame 4.
    expect(arrived, [2, 3, 4]);
    expect(reader.bindFrame(3), isTrue);
    expect(r.body.speed(0), 3);
    expect(plain.describeHolds(), 'reader 0: 0 2');
    return plain.close();
  });

  test('a reader of another schema is refused', () {
    const other = Schema('other', [ComponentDef('Body', [])]);
    expect(
      () => FrameReader.attach(other, writer.describe()),
      throwsArgumentError,
    );
    return writer.close();
  });

  test('close waits for the readers to detach', () async {
    final reader = FrameReader.attach(shapesSchema, writer.describe());
    var closed = false;
    reader
      ..onClose = (() => closed = true)
      ..listen((_) {});
    await settle();
    writer.begin(1);
    writer.publish();
    await settle();
    expect(reader.slot, isNot(-1));
    await writer.close();
    expect(closed, isTrue);
    expect(reader.slot, -1);
  });
}

/// Makes a store, publishes a frame and returns without closing it.
void _openWriter(Object? _) {
  final store = FrameWriter.create(
    shapesSchema,
    capacity: 8,
    pools: {'Skin.joints': 8, 'Skin.weights': 8},
  );
  store
    ..begin(1)
    ..spawn()
    ..publish();
}
