import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prismarine_loop/prismarine_loop.dart';
import 'package:prismarine_loop/src/platform/wayland_protocol.dart';

class FakeWire implements PointerLockWire {
  @override
  bool ready = false;
  @override
  bool locked = false;
  @override
  double sumX = 0, sumY = 0;
  final calls = <String>[];

  @override
  void pump() => calls.add('pump');

  @override
  void lock(int surface) => calls.add('lock $surface');

  @override
  void unlock() => calls.add('unlock');
}

/// Reads the C string at [p].
String _str(Pointer<Uint8> p) => p.cast<Pointer<Utf8>>().value.toDartString();

void main() {
  group('WaylandMouseLookHost', () {
    test('refuses a hold without a surface or before the protocols', () {
      final w = FakeWire();
      final h = WaylandMouseLookHost(w);
      expect(h.hold(1, 2), isFalse);
      expect(w.calls, isEmpty);
      h.target(0, 0x1000);
      expect(h.hold(1, 2), isFalse);
      expect(w.calls, ['pump']);
    });

    test('locks once and unlocks once', () {
      final w = FakeWire()..ready = true;
      final h = WaylandMouseLookHost(w)..target(0, 0x1000);
      expect(h.hold(1, 2), isTrue);
      expect(h.hold(1, 2), isTrue);
      h.letGo(3, 4);
      h.letGo(3, 4);
      expect(w.calls, ['pump', 'lock 4096', 'unlock']);
    });

    test('a let-go without a hold sends nothing', () {
      final w = FakeWire()..ready = true;
      WaylandMouseLookHost(w).letGo(0, 0);
      expect(w.calls, isEmpty);
    });

    test('a read of the sums takes the queued events first', () {
      final w = FakeWire()
        ..sumX = 1.5
        ..sumY = -2;
      final h = WaylandMouseLookHost(w);
      expect(h.sumX, 1.5);
      expect(h.sumY, -2);
      expect(w.calls, ['pump']);
    });

    test('drives MouseLook as the macOS host does', () {
      final w = FakeWire()..ready = true;
      final look = MouseLook(WaylandMouseLookHost(w)..target(0, 0x1000));
      const area = (left: 0.0, top: 0.0, width: 200.0, height: 100.0);
      expect(look.hold(100, 50, 0.5, 0.5), isTrue);
      w.sumX = 20;
      w.sumY = -10;
      look.read(area, 1);
      expect(look.cursor.x, 0.5 + 20 / 200);
      expect(look.cursor.y, 0.5 - 10 / 100);
      expect(look.letGo(0, 0), isTrue);
      expect(w.calls.last, 'unlock');
    });

    test('refuses every hold without a display', () {
      final h = WaylandMouseLookHost()..target(0, 0x1000);
      expect(h.hold(1, 2), isFalse);
      expect(h.sumX, 0);
      expect(h.locked, isFalse);
      if (!Platform.isLinux) {
        h.target(0x1000, 0x1000);
        expect(h.hold(1, 2), isFalse);
      }
    });
  });

  group('WaylandProtocolTables', () {
    final core = <String, Pointer<Void>>{
      for (final n in ['wl_surface', 'wl_pointer', 'wl_region'])
        n: calloc<Uint8>(wlInterfaceSize).cast(),
    };
    final t = WaylandProtocolTables((n) => core[n] ?? nullptr);

    test('each interface has its name, version 1 and its messages', () {
      for (final MapEntry(key: name, value: spec)
          in WaylandProtocolTables.specs.entries) {
        final p = t[name].cast<Uint8>();
        expect(_str(p), name);
        expect((p + 8).cast<Int32>().value, 1);
        expect((p + 12).cast<Int32>().value, spec.requests.length);
        expect((p + 24).cast<Int32>().value, spec.events.length);
        for (final (offset, list) in [(16, spec.requests), (32, spec.events)]) {
          final m = (p + offset).cast<Pointer<Uint8>>().value;
          expect(m == nullptr, list.isEmpty);
          for (var i = 0; i < list.length; i++) {
            final at = m + wlMessageSize * i;
            expect(_str(at), list[i].name);
            expect(_str(at + 8), list[i].signature);
          }
        }
      }
    });

    test('lock_pointer takes a new locked pointer, a surface, a pointer and '
        'a region', () {
      final p = t['zwp_pointer_constraints_v1'].cast<Uint8>();
      final lock = (p + 16).cast<Pointer<Uint8>>().value + wlMessageSize;
      expect(_str(lock), 'lock_pointer');
      final types = (lock + 16).cast<Pointer<Pointer<Void>>>().value;
      expect(types[0], t['zwp_locked_pointer_v1']);
      expect(types[1], core['wl_surface']);
      expect(types[2], core['wl_pointer']);
      expect(types[3], core['wl_region']);
      expect(types[4], nullptr);
    });

    test('a signature has one type for each argument', () {
      for (final spec in WaylandProtocolTables.specs.values) {
        for (final m in [...spec.requests, ...spec.events]) {
          final args = m.signature.replaceAll(RegExp('[?0-9]'), '');
          expect(m.types.length, args.length, reason: m.name);
        }
      }
    });
  });
}
