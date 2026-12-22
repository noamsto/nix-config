{inputs, ...}: {
  config,
  lib,
  pkgs,
  ...
}: let
  seedSettings = pkgs.writeText "tern-seed-settings.json" (builtins.toJSON {
    auto_update = false;
    update_tools = false;
    crash_reports = false;
  });
in
  lib.mkIf (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
    home.packages = [
      inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.tern
    ];

    # Seed Tern's settings only when absent so we disable its self-updaters and
    # crash uploads on first switch without overwriting a user's existing config.
    home.activation.seedTernSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      config_path=${lib.escapeShellArg "${config.xdg.configHome}/tern/settings.json"}
      if [ ! -e "$config_path" ] && [ ! -L "$config_path" ]; then
        run mkdir -p "$(dirname "$config_path")"
        run install -m 0644 ${seedSettings} "$config_path"
      fi
    '';
  }
