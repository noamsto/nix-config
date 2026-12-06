# Plain callPackage-able package, not a module; karabiner.nix calls it.
{
  writeShellApplication,
  coreutils,
  jq,
  terminal-notifier,
}:
writeShellApplication {
  name = "screenshot-area";
  runtimeInputs = [coreutils jq terminal-notifier];
  text = ''
    tmp=$(mktemp --suffix .png)
    trap 'rm -f "$tmp"' EXIT

    copy() {
      osascript -e "set the clipboard to (read (POSIX file \"$tmp\") as «class PNGf»)"
    }

    # Esc leaves tmp empty
    /usr/sbin/screencapture -i -x "$tmp"
    [ -s "$tmp" ] || exit 0
    copy

    result=$(terminal-notifier -title Screenshot -message "Copied to clipboard" \
      -actions Save,Edit -json -timeout 15 -contentImage "$tmp")
    action=$(jq -r '.activationValue // .activationType // empty' <<<"$result")

    case $action in
      Save)
        dir="$HOME/Pictures/Screenshots"
        mkdir -p "$dir"
        cp "$tmp" "$dir/$(date +%Y-%m-%d_%H-%M-%S).png"
        ;;
      Edit | contentsClicked)
        before=$(stat -c %Y "$tmp")
        open -a Preview "$tmp"
        # Preview has no completion signal; wait for it to save over tmp
        for _ in $(seq 600); do
          sleep 1
          [ "$(stat -c %Y "$tmp")" != "$before" ] && break
        done
        copy
        ;;
    esac
  '';
}
