import 'dart:math';

import 'package:prismarine_ui/prismarine_ui.dart';
import 'package:test/test.dart';

/// The model's screens as the replica must hold them: items and keys in
/// their order. Screens compare by name.
Map<String, Object?> _state(Map<String, UiScreen> screens) => {
  for (final s in screens.values)
    s.name: [
      s.open,
      s.at,
      [
        for (final MapEntry(key: n, value: i) in s.items.entries)
          [
            n,
            i.at,
            i.values.entries.map((e) => [e.key, e.value]).toList(),
          ],
      ],
    ],
};

void main() {
  test('the replica equals the model after each delta', () {
    final rnd = Random(7);
    final m = UiModel();
    final r = UiReplica();
    final screens = ['a', 'b', 'c'], items = ['i0', 'i1', 'i2', 'i3', 'i4'];
    final keys = ['x', 'y', 'shown', 'text'];
    Object? value() => switch (rnd.nextInt(6)) {
      0 => null,
      1 => rnd.nextBool(),
      2 => 'v${rnd.nextInt(3)}',
      _ => rnd.nextInt(4).toDouble(),
    };
    for (var frame = 0; frame < 3000; frame++) {
      m.clock = frame.toDouble();
      for (var op = rnd.nextInt(8); op > 0; op--) {
        final s = screens[rnd.nextInt(3)], i = items[rnd.nextInt(5)];
        switch (rnd.nextInt(10)) {
          case 0:
            m.removeItem(s, i);
          case 1:
            m.open(s);
          case 2:
            m.close(s);
          case 3 when frame % 500 == 499:
            m.sendAll();
          default:
            m.set(s, i, keys[rnd.nextInt(4)], value());
        }
      }
      final versions = {for (final s in r.screens.values) s.name: s.version};
      final d = m.takeDelta();
      if (d != null) r.apply(d);
      expect(_state(r.screens), _state(m.screens), reason: 'frame $frame');
      for (final s in r.screens.values) {
        final before = versions[s.name];
        if (before == null) continue;
        expect(
          s.version != before,
          d != null && r.changed.contains(s.name),
          reason: 'frame $frame screen ${s.name}',
        );
      }
    }
  });

  test('a changed value crosses alone and the screen object stays', () {
    final m = UiModel();
    final r = UiReplica();
    for (var i = 0; i < 50; i++) {
      m.set('mirror', 'agent$i', 'x', i.toDouble());
      m.set('mirror', 'agent$i', 'mesh', 'ui_card');
    }
    final whole = m.takeDelta()!;
    r.apply(whole);
    final screen = r.screens['mirror']!, item = screen.items['agent7']!;
    m.set('mirror', 'agent7', 'x', 70.0);
    final one = m.takeDelta()!;
    expect(one.length, lessThan(whole.length ~/ 20));
    r.apply(one);
    expect(identical(r.screens['mirror'], screen), isTrue);
    expect(identical(screen.items['agent7'], item), isTrue);
    expect(item.values['x'], 70.0);
    expect(item.version, screen.version);
    expect(screen.items['agent8']!.version, lessThan(screen.version));
    expect(screen.itemsVersion, lessThan(screen.version));
    m.removeItem('mirror', 'agent8');
    r.apply(m.takeDelta()!);
    expect(screen.items.containsKey('agent8'), isFalse);
    expect(screen.itemsVersion, screen.version);
  });
}
