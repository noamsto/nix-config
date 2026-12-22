#!/usr/bin/env bats
# Regression suite for status-line.sh: the monthly reset from tmux-og's
# agent-usage cache capping the 7d countdown, the context window, and the
# layout. Run directly:
#   bats home/ai/claude-code/tests/status-line.bats
# or: nix build .#checks.x86_64-linux.deslop-guard (the check bundles this suite)

# shellcheck disable=SC2030,SC2031 # bats runs each test body in its own subshell

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT=${SCRIPT:-$BATS_TEST_DIRNAME/../status-line.sh}
  export OG_AGENT_USAGE_DIR="$BATS_TEST_TMPDIR/usage"
  mkdir -p "$OG_AGENT_USAGE_DIR"
  export HOME="$BATS_TEST_TMPDIR/home"
  export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/config"
  PROJ="$BATS_TEST_TMPDIR/proj"
  mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$PROJ"
  unset COLUMNS CLAUDE_CODE_AUTO_COMPACT_WINDOW CLAUDE_AUTOCOMPACT_PCT_OVERRIDE DISABLE_COMPACT DISABLE_AUTO_COMPACT
}

_render() {
  local now d5 json
  now=$(date +%s)
  d5=$((now + 5 * 86400 + 3600))
  json=$(jq -n --argjson r "$d5" \
    '{rate_limits: {five_hour: {used_percentage: 10, resets_at: ($r - 400000)}, seven_day: {used_percentage: 60, resets_at: $r}}}')
  printf '%s' "$json" | bash -euo pipefail "$SCRIPT"
}

_plain() { printf '%s' "$1" | sed $'s/\033\\[[0-9;]*m//g'; }

_cache() {
  local offset=$1
  jq -n --argjson t "$(($(date +%s) + offset))" '{monthly: {reset_at: $t}}' \
    >"$OG_AGENT_USAGE_DIR/claude.json"
}

_render_json() {
  printf '%s' "$1" | bash -euo pipefail "$SCRIPT"
}

@test "monthly reset earlier than 7d caps the countdown" {
  _cache $((2 * 86400 + 3600))
  run _render
  [[ $(_plain "$output") == *"7d 60% 2d"* ]]
}

@test "no cache keeps the 7d countdown" {
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "cache without monthly field keeps the 7d countdown" {
  echo '{"other": 1}' >"$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "malformed cache keeps the 7d countdown" {
  echo 'not json' >"$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "past monthly reset keeps the 7d countdown" {
  _cache -3600
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "later monthly reset keeps the 7d countdown" {
  _cache $((9 * 86400))
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "symlinked cache file is ignored" {
  _cache $((2 * 86400 + 3600))
  mv "$OG_AGENT_USAGE_DIR/claude.json" "$BATS_TEST_TMPDIR/real.json"
  ln -s "$BATS_TEST_TMPDIR/real.json" "$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "dir resolved from XDG_RUNTIME_DIR when OG_AGENT_USAGE_DIR is unset" {
  unset OG_AGENT_USAGE_DIR
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/xdg/"
  export OG_AGENT_USAGE_DIR="$XDG_RUNTIME_DIR/og-agent-usage-$UID"
  mkdir -p "$OG_AGENT_USAGE_DIR"
  _cache $((2 * 86400 + 3600))
  unset OG_AGENT_USAGE_DIR
  run _render
  [[ $(_plain "$output") == *"7d 60% 2d"* ]]
}

@test "wrong-typed monthly field keeps the 7d countdown" {
  echo '{"monthly": "x"}' >"$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "non-object cache keeps the 7d countdown" {
  echo '[1]' >"$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "string monthly reset keeps the 7d countdown" {
  printf '{"monthly": {"reset_at": "%s"}}' "$(($(date +%s) + 86400))" >"$OG_AGENT_USAGE_DIR/claude.json"
  run _render
  [[ $(_plain "$output") == *"7d 60% 5d"* ]]
}

@test "seven_day alone renders the 7d window without a five-hour window" {
  local zap now json
  zap=$(printf '\xf3\xb1\x90\x8b')
  now=$(date +%s)
  json=$(jq -n --argjson r "$((now + 3 * 86400 + 3600))" '{rate_limits: {seven_day: {used_percentage: 46, resets_at: $r}}}')
  run _render_json "$json"
  [[ $output == *"$zap"* ]]
  [[ $(_plain "$output") == *"7d 46% 3d"* ]]
}

@test "no rate_limits prints no usage segment" {
  local zap
  zap=$(printf '\xf3\xb1\x90\x8b')
  run _render_json '{}'
  [[ $output != *"$zap"* ]]
}

@test "five-hour present keeps 7d hidden at 46%" {
  local zap now json
  zap=$(printf '\xf3\xb1\x90\x8b')
  now=$(date +%s)
  json=$(jq -n --argjson r "$((now + 5 * 86400 + 3600))" \
    '{rate_limits: {five_hour: {used_percentage: 10, resets_at: ($r - 400000)}, seven_day: {used_percentage: 46, resets_at: $r}}}')
  run _render_json "$json"
  [[ $output == *"$zap"* ]]
  [[ $output != *"7d 46%"* ]]
}

@test "five-hour present shows 7d above 50%" {
  local zap now json
  zap=$(printf '\xf3\xb1\x90\x8b')
  now=$(date +%s)
  json=$(jq -n --argjson r "$((now + 5 * 86400 + 3600))" \
    '{rate_limits: {five_hour: {used_percentage: 10, resets_at: ($r - 400000)}, seven_day: {used_percentage: 76, resets_at: $r}}}')
  run _render_json "$json"
  [[ $(_plain "$output") == *"7d 76%"* ]]
}

# --- Context: used_percentage is a share of the auto-compact trigger ---

_ctx() {
  local pct=${1:-10}
  jq -n --arg p "$pct" --arg d "$PROJ" --arg m "${MODEL_ID:-claude-opus-5}" --arg c "${CTX_SIZE:-1000000}" --argjson u "${USAGE:-null}" '
    {model: {id: $m, display_name: "Opus"},
     context_window: {context_window_size: ($c | tonumber), used_percentage: ($p | tonumber), current_usage: $u}}
    + {workspace: {project_dir: $d}}' |
    bash -euo pipefail "$SCRIPT"
}

_settings() {
  mkdir -p "$(dirname "$1")"
  printf '%s' "$2" >"$1"
}

_user_settings() { _settings "$CLAUDE_CONFIG_DIR/settings.json" "$1"; }

_assert_no_marker() { [[ $output != *"no-ac"* ]]; }

@test "used tokens sum input and cache usage and leave out output" {
  export USAGE='{"input_tokens":3000,"cache_creation_input_tokens":100000,"cache_read_input_tokens":200000,"output_tokens":9000}'
  run _ctx 76
  [ "$status" -eq 0 ]
  [[ $output == *"303k/400k"* ]]
}

@test "auto-compact window is recovered from tokens over the used share" {
  export USAGE='{"input_tokens":117000}'
  run _ctx 39
  [[ $output == *"117k/300k"* ]]
}

@test "a 200K model window is recovered from a 50% share" {
  export CTX_SIZE=200000 USAGE='{"input_tokens":80000}'
  run _ctx 50
  [[ $output == *"80k/160k"* ]]
}

@test "small percentages keep their fraction when recovering the window" {
  export USAGE='{"input_tokens":2000}'
  run _ctx 1.9
  [[ $output == *"2k/110k"* ]]
}

@test "no tokens yet shows 0k against the 400K default on a 1M model" {
  run _ctx 0
  [ "$status" -eq 0 ]
  [[ $output == *"0k/400k"* ]]
  _assert_no_marker
}

@test "env window is the fallback before the first reply" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000
  run _ctx 0
  [[ $output == *"0k/500k"* ]]
}

@test "env window above the model window is capped to it" {
  export CTX_SIZE=200000 CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000
  run _ctx 0
  [[ $output == *"0k/200k"* ]]
}

@test "invalid env window is ignored" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=abc
  run _ctx 0
  [[ $output == *"0k/400k"* ]]
}

@test "env window below 100000 is clamped up" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=50000
  run _ctx 0
  [[ $output == *"0k/100k"* ]]
}

@test "env window with leading zeros is read as decimal" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=0300000
  run _ctx 0
  [[ $output == *"0k/300k"* ]]
}

@test "env window beyond 12 digits is capped to the model window" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=9999999999999999
  run _ctx 0
  [[ $output == *"0k/1M"* ]]
}

@test "env window above 1000000 is capped before clamping" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=2000000
  run _ctx 0
  [[ $output == *"0k/1M"* ]]
}

@test "an env window does not override the window recovered from tokens" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000 USAGE='{"input_tokens":117000}'
  run _ctx 39
  [[ $output == *"117k/300k"* ]]
}

@test "autoCompactWindow in settings is not read" {
  _user_settings '{"autoCompactWindow": 300000}'
  run _ctx 0
  [[ $output == *"0k/400k"* ]]
}

@test "missing context size with a configured window does not crash" {
  export CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000
  run _render
  [ "$status" -eq 0 ]
  [[ $output == *"0k/200k"* ]]
}

@test "colour follows used_percentage" {
  export USAGE='{"input_tokens":300000}'
  run _ctx 75
  [[ $output == *$'\033[1;33m300k/400k'* ]]
  export USAGE='{"input_tokens":380000}'
  run _ctx 95
  [[ $output == *$'\033[1;31m380k/400k'* ]]
  export USAGE='{"input_tokens":100000}'
  run _ctx 25
  [[ $output == *$'\033[32m100k/400k'* ]]
}

@test "DISABLE_AUTO_COMPACT measures tokens against the full window and marks no-ac" {
  export DISABLE_AUTO_COMPACT=1 USAGE='{"input_tokens":303000}'
  run _ctx 30
  [[ $output == *"303k/1M"* ]]
  [[ $output == *"no-ac"* ]]
}

@test "DISABLE_COMPACT is case-insensitive truthy" {
  export DISABLE_COMPACT=TRUE
  run _ctx
  [[ $output == *"no-ac"* ]]
}

@test "falsy disable env does not mark no-ac" {
  export DISABLE_AUTO_COMPACT=0 USAGE='{"input_tokens":100000}'
  run _ctx 10
  [[ $output == *"100k/1M"* ]]
  _assert_no_marker
}

@test "disabled auto-compact ignores a configured env window" {
  export DISABLE_AUTO_COMPACT=1 CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000 USAGE='{"input_tokens":100000}'
  run _ctx 10
  [[ $output == *"100k/1M"* ]]
  [[ $output == *"no-ac"* ]]
}

@test "autoCompactEnabled false in settings marks no-ac" {
  _user_settings '{"autoCompactEnabled": false}'
  export USAGE='{"input_tokens":100000}'
  run _ctx 10
  [[ $output == *"100k/1M"* ]]
  [[ $output == *"no-ac"* ]]
}

@test "estimated window is capped to the model window" {
  export CTX_SIZE=200000 USAGE='{"input_tokens":80000}'
  run _ctx 39
  [[ $output == *"80k/200k"* ]]
}

@test "user settings fall back to HOME/.claude without CLAUDE_CONFIG_DIR" {
  unset CLAUDE_CONFIG_DIR
  _settings "$HOME/.claude/settings.json" '{"autoCompactEnabled": false}'
  run _ctx
  [[ $output == *"no-ac"* ]]
}

@test "autoCompactEnabled false in .claude.json marks no-ac" {
  _settings "$CLAUDE_CONFIG_DIR/.claude.json" '{"autoCompactEnabled": false}'
  run _ctx
  [[ $output == *"no-ac"* ]]
}

@test "settings autoCompactEnabled true beats .claude.json false" {
  _user_settings '{"autoCompactEnabled": true}'
  _settings "$CLAUDE_CONFIG_DIR/.claude.json" '{"autoCompactEnabled": false}'
  run _ctx
  _assert_no_marker
}

@test "project settings.local autoCompactEnabled false beats user true" {
  _user_settings '{"autoCompactEnabled": true}'
  _settings "$PROJ/.claude/settings.local.json" '{"autoCompactEnabled": false}'
  run _ctx
  [[ $output == *"no-ac"* ]]
}

@test "malformed settings leave the output unchanged" {
  _user_settings 'not json'
  _settings "$PROJ/.claude/settings.json" '[1]'
  _settings "$PROJ/.claude/settings.local.json" ''
  _settings "$CLAUDE_CONFIG_DIR/.claude.json" '{{'
  export USAGE='{"input_tokens":100000}'
  run _ctx 10
  [ "$status" -eq 0 ]
  [[ $output == *"100k/1M"* ]]
  _assert_no_marker
}

# --- Layout ---

_full() {
  jq -n --argjson r5 "${R5:-null}" --argjson r7 "${R7:-null}" --argjson u "${TOKENS:-200000}" --argjson size "${CTX_SIZE:-400000}" '
    {model: {display_name: "Opus (1M context)"}, effort: {level: "medium"},
     context_window: {context_window_size: $size, used_percentage: 50, current_usage: {input_tokens: $u}},
     rate_limits: {five_hour: {used_percentage: 56, resets_at: $r5}, seven_day: {used_percentage: 76, resets_at: $r7}}}' |
    bash -euo pipefail "$SCRIPT"
}

_gauge() {
  local on off i
  on=$(printf '\xe2\x94\x81') off=$(printf '\xe2\x94\x80')
  for ((i = 0; i < 8; i++)); do
    if ((i < $1)); then printf '%s' "$on"; else printf '%s' "$off"; fi
  done
}

@test "model, effort, context and both limits keep their order on one line" {
  run _full
  [ "$status" -eq 0 ]
  local plain
  plain=$(_plain "$output")
  [[ $plain == *"Opus "*"med"*"200k/400k"*"5h 56%"*"7d 76%"* ]]
  [[ $plain != *"1M context"* ]]
  [[ $plain != *$'\n'* ]]
}

@test "reset times show countdown and clock" {
  local now
  now=$(date +%s)
  R5=$((now + 3600 + 90)) R7=$((now + 2 * 86400 + 3690)) run _full
  local plain clock
  plain=$(_plain "$output")
  clock=$(date -d "@$((now + 3690))" +%H:%M)
  [[ $plain == *"5h 56% 1h1m $(printf '\xe2\x86\x92') $clock"* ]]
  [[ $plain == *"7d 76% 2d1h"* ]]
}

@test "missing reset times print no arrow" {
  run _full
  [[ $output != *"$(printf '\xe2\x86\x92')"* ]]
}

@test "gauge fill follows the used tokens" {
  TOKENS=0 run _full
  [[ $(_plain "$output") == *"$(_gauge 0) 0k/"* ]]
  TOKENS=1000 run _full
  [[ $(_plain "$output") == *"$(_gauge 1) 1k/"* ]]
  TOKENS=200000 run _full
  [[ $(_plain "$output") == *"$(_gauge 4) 200k/"* ]]
  TOKENS=900000 run _full
  [[ $(_plain "$output") == *"$(_gauge 8) 900k/"* ]]
}

@test "zero context size draws an empty gauge" {
  CTX_SIZE=0 TOKENS=0 run _full
  [ "$status" -eq 0 ]
  [[ $(_plain "$output") == *"$(_gauge 0) 0k/0k"* ]]
}

@test "a wide terminal keeps the gauge on one line" {
  COLUMNS=200 run _full
  [[ $output != *$'\n'* ]]
  [[ $(_plain "$output") == *"$(_gauge 4)"* ]]
}

@test "the gauge is dropped before anything wraps" {
  # 57 cells with the gauge, 48 without
  COLUMNS=56 run _full
  [[ $output != *$'\n'* ]]
  [[ $output != *"$(printf '\xe2\x94\x81')"* ]]
}

@test "a narrow terminal wraps and keeps every value" {
  local plain line
  COLUMNS=30 run _full
  plain=$(_plain "$output")
  [[ $plain == *$'\n'* ]]
  for part in Opus med 200k/400k "5h 56%" "7d 76%"; do
    [[ $plain == *"$part"* ]]
  done
  # count characters, not bytes: the build sandbox runs in the C locale
  local LC_ALL=C
  while IFS= read -r line; do
    line=${line//[$'\x80'-$'\xbf']/}
    ((${#line} <= 26))
  done <<<"$plain"
}

@test "a wrapped 7d window carries the limit icon" {
  COLUMNS=20 run _full
  [[ $(_plain "$output") == *$'\n'"$(printf '\xf3\xb1\x90\x8b') 7d 76%"* ]]
}

@test "layout does not depend on the locale" {
  local utf8
  COLUMNS=56 LC_ALL=C.UTF-8 run _full
  utf8=$output
  COLUMNS=56 LC_ALL=C run _full
  [ "$output" = "$utf8" ]
}

@test "empty and invalid input print the fallback" {
  run _render_json ''
  [ "$output" = "Claude Code" ]
  run _render_json 'not json'
  [ "$output" = "Claude Code" ]
}
