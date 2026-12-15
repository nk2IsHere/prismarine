part of 'frame_runner.dart';

/// A material input of a pulled draw that is a render target, an entry of a
/// bucket's table. Its texture is looked up when the bucket binds it, as a
/// target may be made again. Two entries are equal when they read the same
/// target in the same way.
final class _TableTarget {
  // alloc-cold: a draw's first pulled form.
  _TableTarget(this.ref)
    : key =
          '${ref.target}:${ref.mip}:${ref.mips}:${ref.layer}:${ref.layers}:'
          '${ref.srgb}';
  final TargetTexture ref;
  final String key;
}

/// The key of a bucket that a draw starts when the table of the bucket of
/// its key has no room for its arrays, in a pass without the plan's order.
/// It is equal for the same key and number in every frame, which lets the
/// bucket keep its records.
final class _TableKey {
  _TableKey(this.key, this.n);
  final Object key;
  final int n;
  @override
  int get hashCode => Object.hash(key, n);
  @override
  bool operator ==(Object other) =>
      other is _TableKey && other.n == n && other.key == key;
}

/// The last version given to a table. Each table that changes takes the
/// next one, so two tables with the same version hold the same arrays.
int _tableVersions = 0;

bool _sameEntry(Object? a, Object b) =>
    identical(a, b) ||
    (a is _TableTarget && b is _TableTarget && a.key == b.key);

/// The tables of pulled buckets. A pulled stage whose program reads texture
/// arrays from a table, `<PulledLayout.tablePrefix><i>`, takes the arrays of
/// each draw from the table of its bucket. The layer word of a material
/// input then holds the layer in its low 16 bits and the place of the array
/// in the table in its high 16 bits. The draws of a bucket share no array
/// otherwise, so a bucket holds draws with other arrays while its table has
/// room.
extension _RunnerPulledTables on FrameRunner {
  /// Returns the number of places of the tables of [pixel], or 0 for a
  /// program that reads no table.
  // alloc-cold: a draw's first pulled form.
  int _tableSize(ShaderRecord? pixel) {
    final prefix = pulled!.layout.tablePrefix;
    if (pixel == null || prefix == null) return 0;
    var n = 0;
    for (final t in pixel.textures) {
      if (t.name.startsWith(prefix)) n++;
    }
    return n;
  }

  /// Whether the arrays of [c] fit into the table of [b].
  bool _tableFits(_PulledBucket b, _PulledDraw c) {
    var free = b.table.length - b.tableCount;
    final entries = c.entries;
    for (var n = 0; n < entries.length; n++) {
      final e = entries[n];
      if (e == null || _tableFind(b, e) >= 0) continue;
      // An array that two inputs share takes one place.
      var earlier = false;
      for (var m = 0; m < n && !earlier; m++) {
        earlier = entries[m] != null && _sameEntry(entries[m], e);
      }
      if (!earlier && --free < 0) return false;
    }
    return true;
  }

  int _tableFind(_PulledBucket b, Object e) {
    for (var i = 0; i < b.tableCount; i++) {
      if (_sameEntry(b.table[i], e)) return i;
    }
    return -1;
  }

  /// Puts the arrays of [c] into the table of [b] and writes the layer
  /// words of the draw, whose layer row starts at byte [at] of the material
  /// rows of [t]. An entry that the place held in the last frame keeps the
  /// version of the table.
  void _tablePlace(_PulledBucket b, _PulledDraw c, _SharedRows t, int at) {
    final materials = t.materials;
    final entries = c.entries;
    final layers = c.layers;
    for (var n = 0; n < entries.length; n++) {
      final e = entries[n];
      if (e == null) continue;
      var place = _tableFind(b, e);
      if (place < 0) {
        place = b.tableCount++;
        if (!_sameEntry(b.table[place], e)) {
          b.table[place] = e;
          b.tableVersion = ++_tableVersions;
        }
      }
      final word = c.head + n * 4;
      final value = layers[word] | layers[word + 1] << 8 | place << 16;
      if (materials._data.getUint32(at + word, Endian.little) == value) {
        continue;
      }
      materials.setUint32(at + word, value);
      t.materialRanges.add(at + word, at + word + 4);
    }
  }

  /// Returns the texture of place [i] of the table of [b], or the zero array
  /// for a place that holds none. A place past the entries of this frame
  /// binds the array that it held before, unread: the record of a bucket
  /// then depends on the entries of its table and not on their count.
  gpu.Texture _tableTexture(_PulledBucket b, int i) {
    return switch (b.table[i]) {
      final gpu.Texture t => t,
      final _TableTarget t => _texture(t.ref, 'texture2DArray'),
      _ => _texture(null, 'texture2DArray'),
    };
  }
}
