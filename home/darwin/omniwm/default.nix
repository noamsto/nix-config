{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.nix-config.omniwm;
in {
  options.nix-config.omniwm = {
    enable = lib.mkEnableOption "the OmniWM config files (the app itself is the `omniwm` Homebrew cask)";

    settings = lib.mkOption {
      type = lib.types.path;
      default = ./settings.luau;
      description = "Luau settings file copied to ~/.config/omniwm/settings.luau on every switch.";
    };

    init = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional Luau script (scripted keybindings) copied to ~/.config/omniwm/init.luau.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    # OmniWM saves atomically next to the resolved target, so a store symlink
    # would block every write: copy instead. GUI edits last only until the next
    # switch. The rm clears a leftover symlink so install never writes through it.
    home.activation.omniwmSettings = lib.hm.dag.entryAfter ["linkGeneration"] ''
      run mkdir -p "$HOME/.config/omniwm"
      run rm -f "$HOME/.config/omniwm/settings.toml" "$HOME/.config/omniwm/settings.luau" "$HOME/.config/omniwm/init.luau"
      run install -m 0644 ${cfg.settings} "$HOME/.config/omniwm/settings.luau"
      ${lib.optionalString (cfg.init != null) ''run install -m 0644 ${cfg.init} "$HOME/.config/omniwm/init.luau"''}
    '';
  };
}
