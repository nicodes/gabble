import riffle from "..";
import riffle.synth;
import riffle.playback;
import audio;
import math;

fn base() -> riffle::Tone {
    return riffle::Tone {
        wave:     riffle::Wave.Triangle, frequency: 1000.0, duration: 0.01, volume: 1.0, sample_rate: 8000,
        envelope: riffle::Envelope { attack: 0.0, decay: 0.0, sustain: 1.0, release: 0.0 }, ..
    };
}

fn near(a: f32, b: f64, tolerance: f64 = 0.0001) -> bool { return abs(a - b) <= tolerance; }

fn peak(clip: const riffle::Clip&, from: i64, to: i64) -> f64 {
    var best: f64 = 0.0;
    for i in from..to { best = max(best, abs(clip.samples[i] as f64)); }
    return best;
}

// An 8 kHz triangle at 1 kHz has eight exact samples per cycle (the phase step is a power of two).
fn exact_triangle() {
    let clip, error = riffle::synth_tone(base());
    assert(error.ok() && clip.sample_rate == 8000 && clip.channels == 1 && clip.frames() == 80);
    let expected: f32[9] = [1.0, 0.5, 0.0, -0.5, -1.0, -0.5, 0.0, 0.5, 1.0];
    assert(clip.samples[..9] == expected);
}

fn deterministic() {
    for wave in [riffle::Wave.Sine, riffle::Wave.Square, riffle::Wave.Saw, riffle::Wave.Triangle, riffle::Wave.Noise] {
        var tone = base();
        tone.wave = wave;
        tone.frequency = 733.0;
        tone.end_frequency = 410.0;
        tone.vibrato_rate = 6.0;
        tone.vibrato_depth = 0.5;
        tone.lowpass = 3000.0;
        tone.seed = 7;
        tone.volume = 0.8;
        let first, a = riffle::synth_tone(tone);
        let second, b = riffle::synth_tone(tone);
        assert(a.ok() && b.ok() && first.samples == second.samples && first.frames() > 0);
        assert(peak(first, 0, first.samples.len) <= 0.8 * 1.2);
    }
    var one = base();
    one.wave = riffle::Wave.Noise;
    one.frequency = 0.0;
    var two = one;
    two.seed = 2;
    let x, _ = riffle::synth_tone(one);
    let y, _ = riffle::synth_tone(two);
    assert(x.samples != y.samples);
}

fn envelope() {
    var tone = base();
    tone.wave = riffle::Wave.Square;
    tone.frequency = 100.0;
    tone.duration = 0.1;
    tone.envelope = riffle::Envelope { attack: 0.025, decay: 0.025, sustain: 0.5, release: 0.05 };
    let clip, error = riffle::synth_tone(tone);
    assert(error.ok() && clip.frames() == 1200);
    // Rising attack, 0.5 sustain plateau from 50 ms, release to zero by 150 ms.
    assert(near(clip.samples[0], 0.0));
    assert(peak(clip, 190, 210) > 0.95 && peak(clip, 190, 210) <= 1.0);
    assert(abs(peak(clip, 500, 700) - 0.5) < 0.001);
    assert(peak(clip, 1190, 1200) < 0.02);
    // A short note releases from its current level, never above it.
    tone.duration = 0.01;
    let short, short_error = riffle::synth_tone(tone);
    assert(short_error.ok() && peak(short, 0, short.samples.len) < 0.5);
}

fn pitch_and_filters() {
    // Count rising zero crossings: a sine at 200 Hz for 0.5 s crosses 100 times.
    var tone = base();
    tone.wave = riffle::Wave.Sine;
    tone.frequency = 200.0;
    tone.duration = 0.5;
    let steady, _ = riffle::synth_tone(tone);
    var crossings = 0;
    for i in 1..steady.samples.len { if steady.samples[i - 1] < 0.0 && steady.samples[i] >= 0.0 { crossings++; } }
    assert(crossings == 100 || crossings == 99);
    // A glide to double pitch crosses more.
    tone.end_frequency = 400.0;
    let rising, _ = riffle::synth_tone(tone);
    var glide_crossings = 0;
    for i in 1..rising.samples.len { if rising.samples[i - 1] < 0.0 && rising.samples[i] >= 0.0 { glide_crossings++; } }
    assert(glide_crossings > 130 && glide_crossings < 160);
    // A low-pass removes most of a high noisy buzz.
    var buzz = base();
    buzz.wave = riffle::Wave.Saw;
    buzz.frequency = 1800.0;
    buzz.duration = 0.05;
    let open, _ = riffle::synth_tone(buzz);
    buzz.lowpass = 200.0;
    let dark, _ = riffle::synth_tone(buzz);
    assert(peak(dark, 100, 400) < peak(open, 100, 400) * 0.3);
    // A high-pass removes a constant offset-like low sine.
    var low = base();
    low.wave = riffle::Wave.Sine;
    low.frequency = 20.0;
    low.duration = 0.2;
    let rumble, _ = riffle::synth_tone(low);
    low.highpass = 2000.0;
    let thin, _ = riffle::synth_tone(low);
    assert(peak(thin, 800, 1600) < peak(rumble, 800, 1600) * 0.2);
    // Duty changes the share of high samples.
    var pulse = base();
    pulse.wave = riffle::Wave.Square;
    pulse.frequency = 100.0;
    pulse.duty = 0.25;
    pulse.duration = 0.1;
    let narrow, _ = riffle::synth_tone(pulse);
    var high = 0;
    for sample in narrow.samples { if sample > 0.0 { high++; } }
    assert(abs(high - narrow.samples.len / 4) < 8);
}

fn mixing() {
    var track, track_error = riffle::silence(0.01, 8000);
    assert(track_error.ok() && track.frames() == 80);
    let note, _ = riffle::synth_tone(base());
    assert(riffle::mix_into(track, note, 0.005, 0.5).ok());
    assert(track.frames() == 120);
    assert(track.samples[39] == 0.0 && track.samples[40] == 0.5 && track.samples[41] == 0.25);
    assert(riffle::mix_into(track, note, 0.0, 1.0).ok());
    for sample in track.samples { assert(sample >= -1.0 && sample <= 1.0); }
    riffle::scale(track, 0.5);
    assert(peak(track, 0, track.samples.len) <= 0.5);
    let stereo = riffle::Clip { sample_rate: 8000, channels: 2, samples: [0.0, 0.0] };
    assert(riffle::mix_into(track, stereo).kind == riffle::ErrorKind.InvalidClip);
    var other_rate = riffle::Clip { sample_rate: 16000, channels: 1, samples: [0.0] };
    assert(riffle::mix_into(other_rate, note).kind == riffle::ErrorKind.InvalidClip);
    assert(riffle::mix_into(track, note, 1000.0).kind == riffle::ErrorKind.InvalidClip);
    assert(riffle::mix_into(track, note, 0.0, 1.0, riffle::Limits { max_frames: 10 }).kind == riffle::ErrorKind.TooLarge);
}

fn invalid(tone: riffle::Tone) -> bool {
    let clip, error = riffle::synth_tone(tone);
    return error.kind == riffle::ErrorKind.InvalidTone && error.detail.len > 0 && clip.samples.len == 0;
}

fn rejects_bad_tones() {
    var tone = base();
    tone.frequency = 5000.0;
    assert(invalid(tone));
    tone = base();
    tone.sample_rate = 4000;
    assert(invalid(tone));
    tone = base();
    tone.volume = 1.5;
    assert(invalid(tone));
    tone = base();
    tone.duty = 1.0;
    assert(invalid(tone));
    tone = base();
    tone.envelope.sustain = -0.1;
    assert(invalid(tone));
    tone = base();
    tone.duration = sqrt(-1.0);
    assert(invalid(tone));
    tone = base();
    tone.lowpass = 9000.0;
    assert(invalid(tone));
    let _, large = riffle::synth_tone(base(), riffle::Limits { max_frames: 79 });
    assert(large.kind == riffle::ErrorKind.TooLarge);
    let _, limit = riffle::synth_tone(base(), riffle::Limits { max_frames: -1 });
    assert(limit.kind == riffle::ErrorKind.InvalidLimit);
    let _, silent = riffle::silence(1.0, 100);
    assert(silent.kind == riffle::ErrorKind.InvalidTone);
}

// The clip becomes a playable sound and the offline mixer renders the same samples (centred stereo, no pan law).
fn plays_through_the_mixer() {
    let clip, error = riffle::synth_tone(base());
    assert(error.ok());
    assert(audio::open_offline(8000));
    let sound, sound_error = riffle::sound_from_clip(clip);
    assert(sound_error.ok() && sound.id != 0);
    assert(audio::play(sound, 1.0).id != 0);
    var out: f32[16] = [0.0; 16];
    assert(audio::render(out));
    for frame in 8 {
        assert(abs(out[frame * 2] - clip.samples[frame]) < 0.0001);
        assert(out[frame * 2] == out[frame * 2 + 1]);
    }
    audio::close();
    let empty = riffle::Clip { sample_rate: 8000, channels: 1, samples: [] };
    let _, empty_error = riffle::sound_from_clip(empty);
    assert(empty_error.kind == riffle::ErrorKind.Playback);
}

fn main() {
    exact_triangle();
    deterministic();
    envelope();
    pitch_and_filters();
    mixing();
    rejects_bad_tones();
    plays_through_the_mixer();
    print("Goose synth checks passed");
}
