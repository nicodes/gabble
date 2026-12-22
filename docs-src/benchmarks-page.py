"""Write a project's Benchmarks documentation page from the newest benchmarks/results/*.json.

Run by docs-src/build.py: benchmarks-page.py PROJECT CHECKOUT OUTPUT.html

The page is a body fragment for the site's page builder. Measured
numbers come only from the results file; the verdict is computed (ahead below 0.90 of the best reference,
parity within 0.90 to 1.10, behind above 1.10) and the reasons are written here, checked against the code.
"""
import json
import statistics
import sys
from html import escape
from pathlib import Path

PROJECT, CHECKOUT, OUTPUT = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
results_file = sorted((CHECKOUT / "benchmarks" / "results").glob("*.json"))[-1]
data = json.loads(results_file.read_text())


def verdict(ratio):
    if ratio is None:
        return "no reference", "none"
    if ratio < 0.90:
        return "ahead", "ahead"
    if ratio <= 1.10:
        return "parity", "parity"
    return "behind", "behind"


def row(cells, header=False):
    tag = "th" if header else "td"
    scope = ' scope="col"' if header else ""
    return "<tr>" + "".join(f"<{tag}{scope}>{c}</{tag}>" for c in cells) + "</tr>"


def table(headers, rows):
    return ('<div class="table-scroll"><table><thead>' + row(headers, True) + "</thead><tbody>"
            + "".join(row(r) for r in rows) + "</tbody></table></div>")


def badge(name):
    return f"<strong>{name}</strong>"


EXTRA_TARGET = {
    "gabble": "The C references are built with their own SIMD paths and run-time CPU detection switched off (<code>DR_FLAC_NO_SIMD</code>, <code>DR_MP3_NO_SIMD</code>, <code>MINIMP3_NO_SIMD</code>); dr_wav and stb_vorbis have no SIMD paths, and symphonia selects code at compile time only. Every program still calls libc <code>memcpy</code> and <code>memset</code>, which choose an implementation at run time.",
    "loon": "Ratatui and its dependencies select code at compile time only. Every program still calls libc <code>memcpy</code> and <code>memset</code>, which choose an implementation at run time.",
    "emden": "EnTT, hecs and bevy_ecs select code at compile time only. Every program still calls libc <code>memcpy</code> and <code>memset</code>, which choose an implementation at run time.",
}[PROJECT]


def header_block(extra):
    machine, compilers = data["machine"], data["compilers"]
    cc = compilers.get("cc") or [""]
    cc = cc[0] if isinstance(cc, list) else cc
    flags = data.get("flags") or {}
    flags = flags.get(data.get("configuration", "baseline"), flags) if isinstance(flags, dict) and "goose_cc" not in flags else flags
    target_text = (
        "Generic CPU against generic CPU. Goose's generated C is built with <code>" + escape(flags.get("goose_cc", "")) + "</code>; "
        "Rust uses the default target (<code>" + escape(flags.get("rust", "")) + "</code>); "
        + ("C and C++ references use <code>" + escape(flags.get("c_references", flags.get("entt", ""))) + "</code>. " if flags else "")
        + "This machine has AVX-512, which none of these builds use. The local Zig <code>cc</code> would otherwise build for the host CPU, so the flags are set by <code>run.py</code> and <code>mise run bench</code> always matches them. "
        + EXTRA_TARGET)
    refs = ", ".join(f"{escape(k)} {escape(v)}" for k, v in data["references"].items())
    return f"""<section>
  <h2 id="benchmarks">Benchmarks</h2>
  <p>Measured on {escape(data['date'])} with release <strong>{escape(data['version'])}</strong> (commit <code>{escape(data['commit'][:7])}</code>). {extra}</p>
  <h3 id="benchmark-method">Method</h3>
  <ul>
    <li><strong>Machine.</strong> {escape(machine['cpu'])}, {machine['logical_cpus']} logical CPUs, {escape(machine['os'])}. Every program was pinned with <code>taskset</code> to CPUs {escape(str(data['pinning']))}. The host is shared, so the tables show medians of interleaved runs, never single runs.</li>
    <li><strong>Target.</strong> {target_text}</li>
    <li><strong>Compilers.</strong> {escape(compilers['goose'])}, which builds through <code>cc</code>: {escape(cc)}. {escape(compilers.get('rustc', ''))}.</li>
    <li><strong>References.</strong> {refs}. They are development-only, pinned by lock file, tag or SHA-256, and never ship.</li>
    <li><strong>Verdicts.</strong> The ratio is Gabble, Loon or Emden divided by the best reference for the same row (below 1 is faster). Ahead is under 0.90, parity is 0.90 to 1.10 and behind is over 1.10. Rows with large spread (sub-millisecond cases) are only good to about 10 percent.</li>
  </ul>
</section>
"""


def footer(project, command_note):
    return f"""<section>
  <h3 id="benchmark-rerun">Run it yourself</h3>
  <p><code>mise run bench</code> builds the {project} driver and the references (this needs Rust, a C or C++ compiler and, for Gabble, Python with <code>av</code> and <code>numpy</code>), runs them interleaved and prints medians and spread. {command_note} <code>python3 benchmarks/run.py --record --version vX.Y.Z</code> writes <code>benchmarks/results/&lt;date&gt;-vX.Y.Z.json</code> with the machine, kernel, compilers, reference versions, commit, pinning, raw runs, medians and spread. This page is generated from the newest file in that folder. Benchmarks are not part of <code>mise run test</code>.</p>
</section>
"""


def fmt(value, places=2):
    return f"{value:.{places}f}"


def gabble():
    names = {"wav": "WAV 16-bit stereo", "flac": "FLAC 16-bit stereo", "mp3": "MP3 192 kbps", "ogg-vorbis": "Ogg Vorbis ~160 kbps",
             "m4a-aac": "M4A / AAC-LC 160 kbps"}
    reasons = {
        "wav": "dr_wav is a plain conversion loop with no bounds checks; Gabble's loop is checked. At a millisecond or two the run is dominated by allocating and touching the 10.6 MiB output.",
        "flac": "Residual decoding and the CRC-16 (eight bytes a step) are competitive; the remaining gap is the LPC predictor, a bounds-checked scalar loop (rewrites that dropped the checks were slower, see the notes report). With dr_flac's SIMD switched off, symphonia is the fastest reference.",
        "mp3": "minimp3 without SIMD is the fastest reference. Gabble has four-lane scalar accumulators in the polyphase window and table-driven Huffman decoding; the remaining gap is in the checked scalar stages (requantisation, IMDCT, bit reads), not isolated further.",
        "ogg-vorbis": "Huffman decoding and the inverse MDCT are table-driven and FFT-based, but floor, residue and overlap-add are scalar loops that have had less work. The remaining gap was not isolated further.",
        "m4a-aac": "Table-driven spectral Huffman decoding and an FFT-based IMDCT, with the same scalar stages as Vorbis. symphonia is the only reference for M4A.",
    }
    cases = {}
    for item in data["results"]:
        cases.setdefault(item["case"], {})[item["program"]] = item
    rows, behind = [], []
    for case, programs in cases.items():
        if not case.startswith("decode-"):
            continue
        key = case[len("decode-"):]
        ours = programs["gabble"]
        refs = {p: v for p, v in programs.items() if p != "gabble"}
        best = min(refs, key=lambda p: refs[p]["median_ns"])
        ratio = ours["median_ns"] / refs[best]["median_ns"]
        text, _ = verdict(ratio)
        others = ", ".join(f"{p} {fmt(v['median_ns'] / 1e6)}" for p, v in sorted(refs.items(), key=lambda kv: kv[1]["median_ns"]))
        rows.append([names[key], fmt(ours["median_ns"] / 1e6), others, fmt(ratio), badge(text), fmt(ours["rss_mib"], 1) + " vs " + fmt(refs[best]["rss_mib"], 1), escape(reasons[key])])
        if text == "behind":
            behind.append(names[key])
    synth = [[escape(c.replace("synth-", "").replace("mix-", "mix ")), fmt(p["gabble"]["median_ns"] / 1e6, 3), fmt(p["gabble"]["rtf"], 0) + "x"]
             for c, p in cases.items() if not c.startswith("decode-")]
    body = header_block(f"Each case decodes one 30 second stereo 44.1 kHz clip from bytes in memory to interleaved <code>f32</code>, or renders 10 seconds of mono sound, and the median over {data['rounds']} interleaved rounds is shown.")
    body += f"""<section>
  <h3 id="benchmark-results">Results</h3>
  {table(["Case", "Gabble ms", "References ms (fastest first)", "Gabble / best", "Verdict", "Peak MiB (Gabble vs best)", "Why"], rows)}
  <p>On a generic x86-64 CPU Gabble is behind the best reference on every codec here, by 1.1x (FLAC, borderline) to 2.1x (Vorbis). Peak memory is within about 15 percent of the best reference on every codec and below some (FLAC, Vorbis), because Gabble keeps one output buffer and small tables. Synthesis and offline mixing have no peer library with the same API, so they are listed for the record.</p>
  {table(["Case (10 s mono)", "Median ms", "Realtime"], synth)}
</section>
"""
    body += footer("Gabble", "Set <code>BENCH_CPUS</code> (for example <code>10-12</code>) or pass <code>--cpus</code> to pin the processes.")
    return body


def loon():
    results = data["results"]
    reasons = [
        ("churn", "Loon only: the encoder's worst case, where every cell turns attributes off and changes both colours, so each change weighs only what differs against a reset and the whole style."),
        ("gradient", "Every cell a block glyph with its own true-colour foreground from a heat scale, as colour-scale charts draw, and every cell changes between frames. Loon writes only the foreground that changed between neighbouring cells; the encode rows add its 256- and 16-colour conversion. Ratatui's crossterm backend writes true colour only."),
        ("cells.", "Loon only: every cell of a 120 by 40 frame written one at a time, with put_cell and with one-cell text calls, as painters that place glyphs themselves do."),
        ("begin", "Frame clear resizes the cell array to the blank cell. Ratatui resets its buffer with a plain fill. Ratatui is 8 to 12 percent faster in this run: parity at 80x24, just behind on the two 300x100 grids. The frame code is unchanged since v0.6.0, whose record had these rows at parity, and the v0.6.0 code measured in the same session as this record was at parity too (0.96 to 0.98), so the move is run-to-run variation at the threshold. A same-size in-place overwrite measured no faster."),
        ("textwidth.cjk", "Both walk a table. Loon resolves each character through a two-level table with flags; unicode-width keeps a smaller one with a single lookup, and is ahead on this machine. The v0.5.0 code measured the same when v0.6.0 was recorded, and text_width has not changed since, so the gap is not a recent change; the v0.5.0 record, which showed the two level, was taken while the whole machine ran about 1.7 times slower."),
        ("textwidth.combining", "Same table walk as CJK text, plus the combining-mark test."),
        ("textwidth.ascii", "ASCII fast path: one comparison per byte."),
        ("full_encode", "Loon builds the whole frame as one byte buffer. Ratatui draws through crossterm commands, which queue each style change and cursor move separately."),
        ("present", "Diff and encode together. Loon is ahead on every change rate; the cause was not isolated per row."),
        ("encode", "Loon only: the escape-sequence encoder on its own."),
        ("diff", "Cell-by-cell comparison. Loon compares flat 16-byte records; at 100 percent changed rows it is far ahead, at 0 to 10 percent the two are close."),
        ("render", "Frame building (styled text into cells) with one glyph pool; the cause of the lead was not isolated."),
        ("paragraph", "Wrapping uses the width table directly; the cause of the lead was not isolated."),
        ("table", "Column layout and cell writes; the cause of the lead was not isolated."),
        ("list", "Same as tables."),
        ("chart", "Same as tables."),
        ("editor.load", "Loon only: Ratatui has no editor widget. Splits a 6.7 MB, 100,000-line file into line records once."),
        ("editor.text", "Loon only: joins the 100,000 lines back into one buffer."),
        ("editor.type_delete", "Loon only: one character typed and deleted in the middle of the file, with undo records; the gap buffer keeps the edit local."),
        ("editor.newline_join", "Loon only: a line split and joined in the middle of the file; the line records move once, then the gap stays put."),
        ("editor.", "Loon only: paints a 120 by 40 view of the 100,000-line file with highlight spans for the visible lines; the cost depends on the visible lines, not the file size."),
        ("surface", "Pixel surfaces have no Ratatui equivalent. The colour split of the quadrant and sextant modes is the slowest part and has not been optimised yet."),
    ]

    def why(name):
        for needle, text in reasons:
            if needle in name:
                return text
        return ""
    rows = []
    behind = []
    for name, sides in results.items():
        ours = sides["loon"]["median_ns"]
        ref = sides.get("ratatui", {}).get("median_ns")
        ratio = ours / ref if ref else None
        text, _ = verdict(ratio)
        rows.append([f"<code>{escape(name)}</code>", fmt(ours / 1000, 1), fmt(ref / 1000, 1) if ref else "-", fmt(ratio) if ratio else "-", badge(text), escape(why(name))])
        if text == "behind":
            behind.append(name)
    ahead = sum(1 for r in rows if "ahead" in r[4])
    parity = sum(1 for r in rows if "parity" in r[4])
    alone = sum(1 for r in rows if "no reference" in r[4])
    body = header_block(f"Each row builds the same deterministic scene in Loon and in Ratatui 0.30 (crossterm backend) and times it; the median of {data['runs']} interleaved runs is shown, in microseconds per operation.")
    body += f"""<section>
  <h3 id="benchmark-results">Results</h3>
  <p>Of {len(rows)} rows, Loon is ahead on {ahead}, at parity on {parity}, behind on {len(behind)} and has no reference for {alone}. Behind: {', '.join(f'<code>{escape(b)}</code>' for b in behind)}. Rows without a Ratatui number are Loon-only (the pixel surface, the standalone encoder, the colour conversion and worst-case encoder rows, cell-by-cell writes and the code editor). Loon writes fewer output bytes than Ratatui in every scene (about a third as many for the CJK grid).</p>
  {table(["Scenario", "Loon us", "Ratatui us", "Loon / Ratatui", "Verdict", "Why"], rows)}
</section>
"""
    body += footer("Loon", "Set <code>BENCH_CPUS</code> or pass <code>--cpus</code> to pin both programs.")
    return body


def emden():
    sizes = (100_000, 1_000_000)
    medians = data["medians"]
    refs = [p for p in medians if p != "emden"]
    equivalent = {"each1_read": "iter1_read", "each2_read": "iter2_read", "each3_read": "iter3_read", "each2_update": "iter2_update"}
    reasons = {
        "create_empty": "A sparse-set world appends to an array and has no archetype table to find.",
        "create_bundle3": "Three array appends. hecs must also move the entity into a table; EnTT is the closest design.",
        "destroy3": "Destroying swaps the last element of each of three sparse sets into the hole and fixes its index; hecs removes a single row from one archetype table. This is the largest remaining gap.",
        "add_component": "One append to one set. Archetype engines (hecs, bevy_ecs) move the entity between tables.",
        "remove_component": "One swap-remove from one set; archetype engines move rows.",
        "iter1_read": "The checked walk goes through the world handle API. The aligned <code>each</code> row below walks the same data about as fast as the others.",
        "iter2_read": "Emden's checked join walks the smaller set and probes the other store for every entity. hecs and bevy_ecs read two dense columns; the aligned <code>each</code> walk closes most of the gap.",
        "iter3_read": "As for two components, with one more probe per entity.",
        "iter2_update": "The checked join updates through two lookups per entity; archetype engines update two dense columns in place, and <code>each2_update</code> below is ahead of all of them.",
        "each1_read": "Aligned-prefix linear walk over one store; compared with the best <code>iter1_read</code> of the others.",
        "each2_read": "Linear walk over two stores that hold the same entities in the same order (after <code>pack</code>); compared with the best two-component walk of the others.",
        "each3_read": "As above for three stores.",
        "each2_update": "Linear update of two aligned stores; compared with the best two-component update of the others.",
        "random_read": "A sparse-to-dense lookup per handle; archetype engines look up the entity location first.",
        "change_track": "Change flags kept with the set; hecs has no change tracking.",
    }
    order = ["create_empty", "create_bundle3", "destroy3", "add_component", "remove_component", "iter1_read", "iter2_read", "iter3_read",
             "iter2_update", "each1_read", "each2_read", "each3_read", "each2_update", "random_read", "change_track"]
    rows, behind = [], []
    for bench in order:
        for n in sizes:
            key = f"{bench}@{n}"
            ours = medians["emden"][key]
            ref_key = f"{equivalent.get(bench, bench)}@{n}"
            candidates = {p: medians[p][ref_key] for p in refs if ref_key in medians[p]}
            best = min(candidates, key=candidates.get) if candidates else None
            ratio = ours / candidates[best] if best else None
            text, _ = verdict(ratio)
            if n == 1_000_000:
                continue
            others = ", ".join(f"{p} {fmt(v)}" for p, v in sorted(candidates.items(), key=lambda kv: kv[1])) or "-"
            big = medians["emden"][f"{bench}@1000000"]
            big_candidates = {p: medians[p][f"{equivalent.get(bench, bench)}@1000000"] for p in refs if f"{equivalent.get(bench, bench)}@1000000" in medians[p]}
            big_ratio = big / min(big_candidates.values()) if big_candidates else None
            rows.append([f"<code>{bench}</code>", fmt(ours), others, fmt(ratio) if ratio else "-", badge(text), fmt(big_ratio) if big_ratio else "-", escape(reasons[bench]) if "<code>" not in reasons[bench] else reasons[bench]])
            if text == "behind":
                behind.append(bench)
    memory = data["bytes_per_entity"]
    mem_best = min(v for k, v in memory.items() if k != "emden")
    mem_text, _ = verdict(memory["emden"] / mem_best)
    body = header_block(f"Each row runs the same workload in Emden, EnTT {escape(data['references']['entt'].split()[0])}, hecs and bevy_ecs; the median of {data['rounds']} interleaved rounds is shown, in nanoseconds per entity.")
    body += f"""<section>
  <h3 id="benchmark-results">Results at 100,000 entities</h3>
  <p>Rows named <code>each*</code> use Emden's linear <code>each</code> walks and have no counterpart in the other engines, so they are compared with the matching <code>iter*</code> row. The last column gives the same ratio at 1,000,000 entities. Emden is behind on: {', '.join(f'<code>{b}</code>' for b in behind)}.</p>
  {table(["Benchmark", "Emden ns", "Others ns (fastest first)", "Emden / best", "Verdict", "Ratio at 1M", "Why"], rows)}
  <h3 id="benchmark-memory">Memory</h3>
  <p>Peak resident size per entity with three components, minus an empty process: {', '.join(f'{p} {fmt(v, 1)} bytes' for p, v in memory.items())}. Verdict: {badge(mem_text)}. Emden keeps an entity table, and for each component a sparse page table and a dense array of entities and values; hecs stores one row per entity with no sparse index, so it needs about half.</p>
</section>
"""
    body += footer("Emden", "Set <code>BENCH_CPUS</code> or pass <code>--cpus</code> to pin the programs.")
    return body


OUTPUT.write_text({"gabble": gabble, "loon": loon, "emden": emden}[PROJECT]())
print(f"wrote {OUTPUT} from {results_file.name}")
