import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:test/test.dart';

import 'pending_reads.dart';

/// An archive of 48 entries of 1 MB, half stored random bytes and half zstd.
String _bigArchive(Directory dir) {
  final path = '${dir.path}/big.zip';
  final rnd = Random(7);
  final w = ArchiveWriter(path);
  for (var k = 0; k < 48; k++) {
    final b = Uint8List(1 << 20);
    for (var i = 0; i < b.length; i++) {
      b[i] = k.isEven ? rnd.nextInt(256) : 97 + rnd.nextInt(4);
    }
    w.addBytes('e$k.bin', b, time: 0, store: k.isEven);
  }
  w.finish();
  return path;
}

void main() {
  late Directory dir;
  late String big;
  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('pending_reads_test');
    big = _bigArchive(dir);
  });
  tearDownAll(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows does not delete a file that reads in flight hold open.
      if (!Platform.isWindows) rethrow;
    }
  });

  test(
    'isolates killed with reads in flight, 40 rounds, then every read of this isolate',
    () async {
      for (var round = 0; round < 40; round++) {
        final started = ReceivePort();
        final path = big;
        final i = await Isolate.spawn((SendPort p) {
          p.send(startReads(path, rounds: 2));
        }, started.sendPort);
        await started.first;
        i.kill(priority: Isolate.immediate);
      }
      final a = Archive.open(big);
      addTearDown(a.close);
      final all = [for (var i = 0; i < a.count; i++) i];
      final one = await Future.wait([for (final i in all) a.readAsync(i)]);
      final many = await a.readManyAsync(all);
      for (final i in all) {
        final want = a.read(i);
        expect(one[i], want, reason: 'entry $i');
        expect(many[i], want, reason: 'entry $i');
      }
    },
  );

  for (final mode in ['kill', 'self']) {
    test('a process that ends with reads in flight ($mode), 10 rounds', () {
      for (var round = 0; round < 10; round++) {
        final r = Process.runSync(Platform.resolvedExecutable, [
          'run',
          'test/pending_reads.dart',
          big,
          mode,
        ]);
        expect(r.stderr, isNot(contains(': error:')), reason: 'round $round');
        // The VM ends with 255 after its main isolate is killed.
        expect(r.exitCode, mode == 'kill' ? 0 : 255, reason: 'round $round');
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('the test file ends with reads in flight', () {
    expect(startReads(big), greaterThan(0));
  });
}
