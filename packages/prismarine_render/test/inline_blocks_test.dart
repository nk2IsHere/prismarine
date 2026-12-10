import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// The buffers are the renderer's own, not part of the package's API.
// ignore: implementation_imports
import 'package:prismarine_render/src/inline_blocks.dart';

void main() {
  // A buffer is a copy of the block's bytes when it is made, as a runner's
  // device buffer of an inline block.
  late InlineBlocks<Uint8List> blocks;
  late List<Uint8List> released;
  Uint8List bind(Uint8List bytes) =>
      blocks.byBlock[bytes] ??= Uint8List.fromList(bytes);

  setUp(() {
    released = [];
    blocks = InlineBlocks<Uint8List>(released.add);
  });

  test('a role block rewritten in place binds its new bytes', () {
    final role = Uint8List(0);
    final bytes = Uint8List.fromList([1, 1, 1, 1]);
    blocks.begin(1, {role: bytes}, fixedBlocks: false);
    expect(bind(bytes), [1, 1, 1, 1]);
    bytes.fillRange(0, 4, 2);
    blocks.begin(2, {role: bytes}, fixedBlocks: false);
    expect(bind(bytes), [2, 2, 2, 2]);
    bytes.fillRange(0, 4, 3);
    blocks.begin(3, {role: bytes}, fixedBlocks: false);
    expect(bind(bytes), [3, 3, 3, 3]);
  });

  test('a fixed plan binds a role block it bound before by identity', () {
    final role = Uint8List(0);
    final bytes = Uint8List.fromList([1, 1, 1, 1]);
    blocks.begin(1, {role: bytes}, fixedBlocks: true);
    final first = bind(bytes);
    blocks.begin(2, {role: bytes}, fixedBlocks: true);
    expect(identical(bind(bytes), first), isTrue);
    expect(released, isEmpty);
  });

  test('a renewed buffer is released after the runs in flight', () {
    final role = Uint8List(0);
    final bytes = Uint8List.fromList([1, 1, 1, 1]);
    blocks.begin(1, {role: bytes}, fixedBlocks: false);
    final first = bind(bytes);
    blocks.begin(2, {role: bytes}, fixedBlocks: false);
    bind(bytes);
    blocks.begin(3, {}, fixedBlocks: false);
    blocks.begin(4, {}, fixedBlocks: false);
    expect(released, isEmpty);
    blocks.begin(5, {}, fixedBlocks: false);
    expect(released.length, 1);
    expect(identical(released.single, first), isTrue);
  });
}
