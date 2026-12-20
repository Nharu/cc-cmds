#!/usr/bin/env bash
# Verify the until-done closing marker `fire-now ... --final`:
#   (a) with --final first, second or third, one banner is raised with the
#       group "<slot>@<armed_at>.<fire_count + 1>", the workflow and summary are
#       the two other arguments, the flag is consumed, and a later fire calls
#       the notifier no more;
#   (b) through the PreToolUse hook (a seat ticket), the remote attention event
#       of the --final fire carries that same slot;
#   (c) two --final fires at once raise one banner and leave no lockdir;
#   (d) an until-done flag without fire_count gets --final → the flag is
#       cleared with no banner and no event, on a macOS host with the notifier
#       and on a simulated non-macOS host alike.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not installed — the hook and the attention tap both need it"
  exit 0
fi

root="$CC_CMDS_ATTENTION_ROOT"
seat_dir="$HOME/.local/state/cc-cmds/active-notify-seat"
sid="$CLAUDE_CODE_SESSION_ID"
slot="cc-cmds-active-notify-${sid}"
nsh=$(printf '%q' "$NOTIFY_SH")

armed_at() { grep -oE '"armed_at":[0-9]+' "$FLAG_FILE" | head -1 | cut -d: -f2; }
log_lines() { if [[ -f "$NOTIFIER_LOG" ]]; then wc -l < "$NOTIFIER_LOG" | tr -d ' '; else echo 0; fi; }
event_files() {
  { find "$root/events" -maxdepth 1 -type f -name '*.json' 2>/dev/null || true; } | sort
}
event_count() { event_files | grep -c . || true; }

# run_via_hook <args> — the hook's rewritten command for a main-session
# `fire-now <args>` call, run as the Bash tool would run it.
run_via_hook() {
  local cmd json out updated
  cmd="bash $nsh fire-now $1"
  json=$(jq -nc --arg c "$cmd" --arg sid "$sid" \
    '{tool_input:{command:$c}, session_id:$sid, agent_id:""}')
  out=$(printf '%s' "$json" | "$PRETOOL_HOOK_SH")
  updated=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.updatedInput.command // empty')
  [[ "$updated" == CC_CMDS_ACTIVE_NOTIFY_SEAT_TICKET=* ]] \
    || fail "the hook gave no seat prefix: $out"
  bash -c "$updated"
}

# (a) the marker in each position.
for pos in 1 2 3; do
  bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" until-done
  a=$(armed_at)
  bash "$NOTIFY_SH" fire-now "build" "결정 필요"
  before=$(log_lines)
  case "$pos" in
    1) bash "$NOTIFY_SH" fire-now --final "build" "끝남 — 성공" ;;
    2) bash "$NOTIFY_SH" fire-now "build" --final "끝남 — 성공" ;;
    3) bash "$NOTIFY_SH" fire-now "build" "끝남 — 성공" --final ;;
  esac
  [[ "$(log_lines)" == "$((before + 1))" ]] || fail "pos $pos: expected one banner"
  line=$(tail -n 1 "$NOTIFIER_LOG")
  [[ "$line" == *"-title cc-cmds build "* ]] || fail "pos $pos: title: $line"
  [[ "$line" == *"-message 끝남 — 성공 "* ]] || fail "pos $pos: message: $line"
  [[ "$line" == *"-group ${slot}@${a}.2 "* ]] || fail "pos $pos: group not ${slot}@${a}.2: $line"
  [[ "$line" == *"-sound default"* ]] || fail "pos $pos: no sound: $line"
  [[ "$line" != *"--final"* ]] || fail "pos $pos: the marker reached the banner: $line"
  [[ ! -f "$FLAG_FILE" ]] || fail "pos $pos: --final did not consume the flag"
  ls "$FLAG_DIR" | grep -q consuming && fail "pos $pos: consuming file left behind"
  before=$(log_lines)
  bash "$NOTIFY_SH" fire-now "build" "after"
  bash "$NOTIFY_SH" fire-now "build" "after" --final
  [[ "$(log_lines)" == "$before" ]] || fail "pos $pos: a fire after the close called the notifier"
done

# (b) the remote attention event of the --final fire.
bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" until-done
a=$(armed_at)
event_files > "$FIXTURE_TMPDIR/events-before"
run_via_hook "'build' '결정 필요'"
run_via_hook "'build' '끝남' --final"
event_files > "$FIXTURE_TMPDIR/events-after"
new=$(comm -13 "$FIXTURE_TMPDIR/events-before" "$FIXTURE_TMPDIR/events-after")
[[ "$(printf '%s\n' "$new" | grep -c .)" == "2" ]] || fail "(b) expected two events: $new"
slots=$(printf '%s\n' "$new" | while IFS= read -r f; do jq -r '.slot' "$f"; done | sort)
expect=$(printf '%s\n%s\n' "${slot}@${a}.1" "${slot}@${a}.2" | sort)
[[ "$slots" == "$expect" ]] || fail "(b) slots '$slots' != '$expect'"
last_group=$(tail -n 1 "$NOTIFIER_LOG"); last_group="${last_group##* -group }"; last_group="${last_group%% *}"
[[ "$last_group" == "${slot}@${a}.2" ]] || fail "(b) banner group $last_group"
[[ ! -f "$FLAG_FILE" ]] || fail "(b) the flag was not consumed"
if [[ -d "$seat_dir" ]] && [[ -n "$(ls -A "$seat_dir")" ]]; then
  fail "(b) a ticket was left"
fi

# (c) two --final fires at once.
bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" until-done
before=$(log_lines)
bash "$NOTIFY_SH" fire-now "build" "p1" --final &
bash "$NOTIFY_SH" fire-now "build" "p2" --final &
wait
[[ "$(log_lines)" == "$((before + 1))" ]] || fail "(c) two --final fires must raise one banner"
[[ ! -f "$FLAG_FILE" ]] || fail "(c) the flag was not consumed"
[[ ! -d "${FLAG_FILE}.lockdir" ]] || fail "(c) lockdir leak"

# (d) no fire_count → cleared on every host, no banner, no event.
for host in Darwin Linux; do
  export CC_CMDS_NOTIFY_HOST_OS="$host"
  mkdir -p "$FLAG_DIR"
  printf '{"schema":3,"armed_at":1000,"session_id":"%s","request_text":"r","context_hint":"c","mode":"until-done","arm_count":1,"last_fire_at":null}\n' \
    "$sid" > "$FLAG_FILE"
  before=$(log_lines)
  ev_before=$(event_count)
  err=$(run_via_hook "'build' '끝남' --final" 2>&1 1>/dev/null)
  [[ ! -f "$FLAG_FILE" ]] || fail "(d $host) the flag without fire_count was kept"
  [[ "$(log_lines)" == "$before" ]] || fail "(d $host) the notifier was called"
  [[ "$(event_count)" == "$ev_before" ]] || fail "(d $host) an event was left"
  [[ "$err" == *"corrupt flag (fire_count/last_fire_at"* ]] || fail "(d $host) stderr: $err"
  if [[ -d "$seat_dir" ]] && [[ -n "$(ls -A "$seat_dir")" ]]; then
    fail "(d $host) a ticket was left"
  fi
done

exit 0
