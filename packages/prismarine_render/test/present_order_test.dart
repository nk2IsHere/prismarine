import 'package:flutter_test/flutter_test.dart';
// The order is the runner's own, not part of the package's API.
// ignore: implementation_imports
import 'package:prismarine_render/src/present_order.dart';

void main() {
  /// Submits a frame into the next slot and returns (frame, slot).
  (int, int) submit(PresentOrder order) {
    final slot = order.next();
    return (order.submit(slot), slot);
  }

  test('frames finished in order give each picture in turn', () {
    final order = PresentOrder();
    final a = submit(order), b = submit(order);
    order.finished(a.$1, a.$2);
    expect(order.latest, a.$2);
    order.finished(b.$1, b.$2);
    expect(order.latest, b.$2);
  });

  test('a frame finished after a later one keeps the later picture', () {
    // Two frames on the GPU whose completions come in reverse order, as
    // Vulkan's fences allow. The earlier picture would show again.
    final order = PresentOrder();
    final a = submit(order), b = submit(order), c = submit(order);
    order.finished(b.$1, b.$2);
    order.finished(a.$1, a.$2);
    expect(order.latest, b.$2);
    order.finished(c.$1, c.$2);
    expect(order.latest, c.$2);
  });

  test('without screen frames, two frames on the GPU take three copies', () {
    final order = PresentOrder();
    final onGpu = <(int, int)>[submit(order), submit(order)];
    for (var i = 0; i < 30; i++) {
      final f = onGpu.removeAt(i.isEven ? 0 : 1);
      order.finished(f.$1, f.$2);
      final n = submit(order);
      expect(onGpu.map((f) => f.$2), isNot(contains(n.$2)));
      expect(n.$2, isNot(order.latest));
      onGpu.add(n);
    }
    expect(order.length, 3);
  });

  test('a failed frame frees its copy and shows nothing', () {
    final order = PresentOrder();
    final a = submit(order);
    order.finished(a.$1, a.$2);
    final b = submit(order);
    order.finished(b.$1, b.$2, shows: false);
    expect(order.latest, a.$2);
    expect(order.next(), b.$2);
  });

  // A frame loop with the GPU as the bound. Two frames are on the GPU and a
  // frame records as soon as one finishes. Each screen frame takes the
  // newest picture. The raster thread is a screen frame behind and draws
  // screen frame s after the completions and submits between s and s + 1.
  test('a copy painted for a lagging raster thread is not written', () {
    for (final turns in [false, true]) {
      final order = PresentOrder();
      var turn = 0;
      final onGpu = <(int, int)>[];
      (int, int) record() {
        // The next of three copies in turn.
        final slot = turns ? turn++ % 3 : order.next();
        return (order.submit(slot), slot);
      }

      onGpu
        ..add(record())
        ..add(record());
      // The slot each screen frame painted, its frames waiting to raster.
      final painting = <int>[];
      var overwritten = 0;
      for (var s = 0; s < 40; s++) {
        // Screen frame s takes the newest picture.
        order.shown(order.latest);
        painting.add(order.latest);
        // Between screen frames the oldest frame on the GPU finishes and
        // the next one records at once.
        final done = onGpu.removeAt(0);
        order.finished(done.$1, done.$2);
        final n = record();
        // The raster thread is one screen frame behind. Frames s - 1 and s
        // still read their pictures.
        final reading = painting.length < 2
            ? painting
            : painting.sublist(painting.length - 2);
        if (reading.contains(n.$2)) overwritten++;
        onGpu.add(n);
      }
      if (turns) {
        // A later picture is in a frame on screen and the next frame shows
        // an earlier one.
        expect(overwritten, greaterThan(0));
      } else {
        expect(overwritten, 0);
        expect(order.length, lessThanOrEqualTo(5));
      }
    }
  });

  test('the copy on screen stays held while it is painted again', () {
    final order = PresentOrder();
    final a = submit(order);
    order.finished(a.$1, a.$2);
    order.shown(a.$2);
    final b = submit(order);
    order.finished(b.$1, b.$2);
    // A screen frame that still paints a's picture, as one that took no new
    // picture does.
    order.shown(a.$2);
    expect(order.next(), isNot(a.$2));
    // Screen frame 3 builds while the raster thread may draw frame 2.
    order.shown(b.$2);
    expect(order.next(), isNot(a.$2));
    // Screen frame 4 starts once the raster thread is done with frame 2.
    order.shown(b.$2);
    expect(order.next(), a.$2);
  });

  test('a picture that finishes just after a screen frame shows in turn', () {
    // Frames finish about a screen frame after their record. Frame b
    // finishes just after screen frame 2 starts, frame c just before screen
    // frame 3. The newest alone would show a at 1 and 2 and c at 3, never b.
    final order = PresentOrder();
    final a = submit(order), b = submit(order);
    order.finished(a.$1, a.$2);
    expect(order.take(), a.$2);
    order.shown(a.$2);
    expect(order.take(), a.$2);
    order.shown(a.$2);
    order.finished(b.$1, b.$2);
    final c = submit(order);
    order.finished(c.$1, c.$2);
    expect(order.take(), b.$2);
    order.shown(b.$2);
    expect(order.take(), c.$2);
    order.shown(c.$2);
    // Nothing new: the last picture stays.
    expect(order.take(), c.$2);
  });

  test('a caller that paints the newest picture keeps no older one', () {
    final order = PresentOrder();
    final a = submit(order), b = submit(order);
    order.finished(a.$1, a.$2);
    order.finished(b.$1, b.$2);
    expect(order.next(), a.$2);
  });

  test('the picture kept for the next screen frame is not written', () {
    final order = PresentOrder();
    expect(order.take(), -1);
    final a = submit(order), b = submit(order);
    order.finished(a.$1, a.$2);
    order.finished(b.$1, b.$2);
    // a waits for the next screen frame and b is the newest.
    expect(order.next(), isNot(anyOf(a.$2, b.$2)));
    expect(order.take(), a.$2);
    order.shown(a.$2);
    expect(order.take(), b.$2);
  });

  test('of three pictures that no screen frame took the oldest is skipped', () {
    final order = PresentOrder();
    expect(order.take(), -1);
    final a = submit(order), b = submit(order), c = submit(order);
    order.finished(a.$1, a.$2);
    order.finished(b.$1, b.$2);
    order.finished(c.$1, c.$2);
    expect(order.take(), b.$2);
    order.shown(b.$2);
    expect(order.take(), c.$2);
  });

  test('the newest picture skips one that finished before it', () {
    final order = PresentOrder();
    expect(order.take(PictureChoice.newest), -1);
    final a = submit(order), b = submit(order);
    order.finished(a.$1, a.$2);
    order.finished(b.$1, b.$2);
    expect(order.take(PictureChoice.newest), b.$2);
    // No copy waits for a screen frame: a's is free once b is the newest.
    expect(order.next(), a.$2);
  });
}
