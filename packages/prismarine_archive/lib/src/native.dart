/// The functions of the archive library, the Rust `cdylib` in native/ that
/// the build hook of the package builds.
@ffi.DefaultAsset('package:prismarine_archive/src/native.dart')
library;

import 'dart:ffi' as ffi;

/// The `EntryInfo` of native/src/archive.rs.
final class NativeEntryInfo extends ffi.Struct {
  @ffi.Uint64()
  external int size;
  @ffi.Uint64()
  external int packed;
  @ffi.Int64()
  external int time;
  @ffi.Uint32()
  external int crc;
  @ffi.Uint16()
  external int method;
  @ffi.Uint16()
  external int reserved;
}

typedef NativeBytes = ffi.Pointer<ffi.Uint8>;

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(
  symbol: 'prismarine_archive_free',
)
external void archiveFree(ffi.Pointer<ffi.Void> p);

@ffi.Native<ffi.Size Function(NativeBytes, ffi.Size)>(
  symbol: 'prismarine_archive_error',
  isLeaf: true,
)
external int archiveError(NativeBytes buf, int cap);

@ffi.Native<ffi.Uint64 Function(NativeBytes, ffi.Size)>(
  symbol: 'prismarine_archive_open',
)
external int archiveOpen(NativeBytes path, int len);

@ffi.Native<ffi.Void Function(ffi.Uint64)>(symbol: 'prismarine_archive_close')
external void archiveClose(int h);

@ffi.Native<ffi.Int64 Function(ffi.Uint64)>(
  symbol: 'prismarine_archive_count',
  isLeaf: true,
)
external int archiveCount(int h);

@ffi.Native<ffi.Int64 Function(ffi.Uint64, NativeBytes, ffi.Size)>(
  symbol: 'prismarine_archive_find',
  isLeaf: true,
)
external int archiveFind(int h, NativeBytes name, int len);

@ffi.Native<
  ffi.Int32 Function(ffi.Uint64, ffi.Uint64, ffi.Pointer<NativeEntryInfo>)
>(symbol: 'prismarine_archive_info', isLeaf: true)
external int archiveInfo(int h, int i, ffi.Pointer<NativeEntryInfo> out);

@ffi.Native<ffi.Int64 Function(ffi.Uint64, ffi.Uint64)>(
  symbol: 'prismarine_archive_data_offset',
)
external int archiveDataOffset(int h, int i);

@ffi.Native<NativeBytes Function(ffi.Uint64, ffi.Pointer<ffi.Uint64>)>(
  symbol: 'prismarine_archive_names',
  isLeaf: true,
)
external NativeBytes archiveNames(int h, ffi.Pointer<ffi.Uint64> len);

@ffi.Native<
  NativeBytes Function(ffi.Uint64, ffi.Uint64, ffi.Uint64, ffi.Uint64)
>(symbol: 'prismarine_archive_read')
external NativeBytes archiveRead(int h, int i, int start, int len);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Uint64,
    ffi.Pointer<ffi.Uint32>,
    ffi.Size,
    ffi.Pointer<NativeBytes>,
  )
>(symbol: 'prismarine_archive_read_many')
external int archiveReadMany(
  int h,
  ffi.Pointer<ffi.Uint32> entries,
  int n,
  ffi.Pointer<NativeBytes> outs,
);

@ffi.Native<
  ffi.Uint64 Function(NativeBytes, ffi.Size, ffi.Int32, ffi.Uint8, ffi.Uint32)
>(symbol: 'prismarine_archive_writer_new')
external int writerNew(
  NativeBytes path,
  int len,
  int level,
  int ordered,
  int threads,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Uint64,
    NativeBytes,
    ffi.Size,
    NativeBytes,
    ffi.Size,
    ffi.Uint8,
  )
>(symbol: 'prismarine_archive_writer_add_file')
external int writerAddFile(
  int w,
  NativeBytes name,
  int nameLen,
  NativeBytes path,
  int pathLen,
  int store,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Uint64,
    NativeBytes,
    ffi.Size,
    NativeBytes,
    ffi.Size,
    ffi.Int64,
    ffi.Uint8,
  )
>(symbol: 'prismarine_archive_writer_add_bytes')
external int writerAddBytes(
  int w,
  NativeBytes name,
  int nameLen,
  NativeBytes data,
  int len,
  int time,
  int store,
);

@ffi.Native<ffi.Int32 Function(ffi.Uint64, ffi.Uint64, ffi.Uint64)>(
  symbol: 'prismarine_archive_writer_copy',
)
external int writerCopy(int w, int h, int i);

@ffi.Native<ffi.Int32 Function(ffi.Uint64)>(
  symbol: 'prismarine_archive_writer_finish',
)
external int writerFinish(int w);

@ffi.Native<ffi.Void Function(ffi.Uint64)>(
  symbol: 'prismarine_archive_writer_abort',
)
external void writerAbort(int w);

/// The `Port` of native/src/port.rs.
final class NativePort extends ffi.Opaque {}

typedef NativePost =
    ffi.NativeFunction<
      ffi.Int8 Function(ffi.Int64, ffi.Pointer<ffi.Dart_CObject>)
    >;

@ffi.Native<
  ffi.Pointer<NativePort> Function(ffi.Pointer<NativePost>, ffi.Int64)
>(symbol: 'prismarine_archive_port_new')
external ffi.Pointer<NativePort> archivePortNew(
  ffi.Pointer<NativePost> post,
  int port,
);

@ffi.Native<ffi.Void Function(ffi.Pointer<ffi.Void>)>(
  symbol: 'prismarine_archive_port_close',
)
external void archivePortClose(ffi.Pointer<ffi.Void> port);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Uint64,
    ffi.Uint64,
    ffi.Uint64,
    ffi.Uint64,
    ffi.Pointer<NativePort>,
    ffi.Uint64,
  )
>(symbol: 'prismarine_archive_read_async')
external int archiveReadAsync(
  int h,
  int i,
  int start,
  int len,
  ffi.Pointer<NativePort> port,
  int token,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Uint64,
    ffi.Pointer<ffi.Uint32>,
    ffi.Size,
    ffi.Pointer<NativePort>,
    ffi.Uint64,
  )
>(symbol: 'prismarine_archive_read_many_async')
external int archiveReadManyAsync(
  int h,
  ffi.Pointer<ffi.Uint32> entries,
  int n,
  ffi.Pointer<NativePort> port,
  int token,
);

@ffi.Native<
  NativeBytes Function(
    ffi.Uint64,
    NativeBytes,
    ffi.Size,
    ffi.Pointer<ffi.Uint64>,
  )
>(symbol: 'prismarine_archive_list')
external NativeBytes archiveList(
  int h,
  NativeBytes path,
  int pathLen,
  ffi.Pointer<ffi.Uint64> len,
);

@ffi.Native<
  NativeBytes Function(ffi.Uint64, ffi.Uint64, ffi.Pointer<ffi.Uint64>)
>(symbol: 'prismarine_archive_name', isLeaf: true)
external NativeBytes archiveName(int h, int i, ffi.Pointer<ffi.Uint64> len);

@ffi.Native<ffi.Int32 Function(ffi.Uint64, NativeBytes, ffi.Size)>(
  symbol: 'prismarine_archive_has_folder',
)
external int archiveHasFolder(int h, NativeBytes path, int len);

@ffi.Native<ffi.Int32 Function(NativeBytes, ffi.Size, NativeBytes, ffi.Size)>(
  symbol: 'prismarine_archive_holds',
)
external int archiveHolds(
  NativeBytes path,
  int pathLen,
  NativeBytes name,
  int nameLen,
);

@ffi.Native<NativeBytes Function(ffi.Uint64)>(
  symbol: 'prismarine_archive_alloc',
  isLeaf: true,
)
external NativeBytes archiveAlloc(int len);

@ffi.Native<
  NativeBytes Function(NativeBytes, ffi.Uint64, ffi.Pointer<ffi.Uint64>)
>(symbol: 'prismarine_archive_gunzip')
external NativeBytes archiveGunzip(
  NativeBytes gz,
  int len,
  ffi.Pointer<ffi.Uint64> outLen,
);

@ffi.Native<
  ffi.Int32 Function(
    NativeBytes,
    ffi.Uint64,
    ffi.Pointer<NativePort>,
    ffi.Uint64,
  )
>(symbol: 'prismarine_archive_gunzip_async')
external int archiveGunzipAsync(
  NativeBytes gz,
  int len,
  ffi.Pointer<NativePort> port,
  int token,
);
