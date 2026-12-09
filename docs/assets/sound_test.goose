import gabble from "nicodes/gabble@v0.4.0";
import gabble.synth;
import gabble.playback;
import audio;

fn blip() -> gabble::Clip, gabble::Error {
    return gabble::synth_tone(gabble::Tone { wave: gabble::Wave.Triangle, frequency: 880.0, duration: 0.05, .. });
}

fn peak(samples: const f32[:]) -> f32 {
    var result: f32 = 0.0;
    for sample in samples { result = max(result, abs(sample)); }
    return result;
}

fn main() {
    // Synthesis is deterministic: the same Tone renders the same samples.
    let first, e1 = blip();
    let second, e2 = blip();
    assert(e1.ok() && e2.ok());
    assert(first.samples == second.samples);
    assert(peak(first.samples) > 0.1);

    // The mixer runs offline: no device, exact frame counts.
    assert(audio::open_offline(44100));
    defer audio::close();
    let sound, err = gabble::sound_from_clip(first);
    assert(err.ok());
    let voice = audio::play(sound);
    assert(audio::playing(voice));
    var out: f32[2 * 44100] = [0.0; 2 * 44100]; // one second of stereo
    assert(audio::render(out));
    assert(peak(out) > 0.1);
    assert(!audio::playing(voice));                // the 50 ms voice finished within the second

    // Errors are values you can assert on.
    let _, bad = gabble::synth_tone(gabble::Tone { frequency: 0.0, .. });
    assert(bad.kind == gabble::ErrorKind.InvalidTone);
    print("ok");
}
