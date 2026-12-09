import gabble from "nicodes/gabble@v0.4.1";
import os;

const MAX_BYTES:  i64 = 8 * 1024 * 1024;  // your own cap on encoded input
const MAX_FRAMES: i64 = 10 * 48000;       // at most ten seconds at 48 kHz

// Decode bytes from an untrusted source and say what went wrong in terms a caller can act on.
fn decode_untrusted(bytes: const u8[:]) -> gabble::Clip, gabble::Error {
    if bytes.len > MAX_BYTES { return gabble::Clip {}, gabble::Error { kind: gabble::ErrorKind.TooLarge, .. }; }
    return gabble::decode_audio(bytes, gabble::Limits { max_frames: MAX_FRAMES });
}

fn describe(err: gabble::Error) -> u8[>..] {
    return match err.kind {
        TooLarge => str("too long: limit is ", MAX_FRAMES, " frames"),
        UnknownFormat => str("not an audio file we know"),
        UnsupportedCodec => str("valid audio, but a codec Gabble does not decode: ", err.detail[..]),
        Truncated => str("file ends early, at byte ", err.byte_offset),
        _ => str(err),
    };
}

fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 2 else { write_stderr("usage: goose run untrusted.goose -- file\n"); return 2; }
    var bytes: u8[>..] = [];
    guard read_file(arguments[1], bytes) else { write_stderr("could not read the file\n"); return 1; }
    let clip, err = decode_untrusted(bytes);
    guard err.ok() else { write_stderr(str(arguments[1], ": ", describe(err), "\n")); return 1; }
    print(arguments[1], ": ", clip.frames(), " frames");
    return 0;
}

fn main() { exit(run()); }
