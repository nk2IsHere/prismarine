part of 'plan_codec.dart';

/// The slots of the render passes of each name, in their order in a plan.
final class _NameSlots {
  // alloc: a pass name's first plan
  final slots = <int>[];
  int message = -1, used = 0;
}

/// The ids of a role's block and of its bytes as the writer last wrote
/// them, -1 for none. An id is used again only while the table holds the
/// same object at it.
final class _RoleSlot {
  int keyId = -1, bytesId = -1;

  /// The ids that this role holds on the reader, -1 for none.
  int heldKey = -1, heldBytes = -1;
}

/// The render passes of a plan as kept passes by slot.
extension _PassKeep on PlanWriter {
  /// Returns the slot of the next render pass named [name] in the plan being
  /// written: the slot of the pass of that name and place among the passes
  /// of that name in the last plan. A pass keeps its slot when passes before
  /// it come or go, such as the shadow passes of lights that come into view.
  int _slotOf(String name) {
    // alloc: a pass name's first plan
    final n = _slotsByName[name] ??= _NameSlots();
    if (n.message != _message) {
      n
        ..message = _message
        ..used = 0;
    }
    final k = n.used++;
    // alloc: a pass name's first plan with this many passes of the name
    if (k == n.slots.length) n.slots.add(_slotCount++);
    return n.slots[k];
  }

  /// Lets go of the passes of the slots that no message after [before]
  /// held. The objects that they referred to are then swept.
  void _forgetPasses(int before) {
    for (var at = 0; at < _passes.length; at++) {
      if (_passes[at] == null || _passSeen[at] > before) continue;
      _passes[at] = null;
      _passIds[at] = -1;
      if (at < _keptPass.length) _keptPass[at] = null;
      _touches.forget(at);
    }
  }

  /// Writes the pass [r] at slot [at]. A pass with the same name,
  /// attachments and draw objects as the pass sent there last time goes by
  /// its id. The pass of the reader is then the same object as before. A
  /// pass seen the same twice in a row is kept on both sides after that.
  /// Passes with rows go by value, since their rows change apart from the
  /// pass.
  bool _passKept(int at, RenderPassPlan r) {
    while (_passes.length <= at) {
      _passes.add(null);
      _passIds.add(-1);
      _passSeen.add(-1);
    }
    // The reader holds the pass of the last plan. Frames without a plan and
    // messages between frames leave it.
    final last = _passSeen[at] == _lastPlan ? _passes[at] : null;
    _passes[at] = r;
    _passSeen[at] = _message;
    // A pass with rows is the same while its rows are the same object too.
    // A published row set is not written again.
    final same =
        last != null && identical(last.rows, r.rows) && _samePass(last, r);
    if (!same) {
      // The draws and rows go into the same pass object of the reader. A
      // pass whose culling values change each frame takes this path.
      if (last != null && r.rows != null && _passRows(at, last, r)) {
        return true;
      }
      // A kept pass with a few draws changed, such as the draws of a moved
      // object, goes as an edit. The pass of the reader stays the same
      // object.
      if (last != null && r.rows == null && _passEdit(at, last, r)) {
        return true;
      }
      // The draws go whole into the same pass object of the reader, for a
      // pass whose draw count changed.
      if (last != null && r.rows == null && _passReshape(at, last, r)) {
        return true;
      }
      // The pass is kept from its first frame. The frames after it send the
      // pass as an edit or a reshape, or as a rows reshape for a pass with
      // rows. A pass that changes every frame is kept as well.
      return _keepNew(at, r);
    }
    final id = _passIds[at];
    if (id >= 0 && identical(_objects[id], _keptPass[at])) {
      _int(tagRef);
      _int(id);
      _lastUse[id] = _message;
      // The draws stay in both tables while a message refers to the pass. A
      // pass that changes later still refers to them by id.
      _touches.touch(this, at, _keptPass[at]!, r.draws);
      return true;
    }
    return _keepNew(at, r);
  }

  /// Writes [r] whole as the pass kept at [at] and gives it its id once it
  /// is written.
  bool _keepNew(int at, RenderPassPlan r) {
    _passIds[at] = -2;
    while (_keptPass.length <= at) {
      _keptPass.add(null);
    }
    _keptPass[at] = r;
    _int(tagRenderKept);
    return false;
  }
}

bool _samePass(RenderPassPlan a, RenderPassPlan b) {
  if (!_sameShape(a, b)) return false;
  for (var i = 0; i < a.draws.length; i++) {
    if (!identical(a.draws[i], b.draws[i])) return false;
  }
  return true;
}

/// Returns true for the same name, attachments and draw count.
bool _sameShape(RenderPassPlan a, RenderPassPlan b) =>
    a.draws.length == b.draws.length && _sameAttachments(a, b);

/// Returns true for the same name and attachments.
bool _sameAttachments(RenderPassPlan a, RenderPassPlan b) {
  if (a.name != b.name ||
      a.colors.length != b.colors.length ||
      !_sameAttachment(a.depth, b.depth)) {
    return false;
  }
  for (var i = 0; i < a.colors.length; i++) {
    if (!_sameAttachment(a.colors[i], b.colors[i])) return false;
  }
  return true;
}

bool _sameAttachment(Attachment? a, Attachment? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a.target != b.target ||
      a.mip != b.mip ||
      a.layer != b.layer ||
      a.srgb != b.srgb ||
      a.clearDepth != b.clearDepth ||
      a.clearStencil != b.clearStencil) {
    return false;
  }
  final x = a.clear, y = b.clear;
  if (x == null || y == null) return x == null && y == null;
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

/// The messages that referred to each kept pass by id, by slot, which
/// [_sweep] gives its draws as their last use before it drops what is
/// unused: a pass kept for many messages has its draws' ids looked up once.
final class _PassTouches {
  final _pass = <RenderPassPlan?>[];
  final _ids = <Int32List?>[];
  final _at = <int>[];

  /// Notes that message [w]._message refers to the kept pass [kept] at
  /// [at], whose draws are [draws].
  void touch(PlanWriter w, int at, RenderPassPlan kept, List<DrawPlan> draws) {
    while (_pass.length <= at) {
      _pass.add(null);
      _ids.add(null);
      _at.add(0);
    }
    if (!identical(_pass[at], kept)) {
      apply(w, at);
      _pass[at] = null;
      _ids[at] = null;
      // alloc: a pass kept for the first time in its slot
      final ids = Int32List(draws.length);
      for (var i = 0; i < draws.length; i++) {
        final k = w._ids[draws[i]];
        if (k == null) {
          // A draw without an id: this message's uses go now.
          for (var j = 0; j < draws.length; j++) {
            if (w._ids[draws[j]] case final k?) w._lastUse[k] = w._message;
          }
          return;
        }
        ids[i] = k;
      }
      _pass[at] = kept;
      _ids[at] = ids;
    }
    _at[at] = w._message;
  }

  /// Gives the draws of the pass at [at] its last message as their last use
  /// when they have none later.
  void apply(PlanWriter w, int at) {
    final ids = at < _ids.length ? _ids[at] : null;
    if (ids == null) return;
    final t = _at[at], lastUse = w._lastUse;
    for (var i = 0; i < ids.length; i++) {
      if (lastUse[ids[i]] < t) lastUse[ids[i]] = t;
    }
  }

  /// Forgets the pass at [at] after [apply].
  void forget(int at) {
    if (at >= _pass.length) return;
    _pass[at] = null;
    _ids[at] = null;
  }

  /// [apply] for every slot.
  void applyAll(PlanWriter w) {
    for (var at = 0; at < _ids.length; at++) {
      apply(w, at);
    }
  }
}
