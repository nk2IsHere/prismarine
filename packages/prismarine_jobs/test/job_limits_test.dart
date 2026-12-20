// The time limits of the pool's lock and waits: a fault of the caller, of a
// worker or of a signal costs a wait up to its limit and one line, and the
// pool goes on.
import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:prismarine_jobs/prismarine_jobs.dart';
import 'package:prismarine_jobs/src/job_states.dart';
import 'package:prismarine_jobs/src/os_wake.dart';
import 'package:test/test.dart';

// Busy for [ms] on the worker's thread.
int _spin(int ms) {
  final sw = Stopwatch()..start();
  while (sw.elapsedMilliseconds < ms) {}
  return ms;
}

int Function() _spinFor(int ms) =>
    () => _spin(ms);

int _zero() => 0;

// A pool whose workers have started, with its warnings in [lines].
Future<JobPool> _warm(List<String> lines, {required Duration stepLimit}) async {
  final pool = JobPool(
    workers: 2,
    stepWorkers: 1,
    stepLimit: stepLimit,
    onWarning: lines.add,
  );
  await Future.wait([pool.run(_spinFor(30)), pool.run(_spinFor(30))]);
  return pool;
}

void _step(JobPool pool) {
  pool.beginStep();
  throw StateError('a fault of the step');
}

void main() {
  test('a step that throws between its marks is closed at the step limit; '
      'the jobs that waited for it start then', () async {
    final lines = <String>[];
    final pool = await _warm(
      lines,
      stepLimit: const Duration(milliseconds: 300),
    );
    expect(() => _step(pool), throwsStateError);
    final sw = Stopwatch()..start();
    // One job runs in the step, the other waits until the mark closes.
    await Future.wait([pool.run(_spinFor(1000)), pool.run(_spinFor(1000))]);
    expect(sw.elapsedMilliseconds, lessThan(1800));
    expect(lines.where((l) => l.contains('stayed open')), hasLength(1));
    pool.close();
  });

  test('a worker that waits for a step whose end never comes starts its job '
      'at the step limit', () async {
    final lines = <String>[];
    final pool = await _warm(
      lines,
      stepLimit: const Duration(milliseconds: 400),
    );
    pool.beginStep();
    final sw = Stopwatch()..start();
    var longDone = 0;
    final long = pool.run(_spinFor(2500)).then((_) {
      longDone = sw.elapsedMilliseconds;
    });
    for (var i = 0; i < 500 && pool.running == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final short = await pool.run(_zero).then((_) => sw.elapsedMilliseconds);
    expect(short, greaterThanOrEqualTo(300));
    expect(short, lessThan(1500));
    await long;
    expect(longDone, greaterThan(short));
    expect(lines.where((l) => l.contains('stayed open')), hasLength(1));
    pool.endStep();
    pool.close();
  });

  test(
    'a worker that ends during a job gives its place in the step back',
    () async {
      final lines = <String>[];
      final pool = await _warm(lines, stepLimit: const Duration(seconds: 30));
      pool.beginStep();
      await expectLater(
        pool.run<int>(() => Isolate.exit()),
        throwsA(isA<RemoteError>()),
      );
      final sw = Stopwatch()..start();
      expect(await pool.run(_zero), 0);
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(lines, isEmpty);
      pool.endStep();
      pool.close();
    },
  );

  test(
    'a lock held by an isolate that ended is reset at the lock limit',
    () async {
      final lines = <String>[];
      final states = JobStates(
        stepWorkers: 1,
        stepLimit: const Duration(seconds: 3),
        lockLimit: const Duration(milliseconds: 200),
        warn: lines.add,
      );
      final lock = states.lock;
      // The isolate's thread holds the mutex after the isolate ended.
      await Isolate.run(() => OsSync.os.tryLock(lock));
      final sw = Stopwatch()..start();
      states.beginStep();
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(190));
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(lines.single, contains('the start of a step'));
      // The reset lock works as before.
      sw.reset();
      states.endStep();
      expect(states.drop(states.take()), isTrue);
      expect(sw.elapsedMilliseconds, lessThan(100));
      expect(lines, hasLength(1));
      states.dispose();
    },
  );

  test('a wait on the semaphore whose post never comes ends at its limit; a '
      'post wakes it', () async {
    final at = calloc<Uint8>(wakeBytes);
    final scratch = calloc<Uint8>(64);
    final time = Pointer<Int64>.fromAddress(scratch.address).asTypedList(2);
    final wake = OsWake.os..init(at.address);
    final sw = Stopwatch()..start();
    expect(wake.wait(at.address, 50000, scratch.address, time), isFalse);
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(40));
    expect(sw.elapsedMilliseconds, lessThan(1000));
    wake.post(at.address, 1);
    sw.reset();
    expect(wake.wait(at.address, 2000000, scratch.address, time), isTrue);
    expect(sw.elapsedMilliseconds, lessThan(500));
    wake.destroy(at.address);
    calloc
      ..free(at)
      ..free(scratch);
  });
}
