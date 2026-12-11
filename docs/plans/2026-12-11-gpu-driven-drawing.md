# GPU-driven drawing: plan

The design is [the GPU-driven drawing design](../specs/2026-12-11-gpu-driven-drawing-design.md). Each step ends with
its checks and lands alone. No step needs an engine release.

## Step 1: buckets independent of their ranges

1. `runner_pulled.dart`: the ranges of the buckets follow one another, the argument record of each bucket's indirect
   draw has its first cluster as its first instance and each bucket binds the whole cluster buffer.
   `_PulledFrameBuffers.put` returns a kept view of the whole buffer of its kind.
2. `runner_kept_draws.dart`: a kept bucket is sent again while it has the same place and arrays. The first cluster and
   the lengths of the views leave the entry.
3. Checks: the runner's tests, the alloc and code_shape lints, D1 on the M2 Pro, captures of D1, Fred Town and the fair
   against main on the RTX.

## Step 2: texture tables

1. `PulledLayout.tablePrefix`. `runner_pulled_tables.dart`: the table of a bucket, the fit of a draw's arrays, the
   placement of the arrays and the layer words, the texture of a place. `_PulledDraw` gets the arrays by layer slot,
   the bytes of the merged header and the size of its program's table. The bucket key of a draw whose pixel program
   reads a table leaves out the arrays.
2. `_pulledAdd`: a draw whose arrays do not fit its bucket's table starts the next bucket of its key, or a run.
   `_KeptRows` copies the tables of its buckets and restores their entry counts.
3. The stage plan binds a table's textures by place. A kept bucket holds the version of its table.
4. mcsm: `bodies/pulled_table.glsl` with 8 places and the switch, S1's five pulled pixel programs through it, and
   `tablePrefix: 'pulledTable'` in S1's layout.
5. Checks: the runner's tests, the lints, D1 on the M2 Pro, buckets a run with the probe at the fair and the chasm,
   captures of D1, the fair and the chasm against main on the M2 Pro and on the RTX, the validation layer over the fair
   on the RTX, A/B of record ms at the median and the 90th percentile and frames a second at the fair and the chasm on
   both machines, two or three rounds each.

## Step 3: per-draw blocks in rows

1. Measure again with the tables: the buckets that per-draw blocks still split. With the tables the fair keeps 44 to
   45 buckets in its shadow maps and 41 in its occlusion. The chasm keeps 98 and 51. With the per-draw blocks in rows
   they would be 10, 28, 53 and 28.
2. S1 in mcsm needs no runner change. `TtDepthParams` holds six members of the material's `MaterialParams` (members 0,
   1, 7, 40, 41 and 42, mcsm's `look_shadow_plan.dart`). `MaterialParams` is S1's material block, which the rows hold
   already. The caster and occlusion draws bind `MaterialParams` in place of `TtDepthParams` and `caster.frag` and
   `occlusion.frag` read the six members from the material rows.
3. `PulledLayout` lists the further blocks of a draw that go into its rows, after the material blocks, with their
   offsets in the instance row. S2's `BufferMeshBatch` of the cascade shadows and S1's `TtShadowInfo` and
   `GlowEmissiveInfo` go through them, with the cook of S2's programs and a reslice of one episode's slice for the
   checks.

## Step 4: tables for S2

1. The library programs of S2's cook read the material inputs through a table and the lightmaps and Enlighten maps of
   a draw become entries.
2. A reslice of one episode for the checks and the owner's live reslice afterwards.
