// The program of the benchmark. bench.dart compiles and starts it.
import 'package:prismarine_programs/program.dart';

import 'crowd.dart';

void main(List<String> args, Object? start) =>
    runProgram(start, api: 1, parts: {'crowd': CrowdPart.new});

final class CrowdPart extends ProgramPart {
  /// Moves the crowd in the output. Its size is the input's first number.
  @override
  void step() => stepCrowd(output.floats, input.ints[0], 1 / 60);

  @override
  int call(int number) {
    if (number == 1) return makeGarbage(input.ints[0]);
    if (number == 3) return 1;
    var sum = 0;
    for (var i = input.ints[0]; i > 0; i--) {
      sum += ask(i);
    }
    return sum;
  }
}
