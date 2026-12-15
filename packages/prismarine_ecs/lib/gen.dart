/// The generator of the tables of an ECS schema.
library;

import 'dart:convert';
import 'dart:io';

import 'src/gen/generate.dart';
import 'src/gen/parse.dart';

export 'src/gen/generate.dart';
export 'src/gen/parse.dart';

/// Reads the schema file at [schemaPath] and returns the formatted Dart
/// library of its tables, for the file at [outPath]. Throws a
/// [FormatException] for a schema that the generator cannot write.
Future<String> generateFile(String schemaPath, String outPath) async {
  final schema = parseSchema(
    File(schemaPath).readAsStringSync(),
    source: schemaPath,
  );
  final name = schemaPath.split(Platform.pathSeparator).last.split('/').last;
  final code = generate(schema, source: name);
  final p = await Process.start(Platform.resolvedExecutable, [
    'format',
    '--stdin-name=$outPath',
  ]);
  p.stdin.write(code);
  await p.stdin.close();
  final out = p.stdout.transform(utf8.decoder).join();
  final err = p.stderr.transform(utf8.decoder).join();
  if (await p.exitCode != 0) {
    throw StateError(
      'dart format failed on the code of $schemaPath. ${await err}',
    );
  }
  return out;
}
