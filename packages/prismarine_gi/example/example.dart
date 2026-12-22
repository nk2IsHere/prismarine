import 'dart:typed_data';

import 'package:prismarine_gi/prismarine_gi.dart';

void main() {
  // One white floor. A game gives the triangles of its scene.
  final floor = GiMesh(
    positions: Float32List.fromList([0, 0, 0, 0, 0, 4, 4, 0, 4, 4, 0, 0]),
    indices: Uint32List.fromList([0, 1, 2, 0, 2, 3]),
    doubleSided: true,
  );
  final probes = GiProbes(
    buildGiVolumeOf([floor], maxCells: 8000, maxProbes: 64),
  );
  // Each frame writes the block for the trace, the blend and the copy.
  probes.advance();
  print(
    '${probes.count} probes, atlas ${probes.tiles} by ${probes.rows}, '
    '${probes.block.bytes.length} bytes in the block',
  );
}
