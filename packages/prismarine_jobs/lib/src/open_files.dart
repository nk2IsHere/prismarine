// The limit of open files of the process, which a tool with many isolates
// that each open the same archives reaches. Linux starts a process at a soft
// limit of 1,024 files and macOS a program that the Finder starts at 256,
// below their hard limits. Windows has no such limit for a process's handles.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show calloc;

/// The resource of open files, RLIMIT_NOFILE, in sys/resource.h of Linux
/// and of macOS.
int get _nofile => Platform.isMacOS ? 8 : 7;

/// macOS refuses a soft limit above OPEN_MAX of sys/syslimits.h when the
/// hard limit is unlimited.
const _openMax = 10240;

typedef _RlimitNative = Int32 Function(Int32, Pointer<Uint64>);
typedef _Rlimit = int Function(int, Pointer<Uint64>);

/// Raises the soft limit of open files of this process to its hard limit,
/// at most [cap], and returns the soft limit then. Returns null on Windows
/// and where the limit cannot be read.
int? raiseOpenFiles({int cap = 65536}) {
  if (!Platform.isLinux && !Platform.isMacOS && !Platform.isAndroid) {
    return null;
  }
  final lib = DynamicLibrary.process();
  final get = lib.lookupFunction<_RlimitNative, _Rlimit>('getrlimit');
  final set = lib.lookupFunction<_RlimitNative, _Rlimit>('setrlimit');
  // A struct rlimit holds rlim_cur and rlim_max, two 64-bit values on both.
  final r = calloc<Uint64>(2);
  try {
    if (get(_nofile, r) != 0) return null;
    final soft = r[0], hard = r[1];
    // An unlimited hard limit is RLIM_INFINITY with all bits set, which is a
    // negative Dart int.
    final want = hard < 0 || hard > cap ? cap : hard;
    if (want > soft) {
      r[0] = want;
      if (set(_nofile, r) != 0 && Platform.isMacOS && want > _openMax) {
        r[0] = _openMax;
        set(_nofile, r);
      }
    }
    if (get(_nofile, r) != 0) return null;
    return r[0] < 0 ? cap : r[0];
  } finally {
    calloc.free(r);
  }
}
