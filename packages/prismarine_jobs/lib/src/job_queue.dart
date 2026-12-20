// The queue isolate of a job pool. It holds the jobs that no worker has yet,
// gives them to its workers by priority and starts and ends the workers. It
// runs no job itself, which keeps it free to answer within microseconds.
import 'dart:async';
import 'dart:collection';
import 'dart:developer' show Timeline;
import 'dart:isolate';

import 'job_messages.dart';
import 'job_pool.dart' show JobPriority;
import 'job_states.dart';
import 'job_worker.dart';

/// The arguments of [queueMain]: the caller's port, the worker count, the
/// background worker count, the idle time before a worker ends in
/// microseconds, the address of the pool's control block and the caller's
/// isolate.
typedef QueueArgs = (
  SendPort owner,
  int workers,
  int backgroundWorkers,
  int idleExit,
  int lock,
  Isolate caller,
);

/// Runs the queue isolate. A top-level function for `Isolate.spawn`.
void queueMain(QueueArgs args) => _Queue(args).._start();

final class _Slot {
  _Slot(this.index);
  final int index;
  SendPort? port;
  RawReceivePort? exitPort;

  /// The jobs that the worker has, by [jobKey], with the address of each
  /// one's state word and whether it is background.
  final jobs = <int, ({int address, bool background})>{};
  int background = 0;
  Timer? idle;
  bool ending = false;
}

final class _Queue {
  _Queue(QueueArgs a)
    : _owner = a.$1,
      _max = a.$2,
      _maxBackground = a.$3,
      _idleExit = Duration(microseconds: a.$4),
      _lock = a.$5,
      _caller = a.$6;

  final SendPort _owner;
  final int _max;
  final int _maxBackground;
  final Duration _idleExit;
  final int _lock;
  final Isolate _caller;
  late final _block = JobBlock(_lock, (s) => _owner.send([oWarn, s]));
  final _port = RawReceivePort(null, 'prismarine_jobs queue');
  final _jobs = SplayTreeSet<List<Object?>>(compareJobs);
  final _workers = <_Slot>[];
  int _nextIndex = 0;
  int _background = 0;
  int _heldUntil = 0;
  Timer? _holdTimer;
  bool _closing = false;

  void _start() {
    _port.handler = _onMessage;
    // The caller's end ends the pool.
    _caller.addOnExitListener(_port.sendPort, response: const [mClose]);
    _owner.send([oQueue, _port.sendPort]);
  }

  void _onMessage(Object? m) {
    final l = m as List<Object?>;
    switch (l[0]) {
      case mJob:
        if (_closing) return;
        _jobs.add(l);
        _pump();
      case qReady:
        final w = _find(l[1] as int);
        if (w == null) return;
        w.port = l[2] as SendPort;
        if (_closing) {
          _end(w);
        } else {
          _pump();
        }
      case qDone:
        final w = _find(l[1] as int);
        if (w == null) return;
        final had = w.jobs.remove(jobKey(l[2] as int, l[3] as int));
        if (had?.background ?? false) {
          w.background--;
          _background--;
        }
        _pump();
        _idleCheck(w);
      case mHold:
        final until = Timeline.now + (l[1] as int);
        if (until <= _heldUntil) return;
        _heldUntil = until;
        _holdTimer?.cancel();
        _holdTimer = Timer(Duration(microseconds: l[1] as int), () {
          _heldUntil = 0;
          _holdTimer = null;
          _pump();
        });
      case mClear:
        _jobs.clear();
      case mClose:
        _close();
    }
  }

  _Slot? _find(int index) {
    for (final w in _workers) {
      if (w.index == index) return w;
    }
    return null;
  }

  void _pump() {
    if (_closing) return;
    var live = 0;
    var free = 0;
    for (final w in _workers) {
      if (w.ending) continue;
      live++;
      if (w.port != null && w.jobs.isEmpty) free++;
    }
    // A worker for each waiting job that no free worker takes.
    for (var n = _jobs.length - free; n > 0 && live < _max; n--, live++) {
      _spawn();
    }
    while (_jobs.isNotEmpty) {
      final j = _jobs.first;
      final p = j[jPriority] as int;
      final bg = p == JobPriority.background.index;
      // Background jobs queue last. They wait while they are at their limit or
      // held, and every job after them waits too.
      if (bg && (_background >= _maxBackground || _heldUntil != 0)) break;
      final w = _pick(p);
      if (w == null) break;
      _jobs.remove(j);
      w.idle?.cancel();
      w.idle = null;
      w.jobs[jobKey(j[jSlot] as int, j[jGen] as int)] = (
        address: j[jAddress] as int,
        background: bg,
      );
      if (bg) {
        w.background++;
        _background++;
      }
      w.port!.send(j);
    }
  }

  // A worker without a job first. A frame job goes to the worker with the
  // fewest jobs. A preload job waits in the inbox of a worker with one job.
  _Slot? _pick(int priority) {
    _Slot? best;
    for (final w in _workers) {
      if (w.ending || w.port == null) continue;
      if (best == null || w.jobs.length < best.jobs.length) best = w;
    }
    if (best == null) return null;
    final n = best.jobs.length;
    if (n == 0 || priority == 0) return best;
    return n == 1 && priority != JobPriority.background.index ? best : null;
  }

  // alloc-cold: a worker starts at most once per idle time
  void _spawn() {
    final w = _Slot(_nextIndex++);
    _workers.add(w);
    final exit = w.exitPort = RawReceivePort((_) => _exited(w.index));
    Isolate.spawn<WorkerArgs>(
      workerMain,
      (_port.sendPort, w.index, _lock, _owner),
      onExit: exit.sendPort,
      errorsAreFatal: false,
      debugName: 'prismarine_jobs worker ${w.index}',
    ).then<void>((_) {}, onError: (Object _) => _exited(w.index));
  }

  void _idleCheck(_Slot w) {
    if (w.jobs.isNotEmpty || w.ending || _closing) return;
    w.idle?.cancel();
    w.idle = Timer(_idleExit, () {
      w.idle = null;
      if (w.jobs.isEmpty && !_closing) _end(w);
    });
  }

  void _end(_Slot w) {
    if (w.ending) return;
    w.ending = true;
    w.idle?.cancel();
    w.port?.send(null);
  }

  void _exited(int index) {
    final w = _find(index);
    if (w == null) return;
    _workers.remove(w);
    w.exitPort?.close();
    w.idle?.cancel();
    // The jobs of a worker that ended on its own fail on the caller. The
    // one that it ran gives its place in a step back.
    for (final e in w.jobs.entries) {
      final gen = e.key & 0x3fffffff;
      _block.finishJob(e.value.address, gen, 'the end of a lost job');
      _owner.send([oLost, e.key >> 30, gen]);
    }
    _background -= w.background;
    if (_closing) {
      _done();
    } else {
      _pump();
    }
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    _jobs.clear();
    _holdTimer?.cancel();
    for (final w in [..._workers]) {
      if (w.port != null) _end(w);
    }
    _done();
  }

  void _done() {
    if (_workers.isNotEmpty) return;
    _owner.send(const [oExited]);
    _port.close();
    _block.close();
  }
}
