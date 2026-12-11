// The free memory of the C heap given back to the OS. Linux calls glibc's
// malloc_trim, macOS malloc_zone_pressure_relief for every zone and Windows
// the UCRT's _heapmin.
import 'dart:ffi';
import 'dart:io';

/// Gives the pages of the C heap that no allocation uses back to the OS.
/// Returns false when the OS or its C library has no such call, such as a
/// Linux without glibc.
///
/// glibc keeps the pages that the arenas of threads freed, and the resident
/// memory stays at its peak until the call. The call takes tens of
/// milliseconds for a heap of a few GB. Call it between two sessions and not
/// in a frame.
// alloc-cold: once at a session's end.
bool returnFreeMemory() {
  if (Platform.isLinux || Platform.isAndroid) {
    final lib = DynamicLibrary.process();
    if (!lib.providesSymbol('malloc_trim')) return false;
    lib.lookupFunction<Int32 Function(Size), int Function(int)>('malloc_trim')(
      0,
    );
    return true;
  }
  if (Platform.isMacOS || Platform.isIOS) {
    DynamicLibrary.process().lookupFunction<
      Size Function(Pointer<Void>, Size),
      int Function(Pointer<Void>, int)
    >('malloc_zone_pressure_relief')(nullptr, 0);
    return true;
  }
  if (Platform.isWindows) {
    final DynamicLibrary ucrt;
    try {
      ucrt = DynamicLibrary.open('ucrtbase.dll');
    } on ArgumentError {
      return false;
    }
    if (!ucrt.providesSymbol('_heapmin')) return false;
    ucrt.lookupFunction<Int32 Function(), int Function()>('_heapmin')();
    return true;
  }
  return false;
}
