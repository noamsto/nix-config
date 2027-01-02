{inputs, ...}: {
  config,
  lib,
  pkgs,
  osConfig,
  ...
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  isDarwin = system == "aarch64-darwin";
  isLinux = system == "x86_64-linux";
  hasWindow = isDarwin || (isLinux && osConfig.desktop.mode != "none");
  servesRemote = isLinux && osConfig.nix-config.tern.remote.enable;

  configDir =
    if isDarwin
    then "${config.home.homeDirectory}/Library/Application Support/Tern"
    else "${config.xdg.configHome}/tern";

  kitty = config.programs.kitty.settings;
  # kitty sizes are points (4/3 logical px on Linux, 1 on macOS); Tern's are
  # logical px, and a fractional one would not load.
  fontSize = builtins.floor (kitty.font_size
    * (
      if isDarwin
      then 1.0
      else 4.0 / 3.0
    )
    + 0.5);

  # tmux-og's own prefix, named by physical key so a Hebrew layout hits it too.
  prefix =
    {
      "§" = "intl_backslash";
      "`" = "backquote";
    }
    .${
      config.programs.tmux-og.prefix
    };
  # The second keys are tmux-og's; Tern's tmux preset supplies the rest.
  prefixed = lib.mapAttrs' (key: lib.nameValuePair "${prefix}>${key}");

  # A seeded store path would stay pinned across rebuilds, so these are profile
  # paths; absolute, as a desktop launch may have a short PATH.
  profileBin = "${config.home.profileDirectory}/bin";
  # macOS runs the `stencil-tern` Homebrew cask, which the host declares.
  ternBin =
    if isDarwin
    then "/Applications/Tern.app/Contents/MacOS/tern"
    else "${profileBin}/tern";
  agent = id: name: command: args: {inherit id name command args;};
  customAgents =
    [
      (agent "pi" "Pi" "${profileBin}/pi" ["--acp"])
      # Grok's vendor installer, not Nix, puts it here.
      (agent "grok" "Grok" "${config.home.homeDirectory}/.local/bin/grok" ["agent" "stdio"])
    ]
    ++ lib.optional
    (builtins.any (p: lib.getName p == "hermes-agent") osConfig.environment.systemPackages)
    (agent "hermes" "Hermes" "/run/current-system/sw/bin/hermes" ["acp"]);

  # Tern reads these from the machine the programs run on, the rest from the
  # one showing the window (`#[side]` in its settings.rs).
  hostSettings =
    {
      update_tools = false;
      crash_reports = false;

      shell = "${profileBin}/fish";

      # Typed claude and agy open as chats; inside tmux they keep their own
      # interface, as Tern passes through when TMUX is set.
      agents = {
        auto_acp = true;
        custom = customAgents;
      };
    }
    # The cask updates itself (Tern's default); Nix updates the Linux package.
    // lib.optionalAttrs isLinux {auto_update = false;};

  windowSettings = {
    tmux_status = false;

    theme = "System";
    theme_dark = "catppuccin";
    theme_light = "catppuccin";

    # The second face is kitty's Hebrew fallback: Fira Code has no Hebrew.
    font_family = "${kitty.font_family}, CaskaydiaCove Nerd Font Mono";
    font_size = fontSize;

    # Tern reads the capitalised name only.
    tabs = "Vertical";
    tabs_resizable = true;
    tab_activity = true;
    # goto_tab:N counts every session's and host's tabs, as the side tabs list them.
    global_tab_numbers = true;

    files.vim_mode = true;

    keymap = "tmux";
    keymap_prefix = prefix;
    keybinds =
      {
        # Block focus as tmux-og moves between panes: tern-nav leaves the keys
        # to vim and tmux. ctrl+shift always moves.
        "ctrl+h" = "plugin.nav.left";
        "ctrl+j" = "plugin.nav.down";
        "ctrl+k" = "plugin.nav.up";
        "ctrl+l" = "plugin.nav.right";
        "ctrl+shift+h" = "focus_pane:left";
        "ctrl+shift+j" = "focus_pane:down";
        "ctrl+shift+k" = "focus_pane:up";
        "ctrl+shift+l" = "focus_pane:right";
        # tmux's M-J / M-K, going on to the next session or host at the edges.
        "alt+shift+j" = "next_tab_across_sessions";
        "alt+shift+k" = "previous_tab_across_sessions";
      }
      // prefixed {
        # Types the prefix, also for a tmux inside Tern. The preset's own
        # double press sends nothing when the prefix is a printable key.
        ${prefix} = "text:${config.programs.tmux-og.prefix}";
        "|" = "split_right";
        "_" = "split_down";
        "enter" = "plugin.dwindle.split";
        "%" = [];
        "\"" = [];
        "ctrl+h" = "focus_pane:left";
        "ctrl+j" = "focus_pane:down";
        "ctrl+k" = "focus_pane:up";
        "ctrl+l" = "focus_pane:right";
        "shift+h" = "previous_tab_across_sessions";
        "shift+l" = "next_tab_across_sessions";
        "0" = [];
        "1" = "goto_tab:1";
        "2" = "goto_tab:2";
        "3" = "goto_tab:3";
        "4" = "goto_tab:4";
        "5" = "goto_tab:5";
        "6" = "goto_tab:6";
        "7" = "goto_tab:7";
        "8" = "goto_tab:8";
        "9" = "goto_tab:9";
        "{" = "move_pane:up";
        "}" = "move_pane:down";
        "shift+n" = "new_session";
        "n" = "inbox";
        "[" = "plugin.scrollback.open";
        "r" = "reload_config";
        "?" = "show_commands";
      };
  };

  seedSettings =
    pkgs.writeText "tern-seed-settings.json" (builtins.toJSON
      (hostSettings // lib.optionalAttrs hasWindow windowSettings));

  dwindle = pkgs.runCommand "tern-dwindle" {} ''
    cp -r ${./tern-dwindle} $out
    chmod -R +w $out
    substituteInPlace $out/window.luau \
      --replace-fail @tern@ ${ternBin} \
      --replace-fail @configDir@ ${lib.escapeShellArg configDir}
  '';

  nav = pkgs.runCommand "tern-nav" {} ''
    cp -r ${./tern-nav} $out
    chmod -R +w $out
    substituteInPlace $out/window.luau --replace-fail @tern@ ${ternBin}
  '';

  # Runs in a Tern shell, which has `tern` on its PATH.
  scrollbackView = pkgs.writeShellApplication {
    name = "tern-scrollback";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      file=$(mktemp)
      trap 'rm -f "$file"' EXIT
      tern capture "$1" --ansi --scrollback >"$file"
      TERN_SCROLLBACK=$file ${profileBin}/nvim --clean -u ${./tern-scrollback/view.lua}
      tern focus "$1"
    '';
  };

  scrollback = pkgs.runCommand "tern-scrollback-plugin" {} ''
    mkdir $out
    cp ${./tern-scrollback/plugin.toml} $out/plugin.toml
    substitute ${./tern-scrollback/window.luau} $out/window.luau \
      --replace-fail @view@ ${lib.getExe scrollbackView}
  '';

  tern-seed = pkgs.writeShellApplication {
    name = "tern-seed";
    runtimeInputs = [pkgs.coreutils pkgs.jq];
    text = builtins.readFile ./tern-seed.sh;
  };
in {
  config = lib.mkIf (hasWindow || servesRemote) {
    home.packages =
      lib.optional isLinux inputs.self.packages.${system}.tern
      ++ [
        # Tern installs and runs its Claude adapter with node from PATH.
        (lib.lowPrio pkgs.nodejs)
      ];

    home.file = lib.mkIf hasWindow {
      "${configDir}/plugins/dwindle".source = dwindle;
      "${configDir}/plugins/nav".source = nav;
      "${configDir}/plugins/scrollback".source = scrollback;
      "${configDir}/plugins/tabs".source = ./tern-tabs;
    };

    # Tern rewrites settings.json itself, so the defaults are merged into it
    # rather than linked from the store.
    home.activation.seedTernSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run ${lib.getExe tern-seed} ${seedSettings} \
        ${lib.escapeShellArg "${configDir}/settings.json"} ||
        warnEcho "tern-seed failed; Tern's settings were not updated"
    '';

    # Tern draws no bidi and reports TERM=xterm-kitty, so tmux has to lay
    # Hebrew out itself. kitty shares that TERM and sets force_ltr, so visual
    # order is right there too.
    programs.tmux-og.extraConfig = lib.mkIf hasWindow "set -as terminal-features ',xterm-kitty:bidi'";

    # The cask has no wrapper to set this, and setting it inside the bundle
    # would break its signature: shells get it here, apps from launchd below.
    home.sessionVariables = lib.mkIf isDarwin {TERN_CRASH_REPORTS = "0";};

    # Best effort: launchd does not order this before Tern's own login agent,
    # so only the seeded setting covers that start.
    launchd.agents.tern-env = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = ["/bin/launchctl" "setenv" "TERN_CRASH_REPORTS" "0"];
        RunAtLoad = true;
      };
    };
  };
}
