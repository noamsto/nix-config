{inputs, ...}: {
  pkgs,
  lib,
  config,
  options,
  osConfig,
  ...
}: let
  inherit (config.theme) palette;
  kittyBidi =
    osConfig.nix-config.terminal.kittyBidi.enable
    && (pkgs.stdenv.hostPlatform.isDarwin
      || (pkgs.stdenv.hostPlatform.isLinux && osConfig.desktop.isEnabled));
  bidiShell = osConfig.nix-config.terminal.bidiShell.enable || kittyBidi;

  baseTmux = options.programs.tmux-og.tmuxPackage.default;
  bidiTmux = pkgs.symlinkJoin {
    name = "${baseTmux.name}-kitty-bidi";
    paths = [baseTmux];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      wrapProgram $out/bin/tmux --run 'if [ -n "''${KITTY_BIDI-}" ]; then set -- -T bidi "$@"; fi'
    '';
    meta.mainProgram = "tmux";
  };

  mkKittyTheme = p: ''
    foreground              ${p.text}
    background              ${p.base}
    selection_foreground    ${p.base}
    selection_background    ${p.rosewater}

    cursor                  ${p.rosewater}
    cursor_text_color       ${p.base}

    url_color               ${p.rosewater}

    active_border_color     ${p.lavender}
    inactive_border_color   ${p.overlay0}
    bell_border_color       ${p.yellow}

    active_tab_foreground   ${p.crust}
    active_tab_background   ${p.mauve}
    inactive_tab_foreground ${p.text}
    inactive_tab_background ${p.mantle}
    tab_bar_background      ${p.crust}

    mark1_foreground ${p.base}
    mark1_background ${p.lavender}
    mark2_foreground ${p.base}
    mark2_background ${p.mauve}
    mark3_foreground ${p.base}
    mark3_background ${p.sapphire}

    color0  ${p.surface1}
    color8  ${p.surface2}
    color1  ${p.red}
    color9  ${p.red}
    color2  ${p.green}
    color10 ${p.green}
    color3  ${p.yellow}
    color11 ${p.yellow}
    color4  ${p.blue}
    color12 ${p.blue}
    color5  ${p.pink}
    color13 ${p.pink}
    color6  ${p.teal}
    color14 ${p.teal}
    color7  ${p.subtext1}
    color15 ${p.subtext0}
  '';
in {
  imports = [
    {
      options.terminal.kittyBidi.prompt = lib.mkOption {
        type = lib.types.bool;
        default = false;
        internal = true;
        description = "Whether the starship prompt carries the kitty-bidi marks.";
      };
    }
  ];

  terminal.kittyBidi.prompt = kittyBidi;

  # The kitty wrapper from the fork sets KITTY_BIDI (on darwin, where the app is
  # launched without that wrapper, kitty.conf's `env` does), so the sequences only
  # go to the fork; stock kitty and other terminals never receive them.
  #
  # Inside tmux the mode goes to the pane unconditionally (`bidiShell`: on for
  # `bidiShell.enable` or kittyBidi): the fork tracks the mode per pane and
  # emits isolates only to clients with the bidi feature, so a pane mirrored
  # onto another host's tmux still sets its mode. The outside-tmux send, prompt
  # marks, `update-environment` and the `-T bidi` wrapper are kittyBidi-only;
  # KITTY_BIDI is copied into the session env on attach and is read only by the
  # prompt-mark predicate.
  #
  # kitty-bidi reports the same TERM as stock kitty, so a terminal-features
  # entry cannot tell them apart. `-T bidi` is per client, and wrapping the
  # package covers the kitty `shell` launcher, `tmux attach` and `tmux new`.
  programs = {
    fish.interactiveShellInit = lib.mkMerge [
      (lib.mkIf kittyBidi ''
        if set -q KITTY_BIDI; and not set -q TMUX
          printf '\e[8h\e[?2501h'
        end
      '')
      (lib.mkIf bidiShell ''
        function __kitty_bidi_tmux --on-event fish_prompt
          set -q TMUX; or return
          printf '\e[8h\e[?2501h'
        end
      '')
      (lib.mkIf kittyBidi ''
        # starship reads these through env_var and renders nothing when unset.
        # Re-evaluated every prompt. Inside tmux they follow the session env's
        # KITTY_BIDI (the attached client), so a client reattaching from a
        # non-bidi terminal erases them; the mode sends above are unconditional.
        function __kitty_bidi_prompt_marks --on-event fish_prompt
          if set -q TMUX
            tmux show-environment KITTY_BIDI 2>/dev/null | string match -q 'KITTY_BIDI=*'
          else
            set -q KITTY_BIDI
          end
          and set -gx KITTY_BIDI_LRM \u200e
          and set -gx KITTY_BIDI_FSI \u2068
          or set -e KITTY_BIDI_LRM KITTY_BIDI_FSI
        end

        # The PDI closes the prompt's open FSI before the command's output.
        # Only starship's prompt render needs the marks; erasing them before each
        # command keeps them out of children (a tmux server started here would
        # hand them to a bash pane attached from a plain terminal).
        function __kitty_bidi_prompt_marks_clear --on-event fish_preexec
          set -q KITTY_BIDI_FSI; and printf '\u2069'
          set -e KITTY_BIDI_LRM KITTY_BIDI_FSI
        end
      '')
    ];

    tmux-og = {
      extraConfig = lib.mkIf kittyBidi ''
        set -ga update-environment KITTY_BIDI
      '';
      tmuxPackage = lib.mkIf kittyBidi bidiTmux;
    };
  };

  programs.kitty = {
    enable = true;
    # darwin installs kitty.app at a fixed path (the Homebrew cask, or the fork's
    # app re-signed by the host when kittyBidi is on) so its TCC grants survive
    # version bumps — rationale in the Mac host config (private flake), which
    # also puts kitty/kitten on PATH. Linux has no TCC, so it uses nixpkgs, or
    # the bidi fork when kittyBidi is on.
    package =
      if pkgs.stdenv.hostPlatform.isDarwin
      then null
      else if kittyBidi
      then inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.kitty-bidi
      else pkgs.kitty;
    # Default dark theme - ensures kitty starts themed before theme-toggle runs.
    # theme-toggle replaces this include line at runtime with the saved preference.
    extraConfig = ''
      include ${config.xdg.configHome}/kitty/themes/${palette.dark.name}.conf
    '';
    settings = {
      env = lib.mkIf (kittyBidi && pkgs.stdenv.hostPlatform.isDarwin) "KITTY_BIDI=1";
      background_opacity = "0.92";
      dynamic_background_opacity = true;

      cursor_trail = 3;
      cursor_trail_decay = "0.1 0.5";

      font_family = "FiraCode Nerd Font Medium";
      bold_font = "FiraCode Nerd Font Bold";
      italic_font = "FiraCode Nerd Font Medium Italic";
      bold_italic_font = "FiraCode Nerd Font Bold Italic";
      font_size = 12;
      font_features = "Fira +zero +ss01";
      # Fira Code has no Hebrew glyphs; Cascadia's Hebrew is monospace.
      symbol_map = "U+0590-U+05FF,U+FB1D-U+FB4F CaskaydiaCove Nerd Font Mono";

      confirm_os_window_close = 0;
      hide_window_decorations = "titlebar-only";
      remember_window_size = false;
      initial_window_width = "120c";
      initial_window_height = "30c";

      # kitty 0.47+ draws an OSC 9;4 progress bar on the top edge by default;
      # long-running CLI tools (Claude Code among them) keep it lit.
      progress_bar = "hidden";

      mouse_hide_wait = -1; # hide immediately when typing
      shell_integration = "enabled";

      # macOS: treat both Option keys as Alt/Meta so Option-based bindings (e.g.
      # tmux's M-H/M-L window switching) reach the app instead of composing
      # special characters. No-op on Linux.
      macos_option_as_alt = "yes";

      tab_bar_edge = "top";
      tab_bar_style = "powerline";
      tab_powerline_style = "slanted";

      enable_audio_bell = false;
      visual_bell_duration = "0.0";

      # Wayland perf: lower delays, let compositor handle vsync
      repaint_delay = 6;
      input_delay = 2;
      sync_to_monitor = false;

      wheel_scroll_multiplier = "3.0";
      touch_scroll_multiplier = "1.5";
      clipboard_control = "write-clipboard write-primary read-clipboard-ask read-primary-ask";

      single_window_margin_width = -1;
      scrollback_lines = 10000;
      scrollback_pager_history_size = 0; # use all scrollback for pager
      window_padding_width = 8;
      wayland_titlebar_color = "background";
      update_check_interval = 0;

      allow_remote_control = true;
      listen_on = "unix:/tmp/kitty";
      startup_session = "none";

      # Linux: systemctl start is synchronous + idempotent — it blocks until the
      # unit is active (server created in its own scope) or returns immediately,
      # so the server is never created inside kitty's scope; point tmux at the
      # $XDG_RUNTIME_DIR socket. darwin: no login agent, so this creates the server
      # on the default /tmp socket. kitty sets a UTF-8 LANG on macOS when launched
      # without one (kitty's ensure_macos_locale), so pbcopy sees UTF-8. GUI-launched
      # apps inherit launchd's minimal PATH (no nix profile), so prepend the
      # per-user profile bin — otherwise `tmux` isn't found and the window closes
      # on launch. The profile path resolves the lazytmux-wrapped tmux.
      shell = let
        checkout = lib.escapeShellArg osConfig.nix-config.checkoutPath;
        # The fish command is escaped as one argument, so the path's own
        # quoting nests safely inside it.
        fishCmd =
          if pkgs.stdenv.hostPlatform.isDarwin
          then "set -gx PATH /etc/profiles/per-user/${config.home.username}/bin $PATH; tmux attach -t nix-config || tmux new -As nix-config -c ${checkout}"
          else "systemctl --user start tmux-startup.service && TMUX_TMPDIR=/run/user/$(id -u) tmux attach -t nix-config || TMUX_TMPDIR=/run/user/$(id -u) tmux new -As nix-config -c ${checkout}";
      in "${pkgs.fish}/bin/fish -l -c ${lib.escapeShellArg fishCmd}";
    };

    keybindings = {
      "ctrl+equal" = "increase_font_size";
      "ctrl+minus" = "decrease_font_size";
      "ctrl+shift+equal" = "restore_font_size";
      "ctrl+shift+c" = "copy_to_clipboard";
      "ctrl+shift+v" = "paste_from_clipboard";
      "ctrl+shift+minus" = "no_op";
      "shift+enter" = "send_text all \\e[13;2u";
      # Hyper (⌥⌘, karabiner.nix) is WM-exclusive, but kitty's default ⌥⌘S
      # toggles Secure Keyboard Entry, which persists across launches and
      # pauses every Option and Hyper shortcut system-wide while kitty is
      # focused.
      "opt+cmd+s" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin "no_op";

      # Using tmux instead
      "ctrl+shift+t" = "no_op";
      "ctrl+shift+w" = "no_op";
      "ctrl+shift+right" = "no_op";
      "ctrl+shift+left" = "no_op";
      "ctrl+shift+n" = "no_op";
      "ctrl+shift+enter" = "no_op";
      "ctrl+shift+]" = "no_op";
      "ctrl+shift+[" = "no_op";
      "ctrl+shift+." = "no_op";
      "ctrl+shift+," = "no_op";
      "ctrl+shift+q" = "no_op";
      "ctrl+shift+1" = "no_op";
      "ctrl+shift+2" = "no_op";
      "ctrl+shift+3" = "no_op";
      "ctrl+shift+4" = "no_op";
      "ctrl+shift+5" = "no_op";
      "ctrl+shift+6" = "no_op";
      "ctrl+shift+7" = "no_op";
      "ctrl+shift+8" = "no_op";
      "ctrl+shift+9" = "no_op";
    };
  };

  xdg.configFile = {
    "kitty/themes/${palette.dark.name}.conf".text = mkKittyTheme palette.dark;
    "kitty/themes/${palette.light.name}.conf".text = mkKittyTheme palette.light;
  };
}
