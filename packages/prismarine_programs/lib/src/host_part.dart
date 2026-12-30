import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'area.dart';
import 'native.dart';
import 'part.dart';
import 'program.dart';
import 'support.dart';
import 'watcher.dart';

/// The end of a call.
enum ProgramCall {
  /// The part ran the call.
  done,

  /// The part threw. Its output is not to be used and the next call works.
  threw,

  /// The part did not run or did not finish the call and runs no other one.
  /// [HostPart.endReason] has the reason. Call [HostPart.leave].
  ended,
}

/// One part of a program for the isolate that joined it. Only this isolate
/// uses it.
///
/// Before a call, write [input]. After a call that is done, read [output].
/// The calling thread runs the part. A call takes as long as the part's own
/// work and about two microseconds.
///
/// While the app serves a request, [input], [output] and [requests] are those
/// of the call that sent it. The app may make another call of the part in
/// that time. Such a call has the areas of [inner].
final class HostPart implements Finalizable {
  HostPart._(
    this.name,
    (int, int, int) sizes,
    this._limit,
    this._throwsToEnd,
    this._onAsk,
    this._onLog,
  ) {
    _open(sizes);
  }

  /// Joins the part at [index] of the program at [block]. See
  /// `ProgramHandle.join`.
  factory HostPart.join(
    String name,
    int index,
    PartHeader block,
    SendPort watcher, {
    required (int, int, int) sizes,
    required int limit,
    required int startLimit,
    required int throwsToEnd,
    required int Function(int number)? onAsk,
    required void Function(String text)? onLog,
  }) {
    final part = HostPart._(name, sizes, limit, throwsToEnd, onAsk, onLog);
    part._block = block;
    part._watcher = watcher;
    final answer = part._answer =
        NativeCallable<Int64 Function(Int64)>.isolateLocal(
          part._serve,
          exceptionalReturn: 0,
        )..keepIsolateAlive = false;
    final slots = part._slots;
    slots[hostIsolateSlot] = programsCurrent();
    slots[hostAnswerSlot] = answer.nativeFunction.address;
    slots[nativeAskSlot] = programsAskAddress;
    slots[nativeCurrentSlot] = programsCurrentAddress;
    final make = Pointer<NativeFunction<Void Function(Int64)>>.fromAddress(
      block.slots[programPartsSlot + index],
    ).asFunction<void Function(int)>();
    part._begin(startNumber, startLimit);
    make(part._header.address);
    part._finish();
    part._startOrThrow(startLimit);
    final token = part._token = name
        .toNativeUtf8(allocator: calloc)
        .cast<Void>();
    _abandoned.attach(part, token, detach: part);
    return part;
  }

  /// Makes a part in this isolate from its constructor, without a program.
  /// The memory, the calls and their order are the same. It has no time
  /// limit and shares the static fields of this isolate. The tests of a
  /// program use it.
  factory HostPart.direct(
    ProgramPart Function() make, {
    int input = 0,
    int output = 0,
    int requests = 0,
    int throwsToEnd = 3,
    int Function(int number)? onAsk,
    void Function(String text)? onLog,
  }) {
    final part = HostPart._(
      'direct',
      (input, output, requests),
      0,
      throwsToEnd,
      onAsk,
      onLog,
    );
    part._block = PartHeader(calloc<Uint8>(headerBytes).address);
    try {
      part._direct = PartRunner(part._header, make(), part._serve);
      part._startOrThrow(0);
    } catch (_) {
      if (!part._left) part.leave();
      rethrow;
    }
    return part;
  }

  static final _abandoned = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(
      programsAbandoned,
    ),
  );

  /// The name of the part in its program.
  final String name;
  final _header = PartHeader(calloc<Uint8>(headerBytes).address);
  late final Int64List _slots = _header.slots;
  final int _limit;
  final int _throwsToEnd;
  final int Function(int number)? _onAsk;
  final void Function(String text)? _onLog;

  late final PartHeader _block;
  PartRunner? _direct;
  Pointer<Void> _token = nullptr;
  SendPort? _watcher;
  NativeCallable<Int64 Function(Int64)>? _answer;

  /// The areas of each depth so far, and the depth of the running call or -1.
  final _depths = <PartAreas>[];
  int _depth = -1;

  /// Whether the app serves a request of the running call.
  bool _serving = false;

  PartAreas get _areas => _depths[_depth < 0 ? 0 : _depth];

  /// The values for the next call.
  ProgramArea get input => _areas.input;

  /// The values of the last call.
  ProgramArea get output => _areas.output;

  /// The values of the request that the app serves.
  ProgramArea get requests => _areas.requests;

  /// The areas of a call that the app makes while it serves a request. Fill
  /// their input before that call and read their output after it. The areas of
  /// the call that waits for the answer stay as they are. Throws a
  /// [StateError] outside of a request and for more than eight calls in
  /// one another.
  PartAreas get inner {
    if (!_serving) throw StateError('$name waits for no request.');
    final depth = _depth + 1;
    if (depth == maxDepth) {
      throw StateError('$name has $maxDepth calls inside one another already.');
    }
    return depth < _depths.length ? _depths[depth] : _open(const (0, 0, 0));
  }

  // alloc-cold: the first call of a depth
  PartAreas _open((int, int, int) sizes) {
    final (input, output, requests) = sizes;
    final depth = _depths.length;
    final at = firstAreaSlot + depth * areaSlots;
    for (final (slot, bytes) in [
      (inputSlot, input),
      (outputSlot, output),
      (requestsSlot, requests),
    ]) {
      final size = _rounded(bytes);
      _slots[at + slot] = calloc<Uint8>(size).address;
      _slots[at + slot + 1] = size;
    }
    void grow(ProgramArea area, int bytes) => _grow(depth, area, bytes);
    final areas = PartAreas(
      _slots,
      depth,
      growInput: grow,
      growOutput: grow,
      growRequests: grow,
    );
    _depths.add(areas);
    return areas;
  }

  /// Whether the running call of each depth is a step.
  final _steps = List.filled(maxDepth, false);

  bool _started = false;
  bool _left = false;
  int _throws = 0;

  /// The result of the last call that is done, 0 for a step.
  int result = 0;

  /// Whether the part runs no more calls.
  bool get isEnded => _left || _block.slots[programEndedSlot] != 0;

  /// The reason why the program ended, or null while it runs.
  String? get endReason =>
      !_left && _block.slots[programEndedSlot] != 0 ? _block.readText() : null;

  /// Runs the usual call. See [call].
  ProgramCall step({int? limit}) => call(0, limit: limit);

  /// Runs the call with [number], 0 or above, on this thread. [limit] is its
  /// time in milliseconds, 0 for none, in place of the limit of the part. The
  /// time in which the app serves requests does not count, up to 40 times the
  /// limit. A call inside a request ([inner]) has a limit of its own. When it
  /// ends the program, the calls around it end too.
  ProgramCall call(int number, {int? limit}) {
    if (_depth >= 0 && !_serving) {
      throw StateError('$name is in a call already.');
    }
    if (_left) throw StateError('$name was left.');
    if (number < 0) {
      throw ArgumentError.value(number, 'number', 'A call is 0 or above');
    }
    if (_serving) inner;
    return _call(number, limit ?? _limit);
  }

  ProgramCall _call(int number, int limit) {
    if (_block.slots[programEndedSlot] != 0) return ProgramCall.ended;
    final slots = _slots, outer = slots[numberSlot], serving = _serving;
    _begin(number, limit);
    final direct = _direct;
    final answer = direct == null
        ? programsCall(
            slots[partIsolateSlot],
            slots[partCallSlot],
            number,
            _header.broken,
          )
        : direct.run(number);
    final end = _finish();
    slots[numberSlot] = outer;
    _serving = serving;
    if (end == ProgramCall.done) result = answer;
    return end;
  }

  void _begin(int number, int limit) {
    final slots = _slots, depth = ++_depth;
    _serving = false;
    _steps[depth] = number == 0;
    slots[numberSlot] = number;
    slots[firstLimitSlot + depth] = appIsCompiled ? limit : 0;
    slots[stateSlot] = cutState;
    slots[depthSlot] = depth;
    if (depth == 0) slots[turnSlot]++;
    slots[clockSlot] = _clocks[depth] = ++_calls * maxDepth + depth;
  }

  /// The number of the last call, and the value of [clockSlot] for the running
  /// call of each depth.
  int _calls = 0;
  final _clocks = List.filled(maxDepth, 0);

  ProgramCall _finish() {
    final slots = _slots, depth = _depth--;
    slots[clockSlot] = 0;
    if (depth == 0) {
      slots[turnSlot]++;
    } else {
      slots[depthSlot] = depth - 1;
    }
    if (slots[stateSlot] == doneState &&
        slots[orderedSlot] == 0 &&
        slots[brokenSlot] == 0) {
      if (depth == 0) _throws = 0;
      return ProgramCall.done;
    }
    final end = _notDone(depth);
    if (end == ProgramCall.ended) slots[brokenSlot] = 1;
    return end;
  }

  // alloc-cold: a call that threw or was cut off
  ProgramCall _notDone(int depth) {
    final slots = _slots, ordered = slots[orderedSlot];
    // A call inside this one ended the program and gave the reason.
    if (slots[brokenSlot] != 0) return ProgramCall.ended;
    if (ordered != 0) {
      return _end(
        ordered == orderedByTotal
            ? '$name did not finish a call in ${slots[firstLimitSlot] * totalFactor} ms '
                  'with its requests.'
            : '$name took longer than $ordered ms.',
      );
    }
    if (slots[stateSlot] == cutState) return _end('$name ended itself.');
    _onLog?.call(_header.readText());
    if (slots[numberSlot] < 0) return ProgramCall.threw;
    // The app sees a throw of a call inside a request and can throw itself.
    if (depth > 0) return ProgramCall.threw;
    if (++_throws >= _throwsToEnd) {
      return _end('$name threw in $_throws calls in a row.');
    }
    return ProgramCall.threw;
  }

  ProgramCall _end(String reason) {
    _block.writeText(reason);
    _block.slots[programEndedSlot] = 1;
    return ProgramCall.ended;
  }

  // The state is the one of the constructor, or of the start after it.
  void _startOrThrow(int limit) {
    String? failure;
    if (isEnded) {
      failure = endReason;
    } else if (_slots[stateSlot] == threwState && _direct == null) {
      failure = _header.readText();
    } else {
      failure = switch (_call(startNumber, limit)) {
        ProgramCall.done => null,
        ProgramCall.threw => _header.readText(),
        ProgramCall.ended => endReason,
      };
    }
    if (failure == null) {
      _started = true;
      return;
    }
    leave();
    throw ProgramException('$name did not start. $failure');
  }

  /// Serves request [number] of the part.
  int _serve(int number) {
    final slots = _slots;
    slots[clockSlot] = 0;
    _serving = true;
    try {
      final int answer;
      if (number == growOutputNumber) {
        output.reserve(output.used);
        answer = 0;
      } else if (number == growRequestsNumber) {
        requests.reserve(requests.used);
        answer = 0;
      } else {
        final onAsk = _onAsk;
        if (onAsk == null) throw StateError('The app serves no requests.');
        answer = onAsk(number);
      }
      slots[requestStateSlot] = doneState;
      return answer;
    } catch (error, stack) {
      _requestThrew(number, error, stack);
      return 0;
    } finally {
      _serving = false;
      slots[clockSlot] = _clocks[_depth];
    }
  }

  // alloc-cold: an exception of the app in a request
  void _requestThrew(int number, Object error, StackTrace stack) {
    _header.writeError(error, stack);
    _slots[requestStateSlot] = threwState;
    _onLog?.call('The app threw in request $number of $name: $error\n$stack');
  }

  // alloc-cold: an area grows between two steps
  void _grow(int depth, ProgramArea area, int bytes) {
    if (_depth >= depth && _steps[depth]) {
      throw StateError('An area keeps its size during a step.');
    }
    // Grows by half at least, which keeps many small growths cheap.
    final old = area.capacity, more = old + (old >> 1);
    final size = _rounded(bytes > more ? bytes : more);
    final to = calloc<Uint8>(size);
    to.asTypedList(old).setAll(0, area.bytes);
    calloc.free(Pointer<Void>.fromAddress(area.moveTo(to.address, size)));
  }

  /// Ends this part and frees its memory. A part that still runs gets its
  /// `stop` first. Other parts of the program go on. The areas are gone
  /// afterwards. Does nothing the second time.
  void leave() {
    if (_left) return;
    if (_depth >= 0) throw StateError('$name is in a call.');
    if (_started && !isEnded) _call(stopNumber, _limit);
    _left = true;
    _answer?.close();
    final watcher = _watcher;
    if (watcher == null) {
      freePart(_header.address);
      calloc.free(Pointer<Void>.fromAddress(_block.address));
      return;
    }
    final end = _slots[partEndSlot];
    if (end != 0) callEnd(end);
    if (_token != nullptr) {
      _abandoned.detach(this);
      calloc.free(_token);
    }
    watcher.send(ForgetPart(_header.address, _block.address));
  }

  static int _rounded(int bytes) => bytes < 64 ? 64 : (bytes + 63) & ~63;
}
