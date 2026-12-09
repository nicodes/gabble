import .bits;
import .errors;
import .flac_crc;
import .format;
import binary;
import std;

namespace gabble;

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

// Byte-at-a-time CRC-8 (polynomial 7) and CRC-16 (polynomial 32773) lookup tables.
const DETAIL_FLAC_CRC8: u8[256] = [
    0, 7, 14, 9, 28, 27, 18, 21, 56, 63, 54, 49, 36, 35, 42, 45,
    112, 119, 126, 121, 108, 107, 98, 101, 72, 79, 70, 65, 84, 83, 90, 93,
    224, 231, 238, 233, 252, 251, 242, 245, 216, 223, 214, 209, 196, 195, 202, 205,
    144, 151, 158, 153, 140, 139, 130, 133, 168, 175, 166, 161, 180, 179, 186, 189,
    199, 192, 201, 206, 219, 220, 213, 210, 255, 248, 241, 246, 227, 228, 237, 234,
    183, 176, 185, 190, 171, 172, 165, 162, 143, 136, 129, 134, 147, 148, 157, 154,
    39, 32, 41, 46, 59, 60, 53, 50, 31, 24, 17, 22, 3, 4, 13, 10,
    87, 80, 89, 94, 75, 76, 69, 66, 111, 104, 97, 102, 115, 116, 125, 122,
    137, 142, 135, 128, 149, 146, 155, 156, 177, 182, 191, 184, 173, 170, 163, 164,
    249, 254, 247, 240, 229, 226, 235, 236, 193, 198, 207, 200, 221, 218, 211, 212,
    105, 110, 103, 96, 117, 114, 123, 124, 81, 86, 95, 88, 77, 74, 67, 68,
    25, 30, 23, 16, 5, 2, 11, 12, 33, 38, 47, 40, 61, 58, 51, 52,
    78, 73, 64, 71, 82, 85, 92, 91, 118, 113, 120, 127, 106, 109, 100, 99,
    62, 57, 48, 55, 34, 37, 44, 43, 6, 1, 8, 15, 26, 29, 20, 19,
    174, 169, 160, 167, 178, 181, 188, 187, 150, 145, 152, 159, 138, 141, 132, 131,
    222, 217, 208, 215, 194, 197, 204, 203, 230, 225, 232, 239, 250, 253, 244, 243,
];

const DETAIL_FLAC_CRC16: u16[256] = [
    0, 32773, 32783, 10, 32795, 30, 20, 32785, 32819, 54, 60, 32825, 40, 32813, 32807, 34,
    32867, 102, 108, 32873, 120, 32893, 32887, 114, 80, 32853, 32863, 90, 32843, 78, 68, 32833,
    32963, 198, 204, 32969, 216, 32989, 32983, 210, 240, 33013, 33023, 250, 33003, 238, 228, 32993,
    160, 32933, 32943, 170, 32955, 190, 180, 32945, 32915, 150, 156, 32921, 136, 32909, 32903, 130,
    33155, 390, 396, 33161, 408, 33181, 33175, 402, 432, 33205, 33215, 442, 33195, 430, 420, 33185,
    480, 33253, 33263, 490, 33275, 510, 500, 33265, 33235, 470, 476, 33241, 456, 33229, 33223, 450,
    320, 33093, 33103, 330, 33115, 350, 340, 33105, 33139, 374, 380, 33145, 360, 33133, 33127, 354,
    33059, 294, 300, 33065, 312, 33085, 33079, 306, 272, 33045, 33055, 282, 33035, 270, 260, 33025,
    33539, 774, 780, 33545, 792, 33565, 33559, 786, 816, 33589, 33599, 826, 33579, 814, 804, 33569,
    864, 33637, 33647, 874, 33659, 894, 884, 33649, 33619, 854, 860, 33625, 840, 33613, 33607, 834,
    960, 33733, 33743, 970, 33755, 990, 980, 33745, 33779, 1014, 1020, 33785, 1000, 33773, 33767, 994,
    33699, 934, 940, 33705, 952, 33725, 33719, 946, 912, 33685, 33695, 922, 33675, 910, 900, 33665,
    640, 33413, 33423, 650, 33435, 670, 660, 33425, 33459, 694, 700, 33465, 680, 33453, 33447, 674,
    33507, 742, 748, 33513, 760, 33533, 33527, 754, 720, 33493, 33503, 730, 33483, 718, 708, 33473,
    33347, 582, 588, 33353, 600, 33373, 33367, 594, 624, 33397, 33407, 634, 33387, 622, 612, 33377,
    544, 33317, 33327, 554, 33339, 574, 564, 33329, 33299, 534, 540, 33305, 520, 33293, 33287, 514,
];

fn detail_flac_crc(bytes: const u8[:], width: i32, polynomial: i32) -> i32 {
    var crc: i32 = 0;
    if width == 8 {
        for byte in bytes { crc = DETAIL_FLAC_CRC8[(crc ^ byte) & 255]; }
    } else {
        // Eight bytes per step through the slicing tables, then the base table for the last few.
        var at: i64 = 0;
        while at + 8 <= bytes.len {
            let b = bytes[at..at + 8];
            let t = DETAIL_FLAC_CRC16_SLICE;
            crc = t[1536 + ((crc >> 8) ^ b[0])] ^ t[1280 + ((crc & 255) ^ b[1])] ^ t[1024 + (b[2] as i32)] ^ t[768 + (b[3] as i32)] ^
                t[512 + (b[4] as i32)] ^ t[256 + (b[5] as i32)] ^ t[b[6] as i32] ^ DETAIL_FLAC_CRC16[b[7] as i32];
            at += 8;
        }
        while at < bytes.len {
            crc = ((crc << 8) & 65535) ^ (DETAIL_FLAC_CRC16[((crc >> 8) ^ bytes[at]) & 255]);
            at += 1;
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
            // Keep the bit position in a local and decode from one 64-bit window; the last bytes of the input and
            // oversized codes go through the bit reader, which tracks the exact end of data.
            var position = bits.byte * 8 + bits.bit;
            let length = bits.bytes.len;
            while written < end {
                let at = position >> 3;
                if at + 8 <= length {
                    let window = detail_be64(bits.bytes, at) << ((position & 7) as u64);
                    let zeros = clz(window);
                    if window != 0 && zeros + 1 + parameter <= 57 {
                        let shifted = window << ((zeros + 1) as u64);
                        let low = if parameter == 0 { 0 } else { (shifted >> ((64 - parameter) as u64)) as i64 };
                        let folded = (zeros << parameter) | low;
                        if folded > 4294967294 { return false; }
                        position += zeros + 1 + parameter;
                        samples[written] = (folded >> 1) ^ -(folded & 1);
                        written += 1;
                        continue;
                    }
                }
                bits.byte = at;
                bits.bit = (position & 7) as i32;
                let high = detail_unary(bits, 4294967294 >> parameter);
                if high < 0 { return false; }
                let folded = (high << parameter) | detail_bits(bits, parameter);
                if folded > 4294967294 { return false; }
                samples[written] = (folded >> 1) ^ -(folded & 1);
                written += 1;
                position = bits.byte * 8 + bits.bit;
            }
            bits.byte = position >> 3;
            bits.bit = (position & 7) as i32;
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
    // Reverse the taps so both operands walk forward through the window of previous samples.
    var taps: i64[32] = [0; 32];
    for j in order { taps[j] = coefficients[order - 1 - j]; }
    for i in (order as i64)..samples.len {
        let window = samples[i - order..i];
        var sum: i64 = 0;
        for j in order { sum += taps[j] * window[j]; }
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

fn detail_flac_frame(bytes: const u8[:], reader: DetailFlacReader&, samples: i64[>..]&) -> Error {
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
    while samples.len < frames * channels { samples.push(0); }
    for c in channels {
        let side = (c == 1 && (header.assignment == 8 || header.assignment == 10)) || (c == 0 && header.assignment == 9);
        let channel_depth = if side { depth + 1 } else { depth };
        if !detail_flac_subframe(bits, samples[c * frames..(c + 1) * frames], channel_depth) {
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
    if header.assignment > 7 && !detail_flac_stereo(samples, frames, header.assignment, depth) {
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

fn detail_read_flac(bytes: const u8[:], reader: DetailFlacReader&, samples: i64[>..]&, out: f32[:]) -> i64, Error {
    let channels = reader.metadata.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidFlac); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let scale = ((1 as i64) << (reader.metadata.bits_per_sample - 1)) as f64;
    let inverse = 1.0 / scale;  // scale is a power of two, so this is exact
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
            let error = detail_flac_frame(bytes, reader, samples);
            if !error.ok() { return written, error; }
        }
        let count = min(capacity - written, reader.block_frames - reader.position);
        for c in channels {
            let column = samples[c * reader.block_frames + reader.position..][..count];
            var at = written * channels + c;
            for f in count {
                out[at] = (column[f] * inverse) as f32;
                at += channels;
            }
        }
        reader.position += count;
        written += count;
    }
    return written, Error {};
}
