# ECS frame store: plan

The design is [the ECS frame store design](../specs/2026-12-15-ecs-frame-store-design.md). This plan covers its step
1, the package `prismarine_ecs`. Each part ends with its checks. Quick unit tests run on the Mac. The isolate test of
thousands of frames and the benchmark run on the workstation, in its container.

## Part 1: package, schema and layout

1. `packages/prismarine_ecs` with the layout of `prismarine_kept`: pubspec in the workspace, `lib/src`, `test`, the
   lints of `tools/lint/analysis/dart.yaml`, a README with its example and `docs/areas/ecs.md`.
2. `schema.dart`: field types `f32`, `i32`, `u32`, `u16`, `u8` and `bool`, fixed arrays such as `f32[16]`, pools such
   as `pool f32[4]`, components and the schema with its hash.
3. `layout.dart`: the arena of one slot from a schema, an entity capacity and the pool capacities. It holds the
   header, the generations and live bits of the entities and per component its presence bits, versions, change log
   and columns. Each region is aligned to 64 bytes.
4. Checks: unit tests of the layout against the schema.

## Part 2: the writer and its tables

1. `store.dart`, `writer.dart`: `FrameWriter.create` allocates one arena per slot. `begin(frame)` takes a slot that no
   reader holds and copies the last published slot into it. `publish()` sorts the change logs and ends the slot.
2. Entities: dense ids from a min-heap of free ids, generations, `spawn`, `despawn` and handles with their check.
3. `track.dart`: the versions and the change log of one component in one slot. `table.dart`: the base of the generated
   tables, with presence, `add`, `remove`, `touch` and the binding to a slot. `pool.dart`: the ranges of pool fields.
4. Checks: unit tests of versions, change logs, generations and slot reuse in one isolate.

## Part 3: generator

1. `gen/parse.dart` reads the schema file, which is YAML. `gen/generate.dart` writes per component a table class with
   typed getters and setters by id, an extension type over the id and the field layout as constants. A setter marks
   the entity changed only when the stored bits differ. `bin/gen.dart` writes the file and formats it.
2. `test/schema/shapes.yaml` with matrix, float, integer, bool and pool fields. Its generated file is in `test/gen`.
3. Checks: the generated file equals the generator's output, `dart analyze` and `dart format` are clean.

## Part 4: queries, systems and the schedule

1. `query.dart`: components that an entity must have and must not have and one component that must have changed since
   a frame, iterated in ascending id order through a kept cursor. The change filter walks the sorted change log when
   the frame given is at least the frame of the slot that the bound slot was copied from. Otherwise it scans the
   versions.
2. `schedule.dart`: systems with the frame of their last run, run in a fixed order, with their time.
3. Checks: unit tests of queries with and without the change filter, through both paths.

## Part 5: across isolates

1. `describe()` and `FrameReader.attach`: the schema's hash, the capacities, the slot count, the addresses and the
   writer's port. `listen` subscribes. `publish` sends the slot to each reader. A reader releases the slot it holds
   when the next arrives or when it calls `release`, which unbinds its tables. `waitForSlot` waits, bounded, while
   readers hold every slot. `close` on the writer frees the arenas after every reader has detached.
2. A checked store poisons a slot that no one holds and checks each release against the readers that hold the slot.
3. Checks: unit tests of slot reuse with a reader on the same isolate. The isolate test, one writer and two readers on
   separate isolates for 3,000 frames with poison on, on the workstation.

## Part 6: allocation and speed

1. The alloc lint resolves the generated code of the test schema through `alloc.extra_dirs` of its config. Its roots
   are the hot paths of the store and the generated file.
2. `benchmark/accessors.dart`: reads and writes of a float, a matrix and a bool through the table and the ref, against
   plain typed lists, compiled with `dart compile exe` on the workstation.
3. Checks: the alloc lint without new places, the benchmark's numbers in the area page.
