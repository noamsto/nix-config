{
  lib,
  pkgs,
  ...
}: {
  # Cross-platform: the module gates its Linux systemd / darwin launchd internals.
  programs.tmux-og = {
    enable = true;
    # macOS: use the otherwise-unused § key (left of 1 on Mac ISO keyboards) as
    # prefix. Linux keeps the lazytmux default (backtick).
    prefix = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin "§";
    # macOS: launchd-started tmux servers capture a stale $SHELL (/bin/zsh), so
    # panes open in zsh even though the account shell is fish. Pin default-shell.
    # Linux propagates the login shell fine, so leave it at the default there.
    defaultShell = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (lib.getExe pkgs.fish);
    extraConfig = ''
      # Hebrew (`xkb il`) layout: each letter repeats the action of the English key on
      # the same physical key, so copy mode works without switching layouts. Only the
      # lowercase letters need a binding: `il` yields the Latin capitals on shift
      # (shift+g is G), and digits/punctuation stay where the US layout puts them.
      # Each target mirrors the copy-mode-vi default, except y, which tmux-og rebinds
      # to copy-pipe (stays in sync by hand).
      bind-key -T copy-mode-vi י send-keys -X cursor-left
      bind-key -T copy-mode-vi ח send-keys -X cursor-down
      bind-key -T copy-mode-vi ל send-keys -X cursor-up
      bind-key -T copy-mode-vi ך send-keys -X cursor-right
      bind-key -T copy-mode-vi ע send-keys -X history-top
      bind-key -T copy-mode-vi נ send-keys -X previous-word
      bind-key -T copy-mode-vi ק send-keys -X next-word-end
      bind-key -T copy-mode-vi ה send-keys -X begin-selection
      bind-key -T copy-mode-vi ט send-keys -X copy-pipe
      bind-key -T copy-mode-vi מ send-keys -X search-again
    '';
  };
}
