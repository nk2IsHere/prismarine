import 'dart:io';

import 'package:prismarine_cook/prismarine_cook.dart';
import 'package:test/test.dart';

late String tmp;

String write(String rel, String text) {
  final f = File('$tmp/$rel')..createSync(recursive: true);
  f.writeAsStringSync(text);
  return f.path;
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('cook').path);
  tearDown(() => Directory(tmp).deleteSync(recursive: true));

  test('input folders leave out hidden and build folders', () {
    write('in/lib/a.dart', 'a');
    write('in/.dart_tool/state', 'x');
    write('in/build/out.bin', 'x');
    write('in/lib/.DS_Store', 'x');
    expect(
      [
        for (final f in filesUnder(['$tmp/in'])) f.path.substring(tmp.length),
      ],
      ['/in/lib/a.dart'],
    );
  });

  group('project', () {
    test('a relative output folder of an asset step is the app\'s', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write('app/prismarine.yaml', '''
assets:
  tool:
    run: [dart, tool/build.dart, '--out={out}']
    out: build/tool
''');
      final p = Project.load('$tmp/app')!;
      expect(
        p.assets.single.outDir(const {}, appDir: p.dir),
        '${p.dir}/build/tool',
      );
    });

    test('the engine and the Flutter version come from the file', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write(
        'app/prismarine.yaml',
        'engine: engine-deb287481e3c-prismarine1\nflutter: 3.47.7\n',
      );
      final p = Project.load('$tmp/app')!;
      expect(p.engine, 'engine-deb287481e3c-prismarine1');
      expect(p.flutter, '3.47.7');
      write('app/prismarine.yaml', 'engine: prismarine1\n');
      expect(() => Project.load('$tmp/app'), throwsA(isA<ProjectError>()));
      write('app/prismarine.yaml', '');
      expect(Project.load('$tmp/app')!.engine, isNull);
    });

    test('the apps below a folder skip hidden and build folders', () {
      write('apps/a/prismarine.yaml', '');
      write('tools/b/prismarine.yaml', '');
      write('apps/a/build/c/prismarine.yaml', '');
      write('.hidden/d/prismarine.yaml', '');
      write('one/two/three/four/prismarine.yaml', '');
      final root = Directory(tmp).resolveSymbolicLinksSync();
      expect(Project.below(root), ['$root/apps/a', '$root/tools/b']);
      expect(Project.below('$root/tools'), ['$root/tools/b']);
    });

    test('reads shaders and asset steps with defaults', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write('app/prismarine.yaml', '''
shaders:
  main:
    programs: shaders/programs
    out: shaders_generated
assets:
  scene:
    run: [dart, tool/fetch.dart, '--out={out}']
    out: '{data}/demo'
    out-env: DEMO_DATA
    inputs: [tool]
''');
      final p = Project.load('$tmp/app')!;
      expect(p.name, 'demo');
      expect(p.shaders.single.backends, ['metal', 'vulkan']);
      expect(p.shaders.single.shard, 25);
      expect(p.shaders.single.constantsAsDefines, isFalse);
      final a = p.assets.single;
      expect(a.outDir({'DEMO_DATA': '/x'}), '/x');

      expect(a.command('/x'), ['dart', 'tool/fetch.dart', '--out=/x']);
      if (!Platform.isWindows) {
        expect(a.outDir({'HOME': '/h'}), '/h/.prismarine/demo');
      }
    });

    test('constants compile as defines by the setting, which the key holds', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write(
        'app/prismarine.yaml',
        'shaders:\n  a:\n    programs: p\n    out: o\n    constants: defines\n',
      );
      final e = Project.load('$tmp/app')!.shaders.single;
      expect(e.constantsAsDefines, isTrue);
      expect(e.settings, contains('defines'));
      write(
        'app/prismarine.yaml',
        'shaders:\n  a:\n    programs: p\n    out: o\n    constants: off\n',
      );
      expect(() => Project.load('$tmp/app'), throwsA(isA<ProjectError>()));
    });

    test('entry options reach every bundle entry and the key', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write(
        'app/prismarine.yaml',
        'shaders:\n  a:\n    programs: p\n    out: o\n'
            '    entry-options: {spirv_optimize: true}\n',
      );
      final e = Project.load('$tmp/app')!.shaders.single;
      expect(e.entryOptions, {'spirv_optimize': true});
      expect(e.settings, contains('spirv_optimize'));
      write(
        'app/prismarine.yaml',
        'shaders:\n  a:\n    programs: p\n    out: o\n'
            '    entry-options: {spirv_optimize: 1}\n',
      );
      expect(() => Project.load('$tmp/app'), throwsA(isA<ProjectError>()));
    });

    test('the programs include the bodies of other packages', () {
      write('app/pubspec.yaml', 'name: demo\n');
      write(
        'app/prismarine.yaml',
        'shaders:\n  a:\n    programs: p\n    out: o\n    includes: [light]\n',
      );
      write(
        'app/.dart_tool/package_config.json',
        '{"packages": [{"name": "light", "rootUri": "../../light"}]}',
      );
      final project = Project.load('$tmp/app')!;
      final e = project.shaders.single;
      expect(() => e.includeDirs(project), throwsA(isA<ProjectError>()));
      write('light/shaders/programs/Light/bodies/sun.glsl', 'sun');
      write('light/shaders/programs/Light/sun.frag', 'program');
      final dir = e.includeDirs(project).single;
      expect(e.sources(project), contains(dir));
      copyShaderBodies(dir, '$tmp/work');
      expect(File('$tmp/work/Light/bodies/sun.glsl').readAsStringSync(), 'sun');
      expect(File('$tmp/work/Light/sun.frag').existsSync(), isFalse);
      expect(
        () => copyShaderBodies(dir, '$tmp/work'),
        throwsA(isA<ProjectError>()),
      );
    });

    test('an unknown key fails with the keys of the section', () {
      write('app/prismarine.yaml', 'shaders:\n  a:\n    program: x\n');
      expect(
        () => Project.load('$tmp/app'),
        throwsA(
          isA<ProjectError>().having(
            (e) => e.message,
            'message',
            contains('programs'),
          ),
        ),
      );
    });

    test('a manifest entry has its sources and a stamp beside its bundle', () {
      write('app/prismarine.yaml', '''
shaders:
  features:
    manifest: features.json
    out: gen/features.shaderbundle
''');
      write(
        'app/features.json',
        '{"A": {"type": "vertex", "file": "shaders/a.vert"}}',
      );
      write('app/shaders/a.vert', '');
      final p = Project.load('$tmp/app')!;
      final e = p.shaders.single;
      expect(e.sources(p).map((s) => s.split('/').last), [
        'features.json',
        'shaders',
      ]);
      expect(
        shaderStamp(p, e).path,
        endsWith('gen/features.shaderbundle.cook.json'),
      );
      write('app/prismarine.yaml', 'shaders:\n  x:\n    out: y\n');
      expect(() => Project.load('$tmp/app'), throwsA(isA<ProjectError>()));
    });

    test('find goes up to the folder with the file', () {
      write('app/prismarine.yaml', '');
      Directory('$tmp/app/lib/src').createSync(recursive: true);
      expect(
        Project.find('$tmp/app/lib/src'),
        Directory('$tmp/app').absolute.path,
      );
    });
  });

  group('stamps', () {
    test('the key changes with a file and not with a second read', () {
      write('tree/a.txt', 'one');
      final k1 = hashInputs(['x'], trees: ['$tmp/tree']);
      expect(hashInputs(['x'], trees: ['$tmp/tree']), k1);
      write('tree/a.txt', 'two');
      expect(hashInputs(['x'], trees: ['$tmp/tree']), isNot(k1));
      write('tree/b.txt', '');
      expect(hashInputs(['x'], trees: ['$tmp/tree']), isNot(k1));
    });

    test('a stamp keeps its time when written again with the same key', () {
      final s = Stamp('$tmp/out/cook.json')..write('k', {'shaders': 3});
      expect(s.key, 'k');
      expect(s.fields['shaders'], 3);
      expect(File(s.path).lastModifiedSync().year, 2000);
      s.write('k', {'shaders': 3});
      expect(File(s.path).lastModifiedSync().year, 2000);
    });

    test(
      'an asset step runs once, then again after an input changed',
      () async {
        write('app/prismarine.yaml', '''
assets:
  scene:
    run: [make]
    out: $tmp/data
    inputs: [tool]
''');
        write('app/tool/fetch.dart', 'one');
        final p = Project.load('$tmp/app')!;
        var runs = 0;
        Future<int> run(List<String> c, String d) async {
          runs++;
          return 0;
        }

        expect((await cookAsset(p, p.assets.single, run: run)).current, false);
        expect((await cookAsset(p, p.assets.single, run: run)).current, true);
        write('app/tool/fetch.dart', 'two');
        expect((await cookAsset(p, p.assets.single, run: run)).current, false);
        expect(runs, 2);
      },
    );

    test('an output with its marker files and no stamp is taken', () async {
      write('app/prismarine.yaml', '''
assets:
  scene:
    run: [make]
    out: $tmp/data
    exists: [prepared/scene.gltf]
''');
      write('data/prepared/scene.gltf', '{}');
      final p = Project.load('$tmp/app')!;
      final c = await cookAsset(
        p,
        p.assets.single,
        run: (c, d) async => throw StateError('ran'),
      );
      expect(c.adopted, true);
    });

    test('a step with a current command runs only when it says so', () async {
      write('app/prismarine.yaml', '''
assets:
  game:
    run: [make, '{out}']
    current: [make, --check, '{out}']
    out: $tmp/data
''');
      final p = Project.load('$tmp/app')!;
      var isCurrent = false;
      final ran = <List<String>>[];
      Future<int> run(List<String> c, String d) async {
        ran.add(c);
        return 0;
      }

      Future<int> check(List<String> c, String d) async {
        expect(c, ['make', '--check', '$tmp/data']);
        return isCurrent ? 0 : 1;
      }

      final step = p.assets.single;
      expect(step.current, ['make', '--check', '{out}']);
      expect((await cookAsset(p, step, run: run, check: check)).current, false);
      expect(ran, [
        ['make', '$tmp/data'],
      ]);
      isCurrent = true;
      expect((await cookAsset(p, step, run: run, check: check)).current, true);
      expect(ran.length, 1);
      // Forced, it runs whatever the current command says, and keeps no
      // stamp of its own.
      await cookAsset(p, step, run: run, check: check, force: true);
      expect(ran.length, 2);
      expect(File('$tmp/data/cook-game.json').existsSync(), false);
    });

    test('a relative program runs from the app folder', () async {
      write('app/prismarine.yaml', '''
assets:
  game:
    run: [build/bin/tool, game]
    current: [build/bin/tool, game, --check]
    out: $tmp/data
''');
      final p = Project.load('$tmp/app')!;
      final programs = <String>[];
      Future<int> run(List<String> c, String d) async {
        programs.add(c.first);
        return 1;
      }

      await expectLater(
        cookAsset(p, p.assets.single, run: run),
        throwsA(isA<AssetStepError>()),
      );
      final want = resolveProgram('build/bin/tool', appDir: p.dir);
      expect(programs, [want, want]);
      expect(want, startsWith(p.dir.replaceAll('/', Platform.pathSeparator)));
    });

    test('a failed step leaves no stamp', () async {
      write(
        'app/prismarine.yaml',
        'assets:\n  s:\n    run: [x]\n    out: $tmp/data\n',
      );
      final p = Project.load('$tmp/app')!;
      await expectLater(
        cookAsset(p, p.assets.single, run: (c, d) async => 3),
        throwsA(isA<AssetStepError>()),
      );
      expect(File('$tmp/data/cook-s.json').existsSync(), false);
    });
  });

  group('engine', () {
    const tag = 'engine-deb287481e3c-prismarine1';

    EngineRelease release() => EngineRelease.read(
      write('p/third_party/flutter_engine/RELEASE', '$tag\n'),
    );

    test('the release has its revision and name', () {
      final r = release();
      expect(r.revision, 'deb287481e3c');
      expect(r.name, 'prismarine1');
      expect(
        Directory(r.checkout).absolute.path,
        Directory('$tmp/p').absolute.path,
      );
    });

    test('a fetched engine of the release comes first', () {
      write(
        'engine/linux-x64/prismarine-engine.txt',
        'release=$tag\nout=host_release\nengine_revision=abc\n',
      );
      final s = findEngine('$tmp/engine', 'linux-x64', release());
      expect(s.engine!.fetched, true);
      expect(
        s.engine!.flutterArgs.first,
        '--local-engine-src-path=$tmp/engine/linux-x64/src',
      );
      expect(s.engine!.revision, 'abc');
    });

    test('a fetched engine of another release is reported, not used', () {
      write(
        'engine/linux-x64/prismarine-engine.txt',
        'release=engine-deb287481e3c-prismarine0\n',
      );
      final s = findEngine('$tmp/engine', 'linux-x64', release());
      expect(s.engine, isNull);
      expect(s.otherRelease, 'engine-deb287481e3c-prismarine0');
    });

    test('a built engine with the prismarine exports is taken', () {
      write(
        'engine/flutter/engine/src/out/host_release/libflutter_linux_gtk.so',
        '${'x' * 100}InternalFlutterGpu_PrismarineFeatures${'y' * 10}',
      );
      final s = findEngine('$tmp/engine', 'linux-x64', release());
      expect(s.engine!.fetched, false);
      expect(s.engine!.out, 'host_release');
    });

    test('a built engine without them is not', () {
      write(
        'engine/flutter/engine/src/out/host_release/libflutter_linux_gtk.so',
        'InternalFlutterGpu_OtherFeatures',
      );
      expect(findEngine('$tmp/engine', 'linux-x64', release()).engine, isNull);
    });

    test(
      'the profile out folder is found beside the engine or in the tree',
      () {
        final fetched = Engine(
          src: '$tmp/engine/linux-x64/src',
          out: 'host_release',
          fetched: true,
        );
        expect(findModeEngine(fetched, '$tmp/engine', 'profile'), isNull);
        write(
          'engine/flutter/engine/src/out/host_profile/libflutter_linux_gtk.so',
          'x',
        );
        final inTree = findModeEngine(fetched, '$tmp/engine', 'profile')!;
        expect(inTree.src, '$tmp/engine/flutter/engine/src');
        expect(inTree.out, 'host_profile');
        write(
          'engine/linux-x64/src/out/host_profile/libflutter_linux_gtk.so',
          'x',
        );
        expect(
          findModeEngine(fetched, '$tmp/engine', 'profile')!.src,
          fetched.src,
        );
      },
    );

    test('the debug out folder of an arm64 engine is found in the tree', () {
      final built = Engine(
        src: '$tmp/engine/flutter/engine/src',
        out: 'host_release_arm64',
        fetched: false,
      );
      expect(findModeEngine(built, '$tmp/engine', 'debug'), isNull);
      write(
        'engine/flutter/engine/src/out/host_debug_arm64/FlutterMacOS.framework/FlutterMacOS',
        'x',
      );
      expect(
        findModeEngine(built, '$tmp/engine', 'debug')!.out,
        'host_debug_arm64',
      );
    });

    test('the search finds text across the edge of a read', () {
      final f = File('$tmp/big')
        ..writeAsBytesSync([
          ...List.filled((1 << 22) - 5, 0),
          ...'needle-text'.codeUnits,
        ]);
      expect(fileContains(f.path, 'needle-text'), true);
      expect(fileContains(f.path, 'needle-texts'), false);
    });

    test('the hook takes the choice of the last command', () {
      final ic = write('ic/impellerc', '');
      EngineChoice(ic, tag).writeIn('$tmp/app');
      expect(hookImpellerc('$tmp/app', const {}), ic);
    });

    test('the hook without a choice or package config gives the fix', () {
      expect(
        () => hookImpellerc('$tmp/app', const {'HOME': '/nowhere'}),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'm',
            contains('prismarine build'),
          ),
        ),
      );
    });

    test('the release of an app is beside its flutter_gpu', () {
      release();
      Directory('$tmp/p/third_party/flutter_gpu').createSync(recursive: true);
      write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
 {"name": "flutter_gpu", "rootUri": "../../p/third_party/flutter_gpu", "packageUri": "lib/"}
]}''');
      expect(
        File(releaseFileOfApp('$tmp/app')!).readAsStringSync().trim(),
        tag,
      );
    });
  });

  test('every target has an out folder', () {
    expect(builtOutDir('macos-arm64'), 'host_release_arm64');
    expect(builtOutDir('linux-arm64'), 'linux_release_arm64');
    expect(builtOutDir('windows-x64'), 'host_release');
    expect(hostTarget(), isNotNull);
  });
}
