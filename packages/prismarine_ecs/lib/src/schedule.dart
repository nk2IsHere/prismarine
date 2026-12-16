part of 'store.dart';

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
/// with its time. The schedule groups its systems into stages. A plain
/// [System] is a stage of its own. Chunk systems in a row share a stage
/// unless one reads of other entities a component that the stage writes,
/// writes a component that the stage writes or reads of other entities, or
/// filters by a component that the stage writes. A chunk system that reads
/// of other entities a component that it writes is a stage of its own that
/// runs on this isolate alone. With a [pool], the other stages of chunk
/// systems run on its workers and on this isolate at once.
final class Schedule {
  // alloc-cold: a schedule is made once
  Schedule(this.store, List<System> systems, {this.pool})
    : systems = List.of(systems, growable: false),
      micros = Int64List(systems.length) {
    final p = pool;
    if (p != null && !identical(p.store, store)) {
      throw ArgumentError('The pool of the schedule is of another store.');
    }
    final first = <int>[];
    final stages = <_Stage?>[];
    final open = <ChunkSystem>[];
    var openAt = 0;
    void close() {
      if (open.isEmpty) return;
      first.add(openAt);
      stages.add(_Stage(store, List.of(open), serial: false, pool: p));
      open.clear();
    }

    for (var i = 0; i < this.systems.length; i++) {
      final s = this.systems[i];
      if (s is! ChunkSystem) {
        close();
        first.add(i);
        stages.add(null);
        continue;
      }
      if (!identical(s.query.store, store)) {
        throw ArgumentError('The system ${s.name} is of another store.');
      }
      if (_overlaps(s.readsOthers, s.writes)) {
        close();
        first.add(i);
        stages.add(_Stage(store, [s], serial: true, pool: p));
        continue;
      }
      final changed = s.query.changed?.component;
      if (open.isNotEmpty &&
          (open.length == maxStageSystems ||
              open.any(
                (o) =>
                    _overlaps(s.readsOthers, o.writes) ||
                    _overlaps(s.writes, o.readsOthers) ||
                    _overlaps(s.writes, o.writes) ||
                    (changed != null &&
                        (o.writes[changed >> 5] >> (changed & 31)) & 1 != 0),
              ))) {
        close();
      }
      if (open.isEmpty) openAt = i;
      open.add(s);
    }
    close();
    first.add(this.systems.length);
    _first = Int32List.fromList(first);
    _stages = List.unmodifiable(stages);
    stageMicros = Int64List(stages.length);
  }

  final FrameStore store;

  /// The workers that run the stages of chunk systems, or null.
  final WorkerPool? pool;
  final List<System> systems;

  /// The time of each system's last run, in microseconds. A system of a
  /// stage of chunk systems has the time of its whole stage.
  final Int64List micros;

  /// The time of each stage's last run, in microseconds.
  late final Int64List stageMicros;

  /// The first system of each stage, then the count of systems.
  late final Int32List _first;

  /// The stage of chunk systems of each stage, null for a plain system.
  late final List<_Stage?> _stages;

  final _watch = Stopwatch();

  int get stageCount => _stages.length;

  /// Returns the stage of system [i].
  int stageOf(int i) {
    var s = 0;
    while (_first[s + 1] <= i) {
      s++;
    }
    return s;
  }

  /// Returns true when stage [s] runs on the workers of the pool.
  bool runsOnWorkers(int s) {
    final st = _stages[s];
    return st != null && !st.serial && pool != null && pool!.workers > 0;
  }

  /// Runs every stage in order. Throws a [StateError] while the store holds
  /// no slot. Throws the error of a system that failed on a worker.
  void run() {
    if (store.slot < 0) _unbound();
    final frame = store.frame;
    for (var i = 0; i < _stages.length; i++) {
      _watch
        ..reset()
        ..start();
      final st = _stages[i];
      final a = _first[i], b = _first[i + 1];
      if (st == null) {
        final s = systems[a];
        s.run(s.lastRun);
        s.lastRun = frame;
      } else {
        final ss = st.systems;
        for (var j = 0; j < ss.length; j++) {
          st.sinces[j] = ss[j].lastRun;
        }
        st.run(pool);
        for (var j = 0; j < ss.length; j++) {
          ss[j].lastRun = frame;
        }
      }
      final t = _watch.elapsedMicroseconds;
      stageMicros[i] = t;
      for (var j = a; j < b; j++) {
        micros[j] = t;
      }
    }
    _watch.stop();
  }
}

/// Returns true when the masks [a] and [b] share a component.
bool _overlaps(Uint32List a, Uint32List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] & b[i] != 0) return true;
  }
  return false;
}

// alloc-cold: the error of a schedule without a slot
Never _unbound() => throw StateError(
  'The schedule ran while its store holds no slot. '
  'Run it between begin and publish, or while a reader holds a slot.',
);
