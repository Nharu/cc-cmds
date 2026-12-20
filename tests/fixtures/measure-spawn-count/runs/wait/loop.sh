#!/usr/bin/env bash
# The waiting supervisor's account wait, entered the way `gate.sh
# supervise-stage` enters it once its wait token is taken, so the measuring
# tool can count the loop's turns without a router, a dispatch half or a token.
#
#   loop.sh <gate.sh> <manifest> <alias> <segment> <kind> <event>
#
# The gate is sourced, not run, and its entry is repeated in the order the
# gate's main function runs it: the manifest's logical absolute path, the one
# manifest read, the manifest check, the derived paths, the ledger scope, the
# grant check and the run directory. The supervisor's globals are then set the
# way the waiting branch sets them, the marker is written the way the dispatch
# half writes it, and `stage_wait_loop` runs with the supervisor's four
# callbacks.
#
# The only values fixed here are the holder (this process), the far release
# time the marker and every WAIT carry, and the router's answer: the router is
# replaced by a function that answers every question with the same group-less
# WAIT of a busy lease lock (`lease-lock-busy`, not `host-saturated`), so the
# loop keeps no FIFO entry and writes one `stage-wait` row per turn.
set -uo pipefail
[ "$#" -eq 6 ] || { printf 'usage: loop.sh <gate.sh> <manifest> <alias> <segment> <kind> <event>\n' >&2; exit 2; }
gate=$1 manifest=$2 alias=$3 seg=$4 kind=$5 event=$6

CC_GATE_SOURCE_ONLY=1
# shellcheck source=/dev/null
. "$gate"
unset CC_GATE_SOURCE_ONLY
# Sourcing the gate resets its globals, the manifest path among them.
MANIFEST=$manifest

# 2029-01-01T00:00:00Z: far enough that every turn sleeps the whole chunk, and
# early enough that a stage released then still ends inside the fixture run's
# deadline, so the loop never parks.
readonly WAIT_FAR_UNTIL=1861920000
route_resolve() {
  printf '{"verdict":"WAIT","group":"-","account":"-","until_epoch":%s,"reason":"lease-lock-busy"}\n' "$WAIT_FAR_UNTIL"
}

if [ -d "$(dirname "$MANIFEST")" ]; then
  MANIFEST="$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")"
fi
manifest_snapshot_take
check_manifest
derive_paths_from_manifest
ledger_scope_resolve
gate_check_grant || exit $?
rundir_init

GATE_ROUTE_ENV=$(route_resolve '{}')
attempt=$( { cat "$RUN_DIR/$seg.attempt" 2>/dev/null || true; } | tr -d '[:space:]')
[ -n "$attempt" ] || { printf 'loop.sh: no attempt pin for %s\n' "$seg" >&2; exit 2; }
GATE_ROUTE_LINEAGE="$GATE_ROUTE_LINEAGE_HEAD$seg#$attempt"
grp=$(jq -r '.group // "-"' <<<"$GATE_ROUTE_ENV")
upto=$(jq -r '.until_epoch | floor | tostring' <<<"$GATE_ROUTE_ENV")
rowseg=$(gate_stage_row_segment "$seg" "$kind")
wm="$RUN_DIR/$seg.waiting"
wait_marker_write "$wm" "보유자=$$" "지문=$(cc_proc_fingerprint "$$")" "기록자=게이트" \
  "계보=$GATE_ROUTE_LINEAGE" "그룹=$grp" "까지=$upto" "갱신=$(now_epoch)" "종류=$kind" \
  "논스=-" "시도=$attempt" "재파견=$(gate_redispatch_line "$alias" "$rowseg")" \
  "$(wait_seen_kv "$GATE_ROUTE_ENV")" || exit 2

GATE_SUP_ALIAS=$alias GATE_SUP_KEY=$seg GATE_SUP_LINEAGE=$GATE_ROUTE_LINEAGE GATE_SUP_BIND="" GATE_SUP_MARKER=$wm
GATE_SUP_KIND=$kind
GATE_SUP_ROWSEG=$(gate_stage_row_segment "$seg" "$kind")
GATE_SUP_CARRY=$(gate_halt_card_line "$seg#$attempt")
stage_wait_loop "$seg" "$kind" "$wm" "$event" "" \
  gate_sup_wait_heartbeat gate_sup_wait_deadline gate_sup_wait_stop gate_sup_wait_ended
