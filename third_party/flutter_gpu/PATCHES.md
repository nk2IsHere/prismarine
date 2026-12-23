# flutter_gpu, the Dart side, vendored

This is the Dart package of Flutter GPU, `engine/src/flutter/lib/gpu/lib` with its `pubspec.yaml`, at the engine
revision `deb287481e` of the patched engine. It is BSD licensed, © The Flutter Authors, see `LICENSE`. An app uses it
through `dependency_overrides` and every package of the app then resolves to it. Its `@Native` functions resolve by
symbol through the process, since Flutter GPU sets no native resolver. The copy therefore binds to the exports of the
running engine and on the prebuilt engine of Flutter every patched call takes the stock path.

`diff -ru <Flutter SDK>/bin/cache/pkg/flutter_gpu/lib third_party/flutter_gpu/lib` shows every change. Each patch is
marked `prismarine G<n>` in the code. The engine patches are in [the engine README](../flutter_engine/README.md).

## G1: engine detection

`natives.dart` has `_prismarineEngineSlotBinds`, which is true when the process exports
`InternalFlutterGpu_RenderPass_BindUniformIndexed` of engine patch 0003. On the prebuilt engine of Flutter it is false
and every call below takes the stock path.

## G2: binds by resolved slot index

- `shader.dart` resolves the name of a `UniformSlot` once per use as a struct and as a texture, with one Handle call
  each. A caller that keeps the slots per shader and name sends no Dart string per bind.
- `_bindAsUniform` of `buffer.dart` and `bindTexture` of `render_pass.dart` call `_bindUniformIndexed` and
  `_bindTextureIndexed` as leaf calls. They fail exactly where the name lookup failed. An unknown name resolves to -1
  and throws the same exception.

## G3: leaf calls

- `drawIndexed` and `draw` first try the leaf call `_drawCached`, which draws when the pass already has the pipeline.
  It returns 2 and does nothing otherwise and the stock draw runs, which may wait for a Metal pipeline compile. A leaf
  call does not block, so the safepoints of other isolates do not wait on it.
- `_bindVertexBufferDevice`, `_bindIndexBufferDevice` and `_clearBindings` are leaf calls on every engine.

## G4: live GPU memory

`memory.dart` has `GpuMemory`. Every texture and device buffer made through the package adds its bytes to a tally by
kind: `buffer`, `rt`, `rt.msaa`, `rt.transient`, `tex.shared` and `tex.private`, with `.compressed` for block
compression. A `Finalizer` takes a collected one off. `texture.dart` computes the bytes of a texture from the blocks of
its format, its mip levels and its sample count, without the padding of the driver. The tally leaves out what the
engine allocates itself, such as the Flutter surface and the host buffers of Impeller. `GpuMemory.tag` gives the kind
that buffers made meanwhile count under, as `buffer.<owner>`.

## G5: repeated texture binds skipped

`render_pass.dart` remembers, per shader and resolved texture slot, the texture and sampler that a pass bound since the
last `clearBindings`. Bindings persist across draws until then on every backend. Binding the same pair again returns
before the native call. This applies on the patched engine only, with the indexed bind.

## G6: cheaper calls per draw

- The pipeline-state setters of `render_pass.dart` are leaf calls on every engine: `bindPipeline`, blend, depth,
  stencil, scissor, viewport, cull, winding, primitive and polygon mode. They only store state natively.
- A pass remembers the pipeline, cull mode, winding, primitive type and polygon mode that it set last. Setting the same
  again does not cross into the engine.
- The memo of G5 is on the `Shader`, with the pass and its clear number and then the texture and sampler per index, in
  place of a map per pass.

## G7: draws from a first instance

- `draw` and `drawIndexed` of `render_pass.dart` take `firstInstance`, 0 by default. Every instance-rate vertex buffer
  starts at that instance and the instance index of the shader still counts from 0. Engine patch 0012
  (`InternalFlutterGpu_RenderPass_PrismarineDrawInstanced`) makes it one leaf call. On other engines, or before the pass
  has built the pipeline, the instance-rate slots are bound again at the offset for that draw and then restored.
- A `RenderPipeline` of `render_pipeline.dart` keeps the `VertexLayout` it was made with.
- gpu_smoke checks it against offset bindings, plain and indexed.

## G8: GpuMemory.totalBytes

`memory.dart` keeps the sum of the bytes of G4 up to date as objects are made and finalized.

## G9: formats, layered textures and compute

- `PixelFormat` of `formats.dart` gains the formats that Metal and Vulkan share, after the stock values as in the enum
  of the engine, with their block sizes: R11G11B10 float, RGB9E5, RGBA16 unorm and snorm, D16, D32 float, 8, 16 and
  32-bit integer and signed-normalized formats, RGB10A2, R16, RG16 and RG32 float, BC2, BC4, BC5 signed and BC6H.
  `TextureType` gains `texture2DArray` and `texture3D`.
- `createTexture` of `texture.dart` and `context.dart` takes `layers` and `depth`. A layered texture, an added format or
  a sample count of 2 goes through `InternalFlutterGpu_Texture_PrismarineInitializeLayered` and throws on an engine
  without it. `sliceCount` is the layer count of an array and the depth of a 3D texture, so `overwrite(slice:)` and
  `CommandBuffer.copyBufferToTexture` upload one layer or depth slice. `Texture.makeView` makes a view that shares the
  memory of the texture, to render into one level while another is sampled or to use one layer as a 2D target. G4
  counts layers and depth and does not count views.
- `compute.dart` has `prismarineComputeSupported`, engine bit 2048. `Shader.getStorageBufferSlot` finds a storage buffer
  by the type name of its block and `getStorageImageSlot` an image by its variable name. `RenderPass.bindStorageBuffer`
  is sent at each draw and is not recorded into draw lists. It also has `RenderPass.drawIndirect`,
  `GpuContext.createComputePipeline`, `CommandBuffer.createComputePass` and `ComputePass` with `bindPipeline`,
  `bindUniform`, `bindStorageBuffer`, `bindTexture`, `bindStorageImage`, `dispatch`, `dispatchIndirect` and `barrier`.
  Resources are bound again after each dispatch.
- `natives.dart` has `_prismarineEngineCompute`, true when the engine exports
  `InternalFlutterGpu_ComputePass_PrismarineDispatch`.
- The release 9 checks of gpu_smoke use all of it on Metal and Vulkan.

## G10: binds and dispatches as leaf calls

- Every bind, `dispatch`, `dispatchIndirect` and `barrier` of a `ComputePass` in `compute.dart` is a leaf call. The
  same holds for the separate texture, separate sampler, texel buffer, storage buffer and texture-with-sampler binds of
  a render pass. The native halves only store or encode state. A frame with many compute passes makes thousands of
  these calls, such as about 855 dispatches with about six binds each.
- `drawIndirect` stays a non-leaf call, since it may wait for a pipeline that the pass has not built yet.

## G11: native pointers of wrapper objects read once

- `_prismarinePointerOf(o)` of `natives.dart` returns the native field of an object as a `Pointer<Void>`, through libc
  `memmove(p, p, 0)`. `RenderPass`, `ComputePass`, `DeviceBuffer`, `Shader`, `Texture`, `RenderPipeline` and
  `ComputePipeline` keep theirs in `_prismarineSelf`, read on first use.
- In `render_pass.dart`, `compute.dart` and `compute_natives.dart`, every leaf native that took a wrapper object is a
  static native that takes `Pointer<Void>`s. A method of the old name calls it with the kept pointers. A wrapper passed
  to a native call becomes a new `Pointer` object on each call unless the generated call is inlined, which an AOT build
  does not do. Non-leaf natives keep the wrappers, since their generated calls hold the objects alive through a
  collection inside the call.

## G12: the set-up of a render pass by kept pointers

The non-leaf natives that make a `RenderPass` in `render_pass.dart`, `SetColorAttachment`, `SetDepthStencilAttachment`
and `Begin`, are static natives that take `Pointer<Void>`s for the pass, the context, the textures of the attachments
and the command buffer. `GpuContext` and `CommandBuffer` keep their `_prismarineSelf` too. The constructor holds every
wrapper through each call, so none can be collected inside one.

## G13: vertex views made on first bind

The per-slot vertex views of G7 in `render_pass.dart` are a list made on the first `bindVertexBuffer` of a pass.

## G14: one vertex view list for every pass

The list of vertex views of G13 is one static list, held by the pass that bound a vertex buffer last. A pass binds and
draws before the next one binds. A draw from a first instance on the fallback path reads its views only while its pass
holds the list and throws otherwise.

## G15: passes and command buffers made again, collections at an idle point

- `natives.dart` has `_prismarineEngineDetach`, true when the process exports `InternalFlutterGpu_PrismarineDetach` of
  engine patch 0028. `prismarineGcIdleSupported` and `prismarineGcIdle(budgetMicros, minNewBytes, maxNewBytes)` run the
  collections of the Dart VM at the idle point of the caller. On other engines they return 0 and do nothing.
- At `submit` a command buffer of `command_buffer.dart` detaches its render and compute passes and itself from their
  native objects with `_prismarineDetach`. The native objects are released there and no weak handle is left for a
  collection to finalize. The Dart objects go into the free lists of the context. `createCommandBuffer`,
  `createRenderPass` and `createComputePass` take one from there and initialize it again with `_prismarineAgain` and
  `_prismarineSetup`. `_prismarineSelf` is read again and is not final. A pass made again counts its clear number on, so
  the bound-texture memo of G5 from the pass before does not match. Without the export nothing is reused.
- A command buffer or a pass must not be used after its submit, since the object is another pass by then.

## G16: compaction on request, the figures of the heap

- `natives.dart` has `_prismarineEngineOldSpace`, true when the process exports `InternalFlutterGpu_PrismarineOldSpace`
  of engine patch 0029 with the Dart patch `dart/0003`. `prismarineOldSpace(request)` with 1 starts an old-space mark
  now and with 2 runs a young collection and a mark-compact with the page cache of the VM emptied.
  `prismarineHeap(which)` returns the old space used, its capacity and its external size and the new space used and its
  capacity, in bytes. On other engines they return 0 and -1 and `prismarineOldSpaceSupported` is false.
- The old space of the VM does not shrink without compaction. The incremental compactor moves at most a quarter of new
  space per mark, from pages that are at most half full and a release engine has no call that compacts or reads the
  heap.

## G17: a device buffer released when its owner drops it

- `DeviceBuffer.prismarineRelease()` of `buffer.dart` detaches the wrapper from its native buffer at once with the
  export of G15, so the GPU memory goes now and not when a collection finalizes the object. `memory.dart` takes it off
  the tally of G4. The finalizer is attached with the object as its detach key. Without the export it does nothing.
- The GPU memory of a buffer carries no external size. The VM does not see it and dropped buffers waited for the next
  old-space mark-sweep.
- Frames already submitted keep what they bound. Metal command buffers retain their resources and Vulkan ones track
  them. The object and its views must not be used again.

## G18: rounds of incremental compaction

- `natives.dart` has `_prismarineEngineEvacuate`, true when the process exports `InternalFlutterGpu_PrismarineEvacuate`
  of engine patch 0031 with the Dart patch `dart/0006`. `prismarineEvacuate(maxBytes, maxLivePercent)` starts an
  old-space mark now whose finalize, at a later `prismarineGcIdle`, moves up to `maxBytes` of live objects out of the
  emptiest pages, those at most `maxLivePercent` percent full, and gives the pages back. It returns 1 when the round
  started and 0 while a mark or a sweep runs or on other engines.
- `prismarineHeap(which)` gives the figures of the rounds on such an engine: 5 the rounds finished, 6 the bytes that the
  last round moved and 7 the old-space capacity that it gave back. Other engines return -1 for them.
- The pause of a round's finalize grows with the bytes moved, not with the heap. A caller runs several rounds ahead of
  a pause of its own, such as a scene switch, and the switch then needs no compaction of the whole old space.

## G19: specialization constants

- `natives.dart` has `_prismarineEngineConstants`, true when the process exports
  `InternalFlutterGpu_RenderPipeline_PrismarineSetConstants` of engine patch 0039, and `prismarineConstantsSupported`.
- `createRenderPipeline` of `context.dart` takes `constants`, a `Float32List` of the specialization constants of both
  shaders by constant id. A shader declares one as `layout(constant_id = n) const float name = default;` and the
  driver compiles the pipeline with the value in place, which removes the code of a disabled feature. Without
  `constants` a pipeline takes the shaders' defaults. A pipeline is one combination of values, so two
  combinations need two pipelines. Other engines throw an `UnsupportedError`.

## G20: writes into device-private buffers

- `natives.dart` has `_prismarineEngineUploads`, true when the process exports
  `InternalFlutterGpu_DeviceBuffer_PrismarineUpload` of engine patch 0042, and `prismarineUploadsSupported`, true
  when the backend also has feature bit 131072, Metal or Vulkan.
- `overwrite` of `buffer.dart` writes into a buffer of `StorageMode.devicePrivate` there. The engine copies the bytes
  into a staging buffer in host memory and submits a copy into the buffer at once, and commands submitted later read
  them. The offset and the length are multiples of 4 and such a buffer needs no `flush`. A `DeviceBuffer` keeps the
  context that made it for these writes. A discrete GPU reads a device-private buffer from its own memory. A
  host-visible buffer that does not fit the small window of host-visible device memory, 256 MB without resizable
  BAR, is read across the bus in each frame.

## G21: kept draws

- `kept_draws.dart` has `_prismarineEngineKeptDraws`, true when the process exports
  `InternalFlutterGpu_RenderPass_PrismarineReplayRange` of engine patch 0043, and `prismarineKeptDrawsSupported`,
  true when the backend also has feature bit 262144, Metal or Vulkan.
- `DrawRecords` is a list of records of draws that the engine keeps. A render pass appends each draw that it sends to
  the list of `record` until `stopRecording`. `replay` sends a range of records again and appends them to the list
  that the pass records into, and `same` compares two records by part.
- `setFrameTable` gives a pass the buffers of the frame that take turns, as native pointers in a typed list. A record
  keeps such a buffer as its place in the list and a replay binds the buffer at that place in its own pass's list.
- Every call but the making of a list is a leaf call.

## G22: optional features of a Vulkan device

- `optional_features.dart` has `prismarineIndirectFirstInstance`, true when the backend has feature bit 524288 of
  engine patch 0046: an indirect draw may start at a first instance other than 0. Metal has it, Vulkan where the
  device has `drawIndirectFirstInstance`. `prismarineStorageExtendedFormats` is true with feature bit 1048576, where
  every storage image extended format of Vulkan can be a storage image. Bit 2097152 marks an engine that reports
  them, and both are true on an engine without it.
- `GpuContext.supportsTextureFormat` with `shaderWrite` gives the storage support of an uncompressed format on Vulkan,
  from the format's features on the device.

## G23: textures let go of at once

- `Texture.prismarineRelease` of `texture.dart` lets go of the native texture through `InternalFlutterGpu_PrismarineDetach`
  of engine patch 0028, as `DeviceBuffer.prismarineRelease` (G17) does for a buffer, and takes it off `GpuMemory`.
  A view keeps the memory of its texture until the view goes too. Without the export the collector lets it go.

## G24: the sample count of the root layer

`prismarineRootSampleCount` of `root_layer.dart` sets the MSAA sample count of the root layer that the widgets of the
app draw into, through `InternalFlutterGpu_PrismarineRootSampleCount` of engine patch 0049. It takes 1, 2, 4 or 8 and
the next frame draws at that count. It returns the count in effect, which is the highest count of the device up to the
requested one. `prismarineRootSampleCounts` gives the counts of the device as a mask: an Apple M2 Pro has 1, 2 and 4
and an RTX 4060 Ti has all four. The count is 4 until an app sets another and on an engine without the exports.

## G25: whole passes

- `kept_draws.dart` has `_prismarineEnginePassRecords`, true when the process exports
  `InternalFlutterGpu_RenderPass_PrismarineReplayWhole` of engine patch 0052. `prismarinePassRecordsSupported` is
  true when the backend also has feature bit 4194304, which Vulkan has.
- `PassRecords` holds the kept units of a render pass. `replayWhole` sends every record of a `DrawRecords` list as the
  whole content of a pass from a unit that the engine recorded into a secondary command buffer, one for each set of
  buffers at the frame table places of the records. It returns false and sends nothing when the pass sent anything
  before or a record cannot go into a unit.
- `replayWhole` is a leaf call.

## G26: the completion time of a command buffer

- `command_buffer.dart` has `_prismarineEngineDoneMicros`, true when the process exports
  `InternalFlutterGpu_CommandBuffer_PrismarineDoneMicros` of engine patch 0055, and `prismarineDoneMicrosSupported`,
  true when the backend also has feature bit 8388608, Metal or Vulkan.
- `CommandBuffer.prismarineDoneMicros` gives, inside a completion callback of `submit`, the time on the clock of
  `Timeline.now` at which the backend reported that the GPU finished the command buffer. The callback runs later, after
  the work that the UI thread does at that moment, such as the recording of the next frame. Outside a callback and on an
  engine without the export the getter returns 0.
- The getter is static. A submitted command buffer goes back to the free list of G15. The next frame often takes it
  again before the callback of the frame before runs.
- `prismarineDoneMicros` is a leaf call.

## G27: pipeline states ahead of their draws

- `natives.dart` has `_prismarineEnginePrepares`, true when the process exports
  `InternalFlutterGpu_RenderPass_PrismarinePreparePipeline` of engine patch 0056, and `prismarinePreparesPipelines`,
  true when the backend also has feature bit 16777216, Metal or Vulkan.
- `RenderPass.prismarinePreparePipeline` asks for the pipeline state of the pass as it is set, without a draw. A new
  state is made on a worker thread of the engine. A later call on any pass with the same state tells whether it is
  ready.
