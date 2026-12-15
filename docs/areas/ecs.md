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
`archetypeOf`, `chunkOf`, `rowOf`, `firstChunk`, `nextChunk`, `rowsOf` and `idAt` read the structure of the bound slot.

## Slots

A store has one arena per slot, three by default. The writer's `begin(frame)` takes a slot that no reader holds and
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
the entities that have the component by archetype and id, then those that lost it by id.

A query visits its archetypes in the order they were made, then their chunks and rows. `firstChunk`, `nextChunk`,
`firstRow` and `nextRow` walk by chunk. `first` and `next` walk by id in the same order. With `changed`, a walk from the
frame that the bound slot was copied from, `prevFrame`, or later reads the log. A walk from an older frame skips the
chunks whose version is not above the frame and checks the row versions in the rest. The walk by id then visits the
entities that lost the component, unless the query lists it in `all`. A move of an entity during a walk fails an
assert.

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

## Checks

Run `dart test` in `packages/prismarine_ecs`. The isolate test runs one writer and two readers on separate isolates
for 3,000 frames, once with a checked store and once copying forward. `PRISMARINE_ECS_FRAMES` changes the number of
frames. The test of the generator checks that `test/gen/shapes.g.dart` is the output for `test/schema/shapes.yaml`. The
alloc lint walks the store's frame paths and the generated tables of the test schema, which it reads through
`alloc.extra_dirs` of its config. The benchmarks are `benchmark/accessors.dart` and `benchmark/locality.dart`. Compile
them with `dart compile exe` for the numbers of an AOT build.
