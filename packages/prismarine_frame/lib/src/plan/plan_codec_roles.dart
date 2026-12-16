part of 'plan_codec.dart';

/// The bytes of the frame roles as the writer sends them.
extension _RoleWrites on PlanWriter {
  /// Writes the bytes [b] of [role] for this frame. It writes the bytes last
  /// sent for the role again when [b] holds the same bytes. The role of the
  /// reader then keeps its bytes object. Otherwise it writes [b] as a block.
  void _roleBytes(Uint8List role, Uint8List b) {
    if (store case final st? when b.isNotEmpty) {
      _roleNative(st, role, b);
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
        return;
      }
    }
    _block(b);
    if (_ids[b] case final id?) _roleSent[role] = id;
  }

  /// Writes the bytes [b] of [role] into [st], as [_roleBytes] does. The
  /// bytes last sent for the role or for this object go by id. Otherwise a
  /// copy goes into [st]. The old copy of an object changed in place is
  /// dropped.
  void _roleNative(PlanBlockStore st, Uint8List role, Uint8List b) {
    final known = _roleIds[b];
    if (known != null &&
        known < _objects.length &&
        _objects[known] != null &&
        _steadySince(known, b)) {
      _int(tagRef);
      _int(known);
      _lastUse[known] = _message;
      _check(known);
      return;
    }
    if (_rewritten.contains(b)) {
      _rewrittenNative(st, role, b, known);
      return;
    }
    // Bytes that another role of this message carried are not hashed again.
    if (known != null && _checked[known] == _message) {
      _int(tagRef);
      _int(known);
      _lastUse[known] = _message;
      return;
    }
    final h = _hash(b);
    int? same;
    if (known != null) {
      if (_sentLength[known] == b.length && _sent[known] == h) {
        same = known;
      } else {
        _drop(known);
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
  }

  /// Writes the bytes [b] of [role], marked rewritten, into [st] without
  /// hashing them, as [_roleNative] does for bytes that changed. Bytes of an
  /// object already written in this message go by id.
  void _rewrittenNative(
    PlanBlockStore st,
    Uint8List role,
    Uint8List b,
    int? known,
  ) {
    if (known != null) {
      if (_checked[known] == _message) {
        _int(tagRef);
        _int(known);
        _lastUse[known] = _message;
        return;
      }
      _drop(known);
    }
    final address = st.put(b);
    _int(tagNative);
    _int(address);
    _int(b.length);
    final id = _newId(b, 0, b.length + PlanWriter._unhashed);
    _roleIds[b] = id;
    _native[id] = address;
    _roleSent[role] = id;
  }
}
