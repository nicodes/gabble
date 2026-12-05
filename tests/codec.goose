import riffle from "..";
import binary;

let STEREO = embed_file("fixtures/stereo-pcm16.wav");
let ANCILLARY = embed_file("fixtures/ancillary-pcm16.wav");
let MONO24 = embed_file("fixtures/mono-pcm24.wav");
let EXTENSIBLE16 = embed_file("fixtures/extensible-pcm16.wav");
let EXTENSIBLE = embed_file("fixtures/extensible-pcm24.wav");
let EMPTY = embed_file("fixtures/empty.wav");

fn expect_samples(actual: const f32[:], expected: const f32[:]) { assert(actual == expected); }
fn expect_bytes(actual: const u8[:], expected: const u8[:]) { assert(actual == expected); }

fn stereo_reader() {
    var reader, error = riffle::open_wav(STEREO);
    assert(error.ok());
    let info = reader.info();
    assert(info.sample_rate == 44100 && info.channels == 2 && info.frame_count == 2);
    assert(info.encoding == riffle::WavEncoding.Pcm16);

    var frame: f32[2] = [7.0, 7.0];
    let count, first = reader.read_frames(frame);
    assert(first.ok() && count == 1);
    expect_samples(frame, [-1.0, 0.0]);

    var wrong_shape: f32[3] = [7.0, 7.0, 7.0];
    let wrong_count, wrong = reader.read_frames(wrong_shape);
    assert(wrong.kind == riffle::ErrorKind.InvalidBuffer && wrong_count == 0);
    expect_samples(wrong_shape, [7.0, 7.0, 7.0]);
    let empty_count, empty = reader.read_frames(frame[..0]);
    assert(empty.ok() && empty_count == 0);

    var tail: f32[4] = [7.0; 4];
    let tail_count, second = reader.read_frames(tail);
    assert(second.ok() && tail_count == 1);
    expect_samples(tail, [0.999969482421875, -0.5, 7.0, 7.0]);
    let eof, end = reader.read_frames(tail);
    assert(end.ok() && eof == 0);
    expect_samples(tail, [0.999969482421875, -0.5, 7.0, 7.0]);
}

fn clip_round_trip() {
    let clip, error = riffle::decode_wav(ANCILLARY);
    assert(error.ok() && clip.sample_rate == 44100 && clip.channels == 2 && clip.frames() == 2);
    expect_samples(clip.samples, [-1.0, 0.0, 0.999969482421875, -0.5]);
    let bytes, encode_error = riffle::encode_wav(clip);
    assert(encode_error.ok());
    expect_bytes(bytes, STEREO);

    var temporary: u8[>..] = [];
    temporary.append(STEREO);
    let independent, independence_error = riffle::decode_wav(temporary);
    assert(independence_error.ok());
    temporary.clear();
    expect_samples(independent.samples, clip.samples);

    let empty, empty_error = riffle::decode_wav(EMPTY, riffle::Limits { max_frames: 0 });
    assert(empty_error.ok() && empty.sample_rate == 44100 && empty.channels == 1 && empty.frames() == 0);
    let empty_bytes, empty_encode_error = riffle::encode_wav(empty, riffle::Limits { max_frames: 0 });
    assert(empty_encode_error.ok());
    expect_bytes(empty_bytes, EMPTY);
}

fn pcm24() {
    let clip, error = riffle::decode_wav(MONO24);
    assert(error.ok() && clip.sample_rate == 48000 && clip.channels == 1 && clip.frames() == 7);
    expect_samples(clip.samples, [-1.0, -0.9999998807907104, -0.00000011920928955078125, 0.0,
        0.00000011920928955078125, 0.9999998807907104, 0.00390625]);

    let reader, reader_error = riffle::open_wav(EXTENSIBLE);
    assert(reader_error.ok());
    let info = reader.info();
    assert(info.sample_rate == 48000 && info.channels == 2 && info.encoding == riffle::WavEncoding.Pcm24);
    let stereo, stereo_error = riffle::decode_wav(EXTENSIBLE);
    assert(stereo_error.ok() && stereo.frames() == 2);
    expect_samples(stereo.samples, [-1.0, 0.9999998807907104, -0.00000011920928955078125, 0.00000011920928955078125]);

    let mono16, mono16_error = riffle::decode_wav(EXTENSIBLE16);
    assert(mono16_error.ok() && mono16.channels == 1 && mono16.frames() == 2);
    expect_samples(mono16.samples, [-1.0, 0.999969482421875]);

    var unspecified_mask: u8[>..] = [];
    unspecified_mask.append(EXTENSIBLE);
    unspecified_mask[40] = 0;
    let unmasked, mask_error = riffle::decode_wav(unspecified_mask);
    assert(mask_error.ok());
    expect_samples(unmasked.samples, stereo.samples);
}

fn quantization() {
    var clip = riffle::Clip { sample_rate: 48000, channels: 1 };
    let tie:   f32 = 0.0000152587890625;
    let below: f32 = binary::f32_of_bits(0x377fffff);
    clip.samples.append([tie, -tie, below, -below, 1.0, -1.0]);
    let bytes, error = riffle::encode_wav(clip);
    assert(error.ok());
    let expected: i16[6] = [1, -1, 0, 0, 32767, -32768];
    for sample, index in expected {
        let actual, valid = binary::read_i16le(bytes, 44 + index * 2);
        assert(valid && actual == sample);
    }

    clip.samples.clear();
    for i in 65536 { clip.samples.push((i - 32768) / 32768.0); }
    let all_bytes, all_error = riffle::encode_wav(clip);
    assert(all_error.ok());
    for i in 65536 {
        let actual, valid = binary::read_i16le(all_bytes, 44 + i * 2);
        assert(valid && actual == i - 32768);
    }
    let decoded, decode_error = riffle::decode_wav(all_bytes);
    assert(decode_error.ok());
    expect_samples(decoded.samples, clip.samples);
}

fn main() {
    stereo_reader();
    clip_round_trip();
    pcm24();
    quantization();
    print("WAV codec checks passed");
}
