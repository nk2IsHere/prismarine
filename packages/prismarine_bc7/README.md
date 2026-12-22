# prismarine_bc7

prismarine_bc7 turns RGBA pixels into BC7 blocks and back. BC7 is a texture format of desktop GPUs that takes one byte
a pixel and keeps more detail than BC1 and BC3. Intel's ISPC texture compressor does the encoding in a small library
that the package's build hook builds. The details are on [the area page](../../docs/areas/bc7.md).

## Usage

`encodeBc7` encodes one mip level and `decodeBc7` decodes one. `Bc7Quality` sets how long the encoder searches.
`encodeKtx2` of [`prismarine_assets`](../prismarine_assets/README.md) writes the blocks to a file as `Ktx2Format.bc7`
or `Ktx2Format.bc7Srgb`, and `mipChainRgba8` makes the levels.

## Licences

| Crate | Licence |
|---|---|
| `intel_tex_2` 0.5.0 with Intel's kernels | MIT or Apache-2.0, MIT |
| `bcdec_rs` 0.2.0 | MIT |
| `ispc_rt` 2 | MIT |
| `num_cpus`, `libc` | MIT or Apache-2.0 |

`Cargo.lock` in `native/` pins every crate.
