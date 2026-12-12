import 'dart:typed_data';

/// The parts of a cooked pool as [cookedPoolParts] returns them.
typedef PoolParts = ({Uint8List indices, Map<String, Uint8List> streams});

/// Returns [parts] of a pool of [vertexCount] vertices without the vertices
/// that no batch reads, and the new base vertex of each old one that moved.
///
/// [batches] holds three numbers per batch of the pool, its first index, its
/// index count and its base vertex. The vertices from a base vertex plus the
/// least index of its batches up to the base vertex plus the greatest are
/// kept, in their order. The indices stay as they are. A batch reads the
/// vertex `base + index` with the new base, in 32-bit arithmetic that wraps
/// as a shader's `uint` does, so a new base can be below the least index.
/// Returns [parts] itself and no bases when every vertex is read.
({PoolParts parts, Map<int, int> bases}) compactPoolParts(
  PoolParts parts,
  int vertexCount,
  Int64List batches,
) {
  final none = (parts: parts, bases: const <int, int>{});
  if (vertexCount == 0) return none;
  final indices = _uint32s(parts.indices);
  // The least and greatest index of each base vertex's batches.
  final low = <int, int>{}, high = <int, int>{};
  for (var b = 0; b + 2 < batches.length; b += 3) {
    final first = batches[b], count = batches[b + 1], base = batches[b + 2];
    if (count <= 0) continue;
    var lo = indices[first], hi = lo;
    for (var i = first + 1; i < first + count; i++) {
      final v = indices[i];
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final l = low[base], h = high[base];
    low[base] = l == null || lo < l ? lo : l;
    high[base] = h == null || hi > h ? hi : h;
  }
  // The read ranges as sorted starts and ends, joined where they touch.
  final ranges = [
    for (final MapEntry(key: base, value: lo) in low.entries)
      (base + lo, base + high[base]! + 1),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final starts = <int>[], ends = <int>[];
  for (final (s, e) in ranges) {
    if (starts.isNotEmpty && s <= ends.last) {
      if (e > ends.last) ends.last = e;
    } else {
      starts.add(s);
      ends.add(e);
    }
  }
  var kept = 0;
  final newStarts = <int>[];
  for (var r = 0; r < starts.length; r++) {
    newStarts.add(kept);
    kept += ends[r] - starts[r];
  }
  if (kept == vertexCount) return none;
  final bases = <int, int>{};
  for (final MapEntry(key: base, value: lo) in low.entries) {
    final at = base + lo;
    final r = _rangeOf(starts, at);
    final moved = newStarts[r] + at - starts[r];
    bases[base] = (moved - lo) & 0xffffffff;
  }
  final streams = <String, Uint8List>{};
  for (final MapEntry(:key, :value) in parts.streams.entries) {
    final size = value.length ~/ vertexCount;
    final out = Uint8List(kept * size);
    for (var r = 0; r < starts.length; r++) {
      out.setRange(
        newStarts[r] * size,
        (newStarts[r] + ends[r] - starts[r]) * size,
        value,
        starts[r] * size,
      );
    }
    streams[key] = out;
  }
  return (parts: (indices: parts.indices, streams: streams), bases: bases);
}

/// The range of [starts] that holds [at], the last one that starts at or
/// before it.
int _rangeOf(List<int> starts, int at) {
  var lo = 0, hi = starts.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (starts[mid] <= at) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// The little-endian 32-bit values of [bytes], a view when it is aligned.
Uint32List _uint32s(Uint8List bytes) {
  if (bytes.offsetInBytes & 3 == 0 && Endian.host == Endian.little) {
    return Uint32List.sublistView(bytes, 0, bytes.length & ~3);
  }
  final d = ByteData.sublistView(bytes);
  final out = Uint32List(bytes.length >> 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = d.getUint32(i * 4, Endian.little);
  }
  return out;
}
