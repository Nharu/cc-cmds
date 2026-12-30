#!/usr/bin/env bash
# process-kill-pretool.sh — refuse a Bash call that ends processes by name and
# would take processes of others with it.
#
# WHAT IT STOPS. `pkill`, `killall` and a `pgrep` whose result goes to `kill`
# pick their targets by name, so one command can end another Claude session, an
# unattended run or a launchd agent. macOS makes it worse: `pkill`, `pgrep` and
# `killall` stop reading options at the first pattern, so in
# `pkill -f <pattern> -u $USER -n` the words `-u`, the user name and `-n` are
# patterns too, and the command matches nearly every process of the user.
#
# TWO CHECKS, IN THIS ORDER.
#   1. Misplaced options. A word starting with `-` after the first pattern (or
#      the first `killall` name) is denied on every OS, with a `--` in front of
#      the pattern too, without looking at any process.
#   2. Protected matches. The processes the command would reach are looked up
#      with `pgrep`, and the call is denied when one of them is a process that
#      drives an unattended run, a Claude process, a process of another session,
#      or a launchd agent or its descendant. A process whose owner cannot be
#      told does not deny.
#
# WHAT IT READS. The command text of the call, `bash -c` strings, command
# substitutions and the argv behind `gate.sh exec … --` and `hostq.sh run … --`
# included. A `kill` with written pids, `$!`, `$$` or a variable that does not
# come from `pgrep` is let through without a lookup, and so is a `pgrep` alone.
# The hook itself never runs `pkill` or `killall`.
#
# WHERE IT ACTS. Interactive sessions and unattended stages alike, subagents
# included. The environment of other processes holds credentials: it only ever
# goes through a pipe, two variables are picked out of it, and neither it nor a
# command line reaches a file or the reason text.
#
# A missing `jq`, input that is not a JSON object, a command that cannot be
# split, a missing splitter and a failed lookup print nothing. Every path
# exits 0.
set -uo pipefail
trap 'exit 0' EXIT

input=$(cat 2>/dev/null)
case "$input" in *pkill*|*killall*|*pgrep*) ;; *) exit 0 ;; esac

# Same PATH prepend and seam as the sibling hooks, so `jq` is found whatever
# PATH the harness hands down and a test can shadow the binaries.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
fi
command -v jq >/dev/null 2>&1 || exit 0

PK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || exit 0
PK_CLASSIFY="$PK_DIR/../hostq/classify.sh"
[ -r "$PK_CLASSIFY" ] || exit 0
# shellcheck source=../hostq/classify.sh
. "$PK_CLASSIFY" 2>/dev/null || exit 0

# The lookup runs under the caller's own locale; everything else is bytes.
PK_LC_SET=${LC_ALL+1}
PK_LC=${LC_ALL-}
export LC_ALL=C
# bash 5.2 reads `&` in a replacement as the match unless this is off.
shopt -u patsub_replacement 2>/dev/null || true

fields=$(printf '%s' "$input" | jq -r '
  if type != "object" then empty else
    (.tool_input | if type == "object" then (.command // "" | tostring) else "" end | @base64),
    (.cwd // "" | tostring | @base64),
    (.session_id // "" | tostring | @base64), "."
  end' 2>/dev/null) || exit 0
[ -n "$fields" ] || exit 0
pk_field() {
  printf '%s\n' "$fields" | sed -n "$1p" | base64 -d 2>/dev/null | tr -d '\016-\021\034-\037'
}
cmd=$(pk_field 1) || exit 0
[ -n "$cmd" ] || exit 0
cwd=$(pk_field 2) || cwd=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd=$PWD
session=$(pk_field 3) || session=""
[ -n "$session" ] || session=${CLAUDE_CODE_SESSION_ID:-}
PK_OS=$(uname -s 2>/dev/null) || PK_OS=""

deny() {
  jq -cn --arg r "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

# --- marks ------------------------------------------------------------------------
#
# The splitter removes quotes, and with them the difference between `$X` the
# variable and '$X' the text. Before splitting, a literal `$` becomes PK_MD, a
# literal backtick PK_MB, and each command substitution PK_MS<index>PK_MS, so a
# word that comes out of the splitter still says what the shell expands. PK_UNK
# stands for a part whose value cannot be told.
PK_MD=$'\016'
PK_MB=$'\017'
PK_MS=$'\020'
PK_UNK=$'\021'
PK_SPECIAL="[\$$PK_MD$PK_MB$PK_MS]"
PK_BT='`'

# The substitutions seen so far: the text as written, the variable a `${…}`
# form names, and the commands inside.
PK_SUBR=()
PK_SUBN=()
PK_SUBB=()

# shellcheck disable=SC2016
PK_SCAN='
function closer(k,   d, q, x) {
  d = 0; q = ""
  for (; k <= L; k++) {
    x = c[k]
    if (q == "s") { if (x == SQ) q = ""; continue }
    if (x == "\\") { k++; continue }
    if (q == "d") {
      if (x == "\"") q = ""
      else if (x == "$" && c[k + 1] == "(") { k = closer(k + 1); if (!k) return 0 }
      continue
    }
    if (x == SQ) q = "s"
    else if (x == "\"") q = "d"
    else if (x == "#" && c[k - 1] ~ /[ \t\n;]/) { while (k < L && c[k + 1] != "\n") k++ }
    else if (x == "(") d++
    else if (x == ")") { d--; if (d == 0) return k }
  }
  return 0
}
function text(a, b,   t) { t = ""; for (; a <= b; a++) t = t c[a]; return t }
function keep(raw, name, body) {
  printf "%s%d%s", MS, base + n, MS
  RAW[n] = raw; NAME[n] = name; BODY[n] = body; n++
}
# Prints what the shell expands at offset i and returns the offset after it.
function expand(i,   x, y, j, d, t, nm) {
  x = c[i]; y = c[i + 1]
  if (x == "`") {
    t = ""
    for (j = i + 1; j <= L && c[j] != "`"; j++) {
      if (c[j] == "\\" && c[j + 1] ~ /[$`\\]/) j++
      t = t c[j]
    }
    if (j > L) { bad = 1; return L + 1 }
    keep(text(i, j), "", t)
    return j + 1
  }
  if (y == "(") {
    j = closer(i + 1)
    if (!j) { bad = 1; return L + 1 }
    keep(text(i, j), "", text(i + 2, j - 1))
    return j + 1
  }
  if (y == "{") {
    d = 0
    for (j = i + 1; j <= L; j++) {
      if (c[j] == "\\") j++
      else if (c[j] == "{") d++
      else if (c[j] == "}") { d--; if (d == 0) break }
    }
    if (j > L) { bad = 1; return L + 1 }
    t = text(i + 2, j - 1)
    if (t ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { printf "%s", text(i, j); return j + 1 }
    nm = ""
    if (match(t, /^[A-Za-z_][A-Za-z0-9_]*/)) nm = substr(t, 1, RLENGTH)
    keep(text(i, j), nm, "")
    return j + 1
  }
  if (y ~ /^[A-Za-z0-9_]$/) { printf "$"; return i + 1 }
  if (y != "" && index("@*#?$!-", y)) { printf "$%s", y; return i + 2 }
  printf "%s", MD
  return i + 1
}
# 1 when a `~` prefix ends before offset k.
function ends(k) { return k > L || c[k] ~ /[\/: \t\n;&|()<>]/ }
# Prints what the shell makes of the `~` at offset i, which stands where it may
# be expanded, and returns the offset after it. `$HOME` is replaced later, so an
# assignment in the command counts. A login name, `~+`, `~-` and a `~` before an
# expansion cannot be told. zsh, unlike bash, expands it before a quoted `/` too.
function tilde(i,   j, k) {
  for (k = i + 1; c[k] == "\\" && c[k + 1] == "\n"; k += 2) ;
  if (c[k] == "$" || c[k] == "`") { keep("~", "", ""); return k }
  for (j = k; j <= L && (c[j] == "\"" || c[j] == "\\" || c[j] == SQ); j++) ;
  if (ends(k) || c[j] == "/") { printf "$HOME"; return k }
  for (j = k; j <= L && c[j] ~ /[A-Za-z0-9_.+-]/; j++) ;
  if (j > k && ends(j)) { keep("~" text(k, j - 1), "", ""); return j }
  printf "~"
  return k
}
# 1 when a `:` stands right before offset i, itself quoted or not: zsh, unlike
# bash, expands a `~` after a quoted one.
function colon(i) {
  for (i--; i > 0 && (c[i] == "\"" || c[i] == SQ); i--) ;
  return c[i] == ":"
}
{ s = s (NR > 1 ? "\n" : "") $0 }
END {
  SQ = "\047"; MD = "\016"; MB = "\017"; MS = "\020"; RS1 = "\036"; FS1 = "\035"
  L = split(s, c, "")
  i = 1; q = ""; start = 1; hn = 0; n = 0; bad = 0
  while (i <= L) {
    x = c[i]; y = c[i + 1]
    if (q == "s") {
      if (x == SQ) q = ""
      else if (x == "$") x = MD
      else if (x == "`") x = MB
      printf "%s", x; i++; continue
    }
    # w0 is where the word starts, as 1 inside the value of an assignment, and tp
    # the offset in such a value where a `~` is expanded: its start and after a `:`.
    if (q == "" && start) { w0 = i; eq = 0; as = 0 }
    if (x == "\\" && y == "\n") {
      # A continued line: what follows stands where the backslash did.
      printf "\\\n"; i += 2
      if (tp == i - 2) tp = i
      continue
    }
    if (x == "\\") {
      if (y == "$") printf "%s", MD
      else if (y == "`") printf "%s", MB
      else printf "%s%s", x, y
      i += 2; start = 0; continue
    }
    if (q == "d") {
      if (x == "$" || x == "`") { i = expand(i); continue }
      if (x == "\"") q = ""
      printf "%s", x; i++; continue
    }
    if (x == "$" && y == SQ) {
      printf "%s", SQ
      for (i += 2; i <= L && c[i] != SQ; i++) {
        x = c[i]
        if (x == "\\") {
          i++; x = c[i]
          if (x == "n") x = "\n"
          else if (x == "t") x = "\t"
          else if (x == SQ) x = SQ "\\" SQ SQ
          else if (x != "\\" && x != "\"") x = "\\" x
        }
        else if (x == "$") x = MD
        else if (x == "`") x = MB
        printf "%s", x
      }
      if (i > L) bad = 1
      printf "%s", SQ; i++; start = 0; continue
    }
    if (x == "$" && y == "\"") { i++; start = 0; continue }
    if (x == "$" || x == "`") { i = expand(i); start = 0; continue }
    if (x == "~" && (start || i == tp || (as && colon(i)))) { i = tilde(i); start = 0; continue }
    if (x == "=" && !eq) {
      eq = 1
      if (text(w0, i - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?$/) { as = 1; tp = i + 1 }
    }
    if (x == ":" && as) tp = i + 1
    if (x == SQ) q = "s"
    if (x == "\"") q = "d"
    if (x == "#" && start) {
      while (i <= L && c[i] != "\n") { printf "%s", c[i]; i++ }
      continue
    }
    if (x == "<" && y == "<") {
      printf "<<"; i += 2
      if (c[i] == "<") { printf "<"; i++; start = 1; continue }
      hs = 0
      if (c[i] == "-") { hs = 1; printf "-"; i++ }
      while (c[i] == " " || c[i] == "\t") { printf "%s", c[i]; i++ }
      t = ""; hq = ""
      while (i <= L) {
        x = c[i]
        if (hq != "") { if (x == hq) hq = ""; else t = t x }
        else if (x == SQ || x == "\"") hq = x
        else if (x == "\\") { printf "%s", x; i++; x = c[i]; t = t x }
        else if (x ~ /[ \t\n;&|()<>]/) break
        else t = t x
        printf "%s", x; i++
      }
      hn++; HD[hn] = t; HS[hn] = hs; start = 1
      continue
    }
    printf "%s", x; i++
    start = (x ~ /[ \t\n;&|()<>]/)
    if (x == "\n" && hn) {
      for (h = 1; h <= hn; h++) {
        while (i <= L) {
          t = ""
          while (i <= L && c[i] != "\n") { t = t c[i]; i++ }
          printf "%s", t
          if (i <= L) { printf "\n"; i++ }
          if (HS[h]) sub(/^\t+/, "", t)
          if (t == HD[h]) break
        }
      }
      hn = 0
    }
  }
  printf "%s", RS1
  for (k = 0; k < n; k++) printf "%s%s%s%s%s%s", RAW[k], FS1, NAME[k], FS1, BODY[k], RS1
  exit bad
}'

# Marks text $1 into PK_TEXT and stores its substitutions. 1 when it cannot be
# read (an unclosed substitution).
pk_scan() {
  local out ent
  out=$(printf '%s' "$1" | awk -v base="${#PK_SUBR[@]}" "$PK_SCAN" 2>/dev/null) || return 1
  PK_TEXT=${out%%$'\036'*}
  out=${out#*$'\036'}
  while [ -n "$out" ]; do
    ent=${out%%$'\036'*}
    out=${out#*$'\036'}
    PK_SUBR+=("${ent%%$'\035'*}")
    ent=${ent#*$'\035'}
    PK_SUBN+=("${ent%%$'\035'*}")
    PK_SUBB+=("${ent#*$'\035'}")
  done
  return 0
}

# Sets PK_OUT to word $1 with each mark turned back into the text it stands for.
pk_unmark() {
  local w=$1 k
  w=${w//$PK_MD/\$}
  w=${w//$PK_MB/$PK_BT}
  PK_OUT=""
  while :; do
    case "$w" in *"$PK_MS"*) ;; *) break ;; esac
    PK_OUT=$PK_OUT${w%%"$PK_MS"*}
    w=${w#*"$PK_MS"}
    k=${w%%"$PK_MS"*}
    w=${w#*"$PK_MS"}
    PK_OUT=$PK_OUT${PK_SUBR[$k]}
  done
  PK_OUT=$PK_OUT$w
}

# Sets PK_OUT to word $1 quoted for a command line: double quotes around what
# the shell expands, single quotes around any other word that needs them. A `~`
# prefix the shell expands stays outside them with the `/` after it.
pk_quote() {
  local w=$1 c out="" pre="" rest=$1
  while :; do
    case "$rest" in *"$PK_MS"*) ;; *) break ;; esac
    pre=$pre${rest%%"$PK_MS"*}
    rest=${rest#*"$PK_MS"}
    c=${rest%%"$PK_MS"*}
    rest=${rest#*"$PK_MS"}
    case "${PK_SUBR[$c]}" in
      '~'*)
        PK_OUT=""
        [ -z "$pre" ] || pk_quote "$pre"
        out=$PK_OUT${PK_SUBR[$c]}
        case "$rest" in [/:]*) out=$out${rest:0:1}; rest=${rest:1} ;; esac
        PK_OUT=""
        [ -z "$rest" ] || pk_quote "$rest"
        PK_OUT=$out$PK_OUT
        return 0
        ;;
    esac
    pre=$pre$PK_MS$c$PK_MS
  done
  case "$w" in
    *'$'*|*"$PK_MS"*)
      while [ -n "$w" ]; do
        c=${w:0:1}
        w=${w:1}
        case "$c" in
          '"'|\\) out="$out\\$c" ;;
          "$PK_MD") out="$out\\\$" ;;
          "$PK_MB") out="$out\\$PK_BT" ;;
          "$PK_MS") out=$out${PK_SUBR[${w%%"$PK_MS"*}]}; w=${w#*"$PK_MS"} ;;
          *) out=$out$c ;;
        esac
      done
      PK_OUT="\"$out\""
      return 0
      ;;
  esac
  pk_unmark "$w"
  case "$PK_OUT" in
    ''|*[!A-Za-z0-9_./:=@%+,-]*)
      w=$PK_OUT
      while [ -n "$w" ]; do
        c=${w:0:1}
        w=${w:1}
        if [ "$c" = "'" ]; then out="$out'\\''"; else out=$out$c; fi
      done
      PK_OUT="'$out'"
      ;;
  esac
}

# Sets PK_LINE to the given words quoted and joined by spaces.
pk_line() {
  local w
  PK_LINE=""
  for w in "$@"; do
    pk_quote "$w"
    PK_LINE="${PK_LINE:+$PK_LINE }$PK_OUT"
  done
}

# --- variables ----------------------------------------------------------------------

# Assignments read from the command itself: the name, the value (PK_UNK where it
# cannot be told) and, for a value that comes from `pgrep`, the text calling it.
PK_VN=()
PK_VV=()
PK_VS=()

pk_set() { PK_VN+=("$1"); PK_VV+=("$2"); PK_VS+=("$3"); }

# Sets PK_VAL and PK_SRC for variable $1.
pk_lookup() {
  local k=${#PK_VN[@]}
  PK_SRC=""
  while [ "$k" -gt 0 ]; do
    k=$((k - 1))
    if [ "${PK_VN[$k]}" = "$1" ]; then PK_VAL=${PK_VV[$k]}; PK_SRC=${PK_VS[$k]}; return 0; fi
  done
  case "$1" in
    USER) PK_VAL=${USER:-$(id -un 2>/dev/null)} ;;
    LOGNAME) PK_VAL=${LOGNAME:-$(id -un 2>/dev/null)} ;;
    HOME) PK_VAL=${HOME:-} ;;
    UID) PK_VAL=${UID:-} ;;
    PWD) PK_VAL=$cwd ;;
    TMPDIR) PK_VAL=${TMPDIR:-} ;;
    *) PK_VAL="" ;;
  esac
  [ -n "$PK_VAL" ] || PK_VAL=$PK_UNK
}

# Sets PK_RES to word $1 with its known variables replaced by their values and
# every other expansion by PK_UNK.
pk_resolve() {
  local rest=$1 out="" pre name c
  while :; do
    # shellcheck disable=SC2295
    pre=${rest%%$PK_SPECIAL*}
    out=$out$pre
    [ "$pre" != "$rest" ] || break
    rest=${rest:${#pre}}
    c=${rest:0:1}
    rest=${rest:1}
    case "$c" in
      "$PK_MD") out="$out\$" ;;
      "$PK_MB") out=$out$PK_BT ;;
      "$PK_MS") rest=${rest#*"$PK_MS"}; out=$out$PK_UNK ;;
      *)
        case "$rest" in
          '{'*) name=${rest#'{'}; name=${name%%'}'*}; rest=${rest#*'}'} ;;
          [A-Za-z_]*) name=${rest%%[!A-Za-z0-9_]*}; rest=${rest:${#name}} ;;
          *) rest=${rest:1}; out=$out$PK_UNK; continue ;;
        esac
        pk_lookup "$name"
        out=$out$PK_VAL
        ;;
    esac
  done
  PK_RES=$out
}

pk_names_tool() { case "$1" in *pkill*|*killall*|*pgrep*) return 0 ;; esac; return 1; }

# Sets PK_FROM to the text of every `pgrep` call word $1 takes its value from:
# a substitution calling it, or a variable assigned from one.
pk_from() {
  local rest=$1 pre c k name
  PK_FROM=""
  while :; do
    # shellcheck disable=SC2295
    pre=${rest%%$PK_SPECIAL*}
    [ "$pre" != "$rest" ] || break
    rest=${rest:${#pre}}
    c=${rest:0:1}
    rest=${rest:1}
    name=""
    case "$c" in
      "$PK_MS")
        k=${rest%%"$PK_MS"*}
        rest=${rest#*"$PK_MS"}
        name=${PK_SUBN[$k]}
        case "${PK_SUBB[$k]}" in *pgrep*) PK_FROM="$PK_FROM${PK_SUBB[$k]}"$'\n' ;; esac
        ;;
      '$')
        case "$rest" in
          '{'*) name=${rest#'{'}; name=${name%%'}'*} ;;
          [A-Za-z_]*) name=${rest%%[!A-Za-z0-9_]*} ;;
        esac
        ;;
    esac
    if [ -n "$name" ]; then pk_lookup "$name"; PK_FROM=$PK_FROM$PK_SRC; fi
  done
}

# --- finding the pieces that end processes -----------------------------------------------

# The splitter does not say what separates two pieces, so its piece end step is
# wrapped: PK_SEP[i] holds every separator between piece i and the next one.
PK_SEP=()
pk_def=$(declare -f _hq_endpiece) || exit 0
eval "pk_endpiece ${pk_def#_hq_endpiece }"
_hq_endpiece() {
  local k=$HQ_N sep=${_hq_s:$1:$2}
  pk_endpiece "$@"
  if [ "$HQ_N" != "$k" ]; then
    PK_SEP[k]=$sep
  elif [ "$k" -gt 0 ]; then
    PK_SEP[k - 1]=${PK_SEP[k - 1]}$sep
  fi
}
pk_is_pipe() { case "$1" in *'||'*) return 1 ;; *'|'*) return 0 ;; esac; return 1; }

# The commands to judge: the program (`pkill`, `killall`, or `pgrep` for one
# whose result goes to `kill`), its words as written and with their variables
# resolved, the signal of that `kill`, and 1 when a gate or queue call wraps it.
PK_TP=()
PK_TM=()
PK_TR=()
PK_TS=()
PK_TW=()

# Records the command whose words are in HQ_W, with program $1 and signal $2.
pk_record() {
  local k=1 m="" r=""
  while [ "$k" -lt "${#HQ_W[@]}" ]; do
    pk_resolve "${HQ_W[$k]}"
    m=$m${HQ_W[$k]}$HQ_US
    r=$r$PK_RES$HQ_US
    k=$((k + 1))
  done
  PK_TP+=("$1")
  PK_TM+=("$m")
  PK_TR+=("$r")
  PK_TS+=("$2")
  PK_TW+=("$PK_WRAP")
}

# Strips HQ_W down to the program that runs: what hq_strip knows, `sudo` with its
# options, and a gate `exec` or queue `run` up to its `--`. PK_B is the program's
# name without its directory. 1 when nothing is left to look at.
pk_to_program() {
  local w k verb
  while :; do
    hq_strip
    [ "${#HQ_W[@]}" -gt 0 ] || return 1
    case "${HQ_W[0]}" in
      *'$'*)
        pk_resolve "${HQ_W[0]}"
        case "$PK_RES" in ''|*"$PK_UNK"*) ;; *) HQ_W[0]=$PK_RES ;; esac
        ;;
    esac
    w=${HQ_W[0]}
    PK_B=${w##*/}
    case "$PK_B" in
      sudo)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in
            --) _hq_shift 1; break ;;
            -[ughpCDRTUrt]|--user|--group|--host|--prompt|--chdir|--chroot|--close-from|--other-user|--role|--type|--command-timeout) _hq_shift 2 ;;
            -*) _hq_shift 1 ;;
            *) break ;;
          esac
        done
        continue
        ;;
      bash|sh|zsh|dash|ksh)
        case "${HQ_W[1]:-}" in
          */orchestrator/gate.sh|orchestrator/gate.sh|*/hostq/hostq.sh|hostq/hostq.sh) _hq_shift 1; continue ;;
        esac
        ;;
    esac
    case "$w" in
      */orchestrator/gate.sh|orchestrator/gate.sh) verb=exec ;;
      */hostq/hostq.sh|hostq/hostq.sh) verb=run ;;
      *) return 0 ;;
    esac
    [ "${HQ_W[1]:-}" = "$verb" ] || return 1
    k=2
    while [ "$k" -lt "${#HQ_W[@]}" ] && [ "${HQ_W[$k]}" != -- ]; do k=$((k + 1)); done
    [ "$((k + 1))" -lt "${#HQ_W[@]}" ] || return 1
    HQ_W=("${HQ_W[@]:$((k + 1))}")
    PK_WRAP=1
  done
}

# Reads the options of the `kill` in HQ_W: PK_KSIG is its signal as written, and
# PK_KAT the index of its first target. 1 when it ends nothing (signal 0, `-l`).
pk_kill_opts() {
  PK_KSIG=""
  PK_KAT=1
  case "${HQ_W[1]:-}" in
    -l*|-L|--list*|--table|-0|--help|--version) return 1 ;;
    -s|-n|--signal)
      case "${HQ_W[2]:-}" in 0|EXIT) return 1 ;; esac
      pk_line -s "${HQ_W[2]:-TERM}"
      PK_KSIG=$PK_LINE
      PK_KAT=3
      ;;
    --) PK_KAT=2 ;;
    -?*) pk_line "${HQ_W[1]}"; PK_KSIG=$PK_LINE; PK_KAT=2 ;;
  esac
  return 0
}

# 0 when the pipe going on from piece $1 of the caller's pk_walk reaches
# `xargs … kill`; PK_KSIG is then the signal.
pk_pipe_kills() {
  local j=$1
  while pk_is_pipe "${seps[$j]}" && [ "$((j + 1))" -lt "$n" ]; do
    j=$((j + 1))
    HQ_WORDS[0]=${ws[$j]}
    _hq_load_words 0
    pk_to_program || continue
    [ "$PK_B" = xargs ] || continue
    _hq_shift 1
    while [ "${#HQ_W[@]}" -gt 0 ]; do
      case "${HQ_W[0]}" in
        -[EIJLnPRSsad]|--max-args|--max-procs|--max-lines|--max-chars|--replace|--arg-file|--delimiter|--eof) _hq_shift 2 ;;
        -*) _hq_shift 1 ;;
        *) break ;;
      esac
    done
    pk_to_program || continue
    if [ "$PK_B" = kill ]; then pk_kill_opts; return; fi
  done
  return 1
}

# Sets PK_OUT to the command string of the shell call in HQ_W, whose program is
# PK_B. 1 when it has none. The string is the first word after all options, not
# the word after `-c`, and an `o` or `O` anywhere in a cluster takes a word of its
# own (`-euo pipefail -c`); zsh and ksh read what follows the `o` as its value.
pk_shell_string() {
  local k=1 j w want=0
  while [ "$k" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$k]}
    k=$((k + 1))
    case "$w" in
      --|-) break ;;
      --rcfile|--init-file|--emulate|-rcfile|-init-file) k=$((k + 1)) ;;
      # bash takes its long options with one dash too.
      --*|-debug|-debugger|-dump-po-strings|-dump-strings|-help|-login|-noediting|-noprofile|-norc|-posix|-protected|-restricted|-verbose|-version) ;;
      [-+]*'$'*|[-+]*"$PK_MS"*) ;;
      [-+]*)
        j=1
        while [ "$j" -lt "${#w}" ]; do
          case "$PK_B:${w:$j:1}" in
            *:c) want=1 ;;
            zsh:o|ksh:o) [ "$((j + 1))" -lt "${#w}" ] || k=$((k + 1)); break ;;
            *:o|bash:O|sh:O) k=$((k + 1)) ;;
          esac
          j=$((j + 1))
        done
        ;;
      *) k=$((k - 1)); break ;;
    esac
  done
  [ "$want" = 1 ] && [ "$k" -lt "${#HQ_W[@]}" ] || return 1
  pk_unmark "${HQ_W[$k]}"
}

# Reads the piece in HQ_W, piece $i of the caller's pk_walk, whose locals (mode,
# sig, src, ws, raws, seps, n, i) it uses.
pk_piece() {
  local k=0 j w name decl=0 wrap0=$PK_WRAP taken=""
  local -a all
  while :; do
    case "${HQ_W[0]:-}" in
      function) _hq_shift 2 ;;
      ?*'()') _hq_shift 1 ;;
      *) break ;;
    esac
  done
  [ "${#HQ_W[@]}" -gt 0 ] || return 0
  all=("${HQ_W[@]}")

  # Assignments and the loop variable, before hq_strip drops them.
  while [ "$k" -lt "${#all[@]}" ]; do
    w=${all[$k]}
    case "$w" in
      [A-Za-z_]*=*)
        name=${w%%=*}
        case "${name%+}" in
          *[!A-Za-z0-9_]*) [ "$decl" = 1 ] || break ;;
          *)
            pk_from "${w#*=}"
            pk_resolve "${w#*=}"
            [ "$name" = "${name%+}" ] || PK_RES=$PK_UNK
            pk_set "${name%+}" "$PK_RES" "$PK_FROM"
            ;;
        esac
        ;;
      '!'|if|then|else|elif|do|while|until|'{'|time) ;;
      export|local|declare|readonly|typeset) decl=1 ;;
      for|select)
        name=${all[$((k + 1))]:-}
        w=""
        j=$((k + 3))
        while [ "$j" -lt "${#all[@]}" ]; do w="$w ${all[$j]}"; j=$((j + 1)); done
        pk_from "$w"
        [ -z "$name" ] || pk_set "$name" "$PK_UNK" "$PK_FROM"
        break
        ;;
      *) [ "$decl" = 1 ] || break ;;
    esac
    k=$((k + 1))
  done

  if pk_to_program; then
    case "$PK_B" in
      pkill|killall) pk_record "$PK_B" "" ;;
      pgrep)
        src=${raws[$i]}$'\n'
        if [ "$mode" = collect ]; then
          pk_record pgrep "$sig"
        else
          local -a own
          own=("${HQ_W[@]}")
          j=$PK_WRAP
          if pk_pipe_kills "$i"; then
            HQ_W=("${own[@]}")
            PK_WRAP=$j
            pk_record pgrep "$PK_KSIG"
          fi
        fi
        ;;
      read)
        for w in "${HQ_W[@]:1}"; do
          case "$w" in -*|*[!A-Za-z0-9_]*) ;; *) pk_set "$w" "$PK_UNK" "$src" ;; esac
        done
        ;;
      kill)
        if pk_kill_opts; then
          taken=""
          for w in "${HQ_W[@]:$PK_KAT}"; do pk_from "$w"; taken=$taken$PK_FROM; done
          [ -z "$taken" ] || pk_walk "$taken" collect "$PK_KSIG"
        fi
        ;;
      bash|sh|zsh|dash|ksh)
        if pk_shell_string && pk_names_tool "$PK_OUT"; then pk_walk "$PK_OUT" "$mode" "$sig"; fi
        ;;
    esac
  fi
  PK_WRAP=$wrap0

  # Whatever the piece is, its substitutions run too. The ones already read for
  # the `kill` they feed are left out.
  for w in "${all[@]}"; do
    while :; do
      case "$w" in *"$PK_MS"*) ;; *) break ;; esac
      w=${w#*"$PK_MS"}
      k=${w%%"$PK_MS"*}
      w=${w#*"$PK_MS"}
      j=${PK_SUBB[$k]}
      [ -n "$j" ] && pk_names_tool "$j" || continue
      case "$taken" in *"$j"*) continue ;; esac
      pk_walk "$j" scan ""
    done
  done
  return 0
}

# Reads command text $1. In mode $2 `collect` its `pgrep` calls feed a `kill`
# whose signal is $3; in mode `scan` they are looked at only when their own pipe
# ends in one. 1 when the text cannot be split.
PK_DEPTH=0
PK_WRAP=0
pk_walk() {
  local mode=$2 sig=$3 src="" n i=0
  local -a ws raws seps
  [ "$PK_DEPTH" -lt 8 ] || return 0
  pk_scan "$1" || return 1
  PK_SEP=()
  hq_split "$PK_TEXT" || return 1
  n=$HQ_N
  [ "$n" -gt 0 ] || return 0
  ws=("${HQ_WORDS[@]}")
  raws=("${HQ_RAW[@]}")
  seps=("${PK_SEP[@]}")
  PK_DEPTH=$((PK_DEPTH + 1))
  while [ "$i" -lt "$n" ]; do
    if [ "$i" -gt 0 ] && ! pk_is_pipe "${seps[$((i - 1))]}"; then src=""; fi
    HQ_WORDS[0]=${ws[$i]}
    _hq_load_words 0
    pk_piece
    i=$((i + 1))
  done
  PK_DEPTH=$((PK_DEPTH - 1))
  return 0
}

# --- reading one command's options ----------------------------------------------------------

# The option letters of program $1 that take a value, in PK_VALS.
pk_vals() {
  case "$1:$PK_OS" in
    killall:Darwin) PK_VALS=utc ;;
    killall:*) PK_VALS=suoynZ ;;
    *:Darwin) PK_VALS=FGPUdgtu ;;
    pkill:*) PK_VALS=FGPUdgtusrOq ;;
    *) PK_VALS=FGPUdgtusrO ;;
  esac
}

# 0 when long option $1 takes the next word as its value.
pk_long_takes() {
  [ "$PK_OS" != Darwin ] || return 1
  case "$1" in
    --signal|--queue|--delimiter|--parent|--pidfile|--pgroup|--session|--group|--euid|--uid|--terminal|--runstates|--older|--ns|--nslist|--cgroup|--env) return 0 ;;
    --user|--older-than|--younger-than|--context) return 0 ;;
  esac
  return 1
}

# 0 when option word $1 takes the next word as its value.
pk_takes_next() {
  local w=$1 k=1 c
  case "$w" in --*=*) return 1 ;; --*) pk_long_takes "$w"; return ;; esac
  while [ "$k" -lt "${#w}" ]; do
    c=${w:$k:1}
    k=$((k + 1))
    case "$PK_VALS" in *"$c"*) [ "$k" -ge "${#w}" ]; return ;; esac
  done
  return 1
}

# 0 when word $1 is a signal option (`-9`, `-KILL`, `-SIGKILL`) of PK_PROG. A word
# without the `-`, as `8080` or `poll`, is a pattern. Linux `killall` knows signals
# in capitals only: its `-io 5m` is `-i` and `-o 5m`.
pk_is_sig() {
  local w=${1#-} rc=1
  case "$1" in -*) ;; *) return 1 ;; esac
  case "$PK_PROG:$PK_OS" in
    killall:Darwin) ;;
    killall:*) case "$w" in [A-Z0-9]*) ;; *) return 1 ;; esac ;;
  esac
  case "$w" in ''|-*) return 1 ;; *[!0-9]*) ;; *) return 0 ;; esac
  shopt -s nocasematch
  case "${w#[Ss][Ii][Gg]}" in
    HUP|INT|QUIT|ILL|TRAP|ABRT|EMT|FPE|KILL|BUS|SEGV|SYS|PIPE|ALRM|TERM|URG|STOP|TSTP|CONT|CHLD|TTIN|TTOU|IO|XCPU|XFSZ|VTALRM|PROF|WINCH|INFO|USR1|USR2|POLL|PWR|STKFLT|IOT|CLD) rc=0 ;;
    RTMIN|RTMIN+[0-9]*|RTMAX|RTMAX-[0-9]*) rc=0 ;;
  esac
  shopt -u nocasematch
  return "$rc"
}

# 0 when option word $1 is a signal to PK_PROG although it is not the first word.
# macOS `pkill` takes none there. Linux `pkill` takes the first one of its whole
# command line; `killall` takes every one.
pk_late_sig() {
  case "$PK_PROG:$PK_OS" in
    pgrep:*|pkill:Darwin) return 1 ;;
    pkill:*) [ -z "$PK_SIG$PK_SIGW" ] || return 1 ;;
  esac
  [ "$1" = "-$PK_UNK" ] || pk_is_sig "$1"
}

# Reads command $1. PK_PROG is its program, PK_SIG its signal word as written,
# PK_SIGW a signal word standing among the options, which stays in PK_EM and is
# left out of PK_ER because `pgrep` refuses it,
# PK_DD 1 when a `--` stands before the patterns. The options come in two
# lists, before the first pattern (PK_EM as written, PK_ER resolved) and after it
# (PK_LM, PK_LR), each value following its option; PK_PM and PK_PR are the
# patterns. PK_BADW is empty unless an option follows the first pattern.
pk_parse() {
  local k=0 w rest seen=0
  local -a am ar
  PK_PROG=${PK_TP[$1]}
  PK_SIG="" PK_SIGW="" PK_DD=0 PK_BADW=""
  PK_EM=() PK_ER=() PK_LM=() PK_LR=() PK_PM=() PK_PR=()
  am=() ar=()
  rest=${PK_TM[$1]}
  while [ -n "$rest" ]; do am+=("${rest%%"$HQ_US"*}"); rest=${rest#*"$HQ_US"}; done
  rest=${PK_TR[$1]}
  while [ -n "$rest" ]; do ar+=("${rest%%"$HQ_US"*}"); rest=${rest#*"$HQ_US"}; done
  pk_vals "$PK_PROG"
  while [ "$k" -lt "${#ar[@]}" ]; do
    w=${ar[$k]}
    if [ "$seen" = 0 ] && [ "$PK_DD" = 0 ]; then
      case "$w" in
        --) PK_DD=1; k=$((k + 1)); continue ;;
        -?*)
          if [ "$k" = 0 ] && [ "$PK_PROG" != pgrep ]; then
            if pk_is_sig "$w" || [ "$w" = "-$PK_UNK" ]; then PK_SIG=${am[$k]}; k=1; continue; fi
          fi
          if pk_late_sig "$w"; then PK_SIGW=${am[$k]}; PK_EM+=("$PK_SIGW"); k=$((k + 1)); continue; fi
          PK_EM+=("${am[$k]}"); PK_ER+=("$w")
          k=$((k + 1))
          if pk_takes_next "$w" && [ "$k" -lt "${#ar[@]}" ]; then
            PK_EM+=("${am[$k]}"); PK_ER+=("${ar[$k]}")
            k=$((k + 1))
          fi
          continue
          ;;
      esac
    elif [ "$seen" = 1 ]; then
      case "$w" in
        -*)
          pk_quote "${am[$k]}"
          PK_BADW="${PK_BADW:+$PK_BADW, }$PK_OUT"
          k=$((k + 1))
          if [ "$w" = -- ]; then continue; fi
          if [ "$PK_PROG" != pgrep ] && [ -z "$PK_SIG" ] && pk_is_sig "$w"; then PK_SIG=${am[$((k - 1))]}; continue; fi
          PK_LM+=("${am[$((k - 1))]}"); PK_LR+=("$w")
          if pk_takes_next "$w" && [ "$k" -lt "${#ar[@]}" ]; then
            PK_LM+=("${am[$k]}"); PK_LR+=("${ar[$k]}")
            k=$((k + 1))
          fi
          continue
          ;;
      esac
    fi
    seen=1
    PK_PM+=("${am[$k]}"); PK_PR+=("$w")
    k=$((k + 1))
  done
}

# Splits the options read by pk_parse into PK_OL (`-x` or `--name`) and PK_OV
# (its value, empty for none).
pk_letters() {
  local k=0 j w c
  local -a o
  o=(${PK_LR[@]+"${PK_LR[@]}"} ${PK_ER[@]+"${PK_ER[@]}"})
  PK_OL=()
  PK_OV=()
  while [ "$k" -lt "${#o[@]}" ]; do
    w=${o[$k]}
    k=$((k + 1))
    case "$w" in
      --*=*) PK_OL+=("${w%%=*}"); PK_OV+=("${w#*=}"); continue ;;
      --*)
        PK_OL+=("$w")
        if pk_long_takes "$w"; then PK_OV+=("${o[$k]:-}"); k=$((k + 1)); else PK_OV+=(""); fi
        continue
        ;;
    esac
    j=1
    while [ "$j" -lt "${#w}" ]; do
      c=${w:$j:1}
      j=$((j + 1))
      case "$PK_VALS" in
        *"$c"*)
          PK_OL+=("-$c")
          if [ "$j" -lt "${#w}" ]; then
            PK_OV+=("${w:$j}")
          else
            PK_OV+=("${o[$k]:-}")
            k=$((k + 1))
          fi
          break
          ;;
      esac
      PK_OL+=("-$c")
      PK_OV+=("")
    done
  done
}

# --- the lookup -----------------------------------------------------------------------------

# Runs `pgrep` with the given words in the call's directory and adds the pids
# it prints to PK_PIDS. Its exit status is PK_RC.
pk_pgrep() {
  local out p
  out=$(
    cd "$cwd" 2>/dev/null || exit 3
    if [ -n "$PK_LC_SET" ]; then LC_ALL=$PK_LC; else unset LC_ALL; fi
    pgrep "$@" 2>/dev/null
  )
  PK_RC=$?
  [ "$PK_RC" = 0 ] || return 0
  for p in $out; do
    case "$p" in *[!0-9]*) continue ;; esac
    case ",$PK_PIDS," in *",$p,"*) ;; *) PK_PIDS="${PK_PIDS:+$PK_PIDS,}$p" ;; esac
  done
}

# Looks up what the command read by pk_parse would reach. PK_PIDS is the
# comma-separated result, PK_WIDE 1 when an unknown value was read as anything.
# PK_STOP is `inverse` or `regex` when the unknown value leaves nothing to look
# up and the call has to be refused for that. PK_SIGO is a signal given as the
# value of an option.
pk_query() {
  local k=0 l v unknown="" inverse=0 regex=0 icase=0 e c
  local -a q kept
  q=()
  PK_PIDS="" PK_WIDE=0 PK_STOP="" PK_SIGO=""
  pk_letters
  if [ "$PK_PROG" = pkill ] && [ "$PK_DD" = 1 ]; then
    # Linux `pkill` takes its signal from behind the `--` too.
    kept=()
    for v in ${PK_PR[@]+"${PK_PR[@]}"}; do
      if [ "$v" != "-$PK_UNK" ] && pk_late_sig "$v"; then PK_SIGW=$v; else kept+=("$v"); fi
    done
    PK_PR=(${kept[@]+"${kept[@]}"})
  fi
  case "${PK_SIGW:-$PK_SIG}" in -0) return 0 ;; esac
  for v in ${PK_PR[@]+"${PK_PR[@]}"} ${PK_OV[@]+"${PK_OV[@]}"}; do
    case "$v" in *"$PK_UNK"*) unknown=1 ;; esac
  done
  while [ "$k" -lt "${#PK_OL[@]}" ]; do
    l=${PK_OL[$k]}
    v=${PK_OV[$k]}
    k=$((k + 1))
    if [ "$PK_PROG" = killall ]; then
      case "$PK_OS:$l" in
        # These only print; nothing is signalled.
        Darwin:-s|Darwin:-d|*:-l|*:--list|*:-V|*:--version|Darwin:-h|*:--help) return 0 ;;
        Darwin:-m) regex=1 ;;
        Darwin:-c) PK_PR+=("$v") ;;
        Darwin:-u|Darwin:-t) case "$v" in *"$PK_UNK"*) PK_WIDE=1 ;; *) q+=("$l" "$v") ;; esac ;;
        Darwin:*) ;;
        *:-r|*:--regexp) regex=1 ;;
        *:-I|*:--ignore-case) icase=1 ;;
        *:-u|*:--user) case "$v" in *"$PK_UNK"*) PK_WIDE=1 ;; *) q+=(-u "$v") ;; esac ;;
        *:-s|*:--signal) case "$v" in 0) return 0 ;; esac; PK_SIGO=$v ;;
      esac
      continue
    fi
    case "$l" in
      --signal) case "$v" in 0) return 0 ;; esac; PK_SIGO=$v ;;
      -I|-q|-d|-l|--queue|--delimiter|--echo|--list-name|--list-full|--count|--lightweight) ;;
      # `pkill` alone knows the first two, and `--quiet` would hide the pids.
      -m|--mrelease|--quiet) [ "$PK_OS" != Darwin ] || q+=("$l") ;;
      -a) [ "$PK_OS" != Darwin ] || q+=("$l") ;;
      -e|-c|-w) [ "$PK_OS" != Darwin ] || q+=("$l") ;;
      -v|--inverse) inverse=1; q+=("$l") ;;
      -P|-F|-g|-s|--parent|--pidfile|--pgroup|--session|--ns|--cgroup|--env)
        case "$v" in
          *"$PK_UNK"*) [ "$inverse" = 1 ] || { PK_STOP=narrow; continue; } ;;
        esac
        q+=("$l")
        case "$l:$PK_VALS" in --*) q+=("$v") ;; -s:*s*|-[PFg]:*) q+=("$v") ;; esac
        ;;
      -u|-U|-G|-t|-r|-O|--euid|--uid|--group|--terminal|--runstates|--older)
        case "$v" in *"$PK_UNK"*) PK_WIDE=1 ;; *) q+=("$l" "$v") ;; esac
        ;;
      *) q+=("$l"); [ -z "$v" ] || q+=("$v") ;;
    esac
  done
  if [ "$PK_PROG" != killall ] && [ "$inverse" = 1 ] && [ -n "$unknown" ]; then PK_STOP=inverse; return 0; fi
  # A target narrowed by a value that cannot be told: let through.
  if [ "$PK_STOP" = narrow ]; then PK_STOP=""; return 0; fi

  for v in ${PK_PR[@]+"${PK_PR[@]}"}; do
    case "$v" in *"$PK_UNK"*) PK_WIDE=1 ;; esac
  done
  if [ "$PK_WIDE" = 1 ]; then
    # The newest or oldest of a widened set need not be the one the command
    # picks. Without a pattern the set is every process the other options leave.
    kept=()
    for v in ${q[@]+"${q[@]}"}; do
      case "$v" in
        -n|-o|--newest|--oldest) continue ;;
        -x|--exact) [ "${#PK_PR[@]}" -gt 0 ] || continue ;;
      esac
      kept+=("$v")
    done
    q=(${kept[@]+"${kept[@]}"})
    [ "${#PK_PR[@]}" -gt 0 ] || q+=(-f -- .)
  fi

  if [ "$PK_PROG" = killall ]; then
    [ "$icase" = 0 ] || q+=(-i)
    if [ "${#PK_PR[@]}" = 0 ]; then
      [ "${#q[@]}" -gt 0 ] || return 0
      pk_pgrep "${q[@]}"
      return 0
    fi
    [ "$regex" = 1 ] || q+=(-x)
    for v in "${PK_PR[@]}"; do
      if [ "$regex" = 0 ]; then
        v=${v##*/}
        # Linux keeps 15 bytes of a process name.
        if [ "$PK_OS" != Darwin ]; then case "$v" in *"$PK_UNK"*) ;; *) v=${v:0:15} ;; esac; fi
        e=""
        while [ -n "$v" ]; do
          c=${v:0:1}
          v=${v:1}
          # `[` stands last: `[.` inside a bracket expression opens a collating symbol.
          case "$c" in [].*^\$+?\(\){}\|\\[]) e="$e\\$c" ;; *) e=$e$c ;; esac
        done
        v=$e
      fi
      pk_look_pattern "$v" ${q[@]+"${q[@]}"}
      [ -z "$PK_STOP" ] || return 0
    done
    return 0
  fi

  if [ "${#PK_PR[@]}" = 0 ]; then
    [ "${#q[@]}" -gt 0 ] || return 0
    pk_pgrep "${q[@]}"
    return 0
  fi
  local -a pats
  pats=()
  for v in "${PK_PR[@]}"; do
    pats+=("${v//$PK_UNK/.*}")
  done
  pk_pgrep ${q[@]+"${q[@]}"} -- "${pats[@]}"
  if [ "$PK_RC" = 2 ] && [ "$unknown" = 1 ]; then PK_STOP=regex; fi
}

# Looks up one `killall` name, $1 as a pattern, with the options after it.
pk_look_pattern() {
  local v=$1 wide=0
  shift
  case "$v" in *"$PK_UNK"*) wide=1; v=${v//$PK_UNK/.*} ;; esac
  pk_pgrep "$@" -- "$v"
  if [ "$PK_RC" = 2 ] && [ "$wide" = 1 ]; then PK_STOP=regex; fi
}

# --- whose process it is ----------------------------------------------------------------------

# Reads the process table: PP the parent, CMD the command line. kind() is `R` for
# a script that drives a run, `C` for a Claude process, `-` for any other. A
# `gate.sh exec` is a session's wrapped command, whose command line holds the
# very pattern being looked for, so it is no run process.
# shellcheck disable=SC2016
PK_AWK='
function base(p) { sub(/^.*\//, "", p); return p }
function row(   p, l) {
  p = $1 + 0; l = $0
  sub(/^ *[0-9]+ +[0-9]+ /, "", l)
  PP[p] = $2 + 0; CMD[p] = l
}
function kind(p,   a, m, k, f, b, s, x, t, o) {
  if (p in KD) return KD[p]
  m = split(CMD[p], a, / +/)
  f = a[1]; b = base(f); sub(/^-/, "", b); s = ""; x = ""
  if (b ~ /^(bash|sh|zsh|dash|ksh|node|bun|deno|perl|ruby|[Pp]ython[0-9.]*)$/) {
    for (k = 2; k <= m; k++) {
      if (a[k] ~ /^[-+]/) {
        # The options as pk_shell_string reads them: `bash -euo pipefail <script>`.
        if (b ~ /sh$/) {
          if (a[k] ~ /^(--?(rcfile|init-file)|--emulate)$/) { k++; continue }
          if (a[k] ~ /^(--.*|-(debug|debugger|dump-po-strings|dump-strings|help|login|noediting|noprofile|norc|posix|protected|restricted|verbose|version))$/) continue
          o = a[k]
          if (b !~ /^[zk]/) k += gsub(/[oO]/, "", o)
          else if (t = index(o, "o")) {
            if (t == length(o)) k++
            o = substr(o, 1, t - 1)
          }
          if (o ~ /c/) break
          continue
        }
        if (b ~ /ython/ && a[k] ~ /^-[a-zA-Z]*[cm]$/) break
        if (b ~ /^(node|bun|perl|ruby)$/ && a[k] ~ /^-(e|p|pe|-eval|-print)$/) break
        continue
      }
      s = a[k]; x = a[k + 1]
      break
    }
  }
  if (index(f, "/orchestrator/")) { t = f; x = a[2] } else t = s
  KD[p] = "-"
  if (index(t, "/orchestrator/") && base(t) !~ /^test-/ && !(base(t) == "gate.sh" && x == "exec")) KD[p] = "R"
  else if (b == "claude" || spaced(p) || index(f, "/Claude.app/Contents/") || index(f, "@anthropic-ai/claude-code/") || index(s, "@anthropic-ai/claude-code/")) KD[p] = "C"
  return KD[p]
}
# The desktop app keeps its own `claude` under a directory with a space in its name.
function spaced(p) { return CMD[p] ~ /^\/[^ ]*\/Application Support\/[^ ]*\/claude( |$)/ }
'

# Sets PK_OWN, PK_BAD and PK_BADN from the pids in PK_PIDS: the pids of this
# session, up to five protected ones as text, and how many protected ones there
# are. Both lists stay empty when the process table cannot be read.
pk_owners() {
  local table need env="" labels="" p line k name list
  PK_OWN="" PK_BAD="" PK_BADN=0
  [ -n "$PK_PIDS" ] || return 0
  table=$(ps -axww -o pid=,ppid=,command= 2>/dev/null) || return 0
  [ -n "$table" ] || return 0

  # The processes whose environment decides: each match the table does not
  # settle, and its ancestors below the nearest Claude process.
  need=$(printf '%s\n' "$table" | awk -v pids="$PK_PIDS" "$PK_AWK"'
    { row() }
    END {
      m = split(pids, t, ",")
      for (i = 1; i <= m; i++) {
        p = t[i] + 0
        if (!(p in CMD) || kind(p) != "-") continue
        for (g = 0; p > 1 && (p in CMD) && g < 200; g++) {
          if (kind(p) == "C" || (p in SEEN)) break
          SEEN[p] = 1
          printf "%s%d", (c++ ? "," : ""), p
          p = PP[p]
        }
      }
    }' 2>/dev/null) || return 0

  if [ -n "$need" ]; then
    if [ "$PK_OS" = Darwin ]; then
      # `ps -E` prints the environment right after the command line, so what is
      # past the length of the table's command line is environment.
      env=$({ printf '%s\n\035\n' "$table"; ps -Eww -o pid=,command= -p "$need" 2>/dev/null; } | awk "$PK_AWK"'
        $0 == "\035" { past = 1; next }
        !past { row(); next }
        {
          p = $1 + 0; l = $0; sub(/^ *[0-9]+ /, "", l)
          if (!(p in CMD) || substr(l, 1, length(CMD[p])) != CMD[p]) next
          l = substr(l, length(CMD[p]) + 1)
          if (!match(l, / CLAUDE_CODE_SESSION_ID=[0-9A-Za-z_-]+/)) next
          s = substr(l, RSTART + 24, RLENGTH - 24)
          print p, s, (l ~ / CC_PIPELINE_RUN_ID=[^ ]/) ? 1 : 0
        }' 2>/dev/null) || true
    else
      list=${need//,/ }
      env=$(for p in $list; do
        printf '\035%s\n' "$p"
        tr '\000' '\n' < "${CC_CMDS_PROCESS_KILL_PROC_ROOT:-/proc}/$p/environ" 2>/dev/null
        printf '\n'
      done 2>/dev/null | awk '
        function out() { if (s != "") print p, s, r }
        /^\035/ { out(); p = substr($0, 2); s = ""; r = 0; next }
        /^CLAUDE_CODE_SESSION_ID=[0-9A-Za-z_-]+$/ { s = substr($0, 24) }
        /^CC_PIPELINE_RUN_ID=./ { r = 1 }
        END { out() }' 2>/dev/null) || true
    fi
  fi
  [ "$PK_OS" != Darwin ] || labels=$(launchctl list 2>/dev/null) || labels=""

  while IFS=' ' read -r k p name; do
    case "$k" in
      O) PK_OWN="${PK_OWN:+$PK_OWN }$p"; continue ;;
      R) line="무인 런" ;;
      C) line="다른 Claude 세션" ;;
      S) line="다른 세션" ;;
      L) line="launchd 에이전트" ;;
      *) continue ;;
    esac
    PK_BADN=$((PK_BADN + 1))
    [ "$PK_BADN" -gt 5 ] || PK_BAD="${PK_BAD:+$PK_BAD, }$line pid $p ($name)"
  done < <({ printf '%s\n\035\n%s\n\035\n' "$table" "$env"; printf '%s\n' "$labels"; } |
    awk -v pids="$PK_PIDS" -v me="$session" -v hook="$$" "$PK_AWK"'
    $0 == "\035" { part++; next }
    !part { row(); next }
    part == 1 { if (NF >= 2) { SID[$1 + 0] = $2; RUN[$1 + 0] = $3 } next }
    $1 ~ /^[0-9]+$/ { LB[$1 + 0] = $3 }
    # From the process up: the nearest Claude process or session id settles it.
    function owner(t,   p, g) {
      p = t
      for (g = 0; p > 1 && (p in CMD) && g < 200; g++) {
        if (p != t && kind(p) == "C") return (p in ANC) ? "O" : "S"
        if (me != "" && (p in SID)) {
          if (SID[p] == me) return "O"
          return (RUN[p] + 0) ? "R" : "S"
        }
        p = PP[p]
      }
      p = t
      for (g = 0; p > 1 && g < 200; g++) {
        if ((p in LB) && LB[p] !~ /^application\./) return "L"
        if (!(p in PP)) break
        p = PP[p]
      }
      return "U"
    }
    END {
      p = hook + 0
      for (g = 0; p > 1 && (p in CMD) && g < 200; g++) { ANC[p] = 1; p = PP[p] }
      m = split(pids, t, ",")
      for (i = 1; i <= m; i++) {
        p = t[i] + 0
        if (!(p in CMD)) continue
        k = kind(p)
        if (k == "-") k = owner(p)
        if (k == "O" && (p in ANC)) continue
        f = CMD[p]; sub(/ .*$/, "", f); f = spaced(p) ? "claude" : base(f); gsub(/[^A-Za-z0-9_.+-]/, "", f)
        print k, p, substr(f, 1, 40)
      }
    }' 2>/dev/null)
}

# --- the reasons --------------------------------------------------------------------------------

PK_TAG='[cc-process-kill]'

# Sets PK_HELP to what to run instead when protected processes are among the
# matches of command $1.
pk_help() {
  local s=${PK_TS[$1]} w=${PK_SIGW:-$PK_SIG}
  if [ "$PK_WIDE" = 1 ]; then
    PK_HELP="값을 알 수 없는 변수는 가장 넓은 경우로 조회했습니다. 변수 대신 값을 직접 쓰거나, \`pgrep -fl <패턴>\` 으로 대상을 확인한 뒤 \`kill <pid>\` 로 끄십시오."
  elif [ -n "$PK_OWN" ]; then
    if [ "$PK_PROG" != pgrep ]; then
      s=""
      if [ -n "$w" ]; then
        pk_quote "$w"
        s=$PK_OUT
      elif [ -n "$PK_SIGO" ]; then
        case "$PK_SIGO" in *"$PK_UNK"*) ;; *) pk_line -s "$PK_SIGO"; s=$PK_LINE ;; esac
      fi
    fi
    PK_HELP="이 세션이 띄운 것만 끄려면 다음 명령으로 다시 부르십시오: kill ${s:+$s }$PK_OWN"
  else
    PK_HELP="\`pgrep -fl <패턴>\` 으로 대상을 확인한 뒤 끌 것만 \`kill <pid>\` 로 끄십시오."
  fi
  if [ "${PK_TW[$1]}" = 1 ]; then PK_HELP="$PK_HELP 감싼 명령은 \`--\` 뒤만 바꾸십시오."; fi
}

# Sets PK_LIST to the protected matches as text.
pk_list() {
  PK_LIST=$PK_BAD
  [ "$PK_BADN" -le 5 ] || PK_LIST="$PK_LIST 외 $((PK_BADN - 5))개"
}

# Sets PK_WHY to the refusal of an unknown value the lookup cannot stand in for.
pk_unknown_why() {
  case "$PK_STOP" in
    inverse) PK_WHY="\`-v\` 와 값을 알 수 없는 변수가 함께 있어 무엇이 종료될지 알 수 없습니다." ;;
    *) PK_WHY="값을 알 수 없는 변수가 든 패턴이라 무엇이 종료될지 조회할 수 없습니다." ;;
  esac
  PK_WHY="$PK_WHY 변수 대신 값을 직접 쓰거나 \`kill <pid>\` 로 끄십시오."
}

pk_walk "$cmd" scan "" || exit 0
total=${#PK_TP[@]}
[ "$total" -gt 0 ] || exit 0

t=0
while [ "$t" -lt "$total" ]; do
  pk_parse "$t"
  if [ -n "$PK_BADW" ]; then
    fixed=("$PK_PROG")
    [ -z "$PK_SIG" ] || fixed+=("$PK_SIG")
    fixed+=(${PK_LM[@]+"${PK_LM[@]}"} ${PK_EM[@]+"${PK_EM[@]}"})
    [ "$PK_DD" = 0 ] || fixed+=(--)
    pk_line "${fixed[@]}" "${PK_PM[@]}"
    fix=$PK_LINE
    what=패턴
    [ "$PK_PROG" != killall ] || what=이름
    why="$PK_TAG \`$PK_PROG\` 의 첫 $what 뒤에 온 옵션($PK_BADW)은 macOS 에서 옵션이 아니라 추가 ${what}으로 읽혀 관계없는 프로세스까지 종료합니다."
    pk_query
    if [ -n "$PK_STOP" ]; then
      pk_unknown_why
      deny "$why $PK_WHY"
    fi
    pk_owners
    if [ "$PK_BADN" -gt 0 ]; then
      pk_list
      pk_help "$t"
      deny "$why 옵션의 순서를 고쳐도 보호 대상 ${PK_BADN}개가 함께 종료됩니다: $PK_LIST. $PK_HELP"
    fi
    if [ "$PK_PROG" = pgrep ]; then
      how="\`kill\` 에 넘기는 \`pgrep\` 을 다음과 같이 고쳐 다시 부르십시오: $fix"
    else
      how="옵션을 $what 앞에 두고 다시 부르십시오: $fix"
    fi
    if [ "${PK_TW[$t]}" = 1 ]; then how="$how — 감싼 명령은 \`--\` 뒤만 바꾸십시오."; fi
    deny "$why $how"
  fi
  t=$((t + 1))
done

t=0
asked=""
while [ "$t" -lt "$total" ]; do
  key="|${PK_TP[$t]}$HQ_US${PK_TR[$t]}|"
  case "$asked" in *"$key"*) t=$((t + 1)); continue ;; esac
  asked=$asked$key
  pk_parse "$t"
  pk_query
  if [ -n "$PK_STOP" ]; then
    pk_unknown_why
    deny "$PK_TAG $PK_WHY"
  fi
  pk_owners
  if [ "$PK_BADN" -gt 0 ]; then
    pk_list
    pk_help "$t"
    deny "$PK_TAG 이름으로 종료하는 이 \`$PK_PROG\` 명령에 보호 대상 ${PK_BADN}개가 함께 걸립니다: $PK_LIST. $PK_HELP"
  fi
  t=$((t + 1))
done
exit 0
