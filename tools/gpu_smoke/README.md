# gpu_smoke

gpu_smoke checks that Flutter GPU works with a given engine on a given desktop platform. The app renders a 4×4 texture
through the `ScreenCopy` of [prismarine_scene](../../docs/areas/scene.md) into a 64×64 target, waits for the GPU
and reads a pixel back. It times 2,000 draws with and without a texture bind per draw, prints `SMOKE` lines and exits
with 0 when the pixel matched.

Run it on each platform after a change to the engine. The engine, flutter_gpu and gpu_smoke are described on [the
area page of the engine](../../docs/areas/engine.md).

The app uses `third_party/flutter_gpu`. On the patched engine it runs the slot binds and leaf draws and on the prebuilt
engine of Flutter it runs the stock calls. The runners turn Flutter GPU on, with `FLTEnableFlutterGPU` on macOS,
`fl_dart_project_set_enable_flutter_gpu` and Impeller on Linux and `set_enable_flutter_gpu` on Windows.

The checks of each engine release are in `lib/`, one file per release, such as `lib/release_9.dart` for the checks of
release 9: a 64 KB uniform block, storage buffers in fragment shaders, array and 3D textures, rendering into an array
layer, texture views, the added formats as targets, a 2x MSAA D16 target read per sample, a compute pass with storage
buffers and images, indirect dispatches and draws and per-frame array uploads.

`lib/kept_draws.dart` checks the kept draws of engine patches 0043 and 0044: a replayed draw with a uniform block, a
uniform block and a storage buffer of the frame table bound at their place in the replaying pass's table, replays
that take turns between two buffers of the table for three rounds, which on Vulkan draw from the backend's records
after the first round, the compare of two records, a replay that lacks its place and a replay into a recording
list.

`lib/kept_passes.dart` checks the kept passes of engine patch 0052 on Vulkan: a pass that sends nothing still clears
its target, a pass of 20 draws sent whole for three rounds while a buffer of its frame table takes turns, a whole
replay into a recording list and a whole replay that the pass refuses after a draw.

`lib/done_time.dart` checks the completion time of engine patch 0055 on Metal and Vulkan: 0 outside a completion
callback, a time between the submit and the callback inside one, and a time before the end of 20 ms of work on the UI
thread for a command buffer submitted before that work, whose callback runs after it.

`lib/pipelines_ahead.dart` checks the pipeline states of engine patch 0056 on Metal and Vulkan: 24 new states asked for
in one frame are all made on the worker threads, a draw with one of them gives its colour and so does a draw with a new
state while 24 others are in the making.

`lib/worker_group.dart` checks a worker in an isolate group of its own, made by `Isolate.spawnUri` with a `file:` URI
from the app's own AOT snapshot. The same allocating job runs in that group, in the UI's group through `Isolate.run`
and not at all, while the UI isolate measures the gaps of a 1 ms timer. The check passes when the worst gap with the
worker group stays within 8 ms of the idle run's. It needs no patch of the engine.

`lib/programs.dart` logs the feature bits of the engine and checks patch 0057. The app compiles a program with the
engine's `gen_snapshot`, starts it, runs 1,000 steps of it with 100 requests each, takes an exception of it and ends an
endless loop. Set `GPU_SMOKE_PROGRAM` to the program's kernel file and `GPU_SMOKE_GEN_SNAPSHOT` to the compiler in the out
folder of the engine. Without them the app logs the bits alone. This command, run in `tools/gpu_smoke`, makes the kernel
file.

```sh
dart run tool/build_program.dart <out folder of the engine> <kernel file>
```

## Building and running

Run the checks on the patched engine of your computer and with `--stock` on the engine of Flutter, from the root of
your checkout.

```sh
prismarine run --app=tools/gpu_smoke
prismarine run --stock --app=tools/gpu_smoke
```

The build hook of the app builds the smoke bundle and the bundle of the release 9 checks, which `prismarine.yaml`
lists. The shaders of the release 9 checks need the impellerc of the patched engine and the one of the Flutter SDK
refuses them. With `GPU_SMOKE_OUT=<file>` the app also writes its `SMOKE` lines into that file. `Dockerfile.linux` is an
image for a Linux build and a headless run under Xvfb and Mesa.

## Platforms

The app has runners for macOS, Linux and Windows. On the patched engine it draws with Metal on macOS and with Vulkan
on Linux and Windows. The results per platform are in [the engine
README](../../third_party/flutter_engine/README.md).
