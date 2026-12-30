import 'area.dart';

/// A part of a program, which the app calls on its own thread.
///
/// A part runs in an isolate of its own without an event loop. Futures,
/// timers and streams do not run in it. Its static fields are its own. The
/// `main` of the program has an event loop and is the place for such work.
abstract class ProgramPart {
  late final PartRunner _runner;

  /// The values that the host writes before a call. A call that the host makes
  /// while it serves a request of this part has three areas of its own. The
  /// getters give the areas of the running call.
  ProgramArea get input => _runner.areas.input;

  /// The values that the host reads after a call.
  ProgramArea get output => _runner.areas.output;

  /// The values of a request, both ways.
  ProgramArea get requests => _runner.areas.requests;

  /// Runs once before the first call.
  void start() {}

  /// The usual call. It runs in each step of the host and allocates nothing
  /// where it can.
  void step();

  /// Runs the call with [number], 1 or above, and returns its result.
  /// The app and the program agree on the numbers.
  int call(int number) =>
      throw UnsupportedError('$runtimeType has no call $number.');

  /// Runs once when the host leaves the part. A part that was ended does not
  /// get it.
  void stop() {}

  /// Sends request [number], 0 or above, to the host and returns its answer.
  /// The host serves it before this returns and may call this part meanwhile.
  /// The time of the host does not count for the limit of the call. Throws a
  /// [RequestFailed] when the host throws.
  int ask(int number) {
    if (number < 0) {
      throw ArgumentError.value(number, 'number', 'A request is 0 or above');
    }
    return _runner.ask(number);
  }
}

/// An exception of the host in a request, with its text and stack.
final class RequestFailed implements Exception {
  RequestFailed(this.number, this.text);

  final int number;
  final String text;

  @override
  String toString() => 'The app could not serve request $number: $text';
}

/// Runs the calls of the host on a part.
final class PartRunner {
  /// Runs [part] over the memory of [header]. [_askHost] calls the host.
  PartRunner(this.header, ProgramPart part, this._askHost) : _part = part {
    part._runner = this;
  }

  final PartHeader header;
  final ProgramPart _part;
  final int Function(int number) _askHost;

  /// The areas of each depth that a call had so far.
  final _depths = <PartAreas>[];

  /// The areas of the running call.
  late PartAreas areas = _depths.isEmpty ? _open(0) : _depths[0];

  // alloc-cold: the first call of a depth
  PartAreas _open(int depth) {
    for (var at = _depths.length; at <= depth; at++) {
      _depths.add(
        PartAreas(
          header.slots,
          at,
          growInput: (_, _) =>
              throw StateError('The app grows the input of a part.'),
          growOutput: (area, bytes) => _reserve(growOutputNumber, area, bytes),
          growRequests: (area, bytes) =>
              _reserve(growRequestsNumber, area, bytes),
        ),
      );
    }
    return _depths[depth];
  }

  /// Runs the call with [number]. Leaves its state in the header.
  int run(int number) {
    final slots = header.slots, outer = areas;
    final depth = slots[depthSlot];
    try {
      areas = depth < _depths.length ? _depths[depth] : _open(depth);
      areas.refresh();
      final result = switch (number) {
        0 => _step(),
        > 0 => _part.call(number),
        startNumber => _start(),
        _ => _stop(),
      };
      slots[stateSlot] = doneState;
      return result;
    } catch (error, stack) {
      header.writeError(error, stack);
      slots[stateSlot] = threwState;
      return 0;
    } finally {
      areas = outer;
    }
  }

  int ask(int number) {
    final slots = header.slots, own = areas;
    slots[requestStateSlot] = threwState;
    final answer = _askHost(number);
    if (slots[requestStateSlot] != doneState) {
      throw RequestFailed(number, header.readText());
    }
    own.refresh();
    return answer;
  }

  int _step() {
    _part.step();
    return 0;
  }

  int _start() {
    _part.start();
    return 0;
  }

  int _stop() {
    _part.stop();
    return 0;
  }

  // The size goes over in the slot for the bytes in use, whose value comes
  // back afterwards.
  void _reserve(int number, ProgramArea area, int bytes) {
    if (!identical(area, areas.output) && !identical(area, areas.requests)) {
      throw StateError('Only an area of the running call can grow.');
    }
    final used = area.used;
    area.used = bytes;
    try {
      ask(number);
    } finally {
      area.used = used;
    }
  }
}
