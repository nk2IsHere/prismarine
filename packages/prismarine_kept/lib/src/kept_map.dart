import 'dart:collection';
import 'dart:typed_data';

/// A hash map in insertion order that keeps its storage when it is cleared.
/// Use it for a map that is cleared and filled again every frame.
///
/// Keys are compared by `==` and `hashCode`, or by identity in a map made by
/// [KeptMap.identity]. A change to the map during a walk over it throws.
final class KeptMap<K extends Object, V> extends MapBase<K, V> {
  KeptMap() : identity = false;
  KeptMap.identity() : identity = true;

  final bool identity;

  /// The entries in insertion order and the hash of each. The first [_used]
  /// entries are in use. A removed entry holds [_gone].
  // alloc: the first storage of a new map, with the map
  var _keys = List<Object?>.filled(_initial, null);
  // alloc: the first storage of a new map, with the map
  var _values = List<Object?>.filled(_initial, null);
  // alloc: the first storage of a new map, with the map
  var _hashes = Int32List(_initial);
  int _used = 0;
  int _length = 0;

  /// The open-addressing table of the entries, twice their capacity. A slot
  /// holds its entry plus 1, 0 when it is empty or -1 when its entry was
  /// removed. A probe goes past a removed slot.
  // alloc: the first storage of a new map, with the map
  var _index = Int32List(_initial * 2);

  /// The count of the changes that move entries. A walk checks it.
  int _changes = 0;

  static const _initial = 8;
  static final Object _gone = Object();

  /// The number of entries the map holds before it grows.
  int get capacity => _keys.length;

  int _hash(Object key) =>
      (identity ? identityHashCode(key) : key.hashCode) & 0x3fffffff;

  bool _same(Object? a, Object b) => identity ? identical(a, b) : a == b;

  static int _slot(int hash, int mask) => (hash ^ (hash >> 13)) & mask;

  /// Returns the entry of [key], or -1.
  int _find(Object? key) {
    if (key == null || _length == 0) return -1;
    final h = _hash(key);
    final index = _index, mask = index.length - 1;
    var s = _slot(h, mask);
    while (true) {
      final e = index[s];
      if (e == 0) return -1;
      if (e > 0 && _hashes[e - 1] == h && _same(_keys[e - 1], key)) {
        return e - 1;
      }
      s = (s + 1) & mask;
    }
  }

  /// Returns the entry of [key] and adds it with [value] when it is missing.
  int _findOrAdd(K key, V value) {
    final h = _hash(key);
    var index = _index;
    var mask = index.length - 1;
    var s = _slot(h, mask);
    var free = -1;
    while (true) {
      final e = index[s];
      if (e == 0) break;
      if (e < 0) {
        if (free < 0) free = s;
      } else if (_hashes[e - 1] == h && _same(_keys[e - 1], key)) {
        return e - 1;
      }
      s = (s + 1) & mask;
    }
    if (_used == _keys.length) {
      _grow();
      index = _index;
      mask = index.length - 1;
      s = _slot(h, mask);
      while (index[s] != 0) {
        s = (s + 1) & mask;
      }
    } else if (free >= 0) {
      s = free;
    }
    final i = _used++;
    _keys[i] = key;
    _values[i] = value;
    _hashes[i] = h;
    index[s] = i + 1;
    _length++;
    _changes++;
    return -1;
  }

  /// Makes room for one more entry. Packs the live entries in place when
  /// removals left half of the entries free, else doubles the capacity.
  void _grow() {
    if (_length * 2 <= _keys.length) return _pack();
    final size = _keys.length * 2;
    final keys = List<Object?>.filled(size, null);
    final values = List<Object?>.filled(size, null);
    final hashes = Int32List(size);
    final index = Int32List(size * 2);
    final mask = index.length - 1;
    var n = 0;
    for (var i = 0; i < _used; i++) {
      final k = _keys[i];
      if (identical(k, _gone)) continue;
      keys[n] = k;
      values[n] = _values[i];
      final h = hashes[n] = _hashes[i];
      var s = _slot(h, mask);
      while (index[s] != 0) {
        s = (s + 1) & mask;
      }
      index[s] = ++n;
    }
    _keys = keys;
    _values = values;
    _hashes = hashes;
    _index = index;
    _used = n;
    _changes++;
  }

  /// Moves the live entries to the front in their order and indexes them
  /// again, in the storage that the map has.
  void _pack() {
    final keys = _keys, values = _values, hashes = _hashes, index = _index;
    final mask = index.length - 1;
    index.fillRange(0, index.length, 0);
    var n = 0;
    for (var i = 0; i < _used; i++) {
      final k = keys[i];
      if (identical(k, _gone)) continue;
      keys[n] = k;
      values[n] = values[i];
      final h = hashes[n] = hashes[i];
      var s = _slot(h, mask);
      while (index[s] != 0) {
        s = (s + 1) & mask;
      }
      index[s] = ++n;
    }
    keys.fillRange(n, _used, null);
    values.fillRange(n, _used, null);
    _used = n;
    _changes++;
  }

  @override
  V? operator [](Object? key) {
    final i = _find(key);
    return i < 0 ? null : _values[i] as V;
  }

  @override
  void operator []=(K key, V value) {
    final i = _findOrAdd(key, value);
    if (i >= 0) _values[i] = value;
  }

  @override
  V putIfAbsent(K key, V Function() ifAbsent) {
    final i = _find(key);
    if (i >= 0) return _values[i] as V;
    final v = ifAbsent();
    this[key] = v;
    return v;
  }

  @override
  bool containsKey(Object? key) => _find(key) >= 0;

  @override
  V? remove(Object? key) {
    if (key == null || _length == 0) return null;
    final h = _hash(key);
    final index = _index, mask = index.length - 1;
    var s = _slot(h, mask);
    while (true) {
      final e = index[s];
      if (e == 0) return null;
      if (e > 0 && _hashes[e - 1] == h && _same(_keys[e - 1], key)) {
        final v = _values[e - 1] as V;
        index[s] = -1;
        _keys[e - 1] = _gone;
        _values[e - 1] = null;
        _length--;
        _changes++;
        return v;
      }
      s = (s + 1) & mask;
    }
  }

  /// Empties the map and keeps its storage.
  @override
  void clear() {
    if (_used == 0) return;
    final index = _index;
    if (_used == _length && _used * 8 <= index.length) {
      // A few entries in a table that once held many: their slots alone are
      // zeroed. A map cleared after each use, such as the accesses of a
      // dispatch, otherwise zeroes its largest table every time. Without a
      // removal no slot holds -1, and each entry is found by its own probe.
      final mask = index.length - 1, hashes = _hashes;
      for (var i = 0; i < _used; i++) {
        var s = _slot(hashes[i], mask);
        while (index[s] != i + 1) {
          s = (s + 1) & mask;
        }
        index[s] = 0;
      }
    } else {
      index.fillRange(0, index.length, 0);
    }
    _keys.fillRange(0, _used, null);
    _values.fillRange(0, _used, null);
    _used = _length = 0;
    _changes++;
  }

  @override
  int get length => _length;

  @override
  bool get isEmpty => _length == 0;

  @override
  bool get isNotEmpty => _length != 0;

  @override
  void forEach(void Function(K key, V value) action) {
    final changes = _changes;
    for (var i = 0; i < _used; i++) {
      final k = _keys[i];
      if (identical(k, _gone)) continue;
      action(k as K, _values[i] as V);
      if (changes != _changes) throw ConcurrentModificationError(this);
    }
  }

  /// The views are made once. A walk that ends gives its iterator back for
  /// the next walk. A walk that stops early leaves its iterator to the
  /// garbage collector.
  @override
  late final Iterable<K> keys = _KeptKeys(this);

  @override
  late final Iterable<V> values = _KeptValues(this);

  _KeptIterator<K, V, K>? _freeKeys;
  _KeptIterator<K, V, V>? _freeValues;
}

final class _KeptKeys<K extends Object, V> extends Iterable<K> {
  _KeptKeys(this._map);
  final KeptMap<K, V> _map;

  @override
  Iterator<K> get iterator {
    final free = _map._freeKeys;
    if (free == null) return _KeptIterator<K, V, K>(_map, true);
    _map._freeKeys = null;
    return free.._restart();
  }

  @override
  int get length => _map._length;

  @override
  bool contains(Object? element) => _map._find(element) >= 0;
}

final class _KeptValues<K extends Object, V> extends Iterable<V> {
  _KeptValues(this._map);
  final KeptMap<K, V> _map;

  @override
  Iterator<V> get iterator {
    final free = _map._freeValues;
    if (free == null) return _KeptIterator<K, V, V>(_map, false);
    _map._freeValues = null;
    return free.._restart();
  }

  @override
  int get length => _map._length;
}

final class _KeptIterator<K extends Object, V, T> implements Iterator<T> {
  _KeptIterator(this._map, this._keys) : _changes = _map._changes;
  final KeptMap<K, V> _map;
  final bool _keys;
  int _changes;
  int _at = -1;
  T? _current;

  void _restart() {
    _changes = _map._changes;
    _at = -1;
    _current = null;
  }

  @override
  T get current => _current as T;

  @override
  bool moveNext() {
    final m = _map;
    if (_changes != m._changes) throw ConcurrentModificationError(m);
    while (++_at < m._used) {
      final k = m._keys[_at];
      if (identical(k, KeptMap._gone)) continue;
      _current = (_keys ? k : m._values[_at]) as T;
      return true;
    }
    _current = null;
    // The walk ended. The iterator is kept for the next walk.
    if (_keys) {
      m._freeKeys = this as _KeptIterator<K, V, K>;
    } else {
      m._freeValues = this as _KeptIterator<K, V, V>;
    }
    return false;
  }
}
