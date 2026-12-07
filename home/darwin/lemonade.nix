{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}: let
  cfg = osConfig.nix-config.ai.lemonade;
  log = "${config.home.homeDirectory}/Library/Logs/lemond.log";

  # Merged under the user's config.json by LEMONADE_DEFAULTS_PATH, so the file
  # stays read-only. auto_evict turns on the time-based eviction engine: a
  # model idle past evict_idle_timeout (300s) is unloaded. The log is launchd's
  # file, which never rotates, hence the quiet level.
  defaults = pkgs.writeText "lemonade-defaults.json" (builtins.toJSON {
    auto_evict = true;
    log_level = "warning";
  });
in {
  config = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.enable) {
    home.packages = [pkgs.lemonade-macos];

    launchd.agents.lemond = {
      enable = true;
      config = {
        # The bind settings are CLI overrides, not defaults, so a later
        # `lemonade config set host=...` cannot expose the unauthenticated API
        # past a restart.
        ProgramArguments = ["${pkgs.lemonade-macos}/bin/lemond" "--host" "localhost" "--port" "13305" "--no-broadcast"];
        EnvironmentVariables.LEMONADE_DEFAULTS_PATH = "${defaults}";
        RunAtLoad = true;
        KeepAlive = {SuccessfulExit = false;};
        # Background would throttle the inference the user is waiting on.
        ProcessType = "Interactive";
        StandardOutPath = log;
        StandardErrorPath = log;
      };
    };
  };
}
