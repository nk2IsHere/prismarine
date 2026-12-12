import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:test/test.dart';

Uint8List _text(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) 97 + (i % 7)]);

/// Python 3.14 or later, which reads zstd entries, or null.
String? _python() {
  for (final p in ['python3.14', '/opt/homebrew/bin/python3.14', 'python3']) {
    try {
      final r = Process.runSync(p, [
        '-I',
        '-c',
        'import sys; from compression import zstd; print(sys.version)',
      ]);
      if (r.exitCode == 0) return p;
    } on ProcessException {
      continue;
    }
  }
  return null;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('archive_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('writes entries and reads them back by name, range and batch', () {
    final out = '${dir.path}/a.zip';
    final w = ArchiveWriter(out);
    w.addBytes('scenes/Room.json', _text(200000), time: 1764676800);
    w.addBytes('audio/x.ogg', _text(4000), time: 1764676800, store: true);
    w.finish();

    final a = Archive.open(out);
    addTearDown(a.close);
    expect(a.count, 2);
    expect(a.names(), ['scenes/Room.json', 'audio/x.ogg']);
    final i = a.find('SCENES/room.JSON')!;
    final e = a.entry(i);
    expect((e.size, e.method, e.time), (200000, 93, 1764676800));
    expect(a.read(i), _text(200000));
    expect(a.read(i, 1000, 10), _text(200000).sublist(1000, 1010));
    final owned = a.readOwned(i);
    expect(owned.bytes, _text(200000));
    owned
      ..free()
      ..free();
    final s = a.find('audio/x.ogg')!;
    expect(a.entry(s).stored, isTrue);
    final raw = File(out).openSync()..setPositionSync(a.dataOffset(s));
    expect(raw.readSync(4000), _text(4000));
    raw.closeSync();
    expect(a.readMany([s, i]), [_text(4000), _text(200000)]);
    expect(a.find('missing'), isNull);
    expect(a.list(''), [
      (path: 'scenes', entry: null),
      (path: 'audio', entry: null),
    ]);
    expect(a.list('SCENES'), [(path: 'scenes/Room.json', entry: i)]);
    expect(a.list('none'), isEmpty);
    expect(Archive.holds(out, 'AUDIO/X.ogg'), isTrue);
    expect(Archive.holds(out, 'audio/y.ogg'), isFalse);
    expect(
      [a.hasFolder('Scenes'), a.hasFolder(''), a.hasFolder('x')],
      [true, true, false],
    );
    expect(a.name(a.find('SCENES/ROOM.JSON')!), 'scenes/Room.json');
  });

  test('reads on the library\'s threads while the isolate goes on', () async {
    final out = '${dir.path}/a.zip';
    ArchiveWriter(out)
      ..addBytes('meshes/Big.glb', _text(300000), time: 1764676800)
      ..addBytes('meshes/stored.bin', _text(5000), time: 0, store: true)
      ..addBytes('Ünïcode/Name.txt', _text(10), time: 0)
      ..finish();
    final a = Archive.open(out);
    addTearDown(a.close);
    final big = a.find('MESHES/big.glb')!, st = a.find('meshes/stored.bin')!;
    expect(a.find('ünïcode/name.TXT'), a.find('Ünïcode/Name.txt'));
    expect(await a.readAsync(big), _text(300000));
    expect(await a.readAsync(big, 0, 20), _text(20));
    expect(
      await a.readAsync(big, 250000, 1000),
      _text(300000).sublist(250000, 251000),
    );
    expect(await a.readAsync(st, 4000), _text(5000).sublist(4000));
    final both = await Future.wait([
      a.readManyAsync([st, big]),
      a.readAsync(big, 7, 3),
    ]);
    expect(both[0], [_text(5000), _text(300000)]);
    expect(both[1], _text(10).sublist(7, 10));
    await expectLater(
      a.readAsync(big, 299999, 2),
      throwsA(isA<ArchiveException>()),
    );
  });

  test('copies entries raw and refuses names that differ in case', () {
    final src = '${dir.path}/src.zip';
    ArchiveWriter(src)
      ..addBytes('a.txt', _text(5000), time: 1764676800)
      ..finish();
    final from = Archive.open(src);
    addTearDown(from.close);
    final out = '${dir.path}/out.zip';
    final w = ArchiveWriter(out, ordered: true, threads: 2);
    File('${dir.path}/b.txt').writeAsBytesSync(_text(3000));
    w.addFile('b.txt', '${dir.path}/b.txt');
    w.copy(from, 0);
    expect(
      () => w.addBytes('A.TXT', [1], time: 0),
      throwsA(isA<ArchiveException>()),
    );
    w.finish();
    final a = Archive.open(out);
    addTearDown(a.close);
    expect(a.names(), ['b.txt', 'a.txt']);
    expect(a.entry(1).packed, from.entry(0).packed);
    expect(a.read(1), _text(5000));
  });

  test('a queued writer writes the entries of a streaming one in order', () {
    final src = '${dir.path}/src.zip';
    ArchiveWriter(src)
      ..addBytes('c.txt', _text(7000), time: 1764676800)
      ..finish();
    final from = Archive.open(src);
    addTearDown(from.close);
    // Both writers read one file with a fixed time. An entry of a file has
    // the file's time. A file written again for the second writer can have a
    // later second.
    File('${dir.path}/f.txt')
      ..writeAsBytesSync(_text(3000))
      ..setLastModifiedSync(DateTime.utc(2025, 12, 2, 12, 30));
    void fill(ArchiveWriter w) {
      for (var i = 0; i < 200; i++) {
        w.addBytes('e$i.txt', _text(1000 + 37 * i), time: 1764676800 + i);
      }
      w.addFile('f.txt', '${dir.path}/f.txt');
      w.copy(from, 0);
      w.addBytes('s.txt', _text(500), time: 0, store: true);
    }

    final streamed = '${dir.path}/streamed.zip', queued = '${dir.path}/q.zip';
    final s = ArchiveWriter(streamed);
    fill(s);
    s.finish();
    final q = ArchiveWriter(queued, queued: true, threads: 3);
    fill(q);
    expect(
      () => q.addBytes('E0.TXT', [1], time: 0),
      throwsA(isA<ArchiveException>()),
    );
    q.finish();
    expect(File(queued).readAsBytesSync(), File(streamed).readAsBytesSync());
    final a = Archive.open(queued);
    addTearDown(a.close);
    expect(a.entry(a.find('f.txt')!).time, 1764678600);
  });

  test('isolates of the process share an open archive', () async {
    final out = '${dir.path}/a.zip';
    ArchiveWriter(out)
      ..addBytes('x', _text(100), time: 0)
      ..finish();
    final a = Archive.open(out);
    addTearDown(a.close);
    final (h, bytes) = await Isolate.run(() {
      final b = Archive.open(out);
      // The read's memory is freed when this isolate ends.
      final r = (b.handle, Uint8List.fromList(b.read(0)));
      b.close();
      return r;
    });
    expect(h, a.handle);
    expect(bytes, _text(100));
    expect(Archive.ofHandle(out, h).read(0), _text(100));
  });

  test('fails on a file that is not a zip', () {
    File('${dir.path}/no.zip').writeAsStringSync('not a zip');
    expect(
      () => Archive.open('${dir.path}/no.zip'),
      throwsA(
        isA<ArchiveException>().having(
          (e) => e.message,
          'message',
          contains('no.zip'),
        ),
      ),
    );
  });

  final python = _python();
  test("opens in Python's zipfile and reads a zip that Python deflated", () {
    final out = '${dir.path}/a.zip';
    ArchiveWriter(out)
      ..addBytes('t/one.json', _text(50000), time: 1764676800)
      ..addBytes('t/two.bin', _text(10), time: 1764676800, store: true)
      ..finish();
    final r = Process.runSync(python!, [
      '-I',
      '-c',
      'import sys, zipfile\n'
          'z = zipfile.ZipFile(sys.argv[1])\n'
          'assert z.testzip() is None\n'
          'assert [i.compress_type for i in z.infolist()] == [93, 0]\n'
          'with zipfile.ZipFile(sys.argv[2], "w", zipfile.ZIP_DEFLATED) as o:\n'
          '    o.writestr("d.txt", z.read("t/one.json"))\n',
      out,
      '${dir.path}/py.zip',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final p = Archive.open('${dir.path}/py.zip');
    addTearDown(p.close);
    expect(p.entry(0).method, 8);
    expect(p.read(0), _text(50000));
  }, skip: python == null ? 'no Python 3.14 with zstd' : false);
}
