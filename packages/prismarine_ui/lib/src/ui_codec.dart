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
  final w = _Writer()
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

final class _Writer {
  final _b = BytesBuilder(copy: false);
  final _f = ByteData(8);

  void byte(int v) => _b.addByte(v);

  void uint(int v) {
    while (v >= 0x80) {
      _b.addByte((v & 0x7f) | 0x80);
      v >>= 7;
    }
    _b.addByte(v);
  }

  void f64(double v) {
    _f.setFloat64(0, v, Endian.little);
    for (var i = 0; i < 8; i++) {
      _b.addByte(_f.getUint8(i));
    }
  }

  void str(String s) {
    final u = utf8.encode(s);
    uint(u.length);
    _b.add(u);
  }

  Uint8List take() => _b.takeBytes();
}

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
    final s = utf8.decode(Uint8List.sublistView(_buf, _pos, _pos + n));
    _pos += n;
    return s;
  }
}
