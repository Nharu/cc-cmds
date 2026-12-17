#!/usr/bin/env bash
#
# bg-reclaim/ctl.sh — the control command of the background task reclaim hook.
#
#   ctl.sh list [<claude pid>]   the tracked processes (of one claude, or all):
#                                pid, CPU, limit, elapsed, state, command head
#   ctl.sh extend <pid> <min>    raise the CPU limit of a tracked process to
#                                <min> minutes (at most 1440)
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN IN ../README.md, section
# "The background task reclaim hook".
#
# `extend` writes `limits/<pid>` (`<pid> <limit s> <lstart>`) through a dot
# file and `mv -f`; the watcher reads it on its next cycle and ignores it once
# the start time no longer matches. A pid that is not tracked, or minutes that
# are not a positive integer, is refused with exit 1 and a reason on stderr;
# a usage error exits 2.
set -uo pipefail

# shellcheck source=./lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh" || exit 2

usage() {
  echo "usage: ctl.sh list [<claude pid>] | ctl.sh extend <pid> <minutes>" >&2
  exit 2
}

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
    bgr_write "$BGR_DIR/limits/$pid" "${pid}	$((min * 60))	${st}" || {
      echo "ctl.sh: cannot write the limit for pid $pid under $BGR_DIR" >&2
      exit 1
    }
    echo "pid $pid: CPU limit raised to $min min (the watcher applies it within ${BGR_POLL_SEC} s)"
    exit 0
    ;;
  *) usage ;;
esac
