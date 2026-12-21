{
  inputs,
  applyKeyed,
  ...
}: {
  config,
  lib,
  osConfig,
  pkgs,
  ...
}: {
  home = {
    sessionPath = ["$HOME/.local/bin"];
    packages = [pkgs.wtc];

    # Workaround for eza upstream bug: theme.yml is silently ignored unless
    # EZA_CONFIG_DIR is set (src/options/theme.rs returns default config when
    # the env var is unset, even if theme.yml exists at the default path).
    sessionVariables.EZA_CONFIG_DIR = "$HOME/.config/eza";
  };

  # NOTE: imports must stay unconditional — conditioning them on `pkgs`
  # triggers infinite recursion (pkgs is resolved inside the module fixpoint).
  # Linux-only effects are gated below via mkIf, and inside ./foot itself.
  imports = [
    inputs.tmux-og.homeManagerModules.default
    ./tmux.nix
    ./foot
    (applyKeyed ./kitty)
    ./fish
    ./bash
    ./process_compose
    ./television
    ./btop.nix
    ./lazydocker.nix
    ./halo.nix
    ./starship.nix
  ];
  programs.tmux-og = {
    worktrunk.enable = true;
    # Consolidate every repo's worktrees under one external root instead of a
    # visible `<repo>-worktrees` sibling that doubles up the git folder listing.
    # Org-nested (<org>/<repo>) so same-named repos across orgs can't collide.
    # Non-nested, so the watchman/fsevents concern (see lazytmux) doesn't apply.
    worktrunk.worktreePath = "${config.home.homeDirectory}/git/.worktrees/{{ repo_path | dirname | basename }}/{{ repo_path | basename }}/{{ branch | sanitize }}";
    agentIntegration.enable = true;
    # tmux enables sixel for no terminal by default, so the bridge's sixel relay
    # stays inert until the outer terminal is named here. foot paints sixel; kitty
    # uses its own graphics protocol and must NOT be listed.
    sixelTerminals = ["foot"];
    # Summarize fallback windows (no issue, default branch) into a short title
    # via `claude -p` instead of showing the raw captured prompt.
    aiNaming.enable = true;
    # The CC plugin (--plugin-dir in the claude wrapper) ships the same skills
    skills.enable = false;
    persist = {
      enable = true;
      restoreMode = "auto";
      # Opt-in: mutates ~/.codex/config.toml and needs a one-time `/hooks` →
      # "Trust all" in an interactive codex session (trust hash isn't declarable).
      resumeCodex = true;
    };
    # Native Codex status hooks → claude-status-update (same trust step as above).
    # Prefer these over the agent-detect scraper for processing→idle transitions.
    codexStatus.enable = true;
    # Cursor Agent CLI status hooks → same status files (agent-detect stays backfill).
    cursorStatus.enable = true;
    # Control-mode bridge: ssh hosts the session picker (`prefix + s`) probes
    # for remote tmux sessions; Enter opens a live-bridged local window.
    # Hosts list their peers in nix-config.terminal.remoteHosts, so a host never
    # bridges into itself. Each alias is a MagicDNS name that need not resemble
    # the peer's hostname.
    remote.hosts = osConfig.nix-config.terminal.remoteHosts;
    processIcons = {
      houston = "🚀";
    };
    # darwin: kitty starts the server (see home/terminal/kitty), so no login
    # agent runs under a Nix-store bash that macOS privacy prompts would charge.
    startupSession = {
      enable = pkgs.stdenv.hostPlatform.isLinux;
      name = "home";
      directory = "~";
      openPicker = true;
      terminal.emulator = "kitty";
      # A serverMode host is reached over ssh with no graphical login, so the
      # default graphical-session.target gating never fires and no tmux server
      # exists for the remote bridge to reach. Bind to default.target instead.
      headless = osConfig.machine.serverMode or false;
    };
  };

  # .direnv/ caches paths into the checkout it was built in, and the devshell hook rebuilds it.
  # Appended to the tmux-og-owned worktrunk config, which exposes no extra-settings option.
  xdg.configFile."worktrunk/config.toml".text = lib.mkAfter ''

    [step.copy-ignored]
    exclude = [".direnv/"]
  '';

  # Eza icon overrides matching yazi custom icons (theme-toggle.sh update_yazi)
  # Schema: filenames/extensions are top-level, each entry is { icon: { glyph: <char> } }
  xdg.configFile."eza/theme.yml".text = let
    nixIcon = "󰜗"; # nerd: nf-md-snowflake
    vaultIcon = "󱒇"; # nerd: nf-md-vault
    gitIcon = ""; # nerd: nf-fa-git_alt
    dotfilesIcon = "󰒓"; # nerd: nf-md-cog
    srcIcon = ""; # nerd: nf-cod-folder_library
    docsIcon = ""; # nerd: nf-md-book
    scriptsIcon = ""; # nerd: nf-cod-terminal
  in ''
    filenames:
      nix-config:
        icon:
          glyph: "${nixIcon}"
      vaults:
        icon:
          glyph: "${vaultIcon}"
      git:
        icon:
          glyph: "${gitIcon}"
      dotfiles:
        icon:
          glyph: "${dotfilesIcon}"
      src:
        icon:
          glyph: "${srcIcon}"
      docs:
        icon:
          glyph: "${docsIcon}"
      scripts:
        icon:
          glyph: "${scriptsIcon}"
  '';

  programs = {
    yazi = {
      enable = true;
      enableFishIntegration = true;
      shellWrapperName = "y";

      plugins = {
        inherit (pkgs.yaziPlugins) mount git full-border;
        gvfs = pkgs.fetchFromGitHub {
          owner = "boydaihungst";
          repo = "gvfs.yazi";
          rev = "3abc0a258f9d7aeaa453a2d0d6e103c5a305953d";
          sha256 = "sha256-UHneVJ+YXyDuPrZS+PZbs9n9h+VN5M2QG36FdprBkJc=";
        };
      };

      # Custom yazi configuration
      settings = {
        mgr = {
          show_hidden = false;
          show_symlink = true;
        };
        # FreeCAD projects are zip containers, so yazi sniffs application/zip.
        # Match by name first so they open with the desktop default (FreeCAD).
        open.prepend_rules = [
          {
            url = "*.{FCStd,fcstd,FCSTD}";
            use = ["open" "reveal"];
          }
        ];
        plugin = {
          prepend_fetchers = [
            {
              url = "*";
              run = "git";
              group = "git";
            }
            {
              url = "*/";
              run = "git";
              group = "git";
            }
          ];
        };
      };

      initLua = ''
        require("git"):setup()
        require("gvfs"):setup()
        require("full-border"):setup()
      '';

      # Custom keybindings for dragon-drop integration
      keymap = {
        mgr.prepend_keymap = [
          {
            on = ["M"];
            run = "plugin mount";
            desc = "Mount plugin";
          }
          {
            on = ["c" "D"];
            run = ''shell --confirm 'dragon-drop --and-exit "$@"' $$'';
            desc = "Drag and drop (exit after)";
          }
          {
            on = ["c" "t"];
            run = ''shell --confirm 'dragon-drop --target' $$'';
            desc = "Dragon drop target (receive files)";
          }
        ];
      };
    };
  };
}
