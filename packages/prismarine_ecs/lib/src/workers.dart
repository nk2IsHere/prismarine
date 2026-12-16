part of 'store.dart';

/// Makes the chunk systems of a pool over [store] on one isolate. A pool
/// calls it on its store's isolate and on each worker with the pool's
/// [context]. It returns the same systems in the same order each time.
typedef PoolSetup =
    List<ChunkSystem> Function(FrameStore store, Object? context);

/// Worker isolates that run the stages of chunk systems over the bound slot
/// of a store, together with the store's own isolate. A [Schedule] with the
/// pool splits the chunks of a stage into one range for its isolate and one
/// for each worker. Each isolate writes only the rows of its chunks. The
/// change logs of the workers join the slot's logs in worker order after
/// the stage. Over a reader the systems only read.
///
/// A worker that finished a stage waits for the next one in a loop for
/// `spin`, then on a condition variable of the OS for up to `park` and then
/// in its event loop.
final class WorkerPool {
  // alloc-cold: a pool starts once
  WorkerPool._(
    this.store,
    this.workers,
    this.systems,
    this._logs,
    this._spin,
    this._park,
    this._timeout,
  ) : _layout = _ControlLayout(workers, store.layout, _logs.length),
      _bounds = Int32List(workers + 2),
      _ports = List.filled(workers, null),
      _sync = OsSync.os {
    final l = _layout;
    _raw = calloc<Uint8>(l.size + 128);
    _base = (_raw.address + 127) & ~127;
    _words = _u32(_base, l.size >> 2);
    _chunkList = _u32(_base + l.chunkList, store.layout.chunks);
    _owners = Pointer<Uint8>.fromAddress(
      _base + l.owners,
    ).asTypedList(store.layout.chunks);
    _writes = _u32(_base + 4 * _Job.writes, store.layout.slots.maskWords);
    _logAreas = [
      for (var x = 0; x < _logs.length; x++)
        _u32(
          _base + l.logAreas + 4 * x * store.layout.capacity,
          store.layout.capacity,
        ),
    ];
    _stampLists = [
      for (var w = 0; w < workers; w++)
        _u32(_base + l.stamps + 4 * w * l.pages, l.pages),
    ];
    _sync.init(_base + l.done, _base + l.done + syncBytes, _scratch);
    _time = OsSync.timeAt(_scratch);
    for (var w = 0; w < workers; w++) {
      _sync.init(_base + l.mutex(w), _base + l.cond(w), _base + l.scratch(w));
      _words[l.block(w) + _Block.state] = _State.idle;
    }
    _port = RawReceivePort(_onPort, 'prismarine_ecs pool')
      ..keepIsolateAlive = false;
  }

  // alloc-cold: a pool starts once
  /// Starts [workers] worker isolates over [store], a writer or a reader.
  /// Calls [setup] with [store] here and with a worker's own store on each
  /// worker. The systems that it returns here are [systems]. [setup] is a
  /// top-level or static function and [context] a value that isolates can
  /// send, such as the descriptors of asset tables. A worker waits for the
  /// next stage in a loop for [spin] and on a condition variable for up to
  /// [park]. A stage fails when a worker does not reply within [timeout].
  /// [onThread] runs on a worker's thread each time the worker leaves its
  /// event loop, such as to give the thread the frame role. Throws a
  /// [StateError] when a worker fails in its setup.
  static Future<WorkerPool> spawn(
    FrameStore store, {
    required int workers,
    required PoolSetup setup,
    Object? context,
    void Function()? onThread,
    Duration spin = const Duration(microseconds: 50),
    Duration park = const Duration(milliseconds: 100),
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (workers < 0 || workers > 64) {
      throw ArgumentError.value(workers, 'workers', 'not in 0 to 64');
    }
    if (store is _WorkerStore) {
      throw ArgumentError('A worker of a pool cannot start a pool.');
    }
    final systems = List<ChunkSystem>.unmodifiable(setup(store, context));
    for (final s in systems) {
      if (!identical(s.query.store, store)) {
        throw ArgumentError('The system ${s.name} is of another store.');
      }
    }
    final logs = <int>[
      for (var c = 0; c < store.layout.slots.components; c++)
        if (systems.any((s) => (s.writes[c >> 5] >> (c & 31)) & 1 != 0)) c,
    ];
    final pool = WorkerPool._(
      store,
      workers,
      systems,
      Int32List.fromList(logs),
      spin.inMicroseconds,
      park.inMicroseconds,
      timeout,
    );
    await pool._start(setup, context, onThread);
    store._workerPools.add(pool);
    return pool;
  }

  final FrameStore store;
  final int workers;

  /// The systems that [PoolSetup] made on the store's isolate, in its order.
  final List<ChunkSystem> systems;

  /// The stages that ran on the workers.
  int stages = 0;

  final _ControlLayout _layout;

  /// The components with a log on the workers, in ascending order.
  final Int32List _logs;
  final int _spin;
  final int _park;
  final Duration _timeout;
  final OsSync _sync;

  late final Pointer<Uint8> _raw;
  late final int _base;
  late final Uint32List _words;
  late final Uint32List _chunkList;
  late final Uint8List _owners;
  late final Uint32List _writes;
  late final List<Uint32List> _logAreas;
  late final List<Uint32List> _stampLists;
  late final RawReceivePort _port;

  /// The first chunk list index of each share of a stage, then its end.
  final Int32List _bounds;
  final List<SendPort?> _ports;
  final _watch = Stopwatch();

  int _replies = 0;
  int _started = 0;
  int _exited = 0;
  Completer<void>? _starting;
  Completer<void>? _closing;
  String? _startError;
  bool _closed = false;
  bool _running = false;
  bool _timedOut = false;

  bool get isClosed => _closed;

  int get _scratch => _base + _layout.done + 2 * syncBytes;

  /// The view of the scratch of the writer's waits.
  late final Int64List _time;

  // alloc-cold: a pool starts once
  Future<void> _start(
    PoolSetup setup,
    Object? context,
    void Function()? onThread,
  ) async {
    final c = _starting = Completer<void>();
    final l = store.layout;
    final addresses = [
      for (var s = 0; s < store.slots; s++) store._slots[s].address,
    ];
    _port.keepIsolateAlive = true;
    try {
      for (var w = 0; w < workers; w++) {
        await Isolate.spawn(
          _workerMain,
          _WorkerStart(
            w,
            _base,
            workers,
            l.schema,
            l.capacity,
            l.pools,
            l.chunks,
            l.archetypes,
            addresses,
            store.checked,
            List.of(_logs),
            systems.length,
            _spin,
            _park,
            setup,
            context,
            onThread,
            _port.sendPort,
          ),
          debugName: 'prismarine_ecs worker $w',
        );
      }
      if (workers == 0) c.complete();
      await c.future.timeout(_timeout);
    } on Object catch (e) {
      await _shutdown();
      if (e is TimeoutException) {
        throw StateError(
          'The workers of the pool did not start within $_timeout.',
        );
      }
      rethrow;
    } finally {
      if (!_closed) _port.keepIsolateAlive = false;
    }
  }

  void _onPort(Object? m) {
    if (m is int) {
      if (++_exited == _started && _closing != null) _free();
      return;
    }
    _replies++;
    if (m case (final int w, final SendPort p)) {
      _ports[w] = p;
      _started++;
    } else if (m case (final int w, final String text)) {
      // alloc: the error of a worker's setup
      _startError ??= 'Worker $w of the pool failed in its setup. $text';
    }
    if (_replies < workers) return;
    final c = _starting;
    if (c == null || c.isCompleted) return;
    final error = _startError;
    error == null ? c.complete() : c.completeError(StateError(error));
  }

  /// Runs [st] over the first [n] chunks of [list], with [rows] before each.
  void _run(_Stage st, Uint32List list, Uint32List rows, int n) {
    if (_closed || _running) _refused();
    final s = store, j = _words, l = _layout;
    final total = rows[n];
    final parts = n < workers + 1 ? n : workers + 1;
    final b = _bounds;
    b[0] = 0;
    var i = 0;
    for (var p = 1; p < parts; p++) {
      final target = total * p ~/ parts;
      while (i < n && rows[i] < target) {
        i++;
      }
      final lo = b[p - 1] + 1, hi = n - parts + p;
      i = i < lo ? lo : (i > hi ? hi : i);
      b[p] = i;
    }
    b[parts] = n;
    final owners = _owners;
    for (var p = 0; p < parts; p++) {
      for (var x = b[p]; x < b[p + 1]; x++) {
        owners[list[x]] = p + 1;
      }
    }
    final writable = s is FrameWriter;
    j[_Job.slot] = s._bound;
    j[_Job.frame] = s.frame;
    j[_Job.writable] = writable ? 1 : 0;
    j[_Job.prevFrame] = s.prevFrame;
    j[_Job.highWater] = s.highWater;
    j[_Job.live] = s.live;
    j[_Job.archetypes] = s.archetypes;
    j[_Job.structure] = s.structure;
    final ns = st.systems.length;
    j[_Job.systems] = ns;
    for (var x = 0; x < ns; x++) {
      j[_Job.indices + x] = st.indices[x];
      j[_Job.sinces + x] = st.sinces[x];
    }
    final wm = _writes;
    for (var x = 0; x < wm.length; x++) {
      wm[x] = st.writes[x];
    }
    j[_Job.pending] = parts - 1;
    for (var w = 0; w < parts - 1; w++) {
      final bw = l.block(w);
      j[bw + _Block.from] = b[w + 1];
      j[bw + _Block.to] = b[w + 2];
      j[bw + _Block.base] = rows[b[w + 1]];
      j[bw + _Block.failed] = 0;
    }
    _running = true;
    for (var w = 0; w < parts - 1; w++) {
      _wake(w);
    }
    s
      .._stageOwners = owners
      .._share = 1
      .._stageWrites = st.writes;
    Object? error;
    StackTrace? trace;
    try {
      _runRange(s, st.systems, st.sinces, ns, list, 0, b[1]);
    } on Object catch (e, t) {
      error = e;
      trace = t;
    }
    final replied = _await();
    for (var x = 0; x < n; x++) {
      owners[list[x]] = 0;
    }
    s
      .._stageOwners = null
      .._stageWrites = _noWrites;
    _running = false;
    if (!replied) _noReply();
    if (writable) _join(st, parts);
    stages++;
    if (error != null) _rethrow(error, trace!);
    for (var w = 0; w < parts - 1; w++) {
      if (j[l.block(w) + _Block.failed] != 0) _workerFailed(w, st);
    }
  }

  /// Gives worker [w] the job. The unlock of its mutex orders the job's
  /// words before the worker's reads.
  void _wake(int w) {
    final j = _words, bw = _layout.block(w), sync = _sync;
    final m = _base + _layout.mutex(w);
    sync.lock(m);
    final e = j[bw + _Block.epoch] + 1;
    j[bw + _Block.epoch] = e;
    final state = j[bw + _Block.state];
    if (state == _State.idle) j[bw + _Block.state] = _State.woken;
    sync.unlock(m);
    if (state == _State.waiting) {
      sync.signal(_base + _layout.cond(w));
    } else if (state == _State.idle) {
      // alloc: a port message, an int that is sent without a Dart object
      _ports[w]!.send(e);
    }
  }

  /// Waits until every worker of the stage has counted itself out. Returns
  /// false after the timeout.
  bool _await() {
    final j = _words, sync = _sync;
    final watch = _watch
      ..reset()
      ..start();
    var turns = 0;
    while (j[_Job.pending] != 0) {
      sync.fence();
      if (++turns & 63 == 0 && watch.elapsedMicroseconds >= _spin) break;
    }
    final m = _base + _layout.done, c = m + syncBytes;
    final limit = _timeout.inMicroseconds;
    sync.lock(m);
    while (j[_Job.pending] != 0) {
      final left = limit - watch.elapsedMicroseconds;
      if (left <= 0) {
        sync.unlock(m);
        return false;
      }
      j[_Job.writerWaits] = 1;
      sync.wait(c, m, left < 10000 ? left : 10000, _scratch, _time);
      j[_Job.writerWaits] = 0;
    }
    sync.unlock(m);
    return true;
  }

  /// Appends the workers' logs of the components that [st] writes to the
  /// slot's logs in worker order and stamps the workers' pages.
  void _join(_Stage st, int parts) {
    final s = store, j = _words, l = _layout;
    final v = s._slots[s._bound];
    final logs = _logs;
    for (var x = 0; x < logs.length; x++) {
      final c = logs[x];
      if ((st.writes[c >> 5] >> (c & 31)) & 1 == 0) continue;
      final t = v.tracks[c];
      final area = _logAreas[x];
      for (var w = 0; w < parts - 1; w++) {
        final bw = l.block(w);
        final count = j[bw + _Block.logs + x];
        if (count == 0) continue;
        t.log.setRange(t.length, t.length + count, area, j[bw + _Block.base]);
        t.length += count;
        t._sorted = false;
      }
    }
    final pages = s._pages, f = s.frame;
    for (var w = 0; w < parts - 1; w++) {
      final count = j[l.block(w) + _Block.stamps];
      final list = _stampLists[w];
      for (var i = 0; i < count; i++) {
        pages[list[i]] = f;
      }
    }
  }

  // alloc-cold: the end of a pool
  /// Stops the workers and frees the pool's memory once each has exited.
  /// Throws a [StateError] during a stage or when a worker does not exit
  /// within the timeout. The memory then stays allocated.
  Future<void> close() {
    final c = _closing;
    if (c != null) return c.future;
    if (_running) {
      throw StateError('The pool closed during a stage. Close it after.');
    }
    return _shutdown();
  }

  // alloc-cold: the end of a pool
  Future<void> _shutdown() async {
    final c = _closing = Completer<void>();
    _closed = true;
    store._workerPools.remove(this);
    _words[_Job.closing] = 1;
    _port.keepIsolateAlive = true;
    for (var w = 0; w < workers; w++) {
      if (_ports[w] != null) _wake(w);
    }
    if (_exited == _started) _free();
    final done = await c.future
        .then((_) => true)
        .timeout(_timeout, onTimeout: () => false);
    if (!done) {
      _port.keepIsolateAlive = false;
      throw StateError(
        '${_started - _exited} workers of the pool did not exit within '
        '$_timeout. Its memory stays allocated.',
      );
    }
  }

  // alloc-cold: the end of a pool
  void _free() {
    final l = _layout;
    _sync.destroy(_base + l.done, _base + l.done + syncBytes);
    for (var w = 0; w < workers; w++) {
      _sync.destroy(_base + l.mutex(w), _base + l.cond(w));
    }
    calloc.free(_raw);
    _port.close();
    _closing!.complete();
  }

  // alloc-cold: the error of the writer's own range
  Never _rethrow(Object error, StackTrace trace) =>
      Error.throwWithStackTrace(error, trace);

  // alloc-cold: the error of a worker's job
  Never _workerFailed(int w, _Stage st) {
    final j = _words, bw = _layout.block(w);
    final n = j[bw + _Block.errorLength];
    final text = utf8.decode(
      Pointer<Uint8>.fromAddress(
        _base + _layout.errors + w * _errorBytes,
      ).asTypedList(n),
      allowMalformed: true,
    );
    final system = st.systems[j[bw + _Block.failedSystem]].name;
    throw StateError('Worker $w failed in the system $system. $text');
  }

  // alloc-cold: the error of a worker that did not reply
  Never _noReply() {
    _closed = true;
    _timedOut = true;
    throw StateError(
      'A worker of the pool did not finish a stage within $_timeout. '
      'The pool takes no more stages.',
    );
  }

  // alloc-cold: the error of a stage that the pool refuses
  Never _refused() => throw StateError(
    _timedOut
        ? 'The pool takes no more stages after a worker did not reply.'
        : _running
        ? 'A stage started while another stage of the pool runs.'
        : 'The pool is closed.',
  );
}
