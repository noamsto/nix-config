# The voxtype service PATH must carry a shell: voxtype runs hooks and the OSD
# through `sh`. Compares store path strings only, so nothing is realised.
{
  pkgs,
  host,
}: let
  inherit (pkgs) lib;
  inherit (host) config;
  environment = config.home-manager.users.${config.username}.systemd.user.services.voxtype.Service.Environment;
  # systemd lets the last PATH= entry win.
  path = lib.removePrefix "PATH=" (lib.last (lib.filter (lib.hasPrefix "PATH=") environment));
  dirs = lib.splitString ":" (builtins.unsafeDiscardStringContext path);
  shellDir = builtins.unsafeDiscardStringContext "${host.pkgs.bash}/bin";
in
  pkgs.runCommand "voxtype-service-path-check" {} (
    if lib.elem shellDir dirs
    then "touch $out"
    else ''
      echo "voxtype service PATH has no shell: hooks run through sh" >&2
      exit 1
    ''
  )
