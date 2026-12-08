// The lock wire against the real libwayland-client and the compositor of
// WAYLAND_DISPLAY, such as a headless mutter. Skipped without one.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';

typedef _P = Pointer<Void>;

/// A connection of the test's own with a bare `wl_surface`.
class _Client {
  _Client(this.lib)
    : connect = lib.lookupFunction<_P Function(_P), _P Function(_P)>(
        'wl_display_connect',
      ),
      disconnect = lib.lookupFunction<Void Function(_P), void Function(_P)>(
        'wl_display_disconnect',
      ),
      roundtrip = lib.lookupFunction<Int32 Function(_P), int Function(_P)>(
        'wl_display_roundtrip',
      ),
      error = lib.lookupFunction<Int32 Function(_P), int Function(_P)>(
        'wl_display_get_error',
      ),
      construct = lib
          .lookupFunction<
            _P Function(_P, Uint32, Pointer<Int64>, _P),
            _P Function(_P, int, Pointer<Int64>, _P)
          >('wl_proxy_marshal_array_constructor'),
      constructV = lib
          .lookupFunction<
            _P Function(_P, Uint32, Pointer<Int64>, _P, Uint32),
            _P Function(_P, int, Pointer<Int64>, _P, int)
          >('wl_proxy_marshal_array_constructor_versioned'),
      listen = lib
          .lookupFunction<
            Int32 Function(_P, Pointer<_P>, _P),
            int Function(_P, Pointer<_P>, _P)
          >('wl_proxy_add_listener');

  final DynamicLibrary lib;
  final _P Function(_P) connect;
  final void Function(_P) disconnect;
  final int Function(_P) roundtrip, error;
  final _P Function(_P, int, Pointer<Int64>, _P) construct;
  final _P Function(_P, int, Pointer<Int64>, _P, int) constructV;
  final int Function(_P, Pointer<_P>, _P) listen;

  /// Returns a new surface of the compositor on [display].
  _P surface(_P display) {
    final args = calloc<Int64>(4);
    var compositor = 0;
    void global(_P d, _P r, int name, Pointer<Utf8> iface, int v) {
      if (iface.toDartString() == 'wl_compositor') compositor = name;
    }

    void ignore(_P d, _P r, int name) {}
    final g =
        NativeCallable<
          Void Function(_P, _P, Uint32, Pointer<Utf8>, Uint32)
        >.isolateLocal(global);
    final rm = NativeCallable<Void Function(_P, _P, Uint32)>.isolateLocal(
      ignore,
    );
    final listener = calloc<_P>(2)
      ..[0] = g.nativeFunction.cast()
      ..[1] = rm.nativeFunction.cast();
    final registry = construct(
      display,
      1,
      args,
      lib.lookup<Void>('wl_registry_interface'),
    );
    listen(registry, listener, nullptr);
    roundtrip(display);
    expect(
      compositor,
      isNot(0),
      reason: 'the compositor offers no wl_compositor',
    );
    final compositorIf = lib.lookup<Void>('wl_compositor_interface');
    args[0] = compositor;
    args[1] = 'wl_compositor'.toNativeUtf8(allocator: calloc).address;
    args[2] = 1;
    args[3] = 0;
    final c = constructV(registry, 0, args, compositorIf, 1);
    args[0] = 0;
    return construct(c, 0, args, lib.lookup<Void>('wl_surface_interface'));
  }
}

void main() {
  final socket = Platform.environment['WAYLAND_DISPLAY'];
  final skip = !Platform.isLinux || socket == null
      ? 'needs Linux and a Wayland display'
      : null;

  test('binds the seat and both protocols, locks a surface and unlocks it '
      'without a protocol error', () {
    final c = _Client(DynamicLibrary.open('libwayland-client.so.0'));
    final display = c.connect(nullptr);
    expect(display, isNot(nullptr));
    final surface = c.surface(display);
    final wire = WaylandLockWire.open(display)!;
    wire.roundtrip();
    wire.roundtrip();
    wire.pump();
    expect(wire.bound, isTrue);
    expect(c.error(display), 0);
    if (!wire.ready) {
      markTestSkipped('the seat has no pointer, which a lock needs');
      c.disconnect(display);
      return;
    }
    wire.lock(surface.address);
    wire.roundtrip();
    expect(c.error(display), 0);
    // A surface without a role and a buffer never has the pointer.
    expect(wire.locked, isFalse);
    wire.unlock();
    wire.roundtrip();
    expect(c.error(display), 0);
    wire.lock(surface.address);
    wire.unlock();
    wire.roundtrip();
    expect(c.error(display), 0);
    c.disconnect(display);
  }, skip: skip);
}
