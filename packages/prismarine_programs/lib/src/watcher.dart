import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'area.dart';
import 'native.dart';

/// The time between two looks at the running calls. A limit of 50 ms is the
/// shortest that it suits.
const _look = Duration(milliseconds: 25);

/// The most that one look adds to the time of a call. A computer that slept
/// or had no time for this isolate does not end a part.
const _mostMillis = 25;

/// A call with the work that the app does for it may take this many times its
/// limit. It ends a part that asks for slow work without end.
const totalFactor = 40;

/// Asks the watcher to free the memory of the part whose header is at
/// [address] and to count it as left in the program at [block].
final class ForgetPart {
  ForgetPart(this.address, this.block);
  final int address;
  final int block;
}

/// Asks the watcher to end the program as soon as it has no parts.
final class StopProgram {
  StopProgram(this.isolates, this.block);

  /// The isolates of the program with an event loop.
  final List<Isolate> isolates;

  /// The address of the program's block.
  final int block;
}

/// Asks the watcher to look again at whether a stopped program can end.
final class CheckProgram {
  const CheckProgram();
}

/// Watches the calls of one program from an isolate of its own. It orders a
/// part to stop whose call takes longer than its limit and ends with the
/// program. The time in which the app serves a request does not count. Sends its port to [reply].
Future<void> watchProgram(SendPort reply) async {
  final watcher = _Watcher();
  reply.send(watcher.port.sendPort);
}

final class _Watcher {
  late final port = RawReceivePort(_take, 'program watcher');
  final _parts = <int, _Watched>{};
  final _clock = Stopwatch()..start();
  Timer? _timer;
  StopProgram? _stop;

  void _take(Object? message) {
    switch (message) {
      case [
        final int address,
        final SendPort control,
        final Capability terminate,
      ]:
        _parts[address] = _Watched(
          PartHeader(address),
          Isolate(control, terminateCapability: terminate),
        );
        _timer ??= Timer.periodic(_look, (_) => _lookAtAll());
      case ForgetPart(:final address, :final block):
        _parts.remove(address);
        freePart(address);
        programsAdd(_joined(block), -1);
        if (_parts.isEmpty) {
          _timer?.cancel();
          _timer = null;
        }
        _endProgram();
      case CheckProgram():
        _endProgram();
      case final StopProgram stop:
        _stop = stop;
        _endProgram();
    }
  }

  static Pointer<Int64> _joined(int block) =>
      Pointer<Int64>.fromAddress(block) + programJoinedSlot;

  void _lookAtAll() {
    final passed = _clock.elapsedMilliseconds;
    _clock.reset();
    final millis = passed < _mostMillis ? passed : _mostMillis;
    for (final part in _parts.values) {
      part.look(millis);
    }
  }

  void _endProgram() {
    final stop = _stop;
    if (stop == null) return;
    if (programsAdd(_joined(stop.block), 0) != 0) return;
    for (final isolate in stop.isolates) {
      isolate.kill(priority: Isolate.immediate);
    }
    port.close();
  }
}

final class _Watched {
  _Watched(this._header, this._isolate);

  final PartHeader _header;
  final Isolate _isolate;

  /// The call that the last look saw at each depth, and its time so far.
  final _calls = List.filled(maxDepth, 0), _millis = List.filled(maxDepth, 0);
  int _turn = 0, _total = 0;

  void look(int millis) {
    final slots = _header.slots, turn = slots[turnSlot];
    if (turn.isEven || slots[orderedSlot] != 0) return;
    final limit = slots[firstLimitSlot];
    if (turn != _turn) {
      _turn = turn;
      _total = 0;
    } else if (limit != 0 && (_total += millis) >= limit * totalFactor) {
      return _order(orderedByTotal);
    }
    final call = slots[clockSlot], depth = call % maxDepth;
    if (call == 0) return;
    if (_calls[depth] != call) {
      _calls[depth] = call;
      _millis[depth] = 0;
      return;
    }
    _millis[depth] += millis;
    final own = slots[firstLimitSlot + depth];
    if (own == 0 || _millis[depth] < own) return;
    // The limit may be that of the next call by now.
    if (slots[clockSlot] == call) _order(own);
  }

  void _order(int reason) {
    _header.slots[orderedSlot] = reason;
    _isolate.kill(priority: Isolate.immediate);
  }
}

/// Calls the function at [address] that shuts an isolate of a program down.
void callEnd(int address) =>
    Pointer<NativeFunction<Void Function()>>.fromAddress(address)
        .asFunction<void Function()>()();

/// Frees the header at [address] and the areas of its part.
void freePart(int address) {
  final header = Pointer<Int64>.fromAddress(address);
  for (var slot = firstAreaSlot; slot < firstLimitSlot; slot += 3) {
    calloc.free(Pointer<Void>.fromAddress(header[slot]));
  }
  calloc.free(header);
}
