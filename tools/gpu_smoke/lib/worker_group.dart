// The check of a worker in an isolate group of its own. `Isolate.spawnUri`
// with a `file:` URI makes a new isolate group from the app's own AOT snapshot
// and runs the root library's `main` with the message. A collection in that
// group stops only its own isolates.
//
// - The same allocating job runs for 3 s in a new group, in the UI's group
//   through `Isolate.run` and not at all, while the UI isolate measures the
//   gaps of a 1 ms timer. The new group passes when its worst gap stays within
//   8 ms of the idle run's.
// - 64 MB of bytes come back from the new group as TransferableTypedData with
//   their contents.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

/// The first element of the message that starts a worker group.
const workerMark = 'prismarine.worker';

/// The entry of a worker group, from `main` when its message starts with
/// [workerMark]: the job given by the message's third element, its reply
/// sent to the message's second element.
void workerMain(List<Object?> message) {
  final reply = message[1]! as SendPort;
  switch (message[2]) {
    case 'churn':
      reply.send(_churn(message[3]! as int));
    case 'bytes':
      final b = Uint8List(64 << 20);
      for (var i = 0; i < b.length; i += 4096) {
        b[i] = i >> 12 & 0xff;
      }
      reply.send(TransferableTypedData.fromList([b]));
  }
}

/// Makes small lists and maps for [ms] ms, the last 512 Ki of them kept
/// alive. A parse that builds a large tree has the same garbage: most of a
/// young collection's objects survive it and are copied. Returns the objects
/// made.
int _churn(int ms) {
  final sw = Stopwatch()..start();
  const window = 1 << 19;
  final keep = List<Object?>.filled(window, null);
  var n = 0;
  while (sw.elapsedMilliseconds < ms) {
    for (var i = 0; i < 1000; i++) {
      keep[n & (window - 1)] = <String, Object>{
        'a': [n, i, n + i],
        'b': 'v$n',
      };
      n++;
    }
  }
  return n;
}

/// The gaps of a 1 ms timer on this isolate while [job] runs, in ms: the
/// 99th percentile and the worst.
Future<(double, double)> _gaps(Future<void> Function() job) async {
  final gaps = <double>[];
  final sw = Stopwatch()..start();
  var last = 0;
  final t = Timer.periodic(const Duration(milliseconds: 1), (_) {
    final now = sw.elapsedMicroseconds;
    gaps.add((now - last) / 1000);
    last = now;
  });
  await job();
  t.cancel();
  gaps.sort();
  if (gaps.isEmpty) return (0.0, 0.0);
  return (gaps[(gaps.length * 0.99).floor()], gaps.last);
}

Future<Object?> _inGroup(List<Object?> job) async {
  final port = ReceivePort();
  await Isolate.spawnUri(Uri.file('/prismarine-worker'), const [], [
    workerMark,
    port.sendPort,
    ...job,
  ]);
  final r = await port.first.timeout(const Duration(seconds: 30));
  port.close();
  return r;
}

/// Runs the worker group checks with [log] for SMOKE lines. Returns true
/// when all pass.
Future<bool> workerGroupChecks(void Function(String) log) async {
  var ok = true;
  const ms = 3000;
  try {
    final sw = Stopwatch()..start();
    final first = await _inGroup(['churn', 10]);
    log(
      'SMOKE worker group started, ${sw.elapsedMilliseconds} ms to the '
      'first reply ($first objects)',
    );
  } catch (e) {
    log('SMOKE worker group FAILED to start: $e');
    return false;
  }
  final idle = await _gaps(
    () => Future<void>.delayed(const Duration(milliseconds: ms)),
  );
  final group = await _gaps(() => _inGroup(['churn', ms]));
  final same = await _gaps(() => Isolate.run(() => _churn(ms)));
  String f((double, double) g) =>
      'p99 ${g.$1.toStringAsFixed(1)} ms, worst ${g.$2.toStringAsFixed(1)} ms';
  final pass = group.$2 <= idle.$2 + 8;
  ok &= pass;
  log(
    'SMOKE worker group gaps ${pass ? 'ok' : 'FAILED'}: idle ${f(idle)}; '
    'own group ${f(group)}; UI group ${f(same)}',
  );
  try {
    final t = await _inGroup(['bytes']);
    final b = (t! as TransferableTypedData).materialize().asUint8List();
    final good = b.length == 64 << 20 && b[4096 * 300] == 300 & 0xff;
    ok &= good;
    log('SMOKE worker group bytes ${good ? 'ok' : 'FAILED'}: ${b.length}');
  } catch (e) {
    ok = false;
    log('SMOKE worker group bytes FAILED: $e');
  }
  return ok;
}
