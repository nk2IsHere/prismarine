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
}
