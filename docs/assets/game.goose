import gabble from "nicodes/gabble@v0.4.1";
import gabble.playback;
import audio;
import os;

// Assets embedded at compile time: nothing to ship beside the executable.
let COIN = embed_file("cue.wav");

struct Sounds { coin: audio::Sound }

fn load_sounds() -> Sounds, gabble::Error {
    let coin, err = gabble::decode_sound(COIN);
    return Sounds { coin }, err;
}

fn main() {
    // 1. Open the mixer once, on the main thread. Falls back to silence when no device exists.
    let have_audio = audio::open();
    if !have_audio { write_stderr(str("no audio: ", audio::error(), "\n")); }
    defer audio::close();

    // 2. Load once at startup (or when a level's assets load) and keep the handles.
    var sounds = Sounds { audio::Sound { id: 0 } };
    if have_audio {
        let loaded, err = load_sounds();
        guard err.ok() else { write_stderr(str(err, "\n")); exit(1); }
        sounds = loaded;
    }
    defer audio::release_sound(sounds.coin);

    // 3. Game loop: start voices when events happen; vary pan and pitch for variety.
    var music = audio::Voice { id: 0 };
    for frame in 90 {
        if frame == 0 && have_audio { music = audio::play(sounds.coin, 0.4, 0.0, 0.5, true); }
        if frame % 30 == 10 && have_audio {
            let voice = audio::play(sounds.coin, 0.8, if frame % 60 == 10 { -0.5 } else { 0.5 });
            if voice.id == 0 { write_stderr(str(audio::error(), "\n")); }
        }
        if frame == 80 && have_audio { audio::stop(music); }
        sleep_ms(16);
    }
    audio::stop_all();
}
