#!/usr/bin/env bash

shopt -s extglob

# Claude Code passes the terminal width here; read it before any child runs,
# since bash may refresh COLUMNS from a tty afterwards.
columns=${COLUMNS:-}

input=$(cat)
if [[ -z $input ]] || ! echo "$input" | jq empty 2>/dev/null; then
  echo "Claude Code"
  exit 0
fi

model='' proj_dir='' ctx_size=0 ctx_pct=0 ctx_tokens=0 ctx_est=0 r5_pct='' r5_reset='' r7_pct='' r7_reset='' effort=''
eval "$(echo "$input" | jq -r '
  def pct: .context_window.used_percentage | numbers // 0;
  def tokens: [.context_window.current_usage | (.input_tokens, .cache_creation_input_tokens, .cache_read_input_tokens) | numbers] | add // 0;
  @sh "model=\(.model.display_name // "Unknown")",
  @sh "proj_dir=\(.workspace.project_dir // .workspace.current_dir // .cwd // "")",
  @sh "ctx_size=\(.context_window.context_window_size // 200000)",
  @sh "ctx_pct=\(.context_window.used_percentage // 0)",
  @sh "ctx_tokens=\(tokens | round)",
  @sh "ctx_est=\(if tokens > 0 and pct > 0 then (tokens * 100 / pct / 10000 | round) * 10000 else 0 end)",
  @sh "r5_pct=\(.rate_limits.five_hour.used_percentage // "")",
  @sh "r5_reset=\(.rate_limits.five_hour.resets_at // "")",
  @sh "r7_pct=\(.rate_limits.seven_day.used_percentage // "")",
  @sh "r7_reset=\(.rate_limits.seven_day.resets_at // "")",
  @sh "effort=\(.effort.level // "")"
')"

# A billing-month rollover also clears the weekly window; tmux-og's usage cache
# is the only source of the monthly reset. Mirrors tmux-agent-usage.sh's dir
# resolution and owner checks (the dir may sit in a world-writable /tmp).
if [[ -n $r7_reset ]]; then
  usage_dir=${OG_AGENT_USAGE_DIR:-}
  if [[ -z $usage_dir ]]; then
    usage_dir=${XDG_RUNTIME_DIR:-}
    [[ $usage_dir == /* ]] || usage_dir=${TMPDIR:-/tmp}
    usage_dir="${usage_dir%"${usage_dir##*[!/]}"}/og-agent-usage-$UID"
  fi
  usage_file=$usage_dir/claude.json
  if [[ -d $usage_dir && -O $usage_dir && -f $usage_file && ! -L $usage_file && -O $usage_file ]]; then
    monthly_reset=$(jq -r '.monthly.reset_at | numbers // empty' "$usage_file" 2>/dev/null) || monthly_reset=''
    if [[ $monthly_reset =~ ^[1-9][0-9]{0,11}$ ]]; then
      printf -v now '%(%s)T' -1
      if ((monthly_reset > now && monthly_reset < ${r7_reset%%.*})); then
        r7_reset=$monthly_reset
      fi
    fi
  fi
fi

R=$'\033[0m' DIM=$'\033[2m' BLUE=$'\033[1;34m'

# UTF-8 bytes rather than \U escapes, which depend on the locale
i_model=$'\xf3\xb0\x9a\xa9'  # nf-md-robot
i_effort=$'\xf3\xb0\xa7\x91' # nf-md-brain
i_ctx=$'\xf3\xb0\x8d\x9b'    # nf-md-memory
i_limit=$'\xf3\xb1\x90\x8b'  # nf-md-lightning_bolt
arrow=$'\xe2\x86\x92'
dot=$'\xc2\xb7'
bar=$'\xe2\x94\x82'
cell_on=$'\xe2\x94\x81'
cell_off=$'\xe2\x94\x80'

group_sep=" $DIM$bar$R "
item_sep=" $DIM$dot$R "

# Sets color by threshold
color_pct() {
  local p=${1%%.*}
  if ((p >= 90)); then
    color=$'\033[1;31m'
  elif ((p >= 70)); then
    color=$'\033[1;33m'
  else
    color=$'\033[32m'
  fi
}

fmt_countdown() {
  local now
  printf -v now '%(%s)T' -1
  local left=$(($1 - now))
  ((left <= 0)) && {
    echo "0m"
    return
  }
  local d=$((left / 86400)) h=$(((left % 86400) / 3600)) m=$(((left % 3600) / 60))
  ((d > 0)) && {
    echo "${d}d${h}h"
    return
  }
  ((h > 0)) && echo "${h}h${m}m" || echo "${m}m"
}

fmt_clock() {
  printf '%(%H:%M)T' "$1"
}

# --- Model ---
# 1M context is the default now, so drop the "(1M context)" display suffix
model=${model% (1M context)}
model_part="$BLUE$i_model $model$R"
if [[ -n $effort ]]; then
  case $effort in
  medium) eff=med ;;
  xhigh) eff=xhi ;;
  *) eff=$effort ;;
  esac
  model_part+="$item_sep$DIM$i_effort $eff$R"
fi

# --- Context ---
# used_percentage is a share of the auto-compact trigger (400K by default, or
# the --autocompact value), not of context_window_size. Dividing the used
# tokens by that share recovers the trigger (ctx_est), so the gauge needs no
# settings. Before the first reply there are no tokens to divide: the window
# falls back to CLAUDE_CODE_AUTO_COMPACT_WINDOW, then the 400K default on 1M
# models, then the full window.
is_truthy() {
  case ${1,,} in
  1 | true | yes | on) return 0 ;;
  *) return 1 ;;
  esac
}

# A later layer's boolean replaces an earlier one; malformed files are skipped.
ac_enabled=''
read_ac_enabled() {
  local e
  [[ -f $1 ]] || return 0
  e=$(jq -r '.autoCompactEnabled | booleans' "$1" 2>/dev/null) || return 0
  if [[ -n $e ]]; then
    ac_enabled=$e
  fi
}

user_dir=${CLAUDE_CONFIG_DIR:-${HOME:+$HOME/.claude}}
if [[ -n $user_dir ]]; then
  read_ac_enabled "$user_dir/settings.json"
fi
if [[ -n $proj_dir ]]; then
  read_ac_enabled "$proj_dir/.claude/settings.json"
  read_ac_enabled "$proj_dir/.claude/settings.local.json"
fi

env_win=''
env_window=${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}
if [[ $env_window =~ ^[0-9]+$ ]]; then
  env_digits=${env_window#"${env_window%%[!0]*}"}
  if [[ -n $env_digits ]]; then
    env_n=1000000
    if ((${#env_digits} <= 7 && 10#$env_digits < 1000000)); then
      env_n=$((10#$env_digits))
    fi
    env_win=$((env_n < 100000 ? 100000 : env_n))
  fi
fi

ac_off=0
if is_truthy "${DISABLE_COMPACT:-}" || is_truthy "${DISABLE_AUTO_COMPACT:-}"; then
  ac_off=1
else
  if [[ -z $ac_enabled ]]; then
    cfg_dir=${CLAUDE_CONFIG_DIR:-${HOME:-}}
    if [[ -n $cfg_dir && -f $cfg_dir/.claude.json ]]; then
      ac_enabled=$(jq -r '.autoCompactEnabled | booleans' "$cfg_dir/.claude.json" 2>/dev/null) || ac_enabled=''
    fi
  fi
  if [[ $ac_enabled == false ]]; then
    ac_off=1
  fi
fi

ctx_den=$ctx_size
if ((ac_off == 0)); then
  if ((ctx_est > 0)); then
    ctx_den=$((ctx_est < ctx_size ? ctx_est : ctx_size))
  elif [[ -n $env_win ]]; then
    ctx_den=$((env_win < ctx_size ? env_win : ctx_size))
  elif ((ctx_size >= 1000000)); then
    ctx_den=400000
  fi
fi

color_pct "$ctx_pct"
if ((ctx_den >= 1000000)); then
  ctx_text="$color$((ctx_tokens / 1000))k/$((ctx_den / 1000000))M$R"
else
  ctx_text="$color$((ctx_tokens / 1000))k/$((ctx_den / 1000))k$R"
fi
if ((ac_off == 1)); then
  ctx_text+=" ${DIM}no-ac$R"
fi

cells=8 filled=0
if ((ctx_den > 0 && ctx_tokens > 0)); then
  filled=$(((ctx_tokens * cells + ctx_den / 2) / ctx_den))
  filled=$((filled < 1 ? 1 : filled > cells ? cells : filled))
fi
on='' off=''
for ((i = 0; i < cells; i++)); do
  if ((i < filled)); then on+=$cell_on; else off+=$cell_off; fi
done

ctx_bare="$DIM$i_ctx$R $ctx_text"
ctx_gauge="$DIM$i_ctx$R $color$on$R$DIM$off$R $ctx_text"

# --- Rate limits ---
# Formats: 5h 56% 32m → 14:05 · 7d 76% 15h  |  7d 46% 3d0h
limit_icon="$DIM$i_limit$R "
five='' week=''
if [[ -n $r5_pct ]]; then
  r5i=${r5_pct%%.*}
  color_pct "$r5i"
  five="${color}5h ${r5i}%$R"
  [[ -n $r5_reset ]] && five+=" $DIM$(fmt_countdown "${r5_reset%%.*}") $arrow $(fmt_clock "${r5_reset%%.*}")$R"
fi
if [[ -n $r7_pct ]]; then
  r7i=${r7_pct%%.*}
  # Beside a five-hour window, 7d matters only past half; alone it always shows
  if [[ -z $five ]] || ((r7i > 50)); then
    color_pct "$r7i"
    week="${color}7d ${r7i}%$R"
    [[ -n $r7_reset ]] && week+=" $DIM$(fmt_countdown "${r7_reset%%.*}")$R"
  fi
fi

# --- Layout ---
# Sets width to the printed cell count: escapes removed, then UTF-8
# continuation bytes, so it does not depend on the locale.
measure() {
  local LC_ALL=C
  local s=${1//$'\033['*([0-9;])m/}
  s=${s//[$'\x80'-$'\xbf']/}
  width=${#s}
}

# Sets out, starting a new line before any part that would pass max
layout() {
  local ctx=$1 line
  line=$model_part
  out=''
  append "$group_sep" "$ctx" "$ctx"
  if [[ -n $five ]]; then
    append "$group_sep" "$limit_icon$five" "$limit_icon$five"
    [[ -n $week ]] && append "$item_sep" "$week" "$limit_icon$week"
  elif [[ -n $week ]]; then
    append "$group_sep" "$limit_icon$week" "$limit_icon$week"
  fi
  out+=$line
}

# Args: separator, part, part as it reads at the start of a line
append() {
  measure "$line$1$2"
  if ((max > 0 && width > max)); then
    out+=$line$'\n'
    line=$3
  else
    line+=$1$2
  fi
}

# Claude Code indents the status line by two cells on each side
max=0
if [[ $columns =~ ^[1-9][0-9]{0,5}$ ]] && ((columns > 4)); then
  max=$((columns - 4))
fi

# The gauge only repeats the numbers, so it goes before anything wraps
layout "$ctx_gauge"
if [[ $out == *$'\n'* ]]; then
  layout "$ctx_bare"
fi

printf '%s\n' "$out"
