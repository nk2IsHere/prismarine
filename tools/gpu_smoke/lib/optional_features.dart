// The checks of engine patch 0046 for the optional features of a device.
//
// - Metal reports first-instance indirect draws (bit 524288) and storage
//   images in every extended format (bit 1048576).
// - On Vulkan a feature that PRISMARINE_VK_FEATURES_OFF lists has its bit
//   off.
// - A backend with bit 1048576 can write R16G16B16A16 unorm storage images,
//   and one with extendedFormatStorage in PRISMARINE_VK_FEATURES_OFF reports
//   that it cannot.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:io' as io;

import 'package:flutter_gpu/gpu.dart' as gpu;

import 'engine_calls.dart';

/// Runs the checks of the optional features with [log] for SMOKE lines.
/// Returns true when all pass.
bool optionalFeatureChecks(void Function(String) log) {
  final backend = prismarineBackend;
  if (backend != 'metal' && backend != 'vulkan') {
    log('SMOKE optional features not on this backend ($backend)');
    return true;
  }
  final first = gpu.prismarineIndirectFirstInstance;
  final extended = gpu.prismarineStorageExtendedFormats;
  final storage = gpu.gpuContext.supportsTextureFormat(
    gpu.PixelFormat.r16g16b16a16UNormInt,
    shaderWrite: true,
  );
  final off = (io.Platform.environment['PRISMARINE_VK_FEATURES_OFF'] ?? '')
      .split(',');
  log(
    'SMOKE optional features: first-instance indirect draws $first, '
    'extended storage formats $extended, R16G16B16A16 unorm storage '
    '$storage, off by PRISMARINE_VK_FEATURES_OFF ${off.join(' ')}',
  );
  var ok = true;
  void check(String name, String? problem) {
    log('SMOKE optional features $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  if (backend == 'metal') {
    check('on Metal', first && extended ? null : 'a bit is missing');
  } else {
    final firstOff = off.contains('drawIndirectFirstInstance');
    final extendedOff = off.contains('shaderStorageImageExtendedFormats');
    final storageOff = off.contains('extendedFormatStorage');
    check(
      'kept off',
      (firstOff && first) || (extendedOff && extended)
          ? 'a feature listed as off has its bit'
          : null,
    );
    if (storageOff) {
      check(
        'storage format without the extended formats',
        storage ? 'R16G16B16A16 unorm reported as storage' : null,
      );
    }
  }
  if (extended && !off.contains('extendedFormatStorage')) {
    check(
      'storage format with the extended formats',
      storage ? null : 'R16G16B16A16 unorm reported without storage',
    );
  }
  return ok;
}
