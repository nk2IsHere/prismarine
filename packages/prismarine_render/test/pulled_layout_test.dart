import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:prismarine_render/prismarine_render.dart';

// Tests the passes that a layout draws in pulled form, those it leaves
// unculled and the blocks and textures that split its buckets.
void main() {
  final layout = PulledLayout(
    objectRow: RowLayout('object', const []),
    instanceRow: RowLayout('instance', const []),
    passes: const {'main', 'glow_over'},
    passPrefixes: const ['main ', 'light '],
    unculled: const {'shadows'},
    unculledPrefixes: const ['light '],
    cameraBlock: 'Camera',
    objectBlock: 'Object',
    instanceBlock: 'Instance',
    materialBaseBlock: 'MaterialBase',
    materialMainBlock: 'MaterialMain',
    materialTexturePrefix: 'Material',
    uvTransforms: const [],
    cascadesBuffer: 'cascades',
    frustumPlanes: (_) => const [],
  );

  test('the named passes and those a prefix starts', () {
    expect(layout.pulls('main'), isTrue);
    expect(layout.pulls('glow_over'), isTrue);
    expect(layout.pulls('main ui_dialog.scene'), isTrue);
    expect(layout.pulls('mainly'), isFalse);
    expect(layout.pulls('resolve'), isFalse);
  });

  test('the unculled passes by name and by prefix', () {
    expect(layout.isUnculled('shadows'), isTrue);
    expect(layout.isUnculled('light lamp_01'), isTrue);
    expect(layout.isUnculled('main'), isFalse);
    expect(layout.isUnculled('main ui_dialog.scene'), isFalse);
    expect(layout.isUnculled('lights'), isFalse);
  });

  // A stage that declares the camera, a skin block and a frame texture, as
  // a pulled vertex stage of a shadow map does.
  final vertex = ShaderRecord({
    'stage': 'vertex',
    'blocks': [
      {'name': 'Camera', 'slot': 0, 'rows': 4},
      {'name': 'Object', 'slot': 1, 'rows': 4},
    ],
    'textures': [
      {'name': 'noise', 'type': 'texture2D', 'slot': 0},
      {'name': 'Material0', 'type': 'texture2DArray', 'slot': 1},
    ],
  }, null);

  test('a bucket key holds the blocks that the stage declares', () {
    expect(layout.bindsBlock(vertex, 'Camera'), isTrue);
    // A block that no pulled stage reads does not split a bucket.
    expect(layout.bindsBlock(vertex, 'CasterBatch'), isFalse);
    expect(layout.bindsBlock(null, 'Camera'), isFalse);
    // A row block is read from the rows, not from the bucket.
    expect(layout.bindsBlock(vertex, 'Object'), isFalse);
  });

  test('a bucket key holds the textures that the stage declares', () {
    expect(layout.bindsTexture(vertex, 'noise'), isTrue);
    expect(layout.bindsTexture(vertex, 'other'), isFalse);
    // A material texture is read from its array by layer.
    expect(layout.bindsTexture(vertex, 'Material0'), isFalse);
  });
}
