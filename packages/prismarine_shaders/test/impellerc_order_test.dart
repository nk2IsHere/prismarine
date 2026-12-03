import 'dart:convert';
import 'dart:io';

import 'package:prismarine_shaders/prismarine_shaders.dart';
import 'package:test/test.dart';

/// Entry names of each length class of libc++'s string hash, which are up to
/// 16 bytes, 17 to 32, 33 to 64 and longer.
List<String> _names() => [
  for (var i = 0; i < 25; i++)
    switch (i % 4) {
      0 => 'a/s$i.frag',
      1 => 'effect/short_name_$i.frag',
      2 => 'effect_name/0123456789abcdef.q$i.s0000000000100.frag',
      _ =>
        'a_longer_effect_name/0123456789abcdef.q$i.s0000000000100.d0000.frag',
    },
];

void main() {
  test('the order of a bundle of 25 entries of every length', () {
    expect(impellercBundleOrder(_names()), const [
      'effect_name/0123456789abcdef.q6.s0000000000100.frag',
      'effect_name/0123456789abcdef.q2.s0000000000100.frag',
      'a/s12.frag',
      'effect_name/0123456789abcdef.q14.s0000000000100.frag',
      'a_longer_effect_name/0123456789abcdef.q3.s0000000000100.d0000.frag',
      'effect/short_name_9.frag',
      'effect/short_name_21.frag',
      'a_longer_effect_name/0123456789abcdef.q7.s0000000000100.d0000.frag',
      'a_longer_effect_name/0123456789abcdef.q23.s0000000000100.d0000.frag',
      'effect/short_name_13.frag',
      'a_longer_effect_name/0123456789abcdef.q15.s0000000000100.d0000.frag',
      'effect_name/0123456789abcdef.q22.s0000000000100.frag',
      'a/s24.frag',
      'a_longer_effect_name/0123456789abcdef.q11.s0000000000100.d0000.frag',
      'effect/short_name_17.frag',
      'a_longer_effect_name/0123456789abcdef.q19.s0000000000100.d0000.frag',
      'effect/short_name_5.frag',
      'a/s4.frag',
      'effect/short_name_1.frag',
      'a/s20.frag',
      'a/s16.frag',
      'a/s0.frag',
      'effect_name/0123456789abcdef.q10.s0000000000100.frag',
      'effect_name/0123456789abcdef.q18.s0000000000100.frag',
      'a/s8.frag',
    ]);
  });

  final imp = findImpellerc();
  test('impellerc writes its entries in this order', () async {
    final dir = Directory.systemTemp.createTempSync('impellerc_order');
    try {
      final f = File('${dir.path}/x.frag')
        ..writeAsStringSync(
          '#version 460 core\n'
          'layout(location = 0) out vec4 c;\n'
          'void main() { c = vec4(1.0); }\n',
        );
      final names = _names();
      final spec = {
        for (final n in names)
          n: {
            'type': 'fragment',
            'file': f.path,
            'targets': ['vulkan'],
          },
      };
      final out = '${dir.path}/b.shaderbundle';
      final r = await Process.run(imp!, [
        '--sl=$out',
        '--shader-bundle=${jsonEncode(spec)}',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(
        shaderBundleNames(File(out).readAsBytesSync()),
        impellercBundleOrder(names),
      );
    } finally {
      dir.deleteSync(recursive: true);
    }
  }, skip: imp == null ? 'needs PRISMARINE_IMPELLERC' : null);
}
