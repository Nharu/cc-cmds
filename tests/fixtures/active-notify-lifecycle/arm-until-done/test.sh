#!/usr/bin/env bash
# ARM(until-done) → flag with mode="until-done", fire_count=0, last_fire_at=null;
# --count is stored and nothing else changes; a mode spelled any other way
# (uppercase, underscore) still normalizes to single.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; cat "$FLAG_FILE" >&2 2>/dev/null || true; exit 1; }

bash "$NOTIFY_SH" arm "결정 필요하거나 완료되면 알려줘" "build" "until-done"
[[ -f "$FLAG_FILE" ]] || fail "ARM: flag missing"
grep -q '"schema":3' "$FLAG_FILE" || fail "schema not 3"
grep -q '"mode":"until-done"' "$FLAG_FILE" || fail "mode not until-done"
grep -q '"arm_count":1' "$FLAG_FILE" || fail "arm_count not 1 (default)"
grep -q '"fire_count":0' "$FLAG_FILE" || fail "fire_count not 0"
grep -q '"last_fire_at":null' "$FLAG_FILE" || fail "last_fire_at not null"
[[ ! -f "$NOTIFIER_LOG" ]] || fail "ARM should not call notifier"

# --count is stored verbatim, as repeat stores it.
bash "$NOTIFY_SH" arm "req" "ctx" "until-done" --count=3
grep -q '"mode":"until-done"' "$FLAG_FILE" || fail "--count: mode not until-done"
grep -q '"arm_count":3' "$FLAG_FILE" || fail "--count: arm_count not stored"

# Any other spelling is still an invalid mode, normalized to single.
for bad in "UNTIL-DONE" "until_done" "untildone"; do
  bash "$NOTIFY_SH" arm "req" "ctx" "$bad"
  grep -q '"mode":"single"' "$FLAG_FILE" || fail "invalid mode '$bad' should normalize to single"
done

exit 0
