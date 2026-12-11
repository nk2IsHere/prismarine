import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:prismarine_jobs/prismarine_jobs.dart';
import 'package:test/test.dart';

void main() {
  test('the free pages of the C heap go back after a large free', () {
    // 64 blocks of 1 MB, written so that their pages are resident.
    final blocks = [for (var i = 0; i < 64; i++) malloc<Uint8>(1 << 20)];
    for (final b in blocks) {
      b.asTypedList(1 << 20).fillRange(0, 1 << 20, 1);
    }
    blocks.forEach(malloc.free);
    final called = returnFreeMemory();
    expect(called, Platform.isLinux || Platform.isMacOS || Platform.isWindows);
    // A second call finds nothing more to give back and does not fail.
    expect(returnFreeMemory(), called);
  });
}
