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
# sources `run.sh`. Sourced more than once in one shell, so nothing here is
# `readonly`: a second source would abort on a readonly name, which is the
# reason `liveness.sh` guards its own. The defaults below are plain assignments
# that keep a value a caller already set.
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
      *) [ "$p" = "$e" ] && return 0 ;;
    esac
  done <<EOF
$2
EOF
  return 1
}

merge_fresh_is_sha() {
  # merge_fresh_is_sha <value> — 0 for a 40-character lowercase hex sha.
  case "${1:-}" in
    *[!0-9a-f]*|'') return 1 ;;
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
  local dir=$1 slug=$2 t=$3 h=$4 rc list c p1 tmp p bad=""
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
  local commits
  if ! commits=$(cd "$dir" && git rev-list "$t" --not "$h" 2>/dev/null); then
    printf '미상\t빠진 커밋 목록을 읽지 못했다\n'; return 0
  fi
  tmp=$(mktemp "${TMPDIR:-/tmp}/merge-fresh.XXXXXX") || { printf '미상\t임시 파일을 만들지 못했다\n'; return 0; }
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    p1=$(cd "$dir" && git rev-parse --verify --quiet "$c^1" 2>/dev/null) || p1=""
    if [ -n "$p1" ]; then
      (cd "$dir" && git diff-tree --no-renames -r -z --name-only "$p1" "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    else
      (cd "$dir" && git diff-tree --root --no-renames -r -z --name-only "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    fi
    [ -z "$bad" ] || break
    while IFS= read -r -d '' p; do
      [ -n "$p" ] || continue
      [ "$p" = "$c" ] && continue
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
      bad=${bad#path:}
      printf '낡음\t빠진 커밋 %s 가 릴리스 경로 밖의 %s 를 바꿨다\n' "${bad%%:*}" "${bad#*:}" ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# The fleet run marker
# ---------------------------------------------------------------------------

merge_fresh_pace_root() {
  # The fleet's pace directory, read the way its writer resolves it:
  # `FLEET_PACE_ROOT` first, then the state root's `pace`.
  printf '%s' "${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}"
}

merge_fresh_fleet_run_live() {
  # merge_fresh_fleet_run_live <run-id> — 0 when a fleet run marker
  # `busy/<lane>.<pid>` carries <run-id> on its third line and its first two
  # lines name a pid that is still the process that wrote it. The fingerprint
  # is compared under `TZ=UTC0`, as the fleet wrote it. The gate's own reader
  # reads the current run's markers only, and `liveness.sh` has none, so the
  # merge turn keeps this one for any run.
  local id=${1:-} d f run pid fp
  [ -n "$id" ] || return 1
  d="$(merge_fresh_pace_root)/busy"
  [ -d "$d" ] || return 1
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    run=$(sed -n '3p' "$f" 2>/dev/null | tr -d '[:space:]')
    [ "$run" = "$id" ] || continue
    pid=$(sed -n '1p' "$f" 2>/dev/null | tr -d '[:space:]')
    fp=$(sed -n '2p' "$f" 2>/dev/null || true)
    if TZ=UTC0 cc_holder_is_live "$pid" "$fp"; then return 0; fi
  done
  return 1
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
#   q/<run>.<seg>  an entry in line: `run_id=`, `seg=`, `run_dir=`, `seq=`,
#                  `joined=`, `ready=` (when it became takeable), `dead=` (when
#                  no evidence of life was first seen), `driver_pid=`,
#                  `driver_fp=`
#   holder         `<run>.<seg>\t<epoch taken>` — one file, changed only inside
#                  the critical section, so two runs never hold at once
#
# The repository directory and `seq` are never removed. Entries are removed by
# the sweep and by release.
# ---------------------------------------------------------------------------

merge_turn_root() {
  # The state root's `merge-turn`, computed here as the gate's `gate_reap_root`
  # computes the state root: the driver runs without the gate.
  printf '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/merge-turn"
}

merge_turn_root_into() {
  # merge_turn_root_into <var> — the same root, assigned without a fork: the
  # settle runs ahead of every act.
  printf -v "$1" '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/merge-turn"
}

merge_turn_repo_dir() {
  # merge_turn_repo_dir <slug> <dir> — the repository's state directory. The
  # slug is lowercased with `/` as `__`; a target with no slug is named by a
  # hash of its git common directory's absolute path. 1 when neither can be had.
  local slug=${1:-} dir=${2:-} name common h
  if [ -n "$slug" ]; then
    name=$(printf '%s' "$slug" | tr '[:upper:]' '[:lower:]' | sed 's#/#__#g')
    case "$name" in *[!a-z0-9._-]*|'') return 1 ;; esac
  else
    [ -n "$dir" ] || return 1
    common=$(cd "$dir" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null) || return 1
    case "$common" in /*) ;; *) common=$(cd "$dir/$common" 2>/dev/null && pwd -P) || return 1 ;; esac
    h=$(printf '%s' "$common" | shasum -a 256 2>/dev/null | cut -c1-16)
    [ -n "$h" ] || return 1
    name="local-$h"
  fi
  printf '%s/%s' "$(merge_turn_root)" "$name"
}

merge_turn__now() { date -u +%s; }

merge_turn__field() {
  # merge_turn__field <file> <key> — the value of the `<key>=` line, or empty.
  [ -f "$1" ] || return 0
  sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -1
}

merge_turn__set() {
  # merge_turn__set <file> <key> <value> — rewrite one line of an entry through
  # a temp file in the same directory and a rename.
  local f=$1 k=$2 v=$3 tmp
  [ -f "$f" ] || return 1
  tmp="$f.tmp.$$"
  { grep -v "^$k=" "$f" 2>/dev/null || true; printf '%s=%s\n' "$k" "$v"; } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$f"
}

merge_turn__lock() {
  # merge_turn__lock <repo dir> — take the critical section, retrying at short
  # intervals for at most `MERGE_TURN_LOCK_WAIT_SECONDS`. Taken over from a dead
  # owner, and from a lock with no owner line once it is older than
  # `MERGE_TURN_LOCK_ORPHAN_SECONDS` — an owner that died between `mkdir` and
  # writing its line would otherwise leave the repository with no turn at all.
  # The section holds a few file reads and writes, so that grace never takes a
  # live owner's lock. 1 when the wait runs out.
  local rd=$1 lk="$1/lock" start now pid fp mt
  mkdir -p "$rd/q" 2>/dev/null || return 1
  start=$(merge_turn__now)
  while :; do
    if mkdir "$lk" 2>/dev/null; then
      printf '%s %s\n' "$$" "$(TZ=UTC0 cc_proc_fingerprint "$$")" > "$lk/owner" 2>/dev/null || { rm -rf "$lk"; return 1; }
      return 0
    fi
    if [ -f "$lk/owner" ]; then
      pid=$(sed -n '1s/ .*//p' "$lk/owner" 2>/dev/null || true)
      fp=$(sed -n '1s/^[^ ]* //p' "$lk/owner" 2>/dev/null || true)
      if [ -n "$pid" ] && ! TZ=UTC0 cc_holder_is_live "$pid" "$fp"; then
        mv "$lk" "$lk.stale.$$" 2>/dev/null && rm -rf "$lk.stale.$$"
        continue
      fi
    else
      # The lock is a directory, and `cc_mtime` answers only for a regular file;
      # `date -r` reads a directory's modification time on BSD and GNU alike.
      mt=$(date -u -r "$lk" +%s 2>/dev/null || true)
      now=$(merge_turn__now)
      if [ -n "$mt" ] && [ $((now - mt)) -ge "$MERGE_TURN_LOCK_ORPHAN_SECONDS" ]; then
        mv "$lk" "$lk.stale.$$" 2>/dev/null && rm -rf "$lk.stale.$$"
        continue
      fi
    fi
    now=$(merge_turn__now)
    [ $((now - start)) -lt "$MERGE_TURN_LOCK_WAIT_SECONDS" ] || return 1
    sleep 0.2
  done
}

merge_turn__unlock() { rm -rf "$1/lock"; }

merge_turn__holder() {
  # merge_turn__holder <repo dir> <var-key> <var-at> — the holder's key and the
  # epoch it took the turn, empty when nobody holds it.
  local __h=""
  [ -f "$1/holder" ] && __h=$(sed -n '1p' "$1/holder" 2>/dev/null || true)
  printf -v "$2" '%s' "${__h%%	*}"
  case "$__h" in *'	'*) printf -v "$3" '%s' "${__h#*	}" ;; *) printf -v "$3" '%s' '' ;; esac
}

merge_turn__urgent() {
  # merge_turn__urgent <run-dir> — 0 when the run is urgent at this moment.
  # Read through the driver's `run_urgent_source` when it is defined.
  declare -F run_urgent_source >/dev/null 2>&1 || return 1
  [ -n "$(run_urgent_source "$1" 2>/dev/null || true)" ]
}

merge_turn__order() {
  # merge_turn__order <repo dir> <holder key> — the keys in line other than the
  # holder, front first: urgent runs first, then the smaller sequence number.
  local rd=$1 hk=$2 f k s u
  for f in "$rd"/q/*; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.tmp.*) continue ;; esac
    [ "$k" = "$hk" ] && continue
    s=$(merge_turn__field "$f" seq)
    case "$s" in ''|*[!0-9]*) s=999999999 ;; esac
    u=1
    merge_turn__urgent "$(merge_turn__field "$f" run_dir)" && u=0
    printf '%s\t%s\t%s\n' "$u" "$s" "$k"
  done | sort -t '	' -k1,1n -k2,2n | cut -f3
}

merge_turn__next_seq() {
  local rd=$1 s
  s=$(sed -n '1p' "$rd/seq" 2>/dev/null | tr -d '[:space:]')
  case "$s" in ''|*[!0-9]*) s=0 ;; esac
  s=$((s + 1))
  printf '%s\n' "$s" > "$rd/seq.tmp.$$" && mv -f "$rd/seq.tmp.$$" "$rd/seq" || return 1
  printf '%s' "$s"
}

merge_turn__record() {
  # merge_turn__record <recorder> <segment> <repo dir> <행위> <사유> <상대> <순번>
  # — hand one `머지 차례` row to the caller's writer. The gate passes its own
  # ledger writer, the driver `ledger_row`'s wrapper; an empty recorder writes
  # nothing.
  local rec=$1; shift
  [ -n "$rec" ] || return 0
  declare -F "$rec" >/dev/null 2>&1 || return 0
  local seg=$1 rd=$2 name
  name=$(sed -n '1p' "$rd/name" 2>/dev/null || true)
  "$rec" "$seg" "${name:-${rd##*/}}" "$3" "$4" "$5" "$6" || true
}

merge_turn_run_live() {
  # merge_turn_run_live <run-id> <run-dir> <entry file> — 0 while the run shows
  # any evidence of life the fleet's run-liveness contract counts: a live stage
  # of any segment or its supervisor, a routing shift, a detached supervised
  # run, a live relay, the fixed-graph driver's fleet marker, a fresh account
  # waiter, an account-failover wait whose resume time is still ahead. A driver
  # entry whose recorded pid and fingerprint both still match is alive too —
  # the one place this reads wider than that contract, and only toward
  # reclaiming later.
  local id=$1 rd=$2 ef=$3 f s led dp dfp
  dp=$(merge_turn__field "$ef" driver_pid)
  dfp=$(merge_turn__field "$ef" driver_fp)
  if [ -n "$dp" ] && TZ=UTC0 cc_holder_is_live "$dp" "$dfp"; then return 0; fi
  if [ -n "$rd" ] && [ -d "$rd" ]; then
    for f in "$rd"/*.pid; do
      [ -f "$f" ] || continue
      s=${f##*/}; s=${s%.pid}
      cc_stage_is_live "$rd" "$s" && return 0
    done
    for f in "$rd"/*.sup; do
      [ -f "$f" ] || continue
      s=${f##*/}; s=${s%.sup}
      cc_supervisor_is_live "$rd" "$s" && return 0
    done
    cc_shift_is_live "$rd" && return 0
    cc_supervised_run_is_live "$rd" && return 0
    cc_relay_is_live "$rd" && return 0
  fi
  merge_fresh_fleet_run_live "$id" && return 0
  if [ -n "$rd" ] && [ -d "$rd" ]; then
    led=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null | tr -d '\n')
    [ "$(cc_waiting_fresh_count "$rd" "$led" 2>/dev/null || printf 0)" -gt 0 ] 2>/dev/null && return 0
    [ -n "$led" ] && cc_failover_waiting_now "$led" && return 0
  fi
  return 1
}

merge_turn__requeue() {
  # merge_turn__requeue <repo dir> <key> — a new sequence number at the back of
  # the line, with the takeable and no-life times cleared.
  local rd=$1 k=$2 s
  s=$(merge_turn__next_seq "$rd") || return 1
  merge_turn__set "$rd/q/$k" seq "$s"
  merge_turn__set "$rd/q/$k" ready ''
  merge_turn__set "$rd/q/$k" dead ''
  printf '%s' "$s"
}

merge_turn__sweep_locked() {
  # merge_turn__sweep_locked <repo dir> <recorder> <caller segment> — the sweep
  # rules over every entry of the repository, whichever run calls:
  #   - a run whose `done` is not empty is reclaimed at once (an empty `done`
  #     is not an end and falls to the next rule);
  #   - a run with no evidence of life gets its first-seen time, and is
  #     reclaimed when that time is `MERGE_TURN_DEAD_GRACE_SECONDS` old; any
  #     evidence in between clears the time;
  #   - a turn held for `MERGE_TURN_HOLD_MAX_SECONDS` expires and its entry
  #     goes to the back of the line — a rejoin or check in flight is not cut;
  #   - the front of the line that left an empty turn untaken for
  #     `MERGE_TURN_FRONT_IDLE_SECONDS` goes to the back of the line.
  local rd=$1 rec=$2 cseg=$3 f k id rdir now dead hk hat s front rest
  now=$(merge_turn__now)
  merge_turn__holder "$rd" hk hat
  for f in "$rd"/q/*; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.tmp.*) continue ;; esac
    id=$(merge_turn__field "$f" run_id)
    rdir=$(merge_turn__field "$f" run_dir)
    s=$(merge_turn__field "$f" seq)
    if [ -n "$rdir" ] && [ -s "$rdir/done" ]; then
      rm -f "$f"
      [ "$k" = "$hk" ] && { rm -f "$rd/holder"; hk=""; hat=""; }
      merge_turn__record "$rec" "$cseg" "$rd" 회수 '끝난 런' "$k" "${s:--}"
      continue
    fi
    if merge_turn_run_live "$id" "$rdir" "$f"; then
      [ -n "$(merge_turn__field "$f" dead)" ] && merge_turn__set "$f" dead ''
      continue
    fi
    dead=$(merge_turn__field "$f" dead)
    case "$dead" in
      ''|*[!0-9]*) merge_turn__set "$f" dead "$now" ;;
      *)
        if [ $((now - dead)) -ge "$MERGE_TURN_DEAD_GRACE_SECONDS" ]; then
          rm -f "$f"
          [ "$k" = "$hk" ] && { rm -f "$rd/holder"; hk=""; hat=""; }
          merge_turn__record "$rec" "$cseg" "$rd" 회수 '죽은 런' "$k" "${s:--}"
        fi ;;
    esac
  done
  if [ -n "$hk" ]; then
    case "$hat" in
      ''|*[!0-9]*) ;;
      *)
        if [ $((now - hat)) -ge "$MERGE_TURN_HOLD_MAX_SECONDS" ]; then
          rm -f "$rd/holder"
          s=-
          [ -f "$rd/q/$hk" ] && s=$(merge_turn__requeue "$rd" "$hk")
          merge_turn__record "$rec" "$cseg" "$rd" 만료 '2시간 상한' "$hk" "$s"
          hk=""; hat=""
        fi ;;
    esac
  fi
  if [ -z "$hk" ]; then
    front=$(merge_turn__order "$rd" "" | sed -n '1p')
    if [ -n "$front" ]; then
      s=$(merge_turn__field "$rd/q/$front" ready)
      case "$s" in
        ''|*[!0-9]*) merge_turn__set "$rd/q/$front" ready "$now" ;;
        *)
          if [ $((now - s)) -ge "$MERGE_TURN_FRONT_IDLE_SECONDS" ]; then
            s=$(merge_turn__requeue "$rd" "$front")
            merge_turn__record "$rec" "$cseg" "$rd" 만료 '맨 앞에서 잡지 않음' "$front" "$s"
            front=$(merge_turn__order "$rd" "" | sed -n '1p')
            [ -n "$front" ] && merge_turn__set "$rd/q/$front" ready "$now"
          fi ;;
      esac
    fi
  else
    front=""
  fi
  for f in "$rd"/q/*; do
    [ -f "$f" ] || continue
    rest=${f##*/}
    case "$rest" in *.tmp.*) continue ;; esac
    [ "$rest" = "$front" ] && continue
    [ -n "$(merge_turn__field "$f" ready)" ] && merge_turn__set "$f" ready ''
  done
  return 0
}

merge_turn__ensure() {
  # merge_turn__ensure <repo dir> — make the repository directory and its name.
  local rd=$1
  mkdir -p "$rd/q" 2>/dev/null || return 1
  if [ ! -f "$rd/name" ]; then
    printf '%s\n' "${MERGE_TURN_REPO_NAME:-${rd##*/}}" > "$rd/name.tmp.$$" 2>/dev/null \
      && mv -f "$rd/name.tmp.$$" "$rd/name" 2>/dev/null || true
  fi
  return 0
}

merge_turn_join() {
  # merge_turn_join <repo dir> <run-id> <run-dir> <segment> [<recorder>] —
  # stand in line under a new sequence number unless already there. A driver
  # passes its own pid and fingerprint in `MERGE_TURN_DRIVER_PID` and
  # `MERGE_TURN_DRIVER_FP`, and they are written into the entry, an existing one
  # included: a child shell's pid would read dead the moment the call ends.
  # 1 when the critical section or the state cannot be had.
  local rd=$1 id=$2 rdir=$3 seg=$4 rec=${5:-} k f s now
  [ -n "$rd" ] && [ -n "$id" ] && [ -n "$seg" ] || return 1
  k="$id.$seg"; f="$rd/q/$k"
  merge_turn__ensure "$rd" || return 1
  merge_turn__lock "$rd" || return 1
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  if [ ! -f "$f" ]; then
    now=$(merge_turn__now)
    if ! s=$(merge_turn__next_seq "$rd"); then merge_turn__unlock "$rd"; return 1; fi
    if ! printf 'run_id=%s\nseg=%s\nrun_dir=%s\nseq=%s\njoined=%s\nready=\ndead=\ndriver_pid=%s\ndriver_fp=%s\n' \
         "$id" "$seg" "$rdir" "$s" "$now" "${MERGE_TURN_DRIVER_PID:-}" "${MERGE_TURN_DRIVER_FP:-}" > "$f.tmp.$$" \
       || ! mv -f "$f.tmp.$$" "$f"; then
      rm -f "$f.tmp.$$"; merge_turn__unlock "$rd"; return 1
    fi
    merge_turn__record "$rec" "$seg" "$rd" 줄섬 '' '' "$s"
    merge_turn__sweep_locked "$rd" "" "$seg"
  elif [ -n "${MERGE_TURN_DRIVER_PID:-}" ]; then
    merge_turn__set "$f" driver_pid "$MERGE_TURN_DRIVER_PID"
    merge_turn__set "$f" driver_fp "${MERGE_TURN_DRIVER_FP:-}"
  fi
  merge_turn__unlock "$rd"
  return 0
}

merge_turn_try() {
  # merge_turn_try <repo dir> <run-id> <run-dir> <segment> [<recorder>] — 0 when
  # this entry holds the turn, already or now: an empty turn is taken by the
  # front of the line. 1 otherwise, printing `기다림\t<ahead>\t<front key>` or
  # `줄 밖\t0\t`, or `차례 없음\t0\t` when the critical section cannot be had.
  # A turn already held is never taken from its holder, urgent or not.
  local rd=$1 id=$2 seg=$4 rec=${5:-} k hk hat front n now
  k="$id.$seg"
  merge_turn__ensure "$rd" || { printf '차례 없음\t0\t\n'; return 1; }
  merge_turn__lock "$rd" || { printf '차례 없음\t0\t\n'; return 1; }
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  merge_turn__holder "$rd" hk hat
  if [ "$hk" = "$k" ]; then merge_turn__unlock "$rd"; return 0; fi
  if [ ! -f "$rd/q/$k" ]; then merge_turn__unlock "$rd"; printf '줄 밖\t0\t\n'; return 1; fi
  front=$(merge_turn__order "$rd" "$hk" | sed -n '1p')
  if [ -z "$hk" ] && [ "$front" = "$k" ]; then
    now=$(merge_turn__now)
    if printf '%s\t%s\n' "$k" "$now" > "$rd/holder.tmp.$$" && mv -f "$rd/holder.tmp.$$" "$rd/holder"; then
      merge_turn__set "$rd/q/$k" ready ''
      merge_turn__record "$rec" "$seg" "$rd" 잡음 '' '' "$(merge_turn__field "$rd/q/$k" seq)"
      merge_turn__unlock "$rd"
      return 0
    fi
    rm -f "$rd/holder.tmp.$$"
    merge_turn__unlock "$rd"
    printf '차례 없음\t0\t\n'
    return 1
  fi
  n=$(merge_turn__order "$rd" "$hk" | awk -v k="$k" '$0 == k { print NR - 1; exit }')
  [ -n "$hk" ] && n=$(( ${n:-0} + 1 ))
  merge_turn__unlock "$rd"
  printf '기다림\t%s\t%s\n' "${n:-0}" "${hk:-$front}"
  return 1
}

merge_turn_release() {
  # merge_turn_release <repo dir> <run-id> <segment|*> <사유> [<recorder>] —
  # leave the turn and the line; `*` leaves every entry of the run. Ready again
  # later, the entry takes a new sequence number, so it stands at the back.
  # 1 when the critical section cannot be had.
  local rd=$1 id=$2 seg=$3 why=$4 rec=${5:-} f k s hk hat kseg
  [ -d "$rd" ] || return 0
  merge_turn__lock "$rd" || return 1
  merge_turn__sweep_locked "$rd" "$rec" "$seg"
  merge_turn__holder "$rd" hk hat
  for f in "$rd"/q/*; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.tmp.*) continue ;; esac
    [ "$(merge_turn__field "$f" run_id)" = "$id" ] || continue
    kseg=$(merge_turn__field "$f" seg)
    [ "$seg" = '*' ] || [ "$kseg" = "$seg" ] || continue
    s=$(merge_turn__field "$f" seq)
    rm -f "$f"
    [ "$k" = "$hk" ] && rm -f "$rd/holder"
    merge_turn__record "$rec" "$kseg" "$rd" 놓음 "$why" '' "${s:--}"
  done
  if [ -n "$hk" ] && [ ! -f "$rd/q/$hk" ] && [ "${hk%%.*}" = "$id" ]; then
    rm -f "$rd/holder"
  fi
  merge_turn__sweep_locked "$rd" "" "$seg"
  merge_turn__unlock "$rd"
  return 0
}

merge_turn_state() {
  # merge_turn_state <repo dir> <run-id> <segment> — `<상태>\t<ahead>\t<taken>`
  # with the state one of `쥠`, `잡을 수 있음`, `기다림`, `줄 밖`; `<taken>` is
  # the epoch the holder took the turn when this entry holds it, else empty.
  # READS ONLY: no critical section and no sweep, so an entry nobody swept yet
  # is shown as it stands. A reader that needs the sweep calls
  # `merge_turn_sweep` first.
  local rd=$1 k="$2.$3" hk hat front n
  if [ ! -d "$rd" ]; then printf '줄 밖\t0\t\n'; return 0; fi
  merge_turn__holder "$rd" hk hat
  if [ -n "$hk" ] && [ "$hk" = "$k" ]; then printf '쥠\t0\t%s\n' "$hat"; return 0; fi
  if [ ! -f "$rd/q/$k" ]; then printf '줄 밖\t0\t\n'; return 0; fi
  front=$(merge_turn__order "$rd" "$hk" | sed -n '1p')
  if [ -z "$hk" ] && [ "$front" = "$k" ]; then printf '잡을 수 있음\t0\t\n'; return 0; fi
  n=$(merge_turn__order "$rd" "$hk" | awk -v k="$k" '$0 == k { print NR - 1; exit }')
  [ -n "$hk" ] && n=$(( ${n:-0} + 1 ))
  printf '기다림\t%s\t\n' "${n:-0}"
}

merge_turn_sweep() {
  # merge_turn_sweep <repo dir> [<recorder>] [<caller segment>] — run the sweep
  # rules under the critical section. 1 when it cannot be had.
  local rd=$1
  [ -d "$rd" ] || return 0
  merge_turn__lock "$rd" || return 1
  merge_turn__sweep_locked "$rd" "${2:-}" "${3:--}"
  merge_turn__unlock "$rd"
  return 0
}

merge_turn_holds_any() {
  # merge_turn_holds_any <repo dir> <run-id> — the segment of <run-id> that
  # holds the turn, or 1 when the run holds none. Reads only.
  local rd=$1 hk hat
  [ -d "$rd" ] || return 1
  merge_turn__holder "$rd" hk hat
  [ -n "$hk" ] && [ "${hk%%.*}" = "$2" ] || return 1
  printf '%s' "${hk#*.}"
}
