#!/usr/bin/env python3
"""CLI + IO of the flake-update bot. All decisions live in botcore."""

import argparse
import datetime
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
from collections.abc import Iterator

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import botcore

NIX = ["nix", "--extra-experimental-features", "nix-command flakes"]
CAND_RE = re.compile(r"^[A-Za-z0-9_+-][A-Za-z0-9._+-]*$")
FALLBACK_LINE = re.compile(
    r'(nixpkgs-fallback\.url = "github:nixos/nixpkgs/)[0-9a-f]{40}(";)'
)
STORE_PATH_RE = re.compile(r"/nix/store/[0-9a-z]{32}-[^/\s]+")
REPORT_DIR = re.compile(r"^report-(combined|nixpkgs|inputs)-(\d+)-")


def set_output(key: str, value: str) -> None:
    line = f"{key}={value}"
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as fh:
            fh.write(line + "\n")
    else:
        print(line)


def today() -> str:
    return datetime.datetime.now(datetime.UTC).date().isoformat()


def run_url() -> str:
    env = os.environ
    if all(k in env for k in ("GITHUB_SERVER_URL", "GITHUB_REPOSITORY", "GITHUB_RUN_ID")):
        return f"{env['GITHUB_SERVER_URL']}/{env['GITHUB_REPOSITORY']}/actions/runs/{env['GITHUB_RUN_ID']}"
    return ""


def read_json(path, default=None):
    p = pathlib.Path(path)
    if not p.exists() and default is not None:
        return default
    return json.loads(p.read_text())


def write(path, text: str) -> None:
    p = pathlib.Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def sh(cmd: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, check=check)


# --- select ----------------------------------------------------------------


def cmd_select(args) -> None:
    try:
        upstreams = botcore.parse_upstreams(read_json(".github/upstreams.json", {}))
    except botcore.ConfigError as e:
        sys.exit(f"select: {e}")
    lock = read_json("flake.lock")
    pins = read_json("pins.json", {"frozenInputs": [], "pins": []})
    result = botcore.select_run(
        event=args.event,
        source=args.source,
        rev=args.rev,
        upstreams=upstreams,
        lock=lock,
        frozen=pins.get("frozenInputs", []),
    )
    mode = result["mode"]
    narrow = mode == "narrow"
    set_output("mode", mode)
    set_output("input", result.get("input", "") if narrow else "")
    set_output("source", result.get("source", "") if narrow else "")
    set_output("rev", result.get("rev", "") if narrow else "")
    if mode == "skip":
        print(f"::notice::on-demand run skipped: {result['why']}")
    elif narrow:
        print(
            f"::notice::on-demand: {result['source']} announced {result['rev']}; "
            f"checking {result['input']} for its newest CI-green commit"
        )


# --- recipients -------------------------------------------------------------


def cmd_recipients(args) -> None:
    """Publish the notify recipient indexes: consumers.json plus CASCADE_CONSUMERS."""
    try:
        merged = botcore.merge_consumers(
            read_json(".github/consumers.json", []),
            os.environ.get("CASCADE_CONSUMERS", ""),
        )
    except botcore.ConfigError as e:
        print(f"::error::recipients: {e}")
        sys.exit(1)
    set_output("indexes", json.dumps(list(range(len(merged))), separators=(",", ":")))


def cmd_recipient(args) -> None:
    """Resolve one recipient index, masking the entry before any output."""
    try:
        merged = botcore.merge_consumers(
            read_json(".github/consumers.json", []),
            os.environ.get("CASCADE_CONSUMERS", ""),
        )
    except botcore.ConfigError as e:
        print(f"::error::recipient: {e}")
        sys.exit(1)
    try:
        index = int(args.index)
    except ValueError:
        print("::error::recipient: --index must be an integer")
        sys.exit(1)
    if not 0 <= index < len(merged):
        print(f"::error::recipient: --index {index} is out of range")
        sys.exit(1)
    repo = merged[index]
    name = repo.removeprefix("noamsto/")
    print(f"::add-mask::{repo}")
    print(f"::add-mask::{name}")
    set_output("repo", repo)
    set_output("name", name)


# --- prepare ---------------------------------------------------------------


def narrow_location(lock: dict, name: str) -> str:
    """The full locked rev of name, or its short narHash if it has no rev."""
    rev = botcore.locked_rev(lock, name)
    if rev:
        return rev
    ref = lock["nodes"]["root"]["inputs"][name]
    nar = lock["nodes"][ref].get("locked", {}).get("narHash", "")
    return nar.split("-", 1)[-1][:7] if nar else "an unknown revision"


class ApiError(Exception):
    pass


def gh_api(path: str):
    proc = sh(["gh", "api", path], check=False)
    if proc.returncode != 0:
        raise ApiError(f"gh api {path} failed: {' '.join(proc.stderr.split())[:200]}")
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as e:
        raise ApiError(f"gh api {path} returned malformed JSON: {e}") from e


def cache_probe(repo: str, rev: str, cache: str) -> bool:
    """Whether packages.<system>.default of repo@rev is in cache for every gated system.

    Eval runs upstream code, so IFD and the upstream nixConfig stay off.
    """
    for system in botcore.CACHE_SYSTEMS:
        ref = f"github:{repo}/{rev}#packages.{system}.default.outPath"
        evaluated = sh(
            [*NIX, "eval", "--raw", "--option", "allow-import-from-derivation", "false",
             "--option", "accept-flake-config", "false", ref],
            check=False,
        )
        if evaluated.returncode != 0:
            print(f"::warning::cache probe: cannot evaluate {ref}")
            return False
        out = evaluated.stdout.strip()
        if not STORE_PATH_RE.fullmatch(out):
            print(f"::warning::cache probe: {ref} is not a store path")
            return False
        found = sh([*NIX, "path-info", "--store", cache, "--", out], check=False)
        if found.returncode != 0:
            return False
    return True


def resolve_target(repo: str, name: str, lock: dict, cache: str | None) -> botcore.Target:
    node = botcore._root_node(lock, name)
    try:
        branch = node["original"].get("ref") or gh_api(f"repos/{repo}")["default_branch"]
        commits = [c["sha"] for c in gh_api(f"repos/{repo}/commits?sha={branch}&per_page=100")]
        runs = gh_api(f"repos/{repo}/actions/runs?branch={branch}&event=push&per_page=100")
        workflow_runs, total_runs = runs["workflow_runs"], runs["total_count"]
    except (KeyError, TypeError) as e:
        raise ApiError(f"unexpected API response shape: {e!r}") from e
    probe = (lambda sha: cache_probe(repo, sha, cache)) if cache else None
    return botcore.pick_rev(
        commits=commits,
        locked=botcore.locked_rev(lock, name),
        runs=workflow_runs,
        total_runs=total_runs,
        probe=probe,
    )


def resolve_targets(repos: dict[str, str], gate: dict[str, str], lock: dict) -> dict[str, botcore.Target]:
    """Targets for the app inputs in repos (input -> owner/repo); an API error holds only that input."""
    targets: dict[str, botcore.Target] = {}
    for name, repo in sorted(repos.items()):
        try:
            targets[name] = resolve_target(repo, name, lock, gate.get(name))
        except ApiError as e:
            targets[name] = botcore.Target(gated=True, rev=None, newest=None, why=f"API error, lock kept: {e}")
    rows = ["| Input | Locked | Newest upstream | Target | Why |", "| --- | --- | --- | --- | --- |"]
    for name, t in targets.items():
        locked = botcore.locked_rev(lock, name)
        target = t["rev"] if t["rev"] else ("newest" if not t["gated"] else "lock kept")
        rows.append(
            f"| `{name}` | `{(locked or '-')[:12]}` | `{(t['newest'] or '-')[:12]}` "
            f"| `{target[:12]}` | {t['why']} |"
        )
        if t["gated"] and t["rev"] is None and t["newest"] != locked:
            print(f"::notice::{name} held at {(locked or '-')[:12]}: {t['why']}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary and targets:
        with open(summary, "a") as fh:
            fh.write("### App input selection\n\n" + "\n".join(rows) + "\n\n")
    return targets


def cmd_prepare(args) -> None:
    out = pathlib.Path(args.out)
    lock_path = pathlib.Path("flake.lock")
    base_bytes = lock_path.read_bytes()
    base_lock = json.loads(base_bytes)
    base_pins = read_json("pins.json", {"frozenInputs": [], "pins": []})
    nixpkgs_side, inputs_side = botcore.input_sets(
        base_lock, base_pins.get("frozenInputs", [])
    )
    if args.only:
        if args.only not in inputs_side:
            sys.exit(f"prepare: {args.only} is not an updateable root input")
        names = {"narrow": [args.only]}
    else:
        names = {
            "combined": nixpkgs_side + inputs_side,
            "nixpkgs": nixpkgs_side,
            "inputs": inputs_side,
        }
    try:
        upstreams = botcore.parse_upstreams(read_json(".github/upstreams.json", {}))
        gate = botcore.parse_cache_gate(read_json(".github/cache-gate.json", {}), upstreams.values())
    except botcore.ConfigError as e:
        sys.exit(f"prepare: {e}")
    considered = [args.only] if args.only else inputs_side
    repos = {name: repo for repo, name in upstreams.items() if name in considered}
    targets = resolve_targets(repos, gate, base_lock)
    narrow_changed = False
    narrow_lock = None
    try:
        for tree, names_in_tree in names.items():
            lock_path.write_bytes(base_bytes)
            update, overrides = botcore.plan_update(names_in_tree, targets)
            if update:
                flags = [
                    a
                    for name, rev in overrides
                    for a in ("--override-input", name, f"github:{repos[name]}/{rev}")
                ]
                subprocess.run([*NIX, "flake", "update", *update, *flags], check=True)
            new_lock = json.loads(lock_path.read_text())
            if botcore.locked_rev(new_lock, "nixpkgs") != botcore.locked_rev(
                base_lock, "nixpkgs"
            ):
                pins = botcore.drop_auto_pins(base_pins)
            else:
                pins = base_pins
            pins_text = botcore.dump_pins(pins)
            write(out / tree / "flake.lock", lock_path.read_text())
            write(out / tree / "pins.json", pins_text)
            changed = new_lock != base_lock or pins_text != botcore.dump_pins(base_pins)
            set_output(f"{tree}-changed", "true" if changed else "false")
            if tree == "narrow":
                narrow_changed = changed
                narrow_lock = new_lock
    finally:
        lock_path.write_bytes(base_bytes)
    if args.only:
        if narrow_changed:
            where = narrow_location(narrow_lock, args.only)
            print(f"::notice::{args.only} locked at {where}")
        elif args.only in targets and targets[args.only]["gated"]:
            print(f"::notice::{args.only} unchanged: {targets[args.only]['why']}")
        else:
            print(
                f"::notice::{args.only} is already at its newest upstream; "
                "nothing to do"
            )


# --- analyze ---------------------------------------------------------------


def nix_str(value: str) -> str:
    return json.dumps(value).replace("${", "\\${")


class EvalFailed(Exception):
    pass


REV_RE = re.compile(r"^[0-9a-f]{40}$")

# Per candidate: its drvPath in `set`, or null when absent, not a derivation
# (nixos, lib, config) or failing with a catchable error.
DRV_APPLY = """set: let
  cands = builtins.fromJSON @CANDS@;
  drvOf = c: let
    r = builtins.tryEval (
      if set ? ${c}
      then let v = set.${c}; in
        if builtins.isAttrs v && v ? drvPath
        then builtins.unsafeDiscardStringContext v.drvPath
        else null
      else null);
  in if r.success then r.value else null;
in builtins.listToAttrs (map (c: { name = c; value = drvOf c; }) cands)"""

HAS_APPLY = """set: let
  cands = builtins.fromJSON @CANDS@;
  has = c: let r = builtins.tryEval (set ? ${c}); in r.success && r.value;
in builtins.listToAttrs (map (c: { name = c; value = has c; }) cands)"""


def nix_apply(installable: str, template: str, cands: list[str]) -> dict:
    """Pure `nix eval --apply` of template over installable; raises EvalFailed."""
    fn = template.replace("@CANDS@", nix_str(json.dumps(cands)))
    proc = sh([*NIX, "eval", "--json", installable, "--apply", fn], check=False)
    if proc.returncode != 0:
        print(f"nix eval failed for {installable}:\n{proc.stderr[-2000:]}", file=sys.stderr)
        lines = [line for line in proc.stderr.splitlines() if line.strip()]
        raise EvalFailed(lines[-1].strip() if lines else f"exit {proc.returncode}")
    return json.loads(proc.stdout)


def flake_url(flake_dir: str) -> str:
    """git+file URL for flake_dir. ?shallow=1 keeps nix from needing revCount on shallow CI checkouts."""
    return "git+file://" + flake_dir + "?shallow=1"


def drv_table(flake_dir: str, system: str, cands: list[str]) -> dict[str, set[str]]:
    """cand -> drvPaths it evaluates to in the hosts' pkgs of flake_dir."""
    if not cands:
        return {}
    flake = flake_url(flake_dir)
    installables = [f"{flake}#legacyPackages.{system}"]
    if system == "x86_64-linux":
        installables.append(f"{flake}#nixosConfigurations.example.pkgs")
    table: dict[str, set[str]] = {c: set() for c in cands}
    for installable in installables:
        for cand, drv in nix_apply(installable, DRV_APPLY, cands).items():
            if isinstance(drv, str):
                table.setdefault(cand, set()).add(drv)
    return table


def fallback_table(system: str, cands: list[str]) -> dict[str, bool]:
    """cand -> whether the locked nixpkgs-fallback has it."""
    rev = botcore.locked_rev(read_json("flake.lock"), "nixpkgs-fallback") or ""
    if not REV_RE.match(rev):
        raise EvalFailed(f"no 40-hex nixpkgs-fallback rev in flake.lock: {rev!r}")
    installable = f"github:nixos/nixpkgs/{rev}#legacyPackages.{system}"
    return nix_apply(installable, HAS_APPLY, cands)


def referrers(drv: str) -> list[str] | None:
    proc = sh(["nix-store", "--query", "--referrers", drv], check=False)
    if proc.returncode != 0:
        print(f"nix-store --query --referrers {drv} failed:\n{proc.stderr[-2000:]}", file=sys.stderr)
        return None
    return [
        line.strip()
        for line in proc.stdout.splitlines()
        if line.strip().endswith(".drv") and line.strip() != drv
    ]


def blank_failure(drv: str, why: str, excerpt: str = "") -> dict:
    return {
        "drv": drv,
        "attr": None,
        "leaf": False,
        "notCausedByUpdate": False,
        "missingInFallback": False,
        "why": why,
        "logExcerpt": excerpt,
    }


def capture_streams(capture: pathlib.Path) -> Iterator[Iterator[str]]:
    """One line stream per file the nix-json-tee wrapper wrote for a step.

    Each file is a single `nix build` invocation, so each is parsed on its own:
    file names are random, so only the order inside a file is chronological.
    Consume a stream before advancing to the next."""
    for path in sorted(capture.glob("*")):
        if path.is_file():
            with path.open(errors="replace") as fh:
                yield fh


def outputs_valid(drv: str) -> bool | None:
    """Whether all of drv's outputs are valid in the store: a failed or
    dependency-failed drv has none. None when it cannot be told (fail closed)."""
    proc = sh(["nix-store", "--query", "--outputs", drv], check=False)
    outs = proc.stdout.split()
    if proc.returncode != 0 or not outs:
        print(f"nix-store --query --outputs {drv} failed:\n{proc.stderr[-2000:]}", file=sys.stderr)
        return None
    proc = sh([*NIX, "path-info", *outs], check=False)
    if proc.returncode == 0:
        return True
    if "is not valid" in proc.stderr:
        return False
    print(f"nix path-info on the outputs of {drv} failed:\n{proc.stderr[-2000:]}", file=sys.stderr)
    return None


def cmd_analyze(args) -> None:
    try:
        steps = json.loads(args.steps_json or "{}")
    except json.JSONDecodeError:
        steps = {}
    if not isinstance(steps, dict):
        steps = {}
    expected = args.expected_steps.split()
    if not expected:
        sys.exit("analyze: --expected-steps is empty")
    failed = botcore.failed_steps(steps, expected)
    logs = pathlib.Path(args.logs)

    def outcome(step: str):
        entry = steps.get(step)
        return entry.get("outcome") if isinstance(entry, dict) else None

    checked: dict[str, bool | None] = {}

    def valid_outputs(drv: str) -> bool | None:
        if drv not in checked:
            checked[drv] = outputs_valid(drv)
        return checked[drv]

    roots, unverified, dep_failed, no_root_steps, seen = [], [], set(), [], set()
    for step in failed:
        # Only a failed step's capture is trusted: a cancelled step (timeout
        # kill) leaves drvs without outputs that a builder could have named.
        capture = logs / f"{step}.nix-json"
        ran = outcome(step) == "failure" and capture.is_dir()
        # One parse per file (one nix invocation each); first file wins per drv.
        found: dict[str, dict] = {}
        for stream in capture_streams(capture) if ran else ():
            parsed = botcore.parse_internal_json(stream)
            dep_failed.update(parsed["depFailed"])
            for r in parsed["roots"]:
                found.setdefault(r["drv"], r)
        reported = False
        for drv, r in found.items():
            valid = valid_outputs(drv)
            if valid is True:
                continue
            reported = True
            if drv not in seen:
                seen.add(drv)
                # None: cannot tell whether Nix really failed it, so fail closed.
                (unverified if valid is None else roots).append(r)
        if not reported:
            no_root_steps.append(step)

    dependents: dict[str, list[str]] = {}

    def failed_dependents(drv: str) -> list[str]:
        if drv not in dependents:
            dependents[drv] = [d for d in referrers(drv) or [] if d in dep_failed and valid_outputs(d) is False]
        return dependents[drv]

    # FOD hop: an unmapped fixed-output hash failure is attributed to the
    # failed dependents that consume it.
    for r in roots:
        if r["kind"] == "hash":
            failed_dependents(r["drv"])

    cand_of: dict[str, str] = {}
    for drv in [r["drv"] for r in roots] + [d for ds in dependents.values() for d in ds]:
        cand = botcore.drv_candidate(drv)
        if CAND_RE.match(cand):
            cand_of[drv] = cand
    cands = sorted(set(cand_of.values()))

    def attempt(fn, *a):
        try:
            return fn(*a), None
        except EvalFailed as e:
            return {}, str(e)

    cur, cur_err = attempt(drv_table, str(pathlib.Path.cwd()), args.system, cands)
    base, base_err = attempt(drv_table, str(pathlib.Path(args.base_dir).resolve()), args.system, cands)
    fallback, fallback_err = attempt(fallback_table, args.system, cands) if cands else ({}, None)

    def maps(table: dict, drv: str) -> bool:
        cand = cand_of.get(drv)
        return cand is not None and drv in table.get(cand, set())

    def wrapped_by(table: dict, root: str) -> str | None:
        # Wrapper hop: the root's own candidate attr evaluates to a failed
        # dependent of the root (tectonic -> tectonic-wrapped over the failed
        # tectonic-unwrapped), so the attr builds the root only indirectly.
        cand = cand_of.get(root)
        if cand is None:
            return None
        return next((d for d in failed_dependents(root) if d in table.get(cand, set())), None)

    failures = []
    for r in roots:
        drv = r["drv"]
        if cur_err is not None:
            failures.append(blank_failure(drv, f"nix eval of candidates failed: {cur_err}", r["excerpt"]))
            continue
        if maps(cur, drv):
            target = drv
            attr = cand_of[drv]
        else:
            target = next((d for d in dependents.get(drv, []) if maps(cur, d)), None)
            if target:
                attr = cand_of[target]
            else:
                target = wrapped_by(cur, drv)
                attr = cand_of.get(drv)
        failure = blank_failure(drv, "unmapped: no top-level package attr builds this derivation", r["excerpt"])
        if target and attr:
            failure["attr"] = attr
            failure["leaf"], failure["why"] = leaf_of(attr, target)
            if base_err is None:
                failure["notCausedByUpdate"] = target in base.get(attr, set())
            else:
                failure["notCausedByUpdate"] = None
                failure["why"] += f"; base eval failed: {base_err}"
            if fallback_err is None:
                failure["missingInFallback"] = not fallback.get(attr, False)
            else:
                failure["missingInFallback"] = True
                failure["why"] += f"; nixpkgs-fallback eval failed: {fallback_err}"
        failures.append(failure)

    for r in unverified:
        why = "could not verify that Nix failed to build this derivation (store check inconclusive)"
        failures.append(blank_failure(r["drv"], why, r["excerpt"]))

    for step in no_root_steps:
        failures.append(blank_failure("", botcore.step_failure_why(step, outcome(step))))

    report = {
        "system": args.system,
        "job": args.job,
        "ok": not failed and not roots,
        "failures": failures,
    }
    write(args.out, json.dumps(report, indent=2) + "\n")


def leaf_of(attr: str, drv: str) -> tuple[bool, str]:
    refs = referrers(drv)
    if refs is None:
        return False, "could not query referrers: nix-store --query --referrers failed (see the job log)"
    proc = sh([*NIX, "derivation", "show", drv, *refs], check=False)
    if proc.returncode != 0:
        return False, f"could not inspect derivation graph: {proc.stderr.strip()[-200:]}"
    drvs = botcore.normalize_drvs(json.loads(proc.stdout))
    own = drvs.get(drv.rsplit("/", 1)[-1])
    if own is None:
        return False, "could not inspect derivation graph: drv missing from output"
    others = [v for k, v in drvs.items() if k != drv.rsplit("/", 1)[-1]]
    return botcore.classify_leaf(attr, own, others)


# --- decide / finalize -----------------------------------------------------


def cmd_decide(args) -> None:
    tree, out = pathlib.Path(args.tree), pathlib.Path(args.out)
    reports = [
        json.loads(p.read_text())
        for p in sorted(pathlib.Path(args.reports).rglob("report.json"))
    ]
    tree_lock = read_json(tree / "flake.lock")
    cur_pins = read_json(tree / "pins.json", {"frozenInputs": [], "pins": []})
    nixpkgs_rev = botcore.locked_rev(tree_lock, "nixpkgs") or ""
    base_rev = botcore.locked_rev(read_json("flake.lock"), "nixpkgs") or ""
    decision = botcore.decide(
        attempt=args.attempt,
        round_=args.round,
        max_rounds=args.max_rounds,
        reports=reports,
        expected_jobs=args.expected_jobs.split(),
        base_pins=read_json("pins.json", {"frozenInputs": [], "pins": []}),
        cur_pins=cur_pins,
        nixpkgs_rev=nixpkgs_rev,
        nixpkgs_moved=bool(nixpkgs_rev) and nixpkgs_rev != base_rev,
        today=today(),
        run_url=run_url(),
    )
    out.mkdir(parents=True, exist_ok=True)
    if decision["action"] == "repin":
        shutil.copyfile(tree / "flake.lock", out / "flake.lock")
        write(out / "pins.json", botcore.dump_pins(decision["pins"]))
    write(out / "decision.json", json.dumps(decision, indent=2) + "\n")
    print(f"decision: {decision['action']}: {decision['why']}")
    set_output("action", decision["action"])


def cmd_finalize(args) -> None:
    failed = False
    if args.mode == "narrow":
        final = botcore.finalize_narrow(args.narrow)
        if final["land"] == "":
            reason = args.narrow or "not run"
            sentence = (
                f"on-demand update of {args.input} did not land ({reason}); "
                "the next nightly retries it"
            )
            print(f"::error::{sentence}")
            summary = os.environ.get("GITHUB_STEP_SUMMARY")
            if summary:
                with open(summary, "a") as fh:
                    fh.write(sentence + "\n")
            failed = True
    else:
        final = botcore.finalize(
            {"combined": args.combined, "nixpkgs": args.nixpkgs, "inputs": args.inputs}
        )
    write("final.json", json.dumps(final, indent=2) + "\n")
    set_output("land", final["land"])
    set_output("blocked", "true" if final["blocked"] else "false")
    if failed:
        sys.exit(1)


def cmd_check_main(args) -> None:
    out = sh(["git", "ls-remote", "origin", "refs/heads/main"]).stdout
    main = out.split("\t", 1)[0].strip()
    if not re.fullmatch(r"[0-9a-f]{40}", main):
        sys.exit(f"could not read origin main from ls-remote: {out!r}")
    decision = botcore.main_moved(args.run_sha, main, args.rerun == "true")
    if decision["moved"]:
        outcome = (
            "starting a fresh run"
            if decision["dispatch"]
            else "this is a re-run, not starting another"
        )
        print(
            f"::notice::main moved from {args.run_sha} to {main} during this run; "
            f"not publishing, {outcome}"
        )
    set_output("moved", "true" if decision["moved"] else "false")
    set_output("dispatch", "true" if decision["dispatch"] else "false")


# --- advance-fallback / bodies ---------------------------------------------


def cmd_advance_fallback(args) -> None:
    base_lock = read_json(args.base_lock)
    new_lock = read_json("flake.lock")
    pins = read_json("pins.json", {"frozenInputs": [], "pins": []})
    rev = botcore.fallback_advance(pins, base_lock, new_lock)
    if rev is None:
        set_output("advanced", "false")
        set_output("fallback-rev", botcore.locked_rev(new_lock, "nixpkgs-fallback") or "")
        return
    flake = pathlib.Path("flake.nix")
    text = flake.read_text()
    if len(FALLBACK_LINE.findall(text)) != 1:
        sys.exit("flake.nix: expected exactly one nixpkgs-fallback.url line")
    flake.write_text(FALLBACK_LINE.sub(lambda m: m[1] + rev + m[2], text))
    subprocess.run([*NIX, "flake", "lock"], check=True)
    set_output("advanced", "true")
    set_output("fallback-rev", rev)


def fallback_node(lock: dict) -> dict:
    ref = lock["nodes"]["root"]["inputs"]["nixpkgs-fallback"]
    return lock["nodes"][ref]["locked"]


def cmd_pr_body(args) -> None:
    new_lock = read_json("flake.lock")
    locked = fallback_node(new_lock)
    now = today()
    updated = datetime.datetime.fromtimestamp(
        locked["lastModified"], datetime.UTC
    ).date()
    age = (datetime.date.fromisoformat(now) - updated).days
    body = botcore.render_pr_body(
        attempt=args.attempt,
        base_lock=read_json(args.base_lock),
        new_lock=new_lock,
        base_pins=read_json(args.base_pins, {"frozenInputs": [], "pins": []}),
        new_pins=read_json("pins.json", {"frozenInputs": [], "pins": []}),
        fallback_rev=locked["rev"],
        fallback_age_days=age,
        advanced=args.advanced == "true",
        today=now,
        run_url=run_url(),
        trigger=(args.source, args.rev) if args.source else None,
    )
    write(args.out, body)


def cmd_issue_body(args) -> None:
    root = pathlib.Path(args.reports)
    best: dict[str, tuple[int, list[dict]]] = {}
    for path in sorted(root.rglob("report.json")):
        rel = path.relative_to(root)
        m = REPORT_DIR.match(rel.parts[0]) if len(rel.parts) > 1 else None
        if not m:
            continue
        attempt, rnd = m[1], int(m[2])
        report = json.loads(path.read_text())
        if attempt not in best or rnd > best[attempt][0]:
            best[attempt] = (rnd, [report])
        elif rnd == best[attempt][0]:
            best[attempt][1].append(report)
    body = botcore.render_issue_body(
        final=read_json(args.final),
        reports_by_attempt={a: reports for a, (_, reports) in best.items()},
        run_url=run_url(),
        today=today(),
    )
    write(args.out, body)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add(name, fn, **flags):
        p = sub.add_parser(name)
        for flag, kw in flags.items():
            p.add_argument("--" + flag.replace("_", "-"), required=True, **kw)
        p.set_defaults(fn=fn)
        return p

    add("select", cmd_select, event={}, source={}, rev={})
    p = sub.add_parser("recipients")
    p.set_defaults(fn=cmd_recipients)
    add("recipient", cmd_recipient, index={})
    p = add("prepare", cmd_prepare, out={})
    p.add_argument("--only", default="")
    add(
        "analyze",
        cmd_analyze,
        system={},
        job={},
        logs={},
        steps_json={},
        expected_steps={},
        base_dir={},
        out={},
    )
    add(
        "decide",
        cmd_decide,
        attempt={},
        round={"type": int},
        max_rounds={"type": int},
        reports={},
        expected_jobs={},
        tree={},
        out={},
    )
    p = add("finalize", cmd_finalize, combined={}, nixpkgs={}, inputs={})
    p.add_argument("--mode", choices=["full", "narrow"], default="full")
    p.add_argument("--narrow", default="")
    p.add_argument("--input", default="")
    add(
        "check-main",
        cmd_check_main,
        run_sha={},
        rerun={"choices": ["true", "false"]},
    )
    add("advance-fallback", cmd_advance_fallback, base_lock={})
    p = add(
        "pr-body",
        cmd_pr_body,
        attempt={},
        base_lock={},
        base_pins={},
        advanced={"choices": ["true", "false"]},
        out={},
    )
    p.add_argument("--source", default="")
    p.add_argument("--rev", default="")
    add("issue-body", cmd_issue_body, final={}, reports={}, out={})

    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
