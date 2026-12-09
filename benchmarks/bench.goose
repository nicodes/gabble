import gabble from "..";
import gabble.synth;
import binary;
import os;
import std;

// Development-only benchmark driver; run through `mise run bench` (benchmarks/run.py). Each mode prints one
// `RESULT key=value ...` line per iteration so the runner can take medians.
//
//   decode FILE ITERATIONS        decode a whole file with decode_audio
//   dump FILE OUTPUT              write the decoded f32 samples, to compare two builds
//   synth WAVE ITERATIONS         render a 10 second mono tone
//   mix VOICES ITERATIONS         mix VOICES one second clips into a ten second track

fn checksum(samples: const f32[:]) -> i64 {
    var hash: i64 = 1469598103934665603;
    for sample in samples {
        let quantized = ((sample as f64) * 8388608.0) as i64;
        hash = (hash ^ quantized) * 1099511628211;
    }
    return hash;
}

fn number(text: const u8[:]) -> i64 {
    var value: i64 = 0;
    for c in text { value = value * 10 + (c as i64 - 48); }
    return value;
}

fn run() -> i32 {
    let arguments = args();
    guard arguments.len >= 4 else { write_stderr("usage: bench decode FILE N | synth WAVE N | mix VOICES N\n"); return 2; }
    let mode = arguments[1];
    let iterations = if mode == "dump" { 0 } else { number(arguments[3]) };
    if mode == "decode" {
        var bytes: u8[>..] = [];
        guard read_file(arguments[2], bytes) else { write_stderr("cannot read input\n"); return 1; }
        for i in iterations {
            let start = clock_ns();
            let clip, error = gabble::decode_audio(bytes);
            let elapsed = clock_ns() - start;
            guard error.ok() else { write_stderr(str(error, "\n")); return 1; }
            print("RESULT ns=", elapsed, " frames=", clip.frames(), " rate=", clip.sample_rate, " channels=", clip.channels,
                " bytes=", bytes.len, " checksum=", checksum(clip.samples));
        }
        return 0;
    }
    if mode == "dump" {
        // dump FILE OUT: write the decoded samples as little-endian f32, to compare two builds.
        var bytes: u8[>..] = [];
        guard read_file(arguments[2], bytes) else { return 1; }
        let clip, error = gabble::decode_audio(bytes);
        guard error.ok() else { return 1; }
        var raw: u8[>..] = [];
        for sample in clip.samples { binary::write_f32le(raw, sample); }
        guard write_file(arguments[3], raw) else { return 1; }
        return 0;
    }
    if mode == "synth" {
        var wave = gabble::Wave.Sine;
        if arguments[2] == "square" { wave = gabble::Wave.Square; }
        else if arguments[2] == "saw" { wave = gabble::Wave.Saw; }
        else if arguments[2] == "triangle" { wave = gabble::Wave.Triangle; }
        else if arguments[2] == "noise" { wave = gabble::Wave.Noise; }
        else if arguments[2] == "square-fx" || arguments[2] == "square-filter" { wave = gabble::Wave.Square; }
        for i in iterations {
            var tone = gabble::Tone { wave: wave, frequency: 440.0, duration: 10.0, .. };
            if arguments[2] == "square-fx" {
                tone.lowpass = 4000.0; tone.lowpass_end = 800.0; tone.vibrato_rate = 5.0; tone.vibrato_depth = 0.3;
                tone.end_frequency = 880.0;
            }
            if arguments[2] == "square-filter" { tone.lowpass = 3000.0; tone.highpass = 120.0; }
            let start = clock_ns();
            let clip, error = gabble::synth_tone(tone);
            let elapsed = clock_ns() - start;
            guard error.ok() else { write_stderr(str(error, "\n")); return 1; }
            print("RESULT ns=", elapsed, " frames=", clip.frames(), " rate=", clip.sample_rate, " channels=1 bytes=0 checksum=", checksum(clip.samples));
        }
        return 0;
    }
    if mode == "mix" {
        let voices = number(arguments[2]);
        let voice, voice_error = gabble::synth_tone(gabble::Tone { duration: 0.95, .. });
        guard voice_error.ok() else { return 1; }
        for i in iterations {
            var track, track_error = gabble::silence(10.0);
            guard track_error.ok() else { return 1; }
            let start = clock_ns();
            for v in voices {
                guard gabble::mix_into(track, voice, (v % 9), 0.1).ok() else { return 1; }
            }
            let elapsed = clock_ns() - start;
            print("RESULT ns=", elapsed, " frames=", voices * voice.frames(), " rate=44100 channels=1 bytes=0 checksum=", checksum(track.samples));
        }
        return 0;
    }
    return 2;
}

fn main() { exit(run()); }
