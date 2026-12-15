# prismarine_ecs

`prismarine_ecs` is an entity-component store in native memory that one isolate writes and other isolates read at the
same address. The design is in [the ECS frame store design](../specs/2026-12-15-ecs-frame-store-design.md). A game
describes its components in a schema file. `dart run prismarine_ecs:gen <schema> <out.g.dart>` writes their tables.

## Slots

A store has one arena per slot, three by default, each a copy of the whole state. The writer's `begin(frame)` takes a
slot that no reader holds and copies the last published slot into it. Its writes change that slot only.
`publish()` sends the slot's index to each reader as a port message. A reader holds one slot at a time. It binds each
slot that it receives and releases the slot it held before. `release()` frees the slot early and points the reader's
tables to empty views, where any read throws a `RangeError`. With three slots the writer waits only when a reader
still holds the slot before the newest one. `begin` then returns false and `waitForSlot` waits for a release, bounded
by a timeout. `slotWaits` counts these waits.

A checked store fills a slot that no one holds with the bytes `0xFF`, which reads as NaN in a float and as
`0xFFFFFFFF` in an integer. It checks that each release comes from a reader that holds the slot and that each slot
arrives published and in frame order. `close()` on the writer sends each reader the end of the store and frees the
arenas once every reader has detached. The writer's port does not keep its isolate alive.

## Tables

The table of a component holds one view of each column per slot and the views of the bound slot in fields. A game
keeps its tables for the life of the store. The store points every table to each slot that it binds.

| Member | Use |
|---|---|
| `x(id)`, `setX(id, v)` | A field of one value. A setter marks the entity changed when the stored bits differ, the 64 bits of an `f64` field and the 32 of an `f32` |
| `x(id, k)`, `setX(id, k, v)`, `readX`, `writeX` | Element `k` of an array field, or all of them |
| `x(id, i, k)`, `setX`, `xLength`, `xOffset`, `resizeX`, `writeX` | Record `i` of a pool field. A resize keeps the records that fit and zeroes new ones. `fitsPool` on the writer returns true when a resize would find room |
| `xColumn`, `xData`, `xStride` | The column of the bound slot and the elements of one entity or record, for bulk copies |
| `has`, `add`, `remove`, `touch`, `version` | The presence of the component, a mark without a change and the frame of the last change |
| `ref(id)` | A ref with the fields as getters and setters, such as `ref.x = 1` |

A ref packs the index of its table among the open tables of the component on its isolate and the id into one integer.
An isolate holds up to 1,024 open tables of one component. A store holds up to 1,048,576 entities.

## Changes and queries

Each component has a version per entity, which is the frame of its last change. It also has a change log per slot with
the ids changed in the slot's frame. An add, a remove, a despawn and a setter that changes bits mark the entity once per
frame. `publish` sorts each log. A query with `changed` walks the log when its `since` is at least the frame of the slot
that the bound slot was copied from, `prevFrame`. Otherwise it walks the versions of every id. The walk includes
entities that lost the component. A query that also lists the component in `all` leaves them out.

## Speed

Reads and writes of the test schema against plain typed lists, in nanoseconds per access over 4,096 entities, AOT on
Linux with a Ryzen 7 5800X, best of five runs:

| Access | Plain list | Table | Ref |
|---|---|---|---|
| Float read | 0.70 | 0.70 | 2.87 |
| Float write of the same value | 2.26 | 3.50 | 4.73 |
| Float write of a new value, marked once a frame | 0.70 | 6.05 | 8.52 |
| Matrix read, 16 floats | 10.3 | 10.4 | |
| Matrix element read | 0.73 | 0.74 | |
| Bool read | 0.93 | 0.94 | |
| Bool write of the same value | 1.46 | 1.54 | |
| Walk of every id, a loop against a query | 0.71 | 3.0 | |

## Checks

Run `dart test` in `packages/prismarine_ecs`. The isolate test runs one writer and two readers on separate isolates
for 3,000 frames with a checked store. `PRISMARINE_ECS_FRAMES` changes the number of frames. The test of the generator
checks that `test/gen/shapes.g.dart` is the output for `test/schema/shapes.yaml`. The alloc lint walks the store's
frame paths and the generated tables of the test schema, which it reads through `alloc.extra_dirs` of its config. The
benchmark is `benchmark/accessors.dart`. Compile it with `dart compile exe` for the numbers of an AOT build.
