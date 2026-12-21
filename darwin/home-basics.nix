{
  inputs,
  self,
  ...
}: {config, ...}: {
  imports = [inputs.home-manager.darwinModules.home-manager];
  # Same integration as home.nix, with the minimal homeModules.basics profile.
  home-manager = {
    backupFileExtension = "bak";
    useUserPackages = true;
    useGlobalPkgs = true;
    users.${config.username}.imports = [self.homeModules.basics];
  };
}
