import 'package:prismarine_cli/src/engine_build.dart';
import 'package:prismarine_cli/src/engine_release.dart';
import 'package:test/test.dart';

void main() {
  test('the subjects of a patch file with several commits', () {
    const text = '''
From 1 Mon Sep 17 00:00:00 2001
Subject: [PATCH 1/2] build: link macOS binaries with Xcode's ld (lld can't
 read the macOS 27 SDK's .tbd files)

diff --git a/x b/x
From 2 Mon Sep 17 00:00:00 2001
Subject: [PATCH 2/2] gpu: a second commit

''';
    expect(patchSubjects(text), [
      "build: link macOS binaries with Xcode's ld (lld can't read the macOS 27 SDK's .tbd files)",
      'gpu: a second commit',
    ]);
  });

  test('a subject outside ASCII is decoded', () {
    const text = '''
Subject: [PATCH] =?UTF-8?q?flutter=5Fgpu=20(x):=20arrays=20?=
 =?UTF-8?q?=E2=80=94=20bit=20256?=

''';
    expect(patchSubjects(text), ['flutter_gpu (x): arrays — bit 256']);
  });

  test('the out folders and gn arguments of each OS and CPU', () {
    expect(outName('macos', 'arm64'), 'host_release_arm64');
    expect(outName('linux', 'arm64'), 'linux_release_arm64');
    expect(outName('windows', 'x64'), 'host_release');
    expect(gnArgs('macos', 'x64'), contains('--mac-cpu=x64'));
    expect(
      gnArgs('linux', 'arm64'),
      containsAll(['--target-os=linux', '--linux-cpu=arm64']),
    );
    expect(
      ninjaTargets('linux', 'arm64'),
      isNot(contains('flutter/flutter_frontend_server:frontend_server')),
    );
    expect(
      ninjaTargets('windows', 'x64'),
      contains('flutter/impeller/compiler:impellerc'),
    );
    expect(
      ninjaTargets('macos', 'arm64', mode: 'debug'),
      isNot(contains('flutter/lib/snapshot:create_macos_gen_snapshots')),
    );
    expect(outName('linux', 'x64', mode: 'debug'), 'host_debug');
    expect(targetOf('linux', 'arm64'), ('linux-arm64', 'host_release'));
    expect(targetOf('macos', 'arm64'), ('macos-arm64', null));
  });

  test('a cross-built arm64 release builds impellerc and font-subset', () {
    const native = [
      'flutter/impeller/compiler:impellerc',
      'flutter/tools/font_subset',
    ];
    for (final os in ['linux', 'windows']) {
      expect(ninjaTargets(os, 'arm64'), containsAll(native));
      expect(ninjaTargets(os, 'x64'), containsAll(native));
      // The Dart tools and sky_engine come from the host's out folder.
      expect(
        ninjaTargets(os, 'arm64'),
        isNot(contains('flutter/tools/const_finder')),
      );
      expect(
        ninjaTargets(os, 'arm64'),
        isNot(contains('flutter/sky/packages')),
      );
      // A debug app cooks its shaders with the release engine's impellerc.
      for (final t in native) {
        expect(ninjaTargets(os, 'arm64', mode: 'debug'), isNot(contains(t)));
      }
    }
    expect(ninjaTargets('macos', 'arm64'), containsAll(native));
  });

  test('gclient leaves out Android and limits the OS', () {
    expect(gclientFile('linux'), contains('target_os = ["linux"]'));
    expect(gclientFile('windows'), contains('target_os = ["win"]'));
    expect(gclientFile('macos'), isNot(contains('target_os')));
    expect(gclientFile('macos'), contains('"download_android_deps": False'));
  });
}
