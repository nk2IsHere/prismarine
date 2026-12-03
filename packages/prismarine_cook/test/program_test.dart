import 'package:prismarine_cook/prismarine_cook.dart';
import 'package:test/test.dart';

void main() {
  group('macOS and Linux', () {
    String resolve(String p) => resolveProgram(
      p,
      appDir: '/home/u/game/app',
      windows: false,
      exists: (_) => true,
    );

    test('a program on PATH stays as it is', () {
      expect(resolve('dart'), 'dart');
    });

    test('a relative program is in the app folder', () {
      expect(
        resolve('build/tool/bundle/bin/tool'),
        '/home/u/game/app/build/tool/bundle/bin/tool',
      );
      expect(resolve('./run.sh'), '/home/u/game/app/./run.sh');
    });

    test('an absolute program stays as it is and gets no .exe', () {
      expect(resolve('/usr/bin/make'), '/usr/bin/make');
    });
  });

  group('Windows', () {
    final files = <String>{
      r'F:\game\app\build\tool\bundle\bin\tool.exe',
      r'C:\tools\make.exe',
    };
    String resolve(String p, {String appDir = r'F:\game\app'}) =>
        resolveProgram(
          p,
          appDir: appDir,
          windows: true,
          exists: files.contains,
        );

    test('a program on PATH stays as it is', () {
      expect(resolve('dart'), 'dart');
    });

    test('a relative program is in the app folder with backslashes', () {
      expect(
        resolve('build/tool/bundle/bin/tool'),
        r'F:\game\app\build\tool\bundle\bin\tool.exe',
      );
      expect(
        resolve(r'build\tool\bundle\bin\tool'),
        r'F:\game\app\build\tool\bundle\bin\tool.exe',
      );
    });

    test('an app folder with forward slashes gets backslashes', () {
      expect(
        resolve('build/tool/bundle/bin/tool', appDir: 'F:/game/app'),
        r'F:\game\app\build\tool\bundle\bin\tool.exe',
      );
    });

    test('.exe is added only when that file exists', () {
      expect(resolve('build/other'), r'F:\game\app\build\other');
    });

    test('a program with an extension keeps it', () {
      expect(resolve('tool/run.bat'), r'F:\game\app\tool\run.bat');
    });

    test('an absolute program keeps its drive', () {
      expect(resolve('C:/tools/make'), r'C:\tools\make.exe');
      expect(resolve(r'C:\tools\make'), r'C:\tools\make.exe');
      expect(resolve(r'\\server\share\x.cmd'), r'\\server\share\x.cmd');
    });
  });

  test('a command keeps its arguments', () {
    expect(
      resolveCommand(
        ['build/bin/tool', 'game', 'a/b'],
        appDir: '/app',
        windows: false,
      ),
      ['/app/build/bin/tool', 'game', 'a/b'],
    );
  });
}
