from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import wave


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests" / "fixtures" / "stereo-pcm16.wav"


def run_goose(source, *arguments, cwd, env):
    completed = subprocess.run(
        ["goose", "run", "--offline", "--debug", str(source), "--", *map(str, arguments)],
        cwd=cwd, env=env, capture_output=True, text=True, timeout=30,
    )
    if completed.returncode != 0:
        raise RuntimeError(f"{source.name} exited {completed.returncode}\n{completed.stdout}{completed.stderr}")
    return completed.stdout


def stage_consumer(source, directory):
    target = directory / source.name
    text = source.read_text(encoding="utf-8")
    target.write_text(text.replace('import gabble from "..";', 'import gabble from "../gabble";'), encoding="utf-8")
    return target


def main():
    with tempfile.TemporaryDirectory(prefix="gabble-consumer-") as scratch:
        stage = Path(scratch)
        package = stage / "gabble"
        consumer = stage / "consumer"
        package.mkdir()
        consumer.mkdir()
        for source in ("gabble.goose", "playback.goose", "synth.goose"):
            shutil.copyfile(ROOT / source, package / source)
        shutil.copytree(ROOT / "src", package / "src")
        shutil.copytree(FIXTURE.parent, consumer / "fixtures")
        env = dict(os.environ, GOOSE_HOME=str(stage / "goose-home"))

        input_path = stage / "stereo input.wav"
        shutil.copyfile(FIXTURE, input_path)
        output = stage / "output.wav"
        inspect = stage_consumer(ROOT / "examples" / "inspect.goose", consumer)
        summary = run_goose(inspect, input_path, output, cwd=consumer, env=env)
        if "2 frames at 44100 Hz, 2 channel(s)" not in summary:
            raise AssertionError(f"unexpected inspection output: {summary}")
        with wave.open(str(output), "rb") as decoded:
            actual = (decoded.getnchannels(), decoded.getsampwidth(), decoded.getframerate(), decoded.getnframes())
            if actual != (2, 2, 44100, 2) or decoded.readframes(2) != bytes.fromhex("00800000ff7f00c0"):
                raise AssertionError("independent WAV reader found unexpected audio")
        if output.read_bytes() != FIXTURE.read_bytes():
            raise AssertionError("export differs from the original canonical WAV")

        paths = stage_consumer(ROOT / "tests" / "io.goose", consumer)
        print(run_goose(paths, input_path, output, stage / "missing" / "file.wav", cwd=consumer, env=env), end="")
        playback = stage_consumer(ROOT / "tests" / "playback.goose", consumer)
        print(run_goose(playback, input_path, cwd=consumer, env=env), end="")
        synth = stage_consumer(ROOT / "tests" / "synth.goose", consumer)
        print(run_goose(synth, cwd=consumer, env=env), end="")
        print("Independent Gabble consumer checks passed")


if __name__ == "__main__":
    main()
