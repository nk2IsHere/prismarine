# Retained rendering: plan

The design is [the retained rendering design](../specs/2026-12-10-retained-rendering-design.md). Each step ends with
its checks and lands alone. Engine patches are built locally on each machine on top of the trees of the current
release and are published as a release by the owner.

## Step 1: kept draws in the engine

1. Patch 0043 in `lib/gpu`: `kept_draw.h` and `kept_draws.cc` with the record, the frame table, the replay of a range
   and the compare. `DrawList` holds shared `KeptDraw`s. `RenderPass::Replay` of patch 0008 sends `KeptDraw`s.
   Feature bit 262144 on Metal and Vulkan.
2. flutter_gpu G21: `DrawRecords`, `setFrameTable`, `record`, `stopRecording`, `replay`, `same` and
   `prismarineKeptDrawsSupported` in `lib/src/kept_draws.dart`.
3. gpu_smoke `lib/kept_draws.dart`: a replay of a uniform draw, a uniform block and a storage buffer of the frame
   table, the compare, a replay that lacks its place and a replay into a recording list. The checks of patch 0008
   (`release_7_replays.dart`) still pass.
4. Checks: gpu_smoke on Metal on the Mac and on Vulkan on the RTX with the Khronos validation layer, loaded from
   Ubuntu's package and confirmed in the loader's log.

## Step 2: kept records in the runner

1. `UniformRing`: role places written each run, with their views per frame.
2. The runner: the frame table of each pass, the records of each pass and of each draw and bucket, the frame stamp,
   the marks of an unsteady record and the modes `off`, `check` and `log` of `PRISMARINE_KEPT_DRAWS`.
3. Checks: the runner's tests, prismarine's lints with the alloc lint, D1 byte for byte on the Mac with kept draws on
   and off, the check mode over the four windows of the spec on the RTX with no record that differs, captures of
   those windows byte for byte against main on the RTX, the validation layer clean over one window.
4. A/B on the RTX and on the Mac: record ms, the UI thread's busy time and frames a second at S2's cliffs and town and
   S1's fair and chasm, two or three rounds each, kept draws on against `off` in the same build.

## Step 3: draw records on Vulkan

1. Patch 0044 in `impeller/renderer/backend/vulkan`: `DrawRecordVK` with a descriptor set of its own from pools of the
   context, made at the first replay of a kept draw with the buffers that its places hold and drawn from at the
   later ones, tracked once a pass by the pass's serial. A kept draw of patch 0043 keeps up to four records.
2. The runner: role places in three buffers of their own, a draw object's first run drawn without a record, records
   at a draw's second run within a budget of 64 more than the last run's replays.
3. Checks: gpu_smoke on Metal and on Vulkan with the validation layer, D1 on the Mac, captures of D1 and the four
   windows byte for byte on and off on the RTX, the check modes of the runner and of the records, the validation
   layer over the cliffs with kept draws on and off, the A/B of step 2 again with the 90th percentile and a long
   session of a S2 episode for the memory of the records.

## Step 4: secondary command buffers on Vulkan

Taken only when measurements show that the Vulkan calls of replayed draws from records still cost a part of a frame
worth the work.
