import 'dart:collection';
import 'dart:typed_data';

import 'package:prismarine_kept/prismarine_kept.dart';

import 'frame_plan.dart';

/// The bytes of the frame roles of one frame by the role's block, kept as
/// rows by role id ([FrameRole.id]). A row belongs to the frame that last
/// gave it, and [begin] starts a frame without clearing the rows. A key
/// that is not a role's block is kept apart, and the frame then has no
/// [RoleDelta].
final class RoleMap extends MapBase<Uint8List, Uint8List> {
  /// The frame that the map gives, or -1 before the first.
  int get frame => _frame;
  int _frame = -1;

  /// The bytes of each row. A row whose [_given] is not [_stamp] holds
  /// bytes of an earlier frame.
  var _bytes = List<Uint8List?>.filled(256, null);

  /// The stamp of the frame that last gave each row.
  var _given = Int32List(256);

  /// The stamp of the frame in which each row went into [_ids].
  var _listed = Int32List(256);

  /// This frame's stamp, its frame plus 1. A stamp of 0 is no frame.
  int _stamp = 0;

  /// The rows given this frame, in the order first given. A row removed in
  /// the frame stays here with another stamp in [_given].
  final _ids = KeptList<int>();
  int _count = 0;

  /// The keys that are not a role's block.
  final _other = KeptMap<Uint8List, Uint8List>.identity();

  /// Starts [frame] with no roles given.
  void begin(int frame) {
    _frame = frame;
    _stamp = frame + 1;
    _ids.clear();
    _count = 0;
    _other.clear();
  }

  /// Gives [role] the bytes [bytes] in this frame.
  void give(FrameRole role, Uint8List bytes) {
    final id = role.id;
    if (id >= _given.length) _grow(id);
    _bytes[id] = bytes;
    if (_given[id] == _stamp) return;
    _given[id] = _stamp;
    _count++;
    if (_listed[id] != _stamp) {
      _listed[id] = _stamp;
      _ids.add(id);
    }
  }

  // alloc-cold: a role past the rows made so far
  void _grow(int id) {
    var n = _given.length * 2;
    while (n <= id) {
      n *= 2;
    }
    _bytes = List<Uint8List?>.filled(n, null)
      ..setRange(0, _bytes.length, _bytes);
    _given = Int32List(n)..setRange(0, _given.length, _given);
    _listed = Int32List(n)..setRange(0, _listed.length, _listed);
  }

  /// Whether the row [id] is given in this frame.
  @pragma('vm:prefer-inline')
  bool has(int id) => id < _given.length && _given[id] == _stamp;

  /// The bytes of the row [id] in this frame. The row must be given.
  @pragma('vm:prefer-inline')
  Uint8List bytesOf(int id) => _bytes[id]!;

  /// The number of roles given in this frame, without the other keys.
  int get roleCount => _count;

  /// Whether a key that is not a role's block was given in this frame.
  bool get hasOther => _other.isNotEmpty;

  @override
  Uint8List? operator [](Object? key) {
    if (key is! Uint8List) return null;
    final role = FrameRole.of(key);
    if (role == null) return _other[key];
    final id = role.id;
    return has(id) ? _bytes[id] : null;
  }

  @override
  void operator []=(Uint8List key, Uint8List value) {
    final role = FrameRole.of(key);
    if (role == null) {
      _other[key] = value;
    } else {
      give(role, value);
    }
  }

  @override
  bool containsKey(Object? key) => this[key] != null;

  @override
  int get length => _count + _other.length;

  @override
  bool get isEmpty => length == 0;

  @override
  bool get isNotEmpty => length != 0;

  @override
  Uint8List? remove(Object? key) {
    if (key is! Uint8List) return null;
    final role = FrameRole.of(key);
    if (role == null) return _other.remove(key);
    final id = role.id;
    if (!has(id)) return null;
    _given[id] = 0;
    _count--;
    return _bytes[id];
  }

  /// Removes the row [id] from this frame.
  void drop(int id) {
    if (!has(id)) return;
    _given[id] = 0;
    _count--;
  }

  @override
  void clear() {
    final ids = _ids;
    for (var i = 0; i < ids.length; i++) {
      _given[ids[i]] = _listed[ids[i]] = 0;
    }
    begin(_frame);
  }

  /// Calls [f] with each role's block and bytes in the order first given,
  /// then with the other keys.
  @override
  void forEach(void Function(Uint8List key, Uint8List value) f) {
    final ids = _ids;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (_given[id] == _stamp) f(FrameRole.byId(id).block, _bytes[id]!);
    }
    if (_other.isNotEmpty) _other.forEach(f);
  }

  // alloc-cold: a walk of the keys, for checks and tools
  @override
  Iterable<Uint8List> get keys => [
    for (var i = 0; i < _ids.length; i++)
      if (_given[_ids[i]] == _stamp) FrameRole.byId(_ids[i]).block,
    ..._other.keys,
  ];

  /// Lists in [into] the roles of this frame whose bytes may differ from
  /// those that [last], the map of the frame before, gave: a role that
  /// [last] did not give, bytes of another object or bytes not in
  /// [steady]. The roles that [last] gave and this frame does not are the
  /// roles that left. Marks [into] whole when [last] is not the frame
  /// before or either frame has other keys.
  void changesSince(
    RoleMap last,
    Set<Uint8List> steady,
    RoleDelta into,
    Int32List versions,
  ) {
    into
      ..changed.clear()
      ..gone.clear()
      ..frame = _frame
      ..roles = this
      ..whole = last._frame != _frame - 1 || hasOther || last.hasOther;
    if (into.whole) return;
    final ids = _ids, given = _given, bytes = _bytes;
    final lastStamp = last._stamp, lastGiven = last._given;
    final lastBytes = last._bytes;
    var both = 0;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (given[id] != _stamp) continue;
      final b = bytes[id]!;
      final had = id < lastGiven.length && lastGiven[id] == lastStamp;
      if (had) {
        both++;
        if (identical(lastBytes[id], b) && steady.contains(b)) continue;
      }
      versions[id] = _frame;
      into.changed.add(id);
    }
    if (both == last._count) return;
    final lastIds = last._ids;
    for (var i = 0; i < lastIds.length; i++) {
      final id = lastIds[i];
      if (lastGiven[id] == lastStamp && !has(id)) {
        versions[id] = _frame;
        into.gone.add(id);
      }
    }
  }
}

/// The roles of a frame's [RoleMap] that changed since the builder's frame
/// before, by role id. A plan codec sends these alone when its reader holds
/// the roles of the frame before.
final class RoleDelta {
  /// The builder's frame ([FramePlan.steadyFrame]).
  int frame = -1;

  /// The roles of the frame.
  RoleMap? roles;

  /// Whether the delta lists no changes and the codec sends every role of
  /// [roles] instead.
  bool whole = true;

  /// The roles given this frame whose bytes may differ from the frame
  /// before's.
  final changed = KeptList<int>();

  /// The roles that the frame before gave and this frame does not.
  final gone = KeptList<int>();
}
