{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}: {
  imports = [
    inputs.nix-homebrew.darwinModules.nix-homebrew
  ];

  # Identity placeholders — replace every CHANGEME before your first switch
  # (`host` is defined in flake.nix so darwinConfigurations and hostname match).
  username = "CHANGEME";
  hostname = host;
  email = "CHANGEME@example.com";

  desktop.mode = "none";
  machine.type = "laptop";

  # Hebrew/RTL inside tmux: fish sends the bidi mode on every prompt and
  # tmux-og lays the pane out itself. No kitty-bidi fork needed.
  nix-config.terminal.bidiShell.enable = true;

  # Optional path overrides (both default to "/Users/${config.username}/nix-config"):
  # - `flakePath` sets NH_FLAKE for `nh darwin switch`
  # - `nix-config.checkoutPath` is where home/ai/ links editable config files from
  # flakePath = "/Users/${config.username}/path/to/this-flake";
  # nix-config.checkoutPath = "/Users/${config.username}/path/to/nix-config";

  nixpkgs.hostPlatform = "aarch64-darwin";

  networking.hostName = config.hostname;
  networking.computerName = config.hostname;

  # Fish as the login shell. nix-darwin only updates an existing account's shell
  # for a user in users.knownUsers with a matching uid.
  users.knownUsers = [config.username];
  users.users.${config.username} = {
    uid = 501; # verify with `id -u` on the target Mac
    gid = 20; # macOS `staff` group
    home = "/Users/${config.username}";
    shell = pkgs.fish;
  };

  # AI tooling:
  # - `deja-vu` is enabled automatically via darwinModules.home -> home/ai/deja-vu.
  # - `priors` is kept off here (its import path is not ready yet).
  # - `agentDashboard.enable` (houston) defaults to false.
  priors.enable = false;

  # Declarative Homebrew via nix-homebrew (Apple Silicon prefix /opt/homebrew).
  # Put macOS GUI apps in `homebrew.casks` and keep CLI tools in Nix.
  nix-homebrew = {
    enable = true;
    enableRosetta = true;
    user = config.username;
    mutableTaps = false;
    # Adopt a pre-existing official-installer Homebrew + its taps instead of
    # refusing to untap homebrew/cask when casks are already installed.
    autoMigrate = true;
    taps = {
      "homebrew/homebrew-core" = inputs.homebrew-core;
      "homebrew/homebrew-cask" = inputs.homebrew-cask;
    };
  };

  homebrew = {
    enable = true;
    # Declare the taps nix-homebrew manages so the generated Brewfile lists them
    # and `brew bundle` recognizes them (short brew tap form, mirroring
    # nix-homebrew.taps above).
    taps = [
      "homebrew/core"
      "homebrew/cask"
    ];
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      # Keep "none" on a managed work machine: packages installed by hand or by
      # MDM stay untouched ("uninstall" would remove anything undeclared).
      cleanup = "none";
      # Homebrew 6.0 Tap Trust blocks loading casks from non-official taps
      # (e.g. some/tap -> somecask) until trusted, aborting `brew bundle`.
      # Because the generated Brewfile marks every entry `trusted: true`, `brew
      # bundle` self-grants trust on each run: it *writes* trust.json and
      # acquires a `trust.json.lock` sibling (Trust.trust! ->
      # with_trust_store_lock, File::CREAT) at `$XDG_CONFIG_HOME/homebrew/`.
      # That dir must therefore be WRITABLE — a read-only store path fails with
      # `Permission denied … trust.json.lock`. brew resolves the location only
      # via XDG_CONFIG_HOME (HOMEBREW_USER_CONFIG_HOME is force-set in bin/brew
      # and not user-overridable; HOMEBREW_XDG_CONFIG_HOME is ignored), and the
      # activation `brew bundle` runs as the user via `sudo --user=… --set-home
      # env`, which strips the interactive XDG_CONFIG_HOME (=~/.config) — so
      # point it back at the user's real ~/.config. brew mkpaths the dir and
      # owns trust.json there, shared with interactive `brew bundle`.
      extraEnv.XDG_CONFIG_HOME = "/Users/${config.username}/.config";
    };
    # macOS-only formulae not in nixpkgs (keep general CLI tools in Nix).
    brews = [
      # "mas"
    ];
    # GUI applications (Developer ID-signed under /Applications so macOS TCC
    # permissions survive upgrades).
    casks = [
      # Stock kitty: theme-apply-macos switches its colours via `kitty @`.
      "kitty"
      # "1password"
      # "firefox"
    ];
  };

  # Homebrew dropped `--no-quarantine`, and Gatekeeper rejects some casks even
  # when they pass spctl. postActivation runs after the homebrew bundle step
  # (whose `upgrade` re-adds the flag), so clearing quarantine here wins on
  # every switch. Best effort: never abort activation over a missing app or a
  # brew hiccup.
  system.activationScripts.postActivation.text = let
    brew = lib.escapeShellArg "${config.homebrew.prefix}/bin/brew";
    user = lib.escapeShellArg config.username;
    xdgConfigHome = lib.escapeShellArg config.homebrew.onActivation.extraEnv.XDG_CONFIG_HOME;
    caskNames = lib.escapeShellArgs (map (c: c.name) config.homebrew.casks);
  in
    lib.optionalString (config.homebrew.casks != []) ''
      if cask_apps=$(sudo --user=${user} --set-home env HOMEBREW_NO_AUTO_UPDATE=1 XDG_CONFIG_HOME=${xdgConfigHome} \
        ${brew} info --cask --json=v2 -- ${caskNames} \
        | ${pkgs.jq}/bin/jq -r '.casks[].artifacts[] | objects | .app // empty | .[] | strings'); then
        printf '%s\n' "$cask_apps" | while IFS= read -r app; do
          case "$app" in
            "" | . | .. | */*) continue ;;
            *.app) ;;
            *) continue ;;
          esac
          [ -d "/Applications/$app" ] && [ ! -L "/Applications/$app" ] || continue
          /usr/bin/xattr -drs com.apple.quarantine "/Applications/$app" 2>/dev/null \
            || echo >&2 "warning: could not clear quarantine on $app"
        done
      else
        echo >&2 "warning: cask quarantine clearing skipped (brew info failed)"
      fi
    '';

  # Host-local secrets (not included in this template):
  # If you add a secrets backend (such as sops-nix or agenix) in this private
  # repo, import its darwin module above and pass decrypted file paths into
  # `nix-config.*` options (for example `nix-config.nix.accessTokensFile` or
  # `nix-config.ai.openrouter.keyFile`).

  system = {
    stateVersion = 6;
    primaryUser = config.username;
  };

  # Embedded Home Manager (`darwinModules.home` already imports
  # `nix-config.homeModules.default`, which includes `home/ai/`).
  # Toggle individual AI modules that expose a Home Manager enable option below
  # (requires `lib.mkForce false` because `home/ai/` sets `enable = true`).
  # See README.md for which tools in `home/ai/` cannot be turned off alone.
  home-manager.users.${config.username} = {
    # programs.claude-code.enable = lib.mkForce false;
    # programs.agent-smith.enable = lib.mkForce false;
    # programs.resolved.enable = lib.mkForce false;
    # programs.mcp.enable = lib.mkForce false;
    # programs.dispatcher = {
    #   enable = lib.mkForce false;
    #   agentBrowser.package = lib.mkForce null;
    # };
  };
}
