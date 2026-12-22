# Tern's per-user remote service, reachable over Tailscale only. The option and
# its limits are described in options.nix, the firewall is in
# nixos/services/tern-remote.nix.
{inputs, ...}: {
  config,
  lib,
  pkgs,
  osConfig,
  ...
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  isLinux = system == "x86_64-linux";
  isDarwin = system == "aarch64-darwin";

  inherit (inputs.self.packages.${system}) tern;
  # The bundle's own executable on macOS: it carries the code signature.
  ternBin =
    if isDarwin
    then "${tern}/Applications/Tern.app/Contents/MacOS/tern"
    else lib.getExe tern;

  configDir =
    if isDarwin
    then "${config.home.homeDirectory}/Library/Application Support/Tern"
    else "${config.xdg.configHome}/tern";

  # Without `tailscale = true` a tailnet identity never logs in, only a key.
  # `forward` limits what browser panes load through this host to its localhost.
  access = (pkgs.formats.toml {}).generate "tern-access.toml" {
    forward = "local";
    allow = [
      {
        method = "ssh-key";
        identity = "*";
        users = [config.home.username];
      }
    ];
  };

  tailnetAddress =
    if isDarwin
    then "/sbin/ifconfig | ${lib.getExe pkgs.gawk} -f ${./tern-tailnet-utun.awk}"
    else "${pkgs.iproute2}/bin/ip -4 -json address show dev ${lib.escapeShellArg osConfig.services.tailscale.interfaceName} 2>/dev/null | ${lib.getExe pkgs.jq} -r 'first(.[].addr_info[]?.local) // empty'";
  ps =
    if isDarwin
    then "/bin/ps"
    else "${pkgs.procps}/bin/ps";
  sleep = "${pkgs.coreutils}/bin/sleep";

  # Runs `tern "$@"` on the tailnet address, whatever it is and whenever it
  # appears. Absolute paths, no PATH: every remote shell inherits this
  # environment.
  serve = pkgs.writeShellApplication {
    name = "tern-remote-serve";
    text = ''
      tailnet_address() {
        ${tailnetAddress} || true
      }

      address=$(tailnet_address)
      if [[ -z $address ]]; then
        echo "waiting for a tailnet address" >&2
        until address=$(tailnet_address) && [[ -n $address ]]; do
          ${sleep} 2
        done
      fi

      # Tern keeps a socket on an address that is gone (`tailscale switch`), so
      # stop it then; the service manager starts this again. The parent check
      # ends the watch with the service and keeps it off a reused pid.
      service=$$
      (
        watch=$BASHPID
        while ${sleep} 5; do
          [[ $(${ps} -o ppid= -p "$watch" | ${pkgs.coreutils}/bin/tr -d ' ') == "$service" ]] || exit 0
          if [[ $(tailnet_address) != "$address" ]]; then
            echo "the tailnet address changed, restarting" >&2
            kill -TERM "$service"
            exit 0
          fi
        done
      ) &

      # exec: a stop has to signal Tern itself.
      exec ${lib.escapeShellArg ternBin} "$@" --listen "$address:8376"
    '';
  };

  # Tern recognises its service by the words `remote serve --user`.
  command = [
    (lib.getExe serve)
    "remote"
    "serve"
    "--user"
    "--relay"
    "none"
    "--no-stun"
    "--no-portmap"
    "--access"
    "${access}"
    "--authorized-keys"
    "${configDir}/authorized_keys"
  ];
in {
  # The unit and label names are the ones Tern installs. `tern remote install`
  # and the app's "Allow connections" button keep an existing file and start
  # that name, so they start this service instead of a second one with the
  # relay on, and `tern remote pair` finds it running.
  config = lib.mkIf (osConfig.nix-config.tern.remote.enable && (isLinux || isDarwin)) {
    home.packages = [tern];

    systemd.user.services.tern-remote = lib.mkIf isLinux {
      Unit = {
        Description = "Tern remote sessions, over Tailscale only";
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "exec";
        ExecStart = lib.escapeShellArgs command;
        Environment = ["TERN_CRASH_REPORTS=0"];
        # Not on-failure: Tern exits 0 when the watch stops it.
        Restart = "always";
        RestartSec = 5;
        RestartPreventExitStatus = 2;
        # The session daemon, and so every shell in it, outlives the service.
        KillMode = "process";
        TimeoutStopSec = 10;
      };
      Install.WantedBy = ["default.target"];
    };

    # `systemctl enable`, which Tern's button runs, points this link elsewhere,
    # and Home Manager would refuse to replace it on every later switch.
    xdg.configFile."systemd/user/default.target.wants/tern-remote.service" = lib.mkIf isLinux {force = true;};

    # A service Tern installed itself keeps running, relay and all, after its
    # unit file is replaced: a start of an active unit does nothing. After the
    # checks, so an activation that aborts leaves it running.
    home.activation.stopForeignTernRemote = lib.mkIf isLinux (lib.hm.dag.entryBetween ["linkGeneration"] ["writeBoundary"] ''
      ternUnit=${lib.escapeShellArg config.home.homeDirectory}/.config/systemd/user/tern-remote.service
      if [[ -f $ternUnit && ! -L $ternUnit ]]; then
        run env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
          ${config.systemd.user.systemctlPath} --user stop tern-remote.service ||
          warnEcho "could not stop Tern's own remote service; run: systemctl --user restart tern-remote"
      fi
    '');

    launchd.agents.tern-remote = lib.mkIf isDarwin {
      enable = true;
      # Tern's button moves a gui agent here anyway. Under nix-darwin Home
      # Manager also starts it at boot, before anyone signs in.
      domain = "user";
      config = {
        Label = "so.stencil.tern.remote";
        ProgramArguments = command;
        EnvironmentVariables = {
          TERN_CRASH_REPORTS = "0";
          # Home Manager folds the command into one `sh -c` string, where Tern
          # does not find the `--user` it looks for among the plist's strings.
          NIX_TERN_REMOTE_MODE = "--user";
        };
        # Tern rewrites a plist that lacks this key.
        MaterializeDatalessFiles = true;
        RunAtLoad = true;
        KeepAlive = true;
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/tern-remote.log";
      };
    };
  };
}
