part of 'store.dart';

void _workerMain(_WorkerStart a) => _Worker._start(a);

/// The store on a worker of a pool. It binds the slot of each job and
/// writes the rows of its chunks only during a job. Its change logs are the
/// worker's own areas of the pool's memory. Its queries scan versions.
final class _WorkerStore extends FrameStore {
  // alloc-cold: a worker's store is made once
  _WorkerStore._(
    Layout layout,
    bool checked,
    List<int> addresses,
    List<Track> tracks,
    Uint32List stamps,
  ) : super._with(layout, checked, Uint32List(layout.size >> chunkShift), [
        for (final a in addresses)
          _Slot(layout, a, empty: false, tracks: tracks),
        _Slot(layout, addresses.first, empty: true),
      ]) {
    _stampList = stamps;
  }

  @override
  bool get _logsReadable => false;

  @override
  void addComponent(int component, int id) => _structureOnWorker('add');

  @override
  void removeComponent(int component, int id) => _structureOnWorker('remove');

  @override
  void resizePool(int pool, int id, int records) =>
      _structureOnWorker('resizePool');

  /// Binds the slot of the job in [j] with the job's frame, the chunks of the
  /// stage, the rows of the worker's block at word [b] and the components
  /// that the stage writes.
  void _beginJob(Uint32List j, int b, Uint32List chunks, Uint32List writes) {
    final s = j[_Job.slot];
    final f = j[_Job.frame];
    _slots[s].frame = j[_Job.writable] != 0 ? f : -1;
    frame = f;
    prevFrame = j[_Job.prevFrame];
    highWater = j[_Job.highWater];
    live = j[_Job.live];
    archetypes = j[_Job.archetypes];
    structure = j[_Job.structure];
    _stampCount = 0;
    _bind(s);
    _stageChunks = chunks;
    _rowFrom = j[b + _Block.base];
    _rowTo = j[b + _Block.end];
    _stageWrites = writes;
  }

  /// Ends the job and unbinds the slot.
  void _endJob() {
    _stageChunks = null;
    _stageWrites = _noWrites;
    _slots[_bound].frame = -1;
    _bind(_empty);
  }
}

/// A worker isolate of a pool. It runs the range of chunks of each job that
/// the writer gives it and counts itself out.
final class _Worker {
  // alloc-cold: a worker starts once
  _Worker._(_WorkerStart a, this._store, this._systems, this._logTracks)
    : _index = a.index,
      _control = _ControlLayout(a.workers, _store.layout, a.logs.length),
      _spin = a.spin,
      _park = a.park,
      _reply = a.reply,
      _onThread = a.onThread,
      _sync = OsSync.os,
      _stage = List.filled(maxStageSystems, null),
      _sinces = Uint32List(maxStageSystems) {
    final l = _control, base = a.control;
    _words = _u32(base, l.size >> 2);
    _block = l.block(_index);
    _mutex = base + l.mutex(_index);
    _cond = base + l.cond(_index);
    _scratch = base + l.scratch(_index);
    _time = OsSync.timeAt(_scratch);
    _done = base + l.done;
    _list = _u32(base + l.chunkList, _store.layout.chunks);
    _chunks = _u32(base + l.stageChunks, _store.layout.chunks);
    _writes = _u32(base + 4 * _Job.writes, _store.layout.slots.maskWords);
    _errors = Pointer<Uint8>.fromAddress(
      base + l.errors + _index * _errorBytes,
    ).asTypedList(_errorBytes);
    _port = RawReceivePort(_onMessage, 'prismarine_ecs worker');
  }

  // alloc-cold: a worker starts once
  /// Attaches to the store, runs the setup and replies with the worker's
  /// port, or with the text of the error of its setup.
  static void _start(_WorkerStart a) {
    final _Worker w;
    try {
      w = _make(a);
    } on Object catch (e) {
      a.reply.send((a.index, '$e'));
      return;
    }
    a.reply.send((a.index, w._port.sendPort));
  }

  // alloc-cold: a worker starts once
  static _Worker _make(_WorkerStart a) {
    final layout = Layout(
      a.schema,
      a.capacity,
      a.pools,
      chunks: a.chunks,
      archetypes: a.archetypes,
      room: a.room,
    );
    final control = _ControlLayout(a.workers, layout, a.logs.length);
    final logTracks = <Track>[];
    final tracks = <Track>[];
    for (var c = 0; c < layout.slots.components; c++) {
      final x = a.logs.indexOf(c);
      if (x < 0) {
        tracks.add(Track._(c, Uint32List(0)));
        continue;
      }
      final t = Track._(
        c,
        _u32(
          a.control + control.logAreas + 4 * x * layout.capacity,
          layout.capacity,
        ),
      );
      tracks.add(t);
      logTracks.add(t);
    }
    final stamps = _u32(
      a.control + control.stamps + 4 * a.index * control.pages,
      control.pages,
    );
    final store = _WorkerStore._(
      layout,
      a.checked,
      a.addresses,
      tracks,
      stamps,
    );
    final systems = a.setup(store, a.context);
    if (systems.length != a.systems) {
      throw StateError(
        'The setup made ${systems.length} systems on the worker and '
        '${a.systems} on the store. It returns the same systems on each '
        'isolate.',
      );
    }
    for (final s in systems) {
      if (!identical(s.query.store, store)) {
        throw StateError('The system ${s.name} is of another store.');
      }
    }
    return _Worker._(a, store, List.unmodifiable(systems), logTracks);
  }

  final int _index;
  final _WorkerStore _store;
  final List<ChunkSystem> _systems;
  final List<Track> _logTracks;
  final _ControlLayout _control;
  final int _spin;
  final int _park;
  final SendPort _reply;
  final void Function()? _onThread;
  final OsSync _sync;

  /// The systems of the job and the frame of each one's last run.
  final List<ChunkSystem?> _stage;
  final Uint32List _sinces;
  late final Uint32List _words;
  late final int _block;
  late final int _mutex;
  late final int _cond;
  late final int _scratch;
  late final Int64List _time;
  late final int _done;
  late final Uint32List _list;
  late final Uint32List _chunks;
  late final Uint32List _writes;
  late final Uint8List _errors;
  late final RawReceivePort _port;
  final _watch = Stopwatch();

  /// The epoch of the last job.
  int _seen = 0;

  /// Runs the jobs that arrive while the worker waits in its loop or on its
  /// condition variable, after the writer woke it from its event loop.
  void _onMessage(Object? m) {
    _onThread?.call();
    final j = _words;
    _sync.lock(_mutex);
    j[_block + _Block.state] = _State.running;
    _sync.unlock(_mutex);
    while (_next()) {
      if (j[_Job.closing] != 0) {
        _exit();
        return;
      }
      _job();
    }
  }

  /// Waits for the next job. Returns false after `park`, with the worker
  /// marked idle in its event loop.
  bool _next() {
    final j = _words, at = _block + _Block.epoch, sync = _sync;
    final seen = _seen;
    final watch = _watch
      ..reset()
      ..start();
    var turns = 0;
    while (j[at] == seen) {
      sync.fence();
      if (++turns & 63 == 0 && watch.elapsedMicroseconds >= _spin) break;
    }
    sync.lock(_mutex);
    while (j[at] == seen) {
      final left = _park - watch.elapsedMicroseconds;
      if (left <= 0) {
        j[_block + _Block.state] = _State.idle;
        sync.unlock(_mutex);
        return false;
      }
      j[_block + _Block.state] = _State.waiting;
      sync.wait(_cond, _mutex, left, _scratch, _time);
      j[_block + _Block.state] = _State.running;
    }
    _seen = j[at];
    sync.unlock(_mutex);
    return true;
  }

  /// Runs the range of the job over the bound slot and counts the worker
  /// out.
  void _job() {
    final j = _words, b = _block, store = _store;
    final from = j[b + _Block.from], to = j[b + _Block.to];
    final fromRow = j[b + _Block.fromRow], toRow = j[b + _Block.toRow];
    final base = j[b + _Block.base];
    final n = j[_Job.systems];
    for (var i = 0; i < n; i++) {
      _stage[i] = _systems[j[_Job.indices + i]];
      _sinces[i] = j[_Job.sinces + i];
    }
    final tracks = _logTracks;
    for (var x = 0; x < tracks.length; x++) {
      tracks[x].length = base;
    }
    store._beginJob(j, b, _chunks, _writes);
    try {
      for (var i = 0; i < n; i++) {
        _stage[i]!.query._refresh();
      }
      _runRange(store, _stage, _sinces, n, _list, from, fromRow, to, toRow);
    } on Object catch (e, s) {
      _fail(e, s);
    }
    for (var x = 0; x < tracks.length; x++) {
      j[b + _Block.logs + x] = tracks[x].length - base;
    }
    j[b + _Block.stamps] = store._stampCount;
    store._endJob();
    final sync = _sync;
    sync.lock(_done);
    final pending = j[_Job.pending] - 1;
    j[_Job.pending] = pending;
    final waits = j[_Job.writerWaits];
    sync.unlock(_done);
    if (pending == 0 && waits != 0) sync.signal(_done + syncBytes);
  }

  // alloc-cold: the error of a job
  void _fail(Object e, StackTrace s) {
    final j = _words, b = _block;
    final text = utf8.encode('$e\n$s');
    final n = text.length < _errorBytes ? text.length : _errorBytes;
    _errors.setRange(0, n, text);
    j[b + _Block.errorLength] = n;
    j[b + _Block.failedSystem] = _store._system;
    j[b + _Block.failed] = 1;
  }

  // alloc-cold: the end of a worker
  /// Marks the worker exited and replies to the pool. The pool may free its
  /// memory after the reply.
  void _exit() {
    _sync.lock(_mutex);
    _words[_block + _Block.state] = _State.exited;
    _sync.unlock(_mutex);
    _port.close();
    _reply.send(_index);
  }
}

// alloc-cold: the error of a structural change on a worker
Never _structureOnWorker(String what) => throw StateError(
  'A system on a worker called $what. A worker makes no structural change.',
);
