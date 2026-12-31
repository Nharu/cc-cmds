#!/usr/bin/env bash
#
# stage-cache-keepalive.sh — keep an implementation lead's prompt cache alive
# while it waits for background work.
#
# WHAT IT IS FOR. The prompt cache lives 5 minutes. A lead that ends its turn
# and waits longer than that for a background task writes its whole context to
# the cache again on the next request. This `Stop` hook, registered with
# `asyncRewake`, waits beside the idle lead and ends with exit 2 after 240
# seconds: the CLI then opens one short turn, whose request reads the context
# from the cache and starts its lifetime again.
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN NEXT DOOR, in README.md.
#
# WHEN IT ACTS. Only where the launcher put `CC_PIPELINE_CACHE_KEEPALIVE=1`
# (an implementation or lead-fix stage), for the lead's own `Stop`, with at
# least one background task running, before the stage has ended and below the
# cap on wakes in a row. Anything else prints nothing and exits 0.
#
# WHILE IT WAITS IT READS THE STAGE LOG, because the CLI holds a completion
# notice back until this hook has ended. A completion of a task this hook saw
# running ends it at once; a completion of any other task is passed over, since
# no lead turn opens for it and ending here would stop the wakes with no new
# `Stop` to start them again. A lifecycle line that names no task belongs to a
# scheduled wake-up: its `started` opens a lead turn, whose own `Stop` starts
# the next wait, so it ends this one; its `completed` only closes that turn
# while the task still runs, so it is passed over.
#
# THE LOG IS SPLIT AT THE END OF ITS LAST COMPLETE LINE when the hook starts.
# Before that offset it looks once, at the last start or completion notice of
# each watched task. A completion notice there means the task ended before the
# hook started, and ends the wait at once; a start line there means the task
# runs, as an agent resumed after its completion notice does under the same id.
# After the offset it reads every complete line as above, so a completion line
# that was being written when the hook started is read once it is whole. The
# wake still names the case of a notice that reaches the lead between the last
# look and the wake: its words tell the lead to handle a result it holds first.
#
# A LOOK AT A LOG THAT HAS NOT CHANGED STARTS NO PROCESS. Many leads can wait on
# one host for hours, so between two looks only the shell itself works: it reads
# `waiter`, compares the log's time with that of a marker file it writes before
# each read of the log, and pauses with a timed `read` on a pipe of its own.
#
# THE COUNT OF WAKES IN A ROW STARTS AGAIN in a turn this hook did not open,
# and in a woken turn that started or resumed a task which still runs: that is
# a new wait. Each wake leaves the end of the log's complete lines in `mark`,
# and the next hook that reaches the state directory reads it once and removes
# it, so only start lines written after the wake count. A task that started and
# ended in that turn does not count, since the lead still waits for an older
# one and the cap has to hold for it.
#
# WHY `set -uo pipefail` AND NOT `-e`: exit 2 is the wake, so no failing
# command may pick the exit status. A record that cannot be written changes
# nothing. No ledger row, no notifier, no gate call.
set -uo pipefail

if [ "${CC_PIPELINE_CACHE_KEEPALIVE:-}" != "1" ] || [ -z "${CC_PIPELINE_STAGE_ID:-}" ] \
   || [ -z "${CC_PIPELINE_RUN_DIR:-}" ]; then
  cat >/dev/null 2>&1
  exit 0
fi
SECONDS=0

# Same PATH prepend and seam as the sibling hooks, so `jq` is found whatever
# PATH the harness hands down and a test can shadow the binaries.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
if ! command -v jq >/dev/null 2>&1; then
  cat >/dev/null 2>&1
  exit 0
fi

stage_log="$CC_PIPELINE_RUN_DIR/log/$CC_PIPELINE_STAGE_ID.json"
record="$CC_PIPELINE_RUN_DIR/log/$CC_PIPELINE_STAGE_ID.keepalive.tsv"

log_size() {
  local n
  n=$(wc -c 2>/dev/null < "$stage_log" | tr -d ' ')
  printf '%s' "${n:-0}"
}

complete_end() {
  # complete_end — the byte count of the log's complete lines, so a line still
  # being written lies after the offset and is read once it is whole. Lines
  # only grow at the end, so the first <n> lines counted here stay whole.
  local lines n
  lines=$(wc -l 2>/dev/null < "$stage_log" | tr -d ' ')
  case "$lines" in ''|*[!0-9]*|0) printf '0'; return ;; esac
  n=$(head -n "$lines" "$stage_log" 2>/dev/null | wc -c | tr -d ' ')
  printf '%s' "${n:-0}"
}

input=$(cat 2>/dev/null)
# The offset is taken before anything else is decided, so that a completion
# written meanwhile is still read as a new line.
offset=$(complete_end)

positive_or() {
  # positive_or <value> <default> — the value when it is a positive integer.
  case "$1" in
    ''|0*|*[!0-9]*) printf '%s' "$2" ;;
    *)              printf '%s' "$1" ;;
  esac
}
period=$(positive_or "${CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS:-}" 240)
poll=$(positive_or "${CC_CMDS_CACHE_KEEPALIVE_POLL_SECS:-}" 2)
max_wakes=$(positive_or "${CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES:-}" 30)

# One parse gives every field on a line of its own; input that is not a JSON
# object prints nothing and ends here. The last field says whether the lead's
# message is a terminal one: the stage has ended, and a wake would put an
# answer about waiting in the place of its result.
JQ_PROG='
if type != "object" then empty else
  (.hook_event_name // "" | tostring),
  (.agent_id // "" | tostring),
  (.session_id // "" | tostring),
  (if .stop_hook_active == false then "first" else "again" end),
  ((.background_tasks | if type == "array" then . else [] end)
   | map(select(type == "object" and .status == "running" and .id != null) | .id | tostring)
   | tojson),
  ((.last_assistant_message | if type == "string" then . else "" end)
   | split("\n")
   | any(startswith("**시험 범위**") or startswith("**plan_sha256**"))
   | if . then "ended" else "open" end)
end'

parsed=$(printf '%s' "$input" | jq -r "$JQ_PROG" 2>/dev/null) || exit 0
event=$(printf '%s\n' "$parsed" | sed -n '1p')
agent_id=$(printf '%s\n' "$parsed" | sed -n '2p')
sid=$(printf '%s\n' "$parsed" | sed -n '3p')
turn=$(printf '%s\n' "$parsed" | sed -n '4p')
tasks=$(printf '%s\n' "$parsed" | sed -n '5p')
message=$(printf '%s\n' "$parsed" | sed -n '6p')

[ "$event" = "Stop" ] || exit 0
[ -z "$agent_id" ] || exit 0
[ -n "$sid" ] || exit 0
case "$tasks" in ''|'[]') exit 0 ;; esac
[ "$message" = "open" ] || exit 0
[ ! -e "$CC_PIPELINE_RUN_DIR/halt/$CC_PIPELINE_STAGE_ID.md" ] || exit 0

# The sanitizer is the one session-status-snapshot.sh uses (`an_safe_sid` in
# skills/active-notify/scripts/notify.sh is the original).
safe_sid="${sid//[^A-Za-z0-9_.-]/_}"
case "$safe_sid" in .|..) exit 0 ;; esac
state_dir="${TMPDIR:-/tmp}"
state_dir="${state_dir%/}/cc-cmds-cache-keepalive/$safe_sid"
(umask 077; mkdir -p "$state_dir") >/dev/null 2>&1 || exit 0

put() {
  # put <name> <value> — replace one state file of this session.
  local tmp="$state_dir/.$1.$$.tmp"
  if (umask 077; printf '%s\n' "$2" > "$tmp") 2>/dev/null && mv -f "$tmp" "$state_dir/$1" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" >/dev/null 2>&1
  return 1
}

note() {
  # note <what ended the wait> — one line in the stage's keepalive record.
  { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$wakes" >> "$record"; } 2>/dev/null
  return 0
}

STARTED_PROG='
fromjson?
| select(type == "object" and .subtype == "task_started" and .task_id != null)
| select((.task_id | tostring) as $s | $ids | index([$s]))
| "started"'

started_since() {
  # started_since <mark> — true when the log between the mark and the offset
  # holds the start line of a task running now. A mark that is not a number or
  # lies past the offset says nothing.
  local mark="$1"
  case "$mark" in ''|*[!0-9]*) return 1 ;; esac
  mark=$((10#$mark))
  [ "$mark" -lt "$offset" ] || return 1
  [ -n "$(tail -c "+$((mark + 1))" "$stage_log" 2>/dev/null | head -c "$((offset - mark))" \
          | LC_ALL=C grep -a 'task_started' \
          | jq -R -r --argjson ids "$tasks" "$STARTED_PROG" 2>/dev/null)" ]
}

# The mark of the last wake is used once, whatever kind of turn this is.
mark=$(cat "$state_dir/mark" 2>/dev/null)
rm -f "$state_dir/mark" >/dev/null 2>&1

# Wakes in a row: a turn this hook did not open starts the count again, and so
# does a woken turn that started a task which still runs.
wakes=0
if [ "$turn" = "again" ] && ! started_since "$mark"; then
  wakes=$(cat "$state_dir/wakes" 2>/dev/null)
  case "$wakes" in ''|*[!0-9]*) wakes=0 ;; esac
  wakes=$((10#$wakes))
fi
put wakes "$wakes" || exit 0
if [ "$wakes" -ge "$max_wakes" ]; then
  note '상한'
  exit 0
fi

token="$$-$(date +%s)-${RANDOM}"
put waiter "$token" || exit 0

chunk="$state_dir/.chunk.$$.tmp"
marker="$state_dir/.look.$$.tmp"
pipe="$state_dir/.pipe.$$.tmp"
trap 'rm -f "$chunk" "$marker" "$pipe" >/dev/null 2>&1' EXIT

# Nobody writes to this pipe, so a timed `read` on it is a pause that starts no
# process. Its name goes at once; where it cannot be made, `sleep` pauses.
piped=0
if mkfifo -m 600 "$pipe" 2>/dev/null && { exec 9<>"$pipe"; } 2>/dev/null; then piped=1; fi
rm -f "$pipe" >/dev/null 2>&1

DONE_PROG='
fromjson?
| select(type == "object")
| select(.subtype == "task_notification" or .subtype == "command_lifecycle" or .type == "command_lifecycle")
| (.task_id // null) as $t
| if $t == null then select(.subtype != "task_notification" and .state == "started")
  else select(($t | tostring) as $s | $ids | index([$s])) end
| "done"'

EARLIER_PROG='
reduce (inputs | fromjson?
        | select(type == "object" and .task_id != null)
        | select(.subtype == "task_notification" or .subtype == "task_started")
        | select((.task_id | tostring) as $s | $ids | index([$s]))) as $line
  ({}; .[$line.task_id | tostring] = $line.subtype)
| select(any(.[]; . == "task_notification"))
| "done"'

ended_before() {
  # ended_before — true when, in the log before the offset, the last start or
  # completion notice of a watched task is a completion notice: the task ended
  # before this hook started, and no later line will say so again. A start line
  # after the notice is a resumed task, which runs. Lifecycle lines are read
  # after the offset alone.
  [ "$offset" -gt 0 ] || return 1
  [ -n "$(head -c "$offset" "$stage_log" 2>/dev/null | LC_ALL=C grep -a -E 'task_notification|task_started' \
          | jq -n -R -r --argjson ids "$tasks" "$EARLIER_PROG" 2>/dev/null)" ]
}

completed() {
  # completed — true when a complete line added to the log since the last look
  # says a watched task has ended or a scheduled wake-up has opened a lead turn.
  # A line still being written waits for the next look.
  local size lines bytes
  size=$(log_size)
  [ "$size" -gt "$offset" ] || return 1
  tail -c "+$((offset + 1))" "$stage_log" 2>/dev/null > "$chunk" || return 1
  lines=$(wc -l < "$chunk" | tr -d ' ')
  [ "${lines:-0}" -gt 0 ] || return 1
  bytes=$(head -n "$lines" "$chunk" | wc -c | tr -d ' ')
  offset=$((offset + bytes))
  [ -n "$(head -n "$lines" "$chunk" | LC_ALL=C grep -a -E 'task_notification|command_lifecycle' \
          | jq -R -r --argjson ids "$tasks" "$DONE_PROG" 2>/dev/null)" ]
}

written() {
  # written — true when the log may have changed since the last look, judged by
  # its time and the marker's. The marker is written before the log is read, so
  # a line added after the read is seen the next time. Two equal times say the
  # log may have changed: on a coarse clock the line can have come after.
  if [ -e "$marker" ] && [ "$stage_log" -ot "$marker" ]; then return 1; fi
  { printf '\n' > "$marker"; } 2>/dev/null
  return 0
}

if ended_before; then
  note '완료'
  exit 0
fi

while :; do
  waiter=""
  { IFS= read -r waiter < "$state_dir/waiter"; } 2>/dev/null
  if [ "$waiter" != "$token" ]; then
    note '교체'
    exit 0
  fi
  if written && completed; then
    note '완료'
    exit 0
  fi
  if [ "$SECONDS" -ge "$period" ]; then
    wakes=$((wakes + 1))
    put wakes "$wakes" || exit 0
    note '깨움'
    # Without a mark the next turn goes on with the count, so a failed write
    # does not hold the wake back.
    put mark "$(complete_end)"
    printf '%s\n' '[cc-cache-keepalive] If a completion notice or a result of a background task has reached you and is not handled yet, handle it now and go on with the work. Otherwise a background task is still running: call no tool, answer with one word and end the turn.' >&2
    exit 2
  fi
  if [ "$piped" = 1 ]; then read -r -t "$poll" -u 9 _; else sleep "$poll"; fi
done
