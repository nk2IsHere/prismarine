part of 'store.dart';

/// Copying forward. Each write stamps its page of a slot with the frame. A
/// slot that last held frame `f` gets the pages stamped after `f` from the
/// last published slot. In a chunk whose rows kept their number and order,
/// only the rows of a component whose version is above `f` are copied, or
/// its whole columns once that costs less.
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
    final n = layout.slots.components;
    final sw = src.words, dw = dst.words, ai = src.archetypeInfo;
    final e = a * _e + _ce, rows = ci[c0 + ChunkWord.rows];
    final hdr = _hdr0 + (k << rowBits);
    for (var c = 0; c < n; c++) {
      dw[hdr + c] = sw[hdr + c];
    }
    var copied = 4 * n;
    final at = _slotAt, len = _slotLen, list = _rowList;
    for (var c = 0; c < n; c++) {
      final vs = _versionSlot[c];
      if (vs < 0 || sw[hdr + c] <= since) continue;
      final vcol = ai[e + vs];
      if (vcol == 0) continue;
      final end = _slotsEnd[c];
      var slots = 0, rowBytes = 0;
      for (var i = vs; i < end; i++) {
        final col = ai[e + i], shift = _slotShift[i], per = _slotPer[i];
        at[slots] = (k << chunkShift) + (col << shift);
        len[slots] = (per << shift);
        rowBytes += per == 0 ? 4 : per << shift;
        slots++;
      }
      final limit =
          (slots * _columnCost + rows * rowBytes * _columnByteCost) ~/
          (slots * _rowSlotCost + rowBytes * _rowByteCost);
      final vb = (k << rowBits) + vcol;
      var changed = 0;
      var dense = false;
      for (var r = 0; r < rows; r++) {
        if (sw[vb + r] <= since) continue;
        if (changed == limit) {
          dense = true;
          break;
        }
        list[changed++] = r;
      }
      if (dense) {
        for (var j = 0; j < slots; j++) {
          final bytes = len[j] == 0 ? 4 * ((rows + 31) >> 5) : rows * len[j];
          db.setRange(at[j], at[j] + bytes, sb, at[j]);
          copied += bytes;
        }
        continue;
      }
      for (var i = 0; i < changed; i++) {
        final r = list[i];
        for (var j = 0; j < slots; j++) {
          final bytes = len[j];
          if (bytes == 0) {
            final wi = (at[j] >> 2) + (r >> 5);
            dw[wi] = sw[wi];
            copied += 4;
          } else if (bytes & 3 == 0) {
            final w0 = (at[j] + r * bytes) >> 2;
            for (var w = 0; w < bytes >> 2; w++) {
              dw[w0 + w] = sw[w0 + w];
            }
            copied += bytes;
          } else {
            final b0 = at[j] + r * bytes;
            for (var b = 0; b < bytes; b++) {
              db[b0 + b] = sb[b0 + b];
            }
            copied += bytes;
          }
        }
      }
    }
    return copied;
  }
}

/// The cost model that picks between copying the changed rows of a
/// component and copying its columns whole, in hundredths of a nanosecond.
/// A row costs [_rowSlotCost] per column and [_rowByteCost] per byte. A
/// column costs [_columnCost] and [_columnByteCost] per byte of all rows.
const _rowSlotCost = 600;
const _rowByteCost = 25;
const _columnCost = 2500;
const _columnByteCost = 5;
