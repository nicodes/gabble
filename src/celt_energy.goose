import .celt_tables;
import .opus_range;
import std;

namespace gabble;

struct DetailCeltFrame {
    lm:           i64      = 0,
    channels:     i64      = 1,
    end:          i64      = 21,
    coded:        i64      = 0,
    silence:      bool     = false,
    transient:    bool     = false,
    blocks:       i64      = 1,
    spread:       i64      = 2,
    trim:         i64      = 5,
    collapse_bit: i64      = 0,
    intensity:    i64      = 0,
    dual:         bool     = false,
    balance:      i64      = 0,
    pitch:        i64      = 0,
    gain:         f32      = 0.0,
    tap:          i64      = 0,
    tf:           i64[21]  = [0; 21],
    boost:        i64[21]  = [0; 21],
    cap:          i64[21]  = [0; 21],
    bits:         i64[21]  = [0; 21],
    fine:         i64[21]  = [0; 21],
    priority:     bool[21] = [false; 21],
}

fn detail_celt_width(band: i64) -> i64 { return DETAIL_CELT_EDGES[band + 1] - DETAIL_CELT_EDGES[band]; }

fn detail_celt_header(r: DetailOpusRange&, frame: DetailCeltFrame&, energy: f32[21][:]) {
    let bits = r.data.len * 8;
    let tell = detail_opus_tell(r);
    frame.silence = tell >= bits || (tell == 1 && detail_opus_logp(r, 15));
    if frame.silence { return; }
    if detail_opus_tell(r) + 16 <= bits && detail_opus_logp(r, 1) {
        let octave = detail_opus_uint(r, 6);
        frame.pitch = (16 << octave) + detail_opus_raw(r, 4 + octave) - 1;
        frame.gain = ((detail_opus_raw(r, 3) + 1) * 0.09375) as f32;
        let taps: i64[3] = [2, 3, 4];
        if detail_opus_tell(r) + 2 <= bits { frame.tap = detail_opus_cdf(r, taps); }
    }
    if frame.lm > 0 && detail_opus_tell(r) + 3 <= bits && detail_opus_logp(r, 3) {
        frame.transient = true;
        frame.blocks = 1 << frame.lm;
    }
    let intra = detail_opus_tell(r) + 3 <= bits && detail_opus_logp(r, 3);
    let predictors: i64[4] = [29440, 26112, 21248, 16384];
    let beta:       i64[4] = [30147, 22282, 12124, 6554];
    let time = (if intra { 0 } else { predictors[frame.lm] }) / 32768.0;
    let damping = (if intra { 4915 } else { beta[frame.lm] }) / 32768.0;
    let model: const i64[:] = DETAIL_CELT_ENERGY_MODEL[frame.lm * 2 + (if intra { 1 } else { 0 })][..];
    var previous: f64[2] = [0.0; 2];
    let small: i64[3] = [2, 3, 4];
    for b in frame.end {
        for c in frame.channels {
            let left = bits - detail_opus_tell(r);
            var delta: i64 = -1;
            if left >= 15 { delta = detail_opus_laplace(r, model[b * 2] << 7, model[b * 2 + 1] << 6); }
            else if left >= 2 {
                let code = detail_opus_cdf(r, small);
                delta = (code >> 1) ^ -(code & 1);
            } else if left == 1 { delta = if detail_opus_logp(r, 1) { -1 } else { 0 }; }
            let value = time * max(-9.0, energy[c][b]) + previous[c] + delta;
            energy[c][b] = value as f32;
            previous[c] += (1.0 - damping) * delta;
        }
    }
    if frame.channels == 1 { energy[1][..].move_from(energy[0][..]); }

    var logp = if frame.transient { 2 } else { 4 };
    var limit = bits;
    let reserve = frame.lm > 0 && detail_opus_tell(r) + logp + 1 <= limit;
    if reserve { limit -= 1; }
    var tf:  i64 = 0;
    var any: i64 = 0;
    for b in frame.end {
        if detail_opus_tell(r) + logp <= limit {
            if detail_opus_logp(r, logp) { tf ^= 1; }
            any |= tf;
        }
        frame.tf[b] = tf;
        logp = if frame.transient { 4 } else { 5 };
    }
    let by_mode = DETAIL_CELT_TF[frame.lm];
    let mode = if frame.transient { 4 } else { 0 };
    let selected = if reserve && by_mode[mode + any] != by_mode[mode + 2 + any] && detail_opus_logp(r, 1) { 2 } else { 0 };
    for b in frame.end { frame.tf[b] = by_mode[mode + selected + frame.tf[b]]; }

    if detail_opus_tell(r) + 4 <= bits {
        let spread: i64[4] = [7, 9, 30, 32];
        frame.spread = detail_opus_cdf(r, spread);
    }
    var dynamic_logp: i64 = 6;
    var total = bits * 8;
    for b in frame.end {
        let width = (detail_celt_width(b) << frame.lm) * frame.channels;
        let cap = (DETAIL_CELT_CAPS[21 * (2 * frame.lm + frame.channels - 1) + b] + 64) * width / 4;
        frame.cap[b] = cap;
        let quantum = min(width * 8, max(48, width));
        var p = dynamic_logp;
        while detail_opus_tell_eighths(r) + p * 8 < total && frame.boost[b] < cap {
            if !detail_opus_logp(r, p) { break; }
            frame.boost[b] += quantum;
            total -= quantum;
            p = 1;
        }
        if frame.boost[b] > 0 { dynamic_logp = max(2, dynamic_logp - 1); }
    }
    if detail_opus_tell_eighths(r) + 48 <= total {
        let trim: i64[11] = [2, 4, 9, 19, 41, 87, 109, 119, 124, 126, 128];
        frame.trim = detail_opus_cdf(r, trim);
    }
}

fn detail_celt_static(frame: const DetailCeltFrame&, level: i64, band: i64, trim: const i64[:]) -> i64 {
    if level >= 11 { return max(0, frame.cap[band] + trim[band]); }
    let bits = frame.channels * detail_celt_width(band) * DETAIL_CELT_ALLOCATION[level][band] << frame.lm >> 2;
    return if bits == 0 { 0 } else { max(0, bits + trim[band]) };
}

fn detail_celt_allocation(r: DetailOpusRange&, frame: DetailCeltFrame&, energy: f32[21][:]) {
    let lm = frame.lm;
    let channels = frame.channels;
    let floor = channels * 8;
    let end = frame.end;
    let packet_bits = r.data.len * 8;
    var total = max(0, packet_bits * 8 - detail_opus_tell_eighths(r) - 1);
    if frame.transient && lm >= 2 && total >= (lm + 2) * 8 { frame.collapse_bit = 8; total -= 8; }
    let skip = if total >= 8 { 8 } else { 0 };
    total -= skip;
    var intensity = if channels == 2 { DETAIL_CELT_LOG_ANGLES[end] } else { 0 };
    if intensity > total { intensity = 0; }
    total -= intensity;
    let dual = if intensity > 0 && total >= 8 { 8 } else { 0 };
    total -= dual;

    var threshold: i64[21] = [0; 21];
    var trim:      i64[21] = [0; 21];
    for b in end {
        let width = detail_celt_width(b);
        threshold[b] = max(floor, (3 * width << (lm + 3)) >> 4);
        trim[b] = (channels * width * (frame.trim - 5 - lm) * (end - b - 1) * (1 << (lm + 3))) >> 6;
        if width << lm == 1 { trim[b] -= floor; }
    }
    var lo: i64 = 0;
    var hi: i64 = 11;
    while hi - lo > 1 {
        let test = (lo + hi) / 2;
        var used: i64 = 0;
        var passed = false;
        for i in end {
            let b = end - 1 - i;
            let bits = detail_celt_static(frame, test, b, trim) + frame.boost[b];
            if passed || bits >= threshold[b] { passed = true; used += min(bits, frame.cap[b]); }
            else if bits >= floor { used += floor; }
        }
        if used > total { hi = test; } else { lo = test; }
    }
    var base:      i64[21] = [0; 21];
    var delta:     i64[21] = [0; 21];
    var protected: i64     = 0;
    for b in end {
        base[b] = detail_celt_static(frame, lo, b, trim) + (if lo > 0 { frame.boost[b] } else { 0 });
        delta[b] = max(0, detail_celt_static(frame, hi, b, trim) + frame.boost[b] - base[b]);
        if frame.boost[b] > 0 { protected = b; }
    }
    lo = 0;
    hi = 64;
    for _ in 6 {
        let middle = (lo + hi) / 2;
        var used: i64 = 0;
        var passed = false;
        for i in end {
            let b = end - 1 - i;
            let candidate = base[b] + (middle * delta[b] >> 6);
            if passed || candidate >= threshold[b] { passed = true; used += min(candidate, frame.cap[b]); }
            else if candidate >= floor { used += floor; }
        }
        if used > total { hi = middle; } else { lo = middle; }
    }
    var used: i64 = 0;
    var passed = false;
    for i in end {
        let b = end - 1 - i;
        var bits = base[b] + (lo * delta[b] >> 6);
        if passed || bits >= threshold[b] { passed = true; }
        else { bits = if bits >= floor { floor } else { 0 }; }
        frame.bits[b] = min(bits, frame.cap[b]);
        used += frame.bits[b];
    }

    var coded = end;
    while coded > 0 {
        let b = coded - 1;
        if b <= protected { total += skip; break; }
        let available = total - used;
        let per_bin = available / DETAIL_CELT_EDGES[coded];
        let extra = max(0, available % DETAIL_CELT_EDGES[coded] - DETAIL_CELT_EDGES[b]);
        var band_bits = frame.bits[b] + per_bin * detail_celt_width(b) + extra;
        if band_bits >= max(threshold[b], floor + 8) {
            if detail_opus_logp(r, 1) { break; }
            used += 8;
            band_bits -= 8;
        }
        used -= frame.bits[b] + intensity;
        if intensity > 0 { intensity = DETAIL_CELT_LOG_ANGLES[b]; }
        frame.bits[b] = if band_bits >= floor { floor } else { 0 };
        used += frame.bits[b] + intensity;
        coded -= 1;
    }
    frame.coded = coded;
    frame.intensity = if intensity > 0 { detail_opus_uint(r, coded + 1) } else { 0 };
    if frame.intensity == 0 { total += dual; }
    else if dual != 0 { frame.dual = detail_opus_logp(r, 1); }

    let unused = total - used;
    let per_bin = unused / DETAIL_CELT_EDGES[coded];
    var remainder = unused - per_bin * DETAIL_CELT_EDGES[coded];
    var balance: i64 = 0;
    for band in coded {
        let width = detail_celt_width(band);
        let covered = min(remainder, width);
        remainder -= covered;
        let n = width << lm;
        var bits = frame.bits[band] + per_bin * width + covered + balance;
        var overflow: i64 = 0;
        if n == 1 {
            overflow = max(0, bits - floor);
            bits -= overflow;
            frame.priority[band] = true;
        } else {
            overflow = max(0, bits - frame.cap[band]);
            bits -= overflow;
            let coupled = channels == 2 && n > 2 && !frame.dual && band < frame.intensity;
            let denominator = channels * n + (if coupled { 1 } else { 0 });
            let logarithm = denominator * (DETAIL_CELT_LOG_WIDTH[band] + lm * 8);
            var offset = (logarithm >> 1) - denominator * 21;
            if n == 2 { offset += denominator * 2; }
            if bits + offset < denominator * 16 { offset += logarithm >> 2; }
            else if bits + offset < denominator * 24 { offset += logarithm >> 3; }
            let refined = max(0, (bits + offset + denominator * 4) / (denominator * 8));
            let fine = min(8, min(refined, bits / floor));
            frame.fine[band] = fine;
            frame.priority[band] = fine * denominator * 8 >= bits + offset;
            bits -= fine * floor;
        }
        if overflow > 0 {
            let extra = min(overflow / floor, 8 - frame.fine[band]);
            frame.fine[band] += extra;
            frame.priority[band] = extra * floor >= overflow - balance;
            overflow -= extra * floor;
        }
        frame.bits[band] = bits;
        balance = overflow;
    }
    frame.balance = balance;
    for b in coded..end {
        frame.fine[b] = frame.bits[b] / floor;
        frame.priority[b] = frame.fine[b] < 1;
        frame.bits[b] = 0;
    }
    for b in end {
        let fine = frame.fine[b];
        if fine == 0 { continue; }
        for c in channels {
            let value = (detail_opus_raw(r, fine) + 0.5) / (1 << fine) - 0.5;
            energy[c][b] += value as f32;
        }
    }
}

fn detail_celt_end_energy(r: DetailOpusRange&, frame: const DetailCeltFrame&, energy: f32[21][:]) {
    var bits = r.data.len * 8 - detail_opus_tell(r);
    for pass in 2 {
        for b in frame.end {
            if bits < frame.channels { return; }
            if frame.fine[b] >= 8 || frame.priority[b] != (pass == 1) { continue; }
            for c in frame.channels {
                let value = (detail_opus_raw(r, 1) - 0.5) / (1 << (frame.fine[b] + 1));
                energy[c][b] += value as f32;
                bits -= 1;
            }
        }
    }
}
