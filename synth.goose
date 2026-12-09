import .gabble;
import math;
import std;

namespace gabble;

// Procedural sound synthesis. A `Tone` describes one note and `synth_tone` renders it as a mono `Clip`. `mix_into`
// layers clips into a longer one, so a sequence of tones makes a jingle. Rendering is deterministic: the same `Tone`
// gives the same samples on every run (noise comes from `seed`, not from a clock or a global generator).

enum Wave { Sine, Square, Saw, Triangle, Noise }

// Linear attack, decay and release, in seconds, and the sustain level (0 to 1) that holds between decay and release.
struct Envelope {
    attack:  f64 = 0.005,
    decay:   f64 = 0.05,
    sustain: f64 = 0.7,
    release: f64 = 0.05,
}

// One note. The note is held for `duration` seconds and then rings out for `envelope.release` seconds more.
//   frequency:      Hz at the start. For `Wave.Noise` it is the rate at which a new random value is picked (lower is
//                   rougher, 0 picks a new one every sample).
//   end_frequency:  when above 0, glide (exponentially, so evenly in pitch) to it by the end of `duration`.
//   jump_semitones: shift the pitch by this many semitones once `jump_time` seconds have passed (a chirp or coin step).
//   vibrato_*:      vibrato at `vibrato_rate` Hz, swinging `vibrato_depth` semitones either way.
//   duty:           Square pulse width, 0.01 to 0.99. `duty_end` above 0 sweeps it by the end of `duration`.
//   lowpass, highpass: one-pole filter cutoffs in Hz; 0 disables a filter. `lowpass_end` above 0 sweeps the low-pass
//                   cutoff exponentially by the end of `duration`.
//   volume:         peak level, 0 to 1.
struct Tone {
    wave:           Wave     = Wave.Square,
    frequency:      f64      = 440.0,
    end_frequency:  f64      = 0.0,
    jump_semitones: f64      = 0.0,
    jump_time:      f64      = 0.0,
    vibrato_rate:   f64      = 0.0,
    vibrato_depth:  f64      = 0.0,
    duration:       f64      = 0.2,
    duty:           f64      = 0.5,
    duty_end:       f64      = 0.0,
    lowpass:        f64      = 0.0,
    lowpass_end:    f64      = 0.0,
    highpass:       f64      = 0.0,
    envelope:       Envelope = Envelope {},
    volume:         f64      = 0.5,
    sample_rate:    i32      = 44100,
    seed:           u64      = 1,
}

const DETAIL_MIN_RATE: i32 = 8000;
const DETAIL_MAX_RATE: i32 = 192000;

fn detail_in(value: f64, low: f64, high: f64) -> bool { return is_finite(value) && value >= low && value <= high; }

fn detail_bad(detail: const u8[:]) -> Error { return detail_error(ErrorKind.InvalidTone, -1, detail); }

fn detail_tone_error(tone: const Tone&) -> Error {
    if tone.sample_rate < DETAIL_MIN_RATE || tone.sample_rate > DETAIL_MAX_RATE { return detail_bad("sample rate must be 8000..192000 Hz"); }
    let nyquist = tone.sample_rate as f64 / 2.0;
    let noise = tone.wave == Wave.Noise;
    if !detail_in(tone.frequency, if noise { 0.0 } else { 1.0 }, if noise { 1.0e9 } else { nyquist }) {
        return detail_bad("frequency must be 1 Hz to the Nyquist rate");
    }
    if !detail_in(tone.end_frequency, 0.0, nyquist) { return detail_bad("end_frequency must be 0 or within the Nyquist rate"); }
    if noise && tone.end_frequency > 0.0 && tone.frequency == 0.0 { return detail_bad("noise glide needs a nonzero frequency"); }
    if !detail_in(tone.jump_semitones, -96.0, 96.0) || !detail_in(tone.jump_time, 0.0, 600.0) { return detail_bad("jump out of range"); }
    if !detail_in(tone.vibrato_rate, 0.0, 100.0) || !detail_in(tone.vibrato_depth, 0.0, 24.0) { return detail_bad("vibrato out of range"); }
    if !detail_in(tone.duration, 0.0, 600.0) { return detail_bad("duration must be 0 to 600 seconds"); }
    if !detail_in(tone.duty, 0.01, 0.99) || (tone.duty_end != 0.0 && !detail_in(tone.duty_end, 0.01, 0.99)) { return detail_bad("duty must be 0.01 to 0.99"); }
    if !detail_in(tone.lowpass, 0.0, nyquist) || !detail_in(tone.lowpass_end, 0.0, nyquist) || !detail_in(tone.highpass, 0.0, nyquist) {
        return detail_bad("filter cutoffs must be 0 or within the Nyquist rate");
    }
    let env = tone.envelope;
    if !detail_in(env.attack, 0.0, 600.0) || !detail_in(env.decay, 0.0, 600.0) || !detail_in(env.release, 0.0, 600.0) {
        return detail_bad("envelope times must be 0 to 600 seconds");
    }
    if !detail_in(env.sustain, 0.0, 1.0) { return detail_bad("sustain must be 0 to 1"); }
    if !detail_in(tone.volume, 0.0, 1.0) { return detail_bad("volume must be 0 to 1"); }
    return Error {};
}

// Residual of a band-limited step: smooths a discontinuity of the naive waveform to limit aliasing.
fn detail_blep(phase: f64, step: f64) -> f64 {
    if phase < step {
        let t = phase / step;
        return t + t - t * t - 1.0;
    }
    if phase > 1.0 - step {
        let t = (phase - 1.0) / step;
        return t * t + t + t + 1.0;
    }
    return 0.0;
}

fn detail_wrap(phase: f64) -> f64 { return phase - floor(phase); }

// Level 0 to 1 of the envelope `seconds` into the note, given the hold length.
fn detail_envelope(env: const Envelope&, hold: f64, seconds: f64) -> f64 {
    let at = if seconds < hold { seconds } else { hold };
    var level = env.sustain;
    if env.attack > 0.0 && at < env.attack { level = at / env.attack; }
    else if env.decay > 0.0 && at >= env.attack && at < env.attack + env.decay {
        level = 1.0 + (env.sustain - 1.0) * (at - env.attack) / env.decay;
    }
    if seconds <= hold { return level; }
    if env.release <= 0.0 { return 0.0; }
    let left = 1.0 - (seconds - hold) / env.release;
    return if left <= 0.0 { 0.0 } else { level * left };
}

fn detail_next_noise(state: u64&) -> f64 {
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    return (state >> 11) / 4503599627370496.0 - 1.0;
}

// Render `tone` into a mono clip. The result is `duration + release` seconds long and fits `limits.max_frames`.
fn synth_tone(tone: Tone, limits: Limits = Limits {}) -> Clip, Error {
    var clip = Clip {};
    if limits.max_frames < 0 { return clip, detail_error(ErrorKind.InvalidLimit); }
    let invalid = detail_tone_error(tone);
    if !invalid.ok() { return clip, invalid; }
    let rate = tone.sample_rate as f64;
    let total = ceil((tone.duration + tone.envelope.release) * rate - 1.0e-6) as i64;
    if total > limits.max_frames { return clip, detail_error(ErrorKind.TooLarge); }
    clip.sample_rate = tone.sample_rate;
    clip.channels = 1;
    clip.samples.resize(total, 0.0);

    var noise_state: u64 = tone.seed * 2654435761 + 88172645463325252;
    var noise_value = detail_next_noise(noise_state);
    var phase:      f64 = 0.0;
    var low_state:  f64 = 0.0;
    var high_state: f64 = 0.0;
    let glide = tone.end_frequency > 0.0 && tone.duration > 0.0;
    let duty_sweep = tone.duty_end > 0.0 && tone.duration > 0.0;
    let low_sweep = tone.lowpass > 0.0 && tone.lowpass_end > 0.0 && tone.duration > 0.0;
    let jump_ratio = pow(2.0, tone.jump_semitones / 12.0);
    // Filter coefficients that do not sweep are the same for every sample.
    let high_coefficient = if tone.highpass > 0.0 { 1.0 - exp(-TAU * tone.highpass / rate) } else { 0.0 };
    let fixed_low_coefficient = if tone.lowpass > 0.0 && !low_sweep { 1.0 - exp(-TAU * tone.lowpass / rate) } else { 0.0 };
    for i in total {
        let seconds = i / rate;
        let progress = if tone.duration > 0.0 && seconds < tone.duration { seconds / tone.duration } else { 1.0 };
        var frequency = tone.frequency;
        if glide { frequency = tone.frequency * pow(tone.end_frequency / tone.frequency, progress); }
        if tone.jump_semitones != 0.0 && seconds >= tone.jump_time { frequency *= jump_ratio; }
        if tone.vibrato_depth > 0.0 && tone.vibrato_rate > 0.0 {
            frequency *= pow(2.0, tone.vibrato_depth * sin(TAU * tone.vibrato_rate * seconds) / 12.0);
        }
        let step = min(frequency / rate, 0.5);
        var value: f64 = 0.0;
        match tone.wave {
            Sine => { value = sin(TAU * phase); },
            Triangle => { value = 4.0 * abs(phase - 0.5) - 1.0; },
            Saw => { value = 2.0 * phase - 1.0 - detail_blep(phase, step); },
            Square => {
                let duty = if duty_sweep { tone.duty + (tone.duty_end - tone.duty) * progress } else { tone.duty };
                value = (if phase < duty { 1.0 } else { -1.0 }) + detail_blep(phase, step)
                    - detail_blep(detail_wrap(phase + 1.0 - duty), step);
            },
            Noise => { value = noise_value; },
        }
        let before = phase;
        if tone.wave == Wave.Noise {
            if frequency <= 0.0 || frequency >= rate { noise_value = detail_next_noise(noise_state); }
            else {
                phase += frequency / rate;
                if phase >= 1.0 { phase -= 1.0; noise_value = detail_next_noise(noise_state); }
            }
        } else {
            phase = detail_wrap(phase + frequency / rate);
        }
        if tone.highpass > 0.0 {
            high_state += high_coefficient * (value - high_state);
            value -= high_state;
        }
        if tone.lowpass > 0.0 {
            var coefficient = fixed_low_coefficient;
            if low_sweep {
                let cutoff = tone.lowpass * pow(tone.lowpass_end / tone.lowpass, progress);
                coefficient = 1.0 - exp(-TAU * cutoff / rate);
            }
            low_state += coefficient * (value - low_state);
            value = low_state;
        }
        let level = detail_envelope(tone.envelope, tone.duration, seconds) * tone.volume;
        clip.samples[i] = clamp(value * level, -1.0, 1.0) as f32;
    }
    return clip, Error {};
}

// A mono clip of `seconds` of silence, to mix tones into.
fn silence(seconds: f64, sample_rate: i32 = 44100, limits: Limits = Limits {}) -> Clip, Error {
    var clip = Clip {};
    if limits.max_frames < 0 { return clip, detail_error(ErrorKind.InvalidLimit); }
    if sample_rate < DETAIL_MIN_RATE || sample_rate > DETAIL_MAX_RATE { return clip, detail_error(ErrorKind.InvalidTone, -1, "sample rate must be 8000..192000 Hz"); }
    if !detail_in(seconds, 0.0, 600.0) { return clip, detail_error(ErrorKind.InvalidTone, -1, "length must be 0 to 600 seconds"); }
    let total = ceil(seconds * sample_rate - 1.0e-6) as i64;
    if total > limits.max_frames { return clip, detail_error(ErrorKind.TooLarge); }
    clip.sample_rate = sample_rate;
    clip.channels = 1;
    clip.samples.resize(total, 0.0);
    return clip, Error {};
}

// Add `source` times `gain` into `target` starting `offset` seconds in, growing `target` when the source runs past
// its end. Both clips must be mono with one sample rate. The sum is clamped to [-1, 1].
fn mix_into(target: Clip&, source: const Clip&, offset: f64 = 0.0, gain: f64 = 1.0, limits: Limits = Limits {}) -> Error {
    if limits.max_frames < 0 { return detail_error(ErrorKind.InvalidLimit); }
    if target.channels != 1 || source.channels != 1 || target.sample_rate != source.sample_rate {
        return detail_error(ErrorKind.InvalidClip, -1, "mixing needs mono clips with one sample rate");
    }
    if !detail_in(offset, 0.0, 600.0) || !detail_in(gain, -16.0, 16.0) { return detail_error(ErrorKind.InvalidClip, -1, "offset or gain out of range"); }
    let start = round(offset * target.sample_rate) as i64;
    let end = start + source.samples.len;
    if end > limits.max_frames { return detail_error(ErrorKind.TooLarge); }
    if end > target.samples.len { target.samples.resize(end, 0.0); }
    for i in source.samples.len {
        target.samples[start + i] = clamp(target.samples[start + i] + source.samples[i] * gain, -1.0, 1.0) as f32;
    }
    return Error {};
}

// Multiply every sample by `gain`, clamping to [-1, 1].
fn scale(clip: Clip&, gain: f64) {
    for i in clip.samples.len { clip.samples[i] = clamp(clip.samples[i] * gain, -1.0, 1.0) as f32; }
}
