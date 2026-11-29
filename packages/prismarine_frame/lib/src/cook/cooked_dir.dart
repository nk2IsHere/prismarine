import 'dart:convert';
import 'dart:io';

import 'cooked.dart';

/// The cooked cache that the pulled passes of a renderer draw from for
/// [content]: `<content>/cooked` when it holds its compiled programs and
/// every scene's `cooked.json` is of [cookVersion], else null. A stale or
/// partial cache could leave a row undrawable. No setting names another:
/// the pulled passes are the one draw path, and they draw the content's
/// own cook.
String? pulledDir(String content) {
  final dir = Directory('$content/cooked');
  if (!Directory('${dir.path}/shaders/bundle').existsSync()) return null;
  var scenes = 0;
  for (final d in dir.listSync().whereType<Directory>()) {
    final f = File('${d.path}/cooked.json');
    if (!f.existsSync()) continue;
    final j = jsonDecode(f.readAsStringSync());
    if (j is! Map || j['version'] != cookVersion) return null;
    scenes++;
  }
  return scenes == 0 ? null : dir.path;
}
