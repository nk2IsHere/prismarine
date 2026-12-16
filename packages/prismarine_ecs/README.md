# prismarine_ecs

prismarine_ecs is an entity-component store whose columns are in native memory. One isolate writes it and other
isolates read the same memory, with no copy and no Dart object per frame. You describe the components in a schema file
and generate typed tables from it. The store keeps a version of each component of each entity. Queries and systems use
the versions to visit only the entities that changed. The details are on [the area page](../../docs/areas/ecs.md).

## Usage

A schema file is YAML with a `name` and a map of components. Each component maps its fields to their types. A
component without fields is a tag.

| Type | Field |
|---|---|
| `f32`, `f64`, `i32`, `u32`, `u16`, `u8` | One number per entity |
| `bool` | One bit per entity |
| `f32[16]` | 16 numbers per entity, such as a 4 × 4 matrix, for any number type and count |
| `pool f32[4]` | A range of records of 4 numbers per entity in a pool, for any number type and count |

A component with `single: true` in its map, such as the camera of a frame, has one record and no entity. Its table has
the fields as getters and setters, such as `sky.time = 1`.

The generator writes a Dart library with a table class and a ref type for each component:

```sh
dart run prismarine_ecs:gen lib/src/world.yaml lib/src/world.g.dart
```

`FrameWriter.create` makes a store for a capacity of entities and gives each pool field its size in records. Each
frame starts with `begin(frame)` and ends with `publish()`. In between, `spawn` gives the lowest free id and a table's
`add` gives an entity the component. The setters of a table, such as `setSpeed(id, v)`, change a field. A setter marks
the entity changed only when the stored bits differ. `ref(id)` returns a ref with the fields as getters and setters,
such as `ref.speed = 2`.

`describe()` gives a descriptor that you send to another isolate. There `FrameReader.attach` attaches to the store and
`listen` runs a function with each published frame. The reader's tables read that frame until `release()` or the next
frame. With `keep: true` the reader keeps the frames unbound, and `bindFrame` binds the one that you read. A reader on
the writer's isolate gets each frame within `publish`. `begin` returns false while readers hold every slot.
`waitForSlot` waits for a free one.

The store keeps the entities that have the same components together, in chunks of 16 KB with one column per field. A
`Query` visits the entities that have all components of `all` and none of `none`, chunk by chunk in ascending id order
within each set of components. With `changed`, it visits only the entities whose component changed after the frame
that `first(since: …)` gets. `firstChunk` and `nextChunk` walk the same entities by chunk. A table's `view(chunk)`
points its getters and setters by row, such as `speedAt(row)`, to one chunk. A `System` holds its queries and runs
them. A `Schedule` runs its systems in order with the frame of their last run. A store made with `checked: true` fills
the slots that no one holds with a poison and checks each release.

A `ChunkSystem` runs over the rows of one chunk at a time with `runChunk`. It lists the components that it writes in
`writes` and those that it reads of other entities in `readsOthers`. A schedule runs chunk systems in a row as one
stage, chunk by chunk, unless one reads of other entities what the stage writes. `WorkerPool.spawn` starts worker
isolates over a store. Give it a top-level function that makes the chunk systems over a store. Then run the pool's
`systems` in a schedule with the pool. Each stage then runs on the workers and on the store's isolate at once and gives
the same bytes as one isolate. A stage runs on the workers from 64 rows on, or from the `parallelRows` of its systems.
An `AssetTable` holds static data, such as clips or skeletons, in native memory. You make and fill it once, then send
its `describe()` to the workers, where `AssetTable.attach` reads the same memory by id.

## Example

The example moves particles with a system and prints the particles that moved in each frame on a reader isolate. It
is [`example/example.dart`](example/example.dart):

```dart
import 'dart:async';
import 'dart:isolate';

import 'package:prismarine_ecs/prismarine_ecs.dart';

import 'particles.g.dart';

/// Moves every particle that is not frozen by its velocity.
final class Move extends System {
  Move(this.t)
    : moving = Query(t.motion.store, all: [t.motion], none: [t.frozen]),
      super('move');

  final ParticlesTables t;
  final Query moving;

  @override
  void run(int since) {
    for (var id = moving.first(); id >= 0; id = moving.next()) {
      final m = t.motion.ref(id);
      m.x += m.vx;
    }
  }
}

/// Prints the particles that moved in each frame, on its own isolate. Sends
/// true once it listens and false once the store has closed.
void reader((StoreDescriptor, SendPort) args) {
  final store = FrameReader.attach(particlesSchema, args.$1);
  final t = ParticlesTables(store);
  final moved = Query(store, all: [t.motion], changed: t.motion);
  store
    ..onClose = (() => args.$2.send(false))
    ..listen((frame) {
      final xs = [
        for (var id = moved.first(since: frame - 1); id >= 0; id = moved.next())
          t.motion.x(id),
      ];
      print('frame $frame moved $xs');
      store.release();
    });
  args.$2.send(true);
}

Future<void> main() async {
  final store = FrameWriter.create(particlesSchema, capacity: 64);
  final t = ParticlesTables(store);
  final schedule = Schedule(store, [Move(t)]);
  final port = ReceivePort();
  final events = StreamIterator(port);
  await Isolate.spawn(reader, (store.describe(), port.sendPort));
  await events.moveNext();
  for (var frame = 1; frame <= 3; frame++) {
    while (!store.begin(frame)) {
      await store.waitForSlot(const Duration(seconds: 1));
    }
    if (frame == 1) {
      for (var i = 0; i < 3; i++) {
        final id = store.spawn();
        t.motion.add(id);
        t.motion.ref(id).vx = i.toDouble();
      }
      t.frozen.add(2);
    }
    schedule.run();
    store.publish();
    await Future<void>.delayed(Duration.zero);
  }
  await store.close();
  await events.moveNext();
  await events.cancel();
}
```

## Platforms

The package is pure Dart with native memory through `dart:ffi`. It runs on macOS, Linux and Windows, in any isolate of
a process.
