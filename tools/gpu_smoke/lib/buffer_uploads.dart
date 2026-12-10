// The checks of engine patch 0042 for writes into device-private buffers.
//
// - A vertex buffer and a uniform block in device-private buffers.
// - A write at an offset into a buffer written before.
// - A write over bytes that a submitted draw reads. The draw sees the old
//   bytes and the next draw the new ones.
// - A 64 MB buffer with its last bytes written apart from the rest.
// - A storage buffer in a pixel stage.
// - Writes at an offset or of a length that is not a multiple of 4 and writes
//   past the end of the buffer throw.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Runs the checks of the writes into device-private buffers with [log] for
/// SMOKE lines. Returns true when all pass.
Future<bool> bufferUploadChecks(void Function(String) log) async {
  if (!gpu.prismarineUploadsSupported) {
    log(
      'SMOKE buffer uploads not on this engine or backend (no feature 131072)',
    );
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
    log('SMOKE buffer uploads $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final gpu.ShaderLibrary? lib;
  try {
    lib = await gpu.ShaderLibrary.fromBytes(
      await rootBundle.load('features_generated/features.shaderbundle'),
    );
  } on Object catch (e) {
    log('SMOKE buffer uploads shader bundle: $e');
    return false;
  }
  final vertex = lib?['QuadVertex'];
  final color = lib?['ColorFragment'];
  final storage = lib?['StorageFragment'];
  if (vertex == null || color == null || storage == null) {
    log(
      'SMOKE buffer uploads shader bundle: no QuadVertex, ColorFragment or '
      'StorageFragment',
    );
    return false;
  }
  final ctx = gpu.gpuContext;
  final quadBytes = ByteData.sublistView(
    Float32List.fromList([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
  );

  gpu.DeviceBuffer private(int size, [ByteData? bytes, int at = 0]) {
    final b = ctx.createDeviceBuffer(gpu.StorageMode.devicePrivate, size);
    if (bytes != null && !b.overwrite(bytes, destinationOffsetInBytes: at)) {
      throw StateError('the write of ${bytes.lengthInBytes} bytes failed');
    }
    return b;
  }

  gpu.BufferView view(gpu.DeviceBuffer b, int at, int length) =>
      gpu.BufferView(b, offsetInBytes: at, lengthInBytes: length);

  ByteData paint(double r, double g, double b) =>
      ByteData.sublistView(Float32List.fromList([r, g, b, 1]));

  // Records a draw of the quad into a new 16 x 16 target. Returns the command
  // buffer and the target.
  (gpu.CommandBuffer, gpu.Texture) draw(
    gpu.Shader fragment,
    gpu.BufferView vertices,
    void Function(gpu.RenderPass) bind,
  ) {
    final target = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      16,
      16,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final cb = ctx.createCommandBuffer();
    final pass = cb.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 0, 1)),
      ),
    );
    pass
      ..bindPipeline(ctx.createRenderPipeline(vertex, fragment))
      ..bindVertexBuffer(vertices);
    bind(pass);
    pass.draw(6);
    return (cb, target);
  }

  Future<void> submit(gpu.CommandBuffer cb) {
    final done = Completer<void>();
    cb.submit(completionCallback: (_) => done.complete());
    return done.future;
  }

  String? want(List<int> c, List<int> w) {
    for (var i = 0; i < 4; i++) {
      if ((c[i] - w[i]).abs() > 1) return 'got $c, want $w';
    }
    return null;
  }

  // R 0.25, G 0.5, B 0.75 give 64, 128 and 191.
  const blue = [64, 128, 191, 255];
  final quad = private(48, quadBytes);

  await check('a vertex buffer and a uniform block', () async {
    final block = private(16, paint(0.25, 0.5, 0.75));
    final (cb, target) = draw(
      color,
      view(quad, 0, 48),
      (p) => p.bindUniform(color.getUniformSlot('Paint'), view(block, 0, 16)),
    );
    await submit(cb);
    return want(await _centre(target), blue);
  });

  await check('a write at an offset', () async {
    final block = private(512, ByteData(512))
      ..overwrite(paint(0.25, 0.5, 0.75), destinationOffsetInBytes: 256);
    final (cb, target) = draw(
      color,
      view(quad, 0, 48),
      (p) => p.bindUniform(color.getUniformSlot('Paint'), view(block, 256, 16)),
    );
    await submit(cb);
    return want(await _centre(target), blue);
  });

  await check('a write over bytes that a submitted draw reads', () async {
    final block = private(16, paint(1, 0, 0));
    gpu.BufferView paintView() => view(block, 0, 16);
    final (first, red) = draw(
      color,
      view(quad, 0, 48),
      (p) => p.bindUniform(color.getUniformSlot('Paint'), paintView()),
    );
    final firstDone = submit(first);
    block.overwrite(paint(0, 1, 0));
    final (second, green) = draw(
      color,
      view(quad, 0, 48),
      (p) => p.bindUniform(color.getUniformSlot('Paint'), paintView()),
    );
    await submit(second);
    await firstDone;
    return want(await _centre(red), [255, 0, 0, 255]) ??
        want(await _centre(green), [0, 255, 0, 255]);
  });

  await check('a 64 MB buffer and its last bytes', () async {
    const size = 64 << 20, tail = size - 48;
    final big = private(size, ByteData(tail))
      ..overwrite(quadBytes, destinationOffsetInBytes: tail);
    final block = private(16, paint(0.25, 0.5, 0.75));
    final (cb, target) = draw(
      color,
      view(big, tail, 48),
      (p) => p.bindUniform(color.getUniformSlot('Paint'), view(block, 0, 16)),
    );
    await submit(cb);
    big.prismarineRelease();
    return want(await _centre(target), blue);
  });

  await check('a storage buffer in a pixel stage', () async {
    final rows = Float32List(16)..setAll(12, [0.25, 0.5, 0.75, 1]);
    final b = private(64, ByteData.sublistView(rows));
    final (cb, target) = draw(
      storage,
      view(quad, 0, 48),
      (p) => p.bindStorageBuffer(
        storage.getStorageBufferSlot('Cascades'),
        view(b, 0, 64),
      ),
    );
    await submit(cb);
    return want(await _centre(target), blue);
  });

  await check('writes that are refused', () async {
    final b = private(64);
    for (final (bytes, at) in [
      (ByteData(16), 2),
      (ByteData(6), 0),
      (ByteData(16), 56),
    ]) {
      try {
        b.overwrite(bytes, destinationOffsetInBytes: at);
        return 'a write of ${bytes.lengthInBytes} bytes at $at passed';
      } on Exception {
        // Refused, as it should be.
      }
    }
    return null;
  });
  return ok;
}

/// Reads the RGBA8 centre pixel of [target] through a picture.
Future<List<int>> _centre(gpu.Texture target) async {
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
