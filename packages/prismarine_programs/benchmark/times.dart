// Times the calls of a compiled program frame by frame beside the same work
// built into the app. bench.dart builds and runs it.
import 'dart:io';

import 'package:prismarine_programs/host.dart';

import 'crowd.dart';

Future<void> main(List<String> arguments) async {
  final frames = int.parse(arguments[1]);
  final clock = Stopwatch()..start();
  final program = await Program.start(File(arguments[0]), api: 1);
  print('program started in ${clock.elapsedMicroseconds} us');
  clock.reset();
  var inside = false;
  late final HostPart part;
  part = program.handle.join(
    'crowd',
    input: 64,
    output: 8192,
    onAsk: (number) => inside && part.call(3) != ProgramCall.done ? 0 : number,
    onLog: print,
  );
  print('part made in ${clock.elapsedMicroseconds} us');

  final mine = List.filled(1024, 0.0);
  Future<void> compare(
    String what,
    int size,
    void Function() builtIn,
    ProgramCall Function() inProgram,
  ) async {
    part.input.ints[0] = size;
    final times = [List.filled(frames, 0), List.filled(frames, 0)];
    for (var i = 0; i < frames; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      for (var k = 0; k < 2; k++) {
        final way = (i + k) % 2;
        clock.reset();
        if (way == 0) {
          builtIn();
        } else if (inProgram() != ProgramCall.done) {
          throw StateError('${part.endReason}');
        }
        times[way][i] = clock.elapsedTicks;
      }
    }
    print('$what, $frames frames, in microseconds');
    print('  built in    ${_show(times[0], clock.frequency)}');
    print('  in program  ${_show(times[1], clock.frequency)}');
  }

  for (final bodies in [0, 56]) {
    fillCrowd(mine, bodies);
    fillCrowd(part.output.floats, bodies);
    await compare(
      'a step of $bodies bodies',
      bodies,
      () => stepCrowd(mine, bodies, 1 / 60),
      part.step,
    );
    for (var i = 0; i < (bodies + 1) * stride; i++) {
      if (mine[i] != part.output.floats[i]) throw StateError('other bits');
    }
  }
  var sum = 0;
  await compare('100 requests', 100, () {
    for (var i = 100; i > 0; i--) {
      sum += i;
    }
  }, () => part.call(2));
  inside = true;
  await compare('100 requests with a call inside', 100, () {
    for (var i = 100; i > 0; i--) {
      sum += i;
    }
  }, () => part.call(2));
  inside = false;
  await compare(
    '256 KB of garbage',
    256,
    () => sum += makeGarbage(256),
    () => part.call(1),
  );
  part.leave();
  await program.stop();
  exit(sum == 0 ? 1 : 0);
}

String _show(List<int> ticks, int frequency) {
  final sorted = [...ticks]..sort();
  String at(double share) {
    final index = (sorted.length * share).floor();
    final last = sorted.length - 1;
    final micros = sorted[index < last ? index : last] * 1e6 / frequency;
    return micros.toStringAsFixed(1).padLeft(8);
  }

  return 'p50 ${at(0.5)}  p99 ${at(0.99)}  most ${at(1)}';
}
