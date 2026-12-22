# shellcheck shell=bash
# Usage: tern-seed SEED.json SETTINGS.json
#
# Adds SEED's keys to Tern's settings without overwriting any. Tern saves only
# values that differ from its defaults, so a missing key can also mean the user
# set it back: each key is therefore added once, and recorded beside the file.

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

merged=$(
  jq -n --slurpfile seed "$seed" --slurpfile current "$current" --argjson offered "$offered" '
    def leaves($path):
      if type == "object" then to_entries[] | .key as $key | .value | leaves($path + [$key])
      else $path end;
    def free($path):
      if ($path | length) == 0 or type != "object" then false
      elif has($path[0]) | not then true
      else .[$path[0]] | free($path[1:]) end;
    reduce (($seed[0] | [leaves([])]) - $offered)[] as $path
      ($current[0] // {};
       if free($path) then setpath($path; $seed[0] | getpath($path)) else . end)
  '
)
keys=$(
  jq -n --slurpfile seed "$seed" --argjson offered "$offered" '
    def leaves($path):
      if type == "object" then to_entries[] | .key as $key | .value | leaves($path + [$key])
      else $path end;
    $offered + ($seed[0] | [leaves([])]) | unique
  '
)

mkdir -p "$dir"
if [[ $current == /dev/null ]] ||
  ! jq -e --argjson new "$merged" '. == $new' "$current" >/dev/null; then
  write "$target" "$merged"
fi
write "$marker" "$keys"
