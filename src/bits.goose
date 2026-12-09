import binary;
import std;

namespace gabble;

struct DetailBitReader {
    bytes: const u8[:] = [],
    byte:  i64         = 0,
    bit:   i32         = 0,
    ended: bool        = false,
}

// Eight bytes from `at` as one big-endian word. The slice check happens once, so the compiler can fold the eight loads.
fn detail_be64(bytes: const u8[:], at: i64) -> u64 {
    let w = bytes[at..at + 8];
    return (w[0] as u64 << 56) | (w[1] as u64 << 48) | (w[2] as u64 << 40) | (w[3] as u64 << 32) |
        (w[4] as u64 << 24) | (w[5] as u64 << 16) | (w[6] as u64 << 8) | w[7];
}

// Read big-endian fields from a byte slice, retaining the first EOF position. With eight bytes in hand the field comes
// out of one 64-bit load; only the last bytes of the input take the bytewise path, which keeps the exact EOF position.
fn detail_bits(r: DetailBitReader&, width: i32) -> i64 {
    let used = r.bit + width;
    if used <= 8 && width > 0 && r.byte < r.bytes.len {
        let part = ((r.bytes[r.byte] as i64) >> (8 - used)) & ((1 << width) - 1);
        r.bit = used & 7;
        r.byte += used >> 3;
        return part;
    }
    if width > 0 && width <= 56 && r.byte + 8 <= r.bytes.len {
        let window = detail_be64(r.bytes, r.byte) << (r.bit as u64);
        let total = r.bit + width;
        r.byte += (total >> 3);
        r.bit = total & 7;
        return (window >> ((64 - width) as u64)) as i64;
    }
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

// FLAC Rice coding uses a run of zero bits followed by a one. The first set bit comes from a count of leading zeros;
// a run that crosses the limit or the end of the input takes the bitwise path, which reports the exact position.
fn detail_unary(r: DetailBitReader&, limit: i64) -> i64 {
    if r.byte + 8 <= r.bytes.len {
        let window = detail_be64(r.bytes, r.byte) << (r.bit as u64);
        if window != 0 {
            let zeros = clz(window);
            if zeros <= limit {
                let total = r.bit + zeros as i32 + 1;
                r.byte += (total >> 3);
                r.bit = total & 7;
                return zeros;
            }
        }
    }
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
