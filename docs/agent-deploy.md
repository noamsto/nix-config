# Agent-triggered deploy

One named user can start a root deploy of the host's own configuration without
a password and without any say over what gets deployed. The deployed code is
whatever the consuming flake's remote default branch holds when the unit runs.

## Enable (host side, opt-in)

```nix
nix-config.deploy.agentTrigger = {
  enable = true;
  flake = "github:example/nix-config"; # consuming flake, remote ref only
  user = "agent"; # the only user allowed to trigger
  # host = ...;  # defaults to networking.hostName (flake attr under nixosConfigurations)
};
```

The module is inert unless enabled. It adds two root oneshot units and a polkit
rule allowing `user` to *start* exactly these two, nothing else:

| unit | runs |
| --- | --- |
| `nixos-deploy.service` | `nixos-rebuild switch --flake <flake>#<host> --refresh --no-update-lock-file` |
| `nixos-deploy-rollback.service` | undo of the agent's last deploy: switch back to the generation before it |

There is no timer, no `wantedBy`, no argument or environment the caller can
pass. `stop`, `restart`, `kill`, `reset-failed`, `set-property` and every other
verb on these units, and `start` of any other unit, stay denied. The flake ref
is validated at eval time (`github:`, `git+https://`, `git+ssh://` only; no
query, no `#`, no credentials in the URL).

`--no-update-lock-file` makes a deploy fail when the remote `flake.lock` is
stale or lacks an input, instead of resolving an unreviewed input tip. Deploy,
rollback and `nixos-upgrade` serialize on one root-only lock, so those three
never overlap: a start while another of them runs waits for it, and the run
shows `activating` meanwhile. A manual `nixos-rebuild switch` or `nh os switch`
by the owner does not take the lock; do not switch by hand while either unit is
`activating`, or the manual switch could be recorded as the agent's deploy.

## Deploy (primary path: blocking)

```sh
systemctl start nixos-deploy
```

Waits for the job; exit code is non-zero if the deploy failed. Each run, failed
or not, then writes its outcome to `/run/nixos-deploy/nixos-deploy`
(world-readable, no root or group membership needed):

```text
INVOCATION_ID=<this run's id>
SERVICE_RESULT=success
EXIT_CODE=exited
EXIT_STATUS=0
```

Do not read the outcome from `systemctl show -p Result`: systemd unloads the
unit after a successful run, so `Result`, `ExecMainStatus` and `InvocationID`
then read as defaults. A failed unit stays loaded, so `systemctl --failed` and
`systemctl show` still describe a failed run.

Caveat: a start issued while a run is already in flight joins that run (no new
invocation), and that run may have fetched an older branch tip, so commits
merged after it began are not included. If that matters, wait for the unit to
be idle first (step 1 below), then start.

## Deploy (`--no-block` polling protocol)

Use this when the caller cannot hold a call open. A queued start job may still
be waiting for `network-online.target`, so `ActiveState` is `inactive` and the
status file still holds the previous run: never read it right after the start.

1. Wait, with a timeout, until the unit is idle: `systemctl show -P Job <unit>`
   is empty and `ActiveState` is `inactive` or `failed`. A run already in
   flight is waited out, never joined.
2. Record `INVOCATION_ID` from `/run/nixos-deploy/nixos-deploy` (no file: none
   yet).
3. `systemctl start --no-block nixos-deploy`. A non-zero exit means the start
   was refused (polkit, for instance): no job was queued.
4. Poll, with the same timeout, until the unit is idle and the file's
   `INVOCATION_ID` differs from the recorded one.
5. Only then read the file: `SERVICE_RESULT=success` and `EXIT_STATUS=0` mean
   it deployed.

If `Job` is empty, the unit is settled and the file's `INVOCATION_ID` is
unchanged, the queued job was cancelled before it ran (job-mode `flush`, a
conflicting job, shutdown): that is not a run and not a success. Start again or
report it.

The example exits 2 for a cancelled job, 3 on timeout (busy before the start or
still running after it), 4 when the start is refused, and otherwise with the
outcome of the run.

```sh
unit=nixos-deploy
status=/run/nixos-deploy/$unit
prop() { systemctl show -P "$1" "$unit"; }
field() { sed -n "s/^$1=//p" "$status" 2>/dev/null; }
idle() { [ -z "$(prop Job)" ] && case "$(prop ActiveState)" in inactive | failed) true ;; *) false ;; esac; }

deadline=$(($(date +%s) + 1800))
until idle; do
  if [ "$(date +%s)" -gt "$deadline" ]; then
    echo "$unit busy" >&2
    exit 3
  fi
  sleep 2
done
before=$(field INVOCATION_ID)
systemctl start --no-block "$unit" || { echo "start of $unit refused" >&2; exit 4; }

while ! { idle && [ "$(field INVOCATION_ID)" != "$before" ]; }; do
  if idle && [ "$(field INVOCATION_ID)" = "$before" ]; then
    echo "deploy job cancelled before it ran" >&2
    exit 2
  fi
  if [ "$(date +%s)" -gt "$deadline" ]; then
    echo "timed out waiting for $unit" >&2
    exit 3
  fi
  sleep 5
done

[ "$(field SERVICE_RESULT)" = success ] && [ "$(field EXIT_STATUS)" = 0 ]
```

## Rollback

```sh
systemctl start nixos-deploy-rollback
```

Only when `nixos-deploy` is idle (step 1 above: `Job` empty and `ActiveState`
`inactive` or `failed`; a queued deploy job still shows `inactive`). Switches
are serialized, so a rollback started during another switch waits for it, but
the order still matters: a rollback queued behind a deploy undoes it, and a
deploy queued behind a rollback re-activates the newer generation.

The rollback is not `nixos-rebuild switch --rollback`. Each deploy run first
drops the previous record, then, if it moved the system profile, records the
generation and its store path before and after it (root-only, under
`/var/lib/nixos-deploy/`). The rollback undoes the last deploy run, only if
that run moved the system profile, once, and only while the system is still
exactly what that deploy produced. It is bound to store paths, not generation
numbers, which Nix reuses after deletions. A deploy that moved the profile and
then failed to activate is recorded, so it can be undone the same way.

The rollback fails, leaving the system as it is, when:

- no deploy is recorded, including after a failed or no-op deploy that did not
  move the profile;
- the record was already used;
- the owner has switched since;
- the earlier generation was garbage-collected (by a periodic `nh clean`, for
  instance).

A refused undo deletes the record, so it cannot be retried later.

Its outcome lands in `/run/nixos-deploy/nixos-deploy-rollback`, read and polled
the same way: a refused undo reads `SERVICE_RESULT=exit-code`, and the reason
is in the journal for readers with journal access.

A deploy's `SERVICE_RESULT=exit-code` covers both a run that never switched and
a failed activation after the profile already moved. To tell them apart, compare
`readlink /nix/var/nix/profiles/system` (world-readable) before and after the
run: if it changed, the profile moved and the rollback can undo it.

## Logs

`journalctl -u nixos-deploy` needs membership of `systemd-journal` (or `adm`).
The module adds no group; the host decides whether the agent gets one. Without
it, rely on the status file under `/run/nixos-deploy/` and the exit code of the
blocking start.

## Prerequisites for a private consuming flake

The deploy runs as root with `HOME=/root`, non-interactively, and reads the
flake and its inputs itself:

- `github:` refs: set `nix-config.nix.accessTokensFile` so root's Nix has a
  token.
- `git+ssh://` refs: root needs an SSH key, and the git host's key must already
  be in known_hosts (a first-contact host-key prompt fails non-interactively).
- Never embed credentials in the flake URL: they would land in the
  world-readable unit file and store. Give root an access token or SSH key
  instead. The eval check rejects any `user@` on `git+https://` and
  `user:token@` on `git+ssh://`.

## The trusted-user rule

`user` must not be a Nix trusted user and must not be `root`. A trusted user can
write unsigned store paths, so it could pre-populate the exact outputs the root
deploy would substitute and activate; the "trigger but cannot choose" guarantee
would not hold. Eval fails when `user` is named in `nix.settings.trusted-users`
or belongs, by primary group, `extraGroups` or `users.groups.<g>.members`, to a
group listed there as `@group` (this repo sets `@wheel`). A `"*"` entry fails
for every user. There is no bypass option.

Consequence: this repo also sets `allowed-users = [ "@wheel" ]`, so taking the
agent out of wheel also removes its Nix daemon access. The deploy itself does
not need it (it runs as root). Narrowing `trusted-users` instead is the
consumer's call.

## Residual risks

Accepted, and mostly owner decisions:

- **D3, ordering of agent-issued starts.** Deploy, rollback and `nixos-upgrade`
  serialize on one root-only lock held for the whole deploy or undo, so those
  three never overlap. A manual `nixos-rebuild switch` or `nh os switch` by the
  owner does not take the lock: do not switch by hand while either unit is
  `activating`, since a concurrent manual switch could be recorded as the
  agent's deploy. The order in which the agent queues deploy and rollback
  remains the caller's job: start rollback only when `nixos-deploy` is idle.
- **D6, the user chooses when, not what.** The deployed code is the remote
  default branch at that moment. Whoever can push there can already ship code;
  branch protection upstream is the control that matters. The rollback cannot
  reach older generations: it undoes only the agent's own last deploy, once.
- **D7, job modes.** systemd gives polkit only `unit` and `verb`, never the job
  mode, so every mode of `start` is allowed on the two units.
  - `isolate` is refused (`AllowIsolate=` is off); `restart-dependencies` finds
    nothing depending on the units (their only dependency is
    `network-online.target`); the other modes affect only these two units' jobs.
  - `flush` cancels every installed job on the system, running or waiting,
    including an in-progress shutdown or boot transaction. It is a residual of
    the polkit trigger (polkit sees only unit and verb) and cannot be blocked
    there.
  - `replace-irreversibly` makes the deploy's start job immune to later
    conflicting jobs (a queued shutdown waits for the run), and `StartUnitReplace`
    can cancel another unit's queued job when it starts one of the two units.
- **D8, `trusted-users` set outside `nix.settings` is invisible.** The eval check
  reads only `nix.settings.trusted-users`. A `trusted-users` line in
  `nix.extraOptions` or an included file defeats the rule unnoticed; keep it out.
- The real `nixos-rebuild --flake` honours the flake's `nixConfig` only with
  `accept-flake-config`; the module leaves it at the default (false), so the
  flake cannot add trusted substituters or post-build hooks.
