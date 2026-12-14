// Tests the idle point of GC pacing, the cases in which it lets the VM
// collect and the time it gives.
import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the frame end is an idle point unless a picture is on its way; '
      'the record end always is', () {
    final calls = <(int, int, int)>[];
    var busy = false;
    final gc = GcPacing(
      enabled: true,
      collect: (budget, lo, hi) {
        calls.add((budget, lo, hi));
        return 0;
      },
      busy: () => busy,
      frameMicros: 1000000,
      idleMinBytes: 8,
      idleMaxBytes: 32,
    );
    gc.beginFrame();
    gc.endFrame();
    expect(calls, hasLength(1));
    // The time left of the interval of the frame, with the bounds as given.
    expect(calls.single.$1, inInclusiveRange(900000, 1000000));
    expect((calls.single.$2, calls.single.$3), (8, 32));

    busy = true;
    gc.beginFrame();
    gc.endFrame();
    expect(calls, hasLength(1));
    gc.idlePoint();
    expect(calls, hasLength(2));
    gc.stop();
  });

  test('a frame past its interval gives no time; a collection is reported '
      'with its time and budget', () {
    final reported = <(int, double)>[];
    final budgets = <int>[];
    final gc = GcPacing(
      enabled: true,
      collect: (budget, lo, hi) {
        budgets.add(budget);
        return 1;
      },
      frameMicros: 0,
      onIdle: (ran, ms, budgetMs) => reported.add((ran, budgetMs)),
    );
    gc.beginFrame();
    gc.idlePoint();
    expect(budgets, [0]);
    expect(reported, [(1, 0.0)]);
    expect(gc.idleCollections, 1);
  });

  test('the idle point waits while another isolate works on a frame and '
      'runs when it is done, in the same frame only', () {
    var calls = 0;
    var others = true;
    final gc = GcPacing(
      enabled: true,
      collect: (budget, lo, hi) {
        calls++;
        return 0;
      },
      othersBusy: () => others,
      frameMicros: 1000000,
    );
    gc.beginFrame();
    gc.idlePoint();
    expect((calls, gc.idleWaits), (0, 1));
    others = false;
    gc.othersIdle();
    expect(calls, 1);
    // Once only.
    gc.othersIdle();
    expect(calls, 1);

    // A wait that the next frame overtook is dropped.
    others = true;
    gc.idlePoint();
    gc.beginFrame();
    others = false;
    gc.othersIdle();
    expect((calls, gc.idleWaits), (1, 2));
    gc.idlePoint();
    expect(calls, 2);
    gc.stop();
  });

  test('nothing is asked on an engine without the call, or when off', () {
    var asked = 0;
    GcPacing(enabled: true).idlePoint();
    GcPacing(
        enabled: false,
        collect: (_, _, _) {
          asked++;
          return 0;
        },
      )
      ..beginFrame()
      ..endFrame()
      ..idlePoint();
    expect(asked, 0);
  });

  test('a switch\'s hold compacts once the old space grew the bytes asked '
      'for past what the last compaction left, and only then', () {
    var capacity = 150;
    final asked = <int>[];
    final reported = <(int, int)>[];
    final gc = GcPacing(
      enabled: true,
      oldSpace: (request) {
        asked.add(request);
        capacity -= 100;
        return 2;
      },
      // The used size does not measure free memory and is not read.
      heap: (which) => which == 1 ? capacity : throw StateError('$which'),
      compactGrowthBytes: 200,
      onCompact: (ms, before, after) => reported.add((before, after)),
    );
    gc.switchHold();
    expect(asked, isEmpty);
    capacity = 1000;
    gc.switchHold();
    expect(asked, [2]);
    expect(reported, [(1000, 900)]);
    expect(gc.compactions, 1);
    // The growth counts from the size after the compaction, 900.
    capacity = 1050;
    gc.switchHold();
    expect(asked, [2]);
    capacity = 1100;
    gc.switchHold();
    expect(asked, [2, 2]);
  });

  test('no compaction without the engine\'s calls or when off', () {
    var asked = 0;
    GcPacing(enabled: true, compactGrowthBytes: 0).switchHold();
    GcPacing(
      enabled: true,
      oldSpace: (_) => ++asked,
      heap: (which) => which == 1 ? 1000 : 0,
    ).switchHold();
    expect(asked, 0);
  });

  test('a coming scene starts the mark when its switch will compact, at '
      'most once in 10 s, and the compaction says it was marked ahead', () {
    var capacity = 100;
    final asked = <int>[];
    final gc = GcPacing(
      enabled: true,
      oldSpace: (request) {
        asked.add(request);
        if (request == 2) capacity = 50;
        return request == 1 ? 1 : 2;
      },
      heap: (which) => which == 1 ? capacity : 0,
      compactGrowthBytes: 200,
    );
    gc.premark();
    expect(asked, isEmpty);
    capacity = 1000;
    gc
      ..premark()
      ..premark();
    expect(asked, [1]);
    expect(gc.premarks, 1);
    gc.switchHold();
    expect(asked, [1, 2]);
    expect(gc.lastPremarkAge, isNotNull);
    capacity = 1000;
    gc.switchHold();
    expect(gc.lastPremarkAge, isNull);
  });

  test('rounds of compaction start once the capacity grew, follow one '
      'another while they give capacity back, and the hold compacts '
      'nothing', () {
    // The figures of the heap: 1 the capacity, 5 the rounds finished, 6 the
    // bytes the last one moved and 7 the capacity it gave back.
    final f = <int, int>{1: 100, 5: 0, 6: 0, 7: 0};
    final asked = <(int, int)>[];
    final reported = <(int, int)>[];
    var compactions = 0;
    final gc = GcPacing(
      enabled: true,
      collect: (_, _, _) => 0,
      heap: (which) => f[which] ?? 0,
      oldSpace: (request) {
        if (request == 2) compactions++;
        return request;
      },
      compactGrowthBytes: 50,
      evacuate: (bytes, percent) {
        asked.add((bytes, percent));
        return 1;
      },
      roundBytes: 10,
      roundLivePercent: 80,
      roundEndBytes: 40,
      onRound: (moved, freed, ms) => reported.add((moved, freed)),
    );
    gc.idlePoint();
    expect(asked, [(10, 80)]);
    gc.idlePoint();
    expect(asked, hasLength(1));
    f.addAll({1: 80, 5: 1, 6: 10, 7: 20});
    gc.idlePoint();
    expect(reported, [(10, 20)]);
    expect(asked, hasLength(2));
    f.addAll({5: 2, 6: 0, 7: 0});
    gc.idlePoint();
    expect(reported, [(10, 20), (0, 0)]);
    expect(asked, hasLength(2));
    // The capacity after the rounds is the new floor.
    f[1] = 120;
    gc.idlePoint();
    expect(asked, hasLength(2));
    f[1] = 130;
    gc.idlePoint();
    expect(asked, hasLength(3));
    expect(gc.rounds, 3);
    gc.switchHold();
    expect(compactions, 0);
  });

  test('a series of rounds ends at a round that gives back little or when '
      'the pages hold little free room', () {
    // 0 the old space used, 1 its capacity, 5 the rounds finished, 6 the
    // bytes the last one moved and 7 the capacity it gave back.
    final f = <int, int>{0: 0, 1: 300, 5: 0, 6: 0, 7: 0};
    var asked = 0;
    final gc = GcPacing(
      enabled: true,
      collect: (_, _, _) => 0,
      heap: (which) => f[which] ?? 0,
      compactGrowthBytes: 100,
      evacuate: (bytes, percent) {
        asked++;
        return 1;
      },
      roundEndBytes: 40,
    );
    gc.idlePoint();
    expect(asked, 1);
    // A round that gave back less than a quarter of 40 ends the series.
    f.addAll({0: 150, 1: 290, 5: 1, 6: 5, 7: 9});
    gc.idlePoint();
    expect(asked, 1);
    // The capacity grew 100 past the floor of 290: a new series.
    f[1] = 390;
    gc.idlePoint();
    expect(asked, 2);
    // A round that gave back enough continues while 40 are free in the
    // pages, here 380 less 330.
    f.addAll({0: 330, 1: 380, 5: 2, 6: 20, 7: 10});
    gc.idlePoint();
    expect(asked, 3);
    // 30 free in the pages ends it.
    f.addAll({0: 330, 1: 360, 5: 3, 6: 20, 7: 20});
    gc.idlePoint();
    expect(asked, 3);
    f[1] = 459;
    gc.idlePoint();
    expect(asked, 3);
    f[1] = 460;
    gc.idlePoint();
    expect(asked, 4);
  });
}
