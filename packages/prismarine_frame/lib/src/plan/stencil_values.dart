import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';

/// The values that the stencil of a depth target can hold, its clear value
/// under any sequence of the replacing writes since the clear. Each write
/// stores its reference under its write mask. Only replacing writes are
/// followed.
class StencilValues {
  int _clear = 0;

  /// The distinct writes, each reference | write mask << 8.
  final _writes = <int>[];
  final _held = Uint8List(256);

  /// True when the stencil changed since the last copy.
  bool stale = false;

  void reset(int clear) {
    _clear = clear & 0xff;
    _writes.clear();
    stale = true;
  }

  void write(DrawPlan d) {
    final w = writeOf(d);
    if (w >= 0) writeAs(w);
  }

  /// Notes the write [w] of a draw, as [writeOf] gives it.
  void writeAs(int w) {
    // Any write changes the pixels that hold a value. The copy is then stale
    // even when the value is not new.
    stale = true;
    if (!_writes.contains(w)) _writes.add(w);
  }

  /// Returns the replacing write of [d] as its reference | write mask << 8,
  /// or -1 for a draw that replaces no value.
  static int writeOf(DrawPlan d) {
    final st = d.state.stencil;
    if (st == null || st.passOp != 'replace') return -1;
    final mask = st.writeMask & 0xff;
    if (mask == 0) return -1;
    return (d.stencilRef & 0xff) | mask << 8;
  }

  /// Returns 1 for each value that the stencil can hold.
  Uint8List held() {
    _held.fillRange(0, 256, 0);
    _held[_clear] = 1;
    for (var grew = true; grew;) {
      grew = false;
      for (var v = 0; v < 256; v++) {
        if (_held[v] == 0) continue;
        for (final w in _writes) {
          final mask = w >> 8;
          final next = (v & ~mask) | (w & mask);
          if (_held[next] == 0) {
            _held[next] = 1;
            grew = true;
          }
        }
      }
    }
    return _held;
  }
}
