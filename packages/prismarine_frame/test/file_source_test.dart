import 'dart:io';
import 'dart:isolate';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  test('a folder source reads, lists and narrows to its folders', () async {
    final root = Directory.systemTemp.createTempSync('source').path;
    addTearDown(() => Directory(root).deleteSync(recursive: true));
    File('$root/a/b/c.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('c');
    File('$root/a/d.txt').writeAsStringSync('d');
    final s = FolderSource(root);
    expect(s.folders(''), ['a']);
    expect(s.folders('a'), ['b']);
    expect(s.folders('missing'), isEmpty);
    expect(s.files('a')..sort(), ['b/c.txt', 'd.txt']);
    expect(s.exists('a/d.txt'), isTrue);
    expect(s.exists('a/e.txt'), isFalse);
    final a = s.at('a');
    expect(a.label, '$root/a');
    expect(String.fromCharCodes(a.read('b/c.txt')), 'c');
    expect(String.fromCharCodes(await a.readAsync('d.txt')), 'd');
    expect(String.fromCharCodes(await Isolate.run(a.reader('d.txt'))), 'd');
  });

  test('pulledSource finds the cooked directory of a source', () {
    final content = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(content).deleteSync(recursive: true));
    Directory('$content/cooked/shaders/bundle').createSync(recursive: true);
    File('$content/cooked/scene/cooked.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version": $cookVersion}');
    final s = pulledSource(FolderSource(content));
    expect(s?.label, '$content/cooked');
    expect(s?.folders('')?..sort(), ['scene', 'shaders']);
  });
}
