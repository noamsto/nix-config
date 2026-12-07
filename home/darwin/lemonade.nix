{
  lib,
  osConfig,
  pkgs,
  ...
}: let
  cfg = osConfig.nix-config.ai.lemonade;
  dataDir = "Library/Application Support/lemonade";

  # Merged over lemond's built-in defaults (LEMONADE_DEFAULTS_PATH), so the
  # config stays a read-only store file. auto_evict turns on the time-based
  # eviction engine: a model idle past evict_idle_timeout (300s) is unloaded.
  defaults = pkgs.writeText "lemonade-defaults.json" (builtins.toJSON {
    host = "localhost";
    port = 13305;
    auto_evict = true;
    broadcast = false;
  });
in {
  config = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.enable) {
    home.packages = [pkgs.lemonade-macos];

    # launchd does not create WorkingDirectory.
    home.file."${dataDir}/.keep".text = "";

    launchd.agents.lemond = {
      enable = true;
      config = {
        ProgramArguments = ["${pkgs.lemonade-macos}/bin/lemond" "./" "--port" "13305"];
        WorkingDirectory = "/Users/${osConfig.username}/${dataDir}";
        EnvironmentVariables.LEMONADE_DEFAULTS_PATH = "${defaults}";
        RunAtLoad = true;
        KeepAlive = {SuccessfulExit = false;};
        ProcessType = "Background";
        StandardOutPath = "/Users/${osConfig.username}/Library/Logs/lemond.log";
        StandardErrorPath = "/Users/${osConfig.username}/Library/Logs/lemond.log";
      };
    };
  };
}
