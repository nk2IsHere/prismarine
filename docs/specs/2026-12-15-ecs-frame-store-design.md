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
bytes. A store has `slots` arenas, three by default: the writer fills one while readers hold the newest finished one and
the one before. Capacities are set when a store is made, from the game's needs (a scene's entity count with room). A
store grows only by being made again with larger capacities at a point the game chooses, such as a scene switch, never
in a frame. The arenas are freed when the store closes, with a `NativeFinalizer` as a backstop.

Step 1 laid each slot out as dense columns: every component had capacity × field stride bytes, with a presence bitset,
whether one entity had it or all of them. Step 3 replaces that layout with the chunks below, behind the same generated
accessors.

### Storage: archetypes in chunks

The layout serves the reads that a game's frame makes: a builder walks the changed entities and reads several
components of each, a cull or an upload sweeps one or two fields over many entities, the writer changes a few scattered
entities a frame, and many components sit on a minority of the entities.

- **Archetypes.** The entities that have the same set of components share an archetype. A component that few entities
  have makes small archetypes of its own and takes no room in the others, so sparse components cost no memory and no
  copying.
- **Chunks.** An archetype's rows sit in chunks of 16 KB, a few pages that fit the first-level cache of the machines the
  game runs on. A chunk holds a header (its archetype, its row count, one version per component), then each field of
  each component as a packed column for the rows that fit (structure of arrays inside the chunk), then one `u32`
  version per row per component. A chunk has no holes: removing a row shifts the rows after it within the archetype.
- **Locality.** A system that reads several components of an entity reads neighbouring lines of one chunk. A sweep of
  one field reads one packed column and nothing else. Components that a frame reads often and those it reads rarely
  are separate components and never share a cache line.
- **Order.** Rows within an archetype stay in ascending entity order: an insert shifts the rows after it. Archetypes
  are numbered in the order they are first made. Iteration runs archetype by archetype and row by row, so the same
  writes give the same order on every run and machine. An order that is not the entities', such as a render list's,
  is a column of its own.
- **Location.** A table from entity to (chunk, row), one `u32` each, gives random access by entity: one load more than
  a dense column. The generated setters and getters by entity go through it. Systems that iterate use chunk views and
  read typed lists by row, with no lookup per entity.
- **Singletons.** A component marked `single` in the schema has one record and no entity, in a region of the slot of
  its own: the frame's camera, its lights, its time.
- **Pools.** Variable-length fields, such as a skeleton's joints, sit in pool pages of 16 KB with a version each. An
  entity's run of records is contiguous within a page.
- **Change detection.** A write stamps its row's version and its chunk's version for that component with the frame. A
  query with a change filter skips every chunk whose version for that component is older than the frame given, then
  checks the row versions inside the chunks it keeps. The slot's change log of entity ids stays for readers that want
  the changed entities alone.
- **Copying forward.** Each slot records the frame it last held. `begin` copies into the new slot only the chunks, pool
  pages, location ranges and archetype tables written since that frame, so a frame's memory traffic follows what
  changed, not the store's size.
- **Across isolates.** Chunk *k* is at the same offset in every slot. The archetype tables and the location table are
  in the slot too, so a reader on another isolate walks the same structure that the writer built.

A structural change, a component added to an entity or removed from it, moves the entity's row to another archetype.
A game makes them at spawns and at a few events; per-frame writes change values, not structure.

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

- a table class with, per field, a getter and a setter that take an entity id (through the location table), and a
  chunk view type with the component's typed columns for iteration;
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
changed since a given frame. It visits the archetypes that match, then their chunks, through a cursor that it keeps,
and gives chunk views: the chunk's row count and the typed columns of the components the query names. With a change
filter it skips the chunks whose version is older and the rows whose version is older. A reader that skipped frames
gets the same result, since versions are frame numbers. (Step 1 walked presence bitsets and change logs over dense
columns.) The change filter includes the entities that lost the component. Listing the component in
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
slot starts as the last published one: step 1 copied the whole arena, step 3 copies only what was written since the
slot's own frame ("Storage"). Readers always see complete state and the writer writes only what changed.

A released slot unbinds the reader's tables in every build. They point to empty views, where a read throws at once. A
checked store also poisons each slot that no one holds and checks each release against the readers that hold the slot.
Its readers check that each slot arrives published and in frame order. The writer's `close()` sends the end of the store
to each reader and frees the arenas once every reader has detached.

### Exactness

Columns store the values that readers use today, in the same types. Where a reader depends on an order that is not the
store's, such as a render list's, the order is a column of its own. Iteration by archetype, then by ascending entity
within it, is the store's only order.

## Testing

- Unit tests: the layout against the schema, archetype moves with rows kept in entity order, chunk and row versions,
  queries with and without change filters, generation checks, slot reuse and copying forward only what changed.
- A locality benchmark: a multi-component read over changed entities and a one-field sweep, against step 1's dense
  columns, with a sparse component on a tenth of the entities.
- An isolate test: a writer and two readers on separate isolates for a few thousand frames, each frame's values
  checked, with the checked build's poison on.
- The `alloc` lint over the generated code and the store's hot paths. The lint reads the generated tables of the test
  schema through `alloc.extra_dirs` of its config. It counts no constructor call of an extension type. A benchmark
  of accessor reads and writes against plain typed lists.

## Steps

1. `prismarine_ecs`: the store, schema, generator, queries, schedule and slots across isolates, with the tests above.
2. The game's first components, written by its simulation each frame beside its current messages. Its builder checks
   that what it reads from the store equals its replica (checked builds only).
3. The store's storage becomes archetypes in chunks (above), behind the same accessors, with copying forward by chunk.
   Then the game's builder reads from the store through chunk views and drops its replica, area by area, with its plans
   identical.
4. The UI side reads from the store and drops its replica and the messages that the store replaced.
5. The game's hot simulation state moves into components.

Each step lands alone with its checks.
