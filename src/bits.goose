import std;

namespace gabble;

struct DetailBitReader {
    bytes: const u8[:] = [],
    byte:  i64         = 0,
    bit:   i32         = 0,
    ended: bool        = false,
}

// Read big-endian fields from a byte slice, retaining the first EOF position.
fn detail_bits(r: DetailBitReader&, width: i32) -> i64 {
    var remaining = width;
    var value: i64 = 0;
    while remaining > 0 {
        if r.byte >= r.bytes.len { r.ended = true; return 0; }
        let size = min(remaining, 8 - r.bit);
        let part = ((r.bytes[r.byte] as i64) >> (8 - r.bit - size)) & ((1 << size) - 1);
        value = (value << size) | part;
        r.bit += size;
        remaining -= size;
        if r.bit == 8 { r.bit = 0; r.byte += 1; }
    }
    return value;
}

fn detail_signed_bits(r: DetailBitReader&, width: i32) -> i64 {
    if width == 0 { return 0; }
    let sign = (1 as i64) << (width - 1);
    let value = detail_bits(r, width);
    return (value ^ sign) - sign;
}

// FLAC Rice coding uses a run of zero bits followed by a one.
fn detail_unary(r: DetailBitReader&, limit: i64) -> i64 {
    var value: i64 = 0;
    while value <= limit {
        if r.byte >= r.bytes.len { r.ended = true; return -1; }
        if r.bit == 0 && r.bytes[r.byte] == 0 {
            r.byte += 1;
            value += 8;
        } else {
            if detail_bits(r, 1) != 0 { return value; }
            value += 1;
        }
    }
    return -1;
}

fn detail_write_bits(out: u8[>..]&, used: i32&, value: i64, width: i32) {
    var remaining = width;
    while remaining > 0 {
        if used == 0 { out.push(0); }
        let size = min(remaining, 8 - used);
        let part = (value >> (remaining - size)) & ((1 << size) - 1);
        out[out.len - 1] |= (part << (8 - used - size)) as u8;
        used = (used + size) % 8;
        remaining -= size;
    }
}
