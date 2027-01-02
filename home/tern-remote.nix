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
  # macOS runs the `stencil-tern` Homebrew cask, which the host declares. The
  # bundle's own executable: it carries the code signature.
  ternBin =
    if isDarwin
    then "/Applications/Tern.app/Contents/MacOS/tern"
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

  # Only macOS: it has no firewall rule to keep a wildcard listen off the LAN.
  serve = pkgs.writeShellApplication {
    name = "tern-remote-serve";
    text = builtins.readFile ./tern-remote-serve.sh;
  };

  # Tern recognises its service by the words `remote serve --user`. Without
  # --listen it takes every address, IPv4 and IPv6: a MagicDNS name has both,
  # and Tern listens on one address or all.
  command = [
    ternBin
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
    home.packages = lib.optional isLinux tern;

    systemd.user.services.tern-remote = lib.mkIf isLinux {
      Unit = {
        Description = "Tern remote sessions, over Tailscale only";
        StartLimitIntervalSec = 0;
      };
      Service = {
        Type = "exec";
        ExecStart = lib.escapeShellArgs command;
        Environment = ["TERN_CRASH_REPORTS=0"];
        Restart = "on-failure";
        RestartSec = 5;
        RestartPreventExitStatus = 2;
        # The session daemon, and so every shell in it, outlives the service.
        KillMode = "process";
        # Otherwise one program running out of memory stops the whole service.
        OOMPolicy = "continue";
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
        ProgramArguments = [(lib.getExe serve) "${./tern-tailnet-utun.awk}"] ++ command;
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
