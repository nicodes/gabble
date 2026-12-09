import .vorbis_setup;
import binary;
import math;
import std;

namespace gabble;

fn detail_vorbis_floor_packet(bits: DetailLsbReader&, floor: const DetailVorbisFloor&, setup: const DetailVorbisSetup&, arena: const i64[:], y: i16[:]) -> bool, bool {
    if detail_lsb(bits, 1) == 0 { return false, !bits.ended; }
    let ranges: i64[4] = [256, 128, 86, 64];
    let range = ranges[floor.multiplier - 1];
    let size = detail_ilog(range - 1);
    y[0] = detail_lsb(bits, size) as i16;
    y[1] = detail_lsb(bits, size) as i16;
    if y[0] >= range || y[1] >= range { return false, false; }
    var point: i64 = 2;
    for p in floor.partitions {
        let c = floor.classes[p];
        let subclasses = floor.subclasses[c];
        var value: i64 = 0;
        if subclasses != 0 { value = detail_vorbis_scalar(bits, setup.books[floor.master[c]], arena); }
        if value < 0 { return false, false; }
        let mask = (1 << subclasses) - 1;
        for _ in floor.dimensions[c] {
            let book = floor.books[c][value & mask];
            value >>= subclasses;
            let decoded = if book < 0 { 0 } else { detail_vorbis_scalar(bits, setup.books[book], arena) };
            if decoded < 0 || decoded >= range { return false, false; }
            y[point] = decoded as i16;
            point += 1;
        }
    }
    return true, !bits.ended;
}

// `gains` is the arena offset of the 1024 floor gains 10^((v - 255) * 7 / 256), one per integer floor value.
fn detail_vorbis_render_floor(floor: const DetailVorbisFloor&, y: i16[:], spectrum: f32[:], arena: const i64[:], gains: i64) -> bool {
    let ranges: i64[4] = [256, 128, 86, 64];
    let range = ranges[floor.multiplier - 1];
    var used: bool[250] = [false; 250];
    used[0] = true;
    used[1] = true;
    for i in 2..floor.points {
        let low = floor.low[i];
        let high = floor.high[i];
        let dy: i64 = y[high] - y[low];
        let slope = abs(dy) * (floor.x[i] - floor.x[low]) / (floor.x[high] - floor.x[low]);
        let predicted = y[low] + (if dy < 0 { -slope } else { slope });
        let value: i64 = y[i];
        if value == 0 { y[i] = predicted as i16; continue; }
        used[low] = true;
        used[high] = true;
        used[i] = true;
        let room_high = range - predicted;
        let room = 2 * min(room_high, predicted);
        var decoded = predicted;
        if value >= room { decoded = if room_high > predicted { value } else { predicted - value + room_high - 1 }; }
        else if (value & 1) != 0 { decoded -= (value + 1) / 2; }
        else { decoded += value / 2; }
        if decoded < 0 || decoded >= range { return false; }
        y[i] = decoded as i16;
    }
    var x0: i64 = 0;
    var y0 = y[0] * floor.multiplier;
    for i in 1..floor.points {
        let at = floor.sorted[i];
        if !used[at] { continue; }
        let x1: i64 = floor.x[at];
        let y1 = y[at] * floor.multiplier;
        let dy = y1 - y0;
        // Walk the line without a division per bin: the offset is floor(|dy| * k / dx), advanced by its integer
        // slope and a carry from the remainder.
        let dx = x1 - x0;
        let slope = abs(dy) / dx;
        let remainder = abs(dy) - slope * dx;
        let step = if dy < 0 { -slope } else { slope };
        let direction: i64 = if dy < 0 { -1 } else { 1 };
        var value = y0;
        var error: i64 = 0;
        for x in x0..min(x1, spectrum.len) {
            spectrum[x] *= binary::f32_of_bits(arena[gains + value] as u32);
            value += step;
            error += remainder;
            if error >= dx { error -= dx; value += direction; }
        }
        x0 = x1;
        y0 = y1;
        if x0 >= spectrum.len { break; }
    }
    let tail = binary::f32_of_bits(arena[gains + y0] as u32);
    while x0 < spectrum.len { spectrum[x0] *= tail; x0 += 1; }
    return true;
}

fn detail_vorbis_vector(bits: DetailLsbReader&, book: DetailVorbisBook, arena: const i64[:], spectrum: f32[8192][:], channels: const i64[:], start: i64, end: i64, stride: i64, multiplex: bool) -> bool {
    if book.lookup == 0 { return false; }
    let entry = detail_vorbis_scalar(bits, book, arena);
    if entry < 0 { return false; }
    var rank = entry;
    var last: f64 = 0.0;
    let count = if stride == 1 { min(book.dimensions, end - start) } else { min(book.dimensions, (end - start + stride - 1) / stride) };
    if multiplex {
        // Consecutive offsets walk the interleaved channels: split the first offset once, then count.
        let lanes = channels.len;
        var row = start % lanes;
        var column = start / lanes;
        for d in count {
            var value: f64 = 0.0;
            if book.values > 0 {
                value = binary::f64_of_bits(arena[book.values + entry * book.dimensions + d] as! u64) + last;
            } else {
                var index = entry * book.dimensions + d;
                if book.lookup == 1 {
                    let quotient = rank / book.lookup_values;
                    index = rank - quotient * book.lookup_values;
                    rank = quotient;
                }
                value = arena[book.base + index] * book.step + book.minimum + last;
            }
            if book.sequence { last = value; }
            spectrum[channels[row]][column] += value as f32;
            row += 1;
            if row == lanes { row = 0; column += 1; }
        }
    } else {
        for d in count {
            var value: f64 = 0.0;
            if book.values > 0 {
                value = binary::f64_of_bits(arena[book.values + entry * book.dimensions + d] as! u64) + last;
            } else {
                var index = entry * book.dimensions + d;
                if book.lookup == 1 {
                    let quotient = rank / book.lookup_values;
                    index = rank - quotient * book.lookup_values;
                    rank = quotient;
                }
                value = arena[book.base + index] * book.step + book.minimum + last;
            }
            if book.sequence { last = value; }
            spectrum[channels[0]][start + d * stride] += value as f32;
        }
    }
    return true;
}

fn detail_vorbis_residues(bits: DetailLsbReader&, setup: const DetailVorbisSetup&, residue: const DetailVorbisResidue&, arena: const i64[:], spectrum: f32[8192][:], channels: const i64[:], active: const bool[:], size: i64) -> bool {
    if channels.len == 0 { return true; }
    let multiplex = residue.kind == 2;
    let lanes = if multiplex { 1 } else { channels.len };
    var decode: bool[8] = [false; 8];
    for i in channels.len {
        if active[channels[i]] { decode[if multiplex { 0 } else { i }] = true; }
    }
    let capacity = size * (if multiplex { channels.len } else { 1 });
    let start = min(residue.start, capacity);
    let end = min(residue.end, capacity);
    let partitions = (end - start) / residue.partition;
    let classbook = setup.books[residue.classbook];
    var classes: u8[..32768] = [];
    classes.resize(lanes * partitions, 0);
    for pass in 8 {
        var partition: i64 = 0;
        while partition < partitions {
            if pass == 0 {
                for lane in lanes {
                    if !decode[lane] { continue; }
                    var classified = detail_vorbis_scalar(bits, classbook, arena);
                    if classified < 0 { return bits.ended; }
                    for i in classbook.dimensions {
                        let p = partition + classbook.dimensions - 1 - i;
                        if p < partitions { classes[lane * partitions + p] = (classified % residue.classes) as u8; }
                        classified /= residue.classes;
                    }
                }
            }
            for _ in classbook.dimensions {
                if partition == partitions { break; }
                for lane in lanes {
                    if !decode[lane] { continue; }
                    let selected = residue.books[classes[lane * partitions + partition]][pass];
                    if selected < 0 { continue; }
                    let book = setup.books[selected];
                    let lo = start + partition * residue.partition;
                    let hi = lo + residue.partition;
                    let chosen = if multiplex { channels } else { channels[lane..lane + 1] };
                    if residue.kind == 0 {
                        let stride = residue.partition / book.dimensions;
                        for i in stride {
                            if !detail_vorbis_vector(bits, book, arena, spectrum, chosen, lo + i, hi, stride, false) { return bits.ended; }
                        }
                    } else {
                        var at = lo;
                        while at < hi {
                            if !detail_vorbis_vector(bits, book, arena, spectrum, chosen, at, hi, 1, multiplex) { return bits.ended; }
                            at += book.dimensions;
                        }
                    }
                }
                partition += 1;
            }
        }
    }
    return true;
}
