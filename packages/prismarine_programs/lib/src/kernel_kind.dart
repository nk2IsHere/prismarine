import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// The kinds of files that Dart may take a program from.
enum KernelKind {
  /// Kernel for `gen_snapshot`. The JIT ends the process when it gets it.
  compiled,

  /// Kernel for the JIT.
  jit,

  /// Everything else, such as a library or a source file.
  none,
}

// The kernel for gen_snapshot has the results of an analysis of the whole
// program, among them this one.
const _mark = 'vm.unboxing-info.metadata';

/// The kind of [file] and whether it holds the libraries of Flutter.
Future<({KernelKind kind, bool flutter})> readKernel(File file) {
  final path = file.absolute.path;
  return Isolate.run(() {
    final bytes = File(path).readAsBytesSync();
    final kind = _kindOf(bytes);
    return (
      kind: kind,
      flutter: kind != KernelKind.none && _holds(bytes, 'dart:ui'),
    );
  });
}

/// The kind of [file].
Future<KernelKind> kernelKind(File file) async => (await readKernel(file)).kind;

KernelKind _kindOf(Uint8List bytes) {
  if (bytes.length < 4 ||
      ByteData.sublistView(bytes, 0, 4).getUint32(0) != 0x90abcdef) {
    return KernelKind.none;
  }
  return _holds(bytes, _mark) ? KernelKind.compiled : KernelKind.jit;
}

/// Whether [bytes] hold [text]. It looks from the end, where a kernel file has
/// its names.
bool _holds(Uint8List bytes, String text) {
  search:
  for (var at = bytes.length - text.length; at >= 0; at--) {
    for (var i = 0; i < text.length; i++) {
      if (bytes[at + i] != text.codeUnitAt(i)) continue search;
    }
    return true;
  }
  return false;
}
