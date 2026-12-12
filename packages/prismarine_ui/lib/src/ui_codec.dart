part of 'ui_model.dart';

// A delta has the form of a byte with the reset flag, the count of screens,
// then per screen its name, open byte, time, the names of the items removed
// and the items changed. An item has its name, a byte that is 1 when it
// comes whole, its time and its values. A whole item has all of its values,
// another the keys that changed. A last byte is 1 when the replaced views
// follow with their count and names. Counts and lengths are unsigned LEB128.
// After a reset every screen comes with all of its items whole.

const _null = 0, _false = 1, _true = 2, _double = 3, _string = 4;

/// Encodes the changes of [m] since its last delta, or the whole model
/// after a reset of the replica with [reset], and the [replaced] views when
/// they changed.
// alloc: a delta is made only on a frame that changed the UI.
Uint8List _encodeUiDelta(
  UiModel m, {
  required bool reset,
  Set<String>? replaced,
}) {
  final w = _writer
    ..start()
    ..byte(reset ? 1 : 0)
    ..uint(m._dirty.length);
  for (var i = 0; i < m._dirty.length; i++) {
    final s = m._dirty[i];
    w
      ..str(s.name)
      ..byte(s.open ? 1 : 0)
      ..f64(s.at)
      ..uint(s._removed.length);
    for (var k = 0; k < s._removed.length; k++) {
      w.str(s._removed[k]);
    }
    if (reset) {
      w.uint(s.items.length);
      for (final MapEntry(key: name, value: item) in s.items.entries) {
        w._item(name, item, true);
      }
      continue;
    }
    // An item removed after it changed is no longer the screen's.
    var live = 0;
    for (var k = 0; k < s._changed.length; k++) {
      final item = s._changed[k];
      if (identical(s.items[item._name], item)) live++;
    }
    w.uint(live);
    for (var k = 0; k < s._changed.length; k++) {
      final item = s._changed[k];
      if (!identical(s.items[item._name], item)) continue;
      w._item(item._name, item, item._whole);
    }
  }
  if (replaced == null) {
    w.byte(0);
  } else {
    w
      ..byte(1)
      ..uint(replaced.length);
    replaced.forEach(w.str);
  }
  return w.take();
}

/// Applies [delta] to [r] in place. A screen or item that the replica does
/// not hold yet is made.
// alloc: the replica's new screens, items and boxed values, only on a frame
// that changed the UI.
void _decodeUiDelta(Uint8List delta, UiReplica r) {
  final d = _Reader(delta);
  if (d.byte() != 0) r.screens.clear();
  for (var n = d.uint(); n > 0; n--) {
    final name = d.str();
    final s = r.screens[name] ??= UiScreen(name);
    s
      ..open = d.byte() != 0
      ..at = d.f64()
      ..version += 1;
    final version = s.version;
    for (var k = d.uint(); k > 0; k--) {
      if (s.items.remove(d.str()) != null) s.itemsVersion = version;
    }
    for (var k = d.uint(); k > 0; k--) {
      final itemName = d.str();
      final whole = d.byte() != 0;
      var item = s.items[itemName];
      if (item == null) {
        item = s.items[itemName] = UiItem();
        s.itemsVersion = version;
      } else if (whole) {
        item.values.clear();
      }
      item
        ..at = d.f64()
        ..version = version;
      final values = item.values;
      for (var v = d.uint(); v > 0; v--) {
        final key = d.str();
        switch (d.byte()) {
          case _null:
            values.remove(key);
          case _false:
            values[key] = false;
          case _true:
            values[key] = true;
          case _double:
            values[key] = d.f64();
          case _string:
            values[key] = d.str();
          case final t:
            throw FormatException('UI delta: value tag $t');
        }
      }
    }
    r.changed.add(name);
  }
  if (d.byte() != 0) {
    r.replaced.clear();
    for (var n = d.uint(); n > 0; n--) {
      r.replaced.add(d.str());
    }
  }
}

/// The writer of this isolate, kept from delta to delta.
final _writer = _Writer();

final class _Writer {
  Uint8List _b = Uint8List(1024);
  int _n = 0;
  final _f = ByteData(8);

  /// Drops what a failed delta wrote.
  void start() => _n = 0;

  void _room(int n) {
    if (_n + n <= _b.length) return;
    final grown = _b.length * 2;
    // alloc: a delta longer than any before
    _b = Uint8List(grown > _n + n ? grown : _n + n)..setRange(0, _n, _b);
  }

  void byte(int v) {
    _room(1);
    _b[_n++] = v;
  }

  void uint(int v) {
    _room(10);
    while (v >= 0x80) {
      _b[_n++] = (v & 0x7f) | 0x80;
      v >>= 7;
    }
    _b[_n++] = v;
  }

  void f64(double v) {
    _room(8);
    _f.setFloat64(0, v, Endian.little);
    for (var i = 0; i < 8; i++) {
      _b[_n++] = _f.getUint8(i);
    }
  }

  void str(String s) {
    final n = s.length;
    var ascii = true;
    for (var i = 0; i < n; i++) {
      if (s.codeUnitAt(i) >= 0x80) {
        ascii = false;
        break;
      }
    }
    if (!ascii) {
      // alloc: a string beyond ASCII
      final u = utf8.encode(s);
      uint(u.length);
      _room(u.length);
      _b.setRange(_n, _n + u.length, u);
      _n += u.length;
      return;
    }
    uint(n);
    _room(n);
    for (var i = 0; i < n; i++) {
      _b[_n++] = s.codeUnitAt(i);
    }
  }

  void value(Object? value) {
    switch (value) {
      case null:
        byte(_null);
      case false:
        byte(_false);
      case true:
        byte(_true);
      case final double d:
        byte(_double);
        f64(d);
      case final String t:
        byte(_string);
        str(t);
      default:
        throw ArgumentError('a UI value is null, bool, double or String');
    }
  }

  /// Writes [item] named [name], all of its values when [whole], else the
  /// keys that changed since the last delta, a removed key as null.
  void _item(String name, UiItem item, bool whole) {
    str(name);
    byte(whole ? 1 : 0);
    f64(item.at);
    if (whole) {
      uint(item.values.length);
      for (final MapEntry(:key, value: v) in item.values.entries) {
        str(key);
        value(v);
      }
      return;
    }
    final keys = item._keys;
    uint(keys.length);
    for (var i = 0; i < keys.length; i++) {
      final key = keys[i];
      str(key);
      value(item.values[key]);
    }
  }

  /// Returns the bytes written since the last take.
  Uint8List take() {
    // alloc: the delta that the caller sends
    final out = Uint8List.fromList(Uint8List.sublistView(_b, 0, _n));
    _n = 0;
    return out;
  }
}

/// The strings that deltas of this isolate read, by a hash of their UTF-8
/// bytes, with those bytes. A string read again is the kept one.
final class _Strings {
  static const _slots = 1024, _longest = 256;
  final _strings = List<String?>.filled(_slots, null);
  final _bytes = List<Uint8List?>.filled(_slots, null);

  String read(Uint8List buf, int at, int n) {
    var h = 0x811c9dc5;
    for (var i = at; i < at + n; i++) {
      h = ((h ^ buf[i]) * 0x01000193) & 0xffffffff;
    }
    final slot = h & (_slots - 1);
    final kept = _bytes[slot];
    if (kept != null && kept.length == n) {
      var same = true;
      for (var i = 0; i < n; i++) {
        if (kept[i] != buf[at + i]) {
          same = false;
          break;
        }
      }
      if (same) return _strings[slot]!;
    }
    // alloc: a string that no slot holds
    final view = Uint8List.sublistView(buf, at, at + n);
    final s = utf8.decode(view);
    if (n <= _longest) {
      _strings[slot] = s;
      // alloc: the bytes kept with a string
      _bytes[slot] = Uint8List.fromList(view);
    }
    return s;
  }
}

final _strings = _Strings();

final class _Reader {
  _Reader(this._buf) : _data = ByteData.sublistView(_buf);
  final Uint8List _buf;
  final ByteData _data;
  int _pos = 0;

  int byte() => _buf[_pos++];

  int uint() {
    var v = 0, shift = 0;
    while (true) {
      final b = _buf[_pos++];
      v |= (b & 0x7f) << shift;
      if (b < 0x80) return v;
      shift += 7;
    }
  }

  double f64() {
    final v = _data.getFloat64(_pos, Endian.little);
    _pos += 8;
    return v;
  }

  String str() {
    final n = uint();
    final s = _strings.read(_buf, _pos, n);
    _pos += n;
    return s;
  }
}
