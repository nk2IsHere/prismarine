import 'dart:isolate';

import 'package:prismarine_archive/prismarine_archive.dart';

/// Starts reads of every entry of the archive at [path] [rounds] times over
/// and closes it. Returns the number of reads started.
int startReads(String path, {int rounds = 8}) {
  final a = Archive.open(path);
  final all = [for (var i = 0; i < a.count; i++) i];
  for (var r = 0; r < rounds; r++) {
    for (final i in all) {
      a.readAsync(i).ignore();
    }
    a.readManyAsync(all).ignore();
  }
  a.close();
  return rounds * (all.length + 1);
}

/// Ends the process while reads of the archive at the first argument are in
/// flight. With `kill` as the second argument, isolates start the reads and
/// are killed, then the main isolate returns. With `self`, the main isolate
/// starts the reads and kills itself.
Future<void> main(List<String> args) async {
  final path = args[0];
  if (args[1] == 'self') {
    startReads(path);
    Isolate.current.kill(priority: Isolate.immediate);
    return;
  }
  final started = ReceivePort();
  final isolates = [
    for (var k = 0; k < 4; k++)
      await Isolate.spawn((SendPort p) {
        p.send(startReads(path));
      }, started.sendPort),
  ];
  var n = 0;
  await for (final _ in started) {
    if (++n == isolates.length) break;
  }
  for (final i in isolates) {
    i.kill(priority: Isolate.immediate);
  }
}
