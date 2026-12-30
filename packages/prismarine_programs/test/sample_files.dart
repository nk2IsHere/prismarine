// The kernel files of the sample for the tests.
import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_programs/compile.dart';

final _package = Directory.fromUri(
  Isolate.resolvePackageUriSync(
    Uri.parse('package:prismarine_programs/host.dart'),
  )!.resolve('..'),
);

final sampleSource = File('${_package.path}test/programs/sample.dart');

/// Builds [kernel] from the sample.
Future<File> buildSample(File kernel, {bool forJit = false}) async {
  await buildProgramKernel(
    source: sampleSource,
    kernel: kernel,
    dartSdk: DartSdk.directory,
    platform: forJit ? DartSdk.jitPlatform : DartSdk.platform,
    packages: File.fromUri(Isolate.packageConfigSync!),
    flutter: false,
    forJit: forJit,
  );
  return kernel;
}
