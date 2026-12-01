"""Compare Gemini Transcribe, Gemini flash-lite, gemini-3.8-flash and local Parakeet on a clip directory.

Clips should be 16 kHz mono WAV, the format voxtype records.

--segment instead measures what silence trimming and phrase splitting save: each
clip is sent whole, trimmed, as VAD phrases, and as phrases with the previous
phrase's transcript as context. Phrases are sent untrimmed, as the live pipeline
sends them. The context variant runs phrases sequentially, so the previous
transcript is always available: the IDEAL case of the live pipeline, which never
waits for context and may send a phrase without it.

--pipeline measures the live phrase pipeline against a running adapter (--url)
on synthetic espeak-ng speech: per-stage latency, clipping, and word error rate.
--stop-tap and --whole vary it; --write-clips writes the clips for the engine mode.
"""

import argparse
import difflib
import io
import json
import math
import os
import statistics
import subprocess
import sys
import threading
import time
import unicodedata
from dataclasses import dataclass, replace
from pathlib import Path

import adapter
import numpy as np
import phrases
import silence
import testclips

FLASH_LITE_MODEL = "gemini-3.5-flash-lite"
FLASH_3_8_MODEL = "gemini-3.8-flash"
FLASH_LITE_PROMPT = (
    "Transcribe this audio verbatim. The speech may mix Hebrew and English. "
    "Keep each word in the language it was spoken in; do not translate. "
    "Output only the transcript."
)


def gemini_transcribe(key, clip):
    # No VAD model configured means no trimming rather than a startup error.
    trim = adapter.trim_config_from_environ(os.environ) if os.environ.get("VOXTYPE_GEMINI_VAD_MODEL") else None
    config = adapter.Config(
        api_key=key,
        vocabulary=adapter.split_list(os.environ.get("VOXTYPE_GEMINI_VOCABULARY", "")),
        language_codes=adapter.split_list(os.environ.get("VOXTYPE_GEMINI_LANGUAGE_CODES", "")),
        timeout_secs=60,
        smart=adapter.smart_from_environ(os.environ),
        trim=trim,
    )
    return adapter.transcribe(config, clip.read_bytes(), "audio/wav").text


def flash_verbatim(key, clip, model, thinking_level):
    return adapter.call_gemini(
        adapter.DEFAULT_BASE_URL,
        key,
        60,
        model,
        [
            {"type": "text", "text": FLASH_LITE_PROMPT},
            adapter.audio_part(clip.read_bytes(), "audio/wav"),
        ],
        {"thinking_level": thinking_level},
    )


def parakeet(clip):
    result = subprocess.run(
        ["voxtype", "--model", "parakeet-tdt-0.6b-v3", "transcribe", str(clip)],
        capture_output=True,
        text=True,
        timeout=120,
        check=True,
    )
    # stdout carries log lines, then a blank line, then the transcript.
    _, separator, transcript = result.stdout.strip().rpartition("\n\n")
    return transcript.strip() if separator else ""


def attempt(fn, *args):
    try:
        return fn(*args)
    except (adapter.UpstreamError, OSError, subprocess.SubprocessError) as err:
        return f"<error: {err}>"


@dataclass
class Variant:
    text: str
    sent: float
    n_phrases: int | None = None


class PhraseCollector:
    """Stands in for PhrasePipeline: keeps the segments run() would transcribe."""

    def __init__(self):
        self.segments = []

    def submit(self, segment, release=None):
        self.segments.append(segment.samples)

    def close(self):
        return True


def word_diff(a, b):
    """Word edits between two transcripts, ignoring case and punctuation."""
    words_a = [w.casefold() for w in adapter.TOKEN.findall(a)]
    words_b = [w.casefold() for w in adapter.TOKEN.findall(b)]
    ops = difflib.SequenceMatcher(None, words_a, words_b, autojunk=False).get_opcodes()
    return sum(max(i2 - i1, j2 - j1) for tag, i1, i2, j1, j2 in ops if tag != "equal")


def split_phrases(wav, args):
    pcm = (np.clip(silence.mono_16k(wav), -1.0, 1.0) * 32767).astype("<i2").tobytes()
    collector = PhraseCollector()
    phrases.run(
        io.BytesIO(pcm),
        phrases.StreamingVad(args.vad_model, pause_s=args.pause, pre_roll_s=args.pre_roll),
        phrases.Merger(min_s=args.min_phrase, hold_s=args.hold),
        collector,
    )
    return collector.segments


def phrase_wav(samples):
    pcm = (np.clip(samples, -1.0, 1.0) * 32767).astype("<i2")
    return silence.write_wav(silence.Wav(silence.VAD_RATE, 1, pcm.tobytes(), len(pcm)))


def transcribe_whole(config, data, wav, args):
    result = adapter.transcribe(replace(config, trim=None), data, "audio/wav")
    return Variant(result.text, wav.seconds)


def transcribe_trimmed(config, data, wav, args):
    result = adapter.transcribe(config, data, "audio/wav")
    return Variant(result.text, result.seconds_sent)


def transcribe_phrases(config, data, wav, args, context=False):
    segments = split_phrases(wav, args)
    texts = []
    sent = 0.0
    previous = None
    for samples in segments:
        result = adapter.transcribe(config, phrase_wav(samples), "audio/wav", prompt=previous, trim=False)
        sent += result.seconds_sent
        if result.text:
            texts.append(result.text)
            if context:
                previous = result.text
    return Variant(" ".join(texts), sent, len(segments))


def transcribe_phrases_with_context(config, data, wav, args):
    return transcribe_phrases(config, data, wav, args, context=True)


def segment_config(key, args):
    return adapter.Config(
        api_key=key,
        vocabulary=adapter.split_list(os.environ.get("VOXTYPE_GEMINI_VOCABULARY", "")),
        language_codes=adapter.split_list(os.environ.get("VOXTYPE_GEMINI_LANGUAGE_CODES", "")),
        timeout_secs=60,
        base_url=args.base_url,
        smart=adapter.smart_from_environ(os.environ),
        trim=adapter.TrimConfig(args.vad_model, args.max_silence_ms, args.pad_ms),
    )


def segment_rows(clip, key, args):
    """Returns (duration, [(label, Variant or error text, word diff vs whole or None)])."""
    data = clip.read_bytes()
    wav = silence.read_wav(data)
    if wav is None:
        raise ValueError("not a 16-bit PCM WAV")
    config = segment_config(key, args)
    variants = (
        ("whole", transcribe_whole),
        ("trimmed", transcribe_trimmed),
        ("phrases", transcribe_phrases),
        ("phrases+context", transcribe_phrases_with_context),
    )
    rows = []
    whole = None
    for label, fn in variants:
        result = attempt(fn, config, data, wav, args)
        if label == "whole":
            whole = result
        diff = None
        if label != "whole" and isinstance(result, Variant) and isinstance(whole, Variant):
            diff = word_diff(whole.text, result.text)
        rows.append((label, result, diff))
    return wav.seconds, rows


def cell(text):
    return " ".join(str(text).replace("|", "\\|").split())


def segment_main(args, key, clips):
    totals = {}
    covered = 0
    if args.markdown:
        print("| clip | variant | sent (s) | vs whole (words) | transcript |")
        print("|---|---|---|---|---|")
    for clip in clips:
        try:
            duration, rows = segment_rows(clip, key, args)
        except (OSError, ValueError) as err:
            duration, rows = None, [("", f"<error: {err}>", None)]
        if not args.markdown:
            print(f"== {clip.name}" + ("" if duration is None else f" ({duration:.1f}s)"))
        # a failed variant would skew the savings percentages, so such clips stay out of the totals
        if all(isinstance(result, Variant) for _, result, _ in rows):
            covered += 1
            for label, result, _ in rows:
                totals[label] = totals.get(label, 0.0) + result.sent
        for label, result, diff in rows:
            if not isinstance(result, Variant):
                if args.markdown:
                    print(f"| {cell(clip.name)} | {label or '-'} | - | - | {cell(result)} |")
                else:
                    print(f"  {label:<18} {result}" if label else f"  {result}")
                continue
            if args.markdown:
                vs = "-" if diff is None else diff
                print(f"| {cell(clip.name)} | {label} | {result.sent:.1f} | {vs} | {cell(result.text)} |")
                continue
            count = "" if result.n_phrases is None else f"{result.n_phrases} phrases  "
            print(f"  {label:<18} {result.sent:.1f}s  {count}{result.text}")
            if diff is not None:
                print(f"    diff vs whole: {diff} words")
    scope = f"{covered} of {len(clips)} clips, {len(clips) - covered} excluded"
    if not args.markdown:
        print(f"== totals (seconds sent; {scope})")
    for label, total in totals.items():
        share = f"{100 * total / totals['whole']:.0f}% of whole" if totals.get("whole") else "-"
        if args.markdown:
            print(f"| total ({scope}) | {label} | {total:.1f} | - | {share} |")
        else:
            print(f"  {label:<18} {total:.1f}s  {share}")


STAGES = (
    "vad",
    "hold",
    "hold_short",
    "request",
    "upstream",
    "overhead",
    "local",
    "wait",
    "type",
    "start_clip",
    "end_clip",
    "hangover",
    "e2e",
)
STOP_TAP_STAGES = ("request", "upstream", "overhead", "wait", "type", "e2e")
STOP_TAP_DELAY_S = 0.3  # a Right Alt tap right after the last word


def words(text):
    text = unicodedata.normalize("NFKD", text)
    kept = (c for c in text if unicodedata.category(c) != "Mn" and unicodedata.category(c)[0] != "P")
    return "".join(kept).casefold().split()


def _step(cell, kind):
    """cell is (errors, substitutions, insertions, deletions); kind indexes the one that grows."""
    return tuple(v + (i in (0, kind)) for i, v in enumerate(cell))


def wer_counts(reference, hypothesis):
    """Word-level Levenshtein as (substitutions, insertions, deletions)."""
    ref, hyp = words(reference), words(hypothesis)
    previous = [(j, 0, j, 0) for j in range(len(hyp) + 1)]
    for i, r in enumerate(ref, 1):
        row = [(i, 0, 0, i)]
        for j, h in enumerate(hyp, 1):
            row.append(
                min(
                    previous[j - 1] if r == h else _step(previous[j - 1], 1),
                    _step(row[j - 1], 2),
                    _step(previous[j], 3),
                )
            )
        previous = row
    return previous[-1][1:]


def wer(reference, hypothesis):
    return sum(wer_counts(reference, hypothesis)) / max(1, len(words(reference)))


CATEGORIES = {
    "overall": lambda g: True,
    "en": lambda g: g["lang"] == "en",
    "he": lambda g: g["lang"] == "he",
    "short": lambda g: g["short"] is True,
    "long": lambda g: g["short"] is False,
}


def wer_summary(groups, kind):
    summary = {}
    for name, belongs in CATEGORIES.items():
        chosen = [g for g in groups if belongs(g)]
        sub = ins = dele = ref_words = 0
        for g in chosen:
            s, i, d = wer_counts(g["ref"], g[kind])
            sub, ins, dele, ref_words = sub + s, ins + i, dele + d, ref_words + len(words(g["ref"]))
        summary[name] = {
            "n": len(chosen),
            "wer": (sub + ins + dele) / max(1, ref_words),
            "sub": sub,
            "ins": ins,
            "del": dele,
            "ref_words": ref_words,
        }
    return summary


def stat(values):
    values = sorted(v for v in values if v is not None)
    if not values:
        return {"n": 0, "median": None, "p90": None}
    return {"n": len(values), "median": statistics.median(values), "p90": values[math.ceil(0.9 * len(values)) - 1]}


class PacedStream:
    """Hands out a 16 kHz 16-bit mono byte stream at capture speed."""

    def __init__(self, stream):
        self._stream = stream
        self._began = None
        self._read = 0

    def read(self, n):
        if self._began is None:
            self._began = time.monotonic()
        data = self._stream.read(n)
        self._read += len(data)
        time.sleep(max(0.0, self._began + self._read / (2 * phrases.VAD_RATE) - time.monotonic()))
        return data


class StopAfter:
    """Sets an event once the stream has delivered `seconds` of audio."""

    def __init__(self, stream, seconds, event):
        self._stream = stream
        self._limit = seconds * 2 * phrases.VAD_RATE
        self._event = event
        self._read = 0

    def read(self, n):
        data = self._stream.read(n)
        self._read += len(data)
        if self._read >= self._limit:
            self._event.set()
        return data


def run_session(args, samples, stop_after_s=None):
    """One live-like pass of samples through the production pipeline: (segments submitted, records)."""
    records, emitted = [], []

    def report(record):
        raw = str(emitted.pop(0)) if record["type_s"] is not None else ""
        records.append({**record, "raw": raw, "clean": phrases.clean_text(raw, phrases.DEFAULT_FILLERS)})

    pipeline = phrases.PhrasePipeline(
        phrases.FallbackTranscriber(args.url, None, lambda message: None),
        emitted.append,
        context=not args.no_context,
        report=report,
    )
    stream = io.BytesIO((np.clip(samples, -1.0, 1.0) * 32767).astype("<i2").tobytes())
    if not args.no_pacing:
        stream = PacedStream(stream)
    stop = None
    if stop_after_s is not None:
        stop = threading.Event()
        stream = StopAfter(stream, stop_after_s, stop)
    submitted = phrases.run(
        stream,
        phrases.StreamingVad(args.vad_model, pause_s=args.pause, pre_roll_s=args.pre_roll),
        phrases.Merger(min_s=args.min_phrase, hold_s=args.hold),
        pipeline,
        stop=stop,
    )
    return submitted, records


def analyze(truths, records):
    """Matches each record's segment to the truths it overlaps: (stage samples, WER groups, records)."""
    records = sorted(records, key=lambda r: r["start"])
    covered = [
        [i for i, t in enumerate(truths) if min(r["end"], t.end) > max(r["start"], t.start)] for r in records
    ]
    first, last = {}, {}
    for k, indexes in enumerate(covered):
        for i in indexes:
            first.setdefault(i, k)
            last[i] = k

    rows = {name: [] for name in STAGES}
    for k, (r, indexes) in enumerate(zip(records, covered)):
        request, upstream, wait, typed = r["request_s"], r["upstream_s"], r["order_wait_s"], r["type_s"]
        hold = r["release"] - r["cut"]
        rows["vad"].append(r["cut"] - r["end"])
        rows["hold"].append(hold)
        if indexes and all(truths[i].short for i in indexes):
            rows["hold_short"].append(hold)
        if r["source"] == "gemini":
            rows["request"].append(request)
            rows["upstream"].append(upstream)
            rows["overhead"].append(None if upstream is None else request - upstream)
        if r["source"] == "local":
            rows["local"].append(request)
        rows["wait"].append(wait)
        rows["type"].append(typed)
        if indexes and first[indexes[0]] == k:
            rows["start_clip"].append(r["start"] - truths[indexes[0]].start)
        if indexes and last[indexes[-1]] == k:
            spoken_end = truths[indexes[-1]].end
            rows["end_clip"].append(spoken_end - r["end"])
            rows["hangover"].append(r["cut"] - spoken_end)
            if None not in (request, wait, typed):
                rows["e2e"].append(r["release"] - spoken_end + request + wait + typed)

    parent = list(range(len(truths)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for indexes in covered:
        for i in indexes[1:]:
            parent[find(i)] = find(indexes[0])
    members = {}
    for i in range(len(truths)):
        members.setdefault(find(i), [])
        members[find(i)].append(i)
    heard = {root: {"raw": [], "clean": []} for root in members}
    stray = {"raw": [], "clean": []}
    for r, indexes in zip(records, covered):
        bucket = heard[find(indexes[0])] if indexes else stray
        for kind in bucket:
            bucket[kind].append(r[kind])
    groups = []
    for root, indexes in members.items():
        chosen = [truths[i] for i in indexes]
        langs = {t.lang for t in chosen}
        groups.append(
            {
                "lang": langs.pop() if len(langs) == 1 else "mixed",
                "short": all(t.short for t in chosen),
                "ref": " ".join(t.text for t in chosen),
                **{kind: " ".join(filter(None, parts)) for kind, parts in heard[root].items()},
            }
        )
    if any(stray["raw"]):
        groups.append(
            {"lang": None, "short": None, "ref": "", **{k: " ".join(filter(None, v)) for k, v in stray.items()}}
        )
    out = [{**r, "truths": [truths[i].id for i in indexes]} for r, indexes in zip(records, covered)]
    return rows, groups, out


def measure_pipeline(args, utterances):
    stages = {name: [] for name in STAGES}
    groups, out, submitted = [], [], 0
    for _ in range(args.repeat):
        batches = [[u] for u in utterances] if args.stop_tap else [utterances]
        for batch in batches:
            samples, truths = testclips.assemble(batch)
            stop_after = truths[-1].end + STOP_TAP_DELAY_S if args.stop_tap else None
            count, records = run_session(args, samples, stop_after)
            rows, session_groups, session_out = analyze(truths, records)
            submitted += count
            groups += session_groups
            out += session_out
            for name, values in rows.items():
                stages[name] += values
    shown = STOP_TAP_STAGES if args.stop_tap else STAGES
    return {
        "mode": "stop-tap" if args.stop_tap else "pipeline",
        "records": out,
        "stages": {name: stat(stages[name]) for name in shown},
        "wer": {kind: wer_summary(groups, kind) for kind in ("raw", "clean")},
        "counts": {
            "submitted": submitted,
            "reported": len(out),
            "cancelled": submitted - len(out),
            "local": sum(r["source"] == "local" for r in out),
            "empty": sum(r["outcome"] == "empty" for r in out),
            "failed": sum(r["outcome"] == "failed" for r in out),
        },
    }


def measure_whole(args, utterances):
    out, groups, failed = [], [], 0
    for _ in range(args.repeat):
        for u in utterances:
            try:
                raw = str(phrases.adapter_transcribe(args.url, testclips.render(u), None))
            except (OSError, ValueError):
                raw, failed = "", failed + 1
            clean = phrases.clean_text(raw, phrases.DEFAULT_FILLERS)
            out.append({"id": u.id, "raw": raw, "clean": clean})
            groups.append({"lang": u.lang, "short": u.short, "ref": u.text, "raw": raw, "clean": clean})
    return {
        "mode": "whole",
        "records": out,
        "wer": {kind: wer_summary(groups, kind) for kind in ("raw", "clean")},
        "counts": {"failed": failed},
    }


def table(header, rows, markdown):
    if markdown:
        print("| " + " | ".join(header) + " |")
        print("|" + "---|" * len(header))
        for row in rows:
            print("| " + " | ".join(row) + " |")
        return
    widths = [max(len(cell) for cell in column) for column in zip(header, *rows)]
    for row in (header, *rows):
        print("  " + "  ".join(cell.ljust(width) for cell, width in zip(row, widths)).rstrip())


def print_result(result, markdown):
    def seconds(value):
        return "-" if value is None else f"{value:.3f}"

    sections = []
    if "stages" in result:
        rows = [
            [name.replace("_short", " (short)"), str(s["n"]), seconds(s["median"]), seconds(s["p90"])]
            for name, s in result["stages"].items()
        ]
        sections.append(("stages (seconds)", ["stage", "n", "median (s)", "p90 (s)"], rows))
    rows = []
    for name in CATEGORIES:
        raw, clean = (result["wer"][kind][name] for kind in ("raw", "clean"))
        rows.append(
            [
                name,
                str(raw["n"]),
                str(raw["ref_words"]),
                f"{100 * raw['wer']:.1f}%",
                f"{raw['ins']}/{raw['del']}/{raw['sub']}",
                f"{100 * clean['wer']:.1f}%",
                f"{clean['ins']}/{clean['del']}/{clean['sub']}",
            ]
        )
    sections.append(
        ("word error rate", ["wer set", "n", "ref words", "raw", "raw ins/del/sub", "clean", "clean ins/del/sub"], rows)
    )
    sections.append(("counts", list(result["counts"]), [[str(v) for v in result["counts"].values()]]))
    for title, header, rows in sections:
        if not markdown:
            print(f"== {title}")
        table(header, rows, markdown)
        print()


def write_clips(args, utterances):
    args.write_clips.mkdir(parents=True, exist_ok=True)
    for u in utterances:
        (args.write_clips / f"{u.id}.wav").write_bytes(testclips.to_wav_bytes(testclips.render(u), testclips.RATE))
    refs = {u.id: u.text for u in utterances}
    (args.write_clips / "refs.json").write_text(json.dumps(refs, ensure_ascii=False, indent=2), encoding="utf-8")


def pipeline_main(args, utterances):
    result = (measure_whole if args.whole else measure_pipeline)(args, utterances)
    if args.json:
        args.json.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print_result(result, args.markdown)


def main(argv=None):
    env = os.environ.get
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--key-file", default=env("VOXTYPE_GEMINI_KEY_FILE"))
    parser.add_argument("--segment", action="store_true", help="compare whole, trimmed, phrases and phrases+context instead of the engines")
    parser.add_argument("--base-url", default=env("VOXTYPE_GEMINI_BASE_URL", adapter.DEFAULT_BASE_URL), help="--segment only")
    parser.add_argument("--vad-model", default=env("VOXTYPE_GEMINI_VAD_MODEL"), help="--segment only; required there")
    parser.add_argument("--pause", type=float, default=float(env("VOXTYPE_GEMINI_PHRASE_PAUSE_SECS", 0.9)))
    parser.add_argument("--min-phrase", type=float, default=float(env("VOXTYPE_GEMINI_PHRASE_MIN_SECS", 1.5)))
    parser.add_argument("--hold", type=float, default=float(env("VOXTYPE_GEMINI_PHRASE_HOLD_SECS", 2.0)))
    parser.add_argument("--pre-roll", type=float, default=float(env("VOXTYPE_GEMINI_PHRASE_PRE_ROLL_SECS", 0.2)))
    parser.add_argument("--max-silence-ms", type=int, default=int(env("VOXTYPE_GEMINI_SILENCE_MAX_MS", 300)))
    parser.add_argument("--pad-ms", type=int, default=int(env("VOXTYPE_GEMINI_SILENCE_PAD_MS", 200)))
    parser.add_argument("--markdown", action="store_true", help="--segment and --pipeline: emit Markdown tables")
    parser.add_argument("--pipeline", action="store_true", help="measure the live phrase pipeline against --url")
    parser.add_argument("--url", help="--pipeline: adapter base URL; required there")
    parser.add_argument("--no-context", action="store_true", help="--pipeline: send no previous-phrase prompt")
    parser.add_argument("--clips", help="--pipeline, --write-clips: <set>[:n], sets: " + ", ".join(testclips.SETS))
    parser.add_argument("--stop-tap", action="store_true", help="--pipeline: one session per utterance, stopped 0.3 s after it ends")
    parser.add_argument("--whole", action="store_true", help="--pipeline: post each utterance unsplit; WER only")
    parser.add_argument("--no-pacing", action="store_true", help="--pipeline: read the stream as fast as possible")
    parser.add_argument("--repeat", type=int, default=1, help="--pipeline: passes over the clips")
    parser.add_argument("--json", type=Path, help="--pipeline: write the full result here")
    parser.add_argument("--write-clips", type=Path, help="write the synthetic clips and refs.json here, then exit")
    parser.add_argument("--short-only", action="store_true", help="--write-clips: only the short utterances")
    parser.add_argument("dir", type=Path, nargs="?")
    args = parser.parse_args(argv)
    try:
        utterances = testclips.select(args.clips)
    except ValueError as err:
        parser.error(str(err))
    if args.write_clips:
        write_clips(args, [u for u in utterances if u.short or not args.short_only])
        return
    if args.pipeline:
        if not args.url:
            parser.error("--url is required with --pipeline")
        if not args.vad_model:
            parser.error("--vad-model (or VOXTYPE_GEMINI_VAD_MODEL) is required with --pipeline")
        if args.stop_tap and args.whole:
            parser.error("--stop-tap and --whole are exclusive")
        pipeline_main(args, utterances)
        return
    if args.stop_tap or args.whole:
        parser.error("--stop-tap and --whole need --pipeline")
    if not args.key_file:
        parser.error("--key-file or VOXTYPE_GEMINI_KEY_FILE required")
    if not args.dir:
        parser.error("dir is required")
    if args.segment and not args.vad_model:
        parser.error("--vad-model (or VOXTYPE_GEMINI_VAD_MODEL) is required with --segment")
    key = Path(args.key_file).read_text().strip()

    clips = sorted(args.dir.glob("*.wav"))
    if not clips:
        sys.exit(f"no .wav clips in {args.dir}")
    if args.segment:
        segment_main(args, key, clips)
        return
    for clip in clips:
        print(f"== {clip.name}")
        for label, fn, fn_args in (
            ("Gemini Transcribe", gemini_transcribe, (key, clip)),
            (FLASH_LITE_MODEL, flash_verbatim, (key, clip, FLASH_LITE_MODEL, "minimal")),
            ("Parakeet (local)", parakeet, (clip,)),
            # gemini-3.8-flash cannot turn thinking off and rejects minimal, so low is its floor.
            (FLASH_3_8_MODEL, flash_verbatim, (key, clip, FLASH_3_8_MODEL, "low")),
        ):
            print(f"  {label:<24} {attempt(fn, *fn_args)}")


if __name__ == "__main__":
    main()
