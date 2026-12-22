import 'dart:typed_data';

import 'package:prismarine_gi/prismarine_gi.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math_64.dart';

/// A floor of 4 by 4 at height [y] whose normals look up.
GiMesh _floor(double y, {double Function(double, double, double)? emission}) =>
    GiMesh(
      positions: Float32List.fromList([
        0, y, 0, 4, y, 0, 4, y, 4, 0, y, 4, //
      ]),
      // Fronts down, which the normals turn.
      indices: Uint32List.fromList([0, 1, 2, 0, 2, 3]),
      normals: Float32List.fromList([
        for (var i = 0; i < 4; i++) ...[0, 1, 0],
      ]),
      color: const [0.25, 0.04, 0.0144, 1],
      emission: emission,
    );

int _cell(GiVolume v, double x, double y, double z) =>
    ((x - v.origin.x) / v.cell).floor() +
    v.nx *
        (((y - v.origin.y) / v.cell).floor() +
            v.ny * ((z - v.origin.z) / v.cell).floor());

void main() {
  test('a cell has the colour, the side and the emission of a mesh', () {
    final v = buildGiVolumeOf(
      [_floor(0, emission: (r, g, b) => r > 0.2 ? 4 : 0), _floor(3)],
      maxCells: 8000,
      maxProbes: 64,
    );
    final low = 2 * _cell(v, 1, 0.01, 1), high = 2 * _cell(v, 1, 3, 1);
    expect(v.voxels[low] & 0xffffff, 31 << 16 | 51 << 8 | 128);
    // Up is the centre of the octahedron.
    expect(v.voxels[low + 1] & 0xffff, 0);
    // The square root of 4 / 16 in a byte.
    expect(v.voxels[low + 1] >> 24, 128);
    expect(v.voxels[high + 1] >> 24, 0);
  });

  test('the grid covers the box that a host gives', () {
    final v = buildGiVolumeOf(
      [_floor(0), _floor(3)],
      min: Vector3(1, -1, 1),
      max: Vector3(3, 2, 3),
      maxCells: 8000,
      maxProbes: 64,
    );
    expect(v.origin.x, closeTo(1 - v.cell, 1e-6));
    expect(v.origin.x + v.nx * v.cell, inInclusiveRange(3, 3 + 3 * v.cell));
    expect(v.origin.y + v.ny * v.cell, lessThan(3));
    expect(v.distanceAt(3, ((0 - v.origin.y) / v.cell).floor(), 3), 0);
    expect(
      () => buildGiVolumeOf([_floor(0)], min: Vector3.all(9)),
      throwsArgumentError,
    );
  });

  test('the updates go around the probes and blend after the first round', () {
    final v = buildGiVolumeOf(
      [_floor(0), _floor(3)],
      maxCells: 8000,
      maxProbes: 64,
    );
    final p = GiProbes(v)
      ..raysPerProbe = 40
      ..lamps = 3
      ..probesPerUpdate = v.activeCount - 1;
    expect(p.rayWidth, 46);
    expect(p.traceGroups, 2);
    expect(p.tiles * p.rows, greaterThanOrEqualTo(v.probeCount));
    final f = p.block.bytes.buffer.asFloat32List();
    p.advance();
    expect(f[ProbeBlock.trace], 0);
    expect(f[ProbeBlock.trace + 1], v.activeCount - 1);
    expect(f[ProbeBlock.probeParams], 0);
    expect(f[ProbeBlock.probeLamps], 3);
    p.advance();
    expect(f[ProbeBlock.trace], v.activeCount - 1);
    p.advance();
    expect(f[ProbeBlock.trace], v.activeCount - 2);
    expect(f[ProbeBlock.probeParams], 0.5);
    p
      ..restart()
      ..advance();
    expect(f[ProbeBlock.trace], 0);
    expect(f[ProbeBlock.probeParams], 0);
  });
}
