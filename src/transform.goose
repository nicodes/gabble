import math;

namespace riffle;

// Zero-padded, phase-shifted FFT evaluates the DCT-IV used by the IMDCT.
fn detail_inverse_mdct(spectrum: f32[:], size: i64) {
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
