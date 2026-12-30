// The program that programs.dart starts. tool/build_program.dart builds it.
import 'package:prismarine_programs/program.dart';

void main(List<String> arguments, Object? start) =>
    runProgram(start, api: 1, parts: {'sum': SumPart.new});

final class SumPart extends ProgramPart {
  /// Adds the input's numbers up. The app doubles each of them on request.
  @override
  void step() {
    var sum = 0.0;
    for (var i = 0; i < input.used >> 3; i++) {
      sum += input.floats[i] * ask(2);
    }
    output.floats[0] = sum;
  }

  @override
  int call(int number) {
    if (number == 1) throw StateError('smoke');
    var turns = 0;
    while (true) {
      turns++;
      if (turns < 0) return turns;
    }
  }
}
