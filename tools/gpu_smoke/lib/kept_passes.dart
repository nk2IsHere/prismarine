// The checks of engine patch 0052 for whole passes sent as one kept unit.
//
// - A pass that sends nothing still clears its target.
// - A pass of 20 draws sent whole in later passes, with the last draw's
//   block taking turns between two buffers of the frame table for three
//   rounds. The first whole replay with each buffer records a unit and the
//   later ones execute it.
// - A whole replay appends its records to the list that the pass records
//   into.
// - A whole replay into a pass that drew before sends nothing and the pass
//   still draws after it.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'kept_draws.dart' show centrePixel;

/// Runs the checks of kept passes with [log] for SMOKE lines. Returns true
/// when all pass.
Future<bool> keptPassChecks(void Function(String) log) async {
  if (!gpu.prismarinePassRecordsSupported) {
    log('SMOKE kept passes not on this engine or backend (no feature 4194304)');
    return true;
  }
  var ok = true;
  Future<void> check(String name, Future<String?> Function() run) async {
    String? problem;
    try {
      problem = await run();
    } on Object catch (e) {
      problem = '$e';
    }
    log('SMOKE kept passes $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final gpu.ShaderLibrary? lib;
  try {
    lib = await gpu.ShaderLibrary.fromBytes(
      await rootBundle.load('features_generated/features.shaderbundle'),
    );
  } on Object catch (e) {
    log('SMOKE kept passes shader bundle: $e');
    return false;
  }
  final vertex = lib?['QuadVertex'];
  final color = lib?['ColorFragment'];
  if (vertex == null || color == null) {
    log('SMOKE kept passes shader bundle: no QuadVertex or ColorFragment');
    return false;
  }
  final ctx = gpu.gpuContext;
  final pipeline = ctx.createRenderPipeline(vertex, color);
  final paintSlot = color.getUniformSlot('Paint');
  final table = Uint64List(4);

  gpu.DeviceBuffer buffer(ByteData bytes) =>
      ctx.createDeviceBuffer(gpu.StorageMode.hostVisible, bytes.lengthInBytes)
        ..overwrite(bytes);
  gpu.BufferView whole(gpu.DeviceBuffer b) =>
      gpu.BufferView(b, offsetInBytes: 0, lengthInBytes: b.sizeInBytes);
  ByteData paint(double r, double g, double b) =>
      ByteData.sublistView(Float32List.fromList([r, g, b, 1]));

  final quad = whole(
    buffer(
      ByteData.sublistView(
        Float32List.fromList([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
      ),
    ),
  );
  // One target for every pass, as a kept pass of an app draws into its own.
  final target = ctx.createTexture(
    gpu.StorageMode.devicePrivate,
    16,
    16,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );
  final renderTarget = gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 0, 1)),
  );
  (gpu.CommandBuffer, gpu.RenderPass) pass() {
    final cb = ctx.createCommandBuffer();
    return (cb, cb.createRenderPass(renderTarget));
  }

  void drawPaint(gpu.RenderPass p, gpu.DeviceBuffer block) {
    p
      ..bindPipeline(pipeline)
      ..bindVertexBuffer(quad)
      ..bindUniform(paintSlot, whole(block))
      ..draw(6);
  }

  Future<List<int>> finish(gpu.CommandBuffer cb) async {
    final done = Completer<void>();
    cb.submit(completionCallback: (_) => done.complete());
    await done.future;
    return centrePixel(target);
  }

  String? want(List<int> c, List<int> w) {
    for (var i = 0; i < 4; i++) {
      if ((c[i] - w[i]).abs() > 1) return 'got $c, want $w';
    }
    return null;
  }

  const red = [255, 0, 0, 255], green = [0, 255, 0, 255];
  final redBlock = buffer(paint(1, 0, 0)), greenBlock = buffer(paint(0, 1, 0));
  final blueBlock = buffer(paint(0.25, 0.5, 0.75));

  // 19 blue draws and a last draw of the block at place 0 of the table.
  Future<gpu.DrawRecords> recordPass(gpu.DeviceBuffer last) async {
    final list = gpu.DrawRecords();
    final (cb, p) = pass();
    p
      ..setFrameTable([last], table)
      ..record(list);
    for (var i = 0; i < 19; i++) {
      drawPaint(p, blueBlock);
    }
    drawPaint(p, last);
    p.stopRecording();
    await finish(cb);
    return list;
  }

  await check('a pass that sends nothing clears', () async {
    final (cb, p) = pass();
    drawPaint(p, greenBlock);
    final drawn = want(await finish(cb), green);
    if (drawn != null) return 'the draw before: $drawn';
    final (cb2, _) = pass();
    return want(await finish(cb2), const [0, 0, 0, 255]);
  });

  await check('a pass sent whole in rounds', () async {
    final list = await recordPass(redBlock);
    final units = gpu.PassRecords();
    for (var round = 0; round < 3; round++) {
      for (final (block, colour) in [(redBlock, red), (greenBlock, green)]) {
        final (cb, p) = pass();
        p.setFrameTable([block], table);
        if (!p.replayWhole(list, units)) {
          return 'round $round: the pass was not sent whole';
        }
        final problem = want(await finish(cb), colour);
        if (problem != null) return 'round $round: $problem';
      }
    }
    return null;
  });

  await check('a whole replay appends to the recording list', () async {
    final list = await recordPass(redBlock);
    final into = gpu.DrawRecords();
    final (cb, p) = pass();
    p
      ..setFrameTable([redBlock], table)
      ..record(into);
    if (!p.replayWhole(list, gpu.PassRecords())) {
      return 'the pass was not sent whole';
    }
    p.stopRecording();
    await finish(cb);
    if (into.length != 20) return 'the list holds ${into.length}, want 20';
    for (var i = 0; i < 20; i++) {
      final part = into.same(i, list, i);
      if (part != 0) return 'record $i differs in part $part';
    }
    return null;
  });

  await check('a whole replay after a draw', () async {
    final list = await recordPass(redBlock);
    final (cb, p) = pass();
    p.setFrameTable([redBlock], table);
    drawPaint(p, blueBlock);
    if (p.replayWhole(list, gpu.PassRecords())) {
      return 'the pass was sent whole after a draw';
    }
    drawPaint(p, greenBlock);
    return want(await finish(cb), green);
  });
  return ok;
}
