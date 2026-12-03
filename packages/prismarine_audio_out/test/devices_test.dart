import 'package:prismarine_audio_out/prismarine_audio_out.dart';
import 'package:test/test.dart';

void main() {
  test('lists the output devices with their ids, names and layouts', () {
    final devices = AudioDevices.list();
    for (final d in devices) {
      expect(d.id, isNotEmpty);
      expect(d.name, contains(d.shortName));
      expect(d.layouts.every((c) => const [2, 6, 8].contains(c)), isTrue);
    }
    expect(devices.where((d) => d.isDefault).length, lessThanOrEqualTo(1));
  });

  test('a chosen device that is missing plays on the system default', () {
    if (AudioDevices.list().isEmpty) return;
    AudioDevices.choose(id: 'missing:device', channels: 2);
    addTearDown(AudioDevices.choose);
    final s = PcmPushStream.start()..muted = true;
    addTearDown(s.dispose);
    final o = AudioDevices.opened()!;
    expect(o.missing, isTrue);
    expect(o.follows, isTrue);
    expect(o.format!.channels, 2);
    expect(o.error, isEmpty);
  });
}
