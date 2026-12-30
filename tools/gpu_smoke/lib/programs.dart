// The check of a program that was compiled apart from the app, which engine
// patch 0057 starts. GPU_SMOKE_PROGRAM is its kernel file, made by
// tool/build_program.dart, and GPU_SMOKE_GEN_SNAPSHOT the gen_snapshot of the
// engine. Without them only the feature bit is logged.
//
// - A file that is no library gives an exception.
// - A part adds numbers up with a request for each and gives the same sum as
//   the app.
// - An exception of the part reaches the app with its text.
// - An endless loop of the part ends and the app goes on.
//
// Each check prints a SMOKE line. The result is false when one fails.
import 'dart:io';

import 'package:prismarine_programs/compile.dart';
import 'package:prismarine_programs/host.dart';

/// Runs the checks of programs with [log] for SMOKE lines. Returns true when
/// all pass or when the engine starts no programs.
Future<bool> programChecks(void Function(String) log) async {
  final support = ProgramSupport.current;
  log('SMOKE engine feature bits ${support.features ?? 'missing'}');
  final refusal = support.refusal;
  if (refusal != null) {
    log('SMOKE programs not supported: $refusal');
    return true;
  }
  final kernel = Platform.environment['GPU_SMOKE_PROGRAM'];
  final compiler = Platform.environment['GPU_SMOKE_GEN_SNAPSHOT'];
  if (kernel == null || compiler == null) {
    log('SMOKE programs supported, not checked: no GPU_SMOKE_PROGRAM');
    return true;
  }
  final folder = Directory.systemTemp.createTempSync('gpu_smoke');
  var ok = true;
  void check(String what, bool good, [Object? detail]) {
    ok &= good;
    log('SMOKE program $what ${good ? 'ok' : 'FAILED'}: $detail');
  }

  try {
    final clock = Stopwatch()..start();
    final library = await ProgramCompiler(
      genSnapshot: File(compiler),
      cache: folder,
    ).compile(File(kernel));
    log('SMOKE program compiled in ${clock.elapsedMilliseconds} ms');

    final broken = File('${folder.path}/broken')..writeAsStringSync('broken');
    try {
      await Program.start(broken, api: 1);
      check('from a broken library', false, 'it started');
    } on ProgramException catch (error) {
      check('from a broken library', true, error);
    }

    clock.reset();
    final program = await Program.start(library, api: 1);
    final texts = <String>[];
    final part = program.handle.join(
      'sum',
      input: 1024,
      output: 64,
      limit: 100,
      onAsk: (number) => number,
      onLog: texts.add,
    );
    log('SMOKE program started in ${clock.elapsedMicroseconds} us');

    var sum = 0.0;
    for (var i = 0; i < 100; i++) {
      final value = 1 / (i + 3);
      part.input.floats[i] = value;
      sum += value * 2;
    }
    part.input.used = 800;
    var end = ProgramCall.done;
    clock.reset();
    for (var i = 0; i < 1000 && end == ProgramCall.done; i++) {
      end = part.step();
    }
    final micros = clock.elapsedMicroseconds / 1000;
    check(
      'step',
      end == ProgramCall.done && part.output.floats[0] == sum,
      '100 requests in ${micros.toStringAsFixed(1)} us, $end',
    );
    end = part.call(1);
    check(
      'exception',
      end == ProgramCall.threw && texts.single.contains('Bad state: smoke'),
      '$end, ${texts.length} text',
    );
    clock.reset();
    end = part.call(2);
    check(
      'endless loop',
      end == ProgramCall.ended && clock.elapsedMilliseconds < 2000,
      '$end after ${clock.elapsedMilliseconds} ms, ${part.endReason}',
    );
    part.leave();
    await program.stop().timeout(const Duration(seconds: 5));
    check('stop', true, 'the program is gone');
  } catch (error) {
    check('run', false, error);
  } finally {
    folder.deleteSync(recursive: true);
  }
  return ok;
}
