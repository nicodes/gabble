import splash from "..";
import splash.playback;
import audio;

let FLAC = embed_file("fixtures/reference-pcm24.flac");
let WAV = embed_file("fixtures/stereo-pcm16.wav");
let MP3 = embed_file("fixtures/reference-cue.mp3");
let VORBIS = embed_file("fixtures/reference-cue.ogg");
let AAC = embed_file("fixtures/reference-cue.m4a");
let OPUS = embed_file("fixtures/reference-cue.opus");
let CUE = embed_file("../examples/cue.wav");

fn expected(frame: i64, channel: i64) -> f32 {
    let left = 67000 - frame * 4099 % 140000;
    return ((left - channel * (frame % 7) * 15) / 8388608.0) as f32;
}

fn check_reader() {
    let wav, wav_error = splash::inspect_audio(WAV);
    assert(wav_error.ok() && wav.format == splash::AudioFormat.Wav && wav.bits_per_sample == 16);

    var reader, error = splash::open_audio(FLAC);
    assert(error.ok());
    let metadata = reader.info();
    assert(metadata.format == splash::AudioFormat.Flac && metadata.frame_count == 1153);
    assert(metadata.sample_rate == 48000 && metadata.channels == 2 && metadata.bits_per_sample == 24);
    var samples: f32[74] = [0.0; 74];
    let _, shape_error = reader.read_frames(samples[..73]);
    assert(shape_error.kind == splash::ErrorKind.InvalidBuffer);
    var frame: i64 = 0;
    while true {
        let read, read_error = reader.read_frames(samples);
        assert(read_error.ok());
        if read == 0 { break; }
        for i in read {
            assert(samples[i * 2] == expected(frame + i, 0));
            assert(samples[i * 2 + 1] == expected(frame + i, 1));
        }
        frame += read;
    }
    assert(frame == metadata.frame_count);
}

fn check_limits() {
    let _, known = splash::decode_audio(FLAC, splash::Limits { max_frames: 1152 });
    assert(known.kind == splash::ErrorKind.TooLarge);
    var unknown: u8[>..] = [];
    unknown.append(FLAC);
    unknown[21] &= 240;
    for i in 22..26 { unknown[i] = 0; }
    let metadata, inspected = splash::inspect_audio(unknown);
    assert(inspected.ok() && metadata.frame_count == -1);
    let _, limit_error = splash::decode_audio(unknown, splash::Limits { max_frames: 1152 });
    assert(limit_error.kind == splash::ErrorKind.TooLarge);
    let exact, exact_error = splash::decode_audio(unknown, splash::Limits { max_frames: 1153 });
    assert(exact_error.ok() && exact.frames() == 1153);
    let _, truncated = splash::decode_audio(FLAC[..FLAC.len - 1]);
    assert(truncated.kind == splash::ErrorKind.Truncated);
    unknown[unknown.len - 1] ^= 1;
    let rejected, crc_error = splash::decode_audio(unknown);
    assert(crc_error.kind == splash::ErrorKind.InvalidFlac && rejected.samples.len == 0);
    let _, unrecognized = splash::inspect_audio("unsupported");
    assert(unrecognized.kind == splash::ErrorKind.UnknownFormat);
}

fn check_export() {
    let original, loaded = splash::decode_audio(FLAC);
    assert(loaded.ok());
    let bytes, encoded = splash::encode_audio(original, splash::AudioFormat.Flac);
    assert(encoded.ok());
    let clip, decoded = splash::decode_audio(bytes);
    assert(decoded.ok() && clip.sample_rate == original.sample_rate && clip.channels == original.channels);
    assert(clip.samples[..] == original.samples[..]);

    let wav_bytes, wav_encoded = splash::encode_audio(original, splash::AudioFormat.Wav);
    assert(wav_encoded.ok());
    let wav, wav_decoded = splash::decode_audio(wav_bytes);
    assert(wav_decoded.ok() && wav.frames() == original.frames());
}

fn check_playback() {
    assert(audio::open_offline(48000));
    defer audio::close();
    let sound, error = splash::decode_sound(FLAC);
    assert(error.ok() && sound.id != 0);
    defer audio::release_sound(sound);
    assert(audio::play(sound).id != 0);
    var output: f32[4] = [0.0; 4];
    assert(audio::render(output));
    assert(output[..] == [expected(0, 0), expected(0, 1), expected(1, 0), expected(1, 1)]);
}

fn check_lossy(bytes: const u8[:], format: splash::AudioFormat, exact_header: bool) {
    let reference, wav_error = splash::decode_audio(CUE);
    assert(wav_error.ok());
    let cue, decode_error = splash::decode_audio(bytes);
    assert(decode_error.ok() && cue.channels == 1 && cue.sample_rate == 48000);
    assert(cue.frames() == reference.frames());
    var error: f64 = 0.0;
    var power: f64 = 0.0;
    for i in cue.samples.len {
        let sample: f64 = reference.samples[i];
        let delta = cue.samples[i] - sample;
        error += delta * delta;
        power += sample * sample;
    }
    assert(error / power < 0.01);
    let metadata, inspected = splash::inspect_audio(bytes);
    assert(inspected.ok() && metadata.format == format);
    assert(metadata.frame_count == (if exact_header { 7200 } else { -1 }));
    var reader, opened = splash::open_audio(bytes);
    assert(opened.ok());
    var buffer: f32[127] = [0.0; 127];
    var offset: i64      = 0;
    while true {
        let count, read_error = reader.read_frames(buffer);
        assert(read_error.ok());
        if count == 0 { break; }
        assert(buffer[..count] == cue.samples[offset..offset + count]);
        offset += count;
    }
    assert(offset == cue.frames());
    let _, limited = splash::decode_audio(bytes, splash::Limits { max_frames: 7199 });
    assert(limited.kind == splash::ErrorKind.TooLarge);
    let _, partial = splash::decode_audio(bytes[..bytes.len - 200]);
    assert(partial.kind == splash::ErrorKind.Truncated);
}

fn main() {
    check_reader();
    check_limits();
    check_export();
    check_playback();
    check_lossy(MP3, splash::AudioFormat.Mp3, true);
    check_lossy(VORBIS, splash::AudioFormat.Vorbis, false);
    check_lossy(AAC, splash::AudioFormat.Aac, true);
    check_lossy(OPUS, splash::AudioFormat.Opus, false);
    print("Splash audio format checks passed");
}
