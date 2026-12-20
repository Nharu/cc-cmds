#!/usr/bin/env bash
# Host queue PreToolUse hook — keeps the test and build runs of an interactive
# session in the host queue.
#
# The command is split into pieces and each piece is classified by the queue's
# classifier (`hostq/classify.sh` beside this hook's directory). A piece that
# starts with the queue wrapper (`.../hostq/hostq.sh run`) is a wrapped piece;
# so is a gate `exec` piece, whose argv after `--` is classified again, since
# the gate puts that argv in the queue itself.
#
# 1. A queued piece that is not wrapped is denied (`permissionDecision:
#    "deny"`). The reason carries the whole command with each such piece
#    replaced in place by `bash "<plugin root>/hostq/hostq.sh" run -- <piece>`:
#    leading `VAR=value` assignments, shell keywords (`do`, `if`, `!`, `time`
#    ...), `command` and `exec` stay in front of `bash`, and the connectors,
#    the redirections at the piece's end and a leading `cd` piece stay where
#    they were. A piece found inside a `bash -c` string is the
#    whole `bash -c ...` text. The reason asks for `run_in_background` true and
#    `timeout` 7200000, or, in a call of a subagent (`agent_id` in the input),
#    for `timeout` 600000.
# 2. When every queued piece is wrapped and the call is not a subagent's, a
#    call whose `run_in_background` is not true or whose `timeout` is not
#    7200000 is denied with both values in the reason: the queue waits without
#    a limit, and the Bash tool stops a foreground call after 10 minutes and a
#    background call at its `timeout`. A key missing from `tool_input` skips
#    only that key's check and leaves a `hook.log` line naming the key.
#
# A command that cannot be split (an unclosed quote) is let through with a
# `hook.log` line. `hook.log` lives in the queue store (CC_HOSTQ_DIR, else
# ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/host-queue) and is written
# only when that directory already exists; past 1 MiB it is renamed to
# `hook.log.1` first.
#
# In an unattended pipeline stage (`CC_PIPELINE_RUN_ID` non-empty) the hook
# steps aside before reading the command: there the gate puts a queued act in
# the queue itself. jq missing, no command, or no classifier prints nothing.
# Every path exits 0.
set -uo pipefail

[ -z "${CC_PIPELINE_RUN_ID:-}" ] || exit 0

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
command -v jq >/dev/null 2>&1 || exit 0

HQH_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 0
HQH_ROOT=${CLAUDE_PLUGIN_ROOT:-${HQH_DIR%/*}}
case "$HQH_ROOT" in /*) ;; *) HQH_ROOT=$(cd "$HQH_ROOT" 2>/dev/null && pwd) || exit 0 ;; esac
HQH_ENGINE="$HQH_ROOT/hostq/hostq.sh"
HQH_CLASSIFY="$HQH_ROOT/hostq/classify.sh"
[ -r "$HQH_CLASSIFY" ] || exit 0
# shellcheck source=../hostq/classify.sh
. "$HQH_CLASSIFY" 2>/dev/null || exit 0

input=$(cat)
fields=$(printf '%s' "$input" | jq -r '
  [ (.tool_input.command // "" | @base64),
    (if (.tool_input | type) == "object" and (.tool_input | has("run_in_background"))
       then (.tool_input.run_in_background | tostring) else "<none>" end),
    (if (.tool_input | type) == "object" and (.tool_input | has("timeout"))
       then (.tool_input.timeout | tostring) else "<none>" end),
    (.cwd // "" | @base64),
    (.agent_id // "" | tostring) ] | @tsv' 2>/dev/null) || exit 0
IFS=$'\t' read -r cmd_b64 bg tmo cwd_b64 agent <<EOF
$fields
EOF
cmd=$(printf '%s' "${cmd_b64:-}" | base64 -d 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
cwd=$(printf '%s' "${cwd_b64:-}" | base64 -d 2>/dev/null) || cwd=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd=$PWD

# Appends one line to hook.log when the store directory exists.
hqh_log() {
  local d=${CC_HOSTQ_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/host-queue} f sz
  [ -d "$d" ] || return 0
  f="$d/hook.log"
  if [ -f "$f" ]; then
    sz=$(wc -c < "$f" 2>/dev/null | tr -d ' ')
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    [ "$sz" -le 1048576 ] || mv -f "$f" "$f.1" 2>/dev/null || true
  fi
  printf '%s\t%s\n' "$(date +%s)" "${1//[$'\t\n']/ }" >> "$f" 2>/dev/null || true
}

# 0 when word $1 is the queue engine or the gate named by path.
hqh_is_engine() { case "$1" in */hostq/hostq.sh|hostq/hostq.sh) return 0 ;; esac; return 1; }
hqh_is_gate() { case "$1" in */orchestrator/gate.sh|orchestrator/gate.sh) return 0 ;; esac; return 1; }

# Sets HQH_KIND for the stripped words in HQ_W: `wrapped` (a queue run, or a
# gate exec of a queued argv), `gate` (any other gate or engine call) or empty.
hqh_wrapped() {
  local i=0 w0 rest
  HQH_KIND=""
  [ "${#HQ_W[@]}" -gt 0 ] || return 0
  w0=${HQ_W[0]}
  case "${w0##*/}" in bash|sh|zsh|dash|ksh) i=1; w0=${HQ_W[1]:-} ;; esac
  if hqh_is_engine "$w0"; then
    HQH_KIND=gate
    [ "${HQ_W[$((i + 1))]:-}" != run ] || HQH_KIND=wrapped
    return 0
  fi
  hqh_is_gate "$w0" || return 0
  HQH_KIND=gate
  [ "${HQ_W[$((i + 1))]:-}" = exec ] || return 0
  i=$((i + 2))
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    if [ "${HQ_W[$i]}" = -- ]; then
      rest=("${HQ_W[@]:$((i + 1))}")
      [ "${#rest[@]}" -gt 0 ] || return 0
      case "$(hq_classify_argv "$cwd" "${rest[@]}")" in queued\ *) HQH_KIND=wrapped ;; esac
      return 0
    fi
    i=$((i + 1))
  done
}

# The splitter keeps each piece's text but not its place in the command, so its
# word end and piece end steps are wrapped to record byte offsets by the
# splitter's own quoting, comment and here-doc rules: HQH_START[i] is where
# piece i starts and HQH_ENDS[i] lists where each word of HQ_WORDS[i] ends.
HQH_START=()
HQH_ENDS=()
hqh_cur_ends=""
hqh_def=$(declare -f _hq_endword) || exit 0
eval "hqh_endword ${hqh_def#_hq_endword }"
hqh_def=$(declare -f _hq_endpiece) || exit 0
eval "hqh_endpiece ${hqh_def#_hq_endpiece }"
_hq_endword() {
  if [ "$_hq_inword$_hq_hdnext$_hq_drop" = 100 ]; then hqh_cur_ends="$hqh_cur_ends $_hq_i"; fi
  hqh_endword
}
_hq_endpiece() {
  local k=$HQ_N ps=$_hq_ps
  hqh_endpiece "$@"
  if [ "$HQ_N" != "$k" ]; then
    HQH_START[k]=$ps
    HQH_ENDS[k]=$hqh_cur_ends
  fi
  hqh_cur_ends=""
}

# Sets HQH_AT to the byte offset in the command where the program of piece $1,
# whose words are in HQ_W, starts: past the leading words only the shell itself
# can read, which are assignments, shell keywords (`time` among them) and the
# builtins `command` and `exec` with their options. HQH_GAP is a space when a
# redirection follows the last of those words with none between (`FOO=1>log`).
hqh_body_at() {
  local LC_ALL=C k=0 w ends
  # shellcheck disable=SC2206
  ends=(${HQH_ENDS[$1]})
  while [ "$k" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$k]}
    case "$w" in
      [A-Za-z_]*=*)
        case "${w%%=*}" in *[!A-Za-z0-9_]*) break ;; esac
        k=$((k + 1))
        ;;
      '!'|if|then|else|elif|do|while|until|'{') k=$((k + 1)) ;;
      time)
        k=$((k + 1))
        while :; do case "${HQ_W[$k]:-}" in -*) k=$((k + 1)) ;; *) break ;; esac; done
        ;;
      command)
        k=$((k + 1))
        [ "${HQ_W[$k]:-}" != -p ] || k=$((k + 1))
        ;;
      exec)
        k=$((k + 1))
        while :; do
          case "${HQ_W[$k]:-}" in -a) k=$((k + 2)) ;; -*) k=$((k + 1)) ;; *) break ;; esac
        done
        ;;
      *) break ;;
    esac
  done
  HQH_AT=${HQH_START[$1]}
  HQH_GAP=""
  if [ "$k" != 0 ]; then
    HQH_AT=${ends[$((k - 1))]:-$HQH_AT}
    case "${cmd:HQH_AT:1}" in [[:space:]]) ;; *) HQH_GAP=" " ;; esac
  fi
  while :; do
    case "${cmd:HQH_AT:1}" in [[:space:]]) HQH_AT=$((HQH_AT + 1)) ;; *) break ;; esac
  done
}

# Sets HQH_FIXED to the command with the queue wrapper put in at each place
# given as a byte offset and its HQH_GAP, in ascending order; every other byte
# stays as it was.
hqh_wrap_at() {
  local LC_ALL=C p=0
  HQH_FIXED=""
  while [ "$#" -gt 0 ]; do
    HQH_FIXED="$HQH_FIXED${cmd:p:$1-p}$2bash \"$HQH_ENGINE\" run -- "
    p=$1
    shift 2
  done
  HQH_FIXED="$HQH_FIXED${cmd:p}"
}

deny() {
  jq -cn --arg r "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

if ! hq_split "$cmd"; then
  hqh_log "나눌 수 없는 명령 — 분류하지 않고 들임: ${cmd:0:200}"
  exit 0
fi
n=$HQ_N
words=("${HQ_WORDS[@]}")
unwrapped=()
wrapped=0
i=0
while [ "$i" -lt "$n" ]; do
  HQ_WORDS[i]=${words[$i]}
  _hq_load_words "$i"
  hq_strip
  hqh_wrapped
  case "$HQH_KIND" in
    wrapped) wrapped=$((wrapped + 1)) ;;
    gate) ;;
    *)
      HQ_WORDS[i]=${words[$i]}
      _hq_load_words "$i"
      _hq_verdict "$cwd" 0
      case "$HQ_V" in queued\ *) unwrapped+=("$i") ;; esac
      ;;
  esac
  i=$((i + 1))
done

if [ -n "$agent" ]; then
  how="Bash 도구의 \`timeout\` 을 600000 으로 부르십시오."
else
  how="Bash 도구의 \`run_in_background\` 를 참으로, \`timeout\` 을 7200000 으로 부르십시오."
fi

if [ "${#unwrapped[@]}" -gt 0 ]; then
  ats=()
  for i in "${unwrapped[@]}"; do
    HQ_WORDS[i]=${words[$i]}
    _hq_load_words "$i"
    hqh_body_at "$i"
    ats+=("$HQH_AT" "$HQH_GAP")
  done
  hqh_wrap_at "${ats[@]}"
  deny "시험·빌드 실행은 호스트 큐를 거쳐야 합니다. 다음 명령으로 다시 부르십시오: $HQH_FIXED — $how"
fi

[ "$wrapped" -gt 0 ] || exit 0
[ -z "$agent" ] || exit 0
bad=0
case "$bg" in
  '<none>') hqh_log "run_in_background 키 없음 — 백그라운드 검사를 건너뜀" ;;
  true) ;;
  *) bad=1 ;;
esac
case "$tmo" in
  '<none>') hqh_log "timeout 키 없음 — timeout 검사를 건너뜀" ;;
  7200000) ;;
  *) bad=1 ;;
esac
[ "$bad" = 0 ] || deny "큐를 거치는 실행은 자리를 받을 때까지 기다립니다. 같은 명령을 $how"
exit 0
