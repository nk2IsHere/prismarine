import 'package:prismarine_snap/prismarine_snap.dart';
import 'package:prismarine_ui/prismarine_ui.dart';
import 'package:test/test.dart';

void main() {
  test('a delta carries text beyond ASCII and long deltas', () {
    final m = UiModel();
    final r = UiReplica();
    final long = 'x' * 5000;
    m
      ..set('note', 'text', 'text', 'Größe ✓ 字')
      ..set('note', 'text', 'long', long)
      ..set('note', 'text', 'n', -0.0);
    final delta = m.takeDelta()!;
    expect(delta.length, greaterThan(5000));
    r.apply(delta);
    expect(r.get('note', 'text', 'text'), 'Größe ✓ 字');
    expect(r.get('note', 'text', 'long'), long);
    expect((r.get('note', 'text', 'n')! as double).isNegative, isTrue);
    m.set('note', 'text', 'text', 'Größe ✓ 字!');
    r.apply(m.takeDelta()!);
    expect(r.get('note', 'text', 'text'), 'Größe ✓ 字!');
  });

  test('a delta carries the changed screens to the replica', () {
    final m = UiModel()..clock = 2;
    final r = UiReplica();
    expect(m.takeDelta(), isNull);
    m
      ..open('note')
      ..set('note', 'text', 'text', 'Hello')
      ..set('note', 'text', 'shown', true)
      ..set('menu', 'a', 'n', 3.5)
      ..replace('ui_note');
    r.apply(m.takeDelta()!);
    expect(r.replaced, {'ui_note'});
    expect(r.isOpen('note'), isTrue);
    expect(r.get('note', 'text', 'text'), 'Hello');
    expect(r.get('menu', 'a', 'n'), 3.5);
    expect(r.screens['note']!.items['text']!.at, 2);
    expect(m.takeDelta(), isNull);

    m
      ..clock = 3
      ..set('note', 'text', 'shown', true);
    expect(m.takeDelta(), isNull, reason: 'the same value changes nothing');
    m
      ..set('note', 'text', 'text', null)
      ..close('note');
    r.apply(m.takeDelta()!);
    expect(r.changed, ['note']);
    expect(r.isOpen('note'), isFalse);
    expect(r.get('note', 'text', 'text'), isNull);
    expect(r.get('menu', 'a', 'n'), 3.5, reason: 'an unchanged screen stays');
    expect(r.replaced, {'ui_note'}, reason: 'unchanged, not sent');
    expect(r.version, 2);
    m.restore('ui_note');
    r.apply(m.takeDelta()!);
    expect(r.replaced, isEmpty);
  });

  test('a snapshot restores the model and resets the replica', () {
    final reg = SnapRegistry();
    registerUiSnap(reg);
    final m = UiModel()
      ..clock = 5
      ..open('note')
      ..set('note', 'branch', 'text', 'Story')
      ..set('note', 'branch', 'shown', true)
      ..replace('ui_note');
    m.takeDelta();
    final w = SnapWriter(reg)..known(m);
    w
      ..fillKnown(m)
      ..finish();
    final bytes = w.takeBytes();

    final back = UiModel();
    final stale = UiReplica()
      ..apply((UiModel()..set('old', 'x', 'y', 1.0)).takeDelta()!);
    final r = SnapReader(reg, bytes)..known(back);
    r
      ..fillKnown(back)
      ..finish();
    expect(back.clock, 5);
    stale.apply(back.takeDelta()!);
    expect(stale.screens.keys, ['note']);
    expect(stale.get('note', 'branch', 'text'), 'Story');
    expect(stale.get('note', 'branch', 'shown'), true);
    expect(stale.replaced, {'ui_note'});
  });

  test('events have a route form', () {
    const e = UiEvent('choice', '2', 'pick');
    expect(UiEvent.fromJson(e.toJson()), e);
    expect(
      UiEvent.fromJson(['s', 'i', 'a', 1]),
      const UiEvent('s', 'i', 'a', 1.0),
    );
    expect(() => UiEvent.fromJson(['s']), throwsFormatException);
  });
}
