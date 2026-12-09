# Plain callPackage-able package, not a module; karabiner.nix calls it.
{
  writeShellApplication,
  coreutils,
  ffmpeg-headless,
  terminal-notifier,
}:
writeShellApplication {
  name = "record-screen";
  runtimeInputs = [coreutils ffmpeg-headless terminal-notifier];
  text = ''
    # Usage: record-screen [mp4|gif]. A second call of the same type stops
    # the recording that the first call started and is still waiting on.
    type=''${1:-mp4}
    case $type in
      mp4) keys="Hyper+Shift+R" ;;
      gif) keys="Hyper+Shift+G" ;;
      *)
        echo "Usage: record-screen [mp4|gif]" >&2
        exit 1
        ;;
    esac

    state="''${TMPDIR:-/tmp}/record-screen"
    mkdir -p "$state"

    # The comm check keeps a stale pid file (SIGKILL, reboot) from signalling
    # an unrelated process that reused the pid
    if [ -s "$state/pid" ] && [ -s "$state/type" ] &&
      [[ $(ps -p "$(cat "$state/pid")" -o comm= 2>/dev/null) == *screencapture ]]; then
      active=$(cat "$state/type")
      if [ "$active" = "$type" ]; then
        kill -INT "$(cat "$state/pid")"
      else
        terminal-notifier -title "Recording" -group record-screen \
          -message "A ''${active^^} recording is active"
      fi
      exit 0
    fi

    out_dir="$HOME/Pictures/Records"
    mkdir -p "$out_dir"
    work=$(mktemp -d)
    # Held-open FIFO as stdin: screencapture -v stops on EOF/any key from stdin
    mkfifo "$work/stdin"
    exec 3<>"$work/stdin"
    trap 'rm -rf "$work"' EXIT
    mov="$work/rec.mov"

    # Job control keeps the background job from ignoring SIGINT, which is
    # how screencapture is told to finalize the file
    set -m
    /usr/sbin/screencapture -v -i -x "$mov" <&3 &
    pid=$!
    echo "$type" >"$state/type"
    echo "$pid" >"$state/pid"

    terminal-notifier -title "Recording ''${type^^}" -group record-screen \
      -message "Press $keys to stop"
    wait "$pid" || true
    rm -f "$state/pid" "$state/type"

    # Esc during area selection leaves no file
    if [ ! -s "$mov" ]; then
      terminal-notifier -remove record-screen >/dev/null
      exit 0
    fi

    terminal-notifier -title "Recording stopped" -group record-screen \
      -message "Processing ''${type^^}..."

    stamp=$(date +%Y-%m-%d--%H-%M-%S)
    dest="$out_dir/record-$stamp.$type"
    # libx264 yuv420p rejects odd dimensions, which an area selection can give
    even="scale=trunc(iw/2)*2:trunc(ih/2)*2"
    if [ "$type" = gif ]; then
      ok=false
      if ffmpeg -loglevel error -i "$mov" -vf "$even,fps=24,palettegen" -y "$work/palette.png" &&
        ffmpeg -loglevel error -i "$mov" -i "$work/palette.png" \
          -filter_complex "[0:v]$even,fps=24[x];[x][1:v]paletteuse" -y "$dest"; then
        ok=true
      fi
    else
      ok=false
      if ffmpeg -loglevel error -i "$mov" -c:v libx264 -crf 18 \
        -vf "$even" -pix_fmt yuv420p -movflags +faststart -an -y "$dest"; then
        ok=true
      fi
    fi

    if [ "$ok" = false ]; then
      rm -f "$dest"
      # keep the raw footage; the EXIT trap removes the work dir
      mv "$mov" "$out_dir/record-$stamp.mov"
      terminal-notifier -title "Recording Error" -group record-screen \
        -message "Conversion failed; raw recording kept as record-$stamp.mov"
      exit 1
    fi

    # Like the Linux version: put the file on the clipboard
    osascript -e 'on run argv' \
      -e 'set the clipboard to (POSIX file (item 1 of argv))' \
      -e 'end run' "$dest" && copied=" and copied" || copied=""
    terminal-notifier -title "Recording Complete" -group record-screen \
      -message "''${type^^} saved ($(du -h "$dest" | cut -f1))$copied: $(basename "$dest")" \
      -open "file://$out_dir"
  '';
}
