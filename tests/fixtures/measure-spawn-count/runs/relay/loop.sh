#!/usr/bin/env bash
# The relay's wait between two shifts, entered the way `gate_relay_route` enters
# it once a shift handed off `대기`, so the measuring tool can count the poll's
# turns without a seat call, a shift launch or a handoff row.
#
#   loop.sh <gate.sh> <manifest>
#
# The gate is sourced, not run, and its entry is repeated in the order the
# gate's main function runs it: the manifest's logical absolute path, the one
# manifest read, the manifest check, the derived paths, the ledger scope, the
# grant check and the run directory. The seat call's start is then set the way
# `gate_relay_route` sets it, and `gate_relay_wait` runs. A live stage in the
# run directory holds the wait set open, so every turn ends in the poll's
# sleep; with no observer the sleep is GATE_WAIT_POLL_SECONDS.
set -uo pipefail
[ "$#" -eq 2 ] || { printf 'usage: loop.sh <gate.sh> <manifest>\n' >&2; exit 2; }
gate=$1 manifest=$2

CC_GATE_SOURCE_ONLY=1
# shellcheck source=/dev/null
. "$gate"
unset CC_GATE_SOURCE_ONLY
# Sourcing the gate resets its globals, the manifest path among them.
MANIFEST=$manifest

if [ -d "$(dirname "$MANIFEST")" ]; then
  MANIFEST="$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")"
fi
manifest_snapshot_take
check_manifest
derive_paths_from_manifest
ledger_scope_resolve
gate_check_grant || exit $?
rundir_init

GATE_RELAY_SEAT_START=$(date -u +%s)
gate_relay_wait
