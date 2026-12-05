import .wav;
import binary;
import math;
import os;
import std;

namespace splash;

struct Clip {
    sample_rate: i32      = 0,
    channels:    i32      = 0,
    samples:     f32[>..] = [],
}

struct Limits { max_frames: i64 = 2000000 }

const DETAIL_MAX_RIFF_SIZE: i64 = 4294967295;

fn frames(clip: const Clip&) -> i64 {
    if clip.channels < 1 || clip.samples.len % clip.channels != 0 { return 0; }
    return clip.samples.len / clip.channels;
}

fn decode_wav(bytes: const u8[:], limits: Limits = Limits {}) -> Clip, Error {
    var clip = Clip {};
    if limits.max_frames < 0 { return clip, detail_error(ErrorKind.InvalidLimit); }
    var reader, error = open_wav(bytes);
    if !error.ok() { return clip, error; }
    let format_info = reader.info();
    if format_info.frame_count > limits.max_frames { return clip, detail_error(ErrorKind.TooLarge); }

    clip.samples.resize(format_info.frame_count * format_info.channels, 0.0);
    let _, read_error = reader.read_frames(clip.samples);
    if !read_error.ok() {
        clip.samples.clear();
        return clip, read_error;
    }
    clip.sample_rate = format_info.sample_rate;
    clip.channels = format_info.channels;
    return clip, Error {};
}

fn load_wav(path: const u8[:], limits: Limits = Limits {}) -> Clip, Error {
    if limits.max_frames < 0 { return Clip {}, detail_error(ErrorKind.InvalidLimit); }
    var bytes: u8[>..] = [];
    if !read_file(path, bytes) { return Clip {}, detail_error(ErrorKind.FileRead); }
    return decode_wav(bytes, limits);
}

fn detail_valid_samples(samples: const f32[:]) -> bool {
    for sample in samples {
        if !is_finite(sample) || sample < -1.0 || sample > 1.0 { return false; }
    }
    return true;
}

fn encode_wav(clip: const Clip&, limits: Limits = Limits {}) -> u8[>..], Error {
    var out: u8[>..] = [];
    if limits.max_frames < 0 { return out, detail_error(ErrorKind.InvalidLimit); }
    if clip.sample_rate <= 0 || clip.channels < 1 || clip.channels > 2 || clip.samples.len % clip.channels != 0 {
        return out, detail_error(ErrorKind.InvalidClip, -1, "invalid rate, channel count, or frame length");
    }

    let block_align = (clip.channels as i64) * 2;
    let byte_rate = clip.sample_rate * block_align;
    if clip.frames() > limits.max_frames || clip.samples.len > (DETAIL_MAX_RIFF_SIZE - 36) / 2 || byte_rate > DETAIL_MAX_RIFF_SIZE {
        return out, detail_error(ErrorKind.TooLarge);
    }
    if !detail_valid_samples(clip.samples) {
        return out, detail_error(ErrorKind.InvalidClip, -1, "samples must be finite and within [-1, 1]");
    }

    let data_size = clip.samples.len * 2;
    out.append("RIFF");
    binary::write_u32le(out, (36 + data_size) as u32);
    out.append("WAVEfmt ");
    binary::write_u32le(out, 16);
    binary::write_u16le(out, 1);
    binary::write_u16le(out, clip.channels as u16);
    binary::write_u32le(out, clip.sample_rate as u32);
    binary::write_u32le(out, byte_rate as u32);
    binary::write_u16le(out, block_align as u16);
    binary::write_u16le(out, 16);
    out.append("data");
    binary::write_u32le(out, data_size as u32);
    for sample in clip.samples {
        let wide: f64 = sample;
        let pcm = clamp(round(wide * 32768.0), -32768.0, 32767.0) as i16;
        binary::write_i16le(out, pcm);
    }
    return out, Error {};
}

fn save_wav(path: const u8[:], clip: const Clip&, limits: Limits = Limits {}) -> Error {
    let bytes, error = encode_wav(clip, limits);
    if !error.ok() { return error; }
    if !write_file_atomic(path, bytes) { return detail_error(ErrorKind.FileWrite); }
    return Error {};
}
