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
| `nixos-deploy.service` | `nixos-rebuild switch --flake <flake>#<host> --refresh` |
| `nixos-deploy-rollback.service` | `nixos-rebuild switch --rollback` |

There is no timer, no `wantedBy`, no argument or environment the caller can
pass. `stop`, `restart`, `kill`, `reset-failed`, `set-property` and every other
verb on these units, and `start` of any other unit, stay denied. The flake ref
is validated at eval time (`github:`, `git+https://`, `git+ssh://` only; no
query, no `#`, no credentials in the URL).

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

1. Wait until `Job` is empty and `ActiveState` is `inactive` or `failed`. A run
   already in flight is waited out, never joined.
2. Record `INVOCATION_ID` from `/run/nixos-deploy/nixos-deploy` (no file: none
   yet).
3. `systemctl start --no-block nixos-deploy`.
4. Poll until `Job` is empty, `ActiveState` is `inactive` or `failed`, and the
   file's `INVOCATION_ID` differs from the recorded one. Poll with a timeout.
5. Only then read the file: `SERVICE_RESULT=success` and `EXIT_STATUS=0` mean
   it deployed.

If `Job` is empty, the unit is settled and the file's `INVOCATION_ID` is
unchanged, the queued job was cancelled before it ran (job-mode `flush`, a
conflicting job, shutdown): that is not a run and not a success. Start again or
report it.

```sh
unit=nixos-deploy
status=/run/nixos-deploy/$unit
prop() { systemctl show -P "$1" "$unit"; }
field() { sed -n "s/^$1=//p" "$status" 2>/dev/null; }
idle() { [ -z "$(prop Job)" ] && case "$(prop ActiveState)" in inactive | failed) true ;; *) false ;; esac; }

until idle; do sleep 2; done
before=$(field INVOCATION_ID)
systemctl start --no-block "$unit"

deadline=$(($(date +%s) + 1800))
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

Only when `nixos-deploy` is inactive (`systemctl is-active nixos-deploy` prints
`inactive` or `failed`) and not while `nixos-upgrade` is active: a deploy that
finishes after a rollback re-activates the newer generation and undoes it.
Each start rolls back one more generation. Its outcome lands in
`/run/nixos-deploy/nixos-deploy-rollback`, read and polled the same way.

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
- Never put a token in the flake ref: it would land in a world-readable store
  path. The eval check rejects `user:token@`.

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

- **D3, no `Conflicts=` between the units.** Serialisation is per unit only.
  `switch-to-configuration`'s lock covers activation, but `nixos-rebuild` sets
  the system profile before it, and `nixos-upgrade` (Sunday 03:00) switches
  under a different lock. An overlap can leave the boot-default and the active
  generation different. Do not start a deploy or rollback while `nixos-upgrade`
  is active.
- **D6, the user chooses when, not what.** The deployed code is the remote
  default branch at that moment. Whoever can push there can already ship code;
  branch protection upstream is the control that matters. Repeated rollback
  starts walk back through every retained generation, including ones the owner
  built locally from an uncommitted checkout: the user picks among old
  generations and cannot create one.
- **D7, job modes.** systemd gives polkit only `unit` and `verb`, never the job
  mode, so every mode of `start` is allowed on the two units.
  - `isolate` is refused (`AllowIsolate=` is off); `restart-dependencies` finds
    nothing depending on the units (their only dependency is
    `network-online.target`); the other modes affect only these two units' jobs.
  - `flush` cancels every queued job on the system, a pending shutdown
    included, and cannot be blocked through polkit.
  - `replace-irreversibly` makes the deploy's start job immune to later
    conflicting jobs (a queued shutdown waits for the run), and `StartUnitReplace`
    can cancel another unit's queued job when it starts one of the two units.
- **D8, `trusted-users` set outside `nix.settings` is invisible.** The eval check
  reads only `nix.settings.trusted-users`. A `trusted-users` line in
  `nix.extraOptions` or an included file defeats the rule unnoticed; keep it out.
- **D9, no `--no-update-lock-file`.** The command line is fixed, so a stale or
  incomplete remote `flake.lock` resolves its inputs in memory at deploy time.
  Owner decision.
- The real `nixos-rebuild --flake` honours the flake's `nixConfig` only with
  `accept-flake-config`; the module leaves it at the default (false), so the
  flake cannot add trusted substituters or post-build hooks.
