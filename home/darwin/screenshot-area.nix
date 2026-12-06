# Plain callPackage-able package, not a module; karabiner.nix calls it.
{
  writeShellApplication,
  coreutils,
  terminal-notifier,
}:
writeShellApplication {
  name = "screenshot-area";
  runtimeInputs = [coreutils terminal-notifier];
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
      -action Save,Edit -timeout 15 -contentImage "$tmp") || true

    case $result in
      Save)
        dir="$HOME/Pictures/Screenshots"
        mkdir -p "$dir"
        cp "$tmp" "$dir/$(date +%Y-%m-%d_%H-%M-%S).png"
        ;;
      Edit | @ACTIONCLICKED)
        before=$(stat -c %Y "$tmp")
        open -a Preview "$tmp"
        # Preview has no completion signal: re-copy on every save until it
        # closes the document (or ~10 min pass), so the EXIT trap rarely
        # deletes an open file
        for i in $(seq 600); do
          sleep 1
          now=$(stat -c %Y "$tmp")
          if [ "$now" != "$before" ]; then
            copy
            before=$now
          fi
          # Preview needs a few seconds to open the document
          [ "$i" -gt 10 ] || continue
          pgrep -qx Preview || break
          if ! docs=$(osascript -e 'tell application "Preview" to get path of every document' 2>/dev/null); then
            terminal-notifier -title Screenshot -message "Automation permission for Preview missing"
            break
          fi
          [[ $docs == *"$tmp"* ]] || break
        done
        # a save right before closing lands after the last mtime check
        [ "$(stat -c %Y "$tmp")" = "$before" ] || copy
        ;;
    esac
  '';
}
