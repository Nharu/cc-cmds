#!/usr/bin/env bash
# Test scripts/reader-model-pair-audit.sh through the stub gate: the second of
# the three files of scripts/test-reader-model-pair-audit.sh, split so that no
# file takes the whole run. This file runs the work root surface check, the
# policy answer, the halt outside the policy table and the ended-run
# replacement, and checks "nothing billed and nothing waits on a person" over
# its own calls, printing only a failure; scripts/test-reader-model-pair-audit-part3.sh
# prints the passing line over its calls.
#
# Every input is synthetic, built the same way as in the first file by
# tests/fixtures/reader-model-pair-audit/suite-lib.sh: a git repository under
# `mktemp -d` stands in for the main repository, its commit C carries copies of
# this checkout's plugins/cc-cmds/orchestrator/, skills/ and hooks/, and a
# `claude` placed first on PATH fails the suite if it is ever called.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
runner="$script_dir/reader-model-pair-audit.sh"

failures=0
passed=0

for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

# The branch clones' run.sh would reach the user's screen and leave a dashboard
# server behind; this suite asserts neither, so both are off.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
# A run the gate ends wakes the attention seat, which re-reads the run with a
# model call; this suite's "nothing billed" check would then fail.
CC_CMDS_ATTENTION=off
export CC_CMDS_ATTENTION

# A short prefix: the gate's run row carries paths under this directory and
# has a byte cap, which a long TMPDIR such as macOS's would otherwise pass.
tmp=$(mktemp -d "${TMPDIR:-/tmp}/rmpb.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=../tests/fixtures/reader-model-pair-audit/suite-lib.sh
. "$repo_root/tests/fixtures/reader-model-pair-audit/suite-lib.sh"

# ---- a CLI stand-in that must never be called, and the synthetic main repository

claude_standin
build_main

# ---- unattended runs through a stub gate -----------------------------------------

stub_env

# A work root whose path carries a forbidden word is refused before any act.
stub_sc u-surface
export READER_EXP_WORK_ROOT="$sc/experiment-work"
xr run --exp-id 20261022-000000a8 --budget-usd 1000
unset READER_EXP_WORK_ROOT
if [[ "$rc" == "1" && "$(gacts)" == "0" ]] && grep -qF "surface check: 'experiment' in a branch clone path" "$sc/out"; then
  pass "surface: a work root that carries 'experiment' → exit 1 naming the word and where, no gate act"
else
  fail "surface: the forbidden work root gave exit $rc with $(gacts) acts"; cat "$sc/out" >&2
fi

# 2. The fixed policy answers a CFI-3b halt as 사람.
stub_sc u-policy
EP=20261022-000000a2
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=policy
xr run --exp-id "$EP" --budget-usd 1000
pha=$(grep -c -- '--kind halt-answer' "$STUB_GATE_LOG" || true)
if [[ "$rc" == "0" && "$pha" == "15" ]] && all_valid "$EP" \
   && awk -v w='선택지=record in the unresolved-issues section 답한 주체=사람 근거=고정 정책 — ' \
        'index($0, "--kind halt-answer") { hit = index($0, w) > 0; exit } END { exit !hit }' "$STUB_GATE_LOG" \
   && case "$(verdict7 "$EP")" in "# verdict: "*) true ;; *) false ;; esac; then
  pass "unattended: every run's CFI-3b halt is answered by the policy as 사람, all three branches collected, verdict written"
else
  fail "unattended: policy gave exit $rc with $pha answers"; cat "$sc/out" >&2
fi

# 3. A halt outside the table: the slot's remaining branches do not run, and
# the reserve runs all three.
stub_sc u-norec
EN=20261022-000000a3
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=norec STUB_ONLY_DOC=docs/c1.md
xr run --exp-id "$EN" --budget-usd 1000
t1="$READER_EXP_STATE_ROOT/$EN/doc-1.try1"
skipped=0
for br in sonnet opus-2; do
  r=$(awk -F'\t' '$1 == "run" { print $2 }' "$t1/$br.state" 2>/dev/null || true)
  [[ -n "$r" ]] && ! grep -qF "$r" "$STUB_GATE_LOG" || skipped=1
done
case "$(att "$EN" 1 5)" in
  "opus-1: 추천 없는 중단 — 고정 정책 밖 (- / -); sonnet: 돌리지 않음; opus-2: 돌리지 않음") areason=1 ;;
  *) areason=0 ;;
esac
if [[ "$rc" == "0" && "$skipped" == "0" && "$areason" == "1" && "$(att "$EN" 1 3)" == "선정 1" && "$(att "$EN" 1 6)" == "$t1" && -d "$t1" ]] \
   && all_valid "$EN" && [[ "$(dcol "$EN" 1 2)" == "docs/c2.md" ]]; then
  pass "unattended: a halt outside the table stops the slot's other branches, is kept as an attempt, and 예비 1-1 runs all three"
else
  fail "unattended: replacement gave exit $rc (skipped ${skipped}, attempt '$(att "$EN" 1 5)', doc 1 '$(dcol "$EN" 1 2)')"; cat "$sc/out" >&2
fi

# 4b. A run that ended while the gate held the wait refuses the seat's call
# with 3; the run's done is read, and the reserve replaces the document.
stub_sc u-ended
EE=20261022-000000a7
export STUB_GATE_MODE=ended STUB_ONLY_DOC=docs/c4.md
xr run --exp-id "$EE" --budget-usd 1000
case "$(att "$EE" 3 5)" in "opus-1: 감사 보고서 없음"*) ereason=1 ;; *) ereason=0 ;; esac
if [[ "$rc" == "0" && "$ereason" == "1" && "$(dcol "$EE" 3 2)" == "docs/c5.md" ]] && all_valid "$EE"; then
  pass "unattended: a refused call on a run that already ended reads its done, and 예비 3-1 replaces the document"
else
  fail "unattended: ended run gave exit $rc, attempt '$(att "$EE" 3 5)'"; cat "$sc/out" >&2
fi

# 7. Nothing billed and nothing waits on a person. The passing line of this
# check is printed by the third file over its own calls; here it only fails,
# over the calls of this file.
nothing_billed_or_waiting || fail "unattended: claude called or a call waited on a person (exit 3 seen: ${saw3})"
unset READER_EXP_GATE

echo "test-reader-model-pair-audit-part2: ${passed} passed, ${failures} failed"
(( failures == 0 ))
