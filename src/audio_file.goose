import .aac_reader;
import .clip;
import .flac;
import .flac_write;
import .format;
import .mp3_reader;
import .opus;
import .vorbis;
import os;
import std;

namespace gabble;

struct AudioReader {
    detail_info:      AudioInfo          = AudioInfo {},
    detail_wav:       WavReader          = WavReader {},
    detail_bytes:     const u8[:]        = [],
    detail_mp3:       DetailMp3Reader    = DetailMp3Reader {},
    detail_error:     Error              = Error {},
    detail_vorbis:    DetailVorbisReader = DetailVorbisReader {},
    detail_flac:      DetailFlacReader   = DetailFlacReader {},
    detail_aac:       DetailAacReader    = DetailAacReader {},
    detail_opus:      DetailOpusReader   = DetailOpusReader {},
    detail_workspace: i64[>..]           = [],
}

fn open_audio(bytes: const u8[:]) -> AudioReader, Error {
    var result = AudioReader { detail_wav: WavReader { detail_data: bytes[..0] }, detail_bytes: bytes[..0] };
    if bytes.len < 4 { return result, detail_error(ErrorKind.Truncated, bytes.len); }
    let signature = bytes[..4];
    if signature == "RIFF" || signature == "RF64" || signature == "RIFX" {
        let reader, error = open_wav(bytes);
        if !error.ok() { return result, error; }
        let metadata = reader.info();
        let depth = (detail_bytes_per_sample(metadata.encoding) * 8) as i32;
        result.detail_info = AudioInfo { AudioFormat.Wav, metadata.sample_rate, metadata.channels, depth, metadata.frame_count };
        result.detail_wav = reader;
        return result, Error {};
    }
    if signature == "fLaC" {
        let error = detail_open_flac(bytes, result.detail_flac);
        if !error.ok() { return result, error; }
        result.detail_info = result.detail_flac.metadata;
        result.detail_bytes = bytes;
        return result, Error {};
    }
    if signature == "OggS" {
        var ogg = DetailOggReader {};
        var ident: u8[>..] = [];
        let header_error = detail_ogg_packet(bytes, ogg, ident);
        if !header_error.ok() { return result, header_error; }
        if detail_vorbis_header(ident, 1) {
            result.detail_vorbis.ogg = ogg;
            let error = detail_open_vorbis(bytes, ident, result.detail_vorbis, result.detail_workspace);
            if !error.ok() { return result, error; }
            result.detail_info = result.detail_vorbis.metadata;
        } else if ident.len >= 8 && ident[..8] == "OpusHead" {
            result.detail_opus.ogg = ogg;
            let error = detail_open_opus(bytes, ident, result.detail_opus);
            if !error.ok() { return result, error; }
            result.detail_info = AudioInfo { AudioFormat.Opus, 48000, result.detail_opus.channels, 0, -1 };
        } else { return result, detail_error(ErrorKind.UnknownFormat, 0, "unrecognized Ogg audio codec"); }
        result.detail_bytes = bytes;
        return result, Error {};
    }
    if bytes.len >= 8 {
        let atom = bytes[4..8];
        if atom == "ftyp" || atom == "moov" || atom == "free" || atom == "wide" || atom == "mdat" {
            let error = detail_open_m4a(bytes, result.detail_aac.track);
            if !error.ok() { return result, error; }
            let track = result.detail_aac.track;
            result.detail_info = AudioInfo { AudioFormat.Aac, track.rate, track.channels, 0, track.total };
            result.detail_bytes = bytes;
            return result, Error {};
        }
    }
    let start, id3_error = detail_skip_id3(bytes);
    if !id3_error.ok() { return result, id3_error; }
    if detail_mp3_header(bytes, start).bytes != 0 {
        let error = detail_open_mp3(bytes, start, result.detail_mp3);
        if !error.ok() { return result, error; }
        result.detail_info = result.detail_mp3.metadata;
        result.detail_bytes = bytes;
        return result, Error {};
    }
    return result, detail_error(ErrorKind.UnknownFormat, 0);
}

fn info(reader: const AudioReader&) -> AudioInfo { return reader.detail_info; }

fn inspect_audio(bytes: const u8[:]) -> AudioInfo, Error {
    let reader, error = open_audio(bytes);
    return reader.info(), error;
}

fn read_frames(reader: AudioReader&, out: f32[:]) -> i64, Error {
    if !reader.detail_error.ok() { return 0, reader.detail_error; }
    if reader.detail_info.format == AudioFormat.Wav { return reader.detail_wav.read_frames(out); }
    var count: i64 = 0;
    var error = Error {};
    if reader.detail_info.format == AudioFormat.Flac { count, error = detail_read_flac(reader.detail_bytes, reader.detail_flac, reader.detail_workspace, out); }
    else if reader.detail_info.format == AudioFormat.Mp3 { count, error = detail_read_mp3(reader.detail_bytes, reader.detail_mp3, out); }
    else if reader.detail_info.format == AudioFormat.Vorbis { count, error = detail_read_vorbis(reader.detail_bytes, reader.detail_vorbis, reader.detail_workspace, out); }
    else if reader.detail_info.format == AudioFormat.Aac { count, error = detail_read_aac(reader.detail_bytes, reader.detail_aac, reader.detail_workspace, out); }
    else if reader.detail_info.format == AudioFormat.Opus { count, error = detail_read_opus(reader.detail_bytes, reader.detail_opus, out); }
    else { error = detail_error(ErrorKind.UnknownFormat); }
    if error.kind != ErrorKind.InvalidBuffer { reader.detail_error = error; }
    return count, error;
}

fn decode_audio(bytes: const u8[:], limits: Limits = Limits {}) -> Clip, Error {
    if limits.max_frames < 0 { return Clip {}, detail_error(ErrorKind.InvalidLimit); }
    var reader, error = open_audio(bytes);
    if !error.ok() { return Clip {}, error; }
    let metadata = reader.info();
    if metadata.frame_count > limits.max_frames { return Clip {}, detail_error(ErrorKind.TooLarge); }

    var clip = Clip { metadata.sample_rate, metadata.channels, .. };
    // A known length is filled in place, with no intermediate buffer or regrowth; whatever is left after it (or all of
    // the data, when the length is unknown) goes through the bounded scratch loop below, which also detects excess data.
    let known = metadata.frame_count * metadata.channels;
    if metadata.frame_count > 0 {
        clip.samples.resize(known, 0.0);
        var filled: i64 = 0;
        while filled < known {
            let count, read_error = reader.read_frames(clip.samples[filled..known]);
            if !read_error.ok() { return Clip {}, read_error; }
            if count == 0 { break; }
            filled += count * metadata.channels;
        }
        clip.samples.resize(filled, 0.0);
    }
    var scratch: f32[>..] = [];
    scratch.resize(4096 * metadata.channels, 0.0);
    while true {
        let remaining = limits.max_frames - clip.frames();
        // At the limit, probe one more frame to distinguish EOF from excess data.
        let capacity = min(4095, remaining) + 1;
        let count, read_error = reader.read_frames(scratch[..capacity * metadata.channels]);
        if !read_error.ok() { return Clip {}, read_error; }
        if count > remaining { return Clip {}, detail_error(ErrorKind.TooLarge); }
        if count == 0 { break; }
        clip.samples.append(scratch[..count * metadata.channels]);
    }
    return clip, Error {};
}

fn load_audio(path: const u8[:], limits: Limits = Limits {}) -> Clip, Error {
    if limits.max_frames < 0 { return Clip {}, detail_error(ErrorKind.InvalidLimit); }
    var bytes: u8[>..] = [];
    if !read_file(path, bytes) { return Clip {}, detail_error(ErrorKind.FileRead); }
    return decode_audio(bytes, limits);
}

fn encode_audio(clip: const Clip&, format: AudioFormat, limits: Limits = Limits {}) -> u8[>..], Error {
    if format == AudioFormat.Wav {
        let bytes, error = encode_wav(clip, limits);
        return bytes, error;
    }
    if format == AudioFormat.Flac {
        let bytes, error = encode_flac(clip, limits);
        return bytes, error;
    }
    var bytes: u8[>..] = [];
    if limits.max_frames < 0 { return bytes, detail_error(ErrorKind.InvalidLimit); }
    return bytes, detail_error(ErrorKind.UnsupportedCodec, -1, "encoding target");
}

fn save_audio(path: const u8[:], clip: const Clip&, format: AudioFormat, limits: Limits = Limits {}) -> Error {
    let bytes, error = encode_audio(clip, format, limits);
    if !error.ok() { return error; }
    if !write_file_atomic(path, bytes) { return detail_error(ErrorKind.FileWrite); }
    return Error {};
}
