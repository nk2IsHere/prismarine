// The checks of engine patch 0056 for pipeline states made ahead of a draw.
//
// - 24 new states asked for in one frame come back in the making or ready and
//   none is refused.
// - Each of them is ready within 10 s of asking again.
// - A draw with a state made ahead gives its colour.
// - A draw with a new state, while 24 others are in the making, gives its
//   colour too. It makes its own state and does not wait for the others.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'kept_draws.dart' show centrePixel;

/// Runs the checks of the states made ahead with [log] for SMOKE lines.
/// Returns true when all pass.
Future<bool> pipelinesAheadChecks(void Function(String) log) async {
  final ctx = gpu.gpuContext;
  if (!gpu.prismarinePreparesPipelines) {
    log(
      'SMOKE pipelines ahead not on this engine or backend '
      '(no feature 16777216)',
    );
    return true;
  }
  final gpu.ShaderLibrary? lib;
  try {
    lib = await gpu.ShaderLibrary.fromBytes(
      await rootBundle.load('features_generated/features.shaderbundle'),
    );
  } on Object catch (e) {
    log('SMOKE pipelines ahead shader bundle: $e');
    return false;
  }
  final vertex = lib?['QuadVertex'], color = lib?['ColorFragment'];
  if (vertex == null || color == null) {
    log('SMOKE pipelines ahead shader bundle: no QuadVertex or ColorFragment');
    return false;
  }
  var ok = true;
  void check(String name, String? problem) {
    log('SMOKE pipelines ahead $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  gpu.BufferView whole(ByteData bytes) => gpu.BufferView(
    ctx.createDeviceBuffer(gpu.StorageMode.hostVisible, bytes.lengthInBytes)
      ..overwrite(bytes),
    offsetInBytes: 0,
    lengthInBytes: bytes.lengthInBytes,
  );
  ByteData floats(List<double> v) =>
      ByteData.sublistView(Float32List.fromList(v));
  final quad = whole(floats([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]));
  final paint = whole(floats([0.25, 0.5, 0.75, 1]));
  final paintSlot = color.getUniformSlot('Paint');

  // A new 16 x 16 target, cleared to black, with a pass on [cb].
  (gpu.RenderPass, gpu.Texture) passOn(gpu.CommandBuffer cb) {
    final target = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      16,
      16,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final pass = cb.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 0, 1)),
      ),
    );
    return (pass, target);
  }

  // The blends of one source factor each write the source over black.
  const factors = [
    gpu.BlendFactor.zero,
    gpu.BlendFactor.one,
    gpu.BlendFactor.destinationColor,
    gpu.BlendFactor.oneMinusSourceColor,
    gpu.BlendFactor.sourceAlpha,
    gpu.BlendFactor.destinationAlpha,
  ];
  // The factors of the target's alpha, two for each group of states.
  const alphas = [
    gpu.BlendFactor.zero,
    gpu.BlendFactor.oneMinusSourceAlpha,
    gpu.BlendFactor.oneMinusDestinationAlpha,
    gpu.BlendFactor.oneMinusSourceColor,
  ];
  final pipeline = ctx.createRenderPipeline(vertex, color);
  // Sets state [i] of the group [group], 0 or 1.
  void setState(gpu.RenderPass pass, int group, int i) => pass
    ..bindPipeline(pipeline)
    ..setCullMode(gpu.CullMode.none)
    ..setColorBlendEnable(true)
    ..setColorBlendEquation(
      gpu.ColorBlendEquation(
        sourceColorBlendFactor: gpu.BlendFactor.one,
        destinationColorBlendFactor: factors[i % 6],
        sourceAlphaBlendFactor: gpu.BlendFactor.one,
        destinationAlphaBlendFactor: alphas[group * 2 + i ~/ 12],
      ),
    )
    ..setWindingOrder(
      i % 12 < 6
          ? gpu.WindingOrder.clockwise
          : gpu.WindingOrder.counterClockwise,
    );
  const count = 24;

  List<int> ask(int group) {
    final cb = ctx.createCommandBuffer();
    final (pass, _) = passOn(cb);
    final out = <int>[];
    for (var i = 0; i < count; i++) {
      setState(pass, group, i);
      out.add(pass.prismarinePreparePipeline());
    }
    cb.submit();
    return out;
  }

  Future<String?> draw(int group, int i) async {
    final cb = ctx.createCommandBuffer();
    final (pass, target) = passOn(cb);
    setState(pass, group, i);
    pass
      ..bindVertexBuffer(quad)
      ..bindUniform(paintSlot, paint)
      ..draw(6);
    final done = Completer<void>();
    cb.submit(completionCallback: (_) => done.complete());
    await done.future;
    final c = await centrePixel(target);
    const want = [64, 128, 191, 255];
    for (var k = 0; k < 4; k++) {
      if ((c[k] - want[k]).abs() > 1) return 'got $c, want $want';
    }
    return null;
  }

  final sw = Stopwatch()..start();
  var states = ask(0);
  log(
    'SMOKE pipelines ahead asked for $count in ${sw.elapsedMicroseconds} us: '
    '${states.where((s) => s == 1).length} in the making, '
    '${states.where((s) => s == 2).length} ready',
  );
  check(
    'asked for',
    states.every((s) => s == 1 || s == 2) ? null : 'got $states',
  );
  while (states.contains(1) && sw.elapsed < const Duration(seconds: 10)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    states = ask(0);
  }
  log('SMOKE pipelines ahead ready after ${sw.elapsedMilliseconds} ms');
  check('ready', states.every((s) => s == 2) ? null : 'got $states');
  check('a draw with one made ahead', await draw(0, 1));

  ask(1);
  check('a draw while others are made', await draw(1, count - 1));
  return ok;
}
