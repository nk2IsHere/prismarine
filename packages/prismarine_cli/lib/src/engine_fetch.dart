import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:prismarine_cook/prismarine_cook.dart';

import 'doctor.dart';
import 'toolchain.dart';
import 'tools.dart';
import 'ui.dart';

/// Returns the repository of the engine releases, which has the form
/// `<owner>/<name>`. It is `PRISMARINE_ENGINE_REPO` of [env], else the line
/// that sets it in a `private/config/*.env` at or above the checkout of
/// [release]. Returns null when neither sets one.
String? releaseRepository(EngineRelease release, Map<String, String> env) {
  final set = env['PRISMARINE_ENGINE_REPO'];
  if (set != null && set.isNotEmpty) return set;
  var d = Directory(release.checkout).absolute;
  while (true) {
    final config = Directory('${d.path}/private/config');
    if (config.existsSync()) {
      final files =
          config
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.env'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        for (final l in f.readAsLinesSync().reversed) {
          final m = RegExp(
            r'''^PRISMARINE_ENGINE_REPO=["']?([^"']+)["']?\s*$''',
          ).firstMatch(l);
          if (m != null) return m[1];
        }
      }
    }
    if (d.parent.path == d.path) return null;
    d = d.parent;
  }
}

/// Downloads the archive of [release] for [target], checks its SHA-256 and
/// unpacks it into `<dir>/<target>` in place of the old engine, then the
/// archive of its debug out folder when the release has one. With
/// `PRISMARINE_ENGINE_ARCHIVE` set, it unpacks the archive at that path in
/// place of a download, and the `-debug` archive beside it when there is one.
/// Each archive needs its `.sha256` file beside it. The steps run with
/// [toolchain], [tools] and [ui].
Future<Engine> fetchEngine(
  EngineRelease release,
  String dir,
  String target,
  Toolchain toolchain,
  Tools tools,
  Ui ui,
) async {
  final env = toolchain.environment;
  final tmp = Directory('$dir/.fetch-$target')..createSync(recursive: true);
  try {
    final asset = 'prismarine-engine-$target.tar.xz';
    final main = await _archive(release, asset, tmp, env, tools, ui);
    final debug = await _archive(
      release,
      'prismarine-engine-$target-debug.tar.xz',
      tmp,
      env,
      tools,
      ui,
      optional: true,
    );
    ui.status = 'unpacking';
    final dest = Directory('$dir/$target');
    if (dest.existsSync()) dest.deleteSync(recursive: true);
    for (final file in [main!, ?debug]) {
      await tools.must(
        ['tar', '-C', dir, '-xJf', file.path],
        log: 'engine-unpack',
        cause: 'tar could not unpack ${file.path}.',
        fix: Platform.isLinux ? 'sudo apt install xz-utils' : null,
      );
    }
    if (debug == null) {
      ui.line('The release ${release.tag} has no debug engine for $target.');
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  final search = findEngine(dir, target, release);
  final e = search.engine;
  if (e == null || !e.fetched) {
    throw Failure(
      'The archive of ${release.tag} holds no engine of that release for $target.',
      fix: 'gh release view ${release.tag}',
    );
  }
  linkDartSdk(e, toolchain);
  return e;
}

/// Puts the archive [asset] of [release] with its checked SHA-256 into [tmp]
/// and returns it. An [optional] archive that the release lacks gives null.
Future<File?> _archive(
  EngineRelease release,
  String asset,
  Directory tmp,
  Map<String, String> env,
  Tools tools,
  Ui ui, {
  bool optional = false,
}) async {
  final file = File('${tmp.path}/$asset');
  final sum = File('${tmp.path}/$asset.sha256');
  final given = env['PRISMARINE_ENGINE_ARCHIVE'];
  if (given != null && given.isNotEmpty) {
    final archive = optional
        ? given.replaceFirst(RegExp(r'\.tar\.xz$'), '-debug.tar.xz')
        : given;
    if (optional && (archive == given || !File(archive).existsSync())) {
      return null;
    }
    if (!File(archive).existsSync()) {
      throw Failure(
        'PRISMARINE_ENGINE_ARCHIVE is $archive, which does not exist.',
        fix: 'unset PRISMARINE_ENGINE_ARCHIVE',
      );
    }
    if (!File('$archive.sha256').existsSync()) {
      throw Failure(
        'The archive $archive has no $archive.sha256 beside it.',
        fix: 'download the .sha256 file of the archive into the same folder',
      );
    }
    File(archive).copySync(file.path);
    File('$archive.sha256').copySync(sum.path);
  } else {
    final problems = [
      for (final f in downloadChecks(release, tools.read, env))
        if (f.problem) f,
    ];
    if (problems.isNotEmpty) {
      throw Failure(
        'The engine ${release.name} cannot be downloaded: ${problems.first.detail}.',
        fix: problems.first.fix,
      );
    }
    final repo = releaseRepository(release, env)!;
    final command = [
      'gh', 'release', 'download', release.tag, '-R', repo, //
      '-p', asset, '-p', '$asset.sha256', '-D', tmp.path, '--clobber',
    ];
    ui.status = 'downloading $asset';
    if (optional) {
      // gh fails when no asset matches; a release made before the debug
      // archives has none, and the release engine works without it.
      final r = await tools.run(command, log: 'engine-download-debug');
      if (r.exitCode != 0 || !file.existsSync()) return null;
    } else {
      await tools.must(
        command,
        log: 'engine-download',
        cause: 'The download of $asset of ${release.tag} from $repo failed.',
        fix: 'gh release view ${release.tag} -R $repo',
      );
    }
  }
  ui.status = 'checking the SHA-256 of $asset';
  final want = sum.readAsStringSync().trim().split(RegExp(r'\s+')).first;
  final have = (await sha256.bind(file.openRead()).first).toString();
  if (want != have) {
    throw Failure(
      'The SHA-256 of $asset is $have, but its .sha256 file has $want.',
      fix: 'prismarine engine --force',
    );
  }
  return file;
}

/// Links `dart-sdk` in each out folder of the fetched engine [e] to the
/// `dart-sdk` of [toolchain]. Both hold the same Dart.
void linkDartSdk(Engine e, Toolchain toolchain) {
  if (!e.fetched || toolchain.flutterRoot == null) return;
  final want = toolchain.dartSdk;
  final outs = Directory('${e.src}/out');
  if (!outs.existsSync()) return;
  for (final out in outs.listSync().whereType<Directory>()) {
    final link = Link('${out.path}/dart-sdk');
    if (link.existsSync()) {
      if (link.targetSync() == want) continue;
      link.deleteSync();
    } else if (Directory(link.path).existsSync()) {
      continue;
    }
    link.createSync(want);
  }
}
