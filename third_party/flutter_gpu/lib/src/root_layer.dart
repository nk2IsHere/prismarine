// prismarine G24: the sample count of the root layer
// (third_party/flutter_engine patch 0049).
part of flutter_gpu;

final bool _prismarineEngineRootSamples = DynamicLibrary.process()
    .providesSymbol('InternalFlutterGpu_PrismarineRootSampleCount');

@Native<Int64 Function(Int64)>(
  symbol: 'InternalFlutterGpu_PrismarineRootSampleCount',
  isLeaf: true,
)
external int _prismarineRootSampleCount(int count);

@Native<Int64 Function()>(
  symbol: 'InternalFlutterGpu_PrismarineRootSampleCounts',
  isLeaf: true,
)
external int _prismarineRootSampleCounts();

/// prismarine G24: whether [prismarineRootSampleCount] sets the count on the
/// running engine.
bool get prismarineRootSamplesSupported => _prismarineEngineRootSamples;

/// prismarine G24: requests [count] samples, 1, 2, 4 or 8, for the root layer
/// that the widgets of the app draw into, on Metal and Vulkan. The next frame
/// draws at that count. A [count] of 0 changes nothing. Returns the count in
/// effect, which is the highest count of the device up to [count], or -1
/// for another [count]. Returns 4 on an engine without the export.
int prismarineRootSampleCount([int count = 0]) =>
    _prismarineEngineRootSamples ? _prismarineRootSampleCount(count) : 4;

/// prismarine G24: the sample counts that the device has for the root layer,
/// a mask of the counts 1, 2, 4 and 8. Returns 4 alone on an engine without
/// the export.
int get prismarineRootSampleCounts =>
    _prismarineEngineRootSamples ? _prismarineRootSampleCounts() : 4;
