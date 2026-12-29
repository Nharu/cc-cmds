#!/usr/bin/env bash
# wait.sh <slot|load|minute> <hostq.sh> — one `hostq.sh run` that never gets in.
#
# A lease of a process that lives longer than the measurement holds the queue:
#   slot     the lease has weight 99, so no turn has room for the ticket
#   load     the lease leaves room, and the load line lies below any load a host
#            has, so every turn reads the load and is refused by it
#   minute   `slot` with a clock that runs a thousand times too fast, so every
#            turn is one that prints the progress line
# The CPU count is read as the engine reads it. The clock of `minute` is a file
# the engine reads in place of `date`, so that turn's count holds no `date`.
set -u
mode=$1 engine=$2
conf="$HOME/.config/cc-cmds"
mkdir -p "$conf" "$CC_HOSTQ_DIR/leases"
factor=1000000 weight=99
[ "$mode" != load ] || { factor=0.000001; weight=3; }
printf 'HOSTQ_CAPACITY=8\nHOSTQ_MIN_SHARE=4\nHOSTQ_LOAD_FACTOR=%s\n' "$factor" > "$conf/host-queue.conf"

/bin/sleep 900 &
holder=$!
fp=$(LC_ALL=C ps -o lstart= -p "$holder")
# shellcheck disable=SC2086
set -- $fp
printf 'pid=%s\nfp=%s\nweight=%s\ndevice=-\nkind=무인\nkey=held\ncmd=held\narrived=1\nadmitted=1\nrole=-\ntop=-\n' \
  "$holder" "$*" "$weight" > "$CC_HOSTQ_DIR/leases/b-0000000001-0000000001-000001"

if [ "$mode" = minute ]; then
  export HOSTQ_TEST_NOW="$HOME/now"
  printf '2000000000\n' > "$HOSTQ_TEST_NOW"
  perl -MTime::HiRes=time,sleep -e '
    my $f = shift; my $t0 = time;
    while (1) {
      open my $o, ">", "$f.new" or die; printf $o "%d\n", 2000000000 + (time - $t0) * 1000; close $o;
      rename "$f.new", $f or die; sleep 0.02;
    }' "$HOSTQ_TEST_NOW" &
fi
exec "$BASH" "$engine" run --kind 무인 --weight 3 -- true
