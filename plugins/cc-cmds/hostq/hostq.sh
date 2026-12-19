#!/usr/bin/env bash
# Host test and build queue engine: one queue for every test and build run of
# this host, whatever repository, session or CI job starts it.
#
#   hostq.sh run [--kind 대화형|무인|ci] [--key <weight key>] [--weight <n>]
#                [--device <device key>] -- <argv...>
#   hostq.sh acquire --owner-pid <pid> [--kind ...] [--key ...] [--weight ...]
#                [--device ...]
#   hostq.sh release --owner-pid <pid>
#   hostq.sh cancel --run <run id> --ended <epoch seconds>
#   hostq.sh status
#
# `run` waits in the queue, runs argv under a lease with CC_HOSTQ_LEASE set to
# the lease name, and ends with argv's exit status. `acquire` waits the same
# way, writes a lease owned by the given pid and ends with 0; `release` removes
# that pid's leases. `status` prints the leases, the tickets and the bypass
# counts of the last 24 hours.
#
# Tickets and leases also carry `run=` and `stage=`, the pipeline run and stage
# (CC_PIPELINE_RUN_ID, CC_PIPELINE_STAGE_ID) that asked for them, or `-`.
# `cancel` stops what one run has in the queue when that run has ended: a
# waiting engine gets TERM and removes its own ticket; an admitted run's
# processes below the lease owner get TERM and, 10 seconds later, KILL. The
# owner itself is never signalled and no ticket or lease file is removed here:
# the engine, `release` or the reaping of dead owners does that. An entry
# without a stage is taken only when it arrived by the given end time, so what
# the run's router or seat queues after the end goes on. One `stage=<stage>`
# line goes to standard output right before the first signal of each entry that
# has a stage. The caller and its ancestors are left alone.
#
# An engine started by a stage also looks for `run-end-cancel` in
# CC_PIPELINE_RUN_DIR, which the gate writes before it calls `cancel`: after
# queueing, right before its command starts and right after, so an entry that
# slips past the scan does not run. It then ends with 143.
#
# A run nested in a live lease (its owner is this engine's ancestor) runs at
# once without a ticket; `acquire` nested so ends with 0 and writes no lease,
# with one `중첩` line. Tickets and leases carry `role=` (the classifier's role
# of argv: serve, client or -) and `top=` (the git top level of the working
# directory, or -); `acquire` writes `role=-`. A `client` run whose top level is
# known and no device joins a live `serve` lease of the same top level
# instead of queueing: it runs at once with one `붙음` line, and writes no
# ticket, lease or weight record, only `joins/<lease name>` (its pid and start
# time). One client at a time joins a lease; while that client lives, the next
# one queues. A `serve` lease counts toward no admission: it keeps its device,
# but neither its weight nor its presence holds back the next ticket, since a
# dev server lives for hours. Records without the two lines read as `-`.
#
# A run of 10 seconds or more leaves its measured weight in `weights/<weight
# key>`, and the worktrees of one repository share a command's key. The first
# line of that file is the weight, an integer; the second, `samples=<n> <n>...`,
# holds the last five measurements, oldest first, and the weight is the largest
# of them. A file without the second line reads as one measurement. A run that
# started or ended with load1 at or above the CPU count, or with a load that
# could not be read, measures low because it shared the CPUs: its weight is
# taken only when it is above the current one.
#
# The store is CC_HOSTQ_DIR, else ${XDG_STATE_HOME:-$HOME/.local/state}/
# cc-cmds/host-queue. Its `format` file reads `cc-hostq v1`; anything else, a
# store that cannot be made, or a lock not taken within 120 seconds is a broken
# queue, and the run goes ahead without a lease after one warning and one
# `고장 때 열림` line in bypass.log. Every file but bypass.log is written under
# a temporary name and moved into place; tickets, leases and a held lock are
# removed by renaming them first.
#
# Settings come from ~/.config/cc-cmds/host-queue.conf, read line by line and
# never sourced: HOSTQ_CAPACITY (CPU count), HOSTQ_LOAD_FACTOR (1.5),
# HOSTQ_SETTLE_SECS (15), HOSTQ_AGE_SECS (600), HOSTQ_DEFAULT_WEIGHT (4),
# HOSTQ_CI_WEIGHT (4), HOSTQ_LIGHT_WEIGHT (1), HOSTQ_DISABLE (0), and
# `ci-device` lines, which the runner hook reads. HOSTQ_DISABLE=1 in that file
# is the only switch that turns the queue off; no environment variable does.
#
# A run is light when its weight before the half-capacity cap is at most
# HOSTQ_LIGHT_WEIGHT; a command line made only of device operations (see
# classify.sh, HQ_V_DEVOP) weighs 1 until it has a measured weight. A light
# run needs room in the capacity and a free device, but neither the load check
# nor the settle time. It goes ahead of a heavy ticket blocked by load or the
# settle time, and of one blocked by capacity until that ticket has waited
# more than HOSTQ_AGE_SECS; then it waits behind it. Its admission does not
# write `last-admit`, so the settle time counts heavy admissions only.
#
# The variables HOSTQ_TEST_NOW, HOSTQ_TEST_LOAD1 and HOSTQ_TEST_NCPU (a value,
# or a file holding one), HOSTQ_TEST_POLL and HOSTQ_TEST_LOCK_SECS stand in for
# the clock, the load, the CPU count, the 2-second poll and the 120-second lock
# limit; only the test suite sets them.

HQ_FORMAT="cc-hostq v1"
HQ_SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HQ_HAVE_CLASSIFY=0
if [ -r "$HQ_SELF_DIR/classify.sh" ]; then
  # shellcheck source=classify.sh
  . "$HQ_SELF_DIR/classify.sh" && HQ_HAVE_CLASSIFY=1
fi
HQ_DIR=${CC_HOSTQ_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/host-queue}
HQ_CONF="$HOME/.config/cc-cmds/host-queue.conf"
HQ_TICKET=""
HQ_LEASE=""
HQ_LOCKED=0
HQ_TOKEN=""
HQ_SEQ=0
HQ_CHILD=""
HQ_PENDING=""
HQ_SIGGED=0

hq_msg() {
  printf 'hostq: %s\n' "$1" >&2
}

# A test stand-in: the value of variable $1, or the content of the file it
# names. Empty when unset.
hq_stand_in() {
  local v=$1
  [ -n "$v" ] || return 0
  if [ -f "$v" ]; then
    IFS= read -r v < "$v" 2>/dev/null || true
  fi
  printf '%s' "$v"
}

hq_now() {
  local v
  v=$(hq_stand_in "${HOSTQ_TEST_NOW:-}")
  case "$v" in ''|*[!0-9]*) date +%s ;; *) printf '%s' "$v" ;; esac
}

hq_ncpu() {
  local c
  c=$(hq_stand_in "${HOSTQ_TEST_NCPU:-}")
  [ -n "$c" ] || c=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
  case "$c" in ''|*[!0-9]*) c=4 ;; esac
  [ "${#c}" -le 6 ] && [ "$((10#$c))" -ge 1 ] || c=4
  printf '%s' "$((10#$c))"
}

# The 1-minute load average; empty when it cannot be read.
hq_load1() {
  local v out
  v=$(hq_stand_in "${HOSTQ_TEST_LOAD1:-}")
  if [ -z "$v" ]; then
    if out=$(sysctl -n vm.loadavg 2>/dev/null) && [ -n "$out" ]; then
      # shellcheck disable=SC2086
      set -- $out
      [ "${1:-}" != "{" ] || shift
      v=${1:-}
    elif [ -r /proc/loadavg ]; then
      read -r v _ < /proc/loadavg
    else
      out=$(uptime 2>/dev/null)
      v=${out##*load average*: }
      v=${v%%[, ]*}
    fi
  fi
  case "$v" in ''|*[!0-9.]*) v="" ;; esac
  printf '%s' "$v"
}

hq_poll() {
  local v=${HOSTQ_TEST_POLL:-}
  case "$v" in ''|*[!0-9.]*) v=2 ;; esac
  printf '%s' "$v"
}

# The start time of pid $1 as one line, in the C locale; nothing when it is gone.
hq_fp() {
  local out
  out=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null) || return 0
  # shellcheck disable=SC2086
  set -- $out
  printf '%s' "$*"
}

hq_sha() {
  [ -f "$1" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    openssl dgst -sha256 -r "$1" | awk '{print $1}'
  fi
}

# --- settings --------------------------------------------------------------------------

hq_conf_load() {
  local line key val n=0 why
  C_CAPACITY=$(hq_ncpu)
  C_LOAD_FACTOR=1.5
  C_SETTLE_SECS=15
  C_AGE_SECS=600
  C_DEFAULT_WEIGHT=4
  C_CI_WEIGHT=4
  C_LIGHT_WEIGHT=1
  C_DISABLE=0
  C_CI_DEVICES=""
  [ -r "$HQ_CONF" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac
    why=""
    case "$line" in
      ci-device[[:space:]]*)
        # shellcheck disable=SC2086
        set -f
        # shellcheck disable=SC2086
        set -- $line
        set +f
        if [ "$#" -eq 5 ]; then
          C_CI_DEVICES="$C_CI_DEVICES$2 $3 $4 $5
"
        else
          why="ci-device 줄은 저장소·워크플로·잡 glob 과 장치 키 넷을 받는다"
        fi
        ;;
      HOSTQ_*=*)
        key=${line%%=*}
        val=${line#*=}
        case "$key" in
          HOSTQ_LOAD_FACTOR)
            if [[ "$val" =~ ^[0-9]+(\.[0-9]+)?$ ]] && awk -v v="$val" 'BEGIN{exit !(v > 0)}'; then
              C_LOAD_FACTOR=$val
            else
              why="${key} 는 0 보다 큰 소수여야 한다"
            fi
            ;;
          HOSTQ_DISABLE)
            case "$val" in 0|1) C_DISABLE=$val ;; *) why="${key} 는 0 또는 1 이어야 한다" ;; esac
            ;;
          HOSTQ_CAPACITY|HOSTQ_SETTLE_SECS|HOSTQ_AGE_SECS|HOSTQ_DEFAULT_WEIGHT|HOSTQ_CI_WEIGHT|HOSTQ_LIGHT_WEIGHT)
            case "$val" in
              ''|*[!0-9]*) why="${key} 는 1 이상의 정수여야 한다" ;;
              *)
                if [ "${#val}" -le 7 ] && [ "$((10#$val))" -ge 1 ]; then
                  eval "C_${key#HOSTQ_}=$((10#$val))"
                else
                  why="${key} 는 1 이상의 정수여야 한다"
                fi
                ;;
            esac
            ;;
          *) why="알 수 없는 키 ${key}" ;;
        esac
        ;;
      *) why="꼴이 맞지 않는 줄" ;;
    esac
    [ -z "$why" ] || hq_msg "경고 — 설정 ${HQ_CONF} ${n}줄을 무시한다: ${why}"
  done < "$HQ_CONF"
  return 0
}

# --- the store --------------------------------------------------------------------------

# Writes $2 and a newline to file $1 under a temporary name, then moves it in.
hq_put() {
  local tmp
  tmp=$(mktemp "${1%/*}/.tmp.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$2" > "$tmp" && mv -f "$tmp" "$1"; then return 0; fi
  rm -f "$tmp"
  return 1
}

# Removes $1 by renaming it out of the way first. 1 when someone else took it.
hq_rm() {
  local g
  g="${1%/*}/.gone.${1##*/}.$$.$RANDOM"
  mv "$1" "$g" 2>/dev/null || return 1
  rm -rf "$g"
}

# Appends one `<epoch><TAB><kind><TAB><detail>` line to bypass.log.
hq_bypass() {
  local d=${2//[$'\t\n']/ }
  [ -d "$HQ_DIR" ] || return 0
  printf '%s\t%s\t%s\n' "$(hq_now)" "$1" "$d" >> "$HQ_DIR/bypass.log" 2>/dev/null || true
}

# 0 when the store is usable; else HQ_BROKEN says why.
hq_store_init() {
  local v=""
  HQ_BROKEN=""
  if ! mkdir -p "$HQ_DIR/tickets" "$HQ_DIR/leases" "$HQ_DIR/weights" 2>/dev/null; then
    HQ_BROKEN="저장소를 만들 수 없음(${HQ_DIR})"
    return 1
  fi
  if [ ! -e "$HQ_DIR/format" ] && ! hq_put "$HQ_DIR/format" "$HQ_FORMAT"; then
    HQ_BROKEN="format 을 쓸 수 없음(${HQ_DIR})"
    return 1
  fi
  IFS= read -r v < "$HQ_DIR/format" 2>/dev/null || true
  if [ "$v" != "$HQ_FORMAT" ]; then
    HQ_BROKEN="format 이 ${HQ_FORMAT} 가 아님(${v:-빈 값})"
    return 1
  fi
  return 0
}

hq_open_broken() {
  hq_msg "경고 — 큐 고장(${HQ_BROKEN}), 리스 없이 실행한다"
  hq_bypass "고장 때 열림" "$HQ_BROKEN"
}

# The lock is the directory `lock`, held by the engine whose token, the empty
# directory `lock/t.<pid>.<start time>`, is the only one in it; `lock/owner`
# says the same for a reader. A dead holder's lock is taken over by renaming
# its token to one's own. The rename fails when the token is gone, so a verdict
# that went stale while another engine took the lock over harms nobody.

# 0 when the process with pid $1 and start time $2 (spaces as `_`) is gone.
# When ps gives no start time, the pid alone decides.
hq_holder_gone() {
  local cur
  cur=$(hq_fp "$1")
  if [ -n "$cur" ] && [ -n "$2" ]; then
    [ "${cur// /_}" != "$2" ]
  else
    ! kill -0 "$1" 2>/dev/null
  fi
}

# 0 when this engine's token is the only one in the lock, which it then holds.
# Else the token is withdrawn. Every engine looks only after placing its token,
# so of two that meet in one lock the later one always sees the other.
hq_lock_settle() {
  local f own="$HQ_DIR/lock/$HQ_TOKEN"
  for f in "$HQ_DIR"/lock/t.*; do
    if [ "$f" != "$own" ]; then
      rmdir "$own" 2>/dev/null
      return 1
    fi
  done
  # A holder freeing the lock meanwhile took this token away with it.
  [ -d "$own" ] || return 1
  HQ_LOCKED=1
  hq_put "$HQ_DIR/lock/owner" "$$ $HQ_MY_FP" || true
  return 0
}

hq_lock() {
  local start limit f id seen miss=0
  limit=${HOSTQ_TEST_LOCK_SECS:-120}
  case "$limit" in ''|*[!0-9]*) limit=120 ;; esac
  HQ_TOKEN="t.$$.${HQ_MY_FP// /_}"
  start=$(date +%s)
  while :; do
    if mkdir "$HQ_DIR/lock" 2>/dev/null; then
      miss=0
      if mkdir "$HQ_DIR/lock/$HQ_TOKEN" 2>/dev/null; then
        if hq_lock_settle; then return 0; fi
      else
        rmdir "$HQ_DIR/lock" 2>/dev/null
      fi
    else
      seen=0
      for f in "$HQ_DIR"/lock/t.*; do
        [ -d "$f" ] || continue
        seen=1
        id=${f##*/t.}
        if hq_holder_gone "${id%%.*}" "${id#*.}" && mv "$f" "$HQ_DIR/lock/$HQ_TOKEN" 2>/dev/null; then
          if hq_lock_settle; then return 0; fi
          break
        fi
      done
      if [ "$seen" = 1 ] || [ ! -d "$HQ_DIR/lock" ]; then
        miss=0
      else
        # No token for 5 seconds: its maker died before placing one. rmdir
        # leaves a lock that has got a token meanwhile alone.
        miss=$((miss + 1))
        if [ "$miss" -ge 25 ]; then
          rm -f "$HQ_DIR/lock/owner" "$HQ_DIR"/lock/.tmp.*
          rmdir "$HQ_DIR/lock" 2>/dev/null
          miss=0
        fi
      fi
    fi
    if [ $(($(date +%s) - start)) -ge "$limit" ]; then
      HQ_BROKEN="잠금을 ${limit}초 안에 잡지 못함"
      return 1
    fi
    sleep 0.2
  done
}

hq_unlock() {
  [ "$HQ_LOCKED" = 1 ] || return 0
  HQ_LOCKED=0
  [ -d "$HQ_DIR/lock/$HQ_TOKEN" ] || return 0
  hq_rm "$HQ_DIR/lock"
}

# Reads ticket or lease $1 into the R_ variables; fields it does not know are
# ignored. 1 when the file is gone.
hq_rec_read() {
  local line
  R_pid=""; R_fp=""; R_weight=""; R_device=""; R_kind=""; R_key=""; R_cmd=""; R_arrived=""; R_admitted=""; R_light=""
  R_role=""; R_top=""; R_run=""; R_stage=""
  [ -f "$1" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      role=*) R_role=${line#role=} ;;
      top=*) R_top=${line#top=} ;;
      run=*) R_run=${line#run=} ;;
      stage=*) R_stage=${line#stage=} ;;
      pid=*) R_pid=${line#pid=} ;;
      light=*) R_light=${line#light=} ;;
      fp=*) R_fp=${line#fp=} ;;
      weight=*) R_weight=${line#weight=} ;;
      device=*) R_device=${line#device=} ;;
      kind=*) R_kind=${line#kind=} ;;
      key=*) R_key=${line#key=} ;;
      cmd=*) R_cmd=${line#cmd=} ;;
      arrived=*) R_arrived=${line#arrived=} ;;
      admitted=*) R_admitted=${line#admitted=} ;;
    esac
  done 2>/dev/null < "$1" || return 1
  case "$R_weight" in ''|*[!0-9]*) R_weight=1 ;; esac
  case "$R_arrived" in ''|*[!0-9]*) R_arrived=0 ;; esac
  # A ticket without the line, written by an older engine, is heavy.
  [ "$R_light" = 1 ] || R_light=0
  [ -n "$R_run" ] || R_run=-
  [ -n "$R_stage" ] || R_stage=-
  return 0
}

# The entry files among $1 whose processes are gone, judged against one ps of
# the whole host. $1 holds "<file><TAB><pid><TAB><start time>" lines and one
# "<file><TAB><TAB>" line per file. 1 with nothing printed when ps came back
# empty.
hq_dead_entries() {
  local snap
  snap=$(LC_ALL=C ps -A -o pid=,lstart= 2>/dev/null)
  [ -n "$snap" ] || return 1
  printf '%s\n--\n%s' "$snap" "$1" | awk -F '\t' '
    function words(s,    a, n, i, v) {
      n = split(s, a, " ")
      v = ""
      for (i = 1; i <= n; i++) v = v (i > 1 ? " " : "") a[i]
      return v
    }
    !sep {
      if ($0 == "--") { sep = 1; next }
      p = $0
      sub(/^ +/, "", p)
      q = p
      sub(/ .*$/, "", p)
      sub(/^[^ ]+/, "", q)
      fp[p] = words(q)
      next
    }
    $1 != "" {
      if (!($1 in st)) { st[$1] = 0; ord[++k] = $1 }
      v = words($3)
      if ($2 != "" && v != "" && ($2 in fp) && fp[$2] == v) st[$1] = 1
    }
    END { for (i = 1; i <= k; i++) if (!st[ord[i]]) print ord[i] }
  '
}

# Removes the tickets and leases whose owners are gone, each with a
# `거둔 표` line in bypass.log.
hq_reap() {
  local f ents="" files="" dead n=0 tab=$'\t' nl=$'\n'
  for f in "$HQ_DIR"/tickets/[ab]-* "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    ents="$ents$f$tab$R_pid$tab$R_fp$nl$f$tab$tab$nl"
    files="$files$f$nl"
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || return 0
  if ! dead=$(hq_dead_entries "$ents"); then
    dead=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      hq_rec_read "$f" || continue
      [ -n "$R_pid" ] && [ -n "$R_fp" ] && [ "$(hq_fp "$R_pid")" = "$R_fp" ] || dead="$dead$f$nl"
    done <<EOF
$files
EOF
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if hq_rm "$f"; then
      hq_bypass "거둔 표" "${f#"$HQ_DIR"/}"
    fi
  done <<EOF
$dead
EOF
  return 0
}

# 0 when $1 and $2, each one device key or several joined by commas, claim a
# device in common; `device:<p>:*` claims every device of platform <p>.
hq_dev_clash() {
  local as="$1," bs a b
  while [ -n "$as" ]; do
    a=${as%%,*}
    as=${as#*,}
    [ -n "$a" ] && [ "$a" != - ] || continue
    bs="$2,"
    while [ -n "$bs" ]; do
      b=${bs%%,*}
      bs=${bs#*,}
      [ -n "$b" ] && [ "$b" != - ] || continue
      [ "$a" != "$b" ] || return 0
      case "$a" in device:*:\*) case "$b" in "${a%\*}"*) return 0 ;; esac ;; esac
      case "$b" in device:*:\*) case "$a" in "${b%\*}"*) return 0 ;; esac ;; esac
    done
  done
  return 1
}

# 0 when a live lease's owner is this engine or one of its ancestors: the run
# is nested in a run the queue already admitted. CC_HOSTQ_LEASE only names the
# lease to look at first.
hq_nested() {
  local chain f nl=$'\n'
  local -a cand=()
  chain=$(LC_ALL=C ps -A -o pid=,ppid= 2>/dev/null | awk -v me="$$" '
    { p[$1] = $2 }
    END { x = me; n = 0; while (x != "" && n < 2000) { print x; if (x == 1 || x == 0) break; x = p[x]; n++ } }')
  [ -n "$chain" ] || return 1
  if [ -n "${CC_HOSTQ_LEASE:-}" ]; then cand+=("$HQ_DIR/leases/${CC_HOSTQ_LEASE##*/}"); fi
  cand+=("$HQ_DIR"/leases/[ab]-*)
  for f in "${cand[@]}"; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    [ -n "$R_pid" ] || continue
    case "$nl$chain$nl" in
      *"$nl$R_pid$nl"*)
        if [ "$(hq_fp "$R_pid")" = "$R_fp" ]; then return 0; fi
        ;;
    esac
  done
  return 1
}

# --- weights -----------------------------------------------------------------------------

hq_weight_file() {
  printf '%s/weights/%s' "$HQ_DIR" "${1//\//%2F}"
}

# Sets HQ_WEIGHT for kind $1, weight key $2, given weight $3, declared weight
# $4 and command default weight $5: the given weight, the CI weight for a CI
# job, the declared weight, the measured weight, the command default, else the
# default; capped at half the capacity, rounded up. HQ_LIGHT is 1 when the
# weight before the cap is at most C_LIGHT_WEIGHT, else 0.
hq_weight_pick() {
  local w="" f half
  if [ -n "$3" ]; then
    w=$3
  elif [ "$1" = ci ]; then
    w=$C_CI_WEIGHT
  elif [ -n "$4" ]; then
    w=$4
  elif [ -n "$2" ]; then
    f=$(hq_weight_file "$2")
    if [ -r "$f" ]; then IFS= read -r w < "$f" 2>/dev/null || true; fi
  fi
  case "$w" in ''|*[!0-9]*) w=${5:-} ;; esac
  case "$w" in ''|*[!0-9]*) w=$C_DEFAULT_WEIGHT ;; esac
  HQ_LIGHT=0
  if [ "${#w}" -le 6 ] && [ "$((10#$w))" -le "$C_LIGHT_WEIGHT" ]; then HQ_LIGHT=1; fi
  [ "${#w}" -le 6 ] || w=$C_CAPACITY
  w=$((10#$w))
  half=$(((C_CAPACITY + 1) / 2))
  [ "$w" -le "$half" ] || w=$half
  [ "$w" -ge 1 ] || w=1
  HQ_WEIGHT=$w
}

# The milliseconds of one `times` line (`0m1.250s 0m0.375s`).
hq_times_ms() {
  local tok m s whole frac total=0
  for tok in $1; do
    case "$tok" in *m*s) ;; *) return 1 ;; esac
    m="${tok%%m*}"
    s="${tok#*m}"
    s="${s%s}"
    s="${s/,/.}"
    whole="${s%%.*}"
    frac=""
    case "$s" in *.*) frac="${s#*.}" ;; esac
    frac="${frac}000"
    frac="${frac:0:3}"
    case "$m$whole$frac" in ''|*[!0-9]*) return 1 ;; esac
    [ -n "$m" ] && [ -n "$whole" ] || return 1
    total=$((total + 10#$m * 60000 + 10#$whole * 1000 + 10#$frac))
  done
  printf '%s' "$total"
}

# The weight of a run that used $1 CPU milliseconds over $2 wall seconds:
# max(1, ceil(CPU / wall - 0.25)). Nothing under 10 wall seconds.
hq_weight_calc() {
  local x d w
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  [ "$2" -ge 10 ] || return 0
  x=$((4 * $1 - 1000 * $2))
  d=$((4000 * $2))
  if [ "$x" -le 0 ]; then
    w=1
  else
    w=$(((x + d - 1) / d))
    [ "$w" -ge 1 ] || w=1
  fi
  printf '%s' "$w"
}

# 0 when load1 $1 shows the CPUs were shared: at or above the CPU count, or
# unknown.
hq_load_shared() {
  [ -n "$1" ] || return 0
  ! awk -v l="$1" -v n="$(hq_ncpu)" 'BEGIN { exit !(l + 0 < n + 0) }'
}

# Records measured weight $2 of weight key $1, whose run started at load1 $3
# and ended at load1 $4: the file keeps the last five measurements and their
# maximum, as the header says. Two runs of one key that end together may lose
# one of the two measurements.
hq_weight_note() {
  local f cur="" line="" tok max=0
  local -a toks=() keep=()
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  f=$(hq_weight_file "$1")
  if [ -r "$f" ]; then
    { IFS= read -r cur; IFS= read -r line; } 2>/dev/null < "$f" || true
  fi
  case "$cur" in *[!0-9]*) cur="" ;; esac
  [ "${#cur}" -le 6 ] || cur=""
  if hq_load_shared "$3" || hq_load_shared "$4"; then
    [ "$2" -gt "${cur:-$C_DEFAULT_WEIGHT}" ] || return 0
  fi
  case "$line" in
    samples=*) IFS=' ' read -r -a toks <<< "${line#samples=}" ;;
    *) toks=("$cur") ;;
  esac
  for tok in ${toks[@]+"${toks[@]}"} "$2"; do
    case "$tok" in ''|*[!0-9]*) continue ;; esac
    [ "${#tok}" -le 6 ] || continue
    keep+=("$((10#$tok))")
  done
  [ "${#keep[@]}" -gt 0 ] || return 0
  [ "${#keep[@]}" -le 5 ] || keep=("${keep[@]:${#keep[@]}-5}")
  for tok in "${keep[@]}"; do
    [ "$tok" -le "$max" ] || max=$tok
  done
  local IFS=' '
  hq_put "$f" "$max
samples=${keep[*]}"
}

# Sets HQ_CMS to the children CPU milliseconds of this shell so far (empty when
# unknown). Called in this shell, never in a command substitution: a subshell
# has no children of its own to report.
hq_child_ms() {
  local tf l1="" l2=""
  HQ_CMS=""
  tf=$(mktemp "${TMPDIR:-/tmp}/cc-hostq-times.XXXXXX" 2>/dev/null) || return 0
  times > "$tf"
  { IFS= read -r l1; IFS= read -r l2; } < "$tf"
  rm -f "$tf"
  : "$l1"
  HQ_CMS=$(hq_times_ms "$l2") || HQ_CMS=""
}

# --- admission ----------------------------------------------------------------------------

# Puts this engine's ticket: kind $1, weight $2, device $3, weight key $4,
# command summary $5, light $6 (1 or 0), role HQ_ROLE, top level HQ_RTOP and the
# pipeline run and stage of the environment. The ticket's owner is this engine.
hq_ticket_put() {
  local now grade name
  now=$(hq_now)
  [ -n "${HQ_ARRIVED:-}" ] || HQ_ARRIVED=$now
  grade=b
  [ "$1" != 대화형 ] || grade=a
  if [ -z "$HQ_TICKET" ]; then
    HQ_SEQ=$((HQ_SEQ + 1))
    name=$(printf '%s-%010d-%010d-%06d' "$grade" "$HQ_ARRIVED" "$$" "$HQ_SEQ")
  else
    name=$HQ_TICKET
  fi
  HQ_T_BODY="pid=$$
fp=$HQ_MY_FP
weight=$2
device=${3:--}
kind=$1
key=$4
cmd=$5
arrived=$HQ_ARRIVED
light=${6:-0}
role=${HQ_ROLE:--}
top=${HQ_RTOP:--}
run=${CC_PIPELINE_RUN_ID:--}
stage=${CC_PIPELINE_STAGE_ID:--}"
  hq_put "$HQ_DIR/tickets/$name" "$HQ_T_BODY" || return 1
  HQ_TICKET=$name
}

# 0 when the load is below the factor times the CPU count, or cannot be read.
hq_load_ok() {
  local l
  l=$(hq_load1)
  [ -n "$l" ] || return 0
  awk -v l="$l" -v f="$C_LOAD_FACTOR" -v n="$(hq_ncpu)" 'BEGIN { exit !(l + 0 < f * n) }'
}

hq_settle_ok() {
  local last=""
  [ -f "$HQ_DIR/last-admit" ] || return 0
  IFS= read -r last < "$HQ_DIR/last-admit" 2>/dev/null || true
  case "$last" in ''|*[!0-9]*) return 0 ;; esac
  [ $(($1 - last)) -ge "$C_SETTLE_SECS" ]
}

# One admission decision, under the lock. 0 when this engine's ticket was
# admitted: the lease is written (owner HQ_LEASE_PID) and the ticket removed.
# Sets HQ_AHEAD and HQ_USED for the progress line.
#
# Tickets are taken in order. A heavy ticket behind a blocked one waits; a
# light one is judged on capacity alone, except behind a heavy ticket that has
# been blocked by capacity for more than C_AGE_SECS since it arrived.
hq_try_admit() {
  local now f nl=$'\n' used=0 nlease=0 ldevs="" lines="" sorted eg arr name w d lt cand="" ahead=0 mine_seen=0 o
  local blocked=0 guard=0 fits
  now=$(hq_now)
  hq_reap
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    ldevs="$ldevs$R_device$nl"
    [ "$R_role" != serve ] || continue
    used=$((used + R_weight))
    nlease=$((nlease + 1))
  done
  if [ ! -f "$HQ_DIR/tickets/$HQ_TICKET" ]; then
    hq_put "$HQ_DIR/tickets/$HQ_TICKET" "$HQ_T_BODY" || return 1
  fi
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    name=${f##*/}
    eg=${name:0:1}
    if [ "$eg" = b ] && [ $((now - R_arrived)) -gt "$C_AGE_SECS" ]; then eg=a; fi
    # The device is the last field: `read` hands it the rest of the line, so a
    # device key with a space (a simulator name) stays whole.
    lines="$lines$eg $R_arrived $name $R_weight $R_light ${R_device:--}$nl"
  done
  sorted=$(printf '%s' "$lines" | LC_ALL=C sort -k1,1 -k2,2n -k3,3)
  HQ_USED=$used
  while read -r eg arr name w lt d; do
    [ -n "$name" ] || continue
    if [ "$name" = "$HQ_TICKET" ]; then mine_seen=1; fi
    [ "$mine_seen" = 1 ] || ahead=$((ahead + 1))
    [ -z "$cand" ] || continue
    o=""
    while IFS= read -r o; do
      [ -n "$o" ] || continue
      if hq_dev_clash "$d" "$o"; then o=clash; break; fi
    done <<EOF
$ldevs
EOF
    [ "$o" != clash ] || continue
    if [ "$nlease" -eq 0 ]; then
      cand=$name
      continue
    fi
    fits=0
    [ $((used + w)) -gt "$C_CAPACITY" ] || fits=1
    if [ "$lt" = 1 ]; then
      [ "$guard" = 0 ] || continue
      if [ "$fits" = 1 ]; then cand=$name; else blocked=1; fi
    else
      [ "$blocked" = 0 ] || continue
      if [ "$fits" = 1 ] && hq_settle_ok "$now" && hq_load_ok; then
        cand=$name
      else
        blocked=1
        if [ "$fits" = 0 ] && [ $((now - arr)) -gt "$C_AGE_SECS" ]; then guard=1; fi
      fi
    fi
  done <<EOF
$sorted
EOF
  HQ_AHEAD=$ahead
  [ "$cand" = "$HQ_TICKET" ] || return 1
  hq_rec_read "$HQ_DIR/tickets/$HQ_TICKET" || return 1
  if ! hq_put "$HQ_DIR/leases/$HQ_TICKET" "pid=$HQ_LEASE_PID
fp=$HQ_LEASE_FP
weight=$R_weight
device=${R_device:--}
kind=$R_kind
key=$R_key
cmd=$R_cmd
arrived=$R_arrived
admitted=$now
role=${R_role:--}
top=${R_top:--}
run=$R_run
stage=$R_stage"; then
    return 1
  fi
  HQ_LEASE=$HQ_TICKET
  hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  HQ_TICKET=""
  # The settle time waits for an admitted run's load to show; a light run has none.
  [ "$R_light" = 1 ] || hq_put "$HQ_DIR/last-admit" "$now" || true
  return 0
}

hq_on_wait_signal() {
  hq_unlock
  [ -z "$HQ_TICKET" ] || hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  [ -z "$HQ_LEASE" ] || hq_rm "$HQ_DIR/leases/$HQ_LEASE" || true
  exit $((128 + $1))
}

# Waits until this engine's ticket is admitted, printing the progress line
# every 60 seconds. 0 when admitted, 2 when the queue broke on the way.
hq_wait() {
  local start now last poll
  poll=$(hq_poll)
  start=$(hq_now)
  last=$start
  while :; do
    hq_lock || return 2
    if hq_try_admit; then
      hq_unlock
      return 0
    fi
    hq_unlock
    now=$(hq_now)
    if [ $((now - last)) -ge 60 ]; then
      hq_msg "대기 $((now - start))초 — 앞 ${HQ_AHEAD}개 · 사용 무게 ${HQ_USED}/${C_CAPACITY} · load1 $(hq_load1)"
      last=$now
    fi
    sleep "$poll"
  done
}

# --- subcommands ---------------------------------------------------------------------------

hq_usage() {
  hq_msg "사용법 — hostq.sh run [--kind 대화형|무인|ci] [--key <키>] [--weight <n>] [--device <장치 키>] -- <명령…> | acquire --owner-pid <pid> [같은 선택] | release --owner-pid <pid> | cancel --run <런 id> --ended <epoch 초> | status"
  exit 2
}

# Reads the shared options into O_ variables; O_REST is the count consumed.
hq_parse_opts() {
  O_KIND=""; O_KEY=""; O_WEIGHT=""; O_DEVICE=""; O_OWNER=""; O_REST=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --kind) [ "$#" -ge 2 ] || hq_usage; O_KIND=$2; shift 2; O_REST=$((O_REST + 2)) ;;
      --key) [ "$#" -ge 2 ] || hq_usage; O_KEY=$2; shift 2; O_REST=$((O_REST + 2)) ;;
      --weight) [ "$#" -ge 2 ] || hq_usage; O_WEIGHT=$2; shift 2; O_REST=$((O_REST + 2)) ;;
      --device) [ "$#" -ge 2 ] || hq_usage; O_DEVICE=$2; shift 2; O_REST=$((O_REST + 2)) ;;
      --owner-pid) [ "$#" -ge 2 ] || hq_usage; O_OWNER=$2; shift 2; O_REST=$((O_REST + 2)) ;;
      --) O_REST=$((O_REST + 1)); return 0 ;;
      *) hq_usage ;;
    esac
  done
  return 0
}

hq_check_opts() {
  case "$O_KIND" in ''|대화형|무인|ci) ;; *) hq_usage ;; esac
  case "$O_WEIGHT" in '') ;; *[!0-9]*) hq_usage ;; esac
  if [ -z "$O_KIND" ]; then
    if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then O_KIND=무인
    elif [ -n "${GITHUB_ACTIONS:-}" ]; then O_KIND=ci
    else O_KIND=대화형
    fi
  fi
}

# Derives the role (HQ_ROLE), the top level (HQ_RTOP) and the command default
# weight (HQ_CMD_WEIGHT) of argv "$@" whatever the options say, then the weight
# key, the declared weight and the device for whatever the options did not give.
hq_derive() {
  local v k d IFS=' '
  HQ_DECL_WEIGHT=""
  HQ_CMD_WEIGHT=""
  HQ_ROLE=""
  HQ_RTOP=-
  if [ "$HQ_HAVE_CLASSIFY" = 1 ]; then
    if hq_toplevel "$PWD"; then HQ_RTOP=${HQ_TOP//$'\n'/%0A}; fi
    HQ_V=pass
    HQ_V_ROLE=""
    HQ_V_DEVOP=""
    hq_classify_argv "$PWD" "$@" > /dev/null
    # The command default weight is set whatever the options gave: the gate
    # always passes --key, and --device whenever the act has a device.
    case "$HQ_V" in
      queued\ *)
        HQ_ROLE=$HQ_V_ROLE
        [ "${HQ_V_DEVOP:-}" != 1 ] || HQ_CMD_WEIGHT=1
        ;;
    esac
  fi
  if [ -n "$O_KEY" ] && [ -n "$O_DEVICE" ]; then return 0; fi
  if [ "$HQ_HAVE_CLASSIFY" = 1 ]; then
    case "$HQ_V" in
      queued\ *)
        read -r v k d <<EOF
$HQ_V
EOF
        : "$v"
        [ -n "$O_KEY" ] || O_KEY=$k
        [ -n "$O_DEVICE" ] || { [ "$d" = - ] || O_DEVICE=$d; }
        HQ_DECL_WEIGHT=$HQ_V_WEIGHT
        ;;
      *)
        if [ -z "$O_KEY" ]; then
          hq_toplevel "$PWD" || true
          hq_key "$HQ_TOP" "$*"
          O_KEY=$HQ_KEY
        fi
        ;;
    esac
  elif [ -z "$O_KEY" ]; then
    O_KEY=$*
    O_KEY=${O_KEY//[ ]/%20}
  fi
  return 0
}

# 0 when this run is a `client` with a known top level and no device, a
# `serve` lease of the same top level is live (its owner's pid and start time
# match) and no live client has joined it; the join is then written as
# `joins/<lease name>` and the lease's name is in HQ_JOIN. Join records whose
# lease is gone are removed on the way. Called under the lock.
hq_serve_lease() {
  local f j
  HQ_JOIN=""
  [ "$HQ_ROLE" = client ] && [ -n "$HQ_RTOP" ] && [ "$HQ_RTOP" != - ] || return 1
  [ -z "$O_DEVICE" ] || return 1
  for j in "$HQ_DIR"/joins/[ab]-*; do
    [ -f "$j" ] || continue
    [ -f "$HQ_DIR/leases/${j##*/}" ] || hq_rm "$j" || true
  done
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    [ "$R_role" = serve ] && [ "$R_top" = "$HQ_RTOP" ] || continue
    [ -n "$R_pid" ] && [ -n "$R_fp" ] || continue
    [ "$(hq_fp "$R_pid")" = "$R_fp" ] || continue
    j="$HQ_DIR/joins/${f##*/}"
    if hq_rec_read "$j" && [ -n "$R_pid" ] && [ -n "$R_fp" ] && [ "$(hq_fp "$R_pid")" = "$R_fp" ]; then
      continue
    fi
    mkdir -p "$HQ_DIR/joins" 2>/dev/null || return 1
    hq_put "$j" "pid=$$
fp=$HQ_MY_FP" || return 1
    HQ_JOIN=${f##*/}
    return 0
  done
  return 1
}

hq_summary() {
  local IFS=' ' s
  s="$*"
  s=${s//[$'\t\n']/ }
  printf '%s' "${s:0:200}"
}

# 0 when a stage started this engine and its run has been ended and is being
# cleared from the queue. An engine without a stage never asks: the router's and
# the seat's work after the end goes on.
hq_run_cancelled() {
  [ -n "${CC_PIPELINE_STAGE_ID:-}" ] && [ -n "${CC_PIPELINE_RUN_DIR:-}" ] || return 1
  [ -e "$CC_PIPELINE_RUN_DIR/run-end-cancel" ]
}

# Ends with 143, as a waiting engine does on TERM, when hq_run_cancelled.
hq_stop_if_cancelled() {
  hq_run_cancelled || return 0
  hq_msg "런이 끝나 실행하지 않는다 — ${CC_PIPELINE_RUN_ID:--}"
  hq_on_wait_signal 15
}

# Enqueues and waits; 0 admitted, 2 broken (the caller runs without a lease).
hq_enqueue_wait() {
  hq_weight_pick "$O_KIND" "$O_KEY" "$O_WEIGHT" "$HQ_DECL_WEIGHT" "${HQ_CMD_WEIGHT:-}"
  trap 'hq_on_wait_signal 2' INT
  trap 'hq_on_wait_signal 15' TERM
  trap 'hq_on_wait_signal 1' HUP
  if ! hq_lock; then return 2; fi
  if ! hq_ticket_put "$O_KIND" "$HQ_WEIGHT" "$O_DEVICE" "$O_KEY" "$1" "$HQ_LIGHT"; then
    hq_unlock
    HQ_BROKEN="표를 쓸 수 없음(${HQ_DIR})"
    return 2
  fi
  hq_unlock
  hq_stop_if_cancelled
  hq_wait
}

# Passes signal $1 to the command; one that comes before the command started
# is kept in HQ_PENDING and passed as soon as it has.
hq_forward() {
  HQ_SIGGED=1
  if [ -n "$HQ_CHILD" ]; then
    kill "-$1" "$HQ_CHILD" 2>/dev/null || true
  else
    HQ_PENDING=$1
  fi
}

hq_cmd_run() {
  local rc t0 t1 c0 c1 l0 w
  hq_parse_opts "$@"
  shift "$O_REST"
  [ "$#" -gt 0 ] || hq_usage
  hq_check_opts
  hq_conf_load
  if [ "$C_DISABLE" = 1 ]; then exec "$@"; fi
  if ! hq_store_init; then
    hq_open_broken
    exec "$@"
  fi
  if hq_nested; then exec "$@"; fi
  HQ_MY_FP=$(hq_fp $$)
  HQ_LEASE_PID=$$
  HQ_LEASE_FP=$HQ_MY_FP
  hq_derive "$@"
  if [ "$HQ_ROLE" = client ] && hq_lock; then
    if hq_serve_lease; then
      hq_unlock
      hq_msg "붙음 — 서버 리스 ${HQ_JOIN}"
      exec "$@"
    fi
    hq_unlock
  fi
  if ! hq_enqueue_wait "$(hq_summary "$@")"; then
    hq_stop_if_cancelled
    trap - INT TERM HUP
    [ -z "$HQ_TICKET" ] || hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
    hq_open_broken
    exec "$@"
  fi
  trap 'hq_forward INT' INT
  trap 'hq_forward TERM' TERM
  trap 'hq_forward HUP' HUP
  l0=$(hq_load1)
  hq_child_ms
  c0=$HQ_CMS
  t0=$(hq_now)
  hq_stop_if_cancelled
  if command -v perl >/dev/null 2>&1; then
    CC_HOSTQ_LEASE=$HQ_LEASE perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127;' -- "$@" 0<&0 &
  else
    CC_HOSTQ_LEASE=$HQ_LEASE "$@" 0<&0 &
  fi
  HQ_CHILD=$!
  # The run may have ended between the look above and the start, when the scan
  # of `cancel` found no process to signal yet.
  if hq_run_cancelled; then HQ_PENDING=TERM; fi
  [ -z "$HQ_PENDING" ] || kill "-$HQ_PENDING" "$HQ_CHILD" 2>/dev/null || true
  while :; do
    HQ_SIGGED=0
    wait "$HQ_CHILD"
    rc=$?
    [ "$HQ_SIGGED" = 1 ] || break
  done
  trap - INT TERM HUP
  t1=$(hq_now)
  hq_child_ms
  c1=$HQ_CMS
  hq_rm "$HQ_DIR/leases/$HQ_LEASE" || true
  HQ_LEASE=""
  if [ -n "$c0" ] && [ -n "$c1" ] && [ -n "$O_KEY" ]; then
    w=$(hq_weight_calc $((c1 - c0)) $((t1 - t0)))
    [ -z "$w" ] || hq_weight_note "$O_KEY" "$w" "$l0" "$(hq_load1)" || true
  fi
  exit "$rc"
}

hq_cmd_acquire() {
  hq_parse_opts "$@"
  [ "$O_REST" -eq "$#" ] || hq_usage
  hq_check_opts
  case "$O_OWNER" in ''|*[!0-9]*) hq_usage ;; esac
  HQ_LEASE_PID=$O_OWNER
  HQ_LEASE_FP=$(hq_fp "$O_OWNER")
  if [ -z "$HQ_LEASE_FP" ]; then
    hq_msg "리스 소유자 pid ${O_OWNER} 가 살아 있지 않다"
    exit 2
  fi
  hq_conf_load
  [ "$C_DISABLE" != 1 ] || exit 0
  if ! hq_store_init; then
    hq_open_broken
    exit 0
  fi
  if hq_nested; then
    hq_msg "중첩 — 리스를 새로 쓰지 않음"
    exit 0
  fi
  HQ_MY_FP=$(hq_fp $$)
  HQ_DECL_WEIGHT=""
  HQ_CMD_WEIGHT=""
  HQ_ROLE=""
  HQ_RTOP=-
  if [ "$HQ_HAVE_CLASSIFY" = 1 ] && hq_toplevel "$PWD"; then HQ_RTOP=${HQ_TOP//$'\n'/%0A}; fi
  [ -n "$O_KEY" ] || O_KEY="acquire|$O_KIND"
  if ! hq_enqueue_wait "${O_KEY//%20/ }"; then
    hq_stop_if_cancelled
    trap - INT TERM HUP
    [ -z "$HQ_TICKET" ] || hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
    hq_open_broken
    exit 0
  fi
  hq_stop_if_cancelled
  trap - INT TERM HUP
  hq_msg "입장 — 리스 ${HQ_LEASE} · 소유 pid ${HQ_LEASE_PID}"
  exit 0
}

hq_cmd_release() {
  local f
  hq_parse_opts "$@"
  [ "$O_REST" -eq "$#" ] || hq_usage
  case "$O_OWNER" in ''|*[!0-9]*) hq_usage ;; esac
  [ -d "$HQ_DIR/leases" ] || exit 0
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    [ "$R_pid" != "$O_OWNER" ] || hq_rm "$f" || true
  done
  exit 0
}

# Every process of the host as `<pid> <ppid> <state> <start time>` lines.
hq_ps_table() {
  LC_ALL=C ps -A -o pid=,ppid=,stat=,lstart= 2>/dev/null
}

# 0 when table $1 has pid $2 alive with start time $3 and it is neither this
# engine nor one of its ancestors.
hq_cancel_target() {
  printf '%s\n' "$1" | awk -v me="$$" -v want="$2" -v fp="$3" '
    { pp[$1] = $2; st[$1] = $3; v = $4; for (i = 5; i <= NF; i++) v = v " " $i; s[$1] = v }
    END {
      x = me
      for (n = 0; (x in pp) && n < 2000; n++) { if (x == want) exit 1; x = pp[x] }
      exit !((want in pp) && st[want] !~ /^Z/ && s[want] == fp)
    }'
}

# The processes below pid $2 in table $1, as `<pid><TAB><start time>` lines,
# without this engine, what is below it, its ancestors and the dead.
hq_descendants() {
  printf '%s\n' "$1" | awk -v me="$$" -v owner="$2" '
    { pp[$1] = $2; st[$1] = $3; v = $4; for (i = 5; i <= NF; i++) v = v " " $i; s[$1] = v }
    END {
      x = me
      for (n = 0; (x in pp) && n < 2000; n++) { anc[x] = 1; x = pp[x] }
      for (p in pp) {
        if (p == owner || (p in anc) || st[p] ~ /^Z/) continue
        y = p
        for (n = 0; (y in pp) && y != me && y != owner && n < 2000; n++) y = pp[y]
        if (y == owner) printf "%s\t%s\n", p, s[p]
      }
    }'
}

# The lines of $2 (`<pid><TAB><start time>`) that table $1 still has alive.
hq_still_alive() {
  printf '%s\n--\n%s\n' "$1" "$2" | awk '
    !sep && $0 == "--" { sep = 1; next }
    !sep { if ($3 !~ /^Z/) { v = $4; for (i = 5; i <= NF; i++) v = v " " $i; s[$1] = v } next }
    NF { p = $0; sub(/\t.*$/, "", p); q = $0; sub(/^[^\t]*\t/, "", q); if ((p in s) && s[p] == q) print }'
}

# 0 when record $1 belongs to run $2, whose end is $3, and names its owner.
# Leaves the record in R_.
hq_cancel_pick() {
  hq_rec_read "$1" || return 1
  [ "$R_run" = "$2" ] || return 1
  [ "$R_stage" != - ] || [ "$R_arrived" -le "$3" ] || return 1
  [ -n "$R_pid" ] && [ -n "$R_fp" ]
}

hq_cmd_cancel() {
  local run="" ended="" v="" f table sub pid fp left noted="" start nl=$'\n' tab=$'\t'
  while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || hq_usage
    case "$1" in
      --run) run=$2 ;;
      --ended) ended=$2 ;;
      *) hq_usage ;;
    esac
    shift 2
  done
  case "$run" in ''|-) hq_usage ;; esac
  case "$ended" in ''|*[!0-9]*) hq_usage ;; esac
  [ -e "$HQ_DIR/format" ] || exit 0
  IFS= read -r v < "$HQ_DIR/format" 2>/dev/null || true
  if [ "$v" != "$HQ_FORMAT" ]; then
    hq_msg "경고 — 거두지 못함: format 이 ${HQ_FORMAT} 가 아님(${v:-빈 값})"
    exit 1
  fi
  # Tickets first: one admitted meanwhile is then found among the leases.
  table=$(hq_ps_table)
  if [ -z "$table" ]; then hq_msg "경고 — 거두지 못함: 프로세스 목록을 읽을 수 없음"; exit 1; fi
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    hq_cancel_pick "$f" "$run" "$ended" || continue
    hq_cancel_target "$table" "$R_pid" "$R_fp" || continue
    [ "$R_stage" = - ] || printf 'stage=%s\n' "$R_stage"
    kill -TERM "$R_pid" 2>/dev/null || true
  done
  table=$(hq_ps_table)
  if [ -z "$table" ]; then hq_msg "경고 — 거두지 못함: 프로세스 목록을 읽을 수 없음"; exit 1; fi
  for f in "$HQ_DIR"/leases/[ab]-*; do
    hq_cancel_pick "$f" "$run" "$ended" || continue
    # The owner may be the caller's own shell (`acquire`): only its identity is
    # checked here, and only what is below it is signalled.
    [ -n "$(hq_still_alive "$table" "$R_pid$tab$R_fp")" ] || continue
    sub=$(hq_descendants "$table" "$R_pid")
    [ -n "$sub" ] || continue
    [ "$R_stage" = - ] || printf 'stage=%s\n' "$R_stage"
    while IFS=$tab read -r pid fp; do
      kill -TERM "$pid" 2>/dev/null || true
    done <<EOF
$sub
EOF
    noted="$noted$sub$nl"
  done
  [ -n "$noted" ] || exit 0
  start=$(date +%s)
  while :; do
    table=$(hq_ps_table)
    if [ -z "$table" ]; then hq_msg "경고 — 거두지 못함: 프로세스 목록을 읽을 수 없음"; exit 1; fi
    left=$(hq_still_alive "$table" "$noted")
    [ -n "$left" ] || exit 0
    [ $(($(date +%s) - start)) -lt 10 ] || break
    sleep 0.2
  done
  while IFS=$tab read -r pid fp; do
    kill -KILL "$pid" 2>/dev/null || true
  done <<EOF
$left
EOF
  exit 0
}

# 0 when this is the plugin's engine and the host's runner hook copy differs
# from the files beside it.
hq_copy_stale() {
  local inst sha name mine
  [ ! -e "$HQ_SELF_DIR/installed-from" ] || return 1
  inst="${XDG_DATA_HOME:-$HOME/.local/share}/cc-cmds/host-queue/installed-from"
  [ -f "$inst" ] || return 1
  while read -r sha name; do
    [ -n "$name" ] || continue
    mine=$(hq_sha "$HQ_SELF_DIR/$name") || return 0
    [ "$mine" = "$sha" ] || return 0
  done < "$inst"
  return 1
}

hq_cmd_status() {
  local f now n=0 used=0 cap since
  [ "$#" -eq 0 ] || hq_usage
  if hq_copy_stale; then
    printf 'hostq: 러너 훅 사본이 낡음 — install-runner-hooks.sh 를 다시 돌린다\n'
    [ ! -d "$HQ_DIR" ] || hq_bypass "낡은 사본" "${XDG_DATA_HOME:-$HOME/.local/share}/cc-cmds/host-queue"
  fi
  hq_conf_load
  cap=$C_CAPACITY
  if ! hq_store_init; then
    printf 'hostq: 큐 고장 — %s\n' "$HQ_BROKEN"
  fi
  now=$(hq_now)
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    case "$R_admitted" in ''|*[!0-9]*) since=? ;; *) since=$((now - R_admitted)) ;; esac
    printf '리스 %s · 출처 %s · 소유 pid %s · 무게 %s · 장치 %s · 런 %s · 스테이지 %s · 입장 %s초 전 · %s\n' \
      "${f##*/}" "$R_kind" "$R_pid" "$R_weight" "${R_device:--}" "$R_run" "$R_stage" "$since" "$R_cmd"
    used=$((used + R_weight))
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || printf '리스 없음\n'
  n=0
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    printf '표 %s · 출처 %s · 무게 %s · 장치 %s · 런 %s · 스테이지 %s · 대기 %s초 · %s\n' \
      "${f##*/}" "$R_kind" "$R_weight" "${R_device:--}" "$R_run" "$R_stage" "$((now - R_arrived))" "$R_cmd"
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || printf '표 없음\n'
  printf '사용 무게 %s/%s · load1 %s\n' "$used" "$cap" "$(hq_load1)"
  if [ -f "$HQ_DIR/bypass.log" ]; then
    awk -F '\t' -v since=$((now - 86400)) '
      $1 + 0 >= since { c[$2]++ }
      END { printf "비켜 간 실행(최근 24시간): 고장 때 열림 %d · 낡은 사본 %d · 거둔 표 %d\n", c["고장 때 열림"], c["낡은 사본"], c["거둔 표"] }
    ' "$HQ_DIR/bypass.log"
  else
    printf '비켜 간 실행(최근 24시간): 고장 때 열림 0 · 낡은 사본 0 · 거둔 표 0\n'
  fi
  exit 0
}

hq_main() {
  local sub=${1:-}
  [ "$#" -eq 0 ] || shift
  case "$sub" in
    run) hq_cmd_run "$@" ;;
    acquire) hq_cmd_acquire "$@" ;;
    release) hq_cmd_release "$@" ;;
    cancel) hq_cmd_cancel "$@" ;;
    status) hq_cmd_status "$@" ;;
    *) hq_usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  hq_main "$@"
fi
