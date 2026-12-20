// A worker isolate of a job pool. It runs the jobs of its inbox one at a
// time, by priority and then in order, and lives until the queue isolate
// ends it. The statics that its jobs fill stay between jobs.
import 'dart:async';
import 'dart:collection';
import 'dart:developer' show Timeline;
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'job_messages.dart';
import 'job_states.dart';
import 'sync.dart';
import 'thread_qos.dart';

/// The arguments of [workerMain]: the queue isolate's port, the worker's
/// index, the address of the pool's mutex and the caller's port.
typedef WorkerArgs = (SendPort queue, int index, int lock, SendPort owner);

/// Runs a worker. A top-level function for `Isolate.spawn`.
void workerMain(WorkerArgs args) => _Worker(args).._start();

final class _Worker {
  _Worker(WorkerArgs a)
    : _queue = a.$1,
      _index = a.$2,
      _lock = a.$3,
      _owner = a.$4;

  final SendPort _queue;
  final int _index;
  final int _lock;
  final SendPort _owner;
  final _sync = OsSync.os;
  // The worker's scratch for its waits, freed with the isolate's end.
  final _scratch = calloc<Uint8>(syncScratchBytes);
  late final _time = OsSync.timeAt(_scratch.address);
  final _port = RawReceivePort(null, 'prismarine_jobs worker');
  final _inbox = SplayTreeSet<List<Object?>>(compareJobs);
  bool _busy = false;
  bool _next = false;
  bool _exiting = false;

  void _close() {
    _port.close();
    calloc.free(_scratch);
  }

  void _start() {
    _port.handler = _onMessage;
    _queue.send([qReady, _index, _port.sendPort]);
  }

  void _onMessage(Object? m) {
    if (m == null) {
      _exiting = true;
      if (!_busy) _close();
      return;
    }
    _inbox.add(m as List<Object?>);
    _schedule();
  }

  // The next job starts after the messages that arrived during the last one,
  // which puts a frame job that came meanwhile ahead of the inbox.
  void _schedule() {
    if (_busy || _next || _exiting) return;
    _next = true;
    Timer.run(_runNext);
  }

  void _runNext() {
    _next = false;
    while (_inbox.isNotEmpty && !_busy && !_exiting) {
      final j = _inbox.first;
      _inbox.remove(j);
      final slot = j[jSlot] as int;
      if (!JobStates.startAt(
        _sync,
        _lock,
        j[jAddress] as int,
        j[jGen] as int,
        _scratch.address,
        _time,
      )) {
        _queue.send([qDone, _index, slot, j[jGen]]);
        continue;
      }
      _busy = true;
      unawaited(_run(j));
      return;
    }
  }

  Future<void> _run(List<Object?> j) async {
    final slot = j[jSlot] as int;
    final gen = j[jGen] as int;
    final start = Timeline.now;
    final lower = j[jPriority] != 0;
    // The role covers the copy of the result too. The thread is given back
    // its role before a wait, since another isolate may run on it meanwhile.
    var prev = lower ? lowerThreadQos() : null;
    Object? v;
    Object? error;
    StackTrace? stack;
    try {
      v = (j[jFn] as FutureOr<Object?> Function())();
      if (v is Future<Object?>) {
        if (lower) restoreThreadQos(prev);
        try {
          v = await v;
        } finally {
          prev = lower ? lowerThreadQos() : null;
        }
      }
    } on Object catch (e, st) {
      error = e;
      stack = st;
    }
    final run = Timeline.now - start;
    try {
      _owner.send([oDone, slot, gen, error ?? v, stack, start, run]);
    } on Object catch (e, st) {
      final remote = error == null
          ? RemoteError('$e', '$st')
          : RemoteError('$error', '$stack');
      _owner.send([oDone, slot, gen, remote, remote.stackTrace, start, run]);
    }
    if (lower) restoreThreadQos(prev);
    JobStates.finishAt(_sync, _lock);
    _busy = false;
    _queue.send([qDone, _index, slot, gen]);
    if (_exiting) {
      _close();
    } else if (_inbox.isNotEmpty) {
      _schedule();
    }
  }
}
