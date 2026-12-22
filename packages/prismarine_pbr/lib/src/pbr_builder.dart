import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:prismarine_gi/prismarine_gi.dart';
import 'package:prismarine_scene/model.dart';
import 'package:vector_math/vector_math_64.dart';

import 'gi/gi_passes.dart';
import 'pbr_blocks.dart';
import 'pbr_point_shadows.dart';
import 'pbr_post.dart';
import 'pbr_settings.dart';
import 'pbr_volume.dart';

/// A scene that the builder draws: its model and the prefix of the stems of
/// its meshes and textures in the render assets.
class PbrScene {
  PbrScene(this.prefix, this.model);
  final String prefix;
  final GltfModel model;

  /// The stem of image [image].
  String textureStem(int image) => '$prefix:$image';

  /// The stem of primitive [primitive] of mesh [mesh].
  String meshStem(int mesh, int primitive) => '$prefix:$mesh:$primitive';
}

/// The names of the targets of the plan.
abstract final class PbrTargets {
  static const shadowMap = 'shadowMap',
      hdr = 'hdr',
      depth = 'depth',
      backbuffer = 'backbuffer';
}

/// Builds the frame plan of a forward renderer for [scenes]: a shadow pass
/// from the sun, the opaque and masked draws, the blended draws from back
/// to front and a tone map into [PbrTargets.backbuffer].
///
/// The plan holds every draw once and stays the same object from frame to
/// frame. [frame] writes the camera, the sun and the [lights] into the bytes
/// of the frame roles and returns the plan. A new view size or shadow map
/// size makes a new plan.
class PbrBuilder {
  PbrBuilder(this.scenes, {PbrSettings? settings})
    : settings = settings ?? PbrSettings() {
    for (final s in scenes) {
      Vector3.min(_min, s.model.min, _min);
      Vector3.max(_max, s.model.max, _max);
    }
  }

  final List<PbrScene> scenes;
  final PbrSettings settings;

  /// The point lights of the frame. Only the first [maxPointLights] light.
  final lights = <PointLight>[];

  final _min = Vector3.all(double.infinity),
      _max = Vector3.all(-double.infinity);

  /// The corners of the bounds of every scene.
  Vector3 get boundsMin => _min;
  Vector3 get boundsMax => _max;

  FramePlan? _plan;
  int _width = 0, _height = 0, _shadowSize = 0, _giKey = 0;
  bool _shadowView = false;
  late final _post = PbrPost(settings);
  late final _points = PbrPointShadows(settings);
  late final _volume = PbrVolume(settings);

  /// The count of frames so far, for the temporal noise of passes.
  int frameIndex = 0;

  /// The sub-pixel offset of the camera of this frame in pixels, x to the
  /// right and y down. Zero without TAA.
  final jitter = Vector2.zero();

  /// The view-projection of the last frame without jitter.
  final previousViewProjection = Matrix4.identity();

  bool _reset = true;

  /// Drops the histories of the temporal passes, for a cut of the camera.
  void resetHistory() => _reset = true;

  /// The labels of the timed parts of the plan. The first part comes before
  /// the first pass of [timedPasses].
  List<String> partLabels = const [];

  /// The passes that start the timed parts after the first, for
  /// `FrameRunner.timedParts`.
  List<String> timedPasses = const [];

  /// The passes of the indirect light.
  late final gi = GiPasses(settings.gi);

  /// The voxel copy of the scenes for the probes, null until the app sets
  /// it. A new volume makes a new plan.
  GiVolume? get giVolume => gi.volume;
  set giVolume(GiVolume? v) => gi.volume = v;

  final _frame = FrameBlock(), _shadowFrame = FrameBlock();
  Map<int, SamplerState> _samplers = _plainSamplers;
  final _retained = <String, int>{'shadow': 0, 'pointShadows': 0, 'gi.brdf': 1};
  List<String> _skyPasses = const [];
  final _blend = <_BlendDraw>[];
  List<DrawPlan> _blendDraws = const [];

  /// The draws of the point shadows in this frame, which [drawCount] does
  /// not count.
  int get pointShadowDraws => _points.drawCount;

  /// The number of draws in the plan, counted once for each pass.
  int drawCount = 0;

  /// The plan of the frame with camera [camera] in a view of [width] by
  /// [height] pixels, [dt] seconds after the last frame.
  FramePlan frame(
    PbrCamera camera,
    int width,
    int height, {
    double dt = 1 / 60,
  }) {
    if (_plan == null ||
        width != _width ||
        height != _height ||
        settings.shadowSize != _shadowSize ||
        settings.showShadowMap != _shadowView ||
        _post.changed() ||
        _points.changed() ||
        _volume.changed() ||
        gi.planKey != _giKey) {
      _plan = _make(width, height);
      _reset = true;
    }
    _writeFrame(camera, width / height, dt);
    _reset = false;
    frameIndex++;
    _sortBlend(camera.position);
    final sun = _sunStamp();
    _retained['shadow'] = settings.shadows ? sun : 0;
    final sky = _skyPasses;
    for (var i = 0; i < sky.length; i++) {
      _retained[sky[i]] = sun;
    }
    return _plan!;
  }

  /// The stems of every texture that the plan reads from files.
  Iterable<(PbrScene, int)> get images sync* {
    for (final s in scenes) {
      for (final m in s.model.materials) {
        for (final i in [
          m.baseColor,
          m.metallicRoughness,
          m.normal,
          m.emission,
        ]) {
          if (i != null) yield (s, i);
        }
      }
    }
  }

  // alloc-cold: a new plan on a new size or new settings.
  FramePlan _make(int width, int height) {
    _width = width;
    _height = height;
    _shadowSize = settings.shadowSize;
    _shadowView = settings.showShadowMap;
    _giKey = gi.planKey;
    _skyPasses = gi.skyPasses;
    final s = _shadowSize.toDouble();
    final view = <double>[0, 0, width.toDouble(), height.toDouble(), 0, 1];
    final shadowView = <double>[0, 0, s, s, 0, 1];
    final frameRole = FrameRole('pbr.frame');
    final shadowRole = FrameRole('pbr.shadowFrame');
    // TAA averages the sharper mips of a negative bias back to a stable
    // texture.
    _samplers = settings.post.taa ? _taaSamplers : _plainSamplers;
    final opaque = <(int, DrawPlan)>[];
    final giTextures = gi.textures;
    final shadow = <DrawPlan>[];
    final casters = <PbrCaster>[];
    _blend.clear();
    for (final scene in scenes) {
      final model = scene.model;
      for (final d in model.draws) {
        final p = model.meshes[d.mesh][d.primitive]!;
        final m = model.materialOf(p);
        final block = drawBlock(d.world, m);
        final geometry = DrawMeshGeometry(
          scene.meshStem(d.mesh, d.primitive),
          0,
          p.firstIndex,
          p.indexCount,
        );
        final masked = m.alphaMode == AlphaMode.mask;
        final blended = m.alphaMode == AlphaMode.blend;
        final pixel = _materialTextures(scene, m);
        final lit = DrawPlan(
          vertex: PbrShaderIds.litVertex,
          pixel: blended
              ? PbrShaderIds.litBlendPixel
              : masked
              ? PbrShaderIds.litMaskedPixel
              : PbrShaderIds.litPixel,
          geometry: geometry,
          state: blended
              ? (m.doubleSided ? _blendTwoSided : _blendOneSided)
              : (m.doubleSided ? _opaqueTwoSided : _opaqueOneSided),
          viewport: view,
          vertexResources: StageResources(
            blocks: {'Frame': frameRole.block, 'Draw': block},
          ),
          pixelResources: blended
              ? StageResources(
                  blocks: {
                    'Frame': frameRole.block,
                    'Draw': block,
                    'Indirect': gi.role.block,
                    'Probes': gi.probeRole.block,
                  },
                  textures: {...pixel, ...giTextures},
                  samplers: {..._samplers, ...GiPasses.samplers},
                )
              : StageResources(
                  blocks: {'Frame': frameRole.block, 'Draw': block},
                  textures: pixel,
                  samplers: _samplers,
                ),
          label: m.name,
        );
        if (blended) {
          _blend.add(_BlendDraw(lit, d.center));
        } else {
          // Masked draws after opaque ones, then by material.
          final key = (masked ? 1 << 20 : 0) + (p.material ?? 0xfffff);
          opaque.add((key, lit));
        }
        if (blended) continue;
        final caster = DrawPlan(
          vertex: PbrShaderIds.shadowVertex,
          pixel: masked ? PbrShaderIds.shadowMaskedPixel : null,
          geometry: geometry,
          state: _shadowState,
          viewport: shadowView,
          vertexResources: StageResources(
            blocks: {'Frame': shadowRole.block, 'Draw': block},
          ),
          pixelResources: masked
              ? StageResources(
                  blocks: {'Frame': shadowRole.block, 'Draw': block},
                  textures: {'baseColor': pixel['baseColor']!},
                  samplers: _samplers,
                )
              : StageResources(),
          label: m.name,
        );
        shadow.add(caster);
        casters.add(_casterOf(caster, d, p));
      }
    }
    opaque.sort((a, b) => a.$1.compareTo(b.$1));
    _blendDraws = [for (final b in _blend) b.draw];
    final markers = DrawPlan(
      vertex: PbrShaderIds.markerVertex,
      pixel: PbrShaderIds.markerPixel,
      geometry: InlineGeometry(_markerQuads, 12, const {
        0: ('R32G32B32_FLOAT', 0),
      }, 6 * maxPointLights),
      state: _markerState,
      viewport: view,
      vertexResources: StageResources(blocks: {'Frame': frameRole.block}),
      pixelResources: StageResources(),
      label: 'light markers',
    );
    final overlay = <DrawPlan>[];
    if (_shadowView) {
      final side = (math.min(width, height) / 3).roundToDouble();
      overlay.add(
        DrawPlan(
          vertex: PbrShaderIds.tonemapVertex,
          pixel: PbrShaderIds.depthViewPixel,
          geometry: InlineGeometry(_screenTriangle, 8, const {
            0: ('R32G32_FLOAT', 0),
          }, 3),
          state: _overlayState,
          viewport: [16, 16, side, side, 0, 1],
          vertexResources: StageResources(),
          pixelResources: StageResources(
            textures: {'shadowMap': const TargetTexture(PbrTargets.shadowMap)},
            samplers: {0: _clampSampler},
          ),
          label: 'shadow map view',
        ),
      );
      final budget = settings.pointShadows.budget.clamp(0, maxPointShadows);
      if (budget > 0) {
        // The atlas has six faces in each row and a row for each slot.
        final w = (side * 2).roundToDouble();
        overlay.add(
          DrawPlan(
            vertex: PbrShaderIds.tonemapVertex,
            pixel: PbrShaderIds.pointDepthViewPixel,
            geometry: InlineGeometry(_screenTriangle, 8, const {
              0: ('R32G32_FLOAT', 0),
            }, 3),
            state: _overlayState,
            viewport: [
              16,
              side + 24,
              w,
              (w * budget / 6).roundToDouble(),
              0,
              1,
            ],
            vertexResources: StageResources(),
            pixelResources: StageResources(
              textures: {'shadowMap': const TargetTexture(pointShadowAtlas)},
              samplers: {0: _clampSampler},
            ),
            label: 'point shadow atlas view',
          ),
        );
      }
    }
    final targets = {
      PbrTargets.shadowMap: TargetSpec(_shadowSize, _shadowSize, 'D32_FLOAT'),
      PbrTargets.hdr: TargetSpec(width, height, 'R16G16B16A16_FLOAT'),
      PbrTargets.depth: TargetSpec(width, height, 'D32_FLOAT'),
      PbrTargets.backbuffer: TargetSpec(width, height, 'R8G8B8A8_UNORM'),
    };
    gi.addTargets(targets, width, height);
    final buffers = <String, BufferSpec>{};
    final blocks = HashMap<Uint8List, Uint8List>.identity()
      ..[frameRole.block] = _frame.bytes
      ..[shadowRole.block] = _shadowFrame.bytes
      ..[gi.role.block] = gi.block.bytes
      ..[gi.probeRole.block] = gi.probeBytes;
    final passes = <PassPlan>[
      RenderPassPlan(
        'shadow',
        const [],
        const Attachment(PbrTargets.shadowMap, clearDepth: 1),
        shadow,
      ),
      _points.make(casters, targets, blocks),
      ...gi.before(frameRole.block, PbrTargets.shadowMap),
      RenderPassPlan(
        'opaque',
        [
          Attachment(
            PbrTargets.hdr,
            clear: [
              settings.background.x,
              settings.background.y,
              settings.background.z,
              1,
            ],
          ),
          const Attachment(GiTargets.gbufferNormal, clear: [0, 0, 0, 0]),
          const Attachment(GiTargets.gbufferAlbedo, clear: [0, 0, 0, 0]),
        ],
        const Attachment(PbrTargets.depth, clearDepth: 1),
        [for (final (_, d) in opaque) d],
      ),
      ...gi.after(frameRole.block, PbrTargets.hdr, PbrTargets.depth, view),
      RenderPassPlan(
        'blend',
        const [Attachment(PbrTargets.hdr)],
        const Attachment(PbrTargets.depth),
        _blendDraws,
      ),
      RenderPassPlan(
        'markers',
        const [Attachment(PbrTargets.hdr)],
        const Attachment(PbrTargets.depth),
        [markers],
      ),
      ..._volume.make(
        width: width,
        height: height,
        scene: PbrTargets.hdr,
        depth: PbrTargets.depth,
        frame: frameRole.block,
        shadows: {
          'shadowMap': const TargetTexture(PbrTargets.shadowMap),
          'pointShadowAtlas': const TargetTexture(pointShadowAtlas),
        },
        targets: targets,
        blocks: blocks,
        indirect: gi.role.block,
        probes: gi.probeRole.block,
        indirectTextures: giTextures,
        indirectSamplers: GiPasses.samplers,
      ),
    ];
    _post.make(
      width: width,
      height: height,
      scene: PbrTargets.hdr,
      depth: PbrTargets.depth,
      output: PbrTargets.backbuffer,
      targets: targets,
      buffers: buffers,
      blocks: blocks,
      passes: passes,
      overlay: overlay,
    );
    drawCount = 0;
    for (final p in passes) {
      if (p is RenderPassPlan) drawCount += p.draws.length;
    }
    final parts = [
      ('shadows', ''),
      ('point shadows', 'pointShadows'),
      ('probes and sky', 'gi.brdf'),
      ('scene', 'opaque'),
      ('indirect light', gi.firstAfter),
      if (_volume.enabled) ('fog', 'volumeInject'),
      ..._post.parts,
    ];
    partLabels = [for (final (label, _) in parts) label];
    timedPasses = [for (final (_, pass) in parts.skip(1)) pass];
    return FramePlan(
      targets,
      passes,
      buffers: buffers,
      frameBlocks: blocks,
      retained: _retained,
    );
  }

  Map<String, TextureRef> _materialTextures(PbrScene s, ModelMaterial m) {
    TextureRef file(int? image, TextureRef fallback, {bool srgb = false}) =>
        image == null
        ? fallback
        : FileTexture(s.textureStem(image), srgb: srgb);
    return {
      'baseColor': file(m.baseColor, _white, srgb: true),
      'normalMap': file(m.normal, _flatNormal),
      'metallicRoughness': file(m.metallicRoughness, _white),
      'emissiveMap': file(m.emission, _white, srgb: true),
      'shadowMap': const TargetTexture(PbrTargets.shadowMap),
      'pointShadowAtlas': const TargetTexture(pointShadowAtlas),
    };
  }

  // The camera and the lights each frame, then the sun's matrices.
  void _writeFrame(PbrCamera camera, double aspect, double dt) {
    perspective(_projection, camera.yfov, aspect, camera.near, camera.far);
    _plain
      ..setFrom(_projection)
      ..multiply(camera.view);
    final n = _post.jitterCount;
    if (n == 0) {
      jitter.setZero();
    } else {
      final i = frameIndex % n;
      jitter.setValues(_halton2[i] - 0.5, _halton3[i] - 0.5);
    }
    // A clip offset of d moves x by d times w, where w is -z of the view.
    _projection
      ..setEntry(0, 2, _projection.entry(0, 2) - 2 * jitter.x / _width)
      ..setEntry(1, 2, _projection.entry(1, 2) + 2 * jitter.y / _height);
    _viewProjection
      ..setFrom(_projection)
      ..multiply(camera.view);
    _inverse.copyInverse(_viewProjection);
    if (_reset) previousViewProjection.setFrom(_plain);
    _post.write(
      inverseJittered: _inverse,
      viewProjection: _plain,
      previous: previousViewProjection,
      dt: dt,
      reset: _reset,
    );
    _volume.write(
      camera,
      aspect,
      previousViewProjection,
      frameIndex,
      reset: _reset,
    );
    previousViewProjection.setFrom(_plain);
    _sunMatrices();
    final f = _frame;
    f
      ..matrix(0, _viewProjection)
      ..matrix(16, _shadowMatrix)
      ..vec(32, camera.position, settings.exposure)
      ..vec(36, settings.sunDirection, settings.shadows ? 1 : 0)
      ..vec(40, _scaled(settings.sunColor, settings.sunIntensity), 0)
      ..vec(44, settings.sky, 0);
    final count = math.min(lights.length, maxPointLights);
    _retained['pointShadows'] = _points.select(
      lights,
      count,
      camera.position,
      _plain,
    );
    f
      ..vec(48, settings.ground, count.toDouble())
      ..floats(
        52,
        1 / _shadowSize,
        settings.shadowBias,
        settings.normalOffset,
        settings.pointShadows.bias,
      );
    for (var i = 0; i < maxPointLights; i++) {
      if (i < count) {
        final l = lights[i];
        f
          ..vec(56 + 4 * i, l.position, l.range)
          ..vec(
            120 + 4 * i,
            _scaled(l.color, l.intensity),
            _points.slotOfLight[i].toDouble(),
          );
      } else {
        f
          ..floats(56 + 4 * i, 0, 0, 0, 0)
          ..floats(120 + 4 * i, 0, 0, 0, 0);
      }
    }
    final p = _projection.storage;
    f.floats(
      184,
      p[0],
      p[5],
      settings.markerSize,
      settings.lightMarkers ? 1 : 0,
    );
    final pairs = _points.pairs;
    for (var i = 0; i < pairs.length; i += 4) {
      f.floats(188 + i, pairs[i], pairs[i + 1], pairs[i + 2], pairs[i + 3]);
    }
    _shadowFrame.matrix(0, _sunViewProjection);
    final v = camera.view.storage;
    _cameraForward.setValues(-v[2], -v[6], -v[10]);
    if (_reset) gi.cut();
    gi.write(
      _viewProjection,
      _projection,
      _cameraForward,
      settings.sunIntensity,
    );
  }

  final _projection = Matrix4.zero(), _viewProjection = Matrix4.zero();
  final _plain = Matrix4.zero(), _inverse = Matrix4.zero();
  final _sunView = Matrix4.zero(), _sunProjection = Matrix4.zero();
  final _sunViewProjection = Matrix4.zero(), _shadowMatrix = Matrix4.zero();
  final _sunEye = Vector3.zero(), _center = Vector3.zero();
  final _up = Vector3.zero(), _forward = Vector3.zero();
  final _cameraForward = Vector3.zero();
  final _scratch = Vector3.zero();

  Vector3 _scaled(Vector3 v, double s) => _scratch
    ..setFrom(v)
    ..scale(s);

  /// The sun's view and orthographic projection around the bounds of the
  /// scenes, and the matrix from the world into the shadow map's texture
  /// coordinates and depth.
  void _sunMatrices() {
    _center
      ..setFrom(_min)
      ..add(_max)
      ..scale(0.5);
    final radius = math.max(_max.distanceTo(_min) * 0.5, 1e-3);
    final dir = settings.sunDirection;
    _sunEye
      ..setFrom(dir)
      ..scale(radius * 2)
      ..add(_center);
    _forward
      ..setFrom(dir)
      ..negate();
    if (dir.y.abs() > 0.99) {
      _up.setValues(1, 0, 0);
    } else {
      _up.setValues(0, 1, 0);
    }
    lookAlong(_sunView, _sunEye, _forward, _up);
    orthographic(_sunProjection, radius, radius, radius * 3);
    _sunViewProjection
      ..setFrom(_sunProjection)
      ..multiply(_sunView);
    // Clip x and y from -1 to 1 into texture coordinates with v down.
    _shadowMatrix
      ..setZero()
      ..setEntry(0, 0, 0.5)
      ..setEntry(1, 1, -0.5)
      ..setEntry(2, 2, 1)
      ..setEntry(0, 3, 0.5)
      ..setEntry(1, 3, 0.5)
      ..setEntry(3, 3, 1)
      ..multiply(_sunViewProjection);
  }

  /// A stamp of what the shadow map shows: the sun's direction and the
  /// shadow settings.
  int _sunStamp() {
    final d = settings.sunDirection;
    var h = _shadowSize;
    h = (h * 31 + (d.x * 1e6).round()) & 0x3fffffff;
    h = (h * 31 + (d.y * 1e6).round()) & 0x3fffffff;
    h = (h * 31 + (d.z * 1e6).round()) & 0x3fffffff;
    return h == 0 ? 1 : h;
  }

  /// Sorts the blended draws from back to front in place. An insertion
  /// sort keeps a nearly sorted list fast.
  void _sortBlend(Vector3 eye) {
    final b = _blend;
    for (var i = 0; i < b.length; i++) {
      b[i].key = b[i].center.distanceToSquared(eye);
    }
    for (var i = 1; i < b.length; i++) {
      final x = b[i];
      var j = i - 1;
      while (j >= 0 && b[j].key < x.key) {
        b[j + 1] = b[j];
        j--;
      }
      b[j + 1] = x;
    }
    final draws = _blendDraws;
    for (var i = 0; i < b.length; i++) {
      draws[i] = b[i].draw;
    }
  }
}

class _BlendDraw {
  _BlendDraw(this.draw, this.center);
  final DrawPlan draw;
  final Vector3 center;
  double key = 0;
}

/// The Halton sequences in bases 2 and 3 from index 1, the jitter of TAA.
final _halton2 = _halton(2), _halton3 = _halton(3);

Float64List _halton(int base) {
  final out = Float64List(16);
  for (var i = 0; i < 16; i++) {
    var f = 1.0, r = 0.0;
    for (var k = i + 1; k > 0; k ~/= base) {
      f /= base;
      r += f * (k % base);
    }
    out[i] = r;
  }
  return out;
}

final _screenTriangle = Float32List.fromList([
  -1, -1, 3, -1, -1, 3, //
]).buffer.asUint8List();

// Two triangles over the corners from -1 to 1 for each point light, the
// index of the light in z.
final _markerQuads = Float32List.fromList([
  for (var i = 0; i < maxPointLights; i++)
    for (final (x, y) in const [
      (-1, -1),
      (1, -1),
      (1, 1),
      (-1, -1),
      (1, 1),
      (-1, 1),
    ]) ...[x.toDouble(), y.toDouble(), i.toDouble()],
]).buffer.asUint8List();

final _white = ConstantTexture(
  'R8G8B8A8_UNORM',
  Uint8List.fromList([255, 255, 255, 255]),
);
final _flatNormal = ConstantTexture(
  'R8G8B8A8_UNORM',
  Uint8List.fromList([128, 128, 255, 255]),
);

const _materialSampler = SamplerState(anisotropy: 8);
const _taaMaterialSampler = SamplerState(anisotropy: 8, lodBias: -0.5);
const _clampSampler = SamplerState(address: ['clamp', 'clamp', 'clamp']);
const _shadowSampler = SamplerState(
  address: ['clamp', 'clamp', 'clamp'],
  compare: 'lessEqual',
  mipLinear: false,
);
const _plainSamplers = {0: _materialSampler, 4: _shadowSampler};
const _taaSamplers = {0: _taaMaterialSampler, 4: _shadowSampler};

// The plan's winding follows Direct3D, which counts it on the render target
// with y down. The counter-clockwise front faces of glTF in clip space with y
// up are clockwise there, the default of a draw state.
const _opaqueOneSided = DrawState();
const _opaqueTwoSided = DrawState(cull: 'none');
const _blendFactors = Blend(
  enabled: true,
  color: ['srcAlpha', 'invSrcAlpha', 'add'],
  alpha: ['one', 'invSrcAlpha', 'add'],
);
const _blendOneSided = DrawState(depthWrite: false, blends: [_blendFactors]);
const _blendTwoSided = DrawState(
  cull: 'none',
  depthWrite: false,
  blends: [_blendFactors],
);
const _shadowState = DrawState(cull: 'none');
const _markerState = DrawState(
  cull: 'none',
  depthWrite: false,
  blends: [
    Blend(
      enabled: true,
      color: ['one', 'one', 'add'],
      alpha: ['zero', 'one', 'add'],
    ),
  ],
);
const _overlayState = DrawState(
  cull: 'none',
  depthTest: false,
  depthWrite: false,
);

// alloc-cold: once per draw of a new plan.
/// Returns the caster of the draw [d] of primitive [p] with a tree over the
/// runs of triangles of [p], each node as a sphere in the world.
PbrCaster _casterOf(DrawPlan sun, ModelDraw d, ModelPrimitive p) {
  final runs = p.clusterCount;
  if (runs <= 1) return PbrCaster(sun, d.center, d.radius);
  final w = d.world;
  final s = w.storage;
  // The largest scale of the matrix bounds the radius.
  final scale = math.sqrt(
    math.max(
      s[0] * s[0] + s[1] * s[1] + s[2] * s[2],
      math.max(
        s[4] * s[4] + s[5] * s[5] + s[6] * s[6],
        s[8] * s[8] + s[9] * s[9] + s[10] * s[10],
      ),
    ),
  );
  final count = runs * 2 - 1;
  final nodes = Uint32List(count * 3);
  final spheres = Float64List(count * 4);
  final ranges = p.clusters, boxes = p.clusterBounds;
  final box = Float64List(6), c = Vector3.zero();
  var next = 0;
  // Makes the node of runs [a] to [b] and its halves in preorder. Returns its
  // index.
  int node(int a, int b) {
    final i = next++;
    var second = 0;
    if (b - a > 1) {
      final mid = (a + b) >> 1;
      node(a, mid);
      second = node(mid, b);
    }
    nodes
      ..[i * 3] = ranges[a * 2]
      ..[i * 3 + 1] =
          ranges[(b - 1) * 2] + ranges[(b - 1) * 2 + 1] - ranges[a * 2]
      ..[i * 3 + 2] = second;
    box
      ..fillRange(0, 3, double.infinity)
      ..fillRange(3, 6, -double.infinity);
    for (var r = a; r < b; r++) {
      for (var k = 0; k < 3; k++) {
        box[k] = math.min(box[k], boxes[r * 6 + k]);
        box[k + 3] = math.max(box[k + 3], boxes[r * 6 + k + 3]);
      }
    }
    c.setValues(
      (box[0] + box[3]) / 2,
      (box[1] + box[4]) / 2,
      (box[2] + box[5]) / 2,
    );
    w.transform3(c);
    final dx = box[3] - box[0], dy = box[4] - box[1], dz = box[5] - box[2];
    spheres
      ..[i * 4] = c.x
      ..[i * 4 + 1] = c.y
      ..[i * 4 + 2] = c.z
      ..[i * 4 + 3] = math.sqrt(dx * dx + dy * dy + dz * dz) / 2 * scale;
    return i;
  }

  node(0, runs);
  return PbrCaster(sun, d.center, d.radius, nodes: nodes, nodeSpheres: spheres);
}
