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
/// by the next block new to the frame's passes.
final class _BlockPlace {
  // alloc-cold: more blocks in the frame's passes than before.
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
/// places of the draws that left. The object and material rows are the
/// frame's shared rows ([_SharedRows]). A prepare writes only the rows that
/// changed and the frame buffers take only the bytes written since they were
/// filled.
final class _PassTable {
  final instances = _Bytes(), boxes = _Bytes(), members = _Bytes();
  final instanceRanges = ChangedRanges(), boxRanges = ChangedRanges();
  final memberRanges = ChangedRanges();

  final slots = KeptList<_Slot>(), freeSlots = KeptList<int>();
  final slotOf = KeptMap<DrawPlan, int>.identity();

  /// The slots that hold a role.
  final roleSlots = KeptList<_Slot>();

  /// The counts of walks and of prepares with the run of the last prepare.
  int walk = 0, prepares = 0, lastRun = 0;

  /// The epoch of the shared rows that the slots' places are in.
  int sharedEpoch = -1;

  /// The pass as last walked with its draws.
  RenderPassPlan? pass;
  int version = -1;
  RowSet? rows;
  final draws = KeptList<DrawPlan>();
  int memberCount = 0;

  /// Starts a prepare of the pass.
  void begin() {
    prepares++;
    instanceRanges.begin(prepares);
    boxRanges.begin(prepares);
    memberRanges.begin(prepares);
  }

  /// Lets go of every slot of the pass without giving its places back to
  /// the shared rows, which started over. The next prepare walks every draw
  /// again.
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
    roleSlots.clear();
    instances.reset();
    boxes.reset();
    members.reset();
    instanceRanges.reset();
    boxRanges.reset();
    memberRanges.reset();
    pass = null;
    rows = null;
    draws.clear();
    memberCount = 0;
  }

  /// Gives the places of every slot back to the shared rows [shared], then
  /// [reset]s.
  void letGo(_SharedRows shared) {
    if (sharedEpoch == shared.epoch) {
      for (var i = 0; i < slots.length; i++) {
        if (slots[i].draw != null) leave(slots[i], shared);
      }
    }
    reset();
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

  /// Lets go of the places of slot [s] in [shared] and of its draw.
  void leave(_Slot s, _SharedRows shared) {
    if (s.object case final o?) shared.dropObject(o);
    if (s.base case final b?) shared.dropMaterial(b);
    if (s.main case final m?) shared.dropMaterial(m);
    if (s.layerBytes > 0) shared.space.give(s.layers, s.layerBytes);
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

  /// Lets go of the slots that the walk did not find, then lists the slots
  /// that hold a role. With [keep] a slot stays for that many walks after
  /// the last walk that found its draw. A draw that comes back into the pass
  /// meanwhile takes its places again without writing its rows.
  void leaveUnseen(_SharedRows shared, {int keep = 0}) {
    for (var i = 0; i < slots.length; i++) {
      final s = slots[i];
      if (s.draw != null && s.seen != walk && walk - s.seen > keep) {
        leave(s, shared);
      }
    }
    rolesAgain();
  }

  /// Lists the slots of the last walk's draws that hold a role.
  void rolesAgain() {
    roleSlots.clear();
    for (var i = 0; i < slots.length; i++) {
      final s = slots[i];
      if (s.draw != null && s.role != null && s.seen == walk) roleSlots.add(s);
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
