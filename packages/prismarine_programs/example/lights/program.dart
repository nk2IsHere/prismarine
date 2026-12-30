import 'package:prismarine_programs/program.dart';

void main(List<String> arguments, Object? start) =>
    runProgram(start, api: 1, parts: {'lights': Lights.new});

/// Dims every light that the app says is in the open.
final class Lights extends ProgramPart {
  static const inTheOpen = 0;

  @override
  void step() {
    final count = input.ints[0];
    for (var light = 0; light < count; light++) {
      output.floats[light] = ask(inTheOpen + light) == 1 ? 0.25 : 1;
    }
  }
}
