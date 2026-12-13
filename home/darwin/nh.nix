{
  lib,
  pkgs,
  osConfig,
  ...
}:
# On macOS, home-manager is a nix-darwin module (not a standalone
# homeConfigurations output), so the rebuild command is `nh darwin switch`, not
# `nh home switch`. Enabling programs.nh here sets NH_FLAKE to the repo path so
# `nh darwin switch` (and `nh os`/`nh home`) work with no flake argument.
#
# The `nh` wrapper below moves `nh darwin switch` out of tmux into a kitty tab.
# Home Manager's activation creates links in other apps' protected data folders
# (e.g. ~/Library/Application Support/Firefox), which macOS allows only for a
# process whose responsible app holds the app-data grant. A tmux pane has no
# app bundle, so the grant is refused; kitty holds it.
lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
  programs.nh = {
    enable = true;
    flake = osConfig.flakePath; # /Users/<user>/nix-config → exports NH_FLAKE
  };

  xdg.configFile."fish/functions/nh.fish".text = ''
    function nh --wraps nh --description 'Run nh darwin switch in a kitty tab when inside tmux'
        if not set -q TMUX; or not test "$argv[1]" = darwin; or not test "$argv[2]" = switch
            command nh $argv
            return
        end

        # The tmux server outlives kitty, so an inherited KITTY_LISTEN_ON can
        # name a socket from a kitty that has since restarted.
        set -l socket $KITTY_LISTEN_ON
        if not test -S (string replace -r '^unix:' "" -- "$socket")
            set socket
        end
        if test -z "$socket"
            for s in (command ls -t /tmp/kitty-* 2>/dev/null)
                if test -S $s; and test -O $s
                    set socket unix:$s
                    break
                end
            end
        end
        if test -z "$socket"
            echo 'nh: no kitty socket found; run `command nh darwin switch` from a kitty window' >&2
            return 1
        end

        set -l cmd "command nh "(string join ' ' -- (string escape -- $argv))
        echo 'nh: running darwin switch in a kitty tab (tmux panes lack the app-data grant)'
        if not kitten @ --to $socket launch --type=tab --cwd=$PWD --hold --tab-title 'nh darwin switch' (status fish-path) -l -c $cmd
            echo 'nh: could not open a kitty tab; run `command nh darwin switch` from a kitty window' >&2
            return 1
        end
    end
  '';
}
