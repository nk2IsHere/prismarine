# prismarine_render

The package records frame plans of `prismarine_frame` on Flutter GPU. A `FrameRunner` creates the plan's targets and
buffers, then records each pass on one command buffer with each shader's constant blocks, textures, samplers and texel
buffers bound by name. It keeps what stays the same from frame to frame: a draw's pipeline and bindings, the blocks
that do not change and the passes whose retained stamp is unchanged. A storage block that the plan lists as grown
(`FramePlan.grownBlocks`) gets a device buffer with room for half its length again. The next block grown from it writes
only its added bytes into that buffer while the buffer has room. The pools of the cooked scenes and the blocks of 64 KB
or more that the runner keeps across frames go into device-private buffers where the engine writes into them, which
Metal and Vulkan engines with patch 0042 do. A discrete GPU then reads them from its own memory. The buffers that the
runner writes in each frame stay host-visible, as does a plan buffer that a plan fills with initial bytes. A plan buffer
without initial bytes, which only the GPU writes and reads, such as a skinning pass's output, is device-private. On an
RTX 4060 Ti one host-visible copy of a game's skinning output fell outside the card's small host-visible window. The
skinning dispatch then wrote it across the bus in every third frame, 7.5 to 11.3 ms in place of 0.1 ms. The package
needs the engine fork's flutter_gpu, which its pubspec takes from `third_party/flutter_gpu`. `onGpuSubmit` receives
the number of each command buffer that the runner submits, before the submit, for a GPU pass log.

Flutter GPU has no timestamp queries. The runner times a frame from its submit to the completion of its last command
buffer. On Metal and Vulkan with engine patch 0055 the completion is the time at which the backend reported that the GPU
finished. On another engine it is the time of the completion callback, which runs after the work that the UI thread
does at that moment, such as the record of the next frame. `lastGpuMs` counts from the submit and `lastGpuOwnMs` from
the submit or the completion of the frame before, whichever is later. `lastSubmitAt` and `lastDoneAt` give both ends
on the clock of `Timeline.now`. For the GPU time of parts of a frame you set `timedParts` to the passes that start a
part. The runner records each part into a command buffer of its own and submits them in order after the last one.
`lastPartGpuMs` then holds the time of each part of the last finished frame, the part before the first listed pass
first. A part is the time from the completion of the command buffer before it to its own completion, which includes
the latency of the backend's report, a few tens of µs. A part costs one more submit on the CPU.

`run` with `present` ends the frame with a copy of that target into a presentation texture, which is `presented` once
the GPU is done, unless a later frame finished first. Vulkan orders a submission's fence only after that submission's
work, so with two frames on the GPU their completions may come in reverse order, and the earlier picture then stays
behind the later one (`PresentOrder`). A frame writes a copy that no unfinished frame writes, that is not `presented`
and that the screen no longer reads. You call `showing` with the copy that each screen frame paints. A frame loop that
paints the newest picture skips one when a frame finishes just after a screen frame starts and the next one just before
the next screen frame starts. `takePicture` gives the older of two pictures that finished since the last call, else the
newest, and keeps the newer one for the next screen frame: each picture shows once, a screen frame later at times. With
`pictures` set to `PictureChoice.newest` it gives the newest picture, which shows a screen frame sooner at times and
skips such a picture. The engine's raster thread draws a screen frame while the next one builds and the isolate runs
completions and submits frames meanwhile. A copy painted in screen frame `s` is then written again from screen frame `s
+ 2` on. A frame that wrote it before would put a later picture into the frame on screen and the next frame would show
an earlier one. Two frames on the GPU take three copies without `showing`, up to five with it and up to six with
`takePicture`, eight at most. With `output`, a `PresentProgram`, it draws that program into the copy in place of the
copy of texels, for example to map the picture for a display of a high dynamic range. The program's vertex stage covers
the target with three vertices and reads no buffers. Its pixel stage samples the present target as `source` through the
sampler `s0` and reads one uniform block, whose bytes you may change between frames. The copy then has the program's
format, half floats by default.

A draw with `constants` gets a pipeline for each combination of their values. A stage whose record declares
specialization constants is specialized with the draw's constants, or with none for the defaults, which needs an engine
with `prismarineConstantsSupported`; on another engine the draw is skipped with the fix. A stage that the cook made
with its constants as defines is drawn as the form of the draw's constants (`constantFormId`). A draw of a pulled pass
takes its constants the same way in its pulled form, and draws with other constants share no bucket.

A draw's `frontCounterClockwise` counts the winding on the render target with y down, as Direct3D does. The
counter-clockwise front faces of glTF and OpenGL in clip space are clockwise there and need `false`, the default.

A role block that the runner bound before is bound by its identity when the plan has `fixedBlocks`, as a
`PlanReader`'s plans do. In a plan from a builder in the same isolate, the runner takes the bytes of every role block
again each run, since the builder may write new bytes into the same object.

A run whose plan has `fixedBlocks`, on a runner with `keepBlocks` and an engine with `prismarineKeptDrawsSupported`,
keeps the engine's record of each draw (flutter_gpu `DrawRecords`). A draw that is the same object as a draw that the
last run recorded in the same pass, whose record bound nothing that changes from run to run, is sent again from its
record, and a run of such draws takes one call into the engine. A pulled pass keeps the records of its buckets while a
bucket has the same first draw, place among the buckets of the pass, arrays, table and sizes of the pulled buffers. A
pass that the plan sends anew under the same name and with the same attachment formats takes over the records of the
last run's pass of that name. A draw object in its first run is drawn without a record. A plan that makes some draws
anew in each run then pays nothing for them. A draw is recorded in its second run. A run makes at most 64 more records
than the draws that the last run sent again. After a change that makes every record stale, such as a new target, the
records then spread over a few runs and no run records every draw.

The uniform ring gives each role and declared size a place in buffers of their own, three in turn as the plan's buffers
are, written in each run before any draw. A role then binds the same place in every frame. The buffers that take turns
between frames, the role places, the plan's buffers and the pulled buffers, are given to each pass as its frame table. A
plan buffer gets a place in the table once a recorded draw binds it and keeps it while the table has room, and a buffer
that only dispatches bind gets none. With engine patch 0051 the passes of a run share one table
(`setFrameTableVersion`): the runner gives a new version once a run and when a pulled pass puts other buffers at its
five places, and the engine makes the table and its index only for a new version. The table then has 4,096 places, else
512, as each pass made its own. The per-caster plan buffers of a heavy scene of the game that uses prismarine took all 512, and the draws that bound the rest
were recorded anew in every frame (about 250 binds a frame). With shared tables that scene on the RTX 4060 Ti under
Linux went from a frame gap of 12.3 ms to 8.8 ms at the median and the record from 9.2 to 6.3 ms. A block that goes into the ring for one frame, a new inline buffer and a texel
buffer of a role's bytes make a record that is not sent again. A draw of inline vertices by role keeps its setup, its
pipeline and the packing of its vertex inputs from its first run. In each run the runner packs the frame's bytes of
the role into the uniform ring and draws the frame's count without a record, which would hold the count. A new target, a change of the plan's buffers, a
start-over of the block store, new role places and a released scene make every record stale. The runner lets go of an
inline buffer that no run bound or sent again from a record for 8 runs. A record that binds such a buffer is made again.
A target that a plan gives with another size or format, or that a release drops, lets go of its texture and its views
at once (`Texture.prismarineRelease`): a texture's GPU memory has no external size, and a replaced target waited for a
mark-sweep of the old space.
The records of a pass that the plan retains for longer, such as a shadow map's mips that change only when its casters
move, are then made again. On Vulkan the engine keeps a record of its own for each set of buffers that the places of a
kept draw held, three for buffers that take turns over three frames. A replay with the same buffers binds the record's
descriptor set without making the bindings again.

A pass whose records are all sent again, at least 16 of them with nothing sent before, goes to the engine whole
(flutter_gpu `PassRecords`, `replayWhole`) where the engine keeps passes, on Vulkan with engine patch 0052. The engine
then executes a secondary command buffer that it recorded for the buffers at the frame table places of the records, up
to four for each pass, in place of the replays of the draws. A shadow pass of several hundred draws that only the
camera and the poses change is such a pass. A pass with a draw that cannot have a draw record of the engine is not
tried again while its records stay.

## Assets

The runner asks a `RenderAssets` of your application for everything that a plan names by string: shaders by id with
their `ShaderRecord`, textures by stem and meshes by stem as a `RenderMesh`. Your implementation loads them on first
use and keeps them until a `release` after a scene closed. `prepare` makes the pipelines, meshes and textures of draws ready ahead of
the frame that first records them. With `stepMs` it works in steps of about that many ms and returns to the event loop
between them, so that another view on the isolate, such as a menu over a scene being made ready, keeps its frames. `RunnerShaders` gives the ids of the shaders that the runner
draws with besides a plan's own: an empty pixel shader, a pixel shader that clamps depth and the pair that copies a
stencil into a texture.

`prepareSome` takes the draws of a scene that is not open yet a few at a time. `warmSome` then does their
first-frame work between frames: their pulled forms and the pipeline states of the engine. A draw gets its states in
each pass shape that its program was drawn in before, as a draw of nothing on a small target of that shape. On
Vulkan this draw binds a kept stand-in to every input of its stages: zeros for blocks, storage, texel and vertex
buffers, a 4 × 4 texture of the declared type and a depth texture of the target's format for a depth target. A draw
with an input that has no stand-in, such as a cube texture or a storage image, makes its states at its first frame.
`statesLine` gives the counts for a log line.

## Pulled passes

With a `Pulled` set, the runner draws the passes that its `PulledLayout` lists in pulled form, by name or by the
start of a name (`passPrefixes`, for the passes an application names per scene; each culls with its own draws'
camera). Their draws go into
rows of a cooked scene, which the GPU culls and draws by bucket. The layout gives the names that the runner reads a
draw by, such as the blocks of the camera, the object, the instance and the material, the material textures and the
object and instance rows of `prismarine_frame`. Material textures are named by a prefix and a number, or by a list of
names when the programs name them by their function; a texture's layer slot is its number or its place in the list.
With `keepOrder` a bucket holds one run of draws with the same key, so the buckets draw in the plan's order, for a game whose opaque draws test depth less-or-equal without a prepass. A pass with `keepOrder` and without rows notes the state of its walk before each draw. When its draws change, as a draw made anew in every frame does, it walks only from the first draw that changed to the first draw after the last changed one that starts a bucket in the state that the last walk had there, and takes the rest from the last walk. Such a pass keeps the places of a draw that left it for 120 walks. A draw that comes back into view within them, as a camera turns, takes its places again without writing its rows. Without it, a pass keeps the plan's order from its first blended draw on, the draws left to their records before it drawn after the buckets made so far, so blended draws are pulled too. A draw left to its own record then ends the run before it and is drawn between the buckets made before and after it, and blended draws are pulled too, since their runs keep their place. A file texture that no array of the scene holds (a swapped texture, another scene's) binds as an array of its own, its plain texture viewed as one layer. A layout's `unculled` passes have draws with cameras of their own, such as a shadow atlas with a camera per tile: their buckets draw every cluster instead of culling by one view. `unculledPrefixes` does the same for the passes whose names start with one of them, such as a pass per light that draws each face of the light's shadow map with the face's camera. The layout also gives the function that makes a view's frustum planes, which must be the builder's.

A bucket binds the blocks and textures that its pulled stages declare from its first draw. The bucket key of a draw
holds only those. Draws that differ only in a block that no pulled stage reads share a bucket, such as the shadow
casters of a cascade pass whose plain program reads a block of each caster batch.

The buckets of a pass take consecutive ranges of the cluster buffer. The indirect draw of a bucket has its first
cluster as its first instance and every bucket binds the cluster buffer and the row buffers from their start, at a
size that the buffers of the three frames in flight share. A bucket then binds the same views when a bucket before it
grows or goes. On a device without first-instance indirect draws (flutter_gpu's `prismarineIndirectFirstInstance`, such as a
Vulkan device without `drawIndirectFirstInstance`), each range starts on a 256-byte boundary, the draw starts at
instance 0 and the bucket binds a view of the cluster buffer from its first cluster. The runner logs this once, and a
kept bucket is sent again only while its view keeps its offset.

A pulled program can read its material textures from a table of its bucket, the textures `<tablePrefix><i>` of the
layout's `tablePrefix`. The layer word of a material input then holds the layer in its low 16 bits and the place of its
array in the table in its high 16 bits. The program picks the table's texture with a switch over the place. The
bucket key of such a draw leaves out its arrays. A draw joins its bucket while the bucket's table has room for its
arrays and otherwise starts the next bucket of its key, or a run in a pass that keeps the plan's order. A kept bucket
is sent again while its table holds the same arrays.

A pulled pass keeps the rows of its draws at places from frame to frame ([the instance tables
design](../specs/2026-12-14-instance-tables-design.md)). A draw that joins the pass takes a slot for its instance row, the
object row and the material rows that it shares with other draws of the same blocks and a place for its layer words. The
object and material rows and the layer words are in one set of tables that the pulled passes of a frame share. A block
that draws of several passes bind has one row there. A draw that leaves the pass gives them back. The cull reads the
pass's members, one per draw in the plan's order with its slot, its bucket and its cluster base. A cluster holds its
instance's slot. A pass whose draws are those of its last prepare, the same pass object at the same version with the
same rows or the same draw objects in the same order, keeps its members and buckets and writes only its instance rows
bound by role whose bytes are another object than the bytes that they hold. The shared rows bound by role are written
once a run, at its first pulled prepare. Another pass is walked at a few words a draw. The draws new to it write their
rows. A cooked scene let go, or a material role whose bytes no longer fit its place, gives every draw of every pass its
places again. A plan without `fixedBlocks` writes its role rows and object rows in every run. Each frame's buffer of a
table takes the byte ranges written since it was last filled, or the whole table when it is new.
`PRISMARINE_PULLED_STATS` and `FrameRunner.lastPulledCounts` give the walks, the draws walked, the rows of new draws,
the role rows, the bytes copied and the time of a run's prepares.

`Pulled` reads the cooked directory through a `FileSource` of `prismarine_frame`: the scenes' `cooked.json`, their
pools and, through `RenderAssets.atSource`, their texture arrays. `ArchiveSource` gives the files of a folder of an
open `prismarine_archive` archive. A compressed pool is inflated by the archive library on one of its threads into
native memory, which the runner frees once the pool's buffers are on the GPU. A pool that a frame needs before it was
read ahead is inflated on the frame's thread the same way. A pool goes to the GPU without the vertices that no batch
reads: for each base vertex it keeps the range from the least to the greatest index of its batches
(`compactPoolParts`), which a worker isolate works out from the native memory of a pool read ahead. The indices stay
as they are and a draw's instance row takes the new base vertex, which the vertex stage's `uint` addition wraps to the
moved vertex. A pool whose vertices are all read stays as it is.

`Pulled.replaced` holds the textures that the assets give in place of the cooked ones, such as those of a texture pack,
each with the form of its file: size, format and mip levels. As a cooked scene is read, `CookedScene.replacing` puts the
replaced textures of one form into arrays behind the cooked ones, whose places stay. `RenderAssets.texture` makes such
an array from the files of its `layers`. `cookedAhead` loads these arrays with the scene's own and leaves out an array
that no draw can read. A replaced texture shares its array with others as a cooked one does. Bound on its own, each
would take a draw call of its own.

`Pulled.merged` gives draws' programs a merged form (`MergedForm`, by the draw's pixel program): programs that hold the code of many, so that draws of different materials share a bucket. Such a draw is keyed and drawn with the merged programs; its layer block starts with a header of four words, the surface index and the flag bits the merged code reads, and its layers follow; a material input of the merged program that the draw lacks binds the zero stand-in, unread; the merged program's sampler slots take the samplers of the draw's own slots (`vertexSamplers`, `pixelSamplers`), and the bucket key holds them by the merged slots.

| Variable | Effect |
|---|---|
| `PRISMARINE_PULLED_STATS` | `1` logs the time of the pulled passes' preparation every 120 preparations, with the counts of the last run. |
| `PRISMARINE_RENDER_TRACE` | `1` logs each draw as it is recorded. |
| `PRISMARINE_RENDER_PASS_LOG` | A file that receives the last frame's GPU work, an encoder a line. |
| `PRISMARINE_FRAME_LOG` | Set, logs what each run did for the first time. |
| `PRISMARINE_KEPT_DRAWS` | `off` records every draw. `check` records every draw, compares each draw that would have been sent from its record with that record and logs the first difference of a pass. `log` logs the counts of kept draws every 240 runs. Kept draws are on by default. |

Each variable also reads its `MCSM_` form, such as `MCSM_PULLED_STATS`, when the `PRISMARINE_` form is not set.

## Checks

Run `flutter test` in `packages/prismarine_render`.

## Open items

- On Vulkan a draw whose stage reads a cube texture, a multisampled texture or a storage image gets no stand-in for
  its draw of nothing and makes its pipeline states at its first frame.
- The states of a draw are made in every pass shape that its effect was drawn in, also in shapes that the draw does
  not use. On Vulkan a pixel stage that writes a colour gets a state in a depth-only shape, which gives the validation
  warning `Undefined-Value-ShaderOutputNotConsumed`. Some states of shadow programs in a depth-only shape with 2
  samples cannot be made. Each try takes 8 to 22 ms of the UI thread on the RTX 4060 Ti.
