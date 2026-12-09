"""Development-only benchmark runner: Gabble against symphonia, dr_libs, minimp3 and stb_vorbis.

Usage: python tools/bench.py [--rounds N] [--iterations N] [--cpus LIST] [--only NAME,...] [--no-references]

Builds the Gabble driver (bench/bench.goose) and the reference programs (bench/reference), generates the shared
30 second inputs (tools/gen_bench_audio.py, needs `av` and `numpy`: pass --python PYTHON for an interpreter that has
them), then runs every case interleaved for several rounds and prints medians with the spread. Everything lands in
.artifacts/bench; reference sources are fetched at pinned versions and never committed.
"""
import argparse
import hashlib
import json
import os
import resource
import shutil
import statistics
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".artifacts" / "bench"
EXE = ".exe" if os.name == "nt" else ""

HEADERS = {
    "dr_wav.h": ("https://raw.githubusercontent.com/mackron/dr_libs/dfbebc36e7a17a0f9511798c1bd77d96f0e74413/dr_wav.h",
                 "b5e762adf507b1d7ed02bc479475b5520a80522f32fa8e25701c4279e50f5969"),
    "dr_flac.h": ("https://raw.githubusercontent.com/mackron/dr_libs/dfbebc36e7a17a0f9511798c1bd77d96f0e74413/dr_flac.h",
                  "bd569c910a7c465e481fd50af84e2871e81e2154e30ac510d98f953cc0d5a546"),
    "dr_mp3.h": ("https://raw.githubusercontent.com/mackron/dr_libs/dfbebc36e7a17a0f9511798c1bd77d96f0e74413/dr_mp3.h",
                 "bd539c0cafee96a73b6075607aa3caae375ca1eda7eeb8479b87b33b16212570"),
    "minimp3.h": ("https://raw.githubusercontent.com/lieff/minimp3/6f07938df2190ea8b16962af5fae8bdea3a2d5f3/minimp3.h",
                  "eb4b44812cfe77a358aa1820462cc877473a8d97206009ebecd18b60a123875a"),
    "minimp3_ex.h": ("https://raw.githubusercontent.com/lieff/minimp3/6f07938df2190ea8b16962af5fae8bdea3a2d5f3/minimp3_ex.h",
                     "fcae2c5e1e68ee9af7ed48313a102438de20277aae17bc2427fb10b6ad5681fc"),
    "stb_vorbis.c": ("https://raw.githubusercontent.com/nothings/stb/6b5799bae8a1fe3792691ef4b72ae26434c3e799/stb_vorbis.c",
                     "97a8febc738e6a29fafc8d8bc557c7f17ad3db7ba6544485f59395cc6008b764"),
}

# (case, format, input, reference programs) - reference names map to the runners below.
DECODE_CASES = [
    ("wav", "bench.wav", ["dr_wav", "symphonia"]),
    ("flac", "bench.flac", ["dr_flac", "symphonia"]),
    ("mp3", "bench.mp3", ["dr_mp3", "minimp3", "symphonia"]),
    ("ogg-vorbis", "bench.ogg", ["stb_vorbis", "symphonia"]),
    ("m4a-aac", "bench.m4a", ["symphonia"]),
]
SYNTH_CASES = ["sine", "square", "saw", "triangle", "noise", "square-filter", "square-fx"]
MIX_VOICES = [1, 8, 64]


def run(cmd, **kwargs):
    return subprocess.run(cmd, check=True, **kwargs)


def prepare(python, references):
    WORK.mkdir(parents=True, exist_ok=True)
    gabble = WORK / f"gabble-bench{EXE}"
    run(["goose", "build", "--offline", "bench/bench.goose", "-o", str(gabble)], cwd=ROOT)
    audio = WORK / "audio"
    if not (audio / "bench.m4a").exists():
        run([python, "-I", str(ROOT / "tools" / "gen_bench_audio.py"), str(audio)])
    programs = {"gabble": [str(gabble)]}
    if references:
        include = WORK / "include"
        include.mkdir(exist_ok=True)
        for name, (url, digest) in HEADERS.items():
            target = include / name
            if not target.exists():
                data = urllib.request.urlopen(url).read()
                if hashlib.sha256(data).hexdigest() != digest:
                    raise SystemExit(f"{name}: unexpected content from {url}")
                target.write_bytes(data)
        c_dir = ROOT / "bench" / "reference" / "c"
        ref_c = WORK / f"ref_c{EXE}"
        run(["cc", "-O2", f"-I{include}", str(c_dir / "ref.c"), str(c_dir / "stbv.c"), "-o", str(ref_c), "-lm"])
        for lib in ("dr_wav", "dr_flac", "dr_mp3", "minimp3", "stb_vorbis"):
            programs[lib] = [str(ref_c), lib]
        env = dict(os.environ, CARGO_TARGET_DIR=str(WORK / "rust-target"))
        run(["cargo", "build", "--release", "--locked"], cwd=ROOT / "bench" / "reference" / "rust", env=env)
        programs["symphonia"] = [str(WORK / "rust-target" / "release" / f"gabble-bench-reference{EXE}")]
    return programs, audio


def measure(command, cpus):
    """Run one process, return its RESULT lines and peak resident memory in KiB."""
    prefix = ["taskset", "-c", cpus] if cpus and shutil.which("taskset") else []
    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    out = run(prefix + command, capture_output=True, text=True).stdout
    # ru_maxrss of children is a running maximum; run a fresh process through /usr/bin/time when it is available.
    rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    rows = [dict(item.split("=") for item in line.split()[1:]) for line in out.splitlines() if line.startswith("RESULT")]
    return rows, rss


def peak_rss(command, cpus):
    code = ("import resource,subprocess,sys;"
            "subprocess.run(sys.argv[1:],stdout=subprocess.DEVNULL,check=True);"
            "print(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)")
    prefix = ["taskset", "-c", cpus] if cpus and shutil.which("taskset") else []
    return int(run([sys.executable, "-c", code] + prefix + command, capture_output=True, text=True).stdout)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--iterations", type=int, default=5)
    parser.add_argument("--cpus", default=os.environ.get("BENCH_CPUS", ""))
    parser.add_argument("--only", default="")
    parser.add_argument("--python", default=sys.executable)
    parser.add_argument("--no-references", action="store_true")
    parser.add_argument("--json", default="")
    args = parser.parse_args()
    only = set(filter(None, args.only.split(",")))
    programs, audio = prepare(args.python, not args.no_references)

    cases = []  # (case name, program name, command, inputs-per-iteration unit)
    for name, file, refs in DECODE_CASES:
        for program in ["gabble"] + refs:
            if program not in programs:
                continue
            tail = ["decode", str(audio / file), str(args.iterations)] if program == "gabble" else [str(audio / file), str(args.iterations)]
            cases.append((f"decode-{name}", program, programs[program] + tail))
    for wave in SYNTH_CASES:
        cases.append((f"synth-{wave}", "gabble", programs["gabble"] + ["synth", wave, str(args.iterations)]))
    for voices in MIX_VOICES:
        cases.append((f"mix-{voices}", "gabble", programs["gabble"] + ["mix", str(voices), str(args.iterations)]))
    if only:
        cases = [case for case in cases if case[0] in only]

    samples = {(c, p): [] for c, p, _ in cases}
    info = {}
    for _ in range(args.rounds):  # interleave: one process of every case per round
        for case, program, command in cases:
            rows, _rss = measure(command, args.cpus)
            samples[(case, program)] += [int(row["ns"]) for row in rows]
            info[(case, program)] = rows[-1]

    results = []
    print(f"{'case':<20}{'program':<11}{'median ms':>10}{'min':>9}{'max':>9}{'spread%':>9}{'RTF':>8}{'MB/s in':>9}{'RSS MiB':>9}  checksum")
    for case, program, command in cases:
        values = sorted(samples[(case, program)])
        median = statistics.median(values)
        row = info[(case, program)]
        seconds = int(row["frames"]) / int(row["rate"])
        rss = peak_rss(command[:-1] + ["1"], args.cpus) / 1024
        rtf = seconds / (median / 1e9)
        mbs = int(row["bytes"]) / 1e6 / (median / 1e9) if int(row["bytes"]) else 0
        spread = (values[-1] - values[0]) / median * 100
        print(f"{case:<20}{program:<11}{median / 1e6:>10.2f}{values[0] / 1e6:>9.2f}{values[-1] / 1e6:>9.2f}{spread:>9.1f}{rtf:>8.0f}{mbs:>9.1f}{rss:>9.1f}  {row['checksum']}")
        results.append(dict(case=case, program=program, median_ns=median, min_ns=values[0], max_ns=values[-1],
                            seconds=seconds, rtf=rtf, mb_per_s=mbs, rss_mib=rss, checksum=row["checksum"], samples=len(values)))
    if args.json:
        Path(args.json).write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
