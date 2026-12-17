{
  lib,
  pkgs,
  config,
  ...
}: let
  support = "${config.home.homeDirectory}/Library/Application Support";
  # Own user data dir: isolated cookies, extensions and singleton lock, so this
  # instance runs next to the personal Chrome.
  dataDir = "${support}/Google/Chrome-Claude";

  # Claude in Chrome and 1Password, installed from the Chrome Web Store into this
  # data dir only (Chromium's per-user external-extension mechanism).
  extensionIds = [
    "fcoeoabgfenejglbffodgkkbkcdhcgfn" # Claude in Chrome
    "aeblfdkhhhdcdjpifhhbdiojplfjncoa" # 1Password
  ];

  # Dedicated Chrome instance for Claude Code's browser integration, launched
  # with the same command name the Linux desktop uses. The --user-data-dir flag
  # is what isolates it and can't be set any other way, so this wrapper is the
  # entry point.
  #
  # Chromium reads native messaging hosts from <user-data-dir>/NativeMessagingHosts,
  # but Claude Code and 1Password write their manifests into Chrome's default
  # profile dir. Those files are owned by those tools, so they are linked at
  # every launch rather than frozen at activation: updates keep working, and an
  # absent source (e.g. before `claude --chrome` first ran) is just skipped.
  chromium-claude = pkgs.writeShellApplication {
    name = "chromium-claude";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      data_dir=${lib.escapeShellArg dataDir}
      chrome_hosts=${lib.escapeShellArg "${support}/Google/Chrome/NativeMessagingHosts"}
      hosts="$data_dir/NativeMessagingHosts"

      mkdir -p "$hosts"

      # link_manifest <file>: link Chrome's copy into this data dir, or drop a stale link.
      link_manifest() {
        local file=$1
        if [ -e "$chrome_hosts/$file" ]; then
          ln -sfn "$chrome_hosts/$file" "$hosts/$file"
        else
          rm -f "$hosts/$file"
        fi
      }

      link_manifest com.anthropic.claude_code_browser_extension.json
      link_manifest com.1password.1password.json

      exec "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
        --user-data-dir="$data_dir" "$@"
    '';
  };
in
  lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    home.packages = [chromium-claude];

    home.file = lib.listToAttrs (map (id:
        lib.nameValuePair "${lib.removePrefix "${config.home.homeDirectory}/" dataDir}/External Extensions/${id}.json" {
          text = builtins.toJSON {external_update_url = "https://clients2.google.com/service/update2/crx";};
        })
      extensionIds);
  }
