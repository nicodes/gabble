namespace gabble;

enum AudioFormat { Unknown, Wav, Flac, Mp3, Vorbis, Aac, Opus }

struct AudioInfo {
    format:          AudioFormat = AudioFormat.Unknown,
    sample_rate:     i32         = 0,
    channels:        i32         = 0,
    bits_per_sample: i32         = 0,
    frame_count:     i64         = -1,
}
