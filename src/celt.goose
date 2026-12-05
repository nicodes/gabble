import .celt_shape;
import math;
import std;

namespace riffle;

struct DetailCeltFilter {
    pitch: i64 = 15,
    gain:  f32 = 0.0,
    tap:   i64 = 0,
}

struct DetailCeltState {
    energy:     f32[21][2]       = [[0.0; 21]; 2],
    previous:   f32[21][2]       = [[-28.0; 21]; 2],
    older:      f32[21][2]       = [[-28.0; 21]; 2],
    tail:       f32[60][2]       = [[0.0; 60]; 2],
    history:    f32[1024][2]     = [[0.0; 1024]; 2],
    deemphasis: f32[2]           = [0.0; 2],
    old_filter: DetailCeltFilter = DetailCeltFilter {},
    filter:     DetailCeltFilter = DetailCeltFilter {},
    seed:       u32              = 0,
}

struct DetailComplex { real: f64 = 0.0, imaginary: f64 = 0.0 }

recursive fn detail_celt_fft(input: const DetailComplex[:], base: i64, stride: i64, out: DetailComplex[:], work: DetailComplex[:]) {
    let count = out.len;
    if count == 1 { out[0] = input[base]; return; }
    let radix = if count % 2 == 0 { 2 } else if count % 3 == 0 { 3 } else { 5 };
    let group = count / radix;
    for i in radix {
        detail_celt_fft(input, base + i * stride, stride * radix, work[i * group..(i + 1) * group], out[i * group..(i + 1) * group]);
    }
    for i in count {
        let angle = -TAU * i / count;
        let rotation_re = cos(angle);
        let rotation_im = sin(angle);
        let k = i % group;
        var real = work[k].real;
        var imaginary = work[k].imaginary;
        var re = rotation_re;
        var im = rotation_im;
        for b in 1..radix {
            let x = work[b * group + k];
            real += x.real * re - x.imaginary * im;
            imaginary += x.imaginary * re + x.real * im;
            let next = re * rotation_re - im * rotation_im;
            im = im * rotation_re + re * rotation_im;
            re = next;
        }
        out[i] = DetailComplex { real, imaginary };
    }
}

fn detail_celt_window(index: i64) -> f32 {
    let inner = sin(PI / 2.0 * (index + 0.5) / 120.0);
    return sin(PI / 2.0 * inner * inner) as f32;
}

// RFC 6716's 120-sample overlap is shared even by long CELT transforms.
fn detail_celt_imdct(freq: const f32[:], index: i64, stride: i64, output: f32[:]) {
    let size = freq.len / stride;
    let count = size / 2;
    var input:       DetailComplex[480] = [DetailComplex {}; 480];
    var transformed: DetailComplex[480] = [DetailComplex {}; 480];
    var work:        DetailComplex[480] = [DetailComplex {}; 480];
    for i in count {
        let angle = PI * (i + 0.125) / size;
        let cosine = cos(angle);
        let sine = -sin(angle);
        let a = freq[index + 2 * i * stride];
        let b = freq[index + (size - 1 - 2 * i) * stride];
        input[i] = DetailComplex { a * cosine - b * sine, b * cosine + a * sine };
    }
    detail_celt_fft(input[..count], 0, 1, transformed[..count], work[..count]);
    for i in count {
        let angle = PI * (i + 0.125) / size;
        let cosine = cos(angle);
        let sine = -sin(angle);
        let bin = transformed[i];
        output[60 + 2 * i] = (bin.imaginary * cosine + bin.real * sine) as f32;
        output[60 + size - 1 - 2 * i] = (bin.imaginary * sine - bin.real * cosine) as f32;
    }
    for i in 60 {
        let upper = output[119 - i];
        let lower = output[i];
        let rise = detail_celt_window(i);
        let fall = detail_celt_window(119 - i);
        output[i] = lower * fall - upper * rise;
        output[119 - i] = lower * rise + upper * fall;
    }
}

fn detail_celt_taps(samples: const f32[:], position: i64, filter: DetailCeltFilter) -> f32 {
    let gains: f32[3][3] = [[0.306640625, 0.217041015625, 0.129638671875], [0.4638671875, 0.26806640625, 0.0], [0.7998046875, 0.10009765625, 0.0]];
    let at = position - filter.pitch;
    let taps = gains[filter.tap];
    return filter.gain * (samples[at] * taps[0] + (samples[at - 1] + samples[at + 1]) * taps[1] +
        (samples[at - 2] + samples[at + 2]) * taps[2]);
}

fn detail_celt_filter(samples: f32[:], start: i64, count: i64, previous: DetailCeltFilter, current: DetailCeltFilter) {
    if previous.gain == 0.0 && current.gain == 0.0 { return; }
    let change = previous.pitch != current.pitch || previous.gain != current.gain || previous.tap != current.tap;
    let overlap = if change { min(120, count) } else { 0 };
    for i in overlap {
        let rise = detail_celt_window(i);
        let weight = rise * rise;
        let at = start + i;
        samples[at] += (1.0 - weight) * detail_celt_taps(samples, at, previous) + weight * detail_celt_taps(samples, at, current);
    }
    if current.gain != 0.0 {
        for i in overlap..count {
            let at = start + i;
            samples[at] += detail_celt_taps(samples, at, current);
        }
    }
}

fn detail_celt_anti_collapse(state: const DetailCeltState&, frame: const DetailCeltFrame&, shape: DetailCeltShape&, spectrum: f32[960][:], masks: const i64[21][:]) {
    let scale = 1 << frame.lm;
    for b in frame.end {
        let bins = detail_celt_width(b);
        let depth = ((1 + frame.bits[b]) / bins) >> frame.lm;
        let gate = 0.5 * pow(2.0, -depth / 8.0);
        let length = bins * scale;
        let size: f64 = length;
        let start = DETAIL_CELT_EDGES[b] * scale;
        for c in frame.channels {
            let earlier = if frame.channels == 1 { max(state.previous[0][b], state.previous[1][b]) } else { state.previous[c][b] };
            let older = if frame.channels == 1 { max(state.older[0][b], state.older[1][b]) } else { state.older[c][b] };
            let difference = max(0.0, state.energy[c][b] - min(earlier, older));
            let base = 2.0 * pow(2.0, -(difference as f64));
            let radius = (min(gate, if frame.lm == 3 { base * 1.414213562 } else { base }) / sqrt(size)) as f32;
            var added = false;
            for block_index in scale {
                if (masks[c][b] & (1 << block_index)) != 0 { continue; }
                for i in bins {
                    let random = detail_celt_random(shape);
                    let at = start + i * scale + block_index;
                    spectrum[c][at] = if (random & 32768) != 0 { radius } else { -radius };
                }
                added = true;
            }
            if added { detail_celt_normalize(spectrum[c][start..start + length], 1.0); }
        }
    }
}

fn detail_celt_reconstruct(frame: const DetailCeltFrame&, state: DetailCeltState&, spectrum: f32[960][:], output_channels: i64, output: f32[:]) -> bool {
    let scale = 1 << frame.lm;
    let size = 120 * scale;
    let means: f32[21] = [6.4375, 6.25, 5.75, 5.3125, 5.0625, 4.8125, 4.5, 4.375, 4.875, 4.6875, 4.5625, 4.4375, 4.875, 4.625, 4.3125, 4.5, 4.375, 4.625, 4.75, 4.4375, 3.75];
    for c in frame.channels {
        for b in frame.end {
            let log = min(32.0, state.energy[c][b] + means[b]);
            let base: f32 = 2.0;
            let energy = if frame.silence { 0.0 } else { pow(base, log) };
            for i in DETAIL_CELT_EDGES[b] * scale..DETAIL_CELT_EDGES[b + 1] * scale { spectrum[c][i] *= energy; }
        }
    }
    if frame.channels == 1 && output_channels == 2 { spectrum[1][..size].move_from(spectrum[0][..size]); }
    if frame.channels == 2 && output_channels == 1 {
        for i in size { spectrum[0][i] = (spectrum[0][i] + spectrum[1][i]) * 0.5; }
    }
    let current = DetailCeltFilter { max(frame.pitch, 15), frame.gain, frame.tap };
    let blocks = frame.blocks;
    for c in output_channels {
        var time: f32[1020] = [0.0; 1020];
        time[..60].move_from(state.tail[c][..]);
        for block_index in blocks {
            let at = block_index * size / blocks;
            detail_celt_imdct(spectrum[c][..size], block_index, blocks, time[at..]);
        }
        state.tail[c][..].move_from(time[size..size + 60]);
        var work: f32[1984] = [0.0; 1984];
        work[..1024].move_from(state.history[c][..]);
        work[1024..1024 + size].move_from(time[..size]);
        detail_celt_filter(work, 1024, 120, state.old_filter, state.filter);
        if size > 120 { detail_celt_filter(work, 1144, size - 120, state.filter, current); }
        state.history[c][..].move_from(work[size..size + 1024]);
        var memory = state.deemphasis[c];
        for i in size {
            let sample = work[i + 1024] + memory;
            if !is_finite(sample) { return false; }
            memory = sample * 0.850006103515625;
            output[i * output_channels + c] = sample / 32768.0;
        }
        state.deemphasis[c] = memory;
    }
    state.old_filter = if size > 120 { current } else { state.filter };
    state.filter = current;
    if frame.channels == 1 { state.energy[1][..].move_from(state.energy[0][..]); }
    for c in 2 {
        for b in 21 {
            if b >= frame.end { state.energy[c][b] = 0.0; state.previous[c][b] = -28.0; state.older[c][b] = -28.0; }
            else if frame.transient { state.previous[c][b] = min(state.previous[c][b], state.energy[c][b]); }
            else { state.older[c][b] = state.previous[c][b]; state.previous[c][b] = state.energy[c][b]; }
        }
    }
    return true;
}

fn detail_decode_celt(data: const u8[:], config: i64, channels: i64, output_channels: i64, state: DetailCeltState&, out: f32[:]) -> bool {
    let lm = config % 4;
    let limits: i64[4] = [13, 17, 19, 21];
    var frame = DetailCeltFrame { lm, channels, limits[(config - 16) / 4], .. };
    var r = detail_opus_range(data);
    if channels == 1 {
        for b in frame.end { state.energy[0][b] = max(state.energy[0][b], state.energy[1][b]); }
    }
    detail_celt_header(r, frame, state.energy[..]);
    var spectrum: f32[960][2] = [[0.0; 960]; 2];
    if frame.silence {
        for c in channels { for b in frame.end { state.energy[c][b] = -28.0; } }
    } else {
        detail_celt_allocation(r, frame, state.energy[..]);
        var shape = DetailCeltShape { seed: state.seed };
        var masks: i64[21][2] = [[0; 21]; 2];
        detail_celt_shapes(r, shape, frame, spectrum[..], masks[..]);
        let collapse = frame.collapse_bit != 0 && detail_opus_raw(r, 1) != 0;
        detail_celt_end_energy(r, frame, state.energy[..]);
        if collapse { detail_celt_anti_collapse(state, frame, shape, spectrum[..], masks[..]); }
        if r.failed || detail_opus_tell(r) > data.len * 8 { return false; }
    }
    state.seed = r.span as u32;
    return detail_celt_reconstruct(frame, state, spectrum[..], output_channels, out);
}
