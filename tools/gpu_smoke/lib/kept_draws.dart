// The checks of engine patches 0043 and 0044 for kept draws.
//
// - A draw with a uniform block replayed into another pass.
// - A buffer of the frame table replayed with the buffer at its place in the
//   replaying pass's table.
// - A storage buffer of the frame table replayed the same way.
// - Replays that take turns between two buffers of the frame table, three
//   rounds each. On Vulkan the first replay with each buffer makes the
//   backend's record of the draw and the later ones draw from it.
// - Two records of the same draw compare equal and a record with another
//   block differs in that binding.
// - A replay whose frame table lacks a place sends nothing and the pass
//   still draws after it.
// - A replay appends its records to the list that the pass records into.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Runs the checks of kept draws with [log] for SMOKE lines. Returns true
/// when all pass.
Future<bool> keptDrawChecks(void Function(String) log) async {
  if (!gpu.prismarineKeptDrawsSupported) {
    log('SMOKE kept draws not on this engine or backend (no feature 262144)');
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
    log('SMOKE kept draws $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final gpu.ShaderLibrary? lib;
  try {
    lib = await gpu.ShaderLibrary.fromBytes(
      await rootBundle.load('features_generated/features.shaderbundle'),
    );
  } on Object catch (e) {
    log('SMOKE kept draws shader bundle: $e');
    return false;
  }
  final vertex = lib?['QuadVertex'];
  final color = lib?['ColorFragment'];
  final storage = lib?['StorageFragment'];
  if (vertex == null || color == null || storage == null) {
    log(
      'SMOKE kept draws shader bundle: no QuadVertex, ColorFragment or '
      'StorageFragment',
    );
    return false;
  }
  final ctx = gpu.gpuContext;
  final colorPipeline = ctx.createRenderPipeline(vertex, color);
  final storagePipeline = ctx.createRenderPipeline(vertex, storage);
  final paintSlot = color.getUniformSlot('Paint');
  final cascadesSlot = storage.getStorageBufferSlot('Cascades');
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

  // A new 16 x 16 target, cleared to black, with a pass on a new command
  // buffer.
  (gpu.CommandBuffer, gpu.RenderPass, gpu.Texture) pass() {
    final target = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      16,
      16,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final cb = ctx.createCommandBuffer();
    final p = cb.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 0, 1)),
      ),
    );
    return (cb, p, target);
  }

  void drawPaint(gpu.RenderPass p, gpu.DeviceBuffer block) {
    p
      ..bindPipeline(colorPipeline)
      ..bindVertexBuffer(quad)
      ..bindUniform(paintSlot, whole(block))
      ..draw(6);
  }

  Future<List<int>> finish(gpu.CommandBuffer cb, gpu.Texture target) async {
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

  // R 0.25, G 0.5, B 0.75 give 64, 128 and 191.
  const blue = [64, 128, 191, 255];
  const green = [0, 255, 0, 255];
  final blueBlock = buffer(paint(0.25, 0.5, 0.75));

  await check('a draw with a uniform block replayed', () async {
    final list = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1.record(list);
    drawPaint(p1, blueBlock);
    p1.stopRecording();
    final first = await finish(cb1, t1);
    if (list.length != 1) return 'recorded ${list.length} draws, want 1';
    final (cb2, p2, t2) = pass();
    final sent = p2.replay(list, 0, 1);
    if (sent != 1) return 'replayed $sent draws, want 1';
    return want(first, blue) ?? want(await finish(cb2, t2), blue);
  });

  await check('a uniform block of the frame table', () async {
    final red = buffer(paint(1, 0, 0)), green2 = buffer(paint(0, 1, 0));
    final list = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1
      ..setFrameTable([red], table)
      ..record(list);
    drawPaint(p1, red);
    p1.stopRecording();
    final first = await finish(cb1, t1);
    final (cb2, p2, t2) = pass();
    p2.setFrameTable([green2], table);
    final sent = p2.replay(list, 0, 1);
    if (sent != 1) return 'replayed $sent draws, want 1';
    return want(first, [255, 0, 0, 255]) ?? want(await finish(cb2, t2), green);
  });

  await check('a storage buffer of the frame table', () async {
    ByteData rows(List<double> c) =>
        ByteData.sublistView(Float32List(16)..setAll(12, c));
    final a = buffer(rows([0.25, 0.5, 0.75, 1]));
    final b = buffer(rows([0, 1, 0, 1]));
    final list = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1
      ..setFrameTable([a], table)
      ..record(list)
      ..bindPipeline(storagePipeline)
      ..bindVertexBuffer(quad)
      ..bindStorageBuffer(cascadesSlot, whole(a))
      ..draw(6)
      ..stopRecording();
    final first = await finish(cb1, t1);
    final (cb2, p2, t2) = pass();
    p2.setFrameTable([b], table);
    final sent = p2.replay(list, 0, 1);
    if (sent != 1) return 'replayed $sent draws, want 1';
    return want(first, blue) ?? want(await finish(cb2, t2), green);
  });

  await check('replays from backend records', () async {
    final red = buffer(paint(1, 0, 0)), green2 = buffer(paint(0, 1, 0));
    final list = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1
      ..setFrameTable([red], table)
      ..record(list);
    drawPaint(p1, red);
    p1.stopRecording();
    await finish(cb1, t1);
    for (var round = 0; round < 3; round++) {
      for (final (block, colour) in [
        (red, const [255, 0, 0, 255]),
        (green2, green),
      ]) {
        final (cb, p, t) = pass();
        p.setFrameTable([block], table);
        final sent = p.replay(list, 0, 1);
        if (sent != 1) return 'round $round replayed $sent draws, want 1';
        final problem = want(await finish(cb, t), colour);
        if (problem != null) return 'round $round: $problem';
      }
    }
    return null;
  });

  await check('records compared', () async {
    final other = buffer(paint(0, 1, 0));
    final list = gpu.DrawRecords();
    final (cb, p, t) = pass();
    p.record(list);
    drawPaint(p, blueBlock);
    drawPaint(p, blueBlock);
    drawPaint(p, other);
    p.stopRecording();
    await finish(cb, t);
    final same = list.same(0, list, 1), differs = list.same(0, list, 2);
    if (same != 0) return 'two records of one draw differ in part $same';
    if (differs < 100) return 'records of two blocks differ in part $differs';
    if (list.same(0, list, 9) != -1) return 'an index out of range compared';
    return null;
  });

  await check('a replay without its place in the table', () async {
    final list = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1
      ..setFrameTable([blueBlock], table)
      ..record(list);
    drawPaint(p1, blueBlock);
    p1.stopRecording();
    await finish(cb1, t1);
    final (cb2, p2, t2) = pass();
    final sent = p2.replay(list, 0, 1);
    if (sent != 0) return 'replayed $sent draws, want 0';
    drawPaint(p2, buffer(paint(0, 1, 0)));
    return want(await finish(cb2, t2), green);
  });

  await check('a replay appends to the recording list', () async {
    final list = gpu.DrawRecords(), into = gpu.DrawRecords();
    final (cb1, p1, t1) = pass();
    p1.record(list);
    drawPaint(p1, blueBlock);
    p1.stopRecording();
    await finish(cb1, t1);
    final (cb2, p2, t2) = pass();
    p2
      ..record(into)
      ..replay(list, 0, 1);
    drawPaint(p2, blueBlock);
    p2.stopRecording();
    await finish(cb2, t2);
    if (into.length != 2) return 'the list holds ${into.length}, want 2';
    final a = into.same(0, list, 0), b = into.same(1, list, 0);
    if (a != 0 || b != 0) return 'the records differ in parts $a and $b';
    return null;
  });
  return ok;
}

/// Reads the RGBA8 centre pixel of [target] through a picture.
Future<List<int>> centrePixel(gpu.Texture target) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImage(target.asImage(), ui.Offset.zero, ui.Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(target.width, target.height);
  picture.dispose();
  final bytes = (await image.toByteData())!;
  image.dispose();
  final i = ((target.height ~/ 2) * target.width + target.width ~/ 2) * 4;
  return bytes.buffer.asUint8List(bytes.offsetInBytes + i, 4).toList();
}
