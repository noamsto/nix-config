# Drives the polkit-gated nixos-deploy units as the configured user, another
# user and root, against stub ExecStarts: only `start` of the two units may be
# allowed, and the documented polling protocol must report the new run. The
# `undo` node keeps the real units with a fake nixos-rebuild, so the rollback
# can only undo the agent's own last deploy.
{pkgs}: let
  inherit (pkgs) lib;

  feature = {
    imports = [../../options.nix ./agent-deploy.nix];

    networking.hostName = "vmhost";

    users.users.agent.isNormalUser = true;
    users.users.mallory.isNormalUser = true;

    nix-config.deploy.agentTrigger = {
      enable = true;
      flake = "github:example/nix-config";
      user = "agent";
    };
  };

  # The real ExecStart would run nixos-rebuild; the stubs record who ran them
  # and can be held in flight or made to fail by touching a marker file.
  stub = name:
    lib.mkForce "${pkgs.writeShellScript "stub-${name}" ''
      echo "$(${pkgs.coreutils}/bin/id -u) ${name}" >> /run/stub-runs
      while [ -e /run/stub-hold ]; do ${pkgs.coreutils}/bin/sleep 0.2; done
      if [ -e /run/stub-fail ]; then exit 1; fi
    ''}";
in
  pkgs.testers.runNixOSTest {
    name = "agent-deploy";

    # No core module and no polkit.enable here: the module must enable polkit
    # itself, or every unprivileged manage-units call is refused.
    nodes.machine = {...}: {
      imports = [feature];

      systemd.services = {
        nixos-deploy.serviceConfig.ExecStart = stub "nixos-deploy";
        nixos-deploy-rollback.serviceConfig.ExecStart = stub "nixos-deploy-rollback";

        # Shares only network-online.target with the deploy units; nothing may
        # tie it to them, or restart-dependencies could restart it.
        canary = {
          wantedBy = ["multi-user.target"];
          wants = ["network-online.target"];
          after = ["network-online.target"];
          serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
        };
      };
    };

    # Nix links a new generation only when its path differs from the newest
    # one, so each fake deploy points the profile at a fresh store path.
    nodes.undo = {config, ...}: {
      imports = [feature];

      system.build.nixos-rebuild = lib.mkForce (pkgs.writeShellScriptBin "nixos-rebuild" ''
        set -eu
        echo "$*" >> /run/fake-rebuild-runs
        if [ -e /run/fake-rebuild-fail ]; then exit 1; fi
        out=$(${pkgs.coreutils}/bin/mktemp -d)
        ${pkgs.coreutils}/bin/date +%s%N > "$out/deploy"
        ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --set "$(${config.nix.package}/bin/nix-store --add "$out/deploy")"
      '');

      # The test framework drops switch-to-configuration by default; the undo
      # activates the restored generation with it, as on a real host.
      system.switch.enable = true;
      # grub-install refuses the VM's unpartitioned ext2 disk ("will not
      # proceed with blocklists"); without a boot loader the switch only warns.
      boot.loader.grub.enable = false;
    };

    testScript = ''
      DEPLOY = "nixos-deploy.service"
      ROLLBACK = "nixos-deploy-rollback.service"
      UNITS = [DEPLOY, ROLLBACK]
      SETTLED = ("inactive", "failed")
      REFUSALS = ("Access denied", "Interactive authentication required")

      # Without a polkit agent and tty, a refused call fails non-interactively.
      VERBS = [
          "systemctl stop {unit}",
          "systemctl restart {unit}",
          "systemctl try-restart {unit}",
          "systemctl reload-or-restart {unit}",
          "systemctl kill {unit}",
          "systemctl reset-failed {unit}",
          "systemctl freeze {unit}",
          "systemctl thaw {unit}",
          "systemctl clean {unit}",
          "systemctl set-property --runtime {unit} CPUWeight=100",
      ]


      start_all()


      def run(user, cmd):
          return machine.execute(f"runuser -u {user} -- {cmd} 2>&1")


      def succeeds(user, cmd):
          return machine.succeed(f"runuser -u {user} -- {cmd}")


      def refused(user, cmd):
          status, out = run(user, cmd)
          assert status != 0, f"{cmd!r} as {user} succeeded: {out}"
          assert any(r in out for r in REFUSALS), f"{cmd!r} as {user}: {out}"


      def stub_runs():
          return machine.succeed("cat /run/stub-runs").splitlines()


      def show(prop, unit):
          return succeeds("agent", f"systemctl show -P {prop} {unit}").strip()


      def settled(unit):
          return show("Job", unit) == "" and show("ActiveState", unit) in SETTLED


      def wait_idle(unit):
          retry(lambda _: settled(unit), timeout_seconds=60)


      def record(unit):
          """The run's status file, read as the agent; empty if absent."""
          name = unit.removesuffix(".service")
          status, out = machine.execute(f"runuser -u agent -- cat /run/nixos-deploy/{name}")
          if status != 0:
              return {}
          return dict(line.split("=", 1) for line in out.splitlines())


      def run_id(unit):
          return record(unit).get("INVOCATION_ID", "")


      def assert_fresh(unit, before, result, exit_status):
          rec = record(unit)
          assert rec.get("INVOCATION_ID", "") not in ("", before), (before, rec)
          assert rec.get("SERVICE_RESULT") == result, rec
          assert rec.get("EXIT_STATUS") == exit_status, rec


      def sequence(unit):
          """The documented polling protocol; returns the new run's record."""
          wait_idle(unit)
          before = run_id(unit)
          succeeds("agent", f"systemctl start --no-block {unit}")
          retry(
              lambda _: settled(unit) and run_id(unit) != before,
              timeout_seconds=60,
          )
          return record(unit)


      machine.succeed("touch /run/stub-runs")
      machine.wait_for_unit("multi-user.target")
      machine.wait_for_unit("canary.service")

      with subtest("deploy start succeeds, runs as root"):
          before = len(stub_runs())
          before_id = run_id(DEPLOY)
          succeeds("agent", f"systemctl start {DEPLOY}")
          assert stub_runs()[before:] == ["0 nixos-deploy"], stub_runs()
          wait_idle(DEPLOY)
          assert_fresh(DEPLOY, before_id, "success", "0")

      with subtest("rollback start succeeds, runs as root"):
          before = len(stub_runs())
          before_id = run_id(ROLLBACK)
          succeeds("agent", f"systemctl start {ROLLBACK}")
          assert stub_runs()[before:] == ["0 nixos-deploy-rollback"], stub_runs()
          wait_idle(ROLLBACK)
          assert_fresh(ROLLBACK, before_id, "success", "0")

      with subtest("every other verb on both units is refused"):
          # A settled oneshot is garbage-collected, and verbs on an unloaded
          # unit fail with "not loaded" before polkit is asked; hold both in flight.
          before = len(stub_runs())
          machine.succeed("touch /run/stub-hold")
          for unit in UNITS:
              machine.succeed(f"systemctl start --no-block {unit}")
              machine.wait_until_succeeds(
                  f"systemctl show -P ActiveState {unit} | grep -qx activating",
                  timeout=30,
              )
          for unit in UNITS:
              for verb in VERBS:
                  refused("agent", verb.format(unit=unit))
          machine.succeed("rm /run/stub-hold")
          for unit in UNITS:
              wait_idle(unit)
          assert stub_runs()[before:] == ["0 nixos-deploy", "0 nixos-deploy-rollback"], stub_runs()

      with subtest("an unrelated unit cannot be started"):
          refused("agent", "systemctl start systemd-tmpfiles-clean.service")

      with subtest("another user cannot start either unit"):
          before = len(stub_runs())
          for unit in UNITS:
              refused("mallory", f"systemctl start {unit}")
          assert len(stub_runs()) == before, stub_runs()

      with subtest("a transient unit cannot take over the unit names"):
          before = len(stub_runs())
          for unit in UNITS:
              status, out = run("agent", f"systemd-run --unit={unit} true")
              assert status != 0, f"systemd-run {unit} succeeded: {out}"
          assert len(stub_runs()) == before, stub_runs()

      with subtest("isolate is refused"):
          before = len(stub_runs())
          status, out = run("agent", f"systemctl start --job-mode=isolate {DEPLOY}")
          assert status != 0, f"isolate succeeded: {out}"
          assert len(stub_runs()) == before, stub_runs()

      with subtest("restart-dependencies leaves the canary alone"):
          canary = "systemctl show -P InvocationID canary.service"
          canary_id = machine.succeed(canary).strip()
          assert canary_id, "canary has no invocation"
          # The locked systemd may reject the mode or accept it; either way
          # the canary must keep its invocation.
          run("agent", f"systemctl start --job-mode=restart-dependencies {DEPLOY}")
          wait_idle(DEPLOY)
          machine.succeed("systemctl is-active canary.service")
          assert machine.succeed(canary).strip() == canary_id

      with subtest("the unit has no template instances"):
          before = len(stub_runs())
          machine.fail("systemctl start nixos-deploy@x.service")
          status, out = run("agent", "systemctl start nixos-deploy@x.service")
          assert status != 0, f"template instance started: {out}"
          assert len(stub_runs()) == before, stub_runs()

      with subtest("polling returns the new run, not the previous result"):
          before_id = run_id(DEPLOY)
          machine.succeed("touch /run/stub-fail")
          machine.fail(f"runuser -u agent -- systemctl start {DEPLOY}")
          wait_idle(DEPLOY)
          assert show("Result", DEPLOY) == "exit-code"
          assert_fresh(DEPLOY, before_id, "exit-code", "1")
          machine.succeed("rm /run/stub-fail")
          before = len(stub_runs())
          rec = sequence(DEPLOY)
          assert (rec.get("SERVICE_RESULT"), rec.get("EXIT_STATUS")) == ("success", "0"), rec
          assert stub_runs()[before:] == ["0 nixos-deploy"], stub_runs()

      with subtest("polling waits out a run in flight, then reports a fresh one"):
          before = len(stub_runs())
          machine.succeed("touch /run/stub-hold")
          succeeds("agent", f"systemctl start --no-block {DEPLOY}")
          machine.wait_until_succeeds(
              f"systemctl show -P ActiveState {DEPLOY} | grep -qx activating",
              timeout=30,
          )
          # Redirected so the driver's pipe does not stay open.
          machine.execute("(sleep 5; rm /run/stub-hold) >/dev/null 2>&1 &")
          rec = sequence(DEPLOY)
          assert (rec.get("SERVICE_RESULT"), rec.get("EXIT_STATUS")) == ("success", "0"), rec
          assert stub_runs()[before:] == ["0 nixos-deploy"] * 2, stub_runs()

      PROFILE = "/nix/var/nix/profiles/system"
      UNDO = "/var/lib/nixos-deploy/undo"


      def profile():
          return undo.succeed(f"readlink {PROFILE}").strip()


      def profile_path():
          return undo.succeed(f"readlink -f {PROFILE}").strip()


      def undo_status(unit):
          name = unit.removesuffix(".service")
          out = undo.succeed(f"runuser -u agent -- cat /run/nixos-deploy/{name}")
          return dict(line.split("=", 1) for line in out.splitlines())


      def undo_log(unit):
          """The journal of the unit's last run, by its recorded invocation."""
          inv = undo_status(unit)["INVOCATION_ID"]
          return undo.succeed(f"journalctl -o cat _SYSTEMD_INVOCATION_ID={inv}")


      undo.wait_for_unit("multi-user.target")
      undo.succeed("touch /run/fake-rebuild-runs")
      # The test VM boots its toplevel directly and has no system profile; the
      # undo needs one, so the running system becomes its first generation.
      undo.succeed(f"test -e {PROFILE} || nix-env -p {PROFILE} --set $(readlink -f /run/current-system)")

      with subtest("undo: rollback without a record fails"):
          start = profile()
          undo.fail(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == start, (start, profile())
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "exit-code"
          assert "nothing to undo" in undo_log(ROLLBACK)

      with subtest("undo: deploy records its own generations"):
          pre = profile()
          pre_path = profile_path()
          undo.succeed(f"runuser -u agent -- systemctl start {DEPLOY}")
          post = profile()
          post_path = profile_path()
          assert post != pre, post
          assert post_path != pre_path, post_path
          assert undo.succeed(f"readlink -f /nix/var/nix/profiles/{pre}").strip() == pre_path
          runs = undo.succeed("cat /run/fake-rebuild-runs").splitlines()
          assert runs == ["switch --flake github:example/nix-config#vmhost --refresh --no-update-lock-file"], runs
          assert undo.succeed(f"cat {UNDO}") == f"PRE={pre}\nPRE_PATH={pre_path}\nPOST={post}\nPOST_PATH={post_path}\n"
          undo.fail(f"runuser -u agent -- cat {UNDO}")
          assert undo_status(DEPLOY)["SERVICE_RESULT"] == "success"

      with subtest("undo: rollback returns to the generation before the deploy"):
          undo.succeed(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == pre, (pre, profile())
          undo.fail(f"test -e {UNDO}")
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "success"

      with subtest("undo: a second rollback cannot walk further back"):
          undo.fail(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == pre, (pre, profile())
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "exit-code"
          assert "nothing to undo" in undo_log(ROLLBACK)

      with subtest("undo: rollback refuses once the owner switched past the deploy"):
          undo.succeed(f"runuser -u agent -- systemctl start {DEPLOY}")
          undo.succeed(f"test -e {UNDO}")
          # The owner switches on: the newest generation is the fake deploy's
          # path, so the running system links a new one.
          undo.succeed(f"nix-env -p {PROFILE} --set $(readlink -f /run/current-system)")
          owner = profile()
          undo.fail(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == owner, (owner, profile())
          undo.fail(f"test -e {UNDO}")
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "exit-code"
          assert "refusing: the system profile is" in undo_log(ROLLBACK)

      with subtest("undo: a failed deploy leaves nothing to undo"):
          undo.succeed(f"runuser -u agent -- systemctl start {DEPLOY}")
          undo.succeed(f"test -e {UNDO}")
          deployed = profile()
          undo.succeed("touch /run/fake-rebuild-fail")
          undo.fail(f"runuser -u agent -- systemctl start {DEPLOY}")
          assert undo_status(DEPLOY)["SERVICE_RESULT"] == "exit-code"
          assert profile() == deployed, (deployed, profile())
          undo.fail(f"test -e {UNDO}")
          undo.fail(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == deployed, (deployed, profile())
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "exit-code"
          assert "nothing to undo" in undo_log(ROLLBACK)
          undo.succeed("rm /run/fake-rebuild-fail")

      with subtest("undo: rollback refuses a record whose store path is not the system's"):
          undo.succeed(f"runuser -u agent -- systemctl start {DEPLOY}")
          deployed = profile()
          # Same POST link name, another store path: as if the generation
          # number had been reused for a different system.
          undo.succeed(f"sed -i \"s|^POST_PATH=.*|$(sed -n 's/^PRE_PATH=/POST_PATH=/p' {UNDO})|\" {UNDO}")
          rec = undo.succeed(f"cat {UNDO}")
          assert f"POST={deployed}\n" in rec and f"POST_PATH={profile_path()}\n" not in rec, rec
          undo.fail(f"runuser -u agent -- systemctl start {ROLLBACK}")
          assert profile() == deployed, (deployed, profile())
          undo.fail(f"test -e {UNDO}")
          assert undo_status(ROLLBACK)["SERVICE_RESULT"] == "exit-code"
          assert "refusing: the system profile is" in undo_log(ROLLBACK)
    '';
  }
