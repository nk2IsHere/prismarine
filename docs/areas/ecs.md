# prismarine_ecs

`prismarine_ecs` is an entity-component store in native memory that one isolate writes and other isolates read at the
same address. The design is in [the ECS frame store design](../specs/2026-12-15-ecs-frame-store-design.md). A game
describes its components in a schema file. `dart run prismarine_ecs:gen <schema> <out.g.dart>` writes their tables.

## Storage

The entities that have the same components share an archetype. Its rows are in chunks of 16 KB in ascending entity
order, with one packed column per field and one column of row versions per component. A component that few entities
have takes room only in their chunks. A chunk holds up to 4,096 rows. Adding or removing a component moves the row to
another archetype, which rewrites one or two chunks: an insert shifts the rows after it in its chunk, a full chunk
splits in two and neighbours that fit three quarters of a chunk merge. A location table gives each entity's archetype,
chunk and row. The getters and setters by id read it first. A component with `single: true` has one record and no
entity. Pool data is in its own regions. Each entity's offset and length in a pool are columns of its row.

`FrameWriter.create` takes the number of chunks, by default room for the capacity in the archetype of every component,
and the largest number of archetypes, 256 by default. A store that runs out of either throws and is made again larger.
`FrameWriter.grown(old, capacity:, pools:)` makes a store with a larger capacity or larger pools that holds `old`'s
entities in the frame that `old` writes. Their ids, generations, rows and pool ranges keep their places, which takes a
few block copies of the bytes in use and no work per entity. `poolTop(pool)` gives the end of a pool's highest range in
use, which tells a writer how full the pool is. A store with readers or worker pools cannot grow.

A store made with a `room` of a capacity and pool sizes grows in place. Its arenas are address space that the OS
reserves for the room without access, with `mmap` on Linux and macOS and `VirtualAlloc` on Windows, and every region is
placed for the room's sizes. The store commits each region up to its own sizes in blocks of 16 KB, the pages that
copying forward copies, at its making and at each grow. A committed page takes memory once it is written. A grow
within the room takes over `old`'s arenas and copies no bytes, after which `old` must not be written. The writer's
lists of a word per entity, the free ids and each pool's ranges, are in reserved address space too. A grow past the
room copies as above, into a room doubled until it fits. A checked store has no room. A property store of 120,000 sets
and a million records grows in about 0.2 ms with room on the workstation and by a copy in about 35 ms. On a Windows
tablet of 4 cores the copy takes up to 206 ms, as `calloc` zeroes the new layout, and the grow in the room up to
1.2 ms, most of it the commit of the doubled pools.
`archetypeOf`, `chunkOf`, `rowOf`, `firstChunk`, `nextChunk`, `rowsOf` and `idAt` read the structure of the bound slot.

## Slots

A store has one arena per slot, three by default. A store of one slot, which suits a store that no reader reads,
cannot begin a frame after its first publish. The writer's `begin(frame)` takes a slot that no reader holds and
copies into it what changed in the last published slot since the frame that the slot last held: the pages of 16 KB
written since then and, in a chunk whose rows kept their number and order, only the changed rows of the changed
components or their whole columns, whichever costs less. `copiedBytes` gives the bytes of the last `begin`. Its writes
change that slot only. `publish()` sends the slot's index to each reader as a port message. A reader on the writer's
isolate gets it within `publish` instead. A reader holds one slot at a time by default. It binds each slot that it
receives and releases the slot it held before. A reader that listens with `keep: true` keeps each slot unbound.
`bindFrame(frame)` binds the slot of that frame and releases the slot bound before and the kept slots of lower frames.
Such a reader gets first every published slot that the writer has not taken for a frame since, oldest first, as the
frame that it asks for may be older than the latest one when it subscribes. A checked store has poisoned those slots
but the latest.
`release()` frees the bound slot early and points the reader's tables to empty views, where any read throws a
`RangeError`. With three slots the writer waits only when a reader still holds the slot before the newest one. `begin`
then returns false and `waitForSlot` waits for a release, bounded by a timeout. `slotWaits` counts these waits.

A checked store fills a slot that no one holds with the bytes `0xFF`, which reads as NaN in a float and as
`0xFFFFFFFF` in an integer. Its next `begin` copies the whole slot into it. The store checks that each release comes
from a reader that holds the slot and that each slot arrives published and in frame order. `close()` on the writer
sends each reader the end of the store and frees the arenas once every reader has detached. The writer's port does not
keep its isolate alive.

## Tables

The table of a component holds raw views of the bound slot by element type, such as `rawF32`. A game keeps its tables
for the life of the store. The store points every table to each slot that it binds.

| Member | Use |
|---|---|
| `x(id)`, `setX(id, v)` | A field of one value. A setter marks the entity changed when the stored bits differ, the 64 bits of an `f64` field and the 32 of an `f32`. It throws when the entity lacks the component |
| `x(id, k)`, `setX(id, k, v)`, `readX`, `writeX` | Element `k` of an array field, or all of them |
| `x(id, i, k)`, `setX`, `xLength`, `xOffset`, `resizeX`, `writeX` | Record `i` of a pool field. A resize keeps the records that fit and zeroes new ones. `fitsPool` on the writer returns true when a resize would find room |
| `view(chunk)`, `xAt(row)`, `setXAt(row, v)`, `idAt`, `versionAt` | The chunk view: the same fields by row of one chunk. `view` returns false when the chunk's entities lack the component |
| `xBase`, `xData`, `xStride` | The index of the viewed chunk's first element in the raw list, the data of a pool and the elements of one entity or record, for bulk copies |
| `has`, `add`, `remove`, `touch`, `version` | The presence of the component, a mark without a change and the frame of the last change, a removal included |
| `ref(id)` | A ref with the fields as getters and setters, such as `ref.x = 1` |

The table of a single component has the fields as getters and setters, such as `sky.time = 1`, with `version` and
`touch`. A ref packs the index of its table among the open tables of the component on its isolate and the id into one
integer. An isolate holds up to 1,024 open tables of one component. A store holds up to 1,048,576 entities.

## Changes and queries

Each component has a version per row and per chunk, which is the frame of its last change. Each entity has the frame of
its last loss of each component. A change log per slot holds the ids changed in the slot's frame. An add, a remove, a
despawn and a setter that changes bits mark the entity once per frame. `publish` sorts each log in the store's order:
the entities that have the component by archetype and id, then those that lost it by id. A store without readers, such
as one that only its workers attach to, skips the sort, and its slots keep their logs in the order of their writes. A
reader that attaches later and gets such a slot first walks its changes by the versions.

A query visits its archetypes in the order they were made, then their chunks and rows. `firstChunk`, `nextChunk`,
`firstRow` and `nextRow` walk by chunk. `first` and `next` walk by id in the same order. With `changed`, a walk from the
frame that the bound slot was copied from, `prevFrame`, or later reads the log. A walk from an older frame skips the
chunks whose version is not above the frame and checks the row versions in the rest. The walk by id then visits the
entities that lost the component, unless the query lists it in `all`. A move of an entity during a walk fails an
assert.

## Chunk systems and stages

A `ChunkSystem` runs over chunks. Its query gives the archetypes that it visits. The query's `changed` table skips
each chunk whose version of that component is not above the frame of the system's last run. The system implements
`runChunk(chunk, from, to, since)` over the rows from `from` to `to` of a chunk, points its tables to the chunk with
`view` and reads and writes by row. `writes` lists
the components that it writes, each only in the rows of the chunk that it runs over. `readsOthers` lists the
components that it reads of other entities by id. It reads its own rows, single components and asset tables without a
declaration.

A `Schedule` groups its systems into stages in the order given. A plain `System` is a stage of its own. Chunk systems
in a row share a stage unless one reads of other entities a component that the stage writes, writes a component that
the stage writes or reads of other entities, or filters by a component that the stage writes. A chunk system that
reads of other entities a component that it writes is a stage of its own on the store's isolate alone. A stage holds up
to 64 systems. `stageCount`, `stageOf`, `runsOnWorkers` and
`stageMicros` describe the stages.

A stage visits the chunks of the archetypes that any of its systems matches, archetype by archetype and chunk by chunk
in entity order. For each chunk it runs each of its systems in order whose query matches and whose change filter keeps
the chunk. A system that reads its own row of a component that an earlier system of the stage writes gets the new
value. The order is the same on one isolate and on several, which keeps the bytes of the slot and the order of the
change logs the same.

While a stage runs, the store refuses the first change in a frame of a row outside the part of the isolate that writes
it, a change of a component that no system of the stage writes, a structural change and a change of a single
component. Each throws a `StateError` that gives the component. The checks run on one isolate too, which finds a
wrong declaration before a pool runs the stage.

## Worker pools

`WorkerPool.spawn(store, workers: n, setup: f, context: c)` starts `n` worker isolates over a writer or a reader. Each
attaches to the store's slots and calls `f(store, c)` with a store of its own. The pool also calls `f` on the store's
isolate and keeps the result as `systems`, which a schedule with the pool runs. `f` is a top-level or static function
that returns the same systems in the same order on every isolate. `c` is a value that isolates can send, such as the
descriptors of asset tables. `onThread` runs on a worker's thread each time it leaves its event loop, such as
`raiseThreadQos` of `prismarine_jobs`.

A stage on a pool splits its rows into contiguous parts balanced by rows, one for the store's isolate and one per
worker, once it has as many rows as the least `parallelRows` of its systems, 64 by default. A part starts at a chunk's
start or, in a stage that writes a bit field, at a multiple of 32 rows in a chunk, which keeps each word of the
column within one part. In a stage without one it starts at any row. A scene's few dozen skeletons, each with much
work, run on the workers with a lower `parallelRows`. The store's isolate runs
the first part itself and then waits for the workers. A worker writes the rows of its part and their versions, appends
the ids that it changes to logs of its own and lists the pages that it stamps. After the stage the writer appends the
workers' logs to the slot's logs in worker order, stamps their pages and sets the versions of the chunks that several
parts shared. Over a reader the systems read the slot that the reader holds and
write into memory of their own, such as an asset table.

The pool's memory holds the job of a stage, the chunk list, a word per chunk, a block, a mutex and a condition variable
per worker, a log area of `capacity` words for each component that a system of the pool writes and the page
stamps of each worker. The mutexes and condition variables are those of the OS: `pthread` on macOS and Linux,
`SRWLOCK` and `CONDITION_VARIABLE` on Windows. A worker that finished a stage reads its epoch in a loop for `spin`, 50
µs by default. It then waits on its condition variable for up to `park`, 100 ms by default. After that it waits in its
event loop for a port message. A process ends at most `park` after its main isolate.

An error in a worker's range fails the stage after every worker has finished it. `Schedule.run` then throws a
`StateError` with the worker, the system and the error's text. The pool runs the next stage. A worker that does
not finish a stage within `timeout`, 10 s by default, closes the pool. `close()` stops the workers and frees the pool's
memory once each has exited. The writer's `close` and the reader's `close` close the pools of their store first.

## Asset tables

An `AssetTable` holds static data in native memory with one row per id, such as clips, skeletons or masks.
`AssetTable.create(name, rows:, fields:, pools:)` takes `FieldDef`s: numbers, fixed arrays, bits and pool fields. The
isolate that makes it fills the columns through their views, gives each row a run of a pool field with
`place(field, row, records)` and sends `describe()` to the other isolates, where `AssetTable.attach` reads the same
memory.

| Member | Use |
|---|---|
| `field(name)` | The index of a field |
| `f32(field)`, `f64`, `i32`, `u32`, `u16`, `u8` | The column of a field with `count` elements per row, or a pool's data |
| `bits(field)`, `bit(field, row)`, `setBit` | The words of a bit field and one of its bits |
| `offsets(field)`, `lengths(field)` | The first element and the records of each row's run in a pool field |
| `close()` | Frees the table, on the isolate that made it |

## Speed

Reads and writes of the test schema against plain typed lists, in nanoseconds per access over 4,096 entities, AOT on
Linux with a Ryzen 7 5800X, best of five runs:

| Access | Plain list | Table | Ref |
|---|---|---|---|
| Float read | 0.74 | 1.24 | 4.11 |
| Float write of the same value | 2.46 | 5.31 | 6.45 |
| Float write of a new value, marked once a frame | 0.77 | 10.7 | 14.3 |
| Matrix read, 16 floats | 11.0 | 12.0 | |
| Matrix element read | 0.77 | 0.80 | |
| Bool read | 1.01 | 2.11 | |
| Bool write of the same value | 1.56 | 3.40 | |
| Walk of every id, a loop against a query | 0.76 | 2.05 | |

The locality benchmark has 16,384 entities with a Body and a Tag, a tenth of them with a Clock. A reader on the same
isolate reads the changed entities of each published frame. AOT on the same machine, in nanoseconds per entity:

| Read | 1 % changed | 10 % changed |
|---|---|---|
| The changed entities, four fields of three components, by chunk | 33.6 | 13.1 |
| The same by id | 24.2 | 19.4 |
| The same from the change log, with reads by id | 13.1 | 9.8 |

Copying forward into a slot of 12.6 MB, of which the chunks in use are about 2.4 MB:

| Entities changed in each frame | 1 % | 10 % | 30 % |
|---|---|---|---|
| Bytes copied by `begin` | 28,871 | 1,241,383 | 1,247,632 |
| Time of `begin` in microseconds | 39 | 62 | 59 |

A sweep of one float field takes 0.83 ns an entity by chunk with the column's base and index and 3.0 with `firstRow`
and `nextRow`. By id it takes 1.24. A loop from 0 to `rows` is the fast walk of a chunk without a filter. Random reads
of two components by id take 5.0 ns an entity.

A stage on workers, from `benchmark/workers.dart`, AOT on Linux with a Ryzen 7 5800X of 8 cores and 16 threads, under a
load average of about 4 from other work. Two chunk systems sample each agent's clip from an asset table into its local
pose and compose its world pose by the parents of its skeleton. Every frame changes every pose. The stage's time at
p50 in milliseconds, with its speed-up against one isolate:

| Workers | 4,096 agents, 185,639 joints | 256 agents in one chunk, 11,587 joints |
|---|---|---|
| None | 34.34 | 2.11 |
| 1 | 17.03, 2.02 times | 1.09, 1.93 times |
| 2 | 11.40, 3.01 times | 0.79, 2.66 times |
| 4 | 7.10, 4.84 times | 0.55, 3.81 times |
| 8 | 6.80, 5.05 times | 0.49, 4.34 times |

Every run gives the bytes of the slot of the run on one isolate. The round trip of a stage that does nothing, at p50
in microseconds with 4,096 agents:

| Workers | Back to back | After 1 ms | After 200 ms |
|---|---|---|---|
| 1 | 0.9 | 8.6 | 41.4 |
| 2 | 1.0 | 9.5 | 49.5 |
| 4 | 1.9 | 13.5 | 96.1 |
| 8 | 3.6 | 21.6 | 144.9 |

Back to back the workers still read their epoch in a loop. After 1 ms they wait on their condition variables and after
200 ms in their event loops.

## Checks

Run `dart test` in `packages/prismarine_ecs`. The isolate test runs one writer and two readers on separate isolates
for 3,000 frames, once with a checked store and once copying forward. `PRISMARINE_ECS_FRAMES` changes the number of
frames. The test of the generator checks that `test/gen/shapes.g.dart` is the output for `test/schema/shapes.yaml`. The
alloc lint walks the store's frame paths and the generated tables of the test schema, which it reads through
`alloc.extra_dirs` of its config. The workers test checks a stage on 1, 2 and 4 workers against one isolate byte for
byte, with its change logs, over 3,000 entities and over 200 entities in shared chunks. The room test grows stores
with room in place beside stores without room that grow by a copy, with one slot and with three slots and a reader,
and checks that both hold the same entities and that a grow past the room copies into a wider room. An access to a
page that was not committed ends the process on every OS. The benchmarks are
`benchmark/accessors.dart`, `benchmark/locality.dart` and `benchmark/workers.dart`. Compile them with `dart compile exe`
for the numbers of an AOT build.
