import 'schema.dart';

/// The largest entity capacity of a store. A ref packs an id into 20 bits.
const maxCapacity = 1 << 20;

/// The words of a slot's header, as indices of 32-bit words.
abstract final class Header {
  /// One of [writing], [published] or the poison of a checked store.
  static const state = 0;
  static const frame = 1;

  /// The frame of the slot that this slot was copied from, 0 for none.
  static const prevFrame = 2;

  /// One past the highest id that the store has given out.
  static const highWater = 3;

  /// The number of live entities.
  static const live = 4;

  /// The first of the change log lengths, one per component.
  static const logLengths = 8;

  static const writing = 1;
  static const published = 2;
}

/// The places of one component's regions in a slot, in bytes from its start.
final class ComponentPlaces {
  ComponentPlaces(this.presence, this.versions, this.log, int fields)
    : columns = List.filled(fields, -1),
      lengths = List.filled(fields, 0),
      poolOffsets = List.filled(fields, -1),
      poolLengths = List.filled(fields, -1),
      pools = List.filled(fields, -1);

  /// The presence bits, one per entity.
  final int presence;

  /// The frame of the last change of each entity, one 32-bit word each.
  final int versions;

  /// The ids changed in the slot's frame, one 32-bit word each.
  final int log;

  /// The column of each field, or the data of a pool field.
  final List<int> columns;

  /// The number of elements of each column, or of 32-bit words for a bit field.
  final List<int> lengths;

  /// The element offsets of each entity's records in a pool field, or -1.
  final List<int> poolOffsets;

  /// The record counts of each entity in a pool field, or -1.
  final List<int> poolLengths;

  /// The index of each pool field among the schema's pools, or -1.
  final List<int> pools;
}

/// The places of every region in the arena of one slot. Each region starts at
/// a multiple of 64 bytes. The layout follows from the schema, the entity
/// capacity and the pool capacities alone. A reader computes the same layout
/// as the writer.
final class Layout {
  /// Lays out [schema] for [capacity] entities and [pools] records in each
  /// pool field, in the order of [Schema.pools].
  factory Layout(Schema schema, int capacity, List<int> pools) {
    if (capacity < 1 || capacity > maxCapacity) {
      throw ArgumentError.value(capacity, 'capacity', 'not in 1 to 1048576');
    }
    final poolFields = schema.pools;
    if (pools.length != poolFields.length) {
      throw ArgumentError.value(
        pools.length,
        'pools',
        'the schema has ${poolFields.length} pool fields',
      );
    }
    final words = (capacity + 31) >> 5;
    var at = _align(4 * (Header.logLengths + schema.components.length));
    int take(int bytes) {
      final start = at;
      at = _align(at + bytes);
      return start;
    }

    final generations = take(4 * capacity);
    final alive = take(4 * words);
    final places = <ComponentPlaces>[];
    var pool = 0;
    for (final c in schema.components) {
      final p = ComponentPlaces(
        take(4 * words),
        take(4 * capacity),
        take(4 * capacity),
        c.fields.length,
      );
      for (var f = 0; f < c.fields.length; f++) {
        final field = c.fields[f];
        if (field.pool) {
          final records = pools[pool];
          if (records < 0) {
            throw ArgumentError.value(records, 'pools', 'negative');
          }
          p.pools[f] = pool++;
          p.poolOffsets[f] = take(4 * capacity);
          p.poolLengths[f] = take(4 * capacity);
          p.lengths[f] = records * field.count;
          p.columns[f] = take(p.lengths[f] * field.type.bytes);
        } else if (field.type == FieldType.bit) {
          p.lengths[f] = words;
          p.columns[f] = take(4 * words);
        } else {
          p.lengths[f] = capacity * field.count;
          p.columns[f] = take(p.lengths[f] * field.type.bytes);
        }
      }
      places.add(p);
    }
    return Layout._(
      schema,
      capacity,
      words,
      List.unmodifiable(pools),
      at,
      generations,
      alive,
      List.unmodifiable(places),
    );
  }

  Layout._(
    this.schema,
    this.capacity,
    this.words,
    this.pools,
    this.size,
    this.generations,
    this.alive,
    this.components,
  );

  final Schema schema;
  final int capacity;

  /// The 32-bit words of one bit set over the entities.
  final int words;

  /// The records of each pool field, in the order of [Schema.pools].
  final List<int> pools;

  /// The bytes of one slot's arena, a multiple of 64.
  final int size;

  /// The generation of each entity, one 32-bit word each.
  final int generations;

  /// The live bits of the entities.
  final int alive;

  final List<ComponentPlaces> components;
}

int _align(int n) => (n + 63) & ~63;
