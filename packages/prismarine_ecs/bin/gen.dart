// gen writes the tables of an ECS schema as Dart. Run it with --help for the
// usage.
import 'dart:io';

import 'package:prismarine_ecs/gen.dart';

const _usage = '''
gen writes the tables of an ECS schema as a Dart library.

  dart run prismarine_ecs:gen <schema.yaml> <out.g.dart> [--check]

  --check  writes nothing and exits with 1 when <out.g.dart> differs from
           the library that gen writes

Exit codes: 0 written or current, 1 not current, 2 usage or schema error.
''';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final paths = [
    for (final a in args)
      if (!a.startsWith('--')) a,
  ];
  if (args.contains('--help')) {
    stdout.write(_usage);
    return;
  }
  if (paths.length != 2 || args.length != paths.length + (check ? 1 : 0)) {
    stderr.write(_usage);
    exit(2);
  }
  final String code;
  try {
    code = await generateFile(paths[0], paths[1]);
  } on FormatException catch (e) {
    stderr.writeln('gen: ${e.message}');
    exit(2);
  }
  final out = File(paths[1]);
  if (check) {
    if (!out.existsSync() || out.readAsStringSync() != code) {
      stderr.writeln(
        'gen: ${paths[1]} is not current. Run gen without --check.',
      );
      exit(1);
    }
    return;
  }
  out.writeAsStringSync(code);
}
