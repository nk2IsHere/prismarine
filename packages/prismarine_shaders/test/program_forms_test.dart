import 'dart:io';

import 'package:prismarine_shaders/prismarine_shaders.dart';
import 'package:test/test.dart';

const _source = '''
#version 460 core
// static GLOW
// static PASS 0 2
// flag ALPHA_TEST
// flag TINT
layout(constant_id = 0) const float RANGE = 0.0;
layout(constant_id = 1) const float MODE = 0.0; // values 0 1 2
#if GLOW
uniform texture2D glow; // t1
#endif
void main() {}
''';

void main() {
  test('static features make a form for each combination', () {
    final forms = programForms('post/grade.frag', _source);
    expect(forms.keys, [
      'post/grade.frag',
      'post/grade.PASS_2.frag',
      'post/grade.GLOW_1.frag',
      'post/grade.GLOW_1.PASS_2.frag',
    ]);
    final glow = forms['post/grade.GLOW_1.PASS_2.frag']!;
    expect(
      glow.text,
      startsWith(
        '#version 460 core\n#define GLOW 1\n#define PASS 2\n'
        '#define ALPHA_TEST_BIT 1u\n#define TINT_BIT 2u\n',
      ),
    );
    expect(glow.text, contains('layout(constant_id = 1)'));
    expect(glow.record['statics'], {'GLOW': 1, 'PASS': 2});
    expect(glow.record['flags'], {'ALPHA_TEST': 0, 'TINT': 1});
    expect(glow.record['constants'], [
      {
        'name': 'RANGE',
        'id': 0,
        'default': 0.0,
        'values': [0, 1],
      },
      {
        'name': 'MODE',
        'id': 1,
        'default': 0.0,
        'values': [0, 1, 2],
      },
    ]);
    expect(glow.record.containsKey('constantsDefined'), isFalse);
  });

  test('constants as defines make a form for each of their values', () {
    final forms = programForms(
      'post/grade.frag',
      '#version 460 core\n'
          'layout(constant_id = 0) const float RANGE = 0.0;\n'
          'layout(constant_id = 1) const float MODE = 0.0; // values 0 2\n',
      constantsAsDefines: true,
    );
    expect(forms.keys, [
      'post/grade.frag',
      'post/grade.MODE_2.frag',
      'post/grade.RANGE_1.frag',
      'post/grade.RANGE_1.MODE_2.frag',
    ]);
    final f = forms['post/grade.RANGE_1.MODE_2.frag']!;
    expect(f.text, contains('const float RANGE = 1.0;\n'));
    expect(f.text, contains('const float MODE = 2.0;\n'));
    expect(f.text, isNot(contains('constant_id')));
    expect(f.record['constantsDefined'], isTrue);
  });

  test('a program without features keeps its text and id', () {
    const text = '#version 460 core\nvoid main() {}\n';
    final forms = programForms('Frame/quad.frag', text);
    expect(forms.keys, ['Frame/quad.frag']);
    expect(forms.values.single.text, text);
    expect(forms.values.single.record, isEmpty);
  });

  test('a tree of forms has records with their features', () {
    final root = Directory.systemTemp.createTempSync('forms').path;
    File('$root/src/post/grade.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync(_source);
    File('$root/src/bodies/common.glsl')
      ..createSync(recursive: true)
      ..writeAsStringSync('// shared\n');
    final extra = writeProgramForms('$root/src', '$root/out');
    expect(File('$root/out/bodies/common.glsl').existsSync(), isTrue);
    final records = programRecords('$root/out', forms: extra);
    expect(records, hasLength(4));
    final glow = records['post/grade.GLOW_1.frag']! as Map;
    final plain = records['post/grade.frag']! as Map;
    expect('${glow['textures']}', contains('glow'));
    expect('${plain['textures']}', isNot(contains('glow')));
    expect(glow['statics'], {'GLOW': 1, 'PASS': 0});
    Directory(root).deleteSync(recursive: true);
  });
  final imp = findImpellerc();
  test(
    'impellerc compiles the forms with constants and with defines',
    () async {
      final dir = Directory.systemTemp.createTempSync('forms_build');
      try {
        File('${dir.path}/src/X/grade.frag')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
#version 460 core
// static GLOW
precision highp float;
layout(constant_id = 0) const float RANGE = 0.0;
layout(location = 0) in vec4 colour;
layout(location = 0) out vec4 frag_color;
void main() {
  vec4 c = RANGE != 0.0 ? max(colour, 0.0) : clamp(colour, 0.0, 1.0);
#if GLOW
  c *= 2.0;
#endif
  frag_color = c;
}
''');
        for (final defines in [false, true]) {
          final root = '${dir.path}/$defines';
          writeProgramForms(
            '${dir.path}/src',
            '$root/programs',
            constantsAsDefines: defines,
          );
          final report = await buildShaderBundles(
            root,
            const ShaderBundleSettings(
              backends: {'metal_desktop': 'metal', 'vulkan': 'vulkan'},
              impellercArgs: ['--metal-version=2.3'],
            ),
            impellerc: imp!,
          );
          expect(report.failed, isEmpty);
          expect(report.bundled, defines ? 4 : 2);
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    },
    skip: imp == null ? 'needs PRISMARINE_IMPELLERC' : null,
  );
}
