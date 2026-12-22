# Firewall side of nix-config.tern.remote; the service itself is a user unit in
# home/tern-remote.nix.
{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (config.services) tailscale;
  inherit (config.networking) firewall;
  # Fixed: a pairing code always names this port.
  port = 8376;
in {
  config = lib.mkIf config.nix-config.tern.remote.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
        message = "nix-config.tern.remote: Tern has no build for ${pkgs.stdenv.hostPlatform.system}.";
      }
      {
        assertion = tailscale.enable;
        message = "nix-config.tern.remote: needs services.tailscale.enable; the service listens on the tailnet address only.";
      }
      {
        # Tern recognises Tailscale by this name when it writes a pairing code.
        assertion = lib.hasPrefix "tailscale" tailscale.interfaceName;
        message = "nix-config.tern.remote: services.tailscale.interfaceName must start with \"tailscale\", not \"${tailscale.interfaceName}\".";
      }
      {
        assertion = firewall.enable && firewall.backend == "iptables";
        message = "nix-config.tern.remote: needs networking.firewall with the iptables backend, which keeps the port off every other interface.";
      }
    ];

    networking.firewall = {
      interfaces.${tailscale.interfaceName}.allowedUDPPorts = [port];
      # Linux accepts a packet for the tailnet address on any interface, and
      # trusted ones (container bridges) skip the port rules, so this goes
      # ahead of them.
      extraCommands = ''
        ip46tables -I nixos-fw ! -i ${tailscale.interfaceName} -p udp --dport ${toString port} -j nixos-fw-log-refuse
        ip46tables -I nixos-fw -i lo -p udp --dport ${toString port} -j nixos-fw-accept
      '';
    };
  };
}
