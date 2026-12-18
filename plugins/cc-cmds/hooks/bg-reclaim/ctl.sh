#!/usr/bin/env bash
#
# bg-reclaim/ctl.sh — the control command of the background task reclaim hook.
#
#   ctl.sh list [<claude pid>]   the tracked processes (of one claude, or all):
#                                pid, CPU, limit, elapsed, state, command head
#   ctl.sh extend <pid> <min>    set the CPU limit of a tracked process to a new
#                                total of <min> minutes (at most 1440), which
#                                must be above the CPU it has used
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN IN ../README.md, section
# "The background task reclaim hook".
#
# `extend` writes `limits/<pid>` (`<pid> <limit s> <lstart>`) through a dot
# file and `mv -f`; the watcher reads it on its next cycle and ignores it once
# the start time no longer matches. A pid that is not tracked, minutes that are
# not a positive integer, a limit at or below the CPU the process has already
# used (the watcher would keep its deadline), and a state directory that
# `bgr_dir_trusted` rejects are refused with exit 1 and a reason on stderr; a
# usage error exits 2.
set -uo pipefail

# shellcheck source=./lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh" || exit 2

usage() {
  echo "usage: ctl.sh list [<claude pid>] | ctl.sh extend <pid> <total minutes>" >&2
  exit 2
}

if [ -d "$BGR_DIR" ] && ! bgr_dir_trusted; then
  echo "ctl.sh: $BGR_DIR is not a directory of this user with mode 0700; not using it" >&2
  exit 1
fi

case "${1:-}" in
  list)
    [ "$#" -le 2 ] || usage
    c=${2:-}
    case "$c" in *[!0-9]*) usage ;; esac
    out=$(bgr_list "$c" 120)
    if [ -z "$out" ]; then
      echo "no tracked background processes"
    else
      printf '%s\n' "$out"
    fi
    exit 0
    ;;
  extend)
    [ "$#" -eq 3 ] || usage
    pid=$2
    min=$3
    case "$pid" in ''|*[!0-9]*) usage ;; esac
    case "$min" in
      ''|*[!0-9]*) echo "ctl.sh: minutes must be a positive integer: $min" >&2; exit 1 ;;
    esac
    min=$((10#$min))
    if [ "$min" -le 0 ]; then
      echo "ctl.sh: minutes must be a positive integer: $3" >&2
      exit 1
    fi
    [ "$min" -le 1440 ] || min=1440
    rec="$BGR_DIR/procs/$pid"
    st=$(cut -f2 "$rec" 2>/dev/null)
    if [ -z "$st" ] || ! bgr_alive_as "$pid" "$st"; then
      echo "ctl.sh: pid $pid is not a tracked background process" >&2
      exit 1
    fi
    cpu=$(bgr_cpu_sec "$pid")
    case "$cpu" in ''|*[!0-9]*) cpu=0 ;; esac
    if [ $((min * 60)) -le "$cpu" ]; then
      if [ "$cpu" -ge $((1440 * 60)) ]; then
        echo "ctl.sh: pid $pid has already used $(bgr_fmt_dur "$cpu") of CPU, at or over the largest limit (1440 minutes); it cannot be kept running" >&2
      else
        echo "ctl.sh: pid $pid has already used $(bgr_fmt_dur "$cpu") of CPU; <total minutes> is the new total limit, not an addition, so give more than $((cpu / 60))" >&2
      fi
      exit 1
    fi
    bgr_write "$BGR_DIR/limits/$pid" "${pid}	$((min * 60))	${st}" || {
      echo "ctl.sh: cannot write the limit for pid $pid under $BGR_DIR" >&2
      exit 1
    }
    echo "pid $pid: CPU limit set to a total of $min min; it has used $(bgr_fmt_dur "$cpu") (the watcher applies it within ${BGR_POLL_SEC} s; if the process has used it all by then, it is warned again and gets a new grace period)"
    exit 0
    ;;
  *) usage ;;
esac
