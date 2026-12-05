{pkgs}: let
  ov = import ./model-overrides.nix {inherit (pkgs) lib;};
  mergeJq = pkgs.writeText "pi-managed-settings-merge.jq" ov.mergeJq;
  managed = builtins.toJSON {
    defaultModel = "new";
    compaction = {inherit (ov) modelOverrides;};
  };
in
  pkgs.runCommand "pi-model-overrides-check" {nativeBuildInputs = [pkgs.jq];} ''
    set -euo pipefail

    printf '%s' ${pkgs.lib.escapeShellArg (builtins.toJSON ov.modelOverrides)} > overrides.json

    jq -e 'length == ${toString (builtins.length ov.largeContextModels)}' overrides.json
    jq -e 'all(.[]; .thresholdPercent >= 1 and .thresholdPercent <= 100)' overrides.json
    jq -e '."openrouter/deepseek/deepseek-v4.1-flash-1017".thresholdPercent == 40' overrides.json
    jq -e '."anthropic/claude-opus-5".thresholdPercent == 40' overrides.json

    printf '%s' ${pkgs.lib.escapeShellArg (builtins.toJSON {
      theme = "dark";
      defaultModel = "old";
      compaction = {
        keepRecentTokens = 12345;
        modelOverrides."user/model".reserveTokens = 1;
      };
    })} > fixture.json

    jq -S -f ${mergeJq} --argjson m ${pkgs.lib.escapeShellArg managed} fixture.json > merged.json

    jq -e '.theme == "dark"' merged.json
    jq -e '.defaultModel == "new"' merged.json
    jq -e '.compaction.keepRecentTokens == 12345' merged.json
    jq -e '.compaction.modelOverrides."user/model".reserveTokens == 1' merged.json
    jq -e '.compaction.modelOverrides."openrouter/deepseek/deepseek-v4.1-flash-1017".thresholdPercent == 40' merged.json

    jq -S -f ${mergeJq} --argjson m ${pkgs.lib.escapeShellArg managed} merged.json > merged2.json
    diff merged.json merged2.json

    touch $out
  ''
