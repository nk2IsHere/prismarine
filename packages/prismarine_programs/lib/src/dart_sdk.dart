import 'dart:io';

/// The files of the Dart SDK that runs a tool under `dart run`, for building
/// and compiling programs of an app without Flutter.
final class DartSdk {
  DartSdk._();

  static final directory = File(Platform.resolvedExecutable).parent.parent;

  /// The core libraries for a compiled app.
  static final platform = _file('lib/_internal/vm_platform_product.dill');

  /// The core libraries for an app in the JIT.
  static final jitPlatform = _file('lib/_internal/vm_platform.dill');

  static final genSnapshot = _file(
    'bin/utils/gen_snapshot${Platform.isWindows ? '.exe' : ''}',
  );

  static File _file(String path) => File('${directory.path}/$path');
}
