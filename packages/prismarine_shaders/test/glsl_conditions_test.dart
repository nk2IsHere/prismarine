import 'package:prismarine_shaders/prismarine_shaders.dart';
import 'package:test/test.dart';

/// The names of the lines of [source] that [resolveConditions] keeps, each
/// line of the form `keep NAME`.
List<String> kept(String source, [Map<String, String> defines = const {}]) => [
  for (final m in RegExp(
    r'^\s*keep (\w+)',
    multiLine: true,
  ).allMatches(resolveConditions(source, defines: defines)))
    m[1]!,
];

void main() {
  test('ifdef and ifndef follow the macros of the source and the caller', () {
    const source = '''
#define A
#ifdef A
keep a
#endif
#ifdef B
keep b
#endif
#ifndef B
keep notB
#endif
#ifndef A
keep notA
#endif
''';
    expect(kept(source), ['a', 'notB']);
    expect(kept(source, {'B': ''}), ['a', 'b']);
  });

  test('else and elif keep the first branch that holds', () {
    const source = '''
#if V == 1
keep one
#elif V == 2
keep two
#elif V >= 2
keep many
#else
keep none
#endif
''';
    expect(kept(source, {'V': '0'}), ['none']);
    expect(kept(source, {'V': '1'}), ['one']);
    expect(kept(source, {'V': '2'}), ['two']);
    expect(kept(source, {'V': '3'}), ['many']);
  });

  test('nested blocks inside a left-out branch stay out', () {
    const source = '''
#if 0
#  ifdef A
keep inner
#  else
keep innerElse
#  endif
#elif 1
keep outer
#endif
''';
    expect(kept(source, {'A': ''}), ['outer']);
  });

  test('a define inside a left-out branch defines nothing', () {
    const source = '''
#if defined(FALLBACK) && !defined(VIEWS)
#define VIEWS
#endif
#ifdef VIEWS
keep views
#endif
''';
    expect(kept(source), isEmpty);
    expect(kept(source, {'FALLBACK': ''}), ['views']);
  });

  test('conditions read defined, operators and macros as values', () {
    const source = '''
#define LEVEL 2
#define ALIAS LEVEL
#if defined LEVEL && defined(ALIAS) && !defined(OTHER)
keep defined
#endif
#if ALIAS * 2 == 4 && (ALIAS << 1) > 3 && ALIAS % 2 == 0 && -ALIAS < 0
keep math
#endif
#if 0x10 == 16 && 010 == 8 && 3u == 3 && ~0 == -1
keep literals
#endif
#if LEVEL != 2 || LEVEL <= 1
keep wrong
#endif
#if ALIAS > 1 ? 1 : 0
keep ternary
#endif
#if __VERSION__ >= 460 && VULKAN == 100 && GL_core_profile
keep builtin
#endif
''';
    expect(kept('#version 460 core\n$source'), [
      'defined',
      'math',
      'literals',
      'ternary',
      'builtin',
    ]);
  });

  test('an undefined name counts as 0', () {
    const source = '''
#if UNDEFINED
keep yes
#endif
#if UNDEFINED == 0
keep zero
#endif
#if !UNDEFINED
keep not
#endif
''';
    expect(kept(source), ['zero', 'not']);
  });

  test('a backend macro resolves when every backend agrees', () {
    const source = '''
#if defined(IMPELLER_TARGET_METAL) || defined(IMPELLER_TARGET_VULKAN)
keep modern
#endif
#ifdef IMPELLER_TARGET_VULKAN
keep vulkan
#endif
''';
    expect(kept(source.split('#ifdef').first), ['modern']);
    expect(
      resolveConditions(source, backends: ['vulkan']),
      allOf(contains('keep modern'), contains('keep vulkan')),
    );
    expect(
      () => resolveConditions('', backends: ['webgpu']),
      throwsArgumentError,
    );
  });

  test('undef removes a macro', () {
    expect(kept('#define A\n#undef A\n#ifdef A\nkeep a\n#endif\n'), isEmpty);
  });

  test('a define with a continuation line counts as one directive', () {
    const source = '''
#if 0
#define LONG(a) \\
  keep continued
#endif
keep after
''';
    expect(kept(source), ['after']);
  });

  test('comments after a condition are ignored', () {
    expect(kept('#if 1 // on\nkeep a\n#endif /* end */\n'), ['a']);
  });

  test('a broken directive fails with its place', () {
    Matcher failsAt(String text) => throwsA(
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        contains(text),
      ),
    );
    expect(() => resolveConditions('#endif\n', where: 'P'), failsAt('P:1'));
    expect(() => resolveConditions('#if 1\n'), failsAt('no #endif'));
    expect(
      () => resolveConditions('#if 1\n#else\n#else\n#endif\n'),
      failsAt('after #else'),
    );
    expect(() => resolveConditions('#if (1\n#endif\n'), failsAt('missing'));
    expect(() => resolveConditions('#if 1 1\n#endif\n'), failsAt('token'));
    expect(() => resolveConditions('#if 1 / 0\n#endif\n'), failsAt('by 0'));
    expect(
      () => resolveConditions('#if A\n#endif\n', defines: {'A': ''}),
      failsAt('missing value'),
    );
    expect(
      () => resolveConditions('#define F(x) x\n#if F(1)\n#endif\n'),
      failsAt('parameters'),
    );
    expect(
      () => resolveConditions(
        '#if 0\n#elif defined(IMPELLER_TARGET_METAL)\n#endif\n',
      ),
      failsAt('differs between the backends metal_desktop, vulkan'),
    );
    expect(
      () => resolveConditions('#ifdef GL_EXT_shader_float16\n#endif\n'),
      failsAt('extension macro'),
    );
  });

  test('a block that differs between the backends is left out whole', () {
    expect(
      kept('''
keep a
#if defined(IMPELLER_TARGET_METAL)
keep b
#define half1 float16_t
float dot(f16vec3 a, vec3 b) { return dot(vec3(a), b); }
#ifdef A
keep c
#endif
#else
keep d
#endif
#ifndef IMPELLER_TARGET_VULKAN
keep e
#endif
keep f
'''),
      ['a', 'f'],
    );
  });

  test('a block that differs between the backends declares no interface', () {
    for (final line in [
      'uniform B { vec4 a; } b;',
      'layout(location = 0) in vec4 uv;',
      'in vec4 uv;',
      'out vec4 colour;',
    ]) {
      expect(
        () => resolveConditions(
          '#ifdef IMPELLER_TARGET_METAL\nfloat a;\n#else\n  $line\n#endif\n',
          where: 'p.frag',
        ),
        throwsA(
          isFormatException.having(
            (e) => e.message,
            'message',
            startsWith('p.frag:4: "$line" is in a block that differs'),
          ),
        ),
      );
    }
  });
}
