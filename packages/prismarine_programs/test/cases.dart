// The cases that a part has to pass however it was made.
import 'dart:convert';

import 'package:prismarine_programs/host.dart';
import 'package:test/test.dart';

import 'programs/sample.dart' show double, note, slowInHost, throwInHost;

/// The app of the tests, which serves the requests of the sample.
final class TestHost {
  final notes = <int>[];
  final log = <String>[];
  late HostPart part;

  int serve(int number) => switch (number) {
    double => part.requests.ints[0] * 2,
    throwInHost => throw StateError('the host throws'),
    note => _note(),
    slowInHost => _slow(),
    _ => throw ArgumentError.value(number),
  };

  int _note() {
    // The part starts before join returns.
    notes.add(notes.isEmpty ? -1 : part.requests.ints[0]);
    return 0;
  }

  int _slow() {
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < 400) {}
    return 9;
  }
}

/// Makes the part of [host].
typedef Join = HostPart Function(TestHost host);

/// The cases that need no time limit.
void partCases(Join join) {
  late TestHost host;
  late HostPart part;
  setUp(() {
    host = TestHost();
    part = host.part = join(host);
  });
  tearDown(() => part.leave());

  test('a step reads its input and writes its output', () {
    part.input.ints.setAll(0, [1, 2, 3]);
    part.input.used = 24;
    expect(part.step(), ProgramCall.done);
    expect(part.step(), ProgramCall.done);
    expect(part.output.ints.take(2), [12, 2]);
    expect(part.output.used, 16);
  });

  test('a request comes back in the middle of a call', () {
    expect(part.call(1), ProgramCall.done);
    expect(part.result, 42);
  });

  test('an exception of the app reaches the part and the log', () {
    expect(part.call(3), ProgramCall.done);
    expect(part.result, 77);
    expect(host.log.single, contains('the host throws'));
    expect(host.log.single, contains('cases.dart'));
    expect(part.call(2), ProgramCall.threw);
    expect(host.log.last, contains('could not serve request 2'));
  });

  test('an exception of the part reaches the log with its stack', () {
    expect(part.call(18), ProgramCall.threw);
    expect(host.log.single, contains('call 18 throws'));
    expect(host.log.single, contains('WorkPart.call'));
    expect(part.call(1), ProgramCall.done);
  });

  test('a throw leaves the areas as they are for the next step', () {
    part.input.ints.setAll(0, [1, 2]);
    part.input.used = 16;
    expect(part.step(), ProgramCall.done);
    final sizes = [part.input.capacity, part.output.capacity];
    expect(part.call(18), ProgramCall.threw);
    expect([part.input.capacity, part.output.capacity], sizes);
    expect(part.input.ints.take(2), [1, 2]);
    expect(part.input.used, 16);
    expect(part.output.ints.take(2), [3, 1]);
    expect(part.step(), ProgramCall.done);
    expect(part.output.ints.take(2), [6, 2]);
  });

  test('exceptions in a row end the program, single ones do not', () {
    for (var i = 0; i < 4; i++) {
      expect(part.call(18), ProgramCall.threw);
      expect(part.call(1), ProgramCall.done);
    }
    part.call(18);
    part.call(18);
    expect(part.call(18), ProgramCall.ended);
    expect(part.endReason, contains('3 calls in a row'));
    expect(part.call(1), ProgramCall.ended);
  });

  test('the output grows in a call, the input between two calls', () {
    part.input.ints[0] = 5;
    part.input.used = 8;
    part.step();
    expect(part.call(10), ProgramCall.done);
    final state = part.output.bytes.sublist(0, part.result);
    expect(state.length, greaterThan(5000));
    expect((jsonDecode(utf8.decode(state)) as Map)['sum'], 5);

    final other = TestHost();
    final second = other.part = join(other);
    second.input.ints[0] = 11;
    second.input.reserve(state.length);
    expect(second.input.ints[0], 11, reason: 'growing keeps the bytes');
    second.input.bytes.setAll(0, state);
    second.input.used = state.length;
    expect(second.call(11), ProgramCall.done);
    expect(second.result, 5);
    second.leave();
  });

  test('no area grows in a step', () {
    part.input.ints[0] = -8;
    part.input.used = 8;
    expect(part.step(), ProgramCall.threw);
    expect(host.log.last, contains('keeps its size during a step'));
  });

  test('a program cannot use the numbers of the package', () {
    expect(part.call(17), ProgramCall.threw);
    expect(() => part.call(-1), throwsArgumentError);
  });

  test('a call that the part does not have throws in the part', () {
    expect(part.call(99), ProgramCall.threw);
    expect(host.log.single, contains('has no call 99'));
  });

  test('the part starts before its first call and stops when left', () {
    part.step();
    part.step();
    expect(host.notes, [-1]);
    part.leave();
    expect(host.notes, [-1, 2]);
    part.leave();
    expect(() => part.step(), throwsStateError);
    expect(part.isEnded, isTrue);
  });

  test('a call inside a request is refused', () {
    final inner = TestHost();
    Object? thrown;
    final nested = _Nested(inner, () {
      try {
        inner.part.step();
      } catch (error) {
        thrown = error;
      }
    });
    inner.part = join(nested);
    inner.part.call(1);
    expect(thrown, isStateError);
    inner.part.leave();
  });
}

final class _Nested extends TestHost {
  _Nested(this.outer, this.act);
  final TestHost outer;
  final void Function() act;

  @override
  int serve(int number) {
    if (number != double) return 0;
    act();
    return 0;
  }
}
