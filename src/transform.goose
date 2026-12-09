import binary;
import math;
import std;

namespace gabble;

// The IMDCT of a Vorbis block is a DCT-IV of half the block size, evaluated with a complex FFT of a quarter of it.
// Per block size the twiddles and the bit-reversal order are computed once, at open, and kept in the decoder's arena
// as f64 bits: for a DCT-IV of length m (quarter q = m / 2) the layout is q pre/post twiddle pairs, q / 2 FFT
// twiddle pairs and q bit-reversed indices.
fn detail_mdct_table_size(size: i64) -> i64 {
    let quarter = size / 4;
    return quarter * 2 + quarter + quarter;
}

fn detail_mdct_tables(size: i64, arena: i64[>..]&) {
    let length = size / 2;
    let quarter = length / 2;
    for n in quarter {
        let angle = -PI * (n + 0.125) / length;
        arena.push(binary::bits_of_f64(cos(angle)) as! i64);
        arena.push(binary::bits_of_f64(sin(angle)) as! i64);
    }
    for j in quarter / 2 {
        let angle = -TAU * j / quarter;
        arena.push(binary::bits_of_f64(cos(angle)) as! i64);
        arena.push(binary::bits_of_f64(sin(angle)) as! i64);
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
    let order = twiddles + quarter;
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
    var width: i64 = 1;
    while width < quarter {
        let stride = quarter / (width * 2);
        var start: i64 = 0;
        while start < quarter {
            for k in width {
                let wr = detail_f64(arena, twiddles + 2 * k * stride);
                let wi = detail_f64(arena, twiddles + 2 * k * stride + 1);
                let lo = start + k;
                let hi = lo + width;
                let r = real[hi] * wr - imag[hi] * wi;
                let i = real[hi] * wi + imag[hi] * wr;
                real[hi] = real[lo] - r;
                imag[hi] = imag[lo] - i;
                real[lo] += r;
                imag[lo] += i;
            }
            start += width * 2;
        }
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
    for n in size {
        let k = n + length / 2;
        let output = if k < length { folded[k] } else if k < size { -folded[size - 1 - k] } else { -folded[k - size] };
        spectrum[n] = output as f32;
    }
}
