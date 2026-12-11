# GPU-driven drawing

This spec cuts the number of draws that the runner records for the meshes of a pulled pass. A pulled bucket already
draws many meshes in one indirect draw: the GPU culls the instances of the bucket, writes their clusters and the count
of the draw and each cluster finds its instance, object and material rows. What splits the draws of a pass into many
buckets is what a bucket binds, not the draw call. The steps below move those bindings into per-draw data that the
programs read. Draws with other texture arrays or other per-draw blocks then share a bucket. Retained rendering
comes before this work and its kept draws send the remaining buckets again. The order is a decision of the owner of
mcsm, recorded in mcsm's `docs/memory/state.md`.

## Measured splits

A probe of the runner (mcsm's `data/evidence/gpud/probe.patch`, `PRISMARINE_GPUD_PROBE=1`) compared each bucket with
the next one of its pass, part by part of the bucket key and counted the buckets that would remain if some parts were
per-draw data. In a pass that keeps the plan's order only neighbours may join; in another pass any two buckets may.
The figures are buckets a run on the M2 Pro over the windows of mcsm's retained rendering measurements, with the
evidence in mcsm's `data/evidence/gpud/`.

| Window | Pass | Buckets | Arrays per draw | And the pool | And per-draw blocks | All but pipeline and state |
|---|---|---|---|---|---|---|
| S1's fair | shadow_maps | 591 to 615 | 29 to 33 | 29 to 33 | 10 | 10 |
| S1's fair | occlusion | 129 to 131 | 37 to 38 | 37 to 38 | 27 to 28 | 14 to 15 |
| S1's fair | main | 133 to 136 | 30 to 31 | 30 to 31 | 30 to 31 | 17 to 18 |
| S1's chasm | shadow_maps | 166 | 98 | 98 | 52 | 52 |
| S1's chasm | occlusion | 83 | 53 | 53 | 28 | 11 |
| S1's chasm | main | 90 | 38 | 38 | 36 | 19 |
| S2's cliffs | gbuffer | 17 | 17 | 8 | 8 | 8 |
| S2's cliffs | cascadeShadows | 44 | 44 | 44 | 2 | 2 |
| S2's cliffs | main | 85 to 95 | 61 to 70 | 59 to 68 | 48 to 55 | 24 to 25 |
| S2's Fred Town | gbuffer | 14 to 16 | 14 to 16 | 9 | 9 | 9 |
| S2's Fred Town | main | 73 to 123 | 57 to 86 | 56 to 83 | 44 to 64 | 24 to 34 |

- At the fair nearly every pair of neighbouring buckets differs only in its texture arrays: 562 to 582 of 590 to 614
  pairs in the shadow maps, 103 to 106 of 132 to 134 in the main pass. A bucket there holds 1.7 to 2 draws.
- The pool of a cooked scene never splits S1's buckets; S1's scenes have one pool. S2's gbuffer splits by pool.
- The per-draw blocks that split buckets are S1's `TtDepthParams`, `TtShadowInfo` and `GlowEmissiveInfo` and S2's
  `BufferMeshBatch` in its cascade shadows, `BufferScene` and the light blocks in its main pass. The per-draw textures
  are S2's lightmaps (`Sampler_sLightMap0`) and Enlighten maps.
- S2 records 78 to 104 passes that are not pulled with 1,000 to 2,200 draws a run, against 125 to 155 buckets. Its
  pulled draws left to their own records are indirect draws of the cascades (54 to 59 a run) and draws that are not
  meshes.

## Goals

- Fewer buckets at S1's fair and chasm, measured as buckets a run and record ms at the median and the 90th percentile
  on the M2 Pro and the RTX 4060 Ti.
- Frames byte-identical: D1, the capture sets on Metal and on Vulkan, the plan digests and the corpus.
- The Vulkan validation layer stays clean.
- No engine change where the programs and the runner can do the work. A step then lands without an engine release.
- Every step lands alone and is measured alone.

## Design

### Buckets independent of their ranges

The buckets of a pass take consecutive ranges of the cluster buffer. The indirect draw of a bucket has its first
cluster as its first instance and every bucket binds the whole cluster buffer. `gl_InstanceIndex` then reads the
cluster that the view of the bucket's range gave. The row buffers are bound whole as well. A bucket's bindings then do
not change when a bucket before it grows and a kept bucket is sent again while it has the same first draw, place and
arrays. The room that each range kept for growth goes. Metal's `[[instance_id]]` and Vulkan's `InstanceIndex` both
count from the first instance and `drawIndirectFirstInstance` is enabled on every Vulkan device of the project.

### Texture tables

A pulled program that reads texture tables declares `<tablePrefix><i>` for `i` from 0 to N - 1, texture arrays of
one bucket's table. The layer word of a material input holds the layer in its low 16 bits and the place of the input's
array in the table in its high 16 bits. The program samples through a switch over the place, with one case per table
texture, each an ordinary texture binding. A triangle belongs to one draw. The place is then the same in every
fragment of a quad and the implicit derivatives are those of the draw's own texture.

The runner leaves the arrays out of the bucket key of a draw whose pixel program reads tables. A draw joins the bucket
of its key while the bucket's table has room for its arrays and starts the next bucket otherwise: a new run in a
pass that keeps the plan's order, the next bucket of the same key in another pass. An entry of a table is a texture
array, a file texture viewed as one layer, a constant or a render target, which the bucket looks up when it binds it.
A place past the entries binds the zero array. A table keeps its entries from frame to frame while the same draws add
the same arrays in the same order and its version changes when a place holds another array. A kept bucket is sent
again while the version of its table holds.

S1's pulled programs read a table of 8 places: `four_lights_textures.glsl`, `glow_emissive.glsl`, `caster.frag`,
`occlusion.frag` and `outline_hull.frag` of mcsm. S2's library programs are cooked into the slices and come in a
later step with their own reslice.

Descriptor indexing on Vulkan and argument buffers on Metal were the other way. They need the array size of a texture
in impellerc's reflection and the shader bundle, arrays of descriptors in Vulkan's layouts and writes, a device
feature for non-uniform indexing and Metal argument buffers, which is an engine release and a change of every
program's binding model. The measured buckets join with a table of 8 places and the switch needs none of it.

### Per-draw blocks in rows

A block that a draw binds by itself and its pulled program reads per draw, such as S1's `TtDepthParams` or S2's
`BufferMeshBatch`, goes into a row of the draw as the material blocks do. The layout lists these blocks and the
programs read them from the rows by the instance. This step changes the programs of S1 in mcsm and the cook of S2's
programs and it is planned after the tables with its own measurements.

## Not in scope

- **Multi-draw indirect.** A multi-draw indirect call draws several argument records with the same pipeline and
  bindings. Two buckets with the same pipeline and bindings already share one bucket: the bucket's instanced draw over
  the clusters of its draws is the multi-draw. A count and a stride per indirect draw join nothing that a wider bucket
  key does not join. The engine gets no multi-draw call.
- **Counts that the GPU writes for whole draws** (`vkCmdDrawIndirectCount`, Metal's indirect command buffers). The cull
  writes the instance count of each bucket's draw already. A draw that the cull empties costs the GPU nothing worth an
  engine change.
- **Draws of passes that are not pulled.** S2's post chain, lights and full-screen passes keep their own records and
  the kept draws of retained rendering.

## Correctness

- A bucket that joins draws with other arrays draws its clusters in the order of its draws, as the buckets of a run
  did in that order.
- The texels are those of the same textures with the same coordinates and samplers. D1 and the capture sets prove the
  frames on Metal and on Vulkan.
- A table entry is a reference that the bucket binds in each frame. A render target that was made again is looked up
  when the bucket binds it.

## Steps

Each step is a commit series that lands alone, with its checks and A/B figures.

1. Buckets independent of their ranges, in `prismarine_render`. D1 on the M2 Pro, captures on the RTX.
2. Texture tables in `prismarine_render` and S1's pulled programs in mcsm. D1, captures of the fair, the chasm and the
   treehouse on the M2 Pro and the RTX, the validation layer over a window, A/B of record ms and frames a second at the
   fair and the chasm on both machines.
3. Per-draw blocks in rows for S1, then for S2's cooked programs with a reslice.
4. Tables for S2's library programs with a reslice, with S2's lightmaps in the table.
