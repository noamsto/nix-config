#!/usr/bin/env python3
"""Byte-level check that a Hebrew line in a tmux pane is laid out exactly once.

Runs the given tmux under a pty that stands in for kitty-bidi (TERM=xterm-kitty,
KITTY_BIDI=1, answers the BDSM query `CSI 8 $ p`), shows one pane, and reads
everything tmux writes to the terminal. A line is laid out once when tmux keeps
the terminal in explicit mode (`CSI 8 l`, no `CSI 8 h` after it), sends the row
in visual order and never in logical order, and sends no isolate control
(U+2066..U+2069): the kitty fork lays out isolate regions itself even in explicit
mode, which would reorder the row a second time.

The stream is cut at the exact point where the harness asks the client to detach
(`C-b d`): everything before the cut is the live stream and is what the mode and
row checks read, and everything after it is only searched for the detach
sequence (`CSI ? 1049 l` or `CSI ? 1 l`) so the run can prove the client really
detached. Detaching legitimately restores implicit mode on the terminal
(`CSI 8 h`) and is not a live switch of a pane's layout, so it must not reach the
mode checks; and `CSI ? 1 l` is also plain rmkx, so a bare occurrence anywhere
in the stream is not a detach. The pane row may be written more than once
(initial draw plus a redraw), so the row is asserted "in visual order at least
once and never in logical order", not exactly once.

Cases (`--case`, repeatable):

  old     synthetic: the pre-fix shell emission -- the mode send, then the
          prompt marks (LRM, the prompt glyph, FSI) immediately before the
          Hebrew text. Not the production emission; a stand-in for it.
  new     synthetic: the mode send and the glyph only, then the Hebrew text.
          Not the production emission either; the `config` case is the real one.
  config  the production config, not a literal: one pane running
          `<fish>/bin/fish --no-config -C 'source <fish-init>' -i`, with the pane
          PATH prefixed by the tmux under test (the pre-fix prompt-mark
          predicate shells out to `tmux show-environment`), the fish and
          starship package `bin` dirs (the evaluated starship config runs a
          `fish` shell for one custom module), and
          STARSHIP_CONFIG=<starship.toml>. The harness waits for the rendered
          prompt (anchored on the prompt glyph U+F023A, quiet-period fallback),
          types the Hebrew text and never presses Enter: the preexec PDI lands
          at column 0, where tmux drops it, so an Enter-based assertion would
          prove nothing. The glyph is a hard precondition here: a fixture that
          renders no prompt (starship missing, fish init not sourced) FAILS
          instead of passing on the typed row alone.

`--expect` states what the run should find: `clean` (default) requires no
isolate control to reach the terminal, `isolates` inverts that check, so a
capture that carries no isolate controls FAILS.

Build the tmux under test and the `config` fixture paths with
`H=.#nixosConfigurations.example-desktop.config.home-manager.users.user`:

    nix build --no-link --print-out-paths "$H.programs.tmux-og.tmuxPackage"
    nix eval --raw "$H.programs.fish.interactiveShellInit" > /tmp/init.fish
    nix eval --raw "$H.home.file.\"/home/user/.config/starship.toml\".source"
    nix eval --raw "$H.programs.fish.package"
    nix eval --raw "$H.programs.starship.package"

then

    python3 scripts/test-tmux-bidi-layout.py <out>/bin/tmux --case config \\
      --fish-init /tmp/init.fish --fish <fish> --starship <starship> \\
      --starship-config <starship.toml> --expect clean

The harness owns a private tmux server (`-L bidi-capture`) in a scratch
`TMUX_TMPDIR`, gives the pane a scratch HOME/XDG tree, and only ever deletes
what it created.
"""

import argparse
import fcntl
import os
import pty
import re
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
from dataclasses import dataclass

LOGICAL = "אני רואה טקסט הפוך"
VISUAL = LOGICAL[::-1]
ISOLATES = re.compile("[\u2066-\u2069]")
# starship's success_symbol in the fixture starship.toml; the prompt is rendered
# once this reaches the stream.
GLYPH = "\U000f023a"
GLYPH_BYTES = GLYPH.encode()
SOCKET = "bidi-capture"
# The detach sequence the client sends when it leaves: the alternate screen it
# restored (`CSI ? 1049 l`) and/or the keypad reset (`CSI ? 1 l`).
DETACH = re.compile(r"\x1b\[\?(?:1049|1)l")

SYNTHETIC = {
    # synthetic: what the pre-fix shell emitted, mode send then prompt marks.
    "old": "\033[8h\033[?2501h" + "\u200e" + GLYPH + "\u2068" + LOGICAL,
    # synthetic: the mode send and the glyph only.
    "new": "\033[8h\033[?2501h" + GLYPH + LOGICAL,
}


@dataclass
class Capture:
    """One pty run: every byte, where the live stream ends, and the glyph."""

    stream: bytes
    # Byte offset of the detach request: `stream[:cut]` is the live stream.
    cut: int
    glyph_rendered: bool


def write_text(path, text, mode=0o644):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(path, mode)


def literal_pane(scratch, payload):
    """A pane that prints the payload bytes and then idles."""
    payload_file = os.path.join(scratch, "payload")
    write_text(payload_file, payload)
    return f"cat {shlex.quote(payload_file)}; sleep 30"


def config_pane(scratch, args):
    """A pane running the production fish init, with the config's prompt."""
    wrapper = os.path.join(scratch, "pane.sh")
    fish = shlex.quote(os.path.join(args.fish, "bin", "fish"))
    # The `-C` argument is one shell word, and the fish init one fish word.
    init = shlex.quote(f"source {shlex.quote(args.fish_init)}")
    write_text(
        wrapper,
        f"#!/bin/sh\nexec {fish} --no-config -C {init} -i\n",
        0o755,
    )
    return shlex.quote(wrapper)


def capture(tmux, pane_command, scratch, args, typing):
    """Run one pane under a kitty-bidi pty and return a `Capture`."""
    conf = os.path.join(scratch, "tmux.conf")
    write_text(
        conf,
        # First, so a later conf error cannot leave the default status line (and
        # its hostname) on the screen. This scratch conf is kept as a copy of the
        # PRE-FIX tmux.conf, the conf the `--expect isolates` red run reproduces;
        # production no longer sets `update-environment` (dropped in the same
        # change). The value also reaches the pane from the client env
        # (`KITTY_BIDI=1`) and from `set-environment -g` below.
        "set -g status off\n"
        "set -ga update-environment KITTY_BIDI\n"
        "set-environment -g KITTY_BIDI 1\n",
    )
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(("TMUX", "LC_", "XDG_", "STARSHIP_"))
    }
    env.update(
        # A scratch HOME/XDG tree: the pane must not write into the real one.
        HOME=scratch,
        XDG_DATA_HOME=os.path.join(scratch, "data"),
        XDG_CACHE_HOME=os.path.join(scratch, "cache"),
        XDG_CONFIG_HOME=os.path.join(scratch, "config"),
        XDG_STATE_HOME=os.path.join(scratch, "state"),
        TMUX_TMPDIR=scratch,
        TERM="xterm-kitty",
        KITTY_BIDI="1",
        LANG="C.UTF-8",
        LC_ALL="C.UTF-8",
    )
    if typing:
        env.update(
            STARSHIP_CONFIG=args.starship_config,
            PATH=os.pathsep.join(
                [
                    os.path.dirname(tmux),
                    os.path.join(args.fish, "bin"),
                    os.path.join(args.starship, "bin"),
                    env.get("PATH", ""),
                ]
            ),
        )
    argv = [
        tmux,
        "-L",
        SOCKET,
        "-f",
        conf,
        "new-session",
        "-x",
        "80",
        "-y",
        "10",
        "-c",
        scratch,
        pane_command,
    ]
    pid, fd = pty.fork()
    if pid == 0:
        os.execve(tmux, argv, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 10, 80, 0, 0))

    stream = bytearray()
    replies = [0]
    cut = len(stream)

    def send(data):
        """Write to the client's pty; ignore it if the client already exited."""
        try:
            os.write(fd, data)
        except OSError:
            pass

    def pump(deadline, quiet=0.4):
        """Read into `stream`, answering DECRQM, until quiet or `deadline`."""
        last = time.monotonic()
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.05)
            if not ready:
                if time.monotonic() - last >= quiet:
                    return True
                continue
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                return False
            if not chunk:
                return False
            stream.extend(chunk)
            last = time.monotonic()
            # Answer on the accumulated tail, so a query split across two reads
            # still gets a reply and a stale one never does.
            seen = bytes(stream).count(b"\033[8$p")
            if args.bdsm_reply is not None and seen > replies[0]:
                # One reply per newly counted query: two queries in one read
                # must not share a single answer.
                for _ in range(seen - replies[0]):
                    send(f"\033[8;{args.bdsm_reply}$y".encode())
                replies[0] = seen
        return True

    try:
        if typing:
            # Wait for the rendered prompt, anchored on the glyph; fall back to a
            # quiet period if starship never draws it. Whether it did render is
            # reported, not assumed: `check` makes it a hard precondition.
            deadline = time.monotonic() + args.prompt_timeout
            while time.monotonic() < deadline and GLYPH_BYTES not in bytes(stream):
                pump(min(time.monotonic() + 0.25, deadline), quiet=0.25)
            pump(min(time.monotonic() + 1.0, deadline), quiet=0.4)
            send(LOGICAL.encode())
        pump(time.monotonic() + args.seconds, quiet=0.5)
        # The live stream ends here; everything after is the detach handshake.
        cut = len(stream)
        # Detach the client so the stream carries its real detach sequence; the
        # analysis window ends at this request point, before any mode check.
        send(b"\x02d")
        pump(time.monotonic() + 3.0, quiet=0.3)
    finally:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        os.waitpid(pid, 0)
        os.close(fd)
    return Capture(
        stream=bytes(stream),
        cut=cut,
        glyph_rendered=GLYPH_BYTES in stream[:cut],
    )


def analyse(result):
    """Decode the live stream, check the detach, and pull out what it carried."""
    live = result.stream[: result.cut].decode("utf-8", "replace")
    tail = result.stream[result.cut :].decode("utf-8", "replace")
    return {
        "detached": DETACH.search(tail) is not None,
        "glyph_rendered": result.glyph_rendered,
        "modes": re.findall(r"\x1b\[8[hl]|\x1b\[8\$p|\x1b\[\?2501[hl]", live),
        # Hebrew and the spaces between Hebrew letters, as the row reaches the
        # screen.
        "rows": re.findall(
            r"[\u05d0-\u05ea](?:[\u05d0-\u05ea ]*[\u05d0-\u05ea])?", live
        ),
        "isolates": [f"U+{ord(c):04X}" for c in ISOLATES.findall(live)],
    }


def check(name, seen, expect, requires_glyph=False):
    print(f"== {name}")
    print(
        "  mode sequences:",
        " ".join(repr(s) for s in seen["modes"]) or "none",
        "(live stream, before the detach request)",
    )
    print(
        "  detach:        ",
        "seen after the detach request" if seen["detached"] else "never seen",
    )
    if requires_glyph:
        print(
            "  prompt glyph:  ",
            "U+F023A rendered" if seen["glyph_rendered"] else "U+F023A never rendered",
        )
    print("  hebrew rows:   ", seen["rows"])
    print("  isolates:      ", " ".join(seen["isolates"]) or "none")
    failures = []
    if not seen["detached"]:
        failures.append(
            "the client never detached (no CSI ? 1049 l / CSI ? 1 l after C-b d)"
        )
    if "\x1b[8l" not in seen["modes"]:
        failures.append("terminal never got CSI 8 l")
    elif "\x1b[8h" in seen["modes"][seen["modes"].index("\x1b[8l") :]:
        failures.append("CSI 8 h after CSI 8 l")
    if requires_glyph and not seen["glyph_rendered"]:
        failures.append(
            "the production prompt never rendered (no U+F023A): "
            "the config fixture did not run"
        )
    if VISUAL not in seen["rows"]:
        failures.append(f"the row never arrives in visual order {VISUAL!r}")
    if LOGICAL in seen["rows"]:
        failures.append(f"the row arrives in logical order {LOGICAL!r}")
    if expect == "clean":
        if seen["isolates"]:
            unique = sorted(set(seen["isolates"]))
            failures.append("isolate controls reach the terminal: " + " ".join(unique))
    elif not seen["isolates"]:
        failures.append("expected isolate controls, none reach the terminal")
    print(
        "  result:        ", "PASS" if not failures else "FAIL: " + "; ".join(failures)
    )
    return not failures


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("tmux", help="the tmux binary under test")
    parser.add_argument(
        "--case",
        choices=["old", "new", "config"],
        action="append",
        help="repeatable; default: new",
    )
    parser.add_argument(
        "--bdsm-reply",
        default="1",
        help="DECRPM status sent for CSI 8 $ p (kitty-bidi: 1 implicit, 2 explicit; 'none' to stay silent)",
    )
    parser.add_argument(
        "--expect",
        choices=["clean", "isolates"],
        default="clean",
        help="'isolates' inverts the isolate check: no isolate control is a FAIL",
    )
    parser.add_argument(
        "--fish-init", help="file: the evaluated fish interactiveShellInit"
    )
    parser.add_argument("--fish", help="the fish package the init is run with")
    parser.add_argument("--starship", help="the starship package")
    parser.add_argument("--starship-config", help="file: the evaluated starship.toml")
    parser.add_argument("--seconds", type=float, default=5.0, help="capture window")
    parser.add_argument("--prompt-timeout", type=float, default=30.0)
    args = parser.parse_args()
    args.bdsm_reply = None if args.bdsm_reply == "none" else args.bdsm_reply
    cases = args.case or ["new"]
    if "config" in cases:
        missing = [
            flag
            for flag, value in (
                ("--fish-init", args.fish_init),
                ("--fish", args.fish),
                ("--starship", args.starship),
                ("--starship-config", args.starship_config),
            )
            if not value
        ]
        if missing:
            parser.error(f"--case config needs {', '.join(missing)}")

    ok = True
    for name in cases:
        scratch = tempfile.mkdtemp()
        try:
            if name == "config":
                pane = config_pane(scratch, args)
            else:
                pane = literal_pane(scratch, SYNTHETIC[name])
            captured = capture(args.tmux, pane, scratch, args, typing=name == "config")
            ok &= check(
                f"{name} (DECRPM {args.bdsm_reply or 'silent'}, expect {args.expect})",
                analyse(captured),
                args.expect,
                requires_glyph=name == "config",
            )
        finally:
            # Same TMUX* filter as `capture`: only the private server can be hit.
            cleanup_env = {
                k: v for k, v in os.environ.items() if not k.startswith("TMUX")
            }
            cleanup_env["TMUX_TMPDIR"] = scratch
            subprocess.run(
                [args.tmux, "-L", SOCKET, "kill-server"],
                env=cleanup_env,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            shutil.rmtree(scratch)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
