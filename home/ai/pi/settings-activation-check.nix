# Asserts that the generated `piSettings` activation script still carries the
# managed settings this repo promises: the compaction modelOverrides, the
# default model, and the merge helper path. A silent regression in
# ./default.nix would otherwise only show up on a real host's next switch.
{
  pkgs,
  data,
}:
pkgs.runCommand "pi-settings-activation-check" {
  nativeBuildInputs = [pkgs.gnugrep];
} ''
  set -euo pipefail
  data=${pkgs.lib.escapeShellArg data}
  grep -q '"compaction"' <<<"$data"
  grep -q '"modelOverrides"' <<<"$data"
  grep -q 'thresholdPercent' <<<"$data"
  grep -q 'pi-managed-settings-merge' <<<"$data"
  grep -q 'deepseek/deepseek-v4.1-flash-1017' <<<"$data"
  touch $out
''
