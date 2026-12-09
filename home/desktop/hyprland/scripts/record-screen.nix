{pkgs, ...}: let
  # writeShellApplication puts these on PATH, so the script doesn't depend on
  # whatever the session happens to provide. vicinae and hyprctl stay with the
  # session: vicinae dmenu is an IPC client, so it must be the same build as the
  # running launcher, which the session PATH already provides.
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
      wl-clipboard
      wl-screenrec
    ];
    text = builtins.readFile ./sh/record-screen.sh;
  };
in {
  home.packages = [recordScreen];
}
