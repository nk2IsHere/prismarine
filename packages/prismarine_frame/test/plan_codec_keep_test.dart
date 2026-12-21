import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

DrawPlan _draw(String label, Uint8List block) => DrawPlan(
  vertex: 'vs',
  pixel: 'ps',
  geometry: const ScreenGeometry(3),
  state: const DrawState(),
  viewport: const [0, 0, 1, 1, 0, 1],
  vertexResources: StageResources(blocks: {'BufferObject': block}),
  pixelResources: StageResources(),
  label: label,
);

void main() {
  // A light's shadow pass whose casters change each frame, or that moves to
  // another place in the plan, sends its draw list again: the draws that
  // crossed inside the pass before read back as the same objects.
  test('a pass sent again names its draws by id', () {
    final w = PlanWriter(), r = PlanReader();
    final a = _draw('a', Uint8List.fromList([1])),
        b = _draw('b', Uint8List.fromList([2])),
        c = _draw('c', Uint8List.fromList([3]));
    RenderPassPlan pass(String name, List<DrawPlan> draws) =>
        RenderPassPlan(name, const [], null, draws);
    List<DrawPlan> send(List<RenderPassPlan> passes) =>
        (r.read(w.write(FramePlan(const {}, passes))).$1!.passes.last
                as RenderPassPlan)
            .draws;
    final first = send([
      pass('shadow', [a, b]),
    ]);
    final reshaped = send([
      pass('shadow', [a, b, c]),
    ]);
    expect(reshaped[0], same(first[0]));
    expect(reshaped[1], same(first[1]));
    final moved = send([
      pass('other', [c]),
      pass('shadow', [a, b, c]),
    ]);
    expect(moved[0], same(first[0]));
    expect(moved[2], same(reshaped[2]));
  });

  // The shadow passes of local lights come and go as the lights come into
  // view, and the passes after them move in the plan.
  test('a pass keeps its object when passes before it come or go', () {
    final w = PlanWriter(), r = PlanReader();
    final a = _draw('a', Uint8List.fromList([1])),
        b = _draw('b', Uint8List.fromList([2]));
    final main = RenderPassPlan('main', const [], null, [a]);
    final shadow = RenderPassPlan('shadow 1', const [], null, [b]);
    final ui = RenderPassPlan('ui', const [], null, [a, b]);
    List<PassPlan> send(List<RenderPassPlan> passes) =>
        r.read(w.write(FramePlan(const {}, passes))).$1!.passes;
    final first = send([shadow, main, ui, ui]);
    final moved = send([main, ui, ui]);
    expect(r.newPasses, 0);
    expect(moved[0], same(first[1]));
    expect(moved[1], same(first[2]));
    expect(moved[2], same(first[3]));
    final back = send([shadow, main, ui, ui]);
    expect(back[1], same(first[1]));
    expect(
      (back[0] as RenderPassPlan).draws.single,
      same((first[0] as RenderPassPlan).draws[0]),
    );
    // A pass name gone for longer than the codec keeps objects comes back
    // whole.
    for (var i = 0; i < planKeep + 1; i++) {
      send([main]);
    }
    final again = send([shadow, main]);
    expect(r.newPasses, 1);
    expect((again[0] as RenderPassPlan).draws.single.label, 'b');
  });

  // A pause menu hides the scene for many frames without a plan, while a
  // scene listed ahead sends its draws between them. The plan after the
  // menu finds its passes and draws as the plan before it left them.
  test('frames without a plan keep the last plan', () {
    final w = PlanWriter(), r = PlanReader();
    final a = _draw('a', Uint8List.fromList([1])),
        b = _draw('b', Uint8List.fromList([2]));
    final main = RenderPassPlan('main', const [], null, [a, b]);
    List<PassPlan> send() =>
        r.read(w.write(FramePlan(const {}, [main]))).$1!.passes;
    send();
    final before = send();
    for (var i = 0; i < planKeep * 3; i++) {
      expect(r.read(w.write(null)).$1, isNull);
      final listed = _draw('listed', Uint8List.fromList([i]));
      r.read(w.writeDraws([listed]));
    }
    final after = send();
    expect(r.newPasses, 0);
    expect(after.single, same(before.single));
    final draws = (after.single as RenderPassPlan).draws;
    expect(draws[0], same((before.single as RenderPassPlan).draws[0]));
    expect(draws[1], same((before.single as RenderPassPlan).draws[1]));
  });

  // A scene listed ahead of its first frame sends its draws between the
  // frames of the shown scene. The passes, dispatches and steady blocks of
  // the frames are compared with the frame before such a message.
  group('a message between frames', () {
    final role = FrameRole('test between frames');
    late PlanWriter w;
    late PlanReader r;
    var frame = 0;
    setUp(() {
      w = PlanWriter();
      r = PlanReader();
      frame = 0;
    });
    FramePlan send(
      List<PassPlan> passes, {
      Uint8List? bytes,
      bool steady = false,
    }) {
      final plan = r
          .read(
            w.write(
              FramePlan(
                const {},
                passes,
                frameBlocks: {role.block: ?bytes},
                steadyBlocks: steady && bytes != null ? {bytes} : const {},
                steadyFrame: frame++,
              ),
            ),
          )
          .$1!;
      final listed = _draw('listed', Uint8List.fromList([frame]));
      expect(r.read(w.writeDraws([listed])).$2.single.label, 'listed');
      return plan;
    }

    test('leaves a kept pass one object', () {
      final a = _draw('a', Uint8List.fromList([1]));
      final pass = RenderPassPlan('main', const [], null, [a]);
      final first = send([pass]).passes.single;
      expect(r.newPasses, 1);
      expect(send([pass]).passes.single, same(first));
      expect(send([pass]).passes.single, same(first));
      expect(r.newPasses, 0);
    });

    test('keeps a dispatch seen in two frames', () {
      final d = DispatchPlan('skin', 'cs', const [1, 1, 1], StageResources());
      send([d]);
      final second = send([d]).passes.single;
      expect(send([d]).passes.single, same(second));
    });

    test('trusts the steady marks of the next frame', () {
      final b = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      expect(send(const [], bytes: b).frameBlocks[role.block]![0], 1);
      // Marked steady: sent by id, so a change the builder left unmarked
      // stays unread.
      b[0] = 9;
      expect(
        send(const [], bytes: b, steady: true).frameBlocks[role.block]![0],
        1,
      );
      // A frame without a plan breaks the marks.
      r.read(w.write(null));
      frame++;
      expect(
        send(const [], bytes: b, steady: true).frameBlocks[role.block]![0],
        9,
      );
    });
  });
}
