# ECS workers: plan

The design is [the ECS workers design](../specs/2026-12-16-ecs-workers-design.md). Each part ends with its narrow
checks. Unit tests run on the Mac. The benchmark runs on the workstation, in its container, under the lock of its
timings.

## Part 1: synchronisation

1. `sync.dart`: a mutex and a condition variable in native memory, with lock, unlock, signal, a timed wait and a leaf
   call that keeps a read in a loop, for macOS and Linux through `pthread` and for Windows through `SRWLOCK` and
   `CONDITION_VARIABLE`.
2. Checks: a test of a wait that a second isolate signals and of a timed wait that ends.

## Part 2: chunk systems and stages

1. `chunk_system.dart`: `ChunkSystem` with its query, `writes`, `readsOthers` and `runChunk`. The stage run: the chunk
   list of a stage and the loop over its chunks and systems, shared by the writer and the workers.
2. `schedule.dart`: stages from the declarations, `stageCount`, `stageOf`, `stageMicros`, the serial run of a stage.
3. The checks of a stage in the store: owner bytes per chunk, the components of the stage, no structural change and no
   change of a single component while a stage runs.
4. Checks: unit tests of the grouping, the order of writes and the checks, on one isolate.

## Part 3: the pool

1. `workers.dart`: the control memory, `WorkerPool.spawn`, the dispatch, the wait, the join of logs and page stamps,
   errors and `close`. `worker.dart`: the worker's store, its job loop, its spin, park and event loop.
2. The store: tracks and page stamps of a worker, queries on a worker by versions, `FrameWriter.close` closes its pools.
3. Checks: serial against 1, 2 and 4 workers byte for byte, versions and logs, a worker's error, a closed store, a pool
   over a reader.

## Part 4: asset tables

1. `assets.dart`: `AssetTable.create`, `place`, the typed views, `describe`, `attach` and `close`.
2. Checks: a table filled on one isolate and read on another.

## Part 5: benchmark, lints and docs

1. `benchmark/workers.dart`: the stage of a store like a game's serially and on 1, 2, 4 and 8 workers, the round trip
   of an empty stage and the check of the bytes.
2. The alloc roots of the dispatch and the worker's run, the alloc lint, `code_shape`, `analyze` and the privacy check.
3. The area page, the README and its example, `state.md`.
4. Checks: the full test suite once, the benchmark on the workstation, mcsm's build and tests with this tree linked.
