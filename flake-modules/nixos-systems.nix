# NixOS system configurations
{inputs, ...}: let
  inherit (inputs) nixpkgs self;
in {
  flake = {
    nixosConfigurations = {
      # Evaluation fixtures: `nix flake check --no-build` evaluates all three, and
      # no CI job builds a host. Build one locally as a final gate.
      example = nixpkgs.lib.nixosSystem {modules = [(import ../hosts/example {inherit self;})];};
      example-desktop = nixpkgs.lib.nixosSystem {modules = [(import ../hosts/example-desktop {inherit self;})];};
      # nixos-raspberrypi's own nixosSystem: it injects the specialArg its board
      # modules need and evaluates against its own (cached) nixpkgs.
      example-rpi4 = inputs.nixos-raspberrypi.lib.nixosSystem {modules = [(import ../hosts/example-rpi4 {inherit self;})];};
    };
  };
}
