import argparse
import contextlib
import datetime
import http.client
import io
import itertools
import json
import os
import re
import tempfile
import threading
import types
import unittest
import urllib.error
from pathlib import Path
from typing import ClassVar
from unittest import mock

import nix_cache as nc

REAL_MARK = nc.mark
UTC = datetime.UTC
NOW = datetime.datetime(2026, 11, 9, 12, 0, tzinfo=UTC)
GRACE = datetime.timedelta(days=3)
BIG = 10**12
DAY = datetime.timedelta(days=1)

H = {c: c * 32 for c in "abcdfghijk"}


def base(char, name="pkg"):
    return f"{H[char]}-{name}"


def narinfo_text(char, refs=(), url=None, name="pkg"):
    hash_ = H.get(char, char)
    url = url or f"nar/{hash_}.nar.zst"
    return (
        f"StorePath: /nix/store/{hash_}-{name}\n"
        f"URL: {url}\n"
        "FileSize: 10\n"
        f"References: {' '.join(refs)}\n"
    )


def node(char, kind, refs=(), parents=(), name="pkg"):
    info = None
    if kind in ("r2", "upstream", "local"):
        info = nc.parse_narinfo(narinfo_text(char, refs, name=name))
        info.references = list(refs)
    return nc.Node(base(char, name), kind, info, set(parents))


class FakeResponse:
    def __init__(self, body):
        self.body = body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self):
        return self.body


def http_error(code):
    return urllib.error.HTTPError("http://x", code, "err", {}, None)


class FetchTextTest(unittest.TestCase):
    def run_fetch(self, outcomes):
        calls, sleeps = [], []
        queue = list(outcomes)

        def opener(request, timeout=None):
            calls.append(request)
            outcome = queue.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return FakeResponse(outcome)

        try:
            result = nc.fetch_text("http://x/a.narinfo", opener, sleeps.append)
        except nc.FetchError as err:
            result = err
        return result, calls, sleeps

    def test_404_is_none_without_retry(self):
        result, calls, sleeps = self.run_fetch([http_error(404)])
        self.assertIsNone(result)
        self.assertEqual(len(calls), 1)
        self.assertEqual(sleeps, [])

    def test_403_retries_then_raises(self):
        result, calls, sleeps = self.run_fetch([http_error(403)] * 4)
        self.assertIsInstance(result, nc.FetchError)
        self.assertEqual(len(calls), 4)
        self.assertEqual(sleeps, [1, 2, 4])

    def test_incomplete_read_retries_then_raises(self):
        err = http.client.IncompleteRead(b"par", 10)
        result, calls, sleeps = self.run_fetch([err] * 4)
        self.assertIsInstance(result, nc.FetchError)
        self.assertEqual(len(calls), 4)
        self.assertEqual(sleeps, [1, 2, 4])

    def test_transient_error_then_success(self):
        result, calls, _ = self.run_fetch([urllib.error.URLError("boom"), b"ok"])
        self.assertEqual(result, "ok")
        self.assertEqual(len(calls), 2)

    def test_sends_user_agent(self):
        _, calls, _ = self.run_fetch([b"ok"])
        self.assertEqual(calls[0].get_header("User-agent"), nc.USER_AGENT)


class ComputeNeedTest(unittest.TestCase):
    def test_upstream_served_path_not_needed(self):
        nodes = {H["a"]: node("a", "upstream"), H["b"]: node("b", "local")}
        need = nc.compute_need(nodes, set())
        self.assertEqual(need.paths, {H["b"]})

    def test_pin_served_only_upstream_is_needed(self):
        nodes = {H["a"]: node("a", "upstream")}
        self.assertEqual(nc.compute_need(nodes, {H["a"]}).paths, {H["a"]})

    def test_pin_in_r2_not_needed(self):
        nodes = {H["a"]: node("a", "r2")}
        need = nc.compute_need(nodes, {H["a"]})
        self.assertEqual(need.paths, set())
        self.assertEqual(need.unresolved, set())

    def test_pin_absent_everywhere_is_needed(self):
        nodes = {H["a"]: node("a", "absent")}
        need = nc.compute_need(nodes, {H["a"]})
        self.assertEqual(need.paths, {H["a"]})
        self.assertEqual(need.unresolved, set())

    def test_non_pin_hole_is_unresolved(self):
        nodes = {H["a"]: node("a", "absent")}
        need = nc.compute_need(nodes, set())
        self.assertEqual(need.paths, set())
        self.assertEqual(need.unresolved, {H["a"]})

    def test_local_is_needed(self):
        nodes = {H["a"]: node("a", "local")}
        self.assertEqual(nc.compute_need(nodes, set()).paths, {H["a"]})


class StubRefsTest(unittest.TestCase):
    def test_only_references_outside_need(self):
        nodes = {
            H["a"]: node("a", "local", refs=[base("b"), base("c")]),
            H["b"]: node("b", "local"),
            H["c"]: node("c", "upstream"),
        }
        stubs = nc.stub_refs({H["a"], H["b"]}, nodes)
        self.assertEqual(set(stubs), {H["c"]})
        self.assertEqual(stubs[H["c"]], nodes[H["c"]].narinfo.text)

    def test_self_reference_is_not_a_stub(self):
        nodes = {H["a"]: node("a", "local", refs=[base("a")])}
        self.assertEqual(nc.stub_refs({H["a"]}, nodes), {})

    def test_unservable_reference_gets_no_stub(self):
        nodes = {
            H["a"]: node("a", "local", refs=[base("b")]),
            H["b"]: node("b", "local"),
        }
        self.assertEqual(nc.stub_refs({H["a"]}, nodes), {})


class PruneUnuploadableTest(unittest.TestCase):
    def test_reference_neither_needed_nor_stubable_drops_path_and_dependents(self):
        nodes = {
            H["a"]: node("a", "local", refs=[base("b")]),
            H["b"]: node("b", "local", refs=[base("c")]),
            H["c"]: node("c", "absent"),
            H["d"]: node("d", "local"),
            H["f"]: node("f", "local", refs=[base("d")]),
        }
        # c is not needed and absent, so b is dropped, and a depends on b.
        need = {H["a"], H["b"], H["d"], H["f"]}
        kept, dropped = nc.prune_unuploadable(need, nodes)
        self.assertEqual(dropped, {H["a"], H["b"]})
        self.assertEqual(kept, {H["d"], H["f"]})

    def test_reference_with_stub_text_keeps_path(self):
        nodes = {
            H["a"]: node("a", "local", refs=[base("c")]),
            H["c"]: node("c", "upstream"),
        }
        kept, dropped = nc.prune_unuploadable({H["a"]}, nodes)
        self.assertEqual(kept, {H["a"]})
        self.assertEqual(dropped, set())

    def test_needed_reference_keeps_path(self):
        nodes = {
            H["a"]: node("a", "local", refs=[base("b")]),
            H["b"]: node("b", "local"),
        }
        kept, _ = nc.prune_unuploadable({H["a"], H["b"]}, nodes)
        self.assertEqual(kept, {H["a"], H["b"]})


class ClassifyTest(unittest.TestCase):
    def test_pin_not_in_r2_fails(self):
        nodes = {H["a"]: node("a", "upstream", name="kernel")}
        verdict = nc.classify(set(), nodes, {H["a"]})
        self.assertEqual(len(verdict.failures), 1)
        self.assertIn("kernel", verdict.failures[0])

    def test_uploaded_path_not_in_r2_fails(self):
        nodes = {H["a"]: node("a", "local")}
        verdict = nc.classify({H["a"]}, nodes, set())
        self.assertEqual(len(verdict.failures), 1)
        self.assertEqual(verdict.warnings, [])

    def test_non_pin_absent_is_warning_only(self):
        nodes = {H["a"]: node("a", "absent", name="hole")}
        verdict = nc.classify(set(), nodes, set())
        self.assertEqual(verdict.failures, [])
        self.assertEqual(verdict.warnings, [base("a", "hole")])

    def test_r2_paths_are_fine(self):
        nodes = {H["a"]: node("a", "r2")}
        verdict = nc.classify({H["a"]}, nodes, {H["a"]})
        self.assertEqual((verdict.failures, verdict.warnings), ([], []))


def obj(key, size=10, age=10 * DAY):
    return nc.Obj(key, size, NOW - age)


class PlanGcTest(unittest.TestCase):
    def plan(self, objects, texts=None, live=(), pins=(), holes=(), force=False,
             budget=BIG, last_live=None):
        if texts is None:
            texts = {
                o.key: narinfo_text(o.key[:32]) for o in objects
                if nc.is_narinfo_key(o.key) and len(o.key) == 40
            }
        return nc.plan_gc(
            objects, texts, set(live), set(pins), set(holes), force, NOW, GRACE,
            budget, last_live,
        )

    def test_last_live_inside_grace_keeps_long_uploaded_narinfo(self):
        # Uploaded 30 days ago, last live 1 day ago, not live now: the kernel
        # scenario of issue #81.
        objs = (
            self.pair("a", age=30 * DAY) + self.pair("b") + self.pair("c")
            + self.pair("d")
        )
        plan = self.plan(
            objs, live={H["b"], H["d"]}, last_live={H["a"]: NOW - DAY}
        )
        self.assertIsNone(plan.abort_reason)
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertNotIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)
        self.assertEqual(plan.delete_narinfos, [f"{H['c']}.narinfo"])

    def test_last_live_outside_grace_is_deleted(self):
        objs = (
            self.pair("a", age=30 * DAY) + self.pair("b") + self.pair("c")
            + self.pair("d")
        )
        plan = self.plan(
            objs, live={H["b"], H["d"]}, last_live={H["a"]: NOW - 5 * DAY}
        )
        self.assertEqual(
            plan.delete_narinfos, [f"{H['a']}.narinfo", f"{H['c']}.narinfo"]
        )
        self.assertIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)

    def test_no_state_entry_measures_from_upload(self):
        objs = self.pair("a", age=30 * DAY) + self.pair("b") + self.pair("c", age=DAY)
        plan = self.plan(objs, live={H["b"]}, last_live={H["c"]: NOW - 30 * DAY})
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])

    def test_last_live_older_than_upload_does_not_shorten_grace(self):
        objs = self.pair("a", age=DAY) + self.pair("b")
        plan = self.plan(objs, live={H["b"]}, last_live={H["a"]: NOW - 30 * DAY})
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)

    def test_budget_evicts_longest_not_live_first(self):
        # b was uploaded long ago but last live 3 hours ago, a was uploaded 5
        # hours ago: by upload time b is oldest, by last-live time a is.
        objs = (
            self.pair("a", age=datetime.timedelta(hours=5))
            + self.pair("b", age=30 * DAY)
        )
        plan = self.plan(
            objs,
            budget=20,
            last_live={H["a"]: NOW - 2 * DAY, H["b"]: NOW - datetime.timedelta(hours=3)},
        )
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])

    def test_future_last_live_ages_once_update_last_live_has_clamped_it(self):
        # The write-side clamp (update_last_live) is what keeps a future stamp
        # from pinning a narinfo for good: carried forward, it ages from the
        # run that clamped it. Four days later it is past grace and deleted.
        objs = self.pair("a", age=30 * DAY) + self.pair("b", age=30 * DAY)
        later = NOW + 4 * DAY
        plan = nc.plan_gc(
            objs, {f"{H[c]}.narinfo": narinfo_text(c) for c in "ab"}, set(), set(),
            set(), True, later, GRACE, BIG,
            nc.update_last_live({H["a"]: NOW + 400 * DAY}, set(), {H["a"]}, NOW),
        )
        self.assertIn(f"{H['a']}.narinfo", plan.delete_narinfos)

    def test_gc_state_object_is_never_planned_for_deletion(self):
        state = obj(nc.GC_STATE_KEY, 5, age=100 * DAY)
        plan = self.plan([state] + self.pair("a") + self.pair("b"), live={H["b"]})
        self.assertIsNone(plan.abort_reason)
        self.assertNotIn(nc.GC_STATE_KEY, plan.delete_narinfos + plan.delete_nars)
        # Not counted either: retained bytes are the 20 of the live pair.
        self.assertEqual(plan.retained_bytes, 20)

    def pair(self, char, age=10 * DAY, size=10):
        return [
            obj(f"{H[char]}.narinfo", size, age),
            obj(f"nar/{H[char]}.nar.zst", size, age),
        ]

    def test_old_unreferenced_pair_deleted_narinfo_first(self):
        objs = self.pair("a") + self.pair("b")
        plan = self.plan(objs, live={H["b"]})
        self.assertIsNone(plan.abort_reason)
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])
        self.assertEqual(plan.delete_nars, [f"nar/{H['a']}.nar.zst"])

    def test_unparseable_narinfo_aborts_without_deleting(self):
        objs = self.pair("a") + self.pair("b")
        texts = {
            f"{H['a']}.narinfo": "URL: nar/x.nar.zst\n",
            f"{H['b']}.narinfo": narinfo_text("b"),
        }
        plan = self.plan(objs, texts=texts)
        self.assertTrue(plan.abort_reason.startswith("unparseable narinfo"))
        self.assertEqual(plan.delete_narinfos, [])
        self.assertEqual(plan.delete_nars, [])

    def test_pin_older_than_grace_kept(self):
        objs = self.pair("a", age=100 * DAY) + self.pair("b")
        plan = self.plan(objs, pins={H["a"]}, force=True)
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertNotIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)
        self.assertIn(f"{H['b']}.narinfo", plan.delete_narinfos)

    def test_non_live_inside_grace_kept(self):
        objs = self.pair("a", age=DAY) + self.pair("b") + self.pair("c") + self.pair("d")
        plan = self.plan(objs, live={H["b"]})
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertNotIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)
        self.assertEqual(
            plan.delete_narinfos, [f"{H['c']}.narinfo", f"{H['d']}.narinfo"]
        )

    def test_plan_counts_live_kept_and_budget_evicted(self):
        objs = self.pair("a") + self.pair("b", age=2 * DAY) + self.pair("c", age=2 * DAY)
        plan = self.plan(objs, live={H["a"]}, budget=0, force=True)
        self.assertEqual((plan.live_kept, plan.budget_evicted), (1, 2))
        plan = self.plan(objs, live={H["a"]}, budget=BIG, force=True)
        self.assertEqual((plan.live_kept, plan.budget_evicted), (1, 0))

    def test_budget_evicts_oldest_non_live_first(self):
        # All inside grace; 4 pairs of 20 bytes = 80. Budget 50 forces two out.
        objs = (
            self.pair("a", age=2 * DAY)
            + self.pair("b", age=DAY * 2 + datetime.timedelta(hours=5))
            + self.pair("c", age=datetime.timedelta(hours=5))
            + self.pair("d", age=datetime.timedelta(hours=2))
        )
        plan = self.plan(objs, budget=50)
        self.assertEqual(
            plan.delete_narinfos, [f"{H['a']}.narinfo", f"{H['b']}.narinfo"]
        )
        self.assertEqual(
            plan.delete_nars,
            [f"nar/{H['a']}.nar.zst", f"nar/{H['b']}.nar.zst"],
        )
        self.assertLessEqual(plan.retained_bytes, 50)

    def test_budget_never_evicts_live(self):
        objs = self.pair("a", age=2 * DAY) + self.pair("b", age=DAY)
        plan = self.plan(objs, live={H["a"]}, budget=0, force=True)
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertIn(f"{H['b']}.narinfo", plan.delete_narinfos)

    def test_budget_never_touches_object_under_one_hour(self):
        objs = self.pair("a", age=datetime.timedelta(minutes=30)) + self.pair(
            "b", age=DAY
        )
        plan = self.plan(objs, budget=0, force=True)
        self.assertNotIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertNotIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)
        self.assertIn(f"{H['b']}.narinfo", plan.delete_narinfos)

    def test_nar_referenced_by_kept_narinfo_survives(self):
        shared = "nar/shared.nar.zst"
        objs = [
            obj(f"{H['a']}.narinfo"),
            obj(f"{H['b']}.narinfo"),
            obj(shared),
            obj(f"{H['c']}.narinfo"),
            obj("nar/c.nar.zst"),
        ]
        texts = {
            f"{H['a']}.narinfo": narinfo_text("a", url=shared),
            f"{H['b']}.narinfo": narinfo_text("b", url=shared),
            f"{H['c']}.narinfo": narinfo_text("c", url="nar/c.nar.zst"),
        }
        plan = self.plan(objs, texts=texts, live={H["b"]}, force=True)
        self.assertIn(f"{H['a']}.narinfo", plan.delete_narinfos)
        self.assertNotIn(shared, plan.delete_nars)
        self.assertIn("nar/c.nar.zst", plan.delete_nars)

    def test_nar_deleted_with_its_narinfo_when_unreferenced(self):
        objs = self.pair("a") + self.pair("b")
        plan = self.plan(objs, live={H["b"]})
        self.assertEqual(plan.delete_nars, [f"nar/{H['a']}.nar.zst"])

    def test_abort_pin_absent(self):
        plan = self.plan(self.pair("a"), pins={H["b"]})
        self.assertIn("pin", plan.abort_reason)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_abort_no_narinfos(self):
        plan = self.plan([obj("nar/x.nar.zst")], texts={})
        self.assertIsNotNone(plan.abort_reason)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_abort_reference_hole(self):
        plan = self.plan(self.pair("a") + self.pair("b"), live={H["b"]},
                         holes={H["c"]})
        self.assertIn("reference", plan.abort_reason)
        self.assertFalse(plan.over_limit)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_abort_over_sixty_percent_without_force(self):
        objs = self.pair("a") + self.pair("b")
        plan = self.plan(objs, live={H["b"]})
        self.assertIsNone(plan.abort_reason)  # exactly 50%
        objs = self.pair("a") + self.pair("b") + self.pair("c") + self.pair("d")
        plan = self.plan(objs, live={H["d"]})
        self.assertIn("--force", plan.abort_reason)
        self.assertTrue(plan.over_limit)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_force_overrides_sixty_percent_cap(self):
        objs = self.pair("a") + self.pair("b") + self.pair("c") + self.pair("d")
        plan = self.plan(objs, live={H["d"]}, force=True)
        self.assertIsNone(plan.abort_reason)
        self.assertEqual(len(plan.delete_narinfos), 3)

    def test_nix_cache_info_ignored(self):
        info = obj("nix-cache-info", 1000)
        plan = self.plan([info] + self.pair("a") + self.pair("b"), live={H["b"]})
        self.assertIsNone(plan.abort_reason)
        self.assertNotIn("nix-cache-info", plan.delete_narinfos + plan.delete_nars)
        # 4 counted objects, not 5: retained bytes exclude it.
        self.assertEqual(plan.retained_bytes, 20)

    def test_nix_cache_info_alone_is_not_a_narinfo(self):
        plan = self.plan([obj("nix-cache-info")], texts={})
        self.assertIn("no narinfos", plan.abort_reason)

    def test_unknown_keys_never_deleted(self):
        objs = [obj("README"), obj("sub/dir.narinfo")] + self.pair("a") + self.pair("b")
        plan = self.plan(objs, live={H["b"]})
        deleted = plan.delete_narinfos + plan.delete_nars
        self.assertNotIn("README", deleted)
        self.assertNotIn("sub/dir.narinfo", deleted)

    def texts_with_refs(self, refs_by_char, chars="abcdfg"):
        return {
            f"{H[c]}.narinfo": narinfo_text(
                c, [base(r) for r in refs_by_char.get(c, ())]
            )
            for c in chars
        }

    def test_reference_of_grace_kept_narinfo_is_kept(self):
        # a (2 days, inside grace) references b (10 days); neither is live.
        objs = self.pair("a", age=2 * DAY) + self.pair("b") + self.pair("c")
        texts = self.texts_with_refs({"a": "b"}, "abc")
        plan = self.plan(objs, texts=texts, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['c']}.narinfo"])
        self.assertEqual(plan.delete_nars, [f"nar/{H['c']}.nar.zst"])

    def test_reference_closure_is_transitive(self):
        objs = (
            self.pair("a", age=DAY)
            + self.pair("b", age=5 * DAY)
            + self.pair("c", age=6 * DAY)
            + self.pair("d")
        )
        texts = self.texts_with_refs({"a": "b", "b": "c"}, "abcd")
        plan = self.plan(objs, texts=texts, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['d']}.narinfo"])

    def test_self_and_unlisted_references_are_ignored(self):
        objs = self.pair("a") + self.pair("b", age=DAY)
        texts = self.texts_with_refs({"a": "ak", "b": "b"}, "ab")
        plan = self.plan(objs, texts=texts, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])

    def test_budget_does_not_evict_referenced_narinfo(self):
        # a (newer) references b (older). 40 bytes retained, budget 30: only
        # a may go; the older b is referenced by a kept narinfo until then.
        objs = self.pair("a", age=2 * DAY) + self.pair(
            "b", age=2 * DAY + datetime.timedelta(hours=5)
        )
        texts = self.texts_with_refs({"a": "b"}, "ab")
        plan = self.plan(objs, texts=texts, budget=30, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])
        self.assertEqual(plan.delete_nars, [f"nar/{H['a']}.nar.zst"])
        self.assertEqual(plan.retained_bytes, 20)

    def test_budget_eviction_frees_references_in_turn(self):
        objs = self.pair("a", age=2 * DAY) + self.pair(
            "b", age=2 * DAY + datetime.timedelta(hours=5)
        )
        texts = self.texts_with_refs({"a": "b"}, "ab")
        plan = self.plan(objs, texts=texts, budget=0, force=True)
        self.assertEqual(
            plan.delete_narinfos, [f"{H['a']}.narinfo", f"{H['b']}.narinfo"]
        )
        self.assertEqual(plan.retained_bytes, 0)

    def test_budget_never_evicts_reference_of_live_narinfo(self):
        objs = self.pair("a", age=DAY) + self.pair("b", age=2 * DAY)
        texts = self.texts_with_refs({"a": "b"}, "ab")
        plan = self.plan(objs, texts=texts, live={H["a"]}, budget=0, force=True)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_abort_listed_narinfo_without_text(self):
        objs = self.pair("a") + self.pair("b")
        texts = {f"{H['b']}.narinfo": narinfo_text("b")}
        plan = self.plan(objs, texts=texts, force=True)
        self.assertIn(f"{H['a']}.narinfo", plan.abort_reason)
        self.assertEqual((plan.delete_narinfos, plan.delete_nars), ([], []))

    def test_young_nar_of_budget_evicted_narinfo_is_kept(self):
        objs = [
            obj(f"{H['a']}.narinfo", age=2 * DAY),
            obj(f"nar/{H['a']}.nar.zst", age=datetime.timedelta(minutes=30)),
        ] + self.pair("b")
        plan = self.plan(objs, live={H["b"]}, budget=0, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])
        self.assertNotIn(f"nar/{H['a']}.nar.zst", plan.delete_nars)

    def test_young_orphan_nar_kept_even_with_zero_budget(self):
        objs = self.pair("a") + [
            obj("nar/orphan.nar.zst", age=datetime.timedelta(minutes=30))
        ]
        plan = self.plan(objs, budget=0, force=True)
        self.assertEqual(plan.delete_narinfos, [f"{H['a']}.narinfo"])
        self.assertEqual(plan.delete_nars, [f"nar/{H['a']}.nar.zst"])


class LastLiveStateTest(unittest.TestCase):
    def test_live_hashes_stamped_now_and_others_kept(self):
        updated = nc.update_last_live(
            {"a": NOW - DAY, "b": NOW - 2 * DAY}, {"b", "c"}, {"a", "b", "c"}, NOW
        )
        self.assertEqual(updated, {"a": NOW - DAY, "b": NOW, "c": NOW})

    def test_entries_for_hashes_gone_from_r2_are_dropped(self):
        updated = nc.update_last_live(
            {"a": NOW - DAY, "gone": NOW - DAY}, {"a", "also-gone"}, {"a"}, NOW
        )
        self.assertEqual(updated, {"a": NOW})

    def test_future_stamps_are_clamped_to_now(self):
        updated = nc.update_last_live({"a": NOW + 400 * DAY}, set(), {"a"}, NOW)
        self.assertEqual(updated, {"a": NOW})

    def test_deeply_nested_state_text_is_unreadable_not_a_crash(self):
        with self.assertRaises(RuntimeError):
            nc.decode_gc_state("[" * 100000)

    def test_previous_map_is_not_mutated(self):
        previous = {"a": NOW - DAY}
        nc.update_last_live(previous, {"a"}, {"a"}, NOW)
        self.assertEqual(previous, {"a": NOW - DAY})

    def test_round_trip(self):
        state = {"a": NOW, "b": NOW - 3 * DAY}
        self.assertEqual(nc.decode_gc_state(nc.encode_gc_state(state)), state)

    def test_unreadable_state_raises_instead_of_reading_empty(self):
        for text in ("", "not json", "[]", '{"version": 2, "last_live": {}}',
                     '{"version": 1}', '{"version": 1, "last_live": {"a": "x"}}',
                     '{"version": 1, "last_live": []}'):
            with self.subTest(text=text), self.assertRaises(RuntimeError):
                nc.decode_gc_state(text)

    def test_absent_state_object_reads_empty_without_rclone(self):
        with mock.patch.object(nc.subprocess, "run") as run:
            state = nc.read_gc_state([obj("a.narinfo")], "r2:b", "/fake/rclone", {})
        self.assertEqual(state, {})
        run.assert_not_called()

    def test_state_is_read_with_rclone_cat(self):
        text = nc.encode_gc_state({"a": NOW})
        with mock.patch.object(
            nc.subprocess, "run", return_value=proc(stdout=text)
        ) as run:
            state = nc.read_gc_state([obj(nc.GC_STATE_KEY)], "r2:b", "/fake/rclone", {})
        self.assertEqual(state, {"a": NOW})
        self.assertEqual(
            run.call_args.args[0], ["/fake/rclone", "cat", "r2:b/gc-state.json"]
        )

    def test_failed_read_raises(self):
        with (
            mock.patch.object(nc.subprocess, "run", return_value=proc(1)),
            self.assertRaises(RuntimeError),
        ):
            nc.read_gc_state([obj(nc.GC_STATE_KEY)], "r2:b", "/fake/rclone", {})

    def test_write_copies_a_temp_file_and_removes_it(self):
        seen = {}

        def run(cmd, **kwargs):
            seen["cmd"] = cmd
            with open(cmd[2]) as handle:
                seen["body"] = handle.read()
            return proc()

        with mock.patch.object(nc.subprocess, "run", run):
            nc.write_gc_state({"a": NOW}, "r2:b", "/fake/rclone", {})
        self.assertEqual(seen["cmd"][:2] + seen["cmd"][3:], [
            "/fake/rclone", "copyto", "r2:b/gc-state.json",
        ])
        self.assertEqual(nc.decode_gc_state(seen["body"]), {"a": NOW})
        self.assertFalse(os.path.exists(seen["cmd"][2]))

    def test_failed_write_raises_and_removes_the_temp_file(self):
        seen = {}

        def run(cmd, **kwargs):
            seen["path"] = cmd[2]
            return proc(1)

        with (
            mock.patch.object(nc.subprocess, "run", run),
            self.assertRaises(RuntimeError),
        ):
            nc.write_gc_state({"a": NOW}, "r2:b", "/fake/rclone", {})
        self.assertFalse(os.path.exists(seen["path"]))


class ApplyGcTest(unittest.TestCase):
    def test_narinfos_deleted_before_nars_and_relisted_nar_survives(self):
        events = []
        plan = nc.GcPlan(
            ["a.narinfo", "b.narinfo"], ["nar/a", "nar/b"], 0
        )

        def recorder(keys, remote, rclone, env):
            events.append(("delete", list(keys), remote, rclone))

        def relist():
            events.append(("relist",))
            return {"nar/b"}

        with mock.patch.object(nc, "rclone_delete", recorder):
            nc.apply_gc(plan, "r2:bucket", "/fake/rclone", {}, relist)
        self.assertEqual(
            events,
            [
                ("delete", ["a.narinfo", "b.narinfo"], "r2:bucket", "/fake/rclone"),
                ("relist",),
                ("delete", ["nar/a"], "r2:bucket", "/fake/rclone"),
            ],
        )

    def test_no_nars_skips_relist(self):
        plan = nc.GcPlan(["a.narinfo"], [], 0)
        relist = mock.Mock(side_effect=AssertionError("relist called"))
        with mock.patch.object(nc, "rclone_delete"):
            nc.apply_gc(plan, "r2:b", "/fake/rclone", {}, relist)
        relist.assert_not_called()


class ListObjectsTest(unittest.TestCase):
    def test_lsjson_skips_per_object_head_requests(self):
        seen = []
        listing = (
            '[{"Path": "x.narinfo", "Size": 1,'
            ' "ModTime": "2026-11-09T12:00:00.123456789Z"}]'
        )

        def run(cmd, **kwargs):
            seen.append(cmd)
            return proc(stdout=listing)

        with mock.patch.object(nc.subprocess, "run", run):
            objects = nc.list_objects("r2:b", "/fake/rclone", {})
        (argv,) = seen
        for flag in ("--no-mimetype", "--use-server-modtime", "--files-only"):
            self.assertIn(flag, argv)
        self.assertEqual([o.key for o in objects], ["x.narinfo"])


class PopSecretsTest(unittest.TestCase):
    def test_variable_removed_from_environ(self):
        with mock.patch.dict(os.environ, {"NC_TEST_SECRET": "s3", "NC_KEEP": "x"}):
            got = nc.pop_secrets(["NC_TEST_SECRET", "NC_MISSING"])
            self.assertEqual(got, {"NC_TEST_SECRET": "s3"})
            self.assertNotIn("NC_TEST_SECRET", os.environ)
            self.assertEqual(os.environ["NC_KEEP"], "x")


class VerifyArgsTest(unittest.TestCase):
    def test_empty_pins_is_none(self):
        self.assertIsNone(nc.verify_args([], "https://c", "key"))

    def test_pins_are_named(self):
        paths = ["/nix/store/a-k", "/nix/store/b-k"]
        args = nc.verify_args(paths, "https://c", "key:abc")
        self.assertEqual(args[:3], ["nix", "store", "verify"])
        self.assertIn("https://c", args)
        self.assertIn("key:abc", args)
        for path in paths:
            self.assertIn(path, args)


class RcloneBinaryTest(unittest.TestCase):
    def resolve(self, runner_temp, make_base=False):
        calls = []

        def fake_run(argv, **_kwargs):
            calls.append(argv)
            return types.SimpleNamespace(
                returncode=0, stdout="/nix/store/x-rclone\n", stderr=""
            )

        with tempfile.TemporaryDirectory() as tmp:
            env = {}
            if runner_temp:
                env["RUNNER_TEMP"] = tmp
                if make_base:
                    os.mkdir(os.path.join(tmp, "base"))
            with mock.patch.dict(os.environ, env):
                if not runner_temp:
                    os.environ.pop("RUNNER_TEMP", None)
                with mock.patch.object(nc.subprocess, "run", fake_run):
                    path = nc.rclone_binary()
            return path, calls[0], tmp

    def test_base_tree_lock_when_base_exists(self):
        path, argv, tmp = self.resolve(True, make_base=True)
        self.assertEqual(
            argv[argv.index("--inputs-from") + 1],
            f"git+file://{tmp}/base?shallow=1",
        )
        self.assertEqual(path, "/nix/store/x-rclone/bin/rclone")

    def test_checkout_lock_without_base(self):
        _, argv, _ = self.resolve(True)
        self.assertEqual(argv[argv.index("--inputs-from") + 1], ".")

    def test_checkout_lock_without_runner_temp(self):
        _, argv, _ = self.resolve(False)
        self.assertEqual(argv[argv.index("--inputs-from") + 1], ".")


class LocalPathInfoTest(unittest.TestCase):
    def run_info(self, payload):
        path = f"/nix/store/{base('a')}"
        with mock.patch.object(nc.glob, "glob", return_value=[path]), mock.patch.object(
            nc, "run_json", return_value=payload(path)
        ):
            return nc.local_path_info(H["a"])

    def test_null_means_absent(self):
        self.assertIsNone(self.run_info(lambda p: {p: None}))

    def test_no_glob_match_is_absent(self):
        with mock.patch.object(nc.glob, "glob", return_value=[]):
            self.assertIsNone(nc.local_path_info(H["a"]))

    def test_full_path_references_become_base_names(self):
        info = self.run_info(
            lambda p: {p: {"references": [f"/nix/store/{base('b')}", p]}}
        )
        self.assertEqual(info.references, [base("b"), base("a")])


class NixConfigTest(unittest.TestCase):
    def test_existing_value_kept_and_two_lines_appended(self):
        out = nc.extend_nix_config("max-jobs = 4\n", ["https://r2.example"], ["k:1"])
        self.assertEqual(
            out.splitlines(),
            [
                "max-jobs = 4",
                "extra-substituters = https://r2.example",
                "extra-trusted-public-keys = k:1",
            ],
        )

    def test_empty_existing(self):
        out = nc.extend_nix_config("", ["https://r2.example"], ["k:1"])
        self.assertEqual(
            out.splitlines(),
            [
                "extra-substituters = https://r2.example",
                "extra-trusted-public-keys = k:1",
            ],
        )

    def test_two_upstreams_and_two_keys(self):
        out = nc.extend_nix_config(
            "max-jobs = 4\n",
            [
                "https://r2.example",
                "https://vicinae.cachix.org",
                "https://cache.nixos.org",
                "https://install.determinate.systems",
            ],
            ["nix-config-r2-1:K1", "cache.nixos.org-1:K2"],
        )
        self.assertEqual(
            out.splitlines(),
            [
                "max-jobs = 4",
                (
                    "extra-substituters = https://r2.example"
                    " https://vicinae.cachix.org https://cache.nixos.org"
                    " https://install.determinate.systems"
                ),
                "extra-trusted-public-keys = nix-config-r2-1:K1 cache.nixos.org-1:K2",
            ],
        )

    def test_repeated_key_emitted_once(self):
        # [caches.public_key] + caches.keys carries the R2 key twice.
        out = nc.extend_nix_config(
            "", ["https://r2.example"], ["nix-config-r2-1:K1", "nix-config-r2-1:K1"]
        )
        self.assertEqual(
            out.splitlines()[1],
            "extra-trusted-public-keys = nix-config-r2-1:K1",
        )

    def test_github_env_heredoc(self):
        out = nc.render_github_env("NIX_CONFIG", "a\nb\n", delimiter="EOF_X")
        self.assertEqual(out, "NIX_CONFIG<<EOF_X\na\nb\nEOF_X\n")


class MissingFromTest(unittest.TestCase):
    def test_all_present_is_empty(self):
        self.assertEqual(nc.missing_from(["a", "b"], ["a", "b"]), [])

    def test_missing_substituter_is_named(self):
        self.assertEqual(nc.missing_from(["a"], ["a", "b"]), ["b"])

    def test_nothing_shown_names_everything(self):
        self.assertEqual(nc.missing_from([], ["a"]), ["a"])


class UpstreamSubstitutersTest(unittest.TestCase):
    R2 = "https://r2.example"

    def test_keeps_non_cachix_non_r2_in_order(self):
        got = nc.upstream_substituters(
            [
                "https://cache.nixos.org",
                "https://vicinae.cachix.org",
                "https://r2.example",
                "https://install.determinate.systems",
                "https://nix-community.cachix.org",
                "https://cache.numtide.com",
            ],
            self.R2,
        )
        self.assertEqual(
            got,
            [
                "https://cache.nixos.org",
                "https://install.determinate.systems",
                "https://cache.numtide.com",
            ],
        )

    def test_trailing_slash_is_stripped(self):
        got = nc.upstream_substituters(
            ["https://cache.nixos.org/", "https://r2.example/"], self.R2
        )
        self.assertEqual(got, ["https://cache.nixos.org"])

    def test_empty_input_is_empty(self):
        self.assertEqual(nc.upstream_substituters([], self.R2), [])


class LoadCachesTest(unittest.TestCase):
    DATA: ClassVar[dict] = {
        "r2": {"url": "https://r2.example", "publicKey": "r2-key:PUB"},
        "substituters": ["https://cache.nixos.org", "https://r2.example"],
        "extraSubstituters": ["https://cache.numtide.com"],
        "trustedPublicKeys": ["r2-key:PUB", "cache.nixos.org-1:K1"],
        "extraTrustedPublicKeys": ["niks3.numtide.com-1:K2"],
        "keys": [
            "r2-key:PUB",
            "cache.nixos.org-1:K1",
            "niks3.numtide.com-1:K2",
        ],
    }

    def run_load(self):
        seen = []

        def fake_run_json(cmd, error=RuntimeError):
            seen.append(cmd)
            return self.DATA

        with mock.patch.object(nc, "run_json", fake_run_json):
            return nc.load_caches("/repo"), seen

    def test_apply_selects_both_key_lists(self):
        _, seen = self.run_load()
        apply = seen[0][seen[0].index("--apply") + 1]
        self.assertIn("trustedPublicKeys", apply)
        self.assertIn("extraTrustedPublicKeys", apply)
        # The union clause is what the selector exists for: without it the
        # returned JSON has no "keys" and load_caches raises KeyError in every
        # command that loads the caches.
        self.assertIn(
            "keys = c.trustedPublicKeys ++ c.extraTrustedPublicKeys", apply
        )

    def test_keys_and_upstreams_are_returned(self):
        caches, _ = self.run_load()
        self.assertEqual(caches.r2_url, "https://r2.example")
        self.assertEqual(caches.public_key, "r2-key:PUB")
        self.assertEqual(caches.keys, self.DATA["keys"])
        # R2 is the cache being pushed to, never one of its own upstreams.
        self.assertEqual(
            caches.upstreams,
            ["https://cache.nixos.org", "https://cache.numtide.com"],
        )


class MatchingLinesTest(unittest.TestCase):
    URL = "https://cache.example.com"

    def test_query_line_matches(self):
        out = f"querying info about '/nix/store/{base('a')}' on '{self.URL}' ...\n"
        lines, found = nc.matching_lines(out, self.URL)
        self.assertTrue(found)
        self.assertEqual(len(lines), 1)

    def test_bare_download_line_does_not_match(self):
        out = f"downloading '{self.URL}/{H['a']}.narinfo'...\nunrelated\n"
        lines, found = nc.matching_lines(out, self.URL)
        self.assertEqual(len(lines), 1)
        self.assertFalse(found)

    def test_query_on_other_cache_does_not_match(self):
        out = f"querying info about '/nix/store/x' on '{self.URL}.evil'\n"
        self.assertFalse(nc.matching_lines(out, self.URL)[1])


class ParseModtimeTest(unittest.TestCase):
    def test_nanoseconds_and_z(self):
        got = nc.parse_modtime("2026-11-09T12:00:00.123456789Z")
        self.assertEqual(got.tzinfo, UTC)
        self.assertEqual(got.microsecond, 123456)

    def test_offset_preserved_as_utc_instant(self):
        got = nc.parse_modtime("2026-11-09T14:00:00+02:00")
        self.assertEqual(got, NOW)


CACHES = nc.Caches(
    "https://r2.example", "r2-key:PUB", ["https://up.example"], []
)


def proc(returncode=0, stdout=""):
    return types.SimpleNamespace(returncode=returncode, stdout=stdout, stderr="")


class LookupTest(unittest.TestCase):
    def kind(self, remote=(), local=False):
        def fetch(url):
            for base_url in remote:
                if url == f"{base_url}/{H['a']}.narinfo":
                    return narinfo_text("a")
            return None

        def local_fake(hash_):
            return nc.parse_narinfo(narinfo_text("a")) if local else None

        return nc.lookup(H["a"], CACHES, fetch=fetch, local=local_fake)[0]

    def test_r2_wins_over_upstream(self):
        self.assertEqual(
            self.kind(remote=["https://up.example", "https://r2.example"], local=True),
            "r2",
        )

    def test_upstream_before_local(self):
        self.assertEqual(self.kind(remote=["https://up.example"], local=True), "upstream")

    def test_nowhere_but_local_is_local(self):
        self.assertEqual(self.kind(local=True), "local")

    def test_cachix_only_path_is_absent(self):
        self.assertEqual(
            self.kind(remote=["https://retired.cachix.org"]), "absent"
        )

    def test_nowhere_is_absent(self):
        self.assertEqual(self.kind(), "absent")

    CACHES2 = nc.Caches(
        "https://r2.example",
        "r2-key:PUB",
        ["https://up1.example", "https://up2.example"],
        [],
    )

    def lookup2(self, outcomes, local=False):
        """outcomes: URL prefix -> narinfo text, None, or an exception to raise."""
        fetched = []

        def fetch(url):
            fetched.append(url)
            for prefix, outcome in outcomes.items():
                if url.startswith(prefix):
                    if isinstance(outcome, Exception):
                        raise outcome
                    return outcome
            raise AssertionError(f"unexpected fetch {url}")

        def local_fake(hash_):
            return nc.parse_narinfo(narinfo_text("a")) if local else None

        result = nc.lookup(H["a"], self.CACHES2, fetch=fetch, local=local_fake)
        return result, fetched

    def test_upstream_error_falls_through_to_next_upstream(self):
        (kind, _), _ = self.lookup2({
            "https://r2.example": None,
            "https://up1.example": nc.FetchError("up1: HTTP Error 504"),
            "https://up2.example": narinfo_text("a"),
        })
        self.assertEqual(kind, "upstream")

    def test_upstream_error_with_no_other_source_is_unavailable(self):
        (kind, info), _ = self.lookup2({
            "https://r2.example": None,
            "https://up1.example": nc.FetchError("up1: HTTP Error 504"),
            "https://up2.example": None,
        })
        self.assertEqual((kind, info), ("unavailable", None))

    def test_upstream_error_wins_over_local(self):
        local_calls = []

        def local_fake(hash_):
            local_calls.append(hash_)
            return nc.parse_narinfo(narinfo_text("a"))

        def fetch(url):
            if url.startswith("https://up1.example"):
                raise nc.FetchError("up1: HTTP Error 504")

        result = nc.lookup(H["a"], self.CACHES2, fetch=fetch, local=local_fake)
        self.assertEqual(result, ("unavailable", None))
        self.assertEqual(local_calls, [])

    def test_r2_error_propagates(self):
        with self.assertRaises(nc.FetchError):
            self.lookup2({"https://r2.example": nc.FetchError("r2: HTTP Error 504")})

    def test_r2_error_queries_no_upstream(self):
        fetched = []

        def fetch(url):
            fetched.append(url)
            raise nc.FetchError("r2: HTTP Error 504")

        with self.assertRaises(nc.FetchError):
            nc.lookup(H["a"], self.CACHES2, fetch=fetch, local=lambda h: None)
        self.assertEqual(len(fetched), 1)
        self.assertTrue(fetched[0].startswith("https://r2.example"))


class WalkTest(unittest.TestCase):
    def test_fetch_error_propagates_instead_of_reading_absent(self):
        def lookup_fn(hash_):
            raise nc.FetchError("boom")

        with self.assertRaises(nc.FetchError):
            nc.walk([f"/nix/store/{base('a')}"], lookup_fn)


class MarkTest(unittest.TestCase):
    def run_mark(self, roots, r2, absent_refs=(), unavailable=""):
        """roots: store paths; r2: chars present in R2, each referencing
        `absent_refs`; every other hash is absent."""

        def lookup_fn(hash_):
            for char in r2:
                if hash_ == H[char]:
                    text = narinfo_text(char, [base(c) for c in absent_refs])
                    return "r2", nc.parse_narinfo(text)
            for char in unavailable:
                if hash_ == H[char]:
                    return "unavailable", None
            return "absent", None

        paths = {f"r{i}": f"/nix/store/{base(c)}" for i, c in enumerate(roots)}
        jobs = {"sys": {"roots": ["sel"], "pins": []}}
        with (
            contextlib.redirect_stdout(io.StringIO()),
            mock.patch.object(nc, "eval_selector", lambda selector, flake=".": paths),
        ):
            return nc.mark(jobs, lookup_fn, phases=nc.Phases(out=lambda line: None))

    def test_root_in_r2_is_live(self):
        live, _, holes, absent_roots, _ = self.run_mark("a", "a")
        self.assertEqual(live, {H["a"]})
        self.assertEqual((holes, absent_roots), (set(), set()))

    def test_absent_root_is_reported_and_not_live(self):
        live, _, holes, absent_roots, _ = self.run_mark("a", "")
        self.assertEqual(live, set())
        self.assertEqual(absent_roots, {base("a")})
        self.assertEqual(holes, set())

    def test_absent_reference_of_an_r2_root_is_a_hole(self):
        live, _, holes, absent_roots, _ = self.run_mark("a", "a", absent_refs="b")
        self.assertEqual(live, {H["a"]})
        self.assertEqual(holes, {H["b"]})
        self.assertEqual(absent_roots, set())

    def test_unavailable_reference_is_reported_not_a_hole(self):
        live, _, holes, absent_roots, unavailable = self.run_mark(
            "a", "a", absent_refs="b", unavailable="b"
        )
        self.assertEqual(live, {H["a"]})
        self.assertEqual(holes, set())
        self.assertEqual(absent_roots, set())
        self.assertEqual(unavailable, {base("b")})


class MarkEvalTest(unittest.TestCase):
    JOBS: ClassVar[dict] = {
        "x": {"roots": ["r1", "r2"], "pins": ["p1"]},
        "y": {"roots": ["r2", "r3"], "pins": ["p2"]},
    }

    def run_mark(self, evaluate, flake="."):
        def lookup_fn(hash_):
            return "r2", nc.parse_narinfo(narinfo_text(hash_[0]))

        out = io.StringIO()
        with (
            contextlib.redirect_stdout(out),
            mock.patch.object(nc, "eval_selector", evaluate),
        ):
            result = nc.mark(
                self.JOBS, lookup_fn, flake=flake,
                phases=nc.Phases(out=lambda line: None),
            )
        return result, out.getvalue()

    def test_selectors_evaluate_concurrently_with_flake_and_same_result(self):
        paths = {
            "p1": {"": f"/nix/store/{base('a')}"},
            "p2": {"": f"/nix/store/{base('b')}"},
            "r1": {"k": f"/nix/store/{base('c')}"},
            "r2": {"k": f"/nix/store/{base('d')}"},
            "r3": {"k": f"/nix/store/{base('f')}"},
        }
        calls = []
        counter = itertools.count()
        lock = threading.Lock()
        barrier = threading.Barrier(2, timeout=5)

        def evaluate(selector, flake="."):
            with lock:
                index = next(counter)
                calls.append((selector, flake))
            if index < 2:
                barrier.wait()
            return paths[selector]

        (live, pins, holes, absent, unavailable), out = self.run_mark(
            evaluate, flake="pushed"
        )
        self.assertEqual(sorted(calls), sorted((s, "pushed") for s in paths))
        self.assertEqual(live, {H[c] for c in "abcdf"})
        self.assertEqual(pins, {H["a"], H["b"]})
        self.assertEqual((holes, absent, unavailable), (set(), set(), set()))
        for selector in paths:
            self.assertRegex(out, rf"eval {selector}: \d+\.\ds")

    def test_failed_eval_still_raises(self):
        def evaluate(selector, flake="."):
            if selector == "r3":
                raise nc.EvalError("boom")
            return {"": f"/nix/store/{base('a')}", "k": f"/nix/store/{base('a')}"}

        with self.assertRaises(nc.EvalError):
            self.run_mark(evaluate)

    def test_null_root_attribute_still_raises(self):
        def evaluate(selector, flake="."):
            if selector.startswith("r"):
                return {"k": None}
            return {"": f"/nix/store/{base('a')}"}

        with self.assertRaises(nc.EvalError):
            self.run_mark(evaluate)

    def test_pin_without_a_path_still_raises(self):
        def evaluate(selector, flake="."):
            return {"k": f"/nix/store/{base('a')}"}

        with self.assertRaises(nc.EvalError):
            self.run_mark(evaluate)


class EvalSelectorTest(unittest.TestCase):
    def test_flake_is_part_of_the_installable(self):
        with mock.patch.object(nc, "run_json", return_value={}) as run_json:
            nc.eval_selector("sel", flake="/abs/pushed")
            nc.eval_selector("sel")
        self.assertEqual(run_json.call_args_list[0].args[0][3], "/abs/pushed#sel")
        self.assertEqual(run_json.call_args_list[1].args[0][3], ".#sel")


class PhasesTest(unittest.TestCase):
    def test_prints_elapsed_since_the_previous_phase(self):
        ticks = iter([10.0, 12.5, 13.0])
        lines = []
        phases = nc.Phases(clock=lambda: next(ticks), out=lines.append)
        phases.done("eval", "3 selectors")
        phases.done("walk", "7 nodes")
        self.assertEqual(
            lines, ["phase eval: 2.5s (3 selectors)", "phase walk: 0.5s (7 nodes)"]
        )


class MemoisedTest(unittest.TestCase):
    def test_calls_once_per_key(self):
        calls = []
        cached = nc.memoised(lambda k: calls.append(k) or k.upper())
        self.assertEqual([cached("a"), cached("a"), cached("b")], ["A", "A", "B"])
        self.assertEqual(calls, ["a", "b"])


class FetchNarinfosTest(unittest.TestCase):
    def test_max_workers_does_not_change_the_result(self):
        def fetch(url):
            return None if url.endswith("/b") else url

        for workers in (1, 32):
            self.assertEqual(
                nc.fetch_narinfos(["a", "b"], "https://r2/", fetch, max_workers=workers),
                {"a": "https://r2/a"},
            )


class RealiseTest(unittest.TestCase):
    def run_realise(self, pins, build_pins=True, failing=()):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[:2] == ["nix", "build"] and cmd[-1] in {f".#{p}" for p in failing}:
                return proc(1)
            if cmd[0] == "nix-store" and "--check-validity" in cmd:
                return proc(0, "/nix/store/x-invalid\n")
            return proc(0)

        err = io.StringIO()
        with mock.patch.object(nc.subprocess, "run", fake_run), contextlib.redirect_stderr(err):
            invalid = nc.realise(pins, ["/nix/store/x-invalid"], build_pins=build_pins)
        return calls, invalid, err.getvalue()

    def builds(self, calls):
        return [c for c in calls if c[:2] == ["nix", "build"]]

    def test_default_builds_pins_normally(self):
        calls, _, _ = self.run_realise(["p1"])
        self.assertEqual(self.builds(calls), [["nix", "build", "--no-link", ".#p1"]])

    def test_no_build_pins_substitutes_only(self):
        calls, _, _ = self.run_realise(["p1", "p2"], build_pins=False)
        for cmd in self.builds(calls):
            self.assertEqual(cmd[3:5], ["--max-jobs", "0"])
        self.assertEqual(len(self.builds(calls)), 2)

    def test_failed_pin_is_reported_and_others_still_realised(self):
        for build_pins in (True, False):
            calls, invalid, err = self.run_realise(
                ["p1", "p2"], build_pins=build_pins, failing=["p1"]
            )
            self.assertIn("error: building pin p1 failed", err)
            self.assertEqual(len(self.builds(calls)), 2)
            self.assertTrue(any(c[0] == "nix-store" for c in calls))
            self.assertEqual(invalid, {"/nix/store/x-invalid"})


class SubstituterTest(unittest.TestCase):
    """cmd_substituter owns the invariant: every substituter and key caches.nix
    promises reaches the nix configuration the later steps read."""

    def run_substituter(self, caches, substituters, keys, sentinel=True):
        out, err = io.StringIO(), io.StringIO()

        def fake_run(cmd, **kwargs):
            if cmd[:3] == ["nix", "config", "show"]:
                shown = substituters if cmd[3] == "substituters" else keys
                return proc(0, "\n".join(shown) + "\n")
            return proc(0)

        with tempfile.TemporaryDirectory() as dir_:
            env_file = os.path.join(dir_, "env")
            with contextlib.ExitStack() as stack:
                stack.enter_context(
                    mock.patch.dict(os.environ, {"GITHUB_ENV": env_file, "NIX_CONFIG": ""})
                )
                stack.enter_context(
                    mock.patch.object(nc, "load_caches", lambda root: caches)
                )
                stack.enter_context(mock.patch.object(nc.subprocess, "run", fake_run))
                stack.enter_context(
                    mock.patch.object(
                        nc, "fetch_text", lambda url: "StoreDir: /nix/store\n"
                    )
                )
                stack.enter_context(
                    mock.patch.object(
                        nc, "matching_lines", lambda output, url: (["sentinel"], sentinel)
                    )
                )
                stack.enter_context(contextlib.redirect_stdout(out))
                stack.enter_context(contextlib.redirect_stderr(err))
                code = nc.cmd_substituter(argparse.Namespace())
            written = (
                Path(env_file).read_text() if os.path.exists(env_file) else ""
            )
        return code, out.getvalue(), err.getvalue(), written

    def test_missing_substituter_fails_naming_it(self):
        caches = nc.Caches(
            "https://r2.example",
            "r2-key:PUB",
            ["https://up.example", "https://cache.nixos.org"],
            [],
        )
        code, _, err, _ = self.run_substituter(
            caches,
            ["https://r2.example", "https://up.example"],
            ["r2-key:PUB"],
        )
        self.assertEqual(code, 1)
        self.assertIn(
            "not in the effective substituters: https://cache.nixos.org", err
        )

    def test_github_env_is_written_before_the_assertion_fails(self):
        caches = nc.Caches(
            "https://r2.example",
            "r2-key:PUB",
            ["https://up.example", "https://cache.nixos.org"],
            [],
        )
        code, _, _, written = self.run_substituter(
            caches,
            ["https://r2.example"],
            ["r2-key:PUB"],
        )
        self.assertEqual(code, 1)
        self.assertIn("extra-substituters = https://r2.example", written)
        self.assertIn("https://cache.nixos.org", written)

    def test_everything_shown_passes(self):
        caches = nc.Caches(
            "https://r2.example",
            "r2-key:PUB",
            ["https://up.example", "https://cache.nixos.org"],
            ["cache.nixos.org-1:K1"],
        )
        code, _, err, written = self.run_substituter(
            caches,
            ["https://r2.example", "https://up.example", "https://cache.nixos.org"],
            ["r2-key:PUB", "cache.nixos.org-1:K1"],
        )
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn(
            "extra-substituters = https://r2.example https://up.example"
            " https://cache.nixos.org",
            written,
        )
        # The R2 key is in both public_key and keys; it is emitted once.
        self.assertIn(
            "extra-trusted-public-keys = r2-key:PUB cache.nixos.org-1:K1", written
        )

    def test_missing_key_fails_naming_it(self):
        # cache.nixos.org-1 is already trusted by the installer, so an "at least
        # one key" check would pass while a key that signs a real substituter
        # (cache.flakehub.com-3 signs install.determinate.systems) stayed dropped.
        caches = nc.Caches(
            "https://r2.example",
            "r2-key:PUB",
            ["https://up.example"],
            ["cache.flakehub.com-3:K3"],
        )
        code, _, err, _ = self.run_substituter(
            caches,
            ["https://r2.example", "https://up.example"],
            ["r2-key:PUB"],
        )
        self.assertEqual(code, 1)
        self.assertIn(
            "not in the effective trusted-public-keys: cache.flakehub.com-3:K3", err
        )

    def test_sentinel_never_querying_r2_fails(self):
        # The probe that proves the cache is really reachable stays in place.
        caches = nc.Caches("https://r2.example", "r2-key:PUB", [], [])
        code, _, err, _ = self.run_substituter(
            caches, ["https://r2.example"], ["r2-key:PUB"], sentinel=False
        )
        self.assertEqual(code, 1)
        self.assertIn("nix never queried https://r2.example", err)


def enter_fake_repo(stack):
    """Point nc.REPO_ROOT at a temp repo holding a minimal roots.json, so the
    commands never depend on the real checkout (absent in the Nix sandbox)."""
    root = stack.enter_context(tempfile.TemporaryDirectory())
    os.makedirs(os.path.join(root, "scripts/nix-cache"))
    jobs = {"aarch64-linux": {"roots": [], "pins": ["sel"]}}
    with open(os.path.join(root, "scripts/nix-cache/roots.json"), "w") as handle:
        json.dump(jobs, handle)
    stack.enter_context(mock.patch.object(nc, "REPO_ROOT", root))
    return root


class CmdPushTest(unittest.TestCase):
    def args(self, **over):
        values = {
            "job": "aarch64-linux",
            "stage_only": None,
            "no_build_pins": False,
            "r2_bucket": "bucket",
            "r2_endpoint": "https://endpoint",
            "secrets": {
                "NIX_CACHE_SIGNING_KEY": "SECRET-KEY-MATERIAL",
                "R2_ACCESS_KEY_ID": "id",
                "R2_SECRET_ACCESS_KEY": "secret",
            },
        }
        values.update(over)
        return argparse.Namespace(**values)

    def run_push(self, args, **patches):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.ExitStack() as stack:
            enter_fake_repo(stack)
            for name, value in patches.items():
                stack.enter_context(mock.patch.object(nc, name, value))
            stack.enter_context(contextlib.redirect_stdout(out))
            stack.enter_context(contextlib.redirect_stderr(err))
            code = nc.cmd_push(args)
        return code, out.getvalue(), err.getvalue()

    def unreachable(self, name):
        return mock.Mock(side_effect=AssertionError(f"{name} reached"))

    def test_stage_only_without_signing_key_fails_before_any_io(self):
        code, _, err = self.run_push(
            self.args(stage_only="/stage", secrets={}),
            load_caches=self.unreachable("load_caches"),
            eval_pins=self.unreachable("eval_pins"),
        )
        self.assertEqual(code, 1)
        self.assertIn("NIX_CACHE_SIGNING_KEY", err)

    def test_signing_key_must_match_published_public_key(self):
        code, out, err = self.run_push(
            self.args(),
            load_caches=lambda root: CACHES,
            public_key_of=lambda key: "other-key:PUB",
            eval_pins=self.unreachable("eval_pins"),
        )
        self.assertEqual(code, 1)
        self.assertIn("does not match", err)
        self.assertIn(CACHES.public_key, err)
        self.assertNotIn("SECRET-KEY-MATERIAL", out + err)

    def test_underivable_public_key_has_its_own_message(self):
        code, out, err = self.run_push(
            self.args(),
            load_caches=lambda root: CACHES,
            public_key_of=lambda key: None,
            eval_pins=self.unreachable("eval_pins"),
        )
        self.assertEqual(code, 1)
        self.assertIn("could not derive a public key", err)
        self.assertNotIn("does not match", err)
        self.assertNotIn("SECRET-KEY-MATERIAL", out + err)

    def run_build_pins(self, no_build_pins):
        pin_path = f"/nix/store/{base('a', 'kernel')}"
        nodes = {H["a"]: node("a", "absent", name="kernel")}
        seen = []

        def realise(pins, paths, build_pins=True):
            seen.append(build_pins)
            return {pin_path}

        with mock.patch.object(nc.subprocess, "run", lambda cmd, **kw: proc(0)):
            self.run_push(
                self.args(no_build_pins=no_build_pins),
                load_caches=lambda root: CACHES,
                public_key_of=lambda key: CACHES.public_key,
                eval_pins=lambda selectors: {"sel": pin_path},
                eval_roots=lambda selectors: [],
                walk=lambda roots, fn: nodes,
                realise=realise,
            )
        return seen

    def test_no_build_pins_flag_disables_building_pins(self):
        self.assertEqual(self.run_build_pins(True), [False])

    def test_pins_are_built_by_default(self):
        self.assertEqual(self.run_build_pins(False), [True])

    def test_stage_only_skips_public_key_check(self):
        code, _, _ = self.run_push(
            self.args(stage_only="/stage"),
            load_caches=lambda root: CACHES,
            public_key_of=self.unreachable("public_key_of"),
            eval_pins=lambda selectors: {},
            eval_roots=lambda selectors: [],
            walk=lambda roots, fn: {},
        )
        self.assertEqual(code, 0)

    def test_pin_missing_from_r2_after_run_exits_one_and_is_reported(self):
        pin_path = f"/nix/store/{base('a', 'kernel')}"
        nodes = {H["a"]: node("a", "absent", name="kernel")}
        with mock.patch.object(nc.subprocess, "run", lambda cmd, **kw: proc(0)):
            code, _, err = self.run_push(
                self.args(no_build_pins=True),
                load_caches=lambda root: CACHES,
                public_key_of=lambda key: CACHES.public_key,
                eval_pins=lambda selectors: {"sel": pin_path},
                eval_roots=lambda selectors: [],
                walk=lambda roots, fn: nodes,
                realise=lambda pins, paths, build_pins=True: {pin_path},
            )
        self.assertEqual(code, 1)
        self.assertIn("pin", err)
        self.assertIn("kernel", err)

    def test_upstream_error_with_no_other_source_fails_the_push(self):
        def fetch_text(url):
            if url.startswith("https://up.example"):
                raise nc.FetchError(f"{url}: HTTP Error 504: Gateway Time-out")

        code, _, err = self.run_push(
            self.args(no_build_pins=True),
            load_caches=lambda root: CACHES,
            public_key_of=lambda key: CACHES.public_key,
            eval_pins=lambda selectors, flake=".": {"sel": f"/nix/store/{base('h')}"},
            eval_roots=lambda selectors, flake=".": [],
            fetch_text=fetch_text,
            realise=self.unreachable("realise"),
        )
        self.assertEqual(code, 1)
        self.assertIn(H["h"], err)

    def test_upstream_error_fails_the_push_even_when_local(self):
        def fetch_text(url):
            if url.startswith("https://up.example"):
                raise nc.FetchError(f"{url}: HTTP Error 504: Gateway Time-out")

        def local_fake(hash_):
            return nc.parse_narinfo(narinfo_text("h"))

        # lookup binds fetch and local as defaults at definition time
        with mock.patch.object(nc.lookup, "__defaults__", (fetch_text, local_fake)):
            code, _, err = self.run_push(
                self.args(no_build_pins=True),
                load_caches=lambda root: CACHES,
                public_key_of=lambda key: CACHES.public_key,
                eval_pins=lambda selectors, flake=".": {
                    "sel": f"/nix/store/{base('h')}"
                },
                eval_roots=lambda selectors, flake=".": [],
                fetch_text=fetch_text,
                realise=self.unreachable("realise"),
                stage=self.unreachable("stage"),
                upload=self.unreachable("upload"),
            )
        self.assertEqual(code, 1)
        self.assertIn(H["h"], err)


class GcCommandTest(unittest.TestCase):
    def args(self, **over):
        values = {
            "flake_dir": self.flake_dir,
            "secrets": {"R2_ACCESS_KEY_ID": "id", "R2_SECRET_ACCESS_KEY": "secret"},
            "r2_bucket": "bucket",
            "r2_endpoint": "https://endpoint",
            "force": False,
            "grace_days": 3,
            "budget_bytes": BIG,
            "delete": True,
        }
        values.update(over)
        return argparse.Namespace(**values)

    def run_gc(self, listings, fetches, holes=(), live=(), state=None,
               write_error=None, read_error=None, delete=True,
               absent=(), unavailable=(), mark=None, flake_dir=None,
               args_over=None, extra_patches=None):
        """Returns (code, stdout, deletes); `self.events` is the ordered log of
        state writes and deletes, `self.writes` the states written."""
        deletes = []
        self.events = []
        self.writes = []

        def write_state(last_live, remote, rclone, env):
            if write_error:
                raise RuntimeError(write_error)
            self.writes.append(dict(last_live))
            self.events.append("write")

        def read_state(objects, remote, rclone, env):
            if read_error:
                raise RuntimeError(read_error)
            return dict(state or {})

        def delete_keys(keys, remote, rclone, env):
            deletes.append(list(keys))
            self.events.append("delete")

        list_calls = iter(listings)
        fetch_calls = iter(fetches)
        out, err = io.StringIO(), io.StringIO()
        patches = {
            "load_caches": lambda root: CACHES,
            "mark": mark or (
                lambda jobs, fn, **kwargs: (
                    set(live), set(), set(holes), set(absent), set(unavailable)
                )
            ),
            "rclone_binary": lambda: "/fake/rclone",
            "r2_env": lambda endpoint, creds: {},
            "list_objects": lambda remote, rclone, env: next(list_calls),
            "fetch_narinfos": lambda keys, base_url, fetch=None, max_workers=None: (
                next(fetch_calls)
            ),
            "rclone_delete": delete_keys,
            "read_gc_state": read_state,
            "write_gc_state": write_state,
            **(extra_patches or {}),
        }
        with contextlib.ExitStack() as stack:
            self.flake_dir = flake_dir or enter_fake_repo(stack)
            for name, value in patches.items():
                stack.enter_context(mock.patch.object(nc, name, value))
            stack.enter_context(contextlib.redirect_stdout(out))
            stack.enter_context(contextlib.redirect_stderr(err))
            code = nc.cmd_gc(self.args(**{"delete": delete, **(args_over or {})}))
        return code, out.getvalue(), deletes

    def old_pair_listing(self):
        return [
            obj(f"{H['a']}.narinfo"),
            obj(f"nar/{H['a']}.nar.zst"),
            obj(f"{H['b']}.narinfo"),
            obj(f"nar/{H['b']}.nar.zst"),
        ]

    def texts(self):
        return {f"{H[c]}.narinfo": narinfo_text(c) for c in "ab"}

    def over_limit_listing(self):
        return [
            obj(key)
            for c in "abcd"
            for key in (f"{H[c]}.narinfo", f"nar/{H[c]}.nar.zst")
        ]

    def over_limit_texts(self):
        return {f"{H[c]}.narinfo": narinfo_text(c) for c in "abcd"}

    def run_over_limit(self, **kwargs):
        return self.run_gc(
            [self.over_limit_listing()], [self.over_limit_texts()], live={H["d"]},
            **kwargs,
        )

    def test_over_limit_aborts_a_deleting_run(self):
        code, out, deletes = self.run_over_limit(delete=True)
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: would delete", out)
        self.assertEqual(deletes, [])

    def test_over_limit_dry_run_fails_and_names_the_review_step(self):
        code, out, _ = self.run_over_limit(delete=False)
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: would delete", out)
        self.assertIn("dispatch Cache GC with force", out)
        self.assertIn("delete and force", out)

    def gc_workflow(self):
        here = Path(nc.__file__).resolve().parent
        for candidate in (
            here / "cache-gc.yml",
            here / "../../.github/workflows/cache-gc.yml",
        ):
            if candidate.exists():
                return candidate.read_text()
        self.fail("cache-gc.yml not found beside nix_cache.py or in .github/workflows")

    def test_schedule_flags_make_an_over_limit_plan_fail(self):
        (line,) = [
            ln
            for ln in self.gc_workflow().splitlines()
            if ln.lstrip().startswith("run:") and "nix_cache.py gc" in ln
        ]
        flags = []
        for body in re.findall(r"\$\{\{(.*?)\}\}", line):
            # Dispatch-input flags are absent on a scheduled run
            if re.fullmatch(r"\s*inputs\.\w+ && '--[a-z-]+' \|\| ''\s*", body):
                continue
            flags += re.findall(r"'(--[a-z-]+)'", body)
        literal = re.sub(r"\$\{\{.*?\}\}", "", line)
        tokens = literal.split("nix_cache.py gc", 1)[1].split()
        parsed = vars(nc.build_parser().parse_args(["gc", *tokens, *flags]))
        for key in ("func", "flake_dir", "r2_bucket", "r2_endpoint"):
            parsed.pop(key, None)
        code, out, deletes = self.run_over_limit(args_over=parsed)
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: would delete", out)
        self.assertEqual(deletes, [])

    def test_roots_and_flake_come_from_flake_dir(self):
        seen = {}

        def fake_mark(jobs, fn, **kwargs):
            seen.update(jobs=jobs, **kwargs)
            return set(), set(), set(), set(), set()

        with tempfile.TemporaryDirectory() as other:
            os.makedirs(os.path.join(other, "scripts/nix-cache"))
            jobs = {"other": {"roots": ["r"], "pins": []}}
            with open(os.path.join(other, "scripts/nix-cache/roots.json"), "w") as f:
                json.dump(jobs, f)
            with contextlib.chdir(os.path.dirname(other)):
                self.run_gc(
                    [self.old_pair_listing()], [self.texts()], delete=False,
                    mark=fake_mark, flake_dir=os.path.basename(other),
                )
            self.assertEqual(seen["jobs"], jobs)
            self.assertEqual(os.path.realpath(seen["flake"]), os.path.realpath(other))
            self.assertTrue(os.path.isabs(seen["flake"]))

    def test_every_phase_prints_a_timing_line(self):
        _, out, _ = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]}, delete=False
        )
        for name in ("rclone", "list", "narinfo fetch", "state", "plan"):
            self.assertRegex(out, rf"phase {name}: \d+\.\ds \(")

    def run_upstream_504(self, delete):
        """Real mark, walk and lookup: root b is on R2 and references c, which
        R2 does not have and whose only upstream answers 504."""
        self.assertEqual(nc.glob.glob(f"{nc.STORE_DIR}/{H['c']}-*"), [])
        r2, up = "https://r2.example", "https://up.example"
        known = {
            f"{r2}/{H['b']}.narinfo": narinfo_text("b", [base("c")]),
            f"{r2}/{H['c']}.narinfo": None,
        }

        def fetch_text(url):
            if url == f"{up}/{H['c']}.narinfo":
                raise nc.FetchError(f"{url}: HTTP Error 504: Gateway Time-out")
            if url not in known:
                raise AssertionError(f"unexpected fetch {url}")
            return known[url]

        return self.run_gc(
            [self.old_pair_listing()], [self.texts()], delete=delete,
            mark=REAL_MARK,
            extra_patches={
                "eval_selector": lambda selector, flake=".": {
                    "": f"/nix/store/{base('b')}"
                },
                "fetch_text": fetch_text,
            },
        )

    def test_upstream_504_in_a_dry_run_warns_and_completes(self):
        code, out, deletes = self.run_upstream_504(delete=False)
        self.assertEqual(code, 0)
        self.assertEqual(len(self.writes), 1)
        warnings = [ln for ln in out.splitlines() if ln.startswith("::warning::")]
        self.assertTrue(
            any(base("c") in ln and "live set" in ln for ln in warnings), warnings
        )
        self.assertNotIn("::error::", out)
        self.assertEqual(deletes, [])

    def test_upstream_504_aborts_a_deleting_run_after_the_state_write(self):
        code, out, deletes = self.run_upstream_504(delete=True)
        self.assertEqual(len(self.writes), 1)
        self.assertEqual(code, 1)
        errors = [ln for ln in out.splitlines() if ln.startswith("::error::gc aborted:")]
        self.assertTrue(any(base("c") in ln for ln in errors), errors)
        self.assertTrue(any("lookup failed on a cache" in ln for ln in errors), errors)
        self.assertNotIn("reference found on no cache", out)
        self.assertEqual(deletes, [])

    def test_plan_counters_print_on_an_over_limit_abort(self):
        _, out, _ = self.run_over_limit(delete=False)
        self.assertIn("plan: 1 narinfos kept as live, 0 evicted by budget", out)

    def test_live_count_is_printed(self):
        code, out, _ = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]}, delete=False
        )
        self.assertEqual(code, 0)
        self.assertIn("live: 1 R2 hashes", out)

    def test_absent_root_warns_in_a_dry_run(self):
        code, out, _ = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]}, delete=False,
            absent={base("c")},
        )
        self.assertEqual(code, 0)
        self.assertIn("::warning::root on no cache", out)
        self.assertIn(base("c"), out)

    def test_absent_root_aborts_a_deleting_run_after_the_state_write(self):
        code, out, deletes = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]},
            absent={base("c")},
        )
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: root on no cache", out)
        self.assertEqual(deletes, [])
        self.assertEqual(len(self.writes), 1)

    def test_every_abort_exits_one_with_error_and_listed_bytes(self):
        code, out, deletes = self.run_gc(
            [self.old_pair_listing()], [self.texts()], holes={H["c"]}, live={H["b"]}
        )
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: reference found on no cache", out)
        self.assertIn("40 bytes", out)
        self.assertEqual(deletes, [])

    def test_dry_run_writes_the_updated_state_and_deletes_nothing(self):
        listing = self.old_pair_listing() + [obj(nc.GC_STATE_KEY, 5)]
        code, out, deletes = self.run_gc(
            [listing], [self.texts()], live={H["b"]}, delete=False,
            state={H["a"]: NOW - DAY, "x" * 32: NOW - DAY},
        )
        self.assertEqual(code, 0)
        self.assertIn("dry run", out)
        self.assertEqual(deletes, [])
        self.assertEqual(len(self.writes), 1)
        written = self.writes[0]
        # a keeps its old stamp, b is stamped now, the hash gone from R2 is dropped.
        self.assertEqual(written[H["a"]], NOW - DAY)
        self.assertLess(abs(datetime.datetime.now(UTC) - written[H["b"]]),
                        datetime.timedelta(minutes=5))
        self.assertNotIn("x" * 32, written)

    def test_state_keeps_a_long_uploaded_path_that_stopped_being_live(self):
        code, _, deletes = self.run_gc(
            [self.old_pair_listing()],
            [self.texts()],
            live={H["b"]},
            state={H["a"]: datetime.datetime.now(UTC) - DAY},
        )
        self.assertEqual(code, 0)
        self.assertEqual([keys for keys in deletes if keys], [])

    def test_state_write_failure_aborts_before_any_delete(self):
        code, out, deletes = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]},
            write_error="rclone copyto gc-state.json failed: boom",
        )
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: rclone copyto gc-state.json failed", out)
        self.assertEqual(deletes, [])
        self.assertEqual(self.events, [])

    def test_state_is_written_before_the_first_delete(self):
        code, _, _ = self.run_gc(
            [self.old_pair_listing(), self.old_pair_listing()], [self.texts()],
            live={H["b"]},
        )
        self.assertEqual(code, 0)
        self.assertEqual(self.events[0], "write")
        self.assertIn("delete", self.events)

    def test_state_is_written_when_the_plan_aborts(self):
        code, _, _ = self.run_gc(
            [self.old_pair_listing()], [self.texts()], holes={H["c"]}, live={H["b"]}
        )
        self.assertEqual(code, 1)
        self.assertEqual(len(self.writes), 1)
        self.assertIn(H["b"], self.writes[0])

    def test_unreadable_state_aborts_before_any_delete(self):
        code, out, deletes = self.run_gc(
            [self.old_pair_listing()], [self.texts()], live={H["b"]},
            read_error="gc-state.json is unreadable (bad)",
        )
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: gc-state.json is unreadable", out)
        self.assertEqual((deletes, self.events), ([], []))

    def test_relist_with_unfetchable_listed_narinfo_stops_before_nars(self):
        new_listing = self.old_pair_listing() + [obj(f"{H['c']}.narinfo", age=0 * DAY)]
        code, out, deletes = self.run_gc(
            [self.old_pair_listing(), new_listing],
            [self.texts(), {}],
            live={H["b"]},
        )
        self.assertEqual(code, 1)
        self.assertIn("::error::gc aborted: listed narinfo", out)
        self.assertEqual(deletes, [[f"{H['a']}.narinfo"]])


class PublicKeyOfTest(unittest.TestCase):
    def test_returns_stripped_stdout_and_feeds_secret_on_stdin(self):
        seen = {}

        def run(cmd, **kwargs):
            seen["cmd"], seen["kwargs"] = cmd, kwargs
            return proc(0, "name:PUB\n")

        self.assertEqual(nc.public_key_of("name:SECRET", run=run), "name:PUB")
        self.assertEqual(seen["cmd"], ["nix", "key", "convert-secret-to-public"])
        self.assertEqual(seen["kwargs"]["input"], "name:SECRET")
        self.assertTrue(seen["kwargs"]["capture_output"])
        self.assertTrue(seen["kwargs"]["text"])
        self.assertNotIn("name:SECRET", " ".join(seen["cmd"]))

    def test_nonzero_exit_is_none(self):
        self.assertIsNone(nc.public_key_of("x", run=lambda cmd, **kw: proc(1, "junk")))


class UploadTest(unittest.TestCase):
    CREDS = types.MappingProxyType(
        {"R2_ACCESS_KEY_ID": "AKID-VALUE", "R2_SECRET_ACCESS_KEY": "SECRET-VALUE"}
    )

    def run_upload(self, results):
        calls = []
        queue = list(results)

        def fake_run(cmd, **kwargs):
            calls.append((cmd, kwargs))
            return proc(queue.pop(0))

        with tempfile.TemporaryDirectory() as stage_dir:
            os.mkdir(os.path.join(stage_dir, "nar"))
            with mock.patch.object(nc, "rclone_binary", lambda: "/fake/rclone"), \
                    mock.patch.object(nc.subprocess, "run", fake_run):
                try:
                    nc.upload(stage_dir, "bucket", "endpoint.example", self.CREDS)
                    error = None
                except RuntimeError as err:
                    error = err
        return calls, error, stage_dir

    def test_nars_then_narinfos_with_credentials_only_in_env(self):
        calls, error, stage_dir = self.run_upload([0, 0])
        self.assertIsNone(error)
        self.assertEqual(len(calls), 2)
        nar_cmd, narinfo_cmd = calls[0][0], calls[1][0]
        self.assertEqual(nar_cmd[:3], ["/fake/rclone", "copy", f"{stage_dir}/nar"])
        self.assertIn("r2:bucket/nar", nar_cmd)
        self.assertIn("*.narinfo", narinfo_cmd)
        self.assertIn("r2:bucket", narinfo_cmd)
        for cmd, kwargs in calls:
            joined = " ".join(cmd)
            self.assertNotIn("AKID-VALUE", joined)
            self.assertNotIn("SECRET-VALUE", joined)
            self.assertEqual(kwargs["env"]["RCLONE_CONFIG_R2_ACCESS_KEY_ID"], "AKID-VALUE")
            self.assertEqual(
                kwargs["env"]["RCLONE_CONFIG_R2_SECRET_ACCESS_KEY"], "SECRET-VALUE"
            )

    def test_failed_nar_copy_raises_before_narinfo_copy(self):
        calls, error, _ = self.run_upload([1, 0])
        self.assertIsInstance(error, RuntimeError)
        self.assertEqual(len(calls), 1)


class StageTest(unittest.TestCase):
    def run_stage(self, returncode):
        seen = {}

        def fake_run(cmd, **kwargs):
            url = next(a for a in cmd if a.startswith("file://"))
            key_file = re.search(r"secret-key=([^&]+)", url).group(1)
            seen["key_file"] = key_file
            seen["key_existed"] = os.path.exists(key_file)
            seen["stub_existed"] = os.path.exists(os.path.join(stage_dir, f"{H['c']}.narinfo"))
            return proc(returncode)

        with tempfile.TemporaryDirectory() as stage_dir:
            with mock.patch.object(nc.subprocess, "run", fake_run):
                try:
                    nc.stage(
                        ["/nix/store/x"], {H["c"]: narinfo_text("c")}, stage_dir, "KEY"
                    )
                    error = None
                except RuntimeError as err:
                    error = err
            leftovers = os.listdir(stage_dir)
        return seen, error, leftovers

    def test_stubs_and_key_file_removed_after_copy(self):
        seen, error, leftovers = self.run_stage(0)
        self.assertIsNone(error)
        self.assertTrue(seen["key_existed"] and seen["stub_existed"])
        self.assertFalse(os.path.exists(seen["key_file"]))
        self.assertEqual(leftovers, [])

    def test_stubs_and_key_file_removed_when_copy_fails(self):
        seen, error, leftovers = self.run_stage(1)
        self.assertIsInstance(error, RuntimeError)
        self.assertFalse(os.path.exists(seen["key_file"]))
        self.assertEqual(leftovers, [])


def repo_file(case, relative):
    """Text of a repo file the nix-cache check copies beside nix_cache.py
    (`src/`) or that lives in the checkout. Never looks further out than those
    two, so the sandboxed check cannot read the flake around it."""
    here = Path(nc.__file__).resolve().parent
    for candidate in (here / Path(relative).name, here / relative):
        if candidate.exists():
            return candidate.read_text()
    case.fail(f"{relative} not found beside nix_cache.py or in the checkout")


class RootsTest(unittest.TestCase):
    def build_yml(self):
        return repo_file(self, "../../.github/workflows/build.yml")

    def jobs_sections(self, workflow):
        """job name -> its section of build.yml (top-level keys under jobs:)."""
        _, _, jobs = workflow.partition("\njobs:\n")
        parts = re.split(r"^  ([A-Za-z0-9_-]+):\s*$", jobs, flags=re.MULTILINE)
        return dict(zip(parts[1::2], parts[2::2]))

    def test_every_root_selector_is_built_by_workflow_job(self):
        roots = json.loads((Path(nc.__file__).parent / "roots.json").read_text())
        sections = self.jobs_sections(self.build_yml())
        self.assertTrue(roots)
        for job, spec in roots.items():
            self.assertIn(job, sections)
            section = sections[job]
            built = set(re.findall(r"-f \.#(\S+)", section))
            self.assertEqual(built, set(spec["roots"]), job)
            self.assertIn(f"nix_cache.py push --job {job}", section)


class WorkflowWiringTest(unittest.TestCase):
    """The substituter assertion must be able to fail in front of the bot.

    The three Configure R2 substituter steps carry
    `continue-on-error: ${{ inputs.report }}`, so on exactly the bot runs a
    failed assertion does not fail the job; it reaches `decide` only if the
    step has an `id:` and that id is in the same job's
    `analyze --expected-steps`. Both halves are asserted here, per job."""

    def build_yml(self):
        return repo_file(self, "../../.github/workflows/build.yml")

    def jobs_sections(self, workflow):
        """job name -> its section of build.yml (same split as RootsTest)."""
        _, _, jobs = workflow.partition("\njobs:\n")
        parts = re.split(r"^  ([A-Za-z0-9_-]+):\s*$", jobs, flags=re.MULTILINE)
        return dict(zip(parts[1::2], parts[2::2]))

    def substituter_step(self, section):
        """The one Configure R2 substituter step of a job section: a step runs
        from its `- ` line to the next step (`- ` at the job's step indent), so
        the `id:` read here can only be this step's own."""
        steps = re.split(r"^      - ", section, flags=re.MULTILINE)[1:]
        found = [
            step
            for step in steps
            if re.match(r"name: Configure R2 substituter\s*$", step, flags=re.MULTILINE)
        ]
        self.assertEqual(len(found), 1, "expected one Configure R2 substituter step")
        return found[0]

    def test_substituter_assertion_reaches_the_analyzer(self):
        sections = self.jobs_sections(self.build_yml())
        jobs = {
            job: section
            for job, section in sections.items()
            if "nix_cache.py substituter" in section
        }
        self.assertTrue(jobs, "no job runs nix_cache.py substituter")

        problems = []
        for job, section in jobs.items():
            step = self.substituter_step(section)
            found = re.search(r"^        id: (\S+)\s*$", step, flags=re.MULTILINE)
            if found is None:
                problems.append(
                    f"{job}: the Configure R2 substituter step has no `id:` "
                    "(expected `id: substituter`)"
                )
            step_id = found.group(1) if found else "substituter"

            expected = re.findall(
                r'--expected-steps "([^"]*)"', section, flags=re.MULTILINE
            )
            self.assertEqual(len(expected), 1, f"{job}: expected one analyze step")
            if step_id not in expected[0].split():
                problems.append(
                    f"{job}: --expected-steps {expected[0]!r} is missing {step_id!r}"
                )

        self.assertEqual(problems, [], "\n".join(problems))


class CachesStateTest(unittest.TestCase):
    """lib/caches.nix's substituters and CI's sinks: every entry has exactly one
    sink, and the parser that reads the file cannot silently cover less.

    The check tree has python3 only (no nix binary, no store write), so the four
    list bodies are parsed as text. Bare identifiers (r2.url, r2.publicKey) are
    kept as text and resolved against the r2 attr beside them."""

    def caches_nix(self):
        return repo_file(self, "../../lib/caches.nix")

    def list_body(self, text, attr):
        """Entries of one list attribute as (is_quoted, token) pairs: quoted
        strings and bare identifiers (r2.url), comments stripped. Token-based,
        not line-based, so a shape change such as two entries on one line cannot
        hide one of them. The attribute must be exactly one list literal, so a
        shape like `trustedPublicKeys = commonKeys ++ [ r2.publicKey ];` fails
        here instead of yielding a fabricated subset."""
        # Comments go first: one of them holds a semicolon, which would
        # otherwise end the attribute body early.
        text = re.sub(r"#[^\n]*", "", text)
        found = re.search(
            rf"^\s*{attr} =\s*(.*?);", text, flags=re.MULTILINE | re.DOTALL
        )
        self.assertIsNotNone(found, f"{attr} is not defined in caches.nix")
        body = found.group(1).strip()
        literal = re.fullmatch(r"\[(.*)\]", body, flags=re.DOTALL)
        self.assertIsNotNone(
            literal, f"{attr} in caches.nix is not a single list literal: {body[:60]!r}"
        )
        self.assertEqual(
            re.sub(r'"[^"]*"|[\w.]+', "", literal.group(1)).strip(),
            "",
            f"{attr} in caches.nix holds text the parser cannot read",
        )
        return [
            (quoted != "", quoted or bare)
            for quoted, bare in re.findall(r'"([^"]*)"|([\w.]+)', literal.group(1))
        ]

    def r2_value(self, text, field):
        found = re.search(rf'^\s*{field} = "(.*?)";', text, flags=re.MULTILINE)
        self.assertIsNotNone(found, f"r2.{field} is not a string literal in caches.nix")
        return found.group(1)

    # The only bare identifiers a list may hold, and the r2 field each resolves
    # to. Any other token fails loudly: a shape change that introduces one must
    # not leave these tests comparing fabricated text.
    BARE_IDS: ClassVar[dict] = {"r2.url": "url", "r2.publicKey": "publicKey"}

    def resolve(self, text, entry):
        """The value of one (is_quoted, token) entry. A quoted string is its own
        value; a known bare identifier resolves to its r2 field."""
        is_quoted, token = entry
        if is_quoted:
            return token
        if token in self.BARE_IDS:
            return self.r2_value(text, self.BARE_IDS[token])
        self.fail(
            f"caches.nix has the bare identifier {token!r}, which is neither a "
            f"quoted string nor one of {sorted(self.BARE_IDS)}; the parser "
            "cannot tell what value it stands for"
        )

    def cachix_pull_names(self, workflow):
        found = re.search(r"^  CACHIX_PULL_NAMES: (\S+)\s*$", workflow, flags=re.MULTILINE)
        self.assertIsNotNone(found, "CACHIX_PULL_NAMES is not in build.yml's env")
        return found.group(1).split(",")

    def cachix_action_names(self, workflow):
        """`with.name:` of every cachix-action step. A step runs from its `uses:`
        line to the next step, so the substituter step's own `- name:` value can
        never be read as this one."""
        steps = re.findall(
            r"^\s*- uses: cachix/cachix-action@\S+.*?(?=^\s*- |\Z)",
            workflow,
            flags=re.MULTILINE | re.DOTALL,
        )
        self.assertTrue(steps, "no cachix-action step in build.yml")
        names = []
        for step in steps:
            found = re.search(r"^[ \t]+name: (\S+)\s*$", step, flags=re.MULTILINE)
            self.assertIsNotNone(found, f"cachix-action step without with.name: {step!r}")
            names.append(found.group(1))
        return names

    def substituter_steps(self, workflow):
        return re.findall(
            r"^\s*- name: Configure R2 substituter\s*$", workflow, flags=re.MULTILINE
        )

    def test_key_lists_are_what_load_caches_returns(self):
        text = self.caches_nix()
        keys = [
            self.resolve(text, entry)
            for entry in self.list_body(text, "trustedPublicKeys")
            + self.list_body(text, "extraTrustedPublicKeys")
        ]
        self.assertTrue(keys)
        # The mock returns the parse verbatim: --apply does not run here, so this
        # compares load_caches's unpacking (r2, the keys it takes from
        # data["keys"], upstreams with the R2 URL dropped) against the parse.
        # The --apply union itself is asserted in LoadCachesTest.
        data = {
            "r2": {
                "url": self.r2_value(text, "url"),
                "publicKey": self.r2_value(text, "publicKey"),
            },
            "substituters": [
                self.resolve(text, entry)
                for entry in self.list_body(text, "substituters")
            ],
            "extraSubstituters": [
                self.resolve(text, entry)
                for entry in self.list_body(text, "extraSubstituters")
            ],
            "keys": keys,
        }
        with mock.patch.object(nc, "run_json", lambda cmd: data):
            caches = nc.load_caches("/repo")
        self.assertEqual(caches.keys, keys)
        self.assertEqual(caches.r2_url, data["r2"]["url"])
        self.assertEqual(caches.public_key, data["r2"]["publicKey"])
        self.assertEqual(
            caches.upstreams,
            [
                s
                for s in data["substituters"] + data["extraSubstituters"]
                if s != data["r2"]["url"]
            ],
        )

    def test_every_substituter_has_exactly_one_sink(self):
        text = self.caches_nix()
        workflow = repo_file(self, "../../.github/workflows/build.yml")
        r2_url = self.r2_value(text, "url")
        entries = [
            self.resolve(text, entry)
            for entry in self.list_body(text, "substituters")
            + self.list_body(text, "extraSubstituters")
        ]
        self.assertTrue(entries)
        self.assertEqual(len(entries), len(set(entries)))

        pull_names = self.cachix_pull_names(workflow)
        action_names = self.cachix_action_names(workflow)
        self.assertEqual(len(set(action_names)), 1, "cachix-action steps disagree")
        action_name = action_names[0]
        # load_caches resolves the bare r2.url identifier to its value and drops
        # that URL, so only the URL entries reach the emitter.
        upstreams = nc.upstream_substituters(
            [entry for entry in entries if entry != r2_url], r2_url
        )

        # The steps the R2 sink belongs to exist, and the emitter is the one
        # path that adds the rest (build.yml's NIX_CONFIG step).
        steps = self.substituter_steps(workflow)
        self.assertTrue(steps)
        self.assertEqual(workflow.count("nix_cache.py substituter"), len(steps))

        def host_of(entry):
            # Guarded, so a non-URL entry is a reported failure, never an
            # IndexError from a bare split.
            self.assertIn("://", entry, f"{entry!r} is not a URL substituter")
            return entry.split("://", 1)[1].rstrip("/")

        for entry in entries:
            host = host_of(entry)
            label = host.removesuffix(".cachix.org")
            sinks = []
            if entry == r2_url:
                sinks.append("substituter step")
            if entry in upstreams:
                sinks.append("extend_nix_config")
            if host.endswith(".cachix.org"):
                if label in pull_names:
                    sinks.append("CACHIX_PULL_NAMES")
                if label == action_name:
                    sinks.append("cachix-action name")
            self.assertEqual(len(sinks), 1, f"{entry!r} has sinks {sinks}")

        # The sinks are complete: no cachix URL in the emitter's list, and the
        # emitter's list is exactly the entries R2 and Cachix do not own.
        self.assertEqual(
            upstreams,
            [
                entry
                for entry in entries
                if entry != r2_url and not host_of(entry).endswith(".cachix.org")
            ],
        )
        self.assertEqual(len(pull_names), len(set(pull_names)))
        self.assertNotIn(action_name, pull_names)


if __name__ == "__main__":
    unittest.main()
