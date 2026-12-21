/// Address space from the OS for the arenas of a store with room. Its pages
/// read as zero and take memory once written. On Windows a page must be
/// committed with [commitArena] before its first access.
library;

import 'dart:ffi';
import 'dart:io';

/// Returns the address of [bytes] of reserved address space. Throws a
/// [StateError] when the OS refuses it.
int reserveArena(int bytes) {
  final int at;
  if (Platform.isWindows) {
    at = _virtualAlloc(nullptr, bytes, _memReserve, _pageNoAccess).address;
    if (at == 0) _refused('reserve', bytes);
  } else {
    // MAP_PRIVATE and MAP_ANON on macOS, MAP_PRIVATE, MAP_ANONYMOUS and
    // MAP_NORESERVE on Linux.
    final flags = Platform.isMacOS ? 0x1002 : 0x4022;
    at = _mmap(nullptr, bytes, 3, flags, -1, 0).address;
    if (at == -1 || at == 0) _refused('reserve', bytes);
  }
  return at;
}

/// Commits the pages of the bytes from [start] to [end] of the arena at
/// [address]. Does nothing outside Windows, where the pages of a reserved
/// arena are committed at their first write. Throws a [StateError] when
/// the OS refuses it.
void commitArena(int address, int start, int end) {
  if (!Platform.isWindows || end <= start) return;
  final from = (address + start) & ~(_page - 1);
  final to = (address + end + _page - 1) & ~(_page - 1);
  final p = Pointer<Void>.fromAddress(from);
  if (_virtualAlloc(p, to - from, _memCommit, _pageReadWrite) == nullptr) {
    _refused('commit', to - from);
  }
}

/// Gives the arena of [bytes] at [address] back to the OS.
void releaseArena(int address, int bytes) {
  final p = Pointer<Void>.fromAddress(address);
  if (Platform.isWindows) {
    _virtualFree(p, 0, _memRelease);
  } else {
    _munmap(p, bytes);
  }
}

/// The page that Windows commits, the smallest of its platforms.
const _page = 4096;
const _memCommit = 0x1000, _memReserve = 0x2000, _memRelease = 0x8000;
const _pageNoAccess = 0x01, _pageReadWrite = 0x04;

// alloc-cold: the error of an arena that the OS refused
Never _refused(String what, int bytes) => throw StateError(
  'The OS refused to $what ${bytes >> 20} MB of address space for a store. '
  'Give the store a smaller room.',
);

final _kernel32 = Platform.isWindows
    ? DynamicLibrary.open('kernel32.dll')
    : null;

final _virtualAlloc = _kernel32!
    .lookupFunction<
      Pointer<Void> Function(Pointer<Void>, IntPtr, Uint32, Uint32),
      Pointer<Void> Function(Pointer<Void>, int, int, int)
    >('VirtualAlloc');

final _virtualFree = _kernel32!
    .lookupFunction<
      Int32 Function(Pointer<Void>, IntPtr, Uint32),
      int Function(Pointer<Void>, int, int)
    >('VirtualFree');

final _mmap = DynamicLibrary.process()
    .lookupFunction<
      Pointer<Void> Function(Pointer<Void>, IntPtr, Int32, Int32, Int32, Int64),
      Pointer<Void> Function(Pointer<Void>, int, int, int, int, int)
    >('mmap');

final _munmap = DynamicLibrary.process()
    .lookupFunction<
      Int32 Function(Pointer<Void>, IntPtr),
      int Function(Pointer<Void>, int)
    >('munmap');
