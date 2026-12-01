"""Synthetic and espeak-generated audio shared by the test modules."""

import functools
import os
import re
import subprocess
import tempfile
from dataclasses import dataclass

import numpy as np
import silence

RATE = 16000
LEAD_S = 1.0
GAP_S = 4.0
JOIN_S = 0.15
TRIM_LEVEL = 0.002
VOICES = {"en": "en-us", "he": "he"}


def make_wav(samples, rate=RATE, channels=1):
    return silence.Wav(
        rate=rate,
        channels=channels,
        frames=np.asarray(samples, dtype="<i2").tobytes(),
        n_frames=len(samples) // channels,
    )


def samples_of(wav):
    return np.frombuffer(wav.frames, dtype="<i2")


def speak(tmp, voice, text, name):
    """Render text with espeak-ng into tmp; returns (float32 mono samples, rate)."""
    path = os.path.join(tmp, name)
    subprocess.run(
        ["espeak-ng", "-v", voice, "-s", "150", text, "-w", path],
        check=True,
        capture_output=True,
    )
    with open(path, "rb") as f:
        wav = silence.read_wav(f.read())
    assert wav is not None and wav.channels == 1
    return samples_of(wav).astype(np.float32) / 32768.0, wav.rate


def clip(rate, parts):
    """parts: list of ('s', seconds) silence or ('a', float array) audio."""
    out = [
        np.zeros(round(p * rate), dtype=np.float32) if k == "s" else p
        for k, p in parts
    ]
    return np.concatenate(out)


def hum(n, rate, seed):
    """70 Hz mains hum plus white noise: loud, but not speech."""
    rng = np.random.default_rng(seed)
    t = np.arange(n) / rate
    return 0.28 * np.sin(2 * np.pi * 70 * t) + rng.normal(0, 0.05, n)


def to_wav_bytes(signal, rate):
    pcm = np.clip(signal, -1.0, 1.0) * 32767
    return silence.write_wav(make_wav(pcm.astype("<i2"), rate=rate))


def to_16k(signal, rate):
    """float mono at any rate -> float32 mono at the VAD rate."""
    return silence.mono_16k(silence.read_wav(to_wav_bytes(signal, rate)))


@dataclass(frozen=True)
class Utterance:
    id: str
    parts: tuple  # (lang, text) or (lang, text, gap_after_seconds)
    short: bool = False

    @property
    def lang(self):
        return "he" if any(part[0] == "he" for part in self.parts) else "en"

    @property
    def text(self):
        return " ".join(part[1] for part in self.parts)


@dataclass(frozen=True)
class Truth:
    id: str
    start: float
    end: float
    lang: str
    text: str
    short: bool


def _utterances(prefix, lang, short, items):
    """items: a sentence, or a list of (lang, text[, gap_after]) parts."""
    return [
        Utterance(f"{prefix}-{i}", tuple(item) if isinstance(item, list) else ((lang, item),), short)
        for i, item in enumerate(items, 1)
    ]


# Hebrew carries niqqud because espeak-ng spells unpointed words letter by letter;
# the WER normalizer drops it again.
EN_SHORT = _utterances(
    "en-s",
    "en",
    True,
    ["go back", "undo that change", "yes please", "open the file", "save it now", "next tab", "sounds good"],
)
EN_LONG = _utterances(
    "en-l",
    "en",
    False,
    [
        "please open a new account for me today",
        "and then close the old savings account",
        "the meeting moved to wednesday afternoon",
        "we should check why the server stopped answering requests",
        "can you book a table for four people at eight",
        "the children came home from school and ate lunch",
        "remember to send the signed document before the weekend",
    ],
)
HE_SHORT = _utterances(
    "he-s",
    "he",
    True,
    [
        "שָׁלוֹם",
        "תּוֹדָה",
        "פְּתַח",
        "שְׁמוֹר",
        "כֵּן בְּבַקָּשָׁה",
        "חֲזוֹר",
        [("en", "push"), ("he", "עַכְשָׁיו")],
    ],
)
HE_LONG = _utterances(
    "he-l",
    "he",
    False,
    [
        "אֲנִי רוֹצֶה לִפְתּוֹחַ חֶשְׁבּוֹן חָדָשׁ הַיּוֹם",
        "בְּבַקָּשָׁה תִּשְׁלַח לִי אֶת הַמִּסְמָךְ לִפְנֵי סוֹף הַשָּׁבוּעַ",
        "הַפְּגִישָׁה עִם הַצֶּוֶת נִדְחֲתָה לְיוֹם רְבִיעִי אַחַר הַצָּהֳרַיִם",
        "צָרִיךְ לִבְדּוֹק לָמָּה הַשָּׁרָת לֹא עוֹנֶה לַבַּקָּשׁוֹת",
        "אֶפְשָׁר לְהַזְמִין שֻׁלְחָן לְאַרְבָּעָה אֲנָשִׁים בַּשָּׁעָה שְׁמוֹנֶה",
        [("he", "תִּפְתַּח אֶת"), ("en", "GitHub"), ("he", "וְתִבְדּוֹק אֶת הַבַּקָּשָׁה הַחֲדָשָׁה")],
        [("he", "הָרֵץ אֶת"), ("en", "tmux"), ("he", "בַּחַלּוֹן הַשֵּׁנִי")],
    ],
)
RESUME = _utterances(
    "rs",
    "en",
    False,
    [
        [("en", "open the file", 1.8), ("en", "and scroll to the bottom")],
        [("he", "פְּתַח אֶת הַקֹבֶץ", 2.0), ("he", "וּגְלֹל עַד הַסּוֹף")],
        [("en", "run the tests", 1.5), ("en", "then check the log")],
        [("he", "כֵּן בְּבַקָּשָׁה", 1.4), ("he", "תּוֹסִיף גַּם אֶת הַקֹבֶץ הַשֵּׁנִי")],
    ],
)
LONG30_TEXT = (
    "this morning i sat down to plan the whole week, starting with the small things that always get forgotten, "
    "like answering the messages from the neighbors about the shared garden and booking the car for its yearly "
    "inspection, and then moving on to the bigger tasks, such as writing the report for the committee, reviewing "
    "the budget with my colleagues, and preparing the slides for the presentation on friday, which i would like "
    "to finish early so that there is enough time to practice the talk twice and to ask a friend for honest "
    "feedback before the audience arrives"
)
LONG30 = [Utterance("long30", (("en", LONG30_TEXT),))]

SETS = {
    "en": EN_SHORT + EN_LONG,
    "en_short": EN_SHORT,
    "he": HE_SHORT + HE_LONG,
    "he_short": HE_SHORT,
    "resume": RESUME,
    "long30": LONG30,
}
SETS["all"] = SETS["en"] + SETS["he"] + SETS["resume"] + SETS["long30"]
DEFAULT_SET = SETS["en"] + SETS["he"] + SETS["resume"]


def select(spec):
    """'<set>[:n]' -> the set's first n utterances; None -> every set but long30."""
    if spec is None:
        return list(DEFAULT_SET)
    name, _, count = spec.partition(":")
    if name not in SETS:
        raise ValueError(f"unknown clip set {name!r}; choose from {', '.join(SETS)}")
    return SETS[name][: int(count)] if count else list(SETS[name])


def trim_render(samples):
    voiced = np.flatnonzero(np.abs(samples) > TRIM_LEVEL)
    return samples[voiced[0] : voiced[-1] + 1] if len(voiced) else samples[:0]


@functools.cache
def _render_part(lang, text):
    # espeak-ng reads pointed Hebrew only with the dagesh and shin dot before the vowel, not canonical order
    spoken = re.sub(
        "([\u05d0-\u05ea])([\u05b0-\u05bd\u05bf\u05c1\u05c2]+)",
        lambda m: m[1] + "".join(sorted(m[2], key=lambda c: c not in "\u05bc\u05c1\u05c2")),
        text,
    )
    with tempfile.TemporaryDirectory() as tmp:
        return trim_render(to_16k(*speak(tmp, VOICES[lang], spoken, "part.wav")))


def render(utterance, join_s=JOIN_S):
    """Trimmed 16 kHz render of an utterance; parts are separated by their gap_after."""
    pieces = []
    gap = join_s
    for lang, text, *after in utterance.parts:
        if pieces:
            pieces.append(("s", gap))
        pieces.append(("a", _render_part(lang, text)))
        gap = after[0] if after else join_s
    return clip(RATE, pieces)


def assemble(utterances, gap_s=GAP_S, join_s=JOIN_S):
    """One stream: LEAD_S of silence, the utterances gap_s apart, then gap_s of silence."""
    pieces = [("s", LEAD_S)]
    truths = []
    at = LEAD_S
    for utterance in utterances:
        audio = render(utterance, join_s)
        end = at + len(audio) / RATE
        truths.append(
            Truth(utterance.id, at, end, utterance.lang, utterance.text, utterance.short)
        )
        pieces += [("a", audio), ("s", gap_s)]
        at = end + gap_s
    return clip(RATE, pieces), truths
