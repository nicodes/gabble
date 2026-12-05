import riffle from "..";
import riffle.playback;
import audio;
import os;

fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 2 else {
        write_stderr("usage: goose run examples/play.goose -- audio-file\n");
        return 2;
    }
    let path = arguments[1];

    guard audio::open() else { write_stderr(str(audio::error(), "\n")); return 1; }
    defer audio::close();
    let sound, error = riffle::load_sound(path);
    guard error.ok() else { write_stderr(str(path, ": ", error, "\n")); return 1; }
    defer audio::release_sound(sound);
    let voice = audio::play(sound);
    guard voice.id != 0 else { write_stderr(str(audio::error(), "\n")); return 1; }
    while audio::playing(voice) { sleep_ms(5); }
    sleep_ms(100); // Allow the last buffered samples to reach the device.
    return 0;
}

fn main() { exit(run()); }
