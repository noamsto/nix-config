{
  applyKeyed,
  inputs,
  ...
}: {
  lib,
  pkgs,
  osConfig,
  ...
}: {
  # Minimal profile for a fresh Mac: theme, kitty, fish, starship, tmux-og, nvim
  # and OmniWM. Opt-in groups (homeModules.ai, git, ssh, ...) import alongside.
  imports = [
    ./theme
    ./darwin/theme
    ./darwin/omniwm
    (applyKeyed ./terminal/kitty)
    ./terminal/fish
    ./terminal/starship.nix
    inputs.tmux-og.homeManagerModules.default
    ./terminal/tmux.nix
    (applyKeyed ./nvim)
    ./checkout-check.nix
  ];

  home = {
    inherit (osConfig) username;
    homeDirectory = "/Users/${osConfig.username}";
    stateVersion = "23.05";
    enableNixpkgsReleaseCheck = false;
    # Tools the fish aliases and fzf/tmux configs call.
    packages = with pkgs; [eza fd ripgrep jq];
  };

  programs = {
    bat.enable = true;
    home-manager.enable = true;
  };
}
