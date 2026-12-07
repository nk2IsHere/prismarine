# Third-party code

The decoders behind `PcmSource` on the desktop are unmodified copies of these libraries, pinned by commit.

| Library | Source | Commit | Licence |
|---|---|---|---|
| minimp3 (`minimp3.h`, `minimp3_ex.h`) | github.com/lieff/minimp3 | `ea99364f61c14656440e8d77e9c233ccf3124633` | CC0 / public domain (`minimp3/LICENSE`) |
| stb_vorbis (`stb_vorbis.c`) | github.com/nothings/stb | `2c980bb59875b0d32144a71867fbdebb2f77cd20` | public domain or MIT, your choice (see the end of the file) |

`pulseaudio/` is the crate `pulseaudio` 0.3.2 of crates.io, a client of the PulseAudio protocol in Rust that cpal's
`pulseaudio` feature uses, by Colin Marc under the MIT licence (`pulseaudio/LICENSE.md`). The source is
github.com/colinmarc/pulseaudio-rs at the tag `v0.3.2`. Its `src/` is unmodified except for one patch, and its
`Cargo.toml` keeps the dependencies and leaves out the tests, examples and workspace of the crate. The native
`Cargo.toml` puts it in place of the crate of crates.io.

| File | Patch |
|---|---|
| `src/protocol/serde/format_info.rs` | Adds the encodings 7 and 8 of PulseAudio's `pa_encoding_t`, TrueHD and DTS-HD in IEC 61937. A sink that offers one, such as an HDMI output of PipeWire, otherwise fails the reply of the whole list of sinks with "invalid format encoding". |

