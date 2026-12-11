part of 'frame_runner.dart';

/// True while the backend lets an indirect draw start at a first instance
/// other than 0, read once after the first frame made the context.
bool? _indirectFirstInstance;

/// The binding of a pulled bucket's clusters. With first-instance indirect
/// draws a bucket's draw starts at its first cluster and binds the whole
/// cluster buffer. Without them, as on a Vulkan device without
/// `drawIndirectFirstInstance`, the draw starts at instance 0 and binds a
/// view of the buffer from its first cluster, on a 256-byte boundary.
extension _RunnerPulledFirst on FrameRunner {
  /// Whether the indirect draws of pulled buckets start at their first
  /// cluster. Logs once when they do not.
  bool get _pulledFirstInstance {
    final known = _indirectFirstInstance;
    if (known != null) return known;
    final first = _indirectFirstInstance = gpu.prismarineIndirectFirstInstance;
    if (!first) {
      warn?.call(
        'renderer: indirect draws start at instance 0 on this device; each '
        'pulled bucket binds a view of the cluster buffer from its first '
        'cluster',
      );
    }
    return first;
  }

  /// Returns the first cluster of a bucket whose range starts at cluster
  /// [next] or after it.
  int _pulledRangeStart(int next) =>
      _pulledFirstInstance ? next : (next + 31) & ~31;

  /// Returns the first instance of the indirect draw of a bucket whose range
  /// starts at cluster [start].
  int _pulledFirstInstanceOf(int start) => _pulledFirstInstance ? start : 0;

  /// Returns the byte offset of the cluster view that bucket [b] binds.
  int _pulledClusterOffset(_PulledBucket b) =>
      _pulledFirstInstance ? 0 : b.start * 8;

  /// Returns the cluster view that bucket [b] of [p] binds.
  gpu.BufferView _pulledClusterView(_PulledPrepared p, _PulledBucket b) {
    if (_pulledFirstInstance) return p.clusterView;
    final offset = b.start * 8;
    return b.view(
      b.clusterViews,
      p.clusters,
      offset,
      p.clusterView.lengthInBytes - offset,
    );
  }
}
