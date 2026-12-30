import 'dart:ffi';

/// The feature bit of an engine whose `Isolate.spawnUri` runs a compiled
/// program (third_party/flutter_engine patch 0057).
const programsFeature = 33554432;

const _engineFeatures = 'InternalFlutterGpu_PrismarineFeatures';

/// The ability of the running app to start programs.
///
/// Every other engine of Flutter answers `Isolate.spawnUri` with a second run
/// of the app's own `main`. A program is therefore started only where this
/// has no [refusal].
final class ProgramSupport {
  const ProgramSupport({
    required this.flutter,
    required this.compiled,
    required this.features,
  });

  /// The running app.
  static final ProgramSupport current = ProgramSupport(
    flutter: const bool.fromEnvironment('dart.library.ui'),
    compiled: appIsCompiled,
    features: _readFeatures(),
  );

  final bool flutter;

  /// Whether the app is compiled ahead, as release and profile builds are.
  final bool compiled;

  /// The feature bits of the patched engine, or null on the stock one.
  final int? features;

  /// The reason why no program can start, or null when one can.
  String? get refusal {
    if (!flutter) return null;
    if (!compiled) {
      return 'A debug build of the app starts no programs. Use a release or '
          'profile build.';
    }
    final features = this.features;
    if (features == null) {
      return 'The app runs on the stock engine of Flutter, which starts no '
          'programs. Build it on the engine of prismarine.';
    }
    if (features & programsFeature == 0) {
      return 'The engine of the app is older than its first version that '
          'starts programs, prismarine20.';
    }
    return null;
  }

  static int? _readFeatures() {
    if (!const bool.fromEnvironment('dart.library.ui')) return null;
    final process = DynamicLibrary.process();
    if (!process.providesSymbol(_engineFeatures)) return null;
    return process.lookupFunction<Int64 Function(), int Function()>(
      _engineFeatures,
    )();
  }
}

/// Whether this code was compiled ahead. A part has time limits only then.
const appIsCompiled =
    bool.fromEnvironment('dart.vm.product') ||
    bool.fromEnvironment('dart.vm.profile');
