#!/usr/bin/env bash
#
# bg-reclaim-hook.sh — the hook entry of the background task reclaim device:
# keeps an interactive session aware of the processes its Bash tool started,
# warns it when one passes its CPU limit, and wakes it when it is idle.
#
#   bg-reclaim-hook.sh prompt     UserPromptSubmit: the session's tracked
#                                 processes and its undelivered warning and
#                                 reclaim events, as additionalContext
#   bg-reclaim-hook.sh batch      PostToolBatch: its undelivered warnings, on
#                                 the main thread only (no `agent_id` input)
#   bg-reclaim-hook.sh stop-wait  Stop (asyncRewake): waits while the session
#                                 has tracked processes and exits 2 with a
#                                 warning on stderr when one arrives
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN NEXT DOOR, in README.md,
# section "The background task reclaim hook". The watcher, the control command
# and the shared functions are under bg-reclaim/.
#
# EVERY SUBCOMMAND FIRST steps aside in an unattended stage (`CC_PIPELINE_RUN_ID`
# not empty), finds the claude it runs under (CC_BG_RECLAIM_CLAUDE_PID, else
# $PPID and up to seven ancestors whose executable name is `claude`), registers
# it, and starts the watcher when none is alive. Not finding a claude ends it.
#
# WHY `set -uo pipefail` AND NOT `-e`: every path but the warning delivery of
# `stop-wait` exits 0 with nothing on stderr, because an exit 2 from
# UserPromptSubmit or PostToolBatch blocks the session.
set -uo pipefail

BGR_SUB=${1:-}

if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
  cat >/dev/null 2>&1
  exit 0
fi
input=$(cat 2>/dev/null)

if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi

BGR_HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 0
# shellcheck source=./bg-reclaim/lib.sh
. "$BGR_HOOK_DIR/bg-reclaim/lib.sh" 2>/dev/null || exit 0
bgr_init || exit 0

claude=$(bgr_claude_pid)
[ -n "$claude" ] || exit 0
bgr_register_claude "$claude" || exit 0
bgr_ensure_watch

# emit <event name> <text> — one hookSpecificOutput object on stdout, the text
# cut to 9,500 characters so it stays under the 10,000-character cap.
emit() {
  local t=$2
  [ -n "$t" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  [ "${#t}" -le 9500 ] || t="${t:0:9500}..."
  jq -cn --arg e "$1" --arg c "$t" \
    '{hookSpecificOutput: {hookEventName: $e, additionalContext: $c}}' 2>/dev/null
}

case "$BGR_SUB" in
  prompt)
    bgr_write "$BGR_DIR/turn/$claude" "$(date +%s)" || true
    command -v jq >/dev/null 2>&1 || exit 0
    list=$(bgr_list "$claude" 120 | awk 'NR <= 20')
    events=$(bgr_claim "$claude" "warn reclaim")
    text=""
    if [ -n "$list" ]; then
      text="[cc-bg-reclaim] Background processes this session's Bash tool started and that are still running (each process has a CPU-time limit; over it, a warning, then termination after the grace period):
$list
Stop one that is no longer needed with kill <pid>; give one a new total limit, above the CPU it has used, with: bash $BGR_LIB_DIR/ctl.sh extend <pid> <total minutes>"
    fi
    if [ -n "$events" ]; then
      text="${text:+$text

}$events"
    fi
    emit UserPromptSubmit "$text"
    ;;
  batch)
    command -v jq >/dev/null 2>&1 || exit 0
    # A subagent's tool batch runs this hook too, under the same claude; a
    # warning it claimed would reach only the subagent, so it claims nothing.
    agent_id=$(printf '%s' "$input" | jq -r \
      'if type == "object" then (.agent_id // "" | tostring) else "" end' 2>/dev/null) || exit 0
    [ -z "$agent_id" ] || exit 0
    emit PostToolBatch "$(bgr_claim "$claude" warn)"
    ;;
  stop-wait)
    bgr_has_work "$claude" || exit 0
    started=$(date +%s)
    token="$$-$started-${RANDOM}"
    bgr_write "$BGR_DIR/waiter/$claude" "$token" || exit 0
    claude_st=$(cut -f2 "$BGR_DIR/claudes/$claude" 2>/dev/null)
    while :; do
      warn=$(bgr_claim "$claude" warn)
      if [ -n "$warn" ]; then
        printf '%s\n' "$warn" >&2
        exit 2
      fi
      [ "$(cat "$BGR_DIR/waiter/$claude" 2>/dev/null)" = "$token" ] || exit 0
      turn=$(cat "$BGR_DIR/turn/$claude" 2>/dev/null)
      case "$turn" in ''|*[!0-9]*) turn=0 ;; esac
      [ "$turn" -le "$started" ] || exit 0
      bgr_alive_as "$claude" "$claude_st" || exit 0
      bgr_has_work "$claude" || exit 0
      [ $(( $(date +%s) - started )) -lt "$BGR_WAITER_MAX_SEC" ] || exit 0
      sleep "$BGR_POLL_SEC"
    done
    ;;
esac
exit 0
