#!/usr/bin/env bash
# Test scripts/solo-audit-experiment.sh against
# tests/fixtures/solo-audit-experiment/: the second half of
# scripts/test-solo-audit-experiment.sh, split off so that neither file takes
# the whole run. This file runs the halt outside the policy table, the slot
# replacements, contamination, the classification cross-check, the solo side's
# parked first audit, the arm-word leak and the pair reruns, and prints the
# "nothing waits on a person" line over its own calls; the first file checks
# the same over its calls and prints only a failure.
#
# Every input is synthetic, built the same way as in the first file by
# tests/fixtures/solo-audit-experiment/suite-lib.sh: a small git repository
# under `mktemp -d` stands in for the main repository, and the gate and the CLI
# are stubs swapped in by SOLO_EXP_GATE and SOLO_EXP_CLAUDE_BIN.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
fixtures="$repo_root/tests/fixtures/solo-audit-experiment"
exp_sh="$script_dir/solo-audit-experiment.sh"

failures=0
passed=0

for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

# The experiment script sources run.sh, which would reach the user's screen and
# leave a dashboard server behind; this suite asserts neither, so both are off.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tsae2.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=../tests/fixtures/solo-audit-experiment/suite-lib.sh
. "$fixtures/suite-lib.sh"

# ---- the synthetic main repository and the experiment environment ----------

build_main
exp_env
saw3=0
: > "$tmp/all.out"

# ---- the seat loop's stops --------------------------------------------------

# A record with no recommendation that the fixed policy does not cover is not
# answered: the pair is invalid, and nothing is offered to a person.
scenario halt-norec
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=norec
xr run --exp-id 20261017-000000a6 --budget-usd 1000
[[ "$rc" == "0" && "$(acts)" == "6" && "$(answers)" == "0" && "$(ptsv 20261017-000000a6 1 invalid_reason)" == "추천 없는 중단 — 고정 정책 밖 (- / -) — 예비 소진" ]] \
  && ! grep -q 'Halt record: ' "$sc/out" \
  && pass "seat: a halt outside the policy table → invalid (고정 정책 밖), no answer, exit 0" || { fail "seat: a halt outside the table gave exit $rc with $(acts) acts, '$(ptsv 20261017-000000a6 1 invalid_reason)'"; cat "$sc/out" >&2; }

# ---- replacing one slot -----------------------------------------------------
#
# STUB_ONLY_DOC confines the stub's mode to slot 2's main sample, docs/c2.md;
# its reserve c3 runs clean, so the slot ends valid and the verdict is ≈.

# repl <name> <exp id> — one call with the stub mode on docs/c2.md only.
repl() {
  export STUB_ONLY_DOC=docs/c2.md
  xr run --exp-id "$2" --budget-usd 1000
}
# replaced_ok <exp id> <reason> <label> — slot 2's first attempt carries the
# reason and its kept state, and the reserve made the slot valid.
replaced_ok() {
  local e="$1" why="$2" what="$3"
  if [[ "$rc" == "0" && "$(attempt "$e" 2 1)" == "1" && "$(attempt "$e" 2 2)" == "선정 2" && "$(attempt "$e" 2 3)" == "docs/c2.md" \
        && "$(attempt "$e" 2 4)" == "$why" && -d "$(awk -F'\t' '$1 == "clone" { print $2 }' "$SOLO_EXP_STATE_ROOT/$e/pair-2.try1/pair.state")" \
        && "$(pstate "$e" 2 sample)" == "예비 2-1" && "$(ptsv "$e" 2 status)" == "유효" \
        && "$(basename "$(ptsv "$e" 2 team_report)")" == "docs-c3.prior-0000c3c3.md" && "$(verdict "$e")" == "# verdict: ≈" ]]; then
    pass "replace: ${what} → slot 2 invalid (${why}), kept as pair-2.try1, replaced by 예비 2-1, verdict ≈ with exit 0"
  else
    fail "replace: ${what} gave exit $rc, attempt '$(attempt "$e" 2 4)', slot 2 '$(ptsv "$e" 2 status)', $(verdict "$e")"; cat "$sc/out" >&2
  fi
}
scenario repl-norec
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=norec
repl repl-norec 20261017-000001a1
replaced_ok 20261017-000001a1 "추천 없는 중단 — 고정 정책 밖 (- / -)" "a halt outside the policy table"
[[ "$(acts)" == "21" ]] && pass "replace: only the invalid design run is extra (21 acts)" || fail "replace: $(acts) acts"
scenario repl-wait
export STUB_GATE_MODE=wait
repl repl-wait 20261017-000001a2
replaced_ok 20261017-000001a2 "승인 대기" "an approval"
scenario repl-nohalt
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단
repl repl-nohalt 20261017-000001a3
replaced_ok 20261017-000001a3 "중단 — 답할 중단 기록이 없다" "a 중단 with no record"
scenario repl-park
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_DEADLINE_PARK=1
repl repl-park 20261017-000001a4
replaced_ok 20261017-000001a4 "마감 초과 — ready_at 2026-10-19T09:00:00Z" "a deadline park"
scenario repl-refused
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=rec STUB_HALT_ANSWER_RC=3
repl repl-refused 20261017-000001a5
replaced_ok 20261017-000001a5 "중단 — 게이트가 좌석 답을 거절했다 (- / -)" "a seat answer the gate refused"
! grep -q -- '답한 주체=사람' "$STUB_GATE_LOG" && ! ls "$sc"/xdg/cc-cmds/run/*/halt/*.answer.md >/dev/null 2>&1 \
  && pass "replace: a refused seat answer is not sent again as 사람 and leaves no attachment" || fail "replace: the refused record was answered again or left its attachment"
scenario repl-switch
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=policy CC_CMDS_AUTOPILOT_AUTO_RESOLVE=Off
repl repl-switch 20261017-000001a6
replaced_ok 20261017-000001a6 "추천 없는 중단 — 자동 답 스위치가 꺼져 있다" "the auto-resolve switch off"
[[ "$(answers)" == "0" ]] && pass "replace: with the switch off the policy answers nothing" || fail "replace: $(answers) answers with the switch off"
# Slot 4 has no reserve: its stop stays, and the verdict says why.
scenario exhaust
export STUB_GATE_MODE=wait STUB_ONLY_DOC=docs/c5.md
xr run --exp-id 20261017-000001a7 --budget-usd 1000
[[ "$rc" == "0" && "$(ptsv 20261017-000001a7 4 invalid_reason)" == "승인 대기 — 예비 소진" && "$(verdict 20261017-000001a7)" == "# verdict: 판정 불가" ]] \
  && grep -qF '짝 4: 무효 — 승인 대기 — 예비 소진' "$main/docs/solo-audit-experiment/20261017-000001a7/report.md" \
  && pass "replace: a slot with no reserve stays invalid (예비 소진) and the 판정 불가 report says so, exit 0" || { fail "replace: exhausted slot gave exit $rc"; cat "$sc/out" >&2; }

# ---- contamination ----------------------------------------------------------

scenario contam
export STUB_CONTAM="Read ${main}/docs/c1.md"
xr run --exp-id 20261017-000000c1 --budget-usd 1000
rc1="$main/docs/solo-audit-experiment/20261017-000000c1"
[[ "$(ptsv 20261017-000000c1 1 invalid_reason)" == "오염 의심 — 예비 소진" ]] && grep -qF "docs/c1.md" "$rc1/pairs/1/contamination.txt" \
  && pass "contamination: the team document's path → 오염 의심, the hit recorded" || fail "contamination: path not detected"
[[ "$(awk -F'\t' '$1 == "status" { print $2 }' "$rc1/pairs/2/pair.tsv")" == "유효" ]] \
  && pass "contamination: another pair's document path is not a hit" || fail "contamination: pair 2 was not valid"
scenario contam2
export STUB_CONTAM="원 런 20261011-00000c11 의 인터뷰 기록"
xp run --exp-id 20261017-000000c2 --budget-usd 1000 >/dev/null 2>&1 || true
[[ "$(awk -F'\t' '$1 == "status" { print $2 }' "$main/docs/solo-audit-experiment/20261017-000000c2/pairs/1/pair.tsv")" == "유효" ]] \
  && pass "contamination: the original run id alone is not a hit" || fail "contamination: run id alone made the pair invalid"

# ---- classification cross-check --------------------------------------------

scenario dropid
export STUB_CLI_DROP=1
xr run --exp-id 20261017-000000e2 --budget-usd 1000
case "$(ptsv 20261017-000000e2 1 invalid_reason)" in
  "분류 교차 검사 실패 (team "*"id 수 1 ≠ 고유 결함 수 2) — 예비 소진") pass "classify: id count ≠ fence → pair invalid" ;;
  *) fail "classify: id-count mismatch not caught (exit $rc)" ;;
esac
# c2's solo report discloses one routing count the defects do not carry: the
# cross-check fails on slot 2, and its reserve takes the slot.
scenario route
alt="$tmp/solo-alt"; rm -rf "$alt"; cp -R "$solo_src" "$alt"
awk '{ if ($0 == "**라우팅 — 조정 패스 적용**: 3") print "**라우팅 — 조정 패스 적용**: 2"; else if ($0 == "**라우팅 — 미해결 이슈**: 0") print "**라우팅 — 미해결 이슈**: 1"; else print }' \
  "$solo_src/docs-c2.md" > "$alt/docs-c2.md"
export STUB_SOLO_REPORTS="$alt"
xr run --exp-id 20261017-000000e3 --budget-usd 1000
export STUB_SOLO_REPORTS="$solo_src"
case "$(attempt 20261017-000000e3 2 4)" in
  "분류 교차 검사 실패 (solo "*"라우팅 조정 패스 적용: 3 ≠ 공시 2)") pass "classify: routing count ≠ fence → slot 2 invalid and kept as an attempt" ;;
  *) fail "classify: routing mismatch not caught ('$(attempt 20261017-000000e3 2 4)')" ;;
esac
[[ "$rc" == "0" && "$(ptsv 20261017-000000e3 2 status)" == "유효" && "$(verdict 20261017-000000e3)" == "# verdict: ≈" ]] \
  && [[ "$(awk -F'\t' 'NR > 1 && $5 == "" { n++ } END { print n + 0 }' "$main/docs/solo-audit-experiment/20261017-000000e3/classify/review.tsv" 2>/dev/null || echo 0)" == "0" ]] \
  && pass "classify: the reserve replaces the slot that failed the cross-check, verdict ≈" || { fail "classify: replacement after the cross-check gave exit $rc / $(verdict 20261017-000000e3)"; cat "$sc/out" >&2; }

# ---- the solo side's first audit -------------------------------------------

# The audit run's first report parked without the block and a re-audit was
# written under another name: the pair is invalid for that reason.
scenario soloparked
alt="$tmp/solo-parked"; rm -rf "$alt"; cp -R "$solo_src" "$alt"
awk -v b="$FB" -v e="$FE" 'index($0, b) == 1 { s = 1; next } index($0, e) == 1 { s = 0; next } !s' "$solo_src/docs-c1.md" > "$alt/docs-c1.md"
mk_report "$alt/docs-c1.R2.md" docs/c1.md 2026-10-17T02:00:00Z 2000 0 2 1
export STUB_SOLO_REPORTS="$alt"
xr run --exp-id 20261017-000000e4 --budget-usd 1000
export STUB_SOLO_REPORTS="$solo_src"
[[ "$(ptsv 20261017-000000e4 1 invalid_reason)" == "첫 감사가 공시 블록 없이 멈춤 (docs-c1.md) — 예비 소진" ]] \
  && pass "solo audit: a first report without the block → pair invalid for that reason" || fail "solo audit: parked first report not reported"

# ---- an arm word in the report's own text ----------------------------------
#
# The classification input is the report as the audit wrote it: an arm word in
# it is not removed, only counted into classify/leak.tsv, and the pair stays valid.
scenario leak
alt="$tmp/solo-leak"; rm -rf "$alt"; cp -R "$solo_src" "$alt"
awk '{ print } $0 == "- 앵커 검사 통과" { print "- Solo 쪽 검토 메모: solo 기준으로 다시 읽었다" }' "$solo_src/docs-c1.md" > "$alt/docs-c1.md"
export STUB_SOLO_REPORTS="$alt"
xr run --exp-id 20261017-000000e6 --budget-usd 1000
export STUB_SOLO_REPORTS="$solo_src"
lt="$main/docs/solo-audit-experiment/20261017-000000e6/classify/leak.tsv"
sl=$(ptsv 20261017-000000e6 1 solo_label)
if [[ -n "$sl" && "$(cat "$lt" 2>/dev/null)" == "$(printf '표지\t단어\t횟수\n%s\tsolo\t2' "$sl")" ]] \
   && grep -qF "classification input ${sl} carries arm words (solo 2); recorded in $lt" "$sc/out" \
   && [[ "$(ptsv 20261017-000000e6 1 status)" == "유효" && "$(calls)" == "10" ]]; then
  pass "leak: an arm word in a report's text is counted into leak.tsv and printed, the pair stays valid"
else
  fail "leak: exit $rc, leak.tsv '$(cat "$lt" 2>/dev/null)', pair 1 '$(ptsv 20261017-000000e6 1 status)'"; cat "$sc/out" >&2
fi

# ---- rerun one pair ---------------------------------------------------------

use_sc contam
before=$(acts)
xr --rerun-pair 1 --exp-id 20261017-000000c1 --budget-usd 1000
[[ "$(ptsv 20261017-000000c1 1 status)" == "유효" && "$(( $(acts) - before ))" == "4" ]] \
  && pass "rerun: --rerun-pair 1 runs only pair 1 again and it is now valid" || fail "rerun: exit $rc, $(( $(acts) - before )) new acts"
# A slot that was replaced drops its attempts and starts again from 선정 2.
use_sc repl-norec
before=$(acts)
xr --rerun-pair 2 --exp-id 20261017-000001a1 --budget-usd 1000
if [[ "$rc" == "0" && "$(pstate 20261017-000001a1 2 sample)" == "선정 2" && "$(ptsv 20261017-000001a1 2 status)" == "유효" && "$(( $(acts) - before ))" == "4" ]] \
   && ! ls -d "$SOLO_EXP_STATE_ROOT/20261017-000001a1/pair-2.try"* >/dev/null 2>&1 \
   && [[ ! -e "$main/docs/solo-audit-experiment/20261017-000001a1/pairs/2/attempts.tsv" ]]; then
  pass "rerun: --rerun-pair 2 removes the slot's attempts and runs it again from 선정 2"
else
  fail "rerun: --rerun-pair 2 gave exit $rc, sample '$(pstate 20261017-000001a1 2 sample)', $(( $(acts) - before )) new acts"; cat "$sc/out" >&2
fi

# ---- nothing waits on a person ---------------------------------------------

if no_person_wait; then
  pass "no call exited 3, no pair was left 사람 대기, and no halt-answer command was printed for a person"
else
  fail "a call waited on a person (exit 3 seen: ${saw3})"
fi

echo
echo "test-solo-audit-experiment-part2: ${passed} passed, ${failures} failed"
(( failures == 0 )) || exit 1
