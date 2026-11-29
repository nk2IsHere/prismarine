import 'dart:io';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  test('no setting names another cooked directory', () {
    final none = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(none).deleteSync(recursive: true));
    expect(pulledDir(none), isNull);
  });

  test('a cooked directory of the current version is found', () {
    final content = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(content).deleteSync(recursive: true));
    Directory('$content/cooked/shaders/bundle').createSync(recursive: true);
    expect(pulledDir(content), isNull);
    File('$content/cooked/scene/cooked.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version": $cookVersion}');
    expect(pulledDir(content), '$content/cooked');
    File(
      '$content/cooked/scene/cooked.json',
    ).writeAsStringSync('{"version": ${cookVersion - 1}}');
    expect(pulledDir(content), isNull);
  });
}
