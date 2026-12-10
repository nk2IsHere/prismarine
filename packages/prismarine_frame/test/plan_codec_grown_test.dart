import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

/// A writer and a reader over a skinning batch's sources that grow, as a
/// builder binds them: one dispatch over the sources' view, a new view and
/// dispatch whenever they grew.
final class _Batch {
  _Batch({this.port = false}) : w = PlanWriter(sentThroughPort: port);
  final bool port;
  final PlanWriter w;
  final r = PlanReader();
  final sources = SkinSources(64);
  Uint8List? last;
  int frame = 0;
  late PlanMessage message;
  late FramePlan read;

  /// Sends a frame that binds the sources, marked grown from last frame's
  /// view when [grown], else rewritten. Returns the bytes that the reader's
  /// dispatch binds.
  Uint8List send({bool grown = true}) {
    final view = sources.view;
    final changed = !identical(view, last);
    final d = DispatchPlan('skin', 'cs', const [
      1,
      1,
      1,
    ], StageResources(storage: {'RawSkinSources': InlineBuffer(view)}));
    message = w.write(
      FramePlan(
        const {},
        [d],
        steadyBlocks: changed ? const {} : {view},
        steadyFrame: frame++,
        rewrittenBlocks: changed ? {view} : const {},
        grownBlocks: changed && grown && last != null
            ? {view: last!}
            : const {},
      ),
    );
    last = view;
    read = r.read(message).$1!;
    final c = read.passes.single as DispatchPlan;
    return (c.resources.storage['RawSkinSources']! as InlineBuffer).bytes;
  }

  /// Adds [n] bytes counting from [first].
  void add(int n, int first) =>
      sources.add(Uint8List.fromList(List.generate(n, (i) => first + i)));

  int get sentBytes => message.bytes.fold(0, (a, b) => a + b.length);
}

void main() {
  test('a grown block crosses as its added bytes', () {
    final b = _Batch()..add(40, 1);
    expect(b.send(), b.sources.view);
    expect(b.sentBytes, 40);
    b.add(20, 100);
    final grown = b.send();
    expect(grown, b.sources.view);
    expect(b.sentBytes, 20);
    // Held by id while the same.
    expect(b.send(), same(grown));
    expect(b.sentBytes, 0);
  });

  test('a grown block reads back with the block that it grew from', () {
    final b = _Batch()..add(40, 1);
    final first = b.send();
    b.add(8, 60);
    final grown = b.send();
    expect(b.read.grownBlocks[grown], same(first));
    expect(first, b.sources.view.sublist(0, 40));
  });

  test('blocks grown in turn share a buffer while it has room and keep '
      'their bytes', () {
    final b = _Batch()..add(400, 0);
    final views = <Uint8List>[b.send()];
    final want = <List<int>>[b.sources.view.toList()];
    for (var k = 1; k < 12; k++) {
      b.add(24 + k, k * 7);
      views.add(b.send());
      want.add(b.sources.view.toList());
      expect(b.sentBytes, (24 + k + 3) & ~3);
    }
    for (var k = 0; k < views.length; k++) {
      expect(views[k], want[k]);
    }
    // The second view made the buffer with room, the third grew into it.
    expect(views[1].buffer.lengthInBytes, greaterThan(views[2].length));
    final shared = views[2].buffer.asUint8List()..[0] += 1;
    expect(views[1][0], want[1][0] + 1);
    expect(views[0][0], want[0][0]);
    shared[0] -= 1;
  });

  test('two blocks grown from one keep their own bytes', () {
    final w = PlanWriter(), r = PlanReader();
    final a = Uint8List.fromList(List.generate(64, (i) => i));
    Uint8List grown(int fill) => Uint8List(80)
      ..setAll(0, a)
      ..fillRange(64, 80, fill);
    Uint8List send(Uint8List b, Map<Uint8List, Uint8List> from, int frame) {
      final d = DispatchPlan('d', 'cs', const [
        1,
        1,
        1,
      ], StageResources(storage: {'s': InlineBuffer(b)}));
      final p = r
          .read(
            w.write(
              FramePlan(
                const {},
                [d],
                steadyFrame: frame,
                rewrittenBlocks: {b},
                grownBlocks: from,
              ),
            ),
          )
          .$1!;
      return ((p.passes.single as DispatchPlan).resources.storage['s']!
              as InlineBuffer)
          .bytes;
    }

    final a0 = Uint8List.sublistView(a, 0, 48);
    send(a0, const {}, 0);
    send(a, {a: a0}, 1);
    final b = grown(7), c = grown(9);
    final readB = send(b, {b: a}, 2);
    final readC = send(c, {c: a}, 3);
    expect(readB, b);
    expect(readC, c);
  });

  test('a block grown past its room reads back whole', () {
    final b = _Batch()..add(40, 1);
    b.send();
    for (var k = 0; k < 6; k++) {
      b.add(200 << k, k);
      expect(b.send(), b.sources.view);
      expect(b.sentBytes, 200 << k);
    }
  });

  test('a block grown from a block that the reader does not hold crosses '
      'whole', () {
    final b = _Batch()..add(40, 1);
    b.send();
    // Two growths, the first never written: the mark names a block the
    // writer never sent.
    b
      ..add(16, 50)
      ..last = b.sources.view
      ..add(16, 70);
    expect(b.send(), b.sources.view);
    expect(b.sentBytes, 72);
  });

  test('a block marked grown from a longer block crosses whole', () {
    final b = _Batch()..add(40, 1);
    final first = b.sources.view;
    b.send();
    b
      ..sources.view = Uint8List.sublistView(first, 0, 24)
      ..last = first;
    expect(b.send(), first.sublist(0, 24));
    expect(b.sentBytes, 24);
  });

  test('a block left unmarked crosses whole', () {
    final b = _Batch()..add(40, 1);
    b.send();
    b.add(16, 50);
    expect(b.send(grown: false), b.sources.view);
    expect(b.sentBytes, 56);
  });

  test('a grown block through a port goes as its added bytes', () {
    final b = _Batch(port: true)..add(40, 1);
    b.send();
    b.add(12, 9);
    expect(b.send(), b.sources.view);
    expect(b.sentBytes, 12);
  });

  test('a grown block that the writer dropped crosses whole', () {
    final b = _Batch()..add(40, 1);
    final first = b.sources.view;
    b.send();
    // Messages without the block: both sides drop it.
    for (var i = 0; i < planKeep + 1; i++) {
      b.r.read(b.w.write(FramePlan(const {}, const [])));
    }
    b
      ..add(16, 50)
      ..last = first;
    expect(b.send(), b.sources.view);
    expect(b.sentBytes, 56);
  });

  test('FrameSlots publishes the grown marks of its frame', () {
    final s = FrameSlots();
    final a = Uint8List(8), c = Uint8List(16);
    var roles = s.begin();
    s
      ..markGrown(c, a)
      ..markGrown(a, null);
    final p = s.publish(roles);
    expect(p.grownBlocks, {c: a});
    expect(p.rewrittenBlocks, containsAll([a, c]));
    roles = s.begin();
    expect(s.publish(roles).grownBlocks, isEmpty);
  });
}
