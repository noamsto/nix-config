{
  config,
  pkgs,
  ...
}: let
  # writeShellApplication puts these on PATH, so the script doesn't depend on
  # whatever the session happens to provide. vicinae comes from the Home Manager
  # module: its dmenu is an IPC client, so it must match the running launcher.
  # hyprctl stays with the session, as the compositor's own binary.
  recordScreen = pkgs.writeShellApplication {
    name = "record-screen";
    runtimeInputs = with pkgs;
      [
        coreutils
        ffmpeg
        findutils
        jq
        libnotify
        procps
        slurp
        wl-clipboard
        wl-screenrec
      ]
      ++ [config.programs.vicinae.package];
    text = builtins.readFile ./sh/record-screen.sh;
  };
in {
  home.packages = [recordScreen];
}
