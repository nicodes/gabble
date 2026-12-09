import binary;
import math;
import std;

namespace gabble;

// The IMDCT of a Vorbis block is a DCT-IV of half the block size, evaluated with a complex FFT of a quarter of it.
// Per block size the twiddles and the bit-reversal order are computed once, at open, and kept in the decoder's arena
// as f64 bits: for a DCT-IV of length m (quarter q = m / 2) the layout is q pre/post twiddle pairs, then for every
// FFT stage of width 2, 4, ... q / 2 the real parts of its twiddles followed by the imaginary parts (so a stage
// reads them with unit stride), then q bit-reversed indices.
fn detail_mdct_table_size(size: i64) -> i64 {
    let quarter = size / 4;
    return quarter * 2 + quarter * 2 - 4 + quarter;
}

fn detail_mdct_tables(size: i64, arena: i64[>..]&) {
    let length = size / 2;
    let quarter = length / 2;
    for n in quarter {
        let angle = -PI * (n + 0.125) / length;
        arena.push(binary::bits_of_f64(cos(angle)) as! i64);
        arena.push(binary::bits_of_f64(sin(angle)) as! i64);
    }
    var width: i64 = 2;
    while width < quarter {
        let stride = quarter / (width * 2);
        for k in width {
            let angle = -TAU * (k * stride) / quarter;
            arena.push(binary::bits_of_f64(cos(angle)) as! i64);
        }
        for k in width {
            let angle = -TAU * (k * stride) / quarter;
            arena.push(binary::bits_of_f64(sin(angle)) as! i64);
        }
        width *= 2;
    }
    var bits: i64 = 0;
    while ((1 as i64) << bits) < quarter { bits += 1; }
    for n in quarter {
        var reversed: i64 = 0;
        for b in bits { reversed |= ((n >> b) & 1) << (bits - 1 - b); }
        arena.push(reversed);
    }
}

fn detail_f64(arena: const i64[:], at: i64) -> f64 { return binary::f64_of_bits(arena[at] as! u64); }

// In-place inverse MDCT of `size / 2` coefficients in `spectrum[..size / 2]`, producing `size` windowless samples in
// `spectrum[..size]`. `at` is the offset of this block size's tables in `arena`.
fn detail_inverse_mdct(spectrum: f32[:], size: i64, arena: const i64[:], at: i64) {
    let length = size / 2;
    let quarter = length / 2;
    let twiddles = at + quarter * 2;
    let order = twiddles + quarter * 2 - 4;
    var real: f64[..2048] = [];
    var imag: f64[..2048] = [];
    real.resize(quarter, 0.0);
    imag.resize(quarter, 0.0);
    for n in quarter {
        let a: f64 = spectrum[2 * n];
        let b: f64 = spectrum[length - 1 - 2 * n];
        let wr = detail_f64(arena, at + 2 * n);
        let wi = detail_f64(arena, at + 2 * n + 1);
        let slot = arena[order + n];
        real[slot] = a * wr - b * wi;
        imag[slot] = a * wi + b * wr;
    }
    // Width 1: the twiddle is exactly 1, so the butterfly is a sum and a difference.
    var pair: i64 = 0;
    while pair < quarter {
        let r = real[pair + 1];
        let i = imag[pair + 1];
        real[pair + 1] = real[pair] - r;
        imag[pair + 1] = imag[pair] - i;
        real[pair] += r;
        imag[pair] += i;
        pair += 2;
    }
    var width: i64 = 2;
    var table = twiddles;
    while width < quarter {
        let wr = arena[table..][..width];
        let wi = arena[table + width..][..width];
        var start: i64 = 0;
        while start < quarter {
            let lo_real = real[start..start + width];
            let lo_imag = imag[start..start + width];
            let hi_real = real[start + width..start + 2 * width];
            let hi_imag = imag[start + width..start + 2 * width];
            for k in width {
                let c = binary::f64_of_bits(wr[k] as! u64);
                let d = binary::f64_of_bits(wi[k] as! u64);
                let r = hi_real[k] * c - hi_imag[k] * d;
                let i = hi_real[k] * d + hi_imag[k] * c;
                hi_real[k] = lo_real[k] - r;
                hi_imag[k] = lo_imag[k] - i;
                lo_real[k] += r;
                lo_imag[k] += i;
            }
            start += width * 2;
        }
        table += width * 2;
        width *= 2;
    }
    // The DCT-IV values land in the first half of `spectrum`; the second half is the unfolded copy the window needs.
    var folded: f64[..4096] = [];
    folded.resize(length, 0.0);
    for k in quarter {
        let wr = detail_f64(arena, at + 2 * k);
        let wi = detail_f64(arena, at + 2 * k + 1);
        folded[2 * k] = real[k] * wr - imag[k] * wi;
        folded[length - 1 - 2 * k] = -(real[k] * wi + imag[k] * wr);
    }
    let half = length / 2;
    for n in half { spectrum[n] = folded[n + half] as f32; }
    for n in length { spectrum[half + n] = -folded[length - 1 - n] as f32; }
    for n in half { spectrum[half + length + n] = -folded[n] as f32; }
}
