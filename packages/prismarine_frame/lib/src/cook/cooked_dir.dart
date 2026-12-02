import 'dart:convert';

import 'cooked.dart';
import 'file_source.dart';

/// The cooked cache that the pulled passes of a renderer draw from for
/// [content]: `<content>/cooked` when it holds its compiled programs and
/// every scene's `cooked.json` is of [cookVersion], else null. A stale or
/// partial cache could leave a row undrawable. No setting names another:
/// the pulled passes are the one draw path, and they draw the content's
/// own cook.
String? pulledDir(String content) => pulledSource(FolderSource(content))?.label;

/// The cooked cache of [content] as [pulledDir] finds it, in a source of
/// any kind.
FileSource? pulledSource(FileSource content) {
  final dir = content.at('cooked');
  if (!dir.folders('shaders').contains('bundle')) return null;
  var scenes = 0;
  for (final d in dir.folders('')) {
    final f = '$d/cooked.json';
    if (!dir.exists(f)) continue;
    final j = jsonDecode(utf8.decode(dir.read(f)));
    if (j is! Map || j['version'] != cookVersion) return null;
    scenes++;
  }
  return scenes == 0 ? null : dir;
}
