import 'dart:math' as math;

/// The numbers of one body in a crowd: x, z, its speed in both, its turn,
/// the distance that it keeps to the target and its own size.
const stride = 8;

/// Fills [m] with [count] bodies. The first [stride] numbers are the target.
void fillCrowd(List<double> m, int count) {
  final random = math.Random(7);
  m.fillRange(0, (count + 1) * stride, 0);
  for (var i = 1; i <= count; i++) {
    final at = i * stride;
    m[at] = random.nextDouble() * 12 - 6;
    m[at + 1] = random.nextDouble() * 12 - 6;
    m[at + 5] = 1.1;
    m[at + 6] = 0.85;
  }
}

/// Moves [count] bodies towards the target. Each keeps away from all others.
void stepCrowd(List<double> m, int count, double dt) {
  final end = (count + 1) * stride;
  for (var f = stride; f < end; f += stride) {
    final x = m[f], z = m[f + 1], near = m[f + 5], room = m[f + 6];
    final dx = m[0] - x, dz = m[1] - z, away = math.sqrt(dx * dx + dz * dz);
    var wx = 0.0, wz = 0.0;
    if (away > near) {
      wx = dx / away * 2.2;
      wz = dz / away * 2.2;
    }
    for (var o = stride; o < end; o += stride) {
      final ox = x - m[o], oz = z - m[o + 1], d = math.sqrt(ox * ox + oz * oz);
      if (o == f || d > 1.6 || d < 1e-3) continue;
      final push = (1.6 - d) / 1.6 * 2.6 / d;
      wx += ox * push;
      wz += oz * push;
    }
    m[f + 2] += (wx - m[f + 2]) * 0.2;
    m[f + 3] += (wz - m[f + 3]) * 0.2;
    var nx = x + m[f + 2] * dt, nz = z + m[f + 3] * dt;
    for (var o = stride; o < end; o += stride) {
      final ox = nx - m[o],
          oz = nz - m[o + 1],
          d = math.sqrt(ox * ox + oz * oz);
      if (o == f || d >= room || d < 1e-3) continue;
      nx = m[o] + ox / d * room;
      nz = m[o + 1] + oz / d * room;
    }
    m[f] = nx;
    m[f + 1] = nz;
    m[f + 4] += (math.atan2(dx, dz) - m[f + 4]) * 0.1;
  }
}

/// Makes [kilobytes] of short-lived objects, some of which stay for a while.
int makeGarbage(int kilobytes) {
  for (var i = kilobytes * 1024 ~/ 48; i > 0; i--) {
    final made = List.filled(4, i);
    if (i & 15 == 0) _ring[_at++ & 0xffff] = made;
  }
  return _at;
}

var _at = 0;
final _ring = List<Object?>.filled(0x10000, null);
