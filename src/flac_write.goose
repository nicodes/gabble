import .clip;
import .flac;
import binary;
import math;
import std;

namespace gabble;

const DETAIL_FLAC_BLOCK_SIZE:  i64 = 4096;
const DETAIL_FLAC_MAX_SAMPLES: i64 = 68719476735;

fn detail_write_flac_number(out: u8[>..]&, number: i64) {
    if number < 128 { out.push(number as u8); return; }
    var width = 2;
    while number >= ((1 as i64) << (5 * width + 1)) { width += 1; }
    let prefix = (255 << (8 - width)) & 255;
    out.push((prefix | (number >> (6 * (width - 1)))) as u8);
    for i in width - 1 {
        let part = (number >> (6 * (width - 2 - i))) & 63;
        out.push((128 | part) as u8);
    }
}

fn detail_flac_fold(value: i64) -> i64 { return if value >= 0 { value * 2 } else { -value * 2 - 1 }; }

// Choose a constant, first-order Rice, or verbatim subframe per channel.
fn detail_write_flac_channel(out: u8[>..]&, used: i32&, samples: const i64[:]) {
    var total: i64 = 0;
    for i in 1..samples.len { total += detail_flac_fold(samples[i] - samples[i - 1]); }
    if total == 0 {
        detail_write_bits(out, used, 0, 8);
        detail_write_bits(out, used, samples[0], 24);
        return;
    }
    let mean = total / (samples.len - 1);
    var parameter: i32 = 0;
    while (mean >> parameter) > 1 { parameter += 1; }
    var cost = 24 + 2 + 4 + 5 + (samples.len - 1) * (parameter + 1);
    for i in 1..samples.len { cost += detail_flac_fold(samples[i] - samples[i - 1]) >> parameter; }
    if cost >= samples.len * 24 {
        detail_write_bits(out, used, 2, 8);
        for sample in samples { detail_write_bits(out, used, sample, 24); }
        return;
    }
    detail_write_bits(out, used, 18, 8);
    detail_write_bits(out, used, samples[0], 24);
    detail_write_bits(out, used, 1, 2);
    detail_write_bits(out, used, 0, 4);
    detail_write_bits(out, used, parameter, 5);
    for i in 1..samples.len {
        let folded = detail_flac_fold(samples[i] - samples[i - 1]);
        var zeros = folded >> parameter;
        while zeros > 32 { detail_write_bits(out, used, 0, 32); zeros -= 32; }
        detail_write_bits(out, used, 1, (zeros as i32) + 1);
        detail_write_bits(out, used, folded, parameter);
    }
}

fn encode_flac(clip: const Clip&, limits: Limits = Limits {}) -> u8[>..], Error {
    var out: u8[>..] = [];
    if limits.max_frames < 0 { return out, detail_error(ErrorKind.InvalidLimit); }
    let frames = clip.frames();
    if clip.sample_rate <= 0 || clip.sample_rate > 1048575 || clip.channels > 8 || frames == 0 {
        return out, detail_error(ErrorKind.InvalidClip, -1, "invalid FLAC rate, channel count, or frame length");
    }
    if frames > limits.max_frames || frames > DETAIL_FLAC_MAX_SAMPLES { return out, detail_error(ErrorKind.TooLarge); }
    if !detail_valid_samples(clip.samples) {
        return out, detail_error(ErrorKind.InvalidClip, -1, "samples must be finite and within [-1, 1]");
    }

    out.append("fLaC");
    out.append([128, 0, 0, 34]);
    binary::write_u16be(out, DETAIL_FLAC_BLOCK_SIZE as u16);
    binary::write_u16be(out, DETAIL_FLAC_BLOCK_SIZE as u16);
    for _ in 6 { out.push(0); }
    let channels: i64 = clip.channels;
    let metadata = ((clip.sample_rate as i64) << 44) | ((channels - 1) << 41) | (23 << 36) | frames;
    binary::write_u64be(out, metadata as u64);
    // An all-zero STREAMINFO MD5 signals an unset digest. Frames carry their CRCs.
    for _ in 16 { out.push(0); }

    var channel:  i64[4096] = [0; 4096];
    var position: i64       = 0;
    while position < frames {
        let start = out.len;
        let count = min(DETAIL_FLAC_BLOCK_SIZE, frames - position);
        let size_code = if count == DETAIL_FLAC_BLOCK_SIZE { 12 } else { 7 };
        binary::write_u16be(out, 65528);
        out.push((size_code << 4) as u8);
        out.push((((clip.channels - 1) << 4) | 12) as u8);
        detail_write_flac_number(out, position / DETAIL_FLAC_BLOCK_SIZE);
        if size_code == 7 { binary::write_u16be(out, (count - 1) as u16); }
        let header_crc = detail_flac_crc(out[start..], 8, 7);
        out.push(header_crc as u8);
        var used: i32 = 0;
        for c in clip.channels {
            for i in count {
                let sample = clip.samples[(position + i) * clip.channels + c] as f64;
                channel[i] = clamp(round(sample * 8388608.0), -8388608.0, 8388607.0) as i64;
            }
            detail_write_flac_channel(out, used, channel[..count]);
        }
        let crc = detail_flac_crc(out[start..], 16, 32773);
        binary::write_u16be(out, crc as u16);
        position += count;
    }
    return out, Error {};
}
