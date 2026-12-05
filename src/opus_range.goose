import .ogg;
import std;

namespace riffle;

// RFC 6716 section 4.1. Entropy symbols occupy the front of the frame
// and independent raw bits are read least-significant-bit first from the tail.
struct DetailOpusRange {
    data:     const u8[:] = [],
    front:    i64         = 0,
    tail:     i64         = 0,
    total:    i64         = 9,
    span:     i64         = 128,
    distance: i64         = 0,
    failed:   bool        = false,
}

fn detail_opus_front(r: DetailOpusRange&, count: i64) -> i64 {
    var result: i64 = 0;
    for _ in count {
        let at = r.front / 8;
        let bit = if at < r.data.len { (r.data[at] >> (7 - r.front % 8)) & 1 } else { 0 };
        result = (result << 1) | bit;
        r.front += 1;
    }
    return result;
}

fn detail_opus_normalize(r: DetailOpusRange&) {
    while r.span <= 8388608 {
        r.span <<= 8;
        r.distance = ((r.distance << 8) + 255 - detail_opus_front(r, 8)) & 2147483647;
        r.total += 8;
    }
}

fn detail_opus_range(data: const u8[:]) -> DetailOpusRange {
    var r = DetailOpusRange { data, .. };
    r.distance = 127 - detail_opus_front(r, 7);
    detail_opus_normalize(r);
    return r;
}

fn detail_opus_tell(r: const DetailOpusRange&) -> i64 { return r.total - detail_ilog(r.span); }

fn detail_opus_tell_eighths(r: const DetailOpusRange&) -> i64 {
    var log = detail_ilog(r.span);
    var radius = r.span >> (log - 16);
    for _ in 3 {
        radius = (radius * radius) >> 15;
        let bit = radius >> 16;
        log = log * 2 + bit;
        radius >>= bit;
    }
    return r.total * 8 - log;
}

fn detail_opus_raw(r: DetailOpusRange&, count: i64) -> i64 {
    var result: i64 = 0;
    for i in count {
        let at = r.data.len - 1 - r.tail / 8;
        let bit = if at >= 0 { (r.data[at] >> (r.tail % 8)) & 1 } else { 0 };
        result |= (bit as i64) << i;
        r.tail += 1;
        r.total += 1;
    }
    return result;
}

fn detail_opus_cumulative(r: const DetailOpusRange&, total: i64) -> i64 {
    return total - min(total, r.distance / (r.span / total) + 1);
}

fn detail_opus_update(r: DetailOpusRange&, low: i64, high: i64, total: i64) {
    let unit = r.span / total;
    let tail = unit * (total - high);
    r.distance -= tail;
    r.span = if low == 0 { r.span - tail } else { unit * (high - low) };
    detail_opus_normalize(r);
}

fn detail_opus_logp(r: DetailOpusRange&, probability: i64) -> bool {
    let span = r.span >> probability;
    let one = r.distance < span;
    if one { r.span = span; }
    else { r.distance -= span; r.span -= span; }
    detail_opus_normalize(r);
    return one;
}

fn detail_opus_cdf(r: DetailOpusRange&, cdf: const i64[:]) -> i64 {
    let total = cdf[cdf.len - 1];
    let value = detail_opus_cumulative(r, total);
    var low: i64 = 0;
    for i in cdf.len {
        let high = cdf[i];
        if high > value {
            detail_opus_update(r, low, high, total);
            return i;
        }
        low = high;
    }
    r.failed = true;
    return 0;
}

fn detail_opus_uint(r: DetailOpusRange&, total: i64) -> i64 {
    if total <= 1 { return 0; }
    let raw = max(0, detail_ilog(total - 1) - 8);
    let upper = ((total - 1) >> raw) + 1;
    let symbol = detail_opus_cumulative(r, upper);
    detail_opus_update(r, symbol, symbol + 1, upper);
    let value = (symbol << raw) | detail_opus_raw(r, raw);
    if value >= total { r.failed = true; return total - 1; }
    return value;
}

fn detail_opus_laplace(r: DetailOpusRange&, zero: i64, decay: i64) -> i64 {
    let total = 32768;
    let target = detail_opus_cumulative(r, total);
    var low: i64 = 0;
    var frequency = zero;
    var magnitude: i64 = 0;
    if target >= frequency {
        magnitude = 1;
        low = frequency;
        frequency = 1 + ((total - 32 - zero) * (16384 - decay) >> 15);
        while frequency > 1 && target >= low + 2 * frequency {
            low += 2 * frequency;
            frequency = 1 + ((2 * frequency - 2) * decay >> 15);
            magnitude += 1;
        }
        if frequency == 1 {
            let steps = (target - low) / 2;
            magnitude += steps;
            low += 2 * steps;
        }
        if target < low + frequency { magnitude = -magnitude; }
        else { low += frequency; }
    }
    detail_opus_update(r, low, min(total, low + frequency), total);
    return magnitude;
}
