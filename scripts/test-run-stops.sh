#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The stop classifier and the settlement predicate, on fixture ledgers alone.
#
# WHY NO GATE. `run-stops.sh` reads tokens the gate, the watcher and the driver
# already wrote, so every event class can be pinned with a hand-written ledger.
# Starting a gate for each would test the gate's row writers a second time and
# this table not at all.
#
# Usage: bash scripts/test-run-stops.sh

set -uo pipefail

CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
STOPS="$ORCH/run-stops.sh"
LIVENESS="$ORCH/liveness.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-run-stops.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# THE CLASSIFIER HAS NO CREDENTIAL AND NO NETWORK. A decoy `gh` first on PATH
# logs every call; the log must stay empty for the whole suite.
mkdir -p "$WORK/bin"
GH_LOG="$WORK/gh.calls"
: > "$GH_LOG"
cat > "$WORK/bin/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$GH_LOG"
exit 0
STUB
chmod +x "$WORK/bin/gh"
PATH="$WORK/bin:$PATH"
export PATH

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# --- fixture helpers ----------------------------------------------------------

n_case=0
newcase() {
  # newcase — a fresh run directory and ledger; sets RD and LG.
  n_case=$((n_case + 1))
  RD="$WORK/case$n_case/run"
  LG="$WORK/case$n_case/ledger.md"
  mkdir -p "$RD/halt"
  printf '# 파이프라인 런 원장 — fixture\n\n' > "$LG"
}
# Every real row ends with the chain field, and readers rely on the separator
# after the last named field — so the fixture ends its rows the same way.
row()  { local s="$1"; shift; local IFS='|'; printf -- '- `%s` | %s | prev=0\n' "$s" "$(printf '%s' "$*" | sed 's/|/ | /g')" >> "$LG"; }
halt() { printf '<!-- cc-pipeline-halt v1 -->\n**분류**: %s\n**관측 상세**: 자유 문면 precondition-failed 는 읽히지 않는다\n<!-- /cc-pipeline-halt v1 -->\n' "$2" > "$RD/halt/$1.md"; }
stops(){ bash "$STOPS" "$LG" "$RD" "$@" 2>&1; }
has()  { if [ "$(printf '%s\n' "$2" | grep -cxF "$3" || true)" -ge 1 ]; then ok "$1"; else bad "$1" "missing '$3' in: $(printf '%s' "$2" | tr '\n' ';')"; fi; }
hasnt(){ if [ "$(printf '%s\n' "$2" | grep -cF "$3" || true)" -ge 1 ]; then bad "$1" "unexpected '$3' in: $(printf '%s' "$2" | tr '\n' ';')"; else ok "$1"; fi; }
T=$(printf '\t')
ev()   { printf '%s\t%s\t%s\t%s' "$1" "$2" "${3:--}" "${4:--}"; }

# --- settlement predicate -----------------------------------------------------

settled() {
  # settled <run-dir> <ledger> [abandon] — prints 정착 or 미정착.
  CC_RD="$1" CC_LG="$2" CC_AB="${3:-}" bash -c '
    . "$0"
    if cc_run_settled_for_report "$CC_RD" "$CC_LG" $CC_AB; then printf 정착; else printf 미정착; fi' "$LIVENESS"
}
state() {
  CC_RD="$1" CC_LG="$2" CC_AB="${3:-}" bash -c '
    . "$0"; if [ -n "$CC_AB" ]; then cc_run_state "$CC_RD" "$CC_LG" "" "$CC_AB"; else cc_run_state "$CC_RD" "$CC_LG"; fi' "$LIVENESS"
}
grew_ago() { printf '마지막성장=%s\n' "$(( $(date -u +%s) - $1 ))" > "$RD/watch.heartbeat"; }

newcase
row segment 'id=s1' '상태=머지됨'
: > "$RD/done"
grew_ago 595;  check "terminal run 595s quiet is not settled" "$(settled "$RD" "$LG")" "미정착"
grew_ago 600;  check "terminal run 600s quiet is settled" "$(settled "$RD" "$LG")" "정착"

newcase
row segment 'id=s1' '상태=실행중'
row blocked '대상=-' '스코프=run' '원인=불명' '사유=라이브니스 침묵'
: > "$RD/done"
grew_ago 3590; check "done with an open run block is not terminal" "$(state "$RD" "$LG")" "정지경고"
check "done with an open run block, short of abandon, is not settled" "$(settled "$RD" "$LG")" "미정착"
grew_ago 3600; check "done with an open run block settles as abandoned" "$(settled "$RD" "$LG")" "정착"

newcase
row segment 'id=s1' '상태=실행중'
row 승인 '승인 id=J-1' '상태=대기' '절단점=판단'
grew_ago 3590; check "an open approval short of abandon is not settled" "$(settled "$RD" "$LG")" "미정착"
grew_ago 3600; check "an open approval at abandon is settled" "$(settled "$RD" "$LG")" "정착"
grew_ago 95;   check "the abandon argument moves the approval boundary (below)" "$(settled "$RD" "$LG" 100)" "미정착"
grew_ago 105;  check "the abandon argument moves the approval boundary (above)" "$(settled "$RD" "$LG" 100)" "정착"

newcase
row segment 'id=s1' '상태=실행중'
printf '%s' "$$" > "$RD/live.pid"
CC_PID=$$ bash -c '. "$0"; cc_proc_fingerprint "$CC_PID"' "$LIVENESS" > "$RD/live.start"
grew_ago 99999; check "a live stage is never settled" "$(settled "$RD" "$LG")" "미정착"

newcase
rm -f "$LG"
check "no clock at all is settled" "$(settled "$RD" "$LG")" "정착"

# R12 — the idle boundary is the one `cc_run_state` crosses into 버려짐.
newcase
row segment 'id=s1' '상태=실행중'
grew_ago 3590
check "R12: below abandon the state is not 버려짐" "$(state "$RD" "$LG")" "정지경고"
check "R12: below abandon the predicate is unsettled" "$(settled "$RD" "$LG")" "미정착"
grew_ago 3600
check "R12: at abandon the state is 버려짐" "$(state "$RD" "$LG")" "버려짐"
check "R12: at abandon the predicate is settled" "$(settled "$RD" "$LG")" "정착"
grew_ago 190
check "R12: a passed abandon moves the state boundary (below)" "$(state "$RD" "$LG" 200)" "정지경고"
check "R12: a passed abandon moves the predicate boundary (below)" "$(settled "$RD" "$LG" 200)" "미정착"
grew_ago 200
check "R12: a passed abandon moves the state boundary (at)" "$(state "$RD" "$LG" 200)" "버려짐"
check "R12: a passed abandon moves the predicate boundary (at)" "$(settled "$RD" "$LG" 200)" "정착"
# The idle both read is one helper's.
check "R12: cc_run_state reads idle through the shared helper" \
  "$(sed -n '/^cc_run_state() {/,/^}/p' "$LIVENESS" | grep -c 'cc_run_idle_seconds')" "1"
check "R12: the predicate reads idle through the shared helper" \
  "$(sed -n '/^cc_run_settled_for_report() {/,/^}/p' "$LIVENESS" | grep -c 'cc_run_idle_seconds')" "1"
# Scoped to the two judges and the helper: `cc_run_idle_exit` keeps a
# subtraction of its own on purpose, over a clock that also takes the ledger
# mtime and the caller's watch start.
check "R12: the helper holds the growth-clock subtraction" \
  "$(sed -n '/^cc_run_idle_seconds() {/,/^}/p' "$LIVENESS" | grep -c 'now - grew')" "1"
check "R12: cc_run_state does not subtract the growth clock itself" \
  "$(sed -n '/^cc_run_state() {/,/^}/p' "$LIVENESS" | grep -c 'now - grew')" "0"
check "R12: the predicate does not subtract the growth clock itself" \
  "$(sed -n '/^cc_run_settled_for_report() {/,/^}/p' "$LIVENESS" | grep -c 'now - grew')" "0"

# --- run-blocked --------------------------------------------------------------

newcase
row blocked '대상=-' '스코프=run' '원인=불명' '사유=라이브니스 침묵'
row blocked '대상=-' '스코프=run' '원인=불명' '사유=세그먼트 미개시'
row blocked '대상=-' '스코프=run' '원인=막힘' '사유=강제 표면 이동'
row blocked '대상=-' '스코프=run' '원인=막힘' '사유=인벤토리 스냅숏 손상'
row blocked '대상=-' '스코프=run' '원인=막힘' '사유=어휘 밖 사유'
row blocked '대상=-' '스코프=run' '원인=막힘' '사유=게이트 park'
row blocked '대상=-' '스코프=run' '원인=해소' '사유=게이트 park'
printf '2026-10-02T00:00:00Z\t스테이지 종단 후 라우터 무응답\t명령\n' > "$RD/stall"
out=$(stops)
has "run-blocked: liveness silence" "$out" "$(ev 'run-blocked/라이브니스 침묵' 비의도)"
has "run-blocked: segment never started" "$(stops)" "$(ev 'run-blocked/세그먼트 미개시' 비의도)"
has "run-blocked: enforcement surface moved" "$out" "$(ev 'run-blocked/강제 표면 이동' 비의도)"
has "run-blocked: inventory reason kept distinct" "$out" "$(ev 'run-blocked/인벤토리 스냅숏 손상' 비의도)"
has "run-blocked: out-of-vocabulary reason folds" "$out" "$(ev 'run-blocked/미분류' 비의도)"
has "run-blocked: an untranscribed stall observation counts" "$out" "$(ev 'run-blocked/스테이지 종단 후 라우터 무응답' 비의도)"
hasnt "run-blocked: a resolved block is no event" "$out" "게이트 park"

# A deadline park on a run-scope step, in the shape `gate_wait_deadline_park`
# writes: a cone row anchored on the step id. It holds the run, so the fold
# keeps it — and a deadline end is still no event.
newcase
row stage-result '세그먼트=-' '스테이지=design' '종류=design' '실행 버전=1' '종단 부류=정상 완료'
row blocked '대상=cc-cmds' '스코프=cone' '원인=막힘' '사유=마감 초과 — design' '앵커 세그먼트=design' \
  '세그먼트=-' '스테이지=design' '근거=계보=B:design#1 마감 안에 끝낼 수 없음' \
  '관측=2026-10-02T00:00:00Z ready_at=2026-10-02T01:00:00Z' '재개 명령=마감을 늘린 뒤 다시 기동'
check "run-blocked: the fold holds the step deadline cone" \
  "$(CC_LG="$LG" bash -c '. "$0"; cc_unresolved_blocked "$CC_LG"' "$LIVENESS" | grep -c '마감 초과 — design')" "1"
check "run-blocked: a step deadline cone is no event" "$(stops)" ""

# --- stage --------------------------------------------------------------------

newcase
row stage-result '세그먼트=a' '스테이지=a' '종류=implement' '실행 버전=1' '종단 부류=크래시'
row stage-result '세그먼트=b' '스테이지=b' '종류=review' '실행 버전=1' '종단 부류=크래시'
row stage-result '세그먼트=b' '스테이지=b' '종류=review' '실행 버전=2' '종단 부류=정상 완료'
row stage-result '세그먼트=c' '스테이지=c' '종류=weird' '실행 버전=1' '종단 부류=한도 종료'
row stage-result '세그먼트=d' '스테이지=d' '종류=audit' '실행 버전=1' '종단 부류=의도된 park'
out=$(stops)
has "stage: last attempt crashed" "$out" "$(ev 'stage/크래시/implement' 비의도)"
hasnt "stage: a later successful attempt resolves" "$out" "/review"
has "stage: unknown kind folds" "$out" "$(ev 'stage/한도 종료/미분류' 비의도)"
hasnt "stage: an intended park is no stage event" "$out" "/audit"

newcase
row stage-result '세그먼트=r1' '스테이지=r1' '종류=implement' '실행 버전=1' '종단 부류=거절 종료'
row stage-result '세그먼트=-' '스테이지=design' '종류=design' '실행 버전=1' '종단 부류=거절 종료'
row stage-result '세그먼트=r2' '스테이지=r2' '종류=review' '실행 버전=1' '종단 부류=거절 종료'
row stage-result '세그먼트=r2' '스테이지=r2' '종류=review' '실행 버전=2' '종단 부류=정상 완료'
out=$(stops)
has "stage: a refusal end outside the table folds to 미분류" "$out" "$(ev 'stage/미분류/implement' 비의도)"
has "stage: a refusal end on a run-scope step is a stage event" "$out" "$(ev 'stage/미분류/design' 비의도)"
hasnt "stage: a refusal followed by a completed attempt resolves" "$out" "/review"

# --- halt ---------------------------------------------------------------------

newcase
row stage-result '세그먼트=impl' '스테이지=impl' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
row stage-result '세그먼트=rev' '스테이지=rev' '종류=review' '실행 버전=1' '종단 부류=의도된 park'
row stage-result '세그먼트=aud' '스테이지=aud' '종류=audit' '실행 버전=1' '종단 부류=의도된 park'
row stage-result '세그먼트=aud' '스테이지=aud' '종류=audit' '실행 버전=2' '종단 부류=정상 완료'
halt 'impl#1' precondition-failed
halt 'rev#1' crash
halt 'ghost#1' tool-unavailable
halt 'aud#1' freeze-mismatch
out=$(stops)
has "halt: class and kind" "$out" "$(ev 'halt/precondition-failed/implement' 비의도)"
has "halt: an out-of-contract class folds" "$out" "$(ev 'halt/미분류/review' 비의도)"
has "halt: an unmapped stage id folds the kind" "$out" "$(ev 'halt/tool-unavailable/미분류' 비의도)"
hasnt "halt: a later completed attempt resolves the halt" "$out" "freeze-mismatch"
hasnt "halt: the observation body is never read" "$out" "자유 문면"

newcase
row stage-result '세그먼트=impl' '스테이지=impl' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=신고등급한도' '세그먼트=impl' '스테이지=impl#1'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=prod인가없음' '세그먼트=impl' '스테이지=impl#1'
halt 'impl#1' gate-unanswerable
has "halt: gate-unanswerable bound to a four-cell park is intended" "$(stops)" "$(ev 'halt/gate-unanswerable/implement' 의도 '사전 인가 밖')"

newcase
row stage-result '세그먼트=impl' '스테이지=impl' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=prod인가없음' '세그먼트=impl' '스테이지=impl#1'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=신고등급한도' '세그먼트=impl' '스테이지=impl#1'
halt 'impl#1' gate-unanswerable
has "halt: the LAST park decides — a later other cell is reported" "$(stops)" "$(ev 'halt/gate-unanswerable/implement' 비의도)"

newcase
row stage-result '세그먼트=impl' '스테이지=impl' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
halt 'impl#1' gate-unanswerable
has "halt: an unbound gate-unanswerable is reported with its marker" "$(stops)" "$(ev 'halt/gate-unanswerable/implement' 비의도 - '원인 셀 미결합')"

# A pre-dispatch size stop, in the shape the gate and the driver write it: no
# session ran, so the attempt has one `의도된 park` row carrying `차단=파견 전`
# and the record names its step `파견 전 / 문서 크기 초과`. The classifier reads
# only `**분류**`, so it is an unbound gate-unanswerable like any other until a
# later attempt of the same stage completes.
newcase
row stage-result '세그먼트=rc' '스테이지=rc' '종류=reconverge' '실행 버전=1' '세션 id=-' '문서 크기=300048/300000' '차단=파견 전' '종단 부류=의도된 park'
printf '<!-- cc-pipeline-halt v1; writer=gate; reader=orchestrator; stage=rc#1; run=fx -->\n**스킬**: design-reconverge\n**스텝**: 파견 전 / 문서 크기 초과\n**분류**: gate-unanswerable\n**재호출 명령**: (없음)\n<!-- /cc-pipeline-halt v1 -->\n' > "$RD/halt/rc#1.md"
has "halt: a pre-dispatch size record is an unbound gate-unanswerable" "$(stops)" "$(ev 'halt/gate-unanswerable/reconverge' 비의도 - '원인 셀 미결합')"
row stage-result '세그먼트=rc' '스테이지=rc' '종류=reconverge' '실행 버전=2' '종단 부류=정상 완료'
check "halt: a completed attempt after the size stop resolves it" "$(stops)" ""

# An attempt the run's own end stopped: its row carries the park's class and
# `런 종료 멈춤`, it wrote no halt record, or one after the stop that the gate
# moved aside. Neither the stage nor the moved record is an event.
newcase
row stage-result '세그먼트=re1' '스테이지=re1' '종류=implement' '실행 버전=1' '종단 부류=의도된 park' '런 종료 멈춤=마감'
row stage-result '세그먼트=re2' '스테이지=re2' '종류=review' '실행 버전=1' '종단 부류=의도된 park' '런 종료 멈춤=마감' '옮긴 중단 기록=halt/re2#1.md.run-ended'
halt 're2#1' gate-unanswerable
mv "$RD/halt/re2#1.md" "$RD/halt/re2#1.md.run-ended"
check "stage: an attempt the run's end stopped is no event" "$(stops)" ""

# The copy `gate_adoption_halt_carry` makes of an earlier run's record and its
# attachment, and the answer a seat writes beside a record, are not this run's
# halt records — even when the answer body quotes a `**분류**` line.
newcase
row stage-result '세그먼트=impl' '스테이지=impl' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'
halt 'impl#adopted-20261001-a1bbfcee' gate-unanswerable
halt 'impl#adopted-20261001-a1bbfcee.attach' precondition-failed
halt 'impl#2.answer' precondition-failed
check "halt: an adopted copy and attachments are no event" "$(stops)" ""

# Nor are the copies a re-kickoff's follow-up run makes: of the earlier run's
# approvals (`gate_chain_approval_import`) and of its open answer
# (`gate_chain_halt_import`). The stage they are keyed on completed here, and
# no attempt number of the copy's name can resolve them.
newcase
row stage-result '세그먼트=-' '스테이지=S2P' '종류=visual-publish' '실행 버전=1' '종단 부류=정상 완료'
halt 'S2P#approved-20261001-a1bbfcee-v' gate-unanswerable
halt 'S2P#approved-20261001-a1bbfcee-v-2' gate-unanswerable
halt 'S2P#approved-20261001-a1bbfcee-ds' gate-unanswerable
check "halt: the copies of an earlier run's approvals are no event" "$(stops)" ""
halt 'S2P#chained-20261001-a1bbfcee' gate-unanswerable
check "halt: the copy of an earlier run's carried answer is no event" "$(stops)" ""
halt 'S2P#2' gate-unanswerable
check "halt: a record of the run's own beside those copies is still one event" \
  "$(stops | grep -c '^halt/gate-unanswerable/')" "1"

# A routing shift's stop, in the shape `act --kind shift-halt` writes: the
# record under `halt/shift/<seg>#<n>.md` and one cone row anchored on the
# segment. Nothing else is written, so the record alone carries the wait.
shalt() {
  mkdir -p "$RD/halt/shift"
  printf '<!-- cc-pipeline-halt v1 -->\n**분류**: %s\n**관측 상세**: 자유 문면 precondition-failed 는 읽히지 않는다\n<!-- /cc-pipeline-halt v1 -->\n' "$2" > "$RD/halt/shift/$1.md"
  local site="${3:-병합 거절}"
  row blocked '대상=cc-cmds' '스코프=cone' '원인=막힘' "앵커 세그먼트=${1%%#*}" "사유=교대 정지 — $site" \
    '근거=재개할 수 없음' "중단 기록=$RD/halt/shift/$1.md" '기록 다이제스트=0' "자리=$site" '교대=1'
}
# The reach park a shift's own act writes: the gate launches a shift with no
# stage id, so the row carries `스테이지=-` and the segment acted on.
shiftpark() {
  row blocked '대상=cc-cmds' '스코프=act' '원인=막힘' '사유=도달 park' "도달 판정=$2" "세그먼트=$1" '스테이지=-'
}
newcase
row stage-result '세그먼트=s1' '스테이지=s1' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'
row segment 'id=s1' '상태=park'
shalt 's1#1' gate-unanswerable
shalt 'ghost#1' gate-unanswerable
printf '**분류**: freeze-mismatch\n' > "$RD/halt/shift/s1#1.md.answer.md"
out=$(stops)
has "shift halt: an unanswered record is an unbound gate-unanswerable" "$out" "$(ev 'halt/gate-unanswerable/implement' 비의도 - '원인 셀 미결합')"
has "shift halt: a segment with no stage folds the kind" "$out" "$(ev 'halt/gate-unanswerable/미분류' 비의도 - '원인 셀 미결합')"
hasnt "shift halt: the record explains its segment's park" "$out" "segment/park"
hasnt "shift halt: the seat's answer beside a record is no event" "$out" "freeze-mismatch"
check "shift halt: one line per unanswered record" "$(printf '%s\n' "$out" | grep -c '^halt/')" "2"
row '중단 답' "중단 기록=$RD/halt/shift/s1#1.md" '답=재시도'
row '중단 답' "중단 기록=$RD/halt/shift/ghost#1.md" '답=세그먼트 park'
check "shift halt: an answered record is no event" "$(stops | grep -c '^halt/')" "0"
row blocked '대상=cc-cmds' '스코프=cone' '원인=막힘' '앵커 세그먼트=ghost' \
  '사유=중단 답 라우팅 — ghost#1.md — 세그먼트 없음' "막힌 답 줄=$(grep -c '' "$LG")"
has "shift halt: a returned answer waits again" "$(stops)" "$(ev 'halt/gate-unanswerable/미분류' 비의도 - '원인 셀 미결합')"

# A shift stopped at `도달 거부` by its own act's reach park: the record is
# judged by that park's cell, as a stage halt is by its attempt's park.
newcase
for sk in s1:implement s2:review s3:audit s4:design s5:generic s6:split; do
  row stage-result "세그먼트=${sk%%:*}" "스테이지=${sk%%:*}" "종류=${sk#*:}" '실행 버전=1' '종단 부류=정상 완료'
  row segment "id=${sk%%:*}" '상태=실행중'
done
shiftpark s1 prod인가없음;  shalt 's1#1' gate-unanswerable '도달 거부'
shiftpark s2 신고등급한도;  shalt 's2#1' gate-unanswerable '도달 거부'
shiftpark s3 prod인가없음;  shalt 's3#1' gate-unanswerable
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=prod인가없음' '세그먼트=s4' '스테이지=s4#1'
shalt 's4#1' gate-unanswerable '도달 거부'
shalt 's5#1' gate-unanswerable '도달 거부'; shiftpark s5 prod인가없음
shiftpark s6 prod인가없음;  shiftpark s6 신고등급한도;  shalt 's6#1' gate-unanswerable '도달 거부'
out=$(stops)
has "shift halt: a four-cell shift park at 도달 거부 is intended" "$out" "$(ev 'halt/gate-unanswerable/implement' 의도 '사전 인가 밖')"
has "shift halt: another cell at 도달 거부 is reported without the marker" "$out" "$(ev 'halt/gate-unanswerable/review' 비의도)"
has "shift halt: a reach park binds no record of another site" "$out" "$(ev 'halt/gate-unanswerable/audit' 비의도 - '원인 셀 미결합')"
has "shift halt: a stage attempt's park binds no shift record" "$out" "$(ev 'halt/gate-unanswerable/design' 비의도 - '원인 셀 미결합')"
has "shift halt: a park after the stop binds nothing" "$out" "$(ev 'halt/gate-unanswerable/generic' 비의도 - '원인 셀 미결합')"
has "shift halt: the last shift park before the stop decides" "$out" "$(ev 'halt/gate-unanswerable/split' 비의도)"
check "shift halt: one line per record of the reach case" "$(printf '%s\n' "$out" | grep -c '^halt/')" "6"

# A stop the base move check wrote, on a segment key or on the target key
# `베이스-<별칭>`: the record carries the step line the gate's record writer
# prints, and no reach park precedes it. It is the intended wait on a person's
# judgment, not an unbound one.
bhalt() {
  mkdir -p "$RD/halt/shift"
  printf '<!-- cc-pipeline-halt v1 -->\n**분류**: gate-unanswerable\n**스텝**: 교대 정지 — %s\n**관측 상세**: 기지값=aaa / 지금=bbb\n<!-- /cc-pipeline-halt v1 -->\n' "$2" > "$RD/halt/shift/$1.md"
}
newcase
row stage-result '세그먼트=b1' '스테이지=b1' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'
row segment 'id=b1' '상태=실행중'
bhalt 'b1#1' '베이스 이동'
bhalt '베이스-cc-cmds#1' '베이스 이동'
row stage-result '세그먼트=b2' '스테이지=b2' '종류=review' '실행 버전=1' '종단 부류=정상 완료'
bhalt 'b2#1' '병합 거절'
out=$(stops)
has "shift halt: a base move stop of a segment is an intended wait" "$out" "$(ev 'halt/gate-unanswerable/implement' 의도 '사람 판단 대기')"
has "shift halt: a base move stop on the target key is an intended wait" "$out" "$(ev 'halt/gate-unanswerable/미분류' 의도 '사람 판단 대기')"
check "shift halt: only the other site's stop carries the unbound marker" "$(printf '%s\n' "$out" | grep -c '원인 셀 미결합')" "1"
has "shift halt: another site's step line stays unbound" "$out" "$(ev 'halt/gate-unanswerable/review' 비의도 - '원인 셀 미결합')"
hasnt "shift halt: an intended base move stop is no fix-site line" "$(stops --by-fix-site)" "halt/gate-unanswerable/implement"
row '중단 답' "중단 기록=$RD/halt/shift/b1#1.md" '선택지=재시도'
row '중단 답' "중단 기록=$RD/halt/shift/베이스-cc-cmds#1.md" '선택지=재시도'
check "shift halt: an answered base move stop is no event" "$(stops | grep -c '사람 판단 대기')" "0"

# A stage whose act the base move check stopped writes a `precondition-failed`
# record with no option beside the gate's record, pointing at it with
# `게이트 기록=<경로>` in `**관측 상세**` — the backtick before the path and the
# sentence's closing `.` are no part of it. That stage record is the same
# intended wait, not a defect the halt reporter files; a pointer at a record of
# another site, or at a path outside `halt/shift/`, does not make it one.
phalt() {
  printf '<!-- cc-pipeline-halt v1 -->\n**분류**: precondition-failed\n**스텝**: Step 3 — 베이스 이동 정지\n**관측 상세**: 게이트 기록=%s\n<!-- /cc-pipeline-halt v1 -->\n' "$2" > "$RD/halt/$1.md"
}
newcase
for sk in p1:implement p2:review p3:audit p4:design; do
  row stage-result "세그먼트=${sk%%:*}" "스테이지=${sk%%:*}" "종류=${sk#*:}" '실행 버전=1' '종단 부류=의도된 park'
  row segment "id=${sk%%:*}" '상태=실행중'
done
bhalt 'p1#1' '베이스 이동'
phalt 'p1#1' "\`$RD/halt/shift/p1#1.md\`."
bhalt 'p2#1' '병합 거절'
phalt 'p2#1' "$RD/halt/shift/p2#1.md"
phalt 'p3#1' "$RD/halt/p1#1.md"
bhalt '베이스-cc-cmds#1' '베이스 이동'
phalt 'p4#1' "$RD/halt/shift/베이스-cc-cmds#1.md"
out=$(stops)
has "stage halt: a pointer at the base move record is an intended wait" "$out" "$(ev 'halt/precondition-failed/implement' 의도 '사람 판단 대기')"
has "stage halt: a pointer at a target key base move record is an intended wait" "$out" "$(ev 'halt/precondition-failed/design' 의도 '사람 판단 대기')"
has "stage halt: a pointer at another site's record stays a defect" "$out" "$(ev 'halt/precondition-failed/review' 비의도)"
has "stage halt: a pointer outside halt/shift stays a defect" "$out" "$(ev 'halt/precondition-failed/audit' 비의도)"
check "stage halt: only the two stage records off the base move fold as defects" \
  "$(printf '%s\n' "$out" | grep -c '^halt/precondition-failed/.*비의도')" "2"
hasnt "stage halt: an intended base move stage halt is no fix-site line" "$(stops --by-fix-site)" "halt/precondition-failed/implement"

# --- cone ---------------------------------------------------------------------

# The row `gate_record_undecidable` writes: no anchor, the two segments in
# closed fields of their own.
undecidable() {
  row blocked '대상=cc-cmds' '스코프=cone' "원인=${3:-판정 불가}" "사유=조상 관계 판정 불가 $1→$2" \
    "구성원 세그먼트=$1" "후보 세그먼트=$2" "근거=워크트리 $1=/w/$1 · $2=/w/$2" \
    '관측=2026-10-02T00:00:00Z' '재개 명령=세그먼트 워크트리와 객체 DB 를 복구한 뒤 같은 앵커로 원뿔을 다시 기록하세요'
}
newcase
undecidable m1 c1
has "cone: unexplained undecidable cone" "$(stops)" "$(ev 'cone/판정 불가' 비의도)"
newcase
row stage-result '세그먼트=c1' '스테이지=c1' '종류=implement' '실행 버전=1' '종단 부류=크래시'
undecidable m1 c1
out=$(stops)
hasnt "cone: a stage event of the candidate explains the cone" "$out" "cone/"
has "cone: the explaining stage event stands" "$out" "$(ev 'stage/크래시/implement' 비의도)"
newcase
halt 'm1#1' precondition-failed
undecidable m1 c1
out=$(stops)
hasnt "cone: a halt of the member explains the cone" "$out" "cone/"
has "cone: the explaining halt stands" "$out" "$(ev 'halt/precondition-failed/미분류' 비의도)"
newcase
undecidable m1 c1
undecidable m1 c1 해소
check "cone: a later resolution of the same reason is no event" "$(stops)" ""

# --- writer pins: the fixtures above are the shapes the gate writes -----------

GATE="$ORCH/gate.sh"
check "pin: the undecidable writer names both segments in closed fields" \
  "$(sed -n '/^gate_record_undecidable() {/,/^}/p' "$GATE" | grep -cF '"구성원 세그먼트=$m" "후보 세그먼트=$s"')" "1"
check "pin: the undecidable writer writes no anchor" \
  "$(sed -n '/^gate_record_undecidable() {/,/^}/p' "$GATE" | grep -c '앵커 세그먼트')" "0"
check "pin: the deadline park anchors its cone row on the key" \
  "$(sed -n '/^gate_wait_deadline_park() {/,/^}/p' "$GATE" | grep -cF '"사유=마감 초과 — $key" \')" "1"
check "pin: the deadline park's anchor field" \
  "$(sed -n '/^gate_wait_deadline_park() {/,/^}/p' "$GATE" | grep -cF '"앵커 세그먼트=$key"')" "1"
check "pin: the adoption carry names its copy #adopted-" \
  "$(sed -n '/^gate_adoption_halt_carry() {/,/^}/p' "$GATE" | grep -cF '#adopted-$GATE_CARRY_SRC.md"')" "1"
check "pin: the adoption carry names its attachment .answer.md" \
  "$(sed -n '/^gate_adoption_halt_carry() {/,/^}/p' "$GATE" | grep -cF 'adst="${dst%.md}.answer.md"')" "1"
check "pin: the chain carry names its copy #chained-" \
  "$(sed -n '/^gate_chain_halt_import() {/,/^}/p' "$GATE" | grep -cF '#chained-$GATE_CARRY_SRC')" "1"
check "pin: the approval carry names its copy #approved-" \
  "$(sed -n '/^gate_chain_approval_import() {/,/^}/p' "$GATE" | grep -cF 'dst="$RUN_DIR/halt/$key#approved-$nsrc-$ab.md"')" "1"
check "pin: the shift halt record is <seg>#<n>.md under the shift halt directory" \
  "$( { grep -cF 'sdst="$sdir/$seg#$sn.md"' "$GATE" || true; } )" "1"
check "pin: the shift halt directory is the run's halt/shift" \
  "$(sed -n '/^gate_shift_halt_dir() {/,/^}/p' "$GATE" | grep -cF 'local d="$RUN_DIR/halt/shift"')" "1"
check "pin: the shift halt cone row names its record and its site" \
  "$( { grep -cF '"앵커 세그먼트=$seg" "사유=교대 정지 — $ssite" "근거=$sline" "중단 기록=$sdst" \' "$GATE" || true; } )" "3"
check "pin: the shift halt cone row carries the site field" \
  "$( { grep -cF '"기록 다이제스트=$sdig" "자리=$ssite" ${sord:+"교대=$sord"} ${sfx[@]+"${sfx[@]}"} || r=$?' "$GATE" || true; } )" "1"
check "pin: the shift halt record writer prints the site on the step line" \
  "$(sed -n '/^gate_shift_halt_write() {/,/^}/p' "$GATE" | grep -cF "printf '**스텝**: 교대 정지 — %s\n' \"\$ssite\"")" "1"
check "pin: the base move check writes its stops at site 베이스 이동" \
  "$( { grep -cF '"베이스-$al" '"'"'베이스 이동'"'" "$GATE" || true; } )" "4"
check "pin: the gate shift halt site table has the base move site" \
  "$(sed -n '/^gate_shift_halt_site_table() {/,/^}/p' "$GATE" | grep -c '^베이스 이동|없음|')" "1"
check "pin: the gate launches a shift with no stage id" \
  "$( { grep -cxF '  CC_PIPELINE_STAGE_ID= \' "$GATE" || true; } )" "1"
check "pin: a reach park with no stage id writes 스테이지=-" \
  "$( { grep -cF 'local _seg55="${CC_PIPELINE_SEGMENT:-$segment}" _stg="${CC_PIPELINE_STAGE_ID:--}"' "$GATE" || true; } )" "1"
check "pin: the shift halt site table has the reach refusal site" \
  "$(sed -n '/^gate_shift_halt_site_table() {/,/^}/p' "$GATE" | grep -c '^도달 거부|')" "1"
check "pin: the shift halt site table has the unstartable repair site, with no recommendation" \
  "$(sed -n '/^gate_shift_halt_site_table() {/,/^}/p' "$GATE" | grep -c '^master 수리 불가|없음|')" "1"
check "pin: the gate stamps a returned answer on a routing cone row" \
  "$( { grep -cF 'stamp=("막힌 답 줄=$sl")' "$GATE" || true; } )" "1"
check "pin: the gate writes the refusal end class" \
  "$( { grep -c "klass='거절 종료'" "$GATE" || true; } )" "1"

# --- run-end ------------------------------------------------------------------

newcase
row '자율 승인' 'kind=boundary' '결정=종료' '기준=B5'
row '자율 승인' 'kind=' '결정=act' '기준=무효화 종료'
out=$(stops)
has "run-end: B5" "$out" "$(ev 'run-end/B5' 비의도)"
has "run-end: invalidation end" "$out" "$(ev 'run-end/무효화 종료' 비의도)"

# --- shift and stage launch ---------------------------------------------------

newcase
row '자율 승인' 'kind=router-shift' '결정=결과' '근거=rc=127'
out=$(stops); has "shift: rc 127 is a launch precondition failure" "$out" "$(ev 'shift/기동 전제 실패' 비의도)"
newcase
row '자율 승인' 'kind=router-shift' '결정=결과' '근거=rc=1'
out=$(stops); has "shift: rc 1 is a death without handoff" "$out" "$(ev 'shift/handoff 없는 사망' 비의도)"
newcase
row '자율 승인' 'kind=router-shift' '결정=결과' '근거=rc=5'
row 승인 '승인 id=SHIFT-FLOOR-0a1b2c3d' '상태=대기' '절단점=경계'
out=$(stops)
hasnt "shift: rc 5 is no shift event" "$out" "shift/"
has "shift: rc 5 leaves the waiting floor approval to the approval class" "$out" "$(ev 'approval/경계/SHIFT-FLOOR' 비의도)"
newcase
row '자율 승인' 'kind=router-shift' '결정=결과' '근거=rc=1'
row handoff '교대=2' '사유=중단'
row '교대 기동' '서수=2' '사유=중단'
check "shift: a later shift launch resolves the death" "$(stops)" ""
newcase
row handoff '교대=2' '사유=중단'
check "handoff 중단 alone is no event" "$(stops)" ""

newcase
row stage-result '세그먼트=s1' '스테이지=s1' '종류=review' '실행 버전=1' '종단 부류=정상 완료'
row '자율 승인' 'kind=skill' '결정=act' '세그먼트=s1'
row '자율 승인' 'kind=skill' '결정=결과' '세그먼트=s1' '근거=rc=127'
has "stage-launch: rc 127 with no later launch" "$(stops)" "$(ev 'stage-launch/기동 전제 실패/review' 비의도)"
row '자율 승인' 'kind=skill' '결정=act' '세그먼트=s1'
check "stage-launch: a later launch of the segment resolves it" "$(stops)" ""

# --- park ---------------------------------------------------------------------

newcase
row segment 'id=p1' '상태=park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=CI실패' '세그먼트=p1' '스테이지=p1#1'
row segment 'id=p2' '상태=park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=prod인가없음' '세그먼트=p2' '스테이지=p2#1'
row segment 'id=p3' '상태=park'
row segment 'id=p4' '상태=park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=대상 미선언' '세그먼트=p4'
row segment 'id=p5' '상태=park'
row stage-result '세그먼트=p5' '스테이지=p5' '종류=design' '실행 버전=1' '종단 부류=공허한 성공'
row segment 'id=p6' '상태=park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=등급회귀' '세그먼트=p6' '스테이지=p6#1'
row segment 'id=p7' '상태=park'
row blocked '대상=x' '스코프=act' '원인=막힘' '사유=도달 park' '도달 판정=행값충돌' '세그먼트=p7' '스테이지=p7#1'
out=$(stops)
has "park: two disagreeing pre-authorization rows are a reportable cell, not 미분류" "$out" "$(ev 'park/행값충돌' 비의도)"
has "park: reportable cell" "$out" "$(ev 'park/CI실패' 비의도)"
has "park: four-cell park is intended" "$out" "$(ev 'park/prod인가없음' 의도 '사전 인가 밖')"
has "park: no explaining row falls back" "$out" "$(ev 'segment/park' 비의도)"
has "park: undeclared target" "$out" "$(ev 'park/대상 미선언' 비의도)"
has "park: a cell outside the table folds" "$out" "$(ev 'park/미분류' 비의도)"
has "park: the stage event stands for its segment" "$out" "$(ev 'stage/공허한 성공/design' 비의도)"
check "park: a segment with a stage event adds no park line" "$(printf '%s\n' "$out" | grep -c '^park/\|^segment/')" "6"

newcase
row segment 'id=s1' '상태=실행중'
row segment 'id=s2' '상태=리뷰중'
row segment 'id=s3' '상태=완료'
row segment 'id=s4' '상태=머지됨'
row '종료 절' 'id=E1' '상태=충족'
check "in-flight, finished and declared-end segments are no event" "$(stops)" ""

# --- intended waits and resolution --------------------------------------------

mkmanifest() { printf '# 파이프라인 런 매니페스트 — fx\n\n## 인가\n**비용 천장**: %s\n\n## 요소\n' "$1" > "$WORK/case$n_case/manifest.md"; }

newcase
row cost '누적 usd=25'
row 승인 '승인 id=B4-0a1b2c3d' '상태=대기' '절단점=경계'
mkmanifest 20
has "B4: a waiting B4 at or past the ceiling is intended" "$(stops --manifest "$WORK/case$n_case/manifest.md")" "$(ev 'approval/경계/B4' 의도 '비용 천장')"
mkmanifest 100
has "B4: a waiting B4 below the ceiling is reported" "$(stops --manifest "$WORK/case$n_case/manifest.md")" "$(ev 'approval/경계/B4' 비의도)"
has "B4: an unreadable manifest reports the wait" "$(stops --manifest "$WORK/case$n_case/none.md")" "$(ev 'approval/경계/B4' 비의도)"

newcase
row '자율 승인' 'kind=boundary' '결정=종료' '기준=B4'
has "B4: an end row is intended and not an open wait" "$(stops)" "$(ev 'run-end/B4' 의도 '비용 천장' '열린 대기 아님')"

newcase
row 승인 '승인 id=A-1' '상태=대기' '절단점=머지'
has "a ladder-cutpoint act approval is intended" "$(stops)" "$(ev 'approval/미분류' 의도 '사전 인가 밖')"

for opener in design implement 라우터 미상; do
  newcase
  row 승인 '승인 id=J-1' '상태=대기' '절단점=판단' "연 자리=$opener"
  if [ "$opener" = design ]; then
    has "judgment opened by design is intended" "$(stops)" "$(ev 'approval/판단' 의도 '설계 판단')"
  else
    has "judgment opened by $opener is reported" "$(stops)" "$(ev 'approval/판단' 비의도)"
  fi
done

for why in '자유 입력' '슬롯 부재'; do
  newcase
  row 승인 '승인 id=J-2' '상태=대기' '절단점=판단' '연 자리=미상'
  row 승인 '승인 id=J-2' '상태=대기' "처분 사유=$why"
  has "an approval answered by $why is intended" "$(stops)" "$(ev 'approval/판단' 의도 '자유 입력')"
done

newcase
row 승인 '승인 id=J-3' '상태=대기' '절단점=판단' '연 자리=미상'
row 승인 '승인 id=J-3' '상태=승인' '처분 사유=자동 해소'
check "a closed approval is no event" "$(stops)" ""

# --- fix sites ----------------------------------------------------------------

# A halt record whose `**관측 상세**` carries the given body verbatim.
halt_detail() { printf '<!-- cc-pipeline-halt v1 -->\n**분류**: %s\n**관측 상세**: %s\n<!-- /cc-pipeline-halt v1 -->\n' "$2" "$3" > "$RD/halt/$1.md"; }
byfix() { bash "$STOPS" "$LG" "$RD" --by-fix-site 2>&1; }
SIG='종료 코드·사후 프로브 불일치'

newcase
row segment 'id=t1' '상태=park' '적용=불명' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$SIG" '대상=al'
row segment 'id=t2' '상태=park'
row stage-result '세그먼트=h1' '스테이지=h1' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
halt_detail 'h1#1' precondition-failed '도구 실패 / 고칠 곳=런 / 고칠 곳 근거=bash: jq: command not found / 고칠 곳=외부 서비스'
row stage-result '세그먼트=h2' '스테이지=h2' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
halt_detail 'h2#1' precondition-failed '고칠 곳=외부 서비스 / 고칠 곳 근거=HTTP 503	from vendor'
row stage-result '세그먼트=h3' '스테이지=h3' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
halt_detail 'h3#1' precondition-failed '고칠 곳=아무데나'
out=$(byfix)
has "fix site: a gate-stamped park row is the target's" "$out" "대상 레포${T}게이트${T}segment/park${T}t1${T}$SIG"
has "fix site: a park with no field reads 판정 불가" "$out" "판정 불가${T}-${T}segment/park${T}t2${T}-"
has "fix site: the stage's part before its excerpt decides" "$out" "런${T}스테이지${T}halt/precondition-failed/implement${T}h1#1${T}bash: jq: command not found / 고칠 곳=외부 서비스"
has "fix site: a tab in the excerpt is one space" "$out" "외부 서비스${T}스테이지${T}halt/precondition-failed/implement${T}h2#1${T}HTTP 503 from vendor"
has "fix site: a value outside the closed set reads 판정 불가" "$out" "판정 불가${T}-${T}halt/precondition-failed/implement${T}h3#1${T}-"
check "fix site: every line has five columns" "$(printf '%s\n' "$out" | awk -F'\t' 'NF != 5' | wc -l | tr -d ' ')" "0"

# The park rows since the segment last left `park` decide, the last one carrying
# a field wins, and a judgment of an earlier park is not inherited.
newcase
row segment 'id=p1' '상태=park' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$SIG"
row segment 'id=p1' '상태=실행중'
row segment 'id=p1' '상태=park'
row segment 'id=p2' '상태=park' '고칠 곳=외부 서비스' '판정 주체=좌석' '판정 신호=관측 근거' '판정 근거=503'
row segment 'id=p2' '상태=park'
out=$(byfix)
has "fix site: a park after leaving park does not inherit" "$out" "판정 불가${T}-${T}segment/park${T}p1${T}-"
has "fix site: a later park without fields keeps the earlier park's" "$out" "외부 서비스${T}좌석${T}segment/park${T}p2${T}503"

# Two segments with the same signature stay two lines; intended events are left out.
newcase
row segment 'id=d1' '상태=park'
row segment 'id=d2' '상태=park'
row 승인 '승인 id=J-1' '상태=대기' '절단점=판단' '연 자리=design'
out=$(byfix)
check "fix site: one line per segment of the same signature" "$(printf '%s\n' "$out" | grep -c 'segment/park')" "2"
hasnt "fix site: an intended event is left out" "$out" "approval/판단"

# An answer of an earlier attempt's record does not judge the later stop.
newcase
row stage-result '세그먼트=q1' '스테이지=q1' '종류=implement' '실행 버전=1' '종단 부류=의도된 park'
row stage-result '세그먼트=q1' '스테이지=q1' '종류=implement' '실행 버전=2' '종단 부류=의도된 park'
halt_detail 'q1#2' precondition-failed '자유 문면'
row '중단 답' "중단 기록=$RD/halt/q1#1.md" '고칠 곳=외부 서비스' '판정 주체=좌석' '판정 신호=관측 근거' '판정 근거=old'
out=$(byfix)
has "fix site: an earlier attempt's answer is not applied" "$out" "판정 불가${T}-${T}halt/precondition-failed/implement${T}q1#2${T}-"
row '중단 답' "중단 기록=$RD/halt/q1#2.md" '고칠 곳=외부 서비스' '판정 주체=좌석' '판정 신호=관측 근거' '판정 근거=new'
has "fix site: the stop's own answer is applied" "$(byfix)" "외부 서비스${T}좌석${T}halt/precondition-failed/implement${T}q1#2${T}new"

# --- target stop, external hold and remeasure predicates ---------------------

pred() { bash "$STOPS" --predicate "$@" 2>/dev/null; }
newcase
row segment 'id=a1' '레포=o/r' '상태=park' '적용=불명' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$SIG" '대상=al'
check "target-stop: the park row holds the alias" "$(pred target-stop "$LG" al; echo "rc=$?")" "a1
rc=0"
check "target-stop: another alias is not held" "$(pred target-stop "$LG" other; echo "rc=$?")" "rc=1"
row blocked '대상=al' '세그먼트=a2' '스코프=act' '원인=막힘' '사유=대상 적용 정지 al' '재개 명령=-'
row segment 'id=a2' '상태=머지됨' '적용=대기'
has "act stop: a held target's act block is one event" "$(stops)" "$(ev 'act/대상 적용 정지' 비의도)"
has "act stop: the act stop is the target's to fix" "$(byfix)" "판정 불가${T}-${T}act/대상 적용 정지${T}a2${T}-"
row segment 'id=a1' '상태=완료' '적용=정산'
check "target-stop: a later 완료 row releases it" "$(pred target-stop "$LG" al; echo "rc=$?")" "rc=1"
hasnt "act stop: a released target's act block is no event" "$(stops)" "act/대상 적용 정지"

newcase
row segment 'id=b1' '상태=park' '적용=불명' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$SIG" '대상=al'
row '중단 답' '세그먼트=b1' "중단 기록=$RD/halt/shift/b1#1.md" '선택지=세그먼트 park' '답한 주체=사람'
check "target-stop: a person's 세그먼트 park answer releases it" "$(pred target-stop "$LG" al; echo "rc=$?")" "rc=1"

newcase
row segment 'id=c1' '상태=park' '적용=불명' '대상=al'
check "target-stop: an unknown row without the signal holds nothing" "$(pred target-stop "$LG" al; echo "rc=$?")" "rc=1"

newcase
row '중단 답' '세그먼트=e1' "중단 기록=$RD/halt/e1#1.md" '선택지=좌석 실행' '답한 주체=좌석' \
  '고칠 곳=외부 서비스' '판정 주체=좌석' '판정 신호=관측 근거' '판정 근거=503' '측정 등급=R2:검증불가(드리프트)' '라우팅=외부-보류'
check "external-hold: an answer alone holds nothing" "$(pred external-hold "$LG" e1; echo "rc=$?")" "rc=1"
row segment 'id=e1' '상태=park'
check "external-hold: the park after the answer holds" "$(pred external-hold "$LG" e1 >/dev/null; echo "rc=$?")" "rc=0"
check "remeasure: the same R-item is refused" "$(pred remeasure-refused "$LG" e1 R2 >/dev/null; echo "rc=$?")" "rc=0"
check "remeasure: another R-item is not" "$(pred remeasure-refused "$LG" e1 R3 >/dev/null; echo "rc=$?")" "rc=1"
row '한도 해제' '세그먼트=e1'
check "external-hold: a 한도 해제 row releases it" "$(pred external-hold "$LG" e1; echo "rc=$?")" "rc=1"

newcase
row '중단 답' '세그먼트=f1' "중단 기록=$RD/halt/f1#1.md" '선택지=좌석 실행' '답한 주체=좌석' '측정 등급=R2:검증불가(드리프트)' '라우팅=외부-보류'
row segment 'id=f1' '상태=park'
row '중단 답' '세그먼트=f1' "중단 기록=$RD/halt/f1#1.md" '선택지=재시도' '답한 주체=사람'
check "external-hold: a person's answer to the record releases it" "$(pred external-hold "$LG" f1; echo "rc=$?")" "rc=1"

# A record that offers no options is answered with one of two fixed labels.
# `세그먼트 park` is routed `원인-보류` and holds the segment as `외부-보류`
# does; the seat's `원인 해소 후 재개`, admitted by a matching confirmation,
# releases it.
newcase
row '중단 답' '세그먼트=g1' "중단 기록=$RD/halt/g1#1.md" '선택지=세그먼트 park' '답한 주체=사람' '라우팅=원인-보류'
check "external-hold: a 원인-보류 answer alone holds nothing" "$(pred external-hold "$LG" g1; echo "rc=$?")" "rc=1"
row segment 'id=g1' '상태=park'
check "external-hold: the park after a 원인-보류 answer holds" "$(pred external-hold "$LG" g1 >/dev/null; echo "rc=$?")" "rc=0"
row '중단 답' '세그먼트=g1' "중단 기록=$RD/halt/g1#2.md" '선택지=원인 해소 후 재개' '답한 주체=좌석' '근거 종류=해소 확인' '해소 확인=일치'
check "external-hold: a confirmed answer to another record does not release it" "$(pred external-hold "$LG" g1 >/dev/null; echo "rc=$?")" "rc=0"
row '중단 답' '세그먼트=g1' "중단 기록=$RD/halt/g1#1.md" '선택지=원인 해소 후 재개' '답한 주체=좌석' '근거 종류=해소 확인' '해소 확인=일치'
check "external-hold: the seat's confirmed answer to the record releases it" "$(pred external-hold "$LG" g1; echo "rc=$?")" "rc=1"
newcase
row '중단 답' '세그먼트=g2' "중단 기록=$RD/halt/g2#1.md" '선택지=재시도' '답한 주체=사람' '라우팅=재부착'
row segment 'id=g2' '상태=park'
check "external-hold: another route's park holds nothing" "$(pred external-hold "$LG" g2; echo "rc=$?")" "rc=1"

newcase
row segment 'id=b2' '상태=park' '적용=불명' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$SIG" '대상=al'
row '중단 답' '세그먼트=b2' "중단 기록=$RD/halt/b2#1.md" '선택지=세그먼트 park' '답한 주체=사람' '라우팅=원인-보류'
check "target-stop: the fixed 세그먼트 park answer releases it" "$(pred target-stop "$LG" al; echo "rc=$?")" "rc=1"

# The halt scan: a record with no option lines is a stop like any other, and
# a `Step 1 외부 선행 미충족` record is the intended wait `외부 대기`.
newcase
printf '<!-- cc-pipeline-halt v1 -->\n**분류**: gate-unanswerable\n**스텝**: Step 3 원인 대기\n**질문 문면**: 선택지 없는 정지\n**관측 상세**: 자유 문면\n<!-- /cc-pipeline-halt v1 -->\n' > "$RD/halt/n1#1.md"
has "halt: a record without options is a remaining stop" "$(stops)" "$(ev 'halt/gate-unanswerable/미분류' 비의도 - '원인 셀 미결합')"
newcase
printf '<!-- cc-pipeline-halt v1 -->\n**분류**: precondition-failed\n**스텝**: Step 1 외부 선행 미충족 — 다른 PR 의 머지\n**해소 확인 명령**: `gh pr view 12 --json state -q .state`\n**해소 기대 출력**: `MERGED`\n<!-- /cc-pipeline-halt v1 -->\n' > "$RD/halt/x1#1.md"
out=$(stops)
has "halt: an external precondition is the intended wait 외부 대기" "$out" "$(ev 'halt/precondition-failed/미분류' 의도 '외부 대기')"
hasnt "halt: an external precondition is not a defect" "$out" "비의도"
newcase
printf '<!-- cc-pipeline-halt v1 -->\n**분류**: precondition-failed\n**스텝**: Step 1 전제 확인 — Step 1 외부 선행 미충족 아님\n<!-- /cc-pipeline-halt v1 -->\n' > "$RD/halt/x2#1.md"
printf '<!-- cc-pipeline-halt v1 -->\n**분류**: tool-unavailable\n**스텝**: Step 1 외부 선행 미충족\n<!-- /cc-pipeline-halt v1 -->\n' > "$RD/halt/x3#1.md"
out=$(stops)
has "halt: another precondition step stays a defect" "$out" "$(ev 'halt/precondition-failed/미분류' 비의도)"
has "halt: the external step under another class stays a defect" "$out" "$(ev 'halt/tool-unavailable/미분류' 비의도)"
hasnt "halt: neither reads as 외부 대기" "$out" "외부 대기"
check "predicate: an unknown kind is a usage error" "$(pred nope "$LG" x; echo "rc=$?")" "rc=2"

# --- vocabulary pins ----------------------------------------------------------

check "pin: the act-stop table is the gate's act-stop reason prefix" \
  "$( { grep -cF "사유=$(bash "$STOPS" --vocab act-stop) \$alias" "$ORCH/gate.sh" || true; } | sed 's/^[1-9][0-9]*$/있음/')" "있음"
check "pin: the fix-site table is the gate's closed set" \
  "$(bash "$STOPS" --vocab fix-site | tr '\n' ',')" \
  "$(sed -n "/^readonly GATE_FIX_SITES='/,/'\$/p" "$ORCH/gate.sh" | sed "s/^readonly GATE_FIX_SITES='//; s/'\$//" | tr '\n' ',')"

table=$(bash "$STOPS" --vocab run-blocked)
missing=""
for lit in $( { grep -o 'record_blocked "[^"]*"' "$ORCH/watch.sh" || true; } | sed 's/^record_blocked "//; s/"$//' | tr ' ' '_'); do
  lit=$(printf '%s' "$lit" | tr '_' ' ')
  [ "$(printf '%s\n' "$table" | grep -cxF "$lit" || true)" -ge 1 ] || missing="$missing[$lit]"
done
n_watch=$(grep -c 'record_blocked "' "$ORCH/watch.sh" || true)
[ "$n_watch" -ge 3 ] && ok "pin: the watcher's record_blocked literals were found ($n_watch)" || bad "pin: watcher literals" "found $n_watch"
check "pin: every watcher record_blocked reason is in the classifier's table" "$missing" ""
missing=""
for lit in $( { grep -o 'rundir_refuse "[^"]*"' "$ORCH/run.sh" || true; } | sed 's/^rundir_refuse "//; s/"$//' | tr ' ' '_' | sort -u); do
  lit=$(printf '%s' "$lit" | tr '_' ' ')
  [ "$(printf '%s\n' "$table" | grep -cxF "$lit" || true)" -ge 1 ] || missing="$missing[$lit]"
done
n_run=$(grep -c 'rundir_refuse "' "$ORCH/run.sh" || true)
[ "$n_run" -ge 2 ] && ok "pin: the driver's rundir_refuse literals were found ($n_run)" || bad "pin: driver literals" "found $n_run"
check "pin: every driver rundir_refuse reason is in the classifier's table" "$missing" ""
check "pin: the kind table is the gate's STAGE_KINDS" \
  "$(bash "$STOPS" --vocab kinds | tr '\n' ' ' | sed 's/ $//')" \
  "$(sed -n 's/^readonly STAGE_KINDS="\(.*\)"$/\1/p' "$ORCH/gate.sh")"
check "pin: the cutpoint table is the driver's CUTPOINTS" \
  "$(bash "$STOPS" --vocab cutpoints | tr '\n' ' ' | sed 's/ $//')" \
  "$(sed -n 's/^readonly CUTPOINTS="\(.*\)"$/\1/p' "$ORCH/run.sh")"

# --- input boundary -----------------------------------------------------------

newcase
row stage-result '세그먼트=a' '스테이지=a' '종류=implement' '실행 버전=1' '종단 부류=크래시'
halt 'a#1' precondition-failed
printf '2026-10-02T00:00:00Z\t라이브니스 침묵\t명령\n' > "$RD/stall"
before=$(shasum -a 256 "$LG" "$RD/stall" "$RD/halt/a#1.md")
stops >/dev/null
check "boundary: the classifier writes nothing it reads" "$(shasum -a 256 "$LG" "$RD/stall" "$RD/halt/a#1.md")" "$before"
check "boundary: the classifier never calls gh" "$(wc -l < "$GH_LOG" | tr -d ' ')" "0"
check "boundary: a missing ledger is a usage error" "$(bash "$STOPS" "$WORK/nope.md" "$RD" >/dev/null 2>&1; echo $?)" "2"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
