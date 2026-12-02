import 'dart:io';

import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:prismarine_audio_out/prismarine_audio_out.dart';
import 'package:test/test.dart';

import 'decode_test.dart' show mp3, ogg, readAll;

void main() {
  test('a sound mapped to a stored entry of an archive reads as its file', () {
    final dir = Directory.systemTemp.createTempSync('sound_range').path;
    addTearDown(() {
      unmapSoundRanges();
      Directory(dir).deleteSync(recursive: true);
    });
    final w = ArchiveWriter('$dir/pack.zip');
    w.addFile('audio/a.ogg', ogg, store: true);
    w.addFile('audio/b.mp3', mp3, store: true);
    w.finish();
    final a = Archive.open('$dir/pack.zip');
    addTearDown(a.close);
    for (final name in ['audio/a.ogg', 'audio/b.mp3']) {
      final i = a.find(name)!;
      expect(a.entry(i).stored, isTrue);
      final path = '$dir/pack/$name';
      expect(soundExists(path), isFalse);
      mapSoundRange(path, a.path, a.dataOffset(i), a.entry(i).size);
      expect(soundExists(path.toUpperCase()), isTrue);
    }
    expect(
      decodeAudioFile('$dir/pack/audio/a.ogg').samples,
      decodeAudioFile(ogg).samples,
    );
    expect(
      decodeAudioFile('$dir/pack/audio/b.mp3').samples,
      decodeAudioFile(mp3).samples,
    );
    final cached = CachedPcmSource.acquire('$dir/pack/audio/b.mp3');
    expect(cached.wait(), isTrue);
    expect(readAll(cached), decodeAudioFile(mp3).samples);
    unmapSoundRanges();
    expect(soundExists('$dir/pack/audio/a.ogg'), isFalse);
  });
}
