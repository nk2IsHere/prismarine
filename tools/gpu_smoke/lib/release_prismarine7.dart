// The checks of engine release prismarine7 for uniform blocks that a pixel
// stage declares but never reads.
//
// - A pixel stage whose one resource is a texture declared apart and read
//   without a sampler.
// - The same stage with a uniform block that it never reads, bound.
// - The same stage with that block left unbound. On Vulkan an engine before
//   prismarine7 gave the block a dynamic uniform buffer in the pipeline's
//   layout and bound the descriptor set without an offset for it. NVIDIA's
//   driver 610 crashed there in vkCmdBindDescriptorSets and the run ends at
//   this check.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'release_10.dart' show release10Centre;

/// Runs the checks of release prismarine7 with [log] for SMOKE lines. Returns
/// true when all pass.
Future<bool> releasePrismarine7Checks(void Function(String) log) async {
  if (!gpu.prismarineBindingsSupported) {
    log(
      'SMOKE release prismarine7 not on this engine or backend '
      '(no feature 4096)',
    );
    return true;
  }
  var ok = true;
  void say(String name, String? problem) {
    log('SMOKE release prismarine7 $name: ${problem ?? 'ok'}');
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
  final vertex = lib?['QuadVertex'];
  final fetch = lib?['FetchFragment'];
  final unused = lib?['FetchUnusedBlockFragment'];
  if (vertex == null || fetch == null || unused == null) {
    say(
      'shader bundle',
      'no QuadVertex, FetchFragment or '
          'FetchUnusedBlockFragment',
    );
    return false;
  }
  final ctx = gpu.gpuContext;
  gpu.BufferView view(TypedData data) {
    final b = ctx.createDeviceBufferWithCopy(ByteData.sublistView(data));
    return gpu.BufferView(b, offsetInBytes: 0, lengthInBytes: b.sizeInBytes);
  }

  final quad = view(
    Float32List.fromList([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
  );
  // A 4 x 4 texture, black but for texel (1, 2), which the stages read.
  final texels = Uint8List(4 * 4 * 4);
  texels.setAll((2 * 4 + 1) * 4, [40, 80, 120, 255]);
  final source = ctx.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
  source.overwrite(ByteData.sublistView(texels));
  final block = view(Float32List.fromList([1, 1, 1, 1]));

  Future<String?> draw(gpu.Shader fragment, {bool bindBlock = false}) async {
    final target = ctx.createTexture(
      gpu.StorageMode.devicePrivate,
      16,
      16,
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final pipeline = ctx.createRenderPipeline(vertex, fragment);
    final cb = ctx.createCommandBuffer();
    final pass = cb.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: target, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    pass
      ..bindPipeline(pipeline)
      ..bindVertexBuffer(quad)
      ..bindSeparateTexture(fragment.getSeparateTextureSlot('source'), source);
    if (bindBlock) {
      pass.bindUniform(fragment.getUniformSlot('Unused'), block);
    }
    pass.draw(6);
    final c = await release10Centre(cb, target);
    return c.join(',') == '40,80,120,255'
        ? null
        : 'got $c, want [40, 80, 120, 255]';
  }

  for (final (name, fragment, bindBlock) in [
    ('a texture declared apart as the only resource', fetch, false),
    ('a uniform block that the stage never reads, bound', unused, true),
    ('a uniform block that the stage never reads, unbound', unused, false),
  ]) {
    try {
      say(name, await draw(fragment, bindBlock: bindBlock));
    } on Object catch (e) {
      say(name, '$e');
    }
  }
  return ok;
}
