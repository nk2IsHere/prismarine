import 'dart:io';

import 'package:prismarine_cook/prismarine_cook.dart';
import 'package:test/test.dart';

late String tmp;

String write(String rel, String text) {
  final f = File('$tmp/$rel')..createSync(recursive: true);
  f.writeAsStringSync(text);
  return f.path;
}

// A stand-in for impellerc that writes the file of its `--sl=` argument and
// counts its runs in `runs.txt`. [version] changes its bytes.
String fakeImpellerc(String version) {
  final path = write(
    'bin/impellerc',
    '#!/bin/sh\n'
        '# $version\n'
        'echo run >> "$tmp/runs.txt"\n'
        'for a; do case \$a in --sl=*) echo bundle > "\${a#--sl=}";; esac; done\n',
  );
  Process.runSync('chmod', ['+x', path]);
  return path;
}

int runs() {
  final f = File('$tmp/runs.txt');
  return f.existsSync() ? f.readAsLinesSync().length : 0;
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('shader_key').path;
    write('app/pubspec.yaml', 'name: demo\n');
    write('app/prismarine.yaml', '''
shaders:
  features:
    manifest: features.json
    out: gen/features.shaderbundle
''');
    write('app/features.json', '{"A": {"type": "vertex", "file": "s/a.vert"}}');
    write('app/s/a.vert', 'void main() {}\n');
  });
  tearDown(() => Directory(tmp).deleteSync(recursive: true));

  test('the key holds the code of the cook and the bytes of impellerc', () {
    final p = Project.load('$tmp/app')!;
    final e = p.shaders.single;
    final imp = write('bin/impellerc', 'one');
    final key = shaderKey(p, e, imp);
    expect(shaderKey(p, e, imp), key);
    expect(shaderKey(p, e, imp, code: shaderCookCode), key);
    expect(shaderKey(p, e, imp, code: 'another'), isNot(key));
    write('bin/impellerc', 'second');
    expect(shaderKey(p, e, imp), isNot(key));
  });

  test('a stamp of other cook code is stale and one of this code current', () {
    final p = Project.load('$tmp/app')!;
    final e = p.shaders.single;
    final imp = write('bin/impellerc', 'one');
    write('app/gen/features.shaderbundle', 'bundle');
    shaderStamp(p, e).write(shaderKey(p, e, imp, code: 'older cook'));
    expect(shadersCurrent(p, e, imp), isFalse);
    shaderStamp(p, e).write(shaderKey(p, e, imp));
    expect(shadersCurrent(p, e, imp), isTrue);
  });

  test(
    'a cook after a change of the cook code or of impellerc runs once',
    () async {
      final p = Project.load('$tmp/app')!;
      final e = p.shaders.single;
      var imp = fakeImpellerc('one');
      write('app/gen/features.shaderbundle', 'old bundle');
      shaderStamp(p, e).write(shaderKey(p, e, imp, code: 'older cook'));
      expect((await cookShaders(p, e, impellerc: imp)).current, isFalse);
      expect(runs(), 1);
      expect((await cookShaders(p, e, impellerc: imp)).current, isTrue);
      expect(runs(), 1);
      imp = fakeImpellerc('second');
      expect((await cookShaders(p, e, impellerc: imp)).current, isFalse);
      expect((await cookShaders(p, e, impellerc: imp)).current, isTrue);
      expect(runs(), 2);
    },
    testOn: '!windows',
  );
}
