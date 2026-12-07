import riffle from "nicodes/riffle@v0.3.0";
import os;

// Decode any supported file and export it as WAV or FLAC, chosen by the output extension.
fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 3 else { write_stderr("usage: goose run convert.goose -- input output.(wav|flac)\n"); return 2; }

    // Refuse anything longer than 60 seconds at 48 kHz.
    let limits = riffle::Limits { max_frames: 60 * 48000 };
    let clip, err = riffle::load_audio(arguments[1], limits);
    guard err.ok() else { write_stderr(str(arguments[1], ": ", err, "\n")); return 1; }
    print(clip.frames(), " frames, ", clip.channels, " channel(s), ", clip.sample_rate, " Hz");

    let output = arguments[2];
    let format = if output.len > 5 && output[output.len - 5..] == ".flac" { riffle::AudioFormat.Flac } else { riffle::AudioFormat.Wav };
    let save_err = riffle::save_audio(output, clip, format, limits);
    guard save_err.ok() else { write_stderr(str(output, ": ", save_err, "\n")); return 1; }
    print("wrote ", output, " as ", format);
    return 0;
}

fn main() { exit(run()); }
