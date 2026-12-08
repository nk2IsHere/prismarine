// Mouse-look on a Wayland display. No Wayland client may move the pointer.
// The host locks the pointer on the window's surface with the pointer
// constraints protocol and sums the relative motion of the relative pointer
// protocol. The surface and the display come from the toolkit of the window,
// such as GDK on Linux.
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, calloc;

import 'mouse_look.dart';
import 'wayland_protocol.dart';

/// The lock of the pointer and the relative motion on one surface.
abstract interface class PointerLockWire {
  /// Takes the events of the compositor that came since the last call.
  void pump();

  /// True once the compositor offered a seat with a pointer, pointer
  /// constraints and relative pointers.
  bool get ready;

  /// True while the compositor holds the lock.
  bool get locked;

  /// The relative motion summed since the start in surface points, y down.
  double get sumX;
  double get sumY;

  /// Locks the pointer on [surface], the address of a `wl_surface`. The lock
  /// is active while the pointer is over the surface and its window has
  /// focus.
  void lock(int surface);

  /// Ends the lock and the relative motion.
  void unlock();
}

/// The mouse-look host on a Wayland display.
///
/// The pointer stays where it was while held. Its movement reaches the game
/// as relative motion, which carries the pointer acceleration of the
/// compositor. The pointer shows again at that place when the host lets go.
/// Until [target] gives it a display and a surface, the host refuses every
/// hold.
class WaylandMouseLookHost implements MouseLookHost {
  /// Makes the host. [wire] replaces the connection of [target], as in a
  /// test.
  WaylandMouseLookHost([this._wire]);

  PointerLockWire? _wire;
  int _surface = 0;
  bool _held = false;

  /// Sets the `wl_display` at the address [display] and the `wl_surface` of
  /// the window at [surface]. The first display that is not 0 opens the
  /// connection on Linux. A surface of 0 refuses every hold.
  void target(int display, int surface) {
    _surface = surface;
    if (_wire != null || display == 0 || !Platform.isLinux) return;
    _wire = WaylandLockWire.open(Pointer.fromAddress(display));
  }

  /// True while the compositor holds the lock.
  bool get locked => _wire?.locked ?? false;

  @override
  double get sumX {
    final w = _wire;
    if (w == null) return 0;
    w.pump();
    return w.sumX;
  }

  @override
  double get sumY => _wire?.sumY ?? 0;

  /// Locks the pointer. The place ([x], [y]) is not used, as the pointer
  /// stays where it is. Returns false without a surface or before the
  /// compositor offered its protocols.
  @override
  bool hold(double x, double y) {
    final w = _wire;
    if (_held) return true;
    if (w == null || _surface == 0) return false;
    w.pump();
    if (!w.ready) return false;
    w.lock(_surface);
    _held = true;
    return true;
  }

  @override
  void letGo(double x, double y) {
    if (!_held) return;
    _held = false;
    _wire?.unlock();
  }
}

typedef _P = Pointer<Void>;
typedef _ArgsFn = _P Function(_P, int, Pointer<Int64>, _P);
typedef _ArgsVFn = _P Function(_P, int, Pointer<Int64>, _P, int);
typedef _Noop = Void Function(_P, _P);
typedef _Global = Void Function(_P, _P, Uint32, Pointer<Utf8>, Uint32);
typedef _Caps = Void Function(_P, _P, Uint32);
typedef _Motion =
    Void Function(_P, _P, Uint32, Uint32, Int32, Int32, Int32, Int32);

/// The pointer lock through libwayland-client on an event queue of its own.
///
/// GDK reads the display's socket on its main thread, which queues the
/// events of these objects. [pump] dispatches them on the calling thread,
/// which then runs the listeners. Every call must come from the isolate
/// that opened the wire.
class WaylandLockWire implements PointerLockWire {
  WaylandLockWire._(DynamicLibrary lib, this._display)
    : _createQueue = lib.lookupFunction<_P Function(_P), _P Function(_P)>(
        'wl_display_create_queue',
      ),
      _dispatch = lib
          .lookupFunction<Int32 Function(_P, _P), int Function(_P, _P)>(
            'wl_display_dispatch_queue_pending',
          ),
      _flush = lib.lookupFunction<Int32 Function(_P), int Function(_P)>(
        'wl_display_flush',
      ),
      _roundtrip = lib
          .lookupFunction<Int32 Function(_P, _P), int Function(_P, _P)>(
            'wl_display_roundtrip_queue',
          ),
      _error = lib.lookupFunction<Int32 Function(_P), int Function(_P)>(
        'wl_display_get_error',
      ),
      _wrapper = lib.lookupFunction<_P Function(_P), _P Function(_P)>(
        'wl_proxy_create_wrapper',
      ),
      _wrapperDestroy = lib
          .lookupFunction<Void Function(_P), void Function(_P)>(
            'wl_proxy_wrapper_destroy',
          ),
      _setQueue = lib
          .lookupFunction<Void Function(_P, _P), void Function(_P, _P)>(
            'wl_proxy_set_queue',
          ),
      _construct = lib
          .lookupFunction<_P Function(_P, Uint32, Pointer<Int64>, _P), _ArgsFn>(
            'wl_proxy_marshal_array_constructor',
          ),
      _constructV = lib
          .lookupFunction<
            _P Function(_P, Uint32, Pointer<Int64>, _P, Uint32),
            _ArgsVFn
          >('wl_proxy_marshal_array_constructor_versioned'),
      _marshal = lib
          .lookupFunction<
            Void Function(_P, Uint32, Pointer<Int64>),
            void Function(_P, int, Pointer<Int64>)
          >('wl_proxy_marshal_array'),
      _listen = lib
          .lookupFunction<
            Int32 Function(_P, Pointer<_P>, _P),
            int Function(_P, Pointer<_P>, _P)
          >('wl_proxy_add_listener'),
      _destroy = lib.lookupFunction<Void Function(_P), void Function(_P)>(
        'wl_proxy_destroy',
      ),
      _registryIf = lib.lookup<Void>('wl_registry_interface'),
      _seatIf = lib.lookup<Void>('wl_seat_interface'),
      _pointerIf = lib.lookup<Void>('wl_pointer_interface'),
      _tables = WaylandProtocolTables(
        (name) => lib.providesSymbol('${name}_interface')
            ? lib.lookup<Void>('${name}_interface')
            : nullptr,
      ) {
    _queue = _createQueue(_display);
    final wrapper = _wrapper(_display);
    _setQueue(wrapper, _queue);
    _args[0] = 0;
    // wl_display.get_registry [SRC wayland-client-protocol.h]
    _registry = _construct(wrapper, 1, _args, _registryIf);
    _wrapperDestroy(wrapper);
    _listen(_registry, _registryListener, nullptr);
    _flush(_display);
  }

  /// Returns the wire on [display], or null without libwayland-client.
  static WaylandLockWire? open(Pointer<Void> display) {
    final DynamicLibrary lib;
    try {
      lib = DynamicLibrary.open('libwayland-client.so.0');
    } on ArgumentError {
      return null;
    }
    if (!lib.providesSymbol('wl_proxy_marshal_array_constructor_versioned') ||
        !lib.providesSymbol('wl_proxy_create_wrapper')) {
      return null;
    }
    return WaylandLockWire._(lib, display);
  }

  final _P _display;
  late final _P _queue;
  late final _P _registry;
  _P _seat = nullptr, _constraints = nullptr, _relatives = nullptr;
  _P _pointer = nullptr, _relative = nullptr, _lock = nullptr;
  int _seatVersion = 0, _caps = 0;
  bool _failed = false;

  @override
  bool locked = false;

  @override
  double sumX = 0, sumY = 0;

  final _P Function(_P) _createQueue, _wrapper;
  final int Function(_P, _P) _dispatch, _roundtrip;
  final int Function(_P) _flush, _error;
  final void Function(_P) _wrapperDestroy, _destroy;
  final void Function(_P, _P) _setQueue;
  final _ArgsFn _construct;
  final _ArgsVFn _constructV;
  final void Function(_P, int, Pointer<Int64>) _marshal;
  final int Function(_P, Pointer<_P>, _P) _listen;
  final _P _registryIf, _seatIf, _pointerIf;
  final WaylandProtocolTables _tables;

  // The arguments of a request as `union wl_argument`, 8 bytes each.
  final _args = calloc<Int64>(6);

  // The interface names of the binds in native memory, kept for the process.
  static final _names = <String, Pointer<Utf8>>{};

  // The listeners run only inside [pump], on this isolate's thread. A
  // listener of fewer arguments than its event ignores the rest, which the C
  // calling conventions of x86-64 and arm64 allow.
  late final _noop = NativeCallable<_Noop>.isolateLocal(_ignore);
  late final _global = NativeCallable<_Global>.isolateLocal(_onGlobal);
  late final _capsCb = NativeCallable<_Caps>.isolateLocal(_onCaps);
  late final _motion = NativeCallable<_Motion>.isolateLocal(_onMotion);
  late final _lockedCb = NativeCallable<_Noop>.isolateLocal(_onLocked);
  late final _unlockedCb = NativeCallable<_Noop>.isolateLocal(_onUnlocked);

  late final _registryListener = _table([
    _global.nativeFunction.cast(),
    _noop.nativeFunction.cast(),
  ]);
  late final _seatListener = _table([
    _capsCb.nativeFunction.cast(),
    _noop.nativeFunction.cast(),
  ]);
  // enter, leave, motion, button, axis, frame, axis_source, axis_stop and
  // axis_discrete of wl_pointer version 5.
  late final _pointerListener = _table(
    List.filled(9, _noop.nativeFunction.cast()),
  );
  late final _relativeListener = _table([_motion.nativeFunction.cast()]);
  late final _lockListener = _table([
    _lockedCb.nativeFunction.cast(),
    _unlockedCb.nativeFunction.cast(),
  ]);

  static Pointer<_P> _table(List<_P> fns) {
    final t = calloc<_P>(fns.length);
    for (var i = 0; i < fns.length; i++) {
      t[i] = fns[i];
    }
    return t;
  }

  static void _ignore(_P data, _P proxy) {}

  // alloc-cold: the compositor announces its globals once at the start.
  void _onGlobal(_P data, _P registry, int name, Pointer<Utf8> iface, int v) {
    switch (iface.toDartString()) {
      case 'wl_seat' when _seat == nullptr:
        _seatVersion = v < 5 ? v : 5;
        _seat = _bind(name, _seatIf, 'wl_seat', _seatVersion);
        _listen(_seat, _seatListener, nullptr);
      case 'zwp_pointer_constraints_v1' when _constraints == nullptr:
        _constraints = _bind(
          name,
          _tables['zwp_pointer_constraints_v1'],
          'zwp_pointer_constraints_v1',
          1,
        );
      case 'zwp_relative_pointer_manager_v1' when _relatives == nullptr:
        _relatives = _bind(
          name,
          _tables['zwp_relative_pointer_manager_v1'],
          'zwp_relative_pointer_manager_v1',
          1,
        );
    }
  }

  // wl_registry.bind with the signature "usun".
  _P _bind(int name, _P iface, String ifaceName, int version) {
    final s = _names[ifaceName] ??= ifaceName.toNativeUtf8(allocator: calloc);
    _args[0] = name;
    _args[1] = s.address;
    _args[2] = version;
    _args[3] = 0;
    return _constructV(_registry, 0, _args, iface, version);
  }

  void _onCaps(_P data, _P seat, int caps) => _caps = caps;

  void _onMotion(
    _P data,
    _P relative,
    int timeHi,
    int timeLo,
    int dx,
    int dy,
    int dxRaw,
    int dyRaw,
  ) {
    // wl_fixed_t has 8 bits of fraction.
    sumX += dx / 256;
    sumY += dy / 256;
  }

  void _onLocked(_P data, _P lock) => locked = true;

  void _onUnlocked(_P data, _P lock) => locked = false;

  @override
  void pump() {
    if (_failed) return;
    if (_dispatch(_display, _queue) < 0 || _error(_display) != 0) {
      _failed = true;
    }
  }

  /// True once the compositor offered a seat, pointer constraints and
  /// relative pointers, with or without a pointer.
  bool get bound =>
      _seat != nullptr && _constraints != nullptr && _relatives != nullptr;

  /// Sends the requests so far and dispatches the answers to them. Only for
  /// a connection whose socket no other thread reads, such as in a test.
  void roundtrip() {
    _flush(_display);
    _roundtrip(_display, _queue);
  }

  @override
  bool get ready =>
      !_failed &&
      _seat != nullptr &&
      (_caps & 1) != 0 &&
      _constraints != nullptr &&
      _relatives != nullptr;

  // alloc-cold: a lock starts a stretch of mouse look.
  @override
  void lock(int surface) {
    if (!ready || _lock != nullptr) return;
    // wl_seat.get_pointer
    _args[0] = 0;
    _pointer = _constructV(_seat, 0, _args, _pointerIf, _seatVersion);
    _listen(_pointer, _pointerListener, nullptr);
    // zwp_relative_pointer_manager_v1.get_relative_pointer
    _args[0] = 0;
    _args[1] = _pointer.address;
    _relative = _construct(
      _relatives,
      1,
      _args,
      _tables['zwp_relative_pointer_v1'],
    );
    _listen(_relative, _relativeListener, nullptr);
    // zwp_pointer_constraints_v1.lock_pointer without a region and with the
    // persistent lifetime, which locks again each time the pointer comes back.
    _args[0] = 0;
    _args[1] = surface;
    _args[2] = _pointer.address;
    _args[3] = 0;
    _args[4] = 2;
    _lock = _construct(
      _constraints,
      1,
      _args,
      _tables['zwp_locked_pointer_v1'],
    );
    _listen(_lock, _lockListener, nullptr);
    _flush(_display);
  }

  @override
  void unlock() {
    if (_lock == nullptr) return;
    // Each object's destroy request is opcode 0. wl_pointer.release is
    // opcode 1 and came with version 3.
    _marshal(_lock, 0, _args);
    _destroy(_lock);
    _marshal(_relative, 0, _args);
    _destroy(_relative);
    if (_seatVersion >= 3) _marshal(_pointer, 1, _args);
    _destroy(_pointer);
    _lock = _relative = _pointer = nullptr;
    locked = false;
    _flush(_display);
  }
}
