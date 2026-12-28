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
#    for `timeout` 600000. When every queued piece is a short run, a call that
#    is not a subagent's is told that a foreground call will do instead.
#    The names of the assignments left in front go between `run` and `--`, one
#    `--front <name>` each: the queue sees only the words after `--`, and a
#    variable it does not know of must keep the run on this host.
# 2. A wrapped piece with an assignment in front that no `--front` names is
#    denied too, in the same reason, with the missing `--front <name>` put in
#    right after `run`. Every assignment the classifier strips counts, those of
#    an `env` in front included. This holds for every engine that knows
#    `--front`, whatever its path; the corrected command keeps that path. An
#    engine that cannot be found from the command (a path with a shell variable,
#    a relative one after a `cd` that cannot be followed, a missing file) is let
#    through.
#    A gate `exec` or `act` of a queued argv with an assignment in front of the
#    gate is denied with the advice to write every one as `env <name>=<value>`
#    after `--`, but an `act --kind clause-exec`, whose argv the gate does not
#    queue, is not looked at. When a name looks like it holds a secret, the
#    advice is a direct call of the queue instead, with the assignments in front
#    and a `--front` for each: a value after `--` is an argument, which the
#    process table shows. The reason for a gate call never gives a value, so a
#    command that also has a piece to correct gets no corrected command until
#    the gate call is changed.
#    CC_PIPELINE_* and CC_CMDS_* are the gate's own there. CC_HOSTQ_* and HOSTQ_*
#    are the queue's own and count in none of these cases. All of this holds for
#    a subagent's call as well.
# 3. When every queued piece is wrapped and the call is not a subagent's, a
#    call whose `run_in_background` is not true or whose `timeout` is not
#    7200000 is denied with both values in the reason: the queue waits without
#    a limit, and the Bash tool stops a foreground call after 10 minutes and a
#    background call at its `timeout`. A call whose queued pieces are all short
#    runs is let through whatever the two values are. A key missing from
#    `tool_input` skips only that key's check and leaves a `hook.log` line
#    naming the key. A gate `act` is not held to the two values.
#
# Whether a piece is a short run is the engine's answer (`hostq.sh short`, by
# the duration record), asked in the directory the piece runs in: `cwd`, moved
# by the plain `cd <directory>` pieces before it. A piece whose directory cannot
# be told that way and a gate piece are not short, nor is any piece the engine
# does not answer 0 for.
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
# HQH_RUN_AT is the index in HQ_W of the word after a queue run's `run`, or
# empty for every other piece. HQH_ACT is 1 for a gate act of a queued argv,
# else 0. An act of kind clause-exec, whose argv the gate does not put in the
# queue, is none.
hqh_wrapped() {
  local i=0 w0 rest verb
  HQH_KIND=""
  HQH_RUN_AT=""
  HQH_ACT=0
  [ "${#HQ_W[@]}" -gt 0 ] || return 0
  w0=${HQ_W[0]}
  case "${w0##*/}" in bash|sh|zsh|dash|ksh) i=1; w0=${HQ_W[1]:-} ;; esac
  if hqh_is_engine "$w0"; then
    HQH_KIND=gate
    if [ "${HQ_W[$((i + 1))]:-}" = run ]; then
      HQH_KIND=wrapped
      HQH_RUN_AT=$((i + 2))
    fi
    return 0
  fi
  hqh_is_gate "$w0" || return 0
  HQH_KIND=gate
  verb=${HQ_W[$((i + 1))]:-}
  case "$verb" in exec|act) ;; *) return 0 ;; esac
  i=$((i + 2))
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    if [ "${HQ_W[$i]}" = -- ]; then
      rest=("${HQ_W[@]:$((i + 1))}")
      [ "${#rest[@]}" -gt 0 ] || return 0
      case "$(hq_classify_argv "$cwd" "${rest[@]}")" in
        queued\ *) if [ "$verb" = act ]; then HQH_ACT=1; else HQH_KIND=wrapped; fi ;;
      esac
      return 0
    fi
    if [ "$verb" = act ] && [ "${HQ_W[$i]}" = --kind ] && [ "${HQ_W[$((i + 1))]:-}" = clause-exec ]; then return 0; fi
    i=$((i + 1))
  done
}

# The splitter keeps each piece's text but not its place in the command, so its
# word end and piece end steps are wrapped to record byte offsets by the
# splitter's own quoting, comment and here-doc rules: HQH_START[i] is where
# piece i starts and HQH_ENDS[i] lists where each word of HQ_WORDS[i] ends.
# HQH_SEP[i] holds every separator between piece i and the next one, and
# HQH_LEAD those before the first piece.
HQH_START=()
HQH_ENDS=()
HQH_SEP=()
HQH_LEAD=""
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
  local k=$HQ_N ps=$_hq_ps sep=${_hq_s:$1:$2}
  hqh_endpiece "$@"
  if [ "$HQ_N" != "$k" ]; then
    HQH_START[k]=$ps
    HQH_ENDS[k]=$hqh_cur_ends
    HQH_SEP[k]=$sep
  elif [ "$k" -gt 0 ]; then
    HQH_SEP[k - 1]=${HQH_SEP[k - 1]}$sep
  else
    HQH_LEAD=$HQH_LEAD$sep
  fi
  hqh_cur_ends=""
}

# Sets HQH_AT to the byte offset in the command where the program of piece $1,
# whose words are in HQ_W, starts: past the leading words only the shell itself
# can read, which are assignments, shell keywords (`time` among them) and the
# builtins `command` and `exec` with their options. HQH_GAP is a space when a
# redirection follows the last of those words with none between (`FOO=1>log`).
# HQH_BODY_K is the count of those words, so the index of the program in HQ_W.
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
  HQH_BODY_K=$k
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

# Sets HQH_FIXED to the command with a text put in at each byte offset, given as
# pairs of the two in ascending order; every other byte stays as it was.
hqh_insert() {
  local LC_ALL=C p=0
  HQH_FIXED=""
  while [ "$#" -gt 0 ]; do
    HQH_FIXED="$HQH_FIXED${cmd:p:$1-p}$2"
    p=$1
    shift 2
  done
  HQH_FIXED="$HQH_FIXED${cmd:p}"
}

# Loads the words of piece $1 of the command into HQ_W.
hqh_load() {
  HQ_WORDS[$1]=${words[$1]}
  _hq_load_words "$1"
}

# Sets HQH_CWD to the directory piece $1 runs in; 1 when it cannot be told. A
# `cd` moves it only as a piece of exactly two words naming a directory that is
# there. With such a piece before $1, every piece up to $1 must follow the one
# before it by `&&`, `;` or a newline, outside parentheses and compound
# commands; and a `cd` behind `&&`, which may have been skipped, must reach $1
# by `&&` alone.
hqh_cwd_of() {
  local j=0 sep w moved=0 plain=1 prev="" cond=0
  HQH_CWD=$cwd
  sep=${HQH_LEAD//$'\n'/}
  [ -z "$sep" ] || plain=0
  while [ "$j" -le "$1" ]; do
    hqh_load "$j"
    case "${HQ_W[0]:-}" in
      if|then|else|elif|fi|do|done|while|until|for|select|case|esac|function|'{'|'}') plain=0 ;;
    esac
    [ "$j" -lt "$1" ] || break
    sep=${HQH_SEP[$j]//$'\n'/}
    case "$sep" in ''|';'|'&&') ;; *) plain=0 ;; esac
    if [ "${HQ_W[0]:-}" = cd ] && [ "${#HQ_W[@]}" = 2 ]; then
      w=${HQ_W[1]}
      case "$w" in ''|-*) return 1 ;; esac
      HQH_CWD=$(CDPATH="" cd "$HQH_CWD" 2>/dev/null && [ -d "$w" ] && CDPATH="" cd "$w" 2>/dev/null && pwd) || return 1
      moved=1
      [ "$prev" != '&&' ] || cond=1
    else
      hq_strip
      case "${HQ_W[0]:-}" in cd|pushd|popd) return 1 ;; esac
    fi
    [ "$cond" = 0 ] || [ "$sep" = '&&' ] || return 1
    prev=$sep
    j=$((j + 1))
  done
  [ "$moved" = 0 ] || [ "$plain" = 1 ]
}

# Sets HQH_NAMES to the names of the assignments among the given words, each
# once and with a space before it, without the queue's own variables.
hqh_names() {
  local w nm
  HQH_NAMES=""
  for w in "$@"; do
    case "$w" in [A-Za-z_]*=*) ;; *) continue ;; esac
    nm=${w%%=*}
    case "$nm" in *[!A-Za-z0-9_]*|CC_HOSTQ_*|HOSTQ_*) continue ;; esac
    case "$HQH_NAMES " in *" $nm "*) continue ;; esac
    HQH_NAMES="$HQH_NAMES $nm"
  done
}

# Sets HQH_OPTS to the `--front` options for the names in $1, each with a space
# before it.
hqh_front_opts() {
  local nm
  HQH_OPTS=""
  for nm in $1; do HQH_OPTS="$HQH_OPTS --front $nm"; done
}

# 0 when the name $1 looks like it holds a secret. The patterns are those of
# sp_secretish in hostq/spot.sh.
hqh_secretish() {
  local u
  u=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
  case "$u" in
    *TOKEN*|*SECRET*|*PASS*|*KEY*|*CRED*|*AUTH*|*COOKIE*|*PRIVATE*|*DSN*|*DATABASE_URL*) return 0 ;;
  esac
  return 1
}

# 0 when the engine called as word $1 can be read and knows `--front`. $2 is the
# directory a relative path starts from, or empty when it cannot be told. A path
# only the shell can work out cannot be read.
hqh_knows_front() {
  local e=$1
  case "$e" in
    *'$'*|*'`'*) return 1 ;;
    /*) ;;
    '~/'*) e="${HOME:-}/${e#??}" ;;
    *)
      [ -n "$2" ] || return 1
      e="$2/$e"
      ;;
  esac
  [ -f "$e" ] && grep -q -F -e --front -- "$e" 2>/dev/null
}

# Sets HQH_UNSEEN to the names in front of wrapped piece $1, or of a gate act of
# a queued argv, that the queue does not get to know, as HQH_NAMES is. HQH_AT is
# then the byte offset right after the `run` of a queue run, and empty for a gate
# piece. A queue run of an engine that cannot be read or does not know `--front`
# has none.
hqh_unseen() {
  local total dir="" i nm w given=" " all ends
  HQH_UNSEEN=""
  HQH_AT=""
  if hqh_cwd_of "$1"; then dir=$HQH_CWD; fi
  hqh_load "$1"
  total=${#HQ_W[@]}
  all=("${HQ_W[@]}")
  hq_strip
  total=$((total - ${#HQ_W[@]}))
  hqh_names "${all[@]:0:total}"
  [ -n "$HQH_NAMES" ] || return 0
  hqh_wrapped
  if [ -z "$HQH_RUN_AT" ]; then
    for nm in $HQH_NAMES; do
      case "$nm" in CC_PIPELINE_*|CC_CMDS_*) ;; *) HQH_UNSEEN="$HQH_UNSEEN $nm" ;; esac
    done
    return 0
  fi
  # `env -C <dir>` in front of the wrapper moves the run.
  for w in "${all[@]:0:total}"; do
    case "$w" in -C*|--chdir*) dir="" ;; esac
  done
  hqh_knows_front "${HQ_W[HQH_RUN_AT - 2]}" "$dir" || return 0
  i=$HQH_RUN_AT
  while [ "$i" -lt "${#HQ_W[@]}" ] && [ "${HQ_W[$i]}" != -- ]; do
    [ "${HQ_W[$i]}" != --front ] || given="$given${HQ_W[$((i + 1))]:-} "
    i=$((i + 2))
  done
  for nm in $HQH_NAMES; do
    case "$given" in *" $nm "*) ;; *) HQH_UNSEEN="$HQH_UNSEEN $nm" ;; esac
  done
  # shellcheck disable=SC2206
  ends=(${HQH_ENDS[$1]})
  HQH_AT=${ends[total + HQH_RUN_AT - 1]}
}

# 0 when the engine takes queued piece $1 for a short run. $2 is `wrapped` for
# a wrapped piece, whose own options are passed on.
hqh_short() {
  local args total w
  hqh_cwd_of "$1" || return 1
  hqh_load "$1"
  if [ "${2:-}" = wrapped ]; then
    total=${#HQ_W[@]}
    args=("${HQ_W[@]}")
    hq_strip
    # `env -C <dir>` in front of the wrapper moves the run.
    for w in "${args[@]:0:total-${#HQ_W[@]}}"; do
      case "$w" in -C*|--chdir*) return 1 ;; esac
    done
    hqh_wrapped
    [ -n "$HQH_RUN_AT" ] && [ "$HQH_RUN_AT" -lt "${#HQ_W[@]}" ] || return 1
    args=("${HQ_W[@]:HQH_RUN_AT}")
  else
    hqh_body_at "$1"
    [ "$HQH_BODY_K" -lt "${#HQ_W[@]}" ] || return 1
    args=(-- "${HQ_W[@]:HQH_BODY_K}")
  fi
  ( cd "$HQH_CWD" && exec bash "$HQH_ENGINE" short "${args[@]}" ) </dev/null >/dev/null 2>&1
}

# 0 when every queued piece of the command is a short run.
hqh_all_short() {
  local k
  for k in ${wrapped[@]+"${wrapped[@]}"}; do hqh_short "$k" wrapped || return 1; done
  for k in ${unwrapped[@]+"${unwrapped[@]}"}; do hqh_short "$k" || return 1; done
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
wrapped=()
# What to put in and where, in the order of the pieces, and the names in front
# of a gate call.
puts=()
gatenames=""
i=0
while [ "$i" -lt "$n" ]; do
  hqh_load "$i"
  hq_strip
  hqh_wrapped
  case "$HQH_KIND" in
    wrapped)
      wrapped+=("$i")
      hqh_unseen "$i"
      if [ -n "$HQH_UNSEEN" ] && [ -n "$HQH_AT" ]; then
        hqh_front_opts "$HQH_UNSEEN"
        puts+=("$HQH_AT" "$HQH_OPTS")
      elif [ -n "$HQH_UNSEEN" ]; then
        gatenames="$gatenames$HQH_UNSEEN"
      fi
      ;;
    gate)
      if [ "$HQH_ACT" = 1 ]; then
        hqh_unseen "$i"
        gatenames="$gatenames$HQH_UNSEEN"
      fi
      ;;
    *)
      hqh_load "$i"
      _hq_verdict "$cwd" 0
      case "$HQ_V" in
        queued\ *)
          unwrapped+=("$i")
          hqh_load "$i"
          hqh_body_at "$i"
          hqh_names "${HQ_W[@]:0:HQH_BODY_K}"
          hqh_front_opts "$HQH_NAMES"
          puts+=("$HQH_AT" "${HQH_GAP}bash \"$HQH_ENGINE\" run$HQH_OPTS -- ")
          ;;
      esac
      ;;
  esac
  i=$((i + 1))
done

if [ -n "$agent" ]; then
  how="Bash 도구의 \`timeout\` 을 600000 으로 부르십시오."
else
  how="Bash 도구의 \`run_in_background\` 를 참으로, \`timeout\` 을 7200000 으로 부르십시오."
fi

if [ "${#puts[@]}" -gt 0 ] || [ -n "$gatenames" ]; then
  why=""
  secret=0
  if [ -n "$gatenames" ]; then
    # shellcheck disable=SC2046,SC2086
    hqh_names $(printf '%s= ' $gatenames)
    vals=""
    for nm in $HQH_NAMES; do
      vals="$vals$nm=<값> "
      if hqh_secretish "$nm"; then secret=1; fi
    done
    nm=${HQH_NAMES# }
    why="게이트 앞에 붙은 변수는 큐가 보지 못합니다(${nm// /, }). "
    if [ "$secret" = 1 ]; then
      hqh_front_opts "$HQH_NAMES"
      why="${why}비밀로 보이는 이름이 있으니 게이트를 거치지 말고 큐를 직접 부르십시오: \`${vals}bash \"$HQH_ENGINE\" run$HQH_OPTS -- <명령>\`. "
    else
      why="${why}게이트 앞에서 빼고 \`--\` 뒤에 \`env ${vals}<명령>\` 처럼 적으십시오. "
    fi
  fi
  if [ "${#puts[@]}" -gt 0 ] && [ -n "$gatenames" ]; then
    # The whole command would carry the values in front of the gate.
    why="${why}같은 명령에 큐를 거쳐야 하거나 \`--front\` 가 빠진 조각도 있습니다. 게이트 호출을 먼저 고쳐 다시 부르면 그 조각을 고친 명령을 안내합니다. "
  elif [ "${#puts[@]}" -gt 0 ]; then
    hqh_insert "${puts[@]}"
    if [ "${#unwrapped[@]}" -gt 0 ]; then
      why="${why}시험·빌드 실행은 호스트 큐를 거쳐야 합니다."
    else
      why="${why}큐 호출 앞에 붙은 변수는 \`--front <이름>\` 으로 큐에 알려야 합니다."
    fi
    why="$why 다음 명령으로 다시 부르십시오: $HQH_FIXED — "
  fi
  # The direct queue call that takes the place of a gate call waits as any other.
  if [ "$secret" = 0 ]; then
    if [ $((${#wrapped[@]} + ${#unwrapped[@]})) -eq 0 ]; then
      deny "${why% }"
    elif [ -z "$agent" ] && hqh_all_short; then
      how="짧게 끝난 기록이 있는 명령이라 포그라운드로 불러도 됩니다."
    fi
  fi
  deny "$why$how"
fi

[ "${#wrapped[@]}" -gt 0 ] || exit 0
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
[ "$bad" = 1 ] || exit 0
hqh_all_short || deny "큐를 거치는 실행은 자리를 받을 때까지 기다립니다. 같은 명령을 $how"
exit 0
