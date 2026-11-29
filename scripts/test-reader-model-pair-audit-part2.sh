#!/usr/bin/env bash
# Test scripts/reader-model-pair-audit.sh through the stub gate: the second
# half of scripts/test-reader-model-pair-audit.sh, split off so that neither
# file takes the whole run. This file runs the unattended scenarios other than
# the halt outside the policy table, and prints the "nothing billed and nothing
# waits on a person" line over its own calls; the first file checks the same
# over its calls and prints only a failure.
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

# 1. Reserves in the selection.
stub_sc u-sel
EU=20261022-000000a1
xr run --exp-id "$EU" --budget-usd 1000
s7="$(x7 "$EU")/selection.tsv"
got=$(awk -F'\t' '$7 ~ /^(선정|예비) / { print $7 "=" $1 }' "$s7" | LC_ALL=C sort | tr '\n' ' ')
[[ "$got" == "선정 1=docs-c1.md 선정 2=docs-c3.md 선정 3=docs-c4.md 선정 4=docs-c6.md 선정 5=docs-c7.md 예비 1-1=docs-c2.md 예비 3-1=docs-c5.md " ]] \
  && pass "unattended: seven candidates give five picks and the reserves 예비 1-1 and 예비 3-1" || fail "unattended: selection is '$got'"
if [[ "$rc" == "0" ]] && all_valid "$EU" && [[ "$(gacts)" == "30" ]] && case "$(verdict7 "$EU")" in "# verdict: "*) true ;; *) false ;; esac; then
  pass "unattended: with nothing to stop on, fifteen runs are collected and a verdict is written"
else
  fail "unattended: plain run gave exit $rc with $(gacts) acts / $(verdict7 "$EU")"; cat "$sc/out" >&2
fi
if [[ -s "$STUB_ENV_LOG" ]] && grep -qx 'STUB_GATE_LOG' "$STUB_ENV_LOG" && ! grep -q '^READER_EXP_' "$STUB_ENV_LOG"; then
  pass "surface: no READER_EXP_* variable reaches the gate a stage is launched through"
else
  fail "surface: the gate saw $(grep -c '^READER_EXP_' "$STUB_ENV_LOG" || true) READER_EXP_* name(s)"
fi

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

# 4. An approval is replaced the same way.
stub_sc u-wait
EW=20261022-000000a4
export STUB_GATE_MODE=wait STUB_ONLY_DOC=docs/c4.md
xr run --exp-id "$EW" --budget-usd 1000
case "$(att "$EW" 3 5)" in "opus-1: 승인 대기; "*) wreason=1 ;; *) wreason=0 ;; esac
if [[ "$rc" == "0" && "$wreason" == "1" && "$(dcol "$EW" 3 2)" == "docs/c5.md" ]] && all_valid "$EW"; then
  pass "unattended: an approval makes the branch invalid (승인 대기) and 예비 3-1 replaces the document"
else
  fail "unattended: approval gave exit $rc, attempt '$(att "$EW" 3 5)'"; cat "$sc/out" >&2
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

# 5. A slot with no reserve stays invalid and the verdict is 판정 불가.
stub_sc u-exhaust
EX=20261022-000000a5
export STUB_GATE_MODE=wait STUB_ONLY_DOC=docs/c3.md
xr run --exp-id "$EX" --budget-usd 1000
case "$(dcol "$EX" 2 7)" in "opus-1: 승인 대기; "*" — 예비 소진") xreason=1 ;; *) xreason=0 ;; esac
if [[ "$rc" == "0" && "$xreason" == "1" && "$(dcol "$EX" 2 4)" == "무효" && "$(verdict7 "$EX")" == "# verdict: 판정 불가" ]]; then
  pass "unattended: a slot with no reserve keeps its invalid row (예비 소진), 판정 불가, exit 0"
else
  fail "unattended: exhausted slot gave exit $rc, row '$(dcol "$EX" 2 7)', $(verdict7 "$EX")"; cat "$sc/out" >&2
fi

# 6. The budget closes with a verdict, and a larger budget carries on.
stub_sc u-budget
EB=20261022-000000a6
xr run --exp-id "$EB" --budget-usd 159
case "$(dcol "$EB" 2 7)$(dcol "$EB" 5 7)" in "예산 상한 — budget guard — "*"예산 상한 — budget guard — "*) breason=1 ;; *) breason=0 ;; esac
if [[ "$rc" == "4" && -f "$(x7 "$EB")/report.md" && "$breason" == "1" && "$(dcol "$EB" 1 4)" == "유효" && "$(dcol "$EB" 2 6)" == "무효" ]]; then
  pass "unattended: spent 10 + 150 > 159 closes with exit 4, a report, and 예산 상한 rows for the unfinished documents"
else
  fail "unattended: budget gave exit $rc, rows '$(dcol "$EB" 2 7)' / '$(dcol "$EB" 5 7)'"; cat "$sc/out" >&2
fi
xr run --exp-id "$EB" --budget-usd 1000
if [[ "$rc" == "0" && "$(gacts)" == "30" ]] && all_valid "$EB"; then
  pass "unattended: a larger budget restores the closed documents and finishes them without rerunning a collected branch"
else
  fail "unattended: resume after the budget gave exit $rc with $(gacts) acts"; cat "$sc/out" >&2
fi

# 7. Nothing billed and nothing waits on a person.
if nothing_billed_or_waiting; then
  pass "unattended: the claude stand-in was never called, no call exited 3, nothing was left for a person"
else
  fail "unattended: claude called or a call waited on a person (exit 3 seen: ${saw3})"
fi
unset READER_EXP_GATE

echo "test-reader-model-pair-audit-part2: ${passed} passed, ${failures} failed"
(( failures == 0 ))
