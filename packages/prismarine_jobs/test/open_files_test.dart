import 'dart:io';

import 'package:prismarine_jobs/prismarine_jobs.dart';
import 'package:test/test.dart';

void main() {
  test('the soft limit of open files rises and stays', () {
    final first = raiseOpenFiles();
    if (Platform.isWindows) {
      expect(first, isNull);
      return;
    }
    expect(first, greaterThanOrEqualTo(256));
    expect(raiseOpenFiles(), first);
    // A lower cap does not lower the limit.
    expect(raiseOpenFiles(cap: 64), first);
  });
}
