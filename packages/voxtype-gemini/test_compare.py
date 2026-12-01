import base64
import contextlib
import email
import io
import json
import os
import re
import shutil
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

import numpy as np
import phrases
import silence
import stt_compare
import testclips

FAKE_KEY = "fake-key-do-not-leak-0123456789"


class FakeInteractions:
    """Loopback Gemini Interactions server: deterministic text per request, records what it got."""

    def __init__(self, text_for=lambda i: f"hello world zanzibar{i}", fail_on=()):
        self.fail_on = set(fail_on)
        self.requests = []  # (audio seconds, custom_vocabulary)
        self._text_for = text_for
        self._lock = threading.Lock()
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                audio = base64.b64decode(body["input"][0]["data"])
                config = body["generation_config"]["transcription_config"]
                with owner._lock:
                    i = len(owner.requests)
                    owner.requests.append((silence.read_wav(audio).seconds, config.get("custom_vocabulary", [])))
                if i in owner.fail_on:
                    self.send_error(500)
                    return
                payload = json.dumps(
                    {"steps": [{"type": "model_output", "content": [{"type": "text", "text": owner._text_for(i)}]}]}
                ).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

        self._server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._server.daemon_threads = True
        self.url = f"http://127.0.0.1:{self._server.server_address[1]}"
        threading.Thread(target=self._server.serve_forever, daemon=True).start()

    def close(self):
        self._server.shutdown()
        self._server.server_close()


class WordDiffTest(unittest.TestCase):
    def test_ignores_case_and_punctuation(self):
        self.assertEqual(stt_compare.word_diff("Hello, World.", "hello world"), 0)

    def test_counts_replaced_and_inserted_words(self):
        self.assertEqual(stt_compare.word_diff("a b c", "a x c"), 1)
        self.assertEqual(stt_compare.word_diff("a b", "a b c d"), 2)
        self.assertEqual(stt_compare.word_diff("a b c d", "a"), 3)


class CompareCliTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.model = os.environ["VOXTYPE_GEMINI_VAD_MODEL"]
        cls.tmp = tempfile.mkdtemp()
        a = testclips.to_16k(*testclips.speak(cls.tmp, "en-us", "please open a new account for me today", "a.wav"))
        b = testclips.to_16k(*testclips.speak(cls.tmp, "en-us", "and then close the old savings account", "b.wav"))
        signal = testclips.clip(16000, [("s", 2.0), ("a", a), ("s", 1.3), ("a", b), ("s", 2.0)])
        cls.clips = os.path.join(cls.tmp, "clips")
        os.mkdir(cls.clips)
        cls.clip_bytes = testclips.to_wav_bytes(signal, 16000)
        with open(os.path.join(cls.clips, "clip.wav"), "wb") as f:
            f.write(cls.clip_bytes)
        cls.duration = len(signal) / 16000
        cls.key_file = os.path.join(cls.tmp, "key")
        with open(cls.key_file, "w") as f:
            f.write(FAKE_KEY)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def setUp(self):
        self.server = FakeInteractions()
        self.addCleanup(self.server.close)

    def run_cli(self, *extra, directory=None, server=None):
        server = server or self.server
        argv = [
            "--key-file", self.key_file,
            "--base-url", server.url,
            "--vad-model", self.model,
            *extra,
            directory or self.clips,
        ]  # fmt: skip
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            stt_compare.main(argv)
        return out.getvalue()

    def test_variants_send_whole_trimmed_and_per_phrase_audio(self):
        out = self.run_cli("--segment")
        reqs = self.server.requests
        self.assertEqual(len(reqs), 6)  # whole, trimmed, 2 phrases, 2 phrases with context
        whole, trimmed = reqs[0][0], reqs[1][0]
        self.assertAlmostEqual(whole, self.duration, places=2)
        self.assertLess(trimmed, whole - 2.0)
        phrases_sent = reqs[2][0] + reqs[3][0]
        self.assertLessEqual(phrases_sent, trimmed + 0.2)
        self.assertAlmostEqual(reqs[4][0] + reqs[5][0], phrases_sent, places=2)

        self.assertIn(f"== clip.wav ({self.duration:.1f}s)", out)
        for label in ("whole", "trimmed", "phrases", "phrases+context"):
            self.assertRegex(out, rf"(?m)^  {re.escape(label)}\s+\d+\.\ds")
        self.assertIn(f"{whole:.1f}s", out)
        self.assertIn(f"{trimmed:.1f}s", out)
        self.assertRegex(out, r"(?m)^  phrases\s+\S+s\s+2 phrases\s+hello world zanzibar2 hello world zanzibar3$")
        self.assertEqual(re.findall(r"diff vs whole: (\d+) words", out), ["1", "4", "4"])
        self.assertRegex(out, r"(?m)^  trimmed\s.*\n\s+diff vs whole: 1 words$")
        self.assertIn("totals", out)
        self.assertRegex(out, r"(?m)^  whole\s+\d+\.\ds\s+100% of whole$")
        self.assertNotIn(FAKE_KEY, out)

    def test_context_variant_forwards_rare_words_of_previous_phrase_only(self):
        self.run_cli("--segment")
        reqs = self.server.requests
        self.assertNotIn("zanzibar2", reqs[3][1])  # plain phrases: no context
        self.assertIn("zanzibar4", reqs[5][1])  # phrases+context: first phrase's reply
        self.assertNotIn("zanzibar4", reqs[4][1])

    def test_vocabulary_env_reaches_every_request(self):
        with mock.patch.dict(os.environ, {"VOXTYPE_GEMINI_VOCABULARY": "Hyprland"}):
            self.run_cli("--segment")
        for _, vocabulary in self.server.requests:
            self.assertIn("Hyprland", vocabulary)

    def test_markdown_table_escapes_pipes_and_newlines(self):
        server = FakeInteractions(lambda i: "a|b\nc")
        self.addCleanup(server.close)
        out = self.run_cli("--segment", "--markdown", server=server)
        lines = out.splitlines()
        self.assertEqual(lines[0], "| clip | variant | sent (s) | vs whole (words) | transcript |")
        self.assertRegex(lines[1], r"^\|(?:\s*-+\s*\|){5}$")
        self.assertIn("a\\|b c", out)
        self.assertNotIn("a|b", out)
        rows = [line for line in lines if line.startswith("| clip.wav")]
        self.assertEqual(len(rows), 4)
        self.assertNotIn("== ", out)

    def test_unreadable_clip_prints_error_row_and_continues(self):
        with tempfile.TemporaryDirectory() as directory:
            with open(os.path.join(directory, "a-bad.wav"), "wb") as f:
                f.write(b"not a wav")
            with open(os.path.join(directory, "b-good.wav"), "wb") as f:
                f.write(self.clip_bytes)
            out = self.run_cli("--segment", directory=directory)
            md = self.run_cli("--segment", "--markdown", directory=directory)
        self.assertRegex(out, r"(?m)^== a-bad\.wav\n\s+<error: ")
        self.assertIn("== b-good.wav", out)
        self.assertRegex(out, r"(?m)^  phrases\+context\s")
        self.assertRegex(md, r"(?m)^\| a-bad\.wav \|.*<error: ")
        self.assertIn("| b-good.wav | whole |", md)

    def test_one_failing_variant_leaves_the_others_running(self):
        with mock.patch.object(stt_compare, "transcribe_trimmed", side_effect=OSError("boom")):
            out = self.run_cli("--segment")
        self.assertRegex(out, r"(?m)^  trimmed\s+<error: boom>$")
        self.assertRegex(out, r"(?m)^  phrases\+context\s")

    def test_totals_cover_only_clips_whose_variants_all_succeeded(self):
        with tempfile.TemporaryDirectory() as directory:
            for name in ("a.wav", "b.wav"):
                with open(os.path.join(directory, name), "wb") as f:
                    f.write(self.clip_bytes)
            # clip a takes requests 0-5; request 7 is clip b's trimmed variant
            server = FakeInteractions(fail_on={7})
            self.addCleanup(server.close)
            out = self.run_cli("--segment", directory=directory, server=server)
            md = self.run_cli("--segment", "--markdown", directory=directory, server=FakeInteractions(fail_on={7}))
        totals = out.split("== totals")[1]
        self.assertIn("1 of 2 clips", totals)
        self.assertIn("1 excluded", totals)
        self.assertRegex(totals, rf"(?m)^  whole\s+{self.duration:.1f}s\s+100% of whole$")
        self.assertRegex(md, r"(?m)^\| total \(1 of 2 clips, 1 excluded\) \| whole \|")

    def test_segment_requires_vad_model(self):
        env = {k: v for k, v in os.environ.items() if k != "VOXTYPE_GEMINI_VAD_MODEL"}
        err = io.StringIO()
        with (
            mock.patch.dict(os.environ, env, clear=True),
            contextlib.redirect_stderr(err),
            self.assertRaises(SystemExit) as ctx,
        ):
            stt_compare.main(["--key-file", self.key_file, "--segment", self.clips])
        self.assertEqual(ctx.exception.code, 2)
        self.assertIn("--vad-model", err.getvalue())

    def test_default_mode_compares_the_four_engines(self):
        out = io.StringIO()
        with (
            mock.patch.object(stt_compare, "gemini_transcribe", return_value="gem text"),
            mock.patch.object(
                stt_compare, "flash_verbatim", side_effect=lambda key, clip, model, level: f"{model}/{level} text"
            ),
            mock.patch.object(stt_compare, "parakeet", return_value="para text"),
            contextlib.redirect_stdout(out),
        ):
            stt_compare.main(["--key-file", self.key_file, self.clips])
        lines = out.getvalue().splitlines()
        lite = re.escape(stt_compare.FLASH_LITE_MODEL)
        flash = re.escape(stt_compare.FLASH_3_8_MODEL)
        self.assertEqual(lines[0], "== clip.wav")
        self.assertRegex(lines[1], r"^  Gemini Transcribe\s+gem text$")
        self.assertRegex(lines[2], rf"^  {lite}\s+{lite}/minimal text$")
        self.assertRegex(lines[3], r"^  Parakeet \(local\)\s+para text$")
        self.assertRegex(lines[4], rf"^  {flash}\s+{flash}/low text$")
        self.assertEqual(len(lines), 5)
        self.assertEqual(self.server.requests, [])


class StubAdapter:
    """Loopback adapter: replies with the reference of the render nearest the received audio length."""

    def __init__(self, references):
        self.references = references  # [(render seconds, text)]
        self.requests = []  # received audio seconds
        self._lock = threading.Lock()
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                raw = self.rfile.read(int(self.headers["Content-Length"]))
                message = email.message_from_bytes(
                    b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + raw
                )
                audio = next(
                    p.get_payload(decode=True)
                    for p in message.get_payload()
                    if p.get_param("name", header="content-disposition") == "file"
                )
                seconds = silence.read_wav(audio).seconds
                with owner._lock:
                    owner.requests.append(seconds)
                _, text = min(owner.references, key=lambda r: abs(r[0] - (seconds - 0.2)))
                payload = json.dumps({"text": text}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(payload)))
                self.send_header("X-Upstream-Seconds", "0.05")
                self.end_headers()
                self.wfile.write(payload)

        self._server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._server.daemon_threads = True
        self.url = f"http://127.0.0.1:{self._server.server_address[1]}"
        threading.Thread(target=self._server.serve_forever, daemon=True).start()

    def close(self):
        self._server.shutdown()
        self._server.server_close()


def seconds_of(utterance):
    return len(testclips.render(utterance)) / testclips.RATE


def text_of(utterance):
    return " ".join(part[1] for part in utterance.parts)


class TestclipsTest(unittest.TestCase):
    def test_assemble_places_each_render_after_lead_and_gap(self):
        first, second = testclips.SETS["en_short"][:2]
        samples, truths = testclips.assemble([first, second])
        rate = testclips.RATE
        r1, r2 = testclips.render(first), testclips.render(second)
        self.assertEqual([t.id for t in truths], [first.id, second.id])
        self.assertAlmostEqual(truths[0].start, 1.0)
        self.assertAlmostEqual(truths[0].end, 1.0 + len(r1) / rate)
        self.assertAlmostEqual(truths[1].start, 1.0 + len(r1) / rate + 4.0)
        self.assertAlmostEqual(truths[1].end, truths[1].start + len(r2) / rate)
        for truth, render in zip(truths, (r1, r2)):
            self.assertTrue(np.array_equal(samples[round(truth.start * rate) : round(truth.end * rate)], render))
        self.assertFalse(samples[:rate].any())
        self.assertEqual(samples.dtype, np.float32)
        self.assertEqual((truths[0].lang, truths[0].short, truths[0].text), ("en", True, text_of(first)))

    def test_renders_are_trimmed(self):
        render = testclips.render(testclips.SETS["en"][0])
        self.assertGreater(abs(render[0]), 0.002)
        self.assertGreater(abs(render[-1]), 0.002)

    def test_sets_meet_the_plan_sizes(self):
        sets = testclips.SETS
        for name in ("en", "he"):
            self.assertGreaterEqual(len(sets[name]), 12)
            self.assertGreaterEqual(len(sets[f"{name}_short"]), 6)
            self.assertEqual([u for u in sets[name] if u.short], sets[f"{name}_short"])
        ids = [u.id for u in sets["en"] + sets["he"] + sets["resume"] + sets["long30"]]
        self.assertEqual(len(ids), len(set(ids)))
        for utterance in sets["en_short"] + sets["he_short"]:
            self.assertLessEqual(seconds_of(utterance), 1.2, utterance.id)
        for utterance in sets["resume"]:
            gap = utterance.parts[0][2]
            self.assertTrue(1.2 <= gap <= 2.5, utterance.id)
            self.assertGreaterEqual(len(utterance.parts), 2)
        (long30,) = sets["long30"]
        self.assertGreaterEqual(seconds_of(long30), 30.0)
        self.assertEqual(len(long30.parts), 1)

    def test_select_takes_first_n_and_default_leaves_out_long30(self):
        self.assertEqual(testclips.select("en_short:2"), testclips.SETS["en_short"][:2])
        long30 = testclips.SETS["long30"][0]
        self.assertNotIn(long30, testclips.select(None))
        self.assertIn(testclips.SETS["resume"][0], testclips.select(None))
        self.assertIn(long30, testclips.select("all"))
        with self.assertRaises(ValueError):
            testclips.select("nope")


class WerTest(unittest.TestCase):
    def test_normalizer_drops_niqqud_case_and_punctuation(self):
        self.assertEqual(stt_compare.wer("שָׁלוֹם, World!", "שלום world"), 0)

    def test_counts_substitutions_insertions_and_deletions(self):
        self.assertEqual(stt_compare.wer_counts("a b c d", "a x c"), (1, 0, 1))
        self.assertEqual(stt_compare.wer_counts("a b", "a b c d"), (0, 2, 0))
        self.assertEqual(stt_compare.wer_counts("a b c", ""), (0, 0, 3))
        self.assertEqual(stt_compare.wer("a b c d", "a x c"), 0.5)


class PipelineCliTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.vad_model = os.environ["VOXTYPE_GEMINI_VAD_MODEL"]
        cls.pair = testclips.SETS["en_short"][:2]
        lengths = [seconds_of(u) for u in cls.pair]
        assert abs(lengths[0] - lengths[1]) >= 0.5, lengths
        cls.references = [(n, text_of(u)) for n, u in zip(lengths, cls.pair)]
        cls.n_words = sum(len(text.split()) for _, text in cls.references)

    def setUp(self):
        self.server = StubAdapter(self.references)
        self.addCleanup(self.server.close)
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.json_path = os.path.join(self.tmp, "out.json")

    def run_cli(self, *extra):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            stt_compare.main(
                ["--pipeline", "--no-pacing", "--url", self.server.url, "--vad-model", self.vad_model, "--json", self.json_path, *extra]
            )
        with open(self.json_path, encoding="utf-8") as f:
            return out.getvalue(), json.load(f)

    def assert_perfect_wer(self, result):
        for kind in ("raw", "clean"):
            overall = result["wer"][kind]["overall"]
            self.assertEqual(overall["wer"], 0)
            self.assertEqual((overall["ins"], overall["del"], overall["sub"]), (0, 0, 0))
            self.assertEqual(overall["ref_words"], self.n_words)

    def test_pipeline_reports_records_stages_and_wer(self):
        out, result = self.run_cli("--clips", "en_short:2", "--markdown")
        records = result["records"]
        self.assertEqual(len(records), 2)
        for record, utterance in zip(records, self.pair):
            self.assertEqual(record["truths"], [utterance.id])
            self.assertEqual(record["raw"], text_of(utterance))
            self.assertEqual(record["clean"], phrases.clean_text(record["raw"], phrases.DEFAULT_FILLERS))
            self.assertEqual(record["outcome"], "ok")
        stages = result["stages"]
        self.assertEqual(
            list(stages),
            ["vad", "hold", "hold_short", "request", "upstream", "overhead", "local", "wait", "type", "start_clip", "end_clip", "hangover", "e2e"],
        )
        for name, row in stages.items():
            self.assertEqual(row["n"], 0 if name == "local" else 2, name)
            self.assertEqual(set(row), {"n", "median", "p90"})
        self.assertAlmostEqual(stages["upstream"]["median"], 0.05)
        self.assertGreaterEqual(stages["hold"]["median"], 0.0)
        self.assertGreater(stages["hangover"]["median"], 0.0)
        self.assertEqual(result["counts"], {"submitted": 2, "reported": 2, "cancelled": 0, "local": 0, "empty": 0, "failed": 0})
        self.assert_perfect_wer(result)
        self.assertEqual(result["wer"]["raw"]["short"]["n"], 2)
        self.assertEqual(result["wer"]["raw"]["long"]["n"], 0)
        self.assertEqual(result["wer"]["raw"]["en"]["n"], 2)
        lines = out.splitlines()
        self.assertEqual(lines[0], "| stage | n | median (s) | p90 (s) |")
        self.assertTrue(any(line.startswith("| hold (short) | 2 |") for line in lines))
        self.assertTrue(any(line.startswith("| wer set |") for line in lines))
        self.assertTrue(any(line.startswith("| submitted | reported | cancelled |") for line in lines))
        self.assertEqual(len(self.server.requests), 2)

    def test_paced_stream_reads_at_capture_speed(self):
        stream = stt_compare.PacedStream(io.BytesIO(b"\0" * 3200))  # 0.1 s of 16 kHz PCM
        began = time.monotonic()
        while stream.read(640):
            pass
        self.assertGreaterEqual(time.monotonic() - began, 0.08)

    def test_stop_tap_runs_one_session_per_utterance(self):
        _, result = self.run_cli("--stop-tap", "--clips", "en_short:2", "--pre-roll", "0")  # the stub matches replies by audio length
        self.assertEqual(result["mode"], "stop-tap")
        self.assertEqual(len(result["records"]), 2)
        self.assertEqual(list(result["stages"]), ["request", "upstream", "overhead", "wait", "type", "e2e"])
        for name, row in result["stages"].items():
            self.assertEqual(row["n"], 2, name)
        self.assertGreater(result["stages"]["e2e"]["median"], 0.3)
        self.assert_perfect_wer(result)

    def test_whole_posts_each_utterance_unsplit(self):
        _, result = self.run_cli("--whole", "--clips", "en_short:2")
        self.assertEqual(result["mode"], "whole")
        self.assertEqual([r["id"] for r in result["records"]], [u.id for u in self.pair])
        for seconds, expected in zip(sorted(self.server.requests), sorted(n for n, _ in self.references)):
            self.assertAlmostEqual(seconds, expected, places=2)
        self.assertNotIn("stages", result)
        self.assert_perfect_wer(result)

    def test_repeat_runs_the_whole_pass_again(self):
        _, result = self.run_cli("--clips", "en_short:2", "--repeat", "2")
        self.assertEqual(len(result["records"]), 4)
        self.assertEqual(result["counts"]["submitted"], 4)
        self.assertEqual(result["stages"]["request"]["n"], 4)

    def test_pre_roll_reaches_the_vad(self):
        with mock.patch.object(phrases, "StreamingVad", wraps=phrases.StreamingVad) as vad:
            self.run_cli("--clips", "en_short:2", "--pre-roll", "0.3")
        self.assertEqual(vad.call_args.kwargs["pre_roll_s"], 0.3)

    def test_write_clips_short_only_writes_wavs_and_refs(self):
        target = os.path.join(self.tmp, "clips")
        with contextlib.redirect_stdout(io.StringIO()):
            stt_compare.main(["--write-clips", target, "--short-only"])
        shorts = [u for u in testclips.select(None) if u.short]
        self.assertEqual(sorted(os.listdir(target)), sorted([f"{u.id}.wav" for u in shorts] + ["refs.json"]))
        for u in shorts:
            with open(os.path.join(target, f"{u.id}.wav"), "rb") as f:
                wav = silence.read_wav(f.read())
            self.assertEqual((wav.rate, wav.channels), (16000, 1))
        with open(os.path.join(target, "refs.json"), encoding="utf-8") as f:
            self.assertEqual(json.load(f), {u.id: text_of(u) for u in shorts})

    def test_pipeline_needs_neither_dir_nor_key(self):
        env = {k: v for k, v in os.environ.items() if k != "VOXTYPE_GEMINI_KEY_FILE"}
        with (
            mock.patch.dict(os.environ, env, clear=True),
            mock.patch.object(stt_compare, "pipeline_main") as pipeline_main,
        ):
            stt_compare.main(["--pipeline", "--url", "http://127.0.0.1:1"])
        pipeline_main.assert_called_once()

    def test_pipeline_requires_url(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as ctx:
            stt_compare.main(["--pipeline"])
        self.assertEqual(ctx.exception.code, 2)
        self.assertIn("--url", err.getvalue())


if __name__ == "__main__":
    unittest.main()
