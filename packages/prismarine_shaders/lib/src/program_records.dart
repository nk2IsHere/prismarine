import 'dart:io';

import 'glsl_conditions.dart';
import 'shader_interface.dart';

/// Returns the interface of every program of the program tree in
/// [programs], by entry id such as `Pbr/lit.frag`, in the JSON form of
/// [shaderInterface] with the fields of [forms] for its id added. A program
/// is read with its includes in place and without the lines that its
/// conditional blocks leave out for the macros in [defines] and the impellerc
/// [backends], as [resolveConditions] gives them. The files of a `bodies`
/// folder are includes and have no record. An include that the tree lacks
/// comes from the trees in [includes].
Map<String, Object?> programRecords(
  String programs, {
  Map<String, Map<String, Object?>> forms = const {},
  Map<String, String> defines = const {},
  Iterable<String> backends = const ['metal_desktop', 'vulkan'],
  List<String> includes = const [],
}) {
  final source = Directory(programs), roots = [programs, ...includes];
  final records = <String, Object?>{};
  final files = source.listSync(recursive: true).whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final id = f.path.substring(source.path.length + 1).replaceAll(r'\', '/');
    if (id.split('/').contains('bodies')) continue;
    final stage = switch (id.split('.').last) {
      'vert' => 'vertex',
      'comp' => 'compute',
      _ => 'pixel',
    };
    records[id] = {
      ...shaderInterface(
        resolveConditions(
          _included(f, roots),
          defines: defines,
          backends: backends,
          where: id,
        ),
        stage,
      ),
      ...?forms[id],
    };
  }
  return records;
}

String _included(File f, List<String> roots) =>
    f.readAsStringSync().replaceAllMapped(
      RegExp(r'#include "([^"]+)"'),
      (m) => _included(
        roots
            .map((root) => File('$root/${m[1]}'))
            .firstWhere(
              (f) => f.existsSync(),
              orElse: () => File('${roots.first}/${m[1]}'),
            ),
        roots,
      ),
    );
