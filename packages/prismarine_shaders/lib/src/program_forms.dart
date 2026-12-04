import 'dart:io';

import 'package:prismarine_frame/prismarine_frame.dart';

/// One form of a program, with its source and the fields that its record
/// adds to the interface, the static values, the constants and the flag
/// bits.
class ProgramFormSource {
  ProgramFormSource(this.text, this.record);
  final String text;
  final Map<String, Object?> record;
}

final _static = RegExp(r'^// static (\w+)((?: \d+)*)[ \t]*$', multiLine: true);
final _flag = RegExp(r'^// flag (\w+)[ \t]*$', multiLine: true);
final _constant = RegExp(
  r'layout\(constant_id = (\d+)\) const float (\w+) = (-?[\d.]+);'
  r'(?:[ \t]*// values((?: \d+)+))?',
);

/// Returns the forms of the program [id] with the source [text] by their
/// ids. The source declares its features in three tiers.
///
/// | Tier | Declaration | Forms |
/// |---|---|---|
/// | Static | `// static NAME`, or `// static NAME 0 1 2` with its values | one per combination, each with `#define NAME <value>` |
/// | Specialized | `layout(constant_id = 0) const float NAME = 0.0;`, `// values 0 1 2` after it for other values than 0 and 1 | none, or one per combination with [constantsAsDefines], each with `const float NAME = <value>;` |
/// | Flag | `// flag NAME`, a bit of the flag word in the order of the lines | none; `#define NAME_BIT <bit>u` |
///
/// A constant's default is 0, a feature that is off. A form's id is
/// [programFormId] of [id] with the static values and the defined
/// constants. A program without features has one form, [id].
Map<String, ProgramFormSource> programForms(
  String id,
  String text, {
  bool constantsAsDefines = false,
}) {
  final statics = [
    for (final m in _static.allMatches(text))
      (m[1]!, _values(m[2]!) ?? const [0, 1]),
  ];
  final flags = {for (final (i, m) in _flag.allMatches(text).indexed) m[1]!: i};
  final constants = [
    for (final m in _constant.allMatches(text))
      ShaderConstant(
        m[2]!,
        int.parse(m[1]!),
        double.parse(m[3]!),
        _values(m[4] ?? '') ?? const [0, 1],
      ),
  ];
  for (final c in constants) {
    if (c.defaultValue != 0) {
      throw FormatException('$id: the default of ${c.name} is not 0');
    }
  }
  if (flags.length > 32) {
    throw FormatException('$id: more than 32 flags');
  }
  final defined = constantsAsDefines ? constants : const <ShaderConstant>[];
  final forms = <String, ProgramFormSource>{};
  for (final values in _combinations([
    for (final (_, v) in statics) v,
    for (final c in defined) c.values,
  ])) {
    final staticValues = {
      for (final (i, (name, _)) in statics.indexed) name: values[i],
    };
    final definedValues = {
      for (final (i, c) in defined.indexed) c.name: values[statics.length + i],
    };
    var body = text;
    if (definedValues.isNotEmpty) {
      body = body.replaceAllMapped(
        _constant,
        (m) => 'const float ${m[2]} = ${definedValues[m[2]]}.0;',
      );
    }
    final lines = [
      for (final MapEntry(:key, :value) in staticValues.entries)
        '#define $key $value',
      for (final MapEntry(:key, :value) in flags.entries)
        '#define ${key}_BIT ${1 << value}u',
    ];
    final formId = programFormId(id, [
      for (final e in staticValues.entries) (e.key, e.value),
      for (final e in definedValues.entries) (e.key, e.value),
    ]);
    forms[formId] = ProgramFormSource(_afterVersion(body, lines), {
      if (staticValues.isNotEmpty) 'statics': staticValues,
      if (constants.isNotEmpty)
        'constants': [for (final c in constants) c.toJson()],
      if (definedValues.isNotEmpty) 'constantsDefined': true,
      if (flags.isNotEmpty) 'flags': flags,
    });
  }
  return forms;
}

/// Copies the program tree in [from] to [to] with each program as its forms
/// ([programForms]) and the files of a `bodies` folder as they are. Returns
/// the fields that each form adds to its record, by entry id.
Map<String, Map<String, Object?>> writeProgramForms(
  String from,
  String to, {
  bool constantsAsDefines = false,
}) {
  final source = Directory(from);
  final records = <String, Map<String, Object?>>{};
  for (final f in source.listSync(recursive: true).whereType<File>()) {
    final rel = f.path.substring(source.path.length + 1).replaceAll(r'\', '/');
    if (rel.split('/').contains('bodies')) {
      File('$to/$rel')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(f.readAsBytesSync());
      continue;
    }
    final forms = programForms(
      rel,
      f.readAsStringSync(),
      constantsAsDefines: constantsAsDefines,
    );
    for (final MapEntry(:key, :value) in forms.entries) {
      File('$to/$key')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(value.text);
      if (value.record.isNotEmpty) records[key] = value.record;
    }
  }
  return records;
}

List<int>? _values(String s) {
  final parts = s.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  return parts.isEmpty ? null : [for (final p in parts) int.parse(p)];
}

/// Every combination of one value of each list, the first list slowest.
List<List<int>> _combinations(List<List<int>> lists) {
  var out = <List<int>>[[]];
  for (final l in lists) {
    out = [
      for (final head in out)
        for (final v in l) [...head, v],
    ];
  }
  return out;
}

/// [text] with [lines] after its `#version` line, or at its start.
String _afterVersion(String text, List<String> lines) {
  if (lines.isEmpty) return text;
  final add = '${lines.join('\n')}\n';
  final m = RegExp(r'^#version[^\n]*\n', multiLine: true).firstMatch(text);
  return m == null ? '$add$text' : text.replaceRange(m.end, m.end, add);
}
