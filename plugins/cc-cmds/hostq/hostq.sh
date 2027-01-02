#!/usr/bin/env bash
# Host test and build queue engine: one queue for every test and build run of
# this host, whatever repository, session or CI job starts it.
#
#   hostq.sh run [--kind 대화형|무인|ci] [--key <weight key>] [--weight <n>]
#                [--device <device key>] [--arrived <epoch>]
#                [--front <variable name>]... -- <argv...>
#   hostq.sh acquire --owner-pid <pid> [--kind ...] [--key ...] [--weight ...]
#                [--device ...] [--arrived <epoch>]
#   hostq.sh release --owner-pid <pid>
#   hostq.sh cancel --run <run id> --ended <epoch seconds>
#   hostq.sh status
#   hostq.sh short [the options of run] -- <argv...>
#
# `run` waits in the queue, runs argv under a lease with CC_HOSTQ_LEASE set to
# the lease name, and ends with argv's exit status. `acquire` waits the same
# way, writes a lease owned by the given pid and ends with 0; `release` removes
# that pid's leases. `status` prints the leases, the tickets, the runs on spot
# hosts and the bypass counts of the last 24 hours. `short` ends with 0 when a
# `run` of the same options and argv in the same directory would be a short run
# (see below), else with 1, a usage error and a queue turned off included; it
# prints nothing, writes nothing to the store and takes no lock.
#
# `--arrived` gives the ticket's arrival time (epoch seconds, digits only) in
# place of the time it is written, so a caller whose earlier wait was cut keeps
# its place: the ticket's name and `arrived=` carry it, and the age rule that
# moves a waiting `b` ticket up to `a` counts from it. A time later than now is
# taken as now. Without it the arrival is the time the ticket is first written;
# HQ_ARRIVED from the environment is never read.
#
# `--front` names a variable the caller set in front of the engine, once for
# each: argv does not show it, so spot.sh would not know of it (see below).
# `acquire`, `release` and `short` take the option and do nothing with it.
#
# Tickets, leases and spot records also carry `run=` and `stage=`, the pipeline
# run and stage (CC_PIPELINE_RUN_ID, CC_PIPELINE_STAGE_ID) that asked for them,
# or `-`. `cancel` stops what one run has in the queue when that run has ended: a
# waiting engine gets TERM and removes its own ticket; one whose run was sent to
# a spot host gets TERM too, passes it to spot.sh and removes its record when
# spot.sh has ended, with no KILL after it, since spot.sh still has its host to
# give back; an admitted run's processes below the lease owner get TERM and, 10
# seconds later, KILL. The owner of a lease is never signalled and no ticket,
# lease or spot record is removed here: the engine, `release` or the reaping of
# dead owners does that. An entry without a stage is taken only when it arrived
# by the given end time, so what the run's router or seat queues after the end
# goes on. One `stage=<stage>` line goes to standard output right before the
# first signal of each entry that has a stage. The caller and its ancestors are
# left alone.
#
# An engine started by a stage also looks for `run-end-cancel` in
# CC_PIPELINE_RUN_DIR, which the gate writes before it calls `cancel`: after
# queueing, a second time when it comes back from a spot host, right before its
# command starts here or is sent and right after, so an entry that slips past
# the scan does not run. It then ends with 143.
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
# A run that ended by itself (an exit status under 128) and a lease given back
# by `release` leave their seconds in `durations/exact/<weight key>`, and in
# `durations/family/<family key>` when the key has a family: the same
# repository and up to three leading words of the command, ending before the
# first option or assignment. The first line is the median of the samples; the
# second, `samples=<n> <n>...`, holds the last five, oldest first. A `serve` run
# and a lease whose owner died leave none. Nor does a run that failed in under
# 10 seconds, since a build broken at its start says nothing of its length; nor a
# `bash -c` string that ended in under 10 seconds and whose status 0 may hide a
# piece that failed or never ran (HQ_V_MASKED in classify.sh), as in
# `npm run build | tail`; nor a run that was passed a signal and ended in under
# 10 seconds, since a command may answer the signal with 0; nor a lease released
# in under 10 seconds, whose exit status is not known. A `ci` lease is recorded
# whatever its length. The directory is made on the first record, and a queue
# that cannot write it works as before.
#
# A `run` whose exact record has a median under 10 seconds is a short run: it
# weighs 1 whatever its measured weight says, so it goes in as a light run does.
# The median is over the samples there are, one at least. A weight given by
# `--weight`, by the repository or for a CI job comes before the record. A
# `serve` run, a `bash -c` line with several queued pieces (HQ_V_MULTI in
# classify.sh) and an `acquire` are never short: the key names only a part of
# what they run, or says nothing of its length. The family record is not read
# for this, since it mixes in commands with other arguments.
#
# The wait lines and the lease lines of `status` carry an estimate made from
# those records: the time left of every live lease plus the time of every
# ticket ahead, as if they ran one after another. The estimate is for display
# only and decides no admission. A run with no record, or one past its record,
# adds nothing but is counted, and the estimate then reads as a lower bound
# (`최소`); one known only by its family is counted as a guess (`어림`). Times
# are in the zone of CC_CMDS_AUTOPILOT_TZ, +09:00 by default.
#
# Every request that queued leaves one line in `starts/<yyyymm>.tsv`, the UTC
# month of its event: `시작` when it got to run (without a lease too, when the
# queue broke on the way), `포기` when a signal ended it before its command
# started. The dead ticket of a request killed outright gets its `포기` line
# from the engine that reaps it, at the time of the reaping. A line has 13
# tab-separated columns: `v1`, the event, its time, the time of the request
# (both epoch seconds), the place (`맥`, `스팟`, or - for `포기`), the class
# (macos, linux, stay, or - for a light run), the weight, light (1 or 0), the
# kind, the repository (`<owner>/<name>` of the origin remote, or -), the sha256
# of the weight key and a newline, the reason (- for a light run and a `포기`)
# and the run id (32 hexadecimal digits once a spot run was tried, else -). A
# run made on a spot host started when its command did there. A nested run, a
# client that joined a server, a call with CC_HOSTQ_PART_OF set, a run with the
# queue turned off and one whose store could not be made leave no line. A line
# that cannot be written is dropped without a word, and no file of `starts` is
# ever removed here.
#
# The reasons: `맥-macos`; `맥-남김:<why>`, a run that stays, for the reason
# spot.sh gives, `자리만` for an `acquire`, `레포밖` for a run started outside a
# git work tree, or `설정오류` when there is no spot.sh or its answer cannot be
# had or read; `맥-한가`, a linux run that found room on this host;
# `맥-스팟불가:<why>`, one spot.sh could not take;
# `맥-복귀:<why>`, one that came back from it without a result; `스팟-넘침`, one
# sent after waiting HOSTQ_SPOT_AFTER_SECS; `스팟-macos`, one sent because a
# macos run was there or waiting.
#
# `acquire --arrived` is a request its caller repeats, one round after another.
# The `포기` of a round goes to a file of `held`, one per request, in place of
# the round before it. The `시작` of a later round removes the file; one that
# nobody touched for a day is moved to `starts` by any engine that waits.
#
# The store is CC_HOSTQ_DIR, else ${XDG_STATE_HOME:-$HOME/.local/state}/
# cc-cmds/host-queue. Its `format` file reads `cc-hostq v1`; anything else, a
# store that cannot be made, a ticket or a lease that cannot be written, or a
# lock not taken within 120 seconds is a broken queue, and the run goes ahead
# without a lease after one warning and one `고장 때 열림` line in bypass.log. A
# spot record that cannot be written is not: the run is not sent, and waits on as
# a stay one after one warning. Every file but bypass.log and those of `starts`,
# which are appended to, is written under a temporary name and moved into place;
# tickets, leases and a held lock are removed by renaming them first.
#
# Settings come from ~/.config/cc-cmds/host-queue.conf, read line by line and
# never sourced: HOSTQ_CAPACITY (CPU count), HOSTQ_MIN_SHARE (half the
# capacity, rounded down), HOSTQ_LOAD_FACTOR (1.5), HOSTQ_SETTLE_SECS (15),
# HOSTQ_AGE_SECS (600), HOSTQ_DEFAULT_WEIGHT (4), HOSTQ_CI_WEIGHT (4),
# HOSTQ_LIGHT_WEIGHT (1), HOSTQ_MACOS_RESERVE (half the capacity, rounded up),
# HOSTQ_LINUX_MAX (2), HOSTQ_SPOT_AFTER_SECS (30), HOSTQ_DISABLE (0), and
# `ci-device` lines, which the runner hook reads. HOSTQ_DISABLE=1 in that file is
# the only switch that turns the queue off; no environment variable does.
#
# A heavy run has a class. A CI job, a run with a device and a call with
# CC_HOSTQ_PART_OF set (part of a run spot.sh makes; the variable is unset before
# anything else runs) are macos. Any other `acquire` and a `serve` run are stay.
# For the rest `spot.sh class` beside this file says macos, linux or stay, and no
# answer means stay. A run that is not macos then asks `spot.sh ready` whether a
# spot host can be had; a linux one that cannot be sent waits as a stay run. The
# ticket carries the class it is recorded with (`class=`) and the one it is
# admitted by (`rule=`). It also carries `reserve=`, the room it leaves to macos
# runs: HOSTQ_MACOS_RESERVE, or 0 when spot is off for good (no settings, no
# spot.sh, a missing tool, or turned off). Every engine judges a ticket by the
# numbers on it.
#
#   macos  goes first, and at once whatever the capacity, the load, the settle
#          time and the tickets before it while no other macos run is there;
#          beside one, by the conditions below.
#   stay   goes by the conditions below, and with other runs there also keeps the
#          weight of the heavy runs that are not macos within the capacity less
#          its reserve; with no such run there the reserve does not count. After
#          HOSTQ_AGE_SECS it ranks with the macos ones.
#   linux  goes by the conditions of stay, with fewer than HOSTQ_LINUX_MAX linux
#          runs there, no macos run there or waiting and no stay run waiting.
#
# A linux run that is not admitted is sent to a spot host: at once when a macos
# run is there or waits, or HOSTQ_LINUX_MAX is 0, else HOSTQ_SPOT_AFTER_SECS
# after it arrived. Its ticket becomes a record in `spot`, which holds no lease,
# and `spot.sh run` makes the run. Only the verdict file of spot.sh says whether
# there is a result: with one, the run ends with its exit status and leaves no
# weight or duration record; without one it queues again at its old place as a
# stay run, and is not sent again. A signal is passed to spot.sh.
#
# With no lease counted, the first ticket whose device is free goes in whatever
# the load, a linux one only within its own three conditions. Beside running
# ones, a heavy run needs room in the capacity, a free device and the settle
# time past, and then either a used weight that stays within HOSTQ_MIN_SHARE
# with its own weight added, or a load1 below HOSTQ_LOAD_FACTOR times the CPU
# count. The share keeps the queue moving while processes outside it hold the
# load up; 0 turns the share off. A ticket carries the share its own engine
# applies, as `share=`, and every engine judges it by that one; a ticket without
# the line, written by an older engine, has a share of 0. `status` and the
# 60-second progress line end with `막힘` and why the first ticket that cannot
# go in is held back, or `막힘 없음`.
#
# A run is light when its weight before the half-capacity cap is at most
# HOSTQ_LIGHT_WEIGHT; a command line made only of device operations (see
# classify.sh, HQ_V_DEVOP) weighs 1 until it has a measured weight. A light
# run needs room in the capacity and a free device, but neither the load check
# nor the settle time. It goes ahead of a heavy ticket blocked by load or the
# settle time, and of one blocked by capacity until that ticket, a linux one
# too, has waited more than HOSTQ_AGE_SECS; then it waits behind it. Its
# admission does not write `last-admit`, so the settle time counts heavy
# admissions only.
#
# A short run that capacity, or a heavy ticket waiting on capacity, still holds
# back 30 seconds after it arrived goes into the one extra place of the host,
# as long as its device is free. Its lease reads `weight=0`, which no other
# lease does, and counts neither toward the used weight nor as a running lease;
# the next short run waits until that lease is gone. A ticket says it is short
# with `short=1`; one without the line, written by an older engine, is not.
#
# A waiting run looks at the store every 2 seconds without the lock and without
# starting a process, by the rules it is admitted by, and takes the lock to be
# judged and admitted only when that look gives it a reason to (hq_look). The
# load is read only for a run that nothing but the load holds back. Every 60
# seconds the wait prints its progress line and checks with one `ps` that the
# owners in the store are still the processes that wrote themselves down.
#
# The variables HOSTQ_TEST_NOW, HOSTQ_TEST_LOAD1 and HOSTQ_TEST_NCPU (a value,
# or a file holding one), HOSTQ_TEST_POLL and HOSTQ_TEST_LOCK_SECS stand in for
# the clock, the load, the CPU count, the 2-second poll and the 120-second lock
# limit; only the test suite sets them. The first four are read anew at every
# look. A poll that is not a whole number of seconds is slept with `sleep`, any
# other one is a timed `read` on a pipe nobody writes to.

HQ_FORMAT="cc-hostq v1"
# The seconds from which a run has a measured weight and under which its record
# makes it short, and the seconds a short run waits for the extra place.
HQ_SHORT_SECS=10
HQ_SHORT_WAIT_SECS=30
HQ_SHORT=0
HQ_SHORT_OK=""
HQ_SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HQ_HAVE_CLASSIFY=0
if [ -r "$HQ_SELF_DIR/classify.sh" ]; then
  # shellcheck source=classify.sh
  . "$HQ_SELF_DIR/classify.sh" && HQ_HAVE_CLASSIFY=1
fi
HQ_DIR=${CC_HOSTQ_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/host-queue}
HQ_CONF="$HOME/.config/cc-cmds/host-queue.conf"
HQ_TICKET=""
HQ_ARRIVED=""
HQ_LEASE=""
HQ_LOCKED=0
HQ_TOKEN=""
HQ_SEQ=0
HQ_CHILD=""
HQ_PENDING=""
HQ_GO=0
HQ_SIGGED=0
HQ_S0=$SECONDS
HQ_ASKED=""
HQ_ORIGIN=""
HQ_KEY_SHA=""
HQ_ADMIT_AT=""
HQ_NOTED=""
HQ_START_FILE=""
HQ_START_REST=""
# Where this request may run: the class its start record names, the rule its
# ticket is admitted by, the room its ticket leaves to macOS runs, the reason
# and the run id of its start record, and the marks of a call that belongs to a
# spot run (CC_HOSTQ_PART_OF) and of one its caller repeats (`acquire
# --arrived`).
HQ_CLASS=-
HQ_RULE=-
HQ_RESERVE=0
HQ_REASON=-
HQ_RUN_ID=-
HQ_PART=""
HQ_AGAIN=""
# The spot record of this request in `spot`, when it was written, why the run
# was sent, and the first signal that came while a command was run.
HQ_SPOT=""
HQ_SENT=""
HQ_SEND_WHY=""
HQ_SIGNAL=""
# The top level of the working directory as it is, newlines included, and the
# file of `held` this request's `포기` goes to.
HQ_TOP_RAW=""
HQ_HOLD=""
# What a waiting engine keeps between two looks: the clock (hq_now_set), the CPU
# count of the host, the load it read in this turn, the entries it saw last, of
# these the ones whose owner looked gone and the ones a reap left there all the
# same, the owners as `<pid><TAB><start time>` lines, and the descriptor of the
# pipe it pauses on with the name that pipe had.
HQ_CLOCK0=""
HQ_HOST_NCPU=""
HQ_LOAD1=""
HQ_SEEN=$'\n'
HQ_BAD=$'\n'
HQ_STUCK=$'\n'
HQ_OWNERS=""
HQ_PIPE_FD=""
HQ_PIPE=""

# Called after a builtin of this shell whose output may not have been written. bash 3.2 keeps the
# bytes a failed write left behind and puts them before the next output, that of
# a command substitution included, so a clock read next would not be a number.
# This sends them to /dev/null; a printf of nothing would not.
hq_drop_unwritten() {
  echo > /dev/null
}

hq_msg() {
  printf 'hostq: %s\n' "$1" >&2 || hq_drop_unwritten
}

# A waiting engine looks at the store every 2 seconds, and a host may hold many
# of them. So what a look calls starts no process: such a function leaves its
# answer in a variable, and one that others call in a command substitution has a
# short form beside it that prints the variable.

# A test stand-in: sets HQ_STAND to the value $1, or to the content of the file
# it names. Empty when unset.
hq_stand_in() {
  HQ_STAND=$1
  [ -n "$HQ_STAND" ] || return 0
  if [ -f "$HQ_STAND" ]; then
    IFS= read -r HQ_STAND < "$HQ_STAND" 2>/dev/null || true
  fi
}

# Sets HQ_NOW to the time. While HQ_CLOCK0 is set, which is the time at which
# SECONDS was 0, the clock is not asked again.
hq_now_set() {
  hq_stand_in "${HOSTQ_TEST_NOW:-}"
  case "$HQ_STAND" in
    ''|*[!0-9]*) if [ -n "$HQ_CLOCK0" ]; then HQ_NOW=$((HQ_CLOCK0 + SECONDS)); else HQ_NOW=$(date +%s); fi ;;
    *) HQ_NOW=$HQ_STAND ;;
  esac
}
hq_now() {
  hq_now_set
  printf '%s' "$HQ_NOW"
}

# Sets HQ_NCPU to the CPU count, which the host is asked for once.
hq_ncpu_set() {
  hq_stand_in "${HOSTQ_TEST_NCPU:-}"
  if [ -n "$HQ_STAND" ]; then
    HQ_NCPU=$HQ_STAND
  else
    [ -n "$HQ_HOST_NCPU" ] || HQ_HOST_NCPU=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
    HQ_NCPU=$HQ_HOST_NCPU
  fi
  case "$HQ_NCPU" in ''|*[!0-9]*) HQ_NCPU=4 ;; esac
  [ "${#HQ_NCPU}" -le 6 ] && [ "$((10#$HQ_NCPU))" -ge 1 ] || HQ_NCPU=4
  HQ_NCPU=$((10#$HQ_NCPU))
}
hq_ncpu() {
  hq_ncpu_set
  printf '%s' "$HQ_NCPU"
}

# Sets HQ_LOAD1 to the 1-minute load average; empty when it cannot be read.
hq_load1_set() {
  local v out
  hq_stand_in "${HOSTQ_TEST_LOAD1:-}"
  v=$HQ_STAND
  if [ -z "$v" ]; then
    if out=$(exec sysctl -n vm.loadavg 2>/dev/null) && [ -n "$out" ]; then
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
  HQ_LOAD1=$v
}
hq_load1() {
  hq_load1_set
  printf '%s' "$HQ_LOAD1"
}

# Sets HQ_POLL to the seconds between two looks at the queue.
hq_poll() {
  local v=${HOSTQ_TEST_POLL:-}
  case "$v" in ''|*[!0-9.]*) v=2 ;; esac
  HQ_POLL=$v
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
  local line key val n=0 why share="" reserve=""
  hq_ncpu_set
  C_CAPACITY=$HQ_NCPU
  C_MIN_SHARE=$((C_CAPACITY / 2))
  C_MACOS_RESERVE=$(((C_CAPACITY + 1) / 2))
  C_LINUX_MAX=2
  C_SPOT_AFTER_SECS=30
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
          HOSTQ_MIN_SHARE|HOSTQ_MACOS_RESERVE|HOSTQ_LINUX_MAX|HOSTQ_SPOT_AFTER_SECS)
            if [[ "$val" =~ ^[0-9]+$ ]] && [ "${#val}" -le 7 ]; then
              case "$key" in
                HOSTQ_MIN_SHARE) share=$((10#$val)) ;;
                HOSTQ_MACOS_RESERVE) reserve=$((10#$val)) ;;
                HOSTQ_LINUX_MAX) C_LINUX_MAX=$((10#$val)) ;;
                *) C_SPOT_AFTER_SECS=$((10#$val)) ;;
              esac
            else
              why="${key} 는 0 이상의 정수여야 한다"
            fi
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
  # The default share and the default reserve follow the capacity the whole file
  # settled on.
  C_MIN_SHARE=${share:-$((C_CAPACITY / 2))}
  C_MACOS_RESERVE=${reserve:-$(((C_CAPACITY + 1) / 2))}
  return 0
}

# --- the store --------------------------------------------------------------------------

# A signal sent to the whole process group must not end a tool halfway through
# a write that this shell, which only notes the signal, goes on to judge. So the
# tools of hq_put and hq_rm ignore it.

# Writes $2 and a newline to file $1 under a temporary name, then moves it in.
hq_put() {
  local tmp
  tmp=$(trap '' INT TERM HUP; exec mktemp "${1%/*}/.tmp.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$2" > "$tmp" && (trap '' INT TERM HUP; exec mv -f "$tmp" "$1"); then return 0; fi
  hq_drop_unwritten
  rm -f "$tmp"
  return 1
}

# Removes $1 by renaming it out of the way first. 1 when someone else took it;
# 0 once it is renamed, even when a signal then ends the `rm`.
hq_rm() {
  local g
  g="${1%/*}/.gone.${1##*/}.$$.$RANDOM"
  (trap '' INT TERM HUP; exec mv "$1" "$g") 2>/dev/null || return 1
  rm -rf "$g" || true
}

# Appends one `<epoch><TAB><kind><TAB><detail>` line to bypass.log.
hq_bypass() {
  local d=${2//[$'\t\n']/ }
  [ -d "$HQ_DIR" ] || return 0
  printf '%s\t%s\t%s\n' "$(hq_now)" "$1" "$d" >> "$HQ_DIR/bypass.log" 2>/dev/null || hq_drop_unwritten
}

# 0 when the store is usable; else HQ_BROKEN says why. A `starts` that cannot be
# made only loses the start records; without `held` a `포기` is written at once,
# and without `spot` nothing can be sent.
hq_store_init() {
  local v=""
  HQ_BROKEN=""
  if ! mkdir -p "$HQ_DIR/tickets" "$HQ_DIR/leases" "$HQ_DIR/weights" "$HQ_DIR/starts" "$HQ_DIR/spot" "$HQ_DIR/held" 2>/dev/null; then
    if [ ! -d "$HQ_DIR/tickets" ] || [ ! -d "$HQ_DIR/leases" ] || [ ! -d "$HQ_DIR/weights" ]; then
      HQ_BROKEN="저장소를 만들 수 없음(${HQ_DIR})"
      return 1
    fi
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

# Reads ticket, lease or spot record $1 into the R_ variables; fields it does not
# know are ignored. 1 when the file is gone.
hq_rec_read() {
  local line
  R_pid=""; R_fp=""; R_weight=""; R_device=""; R_kind=""; R_key=""; R_cmd=""; R_arrived=""; R_admitted=""; R_light=""
  R_role=""; R_top=""; R_asked=""; R_repo=""; R_share=""; R_short=""; R_run=""; R_stage=""
  R_class=""; R_rule=""; R_reserve=""; R_linux_max=""; R_id=""; R_reason=""; R_again=""; R_sent=""
  [ -f "$1" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      class=*) R_class=${line#class=} ;;
      rule=*) R_rule=${line#rule=} ;;
      reserve=*) R_reserve=${line#reserve=} ;;
      linux_max=*) R_linux_max=${line#linux_max=} ;;
      id=*) R_id=${line#id=} ;;
      reason=*) R_reason=${line#reason=} ;;
      again=*) R_again=${line#again=} ;;
      sent=*) R_sent=${line#sent=} ;;
      asked=*) R_asked=${line#asked=} ;;
      repo=*) R_repo=${line#repo=} ;;
      role=*) R_role=${line#role=} ;;
      top=*) R_top=${line#top=} ;;
      run=*) R_run=${line#run=} ;;
      stage=*) R_stage=${line#stage=} ;;
      pid=*) R_pid=${line#pid=} ;;
      light=*) R_light=${line#light=} ;;
      short=*) R_short=${line#short=} ;;
      share=*) R_share=${line#share=} ;;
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
  # A number with leading zeros would end this shell in an arithmetic expansion.
  case "$R_weight" in ''|*[!0-9]*) R_weight=1 ;; *) R_weight=$((10#$R_weight)) ;; esac
  case "$R_arrived" in ''|*[!0-9]*) R_arrived=0 ;; *) R_arrived=$((10#$R_arrived)) ;; esac
  # A ticket without the line, written by an older engine, is heavy.
  [ "$R_light" = 1 ] || R_light=0
  [ "$R_short" = 1 ] || R_short=0
  # Its owner also checks the load whatever the used weight: a share of 0.
  case "$R_share" in ''|*[!0-9]*) R_share=0 ;; esac
  [ "${#R_share}" -le 7 ] || R_share=0
  case "$R_reserve" in ''|*[!0-9]*) R_reserve=0 ;; esac
  [ "${#R_reserve}" -le 7 ] || R_reserve=0
  case "$R_linux_max" in ''|*[!0-9]*) R_linux_max=0 ;; esac
  [ "${#R_linux_max}" -le 7 ] || R_linux_max=0
  [ -n "$R_run" ] || R_run=-
  [ -n "$R_stage" ] || R_stage=-
  return 0
}

# Sets R_rule to the rule the record in the R_ variables counts by; $1 is
# `ticket` or `lease`. A light run has none (`-`). A heavy record without the
# line, written by an older engine, is macos when it is a CI job or holds a
# device, else stay. Such a ticket reads `old-macos` or `old-stay`: it counts
# as waiting like the others, but is judged as its owner judges it, by the
# order and the conditions of a stay ticket with no reserve.
hq_rule_set() {
  if [ "$R_light" = 1 ]; then R_rule=-; return 0; fi
  case "$R_rule" in macos|stay|linux) return 0 ;; esac
  R_rule=stay
  if [ "$R_kind" = ci ] || [ "${R_device:--}" != - ]; then R_rule=macos; fi
  [ "$1" = lease ] || R_rule="old-$R_rule"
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

# --- start records ----------------------------------------------------------------------

# Sets HQ_YM to the UTC year and month, as yyyymm, of epoch $1.
hq_ym() {
  local z era doe yoe doy mp y m
  z=$(($1 / 86400 + 719468))
  era=$((z / 146097))
  doe=$((z - era * 146097))
  yoe=$(((doe - doe / 1460 + doe / 36524 - doe / 146096) / 365))
  doy=$((doe - (365 * yoe + yoe / 4 - yoe / 100)))
  mp=$(((5 * doy + 2) / 153))
  m=$((mp < 10 ? mp + 3 : mp - 9))
  y=$((yoe + era * 400 + (m <= 2 ? 1 : 0)))
  printf -v HQ_YM '%04d%02d' "$y" "$m"
}

# Sets HQ_ORIGIN to the `<owner>/<name>` this run belongs to: GITHUB_REPOSITORY
# in a CI job, else the origin remote of the main checkout of the working
# directory. `-` for a remote that is a local path and for a name with a
# character GitHub does not allow. Nothing else of the URL is kept, since it may
# hold a password.
hq_origin_set() {
  local HQ_TOP="" HQ_REPO="" HQ_TRIM="" conf line in=0 url="" owner name
  HQ_ORIGIN=-
  if [ "${O_KIND:-}" = ci ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
    case "$GITHUB_REPOSITORY" in
      *[!A-Za-z0-9._/-]*|*/*/*|/*|*/) ;;
      */*) HQ_ORIGIN=$GITHUB_REPOSITORY ;;
    esac
    return 0
  fi
  [ "$HQ_HAVE_CLASSIFY" = 1 ] || return 0
  hq_toplevel "$PWD" || return 0
  hq_repo "$HQ_TOP"
  conf="$HQ_REPO/.git/config"
  [ -f "$conf" ] || conf="$HQ_REPO/config"
  [ -f "$conf" ] && [ -r "$conf" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    _hq_trim "$line"
    line=$HQ_TRIM
    case "$line" in
      '['*) if [ "$line" = '[remote "origin"]' ]; then in=1; else in=0; fi ;;
      url*=*)
        if [ "$in" = 1 ]; then
          _hq_trim "${line#*=}"
          url=$HQ_TRIM
          break
        fi
        ;;
    esac
  done 2>/dev/null < "$conf"
  case "$url" in
    file://*) return 0 ;;
    *://*/*/*|*@*:*/*) ;;
    *) return 0 ;;
  esac
  url=${url%/}
  url=${url%.git}
  name=${url##*/}
  owner=${url%/*}
  owner=${owner##*[/:]}
  [ -n "$owner" ] && [ -n "$name" ] || return 0
  case "$owner$name" in *[!A-Za-z0-9._-]*) return 0 ;; esac
  HQ_ORIGIN="$owner/$name"
}

# Sets HQ_SHA to the sha256 of weight key $1 and a newline; `-` with no tool. The
# tool ignores a signal sent to the whole process group, which this shell notes.
hq_key_sha() {
  HQ_SHA=""
  {
    if command -v shasum >/dev/null; then
      HQ_SHA=$(trap '' INT TERM HUP; exec shasum -a 256 <<< "$1")
    elif command -v sha256sum >/dev/null; then
      HQ_SHA=$(trap '' INT TERM HUP; exec sha256sum <<< "$1")
    elif command -v openssl >/dev/null; then
      HQ_SHA=$(trap '' INT TERM HUP; exec openssl dgst -sha256 -r <<< "$1")
    fi
  } 2>/dev/null
  HQ_SHA=${HQ_SHA%%[[:space:]]*}
  [ -n "$HQ_SHA" ] || HQ_SHA=-
}

# Fills what a start record says of this request and is still empty: the time it
# was made, its repository and the hash of its key. The time is `--arrived`, cut
# to now, else now less the seconds this engine has run. A clock that reads as no
# number leaves everything empty for the next call.
hq_note_fill() {
  local now
  if [ -z "$HQ_ASKED" ]; then
    now=$(hq_now)
    case "$now" in ''|*[!0-9]*) return 0 ;; esac
    HQ_ASKED=$((now - (SECONDS - HQ_S0)))
    if [ -n "${O_ARRIVED:-}" ]; then
      HQ_ASKED=$now
      if [ "${#O_ARRIVED}" -le 10 ] && [ "$((10#$O_ARRIVED))" -lt "$now" ]; then
        HQ_ASKED=$((10#$O_ARRIVED))
      fi
    fi
  fi
  [ -n "$HQ_ORIGIN" ] || hq_origin_set
  if [ -z "$HQ_KEY_SHA" ]; then
    hq_key_sha "${O_KEY:-}"
    HQ_KEY_SHA=$HQ_SHA
  fi
}

# Sets HQ_START_FILE and HQ_START_REST, the columns after the event, for event
# $1 at $2 of a request made at $3 with weight $4, light $5, kind $6, repository
# $7, key hash $8, class $9, reason ${10}, run id ${11} and, for a `시작`, place
# ${12}. 1 when either time is not a number: an arithmetic error would end this
# shell, and the run with it.
hq_start_line() {
  local tab=$'\t' place=- why=-
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  case "$3" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$1" = 시작 ]; then place=${12:-맥}; why=${10:--}; fi
  hq_ym "$2"
  HQ_START_FILE="$HQ_DIR/starts/$HQ_YM.tsv"
  HQ_START_REST="$2$tab$3$tab$place$tab${9:--}$tab$4$tab$5$tab$6$tab$7$tab$8$tab$why$tab${11:--}"
}

# Sets HQ_HOLD to the file of `held` for the request made at $1 with key hash
# $2, kind $3 and repository $4: every round of one request has the same one. 1
# when nothing can hash the name.
hq_hold_file() {
  [ "$2" != - ] || return 1
  hq_key_sha "$1 $2 $3 $4"
  [ "$HQ_SHA" != - ] || return 1
  HQ_HOLD="$HQ_DIR/held/$HQ_SHA"
}

# Writes this request's one start record: event $1 at time $2, a `시작` at place
# $3 (`맥` when not given). The first call wins. The mark is set by the very
# command that appends, so a signal handler finds either no mark and no line, or
# both. The `포기` of a request its caller repeats goes to `held` in place of the
# round before it, and its `시작` removes that file. A call that is part of a
# spot run writes nothing: the line of that run stands for it.
hq_note() {
  local why=$HQ_REASON tab=$'\t'
  [ -z "$HQ_PART" ] || return 0
  if [ -n "$HQ_NOTED" ]; then
    [ "$HQ_NOTED" != 시작 ] || hq_hold_drop
    return 0
  fi
  hq_note_fill
  # A Linux run that starts here with no other reason found room on this host.
  if [ "$HQ_CLASS" = linux ] && [ "$why" = - ]; then why=맥-한가; fi
  hq_start_line "$1" "$2" "$HQ_ASKED" "${HQ_WEIGHT:-1}" "${HQ_LIGHT:-0}" "${O_KIND:--}" "$HQ_ORIGIN" "$HQ_KEY_SHA" \
    "$HQ_CLASS" "$why" "$HQ_RUN_ID" "${3:-맥}" || return 0
  [ "$HQ_AGAIN" != 1 ] || hq_hold_file "$HQ_ASKED" "$HQ_KEY_SHA" "${O_KIND:--}" "$HQ_ORIGIN" || true
  if [ "$1" = 포기 ] && [ -n "$HQ_HOLD" ] && hq_put "$HQ_HOLD" "v1${tab}포기$tab$HQ_START_REST"; then
    HQ_NOTED=$1
    return 0
  fi
  { printf 'v1\t%s\t%s\n' "${HQ_NOTED:=$1}" "$HQ_START_REST" >> "$HQ_START_FILE"; } 2>/dev/null || hq_drop_unwritten
  hq_hold_drop
}

# Removes the `포기` an earlier round of this request left in `held`.
hq_hold_drop() {
  if [ -n "$HQ_HOLD" ] && [ -f "$HQ_HOLD" ]; then hq_rm "$HQ_HOLD" || true; fi
}

# Writes the `포기` record of the reaped ticket or spot record in the R_
# variables at time $1. None for a ticket without `asked=` (an older engine's,
# or one of a call that is part of a spot run), nor for one whose owner turns out
# to live: that one writes its own.
hq_note_reaped() {
  local HQ_HOLD="" sha tab=$'\t'
  case "$R_asked" in ''|*[!0-9]*) return 0 ;; esac
  hq_holder_gone "$R_pid" "${R_fp// /_}" || return 0
  hq_key_sha "$R_key"
  sha=$HQ_SHA
  hq_start_line 포기 "$1" "$R_asked" "$R_weight" "$R_light" "${R_kind:--}" "${R_repo:--}" "$sha" "${R_class:--}" - "${R_id:--}" || return 0
  if [ "$R_again" = 1 ] && hq_hold_file "$R_asked" "$sha" "${R_kind:--}" "${R_repo:--}" \
    && hq_put "$HQ_HOLD" "v1${tab}포기$tab$HQ_START_REST"; then
    return 0
  fi
  { printf 'v1\t%s\t%s\n' 포기 "$HQ_START_REST" >> "$HQ_START_FILE"; } 2>/dev/null || hq_drop_unwritten
}

# Moves the `포기` lines of `held` that are over a day old at time $1 to
# `starts`: their callers have stopped asking. A line keeps the time its last
# wait ended, and stays where it is while `starts` cannot be written.
hq_held_move() {
  local f line at tab=$'\t'
  for f in "$HQ_DIR"/held/*; do
    [ -f "$f" ] || continue
    line=""
    { IFS= read -r line; } 2>/dev/null < "$f" || continue
    at=${line#"v1${tab}포기$tab"}
    at=${at%%"$tab"*}
    case "$at" in ''|*[!0-9]*) hq_rm "$f" || true; continue ;; esac
    [ $(($1 - 10#$at)) -gt 86400 ] || continue
    hq_ym "$((10#$at))"
    if { printf '%s\n' "$line" >> "$HQ_DIR/starts/$HQ_YM.tsv"; } 2>/dev/null; then
      hq_rm "$f" || true
    else
      hq_drop_unwritten
    fi
  done
}

# The traps of a waiting engine.
hq_wait_traps() {
  trap 'hq_on_wait_signal 2' INT
  trap 'hq_on_wait_signal 15' TERM
  trap 'hq_on_wait_signal 1' HUP
}

# From hq_sig_hold to hq_sig_free a signal is only kept: a file that is removed
# also gets its line. hq_sig_free then ends the wait for the first one kept.
hq_sig_hold() {
  HQ_KEPT=""
  trap 'HQ_KEPT=${HQ_KEPT:-2}' INT
  trap 'HQ_KEPT=${HQ_KEPT:-15}' TERM
  trap 'HQ_KEPT=${HQ_KEPT:-1}' HUP
}
hq_sig_free() {
  hq_wait_traps
  [ -z "$HQ_KEPT" ] || hq_on_wait_signal "$HQ_KEPT"
}

# Pauses for HQ_POLL seconds on the pipe of hq_pipe_open. A trap that runs inside
# `read -t` is cut short when the time runs out, and its `exit` is lost, so a
# signal is only kept here, as between hq_sig_hold and hq_sig_free. It also writes
# a line to the pipe: the read ends at once, and so does the wait. In bash 3.2 a
# signal in the very instant the time runs out can still be lost, rarely; the next
# one ends the wait.
hq_pause() {
  HQ_KEPT=""
  trap 'HQ_KEPT=${HQ_KEPT:-2}; echo >&"$HQ_PIPE_FD"' INT
  trap 'HQ_KEPT=${HQ_KEPT:-15}; echo >&"$HQ_PIPE_FD"' TERM
  trap 'HQ_KEPT=${HQ_KEPT:-1}; echo >&"$HQ_PIPE_FD"' HUP
  read -r -t "$HQ_POLL" -u "$HQ_PIPE_FD" _ || true
  hq_sig_free
}

# Removes the spot records, tickets and leases whose owners are gone, judged and
# written down at time $1, each with a `거둔 표` line in bypass.log, and a ticket
# or a spot record with its start record too: one line for both when a request
# left the two. Called while waiting, with the traps of hq_wait_traps set.
hq_reap() {
  local now=$1 f ents="" files="" dead n=0 tab=$'\t' nl=$'\n' noted=" "
  hq_sig_hold
  hq_held_move "$now"
  hq_sig_free
  for f in "$HQ_DIR"/spot/[ab]-* "$HQ_DIR"/tickets/[ab]-* "$HQ_DIR"/leases/[ab]-*; do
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
  [ -n "$dead" ] || return 0
  hq_sig_hold
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    R_asked=""
    R_id=""
    case "$f" in "$HQ_DIR"/tickets/*|"$HQ_DIR"/spot/*) hq_rec_read "$f" || true ;; esac
    if hq_rm "$f"; then
      hq_bypass "거둔 표" "${f#"$HQ_DIR"/}"
      case "$f" in "$HQ_DIR"/spot/*) hq_verdict_rm "$R_id" ;; esac
      case "$noted" in *" ${f##*/} "*) continue ;; esac
      noted="$noted${f##*/} "
      hq_note_reaped "$now"
    fi
  done <<EOF
$dead
EOF
  hq_sig_free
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

# 0 when the exact duration record of weight key $1 has a median under
# HQ_SHORT_SECS.
hq_short_rec() {
  local v=""
  hq_dur_path exact "$1"
  [ -f "$HQ_DUR" ] || return 1
  { IFS= read -r v; } 2>/dev/null < "$HQ_DUR" || true
  case "$v" in ''|*[!0-9]*) return 1 ;; esac
  [ "${#v}" -le 9 ] && [ "$((10#$v))" -lt "$HQ_SHORT_SECS" ]
}

# Sets HQ_SHORT_OK to 1 when a duration record may make this run short, else to
# nothing. Called after hq_derive, for the `run` it describes. A declared weight
# is looked at here too: hq_derive leaves it out of HQ_DECL_WEIGHT when the
# options gave both the key and the device.
hq_short_ok() {
  HQ_SHORT_OK=""
  [ "$O_KIND" != ci ] && [ "$HQ_HAVE_CLASSIFY" = 1 ] && [ "$HQ_ROLE" != serve ] || return 0
  [ -z "${HQ_V_MULTI:-}" ] && [ -z "${HQ_V_WEIGHT:-}" ] || return 0
  HQ_SHORT_OK=1
}

# Sets HQ_WEIGHT for kind $1, weight key $2, given weight $3, declared weight
# $4, command default weight $5 and the mark $6 that a duration record counts
# (1, see hq_short_ok): the given weight, the CI weight for a CI job, the
# declared weight, 1 for a short record, the measured weight, the command
# default, else the default; capped at half the capacity, rounded up. HQ_LIGHT
# is 1 when the weight before the cap is at most C_LIGHT_WEIGHT, else 0.
# HQ_SHORT is 1 when a short record gave the weight and the run is light, else 0.
hq_weight_pick() {
  local w="" f half
  HQ_SHORT=0
  if [ -n "$3" ]; then
    w=$3
  elif [ "$1" = ci ]; then
    w=$C_CI_WEIGHT
  elif [ -n "$4" ]; then
    w=$4
  elif [ "${6:-}" = 1 ] && [ -n "$2" ] && hq_short_rec "$2"; then
    w=1
    HQ_SHORT=1
  elif [ -n "$2" ]; then
    f=$(hq_weight_file "$2")
    if [ -r "$f" ]; then IFS= read -r w < "$f" 2>/dev/null || true; fi
  fi
  case "$w" in ''|*[!0-9]*) w=${5:-} ;; esac
  case "$w" in ''|*[!0-9]*) w=$C_DEFAULT_WEIGHT ;; esac
  HQ_LIGHT=0
  if [ "${#w}" -le 6 ] && [ "$((10#$w))" -le "$C_LIGHT_WEIGHT" ]; then HQ_LIGHT=1; fi
  [ "$HQ_LIGHT" = 1 ] || HQ_SHORT=0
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
# max(1, ceil(CPU / wall - 0.25)). Nothing under HQ_SHORT_SECS wall seconds.
hq_weight_calc() {
  local x d w
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  [ "$2" -ge "$HQ_SHORT_SECS" ] || return 0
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
  hq_drop_unwritten
  { IFS= read -r l1; IFS= read -r l2; } < "$tf"
  rm -f "$tf"
  : "$l1"
  HQ_CMS=$(hq_times_ms "$l2") || HQ_CMS=""
}

# --- durations ---------------------------------------------------------------------------

# Sets HQ_DUR to the duration record of key $2; $1 is `exact` or `family`.
hq_dur_path() {
  HQ_DUR="$HQ_DIR/durations/$1/${2//\//%2F}"
}

# Sets HQ_FAMILY to the family key of weight key $1, or to nothing: a key with
# no `|` or more than one (a CI job) has none, nor does one that is its own
# family.
hq_family_key() {
  local repo cmd rest w out="" n=0
  HQ_FAMILY=""
  case "$1" in *\|*) ;; *) return 0 ;; esac
  repo=${1%%|*}
  cmd=${1#*|}
  case "$cmd" in *\|*) return 0 ;; esac
  rest=$cmd
  while [ -n "$rest" ] && [ "$n" -lt 3 ]; do
    w=${rest%%"%20"*}
    case "$w" in -*|*=*) break ;; esac
    [ "$n" -eq 0 ] || out="$out%20"
    out="$out$w"
    n=$((n + 1))
    case "$rest" in *"%20"*) rest=${rest#*"%20"} ;; *) rest="" ;; esac
  done
  # With no word left the family would be the whole repository.
  [ -n "$out" ] || return 0
  # A shortened key ends in `~<checksum>`; its last word may be cut short.
  if [ -z "$rest" ] && [ "${#1}" -ge 122 ]; then
    case "$1" in
      *"~"*) case "${1##*"~"}" in ''|*[!0-9]*) ;; *) return 0 ;; esac ;;
    esac
  fi
  [ "$repo|$out" != "$1" ] || return 0
  HQ_FAMILY="$repo|$out"
}

# Adds $2 seconds to duration record $1: the last five samples and their
# median, the lower middle one when their count is even.
hq_dur_add() {
  local line="" tok mid
  local -a toks=() keep=()
  mkdir -p "${1%/*}" 2>/dev/null || return 0
  if [ -r "$1" ]; then
    { IFS= read -r line; IFS= read -r line; } 2>/dev/null < "$1" || true
  fi
  case "$line" in samples=*) IFS=' ' read -r -a toks <<< "${line#samples=}" ;; esac
  for tok in ${toks[@]+"${toks[@]}"} "$2"; do
    case "$tok" in ''|*[!0-9]*) continue ;; esac
    [ "${#tok}" -le 9 ] || continue
    keep+=("$((10#$tok))")
  done
  [ "${#keep[@]}" -gt 0 ] || return 0
  [ "${#keep[@]}" -le 5 ] || keep=("${keep[@]:${#keep[@]}-5}")
  mid=$(printf '%s\n' "${keep[@]}" | sort -n | sed -n "$(((${#keep[@]} + 1) / 2))p")
  local IFS=' '
  hq_put "$1" "$mid
samples=${keep[*]}" 2>/dev/null
}

# Records that a run of weight key $1 took $2 seconds. Two runs of one key that
# end together may lose one of the two samples.
hq_dur_note() {
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  hq_dur_path exact "$1"
  hq_dur_add "$HQ_DUR" "$2" || true
  hq_family_key "$1"
  [ -n "$HQ_FAMILY" ] || return 0
  hq_dur_path family "$HQ_FAMILY"
  hq_dur_add "$HQ_DUR" "$2"
}

# Sets HQ_EST to the recorded seconds of weight key $1 and HQ_EST_SRC to the
# record they came from, `exact` or else `family`; both empty without one.
hq_dur_est() {
  local src key=$1 v
  HQ_EST=""
  HQ_EST_SRC=""
  for src in exact family; do
    if [ "$src" = family ]; then
      hq_family_key "$1"
      key=$HQ_FAMILY
    fi
    [ -n "$key" ] || continue
    hq_dur_path "$src" "$key"
    [ -f "$HQ_DUR" ] || continue
    v=""
    { IFS= read -r v; } 2>/dev/null < "$HQ_DUR" || true
    case "$v" in ''|*[!0-9]*) continue ;; esac
    [ "${#v}" -le 9 ] || continue
    HQ_EST=$((10#$v))
    HQ_EST_SRC=$src
    return 0
  done
  return 0
}

# Sets HQ_HHMM to epoch $1 as `HH:MM` in the zone of CC_CMDS_AUTOPILOT_TZ: `UTC`
# or `Z`, a `±HH:MM` from -12:00 to +14:00, else +09:00. The rule is the one of
# the orchestrator's display-tz.sh, written out here because the runner hook copy
# holds only the queue's own files.
hq_clock_set() {
  local v=${CC_CMDS_AUTOPILOT_TZ-} off=32400 o s
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  case "$v" in
    [Uu][Tt][Cc]|[Zz]) off=0 ;;
    [+-][0-9][0-9]:[0-9][0-9])
      o=$((10#${v:1:2} * 3600 + 10#${v:4:2} * 60))
      [ "${v:0:1}" != - ] || o=$((-o))
      if [ "$((10#${v:4:2}))" -le 59 ] && [ "$o" -ge -43200 ] && [ "$o" -le 50400 ]; then off=$o; fi
      ;;
  esac
  s=$(((($1 + off) % 86400 + 86400) % 86400))
  printf -v HQ_HHMM '%02d:%02d' $((s / 3600)) $((s % 3600 / 60))
}
hq_clock() {
  hq_clock_set "$1" || return 1
  printf '%s' "$HQ_HHMM"
}

# --- admission ----------------------------------------------------------------------------

# Sets HQ_BODY to the lines of this request's ticket, or of its spot record when
# $1 gives the time it is sent. The owner is this engine, and the pipeline run
# and stage are those of the environment. `asked=` is left out for a call that is
# part of a spot run: nothing then writes a `포기` for it.
hq_body_set() {
  local why=- nl=$'\n'
  if [ -n "${1:-}" ]; then
    why=$HQ_SEND_WHY
  else
    case "$HQ_REASON" in 맥-스팟불가:*|맥-복귀:*) why=$HQ_REASON ;; esac
  fi
  HQ_BODY="pid=$$
fp=$HQ_MY_FP
weight=$HQ_WEIGHT
device=${O_DEVICE:--}
kind=$O_KIND
key=$O_KEY
cmd=$HQ_SUMMARY
arrived=$HQ_ARRIVED
light=$HQ_LIGHT
short=$HQ_SHORT
share=$C_MIN_SHARE
role=${HQ_ROLE:--}
top=${HQ_RTOP:--}
run=${CC_PIPELINE_RUN_ID:--}
stage=${CC_PIPELINE_STAGE_ID:--}
class=$HQ_CLASS
rule=$HQ_RULE
reserve=$HQ_RESERVE
id=$HQ_RUN_ID
reason=$why"
  [ "$HQ_RULE" != linux ] || HQ_BODY="$HQ_BODY${nl}linux_max=$C_LINUX_MAX"
  [ "$HQ_AGAIN" != 1 ] || HQ_BODY="$HQ_BODY${nl}again=1"
  [ -z "${1:-}" ] || HQ_BODY="$HQ_BODY${nl}sent=$1"
  [ -n "$HQ_PART" ] || HQ_BODY="$HQ_BODY${nl}asked=$HQ_ASKED"
  HQ_BODY="$HQ_BODY${nl}repo=${HQ_ORIGIN:--}"
}

# Puts this engine's ticket under the name HQ_TICKET, or under a new one when
# that is empty. The name is set before the file is placed, so a signal that
# ends the wait right after also removes the file. 1 when it cannot be written;
# an older ticket of the name is then removed too.
hq_ticket_put() {
  local now grade
  hq_now_set
  now=$HQ_NOW
  if [ -z "${HQ_ARRIVED:-}" ] || [ "$HQ_ARRIVED" -gt "$now" ]; then HQ_ARRIVED=$now; fi
  grade=b
  [ "$O_KIND" != 대화형 ] || grade=a
  if [ -z "$HQ_TICKET" ]; then
    HQ_SEQ=$((HQ_SEQ + 1))
    printf -v HQ_TICKET '%s-%010d-%010d-%06d' "$grade" "$HQ_ARRIVED" "$$" "$HQ_SEQ"
  fi
  hq_body_set
  HQ_T_BODY=$HQ_BODY
  if ! hq_put "$HQ_DIR/tickets/$HQ_TICKET" "$HQ_T_BODY"; then
    HQ_BROKEN="표를 쓸 수 없음(${HQ_DIR})"
    hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
    HQ_TICKET=""
    return 1
  fi
}

# --- placement ----------------------------------------------------------------------------

# 0 when $1 is a reason spot.sh and its verdict file give for a run that was not
# made.
hq_spot_why() {
  case "$1" in
    설정없음|실행기없음|꺼짐|자격없음|상한|동시상한|보낼것없음|용량없음|중단|시간초과|미완|도구없음|결과없음|결과거부|요청거부) return 0 ;;
  esac
  return 1
}

# Asks spot.sh whether a run can be sent now. Sets HQ_READY to nothing when it
# can, else to the reason; `실행기없음` when there is no spot.sh or its answer
# cannot be read.
hq_spot_ready() {
  local out rc
  HQ_READY=실행기없음
  [ -f "$HQ_SELF_DIR/spot.sh" ] || return 0
  out=$(exec bash "$HQ_SELF_DIR/spot.sh" ready 2>/dev/null < /dev/null)
  rc=$?
  if [ "$rc" -eq 0 ]; then
    HQ_READY=""
  elif [ "$rc" -eq 1 ] && hq_spot_why "$out"; then
    HQ_READY=$out
  fi
  return 0
}

# Sets HQ_CLASS and HQ_REASON to spot.sh's answer for command "$@", with the
# names of --front given as empty assignments of `env`. An answer that cannot be
# had or read is stay, and so is a run outside a git work tree, which spot.sh is
# not asked about.
hq_spot_class() {
  local out cls repo why n tab=$'\t'
  local -a ask=()
  HQ_CLASS=stay
  HQ_REASON=맥-남김:설정오류
  [ -f "$HQ_SELF_DIR/spot.sh" ] || return 0
  if [ -z "$HQ_TOP_RAW" ]; then
    HQ_REASON=맥-남김:레포밖
    return 0
  fi
  if [ "${#O_FRONT[@]}" -gt 0 ]; then
    ask=(env)
    for n in "${O_FRONT[@]}"; do ask+=("$n="); done
  fi
  out=$(exec bash "$HQ_SELF_DIR/spot.sh" class --top "$HQ_TOP_RAW" -- ${ask[@]+"${ask[@]}"} "$@" 2>/dev/null < /dev/null) || return 0
  IFS=$tab read -r cls repo why <<< "$out"
  : "$repo"
  case "$cls" in
    macos) HQ_CLASS=macos; HQ_REASON=맥-macos ;;
    linux) HQ_CLASS=linux; HQ_REASON=- ;;
    stay)
      case "$why" in
        비밀|로컬결과|미등록|커밋안됨|꺼짐|설정오류|대역) HQ_REASON="맥-남김:$why" ;;
      esac
      ;;
  esac
}

# Decides where this request may run, for command "$@" or, without one, for a
# place its caller works in by itself. Sets HQ_CLASS, HQ_RULE, HQ_REASON and
# HQ_RESERVE. A light run is not classified and is never sent.
hq_place() {
  [ "$HQ_LIGHT" != 1 ] || return 0
  if [ -n "$HQ_PART" ] || [ "$O_KIND" = ci ] || [ "${O_DEVICE:--}" != - ]; then
    HQ_CLASS=macos
    HQ_REASON=맥-macos
  elif [ "$#" -eq 0 ]; then
    HQ_CLASS=stay
    HQ_REASON=맥-남김:자리만
  elif [ "$HQ_ROLE" = serve ]; then
    HQ_CLASS=stay
    HQ_REASON=맥-남김:로컬결과
  else
    hq_spot_class "$@"
  fi
  HQ_RULE=$HQ_CLASS
  [ "$HQ_CLASS" != macos ] || return 0
  hq_spot_ready
  # With spot off for good there is nowhere else to run: no room is left aside.
  # While it is only held up, the room stays.
  case "$HQ_READY" in
    설정없음|꺼짐|실행기없음|도구없음) HQ_RESERVE=0 ;;
    *) HQ_RESERVE=$C_MACOS_RESERVE ;;
  esac
  if [ "$HQ_CLASS" = linux ] && [ -n "$HQ_READY" ]; then
    HQ_RULE=stay
    HQ_REASON="맥-스팟불가:$HQ_READY"
  fi
}

# Sets HQ_LIMIT to the factor times the CPU count as an integer, in units of the
# last of HQ_DIGITS decimals: hundredths, or finer when the factor has more
# decimals. 1 when the factor is too long for that.
hq_load_limit() {
  local whole=${C_LOAD_FACTOR%%.*} frac=""
  case "$C_LOAD_FACTOR" in *.*) frac=${C_LOAD_FACTOR#*.} ;; esac
  while [ "${#frac}" -lt 2 ]; do frac="${frac}0"; done
  [ $((${#whole} + ${#frac})) -le 11 ] || return 1
  hq_ncpu_set
  HQ_DIGITS=${#frac}
  HQ_LIMIT=$((10#$whole$frac * HQ_NCPU))
}

# 0 when the load is below the factor times the CPU count, or cannot be read. A
# load already in HQ_LOAD1 is not read again. The decimals cut off a load do not
# matter: it is below the limit when what is left of it is.
hq_load_ok() {
  local whole frac=""
  [ -n "$HQ_LOAD1" ] || hq_load1_set
  [ -n "$HQ_LOAD1" ] || return 0
  if hq_load_limit; then
    whole=${HQ_LOAD1%%.*}
    case "$HQ_LOAD1" in *.*) frac=${HQ_LOAD1#*.} ;; esac
    if [ "${#whole}" -le 7 ] && [[ "$whole$frac" =~ ^[0-9]+$ ]]; then
      frac="${frac}00000000000"
      [ "$((10#$whole${frac:0:HQ_DIGITS}))" -lt "$HQ_LIMIT" ]
      return
    fi
  fi
  hq_ncpu_set
  awk -v l="$HQ_LOAD1" -v f="$C_LOAD_FACTOR" -v n="$HQ_NCPU" 'BEGIN { exit !(l + 0 < f * n) }'
}

# Sets HQ_LINE to the load below which hq_load_ok passes.
hq_load_line() {
  local d
  if hq_load_limit; then
    printf -v d '%0*d' $((HQ_DIGITS + 1)) "$HQ_LIMIT"
    printf -v HQ_LINE '%g' "${d:0:${#d}-HQ_DIGITS}.${d:${#d}-HQ_DIGITS}"
  else
    hq_ncpu_set
    HQ_LINE=$(awk -v f="$C_LOAD_FACTOR" -v n="$HQ_NCPU" 'BEGIN { printf "%g", f * n }')
  fi
}

# Sets HQ_LEFT to the seconds of the settle time left at time $1; 0 or less once
# it is past.
hq_settle_left() {
  local last=""
  if [ -f "$HQ_DIR/last-admit" ]; then
    IFS= read -r last < "$HQ_DIR/last-admit" 2>/dev/null || true
  fi
  case "$last" in
    ''|*[!0-9]*) HQ_LEFT=0 ;;
    *) HQ_LEFT=$((C_SETTLE_SECS - ($1 - 10#$last))) ;;
  esac
}

# Sets HQ_ORDER to the tickets in admission order at time $1, one `<rank>
# <arrived> <name> <weight> <light> <share> <short> <rule> <reserve> <linux_max>
# <device>` line each. Rank 0 is a macos ticket and every one older than
# C_AGE_SECS; then come the interactive ones (a) and the others (b). In one rank
# the earlier arrival goes first, then the lower name.
hq_ticket_order() {
  local f nl=$'\n' name eg n=0 i j
  # Names compare by byte: every waiting engine has to see the same order.
  local LC_ALL=C
  local -a ranks=() times=() names=() lines=()
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    hq_rule_set ticket
    name=${f##*/}
    eg=${name:0:1}
    if [ "$R_rule" = macos ] || [ $(($1 - R_arrived)) -gt "$C_AGE_SECS" ]; then eg=0; fi
    i=$n
    while [ "$i" -gt 0 ]; do
      j=$((i - 1))
      if [[ "${ranks[j]}" < "$eg" ]]; then break; fi
      if [ "${ranks[j]}" = "$eg" ]; then
        if [ "${times[j]}" -lt "$R_arrived" ]; then break; fi
        if [ "${times[j]}" -eq "$R_arrived" ] && [[ "${names[j]}" < "$name" ]]; then break; fi
      fi
      ranks[i]=${ranks[j]}
      times[i]=${times[j]}
      names[i]=${names[j]}
      lines[i]=${lines[j]}
      i=$j
    done
    ranks[i]=$eg
    times[i]=$R_arrived
    names[i]=$name
    # The device is the last field: `read` hands it the rest of the line, so a
    # device key with a space (a simulator name) stays whole.
    lines[i]="$eg $R_arrived $name $R_weight $R_light $R_share $R_short $R_rule $R_reserve $R_linux_max ${R_device:--}"
    n=$((n + 1))
  done
  HQ_ORDER=""
  for ((i = 0; i < n; i++)); do HQ_ORDER="$HQ_ORDER${lines[i]}$nl"; done
}

# Estimates the wait of ticket $1 with weight key $2, as if every live lease and
# every ticket ahead ran one after another. Sets HQ_ETA_NOW, HQ_ETA_START (the
# seconds until it starts), HQ_ETA_OWN (its own recorded seconds, or nothing),
# HQ_ETA_UNKNOWN (the runs that add no time for want of a usable record) and
# HQ_ETA_BORROWED (the runs whose time is their family's). 1 when the ticket is
# not in the queue. Reads the store without the lock.
hq_eta() {
  local f name left found=0
  hq_now_set
  HQ_ETA_NOW=$HQ_NOW
  HQ_ETA_START=0
  HQ_ETA_OWN=""
  HQ_ETA_UNKNOWN=0
  HQ_ETA_BORROWED=0
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    [ "$R_role" != serve ] || continue
    hq_dur_est "$R_key"
    case "$R_admitted" in ''|*[!0-9]*) HQ_EST="" ;; esac
    left=-1
    [ -z "$HQ_EST" ] || left=$((HQ_EST - (HQ_ETA_NOW - 10#$R_admitted)))
    hq_eta_add "$left"
  done
  hq_ticket_order "$HQ_ETA_NOW"
  while read -r _ _ name _; do
    [ -n "$name" ] || continue
    if [ "$name" = "$1" ]; then found=1; break; fi
    hq_rec_read "$HQ_DIR/tickets/$name" || continue
    hq_dur_est "$R_key"
    hq_eta_add "${HQ_EST:--1}"
  done <<EOF
$HQ_ORDER
EOF
  [ "$found" = 1 ] || return 1
  hq_dur_est "$2"
  HQ_ETA_OWN=$HQ_EST
  [ "$HQ_EST_SRC" != family ] || HQ_ETA_BORROWED=$((HQ_ETA_BORROWED + 1))
  return 0
}

# Adds one run ahead with $1 seconds left to the estimate; a negative count is a
# run whose end nothing tells.
hq_eta_add() {
  if [ "$1" -lt 0 ]; then
    HQ_ETA_UNKNOWN=$((HQ_ETA_UNKNOWN + 1))
    return 0
  fi
  HQ_ETA_START=$((HQ_ETA_START + $1))
  [ "$HQ_EST_SRC" != family ] || HQ_ETA_BORROWED=$((HQ_ETA_BORROWED + 1))
}

# Sets HQ_AT to the moment $1 seconds after $2 in words. The minutes round up; a
# lower bound ($3 above 0) rounds down, so that it stays one.
hq_eta_at() {
  if [ "$3" -gt 0 ]; then
    hq_clock_set $(($2 + $1)) || return 1
    HQ_AT="최소 $(($1 / 60))분 뒤($HQ_HHMM 이후)"
  else
    hq_clock_set $(($2 + $1 + 59)) || return 1
    HQ_AT="$HQ_HHMM($((($1 + 59) / 60))분 뒤)"
  fi
}

# The estimate part of a wait line for ticket $1 with weight key $2, printed and
# left in HQ_ETA_TEXT. 1 with neither when there is none.
hq_eta_text() {
  local s e="모름(이 실행의 기록 없음)" more=""
  hq_eta "$1" "$2" || return 1
  hq_eta_at "$HQ_ETA_START" "$HQ_ETA_NOW" "$HQ_ETA_UNKNOWN" || return 1
  s=$HQ_AT
  if [ -n "$HQ_ETA_OWN" ]; then
    hq_eta_at $((HQ_ETA_START + HQ_ETA_OWN)) "$HQ_ETA_NOW" "$HQ_ETA_UNKNOWN" || return 1
    e=$HQ_AT
  fi
  [ "$HQ_ETA_UNKNOWN" -eq 0 ] || more=" · 근거 없는 실행 ${HQ_ETA_UNKNOWN}개"
  [ "$HQ_ETA_BORROWED" -eq 0 ] || more="$more · 어림 ${HQ_ETA_BORROWED}개(비슷한 명령의 기록)"
  HQ_ETA_TEXT="예상 시작 $s · 끝 $e$more · 하나씩 돌 때 기준"
  printf '%s' "$HQ_ETA_TEXT"
}

# When the lease in the R_ variables ends, as `status` shows it at time $1.
hq_lease_end() {
  local left c guess=""
  if [ "$R_role" = serve ]; then printf '해당 없음(서버)'; return 0; fi
  case "$R_admitted" in ''|*[!0-9]*) printf '모름(입장 시각 없음)'; return 0 ;; esac
  hq_dur_est "$R_key"
  if [ -z "$HQ_EST" ]; then printf '모름(기록 없음)'; return 0; fi
  left=$((HQ_EST - ($1 - 10#$R_admitted)))
  if [ "$left" -lt 0 ]; then printf '모름(기록보다 오래 돎)'; return 0; fi
  c=$(hq_clock $(($1 + left + 59))) || return 1
  [ "$HQ_EST_SRC" != family ] || guess=", 어림"
  printf '%s(%s분 뒤%s)' "$c" $(((left + 59) / 60)) "$guess"
}

# Which ticket goes in at time $1. Reads the store and writes nothing: dead
# owners are the caller's to reap. Sets HQ_CAND (the ticket, or empty),
# HQ_AHEAD (tickets before this engine's), HQ_USED, and HQ_WHY with
# HQ_WHY_NAME: every condition the first ticket that cannot go in fails, and
# its name; both empty when there is none.
#
# Tickets are taken in order. A heavy ticket behind a blocked one waits; a
# light one is judged on capacity alone, except behind a heavy ticket that has
# been blocked by capacity for more than C_AGE_SECS since it arrived. A ticket
# that waits only for the one before it gives no reason of its own. Only its
# owner lets a ticket in, so a heavy one is held to the share its owner wrote:
# a ticket picked here that its owner keeps out would hold back all the others.
#
# HQ_CAND_EXTRA is 1 when HQ_CAND goes into the extra place, else 0: a short
# ticket held back by capacity, or by a heavy one waiting on capacity, for
# HQ_SHORT_WAIT_SECS since it arrived, while no lease of weight 0 is there. Such
# a lease keeps its device and counts for nothing else.
#
# The rule of a heavy ticket adds to that. A macos ticket goes in whatever the
# capacity, the load, the settle time and the tickets before it while no other
# macos run is there, and by the conditions above beside one. A stay ticket also
# leaves its reserve free of runs that are not macos, unless no heavy one of
# those is there: a ticket heavier than what the reserve leaves could else never
# go in beside light runs. Held back by nothing but the reserve, it does not hold
# back a later macos ticket. A linux ticket, held to the conditions of a stay
# one, also needs fewer linux runs than its linux_max, no macos run or ticket and
# no stay ticket, even with no lease there. Of the heavy tickets it holds back
# later linux ones only. HQ_MACOS is 1 when a heavy macos run is there or waits,
# else 0.
#
# With `look` as $2 this is the look a waiting engine takes without the lock. It
# differs in one thing: the load is read only for this engine's own ticket, when
# nothing else holds that back. A heavy ticket of another owner that may be held
# back by the load, and by nothing else, counts as blocked by it, and the
# tickets after it are judged: when the load does let it in, its owner sees to
# that.
hq_decide() {
  local now=$1 look=${2:-} f nl=$'\n' used=0 nlease=0 ldevs="" arr name w d lt ahead=0 mine_seen=0 o
  local blocked=0 guard=0 fits why share st taken=0 extra
  local rule res lmax nmac=0 nlin=0 rest=0 wmac=0 wstay=0 rblocked=0 lblocked=0 held rwhy lwhy over
  HQ_CAND=""
  HQ_CAND_EXTRA=0
  HQ_WHY=""
  HQ_WHY_NAME=""
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    ldevs="$ldevs$R_device$nl"
    [ "$R_role" != serve ] || continue
    if [ "$((10#$R_weight))" -eq 0 ]; then taken=1; continue; fi
    used=$((used + R_weight))
    nlease=$((nlease + 1))
    hq_rule_set lease
    case "$R_rule" in
      macos) nmac=$((nmac + 1)) ;;
      stay) rest=$((rest + R_weight)) ;;
      linux) rest=$((rest + R_weight)); nlin=$((nlin + 1)) ;;
    esac
  done
  hq_ticket_order "$now"
  HQ_USED=$used
  while read -r _ _ _ _ _ _ _ rule _; do
    case "$rule" in
      macos|old-macos) wmac=$((wmac + 1)) ;;
      stay|old-stay) wstay=$((wstay + 1)) ;;
    esac
  done <<EOF
$HQ_ORDER
EOF
  HQ_MACOS=0
  [ $((nmac + wmac)) -eq 0 ] || HQ_MACOS=1
  while read -r _ arr name w lt share st rule res lmax d; do
    [ -n "$name" ] || continue
    if [ "$name" = "$HQ_TICKET" ]; then mine_seen=1; fi
    [ "$mine_seen" = 1 ] || ahead=$((ahead + 1))
    [ -z "$HQ_CAND" ] || continue
    why=""
    o=""
    while IFS= read -r o; do
      [ -n "$o" ] || continue
      if hq_dev_clash "$d" "$o"; then o=clash; break; fi
    done <<EOF
$ldevs
EOF
    if [ "$o" = clash ]; then
      why="장치 $d"
    elif { [ "$nlease" -eq 0 ] && [ "$rule" != linux ]; } || { [ "$rule" = macos ] && [ "$nmac" -eq 0 ]; }; then
      HQ_CAND=$name
    else
      rwhy=""
      lwhy=""
      fits=0
      [ $((used + w)) -gt "$C_CAPACITY" ] || fits=1
      if [ "$lt" = 1 ]; then
        extra=0
        if [ "$st" = 1 ] && [ "$taken" = 0 ] && [ $((now - arr)) -ge "$HQ_SHORT_WAIT_SECS" ]; then extra=1; fi
        if [ "$extra" = 1 ] && { [ "$guard" = 1 ] || [ "$fits" = 0 ]; }; then
          HQ_CAND=$name
          HQ_CAND_EXTRA=1
          continue
        fi
        [ "$guard" = 0 ] || continue
      else
        case "$rule" in
          macos) held=$blocked ;;
          linux) held=$((blocked + rblocked + lblocked)) ;;
          *) held=$((blocked + rblocked)) ;;
        esac
        [ "$held" -eq 0 ] || continue
      fi
      [ "$fits" = 1 ] || why="무게 $((used + w))/${C_CAPACITY}"
      if [ "$lt" != 1 ]; then
        if [ "$nlease" -gt 0 ]; then
          hq_settle_left "$now"
          [ "$HQ_LEFT" -le 0 ] || why="${why:+$why, }안정 ${HQ_LEFT}초 남음"
          if [ "$rule" != macos ] && [ "$res" -gt 0 ] && [ "$rest" -gt 0 ] && [ $((rest + w)) -gt $((C_CAPACITY - res)) ]; then
            rwhy="macOS 몫 $((rest + w))/$((C_CAPACITY - res))"
          fi
        fi
        if [ "$rule" = linux ]; then
          [ "$nlin" -lt "$lmax" ] || lwhy="맥의 Linux $nlin/$lmax"
          [ "$HQ_MACOS" = 0 ] || lwhy="${lwhy:+$lwhy, }macOS 실행 먼저"
          [ "$wstay" -eq 0 ] || lwhy="${lwhy:+$lwhy, }맥에 남는 실행 먼저"
        fi
        if [ "$nlease" -gt 0 ] && [ $((used + w)) -gt "$share" ]; then
          if [ -z "$look" ]; then
            over=1
            ! hq_load_ok || over=0
          else
            over=0
            if [ -z "$why$rwhy$lwhy" ]; then
              if [ "$name" != "$HQ_TICKET" ] || ! hq_load_ok; then over=1; fi
            fi
          fi
          if [ "$over" = 1 ]; then
            hq_load_line
            why="${why:+$why, }부하 선 $HQ_LINE"
          fi
        fi
        if [ "$fits" = 0 ] && [ $((now - arr)) -gt "$C_AGE_SECS" ]; then guard=1; fi
      fi
      if [ -z "$why$rwhy$lwhy" ]; then
        HQ_CAND=$name
      elif [ "$rule" = linux ]; then
        lblocked=1
      elif [ -n "$why" ]; then
        blocked=1
      else
        rblocked=1
      fi
      [ -z "$rwhy" ] || why="${why:+$why, }$rwhy"
      [ -z "$lwhy" ] || why="${why:+$why, }$lwhy"
    fi
    if [ -n "$why" ] && [ -z "$HQ_WHY" ]; then
      HQ_WHY=$why
      HQ_WHY_NAME=$name
    fi
  done <<EOF
$HQ_ORDER
EOF
  HQ_AHEAD=$ahead
}

# 0 when this engine's ticket, not to go in at time $1 by what hq_decide has just
# set, is a linux one to send, for the reason in HQ_SEND_WHY.
hq_send_due() {
  [ "$HQ_RULE" = linux ] || return 1
  if [ "$HQ_MACOS" = 1 ]; then
    HQ_SEND_WHY=스팟-macos
  elif [ "$C_LINUX_MAX" -eq 0 ] || [ $(($1 - HQ_ARRIVED)) -ge "$C_SPOT_AFTER_SECS" ]; then
    HQ_SEND_WHY=스팟-넘침
  else
    return 1
  fi
}

# One admission decision, under the lock. 0 when this engine's ticket was
# admitted: the lease is written (owner HQ_LEASE_PID) and the ticket removed. 1
# when it waits on, 2 when a file cannot be written (HQ_BROKEN says which), 3
# when it is a linux ticket to send, for the reason in HQ_SEND_WHY. A lease in
# the extra place has weight 0. Leaves what hq_decide set for the progress line.
hq_try_admit() {
  local now w
  hq_now_set
  now=$HQ_NOW
  HQ_LOAD1=""
  hq_reap "$now"
  if [ ! -f "$HQ_DIR/tickets/$HQ_TICKET" ]; then
    if ! hq_put "$HQ_DIR/tickets/$HQ_TICKET" "$HQ_T_BODY"; then
      HQ_BROKEN="표를 쓸 수 없음(${HQ_DIR})"
      return 2
    fi
  fi
  hq_decide "$now"
  if [ "$HQ_CAND" != "$HQ_TICKET" ]; then
    hq_send_due "$now" || return 1
    return 3
  fi
  hq_rec_read "$HQ_DIR/tickets/$HQ_TICKET" || return 1
  w=$R_weight
  [ "$HQ_CAND_EXTRA" != 1 ] || w=0
  # Named before the file is placed: a signal from then on ends the wait through
  # hq_on_wait_signal, which removes only the lease HQ_LEASE names.
  HQ_LEASE=$HQ_TICKET
  if ! hq_put "$HQ_DIR/leases/$HQ_TICKET" "pid=$HQ_LEASE_PID
fp=$HQ_LEASE_FP
weight=$w
device=${R_device:--}
kind=$R_kind
key=$R_key
cmd=$R_cmd
arrived=$R_arrived
admitted=$now
role=${R_role:--}
top=${R_top:--}
run=$R_run
stage=$R_stage
class=${R_class:--}
rule=${R_rule:--}
light=$R_light"; then
    HQ_LEASE=""
    HQ_BROKEN="리스를 쓸 수 없음(${HQ_DIR})"
    return 2
  fi
  HQ_ADMIT_AT=$now
  hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  HQ_TICKET=""
  # The settle time waits for an admitted run's load to show; a light run has none.
  [ "$R_light" = 1 ] || hq_put "$HQ_DIR/last-admit" "$now" || true
  return 0
}

# Removes the verdict file of run id $1.
hq_verdict_rm() {
  case "$1" in ''|*[!0-9a-f]*) return 0 ;; esac
  rm -f "$HQ_DIR/spot/.verdict.$1" 2>/dev/null || true
}

# Removes this request's spot record and the verdict file that goes with it.
hq_spot_drop() {
  [ -n "$HQ_SPOT" ] || return 0
  hq_verdict_rm "$HQ_RUN_ID"
  hq_rm "$HQ_DIR/spot/$HQ_SPOT" || true
  HQ_SPOT=""
}

hq_on_wait_signal() {
  trap '' INT TERM HUP
  hq_unlock
  [ -z "$HQ_PIPE" ] || rm -f "$HQ_PIPE"
  [ -z "$HQ_TICKET" ] || hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  [ -z "$HQ_LEASE" ] || hq_rm "$HQ_DIR/leases/$HQ_LEASE" || true
  hq_spot_drop
  hq_note 포기 "$(hq_now)"
  exit $((128 + $1))
}

# Writes this request's ticket again as a stay one with reason $1, under its
# old name and arrival. It keeps the reserve it queued with and is not sent
# again. 2 when the lock or the ticket cannot be had.
hq_stay_put() {
  local rc=0
  HQ_RULE=stay
  HQ_REASON=$1
  hq_lock || return 2
  hq_ticket_put || rc=2
  hq_spot_drop
  hq_unlock
  return "$rc"
}

# Turns this engine's ticket into a spot record with a new run id. When there is
# no id to be had or the record cannot be written, 1: the ticket is still there
# and the run can wait on this host. 2 when the lock cannot be had. Nothing is
# sent then either.
hq_spot_take() {
  local id
  id=$(LC_ALL=C od -An -N16 -tx1 /dev/urandom 2>/dev/null)
  id=${id//[^0-9a-f]/}
  [ "${#id}" -eq 32 ] || return 1
  hq_lock || return 2
  HQ_SENT=$(hq_now)
  HQ_RUN_ID=$id
  hq_body_set "$HQ_SENT"
  HQ_SPOT=$HQ_TICKET
  if ! hq_put "$HQ_DIR/spot/$HQ_SPOT" "$HQ_BODY"; then
    HQ_SPOT=""
    HQ_RUN_ID=-
    HQ_SENT=""
    hq_unlock
    return 1
  fi
  hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  HQ_TICKET=""
  HQ_REASON=$HQ_SEND_WHY
  hq_unlock
  return 0
}

# Looks through the entries of the store. Sets HQ_SEEN to their names, HQ_BAD to
# the names of those that cannot be read or whose owner looks gone, HQ_OWNERS to
# the owners of the others, and HQ_NEWS to 1 when a name was not in HQ_SEEN
# before or a bad one is not in HQ_STUCK, else 0.
hq_scan() {
  local f name nl=$'\n' tab=$'\t' seen=$'\n' bad=$'\n'
  HQ_NEWS=0
  HQ_OWNERS=""
  for f in "$HQ_DIR"/spot/[ab]-* "$HQ_DIR"/tickets/[ab]-* "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    name=${f#"$HQ_DIR"/}
    seen="$seen$name$nl"
    case "$HQ_SEEN" in *"$nl$name$nl"*) ;; *) HQ_NEWS=1 ;; esac
    if hq_rec_read "$f"; then
      case "$R_pid" in
        ''|*[!0-9]*) ;;
        *)
          if [ -n "$R_fp" ] && kill -0 "$R_pid" 2>/dev/null; then
            HQ_OWNERS="$HQ_OWNERS$R_pid$tab$R_fp$nl"
            continue
          fi
          ;;
      esac
    elif [ ! -f "$f" ]; then
      continue
    fi
    bad="$bad$name$nl"
    case "$HQ_STUCK" in *"$nl$name$nl"*) ;; *) HQ_NEWS=1 ;; esac
  done
  HQ_SEEN=$seen
  HQ_BAD=$bad
}

# Notes the store as a refused try under the lock left it. An entry that looked
# bad before that try and does still is one the reap keeps, as of a process of
# another user, which `kill -0` cannot tell from a dead one: it goes to HQ_STUCK
# and is no reason to take the lock again.
hq_scan_kept() {
  local before=$HQ_BAD name nl=$'\n'
  hq_scan
  HQ_STUCK=$nl
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    case "$HQ_BAD" in *"$nl$name$nl"*) HQ_STUCK="$HQ_STUCK$name$nl" ;; esac
  done <<EOF
$before
EOF
}

# 0 when an owner in HQ_OWNERS is no longer the process that started then, judged
# by one ps. 1 also when ps says nothing.
hq_owner_changed() {
  local pids="" pid fp a b c d e out have=$'\n' nl=$'\n'
  while IFS=$'\t' read -r pid _; do
    [ -z "$pid" ] || pids="$pids,$pid"
  done <<EOF
$HQ_OWNERS
EOF
  [ -n "$pids" ] || return 1
  out=$(LC_ALL=C exec ps -o pid=,lstart= -p "${pids#,}" 2>/dev/null)
  [ -n "$out" ] || return 1
  while read -r pid a b c d e _; do
    have="$have$pid $a $b $c $d $e$nl"
  done <<EOF
$out
EOF
  while IFS=$'\t' read -r pid fp; do
    [ -n "$pid" ] || continue
    case "$have" in *"$nl$pid $fp$nl"*) ;; *) return 0 ;; esac
  done <<EOF
$HQ_OWNERS
EOF
  return 1
}

# The look of a waiting engine at time $1, without the lock. 0 when there is a
# reason to take the lock and be judged again: this engine's ticket is gone, an
# owner is, an entry is there that was not or cannot be read, or the ticket may
# go in or is to be sent. With 1 as $2 it leaves in the variables of hq_decide
# what a try under the lock would, for the progress line.
hq_look() {
  local how=look
  [ -f "$HQ_DIR/tickets/$HQ_TICKET" ] || return 0
  if [ "$2" = 1 ]; then
    how=""
    HQ_STUCK=$'\n'
  fi
  hq_scan
  [ "$HQ_NEWS" = 0 ] || return 0
  hq_decide "$1" "$how"
  [ "$HQ_CAND" != "$HQ_TICKET" ] || return 0
  hq_send_due "$1"
}

# Opens a pipe nobody writes to, on the first free descriptor from 9 down, for a
# pause that starts no process. HQ_PIPE_FD stays empty when that cannot be done.
hq_pipe_open() {
  local fd
  HQ_PIPE_FD=""
  for fd in 9 8 7 6 5 4 3; do
    if ! { eval ": >&$fd"; } 2>/dev/null && ! { eval ": <&$fd"; } 2>/dev/null; then
      HQ_PIPE="${TMPDIR:-/tmp}/cc-hostq-wait.$$.$RANDOM"
      if mkfifo -m 600 "$HQ_PIPE" 2>/dev/null; then
        if { eval "exec $fd<>\"\$HQ_PIPE\""; } 2>/dev/null; then HQ_PIPE_FD=$fd; fi
        rm -f "$HQ_PIPE"
      fi
      HQ_PIPE=""
      return 0
    fi
  done
}

# Closes it again, so that no command started later holds it.
hq_pipe_close() {
  [ -n "$HQ_PIPE_FD" ] || return 0
  eval "exec $HQ_PIPE_FD>&-"
  HQ_PIPE_FD=""
}

# Waits until this engine's ticket is admitted, printing one line when the first
# try is refused and the progress line every 60 seconds. 0 when admitted, 2 when
# the queue broke on the way, 3 when the run is to be made by spot.sh: its spot
# record is then written, its ticket gone and no lease held. A run whose spot
# record cannot be made waits on as a stay one, after one warning.
#
# The first turn takes the lock, and so does one after the ticket was written
# again or an owner was found changed (`try`); any other one only when hq_look
# says so.
hq_wait() {
  local start now last first=1 try=1 minute rc
  HQ_CLOCK0=""
  hq_now_set
  case "$HQ_NOW" in ''|*[!0-9]*) ;; *) HQ_CLOCK0=$((HQ_NOW - SECONDS)) ;; esac
  start=$HQ_NOW
  last=$start
  while :; do
    hq_now_set
    now=$HQ_NOW
    HQ_LOAD1=""
    minute=0
    [ $((now - last)) -lt 60 ] || minute=1
    if [ "$try" = 1 ] || hq_look "$now" "$minute"; then
      try=0
      rc=2
      hq_lock || break
      hq_try_admit
      rc=$?
      [ "$rc" -ne 1 ] || hq_scan_kept
      hq_unlock
      case "$rc" in 0|2) break ;; esac
      if [ "$rc" -eq 3 ]; then
        try=1
        hq_spot_ready
        if [ -z "$HQ_READY" ]; then
          hq_spot_take
          rc=$?
          [ "$rc" -ne 0 ] || rc=3
          [ "$rc" -eq 1 ] || break
          hq_msg "경고 — 스팟 기록을 쓸 수 없음(${HQ_DIR}), 맥에서 기다린다"
          rc=2
          hq_stay_put "맥-스팟불가:실행기없음" || break
          continue
        fi
        hq_msg "스팟으로 보낼 수 없음(${HQ_READY}) — 맥에서 기다린다"
        rc=2
        hq_stay_put "맥-스팟불가:$HQ_READY" || break
        continue
      fi
      hq_now_set
      now=$HQ_NOW
    fi
    if [ "$first" = 1 ]; then
      first=0
      hq_pipe_open
      HQ_ETA_TEXT=""
      hq_eta_text "$HQ_TICKET" "$O_KEY" > /dev/null 2>&1 || HQ_ETA_TEXT=""
      hq_msg "줄에 섬 — 앞 ${HQ_AHEAD:-?}개${HQ_ETA_TEXT:+ · $HQ_ETA_TEXT}"
    fi
    if [ $((now - last)) -ge 60 ]; then
      HQ_ETA_TEXT=""
      hq_eta_text "$HQ_TICKET" "$O_KEY" > /dev/null 2>&1 || HQ_ETA_TEXT=""
      [ -n "$HQ_LOAD1" ] || hq_load1_set
      hq_msg "대기 $((now - start))초 — 앞 ${HQ_AHEAD}개 · 사용 무게 ${HQ_USED}/${C_CAPACITY} · load1 ${HQ_LOAD1}${HQ_ETA_TEXT:+ · $HQ_ETA_TEXT} · 막힘 ${HQ_WHY:-없음}"
      last=$now
      if hq_owner_changed; then
        try=1
        continue
      fi
    fi
    hq_poll
    case "$HQ_PIPE_FD:$HQ_POLL" in
      [3-9]:[1-9]|[3-9]:[1-9][0-9]) hq_pause ;;
      *) sleep "$HQ_POLL" ;;
    esac
  done
  hq_pipe_close
  HQ_CLOCK0=""
  return "$rc"
}

# --- subcommands ---------------------------------------------------------------------------

hq_usage() {
  hq_msg "사용법 — hostq.sh run [--kind 대화형|무인|ci] [--key <키>] [--weight <n>] [--device <장치 키>] [--arrived <epoch>] [--front <변수 이름>]… -- <명령…> | acquire --owner-pid <pid> [같은 선택] | release --owner-pid <pid> | cancel --run <런 id> --ended <epoch 초> | status | short [run 과 같은 선택] -- <명령…>"
  exit 2
}

# Reads the shared options into O_ variables; O_REST is the count consumed.
hq_parse_opts() {
  O_KIND=""; O_KEY=""; O_WEIGHT=""; O_DEVICE=""; O_OWNER=""; O_ARRIVED=""; O_REST=0
  O_FRONT=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --front)
        [ "$#" -ge 2 ] || hq_usage
        case "$2" in ''|[0-9]*|*[!A-Za-z0-9_]*) hq_usage ;; esac
        O_FRONT+=("$2"); shift 2; O_REST=$((O_REST + 2)) ;;
      --arrived)
        [ "$#" -ge 2 ] || hq_usage
        case "$2" in ''|*[!0-9]*) hq_usage ;; esac
        O_ARRIVED=$2; shift 2; O_REST=$((O_REST + 2)) ;;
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
    if hq_toplevel "$PWD"; then
      HQ_TOP_RAW=$HQ_TOP
      HQ_RTOP=${HQ_TOP//$'\n'/%0A}
    fi
    HQ_V=pass
    HQ_V_ROLE=""
    HQ_V_DEVOP=""
    HQ_V_MULTI=""
    HQ_V_MASKED=""
    HQ_V_WEIGHT=""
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

# Sets HQ_ARRIVED from `--arrived`. Nothing without the option, and the ticket
# then takes the time it is written. A time later than now is cut to now where
# the ticket is written, which reads the clock already; a value longer than
# ten digits is later than any clock this engine meets, so it is set past one.
hq_arrived_set() {
  [ -n "$O_ARRIVED" ] || return 0
  if [ "${#O_ARRIVED}" -gt 10 ]; then
    HQ_ARRIVED=9999999999
  else
    HQ_ARRIVED=$((10#$O_ARRIVED))
  fi
}

# Reads and unsets the mark of a call that is part of a spot run, so that no
# command sees it.
hq_part_take() {
  HQ_PART=${CC_HOSTQ_PART_OF:-}
  unset CC_HOSTQ_PART_OF
}

# Enqueues this request, with command summary $1 and the command after it when
# there is one, and waits as hq_wait does.
hq_enqueue_wait() {
  HQ_SUMMARY=$1
  shift
  hq_weight_pick "$O_KIND" "$O_KEY" "$O_WEIGHT" "$HQ_DECL_WEIGHT" "${HQ_CMD_WEIGHT:-}" "$HQ_SHORT_OK"
  hq_arrived_set
  hq_wait_traps
  hq_note_fill
  hq_place "$@"
  if ! hq_lock; then return 2; fi
  if ! hq_ticket_put; then
    hq_unlock
    return 2
  fi
  hq_unlock
  hq_stop_if_cancelled
  hq_wait
}

# Opens the queue for a request it can no longer serve: what the request left in
# the store goes, and its `시작` is written.
hq_open_waiting() {
  [ -z "$HQ_TICKET" ] || hq_rm "$HQ_DIR/tickets/$HQ_TICKET" || true
  hq_spot_drop
  hq_open_broken
  hq_note 시작 "$(hq_now)"
  trap - INT TERM HUP
}

# --- running the command ------------------------------------------------------------------

# Sets HQ_SIGN to the number of signal $1.
hq_sig_num() {
  case "$1" in INT) HQ_SIGN=2 ;; HUP) HQ_SIGN=1 ;; *) HQ_SIGN=15 ;; esac
}

# Passes signal $1 to the command. One that comes before the launcher was told
# to become the command is kept in HQ_PENDING: it ends the run without starting
# the command, or is passed once right after the launcher was told. HQ_SIGNAL
# keeps the first one.
hq_forward() {
  HQ_SIGGED=1
  HQ_SIGNAL=${HQ_SIGNAL:-$1}
  if [ "$HQ_GO" = 1 ]; then
    kill "-$1" "$HQ_CHILD" 2>/dev/null || true
  else
    HQ_PENDING=$1
  fi
}

# The traps of an engine that runs a command.
hq_forward_traps() {
  HQ_GO=0
  HQ_PENDING=""
  HQ_SIGNAL=""
  HQ_SIGGED=0
  trap 'hq_forward INT' INT
  trap 'hq_forward TERM' TERM
  trap 'hq_forward HUP' HUP
}

# Starts command "$@" under the traps of hq_forward_traps; HQ_CHILD is its pid
# and HQ_HS the directory of its launcher's files, for hq_await. 1 when a signal
# came first: the command was then not started.
#
# Until it execs, a child of this shell is a copy of it with these traps still
# set, and a signal it gets then is lost. So the child first execs a launcher,
# which writes `up` and becomes the command only when it sees `go`; no signal
# is sent before `go` is written. The launcher ends without starting the
# command on `stop` (0), when this shell is gone (125) or when it cannot write
# `up` (126). Without a directory for the files the command starts at once,
# and a signal that comes in that moment can be lost. So a signal sent to the
# whole process group must not end the mktemp: it ignores them, and is tried
# once more for one that came before it did. This shell still notes the signal.
hq_launch() {
  HQ_HS=$(trap '' INT TERM HUP; mktemp -d "${TMPDIR:-/tmp}/cc-hostq-run.XXXXXX" 2>/dev/null) \
    || HQ_HS=$(trap '' INT TERM HUP; mktemp -d "${TMPDIR:-/tmp}/cc-hostq-run.XXXXXX" 2>/dev/null) \
    || HQ_HS=""
  if [ -z "$HQ_HS" ]; then
    if command -v perl >/dev/null 2>&1; then
      perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127;' -- "$@" 0<&0 &
    else
      "$@" 0<&0 &
    fi
    HQ_CHILD=$!
    # The run may have ended between the caller's look and the start, when the
    # scan of `cancel` found no process to signal yet.
    if hq_run_cancelled; then hq_forward TERM; fi
  else
    if command -v perl >/dev/null 2>&1; then
      perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; my $h = shift; my $pp = getppid; open(my $f, ">", "$h/up") or exit 126; close $f; until (-e "$h/go" || -e "$h/stop") { exit 125 unless kill 0, $pp; select(undef, undef, undef, 0.005); } exit 0 if -e "$h/stop"; exec { $ARGV[0] } @ARGV or exit 127;' -- "$HQ_HS" "$@" 0<&0 &
    else
      sh -c 'h=$1; shift; pp=$PPID; : > "$h/up" || exit 126; while [ ! -e "$h/go" ] && [ ! -e "$h/stop" ]; do kill -0 "$pp" 2>/dev/null || exit 125; sleep 0.01; done; [ ! -e "$h/stop" ] || exit 0; exec "$@"' hq-launch "$HQ_HS" "$@" 0<&0 &
    fi
    HQ_CHILD=$!
    while [ ! -e "$HQ_HS/up" ] && kill -0 "$HQ_CHILD" 2>/dev/null; do sleep 0.01; done
    # As above, for a run that ended before the launcher was up.
    if hq_run_cancelled; then hq_forward TERM; fi
    if [ -n "$HQ_PENDING" ]; then
      : > "$HQ_HS/stop"
      hq_await
      return 1
    fi
    : > "$HQ_HS/go"
  fi
  HQ_GO=1
  [ -z "$HQ_PENDING" ] || kill "-$HQ_PENDING" "$HQ_CHILD" 2>/dev/null || true
  return 0
}

# Waits for the command to its end. Sets HQ_RC to its status and HQ_PASSED to 1
# when a signal was passed to it, else to nothing.
hq_await() {
  HQ_PASSED=""
  # HQ_PASSED keeps every mark of a passed signal. The two assignments are one
  # command, since a trap run between two commands could set a mark that is lost.
  while :; do
    HQ_PASSED=$HQ_PASSED$HQ_SIGGED HQ_SIGGED=0
    wait "$HQ_CHILD"
    HQ_RC=$?
    [ "$HQ_SIGGED" = 1 ] || break
  done
  HQ_GO=0
  case "$HQ_PASSED" in *1*) HQ_PASSED=1 ;; *) HQ_PASSED="" ;; esac
  [ -z "$HQ_HS" ] || rm -rf "$HQ_HS"
}

# Reads verdict file $1 of run id $2. 0 when the command ran: V_RC is its exit
# status and V_START the time it started, or nothing. Else 1, with why in V_WHY,
# `결과없음` for a file that is not there or cannot be read.
hq_verdict_read() {
  local line v="" id="" res="" rc="" why=""
  V_RC=""
  V_START=""
  V_WHY=결과없음
  [ -f "$1" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      v=*) v=${line#v=} ;;
      결과=*) res=${line#결과=} ;;
      종료코드=*) rc=${line#종료코드=} ;;
      사유=*) why=${line#사유=} ;;
      실행id=*) id=${line#실행id=} ;;
      시작=*) V_START=${line#시작=} ;;
    esac
  done 2>/dev/null < "$1" || return 1
  [ "$v" = 1 ] && [ "$id" = "$2" ] || return 1
  if [ "$res" = 돌았음 ]; then
    case "$rc" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#rc}" -le 3 ] && [ "$((10#$rc))" -le 255 ] || return 1
    V_RC=$((10#$rc))
    case "$V_START" in *[!0-9]*) V_START="" ;; esac
    [ "${#V_START}" -le 10 ] || V_START=""
    return 0
  fi
  if [ "$res" = 안돌았음 ] && hq_spot_why "$why"; then V_WHY=$why; fi
  return 1
}

# Makes this request's run, command "$@", through spot.sh, which no lease covers.
# Ends the engine with the status in the verdict file when the command ran; the
# status of spot.sh itself says nothing. A signal is passed on, spot.sh waited
# for to its end, and without a result the request has then given up. Any other
# run without a result comes back: it waits as hq_wait does, 0 or 2, in its old
# place, and is not sent again. The marks of the ended child are cleared first,
# so a signal that comes before the command starts here finds none to be passed to.
hq_spot_run() {
  local v="$HQ_DIR/spot/.verdict.$HQ_RUN_ID"
  hq_stop_if_cancelled
  hq_forward_traps
  unset CC_HOSTQ_LEASE
  hq_msg "스팟으로 보냄 — ${HQ_SEND_WHY} · 실행 ${HQ_RUN_ID}"
  if hq_launch bash "$HQ_SELF_DIR/spot.sh" run --top "$HQ_TOP_RAW" --id "$HQ_RUN_ID" --verdict "$v" -- "$@"; then
    hq_await
    if hq_verdict_read "$v" "$HQ_RUN_ID"; then
      trap '' INT TERM HUP
      hq_spot_drop
      hq_note 시작 "${V_START:-$HQ_SENT}" 스팟
      exit "$V_RC"
    fi
  fi
  hq_wait_traps
  if [ -n "$HQ_SIGNAL" ]; then
    hq_sig_num "$HQ_SIGNAL"
    hq_on_wait_signal "$HQ_SIGN"
  fi
  HQ_GO=0
  HQ_PENDING=""
  HQ_CHILD=""
  HQ_SIGGED=0
  hq_msg "스팟에서 결과 없이 돌아옴(${V_WHY}) — 맥에서 기다린다"
  HQ_TICKET=$HQ_SPOT
  hq_stay_put "맥-복귀:$V_WHY" || return 2
  # Its spot record was taken for a ticket again: a scan of `cancel` may have
  # passed between the two.
  hq_stop_if_cancelled
  hq_wait
}

hq_cmd_run() {
  local rc t0 t1 c0 c1 l0 w
  hq_part_take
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
  hq_short_ok
  if [ "$HQ_ROLE" = client ] && hq_lock; then
    if hq_serve_lease; then
      hq_unlock
      hq_msg "붙음 — 서버 리스 ${HQ_JOIN}"
      exec "$@"
    fi
    hq_unlock
  fi
  hq_enqueue_wait "$(hq_summary "$@")" "$@"
  rc=$?
  if [ "$rc" -eq 3 ]; then
    hq_spot_run "$@"
    rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    hq_stop_if_cancelled
    hq_open_waiting
    exec "$@"
  fi
  hq_forward_traps
  l0=$(hq_load1)
  hq_child_ms
  c0=$HQ_CMS
  t0=$(hq_now)
  hq_stop_if_cancelled
  export CC_HOSTQ_LEASE=$HQ_LEASE
  if ! hq_launch "$@"; then
    trap '' INT TERM HUP
    hq_rm "$HQ_DIR/leases/$HQ_LEASE" || true
    HQ_LEASE=""
    hq_note 포기 "$(hq_now)"
    hq_sig_num "$HQ_PENDING"
    exit $((128 + HQ_SIGN))
  fi
  hq_note 시작 "$t0"
  hq_await
  rc=$HQ_RC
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
  # A run that failed at once, may have behind a status of 0, or was cut by a
  # signal its command answered with 0, must not make its command a short one.
  if [ -n "$O_KEY" ] && [ "$HQ_ROLE" != serve ] && [ "$rc" -lt 128 ] \
    && { [ $((t1 - t0)) -ge "$HQ_SHORT_SECS" ] || { [ "$rc" -eq 0 ] && [ -z "${HQ_V_MASKED:-}$HQ_PASSED" ]; }; }; then
    hq_dur_note "$O_KEY" $((t1 - t0)) || true
  fi
  exit "$rc"
}

hq_cmd_acquire() {
  hq_part_take
  hq_parse_opts "$@"
  [ "$O_REST" -eq "$#" ] || hq_usage
  hq_check_opts
  # A caller whose wait was cut asks again with the time of its first try.
  [ -z "$O_ARRIVED" ] || HQ_AGAIN=1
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
    hq_open_waiting
    exit 0
  fi
  hq_stop_if_cancelled
  hq_note 시작 "$HQ_ADMIT_AT"
  trap - INT TERM HUP
  hq_msg "입장 — 리스 ${HQ_LEASE} · 소유 pid ${HQ_LEASE_PID}"
  exit 0
}

# Whether the owner's work succeeded is not known here, so a lease held for less
# than HQ_SHORT_SECS leaves no duration unless it is a CI job's.
hq_cmd_release() {
  local f s
  hq_parse_opts "$@"
  [ "$O_REST" -eq "$#" ] || hq_usage
  [ -z "$O_ARRIVED" ] || hq_usage
  case "$O_OWNER" in ''|*[!0-9]*) hq_usage ;; esac
  [ -d "$HQ_DIR/leases" ] || exit 0
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    [ "$R_pid" = "$O_OWNER" ] || continue
    hq_rm "$f" || continue
    [ -n "$R_key" ] && [ "$R_role" != serve ] || continue
    case "$R_admitted" in ''|*[!0-9]*) continue ;; esac
    s=$(($(hq_now) - 10#$R_admitted))
    [ "$R_kind" = ci ] || [ "$s" -ge "$HQ_SHORT_SECS" ] || continue
    hq_dur_note "$R_key" "$s" || true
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
  # Tickets first: one admitted or sent meanwhile is then found among the leases
  # or the spot records.
  table=$(hq_ps_table)
  if [ -z "$table" ]; then hq_msg "경고 — 거두지 못함: 프로세스 목록을 읽을 수 없음"; exit 1; fi
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    hq_cancel_pick "$f" "$run" "$ended" || continue
    hq_cancel_target "$table" "$R_pid" "$R_fp" || continue
    [ "$R_stage" = - ] || printf 'stage=%s\n' "$R_stage"
    kill -TERM "$R_pid" 2>/dev/null || true
  done
  # A sent run's engine holds no lease and passes the signal to spot.sh. Its
  # record is there before its ticket goes.
  table=$(hq_ps_table)
  if [ -z "$table" ]; then hq_msg "경고 — 거두지 못함: 프로세스 목록을 읽을 수 없음"; exit 1; fi
  for f in "$HQ_DIR"/spot/[ab]-*; do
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

# Ends with 0 when a `run` of the same options and argv here would be a short
# run, else with 1. The subshell keeps a usage error's exit 2 from the caller.
hq_cmd_short() {
  if (
    hq_parse_opts "$@"
    shift "$O_REST"
    [ "$#" -gt 0 ] || exit 1
    hq_check_opts
    hq_conf_load
    [ "$C_DISABLE" != 1 ] || exit 1
    hq_derive "$@"
    hq_short_ok
    hq_weight_pick "$O_KIND" "$O_KEY" "$O_WEIGHT" "$HQ_DECL_WEIGHT" "${HQ_CMD_WEIGHT:-}" "$HQ_SHORT_OK"
    [ "$HQ_SHORT" = 1 ]
  ) > /dev/null 2>&1; then
    exit 0
  fi
  exit 1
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
  local f now n=0 used=0 cap since eta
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
    eta=$(hq_lease_end "$now" 2>/dev/null) || eta=""
    printf '리스 %s · 출처 %s · 소유 pid %s%s · 무게 %s · 장치 %s · 런 %s · 스테이지 %s · 입장 %s초 전%s · %s\n' \
      "${f##*/}" "$R_kind" "$R_pid" "${R_class:+ · 분류 $R_class}" "$R_weight" "${R_device:--}" "$R_run" "$R_stage" "$since" "${eta:+ · 예상 끝 $eta}" "$R_cmd"
    used=$((used + R_weight))
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || printf '리스 없음\n'
  n=0
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    printf '표 %s · 출처 %s%s · 무게 %s · 장치 %s · 런 %s · 스테이지 %s · 대기 %s초 · %s\n' \
      "${f##*/}" "$R_kind" "${R_class:+ · 분류 $R_class}" "$R_weight" "${R_device:--}" "$R_run" "$R_stage" "$((now - R_arrived))" "$R_cmd"
    n=$((n + 1))
  done
  [ "$n" -gt 0 ] || printf '표 없음\n'
  for f in "$HQ_DIR"/spot/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    case "$R_sent" in ''|*[!0-9]*) since=? ;; *) since=$((now - 10#$R_sent)) ;; esac
    printf '스팟 %s · 출처 %s · 소유 pid %s · 실행 %s · 사유 %s · 보낸 지 %s초 · %s\n' \
      "${f##*/}" "$R_kind" "$R_pid" "${R_id:--}" "${R_reason:--}" "$since" "$R_cmd"
  done
  # Judged without the lock: a ticket that moves meanwhile may be named once.
  HQ_TICKET=""
  hq_decide "$now"
  printf '사용 무게 %s/%s · load1 %s · 막힘 %s\n' "$used" "$cap" "$(hq_load1)" "${HQ_WHY:+$HQ_WHY_NAME }${HQ_WHY:-없음}"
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
    short) hq_cmd_short "$@" ;;
    *) hq_usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  hq_main "$@"
fi
