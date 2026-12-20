#!/usr/bin/env bash
# ARM(until-done) + fire-now × 3 without --final → the flag is preserved at
# every step with fire_count 1→2→3 and an integer last_fire_at, and every fire
# calls the notifier with its own pile-up group "<slot>@<armed_at>.<n>" and a
# sound, the same way a repeat fire does.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; cat "$FLAG_FILE" >&2 2>/dev/null || true; exit 1; }

slot="cc-cmds-active-notify-${CLAUDE_SESSION_ID}"
bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" "until-done"
a=$(grep -oE '"armed_at":[0-9]+' "$FLAG_FILE" | head -1 | cut -d: -f2)

for i in 1 2 3; do
  bash "$NOTIFY_SH" fire-now "build" "결정 필요 $i"
  [[ -f "$FLAG_FILE" ]] || fail "FIRE $i: flag must be preserved"
  grep -q "\"fire_count\":$i" "$FLAG_FILE" || fail "FIRE $i: fire_count expected $i"
  grep -qE '"last_fire_at":[0-9]+' "$FLAG_FILE" || fail "FIRE $i: last_fire_at not integer"
  grep -q '"mode":"until-done"' "$FLAG_FILE" || fail "FIRE $i: mode changed"
  line=$(tail -n 1 "$NOTIFIER_LOG")
  [[ "$line" == *"-group ${slot}@${a}.${i} "* ]] || fail "FIRE $i: group not ${slot}@${a}.${i}: $line"
  [[ "$line" == *"-sound default"* ]] || fail "FIRE $i: no sound: $line"
  [[ "$line" == *"-message 결정 필요 $i "* ]] || fail "FIRE $i: message: $line"
done

lines=$(wc -l < "$NOTIFIER_LOG" | tr -d ' ')
[[ "$lines" == "3" ]] || fail "expected 3 notifier calls, got $lines"
[[ ! -d "${FLAG_FILE}.lockdir" ]] || fail "lockdir leak"

exit 0
