import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'kernel_kind.dart';

/// A program that did not compile, with the output of the compiler.
final class CompileException implements Exception {
  CompileException(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// Compiles programs to libraries of this computer and keeps them.
///
/// A library belongs to its kernel file and to the engine of the app. Its file
/// name holds the hash of the kernel file and a mark of [genSnapshot], which is
/// a part of the engine. The app may delete the files of [cache] at any time
/// when no program of them runs.
final class ProgramCompiler {
  ProgramCompiler({
    required this.genSnapshot,
    required this.cache,
    this.forThisComputer = true,
    this.flutter = const bool.fromEnvironment('dart.library.ui'),
  });

  /// The `gen_snapshot` of the app's engine.
  final File genSnapshot;

  /// The folder of the libraries.
  final Directory cache;

  /// Whether the libraries are for this computer. A build of an app for
  /// another CPU sets it to false.
  final bool forThisComputer;

  /// Whether the app is a Flutter app. Its engine ends the process when it
  /// starts a program without the libraries of Flutter. Such a kernel file is
  /// then refused. Every other app takes both.
  final bool flutter;

  late final String _engine = _mark(genSnapshot);
  final _running = <String, Future<File>>{};

  /// The library of [kernel] in the cache, or null when it is not compiled
  /// yet.
  Future<File?> cached(File kernel) async {
    final library = await _library(kernel);
    return library.existsSync() ? library : null;
  }

  /// The library of [kernel], from the cache or compiled now. A child
  /// process compiles. Throws a [CompileException] when it cannot.
  Future<File> compile(File kernel) async {
    final library = await _library(kernel);
    if (library.existsSync()) return library;
    return _running[library.path] ??= _compile(kernel, library).whenComplete(
      () {
        // A future returned from here would wait for itself.
        _running.remove(library.path);
      },
    );
  }

  Future<File> _library(File kernel) async {
    if (!kernel.existsSync()) {
      throw CompileException('${kernel.path} does not exist.');
    }
    final read = await readKernel(kernel);
    final reason = switch (read.kind) {
      KernelKind.compiled when flutter && !read.flutter =>
        'was built without the libraries of Flutter',
      KernelKind.compiled => null,
      KernelKind.jit => 'was built for the JIT',
      KernelKind.none => 'is no kernel file',
    };
    if (reason != null) {
      throw CompileException(
        '${kernel.path} $reason. Build the program again.',
      );
    }
    if (!genSnapshot.existsSync()) {
      throw CompileException('The compiler ${genSnapshot.path} is missing.');
    }
    final name = '${await _hash(kernel)}-$_engine';
    return File('${cache.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}');
  }

  Future<File> _compile(File kernel, File library) async {
    // The library takes its name when it is complete. macOS also ends a
    // process that loads a library written over an older one.
    final made = File('${library.path}.$pid.part');
    // The compiler gets names in its working folder. On Windows it reads its
    // arguments in the code page of the system and finds no path with other
    // letters, such as one below the folder of a user.
    final input = File('${library.path}.$pid.dill');
    String name(File file) => file.uri.pathSegments.last;
    try {
      cache.createSync(recursive: true);
      kernel.copySync(input.path);
      final result = await Process.run(genSnapshot.absolute.path, [
        '--deterministic',
        '--strip',
        if (Platform.isMacOS) ...[
          '--snapshot_kind=app-aot-macho-dylib',
          '--macho=${name(made)}',
          '--macho-min-os-version=11.0',
        ] else ...[
          '--snapshot_kind=app-aot-elf',
          '--elf=${name(made)}',
        ],
        name(input),
      ], workingDirectory: cache.absolute.path);
      if (result.exitCode != 0) {
        final said = _end('${result.stdout}${result.stderr}');
        throw CompileException(
          '${kernel.path} does not compile, exit ${result.exitCode}. '
          '${said.replaceAll(name(input), name(kernel))}',
        );
      }
      final done = await _whenFree(() => made.renameSync(library.path));
      // macOS checks a library at its first load, which takes longer than
      // everything else of a start.
      if (Platform.isMacOS && forThisComputer) await _loadOnce(done);
      return done;
    } on ArgumentError catch (error) {
      throw CompileException('${library.path} does not load. $error');
    } on FileSystemException catch (error) {
      throw CompileException('${cache.path} takes no library. $error');
    } on ProcessException catch (error) {
      throw CompileException('${genSnapshot.path} does not start. $error');
    } finally {
      for (final file in [made, input]) {
        try {
          if (file.existsSync()) file.deleteSync();
        } on FileSystemException {
          // A virus scanner of Windows still reads it. It stays in the cache.
        }
      }
    }
  }
}

/// Runs [change] and again for two seconds while Windows refuses it. A virus
/// scanner holds a new file open for a moment.
Future<T> _whenFree<T>(T Function() change) async {
  // Access denied, a sharing violation and a lock violation.
  const busy = {5, 32, 33};
  final clock = Stopwatch()..start();
  while (true) {
    try {
      return change();
    } on FileSystemException catch (error) {
      if (!Platform.isWindows ||
          !busy.contains(error.osError?.errorCode) ||
          clock.elapsed > const Duration(seconds: 2)) {
        rethrow;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Builds [kernel] from the program whose `main` is in [source]. The file is
/// the same for every system and CPU. It holds no source text and no path of
/// this computer. It belongs to the Dart version of [dartSdk].
///
/// [platform] is the kernel file of the core libraries of the app's engine,
/// `platform_strong.dill` in its `flutter_patched_sdk`, or the
/// `vm_platform_product.dill` of the SDK for an app without Flutter.
/// [packages] is the `package_config.json` of the program, which pub writes.
/// [source] is in one of its packages.
///
/// With [forJit] the file is for an app in Dart's JIT, such as a tool under
/// `dart run`, which takes no other one.
Future<void> buildProgramKernel({
  required File source,
  required File kernel,
  required Directory dartSdk,
  required File platform,
  required File packages,
  bool flutter = true,
  bool forJit = false,
}) async {
  final bin = '${dartSdk.path}/bin', exe = Platform.isWindows ? '.exe' : '';
  kernel.parent.createSync(recursive: true);
  final view = Directory.systemTemp.createTempSync('program');
  try {
    final main = _linkPackages(packages, source, view);
    final result = await Process.run('$bin/dartaotruntime$exe', [
      '$bin/snapshots/gen_kernel_aot.dart.snapshot',
      '--target=${flutter ? 'flutter' : 'vm'}',
      '--platform=${platform.absolute.path}',
      '--filesystem-scheme=$_scheme',
      '--filesystem-root=${view.path}',
      '--packages=$_scheme:///$_config',
      '--no-embed-sources',
      if (forJit)
        '--no-link-platform'
      else ...[
        '--aot',
        '-Ddart.vm.product=true',
      ],
      '--output=${kernel.absolute.path}',
      main,
    ]);
    if (result.exitCode != 0) {
      throw CompileException(
        '${source.path} does not compile, exit ${result.exitCode}. '
        '${_end('${result.stdout}${result.stderr}')}',
      );
    }
  } finally {
    // Deletes the links and not the folders behind them.
    for (final entry in view.listSync(followLinks: false)) {
      entry.deleteSync();
    }
    view.deleteSync();
  }
}

/// The scheme of the paths in a kernel file, which start at the folder of a
/// package.
const _scheme = 'program';
const _config = 'package_config.json';

/// Fills [view] with a link to each package of [packages] and with their
/// configuration. Returns the address of [source] in it.
String _linkPackages(File packages, File source, Directory view) {
  final config = jsonDecode(packages.readAsStringSync()) as Map;
  final base = packages.absolute.uri;
  final path = source.absolute.uri.normalizePath().toString();
  String? main;
  final linked = <Map<String, Object?>>[];
  for (final package in (config['packages'] as List).cast<Map>()) {
    final name = package['name'] as String;
    final root =
        '${base.resolve(package['rootUri'] as String).normalizePath()}';
    final folder = root.endsWith('/') ? root : '$root/';
    if (!Directory.fromUri(Uri.parse(folder)).existsSync()) continue;
    try {
      Link('${view.path}/$name')
          .createSync(Directory.fromUri(Uri.parse(folder)).path);
    } on FileSystemException catch (error) {
      // ERROR_PRIVILEGE_NOT_HELD.
      if (error.osError?.errorCode != 1314) rethrow;
      throw CompileException(
        'Windows lets a program make links only in Developer Mode. Turn it '
        'on in the settings of Windows and build again.',
      );
    }
    if (path.startsWith(folder)) {
      main = '$_scheme:///$name/${path.substring(folder.length)}';
    }
    linked.add({...package, 'rootUri': '$_scheme:///$name/'});
  }
  if (main == null) {
    throw CompileException(
      '${source.path} is in no package of ${packages.path}. Run dart pub get.',
    );
  }
  File('${view.path}/$_config')
      .writeAsStringSync(jsonEncode({'configVersion': 2, 'packages': linked}));
  return main;
}

Future<void> _loadOnce(File library) {
  final path = library.absolute.path;
  return Isolate.run(() => DynamicLibrary.open(path).close());
}

Future<String> _hash(File file) {
  final path = file.absolute.path;
  return Isolate.run(() async {
    final digest = await sha256.bind(File(path).openRead()).first;
    return '$digest'.substring(0, 32);
  });
}

/// A mark of [compiler] from its size and samples of it. Another build of the
/// engine moves the code and gives another mark. A hash of the whole file, of
/// some 10 MB, would take longer than the start of a program.
String _mark(File compiler) {
  const samples = 16, bytes = 4096;
  final file = compiler.openSync();
  try {
    final size = file.lengthSync();
    final seen = BytesBuilder()..add(utf8.encode('$size'));
    for (var i = 0; i < samples; i++) {
      file.setPositionSync(size * i ~/ samples);
      seen.add(file.readSync(bytes));
    }
    return '${sha256.convert(seen.takeBytes())}'.substring(0, 32);
  } finally {
    file.closeSync();
  }
}

/// The last lines of [text], where a compiler gives its reason.
String _end(String text) {
  final trimmed = text.trim();
  return trimmed.length <= 2000
      ? trimmed
      : trimmed.substring(trimmed.length - 2000);
}
