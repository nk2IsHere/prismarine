import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:isolate';

import 'package:prismarine_jobs/prismarine_jobs.dart';
import 'package:test/test.dart';

int _square(int x) => x * x;
// A closure made in a test that awaits holds the test's context, the pool
// with its ports included, which a port cannot send.
int Function() _value(int i) =>
    () => i;
List<int> _big(int n) => List<int>.generate(n, (i) => i);
Future<int> _sleep(int ms) async {
  await Future<void>.delayed(Duration(milliseconds: ms));
  return 0;
}

// Busy for [ms] on the calling thread and returns the time at the end.
int _spin(int ms) {
  final sw = Stopwatch()..start();
  while (sw.elapsedMilliseconds < ms) {}
  return Timeline.now;
}

// A static of the worker isolate that runs the job.
var _calls = 0;
int _count() => ++_calls;

// A job starts once a worker takes it, after the run that queued it.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  expect(done(), isTrue);
}

void main() {
  test('runs jobs on worker isolates and returns their results', () async {
    final pool = JobPool(workers: 2);
    final main = Isolate.current.hashCode;
    final r = await Future.wait([
      for (var i = 0; i < 5; i++) pool.run(() => _square(i)),
    ]);
    expect(r, [0, 1, 4, 9, 16]);
    final where = await pool.run(() => Isolate.current.hashCode);
    expect(where, isNot(main));
  });

  test('never runs more than its worker count at once', () async {
    final pool = JobPool(workers: 2);
    var peak = 0;
    final t = Timer.periodic(const Duration(milliseconds: 2), (_) {
      if (pool.running > peak) peak = pool.running;
    });
    await Future.wait([for (var i = 0; i < 6; i++) pool.run(() => _sleep(30))]);
    t.cancel();
    expect(peak, 2);
  });

  test('higher priority queued jobs start first', () async {
    final pool = JobPool(workers: 1);
    final order = <String>[];
    final block = pool.run(() => _sleep(40));
    final a = pool
        .run(() => 1, priority: JobPriority.background)
        .then((_) => order.add('bg'));
    final b = pool
        .run(() => 2, priority: JobPriority.frame)
        .then((_) => order.add('frame'));
    await Future.wait([block, a, b]);
    expect(order, ['frame', 'bg']);
  });

  test('a cancelled queued job fails with JobCancelled; a throwing job '
      'fails with its error; the pool keeps working', () async {
    final pool = JobPool(workers: 1);
    final block = pool.run(() => _sleep(30));
    final token = JobToken();
    final c = pool.run(() => 1, token: token);
    token.cancel();
    await expectLater(c, throwsA(isA<JobCancelled>()));
    await expectLater(
      pool.run<int>(() => throw const FormatException('bad')),
      throwsA(isA<FormatException>()),
    );
    await block;
    expect(await pool.run(() => _big(1000).length), 1000);
  });

  test('cancelAll fails every queued job (Review Focus 3); idle completes '
      'when the pool drains', () async {
    final pool = JobPool(workers: 1);
    final block = pool.run(() => _sleep(30));
    await _until(() => pool.running == 1);
    final q = [for (var i = 0; i < 3; i++) pool.run(_value(i))];
    pool.cancelAll();
    for (final f in q) {
      await expectLater(f, throwsA(isA<JobCancelled>()));
    }
    await pool.idle();
    expect(pool.queued + pool.running, 0);
    await block;
  });

  test('stats report label, priority, wait and run times', () async {
    final stats = <JobStats>[];
    final pool = JobPool(workers: 1, onStats: stats.add);
    await pool.run(
      () => _square(3),
      label: 'sq',
      priority: JobPriority.preload,
    );
    expect(stats.single.label, 'sq');
    expect(stats.single.priority, JobPriority.preload);
    expect(stats.single.ok, isTrue);
    expect(stats.single.runMs, greaterThanOrEqualTo(0));
  });

  test('background jobs share at most backgroundWorkers workers, so preload '
      'and frame jobs keep the rest', () async {
    final pool = JobPool(workers: 3, backgroundWorkers: 1);
    var peakBg = 0;
    final t = Timer.periodic(const Duration(milliseconds: 2), (_) {
      if (pool.runningBackground > peakBg) peakBg = pool.runningBackground;
    });
    final bg = <Future<int>>[
      for (var i = 0; i < 4; i++)
        pool.run(() => _sleep(20), priority: JobPriority.background),
    ];
    final sw = Stopwatch()..start();
    await pool.run(() => _sleep(1), priority: JobPriority.preload);
    final preloadWait = sw.elapsedMilliseconds;
    await Future.wait(bg);
    t.cancel();
    expect(peakBg, 1);
    expect(preloadWait, lessThan(20), reason: 'not stuck behind background');
  });

  // A closed pool runs no new job.
  test(
    'close fails queued jobs and every later run with JobCancelled',
    () async {
      final pool = JobPool(workers: 1);
      final block = pool.run(() => _sleep(20));
      await _until(() => pool.running == 1);
      final queued = pool.run(_value(1));
      pool.close();
      await expectLater(queued, throwsA(isA<JobCancelled>()));
      await expectLater(pool.run(_value(2)), throwsA(isA<JobCancelled>()));
      expect(pool.closed, isTrue);
      await block;
    },
  );

  test('workers start and finish jobs while the caller is busy', () async {
    final pool = JobPool(workers: 2);
    await pool.run(() => 0);
    final jobs = [for (var i = 0; i < 8; i++) pool.run(() => _spin(5))];
    final end = _spin(60);
    final ends = await Future.wait(jobs);
    expect(
      ends.every((t) => t < end),
      isTrue,
      reason: 'all 8 ended in the busy step',
    );
    pool.close();
  });

  test(
    'a worker keeps its statics between jobs and ends after idleExit',
    () async {
      final pool = JobPool(
        workers: 1,
        idleExit: const Duration(milliseconds: 50),
      );
      expect(await pool.run(_count), 1);
      expect(await pool.run(_count), 2);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await pool.run(_count), 1, reason: 'a new worker');
      pool.close();
    },
  );

  test('runHere runs a queued job on the caller and completes it', () async {
    final pool = JobPool(workers: 1);
    final block = pool.run(() => _sleep(30));
    await _until(() => pool.running == 1);
    final queued = pool.run(_value(7));
    expect(pool.runHere(queued)?.value, 7);
    expect(await queued, 7);
    expect(pool.runHere(block), isNull, reason: 'a running job stays');
    await block;
    expect(await pool.run(_value(8)), 8);
    pool.close();
  });

  test('a token cancels its queued jobs; its running job finishes', () async {
    final pool = JobPool(workers: 1);
    final token = JobToken();
    final block = pool.run(() => _sleep(30), token: token);
    await _until(() => pool.running == 1);
    final q = [for (var i = 0; i < 3; i++) pool.run(_value(i), token: token)];
    token.cancel();
    for (final f in q) {
      await expectLater(f, throwsA(isA<JobCancelled>()));
    }
    expect(await block, 0);
    await expectLater(
      pool.run(_value(1), token: token),
      throwsA(isA<JobCancelled>()),
    );
    pool.close();
  });

  test('a worker that ends during a job fails it; the pool goes on', () async {
    final pool = JobPool(workers: 1);
    await expectLater(
      pool.run<int>(() => Isolate.exit()),
      throwsA(isA<RemoteError>()),
    );
    expect(await pool.run(_value(3)), 3);
    pool.close();
  });

  test(
    'a queued frame job starts before a preload job in a worker inbox',
    () async {
      final pool = JobPool(workers: 1);
      final order = <String>[];
      final block = pool.run(() => _sleep(30), priority: JobPriority.preload);
      await _until(() => pool.running == 1);
      final a = pool
          .run(_value(1), priority: JobPriority.preload)
          .then((_) => order.add('preload'));
      final b = pool
          .run(_value(2), priority: JobPriority.frame)
          .then((_) => order.add('frame'));
      await Future.wait([block, a, b]);
      expect(order, ['frame', 'preload']);
      pool.close();
    },
  );

  test('holdBackground starts no background job until it ends', () async {
    final pool = JobPool(workers: 2);
    await pool.run(() => 0, priority: JobPriority.preload);
    pool.holdBackground(const Duration(milliseconds: 60));
    final sw = Stopwatch()..start();
    await pool.run(() => 0);
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(50));
    pool.close();
  });

  test('a step starts no job past stepWorkers until it ends', () async {
    final pool = JobPool(workers: 2, stepWorkers: 0);
    await pool.run(() => 0);
    pool.beginStep();
    var done = false;
    final job = pool.run(_value(5)).then((v) {
      done = true;
      return v;
    });
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(done, isFalse);
    pool.endStep();
    expect(await job, 5);
    pool.close();
  });

  test('a step with stepWorkers 1 runs one job at a time', () async {
    final pool = JobPool(workers: 3, stepWorkers: 1);
    await pool.run(() => 0);
    pool.beginStep();
    var peak = 0;
    final t = Timer.periodic(const Duration(milliseconds: 2), (_) {
      if (pool.running > peak) peak = pool.running;
    });
    await Future.wait([for (var i = 0; i < 4; i++) pool.run(() => _sleep(15))]);
    pool.endStep();
    t.cancel();
    expect(peak, 1);
    pool.close();
  });

  test(
    'idle waits for a job that a finished job queues in the next turn',
    () async {
      final pool = JobPool(workers: 1);
      var second = false;
      unawaited(
        pool.run(_value(1)).then((_) {
          Timer.run(() {
            unawaited(pool.run(_value(2)).then((_) => second = true));
          });
        }),
      );
      await pool.idle();
      expect(second, isTrue);
      pool.close();
    },
  );
}
