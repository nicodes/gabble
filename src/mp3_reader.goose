import .mp3_pcm;
import binary;
import std;

namespace gabble;

struct DetailMp3Reader {
    metadata:    AudioInfo    = AudioInfo {},
    offset:      i64          = 0,
    end:         i64          = 0,
    decoded:     i64          = 0,
    position:    i64          = 0,
    skip:        i64          = 0,
    emitted:     i64          = 0,
    reservoir:   u8[..511]    = [],
    output:      f32[2304]    = [0.0; 2304],
    dsp:         DetailMp3Dsp = DetailMp3Dsp {},
    initialized: bool         = false,
}

fn detail_mp3_xing(frame: const u8[:], header: DetailMp3Header, reader: DetailMp3Reader&) {
    let mono = header.channels == 1;
    let side = if header.mpeg1 { if mono { 17 } else { 32 } } else { if mono { 9 } else { 17 } };
    let tag = 4 + side + (if header.crc { 2 } else { 0 });
    if frame.len - tag < 12 { return; }
    if frame[tag..tag + 4] != "Xing" && frame[tag..tag + 4] != "Info" { return; }
    let flags, _ = binary::read_u32be(frame, tag + 4);
    let count, _ = binary::read_u32be(frame, tag + 8);
    if (flags & 1) == 0 || count == 0 { return; }
    var extension = tag + 12;
    if (flags & 2) != 0 { extension += 4; }
    if (flags & 4) != 0 { extension += 100; }
    if (flags & 8) != 0 { extension += 4; }
    if extension > frame.len { return; }
    var frames = (count as i64) * (if header.mpeg1 { 1152 } else { 576 });
    if frame.len - extension >= 36 && frame[extension] != 0 {
        let at = extension + 21;
        let delay = ((frame[at] as i64) << 4) | (frame[at + 1] >> 4);
        let padding = (((frame[at + 1] as i64) & 15) << 8) | frame[at + 2];
        let skip = delay + 529;
        let tail = max(0, padding - 529);
        if skip + tail < frames { reader.skip = skip; frames -= skip + tail; }
    }
    reader.offset += frame.len;
    reader.metadata.frame_count = frames;
}

fn detail_open_mp3(data: const u8[:], offset: i64, reader: DetailMp3Reader&) -> Error {
    let header = detail_mp3_header(data, offset);
    if header.bytes == 0 { return detail_error(ErrorKind.InvalidMp3, offset, "Layer III header"); }
    var end = data.len;
    if end - offset >= 128 && data[end - 128..end - 125] == "TAG" { end -= 128; }
    if header.bytes > end - offset { return detail_error(ErrorKind.Truncated, end); }
    reader.metadata = AudioInfo { AudioFormat.Mp3, header.rate, header.channels, 0, -1 };
    reader.offset = offset;
    reader.end = end;
    detail_mp3_xing(data[offset..offset + header.bytes], header, reader);
    return Error {};
}

fn detail_mp3_frame(data: const u8[:], reader: DetailMp3Reader&) -> Error {
    let start = reader.offset;
    let header = detail_mp3_header(data[..reader.end], start);
    if reader.end - start < 4 { return detail_error(ErrorKind.Truncated, reader.end); }
    if header.bytes == 0 || header.rate != reader.metadata.sample_rate || header.channels != reader.metadata.channels {
        return detail_error(ErrorKind.InvalidMp3, start, "frame header or audio configuration change");
    }
    let end = start + header.bytes;
    if end > reader.end { return detail_error(ErrorKind.Truncated, reader.end); }
    let granules = if header.mpeg1 { 2 } else { 1 };
    var packet = DetailBitReader { data[start + 4..end], .. };
    var side: DetailMp3Granule[4] = [DetailMp3Granule {}; 4];
    let back = detail_mp3_side(packet, header, side[..granules * header.channels]);
    if packet.ended { return detail_error(ErrorKind.Truncated, end); }
    if back < 0 || back > reader.reservoir.len {
        return detail_error(ErrorKind.InvalidMp3, start, "side information or missing bit reservoir");
    }
    let payload = packet.bytes[packet.byte..];
    var work: u8[..2048] = [];
    work.append(reader.reservoir[reader.reservoir.len - back..]);
    work.append(payload);
    var main = DetailBitReader { work, .. };
    var positions: i64[40][2] = [[0; 40]; 2];
    if !reader.initialized { detail_mp3_init_dsp(reader.dsp); reader.initialized = true; }
    for g in granules {
        var spectra: f32[576][2] = [[0.0; 576]; 2];
        for c in header.channels {
            let granule = side[g * header.channels + c];
            if !detail_mp3_spectrum(main, header, granule, c, positions[c][..], reader.dsp.pow43[..], spectra[c][..]) {
                return detail_error(ErrorKind.InvalidMp3, start, "scalefactors or Huffman data");
            }
        }
        if header.channels == 2 && (header.mid_side || header.intensity) {
            detail_mp3_stereo(header, side[g * 2], side[g * 2 + 1], positions[1][..], spectra[0][..], spectra[1][..]);
        }
        for c in header.channels { detail_mp3_hybrid(reader.dsp, c, header, side[g * header.channels + c], spectra[c][..]); }
        let at = g * 576 * header.channels;
        detail_mp3_synth(reader.dsp, header.channels, spectra[..], reader.output[at..at + 576 * header.channels]);
    }
    let next = main.byte + (if main.bit == 0 { 0 } else { 1 });
    let keep = max(next, work.len - 511);
    reader.reservoir.clear();
    reader.reservoir.append(work[keep..]);
    reader.offset = end;
    reader.decoded = granules * 576;
    reader.position = 0;
    return Error {};
}

fn detail_read_mp3(data: const u8[:], reader: DetailMp3Reader&, out: f32[:]) -> i64, Error {
    let channels = reader.metadata.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidMp3); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let capacity = out.len / channels;
    let total = reader.metadata.frame_count;
    var written: i64 = 0;
    while written < capacity {
        if reader.position == reader.decoded {
            if total >= 0 && reader.emitted == total { break; }
            if reader.offset == reader.end {
                if total > reader.emitted { return written, detail_error(ErrorKind.Truncated, reader.end, "missing MP3 frames"); }
                break;
            }
            let error = detail_mp3_frame(data, reader);
            if !error.ok() { return written, error; }
            let skip = min(reader.skip, reader.decoded);
            reader.position += skip;
            reader.skip -= skip;
            if reader.position == reader.decoded { continue; }
        }
        let present = if total < 0 { reader.decoded - reader.position } else { min(reader.decoded - reader.position, total - reader.emitted) };
        let count = min(capacity - written, present);
        if count == 0 { break; }
        let source = reader.position * channels;
        out[written * channels..(written + count) * channels].move_from(reader.output[source..source + count * channels]);
        reader.position += count;
        reader.emitted += count;
        written += count;
    }
    return written, Error {};
}
