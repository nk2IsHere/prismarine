import 'dart:math' as math;
import 'dart:typed_data';

import 'package:prismarine_math/libm.dart' as libm;

import 'gi_volume.dart';

/// The bytes of the `Probes` block of the shaders
/// (`Pbr/bodies/probe_block.glsl`) in the std140 layout, written in place.
/// Offsets count floats.
class ProbeBlock {
  static const floatCount = 11 * 4;

  final bytes = Uint8List(floatCount * 4);
  late final _f = bytes.buffer.asFloat32List();

  static const probeOrigin = 0,
      probeCounts = 4,
      atlas = 8,
      trace = 12,
      rayRotation = 16,
      voxelOrigin = 28,
      voxelCounts = 32,
      probeParams = 36,
      probeLamps = 40;

  void floats(int at, double x, double y, double z, double w) {
    _f[at] = x;
    _f[at + 1] = y;
    _f[at + 2] = z;
    _f[at + 3] = w;
  }

  /// Writes the rows of a rotation for frame [frame] at [rayRotation], by
  /// three hashed angles about z, y and x.
  void rotation(int frame) {
    final a = 2 * math.pi * _hash(frame * 3);
    final b = 2 * math.pi * _hash(frame * 3 + 1);
    final c = 2 * math.pi * _hash(frame * 3 + 2);
    final ca = libm.cos(a), sa = libm.sin(a);
    final cb = libm.cos(b), sb = libm.sin(b);
    final cc = libm.cos(c), sc = libm.sin(c);
    floats(
      rayRotation,
      ca * cb,
      ca * sb * sc - sa * cc,
      ca * sb * cc + sa * sc,
      0,
    );
    floats(
      rayRotation + 4,
      sa * cb,
      sa * sb * sc + ca * cc,
      sa * sb * cc - ca * sc,
      0,
    );
    floats(rayRotation + 8, -sb, cb * sc, cb * cc, 0);
  }

  /// A value from 0 to 1 for [i], from an integer hash.
  static double _hash(int i) {
    var h = (i * 0x9E3779B1) & 0xffffffff;
    h ^= h >> 15;
    h = (h * 0x85EBCA77) & 0xffffffff;
    h ^= h >> 13;
    h = (h * 0xC2B2AE3D) & 0xffffffff;
    h ^= h >> 16;
    return h / 4294967296.0;
  }
}

/// The irradiance probes of a [GiVolume] in their atlases and the order of
/// their updates. It makes no pass, thus a renderer of its own can use it. A
/// host makes the textures with the sizes given here and runs three programs
/// for each [advance], a trace of its own with `gi_trace_main.glsl` and its
/// lights, `gi_blend_main.glsl` and `gi_copy_main.glsl`.
class GiProbes {
  GiProbes(this.volume);

  final GiVolume volume;

  /// The rays of a probe's update and the probes of an update.
  int raysPerProbe = 96, probesPerUpdate = 256;

  /// The lamps whose light the probes hold (`giLamp` of the trace).
  int lamps = 0;

  /// The share of the light that a hit passes on, the weight of a probe's
  /// old value against a new one, and the way of a reading point off its
  /// surface along the normal and towards the viewer in shares of
  /// [GiVolume.spacing].
  double bounce = 1, hysteresis = 0.85, normalBias = 0.25, viewBias = 0.1;

  /// Three numbers of the host for its own programs, `probeLamps.yzw`.
  final host = Float64List(3);

  final block = ProbeBlock();

  int _first = 0, _updates = 0;
  double _cycles = 0;

  /// The rounds of updates over every probe so far.
  double get cycles => _cycles;

  /// The probes per row and the rows of the atlases.
  late final int tiles = math.max(1, math.sqrt(volume.probeCount).ceil());
  late final int rows = (volume.probeCount + tiles - 1) ~/ tiles;

  /// The side of a probe's tile in the irradiance and the distance atlas.
  static const irradianceTile = 8, distanceTile = 16;

  /// The probes that an update traces, at most those that are on.
  int get count => math.min(probesPerUpdate, volume.activeCount);

  /// The size of the texture of the rays, a row for each probe.
  int get rayWidth => raysPerProbe + 2 * lamps;
  int get rayHeight => math.max(count, 1);

  /// The groups of the trace along a row.
  int get traceGroups => (rayWidth + 31) ~/ 32;

  /// The bytes of [GiVolume.voxels] for the buffer `RawVoxels` and of
  /// [GiVolume.probes] for the texel buffer `giProbes` in four floats.
  late final Uint8List voxelBytes = Uint8List.sublistView(volume.voxels);
  late final Uint8List probeBytes = Uint8List.sublistView(volume.probes);

  /// Starts again as for new textures.
  void restart() {
    _first = 0;
    _cycles = 0;
  }

  /// Writes [block] for the next update.
  void advance() {
    final v = volume, active = math.max(v.activeCount, 1);
    // The first round replaces what the texels of a probe held.
    final cycle = _cycles.floor();
    final h = cycle == 0 ? 0.0 : math.min(hysteresis, 1 - 1 / (1 + cycle));
    _cycles += count / active;
    block
      ..floats(
        ProbeBlock.probeOrigin,
        v.probeOrigin.x,
        v.probeOrigin.y,
        v.probeOrigin.z,
        v.spacing,
      )
      ..floats(
        ProbeBlock.probeCounts,
        v.px.toDouble(),
        v.py.toDouble(),
        v.pz.toDouble(),
        tiles.toDouble(),
      )
      ..floats(
        ProbeBlock.atlas,
        1 / (tiles * irradianceTile),
        1 / (rows * irradianceTile),
        1 / (tiles * distanceTile),
        1 / (rows * distanceTile),
      )
      ..floats(
        ProbeBlock.trace,
        _first.toDouble(),
        count.toDouble(),
        active.toDouble(),
        raysPerProbe.toDouble(),
      )
      ..rotation(_updates)
      ..floats(
        ProbeBlock.voxelOrigin,
        v.origin.x,
        v.origin.y,
        v.origin.z,
        v.cell,
      )
      ..floats(
        ProbeBlock.voxelCounts,
        v.nx.toDouble(),
        v.ny.toDouble(),
        v.nz.toDouble(),
        v.spacing * 1.5,
      )
      ..floats(ProbeBlock.probeParams, h, bounce, normalBias, viewBias)
      ..floats(
        ProbeBlock.probeLamps,
        lamps.toDouble(),
        host[0],
        host[1],
        host[2],
      );
    _first = (_first + count) % active;
    _updates++;
  }
}
