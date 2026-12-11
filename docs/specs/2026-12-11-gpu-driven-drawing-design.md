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
cluster that the view of the bucket's range gave. The row buffers are bound from their start as well. The buffers of
the three frames in flight share one size per kind. A view has that size. A bucket's bindings then do not change
when a bucket before it grows. A kept bucket is sent again while it has the same first draw, place, arrays, table and
buffer sizes. The room that each range kept for growth goes. Metal's `[[instance_id]]` and Vulkan's `InstanceIndex` both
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

A block that a draw binds by itself and its pulled program reads per draw splits the buckets as an array does. S1's
`TtDepthParams` are six members of the material's `MaterialParams` (members 0, 1, 7, 40, 41 and 42), which the
material rows of S1's caster and occlusion draws hold already. Those programs read the members from the material table
(mcsm's `bodies/depth_params.glsl`) and the draws bind no block of their own. This needs no runner change and copies no
further rows. S2's `BufferMeshBatch` of its cascade shadows and S1's `TtShadowInfo` and `GlowEmissiveInfo` would need
rows of their own that the layout lists, with their offsets in the instance row. They are not built.

### Tables for S2

S2's pulled programs can read their material inputs from the table as S1's do: mesh_clustered's standard surface,
`depth/gbuffer`'s alpha test and the library forms that the cook writes for custom surfaces. A slice's library forms
change only when its programs are cooked again. It was measured on a clone of the game folder with one episode's
programs cooked again. It cut the buckets of S2's main pass by a third, left the record ms where they were and made the
GPU's time at the 90th percentile longer in some rounds. It is not taken. The lightmaps and Enlighten maps of S2's draws
also split its buckets. They are textures of the draw and not material inputs.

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

## Results

Steps 1 and 2 with S1's programs on tables of 8 places, against main, back to back. The figures are record ms at the
median and the 90th percentile of each round. The M2 Pro ran through the machine's measure lock at loads of 3.3 to
6.9. The RTX 4060 Ti ran at 3840 × 2160 under a headless GNOME Shell at loads of 1.1 to 8.5, with another agent's
players on the same GPU at times.

On release prismarine9, without kept draws:

| Window | Buckets a run | M2 Pro main | M2 Pro tables | RTX main | RTX tables |
|---|---|---|---|---|---|
| S1's fair | 880 to 121 | 4.4/10.1, 4.0/9.2 | 2.8/6.4, 2.6/5.5 | 8.7/15.7, 8.1/14.4, 8.7/15.6 | 4.5/8.3, 4.5/9.0, 4.1/8.1 |
| S1's montage | | 5.7/11.6, 6.0/11.9 | 3.5/7.3, 4.2/9.0 | 11.3/12.7, 11.8/13.4 | 10.4/11.5, 8.1/11.9 |
| S1's chasm | 359 to 209 | 2.5/4.8, 2.9/5.7, 2.6/5.4 | 3.0/5.7, 2.1/4.4, 2.7/5.0 | 5.1/10.4, 5.5/11.1, 6.5/13.0 | 4.4/7.0, 4.6/8.6, 4.2/7.7 |

On engines with patches 0043 and 0044, kept draws on:

| Window | M2 Pro main | M2 Pro tables | RTX main | RTX tables |
|---|---|---|---|---|
| S1's fair | 2.9/7.2, 3.2/9.2 | 2.2/4.9, 2.0/4.6 | 7.7/14.7, 6.6/12.7 | 3.9/6.8, 3.9/7.2 |
| S1's montage | 8.3/10.4, 7.3/10.6 | 3.8/7.5, 3.8/7.9 | 9.3/15.3, 10.0/15.8 | 8.9/10.1, 6.8/14.4 |
| S1's chasm | 2.0/4.0, 1.8/4.2 | 2.1/4.2, 2.0/4.0 | 4.5/7.4, 4.1/7.3 | 3.6/6.0, 3.4/5.5 |
| S2's Fred Town | | | 5.0/8.0, 5.3/7.8 | 5.3/7.9, 5.3/7.8 |

The frame gap of the fair on the RTX went from 10.8 to 13.0 ms at the median to 8.3 to 8.8 ms, from about 80 to about
117 frames a second. The GPU's own time did not grow: at the fair it went from 8.0 to 9.3 ms to 6.9 to 7.7 ms at the
median on the M2 Pro and stayed at 2.1 to 2.5 ms on the RTX.

The check mode of kept draws found records of S1's buckets that differed from fresh ones until a kept bucket also held
the sizes of the pulled buffers and a table bound the array that a place held before past the entries of a frame. With
those it found no record that differs at the fair, the montage and the chasm on the RTX. S2's cliffs had none. At the
fair the runner made about 135 records a run with the tables against 320 on main.

D1 through the build isolate is the reference byte for byte on the M2 Pro with kept draws on. The fair, the montage, the
chasm and Fred Town are main's byte for byte on the M2 Pro with kept draws on and without them. The cliffs are main's
byte for byte without them. On the RTX, D1, the fair, the montage, the chasm, the cliffs and Fred Town are main's byte
for byte without kept draws. D1, the fair, the montage and Fred Town are main's byte for byte with them. The Khronos
validation layer reported nothing over the fair and the montage with kept draws on. On prismarine9 it reported nothing
over the montage and `VUID-vkCmdBindVertexBuffers-bindingCount-arraylength` 10 times as the fair starts, as it does for
main. The evidence is in mcsm's `data/evidence/gpud/`.

Steps 3 and 4 against the step before, with kept draws on, on release prismarine10. The M2 Pro ran its engine
binary, byte for byte the release's, the RTX the release's Linux archive.

| Window | Buckets a run | M2 Pro before | M2 Pro after | RTX before | RTX after |
|---|---|---|---|---|---|
| Step 3, S1's fair | 121 to 102 | 2.1/3.0, 2.4/5.3, 2.8/6.6 | 2.0/4.1, 2.3/4.0, 2.0/3.0 | 4.0/7.8, 4.0/7.0 | 4.0/7.4, 3.7/6.9 |
| Step 3, S1's chasm | 209 to 146 | 1.9/4.0, 1.8/3.9, 2.4/4.6 | 1.9/3.8, 2.0/4.2, 2.6/4.1 | 3.6/6.0, 3.6/5.6 | 3.3/5.0, 3.3/5.2 |
| Step 4, S2's cliffs | main pass 85 to 95, to 60 | 4.5/6.2, 4.4/5.7, 5.1/7.8 | 4.4/5.9, 4.5/6.1, 5.8/9.0 | 7.0/9.9 | 7.1/10.4 |
| Step 4, S2's Fred Town | main pass 73 to 123, to 55 | 3.2/8.0, 2.9/5.1, 3.9/6.9 | 2.8/5.1, 3.8/4.9, 4.6/7.1 | 5.4/8.4, 5.5/8.2 | 5.4/8.7, 5.9/9.4 |

Step 3 made 120 records a run at the fair against 135 and 139 at the chasm against 186. Its record ms fall at the
fair on the M2 Pro and at the chasm on the RTX and stay level elsewhere. Step 4's record ms are level or longer, and
the GPU's own time of Fred Town at the 90th percentile went from 7.0 and 8.4 ms to 9.5 and 10.3 ms on the RTX. S2
records 1,000 to 2,200 draws a run outside its pulled passes. Its 30 to 60 fewer buckets do not show in its record
ms. The check mode found no record that differs with either step. The captures are those of the step before byte for
byte on both machines and D1 is the reference. The validation layer reports over the cliffs and Fred Town the same
`VUID-vkCmdDrawIndexed-format-07753` and `VUID-VkImageMemoryBarrier-oldLayout-01197` with step 4 as without it.

## Steps

Each step is a commit series that lands alone, with its checks and A/B figures.

1. Buckets independent of their ranges, in `prismarine_render`. D1 on the M2 Pro, captures on the RTX.
2. Texture tables in `prismarine_render` and S1's pulled programs in mcsm. D1, captures of the fair, the chasm and the
   treehouse on the M2 Pro and the RTX, the validation layer over a window, A/B of record ms and frames a second at the
   fair and the chasm on both machines.
3. S1's caster and occlusion programs read their depth members from the material rows, in mcsm.
4. Tables for S2's programs: measured and not taken.
