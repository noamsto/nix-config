{pkgs, ...}: let
  # writeShellApplication puts these on PATH, so the script doesn't depend on
  # whatever the session happens to provide. hyprctl and swaync-client stay
  # with the session: hyprctl is the compositor's own binary, and swaync-client
  # is best-effort (its errors are discarded by the script).
  recordScreen = pkgs.writeShellApplication {
    name = "record-screen";
    runtimeInputs = with pkgs; [
      coreutils
      ffmpeg
      findutils
      jq
      libnotify
      procps
      slurp
      vicinae
      wl-clipboard
      wl-screenrec
    ];
    text = builtins.readFile ./sh/record-screen.sh;
  };
in {
  home.packages = [recordScreen];
}
