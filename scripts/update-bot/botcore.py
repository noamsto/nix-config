"""Pure decision logic of the flake-update bot: input sets, log parsing,
leaf classification, pin decisions and PR/issue rendering. No IO."""

import copy
import datetime
import fnmatch
import json
import re
from collections.abc import Callable, Iterable
from typing import TypedDict

ALWAYS_EXCLUDED = ("nixpkgs-fallback", "nixpkgs-bambu")

# `fullmatch` throughout: these guard untrusted payload/config text against
# workflow-command injection, so a trailing newline or a partial match is fatal.
UPSTREAM_RE = re.compile(r"noamsto/[A-Za-z0-9_-][A-Za-z0-9._-]*")
INPUT_NAME_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_-]*")
REV40_RE = re.compile(r"[0-9a-f]{40}")


class ConfigError(ValueError):
    """A trusted config file (.github/upstreams.json, consumers.json) is malformed."""


def parse_upstreams(doc: object) -> dict[str, str]:
    """Validate a `.github/upstreams.json` document: source repo -> root input."""
    if not isinstance(doc, dict):
        raise ConfigError("upstreams must be a JSON object")
    out = {}
    for key, value in doc.items():
        if not isinstance(key, str) or not UPSTREAM_RE.fullmatch(key):
            raise ConfigError(f"bad upstream source {json.dumps(str(key)[:80])}")
        if not isinstance(value, str) or not INPUT_NAME_RE.fullmatch(value):
            raise ConfigError(f"bad upstream input {json.dumps(str(value)[:80])} for {json.dumps(key[:80])}")
        out[key] = value
    return out


CACHE_URL_RE = re.compile(r"https://[A-Za-z0-9.-]+")


def parse_cache_gate(doc: object, inputs: Iterable[str]) -> dict[str, str]:
    """Validate a `.github/cache-gate.json` document: upstream input -> cache URL."""
    if not isinstance(doc, dict):
        raise ConfigError("cache-gate must be a JSON object")
    known = set(inputs)
    out = {}
    for key, value in doc.items():
        if key not in known:
            raise ConfigError(f"cache-gate input {json.dumps(str(key)[:80])} is not in upstreams.json")
        if not isinstance(value, str) or not CACHE_URL_RE.fullmatch(value):
            raise ConfigError(f"bad cache {json.dumps(str(value)[:80])} for {json.dumps(key[:80])}")
        out[key] = value
    return out


def parse_consumers(doc: object) -> list[str]:
    """Validate a `.github/consumers.json` document: unique upstream repos."""
    if not isinstance(doc, list):
        raise ConfigError("consumers must be a JSON array")
    out = []
    for entry in doc:
        if not isinstance(entry, str) or not UPSTREAM_RE.fullmatch(entry):
            raise ConfigError(f"bad consumer {json.dumps(str(entry)[:80])}")
        if entry in out:
            raise ConfigError(f"duplicate consumer {json.dumps(entry[:80])}")
        out.append(entry)
    return out


def merge_consumers(file_doc: object, secret: str) -> list[str]:
    """Recipients from `.github/consumers.json` plus the CASCADE_CONSUMERS secret.

    The secret is a JSON array of noamsto/<repo>. An entry already in the file
    is dropped (the file's come first); a duplicate within the secret is an
    error. An empty or whitespace secret adds nothing. A malformed secret is reported by entry index only,
    so no secret content can reach a public log.
    """
    out = parse_consumers(file_doc)
    if not secret.strip():
        return out
    try:
        doc = json.loads(secret)
    except json.JSONDecodeError:
        raise ConfigError("CASCADE_CONSUMERS is not valid JSON") from None
    if not isinstance(doc, list):
        raise ConfigError("CASCADE_CONSUMERS must be a JSON array")
    entries: list[str] = []
    for i, entry in enumerate(doc):
        if not isinstance(entry, str) or not UPSTREAM_RE.fullmatch(entry):
            raise ConfigError(
                f"CASCADE_CONSUMERS entry #{i} is not a noamsto/<repo> string"
            )
        if entry in entries:
            raise ConfigError(f"CASCADE_CONSUMERS entry #{i} is a duplicate")
        entries.append(entry)
    return out + [entry for entry in entries if entry not in out]


# Library, toolkit, kernel and toolchain families: pinning one of these to an
# older nixpkgs would mix ABIs, so they are never treated as leaves.
DENYLIST = (
    "lib*",
    "linux*",
    "kernel*",
    "firmware*",
    "python*",
    "perl*",
    "ruby*",
    "lua*",
    "php*",
    "nodejs*",
    "ghc*",
    "go",
    "go_*",
    "rustc*",
    "cargo*",
    "jdk*",
    "openjdk*",
    "qt*",
    "kde*",
    "gst*",
    "gstreamer*",
    "glib*",
    "gtk*",
    "openssl*",
    "glibc*",
    "gcc*",
    "clang*",
    "llvm*",
    "stdenv*",
    "mesa*",
    "systemd*",
    "cuda*",
    "rocm*",
    "ffmpeg*",
    "pipewire*",
    "wayland*",
    "xorg*",
    "nss*",
    "nspr*",
    "icu*",
    "boost*",
    "zlib*",
    "electron*",
    "dbus*",
    "polkit*",
)

STALE_DAYS = 14
STALE_FLAG = "⚠ missing security fixes"
EXCERPT_LINES = 30

_ANSI = re.compile(r"\x1b\[[0-9;]*m")
# nix-fast-build prefixes every nix line with "<attr>> ". The attr is empty
# for a single-target build (-f .#<attr> with one attr), leaving a bare "> ".
# The pattern is anchored at line start (no re.MULTILINE), so it matches at
# most once: only the outermost "<attr>> " is stripped, and an echoed inner
# "> " or "pkg> " survives and cannot match ^error:.
_ATTR_PREFIX = re.compile(r"^[^\s>]*> ")
_DRV = r"'(/nix/store/[^']+\.drv)'"
_CANNOT_BUILD = re.compile(r"^error: Cannot build " + _DRV)
_HASH_MISMATCH = re.compile(r"^error: hash mismatch in fixed-output derivation " + _DRV)
_LEGACY_BUILDER = re.compile(r"^error: builder for " + _DRV + r" failed")
_LEGACY_DEPS = re.compile(r"^error: \d+ dependencies of derivation " + _DRV + r" failed")
_STORE_HASH = re.compile(r"^[0-9a-z]{32}-")
_DEPS_FAILED = re.compile(r"\b\d+ dependenc(?:y|ies) failed")
_BACKTICKS = re.compile(r"`+")

PINNED_STILL_FAILING = (
    "pinned-still-failing (the pin did not take effect — e.g. a later overlay in"
    " lib/overlays.nix defines this attr — or the fallback build fails too)"
)


def _root_inputs(lock: dict) -> dict:
    return lock["nodes"]["root"].get("inputs", {})


def _root_node(lock: dict, name: str) -> dict | None:
    ref = _root_inputs(lock).get(name)
    # A list is a `follows` path, not an independently locked node.
    if not isinstance(ref, str):
        return None
    return lock["nodes"].get(ref)


def input_sets(lock: dict, frozen: list[str]) -> tuple[list[str], list[str]]:
    skip = set(ALWAYS_EXCLUDED) | set(frozen)
    nixpkgs_side, inputs_side = [], []
    for name in sorted(_root_inputs(lock)):
        node = _root_node(lock, name)
        if name in skip or node is None:
            continue
        orig = node.get("original", {})
        is_nixpkgs = (
            orig.get("type") == "github"
            and orig.get("owner", "").lower() == "nixos"
            and orig.get("repo") == "nixpkgs"
            and "ref" in orig
            and "rev" not in orig
        )
        (nixpkgs_side if is_nixpkgs else inputs_side).append(name)
    return nixpkgs_side, inputs_side


def select_run(
    *, event: str, source: str, rev: str, upstreams: dict[str, str], lock: dict, frozen: list[str]
) -> dict:
    """Pick the run mode from the trigger and validate a narrow request.

    Schedule and a source-less workflow_dispatch are the full nightly; a
    repository_dispatch (or a dispatch carrying `source`) is a narrow request
    for one allowlisted input. Any `why` that quotes payload text is
    json.dumps-ed so a crafted value cannot inject a workflow command.
    """
    if event == "schedule" or (event == "workflow_dispatch" and source == ""):
        return {"mode": "full"}
    if event not in ("repository_dispatch", "workflow_dispatch"):
        return {"mode": "skip", "why": f"unsupported event {json.dumps(str(event)[:80])}"}
    if not REV40_RE.fullmatch(rev):
        return {"mode": "skip", "why": f"malformed rev {json.dumps(str(rev)[:80])}"}
    if source not in upstreams:
        return {
            "mode": "skip",
            "why": f"source {json.dumps(source[:80])} is not in .github/upstreams.json",
        }
    name = upstreams[source]
    if _root_node(lock, name) is None:
        return {
            "mode": "skip",
            "why": f"input {json.dumps(name[:80])} is not a locked root input",
        }
    if name in ALWAYS_EXCLUDED or name in frozen:
        return {
            "mode": "skip",
            "why": f"input {json.dumps(name[:80])} is excluded or frozen",
        }
    if name in input_sets(lock, [])[0]:
        return {
            "mode": "skip",
            "why": f"input {json.dumps(name[:80])} is on the nixpkgs side",
        }
    return {"mode": "narrow", "input": name, "source": source, "rev": rev}


def locked_rev(lock: dict, name: str) -> str | None:
    node = _root_node(lock, name)
    return node.get("locked", {}).get("rev") if node else None


GREEN_CONCLUSIONS = ("success", "skipped", "neutral")
MAX_PROBES = 4
# Systems an upstream cache must serve before a cache-gated input moves.
# CI no longer builds aarch64-darwin, so the gate probes Linux only.
CACHE_SYSTEMS = ("x86_64-linux",)


class Target(TypedDict):
    """Where an app input moves: gated False updates it plainly to its newest;
    gated with rev None holds the lock; gated with a rev overrides it there."""

    gated: bool
    rev: str | None
    newest: str | None
    why: str


def ci_green(runs: list[dict]) -> set[str]:
    """Shas whose push runs all completed green, with at least one success.

    Strict across every push workflow: an in-flight or red sibling run holds
    the commit, because only a finished run proves its cache push happened.
    """
    by_sha: dict[str, list[dict]] = {}
    for run in runs:
        by_sha.setdefault(run["head_sha"], []).append(run)
    return {
        sha
        for sha, rs in by_sha.items()
        if all(r["status"] == "completed" and r["conclusion"] in GREEN_CONCLUSIONS for r in rs)
        and any(r["conclusion"] == "success" for r in rs)
    }


def pick_rev(
    *,
    commits: list[str],
    locked: str | None,
    runs: list[dict],
    total_runs: int,
    probe: Callable[[str], bool] | None,
) -> Target:
    """Choose the rev an app input moves to.

    `commits` is the upstream branch, newest first; `runs` its newest push
    runs, `total_runs` how many exist. The walk stops at `locked`; a lock
    missing from the page (older, or dropped by a force-push) leaves the whole
    page as candidates. An upstream with no push CI at all is ungated (`gated` False: a plain
    update to its newest). Otherwise the newest CI-green candidate that also
    passes `probe` (when the input is cache-gated) wins; `rev` None is a hold.
    """
    newest = commits[0] if commits else None
    if total_runs == 0:
        return Target(gated=False, rev=None, newest=newest, why="no push CI upstream; moves to its newest")
    if newest == locked:
        return Target(gated=True, rev=None, newest=newest, why="already at its newest upstream")
    green = ci_green(runs)
    if runs and total_runs > len(runs):
        # The page may cut the oldest commit's runs; a red sibling could be on the next page.
        green.discard(runs[-1]["head_sha"])
    probes = 0
    for sha in commits:
        if sha == locked:
            break
        if sha not in green:
            continue
        if probe is None:
            return Target(gated=True, rev=sha, newest=newest, why="newest CI-green commit")
        if probes == MAX_PROBES:
            break
        probes += 1
        if probe(sha):
            return Target(gated=True, rev=sha, newest=newest, why="newest CI-green commit cached for every system")
    what = "CI-green commit cached for every system" if probe else "CI-green commit"
    limit = f" among the newest {MAX_PROBES} CI-green ones" if probe and probes == MAX_PROBES else ""
    return Target(gated=True, rev=None, newest=newest, why=f"no {what} newer than the lock{limit}; lock kept")


def plan_update(names: list[str], targets: dict[str, Target]) -> tuple[list[str], list[tuple[str, str]]]:
    """Split names into a `nix flake update` list and (input, rev) overrides.

    Held inputs are dropped, so the lock keeps them; names without a target
    (third-party inputs, ungated app inputs) update to their newest as before.
    """
    update, overrides = [], []
    for name in names:
        target = targets.get(name)
        if target and target["gated"]:
            if target["rev"] is None:
                continue
            overrides.append((name, target["rev"]))
        update.append(name)
    return update, overrides


def drop_auto_pins(pins_doc: dict) -> dict:
    doc = copy.deepcopy(pins_doc)
    doc["pins"] = [p for p in doc.get("pins", []) if p.get("mode") != "auto"]
    return doc


def dump_pins(pins_doc: dict) -> str:
    return json.dumps(pins_doc, indent=2) + "\n"


def failed_steps(steps: object, expected: list[str]) -> list[str]:
    """Fail closed: an expected step that is missing or did not succeed
    (failure, skipped after a setup failure, cancelled on timeout) failed."""
    if not isinstance(steps, dict):
        steps = {}
    return [
        s
        for s in expected
        if not isinstance(steps.get(s), dict) or steps[s].get("outcome") != "success"
    ]


def step_failure_why(step: str, outcome) -> str:
    if outcome is None:
        return f"step {step} has no recorded outcome (it never ran)"
    verb = {
        "failure": "failed",
        "skipped": "was skipped",
        "cancelled": "was cancelled",
    }.get(outcome, f"ended {outcome}")
    return f"step {step} {verb} without a failed derivation (eval, setup or structural error)"


def _clean(line: str) -> str:
    return _ATTR_PREFIX.sub("", _ANSI.sub("", line), count=1).rstrip()


def parse_log(text: str) -> dict:
    """Parse failures out of text. Only feed it Nix-authored text: builder
    output can print lines that look exactly like Nix's own error blocks."""
    # Only "\n" ends a line: splitlines() also breaks on \x0b, \x0c, \x1c-\x1e,
    # \x85 and U+2028/9, which builder output can contain to forge an
    # unindented error line.
    lines = [_clean(line.removesuffix("\r")) for line in text.split("\n")]
    roots, dep_failed, seen = [], [], set()

    def block(i: int) -> list[str]:
        # The error's detail lines are indented; the next unindented line ends it.
        out = []
        for line in lines[i + 1 :]:
            if line and not line[0].isspace():
                break
            out.append(line)
        return out

    def add_root(drv: str, kind: str, i: int) -> None:
        if drv not in seen:
            seen.add(drv)
            excerpt = [lines[i], *block(i)][:EXCERPT_LINES]
            roots.append({"drv": drv, "kind": kind, "excerpt": "\n".join(excerpt)})

    def add_dep(drv: str) -> None:
        if drv not in dep_failed:
            dep_failed.append(drv)

    for i, line in enumerate(lines):
        if m := _CANNOT_BUILD.match(line):
            reason = next(
                (b.strip() for b in block(i) if b.strip().startswith("Reason:")), ""
            )
            if "builder failed" in reason:
                add_root(m[1], "builder", i)
            elif _DEPS_FAILED.search(reason):
                add_dep(m[1])
        elif m := _HASH_MISMATCH.match(line):
            add_root(m[1], "hash", i)
        elif m := _LEGACY_BUILDER.match(line):
            add_root(m[1], "builder", i)
        elif m := _LEGACY_DEPS.match(line):
            add_dep(m[1])
    return {"roots": roots, "depFailed": dep_failed}


def parse_internal_json(lines: Iterable[str]) -> dict:
    """Failures from a `--log-format internal-json` stream (`@nix {...}` lines).

    Only level-0 `msg` records are candidates: builder output arrives as `result`
    type 101 and is echoed inside a Nix error indented, so it never starts a
    message line. A builder can still print an `@nix` msg record that Nix
    re-emits, so a root also needs a Nix-authored `start` type 105 for its drv
    (Nix drops builder-printed ones). The last record per drv wins: Nix reports
    a failure after the builder exits."""
    started: set[str] = set()
    msgs: list[str] = []
    for line in lines:
        if not line.startswith("@nix "):
            continue
        try:
            rec = json.loads(line[5:])
        except ValueError:
            continue
        if not isinstance(rec, dict):
            continue
        if rec.get("action") == "start" and rec.get("type") == 105:
            fields = rec.get("fields")
            if isinstance(fields, list) and fields and isinstance(fields[0], str):
                started.add(fields[0])
        elif (
            rec.get("action") == "msg"
            and rec.get("level") == 0
            and isinstance(rec.get("msg"), str)
        ):
            msgs.append(rec["msg"])

    roots, dep_failed, seen = [], [], set()
    for msg in reversed(msgs):
        parsed = parse_log(msg)
        for root in reversed(parsed["roots"]):
            if root["drv"] not in seen and root["drv"] in started:
                roots.append(root)
            seen.add(root["drv"])
        for drv in reversed(parsed["depFailed"]):
            if drv not in dep_failed:
                dep_failed.append(drv)
    return {"roots": roots[::-1], "depFailed": dep_failed[::-1]}


def _basename(path: str) -> str:
    return path.rsplit("/", 1)[-1]


def drv_candidate(drv: str) -> str:
    name = _STORE_HASH.sub("", _basename(drv)).removesuffix(".drv")
    # Nix parseDrvName: the name ends at the first "-" not followed by a letter.
    for i, ch in enumerate(name[:-1]):
        if ch == "-" and not name[i + 1].isalpha():
            return name[:i]
    return name


def _path_list(value) -> list[str]:
    if isinstance(value, str):
        value = value.split()
    return [_basename(p) for p in value or [] if p]


def normalize_drvs(doc: dict) -> dict[str, dict]:
    # v4 wraps the drvs in "derivations"; legacy is the bare path-keyed map.
    drvs = doc.get("derivations", doc)
    out = {}
    for key, d in drvs.items():
        env = d.get("env", {})
        attrs = d.get("structuredAttrs")
        if attrs is None and "__json" in env:
            attrs = json.loads(env["__json"])
        src = attrs if attrs is not None else env
        input_drvs = d["inputs"]["drvs"] if "inputs" in d else d.get("inputDrvs", {})
        out[_basename(key)] = {
            "name": d["name"],
            "outputs": {
                o: _basename(v["path"])
                for o, v in d.get("outputs", {}).items()
                if v.get("path")
            },
            "inputDrvs": [_basename(k) for k in input_drvs],
            "buildInputs": _path_list(src.get("buildInputs")),
            "propagatedBuildInputs": _path_list(src.get("propagatedBuildInputs")),
        }
    return out


def classify_leaf(attr: str, drv: dict, referrers: list[dict]) -> tuple[bool, str]:
    if "." in attr:
        return False, "nested attr"
    for pattern in DENYLIST:
        if fnmatch.fnmatchcase(attr, pattern):
            return False, f"denylisted: {pattern}"
    for output in ("dev", "lib", "static"):
        if output in drv["outputs"]:
            return False, f"has {output} output"
    outs = set(drv["outputs"].values())
    for ref in referrers:
        if outs & set(ref["buildInputs"] + ref["propagatedBuildInputs"]):
            return False, f"linked into {ref['name']}"
    return True, "leaf"


def _block_reason(f: dict, pinned: set[str]) -> str:
    if f["attr"] is None:
        return "unmapped"
    if f["attr"] in pinned:
        return "pinned-still-failing"
    if f["notCausedByUpdate"] is None:
        return "base comparison unavailable"
    if f["notCausedByUpdate"]:
        return "not caused by the update"
    if f["missingInFallback"]:
        return "missing from nixpkgs-fallback"
    if not f["leaf"]:
        return f"not a leaf ({f['why']})"
    return ""


def decide(
    *,
    attempt: str,
    round_: int,
    max_rounds: int,
    reports: list[dict],
    expected_jobs: list[str],
    base_pins: dict,
    cur_pins: dict,
    nixpkgs_rev: str,
    nixpkgs_moved: bool,
    today: str,
    run_url: str,
) -> dict:
    pinned = {p["attr"] for p in cur_pins.get("pins", [])}
    failures = []
    for r in reports:
        for f in r["failures"]:
            f = {**f, "system": r["system"], "job": r["job"]}
            f["block"] = _block_reason(f, pinned)
            if f["block"] == "pinned-still-failing":
                f["why"] = PINNED_STILL_FAILING
            failures.append(f)

    def result(action: str, why: str, pins: dict = cur_pins) -> dict:
        return {"action": action, "pins": pins, "failures": failures, "why": why}

    jobs = {r["job"] for r in reports}
    missing = [j for j in expected_jobs if j not in jobs]
    if missing:
        return result("block", f"missing report: {', '.join(missing)}")
    if all(r["ok"] for r in reports):
        return result("land", "all builds passed")
    if attempt not in ("combined", "nixpkgs"):
        return result("block", f"the {attempt} attempt never repins")
    if failures and not nixpkgs_moved:
        return result(
            "block", "nixpkgs unchanged; the failure comes from a non-nixpkgs input"
        )
    if round_ >= max_rounds:
        return result("block", f"round cap reached ({round_}/{max_rounds})")
    if not failures:
        return result("block", "a build failed without a reported failure")
    blocking = [f for f in failures if f["block"]]
    if blocking:
        why = "; ".join(f"{f['attr'] or f['drv']}: {f['block']}" for f in blocking)
        return result("block", why)

    base_since = {p["attr"]: p.get("since") for p in base_pins.get("pins", [])}
    pins = copy.deepcopy(cur_pins)
    added = []
    for f in failures:
        if f["attr"] in added:
            continue
        added.append(f["attr"])
        pins.setdefault("pins", []).append(
            {
                "attr": f["attr"],
                "mode": "auto",
                "reason": f"failed on {f['system']} ({attempt} round {round_})"
                + (f": {run_url}" if run_url else ""),
                "since": base_since.get(f["attr"]) or today,
                "failedAt": nixpkgs_rev,
            }
        )
    return result("repin", f"pin {', '.join(added)}", pins)


def finalize(results: dict[str, str]) -> dict:
    order = ("combined", "nixpkgs", "inputs")
    land = next((a for a in order if results.get(a) == "land"), "")
    return {
        "land": land,
        "blocked": results.get("combined") != "land",
        "sides": [a for a in order if results.get(a) == "block"],
        "interaction": results.get("combined") == "block"
        and results.get("nixpkgs") == "land"
        and results.get("inputs") == "land",
    }


def finalize_narrow(result: str) -> dict:
    """finalize for a narrow run, which never reports to the update-blocked issue."""
    return {
        "land": "narrow" if result == "land" else "",
        "blocked": False,
        "sides": ["narrow"] if result == "block" else [],
        "interaction": False,
    }


def main_moved(run_sha: str, main_sha: str, rerun: bool) -> dict:
    """Publish only onto the commit this run built against.

    A moved main skips publishing and, unless this run is itself a re-run,
    starts one fresh run; a re-run that finds main moved again starts nothing,
    so a busy main cannot chain runs.
    """
    moved = run_sha != main_sha
    return {"moved": moved, "dispatch": moved and not rerun}


def fallback_advance(pins_doc: dict, base_lock: dict, new_lock: dict) -> str | None:
    new = locked_rev(new_lock, "nixpkgs")
    if (
        new
        and new != locked_rev(base_lock, "nixpkgs")
        and not pins_doc.get("pins")
        and locked_rev(new_lock, "nixpkgs-fallback") != new
    ):
        return new
    return None


def _short(node: dict | None) -> str:
    locked = (node or {}).get("locked", {})
    if "rev" in locked:
        return locked["rev"][:7]
    return locked.get("narHash", "").split("-", 1)[-1][:7]


def input_bumps(base_lock: dict, new_lock: dict) -> list[tuple[str, str, str]]:
    bumps = []
    for name in sorted(_root_inputs(new_lock)):
        node = _root_node(new_lock, name)
        if node is None:
            continue
        old, new = _short(_root_node(base_lock, name)), _short(node)
        if old != new:
            bumps.append((name, old, new))
    return bumps


def _age_days(since: str, today: str) -> int:
    return (datetime.date.fromisoformat(today) - datetime.date.fromisoformat(since)).days


def _pin_line(p: dict, today: str, flag: bool) -> str:
    line = f"- `{p['attr']}` ({p['mode']})"
    if p.get("since"):
        age = _age_days(p["since"], today)
        line += f", since {p['since']} ({age} days)"
        if flag and age > STALE_DAYS:
            line += f" {STALE_FLAG}"
    if p.get("reason"):
        line += f": {p['reason']}"
    return line


def render_pr_body(
    *,
    attempt: str,
    base_lock: dict,
    new_lock: dict,
    base_pins: dict,
    new_pins: dict,
    fallback_rev: str,
    fallback_age_days: int,
    advanced: bool,
    today: str,
    run_url: str,
    trigger: tuple[str, str] | None = None,
) -> str:
    heading = "## On-demand flake update" if trigger else "## Nightly flake update"
    out = [heading, "", f"Landed attempt: **{attempt}**"]
    if trigger:
        out.append(f"Triggered by `{trigger[0]}` at `{trigger[1][:12]}`")
    if run_url:
        out.append(f"Run: {run_url}")

    out += ["", "### Input bumps", ""]
    bumps = input_bumps(base_lock, new_lock)
    if bumps:
        out += ["| Input | Old | New |", "| --- | --- | --- |"]
        out += [f"| `{n}` | `{o or '-'}` | `{w}` |" for n, o, w in bumps]
    else:
        out.append("No root input changed.")

    base = {p["attr"]: p for p in base_pins.get("pins", [])}
    new = {p["attr"]: p for p in new_pins.get("pins", [])}
    sections = (
        ("Added", [new[a] for a in new if a not in base], True),
        ("Removed", [base[a] for a in base if a not in new], False),
        ("Kept", [new[a] for a in new if a in base], True),
    )
    out += ["", "### Pins"]
    if not base and not new:
        out += ["", "No pins."]
    for title, pins, flag in sections:
        if pins:
            out += ["", f"{title}:", *(_pin_line(p, today, flag) for p in pins)]

    held = bool(new_pins.get("pins"))
    fallback = f"`nixpkgs-fallback`: `{fallback_rev[:7]}`, {fallback_age_days} days old"
    if not advanced and fallback_age_days > STALE_DAYS:
        fallback += f" {STALE_FLAG}" + (" (held back by live pins)" if held else "")
    out += [
        "",
        "### nixpkgs-fallback",
        "",
        fallback,
        f"Advanced: {'yes' if advanced else 'no'}",
        "",
        (
            "The fallback advances to the landed `nixpkgs` rev only when this update"
            " moved `nixpkgs` and no pin of any mode is live (a hold also points at"
            " the fallback)."
        ),
    ]
    return "\n".join(out).rstrip() + "\n"


def _fenced(text: str) -> list[str]:
    longest = max((len(m) for m in _BACKTICKS.findall(text)), default=0)
    fence = "`" * max(3, longest + 1)
    return [fence, text, fence]


def render_issue_body(
    *,
    final: dict,
    reports_by_attempt: dict[str, list[dict]],
    run_url: str,
    today: str | None = None,
) -> str:
    today = today or datetime.datetime.now(datetime.UTC).date().isoformat()
    out = ["## Nightly flake update blocked", ""]
    if run_url:
        out.append(f"Run: {run_url}")
    if final.get("interaction"):
        out.append(
            "Failed: a×b interaction (each half built alone, the combined tree did"
            " not; only the nixpkgs half landed)."
        )
    else:
        out.append(f"Failed: {', '.join(final.get('sides', [])) or 'none'}")
    if final.get("land"):
        out.append(f"Landed instead: **{final['land']}**")

    for attempt in ("combined", "nixpkgs", "inputs"):
        failures = [
            {**f, "system": r["system"], "job": r["job"]}
            for r in reports_by_attempt.get(attempt, [])
            for f in r["failures"]
        ]
        if not failures:
            continue
        out += ["", f"### {attempt}"]
        holds = []
        for f in failures:
            attr = f["attr"]
            out += [
                "",
                f"#### `{attr or f['drv']}` on {f['system']} (job {f['job']})",
                "",
                f"- drv: `{f['drv']}`",
                f"- mapped: {'yes' if attr else 'no'}",
                f"- leaf: {'yes' if f['leaf'] else 'no'}",
                f"- why: {f['why']}",
            ]
            if f.get("logExcerpt"):
                out += ["", *_fenced(f["logExcerpt"])]
            if attr and attempt != "inputs":
                hold = {"attr": attr, "mode": "hold", "reason": f["why"], "since": today}
                if (line := json.dumps(hold, ensure_ascii=False)) not in holds:
                    holds.append(line)
        out.append("")
        if attempt == "inputs":
            out.append(
                'To freeze the offending input, add it to `pins.json`: `"frozenInputs": [..., "<input>"]`'
            )
        elif holds:
            out += ["To hold these packages, add to `pins.json` `pins`:", ""]
            out += [f"`{line}`" for line in holds]
    return "\n".join(out).rstrip() + "\n"
