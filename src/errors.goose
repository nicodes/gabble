import std;

namespace gabble;

enum ErrorKind {
    Ok,
    FileRead,
    FileWrite,
    InvalidWav,
    UnsupportedFormat,
    Truncated,
    InvalidLimit,
    TooLarge,
    InvalidBuffer,
    InvalidClip,
    Playback,
    UnknownFormat,
    InvalidFlac,
    InvalidMp3,
    InvalidOgg,
    InvalidVorbis,
    InvalidM4a,
    InvalidOpus,
    UnsupportedCodec,
    InvalidTone,
}

struct Error {
    kind:        ErrorKind = ErrorKind.Ok,
    byte_offset: i64       = -1,
    detail:      u8[..128] = [],
}

fn ok(error: Error) -> bool { return error.kind == ErrorKind.Ok; }

fn format(out: u8[>..]&, error: Error) {
    let message = match error.kind {
        Ok => "ok",
        FileRead => "could not read WAV file",
        FileWrite => "could not write WAV file",
        InvalidWav => "invalid WAV",
        UnsupportedFormat => "unsupported WAV format",
        Truncated => "truncated WAV",
        InvalidLimit => "frame limit must be nonnegative",
        TooLarge => "WAV exceeds size limit",
        InvalidBuffer => "output buffer needs complete frames",
        InvalidClip => "invalid PCM clip",
        Playback => "could not create sound",
        UnknownFormat => "unrecognized audio format",
        InvalidFlac => "invalid FLAC",
        InvalidMp3 => "invalid MP3",
        InvalidOgg => "invalid Ogg stream",
        InvalidVorbis => "invalid Vorbis",
        InvalidM4a => "invalid M4A",
        InvalidOpus => "invalid Opus",
        UnsupportedCodec => "unsupported audio codec",
        InvalidTone => "invalid synthesized tone",
    };
    ::format(out, message);
    if error.byte_offset >= 0 { ::format(out, " at byte ", error.byte_offset); }
    if error.detail.len > 0 { ::format(out, " (", error.detail, ")"); }
}

fn detail_error(kind: ErrorKind, byte_offset: i64 = -1, detail: const u8[:] = "") -> Error {
    var error = Error { kind, byte_offset, .. };
    error.detail.append(detail[..min(detail.len, error.detail.cap)]);
    return error;
}
