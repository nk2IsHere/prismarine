// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: public_member_api_docs

part of flutter_gpu;

// Lazily registers the Flutter GPU service extensions the first time a
// shader library is loaded in debug mode. Mirrors `_setupHooks` in
// `lib/ui/natives.dart` but is driven on demand because the `flutter_gpu`
// library is loaded only when the embedder imports it. Calling more than
// once is safe.
bool _hooksRegistered = false;
void _ensureHooksRegistered() {
  if (_hooksRegistered) {
    return;
  }
  _hooksRegistered = true;
  developer.registerExtension(
    'ext.ui.gpu.reinitializeShaderLibrary',
    _reinitializeShaderLibrary,
  );
}

Future<developer.ServiceExtensionResponse> _reinitializeShaderLibrary(
  String method,
  Map<String, String> parameters,
) async {
  final String? assetKey = parameters['assetKey'];
  if (assetKey != null) {
    ShaderLibrary.reinitialize(assetKey);
  }
  return developer.ServiceExtensionResponse.result(
    json.encode(<String, String>{'type': 'Success'}),
  );
}

// prismarine G1: whether the engine has the perf E exports (resolved-slot binds
// and the cached draw; third_party/flutter_engine/patches). With Flutter's
// prebuilt engine every call takes the stock path.
final bool _prismarineEngineSlotBinds = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_RenderPass_BindUniformIndexed',
);

// prismarine G7: whether the engine draws from a first instance itself
// (third_party/flutter_engine patch 0012, mcsm7).
final bool _prismarineDrawInstanced = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_RenderPass_PrismarineDrawInstanced',
);

// prismarine G9: whether the engine has the additions of release mcsm9: layered
// textures, the added formats, storage buffers and compute.
final bool _prismarineEngineCompute = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_ComputePass_PrismarineDispatch',
);

// prismarine G15: whether the engine detaches wrappers from their native
// objects and collects at the caller's idle point (third_party/flutter_engine
// patch 0028, mcsm11).
final bool _prismarineEngineDetach = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_PrismarineDetach',
);

// prismarine G19: whether the engine specializes a pipeline's shaders with
// constants (third_party/flutter_engine patch 0039, prismarine5).
final bool _prismarineEngineConstants = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_RenderPipeline_PrismarineSetConstants',
);

// prismarine G20: whether the engine writes into device-private buffers
// (third_party/flutter_engine patch 0042).
final bool _prismarineEngineUploads = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_DeviceBuffer_PrismarineUpload',
);

/// prismarine G20: whether [DeviceBuffer.overwrite] writes into a buffer of
/// [StorageMode.devicePrivate] on the running engine and backend, Metal or
/// Vulkan. Ask after the first use of [gpuContext].
bool get prismarineUploadsSupported =>
    _prismarineEngineUploads &&
    (_prismarineFeaturesNative() & (1024 | 131072)) == (1024 | 131072);

// prismarine G27: whether the engine makes a pipeline state ahead of its first
// draw (third_party/flutter_engine patch 0056).
final bool _prismarineEnginePrepares = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_RenderPass_PrismarinePreparePipeline',
);

/// prismarine G27: whether [RenderPass.prismarinePreparePipeline] makes
/// pipeline states on worker threads on the running engine and backend, Metal
/// or Vulkan. Ask after the first use of [gpuContext].
bool get prismarinePreparesPipelines =>
    _prismarineEnginePrepares &&
    (_prismarineFeaturesNative() & (1024 | 16777216)) == (1024 | 16777216);

/// prismarine G19: whether [GpuContext.createRenderPipeline] takes
/// specialization constants (a prismarine5 engine).
bool get prismarineConstantsSupported => _prismarineEngineConstants;

@Native<Void Function(Handle)>(symbol: 'InternalFlutterGpu_PrismarineDetach')
external void _prismarineDetach(Object wrapper);

@Native<Int64 Function(Int64, Int64, Int64)>(
  symbol: 'InternalFlutterGpu_PrismarineGcIdle',
)
external int _prismarineGcIdle(
  int budgetMicros,
  int minNewBytes,
  int maxNewBytes,
);

/// prismarine G15: whether [prismarineGcIdle] reaches the VM (an mcsm11
/// engine).
bool get prismarineGcIdleSupported => _prismarineEngineDetach;

/// prismarine G15: the Dart VM's collections at the caller's idle point, every
/// isolate of the group with it. A young collection runs when new space
/// holds at least [minNewBytes] and the VM expects it to end within
/// [budgetMicros], or when it holds [maxNewBytes]; a finished old-space mark
/// is finalized and a due one started. Returns what ran (1 a young
/// collection, 2 a mark started, 4 a mark finalized); 0 on other engines.
int prismarineGcIdle(int budgetMicros, int minNewBytes, int maxNewBytes) =>
    _prismarineEngineDetach
    ? _prismarineGcIdle(budgetMicros, minNewBytes, maxNewBytes)
    : 0;

// prismarine G16: whether the engine compacts the old space when asked and
// gives the heap's figures (third_party/flutter_engine patch 0029 and the Dart
// patch dart/0003, mcsm12).
final bool _prismarineEngineOldSpace = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_PrismarineOldSpace',
);

@Native<Int64 Function(Int64)>(symbol: 'InternalFlutterGpu_PrismarineOldSpace')
external int _prismarineOldSpace(int request);

@Native<Int64 Function(Int64)>(symbol: 'InternalFlutterGpu_PrismarineHeap')
external int _prismarineHeap(int which);

/// prismarine G16: whether [prismarineOldSpace] and [prismarineHeap] reach the
/// VM (an mcsm12 engine).
bool get prismarineOldSpaceSupported => _prismarineEngineOldSpace;

/// prismarine G16: old-space work now, every isolate of the group stopped for a
/// compaction: [request] 1 starts a concurrent mark, 2 runs a young
/// collection and a mark-compact and empties the VM's page cache. Returns
/// what ran (1 a mark started, 2 a compaction); 0 on other engines.
int prismarineOldSpace(int request) =>
    _prismarineEngineOldSpace ? _prismarineOldSpace(request) : 0;

/// prismarine G16: one of the isolate group's heap figures in bytes: [which] 0
/// old space used, 1 its capacity, 2 its external, 3 new space used, 4 its
/// capacity; -1 on other engines.
int prismarineHeap(int which) =>
    _prismarineEngineOldSpace ? _prismarineHeap(which) : -1;

// prismarine G18: whether the engine runs rounds of incremental compaction
// (third_party/flutter_engine patch 0031 and the Dart patch dart/0006).
final bool _prismarineEngineEvacuate = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_PrismarineEvacuate',
);

@Native<Int64 Function(Int64, Int64)>(
  symbol: 'InternalFlutterGpu_PrismarineEvacuate',
)
external int _prismarineEvacuate(int maxBytes, int maxLivePercent);

/// prismarine G18: whether [prismarineEvacuate] reaches the VM and
/// [prismarineHeap] gives the figures 5 to 7.
bool get prismarineEvacuateSupported => _prismarineEngineEvacuate;

/// prismarine G18: starts a round of incremental compaction now, unless an
/// old-space mark or sweep runs. The finalize of its mark, at a later idle
/// point of [prismarineGcIdle], moves up to [maxBytes] of live objects out of
/// the emptiest old-space pages, those at most [maxLivePercent] percent full,
/// and gives those pages back. [prismarineHeap] 5 counts the rounds finished,
/// 6 gives the bytes the last round moved and 7 the capacity it gave back.
/// Returns 1 when a round started, else 0, and 0 on other engines.
int prismarineEvacuate(int maxBytes, int maxLivePercent) =>
    _prismarineEngineEvacuate
    ? _prismarineEvacuate(maxBytes, maxLivePercent)
    : 0;

/// prismarine G11: [o]'s native pointer (libc `memmove(p, p, 0)` returns p; the
/// FFI passes a wrapper as its native field). Read once per object
/// ([_prismarineSelf]): a wrapper passed to a native call becomes a new Pointer
/// object each call when the generated call isn't inlined, which the
/// AOT build of an app doesn't: ~27,000 a frame in a heavy scene.
Pointer<Void> _prismarinePointerOf(NativeFieldWrapperClass1 o) =>
    _prismarineMemmove(o, o, 0);

@Native<Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Size)>(
  symbol: 'memmove',
  isLeaf: true,
)
external Pointer<Void> _prismarineMemmove(
  NativeFieldWrapperClass1 a,
  NativeFieldWrapperClass1 b,
  int n,
);
