#!/usr/bin/env bash
# Spot run interface: decides whether a test command may leave this Mac for a
# rented Linux machine, builds the request for it, calls the executor and
# checks what comes back.
#
#   spot.sh class --top <absolute path> -- <command...>
#       Exit 0 and one line on standard output:
#         <class> TAB <owner>/<name>|- TAB <reason>|-
#       class  = macos | linux | stay
#       reason = 비밀 | 로컬결과 | 미등록 | 커밋안됨 | 꺼짐 | 설정오류 | 대역 | -
#   spot.sh ready
#       Exit 0 and no output when a command can be sent now. Exit 1 and one
#       line on standard output, a reason of the verdict file below, when not.
#   spot.sh run --top <absolute path> --id <32 hex digits> --verdict <file> -- <command...>
#       Standard output and standard error carry the remote output; the
#       request and import commands write to standard error. The verdict file
#       is written last, through a temporary file in its own directory:
#         v=1
#         결과=돌았음 | 안돌았음
#         종료코드=<integer> | -
#         사유=- | 설정없음 | 실행기없음 | 꺼짐 | 자격없음 | 상한 | 동시상한 |
#              보낼것없음 | 용량없음 | 중단 | 시간초과 | 미완 | 도구없음 |
#              결과없음 | 결과거부 | 요청거부
#         실행id=<id>
#         시작=<epoch seconds the test command started on the instance> | -
#         비용=<USD> | -
#       Exit status: the 종료코드 for 돌았음, 75 for 안돌았음, 128+n after
#       signal n (TERM, INT, or HUP, which is passed on as TERM), 75 when the
#       verdict file cannot be written. A usage error exits 2 and writes no
#       verdict file. The caller trusts the verdict file, not the exit status.
#
# The command's directory is spot.sh's own working directory: the caller runs
# spot.sh from the directory the command would run in, without moving. A
# command whose directory is not the top level of its work tree (`--top`)
# stays on this Mac.
#
# The registration file is ${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-repos.conf.
# It is read line by line and never sourced, and only when it is a regular
# file (a link to one is followed) of mode exactly 600 owned by the caller.
# An error is reported once per file content and place, by creating an empty
# mark file under ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/spot/notice/.
#
# The executor is spot-exec.sh beside this file:
#   bash spot-exec.sh ready                 same exit status and output as `spot.sh ready`
#   bash spot-exec.sh run --request <dir> --result <dir> --verdict <file>
# It runs in the `--top` directory with standard input from /dev/null and
# streams the remote output to its own standard output and standard error,
# which spot.sh passes through; spot.sh never prints result/output again.
# spot.sh makes the run directory
# ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/spot/run/<id>/ with request/
# (holding the finished `request` file) and the empty result/; the executor
# writes result/result, result/output, result/artifact/<path>,
# result/collect.tar.gz and its own verdict file exec-verdict in the run
# directory, which only spot.sh reads. Run directories older than 30 days are
# removed when `run` starts.
#
# A block's `collect` lines (`*`, or paths from the top level of the work tree)
# bring the files a build made back to the same paths here. They go into the
# request only for a command sp_cmd_kind knows as one that makes files, and the
# files are placed only when that command ended with 0: files are written or
# replaced, none is removed. When they cannot be brought back although the
# command ended with 0, the run is 돌았음 with 종료코드 1, and a received
# result/collect.tar.gz stays in the run directory.
#
# What spot.sh relies on in files other tickets own; whoever changes those
# files keeps these:
#   1. classify.sh beside this file defines hq_split, _hq_load_words,
#      hq_strip, _hq_sub, _hq_trim, _hq_make_targets and _hq_watch_at, with the
#      globals HQ_N, HQ_RAW, HQ_WORDS, HQ_OTHERSEP, HQ_W, HQ_US, HQ_NEG,
#      HQ_SUB, HQ_SUBI, HQ_MT and HQ_TRIM as used here.
#      Without them every command stays (설정오류) and ready answers
#      도구없음. scripts/test-spot.sh checks their results on the real file.
#   2. `hostq.sh run` never ends with 0 or 1 by itself: those come only from
#      the command it ran, so a broken queue is not read as a pass or a
#      failure of the import command. scripts/test-spot.sh checks it.
#   3. `spot.sh run` is called while holding no host queue lease: `hostq.sh
#      run` nested under a live lease runs its command at once, and the
#      import command of a request with mac_share=있음 would skip the queue.
#   4. Given CC_HOSTQ_PART_OF=<run id>, the queue keeps its classification and
#      admission rules, writes no start record and does not pass the variable
#      on to the command it runs.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`.

# The caller's own umask, for the files placed in the work tree.
SP_UMASK=$(umask)
umask 077

SP_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SP_CONF=${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-repos.conf
SP_STATE=${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/spot
SP_NOT_RUN=" 설정없음 실행기없음 꺼짐 자격없음 상한 동시상한 보낼것없음 용량없음 중단 시간초과 미완 도구없음 결과없음 결과거부 요청거부 "
SP_RE_REPO='^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'
SP_RE_HEX32='^[0-9A-Fa-f]{32}$'
SP_RE_HEX40='^[0-9a-f]{40}$'
SP_RE_HEX64='^[0-9a-f]{64}$'
SP_RE_IMAGE='^[A-Za-z0-9._-]+$'
SP_RE_ENVGLOB='^[][A-Za-z0-9_*?!^-]+$'
# Resets INT and QUIT, which a background child of a script starts with
# ignored, then runs the command.
SP_PERL='$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127;'

SP_CLS_OK=0
if [ -f "$SP_DIR/classify.sh" ] && . "$SP_DIR/classify.sh" 2>/dev/null; then
  SP_CLS_OK=1
  for _sp_f in hq_split _hq_load_words hq_strip _hq_sub _hq_trim _hq_make_targets _hq_watch_at; do
    declare -F "$_sp_f" > /dev/null 2>&1 || SP_CLS_OK=0
  done
fi

sp_msg() { printf 'spot: %s\n' "$*" >&2; }

sp_usage() {
  sp_msg "사용법 — spot.sh class --top <절대 경로> -- <명령…> | ready | run --top <절대 경로> --id <32자리 16진수> --verdict <파일> -- <명령…>"
  exit 2
}

sp_have_sha() {
  command -v shasum > /dev/null 2>&1 || command -v sha256sum > /dev/null 2>&1 || command -v openssl > /dev/null 2>&1
}

# The sha256 of standard input.
sp_sha_in() {
  if command -v shasum > /dev/null 2>&1; then
    shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum > /dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    openssl dgst -sha256 -r | awk '{print $1}'
  fi
}

# The sha256 of regular file $1.
sp_sha() {
  [ -f "$1" ] || return 1
  sp_sha_in < "$1"
}

# Writes $2 as it is to file $1 under a temporary name, then moves it in.
sp_put() {
  local tmp
  tmp=$(mktemp "${1%/*}/.spot.XXXXXX" 2>/dev/null) || return 1
  if printf '%s' "$2" > "$tmp" && mv -f "$tmp" "$1"; then return 0; fi
  rm -f "$tmp"
  return 1
}

# Keeps the first signal and passes signal $1 to the running child. A signal
# that comes before a child starts is passed as soon as it has.
sp_forward() {
  SP_WOKE=1
  if [ -z "$SP_SIG" ]; then
    SP_SIG=$1
    SP_SIGNUM=$2
  fi
  [ -z "$SP_CHILD" ] || kill "-$1" "$SP_CHILD" 2>/dev/null || true
}

# Runs argv in directory $1 in the background with standard input from
# /dev/null, standard output to standard error when $2 is `err`, and waits
# until it has really ended; its exit status is SP_RC. 1 without starting it
# when a signal already came.
sp_child() {
  local dir=$1 out=$2
  shift 2
  SP_RC=""
  SP_CHILD=""
  [ -z "$SP_SIG" ] || return 1
  if [ "$out" = err ]; then
    ( cd "$dir" || exit 127; exec perl -e "$SP_PERL" -- "$@" ) < /dev/null >&2 &
  else
    ( cd "$dir" || exit 127; exec perl -e "$SP_PERL" -- "$@" ) < /dev/null &
  fi
  SP_CHILD=$!
  [ -z "$SP_SIG" ] || kill "-$SP_SIG" "$SP_CHILD" 2>/dev/null || true
  while :; do
    SP_WOKE=0
    wait "$SP_CHILD"
    SP_RC=$?
    [ "$SP_WOKE" = 1 ] || break
  done
  SP_CHILD=""
  return 0
}

# git in the `--top` directory, whatever repository the environment names.
sp_git() {
  (
    cd "$SP_TOP" 2>/dev/null || exit 128
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    GIT_OPTIONAL_LOCKS=0 exec git "$@"
  )
}

# SP_REPO: <owner>/<name> from the origin address, else -.
sp_repo_name() {
  local u n rest o
  SP_REPO=-
  u=$(sp_git remote get-url origin 2>/dev/null) || return 0
  u=${u%/}
  u=${u%.git}
  n=${u##*[/:]}
  rest=${u%[/:]*}
  [ "$rest" != "$u" ] || return 0
  o=${rest##*[/:]}
  [[ "$o/$n" =~ $SP_RE_REPO ]] || return 0
  SP_REPO="$o/$n"
}

# --- the registration file ----------------------------------------------------------

# Reports $2 once for the current file content and mark $1: only the call that
# creates the mark file speaks, and every call speaks when none can be made.
sp_notice() {
  local f
  if [ -n "$SP_CONF_SHA" ] && mkdir -p "$SP_STATE/notice" 2>/dev/null; then
    f="$SP_STATE/notice/$SP_CONF_SHA.$1"
    if ( set -C; : > "$f" ) 2>/dev/null; then
      sp_msg "$2"
      return 0
    fi
    [ ! -e "$f" ] || return 0
  fi
  sp_msg "$2"
}

sp_file_error() {
  SP_CONF_STATE=fileerr
  sp_notice file "등록 파일 $SP_CONF 전체를 쓰지 않는다 — $1"
}

# Marks block $1 as broken with reason $2 (the first one is kept).
sp_block_error() {
  [ -n "${SP_B_ERR[$1]}" ] || SP_B_ERR[$1]=$2
}

sp_block_new() {
  local i=$SP_NB
  SP_B_NAME[i]=$1
  SP_B_LINE[i]=$2
  SP_B_ERR[i]=""
  SP_B_SEEN[i]=" "
  SP_B_ENABLED[i]=""
  SP_B_IMAGE[i]=""
  SP_B_PREPARE[i]=""
  SP_B_BASE[i]=""
  SP_B_REQUEST[i]=""
  SP_B_IMPORT[i]=""
  SP_B_MACOS[i]=""
  SP_B_SECRET[i]=""
  SP_B_LOCAL[i]=""
  SP_B_COMMIT[i]=""
  SP_B_SEND[i]=""
  SP_B_ENV[i]=""
  SP_B_ARTIFACT[i]=""
  SP_B_COLLECT[i]=""
  SP_NB=$((i + 1))
}

# 0 when $1 is a relative artifact path without `..` or white space.
sp_artifact_ok() {
  case "$1" in ''|/*|*..*|*[[:space:]]*) return 1 ;; esac
  return 0
}

# 0 when $1 is a value of `collect`: `*`, or a path without one.
sp_collect_ok() {
  [ "$1" != '*' ] || return 0
  case "$1" in *'*'*) return 1 ;; esac
  sp_artifact_ok "$1"
}

# Loads the registration file once per process. SP_CONF_STATE is none (no
# file), fileerr (the whole file is not used) or ok; the blocks are SP_B_*,
# SP_NB of them, and SP_B_ERR holds a broken block's reason.
sp_conf_load() {
  local content line n=0 key val cur=-1 i j why
  [ -z "${SP_CONF_LOADED:-}" ] || return 0
  SP_CONF_LOADED=1
  SP_CONF_STATE=none
  SP_CONF_SHA=""
  SP_NB=0
  SP_B_NAME=(); SP_B_LINE=(); SP_B_ERR=(); SP_B_SEEN=(); SP_B_ENABLED=(); SP_B_IMAGE=()
  SP_B_PREPARE=(); SP_B_BASE=(); SP_B_REQUEST=(); SP_B_IMPORT=(); SP_B_MACOS=(); SP_B_SECRET=()
  SP_B_LOCAL=(); SP_B_COMMIT=(); SP_B_SEND=(); SP_B_ENV=(); SP_B_ARTIFACT=()
  SP_B_COLLECT=()
  [ -e "$SP_CONF" ] || [ -L "$SP_CONF" ] || return 0
  if [ -z "$(find -L "$SP_CONF" -maxdepth 0 -type f -perm 600 2>/dev/null)" ] || [ ! -O "$SP_CONF" ]; then
    SP_CONF_SHA=$(sp_sha "$SP_CONF" 2>/dev/null) || SP_CONF_SHA=""
    sp_file_error "본인 소유의 mode 600 일반 파일이 아니다"
    return 0
  fi
  content=$(cat "$SP_CONF" 2>/dev/null && printf x)
  case "$content" in
    *x) content=${content%x} ;;
    *) SP_CONF_SHA=""; sp_file_error "읽을 수 없다"; return 0 ;;
  esac
  SP_CONF_SHA=$(printf '%s' "$content" | sp_sha_in)
  while IFS= read -r line; do
    n=$((n + 1))
    _hq_trim "$line"
    line=$HQ_TRIM
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      '['*)
        case "$line" in *']') ;; *) sp_file_error "${n}줄 — 꼴이 틀린 블록 머리"; return 0 ;; esac
        val=${line:1}
        val=${val%?}
        [[ "$val" =~ $SP_RE_REPO ]] || { sp_file_error "${n}줄 — 꼴이 틀린 블록 머리"; return 0; }
        sp_block_new "$val" "$n"
        cur=$((SP_NB - 1))
        i=0
        while [ "$i" -lt "$cur" ]; do
          if [ "${SP_B_NAME[$i]}" = "$val" ]; then
            sp_block_error "$i" "${n}줄 — 같은 레포의 블록이 둘"
            sp_block_error "$cur" "${n}줄 — 같은 레포의 블록이 둘"
          fi
          i=$((i + 1))
        done
        continue
        ;;
    esac
    if [ "$cur" -lt 0 ]; then
      sp_file_error "${n}줄 — 첫 블록 앞의 줄"
      return 0
    fi
    case "$line" in
      *=*) ;;
      *) sp_block_error "$cur" "${n}줄 — = 이 없는 줄"; continue ;;
    esac
    _hq_trim "${line%%=*}"
    key=$HQ_TRIM
    _hq_trim "${line#*=}"
    val=$HQ_TRIM
    if [ -z "$val" ]; then
      sp_block_error "$cur" "${n}줄 — 빈 값"
      continue
    fi
    case "$key" in
      enabled|image|prepare|base|request|import)
        case "${SP_B_SEEN[$cur]}" in
          *" $key "*) sp_block_error "$cur" "${n}줄 — 한 번만 쓰는 키 ${key} 의 반복"; continue ;;
        esac
        SP_B_SEEN[cur]="${SP_B_SEEN[$cur]}$key "
        case "$key" in
          enabled) SP_B_ENABLED[cur]=$val ;;
          image) SP_B_IMAGE[cur]=$val ;;
          prepare) SP_B_PREPARE[cur]=$val ;;
          base) SP_B_BASE[cur]=$val ;;
          request) SP_B_REQUEST[cur]=$val ;;
          import) SP_B_IMPORT[cur]=$val ;;
        esac
        ;;
      macos) SP_B_MACOS[cur]="${SP_B_MACOS[$cur]}$val"$'\n' ;;
      secret) SP_B_SECRET[cur]="${SP_B_SECRET[$cur]}$val"$'\n' ;;
      local) SP_B_LOCAL[cur]="${SP_B_LOCAL[$cur]}$val"$'\n' ;;
      commit) SP_B_COMMIT[cur]="${SP_B_COMMIT[$cur]}$val"$'\n' ;;
      send) SP_B_SEND[cur]="${SP_B_SEND[$cur]}$val"$'\n' ;;
      env)
        [[ "$val" =~ $SP_RE_ENVGLOB ]] || sp_block_error "$cur" "${n}줄 — env 가 변수 이름과 글롭 문자 밖"
        SP_B_ENV[cur]="${SP_B_ENV[$cur]}$val"$'\n'
        ;;
      artifact)
        sp_artifact_ok "$val" || sp_block_error "$cur" "${n}줄 — artifact 가 절대 경로이거나 .. 이나 공백 문자를 품음"
        SP_B_ARTIFACT[cur]="${SP_B_ARTIFACT[$cur]}$val"$'\n'
        ;;
      collect)
        sp_collect_ok "$val" || sp_block_error "$cur" "${n}줄 — collect 가 * 도 아니고 상대 경로도 아님"
        case "${SP_B_COLLECT[$cur]}$val" in
          '*'$'\n'*|*$'\n''*') sp_block_error "$cur" "${n}줄 — collect 의 * 는 다른 collect 줄과 함께 쓰지 않음" ;;
        esac
        SP_B_COLLECT[cur]="${SP_B_COLLECT[$cur]}$val"$'\n'
        ;;
      *) sp_block_error "$cur" "${n}줄 — 모르는 키" ;;
    esac
  done <<< "$content"
  i=0
  while [ "$i" -lt "$SP_NB" ]; do
    why=""
    case "${SP_B_ENABLED[$i]}" in
      0|1) ;;
      '') why="enabled 가 없음" ;;
      *) why="enabled 가 0 이나 1 이 아님" ;;
    esac
    if [ -z "$why" ] && [ -z "${SP_B_IMAGE[$i]}" ] && { [ -n "${SP_B_COMMIT[$i]}" ] || [ -n "${SP_B_SEND[$i]}" ]; }; then
      why="commit 이나 send 가 있는데 image 가 없음"
    fi
    if [ -z "$why" ] && [ -n "${SP_B_IMAGE[$i]}" ] && ! [[ "${SP_B_IMAGE[$i]}" =~ $SP_RE_IMAGE ]]; then
      why="image 가 [A-Za-z0-9._-]+ 밖"
    fi
    [ -z "$why" ] || sp_block_error "$i" "${SP_B_LINE[$i]}줄 블록 — $why"
    i=$((i + 1))
  done
  i=0
  while [ "$i" -lt "$SP_NB" ]; do
    if [ -n "${SP_B_ERR[$i]}" ]; then
      j=${SP_B_NAME[$i]}
      sp_notice "${j%%/*}@${j#*/}" "등록 파일 $SP_CONF 의 [${j}] 블록을 쓰지 않는다 — ${SP_B_ERR[$i]}"
    fi
    i=$((i + 1))
  done
  SP_CONF_STATE=ok
}

# SP_BI: the index of the block of repository $1; 1 when there is none.
sp_block_of() {
  local i=0
  SP_BI=-1
  while [ "$i" -lt "$SP_NB" ]; do
    if [ "${SP_B_NAME[$i]}" = "$1" ]; then SP_BI=$i; return 0; fi
    i=$((i + 1))
  done
  return 1
}

# 0 when a glob of the newline-ended list $1 matches $2.
sp_match_list() {
  local rest=$1 g
  while [ -n "$rest" ]; do
    g=${rest%%$'\n'*}
    rest=${rest#*$'\n'}
    # shellcheck disable=SC2254
    case "$2" in $g) return 0 ;; esac
  done
  return 1
}

# --- names ---------------------------------------------------------------------------

# 0 when $1 is the name of a variable that turns a test double on.
sp_is_double() {
  case "$1" in
    CC_CHECK_PUSH_MAKE|CC_TEST_TREE_GATE|CC_TEST_TREE_SHARD|CC_TEST_TREE_MAKE|CC_TEST_TREE_GH) return 0 ;;
    CC_CHECK_PUSH_LOAD_SAMPLE|CC_CHECK_PUSH_REQUIRED_CONTEXTS) return 0 ;;
    HOSTQ_TEST_*|CC_?*_TEST_*|FLEET_?*_TEST_*) return 0 ;;
  esac
  return 1
}

# 0 when the name $1 looks like it holds a secret.
sp_secretish() {
  local u
  u=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
  case "$u" in
    *TOKEN*|*SECRET*|*PASS*|*KEY*|*CRED*|*AUTH*|*COOKIE*|*PRIVATE*|*DSN*|*DATABASE_URL*) return 0 ;;
  esac
  return 1
}

# 0 when the block's env lets variable $1 go: its exact name is listed, or a
# glob matches it and it does not look like a secret. A secret-looking name
# that only a glob matches is added to SP_SECRET_HELD.
sp_passable() {
  local rest=${SP_B_ENV[$SP_BI]} g glob=0
  while [ -n "$rest" ]; do
    g=${rest%%$'\n'*}
    rest=${rest#*$'\n'}
    case "$g" in
      *'*'*|*'?'*|*'['*)
        # shellcheck disable=SC2254
        case "$1" in $g) glob=1 ;; esac
        ;;
      *) [ "$g" != "$1" ] || return 0 ;;
    esac
  done
  [ "$glob" = 1 ] || return 1
  if sp_secretish "$1"; then
    case " $SP_SECRET_HELD " in *" $1 "*) ;; *) SP_SECRET_HELD="$SP_SECRET_HELD $1" ;; esac
    return 1
  fi
  return 0
}

# --- class ---------------------------------------------------------------------------

# SP_CNT: how many times $2 occurs in $1.
sp_count() {
  local t=${1//"$2"/}
  SP_CNT=$(( (${#1} - ${#t}) / ${#2} ))
}

# Sets SP_DOUBLE when word $1 is `NAME=value` with a test double name and a value.
sp_double_word() {
  case "$1" in
    [A-Za-z_]*=?*) if sp_is_double "${1%%=*}"; then SP_DOUBLE=1; fi ;;
  esac
}

# Collects the assignments among the words hq_strip removed ("$@"): those
# before any other word go to SP_LEAD_FRONT when $1 is 0 (the command
# itself), the rest to SP_LEAD_OTHER. An env option other than -, -i,
# -u <name> and --unset=<name> sets SP_ENVOPT.
sp_lead_scan() {
  local top=$1 w envmode=0 skip=0 front=1
  shift
  for w in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    if [ "$envmode" = 1 ]; then
      case "$w" in
        -|-i|--unset=*) continue ;;
        -u) skip=1; continue ;;
        -*) SP_ENVOPT=1; continue ;;
      esac
      envmode=0
    fi
    case "$w" in
      [A-Za-z_]*=*)
        case "${w%%=*}" in
          *[!A-Za-z0-9_]*) front=0 ;;
          *)
            if [ "$top" = 0 ] && [ "$front" = 1 ]; then
              SP_LEAD_FRONT+=("$w")
            else
              SP_LEAD_OTHER+=("$w")
            fi
            ;;
        esac
        continue
        ;;
    esac
    front=0
    case "${w##*/}" in env) envmode=1 ;; esac
  done
}

# Splits shell text $1 at nesting depth $2 and scans every piece.
sp_scan_text() {
  local text=$1 depth=$2 n i joined="" tok a
  local -a raws words
  if [ "$depth" -gt 5 ]; then SP_HIDDEN=1; return 0; fi
  if ! hq_split "$text"; then SP_HIDDEN=1; return 0; fi
  n=$HQ_N
  raws=("${HQ_RAW[@]}")
  words=("${HQ_WORDS[@]}")
  i=0
  while [ "$i" -lt "$n" ]; do
    joined="$joined${words[$i]}$HQ_US"
    i=$((i + 1))
  done
  # What the splitter drops (here-doc bodies, redirection targets) leaves
  # fewer of these in the words than in the text.
  for tok in '$(' '`' '<<'; do
    sp_count "$text" "$tok"
    a=$SP_CNT
    sp_count "$joined" "$tok"
    [ "$a" = "$SP_CNT" ] || SP_HIDDEN=1
  done
  i=0
  while [ "$i" -lt "$n" ]; do
    HQ_WORDS=("${words[@]}")
    _hq_load_words "$i"
    sp_scan_words "${raws[$i]}" "$depth" 1
    i=$((i + 1))
  done
}

# Scans the words in HQ_W: the command itself when $3 is 0, else a piece of
# shell text at depth $2 whose text as written is $1.
sp_scan_words() {
  local raw=$1 depth=$2 piece=$3 n0 k w b str sub stripped
  local -a orig own
  orig=("${HQ_W[@]}")
  for w in ${orig[@]+"${orig[@]}"}; do sp_double_word "$w"; done
  n0=${#orig[@]}
  hq_strip
  k=$((n0 - ${#HQ_W[@]}))
  sp_lead_scan "$piece" ${orig[@]+"${orig[@]:0:k}"}
  if [ "$piece" = 1 ]; then
    # A command substitution runs whatever word it sits in. Scanning its text
    # loads other words into HQ_W, so this piece's own are put back after it.
    own=(${HQ_W[@]+"${HQ_W[@]}"})
    for w in ${orig[@]+"${orig[@]}"}; do
      case "$w" in *'$('*) sub=${w#*'$('}; sp_scan_text "$sub" $((depth + 1)) ;; esac
      case "$w" in
        *'`'*)
          sub=${w#*'`'}
          sub=${sub%'`'*}
          sp_scan_text "$sub" $((depth + 1))
          ;;
      esac
    done
    HQ_W=(${own[@]+"${own[@]}"})
  fi
  [ "${#HQ_W[@]}" -gt 0 ] || return 0
  if [ "$piece" = 1 ]; then
    local IFS=' '
    stripped="${HQ_W[*]}"
    unset IFS
    SP_CANDS+=("$raw" "$stripped")
  fi
  w=${HQ_W[0]}
  b=${w##*/}
  case "$w" in *'$'*) SP_HIDDEN=1 ;; esac
  case "$b" in sudo|arch|caffeinate|xargs) SP_HIDDEN=1 ;; esac
  case "$b" in
    swift|xcodebuild|simctl) SP_MAC1=1 ;;
    xcrun)
      _hq_sub 1 "--sdk -sdk --toolchain -toolchain"
      case "${HQ_SUB##*/}" in swift|xcodebuild|simctl) SP_MAC1=1 ;; esac
      ;;
    eval)
      local IFS=' '
      str="${HQ_W[*]:1}"
      unset IFS
      sp_scan_text "$str" $((depth + 1))
      ;;
    bash|sh|zsh|dash|ksh)
      if sp_shell_text; then sp_scan_text "$SP_TEXT" $((depth + 1)); fi
      ;;
  esac
  return 0
}

# SP_TEXT: the command string a shell in HQ_W is given with -c; 1 when it is
# given none, with SP_TEXT_AT the index of its first word that is no option.
sp_shell_text() {
  local i=1
  SP_TEXT=""
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    case "${HQ_W[$i]}" in
      --*) i=$((i + 1)) ;;
      -o|+o|-O|+O) i=$((i + 2)) ;;
      -*c*) SP_TEXT=${HQ_W[$((i + 1))]:-}; return 0 ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  SP_TEXT_AT=$i
  return 1
}

# --- the kind of a command -----------------------------------------------------------

# 0 when shell text $1 has no redirection but to or from /dev/null and `2>&1`,
# and nothing the shell would expand with `$` or a backtick. hq_split drops
# redirections without a mark, so they are looked for in the text as written.
sp_text_plain() {
  local LC_ALL=C
  local s=$1 i=0 q="" c nx w="" rest t
  # w is the word being read, with an x for each quoted part.
  while [ "$i" -lt "${#s}" ]; do
    c=${s:i:1}
    i=$((i + 1))
    nx=${s:i:1}
    if [ "$q" = s ]; then
      [ "$c" != "'" ] || q=""
      continue
    fi
    case "$c" in
      '\') i=$((i + 1)); w="${w}x"; continue ;;
      '`') return 1 ;;
      '$')
        case "$nx" in [A-Za-z0-9_]|'{'|'('|'['|'@'|'*'|'#'|'?'|'!'|'$'|'-') return 1 ;; esac
        if [ -z "$q" ]; then case "$nx" in "'"|'"') return 1 ;; esac; fi
        w="${w}x"
        continue
        ;;
    esac
    if [ "$q" = d ]; then
      [ "$c" != '"' ] || q=""
      continue
    fi
    case "$c" in
      "'") q=s; w="${w}x" ;;
      '"') q=d; w="${w}x" ;;
      ' '|$'\t'|$'\n') w="" ;;
      '#')
        if [ -n "$w" ]; then
          w="$w$c"
        else
          rest=${s:i}
          t=${rest%%$'\n'*}
          i=$((i + ${#t}))
        fi
        ;;
      '<'|'>')
        rest=${s:i}
        if [ "$w$c" = '2>' ]; then
          case "$rest" in '&1'|'&1'[[:space:]]*|'&1&&'*) i=$((i + 2)); w=""; continue ;; esac
        fi
        if [ "$c$nx" = '>>' ]; then i=$((i + 1)); rest=${rest#?}; fi
        t=${rest%%[! $'\t']*}
        i=$((i + ${#t}))
        rest=${rest#"$t"}
        case "$rest" in /dev/null|/dev/null[[:space:]]*|'/dev/null&&'*) i=$((i + 9)); w="" ;; *) return 1 ;; esac
        ;;
      *) w="$w$c" ;;
    esac
  done
  return 0
}

# SP_TP: path $2 as seen from directory $1, both from the top level, without
# `.`, `..` and empty components; 1 when it leaves the top level.
sp_tree_path() {
  local rest="$1/$2" comp out=""
  while [ -n "$rest" ]; do
    comp=${rest%%/*}
    if [ "$comp" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    case "$comp" in
      ''|.) ;;
      ..)
        [ -n "$out" ] || return 1
        case "$out" in */*) out=${out%/*} ;; *) out="" ;; esac
        ;;
      *) out="${out:+$out/}$comp" ;;
    esac
  done
  SP_TP=$out
}

# Looks at every word of HQ_W: 1 when one names a place outside the work tree
# (an absolute path not below the top level, the home directory) or asks for a
# watch mode. An argument that writes to files here sets SP_CMD_LOCAL.
sp_kind_words() {
  local w v top=${SP_TOP%/}
  for w in "${HQ_W[@]}"; do
    case "$w" in
      -u|--updateSnapshot|--update|--fix|--write|--outputFile*|--coverage*|--reporter-output*|--output*) SP_CMD_LOCAL=1 ;;
      --watch|--watchAll|--watch=true|--watchAll=true) return 1 ;;
      *'$HOME'*|*'${HOME'*) return 1 ;;
    esac
    v=$w
    case "$w" in
      -?/*|-?'~'*) v=${w:2} ;;
      *=/*|*='~'*) v=${w#*=} ;;
    esac
    case "$v" in
      '~'*) return 1 ;;
      /dev/null|"$top") ;;
      "$top"/*) case "$v/" in */../*) return 1 ;; esac ;;
      /*) return 1 ;;
    esac
  done
  return 0
}

# SP_PK: the kind of npm script $1, empty when it is not known.
sp_script_kind() {
  local more words x
  SP_PK=""
  case "$1" in
    *:*)
      more=$(printf '%s' "${1#*:}" | tr '[:upper:]' '[:lower:]')
      words=" ${more//[:._-]/ } "
      for x in android ios e2e watch eval release deploy dev serve publish; do
        case "$words" in *" $x "*) return 0 ;; esac
      done
      ;;
  esac
  case "${1%%:*}" in
    test|lint|typecheck|type-check|check|tsc) SP_PK=test ;;
    build) SP_PK=build ;;
  esac
}

# SP_PK: the kind of the tool at index $1 of HQ_W, run through npx or pnpm exec.
sp_tool_kind() {
  local i=$1
  SP_PK=""
  if _hq_watch_at "$i"; then return 0; fi
  case "${HQ_W[$i]:-}" in
    jest|eslint) SP_PK=test ;;
    vitest) [ "${HQ_W[$((i + 1))]:-}" != run ] || SP_PK=test ;;
    tsc)
      SP_PK=build
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        if [ "${HQ_W[$i]}" = --noEmit ] && [ "${HQ_W[$((i + 1))]:-}" != false ]; then SP_PK=test; fi
        i=$((i + 1))
      done
      ;;
  esac
}

# SP_PK: the kind of the `make` command in HQ_W; every target has to be known.
sp_make_kind() {
  local i t kind=test
  SP_PK=""
  _hq_make_targets
  [ "${#HQ_MT[@]}" -gt 0 ] || return 0
  for i in "${HQ_MT[@]}"; do
    t=${HQ_W[$i]}
    case "$t" in
      test|test-*|check|check-cheap|lint|lint-*|typecheck) ;;
      build|build-*) kind=build ;;
      run/*/*) case "${t##*/}" in test-*.sh) ;; *) return 0 ;; esac ;;
      *) return 0 ;;
    esac
  done
  SP_PK=$kind
}

# SP_PK: test when path $3 from directory $2 is a file of commit $1 with the
# name of a test or lint script.
sp_file_kind() {
  local p=$3 dir=$2 st
  SP_PK=""
  case "${p##*/}" in test-*.sh|*-test.sh|lint-*.sh) ;; *) return 0 ;; esac
  case "$p" in "${SP_TOP%/}"/*) p=${p#"${SP_TOP%/}"/}; dir="" ;; esac
  sp_tree_path "$dir" "$p" || return 0
  st=$(sp_git ls-tree --full-tree "$1" -- "$SP_TP" 2>/dev/null) || return 0
  case "$st" in 100644\ blob\ *|100755\ blob\ *) SP_PK=test ;; esac
}

# SP_PK: the kind of the Gradle command in HQ_W, judged against commit $1. A
# task that makes files sets SP_CMD_OUT.
sp_gradle_kind() {
  local i=1 t list debug=0 other=0 out=0
  SP_PK=""
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    case "${HQ_W[$i]}" in -t|--continuous) return 0 ;; esac
    i=$((i + 1))
  done
  i=1
  while :; do
    _hq_sub "$i" "-p --project-dir -b --build-file -c --settings-file -g --gradle-user-home -I --init-script -x --exclude-task -P --project-prop -D --system-prop -F --dependency-verification -M --write-verification-metadata --console --max-workers --warning-mode --priority --include-build --project-cache-dir --configuration-cache-problems --tests"
    [ -n "$HQ_SUB" ] || break
    i=$((HQ_SUBI + 1))
    t=${HQ_SUB##*:}
    case "$t" in
      assemble*Debug|bundle*Debug) debug=1 ;;
      test*|check) other=1 ;;
      lint*) other=1; case "$t" in lintFix*) SP_CMD_LOCAL=1 ;; esac ;;
      build|assemble|jar|bootJar)
        # In an Android project these make the release variant too.
        list=$(sp_git ls-tree -r --name-only --full-tree "$1" 2>/dev/null) || return 0
        case "/${list//$'\n'//}/" in */AndroidManifest.xml/*|*/AndroidManifest.xml\"/*) return 0 ;; esac
        other=1
        out=1
        ;;
      *) return 0 ;;
    esac
  done
  case "$debug$other" in
    10) SP_PK=gradle-debug; SP_CMD_OUT=1 ;;
    01) SP_PK=gradle; [ "$out" = 0 ] || SP_CMD_OUT=1 ;;
  esac
}

# SP_PK: the kind of the one command in HQ_W, run from directory $2 of commit $1.
sp_piece_kind() {
  local i opts="--prefix -C --dir --cwd --filter -F --workspace"
  SP_PK=""
  case "${HQ_W[0]}" in
    npm|pnpm|yarn)
      # `-w` takes a name in npm and none in pnpm.
      [ "${HQ_W[0]}" != npm ] || opts="$opts -w"
      _hq_sub 1 "$opts"
      case "$HQ_SUB" in
        test) SP_PK=test ;;
        run|run-script)
          _hq_sub $((HQ_SUBI + 1)) "$opts"
          sp_script_kind "$HQ_SUB"
          ;;
        exec)
          [ "${HQ_W[0]}" = pnpm ] || return 0
          _hq_sub $((HQ_SUBI + 1)) ""
          sp_tool_kind "$HQ_SUBI"
          ;;
      esac
      ;;
    npx)
      _hq_sub 1 "-p --package"
      for i in "${HQ_W[@]:1:HQ_SUBI-1}"; do
        case "$i" in -c|--call|--call=*) return 0 ;; esac
      done
      sp_tool_kind "$HQ_SUBI"
      ;;
    make) sp_make_kind ;;
    bash) if ! sp_shell_text; then sp_file_kind "$1" "$2" "${HQ_W[$SP_TEXT_AT]:-}"; fi ;;
    gradle|gradlew|*/gradlew) sp_gradle_kind "$1" ;;
    */*) sp_file_kind "$1" "$2" "${HQ_W[0]}" ;;
  esac
}

# The kind of argv "${@:2}" run from the top level, judged against commit $1.
# SP_CMD_KIND is test, build, gradle or gradle-debug, or empty for a command
# that is not known, whose exit status does not speak for all of it, or that
# reaches outside the work tree. SP_CMD_OUT is 1 when the command makes files
# worth bringing back, SP_CMD_LOCAL 1 when an argument writes to files here.
sp_cmd_kind() {
  local commit=$1 text=0 n=1 i=0 k w dir="" kinds=" " x
  local -a orig
  shift
  SP_CMD_KIND=""
  SP_CMD_LOCAL=0
  SP_CMD_OUT=0
  HQ_W=("$@")
  hq_strip
  [ "${#HQ_W[@]}" -gt 0 ] && [ "$HQ_NEG" = 0 ] || return 0
  case "${HQ_W[0]##*/}" in
    bash|sh|zsh|dash|ksh)
      if sp_shell_text; then
        text=1
        _hq_trim "$SP_TEXT"
        sp_text_plain "$HQ_TRIM" && hq_split "$HQ_TRIM" && [ "$HQ_OTHERSEP" = 0 ] || return 0
        n=$HQ_N
      fi
      ;;
  esac
  while [ "$i" -lt "$n" ]; do
    [ "$text" = 0 ] || _hq_load_words "$i"
    i=$((i + 1))
    if [ "$i" = 1 ] && [ "$n" -gt 1 ] && [ "${HQ_W[0]}" = cd ]; then
      [ "${#HQ_W[@]}" = 2 ] || return 0
      case "${HQ_W[1]}" in ''|/*|-*|'~'*) return 0 ;; esac
      sp_tree_path "" "${HQ_W[1]}" || return 0
      dir=$SP_TP
      continue
    fi
    orig=("${HQ_W[@]}")
    hq_strip
    [ "${#HQ_W[@]}" -gt 0 ] && [ "$HQ_NEG" = 0 ] || return 0
    if [ "$i" -lt "$n" ]; then
      # The shell runs nothing after `exec`.
      k=$((${#orig[@]} - ${#HQ_W[@]}))
      for w in ${orig[@]+"${orig[@]:0:k}"}; do [ "$w" != exec ] || return 0; done
    fi
    sp_kind_words || return 0
    sp_piece_kind "$commit" "$dir"
    [ -n "$SP_PK" ] || return 0
    [ "$SP_PK" != build ] || SP_CMD_OUT=1
    kinds="$kinds$SP_PK "
  done
  for x in gradle-debug gradle build test; do
    case "$kinds" in *" $x "*) SP_CMD_KIND=$x; return 0 ;; esac
  done
}

# --- the verdict -----------------------------------------------------------------------

# Classifies argv "$@" run from the current directory with SP_TOP as the top
# level. The commit judged is SP_AT when SP_FIXED is 1 (empty: none), else
# HEAD. Sets SP_CLASS, SP_REPO, SP_REASON, and for a linux verdict SP_BI,
# SP_KIND (commit|send), SP_COMMIT, SP_ENV_NAMES (variables to pass) and
# SP_DROP (front assignments a commit command may not pass).
sp_classify() {
  local nm w l c st rc cwd topr gtop
  SP_CLASS=stay; SP_REASON=-; SP_REPO=-; SP_BI=-1; SP_KIND=""; SP_COMMIT=""
  SP_CANDS=(); SP_LEAD_FRONT=(); SP_LEAD_OTHER=(); SP_ENV_NAMES=(); SP_DROP=()
  SP_SECRET_HELD=""; SP_HIDDEN=0; SP_ENVOPT=0; SP_MAC1=0; SP_DOUBLE=0
  if [ "$SP_CLS_OK" != 1 ]; then SP_REASON=설정오류; return 0; fi
  sp_repo_name
  local IFS=' '
  SP_FULL_RAW="$*"
  HQ_W=("$@")
  hq_strip
  SP_FULL="${HQ_W[*]}"
  unset IFS
  SP_CANDS=("$SP_FULL_RAW" "$SP_FULL")
  HQ_W=("$@")
  sp_scan_words "$SP_FULL_RAW" 0 0
  for nm in $(compgen -e); do
    if sp_is_double "$nm" && [ -n "${!nm}" ]; then SP_DOUBLE=1; fi
  done

  if [ "$SP_MAC1" = 1 ]; then SP_CLASS=macos; return 0; fi
  if [ "$SP_DOUBLE" = 1 ]; then SP_REASON=대역; return 0; fi
  if [ "$SP_REPO" = - ]; then SP_REASON=미등록; return 0; fi
  sp_conf_load
  case "$SP_CONF_STATE" in
    none) SP_REASON=미등록; return 0 ;;
    fileerr) SP_REASON=설정오류; return 0 ;;
  esac
  if ! sp_block_of "$SP_REPO"; then SP_REASON=미등록; return 0; fi
  if [ -n "${SP_B_ERR[$SP_BI]}" ]; then SP_REASON=설정오류; return 0; fi
  if [ "${SP_B_ENABLED[$SP_BI]}" = 0 ]; then SP_REASON=꺼짐; return 0; fi
  for c in ${SP_CANDS[@]+"${SP_CANDS[@]}"}; do
    if sp_match_list "${SP_B_MACOS[$SP_BI]}" "$c"; then SP_CLASS=macos; return 0; fi
  done
  for c in ${SP_CANDS[@]+"${SP_CANDS[@]}"}; do
    if sp_match_list "${SP_B_SECRET[$SP_BI]}" "$c"; then SP_REASON=비밀; return 0; fi
  done
  for c in ${SP_CANDS[@]+"${SP_CANDS[@]}"}; do
    if sp_match_list "${SP_B_LOCAL[$SP_BI]}" "$c"; then SP_REASON=로컬결과; return 0; fi
  done
  if sp_match_list "${SP_B_COMMIT[$SP_BI]}" "$SP_FULL"; then
    SP_KIND=commit
  elif sp_match_list "${SP_B_SEND[$SP_BI]}" "$SP_FULL"; then
    SP_KIND=send
  else
    SP_REASON=미등록
    return 0
  fi
  SP_REASON=미등록
  if [ "$SP_HIDDEN" = 1 ]; then
    sp_msg "맥에 남긴다 — 다 볼 수 없는 셸 문자열이거나 첫 단어가 실제로 도는 프로그램을 가린다"
    return 0
  fi
  if [ "$SP_ENVOPT" = 1 ]; then
    sp_msg "맥에 남긴다 — env 에 디렉터리를 옮기거나 알 수 없는 옵션이 있다"
    return 0
  fi
  cwd=$(pwd -P 2>/dev/null) || cwd=""
  topr=$(cd "$SP_TOP" 2>/dev/null && pwd -P) || topr=""
  gtop=$(sp_git rev-parse --show-toplevel 2>/dev/null) || gtop=""
  [ -z "$gtop" ] || gtop=$(cd "$gtop" 2>/dev/null && pwd -P) || gtop=""
  if [ -z "$topr" ] || [ "$cwd" != "$topr" ] || [ "$gtop" != "$topr" ]; then
    sp_msg "맥에 남긴다 — 작업 트리의 최상위가 아닌 자리에서 부른 명령이다"
    return 0
  fi
  for l in ${SP_LEAD_OTHER[@]+"${SP_LEAD_OTHER[@]}"}; do
    if ! sp_passable "${l%%=*}"; then
      sp_msg "맥에 남긴다 — 넘길 수 없는 앞 변수 ${l%%=*}"
      return 0
    fi
  done
  for l in ${SP_LEAD_FRONT[@]+"${SP_LEAD_FRONT[@]}"}; do
    if ! sp_passable "${l%%=*}"; then
      if [ "$SP_KIND" = commit ]; then
        SP_DROP+=("${l%%=*}")
      else
        sp_msg "맥에 남긴다 — 넘길 수 없는 앞 변수 ${l%%=*}"
        return 0
      fi
    fi
  done
  for nm in $(compgen -e); do
    if sp_passable "$nm"; then SP_ENV_NAMES+=("$nm"); fi
  done
  for nm in $SP_SECRET_HELD; do
    sp_msg "비밀처럼 보이는 이름이라 넘기지 않는다 — $nm"
  done
  for nm in ${SP_ENV_NAMES[@]+"${SP_ENV_NAMES[@]}"}; do
    case "${!nm}" in
      *$'\n'*)
        sp_msg "맥에 남긴다 — 넘길 변수 $nm 의 값에 줄바꿈이 있다"
        return 0
        ;;
    esac
  done
  if [ "${SP_FIXED:-0}" = 1 ]; then
    SP_COMMIT=$SP_AT
  else
    SP_COMMIT=$(sp_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) || SP_COMMIT=""
  fi
  if [ -z "$SP_COMMIT" ]; then
    SP_REASON=커밋안됨
    sp_msg "맥에 남긴다 — HEAD 커밋이 없다"
    return 0
  fi
  if ! st=$(sp_git ls-tree -r "$SP_COMMIT" 2>/dev/null); then
    sp_msg "맥에 남긴다 — 서브모듈 검사가 실패했다"
    return 0
  fi
  case "$st" in
    160000\ *|*$'\n'160000\ *)
      sp_msg "맥에 남긴다 — 커밋에 서브모듈이 있다"
      return 0
      ;;
  esac
  sp_git grep -q -E '(^|[[:space:]])filter=lfs([[:space:]]|$)' "$SP_COMMIT" -- ':(top,glob)**/.gitattributes' > /dev/null 2>&1
  rc=$?
  case "$rc" in
    1) ;;
    0) sp_msg "맥에 남긴다 — 커밋에 LFS 선언이 있다"; return 0 ;;
    *) sp_msg "맥에 남긴다 — LFS 검사가 실패했다"; return 0 ;;
  esac
  if [ "$SP_KIND" = send ]; then
    if ! st=$(sp_git status --porcelain --untracked-files=normal --ignore-submodules=none 2>/dev/null) || [ -n "$st" ]; then
      SP_REASON=커밋안됨
      sp_msg "맥에 남긴다 — 작업 트리가 깨끗하지 않거나 확인할 수 없다"
      return 0
    fi
  fi
  SP_CLASS=linux
  SP_REASON=-
  return 0
}

sp_cmd_class() {
  local top=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --top) [ "$#" -ge 2 ] || sp_usage; top=$2; shift 2 ;;
      --) shift; break ;;
      *) sp_usage ;;
    esac
  done
  case "$top" in /*) ;; *) sp_usage ;; esac
  [ "$#" -gt 0 ] || sp_usage
  SP_TOP=$top
  sp_classify "$@"
  printf '%s\t%s\t%s\n' "$SP_CLASS" "$SP_REPO" "$SP_REASON"
  exit 0
}

# --- ready ---------------------------------------------------------------------------

# Steps 1 to 4 of ready; SP_READY is the reason when it returns 1.
sp_ready_base() {
  local i on=0 off=0
  SP_READY=""
  if [ "$SP_CLS_OK" != 1 ] || ! command -v git > /dev/null 2>&1 || ! command -v perl > /dev/null 2>&1 || ! sp_have_sha; then
    SP_READY=도구없음
    return 1
  fi
  sp_conf_load
  if [ "$SP_CONF_STATE" != ok ]; then SP_READY=설정없음; return 1; fi
  if [ ! -f "$SP_DIR/spot-exec.sh" ]; then SP_READY=실행기없음; return 1; fi
  i=0
  while [ "$i" -lt "$SP_NB" ]; do
    if [ -z "${SP_B_ERR[$i]}" ]; then
      case "${SP_B_ENABLED[$i]}" in 1) on=1 ;; 0) off=1 ;; esac
    fi
    i=$((i + 1))
  done
  if [ "$on" = 0 ]; then
    if [ "$off" = 1 ]; then SP_READY=꺼짐; else SP_READY=설정없음; fi
    return 1
  fi
  return 0
}

sp_cmd_ready() {
  local out rc
  [ "$#" -eq 0 ] || sp_usage
  if ! sp_ready_base; then
    printf '%s\n' "$SP_READY"
    exit 1
  fi
  out=$(bash "$SP_DIR/spot-exec.sh" ready < /dev/null)
  rc=$?
  [ "$rc" != 0 ] || exit 0
  if [ "$rc" = 1 ] && [ -n "$out" ]; then
    case "$out" in
      *$'\n'*|*' '*) ;;
      *)
        case "$SP_NOT_RUN" in *" $out "*) printf '%s\n' "$out"; exit 1 ;; esac
        ;;
    esac
  fi
  sp_msg "실행기의 ready 답을 알 수 없다 — 종료 코드 $rc"
  printf '%s\n' 실행기없음
  exit 1
}

# --- run -----------------------------------------------------------------------------

# SP_ENC: $1 with %, space, tab, LF and CR written as %XX.
sp_enc() {
  local s=$1
  s=${s//[%]/%25}
  s=${s//[ ]/%20}
  s=${s//$'\t'/%09}
  s=${s//$'\n'/%0A}
  s=${s//$'\r'/%0D}
  SP_ENC=$s
}

# Writes the verdict file and ends. A signal received turns any result into
# 안돌았음 and 중단, keeping the executor's start time and cost when it left
# a readable verdict.
sp_finish() {
  local res=$1 code=$2 reason=$3 start=${4:--} cost=${5:--}
  trap '' TERM INT HUP
  if [ -n "$SP_SIG" ]; then
    res=안돌았음
    code=-
    reason=중단
    start=-
    cost=-
    if [ -z "$SP_EV_RES" ] && [ -n "${SP_RUN:-}" ]; then sp_read_exec_verdict || true; fi
    if [ -n "$SP_EV_RES" ]; then start=$SP_EV_START; cost=$SP_EV_COST; fi
  fi
  if ! sp_put "$SP_VERDICT" "v=1
결과=$res
종료코드=$code
사유=$reason
실행id=$SP_ID
시작=$start
비용=$cost
"; then
    sp_msg "결과 파일을 쓰지 못했다 — $SP_VERDICT"
    exit 75
  fi
  [ -z "$SP_SIGNUM" ] || exit $((128 + SP_SIGNUM))
  [ "$res" != 돌았음 ] || exit "$code"
  exit 75
}

sp_fail() { sp_finish 안돌았음 - "$1" "${2:--}" "${3:--}"; }

# Reads the executor's verdict into SP_EV_*; 1 when it is missing or does not
# hold exactly the seven lines in their forms, with this run's id.
sp_read_exec_verdict() {
  local f="$SP_RUN/exec-verdict" line key val n=0 seen=" " res="" code="" reason="" id="" start="" cost=""
  SP_EV_RES=""
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    if [ "$n" = 1 ]; then
      [ "$line" = v=1 ] || return 1
      continue
    fi
    case "$line" in *=*) ;; *) return 1 ;; esac
    key=${line%%=*}
    val=${line#*=}
    case "$seen" in *" $key "*) return 1 ;; esac
    seen="$seen$key "
    case "$key" in
      결과) res=$val ;;
      종료코드) code=$val ;;
      사유) reason=$val ;;
      실행id) id=$val ;;
      시작) start=$val ;;
      비용) cost=$val ;;
      *) return 1 ;;
    esac
  done < "$f"
  [ "$n" = 7 ] || return 1
  [ "$id" = "$SP_ID" ] || return 1
  [[ "$start" =~ ^([0-9]+|-)$ ]] || return 1
  [[ "$cost" =~ ^([0-9]+(\.[0-9]+)?|-)$ ]] || return 1
  case "$res" in
    돌았음)
      [[ "$code" =~ ^[0-9]+$ ]] && [ "${#code}" -le 3 ] && [ "$((10#$code))" -le 255 ] || return 1
      [ "$reason" = - ] || return 1
      code=$((10#$code))
      ;;
    안돌았음)
      [ "$code" = - ] || return 1
      case "$SP_NOT_RUN" in *" $reason "*) ;; *) return 1 ;; esac
      [ -n "$reason" ] || return 1
      ;;
    *) return 1 ;;
  esac
  SP_EV_RES=$res
  SP_EV_CODE=$code
  SP_EV_REASON=$reason
  SP_EV_START=$start
  SP_EV_COST=$cost
  return 0
}

# SP_REQ_COLLECT: the request lines that ask for the files command "$@" makes,
# empty when the block has no `collect` or there is nothing to bring back.
sp_collect_lines() {
  local l=${SP_B_COLLECT[$SP_BI]}
  SP_REQ_COLLECT=""
  [ -n "$l" ] || return 0
  sp_cmd_kind "$SP_COMMIT" "$@"
  if [ -z "$SP_CMD_KIND" ]; then
    sp_msg "알아보지 못한 명령이라 결과를 회수하지 않는다"
    return 0
  fi
  [ "$SP_CMD_OUT" = 1 ] || return 0
  SP_REQ_COLLECT="collect_kind=$SP_CMD_KIND"$'\n'
  while [ -n "$l" ]; do
    SP_REQ_COLLECT="${SP_REQ_COLLECT}collect=${l%%$'\n'*}"$'\n'
    l=${l#*$'\n'}
  done
}

# Writes the request file; its end line is left to the request command when
# one is called ($1 is 1). 1 when a value cannot be found.
sp_write_request() {
  local withend=$1 tree base bb created body a nm l skip i
  shift
  sp_collect_lines "$@"
  tree=$(sp_git rev-parse --verify -q "$SP_COMMIT^{tree}" 2>/dev/null) || return 1
  base=없음
  bb=없음
  if [ -n "${SP_B_BASE[$SP_BI]}" ]; then
    bb=${SP_B_BASE[$SP_BI]}
    base=$(sp_git rev-parse --verify -q "refs/remotes/origin/$bb^{commit}" 2>/dev/null) || {
      sp_msg "베이스 refs/remotes/origin/$bb 를 찾을 수 없다"
      return 1
    }
  fi
  created=$(date +%s)
  SP_REQ_FIXED="v=1
id=$SP_ID
repo=$SP_REPO
created=$created
commit=$SP_COMMIT
tree=$tree
image=${SP_B_IMAGE[$SP_BI]}
"
  body="v=1
id=$SP_ID
repo=$SP_REPO
created=$created
commit=$SP_COMMIT
tree=$tree
base=$base
base_branch=$bb
image=${SP_B_IMAGE[$SP_BI]}
prepare=${SP_B_PREPARE[$SP_BI]:-없음}
budget_secs=없음
undecided_exit=없음
mac_share=없음
"
  l=${SP_B_ARTIFACT[$SP_BI]}
  while [ -n "$l" ]; do
    body="${body}artifact=${l%%$'\n'*}"$'\n'
    l=${l#*$'\n'}
  done
  body="$body$SP_REQ_COLLECT"
  for nm in ${SP_ENV_NAMES[@]+"${SP_ENV_NAMES[@]}"}; do
    body="${body}env=$nm=${!nm}"$'\n'
  done
  SP_REQ_ARGS=""
  i=0
  skip=1
  for a in "$@"; do
    if [ "$skip" = 1 ] && [ "$SP_KIND" = commit ]; then
      case "$a" in
        [A-Za-z_]*=*)
          case " ${SP_DROP[*]-} " in
            *" ${a%%=*} "*)
              sp_msg "요청의 인자에서 뺀다 — 앞 변수 ${a%%=*}"
              continue
              ;;
          esac
          ;;
        *) skip=0 ;;
      esac
    else
      skip=0
    fi
    sp_enc "$a"
    SP_REQ_ARGS="${SP_REQ_ARGS}arg=$SP_ENC"$'\n'
    i=$((i + 1))
  done
  body="$body$SP_REQ_ARGS"
  [ "$withend" = 0 ] || body="${body}end=v1"$'\n'
  sp_put "$SP_RUN/request/request" "$body"
}

# Checks the request file before it is sent; 1 with a reason line when it is
# not one this front end would send.
sp_check_request() {
  local f="$SP_RUN/request/request" line key val n=0 last="" seen=" " fixed="" args="" collect="" base="" bb="" re
  [ -f "$f" ] && [ ! -L "$f" ] || { sp_msg "요청 파일이 없다"; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    last=$line
    if [ "$n" = 1 ] && [ "$line" != v=1 ]; then sp_msg "요청의 첫 줄이 v=1 이 아니다"; return 1; fi
    case "$line" in *=*) ;; *) sp_msg "요청의 ${n}줄에 = 이 없다"; return 1 ;; esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      v|id|repo|created|commit|tree|base|base_branch|image|prepare|budget_secs|undecided_exit|mac_share|end)
        case "$seen" in *" $key "*) sp_msg "요청의 키 $key 가 두 번 나온다"; return 1 ;; esac
        seen="$seen$key "
        ;;
    esac
    case "$key" in
      v|id|repo|created|commit|tree|image) fixed="$fixed$line"$'\n' ;;
      base) base=$val; [[ "$val" =~ $SP_RE_HEX40 ]] || [ "$val" = 없음 ] || { sp_msg "요청의 base 형식이 틀렸다"; return 1; } ;;
      base_branch)
        bb=$val
        re='^[A-Za-z0-9._/-]+$'
        [[ "$val" =~ $re ]] || [ "$val" = 없음 ] || { sp_msg "요청의 base_branch 형식이 틀렸다"; return 1; }
        ;;
      prepare) [ -n "$val" ] || { sp_msg "요청의 prepare 가 비었다"; return 1; } ;;
      budget_secs) [[ "$val" =~ ^[1-9][0-9]{0,6}$ ]] || [ "$val" = 없음 ] || { sp_msg "요청의 budget_secs 형식이 틀렸다"; return 1; } ;;
      undecided_exit)
        if [ "$val" != 없음 ]; then
          re='^([0-9]{1,3})(,[0-9]{1,3})*$'
          [[ "$val" =~ $re ]] || { sp_msg "요청의 undecided_exit 형식이 틀렸다"; return 1; }
          for re in ${val//,/ }; do
            [ "$((10#$re))" -le 255 ] || { sp_msg "요청의 undecided_exit 형식이 틀렸다"; return 1; }
          done
        fi
        ;;
      mac_share) case "$val" in 있음|없음) ;; *) sp_msg "요청의 mac_share 형식이 틀렸다"; return 1 ;; esac ;;
      artifact) sp_artifact_ok "$val" || { sp_msg "요청의 artifact 형식이 틀렸다"; return 1; } ;;
      env)
        re='^[A-Za-z_][A-Za-z0-9_]*='
        [[ "$val" =~ $re ]] || { sp_msg "요청의 env 형식이 틀렸다"; return 1; }
        ;;
      arg) args="$args$line"$'\n' ;;
      collect_kind|collect) collect="$collect$line"$'\n' ;;
      hook.*)
        re='^hook\.[A-Za-z0-9_.-]+$'
        [[ "$key" =~ $re ]] || { sp_msg "요청의 키 $key 형식이 틀렸다"; return 1; }
        ;;
      end) [ "$val" = v1 ] || { sp_msg "요청의 end 가 v1 이 아니다"; return 1; } ;;
      *) sp_msg "요청에 모르는 키 $key 가 있다"; return 1 ;;
    esac
  done < "$f"
  if [ "$last" != end=v1 ]; then sp_msg "요청의 마지막 줄이 end=v1 이 아니다"; return 1; fi
  for key in v id repo created commit tree base base_branch image prepare budget_secs undecided_exit mac_share end; do
    case "$seen" in *" $key "*) ;; *) sp_msg "요청에 키 $key 가 없다"; return 1 ;; esac
  done
  if { [ "$base" = 없음 ] && [ "$bb" != 없음 ]; } || { [ "$base" != 없음 ] && [ "$bb" = 없음 ]; }; then
    sp_msg "요청의 base 와 base_branch 가 짝이 맞지 않는다"
    return 1
  fi
  if [ "$fixed" != "$SP_REQ_FIXED" ] || [ "$args" != "$SP_REQ_ARGS" ] || [ "$collect" != "$SP_REQ_COLLECT" ]; then
    sp_msg "요청 명령이 앞단이 정한 값(v, id, repo, created, commit, tree, image, collect_kind, collect, arg)을 바꿨다"
    return 1
  fi
  return 0
}

# The value of single key $1 in the request file.
sp_req_value() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$1="*) printf '%s' "${line#*=}"; return 0 ;; esac
  done < "$SP_RUN/request/request"
  return 1
}

# 0 when path $2 under directory $1 is a regular file reached through no
# symbolic link.
sp_plain_under() {
  local p=$1 rest=$2 comp
  [ -d "$p" ] && [ ! -L "$p" ] || return 1
  while [ -n "$rest" ]; do
    comp=${rest%%/*}
    if [ "$comp" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    [ -n "$comp" ] || continue
    p="$p/$comp"
    [ ! -L "$p" ] || return 1
  done
  [ -f "$p" ]
}

# Checks the executor's result against the request. SP_CHECK is the reason
# when it returns 1 (결과없음, 결과거부 or 미완); SP_R_EXIT and SP_R_STARTED
# hold the remote exit status and start time, SP_R_COLLECT the value of the
# `collect` line, empty when no files were asked for or the command failed.
sp_check_result() {
  local d="$SP_RUN/result" f="$SP_RUN/result/result" line key val n=0 last="" seen=" " re
  local id="" rsha="" commit="" tree="" image="" exit="" osha="" started="" ended="" machine=""
  local arts="" reqarts="" p s want ue collect=""
  SP_CHECK=결과거부
  SP_R_COLLECT=""
  if [ ! -f "$f" ] || [ -L "$f" ]; then SP_CHECK=결과없음; return 1; fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    last=$line
    if [ "$n" = 1 ] && [ "$line" != v=1 ]; then sp_msg "결과의 첫 줄이 v=1 이 아니다"; return 1; fi
    case "$line" in *=*) ;; *) sp_msg "결과의 ${n}줄에 = 이 없다"; return 1 ;; esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      v|id|request_sha256|commit|tree|image|machine|started|ended|exit|output_sha256|collect|end)
        case "$seen" in *" $key "*) sp_msg "결과의 키 $key 가 두 번 나온다"; return 1 ;; esac
        seen="$seen$key "
        ;;
    esac
    case "$key" in
      v) ;;
      id) id=$val; [[ "$val" =~ $SP_RE_HEX32 ]] || { sp_msg "결과의 id 형식이 틀렸다"; return 1; } ;;
      request_sha256) rsha=$val; [[ "$val" =~ $SP_RE_HEX64 ]] || { sp_msg "결과의 request_sha256 형식이 틀렸다"; return 1; } ;;
      commit) commit=$val; [[ "$val" =~ $SP_RE_HEX40 ]] || { sp_msg "결과의 commit 형식이 틀렸다"; return 1; } ;;
      tree) tree=$val; [[ "$val" =~ $SP_RE_HEX40 ]] || { sp_msg "결과의 tree 형식이 틀렸다"; return 1; } ;;
      image)
        image=$val
        re='^[^ ]+ [^ ].*$'
        [[ "$val" =~ $re ]] || { sp_msg "결과의 image 형식이 틀렸다"; return 1; }
        ;;
      machine) machine=$val; [ -n "$val" ] || { sp_msg "결과의 machine 이 비었다"; return 1; } ;;
      tools)
        re='^[^=]+=.+$'
        [[ "$val" =~ $re ]] || { sp_msg "결과의 tools 형식이 틀렸다"; return 1; }
        ;;
      started) started=$val; [[ "$val" =~ ^[0-9]+$ ]] || { sp_msg "결과의 started 형식이 틀렸다"; return 1; } ;;
      ended) ended=$val; [[ "$val" =~ ^[0-9]+$ ]] || { sp_msg "결과의 ended 형식이 틀렸다"; return 1; } ;;
      exit)
        exit=$val
        { [[ "$val" =~ ^[0-9]{1,3}$ ]] && [ "$((10#$val))" -le 255 ]; } || { sp_msg "결과의 exit 형식이 틀렸다"; return 1; }
        exit=$((10#$val))
        ;;
      output_sha256) osha=$val; [[ "$val" =~ $SP_RE_HEX64 ]] || { sp_msg "결과의 output_sha256 형식이 틀렸다"; return 1; } ;;
      artifact)
        re='^[^ ]+ [0-9a-f]{64}$'
        [[ "$val" =~ $re ]] || { sp_msg "결과의 artifact 형식이 틀렸다"; return 1; }
        arts="$arts$val"$'\n'
        ;;
      collect)
        collect=$val
        re='^(ok [0-9a-f]{64} [0-9]{1,12} [0-9]{1,9}|fail .*[^ ].*)$'
        { [[ "$val" =~ $re ]] && [[ "$val" != *[[:cntrl:]]* ]]; } || { sp_msg "결과의 collect 형식이 틀렸다"; return 1; }
        ;;
      end) [ "$val" = v1 ] || { sp_msg "결과의 end 가 v1 이 아니다"; return 1; } ;;
      *) sp_msg "결과에 모르는 키 $key 가 있다"; return 1 ;;
    esac
  done < "$f"
  if [ "$last" != end=v1 ]; then sp_msg "결과의 마지막 줄이 end=v1 이 아니다"; return 1; fi
  for key in v id request_sha256 commit tree image machine started ended exit output_sha256 end; do
    case "$seen" in *" $key "*) ;; *) sp_msg "결과에 키 $key 가 없다"; return 1 ;; esac
  done
  if [ "$(sp_sha "$SP_RUN/request/request")" != "$SP_REQ_SHA" ]; then
    sp_msg "보낸 뒤 요청 파일이 바뀌었다"
    return 1
  fi
  [ "$id" = "$SP_ID" ] || { sp_msg "결과의 id 가 요청과 다르다"; return 1; }
  [ "$rsha" = "$SP_REQ_SHA" ] || { sp_msg "결과의 request_sha256 이 요청과 다르다"; return 1; }
  [ "$commit" = "$(sp_req_value commit)" ] || { sp_msg "결과의 commit 이 요청과 다르다"; return 1; }
  [ "$tree" = "$(sp_req_value tree)" ] || { sp_msg "결과의 tree 가 요청과 다르다"; return 1; }
  [ "${image%% *}" = "$(sp_req_value image)" ] || { sp_msg "결과의 이미지 이름이 요청과 다르다"; return 1; }
  [ "$SP_EV_CODE" = "$exit" ] || { sp_msg "실행기의 종료코드가 결과의 exit 와 다르다"; return 1; }
  if [ ! -f "$d/output" ] || [ -L "$d/output" ] || [ "$(sp_sha "$d/output")" != "$osha" ]; then
    sp_msg "결과의 output 이 일반 파일이 아니거나 sha256 이 다르다"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in artifact=*) reqarts="$reqarts${line#artifact=}"$'\n' ;; esac
  done < "$SP_RUN/request/request"
  while [ -n "$arts" ]; do
    line=${arts%%$'\n'*}
    arts=${arts#*$'\n'}
    p=${line% *}
    s=${line##* }
    case "$reqarts" in
      "$p"$'\n'*|*$'\n'"$p"$'\n'*) ;;
      *) sp_msg "요청하지 않은 파일이 결과에 있다 — $p"; return 1 ;;
    esac
    if ! sp_plain_under "$d/artifact" "$p" || [ "$(sp_sha "$d/artifact/$p")" != "$s" ]; then
      sp_msg "가져온 파일이 일반 파일이 아니거나 sha256 이 다르다 — $p"
      return 1
    fi
    want=$want$p$'\n'
  done
  while [ -n "$reqarts" ]; do
    p=${reqarts%%$'\n'*}
    reqarts=${reqarts#*$'\n'}
    case "$want" in
      "$p"$'\n'*|*$'\n'"$p"$'\n'*) ;;
      *) sp_msg "요청한 파일이 결과 기록에 없다 — $p" ;;
    esac
  done
  if [ -n "$SP_REQ_COLLECT" ] && [ "$exit" = 0 ]; then
    if [ -z "$collect" ]; then sp_msg "결과에 키 collect 가 없다"; return 1; fi
    case "$collect" in
      ok\ *)
        p="$d/collect.tar.gz"
        read -r _ s n _ <<< "$collect"
        if [ ! -f "$p" ] || [ -L "$p" ] || [ "$(($(wc -c < "$p")))" != "$((10#$n))" ] || [ "$(sp_sha "$p")" != "$s" ]; then
          sp_msg "가져온 collect.tar.gz 가 일반 파일이 아니거나 크기나 sha256 이 다르다"
          return 1
        fi
        ;;
    esac
  elif [ -n "$collect" ]; then
    sp_msg "요청하지 않은 collect 가 결과에 있다"
    return 1
  fi
  SP_R_COLLECT=$collect
  SP_R_EXIT=$exit
  SP_R_STARTED=$started
  ue=$(sp_req_value undecided_exit) || ue=없음
  case ",$ue," in
    *",$exit,"*) SP_CHECK=미완; return 1 ;;
  esac
  # A leading zero in the list names the same code.
  if [ "$ue" != 없음 ]; then
    for p in ${ue//,/ }; do
      if [ "$((10#$p))" = "$exit" ]; then SP_CHECK=미완; return 1; fi
    done
  fi
  return 0
}

# Places the files below directory $ARGV[0], $ARGV[1] of them, at the same paths
# below $ARGV[2]. $ARGV[3] is a file holding the paths the commit tracks, each
# ended by NUL, and $ARGV[4] the umask for what is made. Names are compared the
# way a Mac's file system does, without regard to case or to how an accent is
# composed. Every file is copied beside its destination first and all are then
# renamed, so a copy that fails leaves the work tree as it was. Exit status: 0
# when all files are in place, 2 when they do not fit this work tree, 3 when the
# directory is not what was announced or writing failed.
SP_PLACE_PERL='
use strict;
use warnings;
use Encode ();
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use Unicode::Normalize ();
my ($src, $count, $top, $list, $mask) = @ARGV;
my (@files, @made, @tmp, $stop);
$SIG{$_} = sub { $stop = 1 } for qw(TERM INT HUP);
sub say_err { print STDERR "spot: ", @_, "\n" }
sub undo {
  unlink grep { defined } @tmp;
  rmdir for reverse @made;
}
sub refuse { say_err(@_); undo(); exit 3 }
sub misfit { say_err("결과를 회수하지 못했다 — ", @_); exit 2 }
sub folded {
  my $s = Encode::decode("UTF-8", $_[0]);
  return Unicode::Normalize::NFC(lc Unicode::Normalize::NFD($s));
}
my @dirs = ("");
while (@dirs) {
  my $d = shift @dirs;
  opendir my $h, "$src/$d" or refuse("푼 결과를 읽지 못했다 — $!");
  for my $n (sort readdir $h) {
    next if $n eq "." || $n eq "..";
    my $p = $d eq "" ? $n : "$d/$n";
    refuse("결과 파일의 이름을 쓸 수 없다") if $n =~ /[\x00-\x1f\x7f]/ || lc $n eq ".git";
    lstat "$src/$p" or refuse("푼 결과를 읽지 못했다 — $!");
    if (-l _) { refuse("결과에 일반 파일이 아닌 것이 있다 — $p") }
    elsif (-d _) { push @dirs, $p }
    elsif (-f _) { push @files, $p }
    else { refuse("결과에 일반 파일이 아닌 것이 있다 — $p") }
  }
}
refuse("푼 결과의 파일 수가 기록과 다르다") if @files != $count;
my %tracked;
open my $l, "<:raw", $list or refuse("커밋의 파일 목록을 읽지 못했다 — $!");
{ local $/ = "\0"; while (<$l>) { chomp; $tracked{folded($_)} = 1 } }
my (%seen, @new);
for my $p (@files) {
  my @part = split m{/}, $p;
  pop @part;
  my $d = "";
  for my $c (@part) {
    $d = $d eq "" ? $c : "$d/$c";
    next if $seen{$d}++;
    misfit("커밋이 추적하는 파일의 자리다 — $d") if $tracked{folded($d)};
    if (lstat "$top/$d") {
      misfit("상위 경로에 심볼릭 링크가 있다 — $d") if -l _;
      misfit("상위 경로가 디렉터리가 아니다 — $d") unless -d _;
    } else { push @new, $d }
  }
  misfit("커밋이 추적하는 파일이다 — $p") if $tracked{folded($p)};
  misfit("놓을 자리에 일반 파일이 아닌 것이 있다 — $p") if lstat "$top/$p" and !-f _;
}
umask oct $mask;
for my $d (@new) {
  mkdir "$top/$d" or refuse("디렉터리를 만들지 못했다 — $d: $!");
  push @made, "$top/$d";
}
for my $i (0 .. $#files) {
  my $p = $files[$i];
  refuse("신호를 받아 놓지 않는다") if $stop;
  (my $t = "$top/$p") =~ s{[^/]*$}{.spot-collect.$$.$i};
  open my $in, "<:raw", "$src/$p" or refuse("푼 결과를 읽지 못했다 — $p: $!");
  my $mode = -x $in ? 0777 : 0666;
  sysopen my $to, $t, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, $mode or refuse("복사하지 못했다 — $p: $!");
  $tmp[$i] = $t;
  binmode $to;
  while (1) {
    my $n = sysread $in, my $buf, 1 << 20;
    next if !defined $n && $!{EINTR};
    refuse("푼 결과를 읽지 못했다 — $p: $!") unless defined $n;
    last unless $n;
    print $to $buf or refuse("복사하지 못했다 — $p: $!");
  }
  close $to or refuse("복사하지 못했다 — $p: $!");
}
refuse("신호를 받아 놓지 않는다") if $stop;
for my $i (0 .. $#files) {
  if (!rename $tmp[$i], "$top/$files[$i]") {
    say_err("이름을 바꾸지 못했다. $i개는 이미 놓였다 — $files[$i]: $!");
    unlink @tmp[$i .. $#tmp];
    exit 3;
  }
}
my (%head, @head);
for (@files) { my ($h) = split m{/}; push @head, $h unless $head{$h}++ }
my $more = @head > 10 ? " 외 " . (@head - 10) . "개" : "";
say_err("회수한 파일 ", scalar(@files), "개를 놓았다", @head ? " — " . join(", ", grep { defined } @head[0 .. ($#head > 9 ? 9 : $#head)]) . $more : "");
'

# Brings the collected files into the work tree. 0 when they are in place, 2
# when there is nothing that can be placed there, 1 when the result is not to be
# trusted or could not be written.
sp_collect_place() {
  local tar="$SP_RUN/result/collect.tar.gz" dir="$SP_RUN/collect" commit n
  case "$SP_R_COLLECT" in
    fail\ *) sp_msg "결과를 회수하지 못했다 — ${SP_R_COLLECT#fail }"; return 2 ;;
  esac
  n=$((10#${SP_R_COLLECT##* }))
  commit=$(sp_req_value commit) || return 1
  if [ "$(sp_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null)" != "$commit" ]; then
    sp_msg "보낸 뒤 HEAD 가 바뀌어 결과를 놓지 않는다"
    return 1
  fi
  mkdir "$dir" "$dir/files" 2>/dev/null || { sp_msg "결과를 풀 디렉터리를 만들지 못했다"; return 1; }
  if ! tar -tvzf "$tar" > "$dir/types" 2>/dev/null || ! tar -tzf "$tar" > "$dir/names" 2>/dev/null; then
    sp_msg "collect.tar.gz 를 읽지 못했다"
    return 1
  fi
  if ! LC_ALL=C awk '!/^-/ { bad = 1 } END { exit bad }' "$dir/types"; then
    sp_msg "collect.tar.gz 에 일반 파일이 아닌 항목이 있다"
    return 1
  fi
  if ! LC_ALL=C awk -v n="$n" '
    /^\// || /\/$/ || /[\001-\037\177]/ { bad = 1 }
    { k = split(tolower($0), c, "/"); for (i = 1; i <= k; i++) if (c[i] == ".." || c[i] == ".git") bad = 1 }
    END { exit bad || NR != n }' "$dir/names"; then
    sp_msg "collect.tar.gz 에 쓸 수 없는 경로가 있거나 항목 수가 기록과 다르다"
    return 1
  fi
  sp_child "$dir/files" err tar -xzf "$tar" || return 1
  if [ "$SP_RC" != 0 ]; then sp_msg "collect.tar.gz 를 풀지 못했다"; return 1; fi
  if ! sp_git ls-tree -r -z --name-only --full-tree "$commit" > "$dir/tracked" 2>/dev/null; then
    sp_msg "커밋의 파일 목록을 읽지 못했다"
    return 1
  fi
  sp_child "$SP_TOP" err perl -e "$SP_PLACE_PERL" -- "$dir/files" "$n" "$SP_TOP" "$dir/tracked" "$SP_UMASK" || return 1
  case "$SP_RC" in 0) return 0 ;; 2) return 2 ;; esac
  return 1
}

sp_cmd_run() {
  local top="" id="" verdict="" vdir base req imp mac c2 code place
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --top) [ "$#" -ge 2 ] || sp_usage; top=$2; shift 2 ;;
      --id) [ "$#" -ge 2 ] || sp_usage; id=$2; shift 2 ;;
      --verdict) [ "$#" -ge 2 ] || sp_usage; verdict=$2; shift 2 ;;
      --) shift; break ;;
      *) sp_usage ;;
    esac
  done
  case "$top" in /*) ;; *) sp_usage ;; esac
  [[ "$id" =~ $SP_RE_HEX32 ]] || sp_usage
  case "$verdict" in ''|*/) sp_usage ;; esac
  case "$verdict" in */*) vdir=${verdict%/*}; vdir=${vdir:-/} ;; *) vdir=. ;; esac
  [ -d "$vdir" ] || sp_usage
  [ "$#" -gt 0 ] || sp_usage
  vdir=$(cd "$vdir" && pwd -P) || sp_usage
  SP_VERDICT="${vdir%/}/${verdict##*/}"
  SP_TOP=$top
  SP_ID=$id
  SP_SIG=""
  SP_SIGNUM=""
  SP_CHILD=""
  SP_EV_RES=""
  SP_RUN=""
  trap 'sp_forward TERM 15' TERM
  trap 'sp_forward INT 2' INT
  trap 'sp_forward TERM 1' HUP
  rm -f "$SP_VERDICT"

  base="$SP_STATE/run"
  mkdir -p "$base" 2>/dev/null || sp_fail 요청거부
  find "$base" -mindepth 1 -maxdepth 1 -type d -mmin +43200 -exec rm -rf {} + 2>/dev/null
  if ! mkdir "$base/$id" 2>/dev/null; then
    sp_msg "실행 id $id 의 디렉터리가 이미 있다"
    sp_fail 요청거부
  fi
  SP_RUN="$base/$id"
  mkdir "$SP_RUN/request" "$SP_RUN/result" 2>/dev/null || sp_fail 요청거부

  sp_ready_base || sp_fail "$SP_READY"
  SP_AT=$(sp_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) || SP_AT=""
  SP_FIXED=1
  sp_classify "$@"
  if [ "$SP_CLASS" != linux ]; then
    if [ "$SP_REASON" = 꺼짐 ]; then sp_fail 꺼짐; fi
    sp_msg "보낼 수 없는 명령이다 — $SP_CLASS $SP_REASON"
    sp_fail 요청거부
  fi
  if [ "$SP_KIND" = send ]; then
    c2=$(sp_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) || c2=""
    if [ "$c2" != "$SP_COMMIT" ]; then
      sp_msg "판정 뒤 HEAD 가 바뀌었다"
      sp_fail 요청거부
    fi
  fi
  req=""
  imp=""
  if [ "$SP_KIND" = commit ]; then
    req=${SP_B_REQUEST[$SP_BI]}
    imp=${SP_B_IMPORT[$SP_BI]}
  fi
  if [ -n "$req" ]; then
    sp_write_request 0 "$@" || sp_fail 요청거부
    sp_child "$SP_TOP" err env "CC_SPOT_REQUEST=$SP_RUN/request" bash -c "$req" spot-request "$@" || sp_fail 중단
    [ -z "$SP_SIG" ] || sp_fail 중단
    case "$SP_RC" in
      0) ;;
      3) sp_fail 보낼것없음 ;;
      *) sp_msg "request 명령이 $SP_RC 로 끝났다"; sp_fail 요청거부 ;;
    esac
  else
    sp_write_request 1 "$@" || sp_fail 요청거부
  fi
  sp_check_request || sp_fail 요청거부
  SP_REQ_SHA=$(sp_sha "$SP_RUN/request/request") || sp_fail 요청거부

  sp_child "$SP_TOP" out bash "$SP_DIR/spot-exec.sh" run --request "$SP_RUN/request" --result "$SP_RUN/result" --verdict "$SP_RUN/exec-verdict" || sp_fail 중단
  [ -z "$SP_SIG" ] || sp_fail 중단
  sp_read_exec_verdict || sp_fail 결과없음
  if [ "$SP_EV_RES" = 안돌았음 ]; then
    sp_fail "$SP_EV_REASON" "$SP_EV_START" "$SP_EV_COST"
  fi
  if ! sp_check_result; then
    sp_fail "$SP_CHECK" "$SP_EV_START" "$SP_EV_COST"
  fi
  code=$SP_R_EXIT
  if [ -n "$SP_R_COLLECT" ]; then
    sp_collect_place
    place=$?
    rm -rf "$SP_RUN/collect"
    [ -z "$SP_SIG" ] || sp_fail 중단
    case "$place" in
      0) rm -f "$SP_RUN/result/collect.tar.gz" ;;
      2)
        if [ -f "$SP_RUN/result/collect.tar.gz" ]; then sp_msg "받은 파일은 $SP_RUN/result/collect.tar.gz 에 있다"; fi
        sp_finish 돌았음 1 - "$SP_R_STARTED" "$SP_EV_COST"
        ;;
      *) sp_fail 결과거부 "$SP_EV_START" "$SP_EV_COST" ;;
    esac
  fi
  if [ -n "$imp" ]; then
    mac=$(sp_req_value mac_share) || mac=없음
    if [ "$mac" = 있음 ]; then
      sp_child "$SP_TOP" err env "CC_SPOT_REQUEST=$SP_RUN/request" "CC_SPOT_RESULT=$SP_RUN/result" "CC_HOSTQ_PART_OF=$SP_ID" \
        bash "$SP_DIR/hostq.sh" run -- bash -c "$imp" || sp_fail 중단
    else
      sp_child "$SP_TOP" err env "CC_SPOT_REQUEST=$SP_RUN/request" "CC_SPOT_RESULT=$SP_RUN/result" \
        bash -c "$imp" || sp_fail 중단
    fi
    [ -z "$SP_SIG" ] || sp_fail 중단
    case "$SP_RC" in
      0) ;;
      1) [ "$code" != 0 ] || code=1 ;;
      *)
        sp_msg "import 명령이 $SP_RC 로 끝났다"
        sp_fail 결과거부 "$SP_EV_START" "$SP_EV_COST"
        ;;
    esac
  fi
  sp_finish 돌았음 "$code" - "$SP_R_STARTED" "$SP_EV_COST"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    class) shift; sp_cmd_class "$@" ;;
    ready) shift; sp_cmd_ready "$@" ;;
    run) shift; sp_cmd_run "$@" ;;
    *) sp_usage ;;
  esac
fi
