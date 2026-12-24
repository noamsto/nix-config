# Evaluation fixture for nixosModules.rpi, built with nixos-raspberrypi's
# lib.nixosSystem (see flake-modules/nixos-systems.nix). CI no longer builds it;
# a host substitutes the kernel from nixos-raspberrypi.cachix.org and compiles
# what that cache lacks.
{self}: {config, ...}: {
  imports = [
    self.nixosModules.rpi
  ];

  hostname = "example-rpi4";
  username = "user";

  nix-config.rpi = {
    board = "rpi4";
    sshAuthorizedKeys = ["ssh-ed25519 AAAAexample example@example.invalid"];
  };

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/NIXOS_SD";
      fsType = "ext4";
    };
    "/boot/firmware" = {
      device = "/dev/disk/by-label/FIRMWARE";
      fsType = "vfat";
    };
  };

  # nixos-raspberrypi's cache has the kernel's out and modules but not dev, so a
  # host building a dtbo or out-of-tree module would compile the kernel on the Pi.
  # Pulling dev into the closure builds it here. Nothing pushes it to our cache
  # any more: R2 holds the copy earlier CI runs pushed until the cache GC sweeps
  # it, and a Pi host compiles the kernel itself after that.
  system.extraDependencies = [config.boot.kernelPackages.kernel.dev];

  system.stateVersion = "26.05";
}
