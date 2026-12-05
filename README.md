# Splash

Splash reads and writes audio files in Goose. Decode a clip for processing, read frames into a caller-owned buffer, or load a reusable sound into Goose's bundled mixer.

The codec and playback adapter are written entirely in Goose. Playback uses Goose's bundled `audio` module.

[Quickstart and API docs](https://nicodes.github.io/splash/)

## Try the examples

Use [Goose v2026.4](https://github.com/aardappel/goose/releases/tag/v2026.4) or a compatible later compiler.

```sh
goose run examples/inspect.goose -- examples/cue.wav
goose run examples/play.goose -- examples/cue.wav
goose run examples/inspect.goose -- examples/cue.wav copy.wav
```

## Use Splash in an application

Import Splash from your entry file. Goose fetches the tagged version on the first run. In a game that already has Goose's mixer open, load a sound once, play it when needed, and release it when its asset group unloads.

```goose
import splash from "nicodes/splash@v0.1.0";
import splash.playback;
import audio;

fn load_effect(path: const u8[:]) -> audio::Sound, splash::Error {
    return splash::load_sound(path);
}
```

Call `audio::play(sound)` to start a voice and `audio::release_sound(sound)` when the asset unloads. The [playback example](examples/play.goose) shows the full mixer lifecycle. Use `decode_sound(bytes)` for assets already in memory, including bytes from `embed_file`. Call the sound loaders on the main thread with the mixer open.

| Operation | Splash API |
| --- | --- |
| Load an owned clip | `load_wav(path)` or `decode_wav(bytes)` returns `Clip, Error`. |
| Inspect or read frames | `open_wav(bytes)` returns `WavReader, Error`. Use `reader.info()` and `reader.read_frames(out)`. The reader borrows the input bytes. |
| Export PCM16 WAV | `encode_wav(clip)` returns `u8[>..], Error`. `save_wav(path, clip)` writes atomically and returns `Error`. |
| Load for playback | `load_sound(path)` or `decode_sound(bytes)` returns `audio::Sound, Error`. Import `splash.playback` for these calls. |

Check `err.ok()` before using a result. `str(err)` includes a useful byte offset or detail when available. Splash reads mono and stereo PCM16 and PCM24 WAVs, including the corresponding PCM extensible formats. A `Clip` owns interleaved `f32` samples and preserves the source sample rate and channel count. `clip.frames()` and `reader.read_frames(out)` count frames. One stereo frame uses two entries in the sample buffer. The reader receives whole-frame buffers and leaves any unused portion unchanged.

Full-clip operations accept `splash::Limits { max_frames: ... }` and default to 2,000,000 frames. The path loaders read the entire file before applying the frame limit. For large or untrusted input, read into a bounded buffer in the caller and use the byte APIs.

## Read and write audio files

Splash detects the audio format from the input bytes. Use `load_audio` for a file path or `decode_audio` for embedded assets.

| Operation | Splash API |
| --- | --- |
| Inspect audio | `inspect_audio(bytes)` returns `AudioInfo, Error` with the detected format, sample rate, channel count, source bit depth, and frame count. A frame count of `-1` means the length is unknown at open. Lossy codecs report a source bit depth of zero. |
| Read frames | `open_audio(bytes)` returns `AudioReader, Error`. Keep the input bytes alive and call `reader.read_frames(out)` repeatedly with a buffer that holds whole interleaved frames. |
| Decode a clip | `load_audio(path)` or `decode_audio(bytes)` returns an owned `Clip, Error`. |
| Export a clip | `encode_audio(clip, format)` returns `u8[>..], Error`. `save_audio(path, clip, format)` writes atomically. Select `AudioFormat.Wav` or `AudioFormat.Flac`. |

| Format | Coverage |
| --- | --- |
| WAV | Mono and stereo PCM16 and PCM24 input. PCM16 export. |
| FLAC | Native FLAC with 4- through 32-bit samples and one to eight channels. Export writes 24-bit PCM with lossless FLAC compression. |
| MP3 | MPEG-1, MPEG-2, and MPEG-2.5 Layer III at standard bitrates, including Xing/LAME gapless metadata. |
| Ogg Vorbis | Single-stream Vorbis I with floor type 1 and one to eight channels. |
| Ogg Opus | Single-stream mono and stereo CELT packets, decoded at 48 kHz with pre-skip and end trimming. |
| M4A | Mono and stereo AAC-LC with 1,024-sample frames in nonfragmented files. |

The stored float samples can represent source PCM exactly up to 24 bits. Goose playback accepts mono and stereo clips at 8,000 through 192,000 Hz.

## Build and check

Use Mise 2026.11.7 or later to install the pinned development tools. The native example build also uses the platform C toolchain supported by Goose.

```sh
mise run setup
mise run build
mise run test
```

The build verifies native executables in `.artifacts/build`. The tests cover codec and malformed-input cases, offline playback, atomic writes, and independent package consumers. [Third-party notices](THIRD_PARTY_NOTICES.txt)
