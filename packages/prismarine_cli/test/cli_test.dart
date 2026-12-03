import 'dart:io';

import 'package:prismarine_cli/prismarine_cli.dart';
import 'package:prismarine_cook/prismarine_cook.dart';
import 'package:test/test.dart';

/// A reader that answers the commands in [answers] by their joined text
/// and fails every other one.
Reader fake(Map<String, String> answers) =>
    (c) => answers[c.join(' ')];

void main() {
  late String tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cli').path);
  tearDown(() => Directory(tmp).deleteSync(recursive: true));

  final toolchain = Toolchain.find(Platform.environment);

  ToolchainChecks checks(String os, Map<String, String> answers) =>
      ToolchainChecks(
        toolchain,
        fake(answers),
        os: os,
        env: {'HOME': tmp, 'USERPROFILE': tmp},
        exists: (_) => false,
      );

  test('every missing tool of macOS is listed with its fix', () {
    final f = checks('macos', {'git --version': 'git version 2.50'}).all(null);
    final problems = {
      for (final x in f)
        if (x.problem) x.what: x.fix,
    };
    expect(problems.keys, containsAll(['Rust', 'Xcode', 'CMake']));
    expect(problems['CMake'], 'brew install cmake');
  });

  test('a CMake without the generator of Visual Studio is a problem', () {
    const vswhere =
        r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';
    const root = r'C:\VS\18\BuildTools';
    const query =
        '$vswhere -latest -products * -requires '
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property';
    ToolchainChecks windows(String help) => ToolchainChecks(
      toolchain,
      fake({
        '$query installationPath': root,
        '$query installationVersion': '18.11.12402.416',
        'cmake --help': help,
      }),
      os: 'windows',
      env: {'HOME': tmp, 'USERPROFILE': tmp},
      exists: (p) => p == vswhere,
    );
    final old = windows('  Visual Studio 17 2022 = Generates').cmake();
    expect(old.problem, true);
    expect(old.detail, contains('"Visual Studio 18 2026"'));
    expect(old.fix, contains('C++ CMake tools for Windows'));
    final ok = windows('* Visual Studio 18 2026 = Generates').cmake();
    expect(ok.problem, false);
  });

  test(
    'a flutter on PATH in a folder with a space is a problem on Windows',
    () {
      const spaced = r'C:\Users\A B\.prismarine\flutter\bin';
      ToolchainChecks windows() => ToolchainChecks(
        toolchain,
        fake(const {}),
        os: 'windows',
        env: {'HOME': tmp, 'USERPROFILE': tmp},
        exists: {
          '$spaced\\flutter.bat',
          r'F:\flutter\bin\flutter.bat',
        }.contains,
      );
      final f = windows().flutterOnPath('C:/tools;$spaced;F:/x')!;
      expect(f.problem, isTrue);
      expect(f.detail, contains(spaced));
      final first = windows().flutterOnPath(r'F:\flutter\bin;' + spaced)!;
      expect(first.problem, isFalse);
      expect(first.detail, r'in F:\flutter\bin');
      expect(checks('macos', const {}).flutterOnPath(spaced), isNull);
    },
  );

  test('a missing Rust target gives the rustup line', () {
    final f = checks('macos', {
      'cargo --version': 'cargo 1.88.0',
      'rustup target list --installed': 'aarch64-apple-darwin\n',
    }).rust();
    expect(f.last.problem, true);
    expect(f.last.fix, 'rustup target add x86_64-apple-darwin');
  });

  test('rustup outside the home folder is a problem for build hooks', () {
    final f = ToolchainChecks(
      toolchain,
      fake({'cargo --version': 'cargo 1.88.0'}),
      os: 'linux',
      env: {'HOME': tmp, 'RUSTUP_HOME': '/opt/rustup'},
      exists: (_) => false,
    ).rust();
    expect(f.single.fix, 'ln -s "/opt/rustup" ~/.rustup');
  });

  test('missing Linux packages are one apt line', () {
    final f = checks('linux', {
      'ninja --version': '1.12',
      'pkg-config --version': '1.8',
      'xz --version': 'xz 5',
      'pkg-config --exists gtk+-3.0': '',
    }).linuxPackages();
    expect(f.single.fix, 'sudo apt install clang libasound2-dev liblzma-dev');
  });

  test('an SDK of another engine revision is a problem', () {
    final r = EngineRelease('engine-000000000000-prismarine1', '/x/RELEASE');
    final f = checks('linux', const {}).flutter(r);
    expect(f.problem, toolchain.flutterRoot != null);
  });

  test('the repository of the releases comes from a private config', () {
    File('$tmp/private/config/engine.env')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '# releases\nPRISMARINE_ENGINE_REPO="someone/engine"\n',
      );
    final f = File('$tmp/p/third_party/flutter_engine/RELEASE')
      ..createSync(recursive: true)
      ..writeAsStringSync('engine-deb287481e3c-prismarine1');
    final r = EngineRelease.read(f.path);
    expect(releaseRepository(r, const {}), 'someone/engine');
    expect(
      releaseRepository(r, const {'PRISMARINE_ENGINE_REPO': 'a/b'}),
      'a/b',
    );
  });

  test('the built app follows the names of the runners', () {
    File('$tmp/macos/Runner/Configs/AppInfo.xcconfig')
      ..createSync(recursive: true)
      ..writeAsStringSync('PRODUCT_NAME = demo_app\n');
    File('$tmp/linux/CMakeLists.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('set(BINARY_NAME "demo")\n');
    expect(
      builtApp(tmp, 'macos'),
      '$tmp/build/macos/Build/Products/Release/demo_app.app/Contents/MacOS/demo_app',
    );
    expect(builtApp(tmp, 'linux'), endsWith('/release/bundle/demo'));
    expect(
      builtApp(tmp, 'macos', mode: 'profile'),
      contains('/Build/Products/Profile/demo_app.app/'),
    );
    expect(
      builtApp(tmp, 'linux', mode: 'profile'),
      endsWith('/profile/bundle/demo'),
    );
  });

  test('times have one decimal under a minute', () {
    expect(seconds(const Duration(milliseconds: 2440)), '2.4 s');
    expect(seconds(const Duration(seconds: 185)), '3 min 5 s');
  });

  test('a failed step prints its cause and fix and is thrown again', () async {
    final out = _Lines();
    final ui = Ui(out: out, terminal: false);
    await expectLater(
      ui.step(
        'engine',
        () async => throw Failure('No engine.', fix: 'prismarine engine'),
      ),
      throwsA(isA<Failure>().having((f) => f.printed, 'printed', isTrue)),
    );
    expect(Failure('No app.').printed, isFalse);
    expect(out.text, contains('engine failed after'));
    expect(out.text, contains('  No engine.\n  fix: prismarine engine'));
    await out.close();
  });

  test('an asset step with a current command is judged by that command, '
      'as the cook judges it, since such a step keeps no stamp', () {
    File('$tmp/app/prismarine.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
assets:
  game:
    run: [tool, update]
    current: [tool, update, --check]
    out: data
''');
    File('$tmp/app/pubspec.yaml').writeAsStringSync('name: demo\n');
    File('$tmp/app/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    final project = Project.load('$tmp/app')!;
    final asked = <List<String>>[];
    Finding game(int code) => appChecks(
      project,
      null,
      const {},
      check: (c, _) {
        asked.add(c);
        return code;
      },
    ).singleWhere((f) => f.what == 'Assets game');
    expect(game(0).problem, isFalse);
    expect(game(1).problem, isTrue);
    expect(asked.first.sublist(1), ['update', '--check']);
  });
}

class _Lines implements IOSink {
  final b = StringBuffer();
  String get text => '$b';
  @override
  void write(Object? o) => b.write(o);
  @override
  void writeln([Object? o = '']) => b.writeln(o);
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) => null;
}
