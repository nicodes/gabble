import gabble from "nicodes/gabble@v0.4.1";
import gabble.playback;
import audio;
import os;

// Render what the mixer would play into a WAV, with no audio device or speakers.
fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 3 else { write_stderr("usage: goose run offline.goose -- input-audio output.wav\n"); return 2; }

    guard audio::open_offline(48000) else { write_stderr(str(audio::error(), "\n")); return 1; }
    defer audio::close();
    let sound, err = gabble::load_sound(arguments[1]);
    guard err.ok() else { write_stderr(str(arguments[1], ": ", err, "\n")); return 1; }

    // Two overlapping voices: one centered, one panned right and a fifth higher, starting 0.1 s later.
    audio::play(sound, 0.6);
    var out = gabble::Clip { sample_rate: 48000, channels: 2, .. };
    out.samples.resize(2 * 4800, 0.0);              // 0.1 s of stereo frames
    guard audio::render(out.samples) else { write_stderr(str(audio::error(), "\n")); return 1; }
    audio::play(sound, 0.6, 0.8, 1.5);
    var rest: f32[>..] = [];
    rest.resize(2 * 9600, 0.0);                     // 0.2 s more
    guard audio::render(rest) else { write_stderr(str(audio::error(), "\n")); return 1; }
    out.samples.append(rest);

    let saved = gabble::save_wav(arguments[2], out);
    guard saved.ok() else { write_stderr(str(arguments[2], ": ", saved, "\n")); return 1; }
    print(out.frames(), " stereo frames written to ", arguments[2]);
    return 0;
}

fn main() { exit(run()); }
