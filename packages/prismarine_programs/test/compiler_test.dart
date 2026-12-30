@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:prismarine_programs/compile.dart';
import 'package:test/test.dart';

import 'sample_files.dart';

void main() {
  late Directory folder;
  late File kernel;
  setUpAll(() async {
    folder = Directory.systemTemp.createTempSync('programs');
    kernel = File('${folder.path}/sample.dill');
    await buildSample(kernel);
  });
  tearDownAll(() => folder.deleteSync(recursive: true));

  ProgramCompiler compiler(String cache, {File? tool}) => ProgramCompiler(
    genSnapshot: tool ?? DartSdk.genSnapshot,
    cache: Directory('${folder.path}/$cache'),
  );

  List<String> files(String cache) => [
    for (final file in Directory('${folder.path}/$cache').listSync())
      file.uri.pathSegments.last,
  ];

  test('a kernel file compiles once and stays in the cache', () async {
    final first = compiler('once');
    expect(await first.cached(kernel), isNull);
    final [library, same] = await Future.wait([
      first.compile(kernel),
      first.compile(kernel),
    ]);
    expect(same.path, library.path);
    final time = library.lastModifiedSync();
    final again = await compiler('once').compile(kernel);
    expect(again.path, library.path);
    expect(again.lastModifiedSync(), time);
    expect((await first.cached(kernel))?.path, library.path);
    expect(files('once'), hasLength(1), reason: 'no part file stays');
  });

  test('folders with spaces and with any letters are no problem', () async {
    final other = Directory('${folder.path}/Zoë Żółć 名前')..createSync();
    final file = kernel.copySync('${other.path}/my program.dill');
    final compiler = ProgramCompiler(
      genSnapshot: DartSdk.genSnapshot,
      cache: Directory('${other.path}/the cache'),
    );
    final library = await compiler.compile(file);
    expect(library.lengthSync(), greaterThan(100000));
    expect(library.parent.listSync(), hasLength(1), reason: 'no part stays');
    final plain = await ProgramCompiler(
      genSnapshot: DartSdk.genSnapshot,
      cache: Directory('${folder.path}/plain'),
    ).compile(kernel);
    expect(library.uri.pathSegments.last, plain.uri.pathSegments.last);
  });

  test('a kernel file holds no source text', () {
    final text = String.fromCharCodes(kernel.readAsBytesSync());
    expect(text, isNot(contains('The program of the tests. Its parts')));
    expect(text, contains('minus seven'));
  });

  test('a kernel file holds no path of this computer', () {
    final text = String.fromCharCodes(kernel.readAsBytesSync());
    expect(text, contains('program:///prismarine_programs/test/programs/'));
    expect(text, isNot(contains(Directory.current.parent.path)));
    expect(text, isNot(contains(folder.path)));
  });

  test('another engine gets another library', () async {
    final other = File(
      '${folder.path}/other-${DartSdk.genSnapshot.uri.pathSegments.last}',
    )..writeAsBytesSync([...DartSdk.genSnapshot.readAsBytesSync(), 0]);
    final mine = compiler('engines'), theirs = compiler('engines', tool: other);
    final library = await mine.compile(kernel);
    expect(await theirs.cached(kernel), isNull);
    expect(library.existsSync(), isTrue);
  });

  test('what does not compile gives the reason and leaves nothing', () async {
    final broken = File('${folder.path}/broken.dill')
      ..writeAsStringSync('no kernel');
    await expectLater(
      compiler('broken').compile(broken),
      throwsA(
        isA<CompileException>().having(
          (e) => e.reason,
          'reason',
          contains('is no kernel file'),
        ),
      ),
    );
    // The bytes 8 to 17 are the hash of the Dart that built the file.
    final old = File('${folder.path}/old.dill')
      ..writeAsBytesSync(kernel.readAsBytesSync()..[9] ^= 1);
    await expectLater(
      compiler('broken').compile(old),
      throwsA(
        isA<CompileException>().having(
          (e) => e.reason,
          'reason',
          contains('old.dill does not compile'),
        ),
      ),
    );
    expect(files('broken'), isEmpty);
    await expectLater(
      compiler('broken').compile(File('${folder.path}/none.dill')),
      throwsA(isA<CompileException>()),
    );
    await expectLater(
      compiler('broken', tool: File('${folder.path}/none')).compile(kernel),
      throwsA(isA<CompileException>()),
    );
  });

  test('a Flutter app takes no program without the libraries of Flutter', () {
    final app = ProgramCompiler(
      genSnapshot: DartSdk.genSnapshot,
      cache: Directory('${folder.path}/flutter'),
      flutter: true,
    );
    expect(
      app.compile(kernel),
      throwsA(
        isA<CompileException>().having(
          (e) => e.reason,
          'reason',
          contains('without the libraries of Flutter'),
        ),
      ),
    );
  });

  test('a cache that takes no files gives the reason', () async {
    File('${folder.path}/file').writeAsStringSync('');
    await expectLater(
      compiler('file').compile(kernel),
      throwsA(
        isA<CompileException>().having(
          (e) => e.reason,
          'reason',
          contains('takes no library'),
        ),
      ),
    );
  });

  test('a program with an error gives the message of the compiler', () async {
    final source = File('${folder.path}/bad.dart')
      ..writeAsStringSync('void main() => nothing();');
    final packages = File('${folder.path}/package_config.json')
      ..writeAsStringSync(
        '{"configVersion": 2, "packages": [{"name": "bad", "rootUri": "."}]}',
      );
    await expectLater(
      buildProgramKernel(
        source: source,
        kernel: File('${folder.path}/bad.dill'),
        dartSdk: DartSdk.directory,
        platform: DartSdk.platform,
        packages: packages,
        flutter: false,
      ),
      throwsA(
        isA<CompileException>().having(
          (e) => e.reason,
          'reason',
          contains("Method not found: 'nothing'"),
        ),
      ),
    );
  });
}
