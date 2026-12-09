import .mp3;
import .mp3_tables;
import math;
import std;

namespace gabble;

struct DetailMp3Dsp {
    long_basis:    f32[18][36] = [[0.0; 18]; 36],
    short_basis:   f32[6][12]  = [[0.0; 6]; 12],
    synth_basis:   f32[32][32] = [[0.0; 32]; 32],
    synth_even:    f32[16][16] = [[0.0; 16]; 16],
    synth_odd:     f32[16][16] = [[0.0; 16]; 16],
    pow43:         f64[16]     = [0.0; 16],
    hybrid_low:    f32[9][18]  = [[0.0; 9]; 18],
    hybrid_high:   f32[9][18]  = [[0.0; 9]; 18],
    windows:       f32[36][4]  = [[0.0; 36]; 4],
    overlap:       f32[576][2] = [[0.0; 576]; 2],
    synth_history: f32[960]    = [0.0; 960],
}

fn detail_mp3_init_dsp(state: DetailMp3Dsp&) {
    for n in 36 {
        for k in 18 {
            state.long_basis[n][k] = cos(PI / 36.0 * (n + 9.5) * (2 * k + 1)) as f32;
        }
        let normal = sin(PI / 36.0 * (n + 0.5)) as f32;
        state.windows[0][n] = normal;
        state.windows[1][n] = if n < 18 { normal } else if n < 24 { 1.0 }
            else if n < 30 { sin(PI / 12.0 * (n - 17.5)) as f32 } else { 0.0 };
        state.windows[3][n] = if n >= 18 { normal } else if n >= 12 { 1.0 }
            else if n >= 6 { sin(PI / 12.0 * (n - 5.5)) as f32 } else { 0.0 };
    }
    for n in 12 {
        let window = sin(PI / 12.0 * (n + 0.5));
        for k in 6 {
            state.short_basis[n][k] = (window * cos(PI / 12.0 * (n + 3.5) * (2 * k + 1))) as f32;
        }
    }
    for k in 32 {
        for n in 32 { state.synth_basis[k][n] = cos(PI / 64.0 * (2 * n + 1) * k) as f32; }
    }
    for i in 16 { state.pow43[i] = pow(i as f64, 4.0 / 3.0); }
    // The same values with the summed index outermost, so the sums for all outputs advance together.
    for n in 16 {
        for j in 16 {
            state.synth_even[n][j] = state.synth_basis[2 * j][n];
            state.synth_odd[n][j] = state.synth_basis[2 * j + 1][n];
        }
    }
    for k in 18 {
        for i in 9 {
            state.hybrid_low[k][i] = state.long_basis[i][k];
            state.hybrid_high[k][i] = state.long_basis[27 + i][k];
        }
    }
}

fn detail_mp3_stereo(h: DetailMp3Header, left_granule: DetailMp3Granule, right_granule: DetailMp3Granule, positions: i64[:], left: f32[:], right: f32[:]) {
    let widths = detail_mp3_widths(left_granule, h.rate_index);
    let bands = left_granule.bands_long + left_granule.bands_short;
    var high: i64[3] = [-1; 3];
    if h.intensity {
        var offset: i64 = 0;
        for b in bands {
            let size = widths[b];
            for value in right[offset..offset + size] {
                if value != 0.0 { high[b % 3] = b; break; }
            }
            offset += size;
        }
        if left_granule.bands_long > 0 {
            let last = max(high[0], max(high[1], high[2]));
            high = [last; 3];
        }
        let windows = if left_granule.bands_short > 0 { 3 } else { 1 };
        for i in windows {
            let top = bands - windows + i;
            let former = top - windows;
            positions[top] = if high[i] >= former { if h.mpeg1 { 3 } else { 0 } } else { positions[former] };
        }
    }

    let pan: f64[7] = [0.0, 0.21132487, 0.36602540, 0.5, 0.63397460, 0.78867513, 1.0];
    var offset: i64 = 0;
    for b in bands {
        let size = widths[b];
        let index = positions[b];
        let bound = if h.mpeg1 { 7 } else { 64 };
        if h.intensity && b > high[b % 3] && index >= 0 && index < bound {
            var l: f64 = 1.0;
            var r: f64 = 1.0;
            if h.mpeg1 { l = pan[index]; r = 1.0 - l; }
            else {
                let exponent = ((index + 1) >> 1) << (right_granule.scale_code & 1);
                let attenuation = pow(2.0, -exponent / 4.0);
                if (index & 1) == 0 { r = attenuation; } else { l = attenuation; }
            }
            let gain = if h.mid_side { 1.4142135623730951 } else { 1.0 };
            for i in offset..offset + size {
                let value = left[i] * gain;
                left[i] = (value * l) as f32;
                right[i] = (value * r) as f32;
            }
        } else if h.mid_side {
            for i in offset..offset + size {
                let l = left[i];
                let r = right[i];
                left[i] = l + r;
                right[i] = l - r;
            }
        }
        offset += size;
    }
}

fn detail_mp3_hybrid(state: DetailMp3Dsp&, chan: i64, header: DetailMp3Header, g: DetailMp3Granule, spectrum: f32[:]) {
    let long_subbands = if g.mixed { if header.rate == 8000 { 4 } else { 2 } } else { 0 };
    if g.bands_short > 0 {
        let widths = detail_mp3_widths(g, header.rate_index);
        var reordered: f32[576] = [0.0; 576];
        let beginning = long_subbands * 18;
        var source = beginning;
        for i in 0..g.bands_short / 3 {
            let count = widths[g.bands_long + i * 3];
            if source + count * 3 > spectrum.len { break; }
            for k in count {
                for w in 3 { reordered[source + k * 3 + w] = spectrum[source + w * count + k]; }
            }
            source += count * 3;
        }
        spectrum[beginning..source].move_from(reordered[beginning..source]);
    }

    let cosine: f32[8] = [0.85749293, 0.88174200, 0.94962865, 0.98331459, 0.99551782, 0.99916056, 0.99989920, 0.99999316];
    let sine:   f32[8] = [0.51449576, 0.47173197, 0.31337745, 0.18191320, 0.09457419, 0.04096558, 0.01419856, 0.00369997];
    let alias_bands = if g.bands_short == 0 { 32 } else { long_subbands };
    for band in 1..alias_bands {
        let index = band * 18;
        for i in 8 {
            let upper = spectrum[index + i];
            let lower = spectrum[index - 1 - i];
            spectrum[index + i] = upper * cosine[i] - lower * sine[i];
            spectrum[index - 1 - i] = upper * sine[i] + lower * cosine[i];
        }
    }

    for band in 32 {
        let position = band * 18;
        var time: f32[36] = [0.0; 36];
        if g.window == 2 && band >= long_subbands {
            for w in 3 {
                for i in 12 {
                    var sum: f32 = 0.0;
                    for k in 6 { sum += state.short_basis[i][k] * spectrum[position + k * 3 + w]; }
                    time[6 + w * 6 + i] += sum;
                }
            }
        } else {
            // The 36 outputs are a DCT-IV of 18 values unfolded with sign flips, so only rows 0..8 and 27..35 of the
            // basis are summed (and a band with no energy has an all-zero result).
            let window = if g.window == 2 { 0 } else { g.window };
            var energy = false;
            for k in 18 { if spectrum[position + k] != 0.0 { energy = true; break; } }
            if energy {
                var rows: f32[36] = [0.0; 36];
                var low:  f32[9]  = [0.0; 9];
                var high: f32[9]  = [0.0; 9];
                for k in 18 {
                    let value = spectrum[position + k];
                    for i in 9 {
                        low[i] += state.hybrid_low[k][i] * value;
                        high[i] += state.hybrid_high[k][i] * value;
                    }
                }
                for i in 9 {
                    rows[i] = low[i];
                    rows[27 + i] = high[i];
                }
                for i in 9 {
                    time[i] = rows[i] * state.windows[window][i];
                    time[9 + i] = -rows[8 - i] * state.windows[window][9 + i];
                    time[18 + i] = rows[35 - i] * state.windows[window][18 + i];
                    time[27 + i] = rows[27 + i] * state.windows[window][27 + i];
                }
            }
        }
        for i in 18 {
            let sum = time[i] + state.overlap[chan][position + i];
            spectrum[position + i] = if (band & i & 1) != 0 { -sum } else { sum };
            state.overlap[chan][position + i] = time[18 + i];
        }
    }
}

fn detail_mp3_synth_centers(history: const f32[:], at: i64) -> f32, f32 {
    let a = (history[at + 14 * 64] - history[at]) * 29.0
        + (history[at + 64] + history[at + 13 * 64]) * 213.0
        + (history[at + 12 * 64] - history[at + 2 * 64]) * 459.0
        + (history[at + 3 * 64] + history[at + 11 * 64]) * 2037.0
        + (history[at + 10 * 64] - history[at + 4 * 64]) * 5153.0
        + (history[at + 5 * 64] + history[at + 9 * 64]) * 6574.0
        + (history[at + 8 * 64] - history[at + 6 * 64]) * 37489.0
        + history[at + 7 * 64] * 75038.0;
    let center = at + 2;
    let b = history[center + 14 * 64] * 104.0
        + history[center + 12 * 64] * 1567.0
        + history[center + 10 * 64] * 9727.0
        + history[center + 8 * 64] * 64019.0
        - history[center + 6 * 64] * 9975.0
        - history[center + 4 * 64] * 45.0
        + history[center + 2 * 64] * 146.0
        - history[center] * 5.0;
    return clamp(a / 32768.0, -1.0, 1.0), clamp(b / 32768.0, -1.0, 1.0);
}

// Scalar polyphase synthesis. The two interleaved lanes per channel hold
// the paired time slots used by the window in the minimp3 table layout.
fn detail_mp3_synth(state: DetailMp3Dsp&, channels: i32, spectra: f32[576][:], out: f32[:]) {
    var history: f32[2112] = [0.0; 2112];
    history[..960].move_from(state.synth_history[..]);
    for channel in channels {
        for time in 18 {
            // cos(pi / 64 * (2n + 1) * k) mirrors across n -> 31 - n with the sign of k, so sum 16 pairs.
            var sums:        f32[16] = [0.0; 16];
            var differences: f32[16] = [0.0; 16];
            for n in 16 {
                let low = spectra[channel][n * 18 + time];
                let high = spectra[channel][(31 - n) * 18 + time];
                sums[n] = low + high;
                differences[n] = low - high;
            }
            var transformed: f32[32] = [0.0; 32];
            var even:        f32[16] = [0.0; 16];
            var odd:         f32[16] = [0.0; 16];
            for n in 16 {
                let total = sums[n];
                let difference = differences[n];
                for j in 16 {
                    even[j] += state.synth_even[n][j] * total;
                    odd[j] += state.synth_odd[n][j] * difference;
                }
            }
            for j in 16 {
                transformed[2 * j] = even[j];
                transformed[2 * j + 1] = odd[j];
            }
            for k in 32 { spectra[channel][k * 18 + time] = transformed[k]; }
        }
    }
    for pair in 9 {
        let time = pair * 2;
        let base = 960 + time * 64;
        let target = time * 32 * channels;
        for c in 2 {
            let source = min(c, channels - 1);
            history[base + 60 + c] = spectra[source][time + 18 * 16];
            history[base + 62 + c] = spectra[source][time];
            history[base + 124 + c] = spectra[source][time + 1 + 18 * 16];
            history[base + 126 + c] = spectra[source][time + 1];
        }
        for c in channels {
            let initial, middle = detail_mp3_synth_centers(history, base - 960 + 60 + c);
            let next_initial, next_middle = detail_mp3_synth_centers(history, base - 960 + 124 + c);
            out[target + c] = initial;
            out[target + 16 * channels + c] = middle;
            out[target + 32 * channels + c] = next_initial;
            out[target + 48 * channels + c] = next_middle;
        }
        for row in 15 {
            let i = 14 - row;
            let origin = base + 4 * i;
            for c in 2 {
                let source = min(c, channels - 1);
                history[origin + c] = spectra[source][time + 18 * (31 - i)];
                history[origin + 2 + c] = spectra[source][time + 1 + 18 * (31 - i)];
                history[origin + 64 + c] = spectra[source][time + 1 + 18 * (1 + i)];
                history[origin - 64 + 2 + c] = spectra[source][time + 18 * (1 + i)];
            }
            // The four lanes (two time slots by two channels) sit side by side in the history, so each tap is one
            // short vector operation.
            var a: f32[4] = [0.0; 4];
            var b: f32[4] = [0.0; 4];
            for k in 8 {
                let first:  f32 = DETAIL_MP3_SYNTHESIS_WINDOW[row][k * 2];
                let second: f32 = DETAIL_MP3_SYNTHESIS_WINDOW[row][k * 2 + 1];
                let sign:   f32 = if k % 2 == 0 { 1.0 } else { -1.0 };
                let near_at = origin - k * 64;
                let far_at = origin - (15 - k) * 64;
                for lane in 4 {
                    let near = history[near_at + lane];
                    let far = history[far_at + lane];
                    b[lane] += near * second + far * first;
                    a[lane] += sign * (near * first - far * second);
                }
            }
            for lane in 4 {
                let c = lane % 2;
                if c >= channels { continue; }
                let offset = target + (lane / 2) * 32 * channels + c;
                out[offset + (15 - i) * channels] = clamp(a[lane] / 32768.0, -1.0, 1.0);
                out[offset + (17 + i) * channels] = clamp(b[lane] / 32768.0, -1.0, 1.0);
            }
        }
    }
    state.synth_history[..].move_from(history[1152..]);
}
