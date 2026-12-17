import 'dart:ffi';
import 'dart:typed_data';

import 'package:prismarine_frame/prismarine_frame.dart';
import 'package:test/test.dart';

final _malloc = DynamicLibrary.process()
    .lookupFunction<
      Pointer<Uint8> Function(IntPtr),
      Pointer<Uint8> Function(int)
    >('malloc');

/// A block store on malloc that fills a released block with 0xff in place
/// of freeing it, so a read of a released block shows.
final class _PoisonStore implements PlanBlockStore {
  final _dropped = <(int, int, int)>[];
  final _sizes = <int, int>{};

  @override
  int put(Uint8List b) {
    final p = _malloc(b.length);
    p.asTypedList(b.length).setAll(0, b);
    _sizes[p.address] = b.length;
    return p.address;
  }

  @override
  void drop(int address, int message) =>
      _dropped.add((address, message, _sizes[address]!));

  @override
  void release(int message) {
    _dropped.removeWhere((d) {
      if (d.$2 >= message) return false;
      Pointer<Uint8>.fromAddress(
        d.$1,
      ).asTypedList(d.$3).fillRange(0, d.$3, 255);
      return true;
    });
  }
}

/// A builder's frames over [FrameSlots], written and read through the codec
/// with a native store. Each read plan's roles are checked against the
/// bytes that the builder gave, also two plans later.
final class _Frames {
  final slots = FrameSlots();
  final writer = PlanWriter(sentThroughPort: true, store: _PoisonStore());
  final reader = PlanReader();
  final _held = <(FramePlan, Map<Uint8List, List<int>>)>[];

  /// The role count of the last message.
  int sent = -1;

  /// Builds a frame with [give] and returns the roles' count in its message.
  void frame(void Function(RoleMap roles) give, {bool write = true}) {
    final roles = slots.begin();
    give(roles);
    final plan = slots.publish(roles);
    if (!write) return;
    final want = <Uint8List, List<int>>{};
    roles.forEach((k, v) => want[k] = List.of(v));
    final m = writer.write(plan);
    // The role list is after the restart flag, the plan flag and the
    // buffers' count: the flag of a whole list, then the count.
    sent = m.ints[5];
    final back = reader.read(m).$1!;
    _held.add((back, want));
    if (_held.length > 3) _held.removeAt(0);
    for (final (p, w) in _held) {
      expect(p.frameBlocks.length, w.length);
      w.forEach((k, v) => expect(p.frameBlocks[k], v));
    }
    writer.release(m.index - 2);
  }
}

void main() {
  final a = FrameRole('roles test a'), b = FrameRole('roles test b');
  final c = FrameRole('roles test c'), d = FrameRole('roles test d');
  final e = FrameRole('roles test e');

  test('only the roles that changed cross, and the reader keeps the rest', () {
    final f = _Frames();
    final ab = Uint8List.fromList([1, 2]), bb = Uint8List.fromList([3, 4]);
    final cb = Uint8List.fromList([5, 6]);
    f.frame((r) {
      r[a.block] = ab;
      r[b.block] = bb;
      r[c.block] = cb;
    });
    expect(f.sent, 3);
    // A steady, B rewritten in place, C written in place without a mark,
    // D new.
    f.frame((r) {
      r[a.block] = ab;
      f.slots.markSteady(ab);
      bb[0] = 30;
      r[b.block] = bb;
      f.slots.markRewritten(bb);
      cb[0] = 50;
      r[c.block] = cb;
      r[d.block] = Uint8List.fromList([7]);
    });
    expect(f.sent, 3);
    // A and C steady, B gone, D from its ring, E new.
    f.frame((r) {
      r[a.block] = ab;
      r.give(c, cb);
      f.slots
        ..markSteady(ab)
        ..markSteady(cb);
      r[d.block] = f.slots.roleCopy(d, Uint8List.fromList([8]));
      r[e.block] = Uint8List.fromList([9]);
    });
    expect(f.sent, 3);
    // Every role steady: none crosses, through the sweeps of many messages.
    for (var i = 0; i < 2 * planKeep; i++) {
      f.frame((r) {
        for (final (role, bytes) in [(a, ab), (c, cb)]) {
          r[role.block] = bytes;
          f.slots.markSteady(bytes);
        }
        r[d.block] = f.slots.roleCopy(d, Uint8List.fromList([8]));
        r[e.block] = f.slots.roleCopy(e, Uint8List.fromList([9]));
      });
      if (i > 1) expect(f.sent, 0);
    }
    // A frame that the writer does not get makes the next plan whole.
    f.frame((r) => r[a.block] = ab, write: false);
    f.frame((r) {
      r[a.block] = ab;
      f.slots.markSteady(ab);
      r[b.block] = Uint8List.fromList([10]);
    });
    expect(f.sent, 2);
    expect(f.slots.roleVersion(b), f.slots.frame);
  });

  test('a role that comes back and a role removed in its frame', () {
    final f = _Frames();
    final ab = Uint8List.fromList([1]), bb = Uint8List.fromList([2]);
    f.frame((r) => r[a.block] = ab);
    f.frame((r) {
      r[a.block] = ab;
      f.slots.markSteady(ab);
      r[b.block] = bb;
      r.remove(a.block);
    });
    expect(f.sent, 2);
    f.frame((r) {
      r[a.block] = ab;
      r[b.block] = bb;
      f.slots
        ..markSteady(ab)
        ..markSteady(bb);
    });
    expect(f.sent, 1, reason: 'a came back');
  });

  test('two roles with the same bytes', () {
    final f = _Frames();
    final shared = Uint8List.fromList([1, 2, 3]);
    f.frame((r) {
      r[a.block] = shared;
      r[b.block] = shared;
    });
    f.frame((r) {
      shared[0] = 10;
      r[a.block] = shared;
      r[b.block] = shared;
      f.slots.markRewritten(shared);
    });
    expect(f.sent, 2);
    f.frame((r) {
      r[a.block] = shared;
      r[b.block] = shared;
      f.slots.markSteady(shared);
    });
    expect(f.sent, 0, reason: 'no plan made whole');
  });
}
