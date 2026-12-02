# shellcheck shell=bash
# Spoken submit trigger for voxtype dictation.
#   strip: [output.post_process] command. Transcript on stdin, text to type on
#          stdout; arms the marker when the transcript ends in a trigger phrase.
#   press: [output] post_output_command. Presses Enter if the marker is armed.
# The marker goes stale quickly: post_output_command also runs on cancels,
# empty transcripts and history replays that never passed through strip, so
# Enter only counts for a marker armed moments ago.
export LC_ALL=C

marker_dir=${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is not set}
marker="$marker_dir/voxtype-submit-pending"
max_age_secs=20

disarm() {
  rm -f -- "$marker"
}

strip() {
  local text="" boundary_char tail phrase word words re sep='[ ,;-]+' boundary='(^|[[:space:],;:.!?])'
  # Trailing ASCII punctuation, plus UTF-8 ellipsis and closing single/double quote.
  tail=$'([[:space:][:punct:]]|\xe2\x80\xa6|\xe2\x80\x99|\xe2\x80\x9d)*'
  IFS= read -r -d '' text || true
  shopt -s nocasematch
  while IFS= read -r phrase; do
    read -ra words <<<"$phrase"
    [[ ${#words[@]} -gt 0 ]] || continue
    re=${words[0]}
    for word in "${words[@]:1}"; do
      re+="$sep$word"
    done
    re="${boundary}(${re})${tail}\$"
    if [[ $text =~ $re ]]; then
      boundary_char=${BASH_REMATCH[1]}
      text=${text%"${BASH_REMATCH[0]}"}
      # Keep a sentence end before the trigger; a comma or colon would dangle.
      [[ $boundary_char == [.!?] ]] && text+=$boundary_char
      text=${text%"${text##*[![:space:],;:]}"}
      touch -- "$marker"
      printf '%s' "$text"
      return
    fi
  done <<<"${VOXTYPE_SUBMIT_PHRASES-}"
  disarm
  printf '%s' "$text"
}

press() {
  [[ -e $marker ]] || return 0
  local fresh
  fresh=$(find "$marker" -newermt "-$max_age_secs seconds")
  disarm
  [[ -n $fresh ]] || return 0
  wtype -k Return
}

case ${1-} in
strip) strip ;;
press) press ;;
*)
  echo "usage: voxtype-submit strip|press" >&2
  exit 2
  ;;
esac
