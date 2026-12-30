# prismarine_programs

The package runs a Dart program inside an app that was compiled apart from it. `package:prismarine_programs/host.dart`
is the side of the app, `program.dart` the side of the program and `compile.dart` the compile steps.

## The end of the app

The Dart VM waits without end for a part that is alive when it shuts down. The isolate of a part has no event loop and
does not get the VM's order to end. Flutter's embedders for macOS, Windows and Linux shut the VM down when their
engine closes. An app therefore leaves its parts first or ends by `exit`, also for a closed window. `HostPart` has a
native finalizer that writes one line to the standard error output when its isolate ends without `leave`, with the
name of the part. An engine that shuts down ends these isolates first, thus the line comes before the wait.

## A call

A program is an isolate group of its own in the process of the app. It has its own heap and shares no Dart object with
the app. Each part that an isolate joins is an isolate of the program without an event loop, made by `Isolate.create`.

The app's thread runs the part. The Rust crate of the package has the one function that does it. It leaves the isolate
of the caller with `Dart_ExitIsolate`, enters the isolate of the part with `Dart_EnterIsolate`, calls it through a
`NativeCallable.isolateLocal` and goes back the same way. A request is the same call in the other direction in the
middle of the first. The functions of the VM come from the table of `NativeApi.initializeApiDLData`.

These times are from 1,000 frames of a game on Linux with a load of 8 to 14, in microseconds. The step moves a crowd
of 56 bodies. All ways ran in every frame and gave the same bits.

| Way | p50 | p99 | Most |
|---|---|---|---|
| Built into the app | 41 | 57 | 453 |
| Program on the thread of the caller, as here | 40 | 68 | 191 |
| Program on a thread of its own, woken by a semaphore | 64 | 975 | 3,676 |

The app can call the part again while it serves a request, such as for a script that the part started and that asks
the part something. Up to eight calls run inside one another. The next one throws a `StateError` in the app. One
request takes about 0.4 µs and one with a call inside about 0.7 µs, on an Apple M2 Pro.

The VM unwinds a part that ends in an inner call in two pieces. It stops at the native frames between the calls and
goes on when the request returns to the outer call. The second piece needs a zone, which the thread of a part does not
have, and Dart 3.13.5 reads through a null pointer there. `prismarine_programs_ask` opens a scope of the native
interface for this case, which brings a zone. `prismarine_programs_call` closes it.

An empty call takes about 2 µs. Garbage costs more in a program than in the app. With 256 KB of it in each step the
p99 of that step was 695 µs in the program and 272 µs in the app, in the same game on Linux. Keep the storage of a
step between the calls. `dart run benchmark/bench.dart` in the package times an empty step, the crowd, 100 requests
and garbage beside the same work built into the app.

## Memory

A part has a header of 64-bit slots, a buffer for the text of an exception and three areas, `input`, `output` and
`requests`. A call inside a request has three areas of its own, `HostPart.inner`, which the first such call allocates.
The outer call finds its own as they were. `lib/src/area.dart` has the layout and its number `borderLayout`, which
goes up with each change of it. A program built with another number does not start.

The app allocates and frees all of it. An area moves when it grows. Both sides then take new lists over it. A step
keeps the size of its areas, since growing allocates. A call other than a step can grow the output, such as the save
of a state.

## Time limits

The app sets the limit of a call and its number as the running clock in the header. The clock is 0 between the calls
and while the app serves a request, thus the work of the app does not count. An inner call has a clock and a limit of
its own. An isolate of the app, the watcher, looks at the headers every 25 ms. It ends a part with `Isolate.kill` when
the clock of a call has run longer than its limit. A call that takes 40 times its limit with all its requests is ended
too, which stops a part that asks for slow work without end. A loop of Dart code obeys within some milliseconds and
the caller runs its own isolate again. One look counts at most 25 ms, which keeps a part alive through a sleep of the
computer or a pause of the process.

Native code does not obey. The call then returns when the native code does and the part is ended afterwards.

The JIT has no limits. The VM of Dart 3.13.5 crashes when it unwinds a killed loop through an `isolateLocal` callback
in the JIT, for each of four kinds of loop. Compiled code ends all of them. The first call in the JIT also compiles
the part, which takes longer than a short limit. Do not turn the limits on there.

## Starting

`Isolate.spawnUri` runs the library of a program with patch 0057 of the
[engine](../../third_party/flutter_engine/README.md). Feature bit 33554432 shows the patch. Without it
`Isolate.spawnUri` of Flutter runs the `main` of the app a second time. Every debug build does the same.
`Program.start` checks the bit first and starts nothing without it. An app without Flutter needs no patch.

The block of a program counts the parts that isolates have joined. A program that is stopped ends when the count is 0,
which also covers an isolate that joins at the same moment. The program keeps one plain isolate besides its `main`,
which holds it loaded until its last part has left. The watcher ends both.

A kernel file for the compiler ends the VM of the JIT. One for the JIT stops the compiler. `kernelKind` gives the kind
of a file and each side refuses the wrong one.

The engine of Flutter ends the process when it starts a program that was built without the libraries of Flutter.
`ProgramCompiler` refuses such a kernel file in a Flutter app.

A program for the tools of an app that run under `dart run` is a second, small kernel file, built with `forJit`.

macOS checks a library at its first load, which took 50 to 180 ms. `ProgramCompiler` loads a new library once for this
reason. A program then starts in 2 to 4 ms. It writes a library under another name first and renames it. macOS ends a
process that loads a library written over an older one.

## Experimental parts of Dart

`Isolate.create`, `Isolate.runSync` and `Isolate.shutdownSync` are new in Dart 3.13. The functions of the native table
are public. `NativeCallable.isolateGroupBound` is documented as experimental. The package uses it to make a part and
to end it, not in a call. Two exports in the patch of the engine would take its place, over
`Dart_CreateIsolateInGroup` and `Dart_ShutdownIsolate` of the VM.

## Checks

- `dart test` in `packages/prismarine_programs`. `cases.dart` holds the cases that every part passes. They run on a
  part in the isolate of the test, on a program in the JIT from its source and from its kernel file and on a compiled
  program in a compiled app that `compiled_test.dart` builds. The compiled app also ends parts that hang.
- `cargo test` and `cargo clippy --all-targets` in `packages/prismarine_programs/native`.
- `tools/gpu_smoke` with `--program=<library>` starts a program on the engine of Flutter.
