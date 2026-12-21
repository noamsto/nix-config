{
  description = "Standalone nix-darwin host flake consuming noamsto/nix-config";

  outputs = {
    flake-parts,
    nix-config,
    nix-darwin,
    ...
  } @ inputs:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = ["aarch64-darwin"];

      flake = let
        # Set to your Mac's hostname (match `scutil --get LocalHostName` so
        # bare `nh darwin switch .` auto-detects the host). Passed into
        # host.nix via specialArgs so `hostname` stays in sync.
        host = "CHANGEME";
        darwinHost = nix-darwin.lib.darwinSystem {
          specialArgs = {inherit inputs host;};
          modules = [
            nix-config.darwinModules.options
            nix-config.darwinModules.default
            nix-config.darwinModules.homeBasics
            ./host.nix
          ];
        };
      in {
        darwinConfigurations.${host} = darwinHost;

        homeConfigurations = nix-config.lib.homeAliases {
          user = darwinHost.config.username;
          hosts.${host} = darwinHost;
        };
      };
    };

  # Copied from noamsto/nix-config's flake.nix so binary caches apply during
  # bootstrap before determinateNix.customSettings is active.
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
    nix-config = {
      url = "github:noamsto/nix-config";
      # nix-config freezes its public dispatcher, hookyard and agent-smith
      # inputs. To track newer sources (needs a read-only access token in
      # nix's `access-tokens` for non-public sources), declare those inputs
      # below and point nix-config's copies at them:
      # inputs.dispatcher.follows = "dispatcher";
      # inputs.hookyard.follows = "hookyard";
      # inputs.agent-smith.follows = "agent-smith";
    };

    # dispatcher.url = "github:OWNER/dispatcher";
    # hookyard.url = "github:OWNER/hookyard";
    # agent-smith.url = "github:OWNER/agent-smith";

    # Follow nix-config's locked inputs so binary caches hit.
    nixpkgs.follows = "nix-config/nixpkgs";
    flake-parts.follows = "nix-config/flake-parts";
    nix-darwin.follows = "nix-config/nix-darwin";
    home-manager.follows = "nix-config/home-manager";

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    homebrew-core = {
      url = "github:Homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:Homebrew/homebrew-cask";
      flake = false;
    };
  };
}
