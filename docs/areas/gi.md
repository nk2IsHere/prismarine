# prismarine_gi

The package holds the parts of bounce light that need no renderer. They are a voxel copy of a scene, irradiance probes
over it, and the shader parts that trace the probes and read them. [prismarine_pbr](pbr.md) uses it, and so can a game
with a renderer of its own. It is pure Dart.

## Volume

`buildGiVolumeOf(meshes)` takes the triangles of a scene as `GiMesh`es. A mesh has positions in world units, a colour
or a texture at a small size, an alpha cutoff and a function that gives the emission of a texel. With `normals` the
front of a triangle is the side of its normals, for meshes with mixed windings. `min` and `max` limit the copy to a part
of the scene. The build takes about two seconds for two million cells, thus a host runs it in an isolate.

The result is a `GiVolume`. A cell holds the base colour, the normal, the emission and the distance to the next marked
cell. Closed parts inside walls are solid. A probe moves away from surfaces, and a probe inside a part is off.

## Updates

`GiProbes` holds the sizes of the textures and the order of the updates. For each update a host calls `advance`, gives
`block` to its programs and dispatches three of them.

| Program | Groups | Reads | Writes |
|---|---|---|---|
| A trace of the host | `traceGroups` by `rayHeight` | `RawVoxels`, `giProbes`, `giIrradiance`, `giDistance` | `giRays`, `rayWidth` by `rayHeight` |
| `Gi/bodies/gi_blend_main.glsl` | `rayHeight` | `giProbes`, `giRays`, `giIrradiance`, `giDistance` | `giIrradianceNext`, `giDistanceNext` |
| `Gi/bodies/gi_copy_main.glsl` | `rayHeight` | `giProbes`, `giIrradianceNext`, `giDistanceNext` | `giIrradiance`, `giDistance` |

The atlases have `tiles` by `rows` tiles of `irradianceTile` and `distanceTile` texels in the format
R16G16B16A16_FLOAT. The first round over every probe replaces the texels and gives no bounce. Several updates in one
frame, each with its own copy of the block, settle the probes of a new scene.

The trace is a program of the host. It includes `Gi/bodies/probe_block.glsl`, `gi_probes.glsl`, `gi_voxels.glsl` and at
last `gi_trace_main.glsl`, and defines the light of the scene.

- `vec3 giSky(vec3 d)` is the radiance of the sky towards `d`.
- `vec3 giDirect(vec3 p, vec3 n, bool twoSided)` is the irradiance of the lights at a hit, with the host's own shadows.
  `voxelClear(from, direction, most)` of `gi_voxels.glsl` tests a way through the voxel copy, for a host whose shadow
  maps do not cover the scene.
- `vec3 giLamp(int i, vec3 p, out vec3 towards)`, with `GI_LAMPS` defined, is the light of lamp `i` at a probe. The
  probes then hold the direct light of these lamps too, for lamps that no surface takes as a light of its own.

A program reads the light with `probeIrradiance` of `gi_probes.glsl`. `GI_SAMPLER` names its linear clamped sampler. An
app lists the package under `includes` in its `prismarine.yaml`, see [building](../building.md).

## Checks

Run `dart test` in `packages/prismarine_gi`. The programs are checked by the cook of prismarine_pbr and by its sample.

## Open items

- A volume has one grid with one size of cells. Nested boxes for large scenes do not exist.
