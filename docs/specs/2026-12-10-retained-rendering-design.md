# Retained rendering

This spec makes the recording of a frame cost what changed in it, not what it holds. A draw that the runner recorded
in an earlier frame and that binds the same things is sent again by the engine from a kept record, in one call for a
run of such draws, without the runner's Dart walk over its bindings and without the engine's own walk. On Vulkan the
descriptor sets of such draws are kept across frames. Integer ids come before this work and GPU-driven drawing after
it. The order is a decision of the owner of mcsm, recorded in mcsm's `docs/memory/state.md`.

## Measured costs

The figures are from mcsm on the workstation's RTX 4060 Ti under Linux and Vulkan at 3840 × 2160, on release
prismarine9, with the evidence in mcsm's `data/evidence/engrec/`.

| Scene | Record a frame | Engine and driver in it | Driver alone |
|---|---|---|---|
| S2's cliffs | 8.0 ms | 2.33 ms | 0.92 ms |
| S2's town | 7.3 ms | 2.42 ms | 0.92 ms |
| S1's fair | 9.1 ms | 2.66 ms | 0.78 ms |

- S2 records 83 to 85 render passes and 900 to 1,800 draws a frame. S1's fair records 656 draws, nearly all of
  them indirect draws of pulled buckets.
- A pulled bucket costs about 8 µs, 3.8 µs in Dart and 4.1 µs in the engine and the driver. It makes 27 calls into
  the engine: a clear of the bindings, nine pipeline-state setters, about 13 storage buffers, the uniform blocks,
  textures and samplers, and the indirect draw.
- On Vulkan each draw stages every binding again, builds the key of its descriptor set as a vector of words, hashes it
  and looks it up in a cache of the pass. The cache ends with the pass. A bucket's cluster view has an offset and a
  length of its own, so nearly every bucket allocates and writes a new set in every frame. The retained bindings of
  `lib/gpu` (patch 0002) are for Metal only.
- Pass set-up costs 4 to 5 µs a pass, about 0.35 ms a frame of S2.
- The runner's other record work is `FrameRunner._drawNew` at 1.6 to 1.7 ms, collections at 1.0 to 1.4 ms and the
  pulled prepare at 1.8 ms at the fair.

A probe of the runner counted, in each run, the draws that are the same object as a draw of the last run in the same
pass and bound nothing that changes from run to run, with their share of the time that the runner spent in its draws.
It ran on the RTX over the same windows, with roles counted as steady, as they are with the places below.

| Scene | Draws a run | Buckets among them | Could be sent again | Their share of the draw time | Passes with a changed draw |
|---|---|---|---|---|---|
| S2's cliffs | 840 to 1,460 | 100 to 160 | 96 to 97 % | 75 to 79 % | 3 of 81 to 106 |
| S2's town | 1,130 to 2,150 | 60 to 120 | 99 % | 90 to 92 % | 1 to 3 of 61 to 95 |
| S1's fair | 740 to 1,100 | 680 to 1,020 | 72 to 82 % | 66 to 75 % | 3 of 27 |
| S1's chasm | 410 to 440 | 370 to 410 | 83 to 92 % | 80 % | 2 to 4 of 27 to 28 |

At the fair a fifth of the buckets changed in each run. A bucket whose first cluster moved, since a bucket before it in
the pass grew, binds its cluster view at another offset. The evidence is in mcsm's `data/evidence/ret/probe/`.

## Goals

- A draw whose record from an earlier frame still holds costs well under a microsecond of the UI thread on Metal and
  on Vulkan. Its Dart cost is a check of a few words and its share of one engine call.
- A frame in which nothing changed but the camera, the poses and the role blocks records each pass in a handful of
  engine calls.
- Frames stay byte-identical: D1, the capture sets on Metal and on Vulkan, the plan digests and the corpus.
- The Vulkan validation layer stays clean.
- Every step lands alone and is measured alone: record ms, the UI thread's busy time and frames a second at
  S2's cliffs and town and S1's fair and chasm.

## Not in scope

- Game logic in another language, memory shared between isolates and more isolates.
- GPU-driven drawing: multi-draw indirect, `drawIndirectCount`, bindless materials. They come after this work and
  build on it, see "Later steps".
- The pulled prepare's own cost. It stays as it is. Its buffers become entries of the frame table.

## Design

Three parts work together.

1. **Kept draws in the engine.** `lib/gpu` keeps a record of each draw that a pass sends while a list records. A
   record holds everything that the draw sent: the Impeller pipeline, every binding of every kind with its stage and
   slot, vertex and index buffers, counts, the indirect argument buffer, the first instance, the stencil reference,
   the viewport, the scissor and a viewport array. A replay sends chosen records again to a pass through the same
   encoder calls and appends them to the list that the pass records into. Patch 0008 kept draws without storage
   buffers, texel buffers, separate textures and samplers and indirect draws. This work extends it to every kind.
2. **Frame tables.** Some buffers take turns from frame to frame: the uniform ring's blocks, the plan's buffers and
   the pulled buffers. A record refers to such a buffer by its place in a table that the runner gives the pass. A
   replay takes the buffer at that place in the table of the frame that replays it. Role blocks, such as the camera
   block, get a fixed place in each frame's ring. A draw that binds a role therefore binds the same place in every
   frame, and only the bytes there change.
3. **Kept records in the runner.** The runner keeps last frame's list of each pass. A draw that is the same object as
   one recorded in the last frame, whose record had only steady bindings and whose frame stamps hold, is replayed. The
   draws of a pulled pass are its buckets. A check mode records every draw and compares it with the record that it
   would have replayed.

On Vulkan a fourth part makes a replayed draw cheap in the engine as well.

4. **Descriptor sets kept across frames.** The context keeps each descriptor set by its layout and the ids of the
   resources it holds. These ids are not reused. A set made in one frame serves every later frame that binds the same
   resources.

### Kept draws

A `DrawList` of patch 0008 becomes a list of shared, immutable records. A record is made once, when a draw is sent
while the pass records, and is shared by every list that holds it after. A replay into a recording pass appends the
same record. A frame in which all draws of a pass were replayed then makes no record and copies no binding.

| Part of a record | Contents |
|---|---|
| Pipeline | The `RenderPipeline` and the Impeller pipeline that the draw used. The record keeps both alive. |
| Uniform blocks | Stage, slot with metadata and buffer reference. |
| Textures with samplers | Stage, slot with metadata, texture and sampler. |
| Storage buffers | Stage, slot and buffer reference. |
| Texel buffers | Stage, slot, buffer reference and format. |
| Separate textures and samplers | Stage, slot and texture, or the sampler. |
| Vertex and index buffers | Buffer references, the index type. |
| Draw | Element and instance counts, the first instance, or the indirect argument buffer and whether it is indexed. |
| Fixed state | Stencil reference, viewport, scissor or the viewport array. |

A buffer reference is a buffer view, or a place in the frame table with an offset and a length. The pipeline-state
setters of the pass do not reach the record: their effect is the Impeller pipeline.

A replay sends records `first` to `first + count - 1` of a list in order. On Metal the encoder keeps bindings between
draws and a replayed draw sends only what differs from the draw replayed before it, as patch 0008 does. On Vulkan a
replayed draw goes through `RenderPassVK` as a recorded one does and, with part 4, binds a kept set. After a replay the
pass sends its own bindings again with its next draw. The binding maps and the pipeline state that the app set on the
pass are not changed by a replay, so a draw after a replay binds as it would have after the replayed draws' records.

The records of a pass do not depend on its render target. A list replays into any pass whose attachments have the
formats and sample count of the pass that recorded it, since the Impeller pipeline is made for these.

`DrawList_PrismarineSame(a, i, b, j)` compares two records. It returns 0 when they send the same things, after the
frame table of each is resolved to places, or the number of the first part that differs. The runner's check mode uses
it.

### Frame tables

`RenderPass_PrismarineSetFrameTable(pass, buffers, count)` gives the pass the buffers of this frame that take turns,
in an order that the runner keeps the same from frame to frame. While a pass records, each buffer that a binding names
is looked for in the table. A found buffer is kept as its place. A replay resolves each place in the replaying pass's
table. A place past the end of that table fails the replay of that draw, which the runner then records.

The runner's table has 8 places for the uniform ring's blocks of this frame, 5 for the pulled buffers of the pass
(instances, objects, materials, arguments and clusters) and one for each of the plan's buffers in the order of their
first use, at most 64 in all. The table is set once a pass.

### Roles at fixed places

The uniform ring gives each frame role a place at the start of the first block of each frame. A role keeps its place
while its bytes and the declared sizes of the blocks that bind it fit the space it has, which grows to the largest of
them rounded to the uniform alignment. The run writes the bytes of each role of `FramePlan.frameBlocks` into its place
before any draw, with zeros after them up to its space, and the bytes of a role that the plan does not give as zeros.
A view of a role is its place with the declared size of the block. This is the bump allocation's view of the same bytes
at another offset, so the frames stay the same. A role that does not fit makes the places again, raises the role
generation and the next frame's places are laid out anew.

### Kept records in the runner

A pass of a plan with `fixedBlocks`, on a runner with `keepBlocks`, keeps records. The runner keeps two lists per pass,
last frame's and this frame's, and swaps them after the pass. Each recorded draw or bucket keeps its place in the list
and whether its record is steady.

A record is steady when no binding of the draw changes from one frame to the next while the draw is the same object.
The runner marks a record unsteady while it records the draw when one of these happens.

- A block that is not a role goes into the ring of this frame. In the next frame such a block goes into the block store,
  at another place.
- An inline byte block gets a new buffer, or a grown block's buffer.
- A texel buffer binds the bytes of a role. These change buffer with the role's bytes, so such a draw is not kept.

A draw is replayed when all of these hold.

- It is the same `DrawPlan` object as a draw that the last frame recorded in this pass, or, in a pulled pass, the same
  bucket with the same first draw, first cluster, cluster count and the same lengths of the pulled views.
- Its record is steady.
- The frame stamps hold: the texture generation (`_texGen`), the plan buffers' generation, the block store's epoch, the
  role generation and the pulled forms' epoch.

Consecutive replayed draws go to the engine as one replay. A draw that is not replayed is recorded as today and closes
the run before it. The Dart work of a replayed draw that does not reach the engine still happens: the stencil copy's
bookkeeping of each draw.

The runner keeps no records while `PRISMARINE_RENDER_TRACE` logs each draw.

`PRISMARINE_KEPT_DRAWS` selects the mode. `off` records every draw as before. `check` records every draw, compares the
record of each draw that it would have replayed with the record just made and logs the first difference of each pass,
once. The default is on where the engine has kept draws.

### Descriptor sets on Vulkan

`ContextVK` gets a set cache. Its key is the set layout, the key of the pipeline and, for each write, the binding,
the descriptor type and the ids of its resources, with a buffer's offset and range and an image's layout. A buffer gets
an id when it is made, as a texture source has since patch 0017. A sampler is the context's own object for the life of
the context. A texel buffer view is identified by its buffer's id, its range and its format. A dynamic uniform
buffer's offset is not in the key, as in patch 0018.

A cached set is written once and not changed. A command buffer that binds it tracks it, and the set goes back to the
cache's own pools once the cache and every such command buffer let it go. The cache lets a set go when no pass found it
in its last 4,096 passes, checked every 1,024 passes. The pools are the cache's, apart from those of the command
buffers.

A draw builds the key of its writes and looks the set up, unless the draw before it in the pass had the same key.
The cache is off unless `PRISMARINE_VK_KEPT_SETS=1`. On the RTX 4060 Ti it gave the same frames byte for byte and
recorded a frame 10 to 25 % slower in mcsm's windows: the lookup under a mutex, the longer key and a shared pointer
per draw cost more than the sets that a pass wrote. Impeller's own passes keep the sets of their command buffer.

Draw records would let a replayed draw skip its bindings. The first replay of a kept draw makes the backend's record:
the pipeline, the kept set with its dynamic offsets, the vertex and index buffers and the counts or the indirect
arguments, with the objects that its bindings hold. The kept draw keeps that record for the buffers that its places
held, up to four sets of them, and a later replay with the same buffers binds only the pipeline, the set and the
buffers that the pass does not hold already. Patch 0044 has them, off unless `PRISMARINE_VK_DRAW_RECORDS=1`: on the RTX
4060 Ti replays from records gave other frames than replays through the bindings, while a check of every record
against a fresh one found them equal apart from the handle of a set made again. The open causes to look at are the
lifetime of a record against the command buffers in flight (a record is tracked once a pass by the address of its
object) and a kept set that the cache let go while a record held it.

### Metal

A replay on Metal goes through `RenderPassMTL` with the binding cache of patch 0010. Indirect command buffers are not
used: they cannot set textures or samplers without argument buffers, which needs a change of every pipeline's
shaders.

### Windows

Windows runs Vulkan through the same Impeller backend. Nothing is specific to it.

## Flutter GPU

flutter_gpu gets patch G21.

```dart
/// Records of draws, kept by the engine. A list records while a pass has it
/// as its recording list.
final class DrawRecords {
  DrawRecords();
  int get length;
  void clear();
  /// Returns 0 when record [i] of this list sends what record [j] of [other]
  /// sends, else the number of the first part that differs.
  int same(int i, DrawRecords other, int j);
}

extension PrismarineRenderPassKept on RenderPass {
  /// Gives the pass the buffers of this frame that take turns. A null entry
  /// is a place without a buffer in this frame. [scratch] holds the pointers.
  void setFrameTable(List<DeviceBuffer?> buffers, Uint64List scratch);
  /// Appends each draw that follows to [into], until [stopRecording].
  void record(DrawRecords into);
  void stopRecording();
  /// Sends records [first] to [first] + [count] - 1 of [from] again.
  /// Returns the number of records sent before one failed.
  int replay(DrawRecords from, int first, int count);
}

bool get prismarineKeptDrawsSupported;
```

Every call but the making of a list is a leaf call. The engine reports feature bit 262144 for kept draws on Metal and
Vulkan.

## Correctness

- A record holds references, not contents. The bytes behind a buffer may change between frames, as role places and
  pulled buffers do. A replay reads what they hold when the GPU runs it, as a recorded draw does.
- A record keeps its buffers, textures, samplers and pipelines alive. A buffer that the runner releases with
  `prismarineRelease` stays alive while a list holds it.
- A replayed draw binds what its record bound. The runner replays a draw only when its own walk would bind the same.
  The check mode proves this for a run: every replayed draw's fresh record is the same as its kept one.
- The frames are compared byte for byte on Metal and on Vulkan, with kept draws on, in check mode and off.

## Results

The record ms of a frame at the median, kept draws off against on in the same build, back to back. The Mac is an M2
Pro on Metal through the machine's measure lock, two rounds each. The RTX 4060 Ti is on Vulkan at 3840 × 2160 with the
kept sets and the draw records off, two rounds each, with another agent's players on the same machine at times.

| Window | M2 Pro off | M2 Pro on | RTX off | RTX on |
|---|---|---|---|---|
| S1's fair | 4.3, 4.6 | 3.4, 3.6 | 9.4, 9.2 | 8.3, 7.9 |
| S1's chasm | 3.2, 3.3 | 2.8, 2.8 | 5.9, 5.1 | 5.4, 5.3 |
| S2's cliffs | 4.8, 4.8 | 4.5, 4.5 | 9.2, 8.9 | 9.7, 9.1 |
| S2's town | 4.4, 3.6 | 3.6, 3.9 | 8.1, 8.2 | 6.2, 6.7 |

On the RTX the 90th percentile of the town grew from 12.6 and 12.4 ms to 16.9 and 14.1 ms: a frame whose stamp moved
records every draw again and makes a record of each, which costs more than a frame without kept draws. On Vulkan a
replay still makes every binding and looks its set up, and the gain is the Dart walk alone. Draw records or secondary
command buffers are the step that removes the engine's part.

The frames: D1 through the build isolate with kept draws on is the reference byte for byte on the M2 Pro, and D1, the
town, the cliffs and the fair are byte for byte with kept draws on against off on the RTX. The check mode found no
record that differs in any of the four windows on either machine.

## Composition

- **Integer ids.** The runner's keys are draw objects and buckets, which stay. Where integer ids replace a map of the
  runner, a kept place becomes an index in an array of the same length.
- **GPU-driven drawing.** It replaces a pass's buckets with a few multi-draw indirect draws over bindless materials,
  and it builds on these parts without undoing them.
  - A multi-draw indirect draw is one kept draw. Its patch adds the count buffer, the largest count and the stride to
    `KeptDraw` beside `indirect`, as buffer references like the others, and to `CompareKeptDraws`. A replay then
    sends `vkCmdDrawIndexedIndirectCount` on Vulkan and the indirect draws of an indirect command buffer or a loop of
    indirect draws on Metal.
  - The draw data of a frame, the instance rows, the arguments and the counts, is in buffers that take turns between
    frames, at places of the frame table. A kept draw then stays the same while the data changes.
  - The roles at fixed places are the per-frame constants that every draw reads.
  - The kept descriptor sets serve the sets that bind the same resources each frame. A bindless texture table is one
    set that the frames change in place, with update-after-bind descriptors. It does not go through the cache, whose
    sets are not changed once written, and its patch gives it a set of its own beside them.
  - The check mode of the runner compares the records of the new draws as it does those of buckets.

## Later steps

- **Secondary command buffers on Vulkan.** A pass whose every draw is replayed could execute one kept secondary
  command buffer. The secondary must inherit the render pass and framebuffer of patch 0017's cache, needs
  `SIMULTANEOUS_USE` or one buffer per frame in flight and a pass whose only content it is. Every dynamic offset and
  every buffer that takes turns would be fixed in it. The kept sets leave a replayed draw at a few Vulkan calls, so
  this step is taken only when the measurements after part 4 show that those calls still matter.
- **Replays across passes.** A pass of S2's post chain that binds the same targets each frame is one draw. Its set-up
  is the cost, not its draw.

## Steps

Each step is a commit series that lands alone, with its checks and A/B figures.

1. Engine patch 0043, kept draws of every kind with frame tables and the compare, and flutter_gpu G21. gpu_smoke
   checks a replay of each kind of binding against the recorded draw, byte for byte, on Metal and on Vulkan. Nothing
   uses it yet.
2. The runner: roles at fixed places, frame tables, kept records and the check mode. Measured on the Mac and on the
   RTX with the engine of step 1.
3. Engine patch 0044, descriptor sets kept across frames on Vulkan and draw records, both off by default after
   their measurements on the RTX.
4. Vulkan: draw records that give the frames of replays through the bindings, or secondary command buffers for
   passes whose draws are all sent again. A replay on Vulkan without them makes every binding, builds the key and
   looks the set up as a recorded draw does, which left mcsm's record time on the RTX where it was.

Steps 1 and 3 need an engine release, which the owner makes. Step 2 runs on a locally built engine until then and on
an engine without 0043 records every draw as before.
