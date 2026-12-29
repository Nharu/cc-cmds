#!/usr/bin/env bash
# merge-fresh.sh — is the head a merge would land still fresh against the base,
# and whose turn is it to merge into a repository on this host.
#
# TWO PIECES, ONE FILE. The verdict (`merge_fresh_verdict`) answers whether the
# checks that ran on a head checked the tree the merge would produce: they did
# when the base tip is an ancestor of the head, or when every base commit the
# head lacks changed release metadata alone. The merge turn (`merge_turn_*`)
# lets one (run, segment) at a time rejoin, check and merge into a repository,
# so runs on this host stop making each other's checks stale. The verdict is
# what keeps a stale head out; the turn only saves rework, so its reclaim rules
# lean toward never holding a later run up.
#
# GIT HISTORY ONLY. The verdict reads commits and the paths they changed. It
# reads no workflow result, no ledger and no GitHub base value, so a run with
# no check record and a repository whose workflows nobody touched read the same.
#
# SOURCED BY `run.sh` right after `liveness.sh`, and so by the gate, which
# sources `run.sh`. It may be sourced more than once in one shell, so nothing
# here is `readonly`: a second source would abort on a readonly name. The
# defaults below keep a value a caller already set.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `BASHPID`.

# How long a run with no evidence of life keeps its entry, how long one turn
# lasts, how long the front of the line may leave an empty turn untaken, how
# long a critical-section lock without its owner line is honoured, and how long
# a caller waits for the critical section.
: "${MERGE_TURN_DEAD_GRACE_SECONDS:=600}"
: "${MERGE_TURN_HOLD_MAX_SECONDS:=7200}"
: "${MERGE_TURN_FRONT_IDLE_SECONDS:=600}"
: "${MERGE_TURN_LOCK_ORPHAN_SECONDS:=600}"
: "${MERGE_TURN_LOCK_WAIT_SECONDS:=10}"

# The first line of `holder` and of every entry in line.
MERGE_TURN_FORMAT='cc-merge-turn v1'

# ---------------------------------------------------------------------------
# The verdict
# ---------------------------------------------------------------------------

merge_fresh_release_paths() {
  # merge_fresh_release_paths <slug> — the repository's release metadata paths,
  # one per line; an entry ending in `/` is a directory prefix. Only
  # `Nharu/cc-cmds` has a list: there is no observation of which paths another
  # repository's release commits change, and a wrong list lets a stale merge
  # through where a missing list costs one rejoin. A repository with no list
  # takes the ancestor verdict alone.
  local s
  s=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  case "$s" in
    nharu/cc-cmds)
      printf '%s\n' 'CHANGELOG.md' 'plugins/cc-cmds/.claude-plugin/plugin.json' 'changelog.d/'
      ;;
  esac
  return 0
}

merge_fresh_path_listed() {
  # merge_fresh_path_listed <path> <list> — 0 when <path> is an entry of the
  # newline-separated <list>, or lies under one of its `/`-ended prefixes.
  local p=$1 e
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    case "$e" in
      */) case "$p" in "$e"*) return 0 ;; esac ;;
      *) if [ "$p" = "$e" ]; then return 0; fi ;;
    esac
  done <<EOF
$2
EOF
  return 1
}

merge_fresh_is_sha() {
  # merge_fresh_is_sha <value> — 0 for a 40-character lowercase hex sha.
  case "${1:-}" in
    *[!0123456789abcdef]*|'') return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

merge_fresh_verdict() {
  # merge_fresh_verdict <dir> <slug> <base tip T> <head H> — one line
  # `<verdict>\t<reason>`, the verdict one of `포함`, `릴리스만`, `낡음`,
  # `미상`. Always 0: the verdict is the answer, and `미상` is how a failure to
  # read is said.
  #
  # IN THIS ORDER. (1) both are full shas whose objects are in the repository —
  # T missing says a fetch is needed; (2) `merge-base --is-ancestor T H`: 0 is
  # `포함`, 1 goes on, anything else is `미상`, because an exit other than 1
  # means the history could not be read and must not pass for "not an
  # ancestor"; (3) no release list is `낡음`; (4) every commit of
  # `rev-list T --not H` is compared with its first parent — no rename
  # tracking, NUL-separated, a root commit against the empty tree — and the
  # first path outside the list stops the walk as `낡음`. A commit that changed
  # no path is inside the list. Commit subjects are never read: a merge commit
  # titled as a release once changed other paths.
  local dir=$1 slug=$2 t=$3 h=$4 rc list commits c p1 tmp p bad=""
  if ! merge_fresh_is_sha "$t" || ! merge_fresh_is_sha "$h"; then
    printf '미상\t베이스 끝이나 HEAD 가 40자 sha 가 아니다\n'; return 0
  fi
  if ! (cd "$dir" 2>/dev/null && git cat-file -e "$t^{commit}" 2>/dev/null); then
    printf '미상\t베이스 끝 %s 의 객체가 없다 — fetch 가 필요하다\n' "$t"; return 0
  fi
  if ! (cd "$dir" 2>/dev/null && git cat-file -e "$h^{commit}" 2>/dev/null); then
    printf '미상\tHEAD %s 의 객체가 없다\n' "$h"; return 0
  fi
  rc=0
  (cd "$dir" && git merge-base --is-ancestor "$t" "$h" 2>/dev/null) || rc=$?
  case "$rc" in
    0) printf '포함\t베이스 끝이 HEAD 의 조상이다\n'; return 0 ;;
    1) ;;
    *) printf '미상\t조상 판정이 종료 코드 %s 로 끝났다\n' "$rc"; return 0 ;;
  esac
  list=$(merge_fresh_release_paths "$slug")
  if [ -z "$list" ]; then
    printf '낡음\t베이스 끝이 HEAD 의 조상이 아니고 이 레포에는 릴리스 경로 목록이 없다\n'; return 0
  fi
  if ! commits=$(cd "$dir" && git rev-list "$t" --not "$h" 2>/dev/null); then
    printf '미상\t빠진 커밋 목록을 읽지 못했다\n'; return 0
  fi
  tmp=$(mktemp "${TMPDIR:-/tmp}/merge-fresh.XXXXXX" 2>/dev/null) \
    || { printf '미상\t임시 파일을 만들지 못했다\n'; return 0; }
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    p1=$(cd "$dir" && git rev-parse --verify --quiet "$c^1" 2>/dev/null) || p1=""
    if [ -n "$p1" ]; then
      (cd "$dir" && git diff-tree --no-renames -r -z --name-only "$p1" "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    else
      (cd "$dir" && git diff-tree --root --no-commit-id --no-renames -r -z --name-only "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    fi
    [ -z "$bad" ] || break
    while IFS= read -r -d '' p; do
      [ -n "$p" ] || continue
      if ! merge_fresh_path_listed "$p" "$list"; then bad="path:$c:$p"; break; fi
    done < "$tmp"
    [ -z "$bad" ] || break
  done <<EOF
$commits
EOF
  rm -f "$tmp"
  case "$bad" in
    '') printf '릴리스만\t빠진 커밋이 모두 릴리스 경로만 바꿨다\n' ;;
    read:*) printf '미상\t커밋 %s 의 바뀐 경로를 읽지 못했다\n' "${bad#read:}" ;;
    path:*)
      # The reason goes into a ledger row, whose fields a `|` would split.
      bad=${bad#path:}
      bad=${bad//[|$'\t\n\r']/?}
      printf '낡음\t빠진 커밋 %s 가 릴리스 경로 밖의 %s 를 바꿨다\n' "${bad%%:*}" "${bad#*:}" ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# The merge turn
#
# State lives under `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/merge-turn/
# <owner>__<repo>/`, one directory per repository on this host:
#
#   lock/          the critical section — `mkdir`, then `owner` = `<pid> <fp>`
#   seq            the last sequence number handed out
#   name           the repository the directory stands for
#   q/<run>.<seg>  an entry in line: the format line, then `run_id=`, `seg=`,
#                  `run_dir=`, `seq=`, `joined=`, `ready=` (when it became
#                  takeable), `dead=` (when no evidence of life was first
#                  seen), `expired=` (`1` once it was sent to the back for a
#                  turn held too long or left untaken, until it takes the
#                  turn), `driver_pid=`, `driver_fp=`
#   holder         the format line, then `<run>.<seg>\t<epoch taken>` — one
#                  file, changed only inside the critical section, so two runs
#                  never hold at once
#
# The repository directory and `seq` are never removed. Entries are removed by
# the sweep and by release. Every state file is written whole under a temporary
# name that begins with a dot and renamed into place; no reader's glob reaches
# a temporary name.
#
# AN ITEM WHOSE FIRST LINE IS NOT THE FORMAT LINE WAS WRITTEN BY A VERSION THIS
# FILE DOES NOT KNOW. It is neither swept nor changed, and while one is there
# the repository's turn is answered `형식 모름`, which the caller treats as a
# verdict it could not read. An item with the format line whose rest cannot be
# read shows no evidence of life, and the sweep removes it: a run that loses
# its turn that way is still kept from a stale merge by the verdict.
#
# A PROCESS IDENTITY IS TAKEN AND COMPARED UNDER THE CONDITIONS
# `cc_fleet_busy_is_live` USES — `TZ=UTC0` with the process memo and the
# fingerprint window off — because the start time is printed in the caller's
# zone and two runs of this host may not share one.
# ---------------------------------------------------------------------------

merge_turn_root_into() {
  # merge_turn_root_into <var> — the state root's `merge-turn`, computed here
  # as the gate computes the state root, because the driver runs without the
  # gate. Assigned without a fork: the settle runs ahead of every act.
  printf -v "$1" '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/merge-turn"
}

merge_turn_repo_dir() {
  # merge_turn_repo_dir <slug> <dir> — the repository's state directory. The
  # slug is lowercased with `/` as `__`; a target with no slug is named by a
  # hash of its git common directory's absolute path. 1 when neither can be had.
  local slug=${1:-} dir=${2:-} name common h root
  if [ -n "$slug" ]; then
    name=$(printf '%s' "$slug" | tr '[:upper:]' '[:lower:]')
    name=${name//\//__}
    case "$name" in .*|*[!abcdefghijklmnopqrstuvwxyz0123456789._-]*|'') return 1 ;; esac
  else
    [ -n "$dir" ] || return 1
    common=$(cd "$dir" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null) || return 1
    common=$(cd "$dir" 2>/dev/null && cd "$common" 2>/dev/null && pwd -P) || return 1
    h=$(printf '%s' "$common" | shasum -a 256 2>/dev/null | cut -c1-16) || return 1
    [ -n "$h" ] || return 1
    name="local-$h"
  fi
  merge_turn_root_into root
  printf '%s/%s' "$root" "$name"
}

merge_turn__now() { date -u +%s; }

merge_turn__is_num() {
  # merge_turn__is_num <value> — 0 for a plain decimal arithmetic can take: a
  # leading zero would read as octal.
  case "${1:-}" in ''|*[!0123456789]*|0?*) return 1 ;; esac
}

merge_turn__read() {
  # merge_turn__read <entry> — the entry's fields into the MT_* variables, and
  # MT_STATE: `none` (no such file), `unknown` (another format), `broken` (this
  # format, the rest unreadable) or `ok`. Builtin reads only.
  local l="" first=1
  MT_STATE=none; MT_RUN_ID=""; MT_SEG=""; MT_RUN_DIR=""; MT_SEQ=""; MT_JOINED=""
  MT_READY=""; MT_DEAD=""; MT_EXPIRED=""; MT_DRIVER_PID=""; MT_DRIVER_FP=""
  [ -e "$1" ] || return 0
  MT_STATE=unknown
  {
    while IFS= read -r l || [ -n "$l" ]; do
      if [ "$first" = 1 ]; then
        first=0
        [ "$l" = "$MERGE_TURN_FORMAT" ] || break
        MT_STATE=broken
        continue
      fi
      case "$l" in
        run_id=*) MT_RUN_ID=${l#run_id=} ;;
        seg=*) MT_SEG=${l#seg=} ;;
        run_dir=*) MT_RUN_DIR=${l#run_dir=} ;;
        seq=*) MT_SEQ=${l#seq=} ;;
        joined=*) MT_JOINED=${l#joined=} ;;
        ready=*) MT_READY=${l#ready=} ;;
        dead=*) MT_DEAD=${l#dead=} ;;
        expired=*) MT_EXPIRED=${l#expired=} ;;
        driver_pid=*) MT_DRIVER_PID=${l#driver_pid=} ;;
        driver_fp=*) MT_DRIVER_FP=${l#driver_fp=} ;;
      esac
    done
  } 2>/dev/null < "$1" || :
  # Released by its run between the test and the read: a reader without the
  # critical section meets this.
  if [ "$first" = 1 ] && [ ! -e "$1" ]; then MT_STATE=none; return 0; fi
  [ "$MT_STATE" = broken ] || return 0
  [ -n "$MT_RUN_ID" ] && [ -n "$MT_SEG" ] && [ -n "$MT_RUN_DIR" ] || return 0
  [ "${1##*/}" = "$MT_RUN_ID.$MT_SEG" ] || return 0
  merge_turn__is_num "$MT_SEQ" && merge_turn__is_num "$MT_JOINED" || return 0
  [ -z "$MT_READY" ] || merge_turn__is_num "$MT_READY" || return 0
  [ -z "$MT_DEAD" ] || merge_turn__is_num "$MT_DEAD" || return 0
  case "$MT_EXPIRED" in ''|1) ;; *) return 0 ;; esac
  MT_STATE=ok
}

merge_turn__put() {
  # merge_turn__put <file> <line>… — the file with those lines, through a
  # temporary name in the same directory and a rename.
  local f=$1 t
  t="${f%/*}/.tmp.${f##*/}.$$"
  shift
  if { printf '%s\n' "$@" > "$t" && mv -f "$t" "$f"; } 2>/dev/null; then return 0; fi
  rm -f "$t"
  return 1
}

merge_turn__write() {
  # merge_turn__write <entry> — the MT_* variables as that entry, the format
  # line first.
  merge_turn__put "$1" "$MERGE_TURN_FORMAT" "run_id=$MT_RUN_ID" "seg=$MT_SEG" \
    "run_dir=$MT_RUN_DIR" "seq=$MT_SEQ" "joined=$MT_JOINED" "ready=$MT_READY" \
    "dead=$MT_DEAD" "expired=$MT_EXPIRED" "driver_pid=$MT_DRIVER_PID" "driver_fp=$MT_DRIVER_FP"
}

merge_turn__set() {
  # merge_turn__set <entry> <key> <value> — change one field of an entry. 1 when
  # the entry is not one this file can read, or could not be written.
  merge_turn__read "$1"
  [ "$MT_STATE" = ok ] || return 1
  case "$2" in
    seq) MT_SEQ=$3 ;;
    ready) MT_READY=$3 ;;
    dead) MT_DEAD=$3 ;;
    expired) MT_EXPIRED=$3 ;;
    driver_pid) MT_DRIVER_PID=$3 ;;
    driver_fp) MT_DRIVER_FP=$3 ;;
    *) return 1 ;;
  esac
  merge_turn__write "$1"
}

merge_turn__holder() {
  # merge_turn__holder <repo dir> <var-state> <var-key> <var-at> — the holder's
  # key and the epoch it took the turn; the state is `none`, `unknown`,
  # `broken` or `ok`, and the other two are empty unless it is `ok`.
  local __mh_s=none __mh_f="" __mh_l="" __mh_k="" __mh_a=""
  if [ -e "$1/holder" ]; then
    { IFS= read -r __mh_f; IFS= read -r __mh_l; } 2>/dev/null < "$1/holder" || :
    if [ "$__mh_f" = "$MERGE_TURN_FORMAT" ]; then
      __mh_s=broken
      case "$__mh_l" in
        ?*$'\t'*)
          if merge_turn__is_num "${__mh_l#*$'\t'}"; then
            __mh_s=ok; __mh_k=${__mh_l%%$'\t'*}; __mh_a=${__mh_l#*$'\t'}
          fi ;;
      esac
    elif [ -e "$1/holder" ]; then
      __mh_s=unknown
    fi
  fi
  printf -v "$2" '%s' "$__mh_s"
  printf -v "$3" '%s' "$__mh_k"
  printf -v "$4" '%s' "$__mh_a"
}

merge_turn__alien() {
  # merge_turn__alien <repo dir> <var> — 0 when an item of another format is
  # there, its name into <var>.
  local __ma_s __ma_k __ma_a __ma_f
  printf -v "$2" '%s' ""
  merge_turn__holder "$1" __ma_s __ma_k __ma_a
  if [ "$__ma_s" = unknown ]; then printf -v "$2" '%s' holder; return 0; fi
  for __ma_f in "$1"/q/*; do
    merge_turn__read "$__ma_f"
    if [ "$MT_STATE" = unknown ]; then printf -v "$2" '%s' "${__ma_f##*/}"; return 0; fi
  done
  return 1
}

merge_turn__lock_reclaim() {
  # merge_turn__lock_reclaim <lock dir> <owner line judged dead, or empty> —
  # take a dead owner's lock away. Two callers can judge the same owner dead,
  # and the slower one would then move the lock the faster one has just taken,
  # so the owner line that came along is compared and another owner's lock is
  # put back.
  local st="$1.stale.$$.$RANDOM" got=""
  mv "$1" "$st" 2>/dev/null || return 1
  { IFS= read -r got; } 2>/dev/null < "$st/owner" || :
  if [ "$got" != "$2" ] && [ ! -e "$1" ]; then
    mv "$st" "$1" 2>/dev/null || rm -rf "$st"
    return 1
  fi
  rm -rf "$st"
}

merge_turn__lock() {
  # merge_turn__lock <repo dir> — take the critical section, retrying at short
  # intervals for at most `MERGE_TURN_LOCK_WAIT_SECONDS`. Taken over from a dead
  # owner, and from a lock with no owner line once it is older than
  # `MERGE_TURN_LOCK_ORPHAN_SECONDS` — an owner that died between `mkdir` and
  # writing its line would otherwise leave the repository with no turn at all.
  # The section holds a few file reads and writes, so that grace never takes a
  # live owner's lock. 1 when the wait runs out.
  local lk="$1/lock" start now own="" mt me
  mkdir -p "$1/q" 2>/dev/null || return 1
  me=$(TZ=UTC0 CC__PS_MEMO=0 CC__FP_WIN=0 cc_proc_fingerprint "$$")
  [ -n "$me" ] || return 1
  start=$(merge_turn__now)
  while :; do
    if mkdir "$lk" 2>/dev/null; then
      if { printf '%s %s\n' "$$" "$me" > "$lk/owner"; } 2>/dev/null; then return 0; fi
      rm -rf "$lk"
      return 1
    fi
    own=""
    { IFS= read -r own; } 2>/dev/null < "$lk/owner" || :
    if [ -n "$own" ]; then
      if ! TZ=UTC0 CC__PS_MEMO=0 CC__FP_WIN=0 cc_holder_is_live "${own%% *}" "${own#* }"; then
        if merge_turn__lock_reclaim "$lk" "$own"; then continue; fi
      fi
    else
      # The lock is a directory, and `cc_mtime` answers only for a regular file;
      # `date -r` reads a directory's modification time on BSD and GNU alike.
      mt=$(date -u -r "$lk" +%s 2>/dev/null) || mt=""
      now=$(merge_turn__now)
      if [ -n "$mt" ] && [ $((now - mt)) -ge "$MERGE_TURN_LOCK_ORPHAN_SECONDS" ]; then
        if merge_turn__lock_reclaim "$lk" ""; then continue; fi
      fi
    fi
    now=$(merge_turn__now)
    [ $((now - start)) -lt "$MERGE_TURN_LOCK_WAIT_SECONDS" ] || return 1
    sleep 0.2
  done
}

merge_turn__unlock() {
  # merge_turn__unlock <repo dir> — leave the critical section, when it is still
  # this process's.
  local own=""
  { IFS= read -r own; } 2>/dev/null < "$1/lock/owner" || :
  if [ "${own%% *}" = "$$" ]; then rm -rf "$1/lock"; fi
  return 0
}

merge_turn__urgent() {
  # merge_turn__urgent <run-dir> — 0 when the run is urgent at this moment, by
  # the driver's `run_urgent_source`.
  declare -F run_urgent_source >/dev/null 2>&1 || return 1
  [ -n "$(run_urgent_source "$1" 2>/dev/null || true)" ]
}

merge_turn__order() {
  # merge_turn__order <repo dir> <holder key> — the keys in line other than the
  # holder, front first: urgent runs first, then the smaller sequence number. An
  # expired entry loses its urgency until it takes the turn: with it, the entry
  # would come straight back to the front and hold up every other run. It stands
  # behind whoever was in line when it expired and ahead of whoever came later,
  # so it is not starved either.
  local f u
  for f in "$1"/q/*; do
    merge_turn__read "$f"
    [ "$MT_STATE" = ok ] || continue
    [ "${f##*/}" != "$2" ] || continue
    u=1
    if [ -z "$MT_EXPIRED" ] && merge_turn__urgent "$MT_RUN_DIR"; then u=0; fi
    printf '%s\t%s\t%s\n' "$u" "$MT_SEQ" "${f##*/}"
  done | sort -t $'\t' -k1,1n -k2,2n | cut -f3
}

merge_turn__front_into() {
  # merge_turn__front_into <var> <repo dir> — the key at the front of the line
  # of an empty turn, or empty.
  local __mf_o
  __mf_o=$(merge_turn__order "$2" "")
  printf -v "$1" '%s' "${__mf_o%%$'\n'*}"
}

merge_turn__ahead() {
  # merge_turn__ahead <repo dir> <holder key> <key> — how many stand ahead of
  # that entry, the holder included.
  local n
  n=$(merge_turn__order "$1" "$2" | awk -v k="$3" '$0 == k { n = NR - 1 } END { print n + 0 }')
  if [ -n "$2" ]; then n=$((n + 1)); fi
  printf '%s' "$n"
}

merge_turn__seq_repair() {
  # merge_turn__seq_repair <repo dir> — a `seq` that cannot be read is written
  # again as the largest sequence number still in line.
  local s="" f max=0
  [ -e "$1/seq" ] || return 0
  { IFS= read -r s; } 2>/dev/null < "$1/seq" || :
  if merge_turn__is_num "$s"; then return 0; fi
  for f in "$1"/q/*; do
    merge_turn__read "$f"
    [ "$MT_STATE" = ok ] || continue
    if [ "$MT_SEQ" -gt "$max" ]; then max=$MT_SEQ; fi
  done
  rm -rf "$1/seq"
  merge_turn__put "$1/seq" "$max"
}

merge_turn__next_seq_into() {
  # merge_turn__next_seq_into <var> <repo dir> — hand out the next sequence
  # number. Called after the sweep, which repairs `seq`.
  local __ms_s=""
  { IFS= read -r __ms_s; } 2>/dev/null < "$2/seq" || :
  merge_turn__is_num "$__ms_s" || __ms_s=0
  __ms_s=$((__ms_s + 1))
  merge_turn__put "$2/seq" "$__ms_s" || return 1
  printf -v "$1" '%s' "$__ms_s"
}

merge_turn__record() {
  # merge_turn__record <recorder> <segment> <repo dir> <행위> <사유> <상대> <순번>
  # — hand one `머지 차례` row to the caller's writer as `<segment> <repository>
  # <행위> <사유> <상대> <순번>`. The gate passes its own ledger writer, the
  # driver one around `ledger_row`; an empty recorder writes nothing.
  local name=""
  [ -n "$1" ] || return 0
  declare -F "$1" >/dev/null 2>&1 || return 0
  { IFS= read -r name; } 2>/dev/null < "$3/name" || :
  "$1" "$2" "${name:-${3##*/}}" "$4" "$5" "$6" "$7" || true
}

merge_turn__life_into() {
  # merge_turn__life_into <var> <run-dir> <driver pid> <driver fp> — `종단`,
  # `죽음` or `산`. One `cc_run_liveness` call answers it, with the ledger the
  # run's own `ledger-path` names; a run directory that is gone gives no answer
  # and reads as `죽음`. Every other verdict of that function is `산`, so a run
  # that waits for quota, for CI or for a person keeps its entry, and so does
  # one whose ledger could not be read. A driver whose recorded pid and
  # fingerprint both still match is `산` too — the one place this reads wider
  # than that function, and only toward reclaiming later.
  local __ml_led="" __ml_a=""
  if [ -d "$2" ]; then
    { IFS= read -r __ml_led; } 2>/dev/null < "$2/ledger-path" || :
    __ml_a=$(CC_RL_NO_IDLE=1 cc_run_liveness "$2" "$__ml_led" 2>/dev/null) || __ml_a=""
    __ml_a=${__ml_a%%$'\t'*}
  fi
  case "$__ml_a" in
    종단) ;;
    죽음|'')
      __ml_a=죽음
      if TZ=UTC0 CC__PS_MEMO=0 CC__FP_WIN=0 cc_holder_is_live "$3" "$4"; then __ml_a=산; fi ;;
    *) __ml_a=산 ;;
  esac
  printf -v "$1" '%s' "$__ml_a"
}

merge_turn__requeue_into() {
  # merge_turn__requeue_into <var> <repo dir> <key> — the expired entry, marked
  # so, under a new sequence number at the back of the line. The time no
  # evidence of life was first seen stays: moving back is no evidence of life.
  local __mq_n
  merge_turn__next_seq_into __mq_n "$2" || return 1
  merge_turn__read "$2/q/$3"
  [ "$MT_STATE" = ok ] || return 1
  MT_SEQ=$__mq_n; MT_READY=""; MT_EXPIRED=1
  merge_turn__write "$2/q/$3" || return 1
  printf -v "$1" '%s' "$__mq_n"
}

merge_turn__mark_front() {
  # merge_turn__mark_front <repo dir> — the front of an empty turn's line gets
  # the time it became takeable, unless it has one, and every other entry has
  # none.
  local rd=$1 hs hk ha front="" alien f
  merge_turn__holder "$rd" hs hk ha
  if [ "$hs" = none ] && ! merge_turn__alien "$rd" alien; then merge_turn__front_into front "$rd"; fi
  for f in "$rd"/q/*; do
    merge_turn__read "$f"
    [ "$MT_STATE" = ok ] || continue
    if [ "${f##*/}" = "$front" ]; then
      [ -z "$MT_READY" ] || continue
      MT_READY=$(merge_turn__now)
    else
      [ -n "$MT_READY" ] || continue
      MT_READY=""
    fi
    merge_turn__write "$f" || true
  done
  return 0
}

merge_turn__sweep_locked() {
  # merge_turn__sweep_locked <repo dir> <recorder> <caller segment> — the sweep
  # rules over every entry of the repository, whichever run calls:
  #   - a run that ended is reclaimed at once;
  #   - a run with no evidence of life gets its first-seen time, and is
  #     reclaimed when that time is `MERGE_TURN_DEAD_GRACE_SECONDS` old; any
  #     evidence in between clears the time;
  #   - a turn held for `MERGE_TURN_HOLD_MAX_SECONDS` expires and its entry
  #     goes to the back of the line — a rejoin or check in flight is not cut;
  #   - the front of the line that left an empty turn untaken for
  #     `MERGE_TURN_FRONT_IDLE_SECONDS` goes to the back of the line; either
  #     expiry holds for an urgent run too (`merge_turn__order`);
  #   - an entry, a holder or a `seq` that cannot be read is removed, and so is
  #     a holder whose entry is gone and a temporary file a dead writer left.
  local rd=$1 rec=$2 cseg=$3 f k s now life why hs hk ha front alien
  [ "$cseg" != '*' ] || cseg=-
  now=$(merge_turn__now)
  for f in "$rd"/.tmp.* "$rd"/q/.tmp.*; do
    if [ -e "$f" ]; then rm -f "$f"; fi
  done
  for f in "$rd"/q/*; do
    k=${f##*/}
    merge_turn__read "$f"
    s=$MT_SEQ; why=""
    case "$MT_STATE" in
      none|unknown) continue ;;
      broken) why='읽을 수 없는 항목'; s=- ;;
      ok)
        merge_turn__life_into life "$MT_RUN_DIR" "$MT_DRIVER_PID" "$MT_DRIVER_FP"
        case "$life" in
          종단) why='끝난 런' ;;
          죽음)
            if [ -z "$MT_DEAD" ]; then
              MT_DEAD=$now
              merge_turn__write "$f" || true
            elif [ $((now - MT_DEAD)) -ge "$MERGE_TURN_DEAD_GRACE_SECONDS" ]; then
              why='죽은 런'
            fi ;;
          *)
            if [ -n "$MT_DEAD" ]; then
              MT_DEAD=""
              merge_turn__write "$f" || true
            fi ;;
        esac ;;
    esac
    [ -n "$why" ] || continue
    rm -rf "$f"
    merge_turn__record "$rec" "$cseg" "$rd" 회수 "$why" "$k" "$s"
  done
  merge_turn__seq_repair "$rd" || true
  merge_turn__holder "$rd" hs hk ha
  case "$hs" in
    broken) rm -rf "$rd/holder" ;;
    ok)
      if [ ! -e "$rd/q/$hk" ]; then
        rm -f "$rd/holder"
      elif [ $((now - ha)) -ge "$MERGE_TURN_HOLD_MAX_SECONDS" ]; then
        rm -f "$rd/holder"
        s=-
        merge_turn__requeue_into s "$rd" "$hk" || true
        merge_turn__record "$rec" "$cseg" "$rd" 만료 '2시간 상한' "$hk" "$s"
      fi ;;
  esac
  if [ ! -e "$rd/holder" ] && ! merge_turn__alien "$rd" alien; then
    merge_turn__front_into front "$rd"
    if [ -n "$front" ]; then
      merge_turn__read "$rd/q/$front"
      if [ -n "$MT_READY" ] && [ $((now - MT_READY)) -ge "$MERGE_TURN_FRONT_IDLE_SECONDS" ]; then
        s=-
        merge_turn__requeue_into s "$rd" "$front" || true
        merge_turn__record "$rec" "$cseg" "$rd" 만료 '맨 앞에서 잡지 않음' "$front" "$s"
      fi
    fi
  fi
  merge_turn__mark_front "$rd"
}

merge_turn_join() {
  # merge_turn_join <repo dir> <run-id> <run-dir> <segment> [<recorder>] —
  # stand in line under a new sequence number unless already there. A driver
  # passes its own pid and fingerprint in `MERGE_TURN_DRIVER_PID` and
  # `MERGE_TURN_DRIVER_FP`, and they are written into the entry, an existing one
  # included: a child shell's pid would read dead the moment the call ends.
  # 1 when the critical section or the state cannot be had, 2 when an item of
  # another format is there.
  local rd=$1 id=$2 rdir=$3 seg=$4 rec=${5:-} f s now alien
  [ -n "$rd" ] && [ -n "$id" ] && [ -n "$rdir" ] && [ -n "$seg" ] || return 1
  case "$id$seg" in */*|.*) return 1 ;; esac
  f="$rd/q/$id.$seg"
  merge_turn__lock "$rd" || return 1
  if [ ! -e "$rd/name" ]; then
    merge_turn__put "$rd/name" "${MERGE_TURN_REPO_NAME:-${rd##*/}}" || true
  fi
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  if merge_turn__alien "$rd" alien; then merge_turn__unlock "$rd"; return 2; fi
  merge_turn__read "$f"
  if [ "$MT_STATE" = none ]; then
    now=$(merge_turn__now)
    if ! merge_turn__next_seq_into s "$rd"; then merge_turn__unlock "$rd"; return 1; fi
    MT_RUN_ID=$id; MT_SEG=$seg; MT_RUN_DIR=$rdir; MT_SEQ=$s; MT_JOINED=$now
    MT_READY=""; MT_DEAD=""; MT_EXPIRED=""
    MT_DRIVER_PID=${MERGE_TURN_DRIVER_PID:-}; MT_DRIVER_FP=${MERGE_TURN_DRIVER_FP:-}
    if ! merge_turn__write "$f"; then merge_turn__unlock "$rd"; return 1; fi
    merge_turn__record "$rec" "$seg" "$rd" 줄섬 '' '' "$s"
    merge_turn__mark_front "$rd"
  elif [ -n "${MERGE_TURN_DRIVER_PID:-}" ]; then
    MT_DRIVER_PID=$MERGE_TURN_DRIVER_PID; MT_DRIVER_FP=${MERGE_TURN_DRIVER_FP:-}
    merge_turn__write "$f" || true
  fi
  merge_turn__unlock "$rd"
}

merge_turn_try() {
  # merge_turn_try <repo dir> <run-id> <segment> [<recorder>] — 0 when this
  # entry holds the turn, already or now: an empty turn is taken by the front of
  # the line. Otherwise one line `<answer>\t<ahead>\t<whose>`: 1 with
  # `기다림` and the holder's key, or the front's when nobody holds, `줄 밖`, or
  # `차례 없음` when the critical section or the state cannot be had; 2 with
  # `형식 모름` and the item of another format. A turn already held is never
  # taken from its holder, urgent or not.
  local rd=$1 k="$2.$3" seg=$3 rec=${4:-} hs hk ha front n alien
  if ! merge_turn__lock "$rd"; then printf '차례 없음\t0\t\n'; return 1; fi
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  if merge_turn__alien "$rd" alien; then
    merge_turn__unlock "$rd"; printf '형식 모름\t0\t%s\n' "$alien"; return 2
  fi
  merge_turn__holder "$rd" hs hk ha
  if [ "$hk" = "$k" ]; then merge_turn__unlock "$rd"; return 0; fi
  if [ ! -e "$rd/q/$k" ]; then merge_turn__unlock "$rd"; printf '줄 밖\t0\t\n'; return 1; fi
  front=""
  if [ -z "$hk" ]; then merge_turn__front_into front "$rd"; fi
  if [ "$front" = "$k" ]; then
    if merge_turn__put "$rd/holder" "$MERGE_TURN_FORMAT" "$k"$'\t'"$(merge_turn__now)"; then
      merge_turn__read "$rd/q/$k"
      if [ -n "$MT_EXPIRED" ]; then MT_EXPIRED=""; merge_turn__write "$rd/q/$k" || true; fi
      merge_turn__record "$rec" "$seg" "$rd" 잡음 '' '' "$MT_SEQ"
      merge_turn__mark_front "$rd"
      merge_turn__unlock "$rd"
      return 0
    fi
    merge_turn__unlock "$rd"
    printf '차례 없음\t0\t\n'
    return 1
  fi
  n=$(merge_turn__ahead "$rd" "$hk" "$k")
  merge_turn__unlock "$rd"
  printf '기다림\t%s\t%s\n' "$n" "${hk:-$front}"
  return 1
}

merge_turn_release() {
  # merge_turn_release <repo dir> <run-id> <segment|*> <사유> [<recorder>] —
  # leave the turn and the line; `*` leaves every entry of the run. Ready again
  # later, the entry takes a new sequence number, so it stands at the back.
  # 1 when the critical section cannot be had.
  local rd=$1 id=$2 seg=$3 why=$4 rec=${5:-} f hs hk ha
  [ -d "$rd" ] || return 0
  merge_turn__lock "$rd" || return 1
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  merge_turn__holder "$rd" hs hk ha
  for f in "$rd"/q/*; do
    merge_turn__read "$f"
    [ "$MT_STATE" = ok ] && [ "$MT_RUN_ID" = "$id" ] || continue
    [ "$seg" = '*' ] || [ "$MT_SEG" = "$seg" ] || continue
    rm -f "$f"
    if [ "${f##*/}" = "$hk" ]; then rm -f "$rd/holder"; fi
    merge_turn__record "$rec" "$MT_SEG" "$rd" 놓음 "$why" '' "$MT_SEQ"
  done
  merge_turn__mark_front "$rd"
  merge_turn__unlock "$rd"
}

merge_turn_state() {
  # merge_turn_state <repo dir> <run-id> <segment> — `<상태>\t<ahead>\t<taken>`
  # with the state one of `쥠`, `잡을 수 있음`, `기다림`, `줄 밖`, `형식 모름`;
  # `<taken>` is the epoch the turn was taken when this entry holds it, else
  # empty. READS ONLY: no critical section and no sweep, so an entry nobody
  # swept yet is shown as it stands. A reader that needs the sweep calls
  # `merge_turn_sweep` first.
  local rd=$1 k="$2.$3" hs hk ha front alien
  if [ ! -d "$rd" ]; then printf '줄 밖\t0\t\n'; return 0; fi
  if merge_turn__alien "$rd" alien; then printf '형식 모름\t0\t\n'; return 0; fi
  merge_turn__read "$rd/q/$k"
  if [ "$MT_STATE" != ok ]; then printf '줄 밖\t0\t\n'; return 0; fi
  merge_turn__holder "$rd" hs hk ha
  if [ "$hk" = "$k" ]; then printf '쥠\t0\t%s\n' "$ha"; return 0; fi
  if [ -z "$hk" ]; then
    merge_turn__front_into front "$rd"
    if [ "$front" = "$k" ]; then printf '잡을 수 있음\t0\t\n'; return 0; fi
  fi
  printf '기다림\t%s\t\n' "$(merge_turn__ahead "$rd" "$hk" "$k")"
}

merge_turn_sweep() {
  # merge_turn_sweep <repo dir> [<recorder>] [<caller segment>] — run the sweep
  # rules under the critical section. 1 when it cannot be had.
  [ -d "$1" ] || return 0
  merge_turn__lock "$1" || return 1
  merge_turn__sweep_locked "$1" "${2:-}" "${3:--}"
  merge_turn__unlock "$1"
}

merge_turn_held_segment() {
  # merge_turn_held_segment <repo dir> <run-id> — the segment of that run that
  # holds the turn, or 1 when the run holds none. Reads only.
  local hs hk ha
  merge_turn__holder "$1" hs hk ha
  case "$hk" in "$2".?*) printf '%s' "${hk#"$2".}" ;; *) return 1 ;; esac
}
