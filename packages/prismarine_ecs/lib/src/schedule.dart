import 'dart:typed_data';

import 'store.dart';

/// A unit of work over the tables of a store. A system makes its queries once
/// and runs them each frame. A system on a reader only reads.
abstract base class System {
  System(this.name);

  final String name;

  /// The frame of the system's last run, 0 before the first.
  int lastRun = 0;

  /// Runs the system over the bound slot of its store. [since] is the frame of
  /// its last run, for queries of changes.
  void run(int since);
}

/// Systems that run in a fixed order over the bound slot of one store, each
/// with its time.
final class Schedule {
  Schedule(this.store, List<System> systems)
    : systems = List.of(systems, growable: false),
      micros = Int64List(systems.length);

  final FrameStore store;
  final List<System> systems;

  /// The time of each system's last run, in microseconds.
  final Int64List micros;

  final _watch = Stopwatch();

  /// Runs every system in order. Throws a [StateError] while the store holds
  /// no slot.
  void run() {
    if (store.slot < 0) _unbound();
    final frame = store.frame;
    for (var i = 0; i < systems.length; i++) {
      final s = systems[i];
      _watch
        ..reset()
        ..start();
      s.run(s.lastRun);
      micros[i] = _watch.elapsedMicroseconds;
      s.lastRun = frame;
    }
    _watch.stop();
  }
}

// alloc-cold: the error of a schedule without a slot
Never _unbound() => throw StateError(
  'The schedule ran while its store holds no slot. '
  'Run it between begin and publish, or while a reader holds a slot.',
);
