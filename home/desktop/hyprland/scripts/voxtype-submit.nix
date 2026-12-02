{
  pkgs,
  wtype ? pkgs.wtype,
}:
pkgs.writeShellApplication {
  name = "voxtype-submit";
  runtimeInputs = [pkgs.coreutils pkgs.findutils wtype];
  text = builtins.readFile ./voxtype-submit.sh;
}
