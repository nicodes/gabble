import .vorbis_pcm;
import .transform;
import .format;
import binary;
import math;
import std;

namespace gabble;

struct DetailVorbisReader {
    ogg:           DetailOggReader   = DetailOggReader {},
    setup:         DetailVorbisSetup = DetailVorbisSetup {},
    metadata:      AudioInfo         = AudioInfo {},
    overlap_at:    i64               = 0,
    output_at:     i64               = 0,
    previous_size: i64               = 0,
    decoded:       i64               = 0,
    position:      i64               = 0,
    emitted:       i64               = 0,
    window_at:     i64               = 0,
}

fn detail_vorbis_header(packet: const u8[:], kind: u8) -> bool {
    return packet.len >= 7 && packet[0] == kind && packet[1..7] == "vorbis";
}

fn detail_open_vorbis(data: const u8[:], ident: const u8[:], reader: DetailVorbisReader&, arena: i64[>..]&) -> Error {
    if ident.len < 30 { return detail_error(ErrorKind.InvalidVorbis, 0, "identification header"); }
    let version, _ = binary::read_u32le(ident, 7);
    let rate, _ = binary::read_u32le(ident, 12);
    let channels = ident[11] as i64;
    let low = ident[28] & 15;
    let high = ident[28] >> 4;
    if version != 0 || rate == 0 || rate > 2147483647 || channels == 0 || channels > 8 ||
        low < 6 || high < low || high > 13 || (ident[29] & 1) == 0 {
        return detail_error(ErrorKind.InvalidVorbis, 0, "channel count, rate, or block size");
    }
    reader.setup.channels = channels;
    reader.setup.short_size = (1 as i64) << low;
    reader.setup.long_size = (1 as i64) << high;
    var packet: u8[>..] = [];
    var error = detail_ogg_packet(data, reader.ogg, packet);
    if !error.ok() { return error; }
    if !detail_vorbis_header(packet, 3) { return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "comment header"); }
    error = detail_ogg_packet(data, reader.ogg, packet);
    if !error.ok() { return error; }
    if !detail_vorbis_header(packet, 5) || !detail_vorbis_setup(packet[7..], reader.setup, arena) {
        return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "setup header or unsupported feature");
    }
    reader.metadata = AudioInfo { AudioFormat.Vorbis, rate as i32, channels as i32, 0, -1 };
    reader.overlap_at = arena.len;
    reader.output_at = arena.len + channels * reader.setup.long_size / 2;
    let workspace = reader.output_at - reader.overlap_at;
    for _ in workspace * 2 { arena.push(0); }
    // Window slopes for the two block sizes, one table each, so no sine is evaluated per sample. They sit in the arena
    // as f32 bits after the overlap and output workspace.
    reader.setup.mdct_short = arena.len;
    detail_mdct_tables(reader.setup.short_size, arena);
    reader.setup.mdct_long = arena.len;
    if reader.setup.long_size != reader.setup.short_size { detail_mdct_tables(reader.setup.long_size, arena); }
    else { reader.setup.mdct_long = reader.setup.mdct_short; }
    reader.setup.floor_gains = arena.len;
    for v in 1024 { arena.push(binary::bits_of_f32(pow(10.0, (v - 255) * (7.0 / 256.0)) as f32)); }
    reader.window_at = arena.len;
    for i in reader.setup.short_size / 2 { arena.push(binary::bits_of_f32(detail_vorbis_window(i, reader.setup.short_size / 2))); }
    for i in reader.setup.long_size / 2 { arena.push(binary::bits_of_f32(detail_vorbis_window(i, reader.setup.long_size / 2))); }
    return Error {};
}

fn detail_vorbis_spectral(bits: DetailLsbReader&, setup: const DetailVorbisSetup&, map: const DetailVorbisMap&, arena: const i64[:], spectra: f32[8192][:], size: i64) -> bool {
    let channels = setup.channels;
    var y:             i16[250][8] = [[0; 250]; 8];
    var floor_present: bool[8]     = [false; 8];
    for c in channels {
        let floor = map.floor[map.channel_map[c]];
        let present, valid = detail_vorbis_floor_packet(bits, setup.floors[floor], setup, arena, y[c][..]);
        if !valid { return false; }
        floor_present[c] = present;
    }
    var active = floor_present;
    for i in map.coupling {
        let m = map.magnitude[i];
        let a = map.angle[i];
        if active[m] || active[a] { active[m] = true; active[a] = true; }
    }
    for submap in map.submaps {
        var selected: i64[..8] = [];
        for c in channels {
            if map.channel_map[c] == submap { selected.push(c); }
        }
        if !detail_vorbis_residues(bits, setup, setup.residues[map.residue[submap]], arena, spectra, selected[..], active[..], size / 2) {
            return false;
        }
    }
    for i in map.coupling {
        let step = map.coupling - 1 - i;
        let m = map.magnitude[step];
        let a = map.angle[step];
        let magnitudes = spectra[m][..size / 2];
        let angles = spectra[a][..size / 2];
        for j in size / 2 {
            let magnitude = magnitudes[j];
            let angle = angles[j];
            let positive = magnitude > 0.0;
            let up = angle > 0.0;
            // Square polar coupling as selects, so the loop has no branches.
            angles[j] = if up { if positive { magnitude - angle } else { magnitude + angle } } else { magnitude };
            magnitudes[j] = if up { magnitude } else if positive { magnitude + angle } else { magnitude - angle };
        }
    }
    for c in channels {
        if floor_present[c] {
            let floor = map.floor[map.channel_map[c]];
            if !detail_vorbis_render_floor(setup.floors[floor], y[c][..], spectra[c][..size / 2], arena, setup.floor_gains) { return false; }
            detail_inverse_mdct(spectra[c][..], size, arena, if size == setup.short_size { setup.mdct_short } else { setup.mdct_long });
        } else {
            for i in size { spectra[c][i] = 0.0; }
        }
    }
    return true;
}

fn detail_vorbis_window(index: i64, size: i64) -> f32 {
    let inner = sin(PI / 2.0 * (index + 0.5) / size);
    return sin(PI / 2.0 * inner * inner) as f32;
}

fn detail_vorbis_frame(data: const u8[:], reader: DetailVorbisReader&, arena: i64[:], spectra: f32[8192][:]) -> Error {
    var packet: u8[>..] = [];
    let error = detail_ogg_packet(data, reader.ogg, packet);
    if !error.ok() || reader.ogg.ended { return error; }
    var bits = DetailLsbReader { packet, .. };
    if detail_lsb(bits, 1) != 0 { return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "audio packet type"); }
    let mode = detail_lsb(bits, detail_ilog(reader.setup.modes - 1));
    if mode >= reader.setup.modes { return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "audio mode"); }
    let large = reader.setup.long_mode[mode];
    let size = if large { reader.setup.long_size } else { reader.setup.short_size };
    let half = size / 2;
    let previous_short = large && detail_lsb(bits, 1) == 0;
    let following_short = large && detail_lsb(bits, 1) == 0;
    let left_block = if previous_short { reader.setup.short_size } else { size };
    let right_block = if following_short { reader.setup.short_size } else { size };
    let left_half = left_block / 4;
    let right_half = right_block / 4;
    let left_slope = arena[reader.window_at + (if left_block == reader.setup.short_size { 0 } else { reader.setup.short_size / 2 })..][..left_block / 2];
    let right_slope = arena[reader.window_at + (if right_block == reader.setup.short_size { 0 } else { reader.setup.short_size / 2 })..][..right_block / 2];
    if bits.ended { return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "packet header"); }

    // The spectrum buffer lives across frames: residues accumulate into the first half of each channel, so only that
    // half is cleared. Everything past it is rewritten by the transform before it is read.
    for c in reader.setup.channels {
        for i in half { spectra[c][i] = 0.0; }
    }
    if !detail_vorbis_spectral(bits, reader.setup, reader.setup.maps[reader.setup.mapping[mode]], arena, spectra, size) {
        return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "floor or residue");
    }
    let distance = if reader.previous_size == 0 { 0 } else { (reader.previous_size + size) / 4 };
    let channels = reader.setup.channels;
    let channel_order: u8[8][8] = [
        [0; 8], [0, 1, 0, 0, 0, 0, 0, 0], [0, 2, 1, 0, 0, 0, 0, 0], [0, 1, 2, 3, 0, 0, 0, 0],
        [0, 2, 1, 3, 4, 0, 0, 0], [0, 2, 1, 5, 3, 4, 0, 0], [0, 2, 1, 6, 5, 3, 4, 0], [0, 2, 1, 7, 5, 6, 3, 4],
    ];
    let lead = half - distance;
    let first_end = clamp(size / 4 - left_half - lead, 0, distance);
    let second_end = clamp(size / 4 + left_half - lead, first_end, distance);
    let direct_end = clamp(3 * size / 4 - right_half - half, 0, half);
    let window_end = clamp(3 * size / 4 + right_half - half, direct_end, half);
    var finite = true;
    for c in channels {
        let source = channel_order[channels - 1][c];
        let overlap = reader.overlap_at + c * reader.setup.long_size / 2;
        let spectrum = spectra[source][..size];
        let tail = arena[overlap..][..reader.setup.long_size / 2];
        let output = reader.output_at + c;
        // The overlap buffer is zero past the previous block's half, so the previous half can be added unconditionally.
        // First segment: the window has not started yet and only the previous block contributes.
        for i in first_end {
            let sample = binary::f32_of_bits(tail[i] as u32);
            finite = finite && (sample - sample == 0.0);
            arena[output + i * channels] = binary::bits_of_f32(clamp(sample, -1.0, 1.0));
        }
        // Second segment: the rising slope of the current block.
        let slope = left_slope[..left_block / 2];
        for i in first_end..second_end {
            let sample = binary::f32_of_bits(tail[i] as u32) + spectrum[i + lead] * binary::f32_of_bits(slope[i + lead - (size / 4 - left_half)] as u32);
            finite = finite && (sample - sample == 0.0);
            arena[output + i * channels] = binary::bits_of_f32(clamp(sample, -1.0, 1.0));
        }
        // Third segment: past the slope the block is used as is.
        for i in second_end..distance {
            let sample = binary::f32_of_bits(tail[i] as u32) + spectrum[i + lead];
            finite = finite && (sample - sample == 0.0);
            arena[output + i * channels] = binary::bits_of_f32(clamp(sample, -1.0, 1.0));
        }
        // New overlap: the block's second half, with the falling slope, and zeros past it.
        let end = 3 * size / 4 + right_half;
        let falling = right_slope[..right_block / 2];
        for i in direct_end { tail[i] = binary::bits_of_f32(spectrum[i + half]); }
        for i in direct_end..window_end {
            tail[i] = binary::bits_of_f32(spectrum[i + half] * binary::f32_of_bits(falling[end - (i + half) - 1] as u32));
        }
        for i in window_end..tail.len { tail[i] = 0; }
    }
    if !finite { return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "non-finite sample"); }
    reader.decoded = distance;
    let granule = reader.ogg.packet_granule;
    if reader.ogg.last_page && granule >= 0 {
        if granule < reader.emitted || granule - reader.emitted > distance {
            return detail_error(ErrorKind.InvalidVorbis, reader.ogg.payload, "end granule position");
        }
        reader.decoded = granule - reader.emitted;
    }
    reader.previous_size = size;
    reader.position = 0;
    return Error {};
}

fn detail_read_vorbis(data: const u8[:], reader: DetailVorbisReader&, arena: i64[:], out: f32[:]) -> i64, Error {
    let channels = reader.setup.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidVorbis); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let capacity = out.len / channels;
    var written: i64          = 0;
    var spectra: f32[8192][8] = [[0.0; 8192]; 8];
    while written < capacity {
        if reader.position == reader.decoded {
            let error = detail_vorbis_frame(data, reader, arena, spectra[..]);
            if !error.ok() { return written, error; }
            if reader.ogg.ended { break; }
            if reader.decoded == 0 { continue; }
        }
        let count = min(capacity - written, reader.decoded - reader.position);
        let source = reader.output_at + reader.position * channels;
        for i in count * channels { out[written * channels + i] = binary::f32_of_bits(arena[source + i] as u32); }
        reader.position += count;
        reader.emitted += count;
        written += count;
    }
    return written, Error {};
}
