// A program in the JIT, from its source and from its kernel file. These
// tests run in the JIT themselves.
import 'dart:io';

import 'package:prismarine_programs/host.dart';
import 'package:test/test.dart';

import 'cases.dart';
import 'sample_files.dart';

void main() {
  late Directory folder;
  setUpAll(() => folder = Directory.systemTemp.createTempSync('programs'));
  tearDownAll(() => folder.deleteSync(recursive: true));

  for (final kind in ['source', 'kernel']) {
    group(kind, () {
      late Program program;
      var file = sampleSource;
      setUpAll(() async {
        if (kind == 'kernel') {
          file = File('${folder.path}/sample.dill');
          await buildSample(file, forJit: true);
        }
      });
      setUp(() async => program = await Program.start(file, api: 1));
      tearDown(() => program.stop());

      partCases(
        (host) => program.handle.join(
          'work',
          input: 64,
          output: 64,
          requests: 64,
          onAsk: host.serve,
          onLog: host.log.add,
        ),
      );
    });
  }

  test(
    'a kernel file for the compiler is refused, which would end the VM',
    () async {
      final kernel = File('${folder.path}/compiled.dill');
      await buildSample(kernel);
      await expectLater(
        Program.start(kernel, api: 1),
        throwsA(
          isA<ProgramException>().having(
            (e) => e.reason,
            'reason',
            contains('kernel file for the compiler'),
          ),
        ),
      );
    },
  );
}
