{inputs, ...}: {
  lib,
  pkgs,
  ...
}: {
  imports = [inputs.tmux-og.homeManagerModules.default];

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
  };
}
