# prismarine_bc7

The package encodes RGBA8 pixels as BC7 blocks and decodes the blocks to RGBA8 again. The encoder is Intel's ISPC
texture compressor through the `intel_tex_2` crate. The decoder is the `bcdec_rs` crate, a Rust port of bcdec.

`intel_tex_2` 0.5.0 ships its kernels as static libraries for x64 and arm64 on macOS, Linux and Windows with MSVC. The
build needs no ISPC compiler and no C++ compiler. The kernels for x64 pick SSE2 to AVX-512 at run time. The crate has
no kernels for Windows with the GNU toolchain.

`encodeBc7` takes one mip level. A side that is no multiple of 4 repeats its last pixel to fill the blocks, as the
small levels of a chain need. The encoder uses the settings without alpha when every pixel is opaque and those with
alpha otherwise. The rows of blocks are shared among threads of the call. The blocks do not depend on their number.
The calling isolate waits, so run a large picture in an isolate of its own.

BC7 has no colour space. The blocks of an sRGB picture are its stored bytes. The format of the texture, `bc7` or
`bc7Srgb` of `Ktx2Format` ([assets](assets.md)), tells the GPU how to read them.

## Checks

- `dart test` in `packages/prismarine_bc7`.
- `cargo test` in `packages/prismarine_bc7/native`.
- `cargo clippy --all-targets` denies an undocumented `unsafe` block.
