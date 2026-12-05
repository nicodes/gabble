from pathlib import Path
import struct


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
    (FIXTURES.parent.parent / "examples" / "cue.wav").write_bytes(wav(rate, 1, 2, cue))


if __name__ == "__main__":
    main()
