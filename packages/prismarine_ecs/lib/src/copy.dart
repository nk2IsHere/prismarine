part of 'store.dart';

/// Copying forward. Each write stamps its page of a slot with the frame. A
/// slot that last held frame `f` gets the pages stamped after `f` from the
/// last published slot. In a chunk whose rows kept their number and order,
/// only the rows of a component whose version is above `f` are copied.
extension _Copy on FrameWriter {
  /// Copies into slot [to] what changed in the slot [from] since the frame
  /// that [to] last held. A poisoned slot gets every byte.
  void _copyForward(int from, int to) {
    final since = _slotFrames[to];
    final src = _slots[from], dst = _slots[to];
    if (since < 0) {
      dst.i64.setAll(0, src.i64);
      copiedBytes = layout.size;
      return;
    }
    final pages = _pages;
    final sb = src.bytes, db = dst.bytes;
    var copied = 0;
    final chunk0 = _chunkPage;
    for (var p = layout.persistent >> chunkShift; p < chunk0; p++) {
      if (pages[p] <= since) continue;
      final at = p << chunkShift;
      db.setRange(at, at + chunkBytes, sb, at);
      copied += chunkBytes;
    }
    for (var k = 1; k < _chunkTop; k++) {
      if (pages[chunk0 + k] > since) copied += _copyChunk(src, dst, k, since);
    }
    copiedBytes = copied;
  }

  /// Copies the parts of chunk [k] that changed after the frame [since].
  /// Returns the bytes copied.
  int _copyChunk(_Slot src, _Slot dst, int k, int since) {
    final ci = src.chunkInfo, c0 = k * ChunkWord.size;
    final start = layout.chunkStart + (k << chunkShift);
    final sb = src.bytes, db = dst.bytes;
    if (ci[c0 + ChunkWord.built] > since) {
      db.setRange(start, start + chunkBytes, sb, start);
      return chunkBytes;
    }
    final a = ci[c0 + ChunkWord.archetype];
    if (a == 0) return 0;
    final s = layout.slots;
    final n = s.components;
    final sw = src.words, ai = src.archetypeInfo;
    final e = a * _e, rows = ci[c0 + ChunkWord.rows];
    final hdr = _hdr0 + (k << rowBits);
    db.setRange(start, start + 4 * n, sb, start);
    var copied = 4 * n;
    for (var c = 0; c < n; c++) {
      final vs = s.versionSlot[c];
      if (vs < 0 || sw[hdr + c] <= since) continue;
      final vcol = ai[e + _ce + vs];
      if (vcol == 0) continue;
      final vb = (k << rowBits) + vcol;
      var changed = 0;
      for (var r = 0; r < rows; r++) {
        if (sw[vb + r] > since) changed++;
      }
      final end = s.slotsEnd[c];
      if (4 * changed > rows) {
        for (var i = vs; i < end; i++) {
          final col = ai[e + _ce + i], shift = s.shift[i], per = s.perRow[i];
          final bytes = per == 0
              ? 4 * ((rows + 31) >> 5)
              : (rows * per) << shift;
          final at = (k << chunkShift) + (col << shift);
          db.setRange(at, at + bytes, sb, at);
          copied += bytes;
        }
        continue;
      }
      final dw = dst.words;
      for (var r = 0; r < rows; r++) {
        if (sw[vb + r] <= since) continue;
        for (var i = vs; i < end; i++) {
          final col = ai[e + _ce + i], shift = s.shift[i], per = s.perRow[i];
          if (per == 0) {
            final wi = (k << rowBits) + col + (r >> 5);
            dw[wi] = sw[wi];
            copied += 4;
            continue;
          }
          final bytes = per << shift;
          final at = (k << chunkShift) + (col << shift) + r * bytes;
          if (bytes & 3 == 0) {
            final w0 = at >> 2;
            for (var j = 0; j < bytes >> 2; j++) {
              dw[w0 + j] = sw[w0 + j];
            }
          } else {
            for (var j = 0; j < bytes; j++) {
              db[at + j] = sb[at + j];
            }
          }
          copied += bytes;
        }
      }
    }
    return copied;
  }
}
