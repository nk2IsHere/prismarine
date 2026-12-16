# ECS workers

This spec adds parallel systems to `prismarine_ecs`: a pool of worker isolates that run a system over the chunks of the
slot that the writer builds, stages in the schedule and read-only native tables of static data. It is part 1 of mcsm's
`docs/superpowers/specs/2026-12-16-ecs-compute-design.md`. The store itself is in
[the ECS frame store design](2026-12-15-ecs-frame-store-design.md).

## Goals

- A system over the columns of a store runs on several cores at once. Each isolate writes only the rows of its chunks.
- The result is the same bytes as one isolate gives, the versions and the change logs included.
- Static data, such as clips, skeletons and masks, is in native tables that every isolate reads by id.
- The dispatch on the writer and the work on the workers allocate nothing per frame.
- The same behaviour on macOS, Windows and Linux, with no engine change and no native code of the package.

## Not in scope

- Several writers of one component of one row in one stage.
- Structural changes, such as spawns or added components, on a worker.
- Work stealing. The parts of a stage are fixed before it runs.

## Chunk systems

A `ChunkSystem` is a system that runs over chunks. Its `Query` gives the archetypes that it visits by `all` and `none`.
The `changed` table of the query skips each chunk whose version of that component is not above the frame of the
system's last run. The system implements `runChunk(chunk, from, to, since)` over the rows from `from` to `to` of the
chunk. It points its tables to the chunk with `view`, reads and writes by row and filters rows by `versionAt` where it
needs to. A chunk system declares two lists of tables:

- `writes`: the components that it writes, each in the rows of the chunk that it runs over;
- `readsOthers`: the components that it reads of other entities by id, such as the world of a look-at target.

A chunk system reads the components of its own rows, single components and asset tables without a declaration. It
writes no single component and makes no structural change. `run(since)` runs it alone over its chunks, as a stage of
one system.

## Stages

A `Schedule` groups its systems into stages, in the order given. A plain `System` is a stage of its own on the
writer. A chunk system joins the open stage of chunk systems unless one of four cases holds. It then opens a new stage.

- It reads of other entities a component that the stage writes.
- It writes a component that the stage reads of other entities.
- It writes a component that the stage writes. The change log of each component then comes from one system of a stage.
- Its change filter is a component that the stage writes. A chunk's version of a component then holds during a stage.

A chunk system that reads of other entities a component that it writes itself is a serial stage of its own.

A stage of chunk systems visits the chunks of the archetypes that any of its systems matches, archetype by archetype in
the order they were made and chunk by chunk in entity order. For each chunk it runs each of its systems in order whose
query matches the chunk's archetype and whose change filter keeps the chunk. The serial run of a stage and the
parallel run follow this order. A system that reads a component of its own row that an earlier system of the stage
writes reads the new value on both. The systems of one stage write in the order of chunks and then of systems. The
change log of a component, before `publish` sorts it, has the same order on one isolate and on several.

A stage with a pool splits its rows into one part for the writer and one per worker, contiguous in the order above and
balanced by rows. A part starts at the start of a chunk. In a stage that writes a bit field it starts at a multiple of
32 rows in a chunk, which keeps the words of a bit column within one part, and in any other stage at any row. A game's
few hundred agents with poses fill one or two chunks, which several isolates then share. The writer runs the first part
itself. A stage with fewer rows than the least `parallelRows` of its systems, 64 by default, a serial stage and a stage
without a pool run on the writer alone. `Schedule.stageCount`, `stageOf(i)` and `stageMicros` describe the
stages. A system of a stage of chunk systems has the time of its whole stage in `micros`.

While a stage runs, the store refuses three kinds of write with an error that gives the component. These are the
first change in a frame of a row outside the part of the isolate that writes it, a change of a component that no system
of the stage writes and a structural change or a change of a single component. The
checks run on the first change of each row in a frame, on one isolate as on several. A mistake in a declaration fails
in the serial run already.

## The pool

`WorkerPool.spawn(store, workers: n, setup: f, context: c)` starts `n` worker isolates. Each attaches to the store's
slots, calls `f(store, c)` with its own store and keeps the chunk systems that `f` returns. The pool also calls `f` on
the writer's isolate and keeps that list as `pool.systems`. A schedule with the pool runs these systems. `f` is a
top-level or static function. `c` holds what the workers need beside the store, such as the descriptors of asset
tables. A pool over a reader runs read-only systems over the slot that the reader holds.

### Control memory

The pool allocates one native block that the writer and its workers share:

- the job of the stage: the slot, the frame, the frame copied from, the high water mark of ids, the live count, the
  archetype count, the indices of its systems in `pool.systems` and the frame of each one's last run;
- the chunk list of the stage and a word per chunk of the store: 0 outside the stage, else the rows of the stage
  before the chunk, with a flag for a chunk that several parts share;
- one block per worker of 128 bytes or more: its epoch, its state, its part as a chunk and a row where it starts and
  ends, the rows of the stage before its part and after it, the count of each of its logs, the count of its page
  stamps and its error flag;
- one mutex and one condition variable per worker, a mutex and a condition variable for the end of a stage and the
  count of workers still running;
- the change logs of the workers: one area of `capacity` words for each component that a system of the pool writes;
- the page stamps of each worker with one word per page of a slot and an error text of 1 KB per worker.

### Synchronisation

The mutexes and condition variables are those of the OS, through `dart:ffi`: `pthread_mutex_t` and `pthread_cond_t`
on macOS and Linux, `SRWLOCK` and `CONDITION_VARIABLE` on Windows. A lock and a wait are calls that leave the isolate
in native code, where the collector does not wait for them. A thread that holds a mutex may stop for a collection
while another thread waits for the mutex. An unlock and a signal do not block and are leaf calls.

The writer writes a worker's part into its block. Under the worker's mutex it raises the worker's epoch and reads its
state. A worker that waits on its condition variable gets a signal. An idle worker, which waits in its event loop, gets
a port message with an integer. The unlock of the writer and the lock of the worker order the memory. The writer then
runs its own part and waits for the count of running workers to reach 0. It reads the count in a loop with a leaf
call to the OS in each turn, which keeps the compiler from moving the read out of the loop. After `spin` it waits on
the condition variable of the end of a stage, up to `timeout` in all. A lock of that mutex after the count reaches 0
orders the memory of the workers' writes.

A worker that finished a job reads its epoch in the same loop for `spin`, 50 µs by default. It then waits on its
condition variable for up to `park`, 100 ms by default, before it returns to its event loop. A frame of 8 ms therefore
finds every worker in the condition variable. A paused game leaves the workers in their event loops, where they hold
no thread. A process exits once its main isolate ends, after at most `park`.

### A worker's run

A worker binds the slot of the job and sets the frame of its tables to the job's frame, or to -1 over a reader. Its
queries scan versions and do not read the change logs. For each chunk of its part it runs the stage's systems as above
over the rows of its part. A write marks the row's version. It marks the chunk's version only in a chunk that no other
part shares. It appends the id to the worker's log of the component, which starts at the worker's base in the area of
that component. The base is the number of rows of the stage before the worker's part, which bounds the entries of
every earlier part. A worker stamps each page that it writes in its own list. At the end it writes its counts, sets
its tables to frame -1, unbinds the slot and counts itself out.

### After a stage

The writer appends each worker's log of each component that the stage writes to the slot's change log, in worker
order, after its own entries. Each page in a worker's stamp list gets the frame in the writer's page table, which
copying forward reads. In each chunk that parts shared, the writer sets the chunk's version of each component that the
stage writes when a row of the chunk has that version. It then clears the words of the stage's chunks. An error of a
worker, or of the writer's own part, ends the stage after every worker has counted itself out. `Schedule.run` then
throws a `StateError` with the worker, the system and the text of the error. A worker that does not reply within
`timeout` fails the stage with a `StateError`.

### Closing

`pool.close()` sets the end flag, wakes every worker and completes once each has detached. Their exit message frees the
control memory. `FrameWriter.close()` closes the pools of its store first. A pool that is closed refuses a stage with a
`StateError`. A close during a stage throws.

## Asset tables

An `AssetTable` is a read-only table of static data in native memory with one row per id. Its fields are `FieldDef`s
of the schema: numbers, fixed arrays such as `f32[16]`, bits and pool fields. `AssetTable.create(name, rows:, fields:,
pools:)` allocates it. The isolate that made it fills it through the same typed views, places each row's run in a pool
with `place(field, row, records)` and then calls `describe()`. `AssetTable.attach(descriptor)` on another isolate
returns the table over the same memory. `field(name)` gives the index of a field. `f32(field)`, `u32(field)` and the
other views give the column of a field, `count` elements per row. A pool field has `offsets(field)` and
`lengths(field)` per row and its data through the same views. `close()` on the isolate that made the table frees it.
The tables are made at load and live as long as the data that they hold.

## Testing

- A chunk system run serially and on 1, 2 and 4 workers over the same writes gives the same bytes of the slot, the
  same versions and the same change logs, before and after `publish`.
- Stages: the grouping of systems by their declarations, a reader of other entities after its writer, a serial
  stage of one system and the order of writes in a stage.
- The checks of a stage: a write outside the chunks of an isolate, an undeclared component and a structural change.
- A worker's error ends the stage with its text. The pool runs the next stage.
- A store closed while workers are attached closes the pool. A pool closed refuses a stage.
- Asset tables: create, fill, describe and read on another isolate.
- The alloc lint over the dispatch, the worker's run and the stage loop.

## Benchmark

`benchmark/workers.dart` builds a store like a game's: 4,096 agents with skeletons of 32 to 64 joints in pools, clips
in an asset table and a system that samples each agent's clip into its local pose and a second one that composes the
world pose by the skeleton's parents. It reports the time of the stage serially and on 1, 2, 4 and 8 workers, the round
trip of an empty stage on each and checks that every run gives the bytes of the serial one.
