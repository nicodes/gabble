import .errors;
import binary;
import std;

namespace riffle;

struct DetailOggReader {
    next:           i64  = 0,
    payload:        i64  = 0,
    segment:        i64  = 0,
    segments_end:   i64  = 0,
    final_segment:  i64  = -1,
    serial:         u32  = 0,
    sequence:       i64  = 0,
    granule:        i64  = -1,
    packet_granule: i64  = -1,
    last_page:      bool = false,
    ended:          bool = false,
}

fn detail_ogg_crc(page: const u8[:]) -> u32 {
    var crc: u32 = 0;
    for i in page.len {
        let byte = if i < 22 || i >= 26 { page[i] } else { 0 };
        crc ^= (byte as u32) << 24;
        for _ in 8 {
            let feedback: u32 = if (crc & 2147483648) != 0 { 79764919 } else { 0 };
            crc = (crc << 1) ^ feedback;
        }
    }
    return crc;
}

// Ogg physical pages and packet lacing are defined in RFC 3533.
fn detail_ogg_page(data: const u8[:], reader: DetailOggReader&, continuing: bool) -> Error {
    let at = reader.next;
    if data.len - at < 27 { return detail_error(ErrorKind.Truncated, data.len); }
    if data[at..at + 4] != "OggS" || data[at + 4] != 0 {
        return detail_error(ErrorKind.InvalidOgg, at, "page header");
    }
    let flags = data[at + 5];
    let segments = data[at + 26];
    let first = reader.sequence == 0;
    let serial, _ = binary::read_u32le(data, at + 14);
    let sequence, _ = binary::read_u32le(data, at + 18);
    if flags > 7 || ((flags & 1) != 0) != continuing || ((flags & 2) != 0) != first ||
        sequence != reader.sequence || (!first && serial != reader.serial) {
        return detail_error(ErrorKind.InvalidOgg, at, "page sequence or packet continuation");
    }
    let table = at + 27;
    let payload = table + segments;
    if payload > data.len { return detail_error(ErrorKind.Truncated, data.len); }
    var length: i64 = 0;
    var final:  i64 = -1;
    for i in table..payload {
        let size = data[i];
        length += size;
        if size < 255 { final = i; }
    }
    if length > data.len - payload { return detail_error(ErrorKind.Truncated, data.len); }
    let end = payload + length;
    let crc, _ = binary::read_u32le(data, at + 22);
    if detail_ogg_crc(data[at..end]) != crc { return detail_error(ErrorKind.InvalidOgg, at + 22, "page checksum"); }
    let granule, _ = binary::read_i64le(data, at + 6);
    let last = (flags & 4) != 0;
    if granule < -1 || (last && (segments == 0 || final != payload - 1)) {
        return detail_error(ErrorKind.InvalidOgg, at, "page granule or incomplete end of stream");
    }
    reader.next = end;
    reader.payload = payload;
    reader.segment = table;
    reader.segments_end = payload;
    reader.final_segment = final;
    reader.serial = serial;
    reader.sequence += 1;
    reader.granule = granule;
    reader.last_page = last;
    return Error {};
}

fn detail_ogg_packet(data: const u8[:], reader: DetailOggReader&, packet: u8[>..]&) -> Error {
    packet.clear();
    reader.packet_granule = -1;
    while true {
        if reader.segment == reader.segments_end {
            if reader.last_page {
                if reader.next != data.len { return detail_error(ErrorKind.InvalidOgg, reader.next, "chained stream"); }
                reader.ended = true;
                break;
            }
            let error = detail_ogg_page(data, reader, packet.len != 0);
            if !error.ok() { return error; }
            if reader.segment == reader.segments_end { continue; }
        }
        let size = data[reader.segment];
        if packet.len + size > 16777216 { return detail_error(ErrorKind.TooLarge, reader.payload, "Ogg packet"); }
        packet.append(data[reader.payload..reader.payload + size]);
        reader.payload += size;
        let current = reader.segment;
        reader.segment += 1;
        if size < 255 {
            if current == reader.final_segment { reader.packet_granule = reader.granule; }
            break;
        }
    }
    return Error {};
}

struct DetailLsbReader {
    bytes:    const u8[:] = [],
    position: i64         = 0,
    ended:    bool        = false,
}

fn detail_lsb(reader: DetailLsbReader&, size: i64) -> i64 {
    if reader.position + size > reader.bytes.len * 8 { reader.ended = true; return 0; }
    var used:  i64 = 0;
    var value: i64 = 0;
    while used < size {
        let offset = reader.position % 8;
        let take = min(size - used, 8 - offset);
        value |= ((((reader.bytes[reader.position / 8] as i64) >> offset) & ((1 << take) - 1)) << used);
        reader.position += take;
        used += take;
    }
    return value;
}

fn detail_ilog(value: i64) -> i64 {
    var n = value;
    var width: i64 = 0;
    while n > 0 { width += 1; n >>= 1; }
    return width;
}
