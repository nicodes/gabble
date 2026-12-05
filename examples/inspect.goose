import splash from "..";
import os;

fn run() -> i32 {
    let arguments = args();
    if arguments.len < 2 || arguments.len > 3 {
        write_stderr("usage: goose run examples/inspect.goose -- input.wav [output.wav]\n");
        return 2;
    }
    let path = arguments[1];
    var bytes: u8[>..] = [];
    if !read_file(path, bytes) {
        write_stderr(str(path, ": could not read WAV file\n"));
        return 1;
    }
    let reader, error = splash::open_wav(bytes);
    guard error.ok() else { write_stderr(str(path, ": ", error, "\n")); return 1; }
    let info = reader.info();
    print(info.frame_count, " frames at ", info.sample_rate, " Hz, ", info.channels, " channel(s), ", info.encoding);

    if arguments.len == 3 {
        let clip, decode_error = splash::decode_wav(bytes);
        guard decode_error.ok() else { write_stderr(str(path, ": ", decode_error, "\n")); return 1; }
        let save_error = splash::save_wav(arguments[2], clip);
        guard save_error.ok() else { write_stderr(str(arguments[2], ": ", save_error, "\n")); return 1; }
    }
    return 0;
}

fn main() { exit(run()); }
