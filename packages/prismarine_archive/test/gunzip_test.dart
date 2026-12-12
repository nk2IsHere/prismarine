import 'dart:io';
import 'dart:typed_data';

import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:test/test.dart';

void main() {
  final data = Uint8List.fromList([
    for (var i = 0; i < 400000; i++) (i * 7 + (i >> 9)) & 0xff,
  ]);
  final gz = Uint8List.fromList(gzip.encode(data));

  test('gunzipOwned gives the bytes of gzip.decode', () {
    final o = gunzipOwned(gz);
    expect(o.bytes, gzip.decode(gz));
    o.free();
    o.free();
  });

  test('gunzipOwnedAsync gives the same bytes, several at once', () async {
    final all = await Future.wait([
      for (var k = 0; k < 6; k++) gunzipOwnedAsync(gz),
    ]);
    for (final o in all) {
      expect(o.bytes, data);
      o.free();
    }
    final empty = await gunzipOwnedAsync(
      Uint8List.fromList(gzip.encode(const [])),
    );
    expect(empty.bytes, isEmpty);
    empty.free();
  });

  test('two members inflate as gzip.decode inflates them', () {
    final two = Uint8List.fromList([
      ...gzip.encode([1, 2, 3]),
      ...gzip.encode([4, 5]),
    ]);
    final o = gunzipOwned(two);
    expect(o.bytes, gzip.decode(two));
    o.free();
  });

  test('data that is not gzip fails', () async {
    final bad = Uint8List.fromList(gz)..[gz.length - 6] ^= 0xff;
    expect(() => gunzipOwned(bad), throwsA(isA<ArchiveException>()));
    await expectLater(
      gunzipOwnedAsync(Uint8List(40)),
      throwsA(isA<ArchiveException>()),
    );
  });
}
