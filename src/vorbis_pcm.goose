import .vorbis_setup;
import math;
import std;

namespace splash;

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

fn detail_vorbis_render_floor(floor: const DetailVorbisFloor&, y: i16[:], spectrum: f32[:]) -> bool {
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
        for x in x0..min(x1, spectrum.len) {
            let offset = abs(dy) * (x - x0) / (x1 - x0);
            let value = y0 + (if dy < 0 { -offset } else { offset });
            spectrum[x] *= pow(10.0, (value - 255) * (7.0 / 256.0)) as f32;
        }
        x0 = x1;
        y0 = y1;
        if x0 >= spectrum.len { break; }
    }
    let tail = pow(10.0, (y0 - 255) * (7.0 / 256.0)) as f32;
    while x0 < spectrum.len { spectrum[x0] *= tail; x0 += 1; }
    return true;
}

fn detail_vorbis_vector(bits: DetailLsbReader&, book: DetailVorbisBook, arena: const i64[:], spectrum: f32[8192][:], channels: const i64[:], start: i64, end: i64, stride: i64, multiplex: bool) -> bool {
    if book.lookup == 0 { return false; }
    let entry = detail_vorbis_scalar(bits, book, arena);
    if entry < 0 { return false; }
    var rank = entry;
    var last: f64 = 0.0;
    for d in book.dimensions {
        let offset = start + d * stride;
        if offset >= end { break; }
        let index = if book.lookup == 1 { rank % book.lookup_values } else { entry * book.dimensions + d };
        rank /= book.lookup_values;
        let value = arena[book.base + index] * book.step + book.minimum + last;
        if book.sequence { last = value; }
        if multiplex { spectrum[channels[offset % channels.len]][offset / channels.len] += value as f32; }
        else { spectrum[channels[0]][offset] += value as f32; }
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
    var classes: u8[32768] = [0; 32768];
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

// Zero-padded, phase-shifted FFT evaluates the DCT-IV used by the IMDCT.
fn detail_vorbis_inverse_mdct(spectrum: f32[:], size: i64) {
    let half = size / 2;
    var real: f64[8192] = [0.0; 8192];
    var imag: f64[8192] = [0.0; 8192];
    let rotation = PI / size;
    let step_real = cos(rotation);
    let step_imag = sin(rotation);
    var cos_phase: f64 = 1.0;
    var sin_phase: f64 = 0.0;
    var reversed:  i64 = 0;
    for i in size {
        if i < half {
            real[reversed] = spectrum[i] * cos_phase;
            imag[reversed] = spectrum[i] * sin_phase;
            let next = cos_phase * step_real - sin_phase * step_imag;
            sin_phase = sin_phase * step_real + cos_phase * step_imag;
            cos_phase = next;
        }
        var bit = half;
        while bit > 0 && (reversed & bit) != 0 { reversed ^= bit; bit >>= 1; }
        reversed ^= bit;
    }
    var length: i64 = 2;
    while length <= size {
        let width = length / 2;
        let twiddle_real = cos(TAU / length);
        let twiddle_imag = sin(TAU / length);
        var start: i64 = 0;
        while start < size {
            var wr: f64 = 1.0;
            var wi: f64 = 0.0;
            for k in 0..width {
                let lo = start + k;
                let hi = lo + width;
                let r = real[hi] * wr - imag[hi] * wi;
                let i = real[hi] * wi + imag[hi] * wr;
                real[hi] = real[lo] - r;
                imag[hi] = imag[lo] - i;
                real[lo] += r;
                imag[lo] += i;
                let next = wr * twiddle_real - wi * twiddle_imag;
                wi = wi * twiddle_real + wr * twiddle_imag;
                wr = next;
            }
            start += length;
        }
        length *= 2;
    }
    cos_phase = cos(rotation / 2.0);
    sin_phase = sin(rotation / 2.0);
    for k in half {
        real[k] = real[k] * cos_phase - imag[k] * sin_phase;
        let next = cos_phase * step_real - sin_phase * step_imag;
        sin_phase = sin_phase * step_real + cos_phase * step_imag;
        cos_phase = next;
    }
    for n in size {
        let k = n + half / 2;
        let output = if k < half { real[k] } else if k < size { -real[size - 1 - k] } else { -real[k - size] };
        spectrum[n] = output as f32;
    }
}
