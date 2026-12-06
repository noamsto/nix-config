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

## darwin

The same option set works on nix-darwin hosts, with a different trigger:
launchd daemons started through a narrow sudo rule instead of polkit. The
caller still chooses only *when*; flake and host are literals fixed at eval
time, and the deployed code is the remote default branch at that moment. This
repo never enables it; the host does.

```nix
nix-config.deploy.agentTrigger = {
  enable = true;
  flake = "github:example/nix-config"; # consuming flake, remote ref only
  user = "owner"; # the account sudo lets run the two triggers
  # host = ...;  # darwinConfigurations attr; defaults to networking.hostName
};
```

`user` is the owner (normally), not a dedicated account. `host` is the
`darwinConfigurations` attribute, and must be set when `networking.hostName` is
null (eval fails on the host assertion otherwise). The flake ref, host and user
are validated at eval time by the same rules as NixOS.

It installs two root launchd daemons that run only when kickstarted (no
`KeepAlive`, `RunAtLoad`, timer, watch path or socket):

| label | runs |
| --- | --- |
| `org.nix-config.deploy` | `darwin-rebuild switch --flake <flake>#<host> --refresh --no-update-lock-file` |
| `org.nix-config.deploy-rollback` | undo of the agent's last deploy: switch back to the generation before it |

The triggers, run as the configured `user`:

```sh
sudo -n /bin/launchctl kickstart system/org.nix-config.deploy
sudo -n /bin/launchctl kickstart system/org.nix-config.deploy-rollback
```

A drop-in, `/etc/sudoers.d/nix-config-agent-deploy`, lets `user` run exactly
these two argv lines as root without a password. `-k` (kill and restart a run),
any other verb, label or domain, and any extra argument stay denied.
`kickstart` is asynchronous: it returns once launchd has accepted the job, not
when the deploy ends, so always poll the outcome record below.

### Why root, and no trigger account

Starting a job in launchd's `system` domain needs euid 0, and macOS has no
polkit to grant one verb on one unit to a user. A dedicated *runas* account
cannot kickstart a system-domain job (that needs euid 0), so the sudo rule runs
`launchctl` as root. Sudo with an exact argv is the narrowest gate available;
root only ever runs `/bin/launchctl` with that fixed argv, and launchd then runs
the plist's fixed `ProgramArguments` with the plist's environment, never the
caller's. The module creates no account.

The *caller* (`user`) is whichever account the agent runs as. Normally that is
the owner, a Nix trusted user on darwin hosts via `darwin/base.nix`: a residual
risk, below, with the same effective gap as the NixOS owner via `@wheel`. If
agents run under their own macOS account, set `user` to that account and keep
it out of the trusted users (darwin keeps `trusted-users` in
`determinateNix.customSettings`); the module does not assert this.

### Outcome record and polling

Each daemon writes its outcome to `/var/run/nix-config-deploy/<label>`
(world-readable, cleared at boot, replaced atomically):

```text
RUN_ID=<unique per run>
PID=<pid of the run>
STATE=running
EXIT_STATUS=
```

A run writes `STATE=running` first, then replaces it with a final state:
`success` (`EXIT_STATUS=0`), `failed`, or `busy`. `busy` means another deploy
or rollback held the shared lock (exit 75): nothing was switched, retry when
idle. It is not a final failure.

A run stopped by launchd (for example a plist-changing activation unloading
it) ends either as `STATE=failed` with `EXIT_STATUS=143` (if launchd's
process-group cleanup sends SIGTERM) or as a stale `running` record with a
dead `PID` (SIGKILL). Which one happens on macOS is unverified; both read as
not-success to the poller. A stale record does not block a new run.

1. Wait, with a timeout, while the run is in flight: `STATE=running` and
   `ps -p "$PID"` succeeds (`ps` works for any user). A `running` record whose
   PID is gone is stale; do not wait for it (no file: idle).
2. Record `RUN_ID` (empty when there is no file).
3. `sudo -n /bin/launchctl kickstart system/<label>`. A non-zero exit means no
   run started: sudo refused it (wrong argv, or a password prompt that `-n`
   turned into a failure), or launchctl could not start the job (for example
   it is not loaded). Stderr says which.
4. Poll, with the same timeout, until `RUN_ID` differs from the recorded one
   and the run is no longer in flight.
5. Only then read `STATE` and `EXIT_STATUS`, from the same copy of the record
   that ended the poll. If the PID was found dead, re-read the record once and
   use that copy (the run writes its final record before it exits).

If no new record appears before the timeout, launchd could not exec the
program. If the record stays `running` with a dead PID, the run was killed.
Check `launchctl print system/<label>` (the last exit code) and the log.

The example exits 3 on timeout (in flight before the kickstart or still running
after it), 4 when the kickstart fails, 75 for `busy`, 1 for `failed`, and 0 for
`success`. There is no cancelled-job case as on NixOS. Set `label` to
`org.nix-config.deploy-rollback` for a rollback.

```sh
label=org.nix-config.deploy
record=/var/run/nix-config-deploy/$label

deadline=$(($(date +%s) + 1800))
while :; do
  rec=$(cat "$record" 2>/dev/null)
  pid=$(printf '%s\n' "$rec" | sed -n 's/^PID=//p')
  state=$(printf '%s\n' "$rec" | sed -n 's/^STATE=//p')
  if [ "$state" = running ] && [ -n "$pid" ] && ps -p "$pid" >/dev/null 2>&1; then
    if [ "$(date +%s)" -gt "$deadline" ]; then
      echo "$label busy" >&2
      exit 3
    fi
    sleep 2
    continue
  fi
  break
done
before=$(printf '%s\n' "$rec" | sed -n 's/^RUN_ID=//p')
sudo -n /bin/launchctl kickstart "system/$label" || { echo "kickstart of $label failed" >&2; exit 4; }

while :; do
  rec=$(cat "$record" 2>/dev/null)
  run_id=$(printf '%s\n' "$rec" | sed -n 's/^RUN_ID=//p')
  pid=$(printf '%s\n' "$rec" | sed -n 's/^PID=//p')
  state=$(printf '%s\n' "$rec" | sed -n 's/^STATE=//p')
  if [ -n "$run_id" ] && [ "$run_id" != "$before" ]; then
    if [ "$state" != running ]; then
      break
    fi
    if ! ps -p "$pid" >/dev/null 2>&1; then
      rec=$(cat "$record" 2>/dev/null)
      state=$(printf '%s\n' "$rec" | sed -n 's/^STATE=//p')
      break
    fi
  fi
  if [ "$(date +%s)" -gt "$deadline" ]; then
    echo "timed out waiting for $label" >&2
    exit 3
  fi
  sleep 5
done

case "$state" in
  success) exit 0 ;;
  busy) echo "$label busy: retry when idle" >&2; exit 75 ;;
  *) exit 1 ;;
esac
```

### Differences from NixOS

- A run that finds the lock held refuses with `busy` instead of waiting, so the
  record is unambiguous. A kickstart of a label that is already running is a
  no-op; poll step 1 waits that run out instead of joining it.
- Rollback binds the same way as NixOS (see [Rollback](#rollback)): the last
  deploy run only, if it moved `/nix/var/nix/profiles/system`, once, bound to
  store paths, any refusal deletes the record. It switches with
  `darwin-rebuild --switch-generation`, never `--rollback`. The undo record is
  at `/var/db/nix-config-deploy/undo` (root-only). Start it only when the
  deploy is idle; a rollback that finds the lock held records `busy`.
- Outcome comes from the record under `/var/run/nix-config-deploy/`, not from
  `systemctl`; there is no blocking start.

### Logs

`/var/log/<label>.log` for each label (stdout and stderr). launchd creates it
with its own mode; each run sets it to 0644, so the owner can read it.

### Prerequisites

The daemons run as root with `HOME=/var/root`, non-interactively, outside the
GUI session.

- Private `github:` flake: root needs its own access token in a root-owned file,
  for example `/var/root/.config/nix/nix.conf`, mode 0600. Never `!include` a
  file the owner can write: that hands the owner's account root's Nix
  configuration. Never embed credentials in the flake URL.
- `git+ssh://` refs: root needs an SSH key, and the git host's key must already
  be in root's known_hosts.
- Privacy gates. A kickstarted job does not inherit the terminal's App
  Management or Full Disk Access grants, and nix-darwin's activation aborts
  when it cannot update `/Applications/Nix Apps` or create or delete users.
  Before building, the deploy probes each `/Applications/Nix Apps/*.app` and
  refuses before the profile moves, logging `agent-deploy: cannot manage
  /Applications/Nix Apps from a launchd daemon (App Management); switch
  interactively (see docs/agent-deploy.md, darwin prerequisites)`. Its record ends
  `STATE=failed`, with no undo recorded. Rollback runs the same probe; a
  failing probe refuses and keeps the undo record, since the gate is transient.
  Recognise a gate failure by that line, or by nix-darwin's own
  `permission denied when trying to update apps` or user-permission message in
  the log.
- A host is deployable when it has no Nix-managed `.app` bundles in
  `/Applications/Nix Apps` and the deploy creates or deletes no users. Otherwise
  a change needs an interactive switch, or the owner grants App Management to
  `/bin/bash`. That grant covers every launchd job run through `/bin/bash`, a
  broadening the owner must accept, and that it covers the launcher's children
  is unverified. Do not grant Full Disk Access to `/bin/bash`: a deploy that
  creates or deletes users needs an interactive switch.
- User changes have no pre-check: `darwin-rebuild` moves the profile before
  `activate` runs its checks, so a user-permission abort leaves the profile on a
  generation that never activated, and the deploy records an undo. After such a
  failure kickstart the rollback. A config that creates or deletes users needs
  an interactive switch.

### Residual risks

Accepted, and mostly owner decisions:

- **Trusted owner.** The caller is a Nix trusted user on darwin, so the owner's
  account, and any agent running as it, could already plant unsigned store paths
  that a root switch then activates. Interactive switches already allow that;
  the trigger lets an agent pick the moment. Narrowing `trusted-users` closes
  it and is the consumer's call.
- **Manual switch not locked.** A manual `darwin-rebuild switch` does not take
  the lock; do not switch by hand while a deploy or rollback runs.
- **Plist-changing releases.** A release that changes either plist (label, log
  path, a new key), or removes the daemons by disabling the feature, makes
  nix-darwin `launchctl unload` the running job during its own activation: the
  run is stopped (`STATE=failed` with `EXIT_STATUS=143` if the process-group
  cleanup sends SIGTERM, a stale `running` record if SIGKILL; which one is
  unverified, both read as not-success to the poller), leaving a half-activated system and no undo
  record. Apply such a release with a manual switch.
- **sudoers last match wins.** A host's own drop-in that sorts after
  `nix-config-agent-deploy` and grants the owner a password rule for `ALL`
  re-adds a prompt for the triggers. Keep such drop-ins sorting earlier.
- **Touch ID.** Where the host enables Touch ID for sudo, an agent's interactive
  `sudo` (anything but the two NOPASSWD commands) shows the owner a fingerprint
  prompt; touch only for commands you started.
- **The user chooses when, not what**, as D6 above: whoever can push to the
  remote default branch can already ship code.
