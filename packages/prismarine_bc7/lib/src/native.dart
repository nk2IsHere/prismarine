/// The functions of the BC7 library, the Rust `cdylib` in native/ that the
/// build hook of the package builds.
@ffi.DefaultAsset('package:prismarine_bc7/src/native.dart')
library;

import 'dart:ffi' as ffi;

typedef NativeBytes = ffi.Pointer<ffi.Uint8>;

@ffi.Native<
  ffi.Int32 Function(
    NativeBytes,
    ffi.Size,
    ffi.Uint32,
    ffi.Uint32,
    ffi.Uint32,
    ffi.Uint32,
    NativeBytes,
    ffi.Size,
  )
>(symbol: 'prismarine_bc7_encode')
external int bc7Encode(
  NativeBytes rgba,
  int rgbaLength,
  int width,
  int height,
  int quality,
  int threads,
  NativeBytes out,
  int outLength,
);

@ffi.Native<
  ffi.Int32 Function(
    NativeBytes,
    ffi.Size,
    ffi.Uint32,
    ffi.Uint32,
    NativeBytes,
    ffi.Size,
  )
>(symbol: 'prismarine_bc7_decode')
external int bc7Decode(
  NativeBytes blocks,
  int blocksLength,
  int width,
  int height,
  NativeBytes out,
  int outLength,
);
