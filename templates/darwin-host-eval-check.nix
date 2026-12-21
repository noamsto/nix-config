# Eval-only check for templates/darwin-host (runs on x86_64-linux without
# building any aarch64-darwin derivations). Instantiates the template flake
# with `nix-config` overridden to this checkout and verifies that both the
# darwin system toplevel and the homeConfigurations alias evaluate cleanly.
{
  inputs,
  pkgs,
}: let
  inherit (pkgs) lib;
  noCtx = builtins.unsafeDiscardStringContext;

  templateFlakeFile = import ./darwin-host/flake.nix;
  rootFlakeFile = import ../flake.nix;

  # Typed option-schema stub for nix-homebrew so the template evaluates without
  # adding nix-homebrew or the large Homebrew tap repos to nix-config's lock.
  # Real option names and types ensure typos in templates/darwin-host/host.nix
  # still fail evaluation.
  nixHomebrewStubModule = {
    options.nix-homebrew = {
      enable = lib.mkEnableOption "nix-homebrew";
      enableRosetta = lib.mkEnableOption "Rosetta Homebrew prefix";
      user = lib.mkOption {type = lib.types.str;};
      mutableTaps = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
      autoMigrate = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      taps = lib.mkOption {
        type = lib.types.attrsOf lib.types.path;
        default = {};
      };
    };
  };

  templateOutputs = templateFlakeFile.outputs {
    self = {outPath = ./darwin-host;};
    nix-config = inputs.self;
    inherit (inputs) flake-parts nix-darwin nixpkgs home-manager;
    nix-homebrew.darwinModules.nix-homebrew = nixHomebrewStubModule;
    homebrew-core = pkgs.emptyDirectory;
    homebrew-cask = pkgs.emptyDirectory;
  };

  hostNames = builtins.attrNames templateOutputs.darwinConfigurations;
  hostName = builtins.head hostNames;
  darwinHost = templateOutputs.darwinConfigurations.${hostName};
  cfg = darwinHost.config;
  hmAliasName = "${cfg.username}@${hostName}";

  withCask = darwinHost.extendModules {
    modules = [{homebrew.casks = ["firefox"];}];
  };

  hmCfg = cfg.home-manager.users.${cfg.username};

  cases = {
    "basics: kitty, fish, starship, tmux-og, nvim are enabled" =
      hmCfg.programs.kitty.enable
      && hmCfg.programs.fish.enable
      && hmCfg.programs.starship.enable
      && hmCfg.programs.tmux-og.enable
      && hmCfg.programs.neovim.enable;
    "basics: omniwm config files are installed" =
      hmCfg.nix-config.omniwm.enable
      && lib.hasInfix "omniwm/settings.luau" (noCtx hmCfg.home.activation.omniwmSettings.data);
    "basics: no AI tooling" = !(hmCfg.programs.claude-code.enable or false) && !(hmCfg.programs.dispatcher.enable or false);
    "exposes one darwinConfiguration" = builtins.length hostNames == 1;
    "toplevel drvPath evaluates" = lib.hasSuffix ".drv" (noCtx cfg.system.build.toplevel.drvPath);
    "homeConfigurations alias exists" = templateOutputs.homeConfigurations ? ${hmAliasName};
    "homeConfigurations activationPackage drvPath evaluates" =
      lib.hasSuffix ".drv" (noCtx templateOutputs.homeConfigurations.${hmAliasName}.activationPackage.drvPath);
    "machine type is laptop" = cfg.machine.type == "laptop";
    "priors is disabled" = cfg.priors.enable == false;
    "homebrew is enabled" = cfg.homebrew.enable == true;
    "homebrew taps mirror nix-homebrew" = map (t: t.name) cfg.homebrew.taps == ["homebrew/core" "homebrew/cask"];
    "homebrew cleanup is none" = cfg.homebrew.onActivation.cleanup == "none";
    "homebrew autoUpdate is enabled" = cfg.homebrew.onActivation.autoUpdate == true;
    "homebrew upgrade is enabled" = cfg.homebrew.onActivation.upgrade == true;
    "homebrew XDG_CONFIG_HOME targets user config dir" =
      cfg.homebrew.onActivation.extraEnv.XDG_CONFIG_HOME == "/Users/${cfg.username}/.config";
    "nix-homebrew is configured" =
      cfg.nix-homebrew.enable
      && cfg.nix-homebrew.enableRosetta
      && cfg.nix-homebrew.user == cfg.username
      && !cfg.nix-homebrew.mutableTaps
      && cfg.nix-homebrew.autoMigrate
      && builtins.attrNames cfg.nix-homebrew.taps == ["homebrew/homebrew-cask" "homebrew/homebrew-core"];
    "quarantine clearing activates when casks are declared" =
      lib.hasInfix "com.apple.quarantine" (noCtx withCask.config.system.activationScripts.postActivation.text);
    "nixConfig matches root flake" = templateFlakeFile.nixConfig == rootFlakeFile.nixConfig;
  };
in
  assert lib.all lib.id (lib.mapAttrsToList (n: ok: lib.assertMsg ok "darwin-host-template-eval: ${n}") cases);
    pkgs.runCommand "darwin-host-template-eval" {} "touch $out"
