import gabble from "nicodes/gabble@v0.4.1";
import gabble.synth;
import os;

// Every effect is one or more Tones. The same Tone always renders the same samples.

fn coin() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Square, frequency: 988.0, jump_semitones: 5.0, jump_time: 0.06, duration: 0.2, duty: 0.25,
        envelope: gabble::Envelope { attack: 0.001, decay: 0.05, sustain: 0.5, release: 0.1 }, volume: 0.5, ..
    });
}

fn jump() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Square, frequency: 220.0, end_frequency: 660.0, duration: 0.16, duty: 0.4,
        envelope: gabble::Envelope { attack: 0.002, decay: 0.04, sustain: 0.6, release: 0.05 }, volume: 0.5, ..
    });
}

fn laser() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Saw, frequency: 1800.0, end_frequency: 180.0, duration: 0.2,
        lowpass:  6000.0, lowpass_end: 800.0,
        envelope: gabble::Envelope { attack: 0.001, decay: 0.05, sustain: 0.6, release: 0.06 }, volume: 0.45, ..
    });
}

fn explosion() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Noise, frequency: 1500.0, end_frequency: 200.0, duration: 0.5,
        lowpass:  3000.0, lowpass_end: 150.0, seed: 7,
        envelope: gabble::Envelope { attack: 0.002, decay: 0.35, sustain: 0.2, release: 0.2 }, volume: 0.8, ..
    });
}

fn hit() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Noise, frequency: 4000.0, duration: 0.04, highpass: 600.0, seed: 3,
        envelope: gabble::Envelope { attack: 0.0, decay: 0.03, sustain: 0.0, release: 0.02 }, volume: 0.6, ..
    });
}

fn blip() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Triangle, frequency: 880.0, duration: 0.05,
        envelope: gabble::Envelope { attack: 0.002, decay: 0.02, sustain: 0.6, release: 0.03 }, volume: 0.6, ..
    });
}

fn alarm() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Sine, frequency: 660.0, vibrato_rate: 6.0, vibrato_depth: 3.0, duration: 0.7,
        envelope: gabble::Envelope { attack: 0.02, decay: 0.05, sustain: 0.8, release: 0.1 }, volume: 0.5, ..
    });
}

fn growl() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone {
        wave:     gabble::Wave.Square, frequency: 70.0, duty: 0.1, duty_end: 0.5, duration: 0.5,
        lowpass:  900.0,
        envelope: gabble::Envelope { attack: 0.02, decay: 0.1, sustain: 0.7, release: 0.15 }, volume: 0.6, ..
    });
}

// Layering: an arpeggio is the same note shape placed at different offsets in one track.
fn powerup() -> gabble::Clip, gabble::Error {
    var track, error = gabble::silence(0.5);
    guard error.ok() else { return track, error; }
    let notes: f64[4] = [392.0, 523.25, 659.25, 783.99];
    for i in notes.len {
        let note, note_error = gabble::synth_tone(gabble::Tone {
            wave:     gabble::Wave.Square, frequency: notes[i], duration: 0.07, duty: 0.25,
            envelope: gabble::Envelope { attack: 0.002, decay: 0.03, sustain: 0.5, release: 0.05 }, volume: 0.45, ..
        });
        guard note_error.ok() else { return track, note_error; }
        let mixed = gabble::mix_into(track, note, 0.07 * i);
        guard mixed.ok() else { return track, mixed; }
    }
    return track, gabble::Error {};
}

fn save(directory: const u8[:], name: const u8[:], clip: const gabble::Clip&, error: gabble::Error) -> bool {
    guard error.ok() else { write_stderr(str(name, ": ", error, "\n")); return false; }
    let path = str(directory, "/", name, ".wav");
    let saved = gabble::save_wav(path, clip);
    guard saved.ok() else { write_stderr(str(path, ": ", saved, "\n")); return false; }
    print(path, " ", clip.frames(), " frames at ", clip.sample_rate, " Hz");
    return true;
}

fn run() -> i32 {
    let arguments = args();
    guard arguments.len == 2 else {
        write_stderr("usage: goose run sfx.goose -- output-directory\n");
        return 2;
    }
    let directory = arguments[1];
    var ok = true;
    let c, ce = coin();       ok = save(directory, "coin", c, ce) && ok;
    let j, je = jump();       ok = save(directory, "jump", j, je) && ok;
    let l, le = laser();      ok = save(directory, "laser", l, le) && ok;
    let x, xe = explosion();  ok = save(directory, "explosion", x, xe) && ok;
    let h, he = hit();        ok = save(directory, "hit", h, he) && ok;
    let b, be = blip();       ok = save(directory, "blip", b, be) && ok;
    let a, ae = alarm();      ok = save(directory, "alarm", a, ae) && ok;
    let g, ge = growl();      ok = save(directory, "growl", g, ge) && ok;
    let p, pe = powerup();    ok = save(directory, "powerup", p, pe) && ok;
    return if ok { 0 } else { 1 };
}

fn main() { exit(run()); }
