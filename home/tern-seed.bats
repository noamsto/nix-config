setup() {
  dir="$BATS_TEST_TMPDIR/Tern config"
  config="$dir/settings.json"
  marker="$dir/nix-seeded-keys.json"
  seed="$BATS_TEST_TMPDIR/seed.json"
  cat >"$seed" <<'EOF'
{"tmux_status": false, "font_size": 16, "files": {"vim_mode": true},
 "keybinds": {"ctrl+b>|": "split_right", "ctrl+b>0": []}}
EOF
}

run_seed() {
  run bash -euo pipefail "$TERN_SEED" "$seed" "$config"
  [ "$status" -eq 0 ]
}

value() {
  jq -c "$1" "$config"
}

existing() {
  mkdir -p "$dir"
  printf '%s' "$1" >"$config"
}

@test "a fresh install gets the whole seed" {
  run_seed
  [ "$(jq -S . "$config")" = "$(jq -S . "$seed")" ]
  [ -f "$marker" ]
  [ "$(stat -c %a "$config")" = 644 ]
}

@test "an existing file keeps its values and gains the missing keys" {
  existing '{"font_size": 20, "files": {"wrap_prose": false}, "keybinds": {"ctrl+b>|": "zoom"}}'
  run_seed
  [ "$(value .font_size)" = 20 ]
  [ "$(value .tmux_status)" = false ]
  [ "$(value .files)" = '{"wrap_prose":false,"vim_mode":true}' ]
  [ "$(value '.keybinds["ctrl+b>|"]')" = '"zoom"' ]
  [ "$(value '.keybinds["ctrl+b>0"]')" = '[]' ]
}

@test "a key the user removed after a later switch stays removed" {
  run_seed
  run_seed
  existing '{"font_size": 16}'
  run_seed
  [ "$(value .)" = '{"font_size":16}' ]
}

@test "keys an open Tern window dropped are added again" {
  existing '{"opacity": 90}'
  run_seed
  existing '{"opacity": 80}'
  run_seed
  [ "$(value .opacity)" = 80 ]
  [ "$(value .font_size)" = 16 ]
}

@test "a key new to the seed is added beside removed ones" {
  run_seed
  run_seed
  existing '{}'
  jq '. + {theme_dark: "catppuccin"}' "$seed" >"$seed.new"
  seed="$seed.new"
  run_seed
  [ "$(value .)" = '{"theme_dark":"catppuccin"}' ]
}

@test "deleting settings.json seeds it again" {
  run_seed
  rm "$config"
  run_seed
  [ "$(value .font_size)" = 16 ]
}

@test "a second run does not rewrite the file" {
  run_seed
  before=$(stat -c %i "$config")
  run_seed
  [ "$(stat -c %i "$config")" = "$before" ]
}

@test "an empty file is seeded" {
  existing ''
  run_seed
  [ "$(value .font_size)" = 16 ]
}

@test "the file's mode survives the rewrite" {
  existing '{}'
  chmod 600 "$config"
  run_seed
  [ "$(stat -c %a "$config")" = 600 ]
}

@test "keybinds under an earlier prefix move to the seed's" {
  jq '. + {keymap_prefix: "backquote", keybinds: {"backquote>|": "split_right", "backquote>0": [], "backquote>n": "inbox"}}' \
    "$seed" >"$seed.new"
  seed="$seed.new"
  # keymap_prefix is absent: Tern drops ctrl+b, its default. ctrl+b>n was removed.
  existing '{"keybinds": {"ctrl+b>|": "zoom", "ctrl+b>0": [], "ctrl+t": "new_tab"}}'
  printf '[["keymap_prefix"], ["keybinds", "ctrl+b>n"]]' >"$marker"
  run_seed
  [ "$(value .keymap_prefix)" = '"backquote"' ]
  [ "$(value '.keybinds == {"backquote>|": "zoom", "backquote>0": [], "ctrl+t": "new_tab"}')" = true ]
}

@test "a prefix the user picked is kept" {
  jq '. + {keymap_prefix: "backquote"}' "$seed" >"$seed.new"
  seed="$seed.new"
  existing '{"keymap_prefix": "ctrl+a", "keybinds": {"ctrl+a>x": "zoom"}}'
  run_seed
  [ "$(value .keymap_prefix)" = '"ctrl+a"' ]
}

@test "invalid JSON and non-objects are left alone" {
  for text in '{"font_size":' '[1]' '{} {}'; do
    existing "$text"
    run_seed
    [ "$(cat "$config")" = "$text" ]
    [ ! -e "$marker" ]
  done
}

@test "an unreadable marker changes nothing" {
  existing '{}'
  printf 'nonsense' >"$marker"
  run_seed
  [ "$(cat "$config")" = '{}' ]
}

@test "a symlinked settings.json stays a link" {
  mkdir -p "$dir"
  echo '{}' >"$BATS_TEST_TMPDIR/dotfiles.json"
  ln -s "$BATS_TEST_TMPDIR/dotfiles.json" "$config"
  run_seed
  [ -L "$config" ]
  [ "$(jq .font_size "$BATS_TEST_TMPDIR/dotfiles.json")" = 16 ]
}

@test "a dangling symlink is left alone" {
  mkdir -p "$dir"
  ln -s "$BATS_TEST_TMPDIR/nowhere.json" "$config"
  run_seed
  [ ! -e "$BATS_TEST_TMPDIR/nowhere.json" ]
  [ ! -e "$marker" ]
}

@test "a read-only target is left alone" {
  existing '{}'
  chmod 400 "$config"
  run_seed
  [ "$(cat "$config")" = '{}' ]
  [ ! -e "$marker" ]
}
