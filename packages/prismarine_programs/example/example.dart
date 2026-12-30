import 'dart:io';

import 'package:prismarine_programs/host.dart';

/// Starts the program beside this file and runs one step of its part.
Future<void> main() async {
  final program = await Program.start(
    File.fromUri(Platform.script.resolve('lights/program.dart')),
    api: 1,
    onLog: print,
  );
  final lights = program.handle.join(
    'lights',
    input: 8,
    output: 4 * 8,
    onAsk: (light) => light.isEven ? 1 : 0,
    onLog: print,
  );
  lights.input.ints[0] = 4;
  switch (lights.step()) {
    case ProgramCall.done:
      print(lights.output.floats.sublist(0, 4));
    case ProgramCall.threw:
      print('no change in this step');
    case ProgramCall.ended:
      print('the program ended: ${lights.endReason}');
  }
  lights.leave();
  await program.stop();
}
