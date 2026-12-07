import 'dart:io';

import 'package:prismarine_shaders/prismarine_shaders.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('source_hash'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String rel, String text) => File('${tmp.path}/$rel')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  // Resolves `package:demo/` to the folder [lib] under the test's folder.
  String hash(String lib, [List<String> uris = const ['package:demo/']]) =>
      dartSourceHash(
        uris,
        resolve: (u) => u.pathSegments.first == 'demo'
            ? Uri.file('${tmp.path}/$lib/${u.pathSegments.skip(1).join('/')}')
            : null,
      );

  test('a changed source changes the hash and a copy elsewhere does not', () {
    write('a/lib/x.dart', 'int x = 1;\n');
    write('a/lib/src/y.dart', 'int y = 2;\n');
    write('a/lib/notes.txt', 'not a source');
    final first = hash('a/lib');
    expect(hash('a/lib'), first);
    write('b/lib/x.dart', 'int x = 1;\n');
    write('b/lib/src/y.dart', 'int y = 2;\r\n');
    expect(hash('b/lib'), first);
    write('a/lib/notes.txt', 'changed');
    expect(hash('a/lib'), first);
    write('a/lib/src/y.dart', 'int y = 3;\n');
    expect(hash('a/lib'), isNot(first));
  });

  test('a moved source changes the hash', () {
    write('a/lib/x.dart', 'int x = 1;\n');
    write('b/lib/src/x.dart', 'int x = 1;\n');
    expect(hash('a/lib'), isNot(hash('b/lib')));
  });

  test('a single file is hashed alone', () {
    write('a/lib/x.dart', 'int x = 1;\n');
    write('a/lib/y.dart', 'int y = 2;\n');
    final one = hash('a/lib', ['package:demo/x.dart']);
    write('a/lib/y.dart', 'int y = 3;\n');
    expect(hash('a/lib', ['package:demo/x.dart']), one);
  });

  test('a package of the running program resolves', () {
    final h = dartSourceHash(['package:prismarine_shaders/']);
    expect(h, hasLength(64));
    expect(dartSourceHash(['package:prismarine_shaders/']), h);
    expect(
      () => dartSourceHash(['package:no_such_package/']),
      throwsStateError,
    );
  });

  test('a compiled program without a package config hashes its own file', () {
    final a = dartSourceHash([
      'package:prismarine_shaders/',
    ], packageConfig: () => null);
    expect(a, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(
      dartSourceHash(['package:no_such_package/'], packageConfig: () => null),
      a,
    );
    expect(a, programHash());
  });
}
