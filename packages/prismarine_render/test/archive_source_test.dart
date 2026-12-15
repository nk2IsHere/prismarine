import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:prismarine_render/prismarine_render.dart';

void main() {
  test('an archive source reads and lists as a folder source does', () async {
    final root = Directory.systemTemp.createTempSync('source').path;
    addTearDown(() => Directory(root).deleteSync(recursive: true));
    final files = {
      'cooked/shaders/bundle/metal/a.shaderbundle.gz': 'bundle',
      'cooked/Scene/cooked.json': '{"version": $cookVersion}',
      'cooked/Scene/pool_0.glb': 'pool',
      'other.txt': 'other',
    };
    final w = ArchiveWriter('$root/content.zip');
    for (final MapEntry(:key, :value) in files.entries) {
      File('$root/folder/$key')
        ..createSync(recursive: true)
        ..writeAsStringSync(value);
      w.addBytes(key, utf8.encode(value), time: 0);
    }
    w.finish();
    final archive = Archive.open('$root/content.zip');
    addTearDown(archive.close);
    final packed = pulledSource(ArchiveSource(archive))!;
    final folder = pulledSource(FolderSource('$root/folder'))!;
    expect(packed.label, '$root/content.zip:cooked');
    for (final s in [packed, folder]) {
      expect(s.folders('')..sort(), ['Scene', 'shaders']);
      expect(s.files('Scene')..sort(), ['cooked.json', 'pool_0.glb']);
      expect(s.files('shaders'), ['bundle/metal/a.shaderbundle.gz']);
      expect(s.exists('Scene/pool_0.glb'), isTrue);
      expect(s.exists('Scene/pool_1.glb'), isFalse);
      final scene = s.at('Scene');
      expect(utf8.decode(scene.read('pool_0.glb')), 'pool');
      expect(utf8.decode(await scene.readAsync('pool_0.glb')), 'pool');
      expect(
        utf8.decode(await Isolate.run(scene.reader('pool_0.glb'))),
        'pool',
      );
    }
    // Only the archive source compares paths without case on every OS. A
    // folder source compares them as its file system does.
    expect(packed.exists('scene/pool_0.glb'), isTrue);
    expect(utf8.decode(packed.read('SCENE/POOL_0.GLB')), 'pool');
    expect(() => packed.read('missing'), throwsA(isA<ArchiveException>()));
  });
}
