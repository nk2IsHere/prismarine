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

/// The kind of [file].
Future<KernelKind> kernelKind(File file) {
  final path = file.absolute.path;
  return Isolate.run(() {
    final bytes = File(path).readAsBytesSync();
    if (bytes.length < 4 ||
        ByteData.sublistView(bytes, 0, 4).getUint32(0) != 0x90abcdef) {
      return KernelKind.none;
    }
    // The names of the metadata are at the end of the file or close to it.
    search:
    for (var at = bytes.length - _mark.length; at >= 4; at--) {
      for (var i = 0; i < _mark.length; i++) {
        if (bytes[at + i] != _mark.codeUnitAt(i)) continue search;
      }
      return KernelKind.compiled;
    }
    return KernelKind.jit;
  });
}
