import .aac_tables;
import .bits;
import math;
import std;

namespace gabble;

struct DetailAacInfo {
    sequence:    i64    = 0,
    shape:       i64    = 0,
    bands:       i64    = 0,
    groups:      i64    = 1,
    windows:     i64    = 1,
    group_sizes: i64[8] = [1, 0, 0, 0, 0, 0, 0, 0],
}

struct DetailAacTns {
    size:       i64     = 0,
    order:      i64     = 0,
    reverse:    bool    = false,
    prediction: f64[12] = [0.0; 12],
}

struct DetailAacChannel {
    info:     DetailAacInfo      = DetailAacInfo {},
    books:    u8[120]            = [0; 120],
    scales:   i64[120]           = [0; 120],
    tns:      DetailAacTns[3][8] = [[DetailAacTns {}; 3]; 8],
    filters:  i64[8]             = [0; 8],
    spectrum: f32[1024]          = [0.0; 1024],
}

fn detail_aac_info(bits: DetailBitReader&, rate_index: i64, info: DetailAacInfo&) -> bool {
    if detail_bits(bits, 1) != 0 { return false; }
    info.sequence = detail_bits(bits, 2);
    info.shape = detail_bits(bits, 1);
    if info.sequence == 2 {
        info.bands = detail_bits(bits, 4);
        if info.bands > DETAIL_AAC_SHORT_BANDS[rate_index] { return false; }
        info.windows = 8;
        let grouping = detail_bits(bits, 7);
        for i in 7 {
            if (grouping & (64 >> i)) != 0 { info.group_sizes[info.groups - 1] += 1; }
            else { info.group_sizes[info.groups] = 1; info.groups += 1; }
        }
    } else {
        info.bands = detail_bits(bits, 6);
        if info.bands > DETAIL_AAC_LONG_BANDS[rate_index] || detail_bits(bits, 1) != 0 { return false; }
    }
    return !bits.ended;
}

fn detail_aac_offsets(info: DetailAacInfo, rate_index: i64) -> const i16[:] {
    if info.windows == 8 { return DETAIL_AAC_SHORT_OFFSETS[rate_index][..]; }
    return DETAIL_AAC_LONG_OFFSETS[rate_index][..];
}

fn detail_aac_symbol(bits: DetailBitReader&, book: i64, arena: const i64[:], table: i64) -> i64 {
    // Ten bits resolve most codes in one table load; longer codes and the end of the input take the tree walk.
    if bits.byte + 8 <= bits.bytes.len {
        let window = detail_be64(bits.bytes, bits.byte) << (bits.bit as u64);
        let entry = arena[table + ((window >> 54) as i64)];
        if entry > 0 {
            let total = bits.bit + ((entry & 255) as i32);
            bits.byte += total >> 3;
            bits.bit = total & 7;
            return entry >> 8;
        }
    }
    // Walk the code tree straight from the byte slice with the bit position in a local.
    var node: i64 = DETAIL_AAC_HUFFMAN_ROOTS[book];
    var position = bits.byte * 8 + bits.bit;
    let limit = bits.bytes.len * 8;
    var result: i64 = -1;
    for _ in 20 {
        if position >= limit { bits.ended = true; break; }
        let edge = ((bits.bytes[position >> 3] >> ((7 - (position & 7)) as u8)) & 1) as i64;
        position += 1;
        let value = DETAIL_AAC_HUFFMAN_TREE[node + edge];
        if value == 0 { break; }
        if value < 0 { result = -value - 1; break; }
        node = value;
    }
    bits.byte = position >> 3;
    bits.bit = (position & 7) as i32;
    return result;
}

// Fill the lookup tables for the codebooks into the arena: tables[book] is a 1024-entry table over the next ten bits
// (entry symbol << 8 | length, 0 when the code is longer), tables[12 + book] the quantized values of every symbol of a
// spectral codebook packed four to an entry, each as value + 16 in a byte.
fn detail_aac_tables(arena: i64[>..]&, tables: i64[:]) {
    for book in 12 {
        tables[book] = arena.len;
        for index in 1024 { arena.push(0); }
        for index in 1024 {
            var node: i64 = DETAIL_AAC_HUFFMAN_ROOTS[book];
            for k in 10 {
                let value = DETAIL_AAC_HUFFMAN_TREE[node + ((index >> (9 - k)) & 1)] as i64;
                if value == 0 { break; }
                if value < 0 { arena[tables[book] + index] = ((-value - 1) << 8) | (k + 1); break; }
                node = value;
            }
        }
    }
    for book in 1..12 {
        let signed = book <= 2 || book == 5 || book == 6;
        let count = if book <= 4 { 4 } else { 2 };
        let radix: i64 = if book <= 4 { 3 } else if book <= 6 { 9 } else if book <= 8 { 8 } else if book <= 10 { 13 } else { 17 };
        let shift: i64 = if book <= 2 { 1 } else if signed { 4 } else { 0 };
        tables[12 + book] = arena.len;
        var symbols: i64 = 1;
        for _ in count { symbols *= radix; }
        for symbol in symbols {
            var index = symbol;
            var packed: i64 = 0;
            for i in count {
                packed |= (index % radix - shift + 16) << (8 * i);
                index /= radix;
            }
            arena.push(packed);
        }
    }
}

fn detail_aac_sections(bits: DetailBitReader&, channel: DetailAacChannel&, gain: i64, arena: const i64[:], tables: const i64[:]) -> bool {
    let info = channel.info;
    let size: i32 = if info.windows == 8 { 3 } else { 5 };
    let escape = (1 << size) - 1;
    for group in info.groups {
        var band: i64 = 0;
        while band < info.bands {
            let book = detail_bits(bits, 4);
            if book == 12 { return false; }
            var length: i64 = 0;
            while true {
                let part = detail_bits(bits, size);
                length += part;
                if length > info.bands - band || bits.ended { return false; }
                if part != escape { break; }
            }
            if length == 0 { return false; }
            for i in band..band + length { channel.books[group * info.bands + i] = book as u8; }
            band += length;
        }
    }

    var scale = gain;
    var noise = gain - 90;
    var intensity: i64 = 0;
    var first_noise = true;
    for band in info.groups * info.bands {
        let book = channel.books[band];
        if book == 0 { continue; }
        if book == 13 && first_noise {
            noise += detail_bits(bits, 9) - 256;
            first_noise = false;
            channel.scales[band] = clamp(noise, -100, 155);
            continue;
        }
        let symbol = detail_aac_symbol(bits, 0, arena, tables[0]);
        if symbol < 0 { return false; }
        let delta = symbol - 60;
        if book == 13 {
            noise += delta;
            channel.scales[band] = clamp(noise, -100, 155);
        } else if book >= 14 {
            intensity += delta;
            channel.scales[band] = clamp(intensity, -155, 100);
        } else {
            scale += delta;
            if scale < 0 || scale > 255 { return false; }
            channel.scales[band] = scale;
        }
    }
    return !bits.ended;
}

fn detail_aac_tns(bits: DetailBitReader&, channel: DetailAacChannel&) -> bool {
    let short = channel.info.windows == 8;
    let coefficients: f64[16][4] = [
        [0.0, -0.433883739, -0.781831482, -0.974927912, 0.984807753, 0.866025404, 0.642787610, 0.342020143, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        [0.0, -0.207911691, -0.406736643, -0.587785252, -0.743144825, -0.866025404, -0.951056516, -0.994521895,
         0.995734176, 0.961825643, 0.895163291, 0.798017227, 0.673695644, 0.526432163, 0.361241666, 0.183749518],
        [0.0, -0.433883739, 0.642787610, 0.342020143, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        [0.0, -0.207911691, -0.406736643, -0.587785252, 0.673695644, 0.526432163, 0.361241666, 0.183749518,
         0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
    ];
    for window in channel.info.windows {
        let count = detail_bits(bits, if short { 1 } else { 2 });
        channel.filters[window] = count;
        if count == 0 { continue; }
        let precision = detail_bits(bits, 1);
        for i in count {
            var filter = DetailAacTns {};
            filter.size = detail_bits(bits, if short { 4 } else { 6 });
            let order = detail_bits(bits, if short { 3 } else { 5 });
            if order > (if short { 7 } else { 12 }) { return false; }
            filter.order = order;
            if order != 0 {
                filter.reverse = detail_bits(bits, 1) != 0;
                let compressed = detail_bits(bits, 1);
                let width = (precision + 3 - compressed) as i32;
                for n in order {
                    let code = detail_bits(bits, width);
                    let reflection = -coefficients[compressed * 2 + precision][code];
                    let previous = filter.prediction;
                    for k in n { filter.prediction[k] = previous[k] + reflection * previous[n - 1 - k]; }
                    filter.prediction[n] = reflection;
                }
            }
            channel.tns[window][i] = filter;
        }
    }
    return !bits.ended;
}

fn detail_aac_tuple(bits: DetailBitReader&, book: i64, out: i64[:], arena: const i64[:], tables: const i64[:]) -> bool {
    let index = detail_aac_symbol(bits, book, arena, tables[book]);
    if index < 0 { return false; }
    let signed = book <= 2 || book == 5 || book == 6;
    let packed = arena[tables[12 + book] + index];
    let count = out.len;
    for i in count { out[i] = ((packed >> (8 * (count - 1 - i))) & 255) - 16; }
    if !signed {
        // One sign bit for every nonzero value, read together, first value in the top bit.
        var nonzero: i32 = 0;
        for i in count { if out[i] != 0 { nonzero += 1; } }
        if nonzero > 0 {
            let signs = detail_bits(bits, nonzero);
            var left = nonzero;
            for i in count {
                if out[i] == 0 { continue; }
                left -= 1;
                if ((signs >> left) & 1) != 0 { out[i] = -out[i]; }
            }
        }
    }
    if book == 11 {
        for i in count {
            if abs(out[i]) != 16 { continue; }
            var width: i32 = 4;
            while detail_bits(bits, 1) != 0 {
                width += 1;
                if width > 16 { return false; }
            }
            let magnitude = (1 << width) + detail_bits(bits, width);
            out[i] = if out[i] < 0 { -magnitude } else { magnitude };
        }
    }
    return !bits.ended;
}

fn detail_aac_noise(dest: f32[:], gain: f64, state: u32&) {
    var energy: f64 = 0.0;
    for i in dest.len {
        state = ((state as i64) * 1664525 + 1013904223) as! u32;
        let v = state as! i32;
        dest[i] = v;
        energy += (v as f64) * v;
    }
    if energy == 0.0 { return; }
    let scale = gain / sqrt(energy);
    for i in dest.len { dest[i] = (dest[i] * scale) as f32; }
}

fn detail_aac_channel(bits: DetailBitReader&, channel: DetailAacChannel&, shared: bool, rate_index: i64, rng: u32&, arena: const i64[:], tables: const i64[:]) -> bool {
    let gain = detail_bits(bits, 8);
    if !shared && !detail_aac_info(bits, rate_index, channel.info) { return false; }
    if !detail_aac_sections(bits, channel, gain, arena, tables) { return false; }
    let info = channel.info;
    let offsets = detail_aac_offsets(info, rate_index);
    var pulses:     i64    = 0;
    var pulse_pos:  i64[4] = [0; 4];
    var pulse_gain: i64[4] = [0; 4];
    if detail_bits(bits, 1) != 0 {
        if info.windows == 8 { return false; }
        pulses = detail_bits(bits, 2) + 1;
        let band = detail_bits(bits, 6);
        if band >= DETAIL_AAC_LONG_BANDS[rate_index] { return false; }
        var at: i64 = offsets[band];
        for i in pulses {
            at += detail_bits(bits, 5);
            if at >= 1024 { return false; }
            pulse_pos[i] = at;
            pulse_gain[i] = detail_bits(bits, 4);
        }
    }
    if detail_bits(bits, 1) != 0 && !detail_aac_tns(bits, channel) { return false; }
    if detail_bits(bits, 1) != 0 { return false; }
    let width = 1024 / info.windows;
    var base: i64 = 0;
    for g in info.groups {
        let windows = info.group_sizes[g];
        for b in info.bands {
            let band = g * info.bands + b;
            let book: i64 = channel.books[band];
            if book == 0 || book >= 14 { continue; }
            let offset: i64 = offsets[b];
            let size:   i64 = offsets[b + 1] - offsets[b];
            let scale = channel.scales[band];
            if book == 13 {
                let noise = pow(2.0, scale / 4.0);
                for w in windows {
                    let start = base + w * width + offset;
                    detail_aac_noise(channel.spectrum[start..start + size], noise, rng);
                }
                continue;
            }
            let count = if book <= 4 { 4 } else { 2 };
            if size % count != 0 { return false; }
            let gain = DETAIL_AAC_GAIN[scale];
            for w in windows {
                let start = base + w * width + offset;
                for t in size / count {
                    let at = start + t * count;
                    var values: i64[4] = [0; 4];
                    if !detail_aac_tuple(bits, book, values[..count], arena, tables) { return false; }
                    for i in count {
                        var v = values[i];
                        for p in pulses {
                            if pulse_pos[p] == at + i { v += if v > 0 { pulse_gain[p] } else { -pulse_gain[p] }; }
                        }
                        let magnitude = abs(v);
                        let power: f64 = magnitude;
                        let pcm = (if magnitude < 16 { DETAIL_AAC_POW43[magnitude] } else { pow(power, 4.0 / 3.0) }) * gain;
                        channel.spectrum[at + i] = (if v < 0 { -pcm } else { pcm }) as f32;
                    }
                }
            }
        }
        base += windows * width;
    }
    return !bits.ended;
}

fn detail_aac_stereo(left: DetailAacChannel&, right: DetailAacChannel&, masks: const bool[:], rate_index: i64) {
    let info = right.info;
    let offsets = detail_aac_offsets(info, rate_index);
    let width = 1024 / info.windows;
    var base: i64 = 0;
    for g in info.groups {
        let windows = info.group_sizes[g];
        for b in info.bands {
            let band = g * info.bands + b;
            let l = left.books[band];
            let r = right.books[band];
            let intensity = r >= 14;
            let noise_pair = masks[band] && l == 13 && r == 13;
            let midside = masks[band] && l < 13 && r < 13;
            if !intensity && !noise_pair && !midside { continue; }
            let sign = if (r == 14) != masks[band] { -1.0 } else { 1.0 };
            let gain = if intensity { sign * pow(2.0, -right.scales[band] / 4.0) }
                else if noise_pair { pow(2.0, (right.scales[band] - left.scales[band]) / 4.0) } else { 1.0 };
            for w in windows {
                let start = base + w * width;
                for i in start + offsets[b]..start + offsets[b + 1] {
                    let original = left.spectrum[i];
                    if midside {
                        let side = right.spectrum[i];
                        left.spectrum[i] = original + side;
                        right.spectrum[i] = original - side;
                    } else { right.spectrum[i] = (original * gain) as f32; }
                }
            }
        }
        base += windows * width;
    }
}

fn detail_aac_apply_tns(channel: DetailAacChannel&, rate_index: i64) {
    let short = channel.info.windows == 8;
    let bands = if short { DETAIL_AAC_SHORT_BANDS[rate_index] } else { DETAIL_AAC_LONG_BANDS[rate_index] };
    let limit = min(channel.info.bands, if short { DETAIL_AAC_SHORT_TNS[rate_index] } else { DETAIL_AAC_LONG_TNS[rate_index] });
    let offsets = detail_aac_offsets(channel.info, rate_index);
    let width = 1024 / channel.info.windows;
    for window in channel.info.windows {
        var end = bands;
        for i in channel.filters[window] {
            let filter = channel.tns[window][i];
            let start = max(end - filter.size, 0);
            let low = window * width + offsets[min(start, limit)];
            let high = window * width + offsets[min(end, limit)];
            end = start;
            let direction = if filter.reverse { -1 } else { 1 };
            let first = if filter.reverse { high - 1 } else { low };
            for k in high - low {
                let at = first + k * direction;
                var sample: f64 = channel.spectrum[at];
                for n in min(k, filter.order) { sample -= filter.prediction[n] * channel.spectrum[at - (n + 1) * direction]; }
                channel.spectrum[at] = sample as f32;
            }
        }
    }
}
