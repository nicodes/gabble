import .ogg;
import binary;
import math;
import std;

namespace gabble;

const DETAIL_VORBIS_TABLE_LIMIT: i64 = 4194304;

struct DetailVorbisBook {
    root:          i64  = 0,
    dimensions:    i64  = 0,
    lookup:        i64  = 0,
    base:          i64  = 0,
    lookup_values: i64  = 0,
    minimum:       f64  = 0.0,
    step:          f64  = 0.0,
    sequence:      bool = false,
    table:         i64  = 0,
    table_bits:    i64  = 0,
    values:        i64  = 0,
}

struct DetailVorbisFloor {
    partitions: i64        = 0,
    classes:    u8[31]     = [0; 31],
    dimensions: u8[16]     = [0; 16],
    subclasses: u8[16]     = [0; 16],
    master:     u8[16]     = [0; 16],
    books:      i16[8][16] = [[-1; 8]; 16],
    multiplier: i64        = 0,
    points:     i64        = 0,
    x:          i16[250]   = [0; 250],
    sorted:     u8[250]    = [0; 250],
    low:        u8[250]    = [0; 250],
    high:       u8[250]    = [0; 250],
}

struct DetailVorbisResidue {
    kind:      i64        = 0,
    start:     i64        = 0,
    end:       i64        = 0,
    partition: i64        = 0,
    classes:   i64        = 0,
    classbook: i64        = 0,
    books:     i16[8][64] = [[-1; 8]; 64],
}

struct DetailVorbisMap {
    submaps:     i64     = 0,
    coupling:    i64     = 0,
    magnitude:   u8[256] = [0; 256],
    angle:       u8[256] = [0; 256],
    channel_map: u8[8]   = [0; 8],
    floor:       u8[16]  = [0; 16],
    residue:     u8[16]  = [0; 16],
}

struct DetailVorbisSetup {
    short_size:  i64                     = 0,
    long_size:   i64                     = 0,
    channels:    i64                     = 0,
    mdct_short:  i64                     = 0,
    mdct_long:   i64                     = 0,
    floor_gains: i64                     = 0,
    modes:       i64                     = 0,
    long_mode:   bool[64]                = [false; 64],
    mapping:     u8[64]                  = [0; 64],
    books:       DetailVorbisBook[256]   = [DetailVorbisBook {}; 256],
    floors:      DetailVorbisFloor[64]   = [DetailVorbisFloor {}; 64],
    residues:    DetailVorbisResidue[64] = [DetailVorbisResidue {}; 64],
    maps:        DetailVorbisMap[64]     = [DetailVorbisMap {}; 64],
}

// Vorbis assigns the lowest available prefix in entry order, even when
// a later entry has a shorter length than an earlier entry.
fn detail_vorbis_code(length: i64, entry: i64, available: i64[:], first: bool, tree: i64[>..]&, root: i64) -> bool {
    var code: i64 = 0;
    if first {
        for i in 1..length + 1 { available[i] = (1 as i64) << (32 - i); }
    } else {
        var i = length;
        while i > 0 && available[i] == 0 { i -= 1; }
        if i == 0 { return false; }
        code = available[i];
        available[i] = 0;
        for next in i + 1..length + 1 { available[next] = code + ((1 as i64) << (32 - next)); }
    }
    var node = root;
    for depth in 1..length {
        let edge = node + ((code >> (32 - depth)) & 1);
        if tree[edge] < 0 { return false; }
        if tree[edge] == 0 {
            if tree.len > DETAIL_VORBIS_TABLE_LIMIT - 2 { return false; }
            tree[edge] = tree.len;
            tree.push(0);
            tree.push(0);
        }
        node = tree[edge];
    }
    let edge = node + ((code >> (32 - length)) & 1);
    if tree[edge] != 0 { return false; }
    tree[edge] = -entry - 1;
    return true;
}

fn detail_vorbis_float(raw: i64) -> f64 {
    let mantissa = raw & 2097151;
    let exponent = (raw >> 21) & 1023;
    let sign = if (raw & 2147483648) != 0 { -1.0 } else { 1.0 };
    let power: f64 = exponent - 788;
    return sign * mantissa * pow(2.0, power);
}

fn detail_vorbis_power_within(base: i64, exponent: i64, max_value: i64) -> bool {
    var power: i64 = 1;
    for _ in exponent {
        if power > max_value / base { return false; }
        power *= base;
    }
    return true;
}

// A table over the next up to 10 stream bits (first bit lowest) that resolves a code in one lookup: entry `symbol << 8 | length`
// for codes that fit, 0 for longer or unassigned ones, which take the tree walk.
fn detail_vorbis_table(book: DetailVorbisBook&, arena: i64[>..]&, longest: i64) {
    let bits = min(longest, 10);
    if bits == 0 { return; }
    book.table = arena.len;
    book.table_bits = bits;
    for index in (1 as i64) << bits { arena.push(0); }
    for index in (1 as i64) << bits {
        var node = book.root;
        for k in bits {
            let next = arena[node + ((index >> k) & 1)];
            if next < 0 { arena[book.table + index] = ((-next - 1) << 8) | (k + 1); break; }
            if next == 0 { break; }
            node = next;
        }
    }
}

// Expand the lookup into one f64 per entry and dimension, `value * step + minimum`, so a vector read is a table load
// instead of a division chain; very large books keep the on-the-fly path.
fn detail_vorbis_expand(book: DetailVorbisBook&, arena: i64[>..]&, entries: i64) {
    if entries * book.dimensions > 262144 { return; }
    book.values = arena.len;
    for entry in entries {
        var rank = entry;
        for d in book.dimensions {
            var index = entry * book.dimensions + d;
            if book.lookup == 1 {
                let quotient = rank / book.lookup_values;
                index = rank - quotient * book.lookup_values;
                rank = quotient;
            }
            arena.push(binary::bits_of_f64(arena[book.base + index] * book.step + book.minimum) as! i64);
        }
    }
}

fn detail_vorbis_book(bits: DetailLsbReader&, book: DetailVorbisBook&, arena: i64[>..]&) -> bool {
    if detail_lsb(bits, 24) != 5653314 { return false; }
    let dimensions = detail_lsb(bits, 16);
    let entries = detail_lsb(bits, 24);
    if dimensions == 0 || entries == 0 || arena.len > DETAIL_VORBIS_TABLE_LIMIT - 2 { return false; }
    book.dimensions = dimensions;
    book.root = arena.len;
    arena.push(0);
    arena.push(0);
    var available: i64[33] = [0; 33];
    var first = true;
    var longest: i64 = 0;
    if detail_lsb(bits, 1) != 0 {
        var length = detail_lsb(bits, 5) + 1;
        var entry: i64 = 0;
        while entry < entries {
            if length > 32 || bits.ended { return false; }
            let count = detail_lsb(bits, detail_ilog(entries - entry));
            if bits.ended || count > entries - entry { return false; }
            for i in entry..entry + count {
                if !detail_vorbis_code(length, i, available, first, arena, book.root) { return false; }
                first = false;
                longest = max(longest, length);
            }
            entry += count;
            length += 1;
        }
    } else {
        let sparse = detail_lsb(bits, 1) != 0;
        for i in entries {
            if sparse && detail_lsb(bits, 1) == 0 {
                if bits.ended { return false; }
                continue;
            }
            let length = detail_lsb(bits, 5) + 1;
            if bits.ended || !detail_vorbis_code(length, i, available, first, arena, book.root) { return false; }
            first = false;
            longest = max(longest, length);
        }
    }
    detail_vorbis_table(book, arena, longest);
    book.lookup = detail_lsb(bits, 4);
    if book.lookup == 0 { return !bits.ended; }
    if book.lookup > 2 { return false; }
    book.minimum = detail_vorbis_float(detail_lsb(bits, 32));
    book.step = detail_vorbis_float(detail_lsb(bits, 32));
    let width = detail_lsb(bits, 4) + 1;
    book.sequence = detail_lsb(bits, 1) != 0;
    var count = entries * dimensions;
    if book.lookup == 1 {
        let n: f64 = entries;
        count = pow(n, 1.0 / dimensions) as i64;
        while !detail_vorbis_power_within(count, dimensions, entries) { count -= 1; }
        while detail_vorbis_power_within(count + 1, dimensions, entries) { count += 1; }
    }
    if count > DETAIL_VORBIS_TABLE_LIMIT - arena.len || count * width > bits.bytes.len * 8 - bits.position { return false; }
    book.lookup_values = count;
    book.base = arena.len;
    for _ in count { arena.push(detail_lsb(bits, width)); }
    if bits.ended { return false; }
    detail_vorbis_expand(book, arena, entries);
    return true;
}

fn detail_vorbis_scalar(bits: DetailLsbReader&, book: DetailVorbisBook, tree: const i64[:]) -> i64 {
    var position = bits.position;
    let limit = bits.bytes.len * 8;
    let at = position >> 3;
    if book.table_bits > 0 && at + 8 <= bits.bytes.len {
        // One table load for any code of up to 10 bits.
        let w = bits.bytes[at..at + 8];
        let word = (w[1] as u64 << 8) | w[0] | (w[2] as u64 << 16) | (w[3] as u64 << 24) | (w[4] as u64 << 32) |
            (w[5] as u64 << 40) | (w[6] as u64 << 48) | (w[7] as u64 << 56);
        let index = ((word >> ((position & 7) as u64)) & ((1 << (book.table_bits as u64)) - 1)) as i64;
        let entry = tree[book.table + index];
        if entry > 0 {
            bits.position = position + (entry & 255);
            return entry >> 8;
        }
    }
    // Walk the code tree a bit at a time straight from the byte slice, with the position in a local.
    var node = book.root;
    while position < limit {
        let edge = ((bits.bytes[position >> 3] >> ((position & 7) as u8)) & 1) as i64;
        position += 1;
        let next = tree[node + edge];
        if next < 0 { bits.position = position; return -next - 1; }
        if next == 0 { bits.position = position; return -1; }
        node = next;
    }
    bits.position = position;
    bits.ended = true;
    return -1;
}

fn detail_vorbis_floor_setup(bits: DetailLsbReader&, floor: DetailVorbisFloor&, book_count: i64) -> bool {
    if detail_lsb(bits, 16) != 1 { return false; }
    floor.partitions = detail_lsb(bits, 5);
    var class_count: i64 = 0;
    for p in floor.partitions {
        let class = detail_lsb(bits, 4);
        floor.classes[p] = class as u8;
        class_count = max(class_count, class + 1);
    }
    for c in class_count {
        floor.dimensions[c] = (detail_lsb(bits, 3) + 1) as u8;
        floor.subclasses[c] = detail_lsb(bits, 2) as u8;
        if floor.subclasses[c] != 0 {
            let book = detail_lsb(bits, 8);
            if book >= book_count { return false; }
            floor.master[c] = book as u8;
        }
        for s in 1 << floor.subclasses[c] {
            let book = detail_lsb(bits, 8) - 1;
            if book >= book_count { return false; }
            floor.books[c][s] = book as i16;
        }
    }
    floor.multiplier = detail_lsb(bits, 2) + 1;
    let range = detail_lsb(bits, 4);
    floor.x[1] = (1 << range) as i16;
    floor.sorted[1] = 1;
    floor.points = 2;
    for p in floor.partitions {
        for _ in floor.dimensions[floor.classes[p]] {
            let x = detail_lsb(bits, range) as i16;
            let point = floor.points;
            var low:  i64 = 0;
            var high: i64 = 1;
            for i in 2..point {
                let prior = floor.x[i];
                if prior == x || x == 0 { return false; }
                if prior < x && prior > floor.x[low] { low = i; }
                if prior > x && prior < floor.x[high] { high = i; }
            }
            if x == 0 { return false; }
            floor.x[point] = x;
            floor.low[point] = low as u8;
            floor.high[point] = high as u8;
            var sorted = point;
            while sorted > 0 && x < floor.x[floor.sorted[sorted - 1]] {
                floor.sorted[sorted] = floor.sorted[sorted - 1];
                sorted -= 1;
            }
            floor.sorted[sorted] = point as u8;
            floor.points += 1;
        }
    }
    return !bits.ended;
}

fn detail_vorbis_residue_setup(bits: DetailLsbReader&, residue: DetailVorbisResidue&, book_count: i64) -> bool {
    residue.kind = detail_lsb(bits, 16);
    if residue.kind > 2 { return false; }
    residue.start = detail_lsb(bits, 24);
    residue.end = detail_lsb(bits, 24);
    residue.partition = detail_lsb(bits, 24) + 1;
    residue.classes = detail_lsb(bits, 6) + 1;
    residue.classbook = detail_lsb(bits, 8);
    if residue.end < residue.start || residue.classbook >= book_count { return false; }
    var masks: i64[64] = [0; 64];
    for c in residue.classes {
        let low = detail_lsb(bits, 3);
        let high = if detail_lsb(bits, 1) != 0 { detail_lsb(bits, 5) } else { 0 };
        masks[c] = (high << 3) | low;
    }
    for c in residue.classes {
        for pass in 8 {
            if (masks[c] & (1 << pass)) == 0 { continue; }
            let book = detail_lsb(bits, 8);
            if book >= book_count { return false; }
            residue.books[c][pass] = book as i16;
        }
    }
    return !bits.ended;
}

fn detail_vorbis_map_setup(bits: DetailLsbReader&, map: DetailVorbisMap&, channels: i64, floors: i64, residues: i64) -> bool {
    if detail_lsb(bits, 16) != 0 { return false; }
    map.submaps = if detail_lsb(bits, 1) == 0 { 1 } else { detail_lsb(bits, 4) + 1 };
    if detail_lsb(bits, 1) != 0 {
        map.coupling = detail_lsb(bits, 8) + 1;
        let width = detail_ilog(channels - 1);
        for i in map.coupling {
            let magnitude = detail_lsb(bits, width);
            let angle = detail_lsb(bits, width);
            if magnitude >= channels || angle >= channels || magnitude == angle { return false; }
            map.magnitude[i] = magnitude as u8;
            map.angle[i] = angle as u8;
        }
    }
    if detail_lsb(bits, 2) != 0 { return false; }
    if map.submaps > 1 {
        for channel in channels {
            let submap = detail_lsb(bits, 4);
            if submap >= map.submaps { return false; }
            map.channel_map[channel] = submap as u8;
        }
    }
    for i in map.submaps {
        let _ = detail_lsb(bits, 8);
        let floor = detail_lsb(bits, 8);
        let residue = detail_lsb(bits, 8);
        if floor >= floors || residue >= residues { return false; }
        map.floor[i] = floor as u8;
        map.residue[i] = residue as u8;
    }
    return !bits.ended;
}

fn detail_vorbis_setup(packet: const u8[:], setup: DetailVorbisSetup&, arena: i64[>..]&) -> bool {
    var bits = DetailLsbReader { packet, .. };
    let books = detail_lsb(bits, 8) + 1;
    for i in books {
        if !detail_vorbis_book(bits, setup.books[i], arena) { return false; }
    }
    let transforms = detail_lsb(bits, 6) + 1;
    for _ in transforms {
        if detail_lsb(bits, 16) != 0 { return false; }
    }
    let floors = detail_lsb(bits, 6) + 1;
    for i in floors {
        if !detail_vorbis_floor_setup(bits, setup.floors[i], books) { return false; }
    }
    let residues = detail_lsb(bits, 6) + 1;
    for i in residues {
        if !detail_vorbis_residue_setup(bits, setup.residues[i], books) { return false; }
    }
    let maps = detail_lsb(bits, 6) + 1;
    for i in maps {
        if !detail_vorbis_map_setup(bits, setup.maps[i], setup.channels, floors, residues) { return false; }
    }
    setup.modes = detail_lsb(bits, 6) + 1;
    for i in setup.modes {
        setup.long_mode[i] = detail_lsb(bits, 1) != 0;
        if detail_lsb(bits, 16) != 0 || detail_lsb(bits, 16) != 0 { return false; }
        let map = detail_lsb(bits, 8);
        if map >= maps { return false; }
        setup.mapping[i] = map as u8;
    }
    return detail_lsb(bits, 1) == 1 && !bits.ended;
}
