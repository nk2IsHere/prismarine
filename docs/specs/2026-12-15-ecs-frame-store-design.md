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
  copying. Archetype 0 is void and holds no rows. Archetype 1 has no components and holds the entities that `spawn` has
  just made. An archetype's entry in the slot holds its rows per chunk, its first and last chunk, its mask of components
  and, per column slot of the schema, the place of the column in a chunk.
- **Chunks.** An archetype's rows sit in chunks of 16 KB, a few pages that fit the first-level cache of the machines the
  game runs on. A chunk holds one version per component of the schema, then the entity id of each row, then for each
  component of the archetype a column of row versions and one packed column per field, each aligned to 64 bytes
  (structure of arrays inside the chunk). A pool field has two hidden columns, the offset and the length of each row's
  run. A chunk holds up to 4,096 rows. A chunk table in the slot holds per chunk its archetype, its row count, its
  neighbours in the archetype, its first and last id and the frame of the last change of its rows, their number or
  order.
- **Locality.** A system that reads several components of an entity reads neighbouring lines of one chunk. A sweep of
  one field reads one packed column and nothing else. Components that a frame reads often and those it reads rarely
  are separate components and never share a cache line.
- **Order.** Rows within an archetype stay in ascending entity order over its chunks. A chunk has no gaps: an insert
  shifts the rows after it within its chunk and a removal shifts them back. An insert into a full chunk goes to the end
  of the chunk before it when that has room, else the chunk splits into two halves. A chunk merges with a neighbour
  when both fit three quarters of a chunk. An empty chunk is freed. A move therefore rewrites one or two chunks,
  however large the archetype. Archetypes are numbered in the order they are first made. Iteration runs archetype by
  archetype, chunk by chunk and row by row, so the same writes give the same order on every run and machine. An order
  that is not the entities', such as a render list's, is a column of its own.
- **Location.** A table from entity to location, one 64-bit word each with the archetype in its high 32 bits, then the
  chunk in 20 bits and the row in 12, gives random access by entity: the location, the column of the archetype and the
  value. A dead or unspawned entity has location 0, which is void. The generated setters and getters by entity go
  through it. Systems that iterate use chunk views and read typed lists by row, with no lookup per entity.
- **Singletons.** A component with `single: true` in the schema has one record and no entity, in a region of the slot of
  its own: the frame's camera, its lights, its time. It has fields and no pool field. Its record has one version.
- **Pools.** Variable-length fields, such as a skeleton's joints, sit in pools that are copied forward by page of 16 KB.
  An entity's run of records is contiguous in its pool and may cross a page. A write stamps the page of each element
  that it changes.
- **Change detection.** A write stamps its row's version and its chunk's version for that component with the frame and
  adds the id to the slot's change log the first time in a frame. A removal and a despawn stamp the frame of the loss
  per entity and per block of 256 entities. `publish` sorts each log in the store's order: the entities that have the
  component by archetype and id, then those that lost it by id. A query with a change filter from the frame that the
  bound slot was copied from or later reads the log. Its cost follows what changed. From an older frame it skips
  every chunk whose version for that component is not above the frame, checks the row versions inside the chunks it
  keeps and then the blocks of losses. Both give the same entities in the same order.
- **Copying forward.** The writer keeps the frame of the last write of each page of 16 KB of a slot. Each slot records
  the frame it last held. `begin` copies into the new slot the pages written since that frame. In a chunk whose rows
  kept their number and order it copies only the components whose chunk version is above that frame. Of these it copies
  the rows whose version is above it, or the whole columns once the changed rows pass the share at which a cost model of
  the copies finds columns cheaper, about one row in nine for a component of 76 bytes a row. A frame's memory traffic
  follows what changed, not the store's size. The header and the change logs belong to the slot's own frame and are not
  copied. A checked store poisons a free slot and copies all of it at its next `begin`.
- **Across isolates.** Chunk *k* is at the same offset in every slot. The archetype table, the chunk table and the
  location table are in the slot too, so a reader on another isolate walks the same structure that the writer built.

A structural change, a component added to an entity or removed from it, moves the entity's row to another archetype.
A game makes them at spawns and at a few events; per-frame writes change values, not structure. A move during a walk
of a query ends the walk, which a build with asserts checks.

### Entities

An entity is a dense index into the location table, 0 to capacity − 1, with a generation counter per index. A handle
(`Entity`) holds the id and its generation. `idOf` refuses a stale handle in every build. The writer gives out the
lowest free index from a min-heap of the freed ones. The same spawns give the same ids. Names, symbols and other strings
map to ids in tables that the game builds at load and sends once; columns hold ids, never strings. Variable-length data,
such as a skeleton's joints, is in a pool column with each entity's offset and length.

### Components and the schema

A component is a named record of fields of fixed types: `f32`, `f64`, `i32`, `u32`, `u16`, `u8`, `bool` (a bit),
and fixed arrays of them, such as a 4 × 4 matrix as `f32[16]`. A pool field, such as `pool f32[4]`, holds a range of
records per entity. The store gets each pool's size in records when it is made. A schema file is YAML with the schema's
name and its components. `single: true` in a component's map makes it single. `dart run prismarine_ecs:gen <schema>
<out.g.dart>` writes, for each component:

- a table class with, per field, a getter and a setter that take an entity id and read the location table first. Its
  chunk view `view(chunk)` points the table to one chunk. Per field the view has a getter and a setter by row and the
  index of the chunk's first element in the raw list of its type, for bulk work such as copying changed rows into a GPU
  buffer;
- an extension type over an int (`TransformRef`) with the same fields as getters and setters. Code reads
  `t.world(id, k)` or `ref.x`. The int packs the id in 20 bits and the index of the table among the open tables of its
  component on the isolate in 10 bits. A ref reads its table from that list;
- the component's index, the words of an archetype's entry and the strides of its array and pool fields as constants.
  A table refuses a store whose entries differ, which a file from another version of the generator has;
- for a single component, a table with the fields as getters and setters and the version of its record.

The generated code reads raw `Float32List`, `Uint32List` and other views of the whole slot made once per store, never
per access. A table object lasts as long as its store. The store points the views of each table to each slot that it
binds. A setter on the writer's side compares the bits of the new value with the stored ones and writes only when they
differ. A setter of a component that the entity lacks throws. A setter on a reader throws before it writes.

### Queries, systems and the schedule

A query lists the components an entity must have, those it must not have and, optionally, a component that must have
changed since a given frame. It visits the archetypes that match, then their chunks and rows, through a cursor that it
keeps. The walk by chunk gives each chunk, its row count and its rows. The chunk views of the tables read the typed
columns of the components of the query. The walk by id gives the ids in the same order. With a change filter it
visits only the rows that changed after the frame given, from the log or from the versions ("Storage"). A reader that
skipped frames gets the same result, since versions are frame numbers. Unless the required components list the
filtered one, the walk by id ends with the entities that lost it, by ascending id. A system is a function that runs
queries and writes components on the isolate that owns them. A schedule runs a list of systems in a fixed order.
Readers have their own schedules over the same store, read-only.

### Across isolates

The owner makes the store and calls `describe()`, which gives a sendable descriptor: the schema's hash, the capacities
of entities, pools, chunks and archetypes, the slot count, the slots' addresses as integers and the writer's port.
Another isolate calls `FrameReader.attach(schema, descriptor)` and gets read-only tables over the same memory. Its
`listen` subscribes. The writer replies with the reader's index and the last published slot. The writer's `begin(frame)`
takes the next slot that no reader holds and copies into it what the last published one changed since the slot's own
frame. The writes of the frame stamp their versions with its number. `begin` returns false when readers hold every slot.
`waitForSlot` waits, bounded. `slotWaits` counts the waits. `publish()` ends the slot and sends its index to each
subscribed reader's port. A port's send and receive order the memory: a reader that received the message sees everything
written before it. A reader holds one slot. It reads the frame, the log lengths and the number of archetypes from the
slot's header, binds the slot and releases the slot it held before with a message. `release()` frees the slot early.
With three slots and readers that release within a frame the writer never waits. A new slot starts as the last published
one, copied forward ("Storage"). Readers always see complete state and the writer writes only what changed.

A released slot unbinds the reader's tables in every build. They point to empty views, where a read throws at once. A
checked store also poisons each slot that no one holds and checks each release against the readers that hold the slot.
Its readers check that each slot arrives published and in frame order. The writer's `close()` sends the end of the store
to each reader and frees the arenas once every reader has detached.

### Exactness

Columns store the values that readers use today, in the same types. A reader that depends on an order that is not the
store's, such as a render list's, gets that order as a column of its own. Iteration by archetype, then by ascending
entity within it, is the store's only order. The change logs follow it too.

## Testing

- Unit tests: the layout against the schema, archetype moves with rows kept in entity order, chunk and row versions,
  queries with and without change filters, generation checks, slot reuse and copying forward only what changed.
- A locality benchmark: a multi-component read over changed entities, a one-field sweep, random access by id and the
  bytes copied forward per frame with 1 % and 10 % of the entities changed, against step 1's dense columns, with a
  sparse component on a tenth of the entities.
- An isolate test: a writer and two readers on separate isolates for a few thousand frames, each frame's values
  checked, once with the checked build's poison on and once copying forward.
- The `alloc` lint over the generated code and the store's hot paths. The lint reads the generated tables of the test
  schema through `alloc.extra_dirs` of its config. It counts no constructor call of an extension type. A benchmark
  of accessor reads and writes against plain typed lists.

## Measurements

The locality benchmark of step 3 against step 1's dense columns, AOT on Linux with a Ryzen 7 5800X, 16,384 entities with
a Body and a Tag and a Clock on a tenth of them. A reader on the same isolate reads the changed entities of each
published frame, in nanoseconds per entity:

| Measure | Dense columns | Chunks |
|---|---|---|
| Read of the changed entities by query and id, 1 % changed | 55.3 | 24.2 |
| The same from the change log, 1 % changed | 27.0 | 13.1 |
| The same by chunk view, 1 % changed | | 33.6 |
| Read of the changed entities by query and id, 10 % changed | 48.1 | 19.4 |
| The same from the change log, 10 % changed | 23.1 | 9.8 |
| The same by chunk view, 10 % changed | | 13.1 |
| Sweep of one float field, by id or by chunk | 0.67 | 0.83 |
| Random reads of two components by id | 1.26 | 4.98 |
| Bytes copied by `begin`, 1 % changed | 2,752,896 | 28,871 |
| Bytes copied by `begin`, 10 % changed | 2,752,896 | 1,241,383 |
| Bytes copied by `begin`, 30 % changed | 2,752,896 | 1,247,632 |
| Time of `begin` in microseconds, 1 %, 10 % and 30 % changed | 151, 158 and 141 | 39, 62 and 59 |
| Bytes of a slot, reserved | 2,752,896 | 12,615,680 |

Reads of changed entities with several components are about twice as fast. The fields of a row are in one chunk. Random
reads by id are about four times slower: a location, a column of the archetype and the value against one load. `begin`
moves a hundredth of the bytes at 1 % changed. From about 10 % changed it copies the columns of the changed components
whole and takes under half the time of one copy of step 1's whole slot. The share at which a chunk copies columns in
place of rows comes from a cost model of both copies. Measured with the per-row cost scaled from a quarter to four
times, the scales up to one kept `begin` at 10 % and 30 % changed below step 1. Of these only the scale of one kept the
bytes at 1 % changed. A float write of a new value takes 10.7 ns against 5.9 in step 1, from the chunk version and the
page that a mark stamps. The chunks reserve room for three times the entities in the archetype of every component. Only
the chunks in use are touched.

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
