import 'dart:typed_data';

import 'ui_codec.dart';

/// One item of a screen with its values by key, in the order they were
/// first set. A value is null, a bool, a double or a String.
final class UiItem {
  /// The values. A key set to null is removed.
  final values = <String, Object?>{};

  /// The game clock when a value last changed.
  double at = 0;
}

/// One screen of the UI with its open flag and its items by name.
final class UiScreen {
  UiScreen(this.name);

  final String name;
  bool open = false;

  /// The game clock when the screen last opened or closed.
  double at = 0;

  final items = <String, UiItem>{};
}

/// The UI that the simulation shows as plain data, screens with items and
/// their values. The simulation changes it and [takeDelta] gives the
/// changes since the last take as bytes for a [UiReplica]. A snapshot holds
/// it whole.
final class UiModel {
  /// The game clock, set by the host before each tick. Changes are stamped
  /// with it.
  double clock = 0;

  final screens = <String, UiScreen>{};

  /// The host's views that the UI draws in their place, by name. The
  /// renderer leaves them out of its frames while they keep running.
  final replaced = <String>{};

  final _dirty = <String>{};
  bool _reset = false, _replacedChanged = false;

  /// Adds [view] to [replaced].
  void replace(String view) {
    if (replaced.add(view)) _replacedChanged = true;
  }

  /// Removes [view] from [replaced].
  void restore(String view) {
    if (replaced.remove(view)) _replacedChanged = true;
  }

  UiScreen _screen(String name) =>
      screens[name] ??= UiScreen(name); // alloc: a screen's first use

  /// Opens [screen]. Its items stay as they were set.
  void open(String screen) {
    final s = _screen(screen);
    if (s.open) return;
    s
      ..open = true
      ..at = clock;
    _dirty.add(screen);
  }

  /// Closes [screen]. Its items stay as they were set.
  void close(String screen) {
    final s = screens[screen];
    if (s == null || !s.open) return;
    s
      ..open = false
      ..at = clock;
    _dirty.add(screen);
  }

  bool isOpen(String screen) => screens[screen]?.open ?? false;

  /// Sets [key] of [item] in [screen] to [value], which is null, a bool, a
  /// double or a String. Null removes the key. Setting the value that is already
  /// there changes nothing.
  void set(String screen, String item, String key, Object? value) {
    assert(
      value == null || value is bool || value is double || value is String,
    );
    final s = _screen(screen);
    final i = s.items[item];
    if (i == null && value == null) return;
    final it = i ?? (s.items[item] = UiItem()); // alloc: an item's first use
    if (value == null) {
      if (!it.values.containsKey(key)) return;
      it.values.remove(key);
    } else {
      if (it.values[key] == value && it.values.containsKey(key)) return;
      it.values[key] = value;
    }
    it.at = clock;
    _dirty.add(screen);
  }

  /// The value of [key] of [item] in [screen], or null.
  Object? get(String screen, String item, String key) =>
      screens[screen]?.items[item]?.values[key];

  /// Removes [item] and its values from [screen].
  void removeItem(String screen, String item) {
    if (screens[screen]?.items.remove(item) == null) return;
    _dirty.add(screen);
  }

  /// Whether the model changed since the last [takeDelta].
  bool get changed => _reset || _replacedChanged || _dirty.isNotEmpty;

  /// The changes since the last take as bytes for [UiReplica.apply], or
  /// null when nothing changed. Each changed screen is sent whole.
  Uint8List? takeDelta() {
    if (!changed) return null;
    final bytes = encodeUiDelta(
      reset: _reset,
      screens: [for (final n in _dirty) screens[n]!], // alloc: only on a change
      replaced: _reset || _replacedChanged ? replaced : null,
    );
    _dirty.clear();
    _reset = false;
    _replacedChanged = false;
    return bytes;
  }

  /// Sends the whole model with the next delta, for a replica that
  /// starts empty, as after a restored snapshot or for a new UI isolate.
  void sendAll() {
    _reset = true;
    _dirty
      ..clear()
      ..addAll(screens.keys);
  }

  /// Clears every screen (a new state that starts empty).
  void clear() {
    screens.clear();
    replaced.clear();
    sendAll();
  }
}

/// The UI model as the UI isolate keeps it, made current by each delta.
final class UiReplica {
  final screens = <String, UiScreen>{};

  /// The model's [UiModel.replaced].
  final replaced = <String>{};

  /// Counts the deltas applied. A widget that saw a version has nothing new
  /// to read until it changes.
  int version = 0;

  /// The screens the last delta changed.
  final changed = <String>{};

  /// Applies [delta] from [UiModel.takeDelta].
  void apply(Uint8List delta) {
    changed.clear();
    decodeUiDelta(delta, _onReset, _onScreen, _onReplaced);
    version++;
  }

  // Tear-offs made once: closures passed per delta were made per delta.
  late final _onReset = _reset;
  late final _onScreen = _screen;
  late final _onReplaced = _replaced;

  void _reset(bool reset) {
    if (reset) screens.clear();
  }

  void _screen(UiScreen s) => changed.add((screens[s.name] = s).name);

  void _replaced(List<String> views) => replaced
    ..clear()
    ..addAll(views);

  bool isOpen(String screen) => screens[screen]?.open ?? false;

  Object? get(String screen, String item, String key) =>
      screens[screen]?.items[item]?.values[key];
}
