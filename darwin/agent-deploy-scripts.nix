# Store scripts behind the agent-triggered darwin deploy and rollback daemons.
# Paths are overridable so the Linux behaviour check runs these exact scripts
# against a fake profile tree; every path is interpolated inside double quotes,
# so a test may pass a shell expression such as `$TEST_ROOT/profiles`.
{
  pkgs,
  lib,
  darwinRebuild,
  flake,
  host,
  paths ? {},
}: let
  p =
    {
      profiles = "/nix/var/nix/profiles";
      stateDir = "/var/db/nix-config-deploy";
      runDir = "/var/run/nix-config-deploy";
      logDir = "/var/log";
      apps = "/Applications/Nix Apps";
      owner = "root:wheel";
    }
    // paths;

  ownDir = dir: mode:
    ''
      install -d -m ${mode} "${dir}"
    ''
    + lib.optionalString (p.owner != null) ''
      chown "${p.owner}" "${dir}"
      chmod ${mode} "${dir}"
    '';

  prelude = label: ''
    set -eu
    export PATH=${lib.makeBinPath [pkgs.coreutils pkgs.flock pkgs.gnused]}:/usr/bin:/bin

    # launchd creates the log with its own mode; the owner must be able to read it.
    log="${p.logDir}/${label}.log"
    if [ -e "$log" ]; then
      chmod 0644 "$log"
    fi

    ${ownDir p.runDir "0755"}${ownDir p.stateDir "0700"}
    run_id="$(date +%s)-$$"
    record() {
      tmp=$(mktemp "${p.runDir}/.${label}.XXXXXX")
      printf 'RUN_ID=%s\nPID=%s\nSTATE=%s\nEXIT_STATUS=%s\n' "$run_id" "$$" "$1" "$2" > "$tmp"
      chmod 0644 "$tmp"
      mv -f "$tmp" "${p.runDir}/${label}"
    }
    state_override=
    record running ""
    trap 'set -- "$?"
      if [ -n "$state_override" ]; then record "$state_override" "$1"
      elif [ "$1" -eq 0 ]; then record success "$1"
      else record failed "$1"; fi' EXIT
    # Without these the EXIT trap sees the last command's 0 after a signal;
    # a stopped job's run is signalled through launchd's process-group cleanup.
    trap 'exit 143' TERM
    trap 'exit 130' INT
    trap 'exit 129' HUP

    # Deploy and rollback must not switch concurrently. The lock is created
    # root-only (umask 077) so no other uid can open and hold it. A held lock
    # refuses instead of waiting: kickstart is asynchronous, so the caller polls
    # the outcome record either way and a recorded busy is unambiguous.
    umask 077
    exec 9>>"${p.stateDir}/lock"
    umask 022
    flock -n 9 || {
      echo "agent-deploy: another deploy or rollback is running; retry when idle" >&2
      state_override=busy
      exit 75
    }

    # Mirrors nix-darwin's ensureAppManagement: outside the Aqua session
    # activation aborts when it cannot touch the current Nix app bundles.
    probe_apps() {
      for b in "${p.apps}"/*.app; do
        [ -d "$b" ] || continue
        if ! touch "$b/.DS_Store" 2>/dev/null; then
          echo "agent-deploy: cannot manage /Applications/Nix Apps from a launchd daemon (App Management); switch interactively (see docs/agent-deploy.md, darwin prerequisites)" >&2
          return 1
        fi
      done
    }

    profiles="${p.profiles}"
    undo_record="${p.stateDir}/undo"
  '';

  mkScript = name: text:
    pkgs.writeTextFile {
      inherit name;
      executable = true;
      text = ''
        #!${pkgs.runtimeShell}
        ${text}
      '';
      checkPhase = "${pkgs.stdenv.shellDryRun} $target";
    };
in {
  # Runs the deploy and, when it moved the system profile, records the link and
  # store path before and after so the rollback can undo exactly this deploy.
  # The old record goes first: a failed, refused or no-op run must leave nothing
  # to undo, not an earlier deploy. A failed activation after the profile moved
  # is recorded too. darwin-rebuild runs as a child, never exec'd, so the EXIT
  # trap records the outcome.
  deploy = mkScript "nix-config-deploy-run" ''
    ${prelude "org.nix-config.deploy"}
    rm -f "$undo_record"
    probe_apps || exit 1
    pre=$(readlink "$profiles/system" || true)
    pre_path=$(readlink -f "$profiles/system" || true)
    status=0
    "${darwinRebuild}" switch --flake "${flake}#${host}" --refresh --no-update-lock-file || status=$?
    post=$(readlink "$profiles/system" || true)
    post_path=$(readlink -f "$profiles/system" || true)
    if [ -n "$pre" ] && [ -n "$post" ] && [ "$pre" != "$post" ]; then
      tmp=$(mktemp "$undo_record.XXXXXX")
      printf 'PRE=%s\nPRE_PATH=%s\nPOST=%s\nPOST_PATH=%s\n' "$pre" "$pre_path" "$post" "$post_path" > "$tmp"
      mv -f "$tmp" "$undo_record"
    fi
    exit "$status"
  '';

  # Repeated `--rollback` would walk back to any retained generation; the undo
  # is bound to the agent's own last deploy, once, while it is still current.
  # Nix reuses generation numbers after deletions, so the store paths bind it,
  # and a record refused once can never become valid again. A failing app probe
  # keeps the record: that gate is transient.
  rollback = mkScript "nix-config-deploy-undo" ''
    ${prelude "org.nix-config.deploy-rollback"}
    if [ ! -e "$undo_record" ]; then
      echo "nothing to undo: no recorded agent deploy" >&2
      exit 1
    fi
    probe_apps || exit 1
    refuse() {
      echo "$1" >&2
      rm -f "$undo_record"
      exit 1
    }
    field() { sed -n "s/^$1=//p" "$undo_record"; }
    pre=$(field PRE)
    pre_path=$(field PRE_PATH)
    post=$(field POST)
    post_path=$(field POST_PATH)
    link='^system-[0-9]+-link$'
    store='^${builtins.storeDir}/[a-z0-9]{32}-[^/]+$'
    if ! [[ $pre =~ $link && $post =~ $link && $pre_path =~ $store && $post_path =~ $store ]]; then
      refuse "malformed record $undo_record"
    fi
    cur=$(readlink "$profiles/system" || true)
    cur_path=$(readlink -f "$profiles/system" || true)
    if [ "$cur" != "$post" ] || [ "$cur_path" != "$post_path" ]; then
      refuse "refusing: the system profile is $cur ($cur_path), not the agent's deploy $post ($post_path)"
    fi
    if [ ! -e "$profiles/$pre" ]; then
      refuse "generation $pre is gone"
    fi
    if [ "$(readlink -f "$profiles/$pre")" != "$pre_path" ]; then
      refuse "generation $pre is gone: it is no longer $pre_path"
    fi
    # Consumed before switching, so a failed activation cannot be undone again.
    rm -f "$undo_record"
    gen=''${pre#system-}
    gen=''${gen%-link}
    status=0
    "${darwinRebuild}" --switch-generation "$gen" || status=$?
    exit "$status"
  '';
}
