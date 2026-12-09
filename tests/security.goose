import gabble from "..";
import binary;

let STEREO = embed_file("fixtures/stereo-pcm16.wav");
let MONO24 = embed_file("fixtures/mono-pcm24.wav");
let EXTENSIBLE = embed_file("fixtures/extensible-pcm24.wav");

fn expect_error(bytes: const u8[:], kind: gabble::ErrorKind, offset: i64) {
    let reader, error = gabble::open_wav(bytes);
    if error.kind != kind || error.byte_offset != offset {
        abort(str("expected ", kind, " at byte ", offset, ", got ", error));
    }
    assert(reader.info().channels == 0);
}

fn copy_bytes(bytes: const u8[:]) -> u8[>..] {
    var copy: u8[>..] = [];
    copy.append(bytes);
    return copy;
}

fn malformed_boundaries() {
    for length in STEREO.len { expect_error(STEREO[..length], gabble::ErrorKind.Truncated, length); }

    var bytes = copy_bytes(STEREO);
    bytes[40] = 10;
    bytes.append([0, 0]);
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 40);
    bytes[40] = 8;
    let clip, trailing = gabble::decode_wav(bytes);
    assert(trailing.ok() && clip.frames() == 2);

    bytes = copy_bytes(MONO24[..MONO24.len - 1]);
    bytes[4]--;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 40);

    bytes = copy_bytes(STEREO);
    bytes.append([0, 0, 0]);
    bytes[4] += 3;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 52);

    bytes = copy_bytes(STEREO);
    bytes[4] = 0;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 4);
    let largest_size: u8[4] = [255; 4];
    bytes[4..8].move_from(largest_size[..]);
    expect_error(bytes, gabble::ErrorKind.Truncated, bytes.len);

    bytes = copy_bytes(STEREO);
    bytes[8] = 'X';
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 8);
    bytes[8] = 'W';
    bytes[0] = 'X';
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 0);
    bytes[..4].move_from("RIFX");
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 0);
    bytes[..4].move_from("RF64");
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 0);
}

fn invalid_chunks() {
    var bytes = copy_bytes(STEREO);
    bytes[12..16].move_from("JUNK");
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 36);
    bytes = copy_bytes(STEREO);
    bytes[36..40].move_from("JUNK");
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 52);
    bytes = copy_bytes(STEREO);
    bytes.append(STEREO[12..36]);
    bytes[4] += 24;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 52);
    bytes = copy_bytes(STEREO);
    bytes.append(STEREO[36..]);
    bytes[4] += 16;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 52);
    bytes = copy_bytes(STEREO);
    bytes[40] = 7;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 40);
}

fn invalid_formats() {
    var bytes = copy_bytes(STEREO);
    bytes[20] = 3;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 20);
    bytes[20] = 1;
    bytes[22] = 0;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 22);
    bytes[22] = 3;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 22);
    bytes[22] = 2;
    let zero_rate: u8[4] = [0; 4];
    bytes[24..28].move_from(zero_rate[..]);
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 24);
    bytes[24..28].move_from(STEREO[24..28]);
    bytes[32] = 0;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 32);
    bytes[32] = 4;
    bytes[28] = 0;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 28);
    bytes[34] = 8;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 34);

    bytes = copy_bytes(EXTENSIBLE);
    bytes[36] = 21;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 36);
    bytes[36] = 23;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 36);
    bytes[36] = 22;
    bytes[38] = 0;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 38);
    bytes[38] = 25;
    expect_error(bytes, gabble::ErrorKind.InvalidWav, 38);
    bytes[38] = 16;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 38);
    bytes[38] = 24;
    bytes[40] = 4;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 40);
    bytes[40] = 3;
    bytes[59] = 0;
    expect_error(bytes, gabble::ErrorKind.UnsupportedFormat, 44);
}

fn frame_limits_and_values() {
    let clip, limit_error = gabble::decode_wav(STEREO, gabble::Limits { max_frames: 1 });
    assert(limit_error.kind == gabble::ErrorKind.TooLarge && clip.samples.len == 0);
    let negative = gabble::Limits { max_frames: -1 };
    let _, negative_error = gabble::decode_wav(STEREO, negative);
    assert(negative_error.kind == gabble::ErrorKind.InvalidLimit);
    let _, path_error = gabble::load_wav("", negative);
    assert(path_error.kind == gabble::ErrorKind.InvalidLimit);
    let _, save_error = gabble::encode_wav(clip, negative);
    assert(save_error.kind == gabble::ErrorKind.InvalidLimit);

    var bad = gabble::Clip { sample_rate: 48000, channels: 2 };
    bad.samples.push(0.0);
    let _, partial = gabble::encode_wav(bad);
    assert(partial.kind == gabble::ErrorKind.InvalidClip && bad.frames() == 0);
    bad.samples.push(1.0);
    let _, over_limit = gabble::encode_wav(bad, gabble::Limits { max_frames: 0 });
    assert(over_limit.kind == gabble::ErrorKind.TooLarge);
    bad.sample_rate = 2147483647;
    let _, oversized_rate = gabble::encode_wav(bad);
    assert(oversized_rate.kind == gabble::ErrorKind.TooLarge);
    bad.sample_rate = 48000;

    let invalid_values: f32[4] = [1.5, -1.5, binary::f32_of_bits(0x7f800000), binary::f32_of_bits(0x7fc00000)];
    for invalid in invalid_values {
        bad.samples[0] = invalid;
        let bytes, error = gabble::encode_wav(bad);
        assert(error.kind == gabble::ErrorKind.InvalidClip && bytes.len == 0);
    }
}

fn vary_header_bytes(source: const u8[:], header_length: i64) {
    var sample: f32[2] = [0.0, 0.0];
    for offset in header_length {
        var bytes = copy_bytes(source);
        for value in 256 {
            bytes[offset] = value as u8;
            var reader, error = gabble::open_wav(bytes);
            if error.ok() {
                let count, read_error = reader.read_frames(sample);
                assert(read_error.ok() && count >= 0 && count <= 2);
            } else {
                assert(error.byte_offset >= 0 && error.byte_offset <= bytes.len);
            }
        }
    }
}

fn main() {
    malformed_boundaries();
    invalid_chunks();
    invalid_formats();
    frame_limits_and_values();
    vary_header_bytes(STEREO, 44);
    vary_header_bytes(EXTENSIBLE, 68);
    print("WAV validation checks passed");
}
