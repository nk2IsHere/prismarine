// The state word of each job of a pool in native memory, which the pool's
// isolate, its queue isolate and its workers change under one mutex of the
// OS. A word holds the job's generation above its state. A worker compares
// both, which makes a message of a job whose slot was taken again a job to
// skip. Every isolate takes the mutex with a time limit, and a worker's wait
// for a step holds no mutex and ends at a limit too.
import 'dart:developer' show Timeline;
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'os_wake.dart';
import 'sync.dart';

/// A job that waits in the queue or in a worker's inbox.
const jobQueued = 0;

/// A job that a worker runs.
const jobRunning = 1;

/// A job that a token, a cancel or [JobStates.drop] took off the queue.
const jobDropped = 2;

/// A job that a worker ran to its end or that ended with its worker.
const jobEnded = 3;

const _chunk = 1024;

// The control block: the mutex, the semaphore that wakes the workers that
// wait for a step, the 32-bit words and the 64-bit words below.
const _wake = syncBytes;
const _ints = _wake + wakeBytes;
const _longs = _ints + 32;
const _size = _longs + 32;

// The step flag, the running jobs, the limit of running jobs in a step, the
// workers that wait on the semaphore and the count of the mutex's holds.
const _step = 0, _running = 1, _limit = 2, _sleepers = 3, _holds = 4;

// The start of the open step, the limits of a step and of a wait for the
// mutex, in microseconds of Timeline.now.
const _stepStart = 0, _stepLimit = 1, _lockLimit = 2;

const _genMask = 0x1fffffff;

/// The longest single wait of a worker on the semaphore, in microseconds,
/// before it checks the step again.
const _stepPoll = 5000;

/// One isolate's view of a pool's control block at [base], which the pool's
/// isolate makes with [JobStates]. [warn] gets one line for each wait that
/// ran past its limit.
final class JobBlock {
  // alloc-cold: once per isolate of a pool
  JobBlock(this.base, this._warn)
    : _sync = OsSync.os,
      _os = OsWake.os,
      _int = Pointer<Int32>.fromAddress(base + _ints).asTypedList(8),
      _long = Pointer<Int64>.fromAddress(base + _longs).asTypedList(4),
      _scratch = calloc<Uint8>(syncScratchBytes) {
    _time = OsSync.timeAt(_scratch.address);
  }

  /// The address of the block, the mutex first.
  final int base;
  final void Function(String) _warn;
  final OsSync _sync;
  final OsWake _os;
  final Int32List _int;
  final Int64List _long;
  final Pointer<Uint8> _scratch;
  late final Int64List _time;

  /// Frees this isolate's scratch.
  void close() => calloc.free(_scratch);

  /// Takes the mutex. A mutex that nobody took for the lock limit was held
  /// by a thread that does not return. It is reset with one line to
  /// [JobBlock]'s warn that gives [what] and the wait, and taken then.
  void lock(String what) {
    if (!_sync.tryLock(base)) _lockSlow(what);
    _int[_holds]++;
  }

  void unlock() => _sync.unlock(base);

  // alloc-cold: a lock that the first try did not take
  void _lockSlow(String what) {
    var start = Timeline.now;
    var seen = _int[_holds];
    var tries = 0;
    while (!_sync.tryLock(base)) {
      if (++tries < 64) {
        _sync.yieldThread();
        continue;
      }
      final now = Timeline.now;
      if (now - start >= _long[_lockLimit]) {
        final holds = _int[_holds];
        // Another thread took the mutex in that time: it is busy, not stuck.
        if (holds == seen) {
          _warn(
            'prismarine_jobs: $what waited ${(now - start) ~/ 1000} ms for '
            'the job pool\'s lock, which no thread took in that time. The '
            'lock is reset.',
          );
          _sync.reset(base);
        }
        seen = holds;
        start = now;
        continue;
      }
      _sync.pause(100);
    }
  }

  /// Moves the job of generation [gen] at [address] from queued to running.
  /// While a step of the caller runs with its limit of jobs running, it
  /// waits on the semaphore first. A step that stays open past its limit is
  /// closed with one line to warn. Returns false for a job that was dropped
  /// or whose slot holds a later job. A worker calls it before it runs a job
  /// and calls [finishJob] after the job.
  bool startJob(int address, int gen) {
    final p = Pointer<Int32>.fromAddress(address);
    lock('a worker that starts a job');
    while (p.value == gen << 2 | jobQueued &&
        _int[_step] != 0 &&
        _int[_running] >= _int[_limit]) {
      final open = Timeline.now - _long[_stepStart];
      final left = _long[_stepLimit] - open;
      if (left <= 0) {
        _int[_step] = 0;
        _warn(
          'prismarine_jobs: a step of the caller stayed open for '
          '${open ~/ 1000} ms. Its mark is closed and the workers start '
          'jobs again.',
        );
        break;
      }
      _int[_sleepers]++;
      unlock();
      final woke = _os.wait(
        base + _wake,
        left < _stepPoll ? left : _stepPoll,
        _scratch.address,
        _time,
      );
      lock('a worker that waited for a step');
      // A post for a waiter that timed out wakes the next wait early.
      if (!woke && _int[_sleepers] > 0) _int[_sleepers]--;
    }
    final ok = p.value == gen << 2 | jobQueued;
    if (ok) {
      p.value = gen << 2 | jobRunning;
      _int[_running]++;
    }
    unlock();
    return ok;
  }

  /// Ends the job of generation [gen] at [address] that [startJob] started
  /// and wakes a worker that waits for a step's limit. [what] gives the
  /// isolate that ends it. Returns false for a job that no longer runs.
  bool finishJob(int address, int gen, String what) {
    final p = Pointer<Int32>.fromAddress(address);
    lock(what);
    final ok = p.value == gen << 2 | jobRunning;
    var wake = false;
    if (ok) {
      p.value = gen << 2 | jobEnded;
      if (_int[_running] > 0) _int[_running]--;
      wake = _int[_sleepers] > 0;
      if (wake) _int[_sleepers]--;
    }
    unlock();
    if (wake) _os.post(base + _wake, 1);
    return ok;
  }

  void _beginStep() {
    lock('the start of a step');
    _int[_step] = 1;
    // alloc: the time of the step's start, an int stored in native memory
    _long[_stepStart] = Timeline.now;
    unlock();
  }

  void _endStep() {
    lock('the end of a step');
    _int[_step] = 0;
    final n = _int[_sleepers];
    _int[_sleepers] = 0;
    unlock();
    if (n > 0) _os.post(base + _wake, n);
  }
}

/// The state words of the jobs of one pool. The pool's isolate takes and
/// frees slots. A worker only moves a job from queued to running and to its
/// end with a [JobBlock] of its own.
final class JobStates {
  // alloc-cold: once per pool
  /// Makes the words of a pool whose caller's steps leave [stepWorkers] jobs
  /// running at most. A step that stays open for [stepLimit] is closed. A
  /// wait for the mutex that nobody took for [lockLimit] resets it. [warn]
  /// gets a line for each.
  JobStates({
    required int stepWorkers,
    required Duration stepLimit,
    required Duration lockLimit,
    required void Function(String) warn,
  }) : _sync = OsSync.os {
    _control = calloc<Uint8>(_size);
    _sync.reset(lock);
    OsWake.os.init(lock + _wake);
    block = JobBlock(lock, warn);
    block._int[_limit] = stepWorkers;
    block._long[_stepLimit] = stepLimit.inMicroseconds;
    block._long[_lockLimit] = lockLimit.inMicroseconds;
  }

  final OsSync _sync;
  late final Pointer<Uint8> _control;

  /// The pool isolate's view of the control block.
  late final JobBlock block;
  final _chunks = <Pointer<Int32>>[];
  final _views = <Int32List>[];
  final _free = <int>[];
  int _top = 0;
  bool _freed = false;

  /// The address of the control block, whose mutex guards every word.
  int get lock => _control.address;

  // alloc-cold: a slot for a job, with a new chunk of words each 1,024 jobs
  // that wait at once
  /// Takes a free slot, gives it the next generation in the queued state and
  /// returns the slot.
  int take() {
    final slot = _free.isNotEmpty ? _free.removeLast() : _top++;
    if (slot >> 10 == _chunks.length) {
      final p = calloc<Int32>(_chunk);
      _chunks.add(p);
      _views.add(p.asTypedList(_chunk));
    }
    final v = _views[slot >> 10];
    block.lock('a new job');
    v[slot & (_chunk - 1)] =
        ((((v[slot & (_chunk - 1)] >> 2) + 1) & _genMask) << 2) | jobQueued;
    block.unlock();
    return slot;
  }

  /// The generation of [slot] since its last [take].
  int generation(int slot) => _views[slot >> 10][slot & (_chunk - 1)] >> 2;

  /// The state of [slot], one of [jobQueued], [jobRunning], [jobDropped] and
  /// [jobEnded].
  int state(int slot) => _views[slot >> 10][slot & (_chunk - 1)] & 3;

  /// The address of [slot]'s word, which a worker gives
  /// [JobBlock.startJob].
  int address(int slot) =>
      _chunks[slot >> 10].address + 4 * (slot & (_chunk - 1));

  /// Moves [slot] from queued to dropped. Returns false when a worker runs
  /// or ran the job.
  bool drop(int slot) {
    final v = _views[slot >> 10];
    final i = slot & (_chunk - 1);
    block.lock('a drop of a job');
    final w = v[i];
    final ok = w & 3 == jobQueued;
    if (ok) v[i] = (w & ~3) | jobDropped;
    block.unlock();
    return ok;
  }

  /// Marks a step of the caller as running. A worker starts a job in it only
  /// while fewer than the step limit run.
  void beginStep() => block._beginStep();

  /// Ends the step of [beginStep] and wakes the workers that wait for it.
  void endStep() => block._endStep();

  /// Gives [slot] back for a later [take]. A job's slot is freed once its
  /// result arrived or it was dropped.
  void free(int slot) => _free.add(slot);

  /// Frees the native memory. No worker may use the words after it.
  void dispose() {
    if (_freed) return;
    _freed = true;
    _sync.destroy(lock, 0);
    OsWake.os.destroy(lock + _wake);
    block.close();
    for (final p in _chunks) {
      calloc.free(p);
    }
    calloc.free(_control);
  }
}
