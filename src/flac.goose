import .bits;
import .errors;
import .format;
import binary;
import std;

namespace splash;

struct DetailFlacReader {
    metadata:       AudioInfo = AudioInfo {},
    min_block:      i32       = 0,
    max_block:      i32       = 0,
    offset:         i64       = 0,
    frame_number:   i64       = 0,
    decoded_frames: i64       = 0,
    strategy:       i64       = -1,
    block_frames:   i64       = 0,
    position:       i64       = 0,
    samples:        i64[>..]  = [],
}

// Native FLAC metadata and audio frames follow RFC 9639 sections 8 and 9.
fn detail_open_flac(bytes: const u8[:], reader: DetailFlacReader&) -> Error {
    if bytes.len < 8 { return detail_error(ErrorKind.Truncated, bytes.len); }
    if bytes[..4] != "fLaC" { return detail_error(ErrorKind.InvalidFlac, 0); }
    var offset = 4;
    while true {
        if bytes.len - offset < 4 { return detail_error(ErrorKind.Truncated, bytes.len); }
        let tag = bytes[offset];
        let kind = tag & 127;
        let size = ((bytes[offset + 1] as i64) << 16) | ((bytes[offset + 2] as i64) << 8) | bytes[offset + 3];
        let body = offset + 4;
        if bytes.len - body < size { return detail_error(ErrorKind.Truncated, bytes.len); }
        if kind == 127 || ((offset == 4) != (kind == 0)) { return detail_error(ErrorKind.InvalidFlac, offset, "STREAMINFO order or metadata type"); }
        if kind == 0 {
            if size != 34 { return detail_error(ErrorKind.InvalidFlac, offset, "STREAMINFO size"); }
            let min_block, _ = binary::read_u16be(bytes, body);
            let max_block, _ = binary::read_u16be(bytes, body + 2);
            if min_block < 16 || min_block > max_block { return detail_error(ErrorKind.InvalidFlac, body, "block size range"); }
            var fields = DetailBitReader { bytes, body + 10, .. };
            let rate = detail_bits(fields, 20) as i32;
            let channels = (detail_bits(fields, 3) + 1) as i32;
            let depth = (detail_bits(fields, 5) + 1) as i32;
            let frames = detail_bits(fields, 36);
            if rate == 0 || depth < 4 { return detail_error(ErrorKind.InvalidFlac, body + 10, "sample rate or bit depth"); }
            reader.metadata = AudioInfo { AudioFormat.Flac, rate, channels, depth, if frames == 0 { -1 } else { frames } };
            reader.min_block = min_block;
            reader.max_block = max_block;
        }
        offset = body + size;
        if (tag & 128) != 0 { break; }
    }
    reader.offset = offset;
    return Error {};
}

fn detail_flac_crc(bytes: const u8[:], width: i32, polynomial: i32) -> i32 {
    var crc: i32 = 0;
    let high: i32 = 1 << (width - 1);
    let mask: i32 = (1 << width) - 1;
    for byte in bytes {
        crc ^= (byte as i32) << (width - 8);
        for _ in 8 {
            let feedback = if (crc & high) != 0 { polynomial } else { 0 };
            crc = ((crc << 1) ^ feedback) & mask;
        }
    }
    return crc;
}

fn detail_flac_number(bits: DetailBitReader&) -> i64 {
    let first = detail_bits(bits, 8);
    if first < 128 { return first; }
    var width = 0;
    var mask: i64 = 128;
    while (first & mask) != 0 { width += 1; mask >>= 1; }
    if width < 2 || width > 7 { return -1; }
    var value = first & (mask - 1);
    for _ in width - 1 {
        let next = detail_bits(bits, 8);
        if (next & 192) != 128 { return -1; }
        value = (value << 6) | (next & 63);
    }
    let minimum = (1 as i64) << (if width == 2 { 7 } else { 5 * width - 4 });
    return if value >= minimum { value } else { -1 };
}

struct DetailFlacHeader {
    strategy:   i64 = 0,
    number:     i64 = 0,
    frames:     i64 = 0,
    assignment: i64 = 0,
}

fn detail_flac_header(bits: DetailBitReader&, metadata: AudioInfo) -> DetailFlacHeader, Error {
    let start = bits.byte;
    let sync = detail_bits(bits, 15);
    let strategy = detail_bits(bits, 1);
    let block_code = detail_bits(bits, 4);
    let rate_code = detail_bits(bits, 4);
    let assignment = detail_bits(bits, 4);
    let depth_code = detail_bits(bits, 3);
    let reserved = detail_bits(bits, 1);
    let number = detail_flac_number(bits);
    let frames = match block_code {
        0 => 0,
        1 => 192,
        6 => detail_bits(bits, 8) + 1,
        7 => detail_bits(bits, 16) + 1,
        _ => if block_code <= 5 { 144 << block_code } else { 1 << block_code },
    };
    let rates: i32[12] = [metadata.sample_rate, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000];
    let rate = match rate_code {
        12 => detail_bits(bits, 8) * 1000,
        13 => detail_bits(bits, 16),
        14 => detail_bits(bits, 16) * 10,
        15 => 0,
        _ => rates[rate_code] as i64,
    };
    let crc_offset = bits.byte;
    let crc = detail_bits(bits, 8);
    if bits.ended { return DetailFlacHeader {}, detail_error(ErrorKind.Truncated, bits.byte); }
    let channels = if assignment <= 7 { assignment + 1 } else { 2 };
    let depths: i32[8] = [metadata.bits_per_sample, 8, 12, 0, 16, 20, 24, 32];
    if sync != 32764 || frames == 0 || number < 0 || reserved != 0 || assignment > 10 ||
        channels != metadata.channels || rate != metadata.sample_rate || depths[depth_code] != metadata.bits_per_sample {
        return DetailFlacHeader {}, detail_error(ErrorKind.InvalidFlac, start, "frame header");
    }
    if crc != detail_flac_crc(bits.bytes[start..crc_offset], 8, 7) {
        return DetailFlacHeader {}, detail_error(ErrorKind.InvalidFlac, crc_offset, "frame header checksum");
    }
    return DetailFlacHeader { strategy, number, frames, assignment }, Error {};
}

fn detail_flac_residual(bits: DetailBitReader&, samples: i64[:], order: i32) -> bool {
    let method = detail_bits(bits, 2);
    let partitions = (1 as i64) << detail_bits(bits, 4);
    let size = samples.len / partitions;
    if method > 1 || samples.len % partitions != 0 || size <= order { return false; }
    let parameter_bits = (4 + method) as i32;
    let escape = (1 << parameter_bits) - 1;
    var written: i64 = order;
    for partition in partitions {
        let parameter = detail_bits(bits, parameter_bits) as i32;
        let end = (partition + 1) * size;
        if parameter == escape {
            let width = detail_bits(bits, 5) as i32;
            while written < end {
                samples[written] = detail_signed_bits(bits, width);
                written += 1;
            }
        } else {
            while written < end {
                let high = detail_unary(bits, 4294967294 >> parameter);
                if high < 0 { return false; }
                let folded = (high << parameter) | detail_bits(bits, parameter);
                if folded > 4294967294 { return false; }
                samples[written] = (folded >> 1) ^ -(folded & 1);
                written += 1;
            }
        }
        if bits.ended { return false; }
    }
    return true;
}

fn detail_flac_predict(bits: DetailBitReader&, samples: i64[:], kind: i32, width: i32) -> bool {
    let fixed = kind < 32;
    let order = if fixed { kind - 8 } else { kind - 31 };
    if order >= samples.len { return false; }
    for i in order { samples[i] = detail_signed_bits(bits, width); }
    var coefficients: i64[32] = [0; 32];
    var shift:        i32     = 0;
    if fixed {
        let fixed_coefficients: i64[4][5] = [
            [0, 0, 0, 0], [1, 0, 0, 0], [2, -1, 0, 0], [3, -3, 1, 0], [4, -6, 4, -1],
        ];
        coefficients[..order].move_from(fixed_coefficients[order][..order]);
    } else {
        let precision = (detail_bits(bits, 4) + 1) as i32;
        shift = detail_signed_bits(bits, 5) as i32;
        if precision == 16 || shift < 0 { return false; }
        for i in order { coefficients[i] = detail_signed_bits(bits, precision); }
    }
    if !detail_flac_residual(bits, samples, order) { return false; }
    let bound = (1 as i64) << (width - 1);
    for i in (order as i64)..samples.len {
        var sum: i64 = 0;
        for j in order { sum += coefficients[j] * samples[i - 1 - j]; }
        let value = samples[i] + (sum >> shift);
        if value < -bound || value >= bound { return false; }
        samples[i] = value;
    }
    return true;
}

fn detail_flac_subframe(bits: DetailBitReader&, samples: i64[:], depth: i32) -> bool {
    if detail_bits(bits, 1) != 0 { return false; }
    let kind = detail_bits(bits, 6) as i32;
    var wasted: i64 = 0;
    if detail_bits(bits, 1) != 0 {
        let zeros = detail_unary(bits, depth - 2);
        if zeros < 0 { return false; }
        wasted = zeros + 1;
    }
    if wasted < 0 || wasted >= depth || bits.ended { return false; }
    let width = depth - (wasted as i32);
    if kind == 0 {
        let value = detail_signed_bits(bits, width);
        for i in samples.len { samples[i] = value; }
    } else if kind == 1 {
        for i in samples.len { samples[i] = detail_signed_bits(bits, width); }
    } else if (kind >= 8 && kind <= 12) || kind >= 32 {
        if !detail_flac_predict(bits, samples, kind, width) { return false; }
    } else {
        return false;
    }
    if wasted > 0 {
        for i in samples.len { samples[i] *= (1 as i64) << wasted; }
    }
    return !bits.ended;
}

fn detail_flac_stereo(samples: i64[:], frames: i64, assignment: i64, depth: i32) -> bool {
    let bound = (1 as i64) << (depth - 1);
    for i in frames {
        let a = samples[i];
        let b = samples[i + frames];
        var left = a;
        var right = b;
        if assignment == 8 { right = a - b; }
        else if assignment == 9 { left = a + b; }
        else { left = a + ((b + (b & 1)) >> 1); right = a - (b >> 1); }
        if left < -bound || left >= bound || right < -bound || right >= bound { return false; }
        samples[i] = left;
        samples[i + frames] = right;
    }
    return true;
}

fn detail_flac_frame(bytes: const u8[:], reader: DetailFlacReader&) -> Error {
    var bits = DetailBitReader { bytes, reader.offset, .. };
    let header, error = detail_flac_header(bits, reader.metadata);
    if !error.ok() { return error; }
    let start = reader.offset;
    let frames = header.frames;
    let expected_number = if header.strategy == 0 { reader.frame_number } else { reader.decoded_frames };
    let total = reader.metadata.frame_count;
    if frames > reader.max_block || header.number != expected_number ||
        (reader.strategy >= 0 && header.strategy != reader.strategy) || (total >= 0 && frames > total - reader.decoded_frames) {
        return detail_error(ErrorKind.InvalidFlac, start, "block length or sequence");
    }
    let channels = reader.metadata.channels;
    let depth = reader.metadata.bits_per_sample;
    while reader.samples.len < frames * channels { reader.samples.push(0); }
    for c in channels {
        let side = (c == 1 && (header.assignment == 8 || header.assignment == 10)) || (c == 0 && header.assignment == 9);
        let channel_depth = if side { depth + 1 } else { depth };
        if !detail_flac_subframe(bits, reader.samples[c * frames..(c + 1) * frames], channel_depth) {
            return if bits.ended { detail_error(ErrorKind.Truncated, bits.byte) } else { detail_error(ErrorKind.InvalidFlac, bits.byte, "subframe") };
        }
    }
    if bits.bit != 0 && detail_bits(bits, 8 - bits.bit) != 0 { return detail_error(ErrorKind.InvalidFlac, bits.byte - 1, "frame padding"); }
    let crc_offset = bits.byte;
    let crc = detail_bits(bits, 16);
    if bits.ended { return detail_error(ErrorKind.Truncated, bits.byte); }
    if crc != detail_flac_crc(bits.bytes[start..crc_offset], 16, 32773) {
        return detail_error(ErrorKind.InvalidFlac, crc_offset, "frame checksum");
    }
    if (frames < reader.min_block || (header.strategy == 0 && frames != reader.max_block)) && bits.byte < bits.bytes.len {
        return detail_error(ErrorKind.InvalidFlac, start, "short block before end of stream");
    }
    if header.assignment > 7 && !detail_flac_stereo(reader.samples, frames, header.assignment, depth) {
        return detail_error(ErrorKind.InvalidFlac, start, "stereo sample range");
    }
    reader.strategy = header.strategy;
    reader.offset = bits.byte;
    reader.frame_number += 1;
    reader.decoded_frames += frames;
    reader.block_frames = frames;
    reader.position = 0;
    return Error {};
}

fn detail_read_flac(bytes: const u8[:], reader: DetailFlacReader&, out: f32[:]) -> i64, Error {
    let channels = reader.metadata.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidFlac); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let scale = ((1 as i64) << (reader.metadata.bits_per_sample - 1)) as f64;
    let capacity = out.len / channels;
    var written: i64 = 0;
    while written < capacity {
        if reader.position == reader.block_frames {
            if reader.offset == bytes.len {
                if reader.metadata.frame_count > reader.decoded_frames {
                    return written, detail_error(ErrorKind.Truncated, reader.offset, "missing audio frames");
                }
                break;
            }
            let error = detail_flac_frame(bytes, reader);
            if !error.ok() { return written, error; }
        }
        let count = min(capacity - written, reader.block_frames - reader.position);
        for f in count {
            for c in channels {
                let sample = reader.samples[c * reader.block_frames + reader.position + f] as f64;
                out[(written + f) * channels + c] = (sample / scale) as f32;
            }
        }
        reader.position += count;
        written += count;
    }
    return written, Error {};
}
