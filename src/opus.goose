import .celt;
import .format;
import .opus_packet;
import binary;
import math;
import std;

namespace gabble;

struct DetailOpusReader {
    ogg:      DetailOggReader = DetailOggReader {},
    codec:    DetailCeltState = DetailCeltState {},
    channels: i32             = 0,
    preskip:  i64             = 0,
    gain:     f32             = 1.0,
    total:    i64             = 0,
    decoded:  i64             = 0,
    cursor:   i64             = 0,
    output:   f32[11520]      = [0.0; 11520],
}

fn detail_open_opus(data: const u8[:], ident: const u8[:], reader: DetailOpusReader&) -> Error {
    // RFC 7845 uses a 48 kHz granule clock independent of the original input rate.
    if ident.len < 19 || ident[8] > 15 || ident[9] == 0 { return detail_error(ErrorKind.InvalidOpus, 0, "identification header"); }
    if ident[9] > 2 || ident[18] != 0 { return detail_error(ErrorKind.UnsupportedCodec, 0, "Opus channel mapping"); }
    let preskip, _ = binary::read_u16le(ident, 10);
    let gain, _ = binary::read_i16le(ident, 16);
    reader.channels = ident[9];
    reader.preskip = preskip;
    reader.gain = pow(10.0, gain / 5120.0) as f32;
    var tags: u8[>..] = [];
    let error = detail_ogg_packet(data, reader.ogg, tags);
    if !error.ok() { return error; }
    if tags.len < 16 || tags[..8] != "OpusTags" { return detail_error(ErrorKind.InvalidOpus, reader.ogg.payload, "comment header"); }
    return Error {};
}

fn detail_opus_audio(data: const u8[:], reader: DetailOpusReader&) -> Error {
    var packet: u8[>..] = [];
    let error = detail_ogg_packet(data, reader.ogg, packet);
    if !error.ok() || reader.ogg.ended { return error; }
    let layout, valid = detail_opus_packet(packet);
    if !valid { return detail_error(ErrorKind.InvalidOpus, reader.ogg.payload, "packet layout"); }
    if layout.configuration < 16 { return detail_error(ErrorKind.UnsupportedCodec, reader.ogg.payload, "Opus SILK or hybrid packet"); }
    var offset = layout.offset;
    let channels = reader.channels;
    for i in layout.frames {
        let end = offset + layout.lengths[i];
        let target = i * layout.duration * channels;
        if !detail_decode_celt(packet[offset..end], layout.configuration, layout.channels, channels,
            reader.codec, reader.output[target..target + layout.duration * channels]) {
            return detail_error(ErrorKind.InvalidOpus, reader.ogg.payload, "CELT frame");
        }
        offset = end;
    }
    let frames = layout.duration * layout.frames;
    let granule = reader.ogg.packet_granule;
    reader.decoded = frames;
    if reader.ogg.last_page && granule >= 0 {
        if granule < reader.total || granule - reader.total > frames {
            return detail_error(ErrorKind.InvalidOpus, reader.ogg.payload, "end granule position");
        }
        reader.decoded = granule - reader.total;
    }
    reader.cursor = clamp(reader.preskip - reader.total, 0, reader.decoded);
    reader.total += frames;
    return Error {};
}

fn detail_read_opus(data: const u8[:], reader: DetailOpusReader&, out: f32[:]) -> i64, Error {
    let channels = reader.channels;
    if channels == 0 { return 0, detail_error(ErrorKind.InvalidOpus); }
    if out.len % channels != 0 { return 0, detail_error(ErrorKind.InvalidBuffer); }
    let capacity = out.len / channels;
    var written: i64 = 0;
    while written < capacity {
        if reader.cursor == reader.decoded {
            let error = detail_opus_audio(data, reader);
            if !error.ok() { return written, error; }
            if reader.ogg.ended { break; }
            if reader.cursor == reader.decoded { continue; }
        }
        let count = min(capacity - written, reader.decoded - reader.cursor);
        let start = reader.cursor * channels;
        for i in count * channels {
            out[written * channels + i] = clamp(reader.output[start + i] * reader.gain, -1.0, 1.0);
        }
        written += count;
        reader.cursor += count;
    }
    return written, Error {};
}
