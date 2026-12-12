import 'dart:convert';
import 'dart:typed_data';

import 'ui_model.dart';

// A delta has the form of a byte with the reset flag, the count of screens,
// then per screen its name, open byte, time and items, each item with its
// name, time and values. A last byte says whether the replaced views follow
// with their count and names. Counts and lengths are unsigned LEB128.

const _null = 0, _false = 1, _true = 2, _double = 3, _string = 4;

/// Encodes [screens] whole, after a reset of the replica with [reset], and
/// the [replaced] views when they changed.
// alloc: a delta is made only on a frame that changed the UI.
Uint8List encodeUiDelta({
  required bool reset,
  required List<UiScreen> screens,
  Set<String>? replaced,
}) {
  final w = _writer
    ..start()
    ..byte(reset ? 1 : 0)
    ..uint(screens.length);
  for (final s in screens) {
    w
      ..str(s.name)
      ..byte(s.open ? 1 : 0)
      ..f64(s.at)
      ..uint(s.items.length);
    for (final MapEntry(key: name, value: item) in s.items.entries) {
      w
        ..str(name)
        ..f64(item.at)
        ..uint(item.values.length);
      for (final MapEntry(:key, :value) in item.values.entries) {
        w.str(key);
        switch (value) {
          case null:
            w.byte(_null);
          case false:
            w.byte(_false);
          case true:
            w.byte(_true);
          case final double d:
            w
              ..byte(_double)
              ..f64(d);
          case final String t:
            w
              ..byte(_string)
              ..str(t);
          default:
            throw ArgumentError('a UI value is null, bool, double or String');
        }
      }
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

/// Decodes [delta] with [onReset] and the reset flag first, then [onScreen]
/// with each screen, new objects the caller keeps, then [onReplaced] with
/// the replaced views when they changed.
// alloc: the replica's new screens, only on a frame that changed the UI.
void decodeUiDelta(
  Uint8List delta,
  void Function(bool reset) onReset,
  void Function(UiScreen screen) onScreen,
  void Function(List<String> views) onReplaced,
) {
  final r = _Reader(delta);
  onReset(r.byte() != 0);
  for (var n = r.uint(); n > 0; n--) {
    final s = UiScreen(r.str())
      ..open = r.byte() != 0
      ..at = r.f64();
    for (var k = r.uint(); k > 0; k--) {
      final name = r.str();
      final item = UiItem()..at = r.f64();
      for (var v = r.uint(); v > 0; v--) {
        final key = r.str();
        item.values[key] = switch (r.byte()) {
          _null => null,
          _false => false,
          _true => true,
          _double => r.f64(),
          _string => r.str(),
          final t => throw FormatException('UI delta: value tag $t'),
        };
      }
      s.items[name] = item;
    }
    onScreen(s);
  }
  if (r.byte() != 0) {
    onReplaced([for (var n = r.uint(); n > 0; n--) r.str()]);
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
