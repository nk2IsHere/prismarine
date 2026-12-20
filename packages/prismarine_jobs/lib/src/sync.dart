// Mutexes and condition variables of the OS at addresses of native memory,
// which every isolate of the process uses at the same address. A lock, a
// wait and a pause leave the isolate in native code. A thread that holds a
// mutex may stop for a collection. The collector does not wait for a thread
// that blocks in these calls. An unlock, a try, a signal and the fence do not
// block and are leaf calls.
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:typed_data';

/// The bytes that one mutex or one condition variable takes in a block, on
/// every OS.
const syncBytes = 128;

/// The bytes of the scratch that [OsSync.wait] takes, a time of the OS.
const syncScratchBytes = 64;

typedef _Call = int Function(int);
typedef _Call2 = int Function(int, int);
typedef _Call3 = int Function(int, int, int);

/// The calls of the OS on the mutexes and condition variables at addresses.
final class OsSync {
  OsSync._(
    this._lock,
    this._unlock,
    this._signal,
    this._wait,
    this.fence,
    this._init,
    this._destroy,
    this._try,
    this._reset,
    this._pause,
    this.yieldThread,
  );

  /// The calls of this OS, looked up once per isolate.
  static final OsSync os = Platform.isWindows ? _windows() : _posix();

  final _Call _lock;
  final _Call _unlock;
  final _Call _signal;
  final _Call3 _wait;

  /// A leaf call without effect. A loop that reads a word that another
  /// thread writes makes it in each turn, which keeps the compiler from
  /// moving the read out of the loop.
  final int Function() fence;
  final void Function(int mutex, int cond, int scratch) _init;
  final void Function(int mutex, int cond) _destroy;
  final _Call _try;
  final void Function(int mutex) _reset;
  final void Function(int micros) _pause;

  /// Gives the rest of the thread's time slice to another thread.
  final int Function() yieldThread;

  /// Makes the mutex at [mutex] and the condition variable at [cond], each
  /// of [syncBytes] in zeroed memory. [scratch] has [syncScratchBytes].
  void init(int mutex, int cond, int scratch) => _init(mutex, cond, scratch);

  /// Ends the mutex and the condition variable that [init] made. A [cond]
  /// of 0 ends the mutex alone.
  void destroy(int mutex, int cond) => _destroy(mutex, cond);

  void lock(int mutex) => _lock(mutex);
  void unlock(int mutex) => _unlock(mutex);

  /// Takes [mutex] when no thread holds it. Returns false at once otherwise.
  bool tryLock(int mutex) => _try(mutex) == 0;

  /// Makes a mutex at [mutex] in zeroed memory, or makes a mutex unlocked
  /// again, whichever thread held it. Only for a mutex that is taken with
  /// [tryLock] alone and that no thread waits on with [wait].
  void reset(int mutex) => _reset(mutex);

  /// Sleeps for about [micros], at least for one tick of the OS's timer.
  void pause(int micros) => _pause(micros);

  /// Wakes one thread that waits on [cond].
  void signal(int cond) => _signal(cond);

  /// Waits on [cond] with [mutex] held for up to [micros] or until a signal.
  /// The thread holds [mutex] again on return. A wait may end early. The
  /// caller checks its condition in a loop. [scratch] is the address of
  /// [syncScratchBytes] that no other thread uses and [time] its view.
  void wait(int cond, int mutex, int micros, int scratch, Int64List time) {
    if (Platform.isWindows) {
      _wait(cond, mutex, (micros + 999) ~/ 1000);
      return;
    }
    if (Platform.isMacOS) {
      time[0] = micros ~/ 1000000;
      time[1] = (micros % 1000000) * 1000;
    } else {
      _clockGettime!(_monotonic, scratch);
      final ns = time[1] + (micros % 1000000) * 1000;
      time[0] += micros ~/ 1000000 + ns ~/ 1000000000;
      time[1] = ns % 1000000000;
    }
    _wait(cond, mutex, scratch);
  }

  /// Returns the view of the scratch at [scratch] that [wait] takes.
  // alloc-cold: a view is made once per waiter
  static Int64List timeAt(int scratch) =>
      Pointer<Int64>.fromAddress(scratch).asTypedList(2);
}

/// CLOCK_MONOTONIC of Linux.
const _monotonic = 1;

_Call2? _clockGettime;

OsSync _posix() {
  final lib = DynamicLibrary.process();
  _Call leaf(String name) =>
      lib.lookupFunction<Int32 Function(IntPtr), _Call>(name, isLeaf: true);
  _Call blocking(String name) =>
      lib.lookupFunction<Int32 Function(IntPtr), _Call>(name);
  final mutexInit = lib.lookupFunction<Int32 Function(IntPtr, IntPtr), _Call2>(
    'pthread_mutex_init',
  );
  final condInit = lib.lookupFunction<Int32 Function(IntPtr, IntPtr), _Call2>(
    'pthread_cond_init',
  );
  final mutexDestroy = leaf('pthread_mutex_destroy');
  final condDestroy = leaf('pthread_cond_destroy');
  final self = lib.lookupFunction<IntPtr Function(), int Function()>(
    'pthread_self',
    isLeaf: true,
  );
  final usleep = lib.lookupFunction<Int32 Function(Uint32), _Call>('usleep');
  final _Call3 wait;
  void Function(int, int) condAttr;
  if (Platform.isMacOS) {
    wait = lib.lookupFunction<Int32 Function(IntPtr, IntPtr, IntPtr), _Call3>(
      'pthread_cond_timedwait_relative_np',
    );
    condAttr = (cond, scratch) => condInit(cond, 0);
  } else {
    wait = lib.lookupFunction<Int32 Function(IntPtr, IntPtr, IntPtr), _Call3>(
      'pthread_cond_timedwait',
    );
    _clockGettime = lib.lookupFunction<Int32 Function(Int32, IntPtr), _Call2>(
      'clock_gettime',
      isLeaf: true,
    );
    final attrInit = leaf('pthread_condattr_init');
    final attrDestroy = leaf('pthread_condattr_destroy');
    final setClock = lib.lookupFunction<Int32 Function(IntPtr, Int32), _Call2>(
      'pthread_condattr_setclock',
      isLeaf: true,
    );
    // The waits measure their limit on the monotonic clock.
    condAttr = (cond, scratch) {
      attrInit(scratch);
      setClock(scratch, _monotonic);
      condInit(cond, scratch);
      attrDestroy(scratch);
    };
  }
  return OsSync._(
    blocking('pthread_mutex_lock'),
    leaf('pthread_mutex_unlock'),
    leaf('pthread_cond_signal'),
    wait,
    self,
    (mutex, cond, scratch) {
      _check(mutexInit(mutex, 0), 'pthread_mutex_init');
      condAttr(cond, scratch);
    },
    (mutex, cond) {
      mutexDestroy(mutex);
      if (cond != 0) condDestroy(cond);
    },
    leaf('pthread_mutex_trylock'),
    (mutex) => mutexInit(mutex, 0),
    usleep,
    lib.lookupFunction<Int32 Function(), int Function()>(
      'sched_yield',
      isLeaf: true,
    ),
  );
}

OsSync _windows() {
  final k = DynamicLibrary.open('kernel32.dll');
  void Function(int) leaf(String name) =>
      k.lookupFunction<Void Function(IntPtr), void Function(int)>(
        name,
        isLeaf: true,
      );
  final acquire = k.lookupFunction<Void Function(IntPtr), void Function(int)>(
    'AcquireSRWLockExclusive',
  );
  final release = leaf('ReleaseSRWLockExclusive');
  final wake = leaf('WakeConditionVariable');
  final sleep = k
      .lookupFunction<Int32 Function(IntPtr, IntPtr, Uint32, Uint32), _Call4>(
        'SleepConditionVariableSRW',
      );
  final threadId = k.lookupFunction<Uint32 Function(), int Function()>(
    'GetCurrentThreadId',
    isLeaf: true,
  );
  final tryAcquire = k.lookupFunction<Uint8 Function(IntPtr), _Call>(
    'TryAcquireSRWLockExclusive',
    isLeaf: true,
  );
  final sleepMs = k.lookupFunction<Void Function(Uint32), void Function(int)>(
    'Sleep',
  );
  // A zeroed SRWLOCK and CONDITION_VARIABLE are ready and need no end.
  return OsSync._(
    (m) {
      acquire(m);
      return 0;
    },
    (m) {
      release(m);
      return 0;
    },
    (c) {
      wake(c);
      return 0;
    },
    (c, m, ms) => sleep(c, m, ms, 0),
    threadId,
    (mutex, cond, scratch) {},
    (mutex, cond) {},
    (m) => tryAcquire(m) != 0 ? 0 : 1,
    (m) => Pointer<IntPtr>.fromAddress(m).value = 0,
    (micros) => sleepMs((micros + 999) ~/ 1000),
    k.lookupFunction<Int32 Function(), int Function()>(
      'SwitchToThread',
      isLeaf: true,
    ),
  );
}

typedef _Call4 = int Function(int, int, int, int);

// alloc-cold: the error of a call of the OS at the start of a pool
void _check(int result, String call) {
  if (result != 0) {
    throw StateError('$call failed with $result while a worker pool started.');
  }
}
