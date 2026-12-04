import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  test('a form id adds each feature that is not 0 before the extension', () {
    expect(programFormId('post/grade.frag', const []), 'post/grade.frag');
    expect(
      programFormId('post/grade.frag', const [('A', 1), ('B', 0), ('C', 3)]),
      'post/grade.A_1.C_3.frag',
    );
    expect(programFormId('a.b/grade', const [('A', 1)]), 'a.b/grade.A_1');
  });

  test('a constant form takes the values by id and the defaults past them', () {
    const constants = [
      ShaderConstant('RANGE', 0, 0, [0, 1]),
      ShaderConstant('MODE', 2, 1, [0, 1, 2]),
    ];
    expect(constantFormId('x.frag', constants, null), 'x.MODE_1.frag');
    expect(
      constantFormId('x.frag', constants, Float32List.fromList([1, 7, 2])),
      'x.RANGE_1.MODE_2.frag',
    );
    expect(
      constantFormId('x.frag', constants, Float32List.fromList([1])),
      'x.RANGE_1.MODE_1.frag',
    );
    expect(
      () => constantFormId('x.frag', constants, Float32List.fromList([0.5])),
      throwsArgumentError,
    );
  });

  test('a record reads its constants, statics and flags', () {
    final r = ShaderRecord({
      'stage': 'pixel',
      'constants': [
        {
          'name': 'RANGE',
          'id': 0,
          'default': 0,
          'values': [0, 1],
        },
      ],
      'constantsDefined': true,
      'statics': {'GLOW': 1},
      'flags': {'ALPHA_TEST': 0},
    }, null);
    expect(r.constants.single.name, 'RANGE');
    expect(r.constantsDefined, isTrue);
    expect(r.statics, {'GLOW': 1});
    expect(r.flags, {'ALPHA_TEST': 0});
  });
}
