// A compiled app that starts the compiled sample. compiled_test.dart builds
// it and runs it with the library of the sample.
import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_programs/host.dart';
import 'package:prismarine_programs/src/support.dart' show appIsCompiled;
import 'package:test/test.dart';

import '../cases.dart';

void main(List<String> arguments) {
  final library = File(arguments[0]);
  if (arguments[1] == 'abandon') {
    _abandon(library);
    return;
  }
  late Program program;
  setUp(() async => program = await Program.start(library, api: 1));
  tearDown(() => program.stop());

  HostPart join(TestHost host, {String name = 'work', int limit = 250}) =>
      host.part = program.handle.join(
        name,
        input: 64,
        output: 64,
        requests: 64,
        limit: limit,
        onAsk: host.serve,
        onLog: host.log.add,
      );

  group('a compiled part', () => partCases(join));

  test('this app is compiled', () => expect(appIsCompiled, isTrue));

  for (final (number, what) in [
    (4, 'an endless loop'),
    (5, 'a loop that keeps all it allocates'),
    (6, 'a loop that asks without end'),
    (7, 'a loop that catches everything'),
  ]) {
    test('$what ends at its limit', () {
      final host = TestHost(), part = join(host, limit: 100);
      final clock = Stopwatch()..start();
      expect(part.call(number), ProgramCall.ended);
      expect(clock.elapsedMilliseconds, inInclusiveRange(90, 2000));
      expect(part.endReason, 'work took longer than 100 ms.');
      expect(part.step(), ProgramCall.ended);
      expect(host.serve(3), 0, reason: 'the app runs its own code again');
      part.leave();
    });
  }

  test('a slow call of the system ends the part when it is back', () {
    final part = join(TestHost(), limit: 100);
    expect(part.call(14), ProgramCall.ended);
    expect(part.endReason, contains('longer than 100 ms'));
    part.leave();
  });

  test('the time of the app in a request does not count', () {
    final part = join(TestHost(), limit: 100);
    expect(part.call(13), ProgramCall.done);
    expect(part.result, 9);
    part.leave();
  });

  test('a part that asks for slow work without end is ended', () {
    final part = join(TestHost(), limit: 50);
    final clock = Stopwatch()..start();
    expect(part.call(23), ProgramCall.ended);
    expect(clock.elapsedMilliseconds, inInclusiveRange(1900, 8000));
    expect(part.endReason, contains('in 2000 ms with its requests'));
    part.leave();
  });

  for (final (number, deep, reason) in [
    (26, 1, 'work took longer than 100 ms.'),
    (27, 1, 'work ended itself.'),
    (30, 2, 'work took longer than 100 ms.'),
  ]) {
    test('call $number ends with the inner one that ends the program', () {
      final host = TestHost(), part = join(host, limit: 100);
      final clock = Stopwatch()..start();
      expect(part.call(number), ProgramCall.ended);
      expect(clock.elapsedMilliseconds, lessThan(2000));
      expect(host.ends, List.filled(deep, ProgramCall.ended));
      expect(part.endReason, reason);
      expect(part.step(), ProgramCall.ended);
      part.leave();
    });
  }

  test('one call can have a longer limit', () {
    final part = join(TestHost(), limit: 100);
    expect(part.call(14, limit: 5000), ProgramCall.done);
    expect(part.result, 5);
    expect(part.call(14, limit: 0), ProgramCall.done);
    expect(part.step(), ProgramCall.done);
    part.leave();
  });

  test('a part that ends itself ends the program and not the app', () {
    final part = join(TestHost());
    expect(part.call(9), ProgramCall.ended);
    expect(part.endReason, 'work ended itself.');
    part.leave();
  });

  test('exit throws in a part', () {
    final host = TestHost(), part = join(host);
    expect(part.call(8), ProgramCall.threw);
    expect(host.log.single, contains('cannot end the app with exit(3)'));
    part.leave();
  });

  test('timers do not run in a part', () async {
    final part = join(TestHost());
    expect(part.call(16), ProgramCall.done);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    part.step();
    expect(part.output.ints[0], 0);
    part.leave();
  });

  test('garbage of a part is collected', () {
    final part = join(TestHost());
    for (var i = 0; i < 3000; i++) {
      expect(part.call(15), ProgramCall.done);
    }
    part.leave();
  });

  for (final (name, reason) in [
    ('throws in its constructor', 'the constructor throws'),
    ('throws at its start', 'the start throws'),
    ('nothing like this', 'has no part'),
  ]) {
    test('a part that $name gives the reason and the others run', () {
      expect(() => join(TestHost(), name: name), _refused(reason));
      final part = join(TestHost());
      expect(part.step(), ProgramCall.done);
      part.leave();
    });
  }

  test('a constructor that hangs ends the program', () {
    expect(
      () => program.handle.join('hangs in its constructor', startLimit: 100),
      _refused('took longer than 100 ms'),
    );
    expect(() => join(TestHost()), _refused('took longer'));
  });

  test('parts have a state of their own and leave alone', () {
    final parts = [for (var i = 0; i < 3; i++) join(TestHost())];
    parts[0].input.ints[0] = 100;
    parts[0].input.used = 8;
    for (final part in parts) {
      expect(part.step(), ProgramCall.done);
    }
    expect([for (final part in parts) part.output.ints[0]], [100, 0, 0]);
    expect(parts[2].call(12), ProgramCall.done);
    expect(parts[2].result, 1, reason: 'static fields are of one part');
    parts[0].leave();
    expect(parts[1].step(), ProgramCall.done);
    parts[1].leave();
    parts[2].leave();
  });

  test('the end of one part ends all of the program', () {
    final parts = [join(TestHost()), join(TestHost())];
    expect(parts[0].call(4, limit: 60), ProgramCall.ended);
    expect(parts[1].step(), ProgramCall.ended);
    expect(parts[1].endReason, contains('longer than 60 ms'));
    for (final part in parts) {
      part.leave();
    }
  });

  test('another isolate joins and calls at the same time', () async {
    final handle = program.handle;
    final here = join(TestHost());
    final there = _countElsewhere(handle, 20000);
    for (var i = 0; i < 20000; i++) {
      if (here.step() != ProgramCall.done) fail('${here.endReason}');
    }
    expect(here.output.ints[1], 20000);
    expect(await there, 20000);
    here.leave();
  });

  test('stop ends the calls and waits for the parts', () async {
    final part = join(TestHost());
    var stopped = false;
    final end = program.stop().then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(stopped, isFalse);
    expect(part.step(), ProgramCall.ended);
    expect(part.endReason, 'The app stopped the program.');
    part.leave();
    await end.timeout(const Duration(seconds: 5));
  });

  test('an isolate may join while the program stops', () async {
    for (var i = 0; i < 60; i++) {
      final other = await Program.start(library, api: 1);
      final joins = [for (var k = 0; k < 3; k++) _joinSome(other.handle)];
      await Future<void>.delayed(Duration(microseconds: 300 * (i % 10)));
      await other.stop().timeout(const Duration(seconds: 5));
      await Future.wait(joins);
    }
  });

  test('another interface, no program and no library are refused', () async {
    expect(Program.start(library, api: 2), _refused('made for interface 1'));
    expect(Program.start(File('nothing.so'), api: 1), _refused('not exist'));
    final broken = File('${arguments[1]}/broken')..writeAsStringSync('broken');
    await expectLater(Program.start(broken, api: 1), _refused(broken.path));
  });

  test('a program starts and stops many times', () async {
    for (var i = 0; i < 20; i++) {
      final other = await Program.start(library, api: 1);
      final part = other.handle.join('work', output: 64, onAsk: (_) => 0);
      expect(part.step(), ProgramCall.done);
      part.leave();
      await other.stop().timeout(const Duration(seconds: 5));
    }
  });
}

/// Ends the isolate that joined a part without leaving it.
Future<void> _abandon(File library) async {
  final program = await Program.start(library, api: 1);
  await _joinElsewhere(program.handle);
  exit(0);
}

Future<void> _joinElsewhere(ProgramHandle handle) => Isolate.run(() {
  handle.join('work', output: 64, onAsk: (_) => 0);
});

/// Joins and leaves the program until it is stopped.
Future<int> _joinSome(ProgramHandle handle) => Isolate.run(() {
  var joined = 0;
  while (true) {
    try {
      handle.join('work', output: 64, onAsk: (_) => 0)
        ..step()
        ..leave();
      joined++;
    } on ProgramException {
      return joined;
    }
  }
});

Future<int> _countElsewhere(ProgramHandle handle, int steps) =>
    Isolate.run(() => _countSteps(handle, steps));

int _countSteps(ProgramHandle handle, int steps) {
  final part = handle.join('work', output: 64, onAsk: (_) => 0);
  for (var i = 0; i < steps; i++) {
    if (part.step() != ProgramCall.done) return -1;
  }
  final count = part.output.ints[1];
  part.leave();
  return count;
}

Matcher _refused(String reason) => throwsA(
  isA<ProgramException>().having((e) => e.reason, 'reason', contains(reason)),
);
