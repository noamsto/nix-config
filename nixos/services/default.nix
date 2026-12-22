{applyKeyed, ...}: {
  imports = [
    ./tlp.nix
    ./tailscale.nix
    (applyKeyed ./airconnect.nix)
    (applyKeyed ./jellyfin.nix)
    ./local-proxy.nix
    ./agent-dashboard.nix
    ./agent-deploy.nix
    ./tern-remote.nix
  ];
}
