import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  CookedArray array(String file, int vkFormat, List<String> layers) =>
      CookedArray(
        file: file,
        width: 4,
        height: 4,
        vkFormat: vkFormat,
        levels: 1,
        layers: layers,
      );
  final scene = CookedScene(
    scene: 'hall',
    inputs: const {},
    arrays: [
      array('array_0', 134, ['wall', 'floor']),
      array('array_1', 37, ['door']),
    ],
    pools: const [],
    meshes: const {},
  );

  TextureForm form(int size) =>
      (width: size, height: size, vkFormat: 146, levels: 2);

  test(
    'replaced textures of one form share an array behind the cooked ones',
    () {
      final s = scene.replacing({
        'floor': form(8),
        'door': form(8),
        'window': form(8),
      });
      expect(s.arrays.length, 3);
      expect(s.arrays.last.layers, ['floor', 'door']);
      expect(s.arrays.last.host, isTrue);
      expect((s.arrays.last.width, s.arrays.last.levels), (8, 2));
      expect(s.textureAt('wall'), (0, 0));
      expect(s.textureAt('floor'), (2, 0));
      expect(s.textureAt('door'), (2, 1));
      expect(s.textureAt('window'), isNull);
      // The door's array has no layer left that a draw reads.
      expect(s.used, [s.arrays[0], s.arrays[2]]);
    },
  );

  test('each form and each full array has an array of its own', () {
    final forms = scene.replacing({'floor': form(8), 'door': form(16)});
    expect(
      [for (final a in forms.arrays.skip(2)) a.layers],
      [
        ['floor'],
        ['door'],
      ],
    );
    final full = scene.replacing({
      'floor': form(8),
      'door': form(8),
    }, maxLayers: 1);
    expect(full.arrays.length, 4);
    expect({for (final a in full.arrays) a.file}.length, 4);
    expect(full.textureAt('door'), (3, 0));
  });

  test('a scene without a replaced texture stays as it is', () {
    expect(scene.replacing(const {}), same(scene));
    expect(scene.replacing({'window': form(8)}), same(scene));
    expect(scene.used, scene.arrays);
  });
}
