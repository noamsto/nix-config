#!/usr/bin/env bats
# Regression suite for voxtype-submit (home/desktop/hyprland/scripts).
#
# Natural "send" must never submit: only a doubled trigger phrase at the very
# end of the utterance arms Enter, and Enter fires only for a fresh marker.

bats_require_minimum_version 1.5.0

SUBMIT=${SUBMIT:?SUBMIT must name the voxtype-submit script}

setup() {
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  mkdir -p "$XDG_RUNTIME_DIR"
  MARKER="$XDG_RUNTIME_DIR/voxtype-submit-pending"
  export WTYPE_LOG="$BATS_TEST_TMPDIR/wtype.log"
  export VOXTYPE_SUBMIT_PHRASES=$'send send\nשלח שלח'
}

strip() {
  printf '%s' "$1" | "$SUBMIT" strip
}

@test "trailing 'send send' is stripped and arms the marker" {
  run strip "Please deploy it send send"
  [ "$status" -eq 0 ]
  [ "$output" = "Please deploy it" ]
  [ -e "$MARKER" ]
}

@test "punctuation and case variants of the trigger" {
  for v in "Send, send." "Send send" "send send!" "SEND  SEND?" "send-send." "send; send"; do
    rm -f -- "$MARKER"
    run strip "Ship it. $v"
    [ "$status" -eq 0 ]
    [ "$output" = "Ship it." ]
    [ -e "$MARKER" ]
  done
}

@test "a comma before the trigger is dropped, a full stop is kept" {
  run strip "ship it, send send"
  [ "$output" = "ship it" ]
  run strip "ship it. send send"
  [ "$output" = "ship it." ]
  run strip "ship it?send send"
  [ "$output" = "ship it?" ]
  run strip "ship it: send send"
  [ "$output" = "ship it" ]
}

@test "single trailing send is unchanged and arms nothing" {
  for t in "Please send" "I will send." "שלח" "תשלח."; do
    run strip "$t"
    [ "$status" -eq 0 ]
    [ "$output" = "$t" ]
    [ ! -e "$MARKER" ]
  done
}

@test "doubled send mid-utterance is unchanged and arms nothing" {
  run strip "send send me the file"
  [ "$output" = "send send me the file" ]
  [ ! -e "$MARKER" ]
}

@test "send ending one sentence and starting the next does not trigger" {
  run strip "please send. Send."
  [ "$output" = "please send. Send." ]
  [ ! -e "$MARKER" ]
}

@test "a longer word ending in send does not trigger" {
  run strip "I will resend send"
  [ "$output" = "I will resend send" ]
  [ ! -e "$MARKER" ]
  run strip "send resend"
  [ ! -e "$MARKER" ]
}

@test "a hyphen, quote or bracket before the trigger does not count as a word start" {
  for t in "I will re-send send" 'He said "send send"' "x (send send)"; do
    run strip "$t"
    [ "$output" = "$t" ]
    [ ! -e "$MARKER" ]
  done
}

@test "Unicode trailing punctuation after the trigger is ignored" {
  for t in "go send send…" "go send send”" "go send send’" "go שלח שלח…"; do
    rm -f -- "$MARKER"
    run strip "$t"
    [ "$output" = "go" ]
    [ -e "$MARKER" ]
  done
}

@test "Hebrew trigger is stripped and arms the marker" {
  run strip "תריץ את הבדיקות שלח שלח."
  [ "$status" -eq 0 ]
  [ "$output" = "תריץ את הבדיקות" ]
  [ -e "$MARKER" ]
}

@test "Hebrew trigger with an attached prefix letter does not trigger" {
  run strip "הבדיקות ושלח שלח"
  [ "$output" = "הבדיקות ושלח שלח" ]
  [ ! -e "$MARKER" ]
}

@test "empty input prints nothing and arms nothing" {
  run strip ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$MARKER" ]
}

@test "phrase-only utterance types nothing and still arms" {
  run strip "Send, send."
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -e "$MARKER" ]
}

@test "text without a trigger is preserved byte for byte" {
  run strip $'line one\nline two  '
  [ "$output" = $'line one\nline two  ' ]
}

@test "a non-matching utterance clears a stale marker" {
  touch "$MARKER"
  run strip "just text"
  [ ! -e "$MARKER" ]
}

@test "custom phrases come from the environment" {
  VOXTYPE_SUBMIT_PHRASES="over and out" run strip "do it over and out"
  [ "$output" = "do it" ]
  [ -e "$MARKER" ]
  VOXTYPE_SUBMIT_PHRASES="over and out" run strip "send send"
  [ "$output" = "send send" ]
}

@test "no phrases configured never triggers" {
  VOXTYPE_SUBMIT_PHRASES="" run strip "go send send"
  [ "$output" = "go send send" ]
  [ ! -e "$MARKER" ]
}

@test "unset runtime dir fails without output" {
  run --separate-stderr env -u XDG_RUNTIME_DIR bash -c "printf 'x send send' | '$SUBMIT' strip"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "unwritable runtime dir fails with no output, so voxtype types the original" {
  XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/missing" run --separate-stderr strip "x send send"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "press with a fresh marker presses Return once and consumes the marker" {
  touch "$MARKER"
  run "$SUBMIT" press
  [ "$status" -eq 0 ]
  [ "$(cat "$WTYPE_LOG")" = "-k Return" ]
  [ ! -e "$MARKER" ]
}

@test "press without a marker never calls wtype" {
  run "$SUBMIT" press
  [ "$status" -eq 0 ]
  [ ! -e "$WTYPE_LOG" ]
}

@test "press with a stale marker deletes it without calling wtype" {
  touch -d '1 minute ago' "$MARKER"
  run "$SUBMIT" press
  [ "$status" -eq 0 ]
  [ ! -e "$WTYPE_LOG" ]
  [ ! -e "$MARKER" ]
}

@test "strip then press submits exactly once" {
  run strip "go send send"
  run "$SUBMIT" press
  run "$SUBMIT" press
  [ "$(wc -l <"$WTYPE_LOG")" -eq 1 ]
}

@test "bad subcommand exits 2" {
  run "$SUBMIT" frobnicate
  [ "$status" -eq 2 ]
}
