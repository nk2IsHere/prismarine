# prismarine_gi

prismarine_gi gives a renderer bounce light. It builds a voxel copy of a scene from triangles, places irradiance probes
over it and has the shader parts that trace the probes on the GPU and read them. You keep your own lights, shadows and
frame. The details are on [the area page](../../docs/areas/gi.md).

## Example

The example builds a volume and writes the block of an update. It is [`example/example.dart`](example/example.dart):

```dart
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
```

## Platforms

The Dart code runs on macOS, Linux and Windows, in any isolate. The shader parts need compute programs that read
buffers and write textures of half floats, on Metal and Vulkan.
