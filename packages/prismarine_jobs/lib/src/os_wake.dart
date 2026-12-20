// A semaphore of the OS at an address of native memory, which every isolate
// of the process uses at the same address: a POSIX semaphore on Linux, a
// dispatch semaphore on macOS and a semaphore handle on Windows. A wait
// holds no mutex and always ends at its limit. A post does not block.
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:typed_data';

/// The bytes that one semaphore takes in a block, on every OS.
const wakeBytes = 64;

typedef _Call = int Function(int);
typedef _Call2 = int Function(int, int);
typedef _Call3 = int Function(int, int, int);

/// The calls of the OS on the semaphores at addresses.
final class OsWake {
  OsWake._(this._init, this._post, this._wait, this._destroy);

  /// The calls of this OS, looked up once per isolate.
  static final OsWake os = Platform.isWindows
      ? _windows()
      : Platform.isMacOS
      ? _macos()
      : _linux();

  final void Function(int at) _init;
  final void Function(int at, int count) _post;
  final bool Function(int at, int micros, int scratch, Int64List time) _wait;
  final void Function(int at) _destroy;

  /// Makes a semaphore with a count of 0 at [at], [wakeBytes] of zeroed
  /// memory.
  void init(int at) => _init(at);

  /// Raises the count of the semaphore at [at] by [count], which wakes as
  /// many waiters.
  void post(int at, int count) => _post(at, count);

  /// Waits up to [micros] for the count of the semaphore at [at] to be
  /// above 0 and lowers it by one. Returns false when the time ran out.
  /// [scratch] is the address of 64 bytes that no other thread uses and
  /// [time] its view.
  bool wait(int at, int micros, int scratch, Int64List time) =>
      _wait(at, micros, scratch, time);

  /// Ends the semaphore that [init] made.
  void destroy(int at) => _destroy(at);
}

// CLOCK_MONOTONIC and CLOCK_REALTIME of Linux.
const _monotonic = 1, _realtime = 0;

OsWake _linux() {
  final lib = DynamicLibrary.process();
  final init = lib
      .lookupFunction<Int32 Function(IntPtr, Int32, Uint32), _Call3>(
        'sem_init',
      );
  final post = lib.lookupFunction<Int32 Function(IntPtr), _Call>(
    'sem_post',
    isLeaf: true,
  );
  final destroy = lib.lookupFunction<Int32 Function(IntPtr), _Call>(
    'sem_destroy',
    isLeaf: true,
  );
  final now = lib.lookupFunction<Int32 Function(Int32, IntPtr), _Call2>(
    'clock_gettime',
    isLeaf: true,
  );
  // sem_clockwait measures the limit on the monotonic clock. glibc before
  // 2.30 has only sem_timedwait, on the wall clock.
  final _Call3 wait;
  final int clock;
  if (lib.providesSymbol('sem_clockwait')) {
    wait = lib.lookupFunction<Int32 Function(IntPtr, Int32, IntPtr), _Call3>(
      'sem_clockwait',
    );
    clock = _monotonic;
  } else {
    final timed = lib.lookupFunction<Int32 Function(IntPtr, IntPtr), _Call2>(
      'sem_timedwait',
    );
    wait = (sem, _, time) => timed(sem, time);
    clock = _realtime;
  }
  return OsWake._(
    (at) => init(at, 0, 0),
    (at, count) {
      for (var i = 0; i < count; i++) {
        post(at);
      }
    },
    (at, micros, scratch, time) {
      now(clock, scratch);
      final ns = time[1] + (micros % 1000000) * 1000;
      time[0] += micros ~/ 1000000 + ns ~/ 1000000000;
      time[1] = ns % 1000000000;
      return wait(at, clock, scratch) == 0;
    },
    destroy,
  );
}

OsWake _macos() {
  final lib = DynamicLibrary.process();
  final create = lib.lookupFunction<IntPtr Function(IntPtr), _Call>(
    'dispatch_semaphore_create',
  );
  final signal = lib.lookupFunction<IntPtr Function(IntPtr), _Call>(
    'dispatch_semaphore_signal',
  );
  final wait = lib.lookupFunction<IntPtr Function(IntPtr, Uint64), _Call2>(
    'dispatch_semaphore_wait',
  );
  final time = lib.lookupFunction<Uint64 Function(Uint64, Int64), _Call2>(
    'dispatch_time',
    isLeaf: true,
  );
  final release = lib.lookupFunction<Void Function(IntPtr), void Function(int)>(
    'dispatch_release',
  );
  Pointer<IntPtr> slot(int at) => Pointer<IntPtr>.fromAddress(at);
  return OsWake._(
    (at) => slot(at).value = create(0),
    (at, count) {
      final s = slot(at).value;
      for (var i = 0; i < count; i++) {
        signal(s);
      }
    },
    // dispatch_time of DISPATCH_TIME_NOW, which is 0.
    (at, micros, scratch, t) =>
        wait(slot(at).value, time(0, micros * 1000)) == 0,
    (at) => release(slot(at).value),
  );
}

OsWake _windows() {
  final k = DynamicLibrary.open('kernel32.dll');
  final create = k
      .lookupFunction<IntPtr Function(IntPtr, Int32, Int32, IntPtr), _Call4>(
        'CreateSemaphoreW',
      );
  final release = k
      .lookupFunction<Int32 Function(IntPtr, Int32, IntPtr), _Call3>(
        'ReleaseSemaphore',
        isLeaf: true,
      );
  final wait = k.lookupFunction<Uint32 Function(IntPtr, Uint32), _Call2>(
    'WaitForSingleObject',
  );
  final close = k.lookupFunction<Int32 Function(IntPtr), _Call>(
    'CloseHandle',
    isLeaf: true,
  );
  Pointer<IntPtr> slot(int at) => Pointer<IntPtr>.fromAddress(at);
  return OsWake._(
    (at) => slot(at).value = create(0, 0, 0x7fffffff, 0),
    (at, count) => release(slot(at).value, count, 0),
    // WAIT_OBJECT_0 is 0.
    (at, micros, scratch, time) =>
        wait(slot(at).value, (micros + 999) ~/ 1000) == 0,
    (at) => close(slot(at).value),
  );
}

typedef _Call4 = int Function(int, int, int, int);
