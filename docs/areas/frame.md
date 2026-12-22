# prismarine_frame

The package describes the work of a frame as plain data and moves it between isolates. A builder on one isolate makes
a `FramePlan` and a runner on another isolate records it on the GPU. The plan holds no GPU objects. You can check and
compare it without a GPU.

## Frame plans

A `FramePlan` lists the render targets of the frame by name, its GPU buffers by name and its passes in order. A
`RenderPassPlan` has colour and depth attachments and its draws. A `DispatchPlan` is a compute dispatch. A `DrawPlan`
names its vertex and pixel shaders by id and holds its geometry, its raster, depth, blend and stencil state, its
viewport and the resources of each stage. Formats have the form of DXGI names without their prefix, such as
`R11G11B10_FLOAT`. Sampler and blend states follow Direct3D 11.

| Part | Use |
|---|---|
| `FrameRole` | A constant block that a draw binds by its role, such as the camera's block. The plan gives the bytes of each role for the frame in `frameBlocks`. A draw that binds only roles and kept blocks stays the same object from frame to frame. |
| `InlineGeometry` by role | Inline vertices whose bytes are a role's, with indices by role when the draw is indexed. The draw takes all of the frame's bytes of its roles and its count from their length (`countIn`), and stays the same object while they change, as the particles of an emitter do. A plan's JSON holds the frame's bytes and count. |
| `retained` | A stamp per pass. A runner may leave out a pass that ran with the same stamp on targets that nothing has drawn into since, such as the shadow map of a light while nothing it sees moves. |
| `RowSet` | The kept rows of a pass, drawn before its other draws and culled on the GPU. The codec sends a row again only when its draw changes, and the order of the rows whenever their ids change. |
| `fixedBlocks` | Whether no byte block of the plan changes after a plan first held it, as in the plans of a `PlanReader`. A runner binds such a plan's role blocks by their identity. |
| `runnerState` | A slot on passes, draws and stage resources for the objects of a runner. It is not part of the plan. |
| `builderState` | A slot on draws for the objects of the builder that made them, such as its record of a kept draw. It is not part of the plan. |

## Plan codec

`PlanWriter` turns a plan into a `PlanMessage` for `SendPort.send` and `PlanReader` turns the message back into a
plan on the receiving isolate. Byte blocks, samplers, textures and other objects that a runner keys its GPU objects on
cross once and are then referred to by id. The plan that the reader returns therefore shares these objects from
frame to frame, as the builder's plan does. Both sides keep the draws of a plan's passes from their first message, so
a pass sent again whole, such as a light's shadow pass whose casters change, names them by id. The writer compares
each render pass with the pass of the same name and place among the passes of that name in the last plan. A pass
keeps its object on both sides while passes before it come or go, such as the shadow passes of lights that come into
view. A pass that the builder keeps for two frames in a row is kept on both sides, and so is one of the extra draws of
a message that the next message sends again. A later message sends only its changes.

`PlanWriter.write` writes a frame, with or without a plan. `PlanWriter.writeDraws` writes draws alone between two
frames, such as the draws of a scene listed ahead of its first frame. The next plan is then compared with the plan
before such a message. A draws message written with `write` breaks that chain. The next plan then sends every pass
whole as a new object.

The bytes of frame roles change in most frames. Give the writer a `PlanBlockStore` to put them in memory outside the
Dart heap, where the reader reads them in place. The store frees a block once both sides have dropped it and
`PlanWriter.release` reports that the reader has run every plan that could refer to it.

The writer hashes a role's bytes and the other blocks of a plan to tell whether they changed. A builder that knows a
block holds what its last plan gave marks it with `FrameSlots.markSteady`. The plan lists them in `steadyBlocks` and the writer sends a marked
block by id without reading it when the frame before carried it, or referred to a kept draw or dispatch that binds
it while it was marked, and the plan written before was the builder's frame before (`FramePlan.steadyFrame`). A mark counts only after a published frame. A wrong mark leaves the reader with stale
bytes, so mark only bytes that nothing wrote since the last frame. A builder that knows it wrote a block since its last
plan, or made it new, marks it with `FrameSlots.markRewritten`, and the writer copies a marked block without hashing
it. A wrong mark of this kind only costs a copy. A block that holds the bytes of an earlier block followed by more, such
as a skinning batch's sources grown into a new view, is marked with `FrameSlots.markGrown` and the earlier block. The
plan lists it in `grownBlocks`. When the reader still holds the earlier block, the writer sends only the added bytes and
the reader writes them past the earlier bytes into a buffer with room to grow. The plan that the reader returns lists the
block in its `grownBlocks` too, and the runner writes only the added bytes into the device buffer of the earlier block.
The earlier block must hold the bytes that it held when a plan first carried it.

The writer and the reader keep their tables in step without messages for it. Use one writer and one reader for one
stream of plans. Read every message in the order of writing.

## JSON form

`planToJson` writes a plan as JSON and keeps the byte payloads apart as named blobs. `planFromJson` reads it back.
The form carries the format tag `prismarine.frame/1`, or your own tag given as `format`. The reader fails on a plan
with another tag.

## Rows and cooked scenes

`RowLayout` describes a row of a GPU table as typed fields with std430 offsets and generates the matching GLSL
struct. `RowTable` keeps the rows in one byte buffer for a storage buffer and keeps the range of bytes written since
the last upload. `objectRowOf` and `instanceRowOf` build the rows of the objects and of the mesh batches of a scene.
Each row starts with the members of your object or instance block that your shaders read. The fields that the
renderer fills follow, such as an object's light set and a batch's bounding sphere.

`CookedScene` is the data model of a cooked scene as `cooked.json` describes it: its geometry pools, its texture
arrays as KTX2 files and the place of each mesh batch and texture. `pulledDir` finds the cooked directory of some
content, its own `cooked/`; no setting names another or turns the pulled passes off. `pulledSource` does the same in a
`FileSource`, the files of one folder by their paths in it. `FolderSource` reads a folder on disk. Your application
gives a source of its own to read the cooked data from another store, such as `prismarine_render`'s `ArchiveSource`
over a zip archive or a stack of folders and archives with loose files over the entries.

`ShaderRecord` is the interface of one shader: its constant blocks, textures, samplers, vertex inputs and storage
resources, read from the JSON form of the shader's reflection, with the features of its form: its static values, its
specialization constants (`ShaderConstant`) and its flag bits. A `DrawPlan`'s `constants` are the values of the
specialization constants of its pipeline by constant id, or null for the shaders' defaults. `programFormId` gives the
id of a program's form with some features set and `constantFormId` the form that a cook with constants as defines
made for a draw's constants ([prismarine_shaders](shaders.md) "Program forms"). `StencilValues` follows the values that a depth target's
stencil can hold from the replacing writes since its clear.

`sameFloat32Bits` and `scratchFloats` compare and read float lists without an allocation per value.

## Kept parts of a builder

A builder that makes a plan every frame keeps what holds from the last frame, so the codec names it by id and the
runner binds what it kept. `DrawKeep` gives last frame's draw or dispatch object again when everything it draws is the
same: its programs, state, viewport, the bytes of its blocks, its textures and samplers. A block whose bytes change
each frame is bound by a frame role of the draw's slot.
A kept dispatch copies its inline buffers and compares their bytes in each frame. Give a large table that never
changes as `InlineBuffer(bytes, constant: true)`: it is then taken as it is and compared by identity.
`keptRowSet` gives a pass's rows as last frame's set while its
ids, plans, bounds and culling values hold.

`FrameSlots` builds a view's frames in kept scratch: its targets, buffers and passes, each render pass in its
slot's pass, and publishes the plan by comparison with the last frame's. Its role rings (`BlockRing`) give a role's
bytes the block of three that holds them, so a block given to a plan is written again only three frames on.

A skinning batch skins every skinned mesh of a frame in one compute dispatch of your program. `SkinSources` holds each
mesh's source vertices once in one buffer. Its view is a new object whenever it grows. Mark the new view with
`FrameSlots.markGrown` and last frame's view: the codec then sends only the added bytes, and the reader appends them to
a buffer with room to grow that holds the earlier bytes.
`SkinGroups` gives each mesh whole 64-thread groups and keeps the bytes view of its table while the count holds.
`SkinDispatch` keeps the dispatch while its group count and its sources hold. Your builder gives the program, the
source bytes and the rows of each mesh.

## Checks

Run `dart test` in `packages/prismarine_frame`. The allocation lint covers the codec and the parts of the plan that a
builder calls each frame.
