#!/usr/bin/env bash
# loop.sh <sleep|read> <n> — a loop that runs `cat` <n> times a turn and then
# pauses one second, with `sleep 1` or with `read -t 1` on a FIFO whose name is
# already removed. It writes `turn-<k>` in the working directory before the
# k-th pause, with builtins only, so a reader sees at which turn it was stopped.
set -uo pipefail
mode=$1 n=$2 k=0
if [ "$mode" = read ]; then
  mkfifo tick || exit 1
  exec 7<> tick
  rm -f tick
fi
while :; do
  k=$((k + 1)) i=0
  while [ "$i" -lt "$n" ]; do
    cat /dev/null
    i=$((i + 1))
  done
  : > "turn-$k"
  if [ "$mode" = read ]; then
    read -r -t 1 -u 7 _ || :
  else
    sleep 1
  fi
done
