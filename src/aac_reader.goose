import .aac;
import .bits;
import .format;
import .m4a;
import .transform;
import math;
import std;

namespace gabble;

struct DetailAacReader {
    track:             DetailAacTrack = DetailAacTrack {},
    initialized:       bool           = false,
    noise:             u32            = 522075468,
    decoded:           i64            = 0,
    position:          i64            = 0,
    emitted:           i64            = 0,
    output:            f32[2048]      = [0.0; 2048],
    previous_sequence: i64[2]         = [0; 2],
    previous_shape:    i64[2]         = [0; 2],
    tail:              f32[1024][2]   = [[0.0; 1024]; 2],
    long_window:       f32[1024][2]   = [[0.0; 1024]; 2],
    short_window:      f32[128][2]    = [[0.0; 128]; 2],
    mdct_short:        i64            = 0,
    mdct_long:         i64            = 0,
    tables:            i64[24]        = [0; 24],
}

fn detail_aac_kaiser(ratio: f64, alpha: f64) -> f64 {
    let argument = ratio * (1.0 - ratio) * (alpha * PI) * (alpha * PI);
    var total: f64 = 1.0;
    var term:  f64 = 1.0;
    for i in 1..65 {
        term *= argument / (i * i);
        total += term;
        if term < total * 0.00000000000000000001 { break; }
    }
    return total;
}

fn detail_aac_windows(sine: f32[:], kbd: f32[:], alpha: f64) {
    let half = sine.len;
    var total: f64       = 0.0;
    var accum: f64[1024] = [0.0; 1024];
    for i in half + 1 {
        let r: f64 = i;
        total += detail_aac_kaiser(r / half, alpha);
        if i < half { accum[i] = total; }
    }
    for i in half {
        sine[i] = sin(PI * (i + 0.5) / (2 * half)) as f32;
        kbd[i] = sqrt(accum[i] / total) as f32;
    }
}

fn detail_aac_synthesize(reader: DetailAacReader&, c: i64, channel: const DetailAacChannel&, arena: const i64[:]) -> bool {
    let sequence = channel.info.sequence;
    let shape = channel.info.shape;
    let previous_shape = reader.previous_shape[c];
    let previous_sequence = reader.previous_sequence[c];
    let long = (sequence == 0 || sequence == 1) && (previous_sequence == 0 || previous_sequence == 3);
    var time: f32[2048] = [0.0; 2048];
    if sequence == 2 {
        for w in 8 {
            var spectrum: f32[256] = [0.0; 256];
            spectrum[..128].move_from(channel.spectrum[w * 128..(w + 1) * 128]);
            detail_inverse_mdct(spectrum, 256, arena, reader.mdct_short);
            let at = 448 + w * 128;
            let start_shape = if w == 0 { previous_shape } else { shape };
            for i in 128 {
                time[at + i] += spectrum[i] * reader.short_window[start_shape][i] / 4194304.0;
                let window = if w == 7 { 1.0 } else { reader.short_window[shape][127 - i] };
                time[at + 128 + i] += spectrum[i + 128] * window / 4194304.0;
            }
        }
    } else {
        time[..1024].move_from(channel.spectrum[..]);
        detail_inverse_mdct(time, 2048, arena, reader.mdct_long);
        for i in 2048 { time[i] /= 33554432.0; }
        if long {
            for i in 1024 { time[i] *= reader.long_window[previous_shape][i]; }
        } else {
            for i in 448 { time[i] = 0.0; }
            for i in 128 { time[448 + i] *= reader.short_window[previous_shape][i]; }
        }
    }
    // The previous block's tail, windowed, as its own array so every loop below is straight-line.
    var previous: f32[1024] = [0.0; 1024];
    let tail = reader.tail[c][..];
    if long {
        let window = reader.long_window[previous_shape][..];
        for i in 1024 { previous[i] = tail[i] * window[1023 - i]; }
    } else {
        previous[..448].move_from(tail[..448]);
        let window = reader.short_window[previous_shape][..];
        for i in 128 { previous[448 + i] = tail[448 + i] * window[127 - i]; }
    }
    var finite = true;
    let channels = reader.track.channels;
    for i in 1024 {
        let sample = previous[i] + time[i];
        finite = finite && (sample - sample == 0.0);
        reader.output[i * channels + c] = clamp(sample, -1.0, 1.0);
    }
    if !finite { return false; }
    reader.tail[c][..].move_from(time[1024..2048]);
    reader.previous_shape[c] = shape;
    reader.previous_sequence[c] = sequence;
    return true;
}

fn detail_aac_skip(bits: DetailBitReader&, size: i64) -> bool {
    let end = bits.byte * 8 + bits.bit + size;
    if size < 0 || end > bits.bytes.len * 8 { return false; }
    bits.byte = end / 8;
    bits.bit = (end % 8) as i32;
    return !bits.ended;
}

fn detail_aac_packet(packet: const u8[:], reader: DetailAacReader&, arena: i64[>..]&) -> bool {
    if !reader.initialized {
        detail_aac_windows(reader.long_window[0][..], reader.long_window[1][..], 4.0);
        detail_aac_windows(reader.short_window[0][..], reader.short_window[1][..], 6.0);
        reader.mdct_short = arena.len;
        detail_mdct_tables(256, arena);
        reader.mdct_long = arena.len;
        detail_mdct_tables(2048, arena);
        detail_aac_tables(arena, reader.tables[..]);
        reader.initialized = true;
    }
    var bits = DetailBitReader { packet, .. };
    let rate = reader.track.rate_index;
    let channels = reader.track.channels;
    var decoded: i64                 = 0;
    var blocks:  DetailAacChannel[2] = [DetailAacChannel {}; 2];
    while !bits.ended {
        let element = detail_bits(bits, 3);
        if element == 7 { break; }
        let tag = detail_bits(bits, 4);
        if element == 0 || element == 3 {
            if decoded == channels || !detail_aac_channel(bits, blocks[decoded], false, rate, reader.noise, arena[..], reader.tables[..]) { return false; }
            decoded += 1;
        } else if element == 1 {
            if decoded != 0 || channels != 2 { return false; }
            let shared = detail_bits(bits, 1) != 0;
            var masks: bool[120] = [false; 120];
            if shared {
                if !detail_aac_info(bits, rate, blocks[0].info) { return false; }
                blocks[1].info = blocks[0].info;
                let mask = detail_bits(bits, 2);
                if mask == 3 { return false; }
                for i in blocks[0].info.groups * blocks[0].info.bands {
                    masks[i] = mask == 2 || (mask == 1 && detail_bits(bits, 1) != 0);
                }
            }
            if !detail_aac_channel(bits, blocks[0], shared, rate, reader.noise, arena[..], reader.tables[..]) ||
                !detail_aac_channel(bits, blocks[1], shared, rate, reader.noise, arena[..], reader.tables[..]) { return false; }
            if shared { detail_aac_stereo(blocks[0], blocks[1], masks, rate); }
            decoded = 2;
        } else if element == 4 {
            let align = detail_bits(bits, 1) != 0;
            var count = detail_bits(bits, 8);
            if count == 255 { count += detail_bits(bits, 8); }
            if align && bits.bit != 0 && !detail_aac_skip(bits, 8 - bits.bit) { return false; }
            if !detail_aac_skip(bits, count * 8) { return false; }
        } else if element == 6 {
            let count = if tag == 15 { 14 + detail_bits(bits, 8) } else { tag };
            if count < 0 { return false; }
            if count > 0 {
                let extension = detail_bits(bits, 4);
                if extension == 13 || extension == 14 || !detail_aac_skip(bits, count * 8 - 4) { return false; }
            }
        } else {
            return false;
        }
    }
    if decoded != channels || bits.ended { return false; }
    for c in channels {
        detail_aac_apply_tns(blocks[c], rate);
        if !detail_aac_synthesize(reader, c, blocks[c], arena[..]) { return false; }
    }
    return true;
}

fn detail_read_aac(data: const u8[:], reader: DetailAacReader&, arena: i64[>..]&, out: f32[:]) -> i64, Error {
    let channels = reader.track.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidM4a); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let capacity = out.len / channels;
    var written: i64 = 0;
    while written < capacity && reader.emitted < reader.track.total {
        if reader.position == reader.decoded {
            let next = reader.track.sample * 1024;
            let at, end, error = detail_m4a_sample(data, reader.track);
            if !error.ok() { return written, error; }
            if at == end { return written, detail_error(ErrorKind.Truncated, at, "missing AAC samples"); }
            if !detail_aac_packet(data[at..end], reader, arena) { return written, detail_error(ErrorKind.InvalidM4a, at, "AAC frame"); }
            reader.decoded = 1024;
            reader.position = clamp(reader.track.skip - next, 0, 1024);
            if reader.position == reader.decoded { continue; }
        }
        let count = min(min(capacity - written, reader.decoded - reader.position), reader.track.total - reader.emitted);
        let source = reader.position * channels;
        out[written * channels..(written + count) * channels].move_from(reader.output[source..source + count * channels]);
        reader.position += count;
        reader.emitted += count;
        written += count;
    }
    return written, Error {};
}
