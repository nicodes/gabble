import std;

namespace splash;

struct DetailOpusPacket {
    configuration: i64     = 0,
    channels:      i64     = 0,
    duration:      i64     = 0,
    frames:        i64     = 0,
    offset:        i64     = 0,
    lengths:       i64[48] = [0; 48],
}

fn detail_opus_size(packet: const u8[:], position: i64&, end: i64) -> i64 {
    if position >= end { return -1; }
    let first = packet[position];
    position += 1;
    if first < 252 { return first; }
    if position >= end { return -1; }
    let length = first + ((packet[position] as i64) * 4);
    position += 1;
    return length;
}

fn detail_opus_packet(packet: const u8[:]) -> DetailOpusPacket, bool {
    var info = DetailOpusPacket {};
    if packet.len == 0 { return info, false; }
    let toc = packet[0];
    let config = (toc >> 3) as i64;
    info.configuration = config;
    info.channels = if (toc & 4) == 0 { 1 } else { 2 };
    let silk_lengths: i64[4] = [480, 960, 1920, 2880];
    info.duration = if config < 12 { silk_lengths[config % 4] }
        else if config < 16 { 480 << (config % 2) } else { 120 << (config % 4) };
    let code = toc & 3;
    var offset: i64 = 1;
    var end = packet.len;
    var variable = code == 2;
    if code == 3 {
        if end < 2 { return info, false; }
        let flags = packet[1];
        info.frames = flags & 63;
        variable = (flags & 128) != 0;
        offset = 2;
        if (flags & 64) != 0 {
            while true {
                if offset >= end { return info, false; }
                let padding = packet[offset];
                offset += 1;
                end -= if padding == 255 { 254 } else { padding };
                if padding != 255 { break; }
            }
        }
    } else { info.frames = if code == 0 { 1 } else { 2 }; }
    if offset > end || info.frames == 0 || info.frames > 48 || info.frames * info.duration > 5760 { return info, false; }
    if variable {
        var sum: i64 = 0;
        for i in info.frames - 1 {
            let size = detail_opus_size(packet, offset, end);
            if size < 0 { return info, false; }
            info.lengths[i] = size;
            sum += size;
        }
        let last = end - offset - sum;
        if last < 0 || last > 1275 { return info, false; }
        info.lengths[info.frames - 1] = last;
    } else {
        if (end - offset) % info.frames != 0 { return info, false; }
        let size = (end - offset) / info.frames;
        if size > 1275 { return info, false; }
        for i in info.frames { info.lengths[i] = size; }
    }
    info.offset = offset;
    return info, true;
}
