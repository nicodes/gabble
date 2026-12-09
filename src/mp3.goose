import .bits;
import .errors;
import .format;
import .mp3_tables;
import math;
import std;

namespace gabble;

struct DetailMp3Header {
    bytes:      i64  = 0,
    rate:       i32  = 0,
    channels:   i32  = 0,
    rate_index: i64  = 0,
    mpeg1:      bool = false,
    crc:        bool = false,
    mid_side:   bool = false,
    intensity:  bool = false,
}

struct DetailMp3Granule {
    bit_count:   i64    = 0,
    big_values:  i64    = 0,
    gain:        i64    = 0,
    scale_code:  i64    = 0,
    window:      i64    = 0,
    mixed:       bool   = false,
    bands_long:  i64    = 22,
    bands_short: i64    = 0,
    tables:      i64[3] = [0; 3],
    regions:     i64[3] = [0, 0, 255],
    window_gain: i64[3] = [0; 3],
    preemphasis: bool   = false,
    scale_shift: i64    = 1,
    count_table: i64    = 0,
    reuse:       i64    = 0,
}

fn detail_mp3_header(data: const u8[:], offset: i64) -> DetailMp3Header {
    if data.len - offset < 4 || data[offset] != 255 || (data[offset + 1] & 230) != 226 { return DetailMp3Header {}; }
    let version = ((data[offset + 1] >> 3) & 3) as i64;
    let rate_code = ((data[offset + 2] >> 2) & 3) as i64;
    let bitrate_code = (data[offset + 2] >> 4) as i64;
    if version == 1 || rate_code == 3 || bitrate_code == 0 || bitrate_code == 15 { return DetailMp3Header {}; }
    let mpeg1 = version == 3;
    let rates:    i32[3]  = [44100, 48000, 32000];
    let rates_v1: i64[15] = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
    let rates_v2: i64[15] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
    let rate = rates[rate_code] >> (if mpeg1 { 0 } else if version == 2 { 1 } else { 2 });
    let bitrate = if mpeg1 { rates_v1[bitrate_code] } else { rates_v2[bitrate_code] };
    let padding = ((data[offset + 2] >> 1) & 1) as i64;
    let frame_size = bitrate * (if mpeg1 { 144000 } else { 72000 }) / rate + padding;
    let mode = data[offset + 3] >> 6;
    let extension = (data[offset + 3] >> 4) & 3;
    let band_index = max(rate_code + (if mpeg1 { 6 } else if version == 2 { 3 } else { 0 }) - 1, 0);
    return DetailMp3Header {
        frame_size, rate, if mode == 3 { 1 } else { 2 }, band_index, mpeg1,
        (data[offset + 1] & 1) == 0, mode == 1 && (extension & 2) != 0, mode == 1 && (extension & 1) != 0,
    };
}

fn detail_skip_id3(data: const u8[:]) -> i64, Error {
    var offset: i64 = 0;
    while data.len - offset >= 3 && data[offset..offset + 3] == "ID3" {
        if data.len - offset < 10 { return 0, detail_error(ErrorKind.Truncated, data.len); }
        let version = data[offset + 3];
        if version < 2 || version > 4 { return 0, detail_error(ErrorKind.InvalidMp3, offset, "ID3 version"); }
        var size: i64 = 0;
        for byte in data[offset + 6..offset + 10] {
            if byte >= 128 { return 0, detail_error(ErrorKind.InvalidMp3, offset + 6, "ID3 size"); }
            size = (size << 7) | byte;
        }
        let footer = if version == 4 && (data[offset + 5] & 16) != 0 { 10 } else { 0 };
        offset += 10 + size + footer;
        if offset > data.len { return 0, detail_error(ErrorKind.Truncated, data.len); }
    }
    return offset, Error {};
}

fn detail_mp3_side(bits: DetailBitReader&, h: DetailMp3Header, granules: DetailMp3Granule[:]) -> i64 {
    if h.crc { let _ = detail_bits(bits, 16); }
    let reservoir = detail_bits(bits, if h.mpeg1 { 9 } else { 8 });
    let mono = h.channels == 1;
    let private_width = if h.mpeg1 { if mono { 5 } else { 3 } } else { h.channels };
    let _ = detail_bits(bits, private_width);
    var reuse: i64[2] = [0; 2];
    if h.mpeg1 {
        for c in h.channels { reuse[c] = detail_bits(bits, 4); }
    }
    for i in granules.len {
        var g = DetailMp3Granule {};
        g.bit_count = detail_bits(bits, 12);
        g.big_values = detail_bits(bits, 9);
        if g.big_values > 288 { return -1; }
        g.gain = detail_bits(bits, 8);
        g.scale_code = detail_bits(bits, if h.mpeg1 { 4 } else { 9 });
        if detail_bits(bits, 1) != 0 {
            g.window = detail_bits(bits, 2);
            g.mixed = detail_bits(bits, 1) != 0;
            if g.window == 0 { return -1; }
            g.regions = [7, 255, 255];
            if g.window == 2 {
                g.bands_long = if g.mixed { if h.mpeg1 { 8 } else { 6 } } else { 0 };
                g.bands_short = if g.mixed { 30 } else { 39 };
                if !g.mixed { g.regions[0] = 8; }
            }
            for j in 2 { g.tables[j] = detail_bits(bits, 5); }
            for j in 3 { g.window_gain[j] = detail_bits(bits, 3); }
        } else {
            for j in 3 { g.tables[j] = detail_bits(bits, 5); }
            g.regions[0] = detail_bits(bits, 4);
            g.regions[1] = detail_bits(bits, 3);
        }
        g.preemphasis = if h.mpeg1 { detail_bits(bits, 1) != 0 } else { g.scale_code >= 500 };
        g.scale_shift = detail_bits(bits, 1) + 1;
        g.count_table = detail_bits(bits, 1);
        if i >= h.channels && g.window != 2 { g.reuse = reuse[i % h.channels]; }
        granules[i] = g;
    }
    return if bits.ended { -1 } else { reservoir };
}

fn detail_mp3_widths(granule: DetailMp3Granule, index: i64) -> const u8[:] {
    if granule.bands_short == 0 { return DETAIL_MP3_LONG_BANDS[index][..]; }
    if granule.mixed { return DETAIL_MP3_MIXED_BANDS[index][..]; }
    return DETAIL_MP3_SHORT_BANDS[index][..];
}

fn detail_mp3_position(bits: const DetailBitReader&) -> i64 { return bits.byte * 8 + bits.bit; }

fn detail_mp3_peek(bits: const DetailBitReader&, width: i32) -> i64 {
    if bits.byte + 8 <= bits.bytes.len && width > 0 {
        return (detail_be64(bits.bytes, bits.byte) << (bits.bit as u64) >> ((64 - width) as u64)) as i64;
    }
    // Unused low bits near the end are zero. The symbol's actual width is checked on consumption.
    var cursor = copy(bits);
    let available = min(width as i64, (bits.bytes.len - bits.byte) * 8 - bits.bit) as i32;
    return detail_bits(cursor, available) << (width - available);
}

fn detail_mp3_scales(bits: DetailBitReader&, h: DetailMp3Header, g: DetailMp3Granule, channel: i64, positions: i64[:], scale: f64[:]) -> bool {
    let partition_set = if g.bands_short == 0 { 0 } else if g.mixed { 1 } else { 2 };
    var partition = 0;
    var widths: i32[4] = [0; 4];
    var intensity = false;
    if h.mpeg1 {
        let codes: i64[16] = [0, 1, 2, 3, 12, 5, 6, 7, 9, 10, 11, 13, 14, 15, 18, 19];
        let code = codes[g.scale_code];
        widths = [(code >> 2) as i32, (code >> 2) as i32, (code & 3) as i32, (code & 3) as i32];
    } else {
        intensity = h.intensity && channel == 1;
        let divisors: i64[24] = [5, 5, 4, 4, 5, 5, 4, 1, 4, 3, 1, 1, 5, 6, 6, 1, 4, 4, 4, 1, 4, 3, 1, 1];
        var value = g.scale_code >> (if intensity { 1 } else { 0 });
        var index = if intensity { 12 } else { 0 };
        while value >= 0 {
            if index >= divisors.len { return false; }
            var product: i64 = 1;
            for i in 4 {
                let digit = 3 - i;
                let divisor = divisors[index + digit];
                widths[digit] = (value / product % divisor) as i32;
                product *= divisor;
            }
            value -= product;
            index += 4;
        }
        partition = index;
    }

    var factors: i64[40] = [0; 40];
    var band:    i64     = 0;
    for i in 4 {
        let count = DETAIL_MP3_SCALEFACTOR_PARTITIONS[partition_set][partition + i];
        let width = widths[i];
        let reuse = (g.reuse & (8 >> i)) != 0;
        for _ in count {
            let value = if reuse { positions[band] } else { detail_bits(bits, width) };
            factors[band] = value;
            positions[band] = if intensity && width > 0 && value == ((1 << width) - 1) { -1 } else { value };
            band += 1;
        }
    }
    while band < positions.len { positions[band] = 0; band += 1; }
    if g.bands_short != 0 {
        for i in g.bands_short { factors[g.bands_long + i] += g.window_gain[i % 3] << (3 - g.scale_shift); }
    } else if g.preemphasis {
        let preamp: i64[10] = [1, 1, 1, 1, 2, 2, 3, 3, 3, 2];
        for i in 10 { factors[11 + i] += preamp[i]; }
    }
    let exponent = g.gain - 214 - (if h.mid_side { 2 } else { 0 });
    for i in g.bands_long + g.bands_short {
        scale[i] = pow(2.0, (exponent - (factors[i] << g.scale_shift)) / 4.0);
    }
    return !bits.ended;
}

// One Huffman pair with eight bytes in hand: the code, escapes and signs, at most 47 bits, all come out of one window.
// Returns false when fewer than eight bytes remain; the caller then takes the checked path.
fn detail_mp3_pair_fast(bits: DetailBitReader&, book: i64, scale: f64, pow43: const f64[:], samples: f32[:]) -> bool {
    if bits.byte + 8 > bits.bytes.len { return false; }
    var window = detail_be64(bits.bytes, bits.byte) << (bits.bit as u64);
    var used: i32 = 0;
    let start = DETAIL_MP3_HUFFMAN_OFFSETS[book];
    var width: i32 = 5;
    var leaf = DETAIL_MP3_HUFFMAN_PAIRS[start + ((window >> 59) as i64)] as i64;
    while leaf < 0 {
        window <<= (width as u64);
        used += width;
        width = (leaf & 7) as i32;
        leaf = DETAIL_MP3_HUFFMAN_PAIRS[start + ((window >> ((64 - width) as u64)) as i64) - (leaf >> 3)];
    }
    let code = (leaf >> 8) as i32;
    if code > 0 {
        window <<= (code as u64);
        used += code;
    }
    let escape = DETAIL_MP3_HUFFMAN_ESCAPE_BITS[book] as i32;
    for i in 2 {
        var value = (leaf >> (4 * i)) & 15;
        if value == 15 && escape > 0 {
            value += (window >> ((64 - escape) as u64)) as i64;
            window <<= (escape as u64);
            used += escape;
        }
        if value == 0 { samples[i] = 0.0; }
        else {
            let sign = if (window >> 63) == 0 { 1.0 } else { -1.0 };
            window <<= 1;
            used += 1;
            let magnitude: f64 = value;
            samples[i] = (sign * scale * (if value < 16 { pow43[value] } else { pow(magnitude, 4.0 / 3.0) })) as f32;
        }
    }
    let total = bits.bit + used;
    bits.byte += total >> 3;
    bits.bit = total & 7;
    return true;
}

fn detail_mp3_pair(bits: DetailBitReader&, book: i64, scale: f64, pow43: const f64[:], samples: f32[:]) {
    if detail_mp3_pair_fast(bits, book, scale, pow43, samples) { return; }
    let start = DETAIL_MP3_HUFFMAN_OFFSETS[book];
    var width: i32 = 5;
    var leaf = DETAIL_MP3_HUFFMAN_PAIRS[start + detail_mp3_peek(bits, width)] as i64;
    while leaf < 0 && !bits.ended {
        let _ = detail_bits(bits, width);
        width = (leaf & 7) as i32;
        leaf = DETAIL_MP3_HUFFMAN_PAIRS[start + detail_mp3_peek(bits, width) - (leaf >> 3)];
    }
    if bits.ended { return; }
    let _ = detail_bits(bits, (leaf >> 8) as i32);
    let escape = DETAIL_MP3_HUFFMAN_ESCAPE_BITS[book] as i32;
    for i in 2 {
        var value = (leaf >> (4 * i)) & 15;
        if value == 15 { value += detail_bits(bits, escape); }
        if value == 0 { samples[i] = 0.0; }
        else {
            let sign = if detail_bits(bits, 1) == 0 { 1.0 } else { -1.0 };
            let magnitude: f64 = value;
            samples[i] = (sign * scale * (if value < 16 { pow43[value] } else { pow(magnitude, 4.0 / 3.0) })) as f32;
        }
    }
}

fn detail_mp3_spectrum(bits: DetailBitReader&, header: DetailMp3Header, granule: DetailMp3Granule, c: i64, intensity: i64[:], pow43: const f64[:], out: f32[:]) -> bool {
    let limit = detail_mp3_position(bits) + granule.bit_count;
    if limit > bits.bytes.len * 8 { return false; }
    var scale: f64[40] = [0.0; 40];
    if !detail_mp3_scales(bits, header, granule, c, intensity, scale) || detail_mp3_position(bits) > limit { return false; }
    let widths = detail_mp3_widths(granule, header.rate_index);
    var band:     i64 = 0;
    var band_end: i64 = widths[0];
    var location: i64 = 0;
    let first_region = granule.regions[0] + 1;
    let second_region = first_region + granule.regions[1] + 1;
    for _ in granule.big_values {
        if location == band_end { band += 1; band_end += widths[band]; }
        let region = if band < first_region { 0 } else if band < second_region { 1 } else { 2 };
        let table = granule.tables[region];
        if table == 4 || table == 14 { return false; }
        detail_mp3_pair(bits, table, scale[band], pow43, out[location..location + 2]);
        if bits.ended || detail_mp3_position(bits) > limit { return false; }
        location += 2;
    }
    let count_table: const u8[:] = if granule.count_table == 0 { DETAIL_MP3_HUFFMAN_COUNT_A } else { DETAIL_MP3_HUFFMAN_COUNT_B };
    while location <= 572 && detail_mp3_position(bits) < limit {
        var signs: i64[4] = [0; 4];
        if bits.byte + 8 <= bits.bytes.len {
            // Quad code and sign bits from one window.
            var window = detail_be64(bits.bytes, bits.byte) << (bits.bit as u64);
            var leaf: i64 = count_table[(window >> 60) as i64];
            if (leaf & 8) == 0 {
                let width = (leaf & 3) as i32;
                let later = ((window >> ((60 - width) as u64)) as i64) & ((1 << width) - 1);
                leaf = count_table[(leaf >> 3) + later];
            }
            let code = (leaf & 7) as i32;
            if code > 0 { window <<= (code as u64); }
            var used = code;
            for i in 4 {
                if (leaf & (128 >> i)) != 0 {
                    signs[i] = if (window >> 63) == 0 { 1 } else { -1 };
                    window <<= 1;
                    used += 1;
                }
            }
            let total = bits.bit + used;
            bits.byte += total >> 3;
            bits.bit = total & 7;
        } else {
            var leaf: i64 = count_table[detail_mp3_peek(bits, 4)];
            if (leaf & 8) == 0 {
                let width = (leaf & 3) as i32;
                let later = detail_mp3_peek(bits, width + 4) & ((1 << width) - 1);
                leaf = count_table[(leaf >> 3) + later];
            }
            let _ = detail_bits(bits, (leaf & 7) as i32);
            for i in 4 {
                if (leaf & (128 >> i)) != 0 { signs[i] = if detail_bits(bits, 1) == 0 { 1 } else { -1 }; }
            }
        }
        if bits.ended || detail_mp3_position(bits) > limit { break; }
        for i in 4 {
            if location == band_end { band += 1; band_end += widths[band]; }
            out[location] = (scale[band] * signs[i]) as f32;
            location += 1;
        }
    }
    bits.byte = limit / 8;
    bits.bit = (limit % 8) as i32;
    bits.ended = false;
    return true;
}
