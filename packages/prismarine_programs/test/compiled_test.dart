// Builds the app of the tests and the sample ahead of time, each alone, and
// runs the app's own tests in it.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:prismarine_programs/compile.dart';
import 'package:test/test.dart';

import 'sample_files.dart';

void main() {
  late Directory folder;
  late File library;
  late String app;
  setUpAll(() async {
    folder = Directory.systemTemp.createTempSync('programs');
    final kernel = File('${folder.path}/sample.dill');
    await buildSample(kernel);
    library = await ProgramCompiler(
      genSnapshot: DartSdk.genSnapshot,
      cache: Directory('${folder.path}/cache'),
    ).compile(kernel);
    final built = await Process.run(Platform.resolvedExecutable, [
      'build', 'cli', '-t', 'test/programs/app.dart', //
      '-o', '${folder.path}/app',
    ]);
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
    app =
        '${folder.path}/app/bundle/bin/'
        'app${Platform.isWindows ? '.exe' : ''}';
  });
  tearDownAll(() => folder.deleteSync(recursive: true));

  test('the app passes its tests and ends', () async {
    final process = await Process.start(app, [library.path, folder.path]);
    final output = StringBuffer();
    final read = Future.wait([
      process.stdout.transform(systemEncoding.decoder).forEach(output.write),
      process.stderr.transform(systemEncoding.decoder).forEach(output.write),
    ]);
    final code = await process.exitCode.timeout(
      const Duration(minutes: 2),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await read;
    expect(code, 0, reason: '$output');
    expect('$output', contains('All tests passed!'));
  });

  test('a part that its isolate did not leave is reported', () async {
    final result = await Process.run(app, [library.path, 'abandon']);
    expect(result.exitCode, 0);
    expect(result.stderr, contains('gave up the part work without leaving'));
  });
}
