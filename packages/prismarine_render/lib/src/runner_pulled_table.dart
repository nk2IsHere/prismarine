part of 'frame_runner.dart';

/// The places of a draw in the tables of a pulled pass while it stays in the
/// pass. They are its instance row, the object and material rows that it
/// shares and its own layer words.
final class _Slot {
  // alloc-cold: a pass holds more draws than before.
  _Slot(this.index);
  final int index;
  DrawPlan? draw;
  _PulledDraw? form;

  /// The walk that last found the draw in the pass.
  int seen = -1;
  _BlockPlace? object, base, main;

  /// The offset and size in bytes of the layer words in the material table.
  int layers = 0, layerBytes = 0;

  /// The instance block bound by role or null for a kept block, with the
  /// bytes of the role that the row holds.
  Uint8List? role, roleBytes;
}

/// A row of a block that draws share, an object row or a material row, with
/// the block or role that it holds. A place that is let go is taken again
/// by the next block new to its pass.
final class _BlockPlace {
  // alloc-cold: more blocks in a pass than before.
  _BlockPlace();
  Uint8List source = _emptyObject;

  /// The offset and size of the row in bytes.
  int at = 0, bytes = 0;
  int refs = 0;

  /// The place of the row in its list of the table.
  int index = -1;

  /// The bytes that the row holds, a role's bytes of some frame.
  Uint8List? written;
}

/// The rows of a pulled pass, kept at places from frame to frame. A walk over
/// the draws of the pass gives each new draw its places and lets go of the
/// places of the draws that left. A prepare writes only the rows that changed
/// and the frame buffers take only the bytes written since they were filled.
final class _PassTable {
  final instances = _Bytes(), objects = _Bytes(), materials = _Bytes();
  final boxes = _Bytes(), members = _Bytes();
  final instanceRanges = ChangedRanges(), objectRanges = ChangedRanges();
  final materialRanges = ChangedRanges(), boxRanges = ChangedRanges();
  final memberRanges = ChangedRanges();

  final slots = KeptList<_Slot>(), freeSlots = KeptList<int>();
  final slotOf = KeptMap<DrawPlan, int>.identity();
  final objectAt = KeptMap<Uint8List, _BlockPlace>.identity();
  final materialAt = KeptMap<Uint8List, _BlockPlace>.identity();
  final objectPlaces = KeptList<_BlockPlace>();
  final materialPlaces = KeptList<_BlockPlace>();
  final freePlaces = KeptList<_BlockPlace>();
  final freeObjects = KeptList<int>();
  final space = RowSpace();
  int objectRows = 0;

  /// The slots, object rows and material rows that hold a role.
  final roleSlots = KeptList<_Slot>();
  final roleObjects = KeptList<_BlockPlace>();
  final roleMaterials = KeptList<_BlockPlace>();

  /// The counts of walks and of prepares with the run of the last prepare.
  int walk = 0, prepares = 0, lastRun = 0;

  /// The pass as last walked with its draws and the count of cooked scenes
  /// let go then.
  RenderPassPlan? pass;
  int version = -1, freed = -1;
  RowSet? rows;
  final draws = KeptList<DrawPlan>();
  int memberCount = 0;

  /// Starts a prepare of the pass.
  void begin() {
    prepares++;
    instanceRanges.begin(prepares);
    objectRanges.begin(prepares);
    materialRanges.begin(prepares);
    boxRanges.begin(prepares);
    memberRanges.begin(prepares);
  }

  /// Lets go of every place. The next prepare walks every draw again.
  void reset() {
    // The slots stay for the next walk, the first slot taken first.
    freeSlots.clear();
    for (var i = slots.length - 1; i >= 0; i--) {
      slots[i]
        ..draw = null
        ..form = null
        ..object = null
        ..base = null
        ..main = null
        ..layerBytes = 0
        ..role = null
        ..roleBytes = null;
      freeSlots.add(i);
    }
    slotOf.clear();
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
    roleSlots.clear();
    roleObjects.clear();
    roleMaterials.clear();
    instances.reset();
    objects.reset();
    materials.reset();
    boxes.reset();
    members.reset();
    instanceRanges.reset();
    objectRanges.reset();
    materialRanges.reset();
    boxRanges.reset();
    memberRanges.reset();
    pass = null;
    rows = null;
    draws.clear();
    memberCount = 0;
  }

  /// Returns true when [draws] of [plan] are the draws of the last walk. A
  /// table that was reset or never walked is not the same.
  bool same(RenderPassPlan plan, List<DrawPlan> draws) {
    if (pass == null) return false;
    if (identical(pass, plan) &&
        version == plan.version &&
        identical(rows, plan.rows)) {
      return true;
    }
    final had = this.draws;
    if (draws.length != had.length) return false;
    for (var i = 0; i < draws.length; i++) {
      if (!identical(draws[i], had[i])) return false;
    }
    pass = plan;
    version = plan.version;
    rows = plan.rows;
    return true;
  }

  /// Notes the draws of a walk of [plan].
  void walked(RenderPassPlan plan, List<DrawPlan> draws) {
    pass = plan;
    version = plan.version;
    rows = plan.rows;
    this.draws.clear();
    for (var i = 0; i < draws.length; i++) {
      this.draws.add(draws[i]);
    }
  }

  /// Returns true when each material row bound by role still has room for
  /// the bytes of its role in [frameBlocks].
  bool rolesFit(Map<Uint8List, Uint8List> frameBlocks) {
    for (var k = 0; k < roleMaterials.length; k++) {
      final p = roleMaterials[k];
      if (_rowSize((frameBlocks[p.source] ?? p.source).length) != p.bytes) {
        return false;
      }
    }
    return true;
  }

  /// Returns the row of the object block [source], made and written when new.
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

  /// Returns a place for [source] at byte [at] of [bytes], one let go before
  /// where there is one.
  _BlockPlace _place(Uint8List source, int at, int bytes) =>
      (freePlaces.isNotEmpty
            ? freePlaces.removeLast()
            // alloc: more blocks in a pass than before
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
    _givePlace(p);
  }

  /// Lets go of a reference to the material row [p].
  void dropMaterial(_BlockPlace p) {
    if (--p.refs > 0) return;
    materialAt.remove(p.source);
    _removePlace(materialPlaces, p);
    space.give(p.at, p.bytes);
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

  /// Lets go of the places of slot [s] and of its draw.
  void leave(_Slot s) {
    if (s.object case final o?) dropObject(o);
    if (s.base case final b?) dropMaterial(b);
    if (s.main case final m?) dropMaterial(m);
    if (s.layerBytes > 0) space.give(s.layers, s.layerBytes);
    slotOf.remove(s.draw!);
    s
      ..draw = null
      ..form = null
      ..object = null
      ..base = null
      ..main = null
      ..layerBytes = 0
      ..role = null
      ..roleBytes = null;
    freeSlots.add(s.index);
  }

  /// Lets go of the slots that the walk did not find, then lists the slots and
  /// rows that hold a role.
  void leaveUnseen() {
    for (var i = 0; i < slots.length; i++) {
      final s = slots[i];
      if (s.draw != null && s.seen != walk) leave(s);
    }
    roleSlots.clear();
    for (var i = 0; i < slots.length; i++) {
      final s = slots[i];
      if (s.draw != null && s.role != null) roleSlots.add(s);
    }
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

  /// Puts member [m] of the walk with the slot, bucket and cluster base of a
  /// draw in the plan's order. Notes the words that changed.
  void member(int m, int slot, int bucket, int clusterBase) {
    final at = m * 16;
    final grew = at + 16 > members.length;
    members.ensure(at + 16);
    final d = members._data;
    if (!grew &&
        d.getUint32(at, Endian.little) == slot &&
        d.getUint32(at + 4, Endian.little) == bucket &&
        d.getUint32(at + 8, Endian.little) == clusterBase) {
      return;
    }
    d
      ..setUint32(at, slot, Endian.little)
      ..setUint32(at + 4, bucket, Endian.little)
      ..setUint32(at + 8, clusterBase, Endian.little)
      ..setUint32(at + 12, 0, Endian.little);
    memberRanges.add(at, at + 16);
  }
}

/// Returns the size of a material row for a block of [n] bytes, whole
/// 16-byte units and at least one.
int _rowSize(int n) => n <= 16 ? 16 : (n + 15) & ~15;
