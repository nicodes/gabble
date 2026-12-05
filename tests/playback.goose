import riffle from "..";
import riffle.playback;
import audio;
import os;

let STEREO = embed_file("fixtures/stereo-pcm16.wav");
let MONO24 = embed_file("fixtures/mono-pcm24.wav");
let EMPTY = embed_file("fixtures/empty.wav");

fn expect_samples(actual: const f32[:], expected: const f32[:]) { assert(actual == expected); }

fn offline_stereo(sound: audio::Sound) {
    var output: f32[4] = [0.0; 4];
    let first = audio::play(sound, 0.5);
    let second = audio::play(sound, 0.5);
    assert(first.id != 0 && second.id != 0 && first.id != second.id);
    assert(audio::render(output));
    expect_samples(output, [-1.0, 0.0, 0.999969482421875, -0.5]);

    let looping = audio::play(sound, 1.0, 0.0, 1.0, true);
    assert(audio::playing(looping));
    assert(audio::release_sound(sound));
    assert(!audio::playing(looping));
    assert(audio::render(output));
    expect_samples(output, [0.0, 0.0, 0.0, 0.0]);
}

fn playback_errors() {
    let sound, error = riffle::decode_sound(STEREO);
    assert(sound.id == 0 && error.kind == riffle::ErrorKind.Playback && error.detail.len > 0);
    let captured = str(error);
    let _, empty = riffle::decode_sound(EMPTY);
    assert(empty.kind == riffle::ErrorKind.Playback && empty.detail[..] == "clip has no frames");
    let _, malformed = riffle::decode_sound(STEREO[..20]);
    assert(malformed.kind == riffle::ErrorKind.Truncated && malformed.byte_offset == 20);

    var unsupported_rate: u8[>..] = [];
    unsupported_rate.append(STEREO);
    let sample_rate: u8[4] = [160, 15, 0, 0]; // 4000 Hz.
    let byte_rate:   u8[4] = [128, 62, 0, 0]; // 4000 * 4 bytes per frame.
    unsupported_rate[24..28].move_from(sample_rate[..]);
    unsupported_rate[28..32].move_from(byte_rate[..]);
    let _, rate = riffle::decode_sound(unsupported_rate);
    assert(rate.kind == riffle::ErrorKind.Playback && rate.detail[..] == "sample rate must be 8000..192000 Hz");

    assert(audio::open_offline());
    let empty_buffer: f32[0] = [];
    assert(audio::create_sound(empty_buffer).id == 0);
    assert(audio::error() != error.detail[..]);
    assert(str(error) == captured);
    audio::close();
}

fn main() {
    playback_errors();
    assert(audio::open_offline(44100));
    let sound, error = riffle::decode_sound(STEREO);
    assert(error.ok() && sound.id != 0);
    offline_stereo(sound);

    let arguments = args();
    if arguments.len == 2 {
        let disk, file_error = riffle::load_sound(arguments[1]);
        assert(file_error.ok() && disk.id != 0);
        offline_stereo(disk);
    }
    audio::close();

    assert(audio::open_offline(48000));
    let mono, mono_error = riffle::decode_sound(MONO24);
    assert(mono_error.ok() && mono.id != 0 && mono.id != sound.id);
    assert(audio::play(mono).id != 0);
    var output: f32[4] = [0.0; 4];
    assert(audio::render(output));
    expect_samples(output, [-1.0, -1.0, -0.9999998807907104, -0.9999998807907104]);
    assert(audio::release_sound(mono));
    audio::close();
    print("Goose audio checks passed");
}
