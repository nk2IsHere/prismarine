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

4. **Draw records on Vulkan.** A kept draw keeps the backend's record of each set of buffers that its places held: the
   pipeline, a descriptor set of its own and the buffers. A replay with the same buffers binds the record's set and
   draws, without making the bindings again.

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
replayed draw goes through `RenderPassVK` as a recorded one does the first time and, with part 4, draws from its
record after. After a replay the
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

The runner's table has one place for the buffer of the role places of this frame, 5 for the pulled buffers of the pass
(instances, objects, materials, arguments and clusters) and one for each plan buffer that a recorded draw binds, at most
512 in all. A draw that binds a plan buffer without a place makes a record that is not sent again, and the buffer gets a
place in the next run's table. A buffer that only dispatches bind gets no place. A plan buffer that the runner lets go
of keeps its place for a later run whose plan names it again. When the table is full, a new buffer takes the place of
one that the plan has not named since, and the frame stamp moves, since the records made before bind the old buffer at
that place. The table is set once a pass. The engine sorts it by address for the lookup of each binding that a pass
records.

A first form gave every plan buffer a place at its first use and kept it for good. In a town with a crowd, the other
plan buffers of the first 7 runs took 250 places, and the skinning output that the characters' draws bind had none. Its
views are kept per frame slot, and the rule that makes a record unsteady for a buffer without a place ran only when a
view was made. The records of the skinned draws were then steady while they bound the output of the frame that recorded
them, and a draw sent again showed the pose of an earlier frame.

### Roles at fixed places

The uniform ring gives each frame role a place in buffers of their own, three in turn as the plan's buffers are. A
role keeps its place
while its bytes and the declared sizes of the blocks that bind it fit the space it has, which grows to the largest of
them rounded to the uniform alignment. The run writes the bytes of each role of `FramePlan.frameBlocks` into its place
before any draw, with zeros after them up to its space, and the bytes of a role that the plan does not give as zeros.
A view of a role is its place with the declared size of the block. This is the bump allocation's view of the same bytes
at another offset, so the frames stay the same. A role that does not fit makes the places again, raises the role
generation and the next frame's places are laid out anew. Place buffers that grow are made again with the places.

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
  bucket with the same first draw, place among the buckets and arrays, after the GPU-driven drawing design's buckets
  independent of their ranges. A pass that the plan sends anew with the same draws, such as a pass whose attachment
  moved to another layer, takes over the records of the last frame's pass of the same name while the formats of its
  attachments are the same.
- Its record is steady.
- The frame stamps hold: the texture generation (`_texGen`), the plan buffers' generation, the block store's epoch, the
  role generation and the pulled forms' epoch.
- The runner still keeps the inline buffers that its record binds. It lets go of an inline buffer that no run bound or
  sent again from a record for 8 runs, and a fresh record would bind the buffer made anew for the same bytes.

Consecutive replayed draws go to the engine as one replay. A draw that is not replayed closes the run before it and
is drawn with or without a record.

- A draw object in its first run is drawn without a record and without an entry of the runner. A plan that makes
  some of its draws anew in each run, as mcsm's S2 builder does at times for a few seconds with about 2,300 draws a run
  at Fred Town, then pays for them what it pays with kept draws off.
- A draw that the last run drew in this pass is recorded, unless the run made its budget of records: 64 more than the
  draws that the last run sent again. A draw beyond the budget is drawn without a record and recorded in a later run.
  After a stamp moved, the records spread over a few runs and the budget doubles in each of them.

A draw without a record skips the bookkeeping of its binds: the places of plan buffers and the sizes that records depend
on. A record costs more than a draw without one, the engine's copy of the bindings and the runner's entry. When every
draw was recorded again in each run that the plan made its draws anew, or after a stamp moved, such runs recorded slower
than with kept draws off: at Fred Town on the RTX 4060 Ti the 90th percentile of the record went from 12.6 and 12.4 ms
to 16.9 and 14.1 ms. The Dart work of a replayed draw that does not reach the engine still happens: the stencil copy's
bookkeeping of each draw.

The runner keeps no records while `PRISMARINE_RENDER_TRACE` logs each draw.

`PRISMARINE_KEPT_DRAWS` selects the mode. `off` records every draw as before. `check` records every draw, compares the
record of each draw that it would have replayed with the record just made and logs the first difference of each pass,
once. The default is on where the engine has kept draws.

### Draw records on Vulkan

A replay through the bindings on Vulkan stages every binding, builds the key of its descriptor set as a vector of
words, hashes it, looks it up in a cache of the pass and allocates and writes a set from the command buffer's pool when
the pass has none. A draw record of patch 0044 removes that work from a replayed draw.

The first replay of a kept draw with the buffers that its places hold in this frame goes through the bindings and
makes the record. The draw's descriptor set then comes from pools of the context and not from the command buffer's
pool. The record keeps it with the pipeline, the dynamic offsets, the vertex and index buffers, the counts or the
indirect arguments and the buffers, texture sources and texel views that the bindings hold. The kept draw keeps the
record with the addresses of the buffers at its places. A later replay whose places hold the same buffers binds the
pipeline, the set and the vertex and index buffers that the pass does not hold already, then draws. A record holds its
buffers. No other buffer then takes their address while the record stands.

A kept draw keeps up to four records, the oldest replaced first. The role places, the plan's buffers and the pulled
buffers take turns over three frames. A draw then has three records. The ring's blocks take turns over four frames and
the role places were in them at first, which made twelve sets of buffers for a draw that binds a role and a plan
buffer and a record made in a fifth of the replays at a S2 town. The role places have three buffers of their own for
that.

A command buffer that binds a record tracks it once a pass. A pass has a serial that no other pass gets. The
record keeps the serial of the last pass that tracked it. A set goes back to its pool when its record goes, after
the last command buffer that bound it. A pool keeps the count of its live sets. A set goes to the first pool
with room.

`PRISMARINE_VK_RECORD_CHECK=1` draws a replay that would draw from a record through the bindings and compares the
record that this makes with the kept one: the pipeline, the descriptors of the set by handle, offset, range and
layout, the dynamic offsets, the buffers and the counts.

A first form kept the descriptor sets of every draw in a cache of the context, keyed by the ids of their resources,
and its records bound the cached sets. On the RTX 4060 Ti the cache recorded a frame 10 to 25 % slower in mcsm's
windows: the lookup under a mutex, the longer key and a shared pointer per draw cost more than the sets that a pass
wrote. With records its replays gave other frames. The Khronos validation layer reported a set that a recording
command buffer had bound as written again (VUID-vkCmdBindDescriptorSets-commandBuffer-recording). The sets of records
are their own since.

### Kept passes on Vulkan

A pass whose every draw is sent again from the records of the last run is sent as one kept unit on Vulkan, a secondary
command buffer that the engine recorded in an earlier frame. The replay of each of its draws through the engine and
the driver's calls of the draw then go away. The runner's walk over the draws stays.

The figures are from mcsm on the RTX 4060 Ti under Linux at 3840 × 2160, in a free walk through a town with a crowd at
about 94 frames a second, on engine patch 0051. The evidence is in mcsm's `data/evidence/seccb/`.

- A run records 55 to 61 render passes. In 54 to 60 of them every draw is sent again, with 400 to 560 of the 690 to
  760 draws sent again in a run. One shadow pass with about 455 draws holds most of them. Most of the other such passes
  hold one draw. The two pulled passes of the scene are not among them, since some of their buckets move.
- The UI thread spent 1.26 ms a frame in Vulkan calls, measured by a layer of our own that times each call. The draws
  of the render passes took about 0.45 ms of it: 950 pipeline binds, 1,070 descriptor set binds, 800 vertex and index
  buffer binds, 135 viewports and 690 draws. The 61 render passes took 0.22 ms in their begins and ends. The 380
  compute dispatches took about 0.5 ms with their descriptor set writes, pipeline binds and barriers.
- In the samples of the UI thread the engine's replay of a draw from its record took about 7 %: the replay of each
  draw 3.6 %, the bind of its draw record 1.3 %, the buffers of the frame table 1.5 % and their resolve 0.5 %. The
  driver took 14.4 % in all.

A pass is sent whole when all of these hold.

- At the end of the pass the records that the runner would send are the whole list of the last run, from its
  first record on. The runner sent no draw of the pass before them.
- The list holds at least 16 records. A pass with fewer draws costs about as much with a kept unit as with replays.
- The engine has recorded nothing into the pass yet. `RenderPassVK` begins its Vulkan render pass at its first
  command and not when it is made. A whole replay begins it with the contents of secondary command buffers and
  executes the kept unit. Any other first command begins it inline as before. A pass that sends nothing begins and ends
  with its clears.

Otherwise the runner sends the run of records with a replay as before.

`PassRecords` holds the kept units of a pass, up to four, the oldest replaced first. A unit holds the buffers that the
frame table places of the list's records held when it was recorded, the render pass and the framebuffer. A replay with
the same buffers, render pass and framebuffer executes its unit. Else it records a unit: the replays of the list's
draws go into a new secondary command buffer, each drawn from its draw record or making one, whatever the number of
its replays before. A draw that has no draw record for the buffers of this frame makes one. A draw that cannot have a
draw record, such as a draw with input attachments, fails the whole replay. The runner then sends the run as before. The
`PassRecords` then refuses the list without a try until its records change. In the walk of the measurements 71 lists
were refused in about 4,000 runs.
The buffers of the role places, of the plan and of the pulled passes take turns over three frames. A pass then has
three units. The units compare the list's draws with theirs by their records and are dropped for a list of other
records.

A unit's command buffer is allocated from a command pool of its own, which goes with the unit. It is begun with
`RENDER_PASS_CONTINUE` and `SIMULTANEOUS_USE` and inherits the render pass and the framebuffer. It sets the whole
target as viewport and scissor and the stencil reference 0, as an inline begin does. It holds the draw records that its
draws bind and the kept draws, which hold the pipelines. The command buffer that executes a unit tracks it.

`PRISMARINE_VK_PASS_CHECK=1` compares, at each execution of a unit, the draw record that each draw would draw from in
this frame with the one that the unit binds. It logs the counts. Kept passes have no switch in the runner. They are on
wherever the engine has them. Metal has no such unit, since indirect command buffers cannot set textures or samplers without argument
buffers.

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

Kept passes add patch G25.

```dart
/// The kept units of a render pass whose draws are all sent again.
final class PassRecords {
  PassRecords();
}

extension PrismarineRenderPassWhole on RenderPass {
  /// Sends every record of [from] as the whole content of this pass, from a
  /// unit of [into]. Returns false and sends nothing when the pass sent
  /// anything before or a record cannot go into a unit.
  bool replayWhole(DrawRecords from, PassRecords into);
}

bool get prismarinePassRecordsSupported;
```

`replayWhole` is a leaf call. The engine reports feature bit 4194304 for kept passes on Vulkan.

## Correctness

- A record holds references, not contents. The bytes behind a buffer may change between frames, as role places and
  pulled buffers do. A replay reads what they hold when the GPU runs it, as a recorded draw does.
- A record keeps its buffers, textures, samplers and pipelines alive. A buffer that the runner releases with
  `prismarineRelease` stays alive while a list holds it.
- A replayed draw binds what its record bound. The runner replays a draw only when its own walk would bind the same.
  The check mode proves this for a run: every replayed draw's fresh record is the same as its kept one.
- The frames are compared byte for byte on Metal and on Vulkan, with kept draws on, in check mode and off.

## Results

The record ms of a frame, the median and the 90th percentile, kept draws off against on in the same build, back to
back, two rounds each. The Mac is an M2 Pro on Metal through the machine's measure lock. The RTX 4060 Ti is on Vulkan
at 3840 × 2160 with the draw records of patch 0044, with another agent's Dart jobs and players on the machine (load
3.7 to 5.5). The evidence is in mcsm's `data/evidence/ret2/`.

| Window | M2 Pro off | M2 Pro on | RTX off | RTX on |
|---|---|---|---|---|
| S1's fair | 4.2/10.0, 3.6/9.2 | 2.9/8.4, 2.7/8.2 | 8.4/15.0, 8.9/14.5 | 7.7/14.3, 8.0/13.6 |
| S1's chasm | 2.8/5.5, 2.9/5.7 | 2.3/5.0, 2.3/4.7 | 5.9/11.5, 5.6/10.7 | 4.8/8.8, 5.0/9.1 |
| S2's cliffs | 4.6/6.1, 4.4/6.3 | 4.8/6.2, 4.5/6.4 | 8.4/12.0, 8.9/11.6 | 7.8/11.5, 8.0/11.7 |
| S2's Fred Town | 3.7/9.4, 3.0/10.9 | 2.9/5.8, 3.8/5.6 | 7.6/11.5, 6.2/11.7 | 5.7/9.2, 5.6/9.9 |

Fred Town on the RTX had a 90th percentile of 16.9 and 14.1 ms with the first runner, against 12.6 and 12.4 ms off.
For seconds at a time mcsm's plan codec sent every pass of the town anew while it kept the draws. Each run then
recorded every draw again. The codec compared a plan's passes with those of the message before, which was a chunk of
draws of a scene listed ahead of its first frame. It kept passes by their place in the plan, which moved when the
shadow pass of a local light came into view. Messages of draws alone between two frames (`PlanWriter.writeDraws`) and
passes kept by name and place among the passes of that name took the passes sent anew a frame at the town on the M2
Pro from 3.8 to 0.2 and at the cliffs from 11.0 to 0.4. The records of a pass by its name, the draws without records
in their first run and the budget of records brought it under the 90th percentile with kept draws off. The cliffs are
even on the M2 Pro within the noise of the rounds and better at the median on the RTX.

On the RTX a replay through the bindings cost 2.6 µs of the UI thread at the cliffs and a replay from a draw record
1.5 µs.

The frames: D1 through the build isolate with kept draws on is the reference byte for byte on the M2 Pro. D1, the town,
the cliffs, the fair and the chasm are byte for byte with kept draws on against off on the M2 Pro and on the RTX. The
check mode of the runner found no record that differs in the town, the cliffs and the fair on the RTX and in the fair
and the cliffs on the M2 Pro, 50,000 to 475,000 compares a window. `PRISMARINE_VK_RECORD_CHECK` compared 800,000 draw
records at the town and 300,000 at the cliffs with fresh ones and found none different. The Khronos validation layer
reports nothing in D1 with the draw records and in gpu_smoke. At the cliffs and in Fred Town it reported
VUID-vkCmdDrawIndexed-format-07753 and VUID-VkImageMemoryBarrier-oldLayout-01197 with kept draws off and on alike. The
first came from the float zeros that stood in for an unread uint texel buffer. The second came from two storage views
of the shadow atlas in one compute pass, which engine patch 0045 handles. With both fixes the layer reports nothing in
D1, the cliffs, Fred Town, the chasm and the fair on the RTX with kept draws on and off.

A session of 28 minutes in an S2 episode on the RTX kept its RSS within 150 MB of the same session with kept draws off at
each 100 s of game time. 98 % of its replays drew from draw records, 56.7 million against 1.1 million records made.

### Kept passes

The figures are from the walk of the measurements on the RTX 4060 Ti, on the code that culls the key light's casters in
one dispatch, with kept passes on against a switch of the runner that turned them off in the same build, back to back. The switch
is gone since. The frames were
held at the 120 Hz of the display either way. 58 of 59 passes a run had every draw sent again and 2 to 3 of them, with
about 500 draws, went as kept units. In the log mode, over two pairs, a run spent 0.79 ms in replays against 0.95 ms and
0.56 to 0.61 ms in the draws of the whole passes against 0.74 ms. The record took 2.62 and 2.79 ms at the median against
2.85 and 2.84 ms, and the UI thread was busy 0.50 of a core against 0.52. A pass record was made about once in nine
runs, for a list of other draws or for other buffers. The evidence is in mcsm's `data/evidence/seccb/`.

The engine's check compared 1.6 million draws of kept units with their draw records in this frame and found none
different. Captures through the build isolate of D1, the walk and S2's cliffs are byte for byte with kept passes on and
off on the RTX, with 2.7 and 3 kept units a run in the walk and at the cliffs. gpu_smoke passes on Vulkan under the
Khronos validation layer with its synchronization validation and on Metal. The validation layer with its
synchronization validation reports nothing over the walk with kept passes on. D1 on the M2 Pro with the engine of patch
0052 is the reference byte for byte.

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
  - The sets of the draw records serve the draws that bind the same resources each frame. A bindless texture table is
    one set that the frames change in place, with update-after-bind descriptors. A record's set is not changed once
    written. The table's patch gives the table a set of its own beside it.
  - The check mode of the runner compares the records of the new draws as it does those of buckets.

## Later steps

- **Kept units of a part of a pass.** A pass with one new draw among its kept ones, such as a pulled pass with a
  moved bucket, cannot use a kept unit. A pass whose every command is in secondary command buffers could execute a
  unit for each run of kept draws and record the new draws into a secondary command buffer of the frame.
- **Kept compute passes.** A builder that dispatches a cull for each skinned caster made 376 dispatches a frame in the
  walk of the measurements, with 32 blurs and about ten more. The runner's walk over their bindings took about 9 % of
  the UI thread and the driver about 0.5 ms a frame. A compute pass of dispatches that bind only buffers could be sent
  as one kept unit in the same way. One cull over all casters in the builder would remove the dispatches.
- **Replays across passes.** A pass of S2's post chain that binds the same targets each frame is one draw. Its set-up
  is the cost, not its draw.

## Steps

Each step is a commit series that lands alone, with its checks and A/B figures.

1. Engine patch 0043, kept draws of every kind with frame tables and the compare, and flutter_gpu G21. gpu_smoke
   checks a replay of each kind of binding against the recorded draw, byte for byte, on Metal and on Vulkan. Nothing
   uses it yet.
2. The runner: roles at fixed places, frame tables, kept records and the check mode. Measured on the Mac and on the
   RTX with the engine of step 1.
3. Engine patch 0044, the draw records on Vulkan with descriptor sets of their own and the runner's lazy records:
   a draw object's first run without a record, the budget of records, role places in three buffers of their own and
   the records of a pass by its name.
4. Engine patch 0052 and flutter_gpu G25, kept passes on Vulkan with the begin of a render pass at its first
   command. The runner's whole replays.

Steps 1 and 3 need an engine release, which the owner makes. Steps 2 and 3 run on a locally built engine until then,
and on an engine without 0043 the runner records every draw as before.
