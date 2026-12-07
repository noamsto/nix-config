{
  lib,
  pkgs,
  ...
}: {
  imports = [
    ./aerospace.nix
    ./chrome-claude.nix
    ./karabiner.nix
    ./nh.nix
    ./nix-access-tokens.nix
    ./theme
    ./lemonade.nix
    ./xcodebuildmcp.nix
  ];

  # GUI apps not covered by Homebrew casks. ytm-rs (YouTube Music client) has no
  # matching cask, so it is repackaged from the release zip; AeroSpace binds
  # Hyper+Y to launch it, mirroring the Hyprland $mainMod+Y bind. Maccy is the
  # clipboard history behind Hyper+V (karabiner.nix).
  home.packages = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin [pkgs.ytm-rs pkgs.maccy];

  launchd.agents.maccy = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      ProgramArguments = ["${pkgs.maccy}/Applications/Maccy.app/Contents/MacOS/Maccy"];
      RunAtLoad = true;
      KeepAlive = {SuccessfulExit = false;};
    };
  };

  # NOTE: trust.json is no longer managed here. Homebrew 6.0's `brew bundle`
  # self-grants trust (the Brewfile marks entries `trusted: true`) and *writes*
  # ~/.config/homebrew/trust.json plus a `.lock` sibling, so a read-only store
  # symlink at that path would make brew abort with `Permission denied`. brew
  # owns the file now; activation points XDG_CONFIG_HOME here too — see
  # the Mac host config (private flake).
}
