import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'area.dart';
import 'part.dart';

typedef _NativeRun = Int64 Function(Int64);

/// The call of the native library, whose address the host gives.
typedef NativeCall = Int64 Function(
  IntPtr,
  IntPtr,
  Int64,
  Pointer<Int64> broken,
);

/// Starts the [parts] of a program for the app. Call it in `main` with the
/// second argument of `main`. [api] is the number of the interface between
/// the app and the program, which the two must share. The app makes each part
/// from its constructor, as often as it needs it.
///
/// `exit` throws in `main` and in the parts afterwards, since it would end the
/// app. That stops mistakes and no intent. An isolate that the program starts
/// itself can still end the app.
void runProgram(
  Object? start, {
  required int api,
  required Map<String, ProgramPart Function()> parts,
}) {
  if (start case [
    final int layout,
    final int hostApi,
    final int block,
    final SendPort host,
    final SendPort watcher,
  ]) {
    final refusal = layout != borderLayout
        ? 'The program was built with another version of prismarine_programs.'
        : api != hostApi
        ? 'The program is made for interface $api and the app has $hostApi.'
        : parts.length > maxParts
        ? 'The program has more than $maxParts parts.'
        : null;
    if (refusal != null) {
      host.send(refusal);
      return;
    }
    IOOverrides.global = _NoExit();
    final slots = Pointer<Int64>.fromAddress(block);
    var at = programPartsSlot;
    for (final factory in parts.values) {
      slots[at++] = _maker(factory, watcher);
    }
    // Keeps the event loop of main alive for as long as the program.
    RawReceivePort((_) {}, 'program');
    unawaited(_sendReady(host, parts.keys));
    return;
  }
  throw StateError('An app starts this program. It does not run by itself.');
}

// The isolate that keeps the program loaded when its main ends before the
// parts do. A part must not be the last isolate of its program, since the
// call that shuts it down is code of the program.
Future<void> _sendReady(SendPort host, Iterable<String> parts) async {
  final keeper = await Isolate.spawn(_keep, null, debugName: 'program');
  host.send([
    for (final isolate in [Isolate.current, keeper]) ...[
      isolate.controlPort,
      isolate.terminateCapability,
    ],
    ...parts,
  ]);
}

void _keep(Object? _) => RawReceivePort((_) {}, 'program');

/// The address of a function that makes a part from [part] for the header at
/// an address. It runs outside every isolate, where alone an isolate can be
/// made. It captures only values that all isolates may share.
int _maker(ProgramPart Function() part, SendPort watcherPort) {
  final factory = part;
  final watcher = watcherPort;
  return NativeCallable<Void Function(Int64)>.isolateGroupBound((int address) {
    final header = PartHeader(address);
    try {
      final isolate = Isolate.create(debugName: 'part');
      final control = isolate.controlPort;
      header.slots[partEndSlot] = _ender(control);
      watcher.send([address, control, isolate.terminateCapability]);
      isolate.runSync(_setUp(address, factory));
    } catch (error, stack) {
      header.writeError(error, stack);
      header.slots[stateSlot] = threwState;
    }
  }).nativeFunction.address;
}

int _ender(SendPort control) {
  final part = control;
  return NativeCallable<Void Function()>.isolateGroupBound(
    () => Isolate(part).shutdownSync(),
  ).nativeFunction.address;
}

void Function() _setUp(int at, ProgramPart Function() make) {
  final address = at;
  final factory = make;
  return () => _setUpPart(address, factory);
}

void _setUpPart(int address, ProgramPart Function() factory) {
  IOOverrides.global = _NoExit();
  final header = PartHeader(address);
  final slots = header.slots;
  try {
    final call = Pointer<NativeFunction<NativeCall>>.fromAddress(
      slots[nativeAskSlot],
    ).asFunction<int Function(int, int, int, Pointer<Int64>)>();
    final current = Pointer<NativeFunction<IntPtr Function()>>.fromAddress(
      slots[nativeCurrentSlot],
    ).asFunction<int Function()>();
    final host = slots[hostIsolateSlot], answer = slots[hostAnswerSlot];
    final runner = PartRunner(
      header,
      factory(),
      (number) => call(host, answer, number, header.broken),
    );
    final run = NativeCallable<_NativeRun>.isolateLocal(
      runner.run,
      exceptionalReturn: 0,
    );
    slots[partIsolateSlot] = current();
    slots[partCallSlot] = run.nativeFunction.address;
    slots[stateSlot] = doneState;
  } catch (error, stack) {
    header.writeError(error, stack);
    slots[stateSlot] = threwState;
  }
}

final class _NoExit extends IOOverrides {
  @override
  Never exit(int code) =>
      throw UnsupportedError('A program cannot end the app with exit($code).');
}
