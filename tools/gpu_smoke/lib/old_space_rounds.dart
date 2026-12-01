// The checks of the rounds of incremental compaction (flutter_gpu G18 over
// PrismarineEvacuate and PrismarineHeap of the engine).
//
// - The figures 5 to 7 of the heap are in range.
// - A round starts and finishes at an idle point. After 64 MB of small
//   objects in the old space with three of every four dropped, a round with a
//   budget of 64 MB from pages at most half full moves at least 8 MB, the
//   capacity of the old space falls by at least 16 MB and the kept objects
//   keep their bytes.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:typed_data';

import 'package:flutter_gpu/gpu.dart' as gpu;

const _mb = 1 << 20;

/// Runs one round with [maxBytes] and [percent] and calls the idle point
/// until it finished, for at most 10 s. Returns the round's figures, the
/// bytes moved and the capacity given back, or null on a timeout.
Future<(int, int)?> _round(int maxBytes, int percent) async {
  final rounds = gpu.prismarineHeap(5);
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  var started = false;
  while (DateTime.now().isBefore(deadline)) {
    if (!started) {
      started = gpu.prismarineEvacuate(maxBytes, percent) == 1;
    } else {
      gpu.prismarineGcIdle(16000, 1 << 40, 1 << 40);
      if (gpu.prismarineHeap(5) > rounds) {
        return (gpu.prismarineHeap(6), gpu.prismarineHeap(7));
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return null;
}

/// Runs the checks of the rounds of incremental compaction with [log] for
/// SMOKE lines. Returns true when all pass.
Future<bool> oldSpaceRoundChecks(void Function(String) log) async {
  if (!gpu.prismarineEvacuateSupported) {
    log('SMOKE old space rounds not on this engine (no PrismarineEvacuate)');
    return true;
  }
  var ok = true;
  void say(String name, String? problem) {
    log('SMOKE old space rounds $name: ${problem ?? 'ok'}');
    if (problem != null) ok = false;
  }

  final f = [for (var i = 5; i < 9; i++) gpu.prismarineHeap(i)];
  say(
    'figures',
    f[0] < 0 || f[1] < 0
        ? 'rounds ${f[0]}, moved ${f[1]}'
        : f[3] != -1
        ? 'figure 8 is ${f[3]}, want -1'
        : null,
  );
  try {
    // Two compactions promote the objects into full pages.
    const count = 64 * _mb ~/ 256;
    final objects = List<Uint8List?>.generate(
      count,
      (i) => Uint8List(232)..fillRange(0, 232, i & 0xFF),
    );
    gpu.prismarineOldSpace(2);
    gpu.prismarineOldSpace(2);
    for (var i = 0; i < count; i++) {
      if (i % 4 != 0) objects[i] = null;
    }
    // The first round's sweep records the pages' live bytes. The second
    // moves what is left in them.
    final first = await _round(64 * _mb, 50);
    final before = gpu.prismarineHeap(1);
    final second = await _round(64 * _mb, 50);
    final after = gpu.prismarineHeap(1);
    var kept = true;
    for (var i = 0; i < count && kept; i += 4) {
      final o = objects[i]!;
      kept = o[0] == i & 0xFF && o[231] == i & 0xFF;
    }
    if (second != null) {
      log(
        'SMOKE old space rounds moved ${second.$1 ~/ _mb} MB, gave back '
        '${second.$2 ~/ _mb} MB, capacity ${before ~/ _mb} MB before, '
        '${after ~/ _mb} MB after',
      );
    }
    say(
      'round',
      first == null || second == null
          ? 'a round did not finish within 10 s'
          : second.$1 < 8 * _mb
          ? 'the round moved ${second.$1 ~/ _mb} MB, want 8 MB'
          : before - after < 16 * _mb
          ? 'the capacity fell by ${(before - after) ~/ _mb} MB, want 16 MB'
          : !kept
          ? 'a kept object lost its bytes'
          : null,
    );
    objects.clear();
  } on Object catch (e) {
    say('round', '$e');
  }
  return ok;
}
