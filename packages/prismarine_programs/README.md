# prismarine_programs

prismarine_programs runs a Dart program inside your app that was compiled apart from it, such as a mod. The program is
a file beside the app. Your app compiles it once on the computer of the player and calls it on its own thread, at the
speed of the code built into the app. The details are on [the area page](../../docs/areas/programs.md).

## Before you use it

**Leave every part before the engine shuts down, or end your app by `exit`.** The Dart VM waits without end for a part
that is alive when it shuts down. Flutter shuts it down when the window closes. Your app then hangs. Call `exit` in
`onExitRequested` of `AppLifecycleListener` in place of the answer `AppExitResponse.exit`. An isolate that ends
without leaving its part is reported in one line on the standard error output.

**A program can do anything that your app can do.** It reads files and uses the network. The package keeps a program
with a mistake from stopping your app. It does not protect the player from a program that means harm. Ask the player
before you compile or start one of a stranger. The package replaces `exit` in a program by an exception for the same
reason, against mistakes and not against intent.

**A program that hangs in native code hangs your app.** Your own thread runs it. The package can only end Dart code.

## The program

A program calls `runProgram` in its `main` with its parts. A part extends `ProgramPart`. Its `step` is the usual call.
`call` takes the other calls by their numbers, such as the save of a state. A part reads `input`, writes `output` and
sends a request to the app with `ask`, which returns the answer in the middle of the call. The number `api` is the one
of your interface. A program with another number does not start.

A part has no event loop. Futures and timers do not run in it. The `main` of the program has one and runs on a thread
of its own beside the app, for files and other long work.

This is the program of the example, [`example/lights/program.dart`](example/lights/program.dart):

```dart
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
```

## The app

`Program.start` loads the program. `program.handle` can be sent to other isolates. The isolate that calls a part joins
it with `join`, as often as it needs one. Each has a state and memory of its own. `step` and `call` return `done`,
`threw` or `ended`. The text and the stack of every exception go to `onLog`.

A call has a time limit, 250 ms by default. A part that takes longer is ended and its program with it. The time in
which your app serves a request does not count. A program also
ends when a part throws in three calls in a row. `endReason` has the reason.

Your app may call the part while it serves a request of it. Such a call has the areas of `part.inner`. Write its input
there, call the part and read its output there.

An area grows with `reserve` between two calls. A part can make room in its output in every call but a step.

[`example/example.dart`](example/example.dart):

```dart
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
```

## Compiling

`buildProgramKernel` makes the kernel file, which is the same for every system and CPU. It is the file that you give
to others. `ProgramCompiler` makes a library for this computer from it with the `gen_snapshot` of your engine, which
your app has to bring along. It keeps the library until the kernel file or the engine changes.

Flutter needs an engine with patch 0057 of prismarine. `ProgramSupport.current.refusal` gives the reason where the app
cannot start programs. A debug build is one of these cases.

Under `dart run`, `Program.start` takes the source of the program or a kernel file built with `forJit`. It has no time
limits there. A test makes a part in its own isolate with `HostPart.direct` and needs no program at all.

## Platforms

The package runs on macOS and Linux. Its tests pass on an Apple M2 Pro and on Linux x64. It has the code for Windows and
has not run there. The build hook needs Rust.
