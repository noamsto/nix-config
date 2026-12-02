# Regression suite for voxtype-submit: the real script against a stub wtype and
# a private runtime dir.
{pkgs}: let
  # Logs its arguments to $WTYPE_LOG instead of typing.
  stubWtype = pkgs.writeShellScriptBin "wtype" ''printf '%s\n' "$*" >>"$WTYPE_LOG"'';
  submit = import ./scripts/voxtype-submit.nix {
    inherit pkgs;
    wtype = stubWtype;
  };
in
  pkgs.runCommand "voxtype-submit-check" {
    nativeBuildInputs = with pkgs; [bats bash coreutils findutils];
  } ''
    export SUBMIT=${submit}/bin/voxtype-submit
    bats --tap ${./tests/voxtype-submit.bats}
    touch $out
  ''
