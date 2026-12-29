{
  description = "NixOS configuration of Noam Stolero";
  # All outputs for the system (configs)
  outputs = {flake-parts, ...} @ inputs:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      imports = [
        ./flake-modules/development.nix
        ./flake-modules/nixos-systems.nix
        ./flake-modules/exports.nix
        ./packages
      ];

      # perSystem configuration is now handled in flake-modules/development.nix

      flake = {};
    };

  # SYNC: Keep in sync with lib/caches.nix (nixConfig can't use imports)
  nixConfig = {
    substituters = [
      "https://cache.nixos.org"
      "https://install.determinate.systems"
      "https://vicinae.cachix.org"
      "https://nix-amd-ai.cachix.org"
      "https://wtc.cachix.org"
      "https://nixpkgs-unfree.cachix.org"
      "https://nix-community.cachix.org"
      "https://nixos-raspberrypi.cachix.org"
      "https://yazi.cachix.org"
      "https://noctalia.cachix.org"
      "https://lazytmux.cachix.org"
      "https://dispatcher.cachix.org"
      "https://jovian-nixos.cachix.org"
      "https://nix-cache.stole.ro"

      # llm-agents.nix publishes here, NOT numtide.cachix.org
      "https://cache.numtide.com"
    ];
    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
      "cache.flakehub.com-4:Asi8qIv291s0aYLyH6IOnr5Kf6+OF14WVjkE6t3xMio="
      "vicinae.cachix.org-1:1kDrfienkGHPYbkpNj1mWTr7Fm1+zcenzgTizIcI3oc="
      "nix-amd-ai.cachix.org-1:F4OU4vw/lV2oiG6SBHZ+nqjl4EFJuqI4X9A7pvaBmhQ="
      "wtc.cachix.org-1:rXr2jpSoAtqezDz8xK/gPMjH2Rgyda0zOErfk3N5WnI="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "nixpkgs-unfree.cachix.org-1:hqvoInulhbV4nJ9yJOEr+4wxhDV4xq2d1DK7S6Nj6rs="
      "nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI="
      "yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k="
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
      "lazytmux.cachix.org-1:8P28D3LZAKqPlkEGKzRRU9gon3rgBv4u8/4VWRn6TCg="
      "dispatcher.cachix.org-1:OjkT5jt+C70rFMG3/BfWLlsY25j18cxQo4p4yn23F0A="
      "jovian-nixos.cachix.org-1:mAWLjAxLNlfxAnozUjOqGj4AxQwCl7MXwOfu7msVlAo="
      "nix-config-r2-1:1+Z5eRY6UHUp3dthhOJFtoXXVz378jvZ0hT4TDwNyPU="

      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };

  inputs = {
    # === CORE SYSTEM ===
    # Use nixos-unstable for latest packages and features
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:nixos/nixpkgs/nixos-26.05";
    # bambu-studio is unfree, so Hydra never caches it and every nixpkgs bump
    # recompiles it locally (~1h). Bump this rev only to upgrade it.
    nixpkgs-bambu.url = "github:nixos/nixpkgs/a7868a727837f3c09cee2ce0ca671c76b1589fed";

    # Last nixpkgs rev where every pinned package (see pins.json) built. Only
    # scripts/update-bot moves it.
    nixpkgs-fallback.url = "github:nixos/nixpkgs/f9a75f41be3a74eab55d3a7679d34ad6cc0da977";

    # nixpkgs' voxtype onnx variant does not build and Hydra never builds it;
    # upstream's CI builds .#onnx on every release. No nixpkgs follows on
    # purpose: current nixpkgs' cargo-setup-hook (cargoUseSystemLibs) forces
    # system oniguruma/sqlite and breaks the build. Nix ignores a dependency's
    # own flake.lock, so pin the nixpkgs rev upstream's lock (and CI) uses.
    # Restore the follows once upstream's lock moves past that change.
    voxtype = {
      url = "github:peteonrails/voxtype";
      inputs.nixpkgs.url = "github:nixos/nixpkgs/9fbb54b33e91ee4ca368e35a78e0613c720600b3";
    };

    # === macOS (nix-darwin) ===
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # === DEVELOPMENT INFRASTRUCTURE ===
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    pre-commit-hooks = {
      url = "github:cachix/pre-commit-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # === USER ENVIRONMENT ===
    home-manager = {
      url = "github:nix-community/home-manager/";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # === DESKTOP ENVIRONMENTS ===
    # Update monthly - stable releases

    xremap = {
      url = "github:xremap/nix-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vicinae = {
      url = "github:vicinaehq/vicinae";
    };

    # Argo CD terminal UI. nixpkgs lags upstream, so track the flake directly.
    # Held at the last rev whose test suite passes: 2.18.0 (#266) broke
    # TestEventsCommand_Off_ClosesPaneAndStopsAutoOpen, which fails the package
    # build. Unpin once upstream is green again.
    argonaut = {
      url = "github:darksworm/argonaut/4caae2c0e29c5ada8c840af6718bdcf3eeb57baa";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Tracks upstream's `cachix` branch, which always points at the newest commit
    # already built by their CI. Deliberately no `inputs.nixpkgs.follows`: it
    # forks the derivation hash and misses noctalia.cachix.org, which matters now
    # that the shell core is C++.
    noctalia.url = "github:noctalia-dev/noctalia/cachix";

    # Must follow: a quickshell built from another nixpkgs can fail EGL init
    # against the host's /run/opengl-driver, and the lock client then aborts.
    aegis-lock = {
      url = "github:noamsto/aegis-lock";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    catppuccin = {
      url = "github:catppuccin/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    claude-desktop = {
      url = "github:aaddrick/claude-desktop-debian";
    };

    # === SPECIALIZED HARDWARE ===
    lanzaboote = {
      # Track master until a tag past v1.0.0 ships: v1.0.0 sets the removed
      # `boot.bootspec.enable`, which current nixpkgs rejects (bootspec is now
      # always-on). flake.lock pins the exact rev.
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Raspberry Pi kernel, firmware and boot loader (see nixos/rpi, hosts/example-rpi4).
    # Deliberately no `inputs.nixpkgs.follows`: its binary cache
    # (nixos-raspberrypi.cachix.org) is built against its own locked nixpkgs, so
    # following ours would turn every kernel into a cache miss. Consumers make
    # their own `nixos-raspberrypi` input follow this one to get the same kernel.
    nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi/main";

    # === SECURITY & SECRETS ===
    # Security-critical - immediate updates
    determinate = {
      url = "https://flakehub.com/f/DeterminateSystems/determinate/3";
      # Don't follow nixpkgs - leads to cache misses on install.determinate.systems
    };

    # === UTILITIES ===
    # Stable versions - quarterly updates

    nixos-anywhere = {
      url = "github:nix-community/nixos-anywhere";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      url = "github:numtide/llm-agents.nix";
    };

    # Deliberately no `inputs.nixpkgs.follows`: its packages are prebuilt on
    # cache.numtide.com, and following our nixpkgs would force local Rust builds.
    iets.url = "github:numtide/iets";

    mcp-servers-nix = {
      url = "github:natsukium/mcp-servers-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Packaged Firefox add-ons (rycee/nur-expressions) for declarative,
    # per-profile extension installs — used by the marionette automation profile.
    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    wrappers.url = "github:Lassulus/wrappers";

    # No nixpkgs.follows: following ours forks the derivation away from the
    # one its CI built, so every rebuild compiles it from source instead of
    # substituting from lazytmux.cachix.org.
    tmux-og.url = "github:noamsto/tmux-og";

    # Tern for macOS: our fork, for right-to-left text in the terminal
    # (stencil-hq/tern#582 and #1714 are open upstream). Pinned to a rev, as
    # nothing caches it and every bump compiles it locally (~20 min). No
    # nixpkgs.follows, for the same reason.
    tern.url = "github:noamsto/tern/bfa7ec5634bf9078e9e1557254e20b8a54c26f9d";

    # agent-smith CC plugin engine (extractor/analyst/applier binaries); the
    # plugin itself is enabled via settings.json's extraKnownMarketplaces.
    # Frozen (pins.json frozenInputs): the public repo is archived, and work
    # continues in a private repo this public flake cannot fetch anonymously.
    # Hosts get updates by overriding this input from the host flake
    # (`nix-config.inputs.<name>.follows` a private input); keep the URL public.
    # No nixpkgs.follows: the frozen rev's package is cached as built against
    # its own lock; following ours would fork the derivation.
    agent-smith.url = "github:noamsto/agent-smith";

    # resolved CC plugin binary; the plugin itself is enabled via settings.json's
    # extraKnownMarketplaces.
    # No nixpkgs.follows: its CI pushes the package to dispatcher.cachix.org,
    # built against its own lock; following ours would fork the derivation.
    resolved.url = "github:noamsto/resolved";

    # forged PR-state cache daemon: Home Manager module + agent skill. Unlike
    # the inputs above it publishes no binary cache, so following our nixpkgs
    # costs no substitutes and avoids a second nixpkgs in the lock.
    forged = {
      url = "github:noamsto/forged";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.treefmt-nix.follows = "treefmt-nix";
      inputs.git-hooks-nix.follows = "pre-commit-hooks";
    };

    # Cross-engine agent hook router. One manifest of handlers renders into
    # Claude Code's, Codex's, Cursor's and Pi's native hook config in a single
    # `hookyard install` pass, owned by home/ai/hookyard.
    # Frozen and overridden by the host flake, as agent-smith above.
    hookyard = {
      url = "github:noamsto/hookyard";
      # No nixpkgs.follows: the frozen rev's package is cached as built against
      # its own lock; following ours would fork the derivation.
      # home-manager is check-only upstream; nothing here evaluates it, so without
      # this the lock carries a third home-manager revision and fetches another
      # tree on every update.
      inputs.home-manager.follows = "home-manager";
    };

    # Steam Deck UI (Gaming Mode) for halo's console role. Deliberately only
    # the Steam session — `jovian.devices.steamdeck` stays off, since it would
    # pull linux-neptune over the gfx1151 kernel halo needs.
    jovian = {
      url = "github:Jovian-Experiments/Jovian-NixOS";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Dispatcher agent fan-out harness: the crew bus, `dispatch`, the protocols,
    # and per-engine adapters for claude-code, codex and cursor. Extracted from
    # this repo's home/ai/claude-code/.
    # Frozen and overridden by the host flake, as agent-smith above.
    # No nixpkgs.follows: following ours forks the derivation away from the
    # one its CI built, so every rebuild compiles it from source instead of
    # substituting from dispatcher.cachix.org.
    dispatcher.url = "github:noamsto/dispatcher/main";

    # No nixpkgs.follows: following ours forks the derivation away from the
    # one its CI built, so every rebuild compiles it from source instead of
    # substituting from wtc.cachix.org.
    wtc.url = "github:noamsto/wtc";

    ytm-rs = {
      url = "github:grapedjuice/ytm-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zr = {
      url = "github:noamsto/zr";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Hermes agent gateway. Nothing here uses it; the private host flake
    # follows this input, so keep it pinned even though it looks unused.
    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Web dashboard for tmux-hosted AI agents, served on a host (see
    # home/ai/houston).
    houston = {
      url = "github:noamsto/houston";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative Agent Skills catalog -> per-harness skill dirs (see
    # home/ai/agent-skills). Pins the upstream skill repos below so a skill set
    # only moves when the lockfile does.
    agent-skills-nix = {
      url = "github:Kyure-A/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Skill source. Upstream lands ~5 commits/day and reshuffles bucket folders,
    # so `nix flake update mattpocock-skills` is a deliberate act: a renamed or
    # moved skill fails the build against the allowlist rather than silently
    # vanishing from ~/.claude/skills.
    mattpocock-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };

    # Declarative Jellyfin config for halo (libraries, users, encoding) via
    # Jellarr. Our fork's main is the source of truth: upstream (venkyr77) has
    # left our PRs #79 (Jellyfin 12 auth header), #82 (tone mapping) and #83
    # (subtitle playback mode) unreviewed, and the fork carries all three.
    # No nixpkgs follows: the module builds jellarr with the fork's own lock,
    # because its fixed-output pnpmDeps hash breaks when built against a
    # different nixpkgs.
    jellarr.url = "github:noamsto/jellarr";

    # === NEOVIM PLUGINS (not in nixpkgs) ===
    resolved-nvim = {
      url = "github:noamsto/resolved.nvim";
      flake = false;
    };
    smart-splits-backend-tmux = {
      url = "github:smart-splits-nvim/backend-tmux";
      flake = false;
    };
  };
}
