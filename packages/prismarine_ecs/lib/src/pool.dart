part of 'store.dart';

/// The ranges of one pool field, kept by the writer. Each entity has one
/// range of [reserved] records at most. Free ranges are kept in ascending
/// order of their start and merged with their neighbours. A range is taken
/// from the first free range that fits, else from the top. The offset and
/// the length of each entity's range are columns of its row.
final class _PoolRanges {
  _PoolRanges(this.records, this.reserved, Layout l, this.component, int field)
    : stride = l.schema.components[component].fields[field].count,
      bytes = l.schema.components[component].fields[field].type.bytes,
      slot = l.slots.fieldSlots[component][field],
      data = l.poolData[l.schema.pools.indexOf((component, field))];

  /// The capacity of the pool in records.
  final int records;
  final int component;

  /// The elements of one record and the bytes of one element.
  final int stride;
  final int bytes;

  /// The column slot of the offsets. The lengths are in the slot after it.
  final int slot;

  /// The byte offset of the data in a slot.
  final int data;

  /// The records of the range of each entity.
  final Uint32List reserved;

  /// The free ranges, [_count] of them. The lists double when they are
  /// full.
  Uint32List _start = Uint32List(16);
  Uint32List _size = Uint32List(16);
  int _count = 0;
  int _top = 0;

  /// Returns the first record of a new range of [n] records, or -1 when the
  /// pool has no room.
  int alloc(int n) {
    for (var i = 0; i < _count; i++) {
      final size = _size[i];
      if (size < n) continue;
      final at = _start[i];
      if (size == n) {
        _removeAt(i);
      } else {
        _start[i] = at + n;
        _size[i] = size - n;
      }
      return at;
    }
    if (_top + n > records) return -1;
    final at = _top;
    _top += n;
    return at;
  }

  /// Returns true when [alloc] of [n] records would find a range.
  bool fits(int n) {
    for (var i = 0; i < _count; i++) {
      if (_size[i] >= n) return true;
    }
    return _top + n <= records;
  }

  /// Frees the range of [n] records at [at].
  void free(int at, int n) {
    var i = 0;
    while (i < _count && _start[i] < at) {
      i++;
    }
    final joinsPrev = i > 0 && _start[i - 1] + _size[i - 1] == at;
    final joinsNext = i < _count && at + n == _start[i];
    if (joinsPrev && joinsNext) {
      _size[i - 1] += n + _size[i];
      _removeAt(i);
      i--;
    } else if (joinsPrev) {
      _size[i - 1] += n;
      i--;
    } else if (joinsNext) {
      _start[i] = at;
      _size[i] += n;
    } else {
      if (_count == _start.length) _longer();
      _start.setRange(i + 1, _count + 1, _start, i);
      _size.setRange(i + 1, _count + 1, _size, i);
      _start[i] = at;
      _size[i] = n;
      _count++;
    }
    if (_start[i] + _size[i] == _top) {
      _top = _start[i];
      _removeAt(i);
    }
  }

  // alloc-cold: a list of free ranges longer than any before
  void _longer() {
    final n = _count * 2;
    _start = Uint32List(n)..setRange(0, _count, _start);
    _size = Uint32List(n)..setRange(0, _count, _size);
  }

  void _removeAt(int i) {
    _start.setRange(i, _count - 1, _start, i + 1);
    _size.setRange(i, _count - 1, _size, i + 1);
    _count--;
  }
}
