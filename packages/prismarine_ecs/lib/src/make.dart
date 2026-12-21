part of 'store.dart';

// alloc-cold: once per store
/// Makes a store of [layout] with [slots] new arenas.
FrameWriter _make(Layout layout, int slots, bool checked) {
  if (layout.room == null) {
    final raw = [
      for (var s = 0; s < slots; s++) calloc<Uint8>(layout.size + chunkBytes),
    ];
    return FrameWriter._(layout, checked, raw, [
      for (final p in raw) (p.address + chunkBytes - 1) & ~(chunkBytes - 1),
    ]);
  }
  final bytes = layout.size + chunkBytes;
  final raw = [
    for (var s = 0; s < slots; s++)
      Pointer<Uint8>.fromAddress(reserveArena(bytes)),
  ];
  final addresses = [
    for (final p in raw) (p.address + chunkBytes - 1) & ~(chunkBytes - 1),
  ];
  final side = reserveArena(_sideBytes(layout));
  _commit(layout, addresses, side);
  return FrameWriter._(
    layout,
    checked,
    raw,
    addresses,
    reserved: bytes,
    side: side,
  );
}

/// The bytes of the writer's own lists of a store with room, a word per
/// entity of the room for the free ids and for each pool's ranges. Each list
/// starts at a multiple of [arenaGrain] from the first one.
int _sideBytes(Layout l) => _sidePart(l) * (1 + l.pools.length) + arenaGrain;

int _sidePart(Layout l) =>
    (4 * l.room!.capacity + arenaGrain - 1) & ~(arenaGrain - 1);

/// The first list of the writer's lists reserved at [side].
int _sideBase(int side) => (side + arenaGrain - 1) & ~(arenaGrain - 1);

/// Commits the regions of [layout] up to its own sizes in each arena and
/// the writer's lists in [side].
void _commit(Layout layout, List<int> addresses, int side) {
  final spans = layout.spans();
  for (final a in addresses) {
    for (var i = 0; i < spans.length; i += 2) {
      commitArena(a, spans[i], spans[i + 1]);
    }
  }
  final part = _sidePart(layout);
  for (var p = 0; p <= layout.pools.length; p++) {
    commitArena(_sideBase(side), p * part, p * part + 4 * layout.capacity);
  }
}

/// The list of a word per entity at [part] of the writer's lists, in
/// [side] or new when the store has no room.
Uint32List _sideList(Layout l, int side, int part) => side == 0
    ? Uint32List(l.capacity)
    : _u32(_sideBase(side) + _sidePart(l) * part, l.capacity);

// alloc-cold: once per store
/// Returns the records of each pool field of [schema] in [pools], by
/// [Schema.pools]. A field that [pools] leaves out takes its size in
/// [base], and without [base] it is an error.
List<int> _poolSizes(
  Schema schema,
  Map<String, int> pools,
  String name,
  List<int>? base,
) {
  final records = <int>[];
  final keys = <String>{};
  for (final (c, f) in schema.pools) {
    final component = schema.components[c];
    final key = '${component.name}.${component.fields[f].name}';
    final n = pools[key] ?? base?[records.length];
    if (n == null) {
      throw ArgumentError('The pool field $key has no size in $name.');
    }
    records.add(n);
    keys.add(key);
  }
  for (final key in pools.keys) {
    if (!keys.contains(key)) {
      throw ArgumentError(
        '$key in $name is not a pool field of the schema ${schema.name}.',
      );
    }
  }
  return records;
}
