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

  # A Tern-only prefix: tmux-og's own has to reach the tmux running inside.
  # On macOS that is Shift+§, named by physical key so a Hebrew layout hits it
  # too; on Linux Shift+backtick types ~, which paths need.
  prefix =
    if isDarwin
    then "shift+intl_backslash"
    else "ctrl+b";
  # The second keys are tmux-og's; Tern's tmux preset supplies the rest.
  prefixed = lib.mapAttrs' (key: lib.nameValuePair "${prefix}>${key}");

  # A seeded store path would stay pinned across rebuilds, so these are profile
  # paths; absolute, as a desktop launch may have a short PATH.
  profileBin = "${config.home.profileDirectory}/bin";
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
  hostSettings = {
    auto_update = false;
    update_tools = false;
    crash_reports = false;

    shell = "${profileBin}/fish";

    # Typed claude and agy open as chats; inside tmux they keep their own
    # interface, as Tern passes through when TMUX is set.
    agents = {
      auto_acp = true;
      custom = customAgents;
    };
  };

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
    tab_activity = true;

    # Without it an agent block runs omp, which is not installed.
    agent_command = "tern acp claude";

    files.vim_mode = true;

    keymap = "tmux";
    keymap_prefix = prefix;
    keybinds =
      {
        # Pane focus without the prefix; plain ctrl+hjkl is tmux-og's and nvim's.
        "ctrl+shift+h" = "focus_pane:left";
        "ctrl+shift+j" = "focus_pane:down";
        "ctrl+shift+k" = "focus_pane:up";
        "ctrl+shift+l" = "focus_pane:right";
      }
      // prefixed {
        "|" = "split_right";
        "_" = "split_down";
        "%" = [];
        "\"" = [];
        "ctrl+h" = "focus_pane:left";
        "ctrl+j" = "focus_pane:down";
        "ctrl+k" = "focus_pane:up";
        "ctrl+l" = "focus_pane:right";
        "shift+h" = "previous_tab";
        "shift+l" = "next_tab";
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
        "r" = "reload_config";
        "?" = "show_commands";
      };
  };

  seedSettings =
    pkgs.writeText "tern-seed-settings.json" (builtins.toJSON
      (hostSettings // lib.optionalAttrs hasWindow windowSettings));

  tern-seed = pkgs.writeShellApplication {
    name = "tern-seed";
    runtimeInputs = [pkgs.coreutils pkgs.jq];
    text = builtins.readFile ./tern-seed.sh;
  };
in {
  config = lib.mkIf (hasWindow || servesRemote) {
    home.packages = [
      inputs.self.packages.${system}.tern
      # Tern installs and runs its Claude adapter with node from PATH.
      (lib.lowPrio pkgs.nodejs)
    ];

    # Tern rewrites settings.json itself, so the defaults are merged into it
    # rather than linked from the store.
    home.activation.seedTernSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run ${lib.getExe tern-seed} ${seedSettings} \
        ${lib.escapeShellArg "${configDir}/settings.json"} ||
        warnEcho "tern-seed failed; Tern's settings were not updated"
    '';

    # Upstream's Tern (Linux) draws no bidi and reports TERM=xterm-kitty, so
    # tmux has to lay Hebrew out itself; our fork (macOS) leaves it to tmux
    # while attached. kitty shares that TERM and sets force_ltr, so visual
    # order is right there too.
    programs.tmux-og.extraConfig = lib.mkIf hasWindow "set -as terminal-features ',xterm-kitty:bidi'";

    # Apps opened from Finder or a launch agent don't go through the CLI
    # wrapper, and setting the variable inside the bundle would break its
    # signature. Best effort: launchd does not order this before Tern's own
    # login agent, so only the seeded setting covers that start.
    launchd.agents.tern-env = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = ["/bin/launchctl" "setenv" "TERN_CRASH_REPORTS" "0"];
        RunAtLoad = true;
      };
    };
  };
}
