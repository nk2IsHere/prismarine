import 'dart:convert';
import 'dart:typed_data';

import 'package:prismarine_kept/prismarine_kept.dart';

part 'ui_codec.dart';

/// One item of a screen with its values by key, in the order they were
/// first set. A value is null, a bool, a double or a String.
final class UiItem {
  /// The values. A key set to null is removed.
  final values = <String, Object?>{};

  /// The game clock when a value last changed.
  double at = 0;

  /// The [UiScreen.version] of the replica's screen when the item last
  /// changed. A model's items keep 0.
  int version = 0;

  /// The keys set or removed since the model's last delta, in the order of
  /// their first change.
  final _keys = KeptList<String>();

  /// True while the next delta sends the item whole, for an item made or a
  /// key removed since the last delta.
  bool _whole = true;

  /// True while the item is in its screen's [UiScreen._changed], under
  /// [_name].
  bool _queued = false;
  String _name = '';
}

/// One screen of the UI with its open flag and its items by name.
final class UiScreen {
  UiScreen(this.name);

  final String name;
  bool open = false;

  /// The game clock when the screen last opened or closed.
  double at = 0;

  final items = <String, UiItem>{};

  /// The count of the deltas that changed the replica's screen. A widget
  /// built from a version has nothing new to read while it holds. A model's
  /// screens keep 0.
  int version = 0;

  /// The [version] that last added or removed one of the replica's items.
  int itemsVersion = 0;

  /// The items changed and the names of the items removed since the
  /// model's last delta.
  final _changed = KeptList<UiItem>();
  final _removed = KeptList<String>();

  /// True while the screen is in the model's list of changed screens.
  bool _queued = false;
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

  /// The screens changed since the last take, in the order of their first
  /// change.
  final _dirty = KeptList<UiScreen>();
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

  void _touch(UiScreen s) {
    if (s._queued) return;
    s._queued = true;
    _dirty.add(s);
  }

  /// Opens [screen]. Its items stay as they were set.
  void open(String screen) {
    final s = _screen(screen);
    if (s.open) return;
    s
      ..open = true
      ..at = clock;
    _touch(s);
  }

  /// Closes [screen]. Its items stay as they were set.
  void close(String screen) {
    final s = screens[screen];
    if (s == null || !s.open) return;
    s
      ..open = false
      ..at = clock;
    _touch(s);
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
      // The replica would keep the key's place if it were set again.
      it._whole = true;
    } else {
      if (it.values[key] == value && it.values.containsKey(key)) return;
      it.values[key] = value;
      if (!it._whole && !_holds(it._keys, key)) it._keys.add(key);
    }
    it.at = clock;
    if (!it._queued) {
      it
        .._queued = true
        .._name = item;
      s._changed.add(it);
    }
    _touch(s);
  }

  static bool _holds(KeptList<String> keys, String key) {
    for (var i = 0; i < keys.length; i++) {
      if (keys[i] == key) return true;
    }
    return false;
  }

  /// The value of [key] of [item] in [screen], or null.
  Object? get(String screen, String item, String key) =>
      screens[screen]?.items[item]?.values[key];

  /// Removes [item] and its values from [screen].
  void removeItem(String screen, String item) {
    final s = screens[screen];
    if (s?.items.remove(item) == null) return;
    s!._removed.add(item);
    _touch(s);
  }

  /// Whether the model changed since the last [takeDelta].
  bool get changed => _reset || _replacedChanged || _dirty.isNotEmpty;

  /// The changes since the last take as bytes for [UiReplica.apply], or
  /// null when nothing changed. A delta after [sendAll] holds every screen
  /// whole, and otherwise the changed items of each changed screen.
  Uint8List? takeDelta() {
    if (!changed) return null;
    final bytes = _encodeUiDelta(
      this,
      reset: _reset,
      replaced: _reset || _replacedChanged ? replaced : null,
    );
    for (var i = 0; i < _dirty.length; i++) {
      final s = _dirty[i].._queued = false;
      for (var k = 0; k < s._changed.length; k++) {
        s._changed[k]
          .._queued = false
          .._whole = false
          .._keys.clear();
      }
      s._changed.clear();
      s._removed.clear();
    }
    _dirty.clear();
    _reset = false;
    _replacedChanged = false;
    return bytes;
  }

  /// Sends the whole model with the next delta, for a replica that
  /// starts empty, as after a restored snapshot or for a new UI isolate.
  void sendAll() {
    _reset = true;
    for (var i = 0; i < _dirty.length; i++) {
      _dirty[i]._queued = false;
    }
    _dirty.clear();
    for (final s in screens.values) {
      for (final it in s.items.values) {
        it
          .._queued = false
          .._whole = false
          .._keys.clear();
      }
      s
        .._changed.clear()
        .._removed.clear()
        .._queued = true;
      _dirty.add(s);
    }
  }

  /// Clears every screen (a new state that starts empty).
  void clear() {
    screens.clear();
    replaced.clear();
    sendAll();
  }
}

/// The UI model as the UI isolate keeps it, made current by each delta. A
/// delta changes the screens and items in place and raises the
/// [UiScreen.version] of each screen that it changed.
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
    _decodeUiDelta(delta, this);
    version++;
  }

  bool isOpen(String screen) => screens[screen]?.open ?? false;

  Object? get(String screen, String item, String key) =>
      screens[screen]?.items[item]?.values[key];
}
