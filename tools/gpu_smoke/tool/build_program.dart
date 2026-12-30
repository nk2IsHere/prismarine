// Builds the kernel file of program/smoke_program.dart for programs.dart.
// `dart run tool/build_program.dart <out folder of the engine> <kernel file>`
import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_programs/compile.dart';

Future<void> main(List<String> arguments) async {
  final [engine, kernel] = arguments;
  await buildProgramKernel(
    source: File.fromUri(
      Platform.script.resolve('../program/smoke_program.dart'),
    ),
    kernel: File(kernel),
    dartSdk: DartSdk.directory,
    platform: File('$engine/flutter_patched_sdk/platform_strong.dill'),
    packages: File.fromUri(Isolate.packageConfigSync!),
  );
  print('${File(kernel).lengthSync()} bytes in $kernel');
}
