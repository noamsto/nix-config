#!/usr/bin/env bash
# Runs the binbashPre, binsh and binbash snippets of a built toplevel's
# `activate` in a scratch root (bwrap) from each starting layout.
# Usage: tests/binbash-activation.sh <toplevel>
set -euo pipefail
top=${1:?toplevel path}
snip=$(mktemp)
trap 'rm -f -- "$snip"' EXIT
awk '/^#### Activation script snippet /{p=($5 ~ /^(binbashPre|binsh|binbash):$/)} p' \
  "$top/activate" >"$snip"
[ "$(grep -c '^#### Activation script snippet' "$snip")" = 3 ]

run() { # name, setup
  local out
  out=$(bwrap --unshare-user --uid 0 --tmpfs / --ro-bind /nix /nix \
    --ro-bind /run/current-system/sw/bin /sw --setenv PATH /sw \
    bash -c "
      set -E
      _status=0
      trap '_status=1 _localstatus=\$?' ERR
      $2
      $(cat "$snip")
      [ -L /bin ] && [ \"\$(readlink /bin)\" = usr/bin ]
      [ -e /bin/sh ] && [ -e /bin/bash ]
      [ ! -e /.bin.tmp ] && [ ! -L /.bin.tmp ]
    " 2>&1) || {
      echo "$1: FAIL"
      echo "$out"; return 1
    }
  if grep -q 'failed (' <<<"$out"; then
    echo "$1: FAIL"
    echo "$out"; return 1
  fi
  echo "$1: ok"
}

rc=0
run old-real-bin 'mkdir /bin /usr; ln -s /x/sh /bin/sh; ln -s /bin/sh /bin/bash' || rc=1
run migrated 'mkdir -p /usr/bin; ln -s /x/sh /usr/bin/sh; ln -s sh /usr/bin/bash; ln -s usr/bin /bin' || rc=1
run leftover-tmp 'mkdir -p /usr/bin /.bin.tmp; ln -s usr/bin /bin; ln -s /bin/sh /.bin.tmp/bash; ln -s usr/bin /.bin.tmp/bin' || rc=1
exit $rc
