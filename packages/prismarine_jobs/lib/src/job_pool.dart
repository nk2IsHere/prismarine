// The job system: worker isolates that live as long as their pool, fed by a
// queue isolate. The caller's isolate only sends jobs and takes results, and
// workers start and finish jobs while it runs. docs/areas/jobs.md has the
// design.
import 'dart:async';
import 'dart:collection';
import 'dart:developer' show Timeline;
import 'dart:io' show stderr;
import 'dart:isolate';

import 'job_messages.dart';
import 'job_queue.dart';
import 'job_states.dart';

/// The urgency of a job. A frame needs its job now, a preload soon and a
/// background warm-up eventually.
enum JobPriority { frame, preload, background }

/// The error of a queued job that its token or [JobPool.cancelAll]
/// cancelled.
class JobCancelled implements Exception {
  const JobCancelled(this.label);
  final String label;

  @override
  String toString() => 'JobCancelled($label)';
}

/// Cancels the jobs that it was given while they wait in the queue. A job
/// that runs finishes.
class JobToken {
  bool _cancelled = false;
  final _jobs = <_Job<Object?>>{};
  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    for (final j in [..._jobs]) {
      j.pool._drop(j);
    }
  }
}

/// The time of one finished job in the queue and on its worker.
class JobStats {
  const JobStats(
    this.label,
    this.priority,
    this.waitMs,
    this.runMs, {
    required this.ok,
  });
  final String label;
  final JobPriority priority;
  final double waitMs, runMs;
  final bool ok;
}

final class _Job<T> {
  _Job(this.pool, this.fn, this.priority, this.label, this.token, this.slot);
  final JobPool pool;
  final FutureOr<T> Function() fn;
  final JobPriority priority;
  final String label;
  final JobToken? token;
  final int slot;
  final completer = Completer<T>();
  final added = Timeline.now;

  void complete(Object? r) => completer.complete(r as T);
}

class JobPool {
  JobPool({
    this.workers = 6,
    int? backgroundWorkers,
    this.onStats,
    this.idleExit = const Duration(seconds: 30),
    int? stepWorkers,
    this.stepLimit = const Duration(seconds: 3),
    this.lockLimit = const Duration(seconds: 5),
    void Function(String)? onWarning,
  }) : backgroundWorkers = backgroundWorkers ?? workers,
       stepWorkers = stepWorkers ?? workers,
       onWarning = onWarning ?? stderr.writeln;

  /// The number of jobs that run at once, 6 by default.
  final int workers;

  /// The number of background jobs that run at once, at most. The garbage
  /// of a background job stops every isolate of the group at its
  /// collections, the UI isolate included.
  final int backgroundWorkers;
  final void Function(JobStats)? onStats;

  /// The time without a job after which a worker ends, with the statics
  /// that its jobs filled.
  final Duration idleExit;

  /// The number of jobs that run at once, at most, while the caller's step
  /// runs between [beginStep] and [endStep]. The garbage of the jobs stops
  /// the step at the group's collections. All [workers] by default.
  final int stepWorkers;

  /// The time after which a step that [endStep] did not end counts as
  /// ended, such as the step of a caller that threw between the marks.
  final Duration stepLimit;

  /// The time without any thread taking the pool's lock after which a wait
  /// for it resets the lock. A thread holds it for microseconds. A thread
  /// that holds it longer stopped for a collection or does not return.
  final Duration lockLimit;

  /// Gets one line for each wait of the pool that ran past its limit, and
  /// for a queue isolate that ended on its own. Writes to stderr by default.
  final void Function(String) onWarning;

  JobStates? _states;
  RawReceivePort? _port;
  RawReceivePort? _queueExit;
  SendPort? _queue;
  List<List<Object?>>? _early;
  final _bySlot = <int, _Job<Object?>>{};
  final _byFuture = HashMap<Future<Object?>, _Job<Object?>>.identity();
  int _seq = 0;
  Completer<void>? _idle;
  bool _closed = false;

  /// The jobs that wait for a worker.
  int get queued => _count(jobQueued, null);

  /// The jobs that run on a worker.
  int get running => _count(jobRunning, null);

  /// The background jobs that run on a worker.
  int get runningBackground => _count(jobRunning, JobPriority.background);

  int _count(int state, JobPriority? priority) {
    final s = _states;
    if (s == null) return 0;
    var n = 0;
    for (final j in _bySlot.values) {
      if (s.state(j.slot) == state &&
          (priority == null || j.priority == priority)) {
        n++;
      }
    }
    return n;
  }

  // alloc-cold: a job's message and its future, once per job of a load
  /// Runs [job] on a worker isolate. [job] and the values that it captures must
  /// be sendable, such as strings, numbers and lists. Open files and ports are
  /// not sendable. The result is copied to this isolate on the worker.
  Future<T> run<T>(
    FutureOr<T> Function() job, {
    JobPriority priority = JobPriority.background,
    String label = '',
    JobToken? token,
  }) {
    if (_closed || (token?.cancelled ?? false)) {
      return Future.error(JobCancelled(label));
    }
    final s = _states ??= _open();
    final slot = s.take();
    final j = _Job<T>(this, job, priority, label, token, slot);
    _bySlot[slot] = j;
    _byFuture[j.completer.future] = j;
    token?._jobs.add(j);
    _send([
      mJob,
      slot,
      s.generation(slot),
      s.address(slot),
      priority.index,
      _seq++,
      job,
    ]);
    _port!.keepIsolateAlive = true;
    return j.completer.future;
  }

  // alloc-cold: a job of a load that the caller runs itself
  /// Runs the function of [job], a future that [run] returned, on this
  /// isolate when the job still waits for a worker, and completes [job] with
  /// its result. Returns the result in a record, or null when a worker runs or
  /// ran the job. An error of the function completes [job] and is thrown. A
  /// function that returns a future completes [job] with it and returns null.
  ({T value})? runHere<T>(Future<T> job) {
    final j = _byFuture[job];
    if (j == null || !_states!.drop(j.slot)) return null;
    _forget(j);
    final T v;
    try {
      final r = (j as _Job<T>).fn();
      if (r is Future<T>) {
        j.completer.complete(r);
        _checkIdle();
        return null;
      }
      v = r;
    } on Object catch (e, st) {
      j.completer.completeError(e, st);
      _checkIdle();
      rethrow;
    }
    j.completer.complete(v);
    _checkIdle();
    return (value: v);
  }

  /// Marks the start of a step of the caller, such as a game's tick. Jobs
  /// start in it while fewer than [stepWorkers] run.
  void beginStep() => _states?.beginStep();

  /// Marks the end of the step of [beginStep].
  void endStep() => _states?.endStep();

  /// True after [close] was called.
  bool get closed => _closed;

  /// Cancels the queue and refuses every later job. Running jobs finish. The
  /// workers end after them.
  void close() {
    if (_closed) return;
    _closed = true;
    cancelAll();
    if (_states != null) _send(const [mClose]);
  }

  /// Fails every queued job with [JobCancelled]. Running jobs finish.
  void cancelAll() {
    for (final j in [..._bySlot.values]) {
      _drop(j);
    }
    if (_states != null) _send(const [mClear]);
    _checkIdle();
  }

  /// Completes when no job is queued or running for one turn of the event
  /// loop. The callbacks of a finished job may queue more jobs.
  Future<void> idle() async {
    do {
      if (_bySlot.isNotEmpty) await (_idle ??= Completer<void>()).future;
      await Future<void>.delayed(Duration.zero);
    } while (_bySlot.isNotEmpty);
  }

  // alloc-cold: once per scene switch
  /// Starts no background job for [d] from now. Queued background jobs start
  /// after it. Use it for the first frames of a new scene, which the garbage
  /// of background jobs would stop.
  void holdBackground(Duration d) {
    if (_closed) return;
    _states ??= _open();
    _send([mHold, d.inMicroseconds]);
  }

  // alloc-cold: once per pool
  JobStates _open() {
    final s = JobStates(
      stepWorkers: stepWorkers,
      stepLimit: stepLimit,
      lockLimit: lockLimit,
      warn: onWarning,
    );
    final port = _port = RawReceivePort(_onMessage, 'prismarine_jobs pool')
      ..keepIsolateAlive = false;
    // A pool that is never closed does not keep the caller's isolate alive.
    final exit = _queueExit = RawReceivePort(_queueEnded, 'prismarine_jobs')
      ..keepIsolateAlive = false;
    _early = [];
    Isolate.spawn<QueueArgs>(
      queueMain,
      (
        port.sendPort,
        workers,
        backgroundWorkers,
        idleExit.inMicroseconds,
        s.lock,
        Isolate.current,
      ),
      onExit: exit.sendPort,
      debugName: 'prismarine_jobs queue',
    ).then<void>((_) {}, onError: (Object _) => _queueEnded(null));
    return s;
  }

  void _send(List<Object?> m) {
    final q = _queue;
    if (q != null) {
      q.send(m);
    } else {
      _early!.add(m);
    }
  }

  void _onMessage(Object? m) {
    final l = m as List<Object?>;
    switch (l[0]) {
      case oDone:
        final j = _bySlot[l[1] as int];
        if (j == null || _states!.generation(j.slot) != l[2]) return;
        _forget(j);
        final st = l[4] as StackTrace?;
        if (st == null) {
          j.complete(l[3]);
        } else {
          j.completer.completeError(l[3]!, st);
        }
        onStats?.call(
          JobStats(
            j.label,
            j.priority,
            ((l[5] as int) - j.added) / 1000,
            (l[6] as int) / 1000,
            ok: st == null,
          ),
        );
        // After the job's own callbacks, which may queue more jobs.
        _checkIdle();
      case oLost:
        final j = _bySlot[l[1] as int];
        if (j == null || _states!.generation(j.slot) != l[2]) return;
        _forget(j);
        j.completer.completeError(
          RemoteError('The worker of ${j.label} ended.', ''),
          StackTrace.empty,
        );
        _checkIdle();
      case oQueue:
        final q = _queue = l[1] as SendPort;
        for (final e in _early!) {
          q.send(e);
        }
        _early = null;
      case oWarn:
        onWarning(l[1] as String);
      case oExited:
        _queueExit?.close();
        _queueExit = null;
        _port!.close();
        _states!.dispose();
        _states = null;
    }
  }

  // alloc-cold: a queue isolate that ended without its exit message
  // A queue isolate ends on its own only by a fault of its own, before the
  // pool's close. The pool fails its jobs and refuses later ones. The state
  // words stay, since workers may still use them.
  void _queueEnded(Object? _) {
    _queueExit?.close();
    _queueExit = null;
    if (_states == null || _closed) return;
    onWarning(
      'prismarine_jobs: the job queue isolate ended on its own. The pool '
      'fails its ${_bySlot.length} jobs and refuses later ones.',
    );
    _closed = true;
    for (final j in [..._bySlot.values]) {
      _forget(j);
      j.completer.completeError(JobCancelled(j.label));
    }
    _checkIdle();
  }

  void _drop(_Job<Object?> j) {
    if (!identical(_bySlot[j.slot], j) || !_states!.drop(j.slot)) return;
    _forget(j);
    j.completer.completeError(JobCancelled(j.label));
    _checkIdle();
  }

  void _forget(_Job<Object?> j) {
    _bySlot.remove(j.slot);
    _byFuture.remove(j.completer.future);
    j.token?._jobs.remove(j);
    _states!.free(j.slot);
  }

  void _checkIdle() {
    if (_bySlot.isNotEmpty) return;
    _port?.keepIsolateAlive = false;
    final c = _idle;
    _idle = null;
    c?.complete();
  }
}
