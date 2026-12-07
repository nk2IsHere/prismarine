import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Returns the SHA-256 in hex of the Dart sources at [uris], each of the form
/// `package:<package>/<path>`; a path that ends in `/` stands for every
/// `.dart` file under that folder. The hash covers each file's package URI
/// and text with Windows line ends read as `\n`, so copies in other folders
/// give the same hash. [resolve] maps a package URI to a file URI.
///
/// A compiled program, such as a release's tool, has no package config
/// ([packageConfig] gives null) and no sources: its code is in its own file,
/// whose hash it returns ([programHash]). Throws a [StateError] when a URI
/// does not resolve in a program that has a package config.
String dartSourceHash(
  Iterable<String> uris, {
  Uri? Function(Uri uri) resolve = Isolate.resolvePackageUriSync,
  Uri? Function() packageConfig = _packageConfig,
}) {
  if (packageConfig() == null) return programHash();
  final files = <(String, File)>[];
  for (final u in uris) {
    final at = resolve(Uri.parse(u));
    if (at == null) {
      throw StateError(
        'The sources of $u are not found. Run the program from its Dart '
        'sources with a package config, as `dart run` and a build hook do.',
      );
    }
    if (!u.endsWith('/')) {
      files.add((u, File.fromUri(at)));
      continue;
    }
    final dir = Directory.fromUri(at);
    final found = <(String, File)>[
      for (final f in dir.listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart')) ('$u${_inside(f.path, dir.path)}', f),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    files.addAll(found);
  }
  final b = BytesBuilder(copy: false);
  for (final (uri, f) in files) {
    final text = utf8.encode(f.readAsStringSync().replaceAll('\r\n', '\n'));
    b
      ..add(utf8.encode('$uri ${text.length}\n'))
      ..add(text);
  }
  return sha256.convert(b.takeBytes()).toString();
}

Uri? _packageConfig() => Isolate.packageConfigSync;

String? _program;

/// The SHA-256 in hex of the running program's own file: its executable when
/// compiled, else the script or snapshot that it runs. Read once a process.
String programHash() => _program ??= () {
  final script = Platform.script;
  final file = script.isScheme('file') && File.fromUri(script).existsSync()
      ? File.fromUri(script)
      : File(Platform.resolvedExecutable);
  return sha256.convert(file.readAsBytesSync()).toString();
}();

/// Returns the path of [file] inside [dir] with `/` between its parts.
String _inside(String file, String dir) {
  var rel = file.substring(dir.length).replaceAll(r'\', '/');
  while (rel.startsWith('/')) {
    rel = rel.substring(1);
  }
  return rel;
}
