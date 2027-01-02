# Eval check for nix-config.tern.remote: nothing changes while it is off, the
# port opens on the Tailscale interface alone, the macOS agent keeps what Tern
# looks for, and the guards fire. Also runs the macOS launcher, which the VM
# test cannot, on sample `ifconfig` output.
{
  pkgs,
  example,
  exampleDarwin,
}: let
  inherit (pkgs) lib;
  prefix = "nix-config.tern.remote:";

  enable = sys: extra: sys.extendModules {modules = [{nix-config.tern.remote.enable = true;} extra];};
  hm = sys: sys.config.home-manager.users.${sys.config.username};
  hasPackage = name: sys: lib.any (p: lib.getName p == name) (hm sys).home.packages;
  hasTern = hasPackage "tern";
  failed = sys: lib.filter (lib.hasPrefix prefix) (map (a: a.message) (lib.filter (a: !a.assertion) sys.config.assertions));
  portRules = sys: lib.filterAttrs (_: i: lib.elem 8376 i.allowedUDPPorts) sys.config.networking.firewall.allInterfaces;

  on = enable example {};
  agent = (hm (enable exampleDarwin {})).launchd.agents.tern-remote;
  unit = (hm on).systemd.user.services.tern-remote;

  cases = {
    "off: no unit" = !((hm example).systemd.user.services ? tern-remote);
    "off: no settings seed on a headless host" = !((hm example).home.activation ? seedTernSettings);
    "off: no agent" = !((hm exampleDarwin).launchd.agents ? tern-remote);
    "off: no package on a headless host" = !hasTern example;
    "off: no firewall rule" = portRules example == {} && !lib.hasInfix "8376" example.config.networking.firewall.extraCommands;

    "on: headless host gets Tern" = example.config.desktop.mode == "none" && hasTern on;
    "on: headless host gets Node for agent chats" = hasPackage "nodejs" on;
    "on: opened on tailscale0 alone" = lib.attrNames (portRules on) == ["tailscale0"];
    "on: no failed assertion" = failed on == [];
    "on: private flags" = lib.hasInfix "remote serve --user --relay none --no-stun --no-portmap --access" (toString unit.Service.ExecStart);

    "darwin: runs the cask, without a Nix copy" = lib.elemAt agent.config.ProgramArguments 2 == "/Applications/Tern.app/Contents/MacOS/tern" && !hasTern (enable exampleDarwin {});
    "darwin: Tern's label" = agent.config.Label == "so.stencil.tern.remote";
    "darwin: private flags" = lib.sublist 3 7 agent.config.ProgramArguments == ["remote" "serve" "--user" "--relay" "none" "--no-stun" "--no-portmap"];
    "darwin: bound to the tailnet address by the launcher" = lib.hasSuffix "/bin/tern-remote-serve" (lib.head agent.config.ProgramArguments);
    "darwin: Tern leaves the plist alone" = agent.config.MaterializeDatalessFiles && agent.config.LimitLoadToSessionType == "Background";
    "darwin: Tern recognises a user service" = lib.elem "--user" (lib.attrValues agent.config.EnvironmentVariables);
    "darwin: crash reports off" = agent.config.EnvironmentVariables.TERN_CRASH_REPORTS == "0";

    "guard: no Tailscale" = failed (enable example {services.tailscale.enable = lib.mkForce false;}) != [];
    "guard: interface name" = failed (enable example {services.tailscale.interfaceName = "userspace-networking";}) != [];
    "guard: no firewall" = failed (enable example {networking.firewall.enable = lib.mkForce false;}) != [];
  };
  serve = pkgs.writeShellApplication {
    name = "tern-remote-serve";
    text = builtins.readFile ./tern-remote-serve.sh;
  };
  broken = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);

  # en0 and utun3 hold addresses in Tailscale's range without being Tailscale.
  ifconfig = pkgs.writeText "ifconfig.txt" ''
    en0: flags=8863<UP,BROADCAST> mtu 1500
    	inet 100.64.0.1 netmask 0xffffff00 broadcast 100.64.0.255
    utun3: flags=8051<UP,POINTOPOINT> mtu 1280
    	inet6 fe80::1%utun3 prefixlen 64 scopeid 0x10
    	inet 100.70.0.9 --> 100.70.0.9 netmask 0xffffffff
    utun4: flags=8051<UP,POINTOPOINT> mtu 1280
    	inet 100.101.102.103 --> 100.101.102.103 netmask 0xffffffff
    	inet6 fe80::2%utun4 prefixlen 64 scopeid 0x11
    	inet6 fd7a:115c:a1e0::5 prefixlen 48
    utun5: flags=8051<UP,POINTOPOINT> mtu 1280
    	inet 10.0.0.1 --> 10.0.0.1 netmask 0xffffffff
  '';
in
  assert lib.assertMsg (broken == []) "tern-remote: ${lib.concatStringsSep "; " broken}";
    pkgs.runCommand "tern-remote-eval" {
      nativeBuildInputs = [pkgs.gawk pkgs.jq pkgs.procps serve];
      seedActivation = (hm on).home.activation.seedTernSettings.data;
    } ''
      expect() {
        [ "$1" = "$2" ] || { echo "expected '$1', got '$2'" >&2; exit 1; }
      }
      seed=$(grep -o '/nix/store/[^ ]*-tern-seed-settings.json' <<< "$seedActivation")
      # Host preferences only: a window's fonts and keys are its own machine's.
      expect '["agents","auto_update","crash_reports","shell","update_tools"]' "$(jq -c keys "$seed")"
      expect true "$(jq .agents.auto_acp "$seed")"

      lookup="gawk -f ${./tern-tailnet-utun.awk}"
      expect 100.101.102.103 "$($lookup ${ifconfig})"
      expect "" "$(head -n 5 ${ifconfig} | $lookup)"

      mkdir stubs
      printf '#!%s\ncat %s/ifconfig\n' ${pkgs.runtimeShell} "$PWD" > stubs/ifconfig
      printf '#!%s\necho "$@" > %s/args\nexec sleep 60\n' ${pkgs.runtimeShell} "$PWD" > stubs/tern
      chmod +x stubs/*
      : > ifconfig
      PATH=$PWD/stubs:$PATH tern-remote-serve ${./tern-tailnet-utun.awk} tern remote serve --user 2> log &
      service=$!
      sleep 1
      expect "waiting for a tailnet address" "$(cat log)"
      [ ! -e args ] || { echo "started without an address" >&2; exit 1; }
      cp ${ifconfig} ifconfig
      sleep 3
      expect "remote serve --user --listen 100.101.102.103:8376" "$(cat args)"
      sed 's/100\.101\.102\.103/100.101.102.104/' ${ifconfig} > changed
      mv -f changed ifconfig
      status=0
      wait $service || status=$?
      expect 143 "$status"
      touch $out
    ''
