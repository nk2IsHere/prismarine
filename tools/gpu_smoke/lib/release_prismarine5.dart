// The checks of engine release prismarine5 for specialization constants
// (flutter_gpu G19 over PrismarineSetConstants of the engine).
//
// - A pipeline without constants draws with the defaults of its shaders.
// - A fragment constant turns the quad from green to red.
// - A vertex constant moves the quad out of the target, which leaves the
//   clear colour. On Metal this needs the vertex stage specialized.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Runs the checks of release prismarine5 with [log] for SMOKE lines. Returns
/// true when all pass.
Future<bool> releasePrismarine5Checks(void Function(String) log) async {
  if (!gpu.prismarineConstantsSupported) {
    log(
      'SMOKE release prismarine5 not on this engine (no PrismarineSetConstants)',
    );
    return true;
  }
  var ok = true;
  void say(String name, String? problem) {
    log('SMOKE release prismarine5 $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final gpu.ShaderLibrary? lib;
  try {
    lib = await gpu.ShaderLibrary.fromBytes(
      await rootBundle.load('features_generated/features.shaderbundle'),
    );
  } on Object catch (e) {
    say('shader bundle', '$e');
    return false;
  }
  final vertex = lib?['SpecVertex'];
  final fragment = lib?['SpecFragment'];
  if (vertex == null || fragment == null) {
    say('shader bundle', 'no SpecVertex or SpecFragment');
    return false;
  }
  final ctx = gpu.gpuContext;
  final quad = ctx.createDeviceBufferWithCopy(
    ByteData.sublistView(
      Float32List.fromList([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
    ),
  );
  final vb = gpu.BufferView(quad, offsetInBytes: 0, lengthInBytes: 48);
  final target = ctx.createTexture(
    gpu.StorageMode.devicePrivate,
    64,
    64,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );

  Future<List<int>> draw(Float32List? constants) async {
    final pipeline = ctx.createRenderPipeline(
      vertex,
      fragment,
      constants: constants,
    );
    final cb = ctx.createCommandBuffer();
    cb.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 1, 1)),
        ),
      )
      ..bindPipeline(pipeline)
      ..bindVertexBuffer(vb)
      ..draw(6);
    final done = Completer<bool>();
    cb.submit(completionCallback: done.complete);
    await done.future;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImage(target.asImage(), ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    final image = await picture.toImage(64, 64);
    picture.dispose();
    final bytes = (await image.toByteData())!;
    image.dispose();
    return bytes.buffer
        .asUint8List(bytes.offsetInBytes + (32 * 64 + 32) * 4, 4)
        .toList();
  }

  String? want(List<int> got, List<int> colour) =>
      got.join(',') == colour.join(',') ? null : 'got $got, want $colour';

  const green = [0, 255, 0, 255], red = [255, 0, 0, 255];
  const cleared = [0, 0, 255, 255];
  for (final (name, constants, colour) in [
    ('defaults', null, green),
    ('fragment constant', Float32List.fromList([1, 0]), red),
    ('vertex constant', Float32List.fromList([1, 4]), cleared),
  ]) {
    try {
      say(name, want(await draw(constants), colour));
    } on Object catch (e) {
      say(name, '$e');
    }
  }
  return ok;
}
