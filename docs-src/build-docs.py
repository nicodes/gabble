"""Generate Gabble's public page sources from templates, tested example programs and the library source.

Run by docs-src/build.py.

Templates in `src/*.in.html` become `pages/*.html`. Two directives are expanded:
  {{file:NAME}}        the downloadable program `downloads/NAME` as a copyable listing
  {{fn:NAME:FUNCTION}} one top-level function of a downloadable program as a listing
  {{style}}            Gabble's site-local styles from src/local.css
  {{api-index}}        a linked index of every public symbol
  {{api}}              the API reference, generated from the Gabble checkout's Goose sources
The build fails when a public symbol has no description in API below, so the reference cannot fall behind the source.
"""

import re
import sys
from html import escape
from pathlib import Path

HERE = Path(__file__).resolve().parent
TAG = "v0.4.2"
SOURCE_URL = f"https://github.com/nicodes/gabble/blob/{TAG}/"

# (file, group) in documentation order. Each group becomes one section of the reference.
GROUPS = [
    ("detect", "Formats and generic audio calls", "gabble.goose", ["src/format.goose", "src/audio_file.goose", "src/flac_write.goose"],
     "Format detection, inspection, streaming readers and whole-clip decode and export for every supported format."),
    ("clips", "Clips, limits and WAV", "gabble.goose", ["src/clip.goose", "src/wav.goose"],
     "The owned Clip, the frame limits, and the WAV-specific readers and writers for code that only handles WAV."),
    ("errors", "Errors", "gabble.goose", ["src/errors.goose"],
     "Every fallible call returns an Error value."),
    ("playback", "gabble.playback", "playback.goose", ["playback.goose"],
     "Turn decoded audio into sounds in Goose's bundled mixer. Add import gabble.playback; and import audio;."),
    ("synth", "gabble.synth", "synth.goose", ["synth.goose"],
     "Procedural sound effects. Needs no audio device, so asset tools can use it too."),
]

# One description per public symbol. Values are HTML.
API = {
    "AudioFormat": "The detected container and codec. <code>Unknown</code> is the default of an empty <code>AudioInfo</code>; "
                   "<code>Aac</code> is AAC-LC in an M4A file, and <code>Vorbis</code> and <code>Opus</code> are Ogg streams.",
    "AudioInfo": "What a file declares. <code>sample_rate</code> is in Hz. <code>bits_per_sample</code> is the source bit depth "
                 "and is 0 for lossy codecs (MP3, Vorbis, Opus, M4A). <code>frame_count</code> is -1 when the length is not known when "
                 "the file is opened, as with Ogg Vorbis and Ogg Opus. Ogg Opus always reports 48,000 Hz.",
    "AudioReader": "An incremental decoder over caller-owned bytes. Create it with <code>open_audio</code>. It borrows the byte slice, "
                   "so keep the bytes alive and unchanged while you read. Its fields are private.",
    "open_audio": "Detect the format from the bytes and open a streaming decoder. Detection looks at the signature (<code>RIFF</code>, "
                  "<code>fLaC</code>, <code>OggS</code>, an MP4 box, then an optional ID3v2 tag followed by an MP3 frame header). "
                  "Returns <code>Truncated</code> for fewer than four bytes, <code>UnknownFormat</code> for an unrecognized signature "
                  "and the format-specific error kind for a damaged header.",
    "AudioReader.info": "The reader's <code>AudioInfo</code>. Available as soon as the reader opens.",
    "AudioReader.read_frames": "Fill <code>out</code> with normalized interleaved <code>f32</code> samples and return the number of frames written "
                  "(not samples). Pass a nonempty buffer whose length is a multiple of the channel count, otherwise the call returns "
                  "<code>InvalidBuffer</code>. A successful read of 0 frames into a nonempty buffer is the end of the stream. "
                  "The unused tail of the buffer is left unchanged. After a decoding error the reader keeps returning that error. "
                  "An error can accompany frames written before the damaged part.",
    "inspect_audio": "Open the bytes just far enough to read their <code>AudioInfo</code>. The cheapest way to ask what a file is.",
    "Clip": "An owned decoded clip: interleaved <code>f32</code> samples in [-1, 1] with their <code>sample_rate</code> and "
            "<code>channels</code>. One stereo frame is two entries, left then right.",
    "Limits": "Caps for whole-clip operations. <code>max_frames</code> defaults to 2,000,000 and must not be negative "
              "(<code>InvalidLimit</code>). Exceeding it returns <code>TooLarge</code>.",
    "Clip.frames": "The number of frames: <code>samples.len / channels</code>, or 0 for an empty or malformed clip.",
    "decode_audio": "Decode all of the bytes of any supported format into a <code>Clip</code>. The declared length is checked against "
                    "<code>limits.max_frames</code> up front when it is known, and the running total is checked while decoding when it is not.",
    "load_audio": "Read a file with <code>read_file</code> and decode it. Reads the whole file before applying the frame limit. "
                  "Returns <code>FileRead</code> when the file cannot be read.",
    "encode_audio": "Encode a clip as <code>AudioFormat.Wav</code> (PCM16) or <code>AudioFormat.Flac</code> (24-bit, lossless). "
                    "Any other format returns <code>UnsupportedCodec</code>. Samples must be finite and within [-1, 1] "
                    "(<code>InvalidClip</code> otherwise).",
    "save_audio": "Encode a clip and write the file atomically (<code>FileWrite</code> on failure).",
    "encode_flac": "The FLAC encoder behind <code>encode_audio</code>. Requires a nonempty clip of 1 to 8 channels at 1 to 1,048,575 Hz. "
                   "Output is 24-bit PCM with fixed-predictor and Rice coding in 4,096-frame blocks.",
    "decode_wav": "Decode a WAV into a <code>Clip</code>. Like <code>decode_audio</code> but accepts only WAV.",
    "load_wav": "Read and decode a WAV file.",
    "encode_wav": "Encode a mono or stereo clip as PCM16 WAV. Samples are rounded to 16 bits and clamped; they must be finite and within "
                  "[-1, 1]. More than two channels returns <code>InvalidClip</code>.",
    "save_wav": "Encode a clip as PCM16 WAV and write the file atomically.",
    "WavEncoding": "The sample encoding of a WAV file. Gabble reads 16-bit and 24-bit integer PCM.",
    "WavInfo": "What a WAV declares: rate in Hz, channels (1 or 2), encoding and frame count.",
    "WavReader": "A streaming WAV decoder over caller-owned bytes. Create it with <code>open_wav</code>. Keep the bytes alive while reading.",
    "open_wav": "Parse the RIFF structure and open a reader. Rejects <code>RIFX</code> and <code>RF64</code> with <code>UnsupportedFormat</code>, as it does "
                "non-PCM tags, more than two channels and bit depths other than 16 and 24. Unknown chunks are skipped.",
    "WavReader.info": "The reader's <code>WavInfo</code>.",
    "WavReader.read_frames": "Like <code>AudioReader.read_frames</code>, for WAV. 16-bit samples map to value / 32768 and 24-bit samples are exact in <code>f32</code>.",
    "ErrorKind": "What went wrong. Branch on this. <code>Ok</code> is the zero value.",
    "Error": "A result status. <code>byte_offset</code> is the input position of the problem or -1 when none applies. <code>detail</code> is up to 128 bytes of "
             "extra text. Check <code>err.ok()</code> before using a returned value.",
    "Error.ok": "True when <code>kind == ErrorKind.Ok</code>.",
    "Error.format": "Formats the error for <code>str(err)</code> and <code>print</code>: a message for the kind, then <code> at byte N</code> and "
                    "<code> (detail)</code> when present.",
    "sound_from_clip": "Create a playable <code>audio::Sound</code> from a clip you built or processed. The mixer must be open (device or offline), "
                       "the clip nonempty, mono or stereo, at 8,000 to 192,000 Hz. Returns <code>ErrorKind.Playback</code> with the mixer's message otherwise. "
                       "The mixer copies the samples, so the clip can change or go away afterwards.",
    "decode_sound": "Decode bytes of any supported format and create a sound. Use this for embedded assets (<code>embed_file</code>) and downloaded bytes.",
    "load_sound": "Read a file, decode it and create a sound. Call it on the main thread with the mixer open. "
                  "Release the sound with <code>audio::release_sound</code>.",
    "Wave": "The oscillator shape. Square and saw edges are band-limited (PolyBLEP) to limit aliasing. <code>Noise</code> is a seeded step generator.",
    "Envelope": "Linear attack, decay and release times in seconds around a sustain level from 0 to 1. Times are 0 to 600 seconds.",
    "Tone": "One note. It is held for <code>duration</code> seconds and then rings out for <code>envelope.release</code> more, so the clip is "
            "<code>duration + release</code> long. See the <a href=\"#tones\">field table</a> for ranges.",
    "synth_tone": "Render a tone into a mono <code>Clip</code> at <code>tone.sample_rate</code>. Deterministic: the same <code>Tone</code> always gives the same samples. "
                  "A field outside its range returns <code>ErrorKind.InvalidTone</code> with a detail naming it. Longer than <code>limits.max_frames</code> returns <code>TooLarge</code>.",
    "silence": "A mono clip of silence of the given length, to mix tones into. The length is 0 to 600 seconds and the rate 8,000 to 192,000 Hz "
               "(<code>InvalidTone</code> otherwise).",
    "mix_into": "Add <code>source</code> times <code>gain</code> into <code>target</code>, starting <code>offset</code> seconds in. Grows the target when the source runs past its end. "
                "Both clips must be mono at one sample rate. Offset is 0 to 600 and gain -16 to 16 (<code>InvalidClip</code> otherwise). "
                "The sum is clamped to [-1, 1].",
    "scale": "Multiply every sample by <code>gain</code> in place, clamping to [-1, 1].",
}

RECEIVER_NAMES = {"AudioReader": "reader", "WavReader": "reader", "Clip": "clip", "Error": "err"}
SKIP_PRIVATE = re.compile(r"^(detail_|DETAIL_)")


def split_top_level(text):
    """Yield (comment_lines, start_line, kind, name, block) for every top-level item."""
    lines = text.split("\n")
    index = 0
    comments = []
    while index < len(lines):
        line = lines[index]
        if line.startswith("//"):
            comments.append(line[2:].strip())
            index += 1
            continue
        match = re.match(r"(fn|struct|enum|const|let) ([A-Za-z_][A-Za-z0-9_]*)", line)
        if not match:
            comments = []
            index += 1
            continue
        kind, name = match.groups()
        start = index
        depth = 0
        seen = False
        end = index
        while end < len(lines):
            depth += lines[end].count("{") - lines[end].count("}")
            seen = seen or "{" in lines[end]
            if (seen or lines[end].rstrip().endswith(";")) and depth == 0:
                break
            end += 1
        yield comments, start + 1, kind, name, lines[start:end + 1]
        comments = []
        index = end + 1


def function_signature(block):
    text = "\n".join(block)
    depth = 0
    seen = False
    for position, char in enumerate(text):
        if char == "(":
            depth += 1
            seen = True
        elif char == ")":
            depth -= 1
        elif char == "{" and seen and depth == 0:
            return re.sub(r"\s+", " ", text[:position]).strip()
    raise ValueError("no function body in " + block[0])


def public_fields(block):
    inner = []
    for line in block[1:-1]:
        if SKIP_PRIVATE.match(line.strip()):
            continue
        inner.append(line.rstrip())
    return inner


def render_item(path, line, kind, name, block):
    """Return (key, display name, signature code, receiver or None)."""
    receiver = None
    if kind == "fn":
        signature = function_signature(block)
        params = re.match(r"fn [A-Za-z_0-9]+\((.*?)\)", signature)
        first = params.group(1).split(",")[0] if params else ""
        method = re.match(r"\s*[a-z_]+: (?:const )?([A-Z][A-Za-z]+)&", first)
        if method and name in ("info", "read_frames", "frames"):
            receiver = method.group(1)
        if name in ("format", "ok") and receiver is None and "Error" in signature:
            receiver = "Error"
        return signature, receiver
    if kind in ("struct", "enum"):
        text = "\n".join(block)
        if len(block) == 1 or ("{" in block[0] and "}" in block[0]):
            return re.sub(r"\s+", " ", text).replace("{ ", "{ ").strip(), None
        fields = public_fields(block)
        if kind == "struct" and len(fields) != len(block) - 2:
            fields.append("    // private fields")
        return "\n".join([block[0]] + fields + [block[-1]]), None
    return "\n".join(block), None


def build_api(gabble):
    html = []
    seen_keys = set()
    index_rows = []
    for slug, title, _entry, files, lead in GROUPS:
        html.append(f'<h3 id="api-{slug}">{escape(title)}</h3>')
        html.append(f"<p>{escape(lead)}</p>")
        for relative in files:
            text = (gabble / relative).read_text(encoding="utf-8")
            for comments, line, kind, name, block in split_top_level(text):
                if SKIP_PRIVATE.match(name) or kind in ("const", "let"):
                    continue
                signature, receiver = render_item(relative, line, kind, name, block)
                key = f"{receiver}.{name}" if receiver else name
                if key not in API:
                    raise ValueError(f"Add an API description for {key} ({relative}:{line})")
                seen_keys.add(key)
                identifier = "api-" + key.lower().replace(".", "-")
                label = f"{RECEIVER_NAMES[receiver]}.{name}" if receiver else name
                index_rows.append((slug, identifier, label, kind))
                code = escape(signature)
                html.append(
                    f'<div class="api-entry" id="{identifier}">'
                    f'<div class="api-head"><span class="api-kind">{kind}</span> <a href="#{identifier}">{escape(label)}</a>'
                    f'<a class="api-source" href="{SOURCE_URL}{relative}#L{line}">{relative}:{line}</a></div>'
                    f'<pre tabindex="0"><code>{code}</code></pre>'
                    f"<p>{API[key]}</p></div>"
                )
    missing = set(API) - seen_keys
    if missing:
        raise ValueError(f"API descriptions without a public symbol: {sorted(missing)}")
    return "\n".join(html), index_rows


def listing(name, body, caption=None):
    return (
        f'<div class="listing"><div class="listing-bar"><strong><span class="file-icon" aria-hidden="true"></span>{escape(caption or name)}</strong>'
        f'<button type="button" class="copy" data-copy aria-label="Copy {escape(caption or name)}" hidden></button></div>'
        f'<pre tabindex="0"><code>{escape(body.rstrip())}</code></pre></div>'
    )


def function_body(text, function):
    lines = text.split("\n")
    for start, line in enumerate(lines):
        if line.startswith(f"fn {function}("):
            for end in range(start, len(lines)):
                if lines[end] == "}":
                    return "\n".join(lines[start:end + 1])
    raise ValueError(f"No function {function}")


def expand(template, gabble):
    api_html, rows = build_api(gabble)

    def file_directive(match):
        name = match.group(1)
        return listing(name, (HERE / "downloads" / name).read_text(encoding="utf-8"))

    def function_directive(match):
        name, function = match.groups()
        body = function_body((HERE / "downloads" / name).read_text(encoding="utf-8"), function)
        return listing(f"{function} from {name}", body)

    template = re.sub(r"\{\{file:([A-Za-z_.]+)\}\}", file_directive, template)
    template = re.sub(r"\{\{fn:([A-Za-z_.]+):([A-Za-z_]+)\}\}", function_directive, template)
    index = []
    for slug, title, *_ in GROUPS:
        links = ", ".join(
            f'<a href="#{identifier}"><code>{escape(label)}</code></a>' for group, identifier, label, _kind in rows if group == slug
        )
        index.append(f'<div><dt><a href="#api-{slug}">{escape(title)}</a></dt><dd>{links}</dd></div>')
    template = template.replace("{{api-index}}", '<dl class="api-map">' + "".join(index) + "</dl>")
    css = (HERE / "src" / "local.css").read_text(encoding="utf-8").strip()
    template = template.replace("{{style}}", f"<style>\n{css}\n</style>")
    return template.replace("{{api}}", api_html)


def main():
    gabble = Path(sys.argv[1]).resolve(strict=True)
    for source in sorted((HERE / "src").glob("*.in.html")):
        target = HERE / "pages" / source.name.replace(".in.html", ".html")
        target.write_text(expand(source.read_text(encoding="utf-8"), gabble), encoding="utf-8")
        print(f"Wrote {target.name}")


if __name__ == "__main__":
    main()
