# Instance tables

This spec makes the CPU cost of a pulled pass follow what changed in it, not what it holds. The rows of a pulled pass,
its instance rows, object rows and material rows, stay at places on the GPU from frame to frame. A frame writes the
rows of the draws that joined the pass and the rows bound by role whose bytes changed. Each frame's buffers take only
the bytes written since they were last filled. The culls read the pass's members, one entry per draw in the
plan's order, which point into the tables. Later steps share one table among the passes of a frame and let the plan
carry the table's changes in place of each pass's draws. The game that uses prismarine has the design of its builder
in its own spec, mcsm's `docs/superpowers/specs/2026-12-14-scene-instance-tables-design.md`.

## Measured costs

A perf profile of mcsm's UI thread on the RTX 4060 Ti under Linux at 3840 × 2160, in a heavy town scene with 2,921
draws a frame in pulled passes (1,131 in the main pass, 1,079 in the G-buffer, 454 in the key light's cascades, 148 in
the local lights' shadow maps and 29 in the cinematic shadows), gave `FrameRunner.run` 37 % of the thread's samples.
`_pulledPrepare` took 15.6 % and `_pulledAdd` 10.3 % of them, with `_Bytes.add` at 3.9 % self. The pulled passes
make about 510 indirect draws and 47 dispatches a frame on the GPU. The count of GPU calls is not the cost. The prepare
of each pass is.

The prepare walked every draw of a pass in each frame whose pass object, version or rows changed. A pass whose draws a
builder culls on the CPU changes in nearly every frame of a moving camera. Each draw copied its instance row of 192
bytes, looked up its object and its two material blocks in maps by identity, appended its layer words and set six
fields. A pass that held its draws for two frames was restored whole, which still copied every row and read every
object block again. Each frame then copied all the rows of every pass into that frame's buffers.

## Goals

- A pass whose draws hold costs a check of its draws and the rows bound by role whose bytes changed.
- A pass whose draws changed costs a walk of a few words a draw and the rows of the draws new to it.
- The frame buffers take the bytes written since they were filled, not the tables.
- Frames byte-identical: D1, the capture sets, the plan digests. The Vulkan validation layer stays clean.
- No engine change. Each step goes into main alone and is measured alone.

## Design

### Places

A pulled pass keeps a table of each kind: instance rows at slots of the instance row's stride, object rows at slots of
the object row's stride, material rows and layer words in places of 16-byte units. A draw that joins the pass takes a
slot, the object row of its object block and the material rows of its two material blocks, shared with the other draws
of the same blocks by count and a place for its layer words. It writes its instance row once, with the indices of its
object row, its material rows and its layer words. A draw that leaves the pass gives its places back. A slot or a place
that is given back is taken by the next draw that joins. A block is shared by its identity, the block or the role that
the draw binds.

A draw whose pulled form is made again keeps no slot: it leaves and joins. A cooked scene let go makes every form of its
draws again. The table then starts over.

### Members

The members of a pass are its draws in the plan's order, each with its slot, its bucket and its cluster base, four
words a member. A walk makes them. The cull runs a thread per member: it reads the instance row at the member's slot,
tests its sphere and appends its clusters to the member's bucket. A cluster holds the slot. The vertex stage reads the
instance row at the slot, as it read the row at the instance's place before.

The members keep the order of the threads and the buckets of the walk that each frame made before. A pass that keeps the
plan's order places each member's clusters at its cluster base. Other passes append them, as before. The slots are not
in the plan's order. Nothing reads them in order.

The cascade cull reads the members the same way. The box of each row's mesh is kept at its slot.

### Walks

A prepare compares the draws of the pass with those of its last walk: the same pass object at the same version with the
same rows, or the same draw objects in the same order. A pass whose draws hold keeps its members, buckets and the draws
left to their records. The prepare then writes only the rows bound by role. A pass whose draws changed is walked: each
draw finds its bucket as before, its slot by its draw object and its member. The draws that the walk did not find leave.

| Prepare | Work |
|---|---|
| Draws hold | The rows bound by role whose bytes are not the bytes that they hold, the buckets' ranges |
| Draws changed | The walk, the rows of the draws new to the pass, the rows bound by role, the buckets' ranges |
| A cooked scene let go, or a material role that no longer fits its place | Every draw joins anew |

A row bound by role is written again when the frame's bytes of its role are another object than the bytes that it
holds. A plan without `fixedBlocks`, such as a plan built on the same isolate, may write new bytes into the same object.
Its role rows and object rows are then written in every frame.

### Changed ranges

Each table keeps the byte ranges that changed in its last four prepares, with the prepare that changed each. A frame's
buffer of a table remembers the prepare that it was last filled at. The prepare of a frame copies into its buffer the
ranges of the prepares after that, or the whole table when the buffer is new, the table started over or the ranges are no
longer kept. A prepare that writes more than 48 ranges keeps one range over all of them. A range is copied from a view
of the table that is kept for that range.

The three frames in flight keep three buffers of each table, as the pulled buffers were kept before. The buffers stay
host-visible. A device-private table with uploads (flutter_gpu G20) would be one buffer. Its uploads would change
rows that a frame in flight still reads.

### One table for a frame

The pulled passes of a frame share one set of object and material rows with their layer words (`_SharedRows` in
`runner_pulled_shared.dart`). A block that draws of several passes bind has one row. A moving object's row is written
once a run, at the run's first pulled prepare, not once in each pass that draws it. The instance rows, the members, the
buckets and the culls stay per pass. The bucket and cluster words of an instance row are its pass's. A game whose
passes make their own draw objects has no draw object in two passes. Each pass's prepare begins a prepare of
the shared rows, whose changed ranges are kept for the prepares of more than three runs. Each frame's buffer of the
shared rows takes the ranges written since it was filled, at every pass's prepare. A buffer that a later pass of a run
grows is kept until its set's next run, as the passes before it bound the old one. A cooked scene let go or a material
role that no longer fits its row starts the shared rows over. Every pass then gives its draws their places anew.

### The table in the plan

A later step lets a plan carry a table of instances in place of the draws of its pulled passes. The builder gives each
instance its draw objects by pass and a stable id. The codec sends the instances that joined, changed or left. The
reader applies them to the runner's tables. A pass lists its members by instance id. The builder then sends a pass only
when its members change. The runner walks only the members that the message changed. This step follows the game's
builder steps that keep the members of a pass while the agents hold.

## Correctness

- A member's instance row, object row and material rows hold the bytes that the frame's row at its place held before.
  Only the indices that point into the tables differ. The pixel and vertex stages read the same values.
- The threads of the cull run in the order of the members, the order of the draws before. The buckets, their order and
  the cluster bases are those of the walk that each frame made before.
- A frame in flight reads its own buffers. A frame writes only the buffers of the frame three runs before it, as before.

## Steps

1. The places, the members, the walks and the changed ranges in `prismarine_render`, with the culls that read members in
   the game. D1, captures of the game's heavy scenes on the M2 Pro, the allocation lint and A/B pairs of the record ms
   and the prepare's counts on the M2 Pro.
2. One table for a frame.
3. The table in the plan, in `prismarine_frame` and `prismarine_render`, after the game's builder steps.

## Results

Step 1 against the pin before it, in release-player pairs of mcsm on the M2 Pro at 1920 × 1080, at loads of 6 to 14.
The record ms at the median/90th/99th percentile went from 3.38/5.24/9.21 and 3.17/5.14/8.98 to 2.79/4.68/8.87 and
2.76/4.75/8.52 in the heavy town scene, from 3.47/5.04/9.81 to 3.03/4.21/6.46 in a second town and from 1.56/2.78/6.88
and 1.64/2.35/5.02 to 1.09/1.85/3.72 and 1.07/1.83/4.88 in a courtyard of the game's other renderer. A pass's prepare
went from 0.138/0.493 to 0.029/0.055 ms at the median/90th percentile in the heavy town. A frame there at the median walks
no pass, writes no row of a new draw and 12 rows bound by role and copies 11 KB. The game's D1, its captures with their
events and audio and the check mode of kept draws, 1.93 million compares, show no difference. The figures are in mcsm's
`docs/areas/perf.md` "The pulled passes' kept rows".

Step 2 in release-player rounds of mcsm on the M2 Pro at 1920 × 1080 with the pacer off, against step 1 with the game's
builder steps between. In the courtyard of the game's other renderer, whose material blocks are roles in each of its
pulled passes, the role rows written a frame went from 4 (37) to 2 (13) at the median (mean), the bytes copied from 50
(110) to 23 (61) KB and a run's pulled prepares from 0.27/0.51/1.99 to 0.24/0.44/1.77 ms at the median/90th/99th
percentile. In the two towns most role rows are instance rows of one pass and stay as they were. The game's captures of
three windows with their events and audio, its D1 and the check mode of kept draws, 2.09 million compares, show no
difference. The figures are in mcsm's `docs/areas/perf.md` "The skin tables and the shared rows".
