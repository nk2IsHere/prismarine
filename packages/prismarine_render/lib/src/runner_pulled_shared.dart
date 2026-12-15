part of 'frame_runner.dart';

/// The object and material rows that the pulled passes of a frame share. A
/// block that draws of several passes bind has one row, written once a
/// frame. Each pass keeps its own instance rows and members, which point
/// into these rows.
final class _SharedRows {
  final objects = _Bytes(), materials = _Bytes();

  /// The ranges written in each prepare of a pass. The frame buffers of
  /// three runs take the ranges of the prepares since they were filled, so
  /// the history holds the prepares of more than three runs.
  final objectRanges = ChangedRanges(history: 256);
  final materialRanges = ChangedRanges(history: 256);

  final objectAt = KeptMap<Uint8List, _BlockPlace>.identity();
  final materialAt = KeptMap<Uint8List, _BlockPlace>.identity();
  final objectPlaces = KeptList<_BlockPlace>();
  final materialPlaces = KeptList<_BlockPlace>();
  final freePlaces = KeptList<_BlockPlace>();
  final freeObjects = KeptList<int>();

  /// The places of the material rows and of the layer words of the draws.
  final space = RowSpace();
  int objectRows = 0;

  /// The object and material rows that hold a role, listed again at the
  /// start of a run when places came or went.
  final roleObjects = KeptList<_BlockPlace>();
  final roleMaterials = KeptList<_BlockPlace>();
  bool _rolesListed = true;

  /// The count of prepares, the count of [reset]s, the count of cooked
  /// scenes let go at the last reset and the run whose roles were written.
  int prepares = 0, epoch = 0, freed = -1, rolesRun = -1;

  /// The size of the buffers of each kind, the same in every frame's set.
  final sizes = List<int>.filled(8, 0);
  late final slots = [
    _PulledFrameBuffers(sizes),
    _PulledFrameBuffers(sizes),
    _PulledFrameBuffers(sizes),
  ];

  /// The buffers of each frame's set that a later pass of a run replaced.
  /// The passes before it bound them, so they are kept until the set is
  /// filled in its next run.
  final retired = [
    <gpu.DeviceBuffer?>[],
    <gpu.DeviceBuffer?>[],
    <gpu.DeviceBuffer?>[],
  ];
  final retiredRun = List<int>.filled(3, -1);

  /// Starts the prepare of a pass.
  void begin() {
    prepares++;
    objectRanges.begin(prepares);
    materialRanges.begin(prepares);
  }

  /// Lets go of every row. Each pass then gives its draws their places anew.
  void reset(int scenesFreed) {
    objectAt.clear();
    materialAt.clear();
    for (var i = 0; i < objectPlaces.length; i++) {
      _givePlace(objectPlaces[i]);
    }
    for (var i = 0; i < materialPlaces.length; i++) {
      _givePlace(materialPlaces[i]);
    }
    objectPlaces.clear();
    materialPlaces.clear();
    freeObjects.clear();
    space.clear();
    objectRows = 0;
    roleObjects.clear();
    roleMaterials.clear();
    _rolesListed = true;
    objects.reset();
    materials.reset();
    objectRanges.reset();
    materialRanges.reset();
    epoch++;
    freed = scenesFreed;
  }

  /// Returns true when each material row bound by role still has room for
  /// the bytes of its role in [frameBlocks]. A role that the frame does not
  /// give belongs to draws that left their passes, whose places a pass keeps
  /// for a while. Its row keeps its size.
  bool rolesFit(Map<Uint8List, Uint8List> frameBlocks) {
    for (var k = 0; k < roleMaterials.length; k++) {
      final p = roleMaterials[k];
      final bytes = frameBlocks[p.source];
      if (bytes != null && _rowSize(bytes.length) != p.bytes) return false;
    }
    return true;
  }

  /// Returns the row of the object block [source], made and written when
  /// new.
  _BlockPlace object(Uint8List source, Uint8List bytes, int stride) {
    var p = objectAt[source];
    if (p == null) {
      final row = freeObjects.isNotEmpty
          ? freeObjects.removeLast()
          : objectRows++;
      p = objectAt[source] = _place(source, row * stride, stride)
        ..index = objectPlaces.length;
      objectPlaces.add(p);
      objects.ensure(p.at + stride);
      writeObject(p, bytes);
      if (source.isEmpty) _rolesListed = false;
    }
    p.refs++;
    return p;
  }

  /// Writes [bytes] into the object row [p], cut to the row and padded with
  /// zeros.
  void writeObject(_BlockPlace p, Uint8List bytes) {
    final n = bytes.length < p.bytes ? bytes.length : p.bytes;
    objects.bytes
      ..setRange(p.at, p.at + n, bytes)
      ..fillRange(p.at + n, p.at + p.bytes, 0);
    p.written = bytes;
    objectRanges.add(p.at, p.at + p.bytes);
  }

  /// Returns the row of the material block [source], made and written when
  /// new.
  _BlockPlace material(Uint8List source, Uint8List bytes) {
    var p = materialAt[source];
    if (p == null) {
      final size = _rowSize(bytes.length);
      p = materialAt[source] = _place(source, space.take(size), size)
        ..index = materialPlaces.length;
      materialPlaces.add(p);
      materials.ensure(space.length);
      writeMaterial(p, bytes);
      if (source.isEmpty) _rolesListed = false;
    }
    p.refs++;
    return p;
  }

  /// Writes [bytes] into the material row [p], padded with zeros.
  void writeMaterial(_BlockPlace p, Uint8List bytes) {
    materials.bytes
      ..setRange(p.at, p.at + bytes.length, bytes)
      ..fillRange(p.at + bytes.length, p.at + p.bytes, 0);
    p.written = bytes;
    materialRanges.add(p.at, p.at + p.bytes);
  }

  /// Returns the offset of [layers], the layer words of a draw, written into
  /// a place of their own in the material table.
  int putLayers(Uint8List layers) {
    final at = space.take(layers.length);
    materials.ensure(space.length);
    materials.bytes.setRange(at, at + layers.length, layers);
    materialRanges.add(at, at + layers.length);
    return at;
  }

  /// Returns a place for [source] at byte [at] of [bytes], one let go before
  /// where there is one.
  _BlockPlace _place(Uint8List source, int at, int bytes) =>
      (freePlaces.isNotEmpty
            ? freePlaces.removeLast()
            // alloc: more blocks in the frame's passes than before
            : _BlockPlace())
        ..source = source
        ..at = at
        ..bytes = bytes
        ..refs = 0
        ..written = null;

  /// Lets go of a reference to the object row [p].
  void dropObject(_BlockPlace p) {
    if (--p.refs > 0) return;
    objectAt.remove(p.source);
    _removePlace(objectPlaces, p);
    freeObjects.add(p.at ~/ p.bytes);
    if (p.source.isEmpty) _rolesListed = false;
    _givePlace(p);
  }

  /// Lets go of a reference to the material row [p].
  void dropMaterial(_BlockPlace p) {
    if (--p.refs > 0) return;
    materialAt.remove(p.source);
    _removePlace(materialPlaces, p);
    space.give(p.at, p.bytes);
    if (p.source.isEmpty) _rolesListed = false;
    _givePlace(p);
  }

  void _givePlace(_BlockPlace p) {
    p
      ..source = _emptyObject
      ..written = null;
    freePlaces.add(p);
  }

  static void _removePlace(List<_BlockPlace> list, _BlockPlace p) {
    final last = list.removeLast();
    if (!identical(last, p)) {
      list[p.index] = last;
      last.index = p.index;
    }
  }

  /// Lists the object and material rows that hold a role when places came
  /// or went since the last listing.
  void listRoles() {
    if (_rolesListed) return;
    _rolesListed = true;
    roleObjects.clear();
    for (var i = 0; i < objectPlaces.length; i++) {
      if (objectPlaces[i].source.isEmpty) roleObjects.add(objectPlaces[i]);
    }
    roleMaterials.clear();
    for (var i = 0; i < materialPlaces.length; i++) {
      if (materialPlaces[i].source.isEmpty) {
        roleMaterials.add(materialPlaces[i]);
      }
    }
  }
}

/// The frame buffers of the shared rows.
extension _RunnerShared on FrameRunner {
  /// Brings this run's buffer of [kind] up to the shared [table] with its
  /// changes in [ranges], as [_PulledFrameBuffers.sync] does. A buffer that
  /// the sync replaces is kept until the set's next run, as the passes
  /// before it in this run bound it.
  gpu.BufferView _sharedSync(
    int kind,
    _Bytes table,
    ChangedRanges ranges,
    List<int> counts,
  ) {
    final shared = _sharedRows, k = _runs % 3;
    if (shared.retiredRun[k] != _runs) {
      shared.retired[k].clear();
      shared.retiredRun[k] = _runs;
    }
    final set = shared.slots[k];
    final had = set._of(kind);
    final view = set.sync(kind, table, ranges, counts);
    if (had != null && !identical(had, view.buffer)) {
      shared.retired[k].add(had);
    }
    return view;
  }
}
