#!/usr/bin/env python3
"""Byte-level check that a Hebrew line in a tmux pane is laid out exactly once.

Runs the given tmux under a pty that stands in for kitty-bidi (TERM=xterm-kitty,
KITTY_BIDI=1, answers the BDSM query `CSI 8 $ p`), shows one pane, and reads
everything tmux writes to the terminal. A line is laid out once when tmux keeps
the terminal in explicit mode (`CSI 8 l`, no later `CSI 8 h`), sends the row in
visual order and never in logical order, and sends no isolate control
(U+2066..U+2069): the kitty fork lays out isolate regions itself even in explicit
mode, which would reorder the row a second time.

Every stream is truncated at the first `CSI ? 1 l`, the detach sequence, before
any mode check: detaching legitimately restores implicit mode on the terminal
(`CSI 8 h`) and is not a live switch of a pane's layout. The pane row may be
written more than once (initial draw plus a redraw), so the row is asserted
"in visual order at least once and never in logical order", not exactly once.

Cases (`--case`, repeatable):

  old     synthetic: the pre-fix shell emission -- the mode send, then the
          prompt marks (LRM, the prompt glyph, FSI) immediately before the
          Hebrew text. Not the production emission; a stand-in for it.
  new     synthetic: the mode send and the glyph only, then the Hebrew text.
          Not the production emission either; the `config` case is the real one.
  config  the production config, not a literal: one pane running
          `<fish>/bin/fish --no-config -C 'source <fish-init>' -i`, with the pane
          PATH prefixed by the tmux under test (the pre-fix prompt-mark
          predicate shells out to `tmux show-environment`) and starship, and
          STARSHIP_CONFIG=<starship.toml>. The harness waits for the rendered
          prompt (anchored on the prompt glyph U+F023A, quiet-period fallback),
          types the Hebrew text and never presses Enter: the preexec PDI lands
          at column 0, where tmux drops it, so an Enter-based assertion would
          prove nothing.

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
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

LOGICAL = "אני רואה טקסט הפוך"
VISUAL = LOGICAL[::-1]
ISOLATES = re.compile("[\u2066-\u2069]")
# starship's success_symbol in the fixture starship.toml; the prompt is rendered
# once this reaches the stream.
GLYPH = "\U000f023a"
GLYPH_BYTES = GLYPH.encode()
SOCKET = "bidi-capture"

SYNTHETIC = {
    # synthetic: what the pre-fix shell emitted, mode send then prompt marks.
    "old": "\033[8h\033[?2501h" + "\u200e" + GLYPH + "\u2068" + LOGICAL,
    # synthetic: the mode send and the glyph only.
    "new": "\033[8h\033[?2501h" + GLYPH + LOGICAL,
}


def write_text(path, text, mode=0o644):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(path, mode)


def literal_pane(scratch, payload):
    """A pane that prints the payload bytes and then idles."""
    payload_file = os.path.join(scratch, "payload")
    write_text(payload_file, payload)
    return f"cat '{payload_file}'; sleep 30"


def config_pane(scratch, args):
    """A pane running the production fish init, with the config's prompt."""
    wrapper = os.path.join(scratch, "pane.sh")
    write_text(
        wrapper,
        "#!/bin/sh\n"
        f"exec '{args.fish}/bin/fish' --no-config -C 'source {args.fish_init}' -i\n",
        0o755,
    )
    return wrapper


def capture(tmux, pane_command, scratch, args, typing):
    """Run one pane under a kitty-bidi pty and return every byte tmux wrote."""
    conf = os.path.join(scratch, "tmux.conf")
    write_text(
        conf,
        # First, so a later conf error cannot leave the default status line (and
        # its hostname) on the screen. `update-environment` is the config's own
        # way of getting KITTY_BIDI into the session env on attach, which the
        # pre-fix prompt-mark predicate reads with `tmux show-environment`;
        # `set-environment -g` also hands it to the pane.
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
                send(f"\033[8;{args.bdsm_reply}$y".encode())
                replies[0] = seen
        return True

    try:
        if typing:
            # Wait for the rendered prompt, anchored on the glyph; fall back to a
            # quiet period if starship never draws it.
            deadline = time.monotonic() + args.prompt_timeout
            while time.monotonic() < deadline and GLYPH_BYTES not in bytes(stream):
                pump(min(time.monotonic() + 0.25, deadline), quiet=0.25)
            pump(min(time.monotonic() + 1.0, deadline), quiet=0.4)
            send(LOGICAL.encode())
        pump(time.monotonic() + args.seconds, quiet=0.5)
        # Detach the client so the stream carries its real detach sequence; the
        # analysis cuts there before any mode check.
        send(b"\x02d")
        pump(time.monotonic() + 3.0, quiet=0.3)
    finally:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        os.waitpid(pid, 0)
        os.close(fd)
    return bytes(stream)


def analyse(stream):
    """Decode the stream, cut it at the detach, and pull out what it carried."""
    text = stream.decode("utf-8", "replace")
    detach = text.find("\x1b[?1l")
    live = text if detach < 0 else text[:detach]
    return {
        "detached": detach >= 0,
        "modes": re.findall(r"\x1b\[8[hl]|\x1b\[8\$p|\x1b\[\?2501[hl]", live),
        # Hebrew and the spaces between Hebrew letters, as the row reaches the
        # screen.
        "rows": re.findall(
            r"[\u05d0-\u05ea](?:[\u05d0-\u05ea ]*[\u05d0-\u05ea])?", live
        ),
        "isolates": [f"U+{ord(c):04X}" for c in ISOLATES.findall(live)],
    }


def check(name, seen, expect):
    print(f"== {name}")
    print(
        "  mode sequences:",
        " ".join(repr(s) for s in seen["modes"]) or "none",
        "(cut at detach)" if seen["detached"] else "(no detach in stream)",
    )
    print("  hebrew rows:   ", seen["rows"])
    print("  isolates:      ", " ".join(seen["isolates"]) or "none")
    failures = []
    if "\x1b[8l" not in seen["modes"]:
        failures.append("terminal never got CSI 8 l")
    elif "\x1b[8h" in seen["modes"]:
        failures.append("CSI 8 h after CSI 8 l")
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
            stream = capture(args.tmux, pane, scratch, args, typing=name == "config")
            ok &= check(
                f"{name} (DECRPM {args.bdsm_reply or 'silent'}, expect {args.expect})",
                analyse(stream),
                args.expect,
            )
        finally:
            subprocess.run(
                [args.tmux, "-L", SOCKET, "kill-server"],
                env={**os.environ, "TMUX_TMPDIR": scratch},
                stderr=subprocess.DEVNULL,
                check=False,
            )
            shutil.rmtree(scratch)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
