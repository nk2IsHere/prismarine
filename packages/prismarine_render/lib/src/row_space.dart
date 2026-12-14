import 'dart:typed_data';

/// Places of 16-byte units in a table of rows of many sizes, such as the
/// material rows of a pulled pass. A place that is let go is given again to
/// the next row of the same size.
final class RowSpace {
  /// The bytes in use, the end of the last place.
  int length = 0;

  /// The free places of each size up to [_small] units, as lists of their
  /// offsets in bytes.
  final _free = List<Int32List?>.filled(_small + 1, null);
  final _freeCount = Int32List(_small + 1);

  /// The free places of more than [_small] units, with their sizes.
  var _bigAt = Int32List(0), _bigSize = Int32List(0);
  int _bigCount = 0;

  static const _small = 64;

  /// Returns the offset of a place of [bytes], a multiple of 16.
  int take(int bytes) {
    final units = bytes >> 4;
    if (units <= _small) {
      final n = _freeCount[units];
      if (n > 0) {
        _freeCount[units] = n - 1;
        return _free[units]![n - 1];
      }
    } else {
      for (var i = 0; i < _bigCount; i++) {
        if (_bigSize[i] != bytes) continue;
        final at = _bigAt[i];
        _bigCount--;
        _bigAt[i] = _bigAt[_bigCount];
        _bigSize[i] = _bigSize[_bigCount];
        return at;
      }
    }
    final at = length;
    length += bytes;
    return at;
  }

  /// Lets go of the place at [at] of [bytes].
  void give(int at, int bytes) {
    final units = bytes >> 4;
    if (units <= _small) {
      var list = _free[units];
      final n = _freeCount[units];
      if (list == null || n == list.length) {
        list = _free[units] = _grown(list, n);
      }
      list[n] = at;
      _freeCount[units] = n + 1;
      return;
    }
    if (_bigCount == _bigAt.length) {
      _bigAt = _grown(_bigAt, _bigCount);
      _bigSize = _grown(_bigSize, _bigCount);
    }
    _bigAt[_bigCount] = at;
    _bigSize[_bigCount] = bytes;
    _bigCount++;
  }

  // alloc-cold: more free places of a size than before.
  static Int32List _grown(Int32List? list, int n) {
    final out = Int32List(list == null || list.isEmpty ? 16 : list.length * 2);
    if (list != null) out.setRange(0, n, list);
    return out;
  }

  /// Lets go of every place.
  void clear() {
    length = 0;
    _freeCount.fillRange(0, _freeCount.length, 0);
    _bigCount = 0;
  }
}
