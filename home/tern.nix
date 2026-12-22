{inputs, ...}: {
  config,
  lib,
  pkgs,
  osConfig,
  ...
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  isDarwin = system == "aarch64-darwin";

  configDir =
    if isDarwin
    then "${config.home.homeDirectory}/Library/Application Support/Tern"
    else "${config.xdg.configHome}/tern";

  seedSettings = pkgs.writeText "tern-seed-settings.json" (builtins.toJSON {
    auto_update = false;
    update_tools = false;
    crash_reports = false;
  });
in {
  config = lib.mkIf (isDarwin || (system == "x86_64-linux" && osConfig.desktop.mode != "none")) {
    home.packages = [
      inputs.self.packages.${system}.tern
    ];

    # Seed Tern's settings only when absent so we disable its self-updaters and
    # crash uploads on first switch without overwriting a user's existing config.
    home.activation.seedTernSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      config_path=${lib.escapeShellArg "${configDir}/settings.json"}
      if [ ! -e "$config_path" ] && [ ! -L "$config_path" ]; then
        run mkdir -p "$(dirname "$config_path")"
        run install -m 0644 ${seedSettings} "$config_path"
      fi
    '';

    # Apps opened from Finder or a launch agent don't go through the CLI
    # wrapper, and setting the variable inside the bundle would break its
    # signature. Best effort: launchd does not order this before Tern's own
    # login agent, so only the seeded setting covers that start.
    launchd.agents.tern-env = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = ["/bin/launchctl" "setenv" "TERN_CRASH_REPORTS" "0"];
        RunAtLoad = true;
      };
    };
  };
}
