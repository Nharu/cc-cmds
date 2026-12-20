#!/usr/bin/env bash
# stage-foreground-wait-pretool.sh — refuse a long foreground Bash call of an
# implementation or lead-fix stage's lead.
#
# WHAT IT STOPS. The prompt cache lives 5 minutes. A lead that holds its turn
# on one foreground call longer than that writes its whole context to the cache
# again on the next request. A foreground call ends at its declared `timeout`
# (120 seconds when none is given) or is moved to the background, so holding
# the turn for 5 minutes takes a long declared `timeout`. This hook denies
# (`permissionDecision: "deny"`) a Bash call whose `run_in_background` is not
# true and whose `timeout` is above 180000 ms, and its reason says what to do
# instead: run the same command in the background and end the turn.
#
# WHY ONLY THE DECLARED TIME. The shape of the command is not read: a wait
# script of any name, a loop, a test or a build all need the same long
# `timeout` to hold the turn, and a list of command shapes would miss a new
# script name and stop short commands. A short command that declares a long
# `timeout` is refused once, and the reason tells it to drop the `timeout`.
#
# WHEN IT ACTS. Only where the launcher put `CC_PIPELINE_CACHE_KEEPALIVE=1`
# (an implementation or lead-fix stage), the same marker that turns on the
# cache keepalive hook: ending the turn to wait pays only while that hook keeps
# the cache alive, so the two are on and off together. A subagent's call
# (`agent_id` in the input) passes. A missing or non-numeric `timeout`, input
# that is not a JSON object, or a missing `jq` prints nothing. Every path
# exits 0.
set -uo pipefail

if [ "${CC_PIPELINE_CACHE_KEEPALIVE:-}" != "1" ]; then
  cat >/dev/null 2>&1
  exit 0
fi

# Same PATH prepend and seam as the sibling hooks, so `jq` is found whatever
# PATH the harness hands down and a test can shadow the binaries.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
if ! command -v jq >/dev/null 2>&1; then
  cat >/dev/null 2>&1
  exit 0
fi

LIMIT_MS=180000

input=$(cat 2>/dev/null)
JQ_PROG='
if type != "object" then empty else
  (.agent_id // "" | tostring),
  (.tool_input | if type == "object" then . else {} end
   | (if .run_in_background == true or .run_in_background == "true" then "bg" else "fg" end),
     (.timeout | if type == "number" and . >= 0 then (floor | tostring)
                 elif type == "string" then . else "" end))
end'
parsed=$(printf '%s' "$input" | jq -r "$JQ_PROG" 2>/dev/null) || exit 0
[ -n "$parsed" ] || exit 0
agent_id=$(printf '%s\n' "$parsed" | sed -n '1p')
mode=$(printf '%s\n' "$parsed" | sed -n '2p')
timeout_ms=$(printf '%s\n' "$parsed" | sed -n '3p')

[ -z "$agent_id" ] || exit 0
[ "$mode" = "fg" ] || exit 0
case "$timeout_ms" in ''|*[!0-9]*) exit 0 ;; esac
# Leading zeros are dropped so the comparison reads the value in base 10; a
# value too long to compare is above the limit.
timeout_ms=${timeout_ms#"${timeout_ms%%[!0]*}"}
[ -n "$timeout_ms" ] || exit 0
if [ "${#timeout_ms}" -le 15 ]; then
  [ "$timeout_ms" -gt "$LIMIT_MS" ] || exit 0
  secs=$((timeout_ms / 1000))
else
  secs="${timeout_ms%???}"
fi

reason="[cc-foreground-wait] This call may hold the turn for ${secs}s and let the 5-minute prompt cache expire. If it is a long test or build, or a wait, run the same command with run_in_background: true and a timeout long enough for it (at most 7200000; the default is 600000), finish any independent work, then end the turn: the completion notice wakes you. If you were waiting for a background task that is already running, run nothing and end the turn. If the command ends quickly, run it again without timeout. Do not split one wait into short calls."
jq -cn --arg r "$reason" \
  '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}' 2>/dev/null
exit 0
