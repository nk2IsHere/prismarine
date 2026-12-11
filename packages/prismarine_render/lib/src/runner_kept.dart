part of 'frame_runner.dart';

/// The part of the rows of a pulled pass as one frame made it. The runner
/// keeps its tables while the rows hold. It has the instance, box and
/// material bytes, the block of each object row as bound, the buckets with
/// their clusters, the rows left to records with the reason and the camera
/// block. It is taken again into the same storage when the rows of the
/// reader change.
final class _KeptRows {
  // alloc-cold: once per pulled pass, with its pulled frame.
  _KeptRows();

  List<DrawPlan> plans = const [];
  final _instances = _Bytes(), _boxes = _Bytes(), _materials = _Bytes();
  final _materialAt = KeptMap<Uint8List, int>.identity();
  final _objectSources = KeptList<Uint8List>();
  final _bucketKeys = KeptList<Object>();
  final _buckets = KeptList<_PulledBucket>();
  final _clusters = KeptList<int>(), _tableCounts = KeptList<int>();

  /// The buckets that each frame restores into, one per kept bucket, with
  /// their counts reset.
  final _live = KeptList<_PulledBucket>();
  final _rest = KeptList<DrawPlan>();
  final _restAfter = KeptList<int>();
  final _why = KeptMap<String, int>();
  final _indexCounts = KeptList<int>();
  int instanceCount = 0;
  Uint8List? camera;

  /// Whether the pass kept the plan's order from a blended draw on.
  bool ordered = false;

  /// The blocks bound by role that the instance rows and the material rows
  /// hold, with their places and lengths. Their bytes are read again each
  /// frame.
  final _instanceRoleAt = KeptList<int>(),
      _instanceRoleLength = KeptList<int>();
  final _materialRoleAt = KeptList<int>(),
      _materialRoleLength = KeptList<int>();
  final _instanceRoles = KeptList<Uint8List>(),
      _materialRoles = KeptList<Uint8List>();

  // alloc-cold: the rows of a pulled pass changed.
  /// Takes the state of [f] after the rows of [plans] were added.
  _KeptRows take(
    _PulledFrame f,
    List<DrawPlan> plans,
    Map<Object, _PulledBucket> buckets,
    List<DrawPlan> rest,
    List<int> restAfter,
    Map<String, int> why,
    int instanceCount,
    Uint8List? camera,
  ) {
    this.plans = plans;
    _copy(_instances, f.instances);
    _copy(_boxes, f.boxes);
    _copy(_materials, f.materials);
    _materialAt
      ..clear()
      ..addAll(f.materialAt);
    _objectSources
      ..clear()
      ..addAll(f.objectSources);
    _bucketKeys.clear();
    _buckets.clear();
    _clusters.clear();
    _tableCounts.clear();
    buckets.forEach((key, b) {
      _bucketKeys.add(key);
      _buckets.add(b);
      _clusters.add(b.clusters);
      _tableCounts.add(b.tableCount);
    });
    _live.clear();
    for (var k = 0; k < _buckets.length; k++) {
      final b = _buckets[k];
      _live.add(
        _PulledBucket(
            b.first,
            b.scene,
            b.pool,
            b.arrays,
            b.index,
            b.table.length,
          )
          ..table.setAll(0, b.table)
          ..tableCount = b.tableCount
          ..tableVersion = b.tableVersion,
      );
    }
    _rest
      ..clear()
      ..addAll(rest);
    _restAfter
      ..clear()
      ..addAll(restAfter);
    _why
      ..clear()
      ..addAll(why);
    _indexCounts
      ..clear()
      ..addAll(f.indexCounts);
    this.instanceCount = instanceCount;
    this.camera = camera;
    ordered = f.ordered;
    _copyRoles(
      f.instanceRoleAt,
      f.instanceRoles,
      _instanceRoleAt,
      _instanceRoles,
      _instanceRoleLength,
    );
    _copyRoles(
      f.materialRoleAt,
      f.materialRoles,
      _materialRoleAt,
      _materialRoles,
      _materialRoleLength,
    );
    return this;
  }

  static void _copyRoles(
    List<int> at,
    List<Uint8List> roles,
    List<int> atInto,
    List<Uint8List> rolesInto,
    List<int> lengthsInto,
  ) {
    atInto
      ..clear()
      ..addAll(at);
    rolesInto
      ..clear()
      ..addAll(roles);
    lengthsInto.clear();
    for (var k = 0; k < roles.length; k++) {
      lengthsInto.add(roles[k].length);
    }
  }

  /// Whether the blocks bound by role in the rows have the lengths that they
  /// had when the rows were taken, with their bytes of this frame in
  /// [frameBlocks].
  bool rolesHold(Map<Uint8List, Uint8List> frameBlocks) =>
      _sameLengths(_instanceRoles, _instanceRoleLength, frameBlocks) &&
      _sameLengths(_materialRoles, _materialRoleLength, frameBlocks);

  static bool _sameLengths(
    List<Uint8List> roles,
    List<int> lengths,
    Map<Uint8List, Uint8List> frameBlocks,
  ) {
    for (var k = 0; k < roles.length; k++) {
      if ((frameBlocks[roles[k]] ?? roles[k]).length != lengths[k]) {
        return false;
      }
    }
    return true;
  }

  static void _copy(_Bytes to, _Bytes from) {
    to.reset();
    to._room(from.length);
    to.bytes.setRange(0, from.length, from.bytes);
    to.length = from.length;
  }

  /// Puts the kept part into [f] and the lists of the frame. The bytes of
  /// the objects are read again from the roles of this frame in
  /// [frameBlocks] into rows of [objectRow].
  void restore(
    RowLayout objectRow,
    _PulledFrame f,
    Map<Object, _PulledBucket> into,
    List<DrawPlan> restInto,
    List<int> restAfterInto,
    Map<String, int> whyInto,
    List<int> indexCountsInto,
    Map<Uint8List, Uint8List> frameBlocks,
  ) {
    f.instances.add(_instances.bytes, _instances.length);
    if (_boxes.length > 0) f.boxes.add(_boxes.bytes, _boxes.length);
    f.materials.add(_materials.bytes, _materials.length);
    f.materialAt.addAll(_materialAt);
    // The bytes of this frame of the blocks bound by role, at the places of
    // the rows that the adds put them in.
    final offsets = f.offsets;
    for (var k = 0; k < _instanceRoles.length && offsets != null; k++) {
      final role = _instanceRoles[k];
      _putInstanceRole(
        f.instances.bytes,
        _instanceRoleAt[k],
        frameBlocks[role] ?? role,
        offsets,
      );
    }
    for (var k = 0; k < _materialRoles.length; k++) {
      final role = _materialRoles[k];
      final bytes = frameBlocks[role] ?? role;
      final at = _materialRoleAt[k];
      f.materials.bytes.setRange(at, at + bytes.length, bytes);
    }
    for (var k = 0; k < _objectSources.length; k++) {
      final source = _objectSources[k];
      final ob = source.isEmpty ? frameBlocks[source] ?? source : source;
      final i = f.objects.length ~/ objectRow.stride;
      f.objectAt[ob] ??= i;
      f.objectSources.add(source);
      f.objects.add(ob, ob.length.clamp(0, objectRow.stride));
      while (f.objects.length % objectRow.stride != 0) {
        f.objects.add(_zero16);
      }
    }
    // The live buckets and not the kept ones, since their cluster counts
    // are scaled per pass.
    for (var k = 0; k < _live.length; k++) {
      into[_bucketKeys[k]] = _live[k]
        ..clusters = _clusters[k]
        ..tableCount = _tableCounts[k]
        ..start = 0;
    }
    restInto.addAll(_rest);
    restAfterInto.addAll(_restAfter);
    whyInto.addAll(_why);
    indexCountsInto.addAll(_indexCounts);
  }
}

/// The whole prepare of a pulled pass kept from frame to frame
/// ([_PulledFrame.whole]).
extension _RunnerPulledWhole on FrameRunner {
  /// Puts the prepare [whole] into [f] with this frame's bytes of its roles.
  void _restoreWhole(_PulledFrame f, _KeptRows whole) {
    whole.restore(
      pulled!.layout.objectRow,
      f,
      f.buckets,
      f.rest,
      f.restAfter,
      f.why,
      f.indexCounts,
      _frameBlocks,
    );
    final camera = whole.camera;
    f
      ..instanceCount = whole.instanceCount
      ..cameraSource = camera
      ..camera = camera == null ? null : _frameBlocks[camera] ?? camera
      ..ordered = whole.ordered;
  }

  /// Takes the prepare of [plan] that the adds of this frame made in [f] as
  /// its whole prepare when the last frame prepared the same pass at the
  /// same version and rows, with no cooked scene let go since. A pass
  /// prepared once is not taken. A draw of another pass that is new does not
  /// change the draws of this pass or their pulled forms.
  void _keepWhole(_PulledFrame f, RenderPassPlan plan, RowSet? rows) {
    final freed = _pulledScenesFreed;
    if (identical(f.addedPass, plan) &&
        f.addedVersion == plan.version &&
        identical(f.addedRows, rows) &&
        f.addedFreed == freed) {
      f
        ..whole = f.wholeStore.take(
          f,
          const <DrawPlan>[],
          f.buckets,
          f.rest,
          f.restAfter,
          f.why,
          f.instanceCount,
          f.cameraSource,
        )
        ..wholePass = plan
        ..wholeVersion = plan.version
        ..wholeRows = rows
        ..wholeFreed = freed;
    } else {
      f.whole = null;
    }
    f
      ..addedPass = plan
      ..addedVersion = plan.version
      ..addedRows = rows
      ..addedFreed = freed;
  }
}
