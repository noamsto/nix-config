{pkgs}:
pkgs.runCommand "tern-seed-tests" {
  nativeBuildInputs = with pkgs; [bats coreutils jq];
  TERN_SEED = ./tern-seed.sh;
} ''
  bats ${./tern-seed.bats}
  touch $out
''
