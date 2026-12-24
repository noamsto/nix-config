"""The cascade config files parse and name real root inputs.

.github/upstreams.json maps a source repo to the root input that pins it.
.github/consumers.json is empty by default; the CASCADE_CONSUMERS secret
supplies recipients this public repo must not name. .github/cache-gate.json
names the inputs whose upstream cache must serve every CACHE_SYSTEMS entry. The nix check
copies these, lib/caches.nix and flake.lock into src/, so look there first and
fall back to the repo tree.
"""

import json
import unittest
from pathlib import Path

import botcore


def config_file(name: str) -> Path:
    for path in (
        Path(__file__).parents[1] / name,
        Path(__file__).parents[3] / ".github" / name,
        Path(__file__).parents[3] / "lib" / name,
    ):
        if path.exists():
            return path
    raise AssertionError(f"config file {name} not found next to the tests or in the repo")


def lock_file() -> Path:
    for path in (
        Path(__file__).parents[1] / "flake.lock",
        Path(__file__).parents[3] / "flake.lock",
    ):
        if path.exists():
            return path
    raise AssertionError("flake.lock not found next to the tests or in the repo")


class ConfigTest(unittest.TestCase):
    def test_upstreams(self):
        upstreams = botcore.parse_upstreams(json.loads(config_file("upstreams.json").read_text()))
        self.assertEqual(upstreams["noamsto/tmux-og"], "tmux-og")

    def test_consumers(self):
        doc = json.loads(config_file("consumers.json").read_text())
        self.assertEqual(botcore.parse_consumers(doc), [])
        self.assertEqual(doc, [])

    def test_upstreams_are_root_inputs(self):
        lock = json.loads(lock_file().read_text())
        upstreams = botcore.parse_upstreams(json.loads(config_file("upstreams.json").read_text()))
        self.assertEqual(len(upstreams), 9)
        for source, name in upstreams.items():
            with self.subTest(input=name):
                node = botcore._root_node(lock, name)
                self.assertIsNotNone(node)
                original = node["original"]
                self.assertEqual(f'{original["owner"]}/{original["repo"]}', source)
                run = botcore.select_run(
                    event="workflow_dispatch",
                    source=source,
                    rev="0" * 40,
                    upstreams={source: name},
                    lock=lock,
                    frozen=[],
                )
                self.assertEqual(run["mode"], "narrow")
                self.assertEqual(run["input"], name)

    def test_cache_gate_caches_are_trusted_substituters(self):
        upstreams = botcore.parse_upstreams(json.loads(config_file("upstreams.json").read_text()))
        gate = botcore.parse_cache_gate(
            json.loads(config_file("cache-gate.json").read_text()), upstreams.values()
        )
        self.assertEqual(gate["tmux-og"], "https://lazytmux.cachix.org")
        caches = config_file("caches.nix").read_text()
        for name, cache in gate.items():
            with self.subTest(input=name):
                self.assertIn(f'"{cache}"', caches)


if __name__ == "__main__":
    unittest.main()
