import .riffle;
import audio;
import std;

namespace riffle;

fn detail_create_sound(clip: const Clip&, error: Error) -> audio::Sound, Error {
    if !error.ok() { return audio::Sound { id: 0 }, error; }
    if clip.sample_rate < 8000 || clip.sample_rate > 192000 {
        return audio::Sound { id: 0 }, detail_error(ErrorKind.Playback, -1, "sample rate must be 8000..192000 Hz");
    }
    if clip.frames() == 0 { return audio::Sound { id: 0 }, detail_error(ErrorKind.Playback, -1, "clip has no frames"); }
    if clip.channels > 2 { return audio::Sound { id: 0 }, detail_error(ErrorKind.Playback, -1, "mixer requires mono or stereo"); }

    let sound = audio::create_sound(clip.samples, clip.sample_rate, clip.channels);
    if sound.id != 0 { return sound, Error {}; }

    var detail: u8[128] = [0; 128];
    let length = clamp(audio::error_into(detail), 0, detail.len);
    return sound, detail_error(ErrorKind.Playback, -1, detail[..length]);
}

// Create a playable sound from a clip you built or processed. Needs the mixer open, a nonempty mono or stereo clip
// and a sample rate of 8,000 through 192,000 Hz.
fn sound_from_clip(clip: const Clip&) -> audio::Sound, Error {
    return detail_create_sound(clip, Error {});
}

fn decode_sound(bytes: const u8[:], limits: Limits = Limits {}) -> audio::Sound, Error {
    let clip, error = decode_audio(bytes, limits);
    return detail_create_sound(clip, error);
}

fn load_sound(path: const u8[:], limits: Limits = Limits {}) -> audio::Sound, Error {
    let clip, error = load_audio(path, limits);
    return detail_create_sound(clip, error);
}
