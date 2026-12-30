import 'dart:io';

import 'package:prismarine_programs/host.dart';
import 'package:test/test.dart';

const _bit = 33554432;

ProgramSupport _support({
  bool flutter = true,
  bool compiled = true,
  int? features = _bit | 1,
}) => ProgramSupport(flutter: flutter, compiled: compiled, features: features);

void main() {
  test('a compiled app on the patched engine starts programs', () {
    expect(_support().refusal, isNull);
    expect(_support(flutter: false, features: null).refusal, isNull);
    expect(
      _support(flutter: false, compiled: false, features: null).refusal,
      isNull,
    );
  });

  test('every other app gets its reason', () {
    expect(_support(compiled: false).refusal, contains('debug build'));
    expect(_support(features: null).refusal, contains('stock engine'));
    expect(_support(features: _bit - 1).refusal, contains('older'));
  });

  test('nothing starts without the bit', () async {
    final folder = Directory.systemTemp.createTempSync('programs');
    addTearDown(() => folder.deleteSync(recursive: true));
    final mark = File('${folder.path}/ran');
    final program = File('${folder.path}/program.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "void main() => File(r'${mark.path}').writeAsStringSync('');\n",
      );
    // The same program does run where nothing refuses.
    await expectLater(
      Program.start(program, api: 1, support: _support(features: 1)),
      throwsA(isA<ProgramException>()),
    );
    expect(mark.existsSync(), isFalse);
    await expectLater(
      Program.start(program, api: 1),
      throwsA(
        isA<ProgramException>().having(
          (e) => e.reason,
          'reason',
          contains('without runProgram'),
        ),
      ),
    );
    expect(mark.existsSync(), isTrue);
  });
}
