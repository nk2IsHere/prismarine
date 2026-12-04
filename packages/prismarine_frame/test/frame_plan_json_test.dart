import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  final plan = FramePlan(const {
    'color': TargetSpec(4, 2, 'R8G8B8A8_UNORM'),
  }, const []);
  final blobs = <String, Uint8List>{};
  String put(Uint8List b) {
    final name = 'b${blobs.length}';
    blobs[name] = b;
    return name;
  }

  Uint8List get(String name) => blobs[name]!;

  test('a plan reads back with its format tag', () {
    final j = planToJson(plan, put);
    expect(j['format'], framePlanFormat);
    expect(planFromJson(j, get).targets['color']!.width, 4);
  });

  test('a caller gives its own format tag', () {
    final j = planToJson(plan, put, format: 'other/2');
    expect(j['format'], 'other/2');
    expect(planFromJson(j, get, format: 'other/2').targets, hasLength(1));
    expect(() => planFromJson(j, get), throwsFormatException);
  });
  test("a draw's constants read back, and a draw without keeps none", () {
    DrawPlan draw(Float32List? constants) => DrawPlan(
      vertex: 'v',
      pixel: 'p',
      geometry: const ScreenGeometry(4),
      state: const DrawState(),
      viewport: const [0, 0, 4, 2, 0, 1],
      vertexResources: StageResources(),
      pixelResources: StageResources(),
      constants: constants,
    );
    final j = planToJson(
      FramePlan(const {}, [
        RenderPassPlan('p', const [], null, [
          draw(Float32List.fromList([1, 0.5])),
          draw(null),
        ]),
      ]),
      put,
    );
    final draws = (planFromJson(j, get).passes.single as RenderPassPlan).draws;
    expect(draws[0].constants, [1, 0.5]);
    expect(draws[1].constants, isNull);
  });
}
