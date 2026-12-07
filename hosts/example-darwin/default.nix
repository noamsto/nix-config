# darwin evaluation fixture; evaluated from Linux, never built.
{self}: {...}: {
  imports = [
    self.darwinModules.default
    self.darwinModules.home
  ];

  nixpkgs.hostPlatform = "aarch64-darwin";
  system = {
    stateVersion = 6;
    primaryUser = "alice";
  };

  username = "alice";
  hostname = "example-darwin";
  networking.hostName = "example-darwin";
  users.users.alice.home = "/Users/alice";

  priors.personalStore = {
    id = "example-personal-store";
    remote = "ssh://git@example.invalid/example/personal-store.git";
  };
}
