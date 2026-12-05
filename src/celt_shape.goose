import .celt_energy;
import math;
import std;

namespace splash;

struct DetailCeltShape {
    budget: i64 = 0,
    seed:   u32 = 0,
}

struct DetailCeltBand {
    band:      i64 = 0,
    level:     i64 = 0,
    bits:      i64 = 0,
    blocks:    i64 = 1,
    fill:      i64 = 1,
    spread:    i64 = 2,
    tf:        i64 = 0,
    intensity: i64 = 0,
}

fn detail_celt_random(state: DetailCeltShape&) -> u32 {
    state.seed = (1664525 * (state.seed as i64) + 1013904223) as! u32;
    return state.seed;
}

fn detail_celt_normalize(x: f32[:], gain: f32) {
    var square: f64 = 0.0;
    for value in x { square += (value as f64) * value; }
    if square == 0.0 { return; }
    let scale = gain / sqrt(square);
    for i in x.len { x[i] = (x[i] * scale) as f32; }
}

fn detail_celt_rotation(x: f32[:], stride: i64, cosine: f32, sine: f32) {
    let pairs = x.len - stride;
    for i in pairs {
        let low = x[i];
        let high = x[i + stride];
        x[i + stride] = high * cosine + low * sine;
        x[i] = low * cosine - high * sine;
    }
    for step in max(0, pairs - stride) {
        let i = pairs - stride - 1 - step;
        let low = x[i];
        let high = x[i + stride];
        x[i + stride] = high * cosine + low * sine;
        x[i] = low * cosine - high * sine;
    }
}

fn detail_celt_spread(x: f32[:], blocks: i64, pulses: i64, spread: i64) {
    if 2 * pulses >= x.len || spread == 0 { return; }
    let factors: i64[3] = [15, 10, 5];
    let gain = x.len / (x.len + factors[spread - 1] * pulses + 0.0);
    let theta = 0.5 * gain * gain;
    let cosine = cos(PI / 2.0 * theta) as f32;
    let sine = sin(PI / 2.0 * theta) as f32;
    var stride: i64 = 0;
    if x.len >= 8 * blocks {
        stride = 1;
        while (stride * stride + stride) * blocks + blocks / 4 < x.len { stride += 1; }
    }
    let length = x.len / blocks;
    for i in blocks {
        let segment = x[i * length..(i + 1) * length];
        if stride > 0 { detail_celt_rotation(segment, stride, sine, cosine); }
        detail_celt_rotation(segment, 1, cosine, sine);
    }
}

// Signed pulse vectors are enumerated by the RFC 6716 section 4.3.4.2 recurrence.
fn detail_celt_pulses(r: DetailOpusRange&, x: f32[:], pulses: i64, blocks: i64) -> i64 {
    var counts: i64[130] = [0; 130];
    if pulses + 2 > counts.len || x.len < 2 { r.failed = true; return 0; }
    for k in 1..pulses + 2 { counts[k] = 2 * k - 1; }
    for _ in 2..x.len {
        var next: i64 = 1;
        for k in 2..pulses + 2 {
            let value = counts[k] + counts[k - 1] + next;
            counts[k - 1] = next;
            next = value;
        }
        counts[pulses + 1] = next;
    }
    let variants = counts[pulses] + counts[pulses + 1];
    if variants <= 0 || variants > 4294967295 { r.failed = true; return 0; }
    var word = detail_opus_uint(r, variants);
    var available = pulses;
    var mask: i64 = 0;
    let width = x.len / blocks;
    for i in x.len {
        let sign_at = counts[available + 1];
        let negative = word >= sign_at;
        if negative { word -= sign_at; }
        let previous = available;
        while available > 0 && counts[available] > word { available -= 1; }
        word -= counts[available];
        let magnitude = previous - available;
        x[i] = (if negative { -magnitude } else { magnitude }) as f32;
        if magnitude != 0 { mask |= 1 << (i / width); }
        var next: i64 = 0;
        for k in 1..available + 2 {
            let value = counts[k] - counts[k - 1] - next;
            counts[k - 1] = next;
            next = value;
        }
        counts[available + 1] = next;
    }
    return mask;
}

fn detail_celt_cache(band: DetailCeltBand) -> i64 {
    return DETAIL_CELT_CACHE_START[(band.level + 1) * 21 + band.band];
}

fn detail_celt_fracmul(a: i64, b: i64) -> i64 {
    return (16384 + ((a as! i16) as i64) * (b as! i16)) >> 15;
}

fn detail_celt_cos(angle: i64) -> i64 {
    let squared = (4096 + angle * angle) >> 13;
    return 32768 - squared + detail_celt_fracmul(squared, -7651 +
        detail_celt_fracmul(squared, 8277 + detail_celt_fracmul(-626, squared)));
}

fn detail_celt_logtan(sine: i64, cosine: i64) -> i64 {
    let left = detail_ilog(sine);
    let right = detail_ilog(cosine);
    let s = sine << (15 - left);
    let c = cosine << (15 - right);
    return (left - right) * 2048 + detail_celt_fracmul(s, detail_celt_fracmul(s, -2597) + 7932)
        - detail_celt_fracmul(c, detail_celt_fracmul(c, -2597) + 7932);
}

struct DetailCeltAngle {
    angle:  i64  = 0,
    cost:   i64  = 0,
    delta:  i64  = 0,
    fill:   i64  = 0,
    mid:    f32  = 0.0,
    side:   f32  = 0.0,
    invert: bool = false,
}

fn detail_celt_angle(r: DetailOpusRange&, state: const DetailCeltShape&, band: DetailCeltBand, n: i64, stereo: bool, original_blocks: i64) -> DetailCeltAngle {
    let cap = DETAIL_CELT_LOG_WIDTH[band.band] + band.level * 8;
    let offset = (cap >> 1) - (if stereo && n == 2 { 16 } else { 4 });
    let degrees = 2 * n - (if stereo && n == 2 { 2 } else { 1 });
    let resolution = min(64, min(band.bits - cap - 32, (band.bits + degrees * offset) / degrees));
    let scale: i64[8] = [16384, 17866, 19483, 21247, 23170, 25267, 27554, 30048];
    let count = if resolution < 4 || (stereo && band.band >= band.intensity) { 1 }
        else { ((scale[resolution & 7] >> (14 - (resolution >> 3))) + 1) & -2 };
    let before = detail_opus_tell_eighths(r);
    var angle: i64 = 0;
    var invert = false;
    if count == 1 {
        if stereo && band.bits > 16 && state.budget > 16 { invert = detail_opus_logp(r, 2); }
    } else {
        let middle = count / 2;
        var symbol: i64 = 0;
        if stereo && n > 2 {
            let limit = 3 * (middle + 1);
            let total = limit + middle;
            let value = detail_opus_cumulative(r, total);
            let low = if value < limit { (value / 3) * 3 } else { value };
            symbol = if value < limit { value / 3 } else { middle + 1 + value - limit };
            detail_opus_update(r, low, low + (if value < limit { 3 } else { 1 }), total);
        } else if original_blocks > 1 || stereo {
            symbol = detail_opus_uint(r, count + 1);
        } else {
            let total = (middle + 1) * (middle + 1);
            let value = detail_opus_cumulative(r, total);
            var low: i64 = 0;
            for i in count + 1 {
                let frequency = min(i, count - i) + 1;
                if value < low + frequency {
                    symbol = i;
                    detail_opus_update(r, low, low + frequency, total);
                    break;
                }
                low += frequency;
            }
        }
        angle = symbol * 16384 / count;
    }
    let cost = detail_opus_tell_eighths(r) - before;
    let mask = (1 << band.blocks) - 1;
    if angle == 0 { return DetailCeltAngle { angle, cost, -16384, band.fill & mask, 0.999969482421875, 0.0, invert }; }
    if angle == 16384 { return DetailCeltAngle { angle, cost, 16384, band.fill & (mask << band.blocks), 0.0, 0.999969482421875, invert }; }
    let mid = detail_celt_cos(angle);
    let side = detail_celt_cos(16384 - angle);
    let delta = detail_celt_fracmul((n - 1) << 7, detail_celt_logtan(side, mid));
    return DetailCeltAngle { angle, cost, delta, band.fill, (mid / 32768.0) as f32, (side / 32768.0) as f32, invert };
}

fn detail_celt_fold(x: f32[:], low: const f32[:], state: DetailCeltShape&, band: DetailCeltBand, gain: f32) -> i64 {
    let mask = (1 << band.blocks) - 1;
    let fill = band.fill & mask;
    if fill == 0 {
        for i in x.len { x[i] = 0.0; }
        return 0;
    }
    for i in x.len {
        let random = detail_celt_random(state);
        if low.len == 0 { x[i] = (random as! i32) >> 20; }
        else { x[i] = low[i] + (if (random & 32768) != 0 { 0.00390625 } else { -0.00390625 }); }
    }
    detail_celt_normalize(x, gain);
    return if low.len == 0 { mask } else { fill };
}

recursive fn detail_celt_partition(r: DetailOpusRange&, state: DetailCeltShape&, band: DetailCeltBand, x: f32[:], low: const f32[:], gain: f32) -> i64 {
    let n = x.len;
    let cache = detail_celt_cache(band);
    if band.level >= 0 && n > 2 && cache >= 0 && band.bits > DETAIL_CELT_CACHE_COST[cache + DETAIL_CELT_CACHE_COST[cache]] + 12 {
        let size = n / 2;
        var part = band;
        part.level -= 1;
        if part.blocks == 1 { part.fill = (part.fill & 1) | (part.fill << 1); }
        part.blocks = (part.blocks + 1) / 2;
        let angle = detail_celt_angle(r, state, part, size, false, band.blocks);
        let bits = max(0, part.bits - angle.cost);
        var delta = angle.delta;
        if band.blocks > 1 && angle.angle != 0 && angle.angle != 16384 {
            if angle.angle > 8192 { delta -= delta >> (4 - part.level); }
            else { delta = min(0, delta + ((size * 8) >> (5 - part.level))); }
        }
        var left = part;
        var right = part;
        left.fill = angle.fill;
        right.fill = angle.fill >> part.blocks;
        left.bits = clamp((bits - delta) / 2, 0, bits);
        right.bits = bits - left.bits;
        state.budget -= angle.cost;
        let previous = state.budget;
        let low_left = if low.len == 0 { low } else { low[..size] };
        let low_right = if low.len == 0 { low } else { low[size..] };
        var a: i64 = 0;
        var b: i64 = 0;
        if left.bits >= right.bits {
            a = detail_celt_partition(r, state, left, x[..size], low_left, gain * angle.mid);
            let excess = left.bits - (previous - state.budget);
            if excess > 24 && angle.angle != 0 { right.bits += excess - 24; }
            b = detail_celt_partition(r, state, right, x[size..], low_right, gain * angle.side);
        } else {
            b = detail_celt_partition(r, state, right, x[size..], low_right, gain * angle.side);
            let excess = right.bits - (previous - state.budget);
            if excess > 24 && angle.angle != 16384 { left.bits += excess - 24; }
            a = detail_celt_partition(r, state, left, x[..size], low_left, gain * angle.mid);
        }
        return a | (b << (band.blocks / 2));
    }
    if cache < 0 || band.bits <= 0 { return detail_celt_fold(x, low, state, band, gain); }
    let available = DETAIL_CELT_CACHE_COST[cache];
    let budget = band.bits - 1;
    var lo: i64 = 0;
    var hi = available;
    for _ in 6 {
        let middle = (lo + hi + 1) / 2;
        if DETAIL_CELT_CACHE_COST[cache + middle] >= budget { hi = middle; }
        else { lo = middle; }
    }
    let low_cost = if lo == 0 { -1 } else { DETAIL_CELT_CACHE_COST[cache + lo] };
    var selected = if budget - low_cost <= DETAIL_CELT_CACHE_COST[cache + hi] - budget { lo } else { hi };
    while selected > 0 && DETAIL_CELT_CACHE_COST[cache + selected] + 1 > state.budget { selected -= 1; }
    if selected == 0 { return detail_celt_fold(x, low, state, band, gain); }
    state.budget -= DETAIL_CELT_CACHE_COST[cache + selected] + 1;
    let pulses = if selected < 8 { selected } else { (8 + (selected & 7)) << ((selected >> 3) - 1) };
    let collapse = detail_celt_pulses(r, x, pulses, band.blocks);
    detail_celt_normalize(x, gain);
    detail_celt_spread(x, band.blocks, pulses, band.spread);
    return collapse;
}

fn detail_celt_haar(x: f32[:], count: i64, stride: i64) {
    for i in stride {
        for j in count / 2 {
            let at = i + j * stride * 2;
            let a = x[at] * 0.7071067811865476;
            let b = x[at + stride] * 0.7071067811865476;
            x[at] = a + b;
            x[at + stride] = a - b;
        }
    }
}

fn detail_celt_interleave(x: f32[:], size: i64, stride: i64, hadamard: bool, inverse: bool) {
    let order: i64[30] = [1, 0, 3, 0, 2, 1, 7, 0, 4, 3, 6, 1, 5, 2, 15, 0, 8, 7, 12, 3, 11, 4, 14, 1, 9, 6, 13, 2, 10, 5];
    var work: f32[176] = [0.0; 176];
    for i in stride {
        let j = if hadamard { order[stride - 2 + i] } else { i };
        for n in size {
            let a = n * stride + i;
            let b = j * size + n;
            if inverse { work[a] = x[b]; }
            else { work[b] = x[a]; }
        }
    }
    x.move_from(work[..x.len]);
}

fn detail_celt_sign(r: DetailOpusRange&, state: DetailCeltShape&) -> f32 {
    if state.budget < 8 { return 1.0; }
    state.budget -= 8;
    return if detail_opus_raw(r, 1) != 0 { -1.0 } else { 1.0 };
}

fn detail_celt_mono(r: DetailOpusRange&, state: DetailCeltShape&, args: DetailCeltBand, x: f32[:], low: const f32[:], fold: f32[:], gain: f32) -> i64 {
    if x.len == 1 {
        x[0] = detail_celt_sign(r, state);
        if fold.len != 0 { fold[0] = x[0]; }
        return 1;
    }
    var band = args;
    let recombine = max(0, band.tf);
    let n = x.len;
    let long = band.blocks == 1;
    var scratch: f32[176] = [0.0; 176];
    let source = scratch[..low.len];
    if low.len != 0 { source.move_from(low); }
    let interleave:   i64[16] = [0, 1, 1, 1, 2, 3, 3, 3, 2, 3, 3, 3, 2, 3, 3, 3];
    let deinterleave: i64[16] = [0, 3, 12, 15, 48, 51, 60, 63, 192, 195, 204, 207, 240, 243, 252, 255];
    for k in recombine {
        if source.len != 0 { detail_celt_haar(source, n >> k, 1 << k); }
        band.fill = interleave[band.fill & 15] | (interleave[(band.fill >> 4) & 15] << 2);
    }
    band.blocks >>= recombine;
    var width = n / band.blocks;
    var time_divide: i64 = 0;
    while width % 2 == 0 && band.tf < 0 {
        if source.len != 0 { detail_celt_haar(source, width, band.blocks); }
        band.fill |= band.fill << band.blocks;
        band.blocks <<= 1;
        width >>= 1;
        time_divide += 1;
        band.tf += 1;
    }
    let blocks = band.blocks;
    if blocks > 1 && source.len != 0 { detail_celt_interleave(source, width >> recombine, blocks << recombine, long, false); }
    var collapse = detail_celt_partition(r, state, band, x, source, gain);
    if blocks > 1 { detail_celt_interleave(x, width >> recombine, blocks << recombine, long, true); }
    for _ in time_divide {
        band.blocks >>= 1;
        width <<= 1;
        collapse |= collapse >> band.blocks;
        detail_celt_haar(x, width, band.blocks);
    }
    for k in recombine {
        collapse = deinterleave[collapse & 15];
        detail_celt_haar(x, n >> k, 1 << k);
    }
    if fold.len != 0 {
        let length: f64 = n;
        let scale = sqrt(length) as f32;
        for i in n { fold[i] = x[i] * scale; }
    }
    return collapse & ((1 << args.blocks) - 1);
}

fn detail_celt_stereo_merge(x: f32[:], y: f32[:], mid: f32) {
    var correlation: f32 = 0.0;
    var side:        f32 = 0.0;
    for i in x.len { correlation += x[i] * y[i]; side += y[i] * y[i]; }
    correlation *= mid;
    let left = mid * mid + side - 2.0 * correlation;
    let right = mid * mid + side + 2.0 * correlation;
    if left < 0.0006 || right < 0.0006 { y.move_from(x); return; }
    let left_scale = 1.0 / sqrt(left);
    let right_scale = 1.0 / sqrt(right);
    for i in x.len {
        let m = x[i] * mid;
        let s = y[i];
        x[i] = (m - s) * left_scale;
        y[i] = (m + s) * right_scale;
    }
}

fn detail_celt_stereo_band(r: DetailOpusRange&, state: DetailCeltShape&, band: DetailCeltBand, x: f32[:], y: f32[:], low: const f32[:], fold: f32[:]) -> i64 {
    if x.len == 1 {
        x[0] = detail_celt_sign(r, state);
        y[0] = detail_celt_sign(r, state);
        fold[0] = x[0];
        return 1;
    }
    let angle = detail_celt_angle(r, state, band, x.len, true, band.blocks);
    var left = band;
    var right = band;
    left.fill = angle.fill;
    right.fill = angle.fill >> band.blocks;
    let bits = max(0, band.bits - angle.cost);
    state.budget -= angle.cost;
    var mask: i64 = 0;
    if x.len == 2 {
        let side = if angle.angle == 0 || angle.angle == 16384 { 0 } else { 8 };
        left.bits = max(0, bits - side);
        left.fill = band.fill;
        state.budget -= side;
        let sign = if side > 0 && detail_opus_raw(r, 1) != 0 { -1.0 } else { 1.0 };
        let first = if angle.angle > 8192 { y } else { x };
        let second = if angle.angle > 8192 { x } else { y };
        mask = detail_celt_mono(r, state, left, first, low, fold, 1.0);
        second[0] = -sign * first[1];
        second[1] = sign * first[0];
        for i in 2 {
            let a = x[i] * angle.mid;
            let b = y[i] * angle.side;
            x[i] = a - b;
            y[i] = a + b;
        }
    } else {
        left.bits = clamp((bits - angle.delta) / 2, 0, bits);
        right.bits = bits - left.bits;
        let budget = state.budget;
        if left.bits >= right.bits {
            mask = detail_celt_mono(r, state, left, x, low, fold, 1.0);
            let extra = left.bits - (budget - state.budget);
            if extra > 24 && angle.angle != 0 { right.bits += extra - 24; }
            mask |= detail_celt_mono(r, state, right, y, low[..0], fold[..0], angle.side);
        } else {
            mask = detail_celt_mono(r, state, right, y, low[..0], fold[..0], angle.side);
            let extra = right.bits - (budget - state.budget);
            if extra > 24 && angle.angle != 16384 { left.bits += extra - 24; }
            mask |= detail_celt_mono(r, state, left, x, low, fold, 1.0);
        }
        detail_celt_stereo_merge(x, y, angle.mid);
    }
    if angle.invert { for i in y.len { y[i] = -y[i]; } }
    return mask;
}

fn detail_celt_shapes(r: DetailOpusRange&, shape: DetailCeltShape&, frame: const DetailCeltFrame&, spectrum: f32[960][:], masks: i64[21][:]) {
    let total = r.data.len * 64 - frame.collapse_bit;
    let scale = 1 << frame.lm;
    var norm:   f32[960][2] = [[0.0; 960]; 2];
    var offset: i64         = 0;
    var reused = true;
    var balance = frame.balance;
    var dual = frame.dual;
    for band in frame.end {
        let tell = detail_opus_tell_eighths(r);
        if band != 0 { balance -= tell; }
        shape.budget = total - tell - 1;
        let capacity = if band < frame.coded {
            clamp(frame.bits[band] + balance / min(3, frame.coded - band), 0, max(0, min(16383, shape.budget + 1)))
        } else { 0 };
        let start = DETAIL_CELT_EDGES[band] * scale;
        let end = DETAIL_CELT_EDGES[band + 1] * scale;
        let width = end - start;
        if (start >= width || band == 1) && (reused || offset == 0) { offset = band; }

        var effective: i64 = 0;
        var length:    i64 = 0;
        var left = (1 << frame.blocks) - 1;
        var right = left;
        if offset != 0 && (frame.spread != 3 || frame.blocks > 1 || frame.tf[band] < 0) {
            effective = max(0, DETAIL_CELT_EDGES[offset] * scale - width);
            length = width;
            left = 0;
            right = 0;
            for prior in band {
                if DETAIL_CELT_EDGES[prior + 1] * scale <= effective { continue; }
                if DETAIL_CELT_EDGES[prior] * scale >= effective + length { break; }
                left |= masks[0][prior];
                right |= masks[frame.channels - 1][prior];
            }
        }
        if dual && band == frame.intensity {
            dual = false;
            for i in start { norm[0][i] = 0.5 * (norm[0][i] + norm[1][i]); }
        }
        var request = DetailCeltBand { band, frame.lm, capacity, frame.blocks, left, frame.spread, frame.tf[band], frame.intensity };
        if dual {
            request.bits /= 2;
            masks[0][band] = detail_celt_mono(r, shape, request, spectrum[0][start..end], norm[0][effective..effective + length], norm[0][start..end], 1.0);
            request.fill = right;
            masks[1][band] = detail_celt_mono(r, shape, request, spectrum[1][start..end], norm[1][effective..effective + length], norm[1][start..end], 1.0);
        } else if frame.channels == 2 {
            request.fill |= right;
            let mask = detail_celt_stereo_band(r, shape, request, spectrum[0][start..end], spectrum[1][start..end], norm[0][effective..effective + length], norm[0][start..end]);
            masks[0][band] = mask;
            masks[1][band] = mask;
        } else {
            masks[0][band] = detail_celt_mono(r, shape, request, spectrum[0][start..end], norm[0][effective..effective + length], norm[0][start..end], 1.0);
        }
        balance += frame.bits[band] + tell;
        reused = capacity > width * 8;
    }
}
