// The checks of engine patch 0055 for the completion time of a command buffer.
//
// - Outside a completion callback the time is 0.
// - Inside the completion callback of a command buffer that clears a target,
//   the time is not before its submit and not after the callback's own time.
// - A command buffer submitted before 20 ms of work on the UI thread has a
//   time before the end of that work, while its callback runs after it.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:developer' show Timeline;

import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Runs the checks of the completion time with [log] for SMOKE lines.
/// Returns true when all pass.
Future<bool> doneTimeChecks(void Function(String) log) async {
  if (!gpu.prismarineDoneMicrosSupported) {
    log(
      'SMOKE completion time not on this engine or backend '
      '(no feature 8388608)',
    );
    return true;
  }
  var ok = true;
  void check(String name, String? problem) {
    log('SMOKE completion time $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final ctx = gpu.gpuContext;
  final target = ctx.createTexture(
    gpu.StorageMode.devicePrivate,
    256,
    256,
    format: gpu.PixelFormat.r8g8b8a8UNormInt,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );
  final renderTarget = gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 1, 1)),
  );

  // Submits a pass that clears the target, then keeps the UI thread busy for
  // [busyUs]. Returns the submit, the end of the busy work, the completion
  // time and the time of the callback.
  Future<List<int>> submit(int busyUs) {
    final times = Completer<List<int>>();
    final cb = ctx.createCommandBuffer();
    cb.createRenderPass(renderTarget);
    final submitted = Timeline.now;
    var busyEnd = submitted;
    cb.submit(
      completionCallback: (_) => times.complete([
        submitted,
        busyEnd,
        gpu.CommandBuffer.prismarineDoneMicros,
        Timeline.now,
      ]),
    );
    while (busyEnd - submitted < busyUs) {
      busyEnd = Timeline.now;
    }
    return times.future;
  }

  final outside = gpu.CommandBuffer.prismarineDoneMicros;
  check('outside a callback', outside == 0 ? null : 'got $outside, want 0');

  final plain = await submit(0);
  log(
    'SMOKE completion time plain: done ${plain[2] - plain[0]} us after the '
    'submit, callback ${plain[3] - plain[2]} us after it',
  );
  check(
    'in the callback',
    plain[2] < plain[0]
        ? 'before the submit'
        : plain[2] > plain[3]
        ? 'after the callback'
        : null,
  );

  final busy = await submit(20000);
  log(
    'SMOKE completion time behind 20 ms of work: done '
    '${busy[2] - busy[0]} us after the submit, callback '
    '${busy[3] - busy[0]} us after it',
  );
  check(
    'behind 20 ms of work',
    busy[2] < busy[0]
        ? 'before the submit'
        : busy[2] > busy[1]
        ? 'after the end of the work'
        : busy[3] < busy[1]
        ? 'the callback ran during the work'
        : null,
  );
  return ok;
}
