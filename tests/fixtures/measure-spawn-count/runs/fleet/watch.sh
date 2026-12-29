#!/usr/bin/env bash
# watch.sh <fleet.sh> — the fleet's observer child beside a job that lives
# longer than the measurement, with nothing to read: the turns of one second
# between two checks.
set -u
/bin/sleep 900 &
job=$!
fp=$(LC_ALL=C ps -o lstart= -p "$job")
# shellcheck disable=SC2086
set -- "$1" $fp
engine=$1
shift
exec "$BASH" "$engine" master-watch - "$job" "$*"
