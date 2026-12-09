import .errors;
import binary;
import std;

namespace gabble;

enum WavEncoding { Pcm16, Pcm24 }

struct WavInfo {
    sample_rate: i32         = 0,
    channels:    i32         = 0,
    encoding:    WavEncoding = WavEncoding.Pcm16,
    frame_count: i64         = 0,
}

struct WavReader {
    detail_data:       const u8[:] = [],
    detail_info:       WavInfo     = WavInfo { .. },
    detail_next_frame: i64         = 0,
}

const DETAIL_PCM_SUBTYPE: u8[16] = [1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113];

fn detail_bytes_per_sample(encoding: WavEncoding) -> i64 {
    return match encoding { Pcm16 => 2, Pcm24 => 3 };
}

fn detail_parse_extensible(body: const u8[:], offset: i64, bits: u16, channels: u16) -> Error {
    let extension_size, has_extension_size = binary::read_u16le(body, 16);
    if !has_extension_size || extension_size < 22 || 18 + (extension_size as i64) > body.len {
        return detail_error(ErrorKind.InvalidWav, offset + 16);
    }
    let valid_bits, _ = binary::read_u16le(body, 18);
    if valid_bits == 0 || valid_bits > bits { return detail_error(ErrorKind.InvalidWav, offset + 18); }
    if body[24..40] != DETAIL_PCM_SUBTYPE[..] { return detail_error(ErrorKind.UnsupportedFormat, offset + 24); }
    if valid_bits != bits { return detail_error(ErrorKind.UnsupportedFormat, offset + 18); }

    let mask, _ = binary::read_u32le(body, 20);
    if mask != 0 && !(channels == 1 && mask == 4) && !(channels == 2 && mask == 3) {
        return detail_error(ErrorKind.UnsupportedFormat, offset + 20);
    }
    return Error {};
}

fn detail_parse_format(body: const u8[:], offset: i64) -> WavInfo, Error {
    var info = WavInfo {};
    if body.len < 16 { return info, detail_error(ErrorKind.InvalidWav, offset - 4); }

    let tag, _ = binary::read_u16le(body, 0);
    let channels, _ = binary::read_u16le(body, 2);
    let rate, _ = binary::read_u32le(body, 4);
    let byte_rate, _ = binary::read_u32le(body, 8);
    let block_align, _ = binary::read_u16le(body, 12);
    let bits, _ = binary::read_u16le(body, 14);

    if tag != 1 && tag != 65534 { return info, detail_error(ErrorKind.UnsupportedFormat, offset); }
    if channels == 0 { return info, detail_error(ErrorKind.InvalidWav, offset + 2); }
    if rate == 0 { return info, detail_error(ErrorKind.InvalidWav, offset + 4); }
    if bits == 0 { return info, detail_error(ErrorKind.InvalidWav, offset + 14); }
    if tag == 65534 {
        let error = detail_parse_extensible(body, offset, bits, channels);
        if !error.ok() { return info, error; }
    }

    if channels > 2 { return info, detail_error(ErrorKind.UnsupportedFormat, offset + 2); }
    if rate > 2147483647 { return info, detail_error(ErrorKind.UnsupportedFormat, offset + 4); }
    if bits != 16 && bits != 24 { return info, detail_error(ErrorKind.UnsupportedFormat, offset + 14); }

    let channel_count: i64 = channels;
    let expected_align = channel_count * bits / 8;
    if block_align != expected_align { return info, detail_error(ErrorKind.InvalidWav, offset + 12); }
    if byte_rate != rate * expected_align { return info, detail_error(ErrorKind.InvalidWav, offset + 8); }

    info.sample_rate = rate as i32;
    info.channels = channels;
    info.encoding = if bits == 16 { WavEncoding.Pcm16 } else { WavEncoding.Pcm24 };
    return info, Error {};
}

fn open_wav(bytes: const u8[:]) -> WavReader, Error {
    let empty = WavReader { detail_data: bytes[..0] };
    if bytes.len < 12 { return empty, detail_error(ErrorKind.Truncated, bytes.len); }
    if bytes[8..12] != "WAVE" { return empty, detail_error(ErrorKind.InvalidWav, 8); }
    if bytes[..4] == "RIFX" || bytes[..4] == "RF64" {
        return empty, detail_error(ErrorKind.UnsupportedFormat, 0);
    }
    if bytes[..4] != "RIFF" { return empty, detail_error(ErrorKind.InvalidWav, 0); }

    let riff_size, _ = binary::read_u32le(bytes, 4);
    if riff_size < 4 { return empty, detail_error(ErrorKind.InvalidWav, 4); }
    let riff_end = 8 + (riff_size as i64);
    if riff_end > bytes.len { return empty, detail_error(ErrorKind.Truncated, bytes.len); }

    var info = WavInfo {};
    var data_offset = -1;
    var data_size = 0;
    var chunk = 12;
    while chunk < riff_end {
        if riff_end - chunk < 8 { return empty, detail_error(ErrorKind.InvalidWav, chunk); }
        let payload = chunk + 8;
        let raw_size, _ = binary::read_u32le(bytes, chunk + 4);
        let size = raw_size as i64;
        let padded_size = size + size % 2;
        if padded_size > riff_end - payload { return empty, detail_error(ErrorKind.InvalidWav, chunk + 4); }

        let id = bytes[chunk..chunk + 4];
        if id == "fmt " {
            if info.channels != 0 { return empty, detail_error(ErrorKind.InvalidWav, chunk); }
            let format_info, error = detail_parse_format(bytes[payload..payload + size], payload);
            if !error.ok() { return empty, error; }
            info = format_info;
        } else if id == "data" {
            if info.channels == 0 || data_offset >= 0 {
                return empty, detail_error(ErrorKind.InvalidWav, chunk);
            }
            data_offset = payload;
            data_size = size;
        }
        chunk = payload + padded_size;
    }

    if data_offset < 0 { return empty, detail_error(ErrorKind.InvalidWav, riff_end); }
    let frame_bytes = detail_bytes_per_sample(info.encoding) * info.channels;
    if data_size % frame_bytes != 0 { return empty, detail_error(ErrorKind.InvalidWav, data_offset - 4); }
    info.frame_count = data_size / frame_bytes;
    return WavReader { detail_data: bytes[data_offset..data_offset + data_size], detail_info: info }, Error {};
}

fn info(reader: const WavReader&) -> WavInfo { return reader.detail_info; }

fn detail_pcm24(data: const u8[:], offset: i64) -> f32 {
    let low:    i32 = data[offset];
    let middle: i32 = data[offset + 1];
    let high:   i32 = data[offset + 2];
    let raw = low | (middle << 8) | (high << 16);
    let sample = if raw >= 8388608 { raw - 16777216 } else { raw };
    return sample / 8388608.0;
}

fn read_frames(reader: WavReader&, out: f32[:]) -> i64, Error {
    let channels = reader.detail_info.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidWav); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }

    let count = min(out.len / channels, reader.detail_info.frame_count - reader.detail_next_frame);
    let data = reader.detail_data;
    let first_sample = reader.detail_next_frame * channels;
    let sample_count = count * channels;
    match reader.detail_info.encoding {
        Pcm16 => {
            let source = data[first_sample * 2..(first_sample + sample_count) * 2];
            let target = out[..sample_count];
            for i in sample_count {
                let sample = source[i * 2] | ((source[i * 2 + 1] as i32) << 8);
                target[i] = ((sample ^ 32768) - 32768) * (1.0 / 32768.0);
            }
        },
        Pcm24 => {
            for i in sample_count { out[i] = detail_pcm24(data, (first_sample + i) * 3); }
        },
    }
    reader.detail_next_frame += count;
    return count, Error {};
}
