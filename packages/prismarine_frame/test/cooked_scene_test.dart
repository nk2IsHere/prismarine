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

  test('a replaced texture is in no array', () {
    expect(scene.textureAt('floor'), (0, 1));
    expect(scene.textureAt('floor', {'floor'}), isNull);
    expect(scene.textureAt('wall', {'floor'}), (0, 0));
    expect(scene.textureAt('window'), isNull);
  });

  test('the loads leave out an array whose layers are all replaced', () {
    expect(scene.loadsWith(const {}), [
      (stem: 'array_0', vkFormat: 134, file: false),
      (stem: 'array_1', vkFormat: 37, file: false),
    ]);
    expect(scene.loadsWith({'floor', 'door', 'window'}), [
      (stem: 'array_0', vkFormat: 134, file: false),
      (stem: 'floor', vkFormat: 134, file: true),
      (stem: 'door', vkFormat: 37, file: true),
    ]);
  });
}
