import 'dart:convert';
import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

const _registers = {0: ('R32G32_FLOAT', 0)};

DrawPlan _draw(InlineGeometry g) => DrawPlan(
  vertex: 'vs',
  pixel: 'ps',
  geometry: g,
  state: const DrawState(),
  viewport: const [0, 0, 64, 64, 0, 1],
  vertexResources: StageResources(),
  pixelResources: StageResources(),
);

FramePlan _plan(DrawPlan d, Map<Uint8List, Uint8List> roles) =>
    FramePlan(const {}, [
      RenderPassPlan('main', const [], null, [d]),
    ], frameBlocks: roles);

Uint8List _vertices(int n) => Float32List.fromList([
  for (var i = 0; i < 2 * n; i++) i.toDouble(),
]).buffer.asUint8List();

void main() {
  test('a geometry by role draws the bytes of the frame', () {
    final v = FrameRole('test inline vertices'), i = FrameRole('test inline');
    final flat = InlineGeometry(v.block, 8, _registers, 0);
    final indexed = InlineGeometry(v.block, 8, _registers, 0, indices: i.block);
    final roles = {v.block: _vertices(6), i.block: Uint8List(18)};
    expect(flat.byRole, isTrue);
    expect(flat.countIn(roles), 6);
    expect(indexed.countIn(roles), 9);
    final plain = InlineGeometry(_vertices(3), 8, _registers, 3);
    expect(plain.byRole, isFalse);
    expect(plain.countIn(roles), 3);
  });

  test('a geometry by role writes as the geometry of its bytes', () {
    final role = FrameRole('test inline json');
    final bytes = _vertices(3);
    final byRole = _plan(_draw(InlineGeometry(role.block, 8, _registers, 0)), {
      role.block: bytes,
    });
    final plain = _plan(
      _draw(InlineGeometry(bytes, 8, _registers, 3)),
      const {},
    );
    String json(FramePlan p) => jsonEncode(planToJson(p, base64Encode));
    expect(json(byRole), json(plain));
  });

  test('a kept draw by role crosses once and its vertices each frame', () {
    final w = PlanWriter(), r = PlanReader();
    final role = FrameRole('test inline codec');
    final d = _draw(InlineGeometry(role.block, 8, _registers, 0));
    (DrawPlan, Uint8List) back(int n) {
      final p = r.read(w.write(_plan(d, {role.block: _vertices(n)}))).$1!;
      final read = (p.passes.single as RenderPassPlan).draws.single;
      final g = read.geometry as InlineGeometry;
      expect(g.countIn(p.frameBlocks), n);
      return (read, p.block(g.bytes));
    }

    final (first, a) = back(3);
    final (second, b) = back(5);
    expect(second, same(first));
    expect(a, _vertices(3));
    expect(b, _vertices(5));
  });
}
