import .bits;
import .errors;
import binary;
import std;

namespace riffle;

struct DetailMp4Box {
    start: i64 = 0,
    body:  i64 = 0,
    end:   i64 = 0,
}

fn detail_mp4_box(data: const u8[:], at: i64, end: i64) -> DetailMp4Box {
    if end - at < 8 { return DetailMp4Box {}; }
    let size32, _ = binary::read_u32be(data, at);
    var size:   i64 = size32;
    var header: i64 = 8;
    if size == 0 { size = end - at; }
    else if size == 1 {
        if end - at < 16 { return DetailMp4Box {}; }
        let wide, _ = binary::read_u64be(data, at + 8);
        if wide > ((end - at) as u64) { return DetailMp4Box {}; }
        size = wide as i64;
        header = 16;
    }
    if size < header || size > end - at { return DetailMp4Box {}; }
    return DetailMp4Box { at, at + header, at + size };
}

fn detail_mp4_child(data: const u8[:], parent: DetailMp4Box, kind: const u8[:]) -> DetailMp4Box {
    var at = parent.body;
    while at < parent.end {
        let child = detail_mp4_box(data, at, parent.end);
        if child.end == 0 { break; }
        if data[at + 4..at + 8] == kind { return child; }
        at = child.end;
    }
    return DetailMp4Box {};
}

fn detail_mp4_descriptor(data: const u8[:], start: i64, limit: i64, tag: u8) -> DetailMp4Box {
    if start >= limit || data[start] != tag { return DetailMp4Box {}; }
    var length: i64 = 0;
    var at = start + 1;
    for _ in 4 {
        if at >= limit { return DetailMp4Box {}; }
        let b = data[at];
        at += 1;
        length = (length << 7) | (b & 127);
        if (b & 128) == 0 {
            if length > limit - at { return DetailMp4Box {}; }
            return DetailMp4Box { start, at, at + length };
        }
    }
    return DetailMp4Box {};
}

const DETAIL_AAC_RATES: i32[13] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];

struct DetailAacTrack {
    rate_index:    i64          = 0,
    rate:          i32          = 0,
    channels:      i32          = 0,
    total:         i64          = 0,
    skip:          i64          = 0,
    samples:       i64          = 0,
    constant_size: i64          = 0,
    sizes:         DetailMp4Box = DetailMp4Box {},
    chunks:        DetailMp4Box = DetailMp4Box {},
    wide_offsets:  bool         = false,
    chunk_count:   i64          = 0,
    mapping:       DetailMp4Box = DetailMp4Box {},
    map_count:     i64          = 0,
    map_position:  i64          = 0,
    sample:        i64          = 0,
    chunk:         i64          = 0,
    position:      i64          = 0,
    remaining:     i64          = 0,
}

fn detail_mp4_config(data: const u8[:], stsd: DetailMp4Box, track: DetailAacTrack&) -> bool {
    let entry = detail_mp4_box(data, stsd.body + 8, stsd.end);
    if entry.end - entry.body < 28 || data[entry.start + 4..entry.start + 8] != "mp4a" { return false; }
    let version, _ = binary::read_u16be(data, entry.body + 8);
    if version > 1 { return false; }
    let children = entry.body + 28 + (if version == 1 { 16 } else { 0 });
    let esds = detail_mp4_child(data, DetailMp4Box { body: children, end: entry.end }, "esds");
    let es = detail_mp4_descriptor(data, esds.body + 4, esds.end, 3);
    if es.end - es.body < 3 { return false; }
    let flags = data[es.body + 2];
    var decoder = es.body + 3;
    if (flags & 128) != 0 { decoder += 2; }
    if (flags & 64) != 0 {
        if decoder >= es.end { return false; }
        decoder += 1 + data[decoder];
    }
    if (flags & 32) != 0 { decoder += 2; }
    let config = detail_mp4_descriptor(data, decoder, es.end, 4);
    if config.end - config.body < 13 || data[config.body] != 64 { return false; }
    let specific = detail_mp4_descriptor(data, config.body + 13, config.end, 5);
    if specific.end == 0 { return false; }
    var bits = DetailBitReader { data[specific.body..specific.end], .. };
    let object = detail_bits(bits, 5);
    let index = detail_bits(bits, 4);
    let explicit = if index == 15 { detail_bits(bits, 24) } else { 0 };
    let channels = detail_bits(bits, 4);
    let short_frame = detail_bits(bits, 1);
    let core_coder = detail_bits(bits, 1);
    let extension = detail_bits(bits, 1);
    if bits.ended || object != 2 || channels < 1 || channels > 2 || short_frame != 0 || core_coder != 0 || extension != 0 { return false; }
    var actual_index = index;
    if index == 15 {
        for i in DETAIL_AAC_RATES.len {
            if DETAIL_AAC_RATES[i] == explicit { actual_index = i; break; }
        }
    }
    if actual_index >= DETAIL_AAC_RATES.len { return false; }
    track.rate_index = actual_index;
    track.rate = DETAIL_AAC_RATES[actual_index];
    track.channels = channels as i32;
    return true;
}

fn detail_mp4_timescale(data: const u8[:], header: DetailMp4Box) -> i64 {
    if header.end - header.body < 16 { return 0; }
    let version = data[header.body];
    let offset = if version == 1 { 20 } else { 12 };
    if version > 1 || header.end - header.body < offset + 4 { return 0; }
    let value, _ = binary::read_u32be(data, header.body + offset);
    return value;
}

fn detail_mp4_edits(data: const u8[:], moov: DetailMp4Box, trak: DetailMp4Box, media_scale: i64, track: DetailAacTrack&) -> bool {
    let edts = detail_mp4_child(data, trak, "edts");
    let edit = detail_mp4_child(data, edts, "elst");
    if edit.end == 0 { return true; }
    if edit.end - edit.body < 20 { return false; }
    let version = data[edit.body];
    let count, _ = binary::read_u32be(data, edit.body + 4);
    let movie = detail_mp4_child(data, moov, "mvhd");
    let movie_scale = detail_mp4_timescale(data, movie);
    if version > 1 || count != 1 || movie_scale == 0 || media_scale == 0 || (version == 1 && edit.end - edit.body < 28) { return false; }
    let offset = edit.body + 8;
    var duration: i64 = 0;
    var start:    i64 = 0;
    var rate_offset = offset + 8;
    if version == 1 {
        let d, _ = binary::read_i64be(data, offset);
        let s, _ = binary::read_i64be(data, offset + 8);
        duration = d;
        start = s;
        rate_offset = offset + 16;
    } else {
        let d, _ = binary::read_u32be(data, offset);
        let s, _ = binary::read_i32be(data, offset + 4);
        duration = d;
        start = s;
    }
    let rate, _ = binary::read_u32be(data, rate_offset);
    let safe_duration = (9223372036854775807 - movie_scale) / track.rate;
    if start < 0 || duration < 0 || start > safe_duration || duration > safe_duration || rate != 65536 { return false; }
    track.skip = start * track.rate / media_scale;
    if track.skip > track.total { return false; }
    let remaining = track.total - track.skip;
    let edited = (duration * track.rate + movie_scale / 2) / movie_scale;
    // Movie timescales can round to milliseconds while stts is sample-accurate.
    let tick = (track.rate + movie_scale - 1) / movie_scale;
    track.total = if remaining - edited < tick { remaining } else { edited };
    return true;
}

fn detail_mp4_tables(data: const u8[:], stbl: DetailMp4Box, media_scale: i64, track: DetailAacTrack&) -> bool {
    track.sizes = detail_mp4_child(data, stbl, "stsz");
    track.chunks = detail_mp4_child(data, stbl, "stco");
    track.mapping = detail_mp4_child(data, stbl, "stsc");
    if track.chunks.end == 0 { track.chunks = detail_mp4_child(data, stbl, "co64"); track.wide_offsets = true; }
    if track.sizes.end - track.sizes.body < 12 || track.chunks.end - track.chunks.body < 8 || track.mapping.end - track.mapping.body < 8 { return false; }
    let size, _ = binary::read_u32be(data, track.sizes.body + 4);
    let samples, _ = binary::read_u32be(data, track.sizes.body + 8);
    let chunks, _ = binary::read_u32be(data, track.chunks.body + 4);
    let map, _ = binary::read_u32be(data, track.mapping.body + 4);
    let offset_size = if track.wide_offsets { 8 } else { 4 };
    if samples == 0 || chunks == 0 || map == 0 ||
        (size == 0 && (samples as i64) * 4 > track.sizes.end - track.sizes.body - 12) ||
        chunks * offset_size > track.chunks.end - track.chunks.body - 8 ||
        (map as i64) * 12 > track.mapping.end - track.mapping.body - 8 { return false; }
    track.constant_size = size;
    track.samples = samples;
    track.chunk_count = chunks;
    track.map_count = map;
    let times = detail_mp4_child(data, stbl, "stts");
    if times.end - times.body < 8 || media_scale == 0 { return false; }
    let entries, _ = binary::read_u32be(data, times.body + 4);
    if (entries as i64) * 8 > times.end - times.body - 8 { return false; }
    var frames:  i64 = 0;
    var packets: i64 = 0;
    for i in entries {
        let at = times.body + 8 + i * 8;
        let n, _ = binary::read_u32be(data, at);
        let width, _ = binary::read_u32be(data, at + 4);
        let budget = (9223372036854775807 as i64) / track.rate - frames;
        if width > media_scale || packets + n > samples || (width != 0 && n > budget / width) {
            return false;
        }
        packets += n;
        frames += (n as i64) * width;
    }
    if packets != samples { return false; }
    track.total = min(frames * track.rate / media_scale, track.samples * 1024);
    return true;
}

fn detail_open_m4a(data: const u8[:], track: DetailAacTrack&) -> Error {
    let root = DetailMp4Box { end: data.len };
    let moov = detail_mp4_child(data, root, "moov");
    if moov.end == 0 { return detail_error(ErrorKind.InvalidM4a, 0, "missing movie box"); }
    var at = moov.body;
    while at < moov.end {
        let trak = detail_mp4_box(data, at, moov.end);
        if trak.end == 0 { break; }
        at = trak.end;
        if data[trak.start + 4..trak.start + 8] != "trak" { continue; }
        let mdia = detail_mp4_child(data, trak, "mdia");
        let hdlr = detail_mp4_child(data, mdia, "hdlr");
        if hdlr.end - hdlr.body < 12 || data[hdlr.body + 8..hdlr.body + 12] != "soun" { continue; }
        let minf = detail_mp4_child(data, mdia, "minf");
        let stbl = detail_mp4_child(data, minf, "stbl");
        let description = detail_mp4_child(data, stbl, "stsd");
        if !detail_mp4_config(data, description, track) { continue; }
        let scale = detail_mp4_timescale(data, detail_mp4_child(data, mdia, "mdhd"));
        if !detail_mp4_tables(data, stbl, scale, track) || !detail_mp4_edits(data, moov, trak, scale, track) {
            return detail_error(ErrorKind.InvalidM4a, stbl.start, "sample tables or edit list");
        }
        return Error {};
    }
    return detail_error(ErrorKind.InvalidM4a, moov.start, "no supported AAC-LC audio track");
}

fn detail_m4a_sample(data: const u8[:], track: DetailAacTrack&) -> i64, i64, Error {
    if track.sample == track.samples { return 0, 0, Error {}; }
    if track.remaining == 0 {
        if track.chunk == track.chunk_count { return 0, 0, detail_error(ErrorKind.InvalidM4a, track.chunks.start, "missing chunk"); }
        let entry = track.mapping.body + 8;
        if track.map_position + 1 < track.map_count {
            let next, _ = binary::read_u32be(data, entry + (track.map_position + 1) * 12);
            if next == track.chunk + 1 { track.map_position += 1; }
        }
        let base = entry + track.map_position * 12;
        let first, _ = binary::read_u32be(data, base);
        let count, _ = binary::read_u32be(data, base + 4);
        let description, _ = binary::read_u32be(data, base + 8);
        if first == 0 || first > track.chunk + 1 || count == 0 || description != 1 {
            return 0, 0, detail_error(ErrorKind.InvalidM4a, base, "sample to chunk map");
        }
        let offsets = track.chunks.body + 8;
        if track.wide_offsets {
            let offset, _ = binary::read_u64be(data, offsets + track.chunk * 8);
            if offset > (data.len as u64) { return 0, 0, detail_error(ErrorKind.InvalidM4a, offsets, "chunk offset"); }
            track.position = offset as i64;
        } else {
            let offset, _ = binary::read_u32be(data, offsets + track.chunk * 4);
            track.position = offset;
        }
        track.chunk += 1;
        track.remaining = count;
    }
    var size = track.constant_size;
    if size == 0 {
        let length, _ = binary::read_u32be(data, track.sizes.body + 12 + track.sample * 4);
        size = length;
    }
    let start = track.position;
    if size == 0 || !binary::range_ok(data, start, size) { return 0, 0, detail_error(ErrorKind.Truncated, start, "AAC packet"); }
    track.position += size;
    track.remaining -= 1;
    track.sample += 1;
    return start, start + size, Error {};
}
