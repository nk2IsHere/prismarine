import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:prismarine_assets/prismarine_assets.dart';
import 'package:prismarine_gi/prismarine_gi.dart';
import 'package:prismarine_scene/model.dart';
import 'package:vector_math/vector_math_64.dart';

/// Reads the glTF files at [paths] in an isolate and builds their
/// [GiVolume] with [buildGiVolume].
Future<GiVolume> loadGiVolume(
  List<String> paths, {
  Vector3? probeMin,
  Vector3? probeMax,
  int maxCells = 2000000,
  int maxProbes = 8192,
}) => Isolate.run(
  () => buildGiVolume(
    [for (final p in paths) GltfDocument.open(p)],
    probeMin: probeMin,
    probeMax: probeMax,
    maxCells: maxCells,
    maxProbes: maxProbes,
  ),
);

/// Builds the voxel copy of the scenes of [docs] as [buildGiVolumeOf] does.
/// Blended materials are left out.
GiVolume buildGiVolume(
  List<GltfDocument> docs, {
  Vector3? probeMin,
  Vector3? probeMax,
  int maxCells = 2000000,
  int maxProbes = 8192,
}) => buildGiVolumeOf(
  [for (final d in docs) ...giMeshesOf(d)],
  probeMin: probeMin,
  probeMax: probeMax,
  maxCells: maxCells,
  maxProbes: maxProbes,
);

/// Reads the base colour texture at [path] at a small mip level, or returns
/// null for a format without plain texels.
GiTexture? _readTexture(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  final k = readKtx2(file.readAsBytesSync());
  if (k.format != Ktx2Format.rgba8 && k.format != Ktx2Format.rgba8Srgb) {
    return null;
  }
  var level = 0, w = k.width, h = k.height;
  while (level + 1 < k.levels.length && math.max(w, h) > 64) {
    level++;
    w = math.max(1, w >> 1);
    h = math.max(1, h >> 1);
  }
  return GiTexture.srgb(w, h, k.levels[level]);
}

/// Returns the draws of [doc] in world units. Blended materials are left
/// out.
List<GiMesh> giMeshesOf(GltfDocument doc) {
  final model = GltfModel.read(doc);
  final images = doc.list('images');
  final textures = <int, GiTexture?>{};
  GiTexture? texture(int? image) {
    if (image == null || image >= images.length) return null;
    return textures.putIfAbsent(image, () {
      final uri = images[image]['uri'];
      if (uri is! String || !uri.endsWith('.ktx2')) return null;
      return _readTexture('${doc.dir}/${Uri.decodeComponent(uri)}');
    });
  }

  final out = <GiMesh>[];
  final meshes = doc.list('meshes');
  final p = Vector3.zero();
  for (final root in importSceneNodes(doc)) {
    root.walk((node) {
      final mesh = node.mesh;
      if (mesh == null) return;
      for (final prim
          in (meshes[mesh]['primitives'] as List)
              .cast<Map<String, Object?>>()) {
        if (((prim['mode'] as int?) ?? 4) != 4) continue;
        final attrs = (prim['attributes'] as Map).cast<String, int>();
        final posAt = attrs['POSITION'];
        if (posAt == null) continue;
        final material = prim['material'] as int?;
        final m = material == null || material >= model.materials.length
            ? ModelMaterial.fallback()
            : model.materials[material];
        if (m.alphaMode == AlphaMode.blend) continue;
        final pos = Float32List.fromList(doc.floats(posAt));
        for (var i = 0; i + 2 < pos.length; i += 3) {
          p.setValues(pos[i], pos[i + 1], pos[i + 2]);
          node.world.transform3(p);
          pos
            ..[i] = p.x
            ..[i + 1] = p.y
            ..[i + 2] = p.z;
        }
        final uvAt = attrs['TEXCOORD_0'], idxAt = prim['indices'] as int?;
        out.add(
          GiMesh(
            positions: pos,
            indices: idxAt == null
                ? Uint32List.fromList([
                    for (var i = 0; i < pos.length ~/ 3; i++) i,
                  ])
                : doc.uints(idxAt),
            uvs: uvAt == null ? null : doc.floats(uvAt),
            texture: texture(m.baseColor),
            color: m.baseColorFactor,
            alphaCutoff: m.alphaMode == AlphaMode.mask ? m.alphaCutoff : 0,
            doubleSided: m.doubleSided,
          ),
        );
      }
    });
  }
  return out;
}
