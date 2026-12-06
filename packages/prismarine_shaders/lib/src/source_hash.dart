import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Returns the SHA-256 in hex of the Dart sources at [uris], each of the form
/// `package:<package>/<path>`. A path that ends in `/` stands for every
/// `.dart` file in that folder and its subfolders.
///
/// The hash covers the package URI and the text of each file, with Windows
/// line ends read as `\n`. Two copies of the same sources in other folders
/// give the same hash. [resolve] maps a package URI to a file URI, by default
/// with the package config of the running program. Throws a [StateError] when
/// a URI does not resolve, as in a program compiled without a package config.
String dartSourceHash(
  Iterable<String> uris, {
  Uri? Function(Uri uri) resolve = Isolate.resolvePackageUriSync,
}) {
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

/// Returns the path of [file] inside [dir] with `/` between its parts.
String _inside(String file, String dir) {
  var rel = file.substring(dir.length).replaceAll(r'\', '/');
  while (rel.startsWith('/')) {
    rel = rel.substring(1);
  }
  return rel;
}
