# ECS frame store

This spec adds `prismarine_ecs`: an entity-component store whose columns live in native memory that several isolates
read at the same address. It gives a game one copy of its frame state instead of one per isolate, typed accessors over
that state, and queries that visit only what changed. A game describes its own components; mcsm's are in mcsm's
`docs/superpowers/specs/2026-12-15-ecs-frame-store-design.md`.

## Why

A game on prismarine runs its simulation on one isolate, builds its frame plan on a second and records it on the UI
isolate. Each of the last two keeps a replica of the world. Every frame the simulation packs what changed into a
message, both replicas apply it, the builder walks its replica, makes the plan as objects, encodes and sends it, and
the UI decodes it and compares it with the last one. A native game keeps one world and walks pointers into its draw
calls. The copies, their upkeep and the objects that each frame leaves to the collector are most of the difference
in CPU time between the two (mcsm's `docs/areas/perf.md`, "Collections and the frame graph" and the census of
2026-12-14). Isolates cannot share Dart objects. They can share native memory, which Dart reads through typed lists as
fast as its own.

## Goals

- One copy of the frame state, written by one isolate and read by the others at the same address, with no copy and no
  Dart object per frame.
- Work that follows what changed: per-component change versions and queries over the changed entities.
- Typed, structural accessors over the columns, generated from a schema, that compile to direct typed-list reads and
  writes with no allocation per access.
- An ECS harness: entities, components, queries, systems and a schedule, usable on every isolate that attaches.
- Deterministic iteration: the same writes give the same order on every run and machine.
- The same behaviour on macOS, Windows and Linux. No engine change.

## Not in scope

- Moving game logic out of Dart. Systems are Dart functions.
- Parallel systems within one isolate, and several writers of one component.
- Replacing small, rare messages (menus, text) with columns.

## Design

### Memory

A `FrameStore` owns one native arena per slot, allocated with the C allocator through `dart:ffi` and aligned to 64
bytes. A slot holds every column of every component at a fixed offset, so a column's address in a slot is the slot's
base plus the column's offset. The schema fixes the offsets: capacity × field stride, laid out component by component
and field by field (structure of arrays). A slot also holds each component's presence bitset, its change versions
(one `uint32` frame number per entity) and its change log (the ids changed in the slot's frame, up to the capacity).

A store has `slots` arenas, three by default: the writer fills one while readers hold the newest finished one and the
one before. Capacities are set when a store is made, from the game's needs (a scene's entity count with room). A store
grows only by being made again with larger capacities at a point the game chooses, such as a scene switch, never in a
frame. The arenas are freed when the store closes, with a `NativeFinalizer` as a backstop.

### Entities

An entity is a dense index into the columns, 0 to capacity − 1, with a generation counter per index. A handle (`Entity`)
holds the id and its generation. `idOf` refuses a stale handle in every build. The writer gives out the lowest free
index from a min-heap of the freed ones. The same spawns give the same ids. Names, symbols and other strings map to ids
in tables that the game builds at load and sends once; columns hold ids, never strings. Variable-length data, such as a
skeleton's joints, is in a pool column with each entity's offset and length.

### Components and the schema

A component is a named record of fields of fixed types: `f32`, `f64`, `i32`, `u32`, `u16`, `u8`, `bool` (a bit),
and fixed arrays of them, such as a 4 × 4 matrix as `f32[16]`. A pool field, such as `pool f32[4]`, holds a range of
records per entity. The store gets each pool's size in records when it is made. A schema file is YAML with the schema's
name and its components. `dart run prismarine_ecs:gen <schema> <out.g.dart>` writes, for each component:

- a table class with the column views of every slot and, per field, a getter and a setter that take an entity id;
- an extension type over an int (`TransformRef`) with the same fields as getters and setters. Code reads
  `t.world(id, k)` or `ref.x`. The int packs the id in 20 bits and the index of the table among the open tables of its
  component on the isolate in 10 bits. A ref reads its table from that list;
- the component's index and the strides of its array and pool fields as constants.

The generated code reads `Float32List`, `Uint32List` and other views made once per table, never per access. A table
object lasts as long as its store. The store points the fields of each table to the views of each slot that it binds. A
setter on the writer's side compares the bits of the new value with the stored ones and writes only when they differ. A
write sets the entity's version for that component to the current frame and appends the id to the slot's change log the
first time in a frame. A setter on a reader throws before it writes. A raw column view is there for bulk work, such as
copying changed rows into a GPU buffer.

### Queries, systems and the schedule

A query names the components an entity must have, those it must not have and, optionally, a component that must have
changed since a given frame. It iterates ids in ascending order through a cursor that it keeps. Without a change filter
it walks the presence bitsets. With one, it walks the slot's sorted change log when the frame given is at least the
frame of the slot that the bound slot was copied from. Otherwise it walks the versions of every id, which covers a
reader that skipped frames. The change filter includes the entities that lost the component. Listing the component in
the required ones leaves them out. `publish` sorts each log, by a walk of the versions when the writes came out of id
order. A system is a function that runs queries and writes components on the isolate that owns them. A schedule runs a
list of systems in a fixed order. Readers have their own schedules over the same store, read-only.

### Across isolates

The owner makes the store and calls `describe()`, which gives a sendable descriptor: the schema's hash, the capacities,
the slot count, the slots' addresses as integers and the writer's port. Another isolate calls
`FrameReader.attach(schema, descriptor)` and gets read-only tables over the same memory. Its `listen` subscribes. The
writer replies with the reader's index and the last published slot. The writer's `begin(frame)` takes the next slot that
no reader holds and copies the last published one into it. The writes of the frame stamp their versions with its number.
`begin` returns false when readers hold every slot. `waitForSlot` waits, bounded. `slotWaits` counts the waits.
`publish()` ends the slot and sends its index to each subscribed reader's port. A port's send and receive order the
memory: a reader that received the message sees everything written before it. A reader holds one slot. It reads the
frame and the log lengths from the slot's header, binds the slot and releases the slot it held before with a message.
`release()` frees the slot early. With three slots and readers that release within a frame the writer never waits. A new
slot starts as a copy of the last published one (a `memcpy` of the arena, under 1 MB for a scene of mcsm's size), so
readers always see complete state and the writer writes only what changed.

A released slot unbinds the reader's tables in every build. They point to empty views, where a read throws at once. A
checked store also poisons each slot that no one holds and checks each release against the readers that hold the slot.
Its readers check that each slot arrives published and in frame order. The writer's `close()` sends the end of the store
to each reader and frees the arenas once every reader has detached.

### Exactness

Columns store the values that readers use today, in the same types. Where a reader depends on an order that is not the
id order, such as a render list's, the order is a column of its own. Iteration by ascending id is the store's only
order.

## Testing

- Unit tests: the layout against the schema, versions and change logs, queries with and without change filters,
  generation checks, slot reuse.
- An isolate test: a writer and two readers on separate isolates for a few thousand frames, each frame's values
  checked, with the checked build's poison on.
- The `alloc` lint over the generated code and the store's hot paths. The lint reads the generated tables of the test
  schema through `alloc.extra_dirs` of its config. It counts no constructor call of an extension type. A benchmark
  of accessor reads and writes against plain typed lists.

## Steps

1. `prismarine_ecs`: the store, schema, generator, queries, schedule and slots across isolates, with the tests above.
2. The game's first components, written by its simulation each frame beside its current messages. Its builder checks
   that what it reads from the store equals its replica (checked builds only).
3. The game's builder reads from the store and drops its replica, area by area, with its plans identical.
4. The UI side reads from the store and drops its replica and the messages that the store replaced.
5. The game's hot simulation state moves into components.

Each step lands alone with its checks.
