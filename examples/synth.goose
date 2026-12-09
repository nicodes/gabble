import gabble from "..";
import gabble.synth;
import gabble.playback;
import audio;
import os;

// A two-note pickup chime: a square blip that steps up a fifth, over a soft triangle an octave below.
fn chime() -> gabble::Clip, gabble::Error {
    var track, error = gabble::silence(0.4);
    guard error.ok() else { return track, error; }
    let blip, blip_error = gabble::synth_tone(gabble::Tone {
        wave:    gabble::Wave.Square, frequency: 988.0, jump_semitones: 7.0, jump_time: 0.07, duration: 0.2, duty: 0.25,
        lowpass: 6000.0, envelope: gabble::Envelope { attack: 0.002, decay: 0.08, sustain: 0.3, release: 0.12 }, volume: 0.5, ..
    });
    guard blip_error.ok() else { return track, blip_error; }
    let bed, bed_error = gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Triangle, frequency: 494.0, jump_semitones: 7.0, jump_time: 0.07, duration: 0.2,
        envelope: gabble::Envelope { attack: 0.005, decay: 0.1, sustain: 0.2, release: 0.1 }, volume: 0.4, ..
    });
    guard bed_error.ok() else { return track, bed_error; }
    let mixed = gabble::mix_into(track, blip);
    guard mixed.ok() else { return track, mixed; }
    return track, gabble::mix_into(track, bed, 0.0, 0.8);
}

fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 2 || (arguments.len == 3 && arguments[2] == "--play") else {
        write_stderr("usage: goose run examples/synth.goose -- output.wav [--play]\n");
        return 2;
    }
    let clip, error = chime();
    guard error.ok() else { write_stderr(str(error, "\n")); return 1; }
    let saved = gabble::save_wav(arguments[1], clip);
    guard saved.ok() else { write_stderr(str(arguments[1], ": ", saved, "\n")); return 1; }
    print(clip.frames(), " frames at ", clip.sample_rate, " Hz");
    if arguments.len == 3 {
        guard audio::open() else { write_stderr(str(audio::error(), "\n")); return 1; }
        defer audio::close();
        let sound, sound_error = gabble::sound_from_clip(clip);
        guard sound_error.ok() else { write_stderr(str(sound_error, "\n")); return 1; }
        defer audio::release_sound(sound);
        let voice = audio::play(sound);
        guard voice.id != 0 else { write_stderr(str(audio::error(), "\n")); return 1; }
        while audio::playing(voice) { sleep_ms(5); }
        sleep_ms(100); // Allow the last buffered samples to reach the device.
    }
    return 0;
}

fn main() { exit(run()); }
