# shellcheck shell=bash
# Usage: tern-seed SEED.json SETTINGS.json
#
# Adds SEED's keys to Tern's settings without overwriting any. Tern saves only
# values that differ from its defaults, so a missing key can also mean the user
# set it back. A key is therefore recorded once a run finds it in the file, and
# never added again. Recording it on the run that adds it would be too early: an
# open Tern window saves what it loaded at start, dropping the new keys.

seed=$1
config=$2
dir=$(dirname "$config")
marker=$dir/nix-seeded-keys.json

skip() {
  echo "tern-seed: $*; leaving $config unchanged" >&2
  exit 0
}

# write TARGET JSON: atomic, keeping the target's mode.
write() {
  local tmp
  tmp=$(mktemp "$(dirname "$1")/.tern-seed.XXXXXX")
  printf '%s\n' "$2" >"$tmp"
  if [[ -e $1 ]]; then
    chmod --reference="$1" "$tmp"
  else
    chmod 0644 "$tmp"
  fi
  mv -f "$tmp" "$1"
}

current=/dev/null
target=$config
offered='[]'
if [[ -e $config ]]; then
  # Tern writes through a symlinked settings.json, so the link has to survive.
  target=$(realpath "$config")
  [[ -f $target && -w $target ]] || skip "it is not a writable file"
  if [[ -s $target ]]; then
    jq -se 'length == 1 and (.[0] | type == "object")' "$target" >/dev/null 2>&1 ||
      skip "it is not a JSON object"
    current=$target
  fi
  if [[ -e $marker ]]; then
    offered=$(jq -ce 'select(type == "array" and all(.[]; type == "array"))' "$marker" 2>/dev/null) ||
      skip "$marker is unreadable (delete it to seed again)"
  fi
elif [[ -L $config ]]; then
  skip "it is a dangling symlink"
fi

# Earlier seeds had another prefix. While the file still has keybinds under one,
# move them (and their record) to the seed's, keeping any the user changed.
if [[ $current != /dev/null ]]; then
  # shellcheck disable=SC2016
  rename='
    ($seed[0].keymap_prefix // empty) as $new
    | def rename: if type == "string" then sub("^(ctrl\\+b|shift\\+intl_backslash)>"; $new + ">") else . end;
  '
  # shellcheck disable=SC2016
  moved=$(
    jq --slurpfile seed "$seed" "$rename"'
      ((.keybinds? | objects) // {}) as $binds
      | ($binds | with_entries(.key |= rename)) as $renamed
      | select($renamed != $binds)
      | .keybinds = $renamed + ($binds | with_entries(select(.key | startswith($new + ">"))))
      | .keymap_prefix = $new
    ' "$target"
  )
  if [[ -n $moved ]]; then
    offered=$(jq -c --slurpfile seed "$seed" "$rename"' map(map(rename))' <<<"$offered")
    write "$target" "$moved"
    echo "tern-seed: moved $config to the new prefix; in a running Tern, use Reload settings"
  fi
fi

# shellcheck disable=SC2016
leaves='
  def leaves($path):
    if type == "object" then to_entries[] | .key as $key | .value | leaves($path + [$key])
    else $path end;
  def has_path($path):
    if ($path | length) == 0 then true
    elif type != "object" or (has($path[0]) | not) then false
    else .[$path[0]] | has_path($path[1:]) end;
  def free($path):
    if ($path | length) == 0 or type != "object" then false
    elif has($path[0]) | not then true
    else .[$path[0]] | free($path[1:]) end;
'

merged=$(
  jq -n --slurpfile seed "$seed" --slurpfile current "$current" --argjson offered "$offered" "$leaves"'
    reduce (($seed[0] | [leaves([])]) - $offered)[] as $path
      ($current[0] // {};
       if free($path) then setpath($path; $seed[0] | getpath($path)) else . end)
  '
)
seen=$(
  jq -n --slurpfile seed "$seed" --slurpfile current "$current" --argjson offered "$offered" "$leaves"'
    $offered
    + [$seed[0] | leaves([]) | . as $path | select($current[0] // {} | has_path($path))]
    | unique
  '
)

mkdir -p "$dir"
# The settings can hold tokens, so they reach jq on stdin, never in its argv.
if [[ $current == /dev/null ]] ||
  ! printf '%s\n' "$merged" | jq -e --slurpfile old "$current" '. == $old[0]' >/dev/null; then
  write "$target" "$merged"
  echo "tern-seed: updated $config; in a running Tern, use Reload settings"
fi
write "$marker" "$seen"
