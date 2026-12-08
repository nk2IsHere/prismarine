// The tables of the Wayland protocols for pointer constraints and relative
// pointers in native memory, in the layout of the code that wayland-scanner
// generates [SRC wayland-util.h, pointer-constraints-unstable-v1.xml,
// relative-pointer-unstable-v1.xml]. The tables live as long as the process.
import 'dart:ffi';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, calloc;

/// The size of a `struct wl_message`, a name, a signature and the types.
const wlMessageSize = 24;

/// The size of a `struct wl_interface`.
const wlInterfaceSize = 40;

/// A message of an interface, its name, its signature and the interface of
/// each argument. A null entry in [types] is an argument without an
/// interface.
typedef WlMessageSpec = ({String name, String signature, List<String?> types});

/// The requests and events of an interface.
typedef WlInterfaceSpec = ({
  List<WlMessageSpec> requests,
  List<WlMessageSpec> events,
});

/// The interfaces of `zwp_pointer_constraints_v1` and
/// `zwp_relative_pointer_manager_v1` at version 1 with their objects.
class WaylandProtocolTables {
  /// Builds the tables. [core] returns an interface of libwayland-client by
  /// name, such as `wl_surface`.
  WaylandProtocolTables(Pointer<Void> Function(String name) core) {
    for (final name in specs.keys) {
      _own[name] = calloc<Uint8>(wlInterfaceSize).cast();
    }
    Pointer<Void> find(String? name) =>
        name == null ? nullptr : (_own[name] ?? core(name));
    for (final MapEntry(key: name, value: spec) in specs.entries) {
      _fill(_own[name]!, name, spec, find);
    }
  }

  final _own = <String, Pointer<Void>>{};

  /// Returns the interface [name] of these protocols.
  Pointer<Void> operator [](String name) => _own[name]!;

  static void _fill(
    Pointer<Void> at,
    String name,
    WlInterfaceSpec spec,
    Pointer<Void> Function(String?) find,
  ) {
    final p = at.cast<Uint8>();
    p.cast<Pointer<Utf8>>().value = name.toNativeUtf8(allocator: calloc);
    (p + 8).cast<Int32>().value = 1;
    (p + 12).cast<Int32>().value = spec.requests.length;
    (p + 16).cast<Pointer<Uint8>>().value = _messages(spec.requests, find);
    (p + 24).cast<Int32>().value = spec.events.length;
    (p + 32).cast<Pointer<Uint8>>().value = _messages(spec.events, find);
  }

  static Pointer<Uint8> _messages(
    List<WlMessageSpec> list,
    Pointer<Void> Function(String?) find,
  ) {
    if (list.isEmpty) return nullptr;
    final m = calloc<Uint8>(wlMessageSize * list.length);
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      final at = m + wlMessageSize * i;
      final types = calloc<Pointer<Void>>(e.types.isEmpty ? 1 : e.types.length);
      for (var j = 0; j < e.types.length; j++) {
        types[j] = find(e.types[j]);
      }
      at.cast<Pointer<Utf8>>().value = e.name.toNativeUtf8(allocator: calloc);
      (at + 8).cast<Pointer<Utf8>>().value = e.signature.toNativeUtf8(
        allocator: calloc,
      );
      (at + 16).cast<Pointer<Pointer<Void>>>().value = types;
    }
    return m;
  }

  static const _none = <String?>[];

  /// The interfaces by name.
  static const specs = <String, WlInterfaceSpec>{
    'zwp_pointer_constraints_v1': (
      requests: [
        (name: 'destroy', signature: '', types: _none),
        (
          name: 'lock_pointer',
          signature: 'noo?ou',
          types: [
            'zwp_locked_pointer_v1',
            'wl_surface',
            'wl_pointer',
            'wl_region',
            null,
          ],
        ),
        (
          name: 'confine_pointer',
          signature: 'noo?ou',
          types: [
            'zwp_confined_pointer_v1',
            'wl_surface',
            'wl_pointer',
            'wl_region',
            null,
          ],
        ),
      ],
      events: [],
    ),
    'zwp_locked_pointer_v1': (
      requests: [
        (name: 'destroy', signature: '', types: _none),
        (
          name: 'set_cursor_position_hint',
          signature: 'ff',
          types: [null, null],
        ),
        (name: 'set_region', signature: '?o', types: ['wl_region']),
      ],
      events: [
        (name: 'locked', signature: '', types: _none),
        (name: 'unlocked', signature: '', types: _none),
      ],
    ),
    'zwp_confined_pointer_v1': (
      requests: [
        (name: 'destroy', signature: '', types: _none),
        (name: 'set_region', signature: '?o', types: ['wl_region']),
      ],
      events: [
        (name: 'confined', signature: '', types: _none),
        (name: 'unconfined', signature: '', types: _none),
      ],
    ),
    'zwp_relative_pointer_manager_v1': (
      requests: [
        (name: 'destroy', signature: '', types: _none),
        (
          name: 'get_relative_pointer',
          signature: 'no',
          types: ['zwp_relative_pointer_v1', 'wl_pointer'],
        ),
      ],
      events: [],
    ),
    'zwp_relative_pointer_v1': (
      requests: [(name: 'destroy', signature: '', types: _none)],
      events: [
        (
          name: 'relative_motion',
          signature: 'uuffff',
          types: [null, null, null, null, null, null],
        ),
      ],
    ),
  };
}
