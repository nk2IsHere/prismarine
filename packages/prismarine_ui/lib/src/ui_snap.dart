import 'package:prismarine_snap/prismarine_snap.dart';

import 'ui_model.dart';

/// Registers the snapshot codec of [UiModel]. A model is a known object of
/// the snapshot: the reader fills its own model, which then sends itself
/// whole with its next delta.
void registerUiSnap(SnapRegistry reg) {
  reg.codec<UiModel>(
    'prismarine_ui.UiModel',
    write: (w, m) {
      w
        ..f64(m.clock)
        ..strs(m.replaced)
        ..uint(m.screens.length);
      for (final s in m.screens.values) {
        w
          ..str(s.name)
          ..boolean(s.open)
          ..f64(s.at)
          ..uint(s.items.length);
        for (final MapEntry(key: name, value: item) in s.items.entries) {
          w
            ..str(name)
            ..f64(item.at)
            ..uint(item.values.length);
          for (final MapEntry(:key, :value) in item.values.entries) {
            w
              ..str(key)
              ..value(value);
          }
        }
      }
    },
    read: (r, m) {
      m.screens.clear();
      m.clock = r.f64();
      m.replaced
        ..clear()
        ..addAll(r.strs());
      for (var n = r.uint(); n > 0; n--) {
        final s = UiScreen(r.str())
          ..open = r.boolean()
          ..at = r.f64();
        for (var k = r.uint(); k > 0; k--) {
          final name = r.str();
          final item = UiItem()..at = r.f64();
          for (var v = r.uint(); v > 0; v--) {
            item.values[r.str()] = r.value();
          }
          s.items[name] = item;
        }
        m.screens[s.name] = s;
      }
      m.sendAll();
    },
  );
}
