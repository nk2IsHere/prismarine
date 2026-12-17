part of 'plan_codec.dart';

/// The bytes of the frame roles as the writer sends them.
extension _RoleWrites on PlanWriter {
  /// Writes the roles of [p]. With a store and a [FramePlan.roleDelta] of
  /// the frame after the last plan written, only the roles of the delta
  /// cross, and a role that left goes without bytes. The reader keeps the
  /// other roles from the last message. Otherwise every role crosses.
  void _roles(FramePlan p) {
    final d = p.roleDelta, roles = d?.roles;
    if (store != null &&
        d != null &&
        roles != null &&
        !d.whole &&
        _follows &&
        !_rolesStale &&
        d.frame == p.steadyFrame) {
      _int(0);
      final changed = d.changed, gone = d.gone;
      _int(changed.length + gone.length);
      for (var i = 0; i < changed.length; i++) {
        final id = changed[i];
        _roleRow(FrameRole.byId(id), roles.bytesOf(id));
      }
      for (var i = 0; i < gone.length; i++) {
        _roleGone(gone[i]);
      }
      _checkSharedDrops();
      return;
    }
    _int(1);
    _rolesStale = false;
    _releaseHeld();
    _int(p.frameBlocks.length);
    p.frameBlocks.forEach(_roleOne_);
    _checkSharedDrops();
  }

  /// Makes the next plan send every role when a role that this message did
  /// not send still holds bytes that another role's change dropped.
  void _checkSharedDrops() {
    final ids = _sharedDrops;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (_pins[id] > 0) {
        _pins[id] = 0;
        _rolesStale = true;
      }
    }
    ids.clear();
  }

  /// Writes [role] and its [bytes] for this frame. With a store the ids
  /// that the reader then holds for the role are held from the sweeps.
  void _roleRow(FrameRole role, Uint8List bytes) {
    final id = role.id;
    while (_slotsById.length <= id) {
      _slotsById.add(null);
    }
    // alloc: a role's first message
    final slot = _slotsById[id] ??= _RoleSlot();
    _roleKey(role.block, slot);
    _roleBytes(role.block, bytes, slot);
    if (store == null) return;
    _hold(slot, slot.keyId, true);
    _hold(slot, slot.bytesId, false);
  }

  /// Holds [id] for the key or bytes of [slot] in place of the id held
  /// before.
  void _hold(_RoleSlot slot, int id, bool key) {
    final had = key ? slot.heldKey : slot.heldBytes;
    if (had == id) return;
    _unpin(had);
    if (id >= 0) _pins[id]++;
    if (key) {
      slot.heldKey = id;
    } else {
      slot.heldBytes = id;
    }
  }

  void _unpin(int id) {
    if (id < 0 || _pins[id] == 0) return;
    if (--_pins[id] == 0) _lastUse[id] = _message;
  }

  /// Writes that the role [id] left the frame: its block and no bytes.
  void _roleGone(int id) {
    final slot = _slotsById[id]!;
    _knownId(slot.keyId);
    _int(tagNull);
    _unpin(slot.heldKey);
    _unpin(slot.heldBytes);
    slot.heldKey = slot.heldBytes = -1;
  }

  // alloc-cold: a plan that sends every role
  /// Lets go of the ids of every role that the reader holds, before a plan
  /// that sends every role.
  void _releaseHeld() {
    for (var i = 0; i < _slotsById.length; i++) {
      final slot = _slotsById[i];
      if (slot == null) continue;
      _unpin(slot.heldKey);
      _unpin(slot.heldBytes);
      slot.heldKey = slot.heldBytes = -1;
    }
  }

  /// Drops [id], the bytes of a role that changed. The id is let go by
  /// [slot] first. Another role that the reader holds with [id] makes the
  /// next plan send every role.
  void _dropRoleBytes(int id, _RoleSlot slot) {
    if (slot.heldBytes == id) {
      _unpin(id);
      slot.heldBytes = -1;
    }
    // A role sent later in this message lets go of the id. The check after
    // the roles finds the others.
    final pins = _pins[id];
    if (pins > 0) {
      _sharedDrops.add(id);
      _pins[id] = 0;
    }
    _drop(id);
    _pins[id] = pins;
  }

  /// Writes the bytes [b] of [role] for this frame. It writes the bytes last
  /// sent for the role again when [b] holds the same bytes. The role of the
  /// reader then keeps its bytes object. Otherwise it writes [b] as a block.
  void _roleBytes(Uint8List role, Uint8List b, _RoleSlot slot) {
    if (store case final st? when b.isNotEmpty) {
      _roleNative(st, role, b, slot);
      return;
    }
    if (!_ids.containsKey(b)) {
      final id = _roleSent[role];
      if (id != null &&
          id < _objects.length &&
          _objects[id] != null &&
          _sentLength[id] == b.length &&
          _sent[id] == _hash(b)) {
        _int(tagRef);
        _int(id);
        _lastUse[id] = _message;
        _check(id);
        _name(id);
        slot.bytesId = id;
        return;
      }
    }
    _block(b);
    final id = _ids[b];
    if (id != null) _roleSent[role] = id;
    slot.bytesId = id ?? -1;
  }

  /// Writes the bytes [b] of [role] into [st], as [_roleBytes] does. The
  /// bytes last sent for the role or for this object go by id. Otherwise a
  /// copy goes into [st]. The old copy of an object changed in place is
  /// dropped.
  void _roleNative(
    PlanBlockStore st,
    Uint8List role,
    Uint8List b,
    _RoleSlot slot,
  ) {
    // The slot's id is the id of [b] while the table holds [b] there with
    // its bytes in the store, which is the id that [_roleIds] holds.
    final s = slot.bytesId;
    final known = s >= 0 && identical(_objects[s], b) && _native[s] != 0
        ? s
        : _roleIds[b];
    if (known != null &&
        known < _objects.length &&
        _objects[known] != null &&
        _steadySince(known, b)) {
      _int(tagRef);
      _int(known);
      _lastUse[known] = _message;
      _check(known);
      slot.bytesId = known;
      return;
    }
    if (_rewritten.contains(b)) {
      slot.bytesId = _rewrittenNative(st, role, b, known, slot);
      return;
    }
    // Bytes that another role of this message carried are not hashed again.
    if (known != null && _checked[known] == _message) {
      _int(tagRef);
      _int(known);
      _lastUse[known] = _message;
      slot.bytesId = known;
      return;
    }
    final h = _hash(b);
    int? same;
    if (known != null) {
      if (_sentLength[known] == b.length && _sent[known] == h) {
        same = known;
      } else {
        _dropRoleBytes(known, slot);
      }
    } else if (_roleSent[role] case final id?
        when id < _objects.length &&
            _objects[id] != null &&
            _sentLength[id] == b.length &&
            _sent[id] == h) {
      same = id;
    }
    if (same != null) {
      _int(tagRef);
      _int(same);
      _lastUse[same] = _message;
      _check(same);
      slot.bytesId = same;
      return;
    }
    final address = st.put(b);
    _int(tagNative);
    _int(address);
    _int(b.length);
    final id = _newId(b, h, b.length);
    _roleIds[b] = id;
    _native[id] = address;
    _roleSent[role] = id;
    slot.bytesId = id;
  }

  /// Writes the bytes [b] of [role], marked rewritten, into [st] without
  /// hashing them, as [_roleNative] does for bytes that changed. Bytes of an
  /// object already written in this message go by id. Returns the id of [b].
  int _rewrittenNative(
    PlanBlockStore st,
    Uint8List role,
    Uint8List b,
    int? known,
    _RoleSlot slot,
  ) {
    if (known != null) {
      if (_checked[known] == _message) {
        _int(tagRef);
        _int(known);
        _lastUse[known] = _message;
        return known;
      }
      _dropRoleBytes(known, slot);
    }
    final address = st.put(b);
    _int(tagNative);
    _int(address);
    _int(b.length);
    final id = _newId(b, 0, b.length + PlanWriter._unhashed);
    _roleIds[b] = id;
    _native[id] = address;
    _roleSent[role] = id;
    return id;
  }
}
