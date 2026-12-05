from pathlib import Path
import os
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / ".artifacts"
OUTPUT = ARTIFACTS / "build"
EXE = ".exe" if os.name == "nt" else ""
FIXTURE = ROOT / "tests" / "fixtures" / "stereo-pcm16.wav"


def build(source, output):
    subprocess.run(["goose", "build", "--offline", source, "-o", str(output)], cwd=ROOT, check=True)


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="riffle-build-", dir=ARTIFACTS) as scratch:
        stage = Path(scratch)
        inspect = stage / f"riffle-inspect{EXE}"
        play = stage / f"riffle-play{EXE}"
        build("examples/inspect.goose", inspect)
        build("examples/play.goose", play)

        rendered = stage / "round-trip.wav"
        subprocess.run([str(inspect), str(FIXTURE), str(rendered)], cwd=stage, check=True, timeout=15)
        if rendered.read_bytes() != FIXTURE.read_bytes():
            raise AssertionError("native inspector did not round-trip the fixture")
        subprocess.run(
            [str(play), str(ROOT / "examples" / "cue.wav")], cwd=stage,
            env=dict(os.environ, SDL_AUDIO_DRIVER="dummy"), check=True, timeout=15,
        )

        inspect.replace(OUTPUT / inspect.name)
        play.replace(OUTPUT / play.name)
    print(f"Built and verified Riffle examples in {OUTPUT}")


if __name__ == "__main__":
    main()
