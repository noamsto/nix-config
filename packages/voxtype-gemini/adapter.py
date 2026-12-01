"""OpenAI-compatible /v1/audio/transcriptions shim in front of Gemini Transcribe.

voxtype's remote backend speaks the OpenAI transcription API; Gemini Transcribe
is only reachable through the Interactions API, so this translates between them.
"""

import base64
import json
import os
import re
import socket
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import silence

DEFAULT_BASE_URL = "https://generativelanguage.googleapis.com"
DEFAULT_MODEL = "gemini-3.5-transcribe"
MAX_BODY_BYTES = 16 * 1024 * 1024
# Top of the range Gemini's docs say gives best results for custom_vocabulary.
VOCABULARY_LIMIT = 100
PROMPT_TAIL_CHARS = 2000
TOKEN = re.compile(r"[\w'’-]+")
STOPWORDS = frozenset(
    ["that", "this", "with", "have", "from", "they", "will", "would", "there", "their", "what", "about", "which", "when", "your", "said", "than", "them", "then", "were", "been", "some", "could", "other", "into", "more", "also", "just", "only", "very", "such", "over", "after", "before", "because", "while", "where", "these", "those", "here", "does", "done", "being", "should", "might", "shall", "really", "still", "even", "much", "many", "most", "each", "every", "both", "through", "during", "between", "under", "again", "further", "once", "same", "עבור", "אבל", "כמו", "גם", "אם", "כי", "זאת", "הזה", "הוא", "היא", "הם", "הן", "אנחנו", "אתה", "אתם", "יש", "אין", "כל", "רק", "עוד", "לפני", "אחרי", "כאן", "שם", "מאוד"]
)


@dataclass
class TrimConfig:
    vad_model: str
    max_silence_ms: int = 300
    pad_ms: int = 200
    threshold: float = 0.5


@dataclass
class Config:
    api_key: str
    port: int = 8923
    model: str = DEFAULT_MODEL
    vocabulary: list[str] = field(default_factory=list)
    language_codes: list[str] = field(default_factory=list)
    timeout_secs: float = 20.0
    base_url: str = DEFAULT_BASE_URL
    smart: bool = False
    trim: TrimConfig | None = None

    def __post_init__(self):
        if len(self.vocabulary) > VOCABULARY_LIMIT:
            raise ValueError(f"custom vocabulary has {len(self.vocabulary)} terms; the limit is {VOCABULARY_LIMIT}")


@dataclass
class Result:
    text: str
    seconds_in: float
    seconds_sent: float
    untrimmed: bool = False
    upstream_s: float | None = None
    bytes_sent: int | None = None


class UpstreamError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def audio_part(audio, mime_type):
    return {
        "type": "audio",
        "data": base64.b64encode(audio).decode("ascii"),
        "mime_type": mime_type,
    }


def build_interaction(base_url, model, input_parts, generation_config=None):
    url = f"{base_url.rstrip('/')}/v1beta/interactions"
    body = {"model": f"models/{model}", "input": input_parts, "store": False}
    if generation_config:
        body["generation_config"] = generation_config
    return url, body


def extract_text(response):
    """Return the transcript. A completed response with no model_output step
    (the model heard nothing) is "", any other response without one is None."""
    if not isinstance(response, dict):
        return None
    texts = []
    found = False
    for step in response.get("steps", []):
        if step.get("type") != "model_output":
            continue
        found = True
        for content in step.get("content", []):
            if content.get("type") == "text":
                texts.append(content.get("text", ""))
    if found:
        return "".join(texts).strip()
    return "" if response.get("status") == "completed" else None


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: it would carry the API key header along."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def call_gemini(base_url, api_key, timeout_secs, model, input_parts, generation_config=None):
    """Return the transcript text; raise UpstreamError(502|504) on failure."""
    url, body = build_interaction(base_url, model, input_parts, generation_config)
    request = urllib.request.Request(
        url,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
        method="POST",
    )
    try:
        with OPENER.open(request, timeout=timeout_secs) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as err:
        raise UpstreamError(502, f"upstream returned HTTP {err.code}") from None
    except TimeoutError:
        raise UpstreamError(504, "upstream timed out") from None
    except urllib.error.URLError as err:
        if isinstance(err.reason, (TimeoutError, socket.timeout)):
            raise UpstreamError(504, "upstream timed out") from None
        raise UpstreamError(502, "upstream unreachable") from None
    except (OSError, ValueError):
        raise UpstreamError(502, "upstream sent an unreadable response") from None
    text = extract_text(payload)
    if text is None:
        raise UpstreamError(502, "upstream returned no transcript")
    return text


def context_terms(prompt, vocabulary, limit=12):
    """Rare words of the preceding text, for custom_vocabulary: Gemini Transcribe has no context field."""
    seen = {term.casefold() for term in vocabulary}
    terms = []
    for token in TOKEN.findall(prompt[-PROMPT_TAIL_CHARS:]):
        key = token.casefold()
        if len(token) < 4 or key in STOPWORDS or key in seen:
            continue
        seen.add(key)
        terms.append(token)
    return terms[len(terms) - min(limit, len(terms)) :]


def transcribe(config, audio, mime_type, prompt=None, trim=True):
    seconds_in = seconds_sent = 0.0
    untrimmed = False
    if config.trim and trim:
        trimmed = silence.trim(
            audio,
            config.trim.vad_model,
            config.trim.max_silence_ms,
            config.trim.pad_ms,
            config.trim.threshold,
        )
        seconds_in = trimmed.seconds_in
        if not trimmed.speech:
            return Result("", seconds_in, 0.0)
        if trimmed.processed:
            audio, mime_type = trimmed.audio, "audio/wav"
            seconds_sent = trimmed.seconds_sent
    elif not trim:
        wav = silence.read_wav(audio)
        if wav is not None:
            seconds_in = seconds_sent = wav.seconds
        untrimmed = True
    vocabulary = list(config.vocabulary)
    if prompt:
        extra = context_terms(prompt, vocabulary)
        room = min(len(extra), max(0, VOCABULARY_LIMIT - len(vocabulary)))
        vocabulary += extra[len(extra) - room :]
    transcription = {}
    if vocabulary:
        transcription["custom_vocabulary"] = vocabulary
    if config.language_codes:
        transcription["language_codes"] = config.language_codes
    if config.smart:
        transcription["mode"] = "smart"
    started = time.monotonic()
    text = call_gemini(
        config.base_url,
        config.api_key,
        config.timeout_secs,
        config.model,
        [audio_part(audio, mime_type)],
        {"transcription_config": transcription},
    )
    upstream_s = time.monotonic() - started
    return Result(text, seconds_in, seconds_sent, untrimmed, upstream_s, len(audio))


def parse_multipart(content_type, body):
    """Return {field name: (content type, bytes)} for a multipart/form-data body."""
    message = BytesParser(policy=policy.HTTP).parsebytes(
        b"Content-Type: " + content_type.encode() + b"\r\nMIME-Version: 1.0\r\n\r\n" + body
    )
    if not message.is_multipart():
        raise ValueError("not multipart")
    parts = {}
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if name:
            parts[name] = (part.get_content_type(), part.get_payload(decode=True))
    return parts


def make_handler(config):
    class Handler(BaseHTTPRequestHandler):
        # Bounds a stalled client (slowloris) on both header and body reads.
        timeout = 30

        def log_message(self, format, *args):
            # Method, path and status only: no headers, no bodies.
            status = args[1] if len(args) > 1 else "?"
            sys.stderr.write(f"voxtype-gemini: {self.command} {self.path.split('?')[0]} -> {status}\n")

        def log_audio(self, result):
            # Seconds only: never audio, transcript or prompt text.
            if not result.seconds_in:
                line = "audio unprocessed"
            elif result.untrimmed:
                line = f"audio in={result.seconds_in:.2f}s untrimmed"
            else:
                line = f"audio in={result.seconds_in:.2f}s sent={result.seconds_sent:.2f}s"
                if not result.seconds_sent:
                    line += " (no speech)"
            if result.upstream_s is not None:
                line += f" upstream={result.upstream_s:.2f}s bytes={result.bytes_sent}"
                if result.text == "":
                    line += " (empty reply)"
            sys.stderr.write(f"voxtype-gemini: {line}\n")

        def reply(self, status, payload, headers=()):
            data = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            for name, value in headers:
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(data)

        def local_request(self):
            # A browser page can POST to loopback (CSRF) or reach it via a
            # rebound DNS name; real clients send neither Origin nor a foreign Host.
            port = self.server.server_address[1]
            return "Origin" not in self.headers and self.headers.get("Host") in (
                f"127.0.0.1:{port}",
                f"localhost:{port}",
            )

        def do_POST(self):
            if not self.local_request():
                return self.reply(403, {"error": "forbidden"})
            if self.path.split("?")[0] != "/v1/audio/transcriptions":
                return self.reply(404, {"error": "not found"})
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                return self.reply(400, {"error": "Content-Length required"})
            if not 0 < length <= MAX_BODY_BYTES:
                return self.reply(400, {"error": "invalid body size"})
            body = self.rfile.read(length)
            try:
                parts = parse_multipart(self.headers.get("Content-Type", ""), body)
            except ValueError:
                return self.reply(400, {"error": "malformed multipart body"})
            if "file" not in parts or not parts["file"][1]:
                return self.reply(400, {"error": "missing file field"})
            mime_type, audio = parts["file"]
            if not mime_type.startswith("audio/"):
                mime_type = "audio/wav"
            # a multipart prompt part has no bytes payload
            prompt_bytes = parts.get("prompt", (None, None))[1]
            prompt = prompt_bytes.decode("utf-8", errors="replace") if isinstance(prompt_bytes, bytes) else None
            trim_bytes = parts.get("trim", (None, None))[1]
            try:
                result = transcribe(config, audio, mime_type, prompt, trim=trim_bytes != b"off")
            except UpstreamError as err:
                return self.reply(err.status, {"error": str(err)})
            self.log_audio(result)
            headers = []
            if result.upstream_s is not None:
                headers.append(("X-Upstream-Seconds", f"{result.upstream_s:.3f}"))
            self.reply(200, {"text": result.text}, headers)

    return Handler


def make_server(config):
    return ThreadingHTTPServer(("127.0.0.1", config.port), make_handler(config))


def split_list(value):
    return [item.strip() for item in value.replace(",", "\n").splitlines() if item.strip()]


def smart_from_environ(environ):
    return environ.get("VOXTYPE_GEMINI_SMART") == "1"


def trim_config_from_environ(environ):
    if environ.get("VOXTYPE_GEMINI_SILENCE_TRIM", "1") in ("0", "false", ""):
        return None
    vad_model = environ.get("VOXTYPE_GEMINI_VAD_MODEL")
    if not vad_model:
        raise SystemExit("VOXTYPE_GEMINI_VAD_MODEL is not set")
    return TrimConfig(
        vad_model=vad_model,
        max_silence_ms=int(environ.get("VOXTYPE_GEMINI_SILENCE_MAX_MS", "300")),
        pad_ms=int(environ.get("VOXTYPE_GEMINI_SILENCE_PAD_MS", "200")),
        threshold=float(environ.get("VOXTYPE_GEMINI_VAD_THRESHOLD", "0.5")),
    )


def config_from_environ(environ):
    key_file = environ.get("VOXTYPE_GEMINI_KEY_FILE")
    if not key_file:
        raise SystemExit("VOXTYPE_GEMINI_KEY_FILE is not set")
    try:
        with open(key_file) as handle:
            api_key = handle.read().strip()
    except OSError as err:
        raise SystemExit(f"cannot read key file: {err.strerror}") from None
    if not api_key:
        raise SystemExit("key file is empty")
    return Config(
        api_key=api_key,
        port=int(environ.get("VOXTYPE_GEMINI_PORT", "8923")),
        model=environ.get("VOXTYPE_GEMINI_MODEL", DEFAULT_MODEL),
        vocabulary=split_list(environ.get("VOXTYPE_GEMINI_VOCABULARY", "")),
        language_codes=split_list(environ.get("VOXTYPE_GEMINI_LANGUAGE_CODES", "")),
        timeout_secs=float(environ.get("VOXTYPE_GEMINI_TIMEOUT_SECS", "20")),
        base_url=environ.get("VOXTYPE_GEMINI_BASE_URL", DEFAULT_BASE_URL),
        smart=smart_from_environ(environ),
        trim=trim_config_from_environ(environ),
    )


def main():
    server = make_server(config_from_environ(os.environ))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
