// prismarine G22: optional features of a Vulkan device as feature bits
// (third_party/flutter_engine patch 0046).
part of flutter_gpu;

/// prismarine G22: whether an indirect draw may start at a first instance
/// other than 0 on the running engine and backend. Metal has it, Vulkan
/// where the device has `drawIndirectFirstInstance`. True on an engine
/// without patch 0046, which does not report it. Ask after the first use of
/// [gpuContext].
bool get prismarineIndirectFirstInstance => _prismarineOptionalFeature(524288);

/// prismarine G22: whether every storage image extended format of Vulkan can
/// be a storage image on the running engine and backend. Metal has it,
/// Vulkan where the device has `shaderStorageImageExtendedFormats`. Without
/// it [GpuContext.supportsTextureFormat] with `shaderWrite` gives the
/// storage support of one format. True on an engine without patch 0046.
bool get prismarineStorageExtendedFormats =>
    _prismarineOptionalFeature(1048576);

/// Whether the backend has feature [bit], or the engine does not report the
/// optional features (bit 2097152).
bool _prismarineOptionalFeature(int bit) {
  if (!_prismarineEngineCompute) return true;
  final bits = _prismarineFeaturesNative();
  return (bits & 2097152) == 0 || (bits & (1024 | bit)) == (1024 | bit);
}
