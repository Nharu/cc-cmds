#!/usr/bin/env bash
# Verify: an until-done fire that cannot raise a banner — macOS without
# terminal-notifier, or a non-macOS host simulated with CC_CMDS_NOTIFY_HOST_OS:
#   (a) without --final the flag is left byte for byte as it was, and the one
#       remote event's slot is the one a repeat flag of the same bytes gets,
#       "<slot>@<armed_at>.<fire_count + 1>" (the attention-fire-no-notifier
#       repeat assertion);
#   (b) with --final the flag is consumed all the same, and the one remote
#       event carries the slot "<slot>@<armed_at>.<fire_count + 1>";
#   (c) a later fire does nothing.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not installed — the hook and the attention tap both need it"
  exit 0
fi
if command -v terminal-notifier >/dev/null 2>&1; then
  fail "terminal-notifier is reachable on this fixture's PATH: $(command -v terminal-notifier)"
fi

root="$CC_CMDS_ATTENTION_ROOT"
seat_dir="$HOME/.local/state/cc-cmds/active-notify-seat"
sid="$CLAUDE_CODE_SESSION_ID"
slot="cc-cmds-active-notify-${sid}"
nsh=$(printf '%q' "$NOTIFY_SH")

event_files() {
  { find "$root/events" -maxdepth 1 -type f -name '*.json' 2>/dev/null || true; } | sort
}

# fire_ticketed <args> — the hook's rewritten `fire-now <args>`, run with no
# hint file; prints the slot of the one event it left.
fire_ticketed() {
  local cmd json out updated ev
  cmd="bash $nsh fire-now $1"
  json=$(jq -nc --arg c "$cmd" --arg sid "$sid" \
    '{tool_input:{command:$c}, session_id:$sid, agent_id:""}')
  out=$(printf '%s' "$json" | "$PRETOOL_HOOK_SH")
  updated=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.updatedInput.command // empty')
  [[ "$updated" == CC_CMDS_ACTIVE_NOTIFY_SEAT_TICKET=* ]] \
    || fail "the hook gave no seat prefix: $out"
  rm -f "$NOTIFIER_HINT"
  event_files > "$FIXTURE_TMPDIR/events-before"
  bash -c "$updated" 2>/dev/null
  event_files > "$FIXTURE_TMPDIR/events-after"
  ev=$(comm -13 "$FIXTURE_TMPDIR/events-before" "$FIXTURE_TMPDIR/events-after")
  [[ "$(printf '%s\n' "$ev" | grep -c .)" == "1" ]] || fail "expected one event, got: $ev"
  if [[ -d "$seat_dir" ]] && [[ -n "$(ls -A "$seat_dir")" ]]; then
    fail "a ticket was left"
  fi
  jq -r '.slot' "$ev"
}

# write_flag <mode> — a flag of fixed bytes, fire_count 2, armed_at 1000.
write_flag() {
  mkdir -p "$FLAG_DIR"
  printf '{"schema":3,"armed_at":1000,"session_id":"%s","request_text":"r","context_hint":"c","mode":"%s","arm_count":1,"fire_count":2,"last_fire_at":1001}\n' \
    "$sid" "$1" > "$FLAG_FILE"
}

for host in Darwin Linux; do
  export CC_CMDS_NOTIFY_HOST_OS="$host"

  # (a) the repeat flag first, then the until-done flag of the same bytes.
  write_flag repeat
  repeat_before=$(cat "$FLAG_FILE")
  repeat_slot=$(fire_ticketed "'build' '결정 필요'")
  [[ "$(cat "$FLAG_FILE")" == "$repeat_before" ]] || fail "($host) the repeat flag changed"

  write_flag until-done
  ud_before=$(cat "$FLAG_FILE")
  ud_slot=$(fire_ticketed "'build' '결정 필요'")
  [[ "$(cat "$FLAG_FILE")" == "$ud_before" ]] || fail "($host) the until-done flag changed"
  [[ "$ud_slot" == "$repeat_slot" ]] || fail "($host) until-done slot $ud_slot != repeat slot $repeat_slot"
  [[ "$ud_slot" == "${slot}@1000.3" ]] || fail "($host) until-done slot $ud_slot != ${slot}@1000.3"

  # (b) --final consumes the flag without a banner.
  final_slot=$(fire_ticketed "'build' '끝남' --final")
  [[ ! -f "$FLAG_FILE" ]] || fail "($host) --final did not consume the flag"
  [[ "$final_slot" == "${slot}@1000.3" ]] || fail "($host) --final slot $final_slot != ${slot}@1000.3"
  ls "$FLAG_DIR" | grep -q consuming && fail "($host) consuming file left behind"

  # (c) nothing is left to fire.
  n_before=$(event_files | grep -c . || true)
  bash "$NOTIFY_SH" fire-now "build" "after" --final
  [[ "$(event_files | grep -c . || true)" == "$n_before" ]] || fail "($host) a fire after the close left an event"
done

# The plain no-tool path, without a ticket: the install hint, and the flag kept
# or consumed the same way.
export CC_CMDS_NOTIFY_HOST_OS=Darwin
bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" until-done
before=$(cat "$FLAG_FILE")
rm -f "$NOTIFIER_HINT"
err=$(bash "$NOTIFY_SH" fire-now "build" "결정 필요" 2>&1 1>/dev/null)
[[ "$err" == *"install terminal-notifier"* ]] || fail "missing-notifier hint not emitted: $err"
[[ "$(cat "$FLAG_FILE")" == "$before" ]] || fail "plain fire changed the flag"
bash "$NOTIFY_SH" fire-now "build" "끝남" --final 2>/dev/null
[[ ! -f "$FLAG_FILE" ]] || fail "plain --final did not consume the flag"
[[ ! -f "$NOTIFIER_LOG" ]] || fail "notifier should not have been called"

exit 0
