// The state word of each job of a pool in native memory, which the pool's
// isolate and its workers change under one mutex of the OS. A word holds the
// job's generation above its state. A worker compares both, which makes a
// message of a job whose slot was taken again a job to skip.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'sync.dart';

/// A job that waits in the queue or in a worker's inbox.
const jobQueued = 0;

/// A job that a worker runs.
const jobRunning = 1;

/// A job that a token, a cancel or [JobStates.drop] took off the queue.
const jobDropped = 2;

const _chunk = 1024;

// The control block: the mutex, the condition variable, the scratch of the
// caller's waits and three words, the step flag, the running jobs and the
// limit of running jobs in a step.
const _counts = 2 * syncBytes + syncScratchBytes;
const _size = _counts + 16;
const _step = 0, _running = 1, _limit = 2;
const _genMask = 0x1fffffff;

/// The state words of the jobs of one pool. The pool's isolate takes and
/// frees slots. A worker only moves a job from queued to running with
/// [startAt].
final class JobStates {
  // alloc-cold: once per pool
  /// Makes the words of a pool whose caller's steps leave [stepWorkers] jobs
  /// running at most. [workers] is the pool's worker count.
  JobStates({required int stepWorkers, required this.workers})
    : _sync = OsSync.os {
    _control = calloc<Uint8>(_size);
    _sync.init(lock, lock + syncBytes, lock + 2 * syncBytes);
    _words = Pointer<Int32>.fromAddress(lock + _counts).asTypedList(3);
    _words[_limit] = stepWorkers;
  }

  /// The pool's worker count.
  final int workers;
  late final Int32List _words;

  final OsSync _sync;
  late final Pointer<Uint8> _control;
  final _chunks = <Pointer<Int32>>[];
  final _views = <Int32List>[];
  final _free = <int>[];
  int _top = 0;
  bool _freed = false;

  /// The address of the mutex that guards every word.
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
    _sync.lock(lock);
    v[slot & (_chunk - 1)] =
        ((((v[slot & (_chunk - 1)] >> 2) + 1) & _genMask) << 2) | jobQueued;
    _sync.unlock(lock);
    return slot;
  }

  /// The generation of [slot] since its last [take].
  int generation(int slot) => _views[slot >> 10][slot & (_chunk - 1)] >> 2;

  /// The state of [slot], one of [jobQueued], [jobRunning] and [jobDropped].
  int state(int slot) => _views[slot >> 10][slot & (_chunk - 1)] & 3;

  /// The address of [slot]'s word, which a worker gives [startAt].
  int address(int slot) =>
      _chunks[slot >> 10].address + 4 * (slot & (_chunk - 1));

  /// Moves [slot] from queued to dropped. Returns false when a worker runs
  /// or ran the job.
  bool drop(int slot) {
    final v = _views[slot >> 10];
    final i = slot & (_chunk - 1);
    _sync.lock(lock);
    final w = v[i];
    final ok = w & 3 == jobQueued;
    if (ok) v[i] = (w & ~3) | jobDropped;
    _sync.unlock(lock);
    return ok;
  }

  /// Marks a step of the caller as running. A worker starts a job in it only
  /// while fewer than the step limit run.
  void beginStep() {
    _sync.lock(lock);
    _words[_step] = 1;
    _sync.unlock(lock);
  }

  /// Ends the step of [beginStep] and wakes the workers that wait for it.
  void endStep() {
    _sync.lock(lock);
    _words[_step] = 0;
    for (var i = 0; i < workers; i++) {
      _sync.signal(lock + syncBytes);
    }
    _sync.unlock(lock);
  }

  /// Gives [slot] back for a later [take]. A job's slot is freed once its
  /// result arrived or it was dropped.
  void free(int slot) => _free.add(slot);

  /// Frees the native memory. No worker may use the words after it.
  void dispose() {
    if (_freed) return;
    _freed = true;
    _sync.destroy(lock, lock + syncBytes);
    for (final p in _chunks) {
      calloc.free(p);
    }
    calloc.free(_control);
  }

  /// Moves the job of generation [gen] at [address] from queued to running
  /// under the mutex of the control block at [lock]. While a step of the
  /// caller runs with its limit of jobs running, it waits on the block's
  /// condition variable first. Returns false for a job that was dropped or
  /// whose slot holds a later job. A worker calls it before it runs a job,
  /// with [scratch] of [syncScratchBytes] and its view [time], and calls
  /// [finishAt] after the job.
  static bool startAt(
    OsSync sync,
    int lock,
    int address,
    int gen,
    int scratch,
    Int64List time,
  ) {
    final p = Pointer<Int32>.fromAddress(address);
    final w = Pointer<Int32>.fromAddress(lock + _counts);
    sync.lock(lock);
    while (p.value == gen << 2 | jobQueued &&
        w[_step] != 0 &&
        w[_running] >= w[_limit]) {
      sync.wait(lock + syncBytes, lock, _stepWait, scratch, time);
    }
    final ok = p.value == gen << 2 | jobQueued;
    if (ok) {
      p.value = gen << 2 | jobRunning;
      w[_running]++;
    }
    sync.unlock(lock);
    return ok;
  }

  /// Counts the end of a job that [startAt] started and wakes a worker that
  /// waits for a step's limit.
  static void finishAt(OsSync sync, int lock) {
    final w = Pointer<Int32>.fromAddress(lock + _counts);
    sync.lock(lock);
    w[_running]--;
    sync.signal(lock + syncBytes);
    sync.unlock(lock);
  }
}

/// The longest wait of a worker for a step's end, in microseconds, before it
/// checks again.
const _stepWait = 5000;
