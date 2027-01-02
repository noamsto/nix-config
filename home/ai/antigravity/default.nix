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

  personalPlugin = pkgs.runCommandLocal "agy-plugin-personal" {} ''
    mkdir -p $out/rules $out/skills
    # agy applies a plugin rule without a trigger: frontmatter only as AGENTS.md.
    cp ${../AGENTS.shared.md} $out/rules/AGENTS.md
    cp -rL ${../claude-code/skills}/. $out/skills/
    chmod -R u+w $out/skills
    # That one is for other agents to call agy.
    rm -r $out/skills/agy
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
      p="$HOME/.gemini/config/plugins/personal"
      [ ! -e "$p" ] || run chmod -R u+w "$p"
      run rm -rf "$p"
      run mkdir -p "$HOME/.gemini/config/plugins"
      run cp -rL ${personalPlugin} "$p"
      run chmod -R u+w "$p"
    '';
  };
}
