# The patched Flutter engine

The patches here make Flutter GPU cheaper and wider. On the stock engine a draw costs about 0.9 µs of CPU before the
code of the app runs and the patches bring that to about 0.12 µs on a Mac. They load precompiled Metal shaders, cache
the compiled programs of ANGLE on Windows and let a render pass mix target formats. Release builds take the size of the
Dart new generation as a flag. Windows and Linux run Impeller on Vulkan, see [Vulkan on Windows and
Linux](#vulkan-on-windows-and-linux). Flutter GPU gains formats, texture arrays, 3D textures, compute, texel buffers and
texture views. The passes of a frame are released at submit and the Dart VM collects at an idle point that the app
picks.

An app that needs no feature of the patches builds and runs on the stock engine of Flutter too. It is slower there and the
frames are byte-identical on both. The patches apply to the engine of Flutter 3.47.7 stable, engine revision
`deb287481e3ce9468f3434937ced4240a70539ca`. The patches are files in this directory. A downloaded or built engine is
data in the engine directory, `PRISMARINE_ENGINE_DIR` or `~/.prismarine/engine`, which is not in git. The `prismarine`
command of `bin/` fetches, builds, packs and publishes it, as [the build page](../../docs/building.md) describes.

The Dart side of the patches is [third_party/flutter_gpu](../flutter_gpu/PATCHES.md). It finds the exports of the
patched engine by symbol and falls back to the stock calls on the prebuilt engine. `tools/gpu_smoke` checks an engine on
a platform.

## Fetching a release

`RELEASE` gives the current release, now `engine-deb287481e3c-prismarine20`. Its GitHub release holds a release and a
debug engine for each of six targets, of 15 to 44 MB each. Each archive holds only what a `flutter build …
--local-engine` of its mode reads.

| Target | Archive | Out dir for `--local-engine` |
|---|---|---|
| macOS arm64 | `prismarine-engine-macos-arm64.tar.xz` | `host_release_arm64` |
| macOS Intel | `prismarine-engine-macos-x64.tar.xz` | `host_release` |
| Linux x64 | `prismarine-engine-linux-x64.tar.xz` | `host_release` |
| Linux arm64 | `prismarine-engine-linux-arm64.tar.xz` | `linux_release_arm64` |
| Windows x64 | `prismarine-engine-windows-x64.tar.xz` | `host_release` |
| Windows arm64 | `prismarine-engine-windows-arm64.tar.xz` | `host_release_arm64` |

`prismarine engine` downloads the archive of your computer with the GitHub CLI, checks its SHA-256 and unpacks it into
`<engine dir>/<target>`. It links the `dart-sdk` of the engine to the one of the Flutter SDK, which has the same Dart.
`gh` must be logged in to an account that can read the repository of the releases, which `PRISMARINE_ENGINE_REPO`
gives as `<owner>/<name>`, or a `private/config/*.env` above the checkout. Offline, download the archive and its
`.sha256` from the release page and set `PRISMARINE_ENGINE_ARCHIVE=<file>`.

## Building the engine

`prismarine engine setup` installs depot_tools of Chromium, clones Flutter at the engine revision of the Flutter SDK
into `<engine dir>/flutter` and fetches the dependencies of the engine for your OS with `gclient`. `prismarine engine
patch` applies `patches/*.patch` with `git am` and `patches/dart/*.patch` uncommitted to the Dart SDK at its `DEPS`
revision. The engine stamps its Dart version from the HEAD of that checkout, which must stay the one that the kernel
files of the Flutter tool carry. `prismarine engine build` builds only the release targets that the Flutter tool reads.
Plan on several GB of disk and about an hour for the first build. The Flutter SDK that builds the app must be 3.47.7.

A tree of the previous release builds the next one incrementally. `patch` applies only the patch files whose commits
the tree lacks and the Dart patches that its Dart SDK lacks. For prismarine1 on the tree of mcsm11 these were 0029,
0030, `dart/0003` and `dart/0004`. The builds then took 3 minutes for each macOS target at 6 jobs, 5 minutes for each
Linux target at 10 jobs and 16 minutes for Windows x64 and 22 for arm64 at 12 jobs. For prismarine18 on the tree of
prismarine17 the patches were 0052 and 0055. Each macOS out dir then took 34 to 38 s at 6 jobs, each Linux out dir 1¼
to 1½ minutes at 8 jobs and each Windows out dir 4¾ to 17½ minutes at 8 jobs.
For prismarine19 on the tree of prismarine18 the patch was 0056. Each macOS out dir then took 4 to 16 s at 6 jobs and
each Linux out dir 1 to 1½ minutes at 8 jobs.

| Option of `engine build` | Effect |
|---|---|
| `--cpu=x64\|arm64\|both` | The CPUs. The CPU of the computer by default. Linux and Windows cross-build arm64 |
| `--mode=profile` | `out/host_profile_arm64` and its kin, for `flutter build --profile` with Dart flags such as `--no-inline-alloc` and `--profile_vm` of patch 0007 |
| `--mode=debug` | `out/host_debug_arm64` and its kin, for `flutter build --debug`, `flutter run` and `flutter test -d <platform>`. It builds no AOT compiler and no `flutter_tester` |
| `--jobs=<n>` | The jobs of ninja, 6 on macOS, 10 on Linux and the cores on Windows by default |
| `--trim` | Deletes the object files of the out dir afterwards, 2 to 4 GB. The next build is a full one |

### macOS, arm64 and x86_64

You need Xcode 27 with its command-line tools and the Metal Toolchain, `xcodebuild -downloadComponent
MetalToolchain`, about 0.8 GB. Xcode 27 ships without `metal` and the shaders of the engine need it. The sources take
13 GB in `<engine dir>/flutter`, a shared clone of the Flutter SDK, and each out dir takes 2.6 to 4.6 GB. The first arm64
build took about an hour on an M2 Pro with 6 jobs. The x64 build took 13 minutes more with the sources already built.

After an Xcode update the out dir rebuilds in full. Download the Metal Toolchain again first. `gclient sync` made a link
`MacOSX<version>.sdk` into Xcode in `engine/src/flutter/prebuilts/SDKs`. When the SDK version of Xcode changes, point a
link with the new version at it and delete the old one, or the compiler finds no sysroot.

An out dir also rebuilds in full because its objects are older than `SDKSettings.json` of the new SDK. For a release
with a few patches on the tree of the last one, keep the old name instead. Make `MacOSX<old version>.sdk` a folder with
a link to each entry of the new SDK and a copy of its `SDKSettings.json` with a date before the last build. For
prismarine19 after the update from SDK 27.2 to 27.3 this left 15 of 5,348 steps.

### Linux, x64 native and arm64 cross-built

You need an x86_64 Linux machine, with Ubuntu 24.04 and 26.04 tested and `git`, `python3`, `curl`, `xz-utils` and
`pkg-config`. `gclient` brings the compiler and the Debian sysroots for both CPUs. The sources take about 11 GB, each
release out dir about 1 GB and the optional test build 5.4 GB. The builds take about 10 minutes for x64 and 13 for
arm64 on 16 cores after the download. `prismarine engine test` builds the unit tests of Flutter GPU and Impeller on
SwiftShader and runs the suites of Flutter GPU that the patches touch.

The arm64 release out dir holds impellerc with its `shader_lib` and font-subset as arm64 programs, which an arm64 Linux
machine runs from it to cook shaders and to subset the icon fonts of a release build. Its Dart tools and `sky_engine`
come from the x64 out dir.

The impeller tests on SwiftShader need a display. In Docker with `tools/gpu_smoke/Dockerfile.linux` and
`O=<engine dir>/flutter/engine/src/out/host_debug_unopt_tests`, run
`VK_ICD_FILENAMES=$O/vk_swiftshader_icd.json VK_LAYER_PATH=$O/vulkan-data VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation LD_LIBRARY_PATH=$O xvfb-run -a -s "-screen 0 1280x800x24 -extension MIT-SHM" $O/impeller_unittests "--gtest_filter=*/Vulkan:-*Playground*"`.
They give 708 passes, 21 skips and the 3 failures that [the reference](#reference) names.

### Windows, x64 native and arm64 cross-built

You need Windows 10 or 11 on x64, an elevated PowerShell and about 30 GB free. The sources take about 10 GB and the out
dirs 2.5 GB for x64 and 3.6 GB for arm64. A long build must run where closing a terminal or an SSH session does not stop
it, such as a scheduled task. `prismarine engine toolchain` installs the tools.

- Git and Python 3.12 through winget.
- Visual Studio 2022 Build Tools with `Microsoft.VisualStudio.Workload.VCTools`,
  `Microsoft.VisualStudio.Component.VC.Tools.x86.x64`, `…VC.Tools.ARM64`, `…VC.ATL`, `…VC.ATL.ARM64` and
  `Microsoft.VisualStudio.Component.Windows11SDK.22621`.
- The Debugging Tools for Windows of the Windows SDK 10.0.22621, winget `Microsoft.WindowsSDK.10.0.22621` with the
  feature `OptionId.WindowsDesktopDebuggers`.
- Long paths, `LongPathsEnabled=1` and `git config --system core.longpaths true`.

A build takes about 25 minutes for x64 and 35 for arm64 on 10 to 12 cores after a download of about 30 minutes. The
arm64 engine is for arm64 Windows machines, since its `gen_snapshot.exe`, `impellerc.exe` and `font-subset.exe` are
arm64 programs. The Flutter tool builds a Windows app only for the CPU of the machine.

A clock that goes back during a build leaves files in the out dir with times in the future. A virtual machine whose
clock is set some minutes after it starts does this. The next build then stops with `ninja: error: manifest
'build.ninja' still dirty after 100 tries`. Set the time of those files to the present and build again, here for
`host_debug` in the default engine directory.

```powershell
$now = Get-Date
Get-ChildItem -Recurse -File "$HOME\.prismarine\engine\flutter\engine\src\out\host_debug" |
  Where-Object { $_.LastWriteTime -gt $now } | ForEach-Object { $_.LastWriteTime = $now }
```

## Using the engine

`prismarine build` and `prismarine run` pass the engine to `flutter build` of a release build. `prismarine engine`
prints the flags for a build by hand.

- The engine source is `<engine dir>/<target>/src` for a fetched engine and `<engine dir>/flutter/engine/src` for a built
  one. A fetched engine of the release comes before a built one.
- Arm64 Linux and Windows machines take `linux_release_arm64` and `host_release_arm64` for both flags.
- Profile and debug builds run on a self-built out dir of their mode. A machine without one fails the build with the
  fix `prismarine engine build --mode=<mode>`; `--stock` builds on the engine of Flutter instead.
- An app built on the patched engine is for one CPU only. The Flutter tool sets `ARCHS` from the name of the engine,
  `_arm64` gives arm64 and any other name x86_64. `prismarine build macos --universal` builds once on each engine and
  merges the two apps with `lipo` into one universal app.
- The patched and stock engines can take turns in one build directory. The Flutter tool rebuilds what changed.
- The runner of an app can set `--new_gen_semi_max_size` before the engine starts, through the Dart flags of patch
  0007. A `FLUTTER_ENGINE_SWITCHES` with `dart-flags=…` reaches release builds too.

## Vulkan on Windows and Linux

The Windows and Linux embedders of Flutter draw with ANGLE and GLES or with GL only. Patches 0013 to 0018 give both an
Impeller Vulkan path, used by default where the machine has a working Vulkan device.

- Windows uses its own instance and device through `vulkan-1.dll` and a swapchain per view on its window. ANGLE is the
  fallback when no device works. `PRISMARINE_RENDERER=gles` forces ANGLE. The swapchain presents in FIFO mode with
  three images. `PRISMARINE_VK_PRESENT=mailbox` gives MAILBOX mode for comparisons, as patch 0050 describes.
- Linux with GTK uses its own instance and device through `libvulkan.so.1`. On Wayland each frame goes from the raster
  thread to a swapchain on a subsurface over the view, and GTK draws nothing for it. The view renders at the
  compositor's scale, fractional ones such as 1.25 included. Elsewhere each frame reaches the GL context of GTK without
  a copy through the CPU, through `VK_KHR_external_memory_fd` and `GL_EXT_memory_object_fd` with semaphores, or else
  through a read-back. `PRISMARINE_LINUX_PRESENT=gtk` takes the GL path on Wayland too. `PRISMARINE_RENDERER=gles` or
  `FLUTTER_LINUX_RENDERER=opengl` forces GL and `software` gives the software renderer of Flutter.
- The engine logs its choice once, as `renderer: Vulkan <device> (api …, driver …, multiViewport, vertex viewport
  index)` or `renderer: ANGLE/GLES (…)`.
- Impeller keeps its Vulkan pipeline cache in `%LOCALAPPDATA%\<exe>\flutter_vk_cache` or
  `~/.cache/<exe>/flutter_vk_cache`. `FLUTTER_VK_CACHE_DIR=<dir>` moves it and `0` turns it off.
- The feature bits of `InternalFlutterGpu_PrismarineFeatures` are those of the running backend, with bit 1024 set. Vulkan has
  1, 2, 4, 8, 64 and 512 and 256 for viewport arrays where the device has `multiViewport` and a viewport index in the
  vertex stage. GLES has 1, 2, 4, 8, 64, 128 and 512 and Metal 1, 2, 4, 8, 16, 64, 256 and 512.
- A Vulkan device may lack `drawIndirectFirstInstance` or `shaderStorageImageExtendedFormats`. The renderer line then
  ends with `without drawIndirectFirstInstance` or `without shaderStorageImageExtendedFormats` and the feature bits
  524288 or 1048576 of patch 0046 are off. `PRISMARINE_VK_FEATURES_OFF`, a comma-separated list of the two names,
  keeps the listed features off on a device that has them, for checks of the paths of such devices. With
  `extendedFormatStorage` in the list, the storage image extended formats also report no storage support.
- On ANGLE, with WARP and the UHD 620, a Flutter GPU texture read back from the UI thread right after its command buffer
  completes can come back empty. The stock engine does the same and the screen is not affected. gpu_smoke reads again
  once before it counts a read as wrong.

## Publishing a release

1. The owner names the release with the release tool of the private repository, such as `prismarine2`. It sets
   `RELEASE` to `engine-<engine revision, 12 characters>-<name>`, and the release constant of the engine check of
   `prismarine_scene` and the `engine` of each app's `prismarine.yaml` to the same tag.
2. Build and pack each target on the machine that built it, with `prismarine engine package --cpu=both
   --dest=<folder>`. Each archive records the release, the engine revision and the patch set.
3. Check each archive the way users get it. Fetch it with `PRISMARINE_ENGINE_ARCHIVE=<file>` into a scratch engine
   directory, then run gpu_smoke on it with `prismarine run --app=tools/gpu_smoke`.
4. The owner publishes the archives with the release tool of the private repository. It creates the GitHub release
   or adds the archives to it with a `SHA256SUMS` of every archive of the release. An asset must be under 2 GiB and
   these are about 20 MB.

## Patches

The patches apply with `git am` to Flutter at the engine revision. The Dart patches under `patches/dart/` apply
uncommitted to the Dart SDK at its DEPS revision. The engine stamps its Dart SDK hash from the HEAD of that checkout,
which must stay the revision that the kernel files of the Flutter tool carry. The release name in parentheses is the
first release with the patch.

- `0001-mac-link-with-xcode-ld.patch` makes `build/config/mac/BUILD.gn` link with the `ld` of Xcode. The lld of the
  engine cannot parse the `.tbd` files of the macOS 27 SDK, which list `arm64e.x1-macos` targets. The binaries are the
  same code.
- `0002-gpu-pipeline-cache-retained-bindings.patch` changes `lib/gpu/render_pass.{h,cc}`.
  - A pass caches the Impeller pipeline per RenderPipeline and pipeline state. A version counter, bumped by the nine
    exports that set state, makes the common case one compare. Each draw copied, hashed and looked up a full pipeline
    descriptor before.
  - On Metal, bindings go by metadata pointer and only the bindings and vertex buffers that the encoder does not hold
    from the same entry are sent. A check of the last writer per index keeps the old semantics when two entries share
    an index. GLES and Vulkan keep the old path.
- `0003-gpu-slot-binds-cached-draw.patch` changes `lib/gpu/{shader,render_pass}.{h,cc}`.
  `Shader_ResolveUniformStruct` and `Shader_ResolveUniformTexture` give a uniform name a small index, resolved again on
  a shader reload. `RenderPass_BindUniformIndexed` and `RenderPass_BindTextureIndexed` bind by that index without a
  Dart string. `RenderPass_DrawCached` draws only when the pass already has the pipeline and never blocks. Dart can
  call all of these as leaf calls. The old exports are unchanged.
- `0004-metal-precompiled-shader-libraries.patch` adds `BackendShader.compiled` to the shader bundle schema. Flutter GPU
  registers that `.metallib` with `newLibraryWithData` and compiles the source only when there is none or it does not
  load. A build hook that fills the field cuts the shader compile stalls of a first launch from about 3 s to about
  0.5 s.
- `0005-windows-angle-blob-cache.patch` in `shell/platform/windows` keeps the compiled programs of ANGLE through
  `EGL_ANDROID_blob_cache`, in `%LOCALAPPDATA%\<exe>\flutter_angle_cache`. `FLUTTER_ANGLE_BLOB_CACHE=0` turns it off.
- `0006-gpu-per-attachment-formats-write-mask.patch` (mcsm6) changes `lib/gpu/{render_pass,context}.{h,cc}`. The colour
  attachments of a pipeline take the formats of their own textures. Upstream gave every attachment the format of
  attachment 0, so a pass that mixed RGBA8 and R32F built pipelines that did not match its targets.
  `RenderPass_SetColorWriteMask(index, mask)` is part of the pipeline state like the blend.
  `InternalFlutterGpu_McsmFeatures()` returns the feature bits, here 1 for mixed formats, 2 for write masks, 4 for Dart
  GC flags in release builds and 8 for retained draws.
- `0007-release-dart-gc-flags.patch` (mcsm6) changes `shell/common/switches.cc` and
  `shell/platform/common/engine_switches.cc`. Release builds accept `--new_gen_semi_max_size`,
  `--new_gen_semi_initial_size` and `--verbose_gc` as Dart flags in both spellings. They read `FLUTTER_ENGINE_SWITCHES`
  and keep only `dart-flags=…`. Profile builds also accept `--no-inline-alloc` and `--profile_vm`.
- `0008-gpu-retained-draw-lists.patch` (mcsm6) adds retained draws to `lib/gpu/{render_pass,context}.{h,cc}`. A
  `DrawList` holds everything that the draws of a pass sent to the encoder while `RenderPass_BeginRecording` was on: the
  Impeller pipeline, the uniform and texture bindings with their metadata, vertex and index buffers, counts, stencil,
  viewport and scissor. Each draw is encoded as usual too. `RenderPass_Replay(list, indices, count)` sends chosen draws
  again in the given order through the same encoder calls, then marks the bindings of the pass to be sent again.
  Feature bit 8.
- `0009-gpu-cheaper-draws-passes-direct-writes.patch` (mcsm7) changes `lib/gpu`.
  - Each `RenderPipeline` keeps the Impeller pipelines built for it, keyed by the pipeline state of the pass and the
    formats and sample count of its targets as plain words. A new pass starts with that cache. A pass also keeps the
    pipelines it used lately by RenderPipeline, cull, winding, primitive and polygon mode while the rest of the state
    holds. The state version moves only when a setter changes something. A shader reloaded with new code drops its
    pipelines.
  - Bindings are in arrays in bind order and samplers come from a small cache per pass. A replayed draw sends only the
    bindings and vertex buffers that differ from the draw replayed before it.
  - `Texture_McsmWriteDirect`, bit 16, writes the base level of a host-visible texture straight into its memory with
    the `replaceRegion` of Metal. The caller keeps the GPU off the texture meanwhile.
  - Several passes share one command buffer, bit 64. Creating a pass ends the encoder of the previous pass of the
    command buffer, which then refuses draws.
  - Bit 32 is unused.
- `0010-impeller-gles-mrt-metal-binding-cache.patch` (mcsm7) changes `impeller/renderer/backend`.
  - GLES renders to several colour attachments in one pass, bit 128, with `glDrawBuffers`, a `glClearBufferfv` per
    attachment, discards and per-buffer blend state and write masks where the driver has them. Multisampled attachments
    past the first are not supported.
  - On Metal, `SetPipeline` with the pipeline that the encoder holds only arms the draw again. `PassBindingsCacheMTL`
    keeps the first 32 buffer, texture and sampler slots of each stage in flat arrays.
- `0011-gpu-metal-viewport-arrays.patch` (mcsm7) adds viewport arrays on Metal, bit 256.
  `RenderPass_McsmSetViewports` takes up to 16 viewports and a scissor rect for each. Each primitive goes to the viewport
  that its vertex stage gives in a `[[viewport_array_index]]` output. A draw without them, a replay or a count of 0 goes
  back to one viewport. Other backends return false before patch 0016. One instanced draw into 4 tiles gives the same
  bytes as 4 draws per tile.
- `0012-gpu-first-instance-draws.patch` (mcsm7) adds draws from a first instance, bit 512.
  `RenderPass_McsmDrawInstanced(count, instances, first, indexed)` is a leaf call that returns 2 when the pass has no
  pipeline yet. It offsets every bound instance-rate vertex buffer by `first · stride` for that draw on every backend,
  so the instance index of the shader counts from 0 everywhere.
- `0013-embedder-vulkan-backing-stores.patch` (mcsm8) adds Vulkan backing stores for Impeller to the embedder API. The
  `VkImage` of the embedder is the resolve target of a 4x MSAA layer with its own depth and stencil. With a compositor
  the Impeller Vulkan surface renders nothing itself. It gets a pipeline cache directory on the desktop.
- `0014-linux-vulkan.patch` (mcsm8) adds `McsmVulkanDevice` and `FlCompositorVulkan` to the Linux embedder with the
  renderer choice and its log line. The device has the features of Impeller, `multiViewport` and the vertex viewport
  index where present and one mutex for the queue. Frames reach GDK through three exportable RGBA8 images and
  semaphores imported by fd, or through a read-back for several layers or without the GL extensions.
- `0015-windows-vulkan.patch` (mcsm8) runs Impeller on Vulkan in `FlutterWindowsEngine` unless `MCSM_RENDERER=gles`
  is set or Impeller is off. `CompositorVulkan` presents through `McsmVulkanSwapchain`, a BGRA8 swapchain per view on
  its HWND with one frame in flight.
- `0016-gpu-vulkan-features-viewport-arrays.patch` (mcsm8) reports feature bits per backend, bit 1024 and
  `InternalFlutterGpu_McsmBackend`. On Vulkan creating a pass ends the previous pass of the command buffer and viewport
  arrays work with 16 viewports and scissors. A vertex shader writes `gl_ViewportIndex` under `#ifdef
  IMPELLER_TARGET_VULKAN` with `GL_ARB_shader_viewport_layer_array`.
- `0017-impeller-vulkan-memory-render-pass-cache.patch` (mcsm8) fixes Vulkan correctness.
  - A host-visible buffer that does not fit the memory type of the staging pool, such as the 256 MB BAR heap of a
    discrete GPU, is allocated outside the pool.
  - The cached render pass and framebuffer of a pass are keyed on the whole attachment set, with each texture by an id
    that is not reused, its load and store actions, its subresource and the layout of a loaded attachment. Loaded depth,
    stencil and colour attachments past the first start in their tracked layout. An attachment loaded before any write
    is moved to an attachment layout first.
  - A new colour texture is cleared to zero and leaves UNDEFINED at once, on a command buffer submitted right away.
    Flutter GPU may sample a texture that nothing wrote yet and the tracked layout of Impeller then disagreed with the
    image.
- `0018-vulkan-cheaper-draws-submits.patch` (mcsm8) cuts the CPU cost of Vulkan. Bindings go to the pass without a
  `ShaderMetadata` copy each. A submit or a texture overwrite disposes the pools of the thread at most every 16 ms.
  Signalled fences are reset and reused. A pass skips pipeline, descriptor set, vertex and index buffer binds that it
  already holds. Graphics pipelines take uniform buffers as dynamic descriptors, up to 8 and a pass keeps every set it
  wrote by its writes. On an RTX 4060 Ti a bare draw went from 0.74 to 0.16 µs and a submit from 435 to 9 µs.
- `0019-impeller-text-shadow-cache-by-content.patch` (mcsm9) makes `Canvas::AttemptBlurredTextOptimization` key a
  blurred text by the content of the text frame, its stroke and its transform without the whole-pixel translation.
  Upstream keyed it by the heap address of the `TextFrame` and the scale of the transform and a frame then depended on
  the allocator and the frames before it.
- `0020-impellerc-uniform-blocks-storage-targets.patch` (mcsm9) changes `impeller/compiler` and
  `impeller/shader_bundle/shader_bundle.fbs`.
  - Metal and Vulkan shaders limit each uniform block to 64 KB, the constant buffer size of Direct3D 11. Upstream
    limited all blocks of a shader together to 6,208 bytes, a GLES budget that GLES keeps.
  - Bundles record storage buffers and storage images with name, Metal index, set, binding and read-only and the
    workgroup size of a compute shader. The new fields are at the end of `BackendShader` and older bundles keep their
    bytes.
  - A bundle entry may give its backends, as in `"targets": ["metal_desktop", "vulkan"]`. A vertex stage that writes
    `gl_Layer` needs `--metal-version=2.2` or later.
  - `samplerBuffer` and `imageBuffer` are recorded as texel buffers. The companion buffer of the image atomics of
    Metal takes an index after every uniform and storage buffer. Textures and samplers declared apart are recorded
    apart, with explicit Metal indices after the combined ones.
  - Single-file compiles define the `IMPELLER_TARGET_*` macro of the target as bundles do.
  - The options `"metal_preserve_invariance"`, `"metal_safe_math"` and `"spirv_optimize": false` apply per shader. The
    folds of spirv-opt are not IEEE-exact.
- `0021-impeller-s2-formats-layered-textures-compute.patch` (mcsm9) adds to Impeller on Metal and Vulkan. GLES refuses
  these features.
  - Every uncompressed format that Metal and Vulkan share, D16 and D32 float, BC2, BC4, BC5 signed and BC6H and 2x
    MSAA.
  - 2D arrays, 3D textures and cube arrays, uploaded per layer or depth slice. Texture views of a mip range and a layer
    range with `Context::McsmMakeTextureView`. Depth-only render targets and sampled depth, also multisampled.
  - The attachment slice `kMcsmAllLayers` attaches every layer and the vertex stage picks the layer of each primitive.
    Indirect draws and dispatches with `McsmSetIndirect` and storage images in compute passes.
  - Samplers with a comparison function, clamp-to-border, mirror-clamp-to-edge, LOD clamps and a LOD bias on Vulkan.
    Textures and samplers bind apart with `McsmBindSeparateTexture` and `McsmBindSeparateSampler`.
  - Texel buffers with `McsmBindTexelBuffer`, as texture-buffer views on Metal and texel buffer views on Vulkan.
  - `ShaderLibrary::McsmRegisterFunction` compiles source with preserved invariance and safe math when the bundle asks.
  - Half, normalized and packed vertex formats and step rates per instance.
  - Copies between mip levels and slices and to buffers with `BlitPass::McsmCopyTextureToTexture` and
    `McsmCopyTextureToBuffer`. Mip generation on Vulkan covers every layer.
  - On Vulkan, compute passes move images to the layouts they read them in and storage images back to shader-read.
    Compute writes are ordered before every later stage. Sampled depth textures end their pass shader-read. The device
    of the embedder enables the features that these need where the GPU has them.
- `0022-gpu-layered-textures-storage-compute.patch` (mcsm9) is the Flutter GPU side of 0021 in `lib/gpu`, with layered
  textures and views, storage buffers, indirect draws, whole sampler states, compute pipelines and passes, copies, mip
  generation, texel buffers and separate textures and samplers. A slice of -1 attaches every layer. A D16 or D32 float
  texture attaches as depth only. Feature bit 2048 on Metal and Vulkan.
- `0023-impellerc-subpass-inputs-metal.patch` (mcsm10) gives a subpass input no explicit Metal texture index. With
  0020 the framebuffer blend shaders read the wrong colour attachment and their pipelines failed to build.
- `0024-impeller-unused-bindings-srgb-views-vulkan-bindings.patch` (mcsm10) changes `impeller/core` and
  `impeller/renderer/backend`.
  - The Metal binding caches take a bind at index 0xFFFFFFFF as a no-op. A resource that a stage declares and does not
    read has that index and binding it crashed the AGX driver.
  - A texture view may take the sRGB twin format of its texture, for 8-bit RGBA or BGRA, on Metal and Vulkan. On
    Vulkan 8-bit colour render targets are created mutable-format.
  - A Vulkan pipeline takes 128 bindings and descriptor pools 256 storage buffers.
- `0025-gpu-leaf-indirect-binding-resend-srgb-views.patch` (mcsm10) changes `lib/gpu`. A vertex stage without inputs
  loads. Storage buffers, texel buffers and separate textures and samplers go to the Metal encoder only when they
  changed or another binding took their index. `RenderPass_McsmDrawIndirectCached` is a leaf call that returns 2 when
  the pass has no pipeline yet. `Texture_McsmInitializeViewFormat` makes a view in the sRGB twin of the parent. Feature
  bit 4096 on Metal and Vulkan.
- `0026-impellerc-gpu-unused-resources.patch` (mcsm10) marks a resource that its stage does not read as `mcsm_unused`
  in the bundle. The field is written only when true and other bundles keep their bytes. Flutter GPU leaves such a
  resource out of the descriptor layout of the pipeline and binds it as a no-op on every backend. On Vulkan its binding
  took the place of the first resource of the other stage before.
- `0027-profile-heap-sample-traces-flag.patch` changes `shell/common/switches.cc` and
  `FlutterVSyncWaiter.mm`. Profile builds accept `--heap_sample_traces` and profile and release builds
  `--scavenge_census`, as Dart flags. macOS profile builds compile on the macOS 27 SDK. Release builds are unchanged.
- `dart/0001-vm-heap-sample-traces.patch` changes `runtime/vm/object.cc` of the Dart SDK.
  `--heap_sample_traces=<bytes>` records about one allocation per that many bytes as a profiler allocation trace with
  its Dart stack. With `--no-inline-alloc` and AOT code compiled with it, every allocation passes the check, and
  `getAllocationTraces` gives allocation by call site weighted by bytes. `--scavenge_census=<n>` prints, every n young
  collections, the bytes that they copied and promoted per class. Both are compiled out of release builds.
- `0028-gpu-detach-gc-idle.patch` (mcsm11) changes `lib/gpu/context`. `InternalFlutterGpu_McsmDetach(wrapper)` detaches
  a Flutter GPU wrapper from its native object at once and the wrapper can be initialized again.
  `InternalFlutterGpu_McsmGcIdle(budget µs, min bytes, max bytes)` calls `Dart_McsmIdle`. Feature bit 8192 on every
  backend.
- `dart/0002-vm-mcsm-idle.patch` (mcsm11) adds `Dart_McsmIdle(deadline, min_new_bytes, max_new_bytes)` to the Dart SDK,
  an idle point for the embedder in place of `Dart_NotifyIdle`. A young collection runs when new space holds the
  minimum and the estimate of the VM ends by the deadline, or when new space holds the maximum. A finished mark is
  finalized and a mark starts only at the soft threshold. No idle compaction runs and the page cache is kept. While
  such calls arrive, one in the last 100 ms, a finished mark waits for the next call. A VM whose embedder does not call
  it behaves as before.
- `0029-gpu-old-space-heap-figures.patch` (prismarine1) adds `InternalFlutterGpu_McsmOldSpace(request)` and
  `InternalFlutterGpu_McsmHeap(which)` to `lib/gpu/context`, both through `Dart_McsmOldSpace`, with feature bit 16384.
  A request of 1 starts an old-space mark now and 2 runs a young collection and a mark-compact with the page cache of
  the VM emptied. The heap figures are the old space used, its capacity and external size and the new space used and
  its capacity, in bytes.
- `dart/0003-vm-mcsm-old-space.patch` (prismarine1) adds `Dart_McsmOldSpace(request, figures)` to the Dart SDK. The VM does not
  compact on its own while the incremental compactor is on. That compactor moves at most a quarter of new space per
  mark, only from pages at most half full and the old space keeps the pages that its fragmentation holds.
- `0030-gpu-prismarine-names.patch` (prismarine1) gives the exports of Flutter GPU their prismarine names. Each
  `InternalFlutterGpu_Mcsm*` and `InternalFlutterGpu_<class>_Mcsm*` export of the patches above is
  `InternalFlutterGpu_Prismarine*` and `InternalFlutterGpu_<class>_Prismarine*`, such as
  `InternalFlutterGpu_PrismarineFeatures`, with the same feature bits. The Linux and Windows embedders read
  `PRISMARINE_RENDERER` and then `MCSM_RENDERER` and the Linux compositor reads `PRISMARINE_VK_DUMP`. The C++ names
  inside the engine keep their forms.
- `dart/0004-vm-prismarine-names.patch` (prismarine1) renames `Dart_McsmIdle` and `Dart_McsmOldSpace` to
  `Dart_PrismarineIdle` and `Dart_PrismarineOldSpace`.
- `dart/0005-vm-held-mark-every-finalize.patch` keeps a mark that `Dart_PrismarineOldSpace(1)` started for the
  compaction on every finalize path of the VM: an old-space allocation, a promotion, the marker's interrupt and
  `Dart_NotifyIdle` leave it alone as `Dart_PrismarineIdle` did. Only the hard threshold or the compaction finalizes
  it. Before, a hold of a scene switch without idle calls for 100 ms ended the mark as a sweep and the compaction marked
  again.
- `0031-gpu-evacuate-rounds.patch` adds `InternalFlutterGpu_PrismarineEvacuate(max bytes, max live percent)` to
  `lib/gpu/context` and the figures 5 to 7 to `InternalFlutterGpu_PrismarineHeap`, through `Dart_PrismarineEvacuate`,
  with feature bit 32768.
- `dart/0006-vm-prismarine-evacuate.patch` adds `Dart_PrismarineEvacuate(max bytes, max live percent, figures)`, a round
  of incremental compaction. It starts a mark now whose finalize, at the next idle call, moves the live objects of the
  emptiest pages, those at most the given percent full, up to the given bytes, frees the pages and empties the page
  cache. The pause grows with the bytes moved. While a round runs, the store buffer takes 16 times its usual blocks
  before a scavenge stops the round. The figures are the rounds finished, the bytes the last one moved and the
  capacity it gave back. With `--verbose_gc` each round prints its pages and bytes, and a round that a full store buffer
  stopped says so.
- `0032-macos-hdr-surfaces.patch` adds `-[FlutterViewController setPrismarineHeadroom:]`. A headroom above 0 makes the
  view's surfaces `kCVPixelFormatType_64RGBAHalf` IOSurfaces with RGBA16Float textures in `kCGColorSpaceExtendedSRGB`,
  tagged with `kIOSurfaceContentHeadroom` on macOS 15 and later. Their layers take `preferredDynamicRange` high and the
  headroom as `contentsHeadroom` on macOS 26 and later, `wantsExtendedDynamicRangeContent` on macOS 14 to 25. Impeller's
  offscreen layers follow the RGBA16Float backing store. A switch between SDR and HDR flushes the cached surfaces. A
  headroom of 0 keeps the surfaces of the stock engine, byte for byte. Feature bit 65536 on Metal.
- `0033-windows-hdr-swapchain.patch` adds `FlutterDesktopViewSetPrismarineHdr(view, hdr, paper white nits, peak nits)`
  and `FlutterDesktopViewGetPrismarineHdr(view)` to the Windows embedder. The Vulkan instance enables
  `VK_EXT_swapchain_colorspace` and the device `VK_EXT_hdr_metadata` where they are listed. In HDR mode the backing
  stores are R16G16B16A16_SFLOAT and the swapchain takes R16G16B16A16_SFLOAT in scRGB, else A2B10G10R10 in HDR10. The
  present draws the backing store with the SPIR-V of `mcsm_vulkan_present.vert` and `.frag`: extended sRGB decoded to
  linear, scaled by paper white over 80 nits and, for HDR10, converted to BT.2020 under the PQ curve. The peak goes to
  the display as HDR metadata. The compositor asks for a backing store every frame and the device keeps released ones
  for reuse, until patch 0053 lets the engine keep them. A display without an HDR colour space stays SDR. With HDR off
  the copy path of patch 0015 stays.
- `0034-linux-hdr-wayland-subsurface.patch` adds `fl_view_set_prismarine_hdr(view, hdr, paper white nits, peak nits)`.
  On Wayland a desynchronized subsurface of the toplevel's surface, with an empty input region, takes the swapchain
  of 0033 with an HDR colour space where the compositor offers one through its colour management. The view under it
  is painted black. X11, a compositor without subsurfaces or a swapchain without an HDR colour space stay SDR, with a
  log line that gives the reason. The build links `wayland-client`.
- `0035-vulkan-float-backing-stores.patch` lets the embedder take a Vulkan backing store in R16G16B16A16_SFLOAT, the
  format of the HDR modes of 0033 and 0034, by mapping it in `VkFormatToImpellerFormat`.
- `0036-linux-present-wayland-subsurface.patch` presents every frame on Wayland through the subsurface of 0034, in SDR
  as a copy into a BGRA8 swapchain, from the view's first draw on. The renderer then queues no GTK draw for a frame and
  paints nothing under the subsurface. The GTK draw of a frame cost 13.5 ms of the main thread at 3840 × 2160 on a Ryzen
  7 5800X: a new 33 MB cairo surface, two fills of it and its upload under the frame, since GL's texture had alpha.
  Without a subsurface GL's texture is RGB8, which GDK draws without that upload, and the draw runs after the frame
  mutex is released.
  The present holds no lock that the GTK thread takes, since it can wait for the compositor's events, which the GTK
  thread reads. A switch of HDR is a request that the raster thread applies before its next frame.
- `0037-linux-fractional-scale-subsurface.patch` renders the view at the Wayland compositor's fractional scale where
  the frames go to the subsurface. GTK 3 knows only integer scales, so on a monitor at 1.25 a full-screen view
  rendered 6144 × 3456 pixels for a 3840 × 2160 monitor. The subsurface takes a `wp_viewport` over the view's logical
  size and a `wp_fractional_scale_v1`, both written out for the wayland-client 1.18 of the sysroot. Once the scale is
  known the view sends its metrics and its pointer, scroll and touch positions at that scale.
- `0038-linux-subsurface-mailbox.patch` presents the subsurface's swapchain in MAILBOX mode. A FIFO present waits
  for the compositor to show the last frame, and mutter on a headless virtual monitor shows a subsurface's frames only
  when something else redraws the screen: the raster thread waited up to 21 s there. The engine paces its frames by
  the vsync of 0041 at the monitor's refresh rate, which gives the subsurface at most one frame a refresh.
- `0039-gpu-pipeline-specialization-constants.patch` adds
  `InternalFlutterGpu_RenderPipeline_PrismarineSetConstants(pipeline, constants)`. A `Float32List` gives a render
  pipeline its specialization constants by constant id, which a shader declares as `layout(constant_id = n) const float
  name = default;`. Its pipeline descriptors carry them to both stages. On Metal a stage whose function declares
  function constants is always specialized, with no constants given too, which takes the shader's defaults, since
  Metal builds no pipeline from such a function unspecialized. The fragment function is also specialized whenever
  constants are given, as before. A function is specialized by its own MSL name, since Flutter GPU registers its
  functions under scoped names that name no function of the library. Vulkan gives the constants to every stage as
  before. The descriptor's hash covers them. The patch changes `lib/gpu` and Impeller's Metal pipeline library and
  shader functions on every target and no embedder. Compute pipelines take no constants. flutter_gpu's G19 and the
  checks of gpu_smoke's `release_prismarine5.dart` use it.
- `0040-gpu-unused-uniform-blocks.patch` (prismarine7) marks a uniform block that its stage declares and does not read
  as `mcsm_unused` in the bundle, as 0026 does for other resources, and other bundles keep their bytes. Flutter GPU
  leaves such a block out of the descriptor layout of the pipeline and binds it as a no-op in render and compute passes.
  On Vulkan the block took a dynamic uniform buffer at binding 0 that no draw bound. The set was then bound with fewer
  dynamic offsets than its layout has, which Vulkan does not allow, and NVIDIA's driver 610 crashed in
  `vkCmdBindDescriptorSets`. A Vulkan draw that gives fewer offsets than the dynamic uniform buffers of its pipeline is
  skipped with a validation log line that gives the pipeline. The bundle copier of prismarine_shaders keeps the mark.
  The checks of gpu_smoke's `release_prismarine7.dart` use it. On prismarine6 the last of them ends the run on the RTX
  4060 Ti.
- `0041-linux-vsync-monitor-rate.patch` (prismarine8) gives the Linux embedder a vsync callback. Without one the engine
  paces its frames by `VsyncWaiterFallback`, a timer with a fixed interval of 1/60 s, which kept a 120 Hz monitor at 60
  frames a second. The callback gives each frame the next tick of a grid at the refresh period of the monitor that shows
  the implicit view, else of the primary monitor. The GTK thread reads the period again once a second, which follows a
  move of the window to another monitor and a change of its mode. A monitor with a variable refresh rate gives its
  highest rate. On the workstation's headless GNOME Shell at 3840 × 2160 and 120 Hz, a light scene of a game ran at 114
  frames a second where the timer gave 60, with the same stage times. `fl_engine_test`'s `VsyncOnPeriodGrid` checks the
  grid. The mock engine of the unit tests gets `GetCurrentTime` and `OnVsync`, which the start of the engine calls.
  `flutter_linux_unittests` builds in under a minute in a copy of the out dir `host_debug`.
- `0042-gpu-device-private-uploads.patch` (prismarine9) writes bytes into a device-private buffer.
  `InternalFlutterGpu_DeviceBuffer_PrismarineUpload` copies them into a staging buffer in host memory and submits a
  buffer-to-buffer copy at once, through `BlitPass::PrismarineCopyBufferToBuffer`. The copy is a blit on Metal and
  `vkCmdCopyBuffer` between two memory barriers on Vulkan. The offset and the length are multiples of 4. The staging
  buffer is a cached host-visible one, and a device without cached host-visible memory gets one of the staging pool.
  Feature bit 131072 is set on Metal and Vulkan and flutter_gpu's G20 uses it. Without the patch every buffer that an
  app fills from the CPU is host-visible. On Vulkan such a buffer goes into the heap that is device-local and
  host-visible, which a discrete GPU without resizable BAR limits to 256 MB, and the buffers past it go into system
  memory. The GPU reads those across PCIe in each frame. On the RTX 4060 Ti without resizable BAR a forest scene of a
  game with 780 to 900 MB of cooked geometry took 37 to 61 ms of GPU time a frame at the median and 64 to 66 ms at
  p90, at 19 to 20 frames a second. With its geometry in device-private buffers the scene took 2.8 to 2.9 ms and 9 to
  12 ms at 65 frames a second, and the BAR held 167 MB in place of 239 to 245 MB. A scene of a second game that fits
  the BAR kept its times. On an M2 Pro both scenes kept their times and their frames byte for byte.
  `BlitPassVKTest.PrismarineCopyBufferToBufferCopiesBetweenBarriers` checks the copy and its barriers on the mock of
  Vulkan. It copies between two device-private buffers. A host-visible buffer of the mock is not always made. In a copy
  of a macOS out dir made with `cp -c`, `FlutterMacOS.xcframework` kept the old library after the build and
  `flutter/sky/tools/create_xcframework.py` had to run again. The builds in place of prismarine9 made it with the
  export.
- `0043-gpu-kept-draws.patch` (prismarine10) keeps draws of every kind in `lib/gpu` (`kept_draw.h`, `kept_draws.cc`). A
  `DrawList` holds `KeptDraw`s, which lists share and which do not change once made. A record holds everything that the
  draw sent: the Impeller pipeline, uniform blocks, textures with samplers, storage buffers, texel buffers, separate
  textures and samplers, vertex and index buffers, the counts, the indirect argument buffer, the stencil reference and
  the viewport, scissor or viewport array. `RenderPass_PrismarineSetFrameTable` gives a pass the buffers of the frame
  that take turns, sorted by address for the lookup of each recorded binding. A recorded binding of such a buffer keeps
  its place in the table. A replay binds the buffer at that place in the table of the replaying pass.
  `RenderPass_PrismarineReplayRange` sends a range of records again and appends them to the list that the pass records
  into. A replay whose table lacks a place fails before it sends anything. A draw recorded without a viewport or scissor
  gets the whole target. `DrawList_PrismarineSame` compares two records by part. A recording pass sends copies of its
  vertex buffer views to the backend, which takes the buffers out of the views it gets. The records then own their
  buffers. On Metal a replay leaves out a binding that the draw replayed before it sent to the same index. With
  `PRISMARINE_KEPT_LOG` set, a compare that finds a binding different logs both. The replays that failed are logged by
  cause. Feature bit 262144 on Metal and Vulkan, flutter_gpu G21. gpu_smoke's `lib/kept_draws.dart` checks it.
- `0044-vulkan-draw-records.patch` (prismarine10) gives a kept draw of patch 0043 on Vulkan records of the backend
  (`draw_record_vk.h`, `draw_record_vk.cc`): the pipeline, a descriptor set of its own with the dynamic offsets, the
  vertex and index buffers and the counts or the indirect arguments, with the buffers, texture sources and texel views
  that its bindings hold. From its second replay on, a replay of a kept draw that finds no record for the buffers that
  its places hold now goes through the bindings and writes the record's set in place of a set of the command buffer's
  pool. A later replay with the same buffers binds the pipeline, the set and the buffers that the pass does not hold
  already, then draws, without making a binding, a key or a set. A kept draw keeps up to four records, the oldest
  replaced first. A draw whose buffers take turns over three frames has three. The sets come from pools of the context
  that free a set with its record. A command buffer that binds a record tracks it once a pass, by the serial of the
  pass. `RenderPassVK` does not bind an empty list of vertex buffers, which Vulkan refuses, nor a viewport or a scissor
  equal to the last one set. With `PRISMARINE_VK_RECORD_CHECK=1` a replay that would draw from a record draws through
  the bindings and compares the record that this makes with the kept one. `PRISMARINE_KEPT_LOG` logs the replays drawn
  from records and the records made. gpu_smoke's `lib/kept_draws.dart` replays a draw from its records.
- `0045-vulkan-compute-subresource-layouts.patch` (prismarine11) keeps the layouts of a Vulkan compute pass by
  subresource in `ComputePassVK`. A view of a texture keeps a layout of its own. Two views of one texture array can
  cover the same layers, such as storage views that start at layer 4 and at layer 0 of one texture array of 16 layers.
  The pass keeps the layout of each mip level and array layer that one of its bindings moved. A storage image moves each
  of its subresources from the layout that the pass left it in, or else from the layout of the view. A texture of an
  image that the pass moved before moves the same way. At the end of the pass each subresource that the pass left in
  `GENERAL` goes back to `SHADER_READ_ONLY_OPTIMAL` once, when its texture has the shader-read usage. Without the patch,
  two such views in one pass give the Khronos validation layer `VUID-VkImageMemoryBarrier-oldLayout-01197`.
  `TextureSourceVK` gives the first mip level and array layer that it covers.
- `0046-vulkan-optional-features-sync.patch` (prismarine12) reports two optional features of a Vulkan device and fixes
  the hazards that the synchronization validation of the Khronos layer reported. Feature bit 524288 is set where an
  indirect draw may start at a first instance other than 0: on Metal and on Vulkan with `drawIndirectFirstInstance`.
  Without it Vulkan takes the first instance of an indirect draw as 0. Bit 1048576 is set where every storage image
  extended format can be a storage image: on Metal and on Vulkan with `shaderStorageImageExtendedFormats`. Bit 2097152
  marks an engine that reports the two, on every backend. The SPIR-V capability `StorageImageExtendedFormats` needs no
  feature in Vulkan, while a storage image of such a format needs the storage feature of its format.
  `Context_SupportsTextureFormat` with `shader_write` gives that feature on Vulkan, where it returned true before. The
  embedder's renderer line names a missing feature. `PRISMARINE_VK_FEATURES_OFF` keeps the listed features off, and with
  `extendedFormatStorage` in the list the extended formats report no storage. The barriers that the fixes change are
  these. Mip generation makes the levels past the first visible to the transfer writes of its blits, a render pass's
  incoming dependency covers colour attachment reads of a loaded attachment and copies before the pass, a copy of a
  texture into a buffer moves the texture for a transfer read, a copy of a texture into another or a resize moves the
  destination to shader-read after the transfer write, and a copy of a texture level into a buffer makes the buffer
  visible to later reads. flutter_gpu's G22 and gpu_smoke's `lib/optional_features.dart` use the bits.
- `0047-vulkan-command-pool-trim.patch` (prismarine13) keeps fewer command buffers in Vulkan's recycled command
  pools. A recycled pool that holds more than 64 command buffers frees them and resets with `eReleaseResources`, and
  the recycler keeps at most 8 idle pools and destroys a pool past that limit. Before the patch a pool kept every
  command buffer of its busiest moment for reuse, and the driver kept its memory for each. One `Texture.overwrite`
  takes a command buffer of its own, and a scene's load fills a pool with hundreds of them. On the RTX 4060 Ti with
  driver 610 the driver's memory for command buffers grew by about 40 MB with each session of a game that loaded its
  scenes again. The patch touches only `command_pool_vk.cc`.
- `0048-vulkan-backing-store-free-images.patch` (prismarine14) lets go of the free backing-store images of the
  Linux and Windows embedders that no frame takes again. `McsmVulkanDevice` kept up to four released images for reuse,
  whatever their size, and took one only for a backing store of the same size. A view that changed its size kept its
  old images until the end: on the workstation's 3840 x 2160 monitor at a scale of 1.25 the view starts at 6144 x 3456
  and draws at 2664 x 1638 and 2560 x 1440 before 3840 x 2160, and the three earlier sizes held 113 MB of device memory.
  A free image that no frame took in the next eight releases now goes. The patch touches only `mcsm_vulkan_device.cc`
  and its header.
- `0049-embedder-root-sample-count.patch` (prismarine14) makes the MSAA sample count of the root layer an
  app's choice. The Metal and Vulkan backing stores of the embedder rendered the layer at 4x. On a GPU without
  lazily allocated memory, such as an NVIDIA GPU, its colour and depth-stencil take about 255 MB at 3840 x 2160.
  `InternalFlutterGpu_PrismarineRootSampleCount` takes 1, 2, 4 or 8 and returns the count in effect, the highest count
  of the device up to the requested one. `InternalFlutterGpu_PrismarineRootSampleCounts` gives the counts of the
  device as a mask, from `supportsTextureSampleCount` on Metal and from the sample counts that colour, depth and
  stencil attachments all have on Vulkan. At 1 the layer renders into the embedder's texture or image without a
  resolve. A cached backing store of another count is not taken again and the next frame draws at the new count.
  `SampleCount` gains `kCount8`. The depth-stencil that `RenderTarget` makes for an MSAA target takes the count of
  its colour.
- `0050-windows-vulkan-fifo.patch` (prismarine15) presents the Vulkan swapchain of a Windows view in FIFO mode. The
  view took FIFO only while DWM composition was off, which Windows 10 and 11 do not allow. It presented in MAILBOX
  mode, or IMMEDIATE where MAILBOX was missing. In MAILBOX mode a picture shows at the first refresh after its GPU work
  ends and a newer picture replaces it. On the RTX 4060 Ti at 3840 x 2160 and 120 Hz the GPU took about 8 ms of a
  refresh of 8.33 ms. The show times then drifted against the game times of an app that paces its frames on whole
  refreshes. Camera pans and animation shook. FIFO shows each picture once and in the order of the presents. It
  holds the raster thread back when the pictures queue up. A change of DWM composition no longer changes the mode.
  Decided on 2026-12-13.
  - The swapchain takes three images in FIFO mode where the surface allows it, one on screen and up to two that wait
    for their refresh. With two images the raster thread would wait for each refresh before its copy and the GPU
    would idle until the next frame came. A picture presented behind a waiting one shows one refresh later than in
    MAILBOX mode, 8.3 ms at 120 Hz. The queue stays empty while frames start on the vsync grid and finish within a
    refresh.
  - `PRISMARINE_VK_PRESENT=mailbox` gives the old modes for comparisons. The swapchain logs its mode and image count
    when they change, as `swapchain: FIFO, 3 images`, on Linux too. The Linux subsurface keeps the MAILBOX mode of
    0038 and its image count.
- `0051-gpu-shared-frame-tables.patch` (prismarine16) lets the render passes of a frame share one frame table
  (`RenderPass_PrismarineSetFrameTableVersion`). The app names each table by a version and gives a new one whenever a
  place holds another buffer. A pass with the version of the last table made takes that table, and the engine reads the
  buffers again only for another version. Each pass copied the table of about 500 buffer references and sorted its
  index by address before, for each of about 85 passes a frame. In a heavy scene on the RTX 4060 Ti under
  Linux that was about 8 % of the UI thread. The table lives on the UI thread, which records every pass. The export
  `RenderPass_PrismarineSetFrameTable` stays and makes a table for its pass alone.
- `0052-vulkan-kept-passes.patch` (prismarine18) sends a pass whose every draw is kept as one unit on Vulkan
  (`RenderPass_PrismarineReplayWhole`, `PassRecords`). `RenderPassVK` begins its render pass at its first command. A
  whole replay that finds a pass record for the buffers at the frame table places of the list's draws, the render pass
  and the framebuffer begins the pass with the contents of secondary command buffers and executes the record. Else it
  records one from the replays of the draws into a secondary command buffer, each drawn from its draw record of 0044
  or making one. A draw that cannot have a draw record fails the whole replay before the pass sends anything. A
  `PassRecords` keeps up to four records, the oldest replaced first. A pass record has a command pool of its own and
  holds its draw records and kept draws. `PRISMARINE_VK_PASS_CHECK=1` compares each draw's draw record with the one
  that the pass record binds. Feature bit 4194304 on Vulkan, flutter_gpu G25. gpu_smoke's `lib/kept_passes.dart`
  checks it.
- `0053-vulkan-kept-backing-stores.patch` (prismarine17) lets the engine keep the Vulkan backing stores of the Linux
  and Windows embedders across frames. Since 0033 and 0034 the engine asked for a backing store every frame and wrapped
  it in a new render target. Each frame then made the root layer's MSAA colour and depth-stencil textures, a view of the
  embedder's image, a framebuffer and a render pass on the raster thread. At 3840 x 2160 and 4x MSAA the two textures
  are dedicated allocations of 133 MB each. On the RTX 4060 Ti under Linux the raster thread spent about 180 µs in
  each `vkAllocateMemory`, twice a frame. A new optional compositor callback,
  `prismarine_reuse_backing_store_callback`, receives a kept backing store before the engine renders a frame into it.
  The engine collects a refused one after the frame is presented and renders the frame into a new backing store. The
  Linux and Windows embedders refuse a backing store whose format is not the device's backing format, which a switch
  of HDR changes. `McsmVulkanDevice` keeps no released images. It destroys a backing store when the engine collects
  it, after a change of size, format or root sample count. In a game's free walk on the RTX the raster thread's time
  a frame fell from about 0.8 to 0.26 ms. An app that renders no frames for a while holds the two textures, as the
  stock engine does.
- `0054-snapshot-scratch-textures.patch` (prismarine17) lets a picture snapshot, such as `Picture.toImage` or
  `Scene.toImage`, render into the MSAA colour and depth-stencil textures of the snapshot before it where size and
  format fit. Neither texture leaves the snapshot, which returns its resolve texture. An app that takes a snapshot every
  frame made both every frame on the raster thread, and on the RTX each was a dedicated allocation of about 140 µs at
  640 x 360. The textures are released after four frames without a snapshot. The resolve texture with its mipmaps stays
  new for each snapshot. A backend that resolves MSAA implicitly keeps nothing.
- `0055-gpu-command-buffer-done-time.patch` (prismarine18) gives the time at which the GPU finished a command buffer.
  The completion callback of `CommandBuffer.submit` runs as a task on the UI thread after the work that the thread does
  at that moment, such as the recording of the next frame. A time taken in the callback holds that work too. The
  completion task now reads the timeline clock where the backend reports the completion, on the fence waiter's thread
  of Vulkan and in the completed handler of Metal. `CommandBuffer_PrismarineDoneMicros` returns that time while the
  callback runs and 0 elsewhere. On an RTX 4060 Ti under Linux, the GPU times of a game's frames that the callbacks
  gave were 7.0, 11.3 and 18.7 ms at p50, p90 and p99, where a Vulkan layer with GPU timestamps measured 5.8, 7.5 and
  10.4 ms. Feature bit 8388608 on Metal and Vulkan, flutter_gpu G26.
- `0056-gpu-pipelines-ahead.patch` (prismarine19) makes a pipeline state ahead of its first draw.
  `RenderPass_PrismarinePreparePipeline` asks the pipeline library for the state of the pass as it is set and returns at
  once whether it is ready, in the making or refused. The worker threads of the context make it, at most four on Vulkan.
  A draw whose state still waits in the queue takes the job and makes it at once, since the queue has no order. Feature
  bit 16777216 on Metal and Vulkan, flutter_gpu G27.
- `0057-runtime-prismarine-Isolate.spawnUri-runs-a-compiled-.patch` (prismarine20) starts a program that was compiled
  apart from the app. `Isolate.spawnUri` with the `file:` address of an existing file loads it as a library of
  `gen_snapshot` and runs its program in an isolate group of its own. The library is a Mach-O file on macOS and an ELF
  file on Linux and Windows and unloads with its group. A file that is no such library gives an
  `IsolateSpawnException`. An address without a file runs the snapshot of the app, as in the stock engine. Feature bit
  33554432 on every backend, not in a debug engine. [prismarine_programs](../../packages/prismarine_programs/README.md)
  uses it and gpu_smoke's `lib/programs.dart` checks it. The checks pass on Metal on an M2 Pro. On Linux x64 a
  game started a program through the package.
- `0058-embedder-pipeline-cache-folder-utf8.patch` (prismarine21) reads the folder of the Vulkan pipeline cache as
  UTF-16 on Windows and gives it to the engine in UTF-8. The C runtime gave `LOCALAPPDATA` in the code page of the
  system. With a letter outside of ASCII in it, such as in the user name Zoë, an app ended with 0xC0000409 about three
  seconds after its start. Apps on prismarine18 and prismarine20 did so on a tablet, and the code was the same since
  mcsm8. `FLUTTER_VK_CACHE_DIR=0` avoids it there.

## Checks of the current release

These checks ran on release prismarine19. It is prismarine18 with patch 0056, which makes pipeline states on the
engine's worker threads ahead of their first draw.

- gpu_smoke passes every check on Metal on an M2 Pro. On Vulkan it passes every check on an RTX 4060 Ti with NVIDIA's
  driver 610 under a headless GNOME Shell, without validation and under the Khronos validation layer with its
  synchronization validation and no message limit. The layer reported no error and no hazard. 24 new states asked for in
  one frame came back after 0.6 ms on Metal and 0.2 ms on Vulkan and were ready after 15 and 6 ms.
- On Windows gpu_smoke passes every check on Vulkan on an Intel UHD 620. The 24 states came back after 1.5 ms and were
  ready after 65 ms. gpu_smoke was built in the VM on the fetched Windows x64 archive and its `flutter_windows.dll` is the
  archive's DLL byte for byte.
- A game on prismarine gave 24 frames of six scenes and their events byte for byte the same on the RTX with the engine
  libraries of prismarine18 and prismarine19.
- The same game needs 311 states for an optional look of its scenes. With empty caches of the driver the first 45 s of
  a town at 3840 x 2160 had 33 gaps over 100 ms, 18.2 s in all. With the states asked for ahead there were 8 with 7.5 s
  in all, nearly all of them in the load of the scene. A second run had 4 with 4.8 s. The states took 19 s.
- The suites of `gpu_unittests` that `prismarine engine test` runs pass in the test build of the prismarine19 tree. Patch
  0056 changes no file of Impeller, thus `impeller_unittests` did not run again.
- Each release archive's record lists 0056. Each archive holds the library of its out dir byte for byte.
- The Windows archives are built in a VM and fetched there. The VM has no Vulkan device and no arm64 CPU.
- The arm64 impellerc and font-subset of the Linux arm64 archive of prismarine6 gave the same bytes as the x64 tools
  under qemu-aarch64. From the fetched macOS x64 archive of prismarine5, gpu_smoke as a universal app run as x86_64
  under Rosetta passed the checks of prismarine5 and every check but the gaps of the worker group, whose worst gap is
  13 to 16 ms under the translation.
- A scene-like draw in gpu_smoke, with 2 vertex buffers, 2 uniform blocks, 3 textures and cull and winding per draw,
  costs 2.0 µs on the stock engine and about 0.6 µs patched on an M2 Pro. A bare draw costs 0.07 µs.
- The engines of Linux arm64 and Windows arm64 ran on no arm64 machine.

## Reference

| Platform | Backend | Embedder |
|---|---|---|
| macOS | Metal | |
| Windows | Vulkan where it works, else GLES through ANGLE on Direct3D 11 | `windows/compositor_vulkan`, `windows/egl` |
| Linux | Vulkan where it works, else GLES or GL | the GTK embedder with `fl_compositor_vulkan` |

The cache of compiled shaders across launches is the precompiled `.metallib` of a bundle on macOS, with patch 0004.
On Windows it is the ANGLE program cache of patch 0005 and the Vulkan pipeline cache. On Linux Mesa and NVIDIA keep
their own disk caches.

| Target | Built on | gn | Out dir | Size | First build |
|---|---|---|---|---|---|
| macOS arm64 | a Mac, `engine build` | `--mac-cpu=arm64` | `host_release_arm64` | 4.6 GB | about 1 h |
| macOS x86_64 | a Mac, `engine build --cpu=x64` | `--mac-cpu=x64` | `host_release` | 2.6 GB without `obj/` | 13 min at 6 jobs |
| Linux x64 | Linux x64, `engine build` | the host | `host_release` | 0.7 GB | 10 min at 10 jobs |
| Linux arm64 | Linux x64, cross-built with the Debian sysroot | `--target-os=linux --linux-cpu=arm64` | `linux_release_arm64` | 0.9 GB | 12.5 min |
| Windows x64 | Windows, `engine build` | the host | `host_release` | 2.5 GB | 23 min at 10 jobs |
| Windows arm64 | Windows, cross-built | `--windows-cpu arm64` | `host_release_arm64` | 3.6 GB | 35 min |

The tests of the Linux x64 debug test build, `out/host_debug_unopt_tests` on SwiftShader, are these.

- `impeller_unittests --gtest_filter=*/Vulkan:-*Playground*` under Xvfb with the validation layers gives 708 passes, 21
  skips and 3 failures on prismarine18. The failures are `RendererTest.CachesRenderPassAndFramebuffer` and its
  `NonMSAA` and `Mixed` cases. Patch 0017 keys the cached framebuffer and render pass of a texture by its attachments
  too, and the tests look them up with the default key 0, so they find none.
- In `gpu_unittests` the RenderPass suite and the ShaderLibrary suite pass. The CommandBuffer suite aborts in debug
  builds, since its test puts a ref-counted `CommandBuffer` on the stack. That is an upstream test bug in files that the
  patches do not touch.
