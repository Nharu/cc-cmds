#!/usr/bin/env bash
# --final means something only to an until-done flag. On single (--count=2)
# and on repeat it is ignored: the flag, the counters and the banner groups
# move exactly as they do for the same fires without the marker.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; cat "$FLAG_FILE" >&2 2>/dev/null || true; exit 1; }

slot="cc-cmds-active-notify-${CLAUDE_SESSION_ID}"
armed_at() { grep -oE '"armed_at":[0-9]+' "$FLAG_FILE" | head -1 | cut -d: -f2; }
last_line() { tail -n 1 "$NOTIFIER_LOG"; }

# single, --count=2 — the first --final fire is an intermediate fire.
bash "$NOTIFY_SH" arm "시작할 때랑 끝날 때 알림" "build" single --count=2
a=$(armed_at)
bash "$NOTIFY_SH" fire-now "build" "시작" --final
[[ -f "$FLAG_FILE" ]] || fail "single 1/2: --final consumed a single flag early"
grep -q '"fire_count":1' "$FLAG_FILE" || fail "single 1/2: fire_count not 1"
grep -q '"mode":"single"' "$FLAG_FILE" || fail "single 1/2: mode changed"
[[ "$(last_line)" == *"-group ${slot}@${a}.1 "* ]] || fail "single 1/2: group: $(last_line)"
[[ "$(last_line)" == *"-message 시작 "* ]] || fail "single 1/2: message: $(last_line)"
bash "$NOTIFY_SH" fire-now --final "build" "끝"
[[ ! -f "$FLAG_FILE" ]] || fail "single 2/2: the arm_count-th fire did not consume the flag"
[[ "$(last_line)" == *"-group ${slot}@${a}.2 "* ]] || fail "single 2/2: group: $(last_line)"

# single, arm_count 1 — the per-session slot, as without the marker.
bash "$NOTIFY_SH" arm "끝나면 알려줘" "build" single
bash "$NOTIFY_SH" fire-now "build" "끝" --final
[[ ! -f "$FLAG_FILE" ]] || fail "single 1/1: the flag was not consumed"
[[ "$(last_line)" == *"-group ${slot} "* ]] || fail "single 1/1: group: $(last_line)"

# repeat — the flag stays, the counter moves, the marker closes nothing.
bash "$NOTIFY_SH" arm "매번 알려줘" "build" repeat
a=$(armed_at)
for i in 1 2; do
  bash "$NOTIFY_SH" fire-now "build" "turn $i" --final
  [[ -f "$FLAG_FILE" ]] || fail "repeat $i: --final consumed a repeat flag"
  grep -q "\"fire_count\":$i" "$FLAG_FILE" || fail "repeat $i: fire_count not $i"
  grep -q '"mode":"repeat"' "$FLAG_FILE" || fail "repeat $i: mode changed"
  [[ "$(last_line)" == *"-group ${slot}@${a}.${i} "* ]] || fail "repeat $i: group: $(last_line)"
done

lines=$(wc -l < "$NOTIFIER_LOG" | tr -d ' ')
[[ "$lines" == "5" ]] || fail "expected 5 notifier calls, got $lines"

exit 0
