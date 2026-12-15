part of 'store.dart';

/// The presence bits, the versions and the change log of one component in one
/// slot. A version is the frame of an entity's last change of the component.
/// The log holds each id changed in the slot's frame once.
final class Track {
  Track._(this.component, this.presence, this.versions, this.log);

  final int component;
  final Uint32List presence;
  final Uint32List versions;
  final Uint32List log;

  /// The frame that the writer writes into the slot, or -1 where the slot is
  /// read only.
  int frame = -1;

  /// The number of ids in [log].
  int length = 0;

  bool _sorted = true;
  int _last = -1;

  void _reset(int frame) {
    this.frame = frame;
    length = 0;
    _sorted = true;
    _last = -1;
  }

  /// Sets the version of [id] to [frame] and adds [id] to the log. Throws a
  /// [StateError] where the slot is read only.
  @pragma('vm:never-inline')
  void mark(int id) {
    if (frame < 0) _readOnly(component, id);
    versions[id] = frame;
    log[length++] = id;
    if (id < _last) _sorted = false;
    _last = id;
  }

  /// Puts the log in ascending order. The ids of the log are below
  /// [highWater].
  void sort(int highWater) {
    if (_sorted) return;
    var n = 0;
    for (var id = 0; id < highWater; id++) {
      if (versions[id] == frame) log[n++] = id;
    }
    length = n;
    _sorted = true;
    _last = n > 0 ? log[n - 1] : -1;
  }
}
