import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'area.dart';
import 'host_part.dart';
import 'kernel_kind.dart';
import 'native.dart';
import 'support.dart';
import 'watcher.dart';

/// A program that did not start, or a part of one, with the reason.
final class ProgramException implements Exception {
  ProgramException(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// A running program. The isolate that started it may give [handle] to the
/// isolates that call its parts.
final class Program {
  Program._(this.handle, this._isolates, this._ended);

  /// Starts the program of [library], a library that `ProgramCompiler` made
  /// on this computer. In a `dart run`, which compiles while it runs,
  /// [library] is a kernel file for the JIT or the program's source.
  ///
  /// [api] is the number of the interface, which the program must have too.
  /// [onLog] gets the uncaught exceptions of the program's `main`. Throws a
  /// [ProgramException] when the program does not start within [limit], 10
  /// seconds by default and 60 in the JIT. No code of the program has run
  /// when [support] refuses.
  static Future<Program> start(
    File library, {
    required int api,
    Duration limit = const Duration(seconds: appIsCompiled ? 10 : 60),
    void Function(String text)? onLog,
    ProgramSupport? support,
  }) async {
    final refusal = (support ?? ProgramSupport.current).refusal;
    if (refusal != null) throw ProgramException(refusal);
    if (!library.existsSync()) {
      throw ProgramException('${library.path} does not exist.');
    }
    final kind = await kernelKind(library);
    if (kind != KernelKind.none && appIsCompiled) {
      throw ProgramException(
        '${library.path} is a kernel file. A compiled app starts the library '
        'that ProgramCompiler makes of it.',
      );
    }
    if (kind == KernelKind.compiled) {
      throw ProgramException(
        '${library.path} is a kernel file for the compiler. The JIT takes one '
        'that was built with forJit.',
      );
    }
    if (programsInit(NativeApi.initializeApiDLData) != 1) {
      throw ProgramException(
        'The Dart of the app has another native interface than the package.',
      );
    }
    final watcherPort = ReceivePort('program watcher');
    final watcherEnd = ReceivePort('program watcher');
    await Isolate.spawn(
      watchProgram,
      watcherPort.sendPort,
      onExit: watcherEnd.sendPort,
      debugName: 'program watcher',
    );
    final watcher = await watcherPort.first as SendPort;
    // The handles of the program keep this block. It is never freed.
    final block = PartHeader(calloc<Uint8>(headerBytes).address);

    final answer = Completer<Object?>();
    final ended = Completer<void>();
    final errors = StringBuffer();
    final ready = RawReceivePort((Object? message) {
      if (!answer.isCompleted) answer.complete(message);
    });
    final uncaught = RawReceivePort((Object? message) {
      final [error, stack] = message as List;
      final text = 'The main of the program threw: $error\n${stack ?? ''}';
      if (answer.isCompleted) {
        onLog?.call(text);
      } else {
        errors.write(' $text');
      }
    });
    late final RawReceivePort exit;
    exit = RawReceivePort((_) {
      if (!answer.isCompleted) answer.complete(null);
      ended.complete();
      uncaught.close();
      exit.close();
    });

    ProgramException failed(String reason) {
      ready.close();
      watcherEnd.close();
      return ProgramException('${library.path}: $reason');
    }

    final Isolate main;
    try {
      main = await Isolate.spawnUri(
        library.absolute.uri,
        const [],
        [borderLayout, api, block.address, ready.sendPort, watcher],
        onError: uncaught.sendPort,
        onExit: exit.sendPort,
        errorsAreFatal: false,
        debugName: 'program main',
      );
    } catch (error) {
      uncaught.close();
      exit.close();
      watcher.send(StopProgram(const [], block.address));
      throw failed('$error');
    }
    final message = await answer.future.timeout(limit, onTimeout: () => false);
    if (message is! List) {
      watcher.send(StopProgram([main], block.address));
      throw failed(switch (message) {
        final String refused => refused,
        false => 'It was not ready after ${limit.inMilliseconds} ms.$errors',
        _ => 'Its main ended without runProgram.$errors',
      });
    }
    ready.close();
    return Program._(
      ProgramHandle._(block.address, [
        for (final name in message.skip(4)) name as String,
      ], watcher),
      [
        for (final at in const [0, 2])
          Isolate(
            message[at] as SendPort,
            terminateCapability: message[at + 1] as Capability,
          ),
      ],
      Future.wait([ended.future, watcherEnd.first]),
    );
  }

  final ProgramHandle handle;
  final List<Isolate> _isolates;
  final Future<Object?> _ended;
  bool _stopped = false;

  /// Ends the program. No isolate can join it any more. Its parts run no more
  /// calls and the isolates that joined them leave them. The future completes
  /// when the last one has.
  ///
  /// The Dart VM waits without end for a part at its own shutdown. An app
  /// that ends by `exit` or that is killed does not shut it down. Every other
  /// app must leave its parts first.
  Future<void> stop() {
    if (!_stopped) {
      _stopped = true;
      final block = PartHeader(handle._block);
      if (block.slots[programEndedSlot] == 0) {
        block.writeText('The app stopped the program.');
        block.slots[programEndedSlot] = 1;
      }
      handle._watcher.send(StopProgram(_isolates, handle._block));
    }
    return _ended;
  }
}

/// A running program for every isolate of the app. It can be sent to them.
final class ProgramHandle {
  ProgramHandle._(this._block, this.parts, this._watcher);

  final int _block;
  final SendPort _watcher;

  /// The names of the program's parts.
  final List<String> parts;

  /// Whether the program runs no more calls.
  bool get isEnded => PartHeader(_block).slots[programEndedSlot] != 0;

  /// Makes a new part [name] with a state of its own for this isolate, which
  /// alone calls it. Throws a [ProgramException] when it does not start.
  ///
  /// [input], [output] and [requests] are the first sizes of the areas in
  /// bytes. [limit] is the time of a call and [startLimit] the time of the
  /// start in milliseconds, 0 for none. The time in which the app serves
  /// requests does not count. A call that takes longer ends the program. So do [throwsToEnd] calls in a row that throw. [onAsk] serves
  /// the requests of the part in the middle of a call. It may call the part,
  /// see [HostPart.inner]. [onLog] gets the text and the stack of each exception.
  HostPart join(
    String name, {
    int input = 0,
    int output = 0,
    int requests = 0,
    int limit = 250,
    int startLimit = 5000,
    int throwsToEnd = 3,
    int Function(int number)? onAsk,
    void Function(String text)? onLog,
  }) {
    final index = parts.indexOf(name);
    if (index < 0) {
      throw ProgramException('The program has no part $name, only $parts.');
    }
    final block = PartHeader(_block);
    // The watcher keeps a program that is stopped loaded while this counts.
    final joined = Pointer<Int64>.fromAddress(_block) + programJoinedSlot;
    programsAdd(joined, 1);
    if (isEnded) {
      programsAdd(joined, -1);
      _watcher.send(const CheckProgram());
      throw ProgramException(block.readText());
    }
    return HostPart.join(
      name,
      index,
      block,
      _watcher,
      sizes: (input, output, requests),
      limit: limit,
      startLimit: startLimit,
      throwsToEnd: throwsToEnd,
      onAsk: onAsk,
      onLog: onLog,
    );
  }
}
