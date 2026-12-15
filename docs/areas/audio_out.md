# prismarine_audio_out

The package plays audio on the desktop. It decodes MP3 and Ogg Vorbis files outside the Dart heap, keeps decoded files
in a cache that every isolate shares, streams long files and pushes PCM into the output device. Its native
library is a Rust crate in `native/`, which the build hook builds through `prismarine_cargo`. The vendored C decoders
minimp3 and stb_vorbis are in `third_party/`, unmodified.

## Decoding

`decodeAudioFile` decodes a whole `.mp3` or `.ogg` file into a `MemoryPcmSource` and throws a `FormatException` for a
missing or broken file. `AsyncPcmSource` decodes a whole file on a native worker thread and reads silence until it is
ready. `StreamingPcmSource` decodes an Ogg Vorbis file as it plays. Opening it decodes the first half second, and a
feeder thread keeps decoded frames ahead of each reader. Frames that the feeder has not reached read as silence and are
counted.

Every read of a sound goes through one table of the process. `mapSoundRange` maps a path to a range of bytes of
another file, such as a stored entry of a zip archive, and the decoders, the cache, the streams and the native engine
then read that range for the path. A path that is not mapped is read as a file. Paths compare without case.
`soundExists` looks a path up in the same way.

The decoded bits are the same on macOS, Linux and Windows, on arm64 and x86-64. The C code compiles without fused
multiply-adds, and stb_vorbis takes `sin`, `cos`, `exp`, `log` and `pow` from the Rust `libm` crate in place of the
maths of the platform. The checksum test of the crate holds the bits of two synthetic files.

## The decoded-audio cache

`PcmCache` is one cache for the whole process, keyed by the path that you pass. One isolate asks for a file ahead of
its use with `PcmCache.want`, and another plays it with `CachedPcmSource.acquire`, which holds the entry while the
source lives. Decodes run on two threads below the priority of the frame. `PcmCache.sceneChanged` starts a new
generation. An entry that nobody holds is dropped two generations after it was last wanted, and the oldest entries
that nobody holds are dropped while the cache is over its budget. The default budget is 512 MB, and
`PcmCache.budgetFromEnvironment` reads another one from `PRISMARINE_PCM_BUDGET` in MB.

## Output

`PcmPushStream` opens the chosen output device through cpal and drains a ring of two seconds of 48 kHz stereo float32
in the callback of the device. Any isolate reaches a stream by its address. Its clock is the frames of the mix that the
device has taken. A paused stream takes nothing, a muted one plays silence and a ring that runs dry plays silence until
50 ms are queued again. The output fades in and out over 10 ms.

The output plays through Core Audio on macOS and WASAPI on Windows. On Linux it plays through the PulseAudio protocol,
which PipeWire's pulse server also speaks, with the pure Rust client of cpal's `pulseaudio` feature. Linux falls back to
ALSA when no PulseAudio server answers within 2 s. The client finds the server's socket only through `PULSE_SERVER`,
`PULSE_RUNTIME_PATH` or `XDG_RUNTIME_DIR`. A server outside these paths counts as no server. ALSA then offers its
default device alone. A list of every ALSA device would open each one and load its plugins, such as JACK and OSS.
libjack takes three thread-local storage keys on each load and does not give them back, and a process that runs out of
its 1,024 keys aborts when a new Rust thread starts. One host serves the whole process. An open that fails on Linux
connects to the server again and tries once more.

`AudioDevices.list` gives each output device with its id, its name, its name without the adapter that Windows adds,
whether it is the system default, its default format and the layouts that it opens. Under PulseAudio the devices are
the sinks with their own descriptions, such as "Built-in Audio Analog Stereo", and the list opens no device. Under the
ALSA fallback it reads the format of the default device once. `AudioDevices.choose` sets the device by its id, or the
system default without one, and the layout as 2, 6 or 8 channels, or 0 for the layout of the device. The choice holds
for every output of the process, and a running output fades out and opens again on a change. `AudioDevices.opened`
gives the device that an output opened last, with its format and the error of an open that failed. Its `foreign` is
true when the chosen id belongs to another audio system, such as an ALSA id that an earlier version saved where
PulseAudio now plays. The system default then plays.

A device opens at the rate and in the sample format of its default config. A PulseAudio sink opens at 48 kHz float32
in place of its own format, and the server converts it. The channels are those of the chosen
layout where the device opens them, else those of its default config. WASAPI in shared mode opens any channel count
and converts it. The mix reaches a 48 kHz stereo float32 device bit for bit. For any other device the FFT resampler of
`rubato` converts the rate, and the two sides go to the front left and right channels while the other channels stay
silent. A mono device gets the mean of both sides. Integer formats are clipped to the full scale.

`AudioDevices.upmix` also feeds the centre and the surrounds of a 5.1 or 7.1 output, as the passive decoder of Dolby
Surround does. The centre gets the sum of both sides 3 dB down, each surround pair gets their difference 3 dB down,
delayed by 15 ms and low-passed at 7 kHz, and the right surround is the negated left one. The fronts are not changed
and the LFE stays silent. The channels follow the order of WAVEFORMATEXTENSIBLE, FL FR FC LFE BL BR SL SR. The upmix is
off by default.

A thread of each output checks four times a second for a new choice, a lost device and, while the output plays the
system default, a new default. It then opens the output again. A chosen device that is not there plays the system
default until it is back.

A PulseAudio stream names its sink by the sink's index. PipeWire's pulse server sets that index as the stream's
`target.object`. The chosen sink plays from the first stream. A new choice moves the sound at once. When the sink goes
away, the server moves the stream to the default sink. A sink of the same name that comes back gets a new index. The
server keeps the stream on the default sink then. A name that two sinks share, such as a test sink left from an earlier
run, opens the older one. The thread of the output reads the index of its sink by name once a second, through a
PulseAudio connection of its own. A sink that is gone opens the system default as a missing device. A new index opens
the sink again.

The `device_probe` example lists the devices, then opens the output in each layout and on each device id that you
pass, and prints what opened. The `device_churn` example lists the devices and opens the output many times and prints
the free thread-local storage keys and the threads of the process before and after. The `device_switch` example plays
a quiet tone through a list of device ids. The first id holds before the output opens, each later one is a switch and
an empty id is the system default.

`RenderIsolate` runs an `IsolateRenderer` on its own isolate. You pass a function that makes the renderer there. With a
stream, the isolate keeps the ring filled a given lead ahead of the device, and pauses of the main isolate do not
starve it. Without one, the isolate renders the blocks that you ask for with `render`. Other messages that you send go
to the renderer.

## The native engine

The crate holds the native render of the audio engine of [prismarine_audio](audio.md) in `native/src/mix/`, a module
for each Dart file that it mirrors. `NativeAudioEngine.fromBlob` makes an engine from the bytes of `projectBlob`, with
the directory of the slot sounds and the `AudioRules`. In lockstep `render` renders on the calling thread and every
sample is decoded before its start is posted. In real time `startDevice` renders in the callback of the output device,
outside the Dart heap.

`NativeMixerPort` posts commands from any isolate. A poster builds the instance of a start with its strips, effects,
sound slots and nested pools and pushes the command into a lock-free queue. The render applies commands at their
frames and lets go of finished instances through the collector of `basedrop`. The render does not allocate or free,
and debug builds abort on an allocation inside it. A post does not allocate either. The limits are 256 instances, 64
mix states, 64 sounds per instance and 2 instances per nested instrument and a full pool refuses with a problem.

The maths of the engine come from the `libm` crate in `mix/dmath.rs`, mirrored bit for bit by `libm.dart` of
`prismarine_math` and the two change together. The render gives the same bits as the Dart render on macOS, Linux and
Windows, arm64 and x86-64. The `parity` example replays a session that `package:prismarine_audio/testing.dart` wrote
and compares the bits. A session with silent aside starts is replayed a second time without them and must give the
same bits.

| Variable | Effect |
|---|---|
| `PRISMARINE_STREAM_HOLD` | `off` reads silence until the stream feeder reaches a start in place of holding the start. |
| `PRISMARINE_AUDIO_TAP` | A file that gets every sample of the mix as raw float32 stereo at 48 kHz, before the conversion to the format of the device. |
| `PRISMARINE_MIX_DEBUG` | Set, the reader of the model logs its counts. |

## Native code of an app

An app whose own Rust crate uses the cache, streams or device of `native/` needs both in one library. Otherwise each
library would have its own cache. The crate depends on the crate in `native/`, and the root pubspec of the app sets
two user defines.

```yaml
hooks:
  user_defines:
    prismarine_audio_out:
      crate: native/mixer
      library: mixer
```

The hook then builds that crate in place of `native/`. The library exports the C functions of both crates, and the
bindings of the app use the asset `package:prismarine_audio_out/src/native.dart`.

| Variable | Effect |
|---|---|
| `PRISMARINE_PCM_BUDGET` | The budget of the cache in MB, read by `PcmCache.budgetFromEnvironment`. |
| `PRISMARINE_FEEDER_QOS` | `off` keeps the stream feeder at the priority it was made with, for A/B runs. |

Each variable also reads its `MCSM_` form when the `PRISMARINE_` form is not set.

## Checks

- `dart test` in `packages/prismarine_audio_out` decodes the synthetic files and runs the cache, a stream and a
  render isolate.
- `cargo test` in `packages/prismarine_audio_out/native` checks the decoded bits, the cache, the ring, the thread roles
  of each OS, the DSPs of the engine, the choice of a device's format, the resampler, the channel map and the upmix.
- `cargo run --release --example device_probe -- [--silent] [<device id> …]` opens the real devices.
- `cargo run --release --example device_churn -- [<lists> [<opens>]]` checks that lists and opens leak no
  thread-local storage keys and no threads.
- `cargo run --release --example device_switch -- <seconds> <id> [<id> …]` plays through a list of choices. On Linux
  `pw-dump` shows the sink of the stream in each step.
- `cargo run --release --example parity -- <dir>` replays a parity session of the engine.
- `cargo +nightly miri test` in the same directory runs the unit tests that call no C.
- `cargo clippy --all-targets` denies an undocumented `unsafe` block and the maths of the platform.

## Open items

- The callback of a PulseAudio stream runs on the reactor thread of the PulseAudio client at normal priority. Under ALSA
  cpal raises the thread of the device to real-time priority.
- The requests of the PulseAudio client have no time limit. A server that stops answering without closing its socket
  blocks the watcher of a device and the drop of the device.
- PulseAudio output is checked on PipeWire's pulse server only, not on PulseAudio itself. Its device choice is checked
  with the `device_switch` example and a release build of a player on null sinks: the chosen sink from the first stream,
  each switch, the system default and a change of it, a sink that goes away and comes back and a sink name that two
  sinks share. A move of the stream in a mixer, such as GNOME's sound settings, is not checked. The watcher leaves such
  a stream where it is while the chosen sink keeps its index.
