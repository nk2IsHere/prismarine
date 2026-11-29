import 'dart:io';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

void main() {
  test('the pulled directory comes from the environment first', () {
    final none = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(none).deleteSync(recursive: true));
    final a = Directory('$none/a')..createSync();
    final b = Directory('$none/b')..createSync();
    expect(pulledDir(none, environment: {}), isNull);
    expect(pulledDir(none, environment: {'PRISMARINE_PULLED': a.path}), a.path);
    expect(pulledDir(none, environment: {'MCSM_PULLED': b.path}), b.path);
    expect(
      pulledDir(
        none,
        environment: {'PRISMARINE_PULLED': a.path, 'MCSM_PULLED': b.path},
      ),
      a.path,
    );
  });

  test('no value turns the pulled passes off', () {
    final none = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(none).deleteSync(recursive: true));
    for (final v in ['off', '$none/missing']) {
      expect(
        () => pulledDir(none, environment: {'MCSM_PULLED': v}),
        throwsStateError,
      );
    }
  });

  test('a cooked directory of the current version is found', () {
    final content = Directory.systemTemp.createTempSync('pulled').path;
    addTearDown(() => Directory(content).deleteSync(recursive: true));
    Directory('$content/cooked/shaders/bundle').createSync(recursive: true);
    expect(pulledDir(content, environment: {}), isNull);
    File('$content/cooked/scene/cooked.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version": $cookVersion}');
    expect(pulledDir(content, environment: {}), '$content/cooked');
    File(
      '$content/cooked/scene/cooked.json',
    ).writeAsStringSync('{"version": ${cookVersion - 1}}');
    expect(pulledDir(content, environment: {}), isNull);
  });
}
