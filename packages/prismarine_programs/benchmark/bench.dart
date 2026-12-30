// Compiles the program and the app of the benchmark, each alone, and runs
// the app. `dart run benchmark/bench.dart [frames]`, 3,000 frames by default.
import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_programs/compile.dart';

Future<void> main(List<String> arguments) async {
  final here = Platform.script;
  final folder = Directory.systemTemp.createTempSync('programs');
  try {
    final kernel = File('${folder.path}/program.dill');
    await buildProgramKernel(
      source: File.fromUri(here.resolve('program.dart')),
      kernel: kernel,
      dartSdk: DartSdk.directory,
      platform: DartSdk.platform,
      packages: File.fromUri(Isolate.packageConfigSync!),
      flutter: false,
    );
    final clock = Stopwatch()..start();
    final library = await ProgramCompiler(
      genSnapshot: DartSdk.genSnapshot,
      cache: Directory('${folder.path}/cache'),
    ).compile(kernel);
    print(
      'compiled ${kernel.lengthSync()} bytes to ${library.lengthSync()} in '
      '${clock.elapsedMilliseconds} ms',
    );
    final built = await Process.run(Platform.resolvedExecutable, [
      'build', 'cli', //
      '-t', File.fromUri(here.resolve('times.dart')).path,
      '-o', '${folder.path}/app',
    ]);
    if (built.exitCode != 0) throw StateError('${built.stdout}${built.stderr}');
    final app = '${folder.path}/app/bundle/bin/times';
    final run = await Process.start(Platform.isWindows ? '$app.exe' : app, [
      library.path,
      arguments.firstOrNull ?? '3000',
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await run.exitCode;
  } finally {
    folder.deleteSync(recursive: true);
  }
}
