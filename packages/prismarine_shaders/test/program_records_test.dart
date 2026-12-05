import 'dart:io';

import 'package:prismarine_shaders/prismarine_shaders.dart';
import 'package:test/test.dart';

void main() {
  late String root;
  setUp(() => root = Directory.systemTemp.createTempSync('records').path);
  tearDown(() => Directory(root).deleteSync(recursive: true));

  Map<String, Object?> records(Map<String, String> files) {
    for (final MapEntry(:key, :value) in files.entries) {
      File('$root/$key')
        ..createSync(recursive: true)
        ..writeAsStringSync(value);
    }
    return programRecords(root);
  }

  List<Object?> names(Object? record, String field) => [
    for (final x in (record! as Map)[field] as List) (x as Map)['name'],
  ];

  test('records resolve includes and ifdef blocks and skip bodies', () {
    final r = records({
      'Mesh/bodies/frame.glsl': 'uniform Frame {\n  mat4 m;\n} cb0;\n',
      'Mesh/lit.frag': '''
#version 460 core
#define SHADOWS
#include "Mesh/bodies/frame.glsl"
#ifdef SHADOWS
uniform texture2D shadowMap; // t4
#else
uniform texture2D flat; // t5
#endif
void main() { vec4 x = cb0.m[0]; }
''',
    });
    expect(r.keys, ['Mesh/lit.frag']);
    expect(names(r['Mesh/lit.frag'], 'textures'), ['shadowMap']);
    expect(names(r['Mesh/lit.frag'], 'blocks'), ['Frame']);
  });

  test('a block under an undefined ifdef is not in the record', () {
    const body = '''
#if defined(DEBUG_FALLBACK) && !defined(DEBUG_VIEWS)
#define DEBUG_VIEWS
#endif
#ifdef DEBUG_VIEWS
uniform DebugViewInfo {
  vec4 view;
} cb3;
#define DEBUG_VIEW cb3.view
#else
#define DEBUG_VIEW vec4(0.0)
#endif
''';
    const main = '\nout vec4 c;\nvoid main() { c = DEBUG_VIEW; }\n';
    final r = records({
      'Mesh/bodies/debug.glsl': body,
      'Mesh/plain.frag':
          '#version 460 core\n#include "Mesh/bodies/debug.glsl"$main',
      'Mesh/debug.frag':
          '#version 460 core\n#define DEBUG_FALLBACK\n'
          '#include "Mesh/bodies/debug.glsl"$main',
    });
    expect(names(r['Mesh/plain.frag'], 'blocks'), isEmpty);
    expect(names(r['Mesh/debug.frag'], 'blocks'), ['DebugViewInfo']);
  });

  test('a texture under an if that compares a static value', () {
    File('$root/src/Mesh/outline.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
#version 460 core
// static BLEND
uniform texture2D diffuse; // t0
uniform sampler s0;
#if BLEND == 0
uniform texture2D occlusion; // t1
#endif
void main() {}
''');
    final fields = writeProgramForms('$root/src', '$root/forms');
    final r = programRecords('$root/forms', forms: fields);
    expect(names(r['Mesh/outline.frag'], 'textures'), ['diffuse', 'occlusion']);
    expect(names(r['Mesh/outline.BLEND_1.frag'], 'textures'), ['diffuse']);
  });

  test('the defines of the caller count', () {
    File('$root/Mesh/lit.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
#ifdef SHADOWS
uniform texture2D shadowMap; // t4
#endif
''');
    expect(names(programRecords(root)['Mesh/lit.frag'], 'textures'), isEmpty);
    expect(
      names(
        programRecords(root, defines: {'SHADOWS': ''})['Mesh/lit.frag'],
        'textures',
      ),
      ['shadowMap'],
    );
  });

  test('the backends of the caller count', () {
    File('$root/Mesh/lit.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
#ifdef IMPELLER_TARGET_VULKAN
uniform texture2D vulkanOnly; // t0
#endif
''');
    expect(() => programRecords(root), throwsFormatException);
    final r = programRecords(root, backends: ['vulkan']);
    expect(names(r['Mesh/lit.frag'], 'textures'), ['vulkanOnly']);
  });
}
