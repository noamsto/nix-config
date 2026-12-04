{
  config,
  lib,
  pkgs,
  ...
}: let
  # Sensible defaults enforced on every switch while leaving user-managed keys
  # (trustedWorkspaces, permissions, gcp, etc.) intact. agy rewrites and
  # normalizes settings.json at startup (dropping default-valued keys like
  # colorScheme = "terminal") with mode 0600, so it must remain a regular
  # writable file rather than a Nix store symlink.
  managedSettings = {
    editorMode = "vim";
    vimInsertFirst = true;
    colorScheme = "terminal";
    model = "Orchestrator (Neon)";
  };
  managedJSON = builtins.toJSON managedSettings;
  jq = lib.getExe pkgs.jq;
  mkdir = "${pkgs.coreutils}/bin/mkdir";
  mktemp = "${pkgs.coreutils}/bin/mktemp";
  chmod = "${pkgs.coreutils}/bin/chmod";
  mv = "${pkgs.coreutils}/bin/mv";
  rm = "${pkgs.coreutils}/bin/rm";

  # agy's global customizations live under ~/.gemini/config/plugins. This plugin
  # carries the shared conventions as its rules, and the locally authored skills
  # plus the catalog's Claude-target skills as its skills. Copied at activation,
  # as the dispatcher's agy plugin is.
  personalPlugin = pkgs.runCommandLocal "agy-plugin-personal" {} ''
    mkdir -p $out/rules $out/skills
    cp ${../AGENTS.shared.md} $out/rules/AGENTS.md
    cp -rL ${../claude-code/skills}/. $out/skills/
    cp -rL ${config.programs.agent-skills.targetBundlePaths.claude}/. $out/skills/
    echo ${lib.escapeShellArg (builtins.toJSON {name = "personal";})} > $out/plugin.json
  '';
in {
  home = {
    # Installs the `agy` binary (Antigravity CLI, from the llm-agents overlay).
    packages = [pkgs.antigravity-cli];

    activation.antigravitySettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      dir="$HOME/.gemini/antigravity-cli"
      file="$dir/settings.json"
      managed=${lib.escapeShellArg managedJSON}
      tmp=""
      if [[ -v DRY_RUN ]]; then
        echo "antigravity: would enforce defaults in $file"
      elif [ -L "$file" ]; then
        warnEcho "antigravity: $file is a symlink; leaving it untouched"
      elif [ ! -e "$file" ]; then
        if ! { ${mkdir} -p "$dir" \
          && tmp=$(${mktemp} "$dir/.settings.json.XXXXXX") \
          && ${jq} -n --argjson m "$managed" '$m' > "$tmp" \
          && ${chmod} 600 "$tmp" \
          && ${mv} -f "$tmp" "$file"; }; then
          warnEcho "antigravity: could not create $file"
        fi
      elif ! ${jq} -s -e 'length == 1 and (.[0] | type == "object")' "$file" > /dev/null 2>&1; then
        warnEcho "antigravity: $file is not a valid JSON object; leaving it untouched"
      elif ${jq} -e --argjson m "$managed" '(. + $m) == .' "$file" > /dev/null 2>&1; then
        verboseEcho "antigravity: defaults already set in $file"
      elif ! { tmp=$(${mktemp} "$dir/.settings.json.XXXXXX") \
        && ${jq} --argjson m "$managed" '. + $m' "$file" > "$tmp" \
        && ${chmod} 600 "$tmp" \
        && ${mv} -f "$tmp" "$file"; }; then
        warnEcho "antigravity: could not update $file"
      fi
      [ -z "$tmp" ] || ${rm} -f "$tmp" || true
    '';

    activation.antigravityPersonalPlugin = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run rm -rf "$HOME/.gemini/config/plugins/personal"
      run mkdir -p "$HOME/.gemini/config/plugins"
      run cp -rL ${personalPlugin} "$HOME/.gemini/config/plugins/personal"
      run chmod -R u+w "$HOME/.gemini/config/plugins/personal"
    '';
  };
}
