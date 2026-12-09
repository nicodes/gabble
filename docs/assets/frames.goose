import gabble from "nicodes/gabble@v0.4.0";
import os;

fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 2 else { write_stderr("usage: goose run frames.goose -- audio-file\n"); return 2; }

    // The reader borrows these bytes, so keep them alive while reading.
    var bytes: u8[>..] = [];
    guard read_file(arguments[1], bytes) else { write_stderr(str(arguments[1], ": could not read file\n")); return 1; }
    var reader, err = gabble::open_audio(bytes);
    guard err.ok() else { write_stderr(str(arguments[1], ": ", err, "\n")); return 1; }

    let info = reader.info();
    print(info.format, ": ", info.channels, " channel(s), ", info.sample_rate, " Hz, frame count ", info.frame_count);

    // 1,024 frames at a time; the buffer length is a multiple of the channel count.
    var buffer: f32[>..] = [];
    buffer.resize(1024 * info.channels, 0.0);
    var total: i64 = 0;
    var peak:  f32 = 0.0;
    while true {
        let count, read_err = reader.read_frames(buffer);
        guard read_err.ok() else { write_stderr(str(arguments[1], ": ", read_err, "\n")); return 1; }
        if count == 0 { break; }
        for i in count * info.channels { peak = max(peak, abs(buffer[i])); }
        total += count;
    }
    print(total, " frames decoded, peak ", peak);
    return 0;
}

fn main() { exit(run()); }
