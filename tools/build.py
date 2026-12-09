from pathlib import Path
import os
import subprocess
import tempfile
import wave


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / ".artifacts"
OUTPUT = ARTIFACTS / "build"
EXE = ".exe" if os.name == "nt" else ""
FIXTURE = ROOT / "tests" / "fixtures" / "stereo-pcm16.wav"


def build(source, output):
    subprocess.run(["goose", "build", "--offline", source, "-o", str(output)], cwd=ROOT, check=True)


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="gabble-build-", dir=ARTIFACTS) as scratch:
        stage = Path(scratch)
        inspect = stage / f"gabble-inspect{EXE}"
        play = stage / f"gabble-play{EXE}"
        build("examples/inspect.goose", inspect)
        build("examples/play.goose", play)
        synth = stage / f"gabble-synth{EXE}"
        build("examples/synth.goose", synth)

        rendered = stage / "round-trip.wav"
        subprocess.run([str(inspect), str(FIXTURE), str(rendered)], cwd=stage, check=True, timeout=15)
        if rendered.read_bytes() != FIXTURE.read_bytes():
            raise AssertionError("native inspector did not round-trip the fixture")
        subprocess.run(
            [str(play), str(ROOT / "examples" / "cue.wav")], cwd=stage,
            env=dict(os.environ, SDL_AUDIO_DRIVER="dummy"), check=True, timeout=15,
        )

        chime = stage / "chime.wav"
        subprocess.run([str(synth), str(chime)], cwd=stage, check=True, timeout=15)
        again = stage / "chime-again.wav"
        subprocess.run([str(synth), str(again), "--play"], cwd=stage,
                       env=dict(os.environ, SDL_AUDIO_DRIVER="dummy"), check=True, timeout=15)
        with wave.open(str(chime), "rb") as decoded:
            audible = max(abs(int.from_bytes(frame[:2], "little", signed=True)) for frame in iter(lambda: decoded.readframes(1), b""))
            if (decoded.getnchannels(), decoded.getframerate(), decoded.getnframes()) != (1, 44100, 17640) or audible < 3000:
                raise AssertionError("native synthesis example rendered unexpected audio")
        if chime.read_bytes() != again.read_bytes():
            raise AssertionError("native synthesis example is not deterministic")

        inspect.replace(OUTPUT / inspect.name)
        play.replace(OUTPUT / play.name)
        synth.replace(OUTPUT / synth.name)
    print(f"Built and verified Gabble examples in {OUTPUT}")


if __name__ == "__main__":
    main()
