import 'package:prismarine_ecs/prismarine_ecs.dart';

/// Returns the first fault of the archetypes and chunks of the bound slot of
/// [store] against [tables], or null. Each live entity must have one row,
/// in the archetype of the components that [tables] say it has, at its
/// location. The rows of each archetype must ascend by id over its chunks.
String? structureFault(FrameStore store, List<Table> tables) {
  final seen = <int>{};
  for (var a = 1; a < store.archetypes; a++) {
    var last = -1, prev = -1;
    for (var k = store.firstChunk(a); k >= 0; k = store.nextChunk(k)) {
      if (store.chunkArchetype(k) != a) return 'chunk $k is not of $a';
      final n = store.rowsOf(k);
      if (n == 0) return 'chunk $k of archetype $a is empty';
      if (prev >= 0 && k == prev) return 'chunk $k repeats';
      prev = k;
      for (var r = 0; r < n; r++) {
        final id = store.idAt(k, r);
        if (id <= last) return 'archetype $a has $id after $last';
        last = id;
        if (!seen.add(id)) return 'entity $id has two rows';
        if (!store.isAlive(id)) return 'dead entity $id has a row';
        if (store.archetypeOf(id) != a ||
            store.chunkOf(id) != k ||
            store.rowOf(id) != r) {
          return 'entity $id is at chunk $k row $r, its location differs';
        }
        for (final t in tables) {
          if (t.has(id) != store.archetypeHas(a, t.component)) {
            return 'entity $id and archetype $a differ on ${t.component}';
          }
        }
      }
    }
  }
  if (seen.length != store.live) {
    return '${seen.length} rows for ${store.live} live entities';
  }
  for (var id = 0; id < store.highWater; id++) {
    if (!store.isAlive(id) && store.archetypeOf(id) != 0) {
      return 'dead entity $id has archetype ${store.archetypeOf(id)}';
    }
  }
  return null;
}
