"""Development-only: generate the shared 30 second benchmark inputs in every container Gabble decodes.

Usage: python tools/gen_bench_audio.py OUTPUT_DIR   (needs `pip install av numpy`; nothing here ships)
"""
import sys
from pathlib import Path

import av
import numpy as np

RATE = 44100
SECONDS = 30


def signal():
    """Deterministic music-like stereo signal: a chord progression with vibrato, a bass line and shaped noise."""
    rng = np.random.default_rng(1234)
    t = np.arange(RATE * SECONDS) / RATE
    out = np.zeros((2, t.size))
    notes = [220.0, 277.18, 329.63, 392.0, 164.81, 246.94]
    for index, freq in enumerate(notes):
        gate = 0.5 + 0.5 * np.sin(2 * np.pi * (0.13 + 0.07 * index) * t)
        vibrato = 1 + 0.004 * np.sin(2 * np.pi * 5.1 * t)
        tone = sum(np.sin(2 * np.pi * freq * h * vibrato * t) / h for h in (1, 2, 3, 4, 5))
        pan = index / (len(notes) - 1)
        out[0] += tone * gate * (1 - pan) * 0.12
        out[1] += tone * gate * pan * 0.12
    noise = rng.standard_normal(t.size)
    noise = np.convolve(noise, np.ones(6) / 6, mode="same") * 0.02
    out[0] += noise
    out[1] += np.roll(noise, 17)
    return np.clip(out, -0.95, 0.95).astype(np.float32)


def write(path, codec, fmt, samples, options=None, bitrate=None):
    container = av.open(str(path), "w", options=options or {})
    stream = container.add_stream(codec, rate=RATE)
    stream.layout = "stereo"
    if bitrate:
        stream.bit_rate = bitrate
    if codec == "vorbis":
        stream.codec_context.options = {"strict": "-2"}
    stream.codec_context.format = av.AudioFormat(fmt)
    resampler = av.AudioResampler(format=fmt, layout="stereo", rate=RATE)
    step = 1024
    pts = 0
    for start in range(0, samples.shape[1], step):
        chunk = samples[:, start:start + step]
        if fmt.endswith("p"):
            data = chunk
        else:
            data = chunk.T.reshape(1, -1)
        if fmt.startswith("s16"):
            data = (data * 32767).astype(np.int16)
        frame = av.AudioFrame.from_ndarray(np.ascontiguousarray(data), format=fmt, layout="stereo")
        frame.sample_rate = RATE
        frame.pts = pts
        pts += chunk.shape[1]
        for out in resampler.resample(frame):
            for packet in stream.encode(out):
                container.mux(packet)
    for packet in stream.encode(None):
        container.mux(packet)
    container.close()


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    samples = signal()
    write(out / "bench.wav", "pcm_s16le", "s16", samples)
    write(out / "bench.flac", "flac", "s16", samples)
    write(out / "bench.mp3", "libmp3lame", "fltp", samples, bitrate=192000)
    write(out / "bench.ogg", "vorbis", "fltp", samples, bitrate=160000)
    write(out / "bench.m4a", "aac", "fltp", samples, options={"movflags": "faststart"}, bitrate=160000)
    for path in sorted(out.iterdir()):
        print(path.name, path.stat().st_size)


main()
