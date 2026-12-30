// The program of the tests. Its parts do what a test asks for by number.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_programs/program.dart';

void main(List<String> args, Object? start) {
  runProgram(
    start,
    api: 1,
    parts: {
      'work': WorkPart.new,
      'throws in its constructor': BadPart.new,
      'throws at its start': BadStartPart.new,
      'hangs in its constructor': HangingPart.new,
    },
  );
  // The event loop of main runs beside the parts.
  if (Platform.environment['SAMPLE_MAIN_THROWS'] != null) {
    Timer.run(() => throw StateError('main throws later'));
  }
}

/// Request numbers of [WorkPart].
const double = 1, throwInHost = 2, note = 3, slowInHost = 4;

/// Asks the host for the call whose number is this one less [callInside].
const callInside = 100;

final class WorkPart extends ProgramPart {
  static int made = 0;
  int steps = 0;
  int sum = 0;

  @override
  void start() {
    made++;
    ask(note);
  }

  /// Adds the input's numbers up and writes the sum and the count of steps.
  @override
  void step() {
    steps++;
    final count = input.used >> 3, ints = input.ints;
    for (var i = 0; i < count; i++) {
      sum += ints[i];
    }
    output.ints[0] = sum;
    output.ints[1] = steps;
    output.used = 16;
    if (count > 0 && ints[0] == -7) throw StateError('minus seven');
    if (count > 0 && ints[0] == -8) output.reserve(output.capacity + 1);
  }

  @override
  int call(int number) => switch (number) {
    1 => _ask(double, 21),
    2 => _ask(throwInHost, 0),
    3 => _caught(throwInHost),
    4 => _loop(),
    5 => _hoard(),
    6 => _askForever(),
    7 => _stubborn(),
    8 => exit(3),
    9 => Isolate.exit(),
    10 => _save(),
    11 => _restore(),
    12 => made,
    13 => _ask(slowInHost, 0),
    14 => _sleep(),
    15 => _churn(),
    16 => _later(),
    17 => ask(-5),
    20 => _keeps(),
    21 => _ask(double, input.ints[0]) + _churn() - _churn(),
    22 => _deeper(),
    23 => _asksForWorkForever(),
    24 => _many(),
    25 => sum++,
    26 => _inside(4),
    27 => _inside(9),
    28 => _savesInside(),
    29 => _inside(18),
    30 => _inside(26),
    18 => throw StateError('call 18 throws'),
    _ => super.call(number),
  };

  int _ask(int number, int value) {
    requests.ints[0] = value;
    return ask(number);
  }

  int _inside(int number) => ask(callInside + number);

  /// Asks for call 21 and looks whether its own objects and areas stay whole.
  int _keeps() {
    final kept = [for (var i = 0; i < 1000; i++) 'kept $i'];
    final own = input.ints[0];
    output.ints[0] = own + 1;
    output.used = 8;
    requests.ints[0] = own + 2;
    requests.used = 8;
    final answer = _inside(21);
    if (answer != 14) return -1;
    if (input.ints[0] != own || input.used != 8) return -2;
    if (output.ints[0] != own + 1 || output.used != 8) return -3;
    if (requests.ints[0] != own + 2 || requests.used != 8) return -4;
    for (var i = 0; i < kept.length; i++) {
      if (kept[i] != 'kept $i') return -5;
    }
    return own;
  }

  /// Calls itself through the host as deep as the input says.
  int _deeper() {
    final left = input.ints[0];
    if (left == 0) return 1;
    requests.ints[0] = left - 1;
    final deeper = _inside(22);
    if (input.ints[0] != left || requests.ints[0] != left - 1) return -1000;
    return deeper + 1;
  }

  int _asksForWorkForever() {
    while (true) {
      ask(slowInHost);
    }
  }

  int _many() {
    for (var i = 0; i < 1000; i++) {
      _inside(25);
    }
    return sum;
  }

  int _savesInside() {
    output.ints[0] = 77;
    final length = _inside(10);
    return output.ints[0] == 77 ? length : -1;
  }

  int _caught(int number) {
    try {
      ask(number);
      return 0;
    } on RequestFailed catch (error) {
      return error.text.contains('the host throws') ? 77 : -1;
    }
  }

  int _loop() {
    while (true) {
      sum++;
    }
  }

  int _hoard() {
    final kept = <Object>[];
    while (true) {
      kept.add(List.filled(20, sum++));
    }
  }

  int _askForever() {
    while (true) {
      _ask(double, 1);
    }
  }

  int _stubborn() {
    while (true) {
      try {
        while (true) {
          sum++;
        }
      } catch (_) {
        sum = 0;
      } finally {
        sum = 1;
      }
    }
  }

  int _save() {
    final state = utf8.encode(jsonEncode({'sum': sum, 'filler': 'x' * 5000}));
    output.reserve(state.length);
    output.bytes.setAll(0, state);
    return output.used = state.length;
  }

  int _restore() {
    final state = jsonDecode(
      utf8.decode(input.bytes.sublist(0, input.used)),
    ) as Map<String, Object?>;
    return sum = state['sum']! as int;
  }

  int _sleep() {
    sleep(const Duration(milliseconds: 400));
    return 5;
  }

  int _churn() {
    var bytes = 0;
    for (var i = 0; i < 4000; i++) {
      bytes += List.filled(6, i).length;
    }
    return bytes;
  }

  int _later() {
    Timer.run(() => sum = -1000000);
    return 0;
  }

  @override
  void stop() {
    requests.ints[0] = steps;
    ask(note);
  }
}

final class BadPart extends WorkPart {
  BadPart() {
    throw StateError('the constructor throws');
  }
}

final class BadStartPart extends WorkPart {
  @override
  void start() => throw StateError('the start throws');
}

final class HangingPart extends WorkPart {
  HangingPart() {
    while (true) {
      sum++;
    }
  }
}

/// Keeps the import of dart:ffi, which programs commonly have.
final pointerBytes = sizeOf<IntPtr>();
