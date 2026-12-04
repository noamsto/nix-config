# Grok Build, installed by its vendor installer (~/.local/bin/grok), not packaged
# here. Its home rules come from ~/.grok/rules/*.md; its config is ~/.grok/config.toml.
{
  config,
  lib,
  pkgs,
  osConfig,
  ...
}: let
  yq = lib.getExe pkgs.yq-go;
  mkdir = "${pkgs.coreutils}/bin/mkdir";
  mktemp = "${pkgs.coreutils}/bin/mktemp";
  chmod = "${pkgs.coreutils}/bin/chmod";
  mv = "${pkgs.coreutils}/bin/mv";
  rm = "${pkgs.coreutils}/bin/rm";
in {
  home = {
    file.".grok/rules/shared-conventions.md".source =
      config.lib.file.mkOutOfStoreSymlink "${osConfig.nix-config.checkoutPath}/home/ai/AGENTS.shared.md";

    # Grok rewrites config.toml when a /settings save changes a key, so it must
    # stay a regular file. Only this one key is enforced; the rest is left as
    # written. Cursor skills are off because the dispatcher's Cursor-flavoured
    # skills would otherwise tell Grok it runs on Cursor.
    activation.grokConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
      dir="$HOME/.grok"
      file="$dir/config.toml"
      # yq's TOML encoder can move later keys into the wrong table, so the
      # rewrite is accepted only if it decodes to the intended change.
      set_key='.compat.cursor.skills = false'
      tmp=""
      if [[ -v DRY_RUN ]]; then
        echo "grok: would enforce compat.cursor.skills = false in $file"
      elif [ -L "$file" ]; then
        warnEcho "grok: $file is a symlink; leaving it untouched"
      elif [ -e "$file" ] && ${yq} -p toml -e '.compat.cursor.skills == false' "$file" > /dev/null 2>&1; then
        verboseEcho "grok: compat.cursor.skills already off in $file"
      else
        src=/dev/null
        if [ -e "$file" ]; then src="$file"; fi
        if ! { ${mkdir} -p "$dir" \
          && tmp=$(${mktemp} "$dir/.config.toml.XXXXXX") \
          && ${yq} -p toml -o toml "$set_key" "$src" > "$tmp" \
          && [ "$(${yq} -p toml -o json "$set_key" "$src")" = "$(${yq} -p toml -o json . "$tmp")" ] \
          && ${chmod} 600 "$tmp" \
          && ${mv} -f "$tmp" "$file"; }; then
          warnEcho "grok: could not update $file"
        fi
      fi
      [ -z "$tmp" ] || ${rm} -f "$tmp" || true
    '';
  };
}
