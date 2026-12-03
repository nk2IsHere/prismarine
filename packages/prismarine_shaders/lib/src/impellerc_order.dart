/// Returns [names] in the order of the shaders in the bundle that impellerc
/// writes for entries of these names.
///
/// impellerc reads a bundle's entries into an `std::unordered_map` in the
/// sorted order of the JSON object and writes them in the map's order
/// [SRC impeller/compiler/shader_bundle.cc]. The order follows the map of
/// libc++ with its CityHash of a string, its prime bucket counts and its
/// list of nodes [SRC libcxx/include/__functional/hash.h, __hash_table]. An
/// impellerc built with another standard library orders its bundles in
/// another way. A build then notes the difference in its log.
List<String> impellercBundleOrder(Iterable<String> names) {
  final keys = names.toList()..sort();
  // The node list after the head as indices into keys, with each node's
  // hash. buckets[b] is the index of the node before bucket b's first node,
  // -1 for the head, or null for an empty bucket.
  final next = List<int>.filled(keys.length, -2);
  final hashes = [for (final k in keys) _cityHash64(k.codeUnits)];
  var first = -2;
  var buckets = <int?>[];
  var size = 0;

  int nextOf(int p) => p == -1 ? first : next[p];
  void setNext(int p, int v) => p == -1 ? first = v : next[p] = v;

  void rehash(int n) {
    buckets = List<int?>.filled(n, null);
    var pp = -1;
    var cp = first;
    if (cp == -2) return;
    var phash = _constrain(hashes[cp], n);
    buckets[phash] = pp;
    pp = cp;
    for (cp = next[cp]; cp != -2; cp = next[pp]) {
      final chash = _constrain(hashes[cp], n);
      if (chash == phash) {
        pp = cp;
      } else if (buckets[chash] == null) {
        buckets[chash] = pp;
        pp = cp;
        phash = chash;
      } else {
        next[pp] = next[cp];
        final b = buckets[chash]!;
        next[cp] = nextOf(b);
        setNext(b, cp);
      }
    }
  }

  for (var i = 0; i < keys.length; i++) {
    final bc = buckets.length;
    if (size + 1 > bc || bc == 0) {
      final grow = 2 * bc + (_isHashPower2(bc) ? 0 : 1);
      var n = grow > size + 1 ? grow : size + 1;
      if (n == 1) {
        n = 2;
      } else if (n & (n - 1) != 0) {
        n = _nextPrime(n);
      }
      if (n > bc) rehash(n);
    }
    final b = _constrain(hashes[i], buckets.length);
    final pn = buckets[b];
    if (pn == null) {
      next[i] = first;
      first = i;
      buckets[b] = -1;
      if (next[i] != -2) {
        buckets[_constrain(hashes[next[i]], buckets.length)] = i;
      }
    } else {
      next[i] = nextOf(pn);
      setNext(pn, i);
    }
    size++;
  }
  return [for (var p = first; p != -2; p = next[p]) keys[p]];
}

bool _isHashPower2(int bc) => bc > 2 && bc & (bc - 1) == 0;

/// Returns [h], an unsigned 64-bit hash, as a bucket of [bc] buckets.
int _constrain(int h, int bc) {
  if (bc & (bc - 1) == 0) return h & (bc - 1);
  if (h >= 0) return h % bc;
  return (((h >>> 1) % bc) * 2 + (h & 1)) % bc;
}

int _nextPrime(int n) {
  bool prime(int v) {
    if (v < 2) return false;
    for (var d = 2; d * d <= v; d++) {
      if (v % d == 0) return false;
    }
    return true;
  }

  while (!prime(n)) {
    n++;
  }
  return n;
}

const _k0 = 0xc3a5c85c97cb3127;
const _k1 = 0xb492b66fbe98f273;
const _k2 = 0x9ae16a3b2f90404f;
const _k3 = 0xc949d7c7509e6557;

int _load64(List<int> s, int at) {
  var v = 0;
  for (var i = 7; i >= 0; i--) {
    v = (v << 8) | s[at + i];
  }
  return v;
}

int _load32(List<int> s, int at) =>
    s[at] | (s[at + 1] << 8) | (s[at + 2] << 16) | (s[at + 3] << 24);

int _rotate(int v, int shift) =>
    shift == 0 ? v : (v >>> shift) | (v << (64 - shift));

int _shiftMix(int v) => v ^ (v >>> 47);

int _hashLen16(int u, int v) {
  const mul = 0x9ddfea08eb382d69;
  var a = (u ^ v) * mul;
  a ^= a >>> 47;
  var b = (v ^ a) * mul;
  b ^= b >>> 47;
  return b * mul;
}

int _hashLen0To16(List<int> s, int len) {
  if (len > 8) {
    final a = _load64(s, 0);
    final b = _load64(s, len - 8);
    return _hashLen16(a, _rotate(b + len, len)) ^ b;
  }
  if (len >= 4) {
    final a = _load32(s, 0);
    final b = _load32(s, len - 4);
    return _hashLen16(len + ((a << 3) & 0xffffffff), b);
  }
  if (len > 0) {
    final y = s[0] + (s[len >> 1] << 8);
    final z = len + (s[len - 1] << 2);
    return _shiftMix(y * _k2 ^ z * _k3) * _k2;
  }
  return _k2;
}

int _hashLen17To32(List<int> s, int len) {
  final a = _load64(s, 0) * _k1;
  final b = _load64(s, 8);
  final c = _load64(s, len - 8) * _k2;
  final d = _load64(s, len - 16) * _k0;
  return _hashLen16(
    _rotate(a - b, 43) + _rotate(c, 30) + d,
    a + _rotate(b ^ _k3, 20) - c + len,
  );
}

(int, int) _weak32(int w, int x, int y, int z, int a, int b) {
  a += w;
  b = _rotate(b + a + z, 21);
  final c = a;
  a += x;
  a += y;
  b += _rotate(a, 44);
  return (a + z, b + c);
}

(int, int) _weak32At(List<int> s, int at, int a, int b) => _weak32(
  _load64(s, at),
  _load64(s, at + 8),
  _load64(s, at + 16),
  _load64(s, at + 24),
  a,
  b,
);

int _hashLen33To64(List<int> s, int len) {
  var z = _load64(s, 24);
  var a = _load64(s, 0) + (len + _load64(s, len - 16)) * _k0;
  var b = _rotate(a + z, 52);
  var c = _rotate(a, 37);
  a += _load64(s, 8);
  c += _rotate(a, 7);
  a += _load64(s, 16);
  final vf = a + z;
  final vs = b + _rotate(a, 31) + c;
  a = _load64(s, 16) + _load64(s, len - 32);
  z += _load64(s, len - 8);
  b = _rotate(a + z, 52);
  c = _rotate(a, 37);
  a += _load64(s, len - 24);
  c += _rotate(a, 7);
  a += _load64(s, len - 16);
  final wf = a + z;
  final ws = b + _rotate(a, 31) + c;
  final r = _shiftMix((vf + ws) * _k2 + (wf + vs) * _k0);
  return _shiftMix(r * _k0 + vs) * _k2;
}

/// libc++'s hash of a string of 64-bit size_t, CityHash64 of [s].
int _cityHash64(List<int> s) {
  var len = s.length;
  if (len <= 16) return _hashLen0To16(s, len);
  if (len <= 32) return _hashLen17To32(s, len);
  if (len <= 64) return _hashLen33To64(s, len);
  var x = _load64(s, len - 40);
  var y = _load64(s, len - 16) + _load64(s, len - 56);
  var z = _hashLen16(_load64(s, len - 48) + len, _load64(s, len - 24));
  var v = _weak32At(s, len - 64, len, z);
  var w = _weak32At(s, len - 32, y + _k1, x);
  x = x * _k1 + _load64(s, 0);
  len = (len - 1) & ~63;
  var at = 0;
  do {
    x = _rotate(x + y + v.$1 + _load64(s, at + 8), 37) * _k1;
    y = _rotate(y + v.$2 + _load64(s, at + 48), 42) * _k1;
    x ^= w.$2;
    y += v.$1 + _load64(s, at + 40);
    z = _rotate(z + w.$1, 33) * _k1;
    v = _weak32At(s, at, v.$2 * _k1, x + w.$1);
    w = _weak32At(s, at + 32, z + w.$2, y + _load64(s, at + 16));
    final t = z;
    z = x;
    x = t;
    at += 64;
    len -= 64;
  } while (len != 0);
  return _hashLen16(
    _hashLen16(v.$1, w.$1) + _shiftMix(y) * _k1 + z,
    _hashLen16(v.$2, w.$2) + x,
  );
}
