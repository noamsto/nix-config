# Behaviour check for the darwin agent deploy and rollback scripts: runs the
# real store scripts on Linux against a fake profile tree and a stub
# darwin-rebuild, so no darwin tool or system path is ever touched.
{pkgs}: let
  flake = "github:example/nix-config";
  host = "example-darwin";

  gen = name:
    pkgs.runCommand "gen-${name}" {} ''
      mkdir $out
      cat > $out/activate <<'ACT'
      #!${pkgs.runtimeShell}
      echo ${name} >> "$TEST_ROOT/activated"
      ACT
      chmod +x $out/activate
    '';
  genA = gen "A";
  genB = gen "B";
  genC = gen "C";

  darwinRebuild = pkgs.writeShellScript "darwin-rebuild-stub" ''
    touch "$TEST_ROOT/called"
    profiles="$TEST_ROOT/profiles"
    activate() {
      ln -sfn "$1" "$profiles/system"
      "$profiles/system/activate"
    }
    case "$1" in
    switch)
      want="switch --flake ${flake}#${host} --refresh --no-update-lock-file"
      if [ "$*" != "$want" ]; then
        echo "unexpected argv: $*" >&2
        exit 99
      fi
      mode=$(cat "$TEST_ROOT/mode")
      case "$mode" in
      noop) exit 0 ;;
      hang)
        sleep 2
        exit 0
        ;;
      fail-before) exit 1 ;;
      move | fail-after)
        n=$(ls "$profiles" | sed -n 's/^system-\([0-9]*\)-link$/\1/p' | sort -n | tail -n 1)
        n=$((n + 1))
        ln -s ${genC} "$profiles/system-$n-link"
        activate "system-$n-link"
        [ "$mode" = move ] || exit 1
        ;;
      *)
        echo "unknown mode: $mode" >&2
        exit 99
        ;;
      esac
      ;;
    --switch-generation)
      [ "$#" -eq 2 ] || exit 99
      activate "system-$2-link"
      ;;
    *)
      echo "unexpected argv: $*" >&2
      exit 99
      ;;
    esac
  '';

  scripts = import ./agent-deploy-scripts.nix {
    inherit pkgs darwinRebuild flake host;
    inherit (pkgs) lib;
    paths = {
      profiles = "$TEST_ROOT/profiles";
      stateDir = "$TEST_ROOT/state";
      runDir = "$TEST_ROOT/run";
      logDir = "$TEST_ROOT/log";
      apps = "$TEST_ROOT/apps";
      owner = null;
    };
  };
in
  pkgs.runCommand "darwin-agent-deploy-scripts" {
    nativeBuildInputs = [pkgs.coreutils pkgs.flock];
  } ''
    set -eu -o pipefail
    export TEST_ROOT=$PWD/root
    errfile=$PWD/err
    deploy_script=${scripts.deploy}
    rollback_script=${scripts.rollback}
    : ${genA} ${genB} ${genC}

    reset() {
      if [ -d "$TEST_ROOT" ]; then
        chmod -R u+w "$TEST_ROOT"
        rm -rf "$TEST_ROOT"
      fi
      mkdir -p "$TEST_ROOT/profiles"
      ln -s ${genA} "$TEST_ROOT/profiles/system-1-link"
      ln -s ${genB} "$TEST_ROOT/profiles/system-2-link"
      ln -s system-2-link "$TEST_ROOT/profiles/system"
    }

    fail() {
      echo "FAIL (scenario $scenario): $*" >&2
      [ ! -s "$errfile" ] || sed 's/^/  stderr: /' "$errfile" >&2
      exit 1
    }

    rc=0
    run() {
      rc=0
      "$@" 2>"$errfile" || rc=$?
    }
    deploy() { echo "$1" > "$TEST_ROOT/mode"; run "$deploy_script"; }
    undo() { run "$rollback_script"; }

    field() { sed -n "s/^$2=//p" "$1"; }
    expect() {
      [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"
    }
    outcome() {
      expect "exit code" "$rc" "$2"
      expect "STATE" "$(field "$TEST_ROOT/run/$1" STATE)" "$3"
      expect "EXIT_STATUS" "$(field "$TEST_ROOT/run/$1" EXIT_STATUS)" "$2"
    }
    system() { readlink "$TEST_ROOT/profiles/system"; }
    has_undo() { [ -e "$TEST_ROOT/state/undo" ]; }
    expect_undo() { has_undo || fail "undo record missing"; }
    expect_no_undo() { ! has_undo || fail "undo record present"; }
    last_activated() { tail -n 1 "$TEST_ROOT/activated"; }
    expect_err() {
      grep -q -- "$1" "$errfile" || fail "stderr lacks '$1'"
    }
    expect_not_called() {
      [ ! -e "$TEST_ROOT/called" ] || fail "darwin-rebuild ran: $1"
    }
    d=org.nix-config.deploy
    r=org.nix-config.deploy-rollback

    scenario=1
    reset
    deploy move
    outcome $d 0 success
    run_id=$(field "$TEST_ROOT/run/$d" RUN_ID)
    case "$(field "$TEST_ROOT/run/$d" PID)" in
    "" | *[!0-9]*) fail "PID is not numeric" ;;
    esac
    expect "PRE" "$(field "$TEST_ROOT/state/undo" PRE)" system-2-link
    expect "POST" "$(field "$TEST_ROOT/state/undo" POST)" system-3-link
    undo
    outcome $r 0 success
    expect "system" "$(system)" system-2-link
    expect "activated" "$(last_activated)" B
    expect_no_undo
    undo
    outcome $r 1 failed
    expect_err "nothing to undo"
    deploy noop
    [ "$(field "$TEST_ROOT/run/$d" RUN_ID)" != "$run_id" ] || fail "RUN_ID did not change"

    scenario=2
    reset
    mkdir -p "$TEST_ROOT/state"
    echo stale > "$TEST_ROOT/state/undo"
    deploy noop
    outcome $d 0 success
    expect_no_undo
    expect "system" "$(system)" system-2-link

    scenario=3
    reset
    deploy fail-before
    outcome $d 1 failed
    expect_no_undo

    scenario=4
    reset
    deploy fail-after
    outcome $d 1 failed
    expect_undo
    undo
    outcome $r 0 success
    expect "system" "$(system)" system-2-link
    expect_no_undo

    scenario=5
    reset
    deploy move
    ln -sfn system-1-link "$TEST_ROOT/profiles/system"
    rm -f "$TEST_ROOT/called"
    undo
    outcome $r 1 failed
    expect_err "refusing: the system profile is"
    expect_no_undo
    expect_not_called "refused rollback"
    expect "system" "$(system)" system-1-link

    scenario=6
    reset
    deploy move
    ln -sfn ${genC} "$TEST_ROOT/profiles/system-2-link"
    rm -f "$TEST_ROOT/called"
    undo
    outcome $r 1 failed
    expect_err "is no longer"
    expect_no_undo
    expect_not_called "refused rollback"
    reset
    deploy move
    rm "$TEST_ROOT/profiles/system-2-link"
    rm -f "$TEST_ROOT/called"
    undo
    outcome $r 1 failed
    expect_err "is gone"
    expect_no_undo
    expect_not_called "refused rollback"

    scenario=7
    reset
    deploy move
    printf 'PRE=../x\nPRE_PATH=%s\nPOST=system-3-link\nPOST_PATH=%s\n' ${genB} ${genC} > "$TEST_ROOT/state/undo"
    rm -f "$TEST_ROOT/called"
    undo
    outcome $r 1 failed
    expect_err "malformed record"
    expect_no_undo
    expect_not_called "malformed record"

    scenario=8
    reset
    mkdir -p "$TEST_ROOT/state"
    exec 8>>"$TEST_ROOT/state/lock"
    flock -n 8
    deploy move
    outcome $d 75 busy
    expect_not_called "lock held"
    expect "system" "$(system)" system-2-link
    exec 8>&-
    deploy move
    outcome $d 0 success

    scenario=9
    reset
    mkdir -p "$TEST_ROOT/apps/X.app"
    chmod a-w "$TEST_ROOT/apps/X.app"
    if touch "$TEST_ROOT/apps/X.app/.DS_Store" 2>/dev/null; then
      echo "sandbox user bypasses file permissions; scenario 9 cannot run" >&2
      exit 1
    fi
    mkdir -p "$TEST_ROOT/state"
    echo stale > "$TEST_ROOT/state/undo"
    deploy move
    outcome $d 1 failed
    expect_err "App Management"
    expect_no_undo
    expect_not_called "failing app probe"
    chmod u+w "$TEST_ROOT/apps/X.app"
    deploy move
    outcome $d 0 success
    expect_undo
    rm "$TEST_ROOT/apps/X.app/.DS_Store"
    chmod a-w "$TEST_ROOT/apps/X.app"
    rm -f "$TEST_ROOT/called"
    undo
    outcome $r 1 failed
    expect_err "App Management"
    expect_undo
    expect_not_called "failing app probe"

    scenario=10
    reset
    mkdir -p "$TEST_ROOT/log"
    : > "$TEST_ROOT/log/$d.log"
    chmod 0600 "$TEST_ROOT/log/$d.log"
    deploy noop
    expect "log mode" "$(stat -c %a "$TEST_ROOT/log/$d.log")" 644

    scenario=11
    reset
    echo hang > "$TEST_ROOT/mode"
    "$deploy_script" 2>"$errfile" &
    pid=$!
    for _ in $(seq 100); do
      [ -e "$TEST_ROOT/called" ] && break
      sleep 0.1
    done
    [ -e "$TEST_ROOT/called" ] || fail "deploy never reached darwin-rebuild"
    kill -TERM "$pid"
    rc=0
    wait "$pid" || rc=$?
    outcome $d 143 failed

    touch $out
  ''
