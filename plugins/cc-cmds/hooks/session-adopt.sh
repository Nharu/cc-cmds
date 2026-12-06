#!/usr/bin/env bash
#
# session-adopt.sh — joins a derived session to its parent's runs at the first
# `UserPromptSubmit` or `Stop` of the session.
#
# WHAT IT IS FOR. A session forked or copied from a run's router session gets a
# new session id, and that id reaches a run's lineage and the forward index only
# when it enters the gate. Until then a run's approval questions cannot be
# answered from it and its turns are not linked to the run. This hook reads the
# session id and transcript path from its input and hands them to
# `cc_session_adopt` (`orchestrator/session-adopt.sh`), which decides from the
# transcript whether the session is derived and whose lineage it joins.
#
# WHY `set -uo pipefail` AND NOT `-e`: an exit 2 from a `Stop` hook stops the
# turn from ending, so no branch here may end non-zero. It always exits 0 and
# writes nothing to stdout — a `UserPromptSubmit` hook's stdout is added to the
# prompt.
#
# The switch is `CC_CMDS_SESSION_ADOPT`, read inside `cc_session_adopt`.
set -uo pipefail

# Same prepend and same seam as the session banner seats; see the header of
# `session-ask-notify.sh`.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

plugin_root="${CLAUDE_PLUGIN_ROOT:-}"
if [ -z "$plugin_root" ]; then
  plugin_root=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd) || exit 0
fi
emitter="$plugin_root/orchestrator/notify-run.sh"
adopt_lib="$plugin_root/orchestrator/session-adopt.sh"
[ -f "$emitter" ] || exit 0
[ -f "$adopt_lib" ] || exit 0
# The emitter defines the seat guard `cc_session_adopt` requires.
# shellcheck source=/dev/null
. "$emitter" >/dev/null 2>&1 || exit 0
# shellcheck source=/dev/null
. "$adopt_lib" >/dev/null 2>&1 || exit 0

sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null) || sid=
tpath=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null) || tpath=
[ -n "$sid" ] || exit 0
[ -n "$tpath" ] || exit 0

cc_session_adopt "$sid" "$tpath" >/dev/null 2>&1 || true
exit 0
