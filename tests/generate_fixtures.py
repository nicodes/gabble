from pathlib import Path
import argparse
import struct
import subprocess
import tempfile


FIXTURES = Path(__file__).parent / "fixtures"
PCM_SUBTYPE = bytes.fromhex("0100000000001000800000aa00389b71")


def chunk(kind, payload):
    return kind + struct.pack("<I", len(payload)) + payload + bytes(len(payload) % 2)


def wav(rate, channels, width, samples, *, mask=None, before_data=b"", after_data=b""):
    stride = channels * width
    format_code = 1 if mask is None else 0xFFFE
    format_data = struct.pack("<HHIIHH", format_code, channels, rate, rate * stride, stride, width * 8)
    if mask is not None:
        format_data += struct.pack("<HHI", 22, width * 8, mask) + PCM_SUBTYPE
    data = b"".join(value.to_bytes(width, "little", signed=True) for value in samples)
    form = b"WAVE" + chunk(b"fmt ", format_data) + before_data + chunk(b"data", data) + after_data
    return b"RIFF" + struct.pack("<I", len(form)) + form


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--flac", action="store_true", help="Regenerate the FLAC fixture with the reference flac executable")
    parser.add_argument("--mp3", action="store_true", help="Regenerate the MP3 fixture with the lame executable")
    parser.add_argument("--vorbis", action="store_true", help="Regenerate the Vorbis fixture with the oggenc executable")
    parser.add_argument("--aac", action="store_true", help="Regenerate the AAC-LC fixture with ffmpeg")
    parser.add_argument("--opus", action="store_true", help="Regenerate the CELT Opus fixture with ffmpeg and libopus")
    options = parser.parse_args()

    FIXTURES.mkdir(exist_ok=True)
    stereo = [-32768, 0, 32767, -16384]
    (FIXTURES / "stereo-pcm16.wav").write_bytes(wav(44100, 2, 2, stereo))
    (FIXTURES / "ancillary-pcm16.wav").write_bytes(
        wav(44100, 2, 2, stereo, before_data=chunk(b"JUNK", b"odd") + chunk(b"test", b""),
            after_data=chunk(b"LIST", b"INFO"))
    )
    (FIXTURES / "mono-pcm24.wav").write_bytes(
        wav(48000, 1, 3, [-8388608, -8388607, -1, 0, 1, 8388607, 32768])
    )
    (FIXTURES / "extensible-pcm16.wav").write_bytes(wav(48000, 1, 2, [-32768, 32767], mask=4))
    (FIXTURES / "extensible-pcm24.wav").write_bytes(wav(48000, 2, 3, [-8388608, 8388607, -1, 1], mask=3))
    (FIXTURES / "empty.wav").write_bytes(wav(44100, 1, 2, []))

    # A short original triangle-wave cue with a decaying envelope.
    rate, duration, period = 48000, 7200, 96
    cue = [(period - 4 * abs(i % period - period // 2)) * (duration - i) * 5200 // (period * duration)
           for i in range(duration)]
    cue_path = FIXTURES.parent.parent / "examples" / "cue.wav"
    cue_path.write_bytes(wav(rate, 1, 2, cue))

    if options.flac:
        stereo = []
        for frame in range(1153):
            left = 67000 - frame * 4099 % 140000
            stereo.extend((left, left - frame % 7 * 15))
        with tempfile.TemporaryDirectory() as scratch:
            source = Path(scratch) / "reference.wav"
            source.write_bytes(wav(48000, 2, 3, stereo, mask=3))
            subprocess.run(
                ["flac", "-f", "-s", "-8", "-b", "256", "--no-padding", "--no-seektable",
                 "-o", str(FIXTURES / "reference-pcm24.flac"), str(source)],
                check=True,
            )
    if options.mp3:
        subprocess.run(
            ["lame", "--silent", "-b", "64", "--tt", "Splash test", str(cue_path),
             str(FIXTURES / "reference-cue.mp3")],
            check=True,
        )
    if options.vorbis:
        subprocess.run(
            ["oggenc", "-Q", "-q", "4", "-s", "140355", "-o",
             str(FIXTURES / "reference-cue.ogg"), str(cue_path)],
            check=True,
        )
    if options.aac:
        subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-y", "-i", str(cue_path), "-c:a", "aac",
             "-b:a", "80k", "-movflags", "+faststart", str(FIXTURES / "reference-cue.m4a")],
            check=True,
        )
    if options.opus:
        subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-y", "-i", str(cue_path), "-c:a", "libopus",
             "-application", "lowdelay", "-b:a", "64k", str(FIXTURES / "reference-cue.opus")],
            check=True,
        )


if __name__ == "__main__":
    main()
