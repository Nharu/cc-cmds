#!/usr/bin/env bash
# lint-autoadopt-vocabulary: self-skip
# Test the autopilot kickoff's reader of a previous run (orchestrator/rekick.sh).
#
# WHAT THIS SUITE IS FOR. A re-kickoff carries a stopped run's answers into a
# new run without asking them again, so every way it can go wrong is silent: a
# run it should not have picked is resumed under answers nobody gave this time,
# a check it skips lets a widened manifest through, and a step it removes on
# weak evidence is never run. So the fixtures here are real run files — a git
# repository, a manifest sealed with the driver's own digests, an authorization
# record the gate's own check reads, a run directory with a session index and
# lineage — and the verdicts are held against the driver and the gate rather
# than against copies of their rules written here.
#
# The gate's own decision whether it ended a run is asked in a separate `bash`
# that sources only the gate, and this suite asks the same function the same way
# and asserts the two agree. Every detection is bracketed by a hash over the
# previous run's files, its run directory and the session index: the helper
# writes nothing, and a gate path that did would show up here.
#
# The adoption cases — a new run taking over a previous run's segments, and the
# enforcement-surface approvals that ride along — are in
# scripts/test-rekick-adopt.sh. The seat's cases and the ones after them (12 on:
# the seat, lineage, ticket delivery, several runs in one session, urgency) are
# in scripts/test-rekick-part2.sh, so the two halves run side by side. The
# helpers all three files call are in tests/fixtures/rekick/common.sh.
#
# This file carries forbidden auto-adoption class literals on purpose (they are
# the question case), hence the self-skip line above.
#
# The session id is a fixture value and is never printed.
#
# Usage: bash scripts/test-rekick.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
RK="$ORCH/rekick.sh"
KD="$ORCH/kickoff-defaults.sh"
DRIVER="$ORCH/run.sh"
GATE_SH="$ORCH/gate.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-rekick-test.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)

# shellcheck source=tests/fixtures/rekick/common.sh
. "$repo_root/tests/fixtures/rekick/common.sh"

TAB=$(printf '\t')

# The pipeline's variables, the host's defaults and the host's session must not
# leak in: the first make every call a refusal, the other two make results
# depend on the machine.
for v in $(compgen -e | grep -E '^(CC_PIPELINE_|CC_CMDS_AUTOPILOT_DEFAULT)' || true); do
  unset "$v"
done
# The pipeline names again, in the one spelling the meta suite's leak census
# looks for in every gate-family suite.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
unset CLAUDE_CODE_SESSION_ID
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The dashboard server is off for the same reason: the gate's run-open branch
# starts one, and nothing in this suite stops it.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
HOME="$WORK/home"; mkdir -p "$HOME"
XDG_STATE_HOME="$WORK/state"; mkdir -p "$XDG_STATE_HOME"
XDG_CONFIG_HOME="$WORK/config"; mkdir -p "$XDG_CONFIG_HOME"
CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$WORK/no-such-defaults"
# The account directory the helper judges `플러그인 허용` rows by: a fixture one,
# so no call reads the host's own configuration directory.
CLAUDE_CONFIG_DIR="$WORK/claude"; mkdir -p "$CLAUDE_CONFIG_DIR"
export HOME XDG_STATE_HOME XDG_CONFIG_HOME CC_CMDS_AUTOPILOT_DEFAULTS_FILE CLAUDE_CONFIG_DIR
PA_N='notion@claude-plugins-official'; PA_O='figma@claude-plugins-official'
PA_IP="$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
# pa_acct [key…] — the fixture account's installed record holds these keys and
# `base@fixture`, so the account always reads at least one key.
pa_acct() {
  local k body='"base@fixture":[{"scope":"user"}]'
  for k in "$@"; do body="$body,\"$k\":[{\"scope\":\"user\"}]"; done
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
  printf '{"version":2,"plugins":{%s}}\n' "$body" > "$PA_IP"
}
# pa_broken — the installed record does not parse, so a key not read is `판정 불가`.
pa_broken() { mkdir -p "$CLAUDE_CONFIG_DIR/plugins"; printf '{' > "$PA_IP"; }

# The gate calls in the dispatch case launch a stage: the stage CLI, the host's
# stage-policy map and the metrics round are all inert for this process, as in
# the gate suite.
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/claude-noop"
cat > "$WORK/bin/metrics-noop" <<'METRICSNOOP'
#!/bin/sh
printf '%s\n' '{"fired":[],"close":[]}'
METRICSNOOP
cat > "$WORK/bin/claude-audit" <<'STUBAUDIT'
#!/usr/bin/env bash
printf '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.1,"session_id":"srk-audit","num_turns":1,"result":"이 명령은 여기서 종료합니다. 추가 리뷰 라운드는 없습니다."}\n'
exit 0
STUBAUDIT
chmod +x "$WORK/bin/claude-noop" "$WORK/bin/metrics-noop" "$WORK/bin/claude-audit"
export CC_CLAUDE_BIN="$WORK/bin/claude-noop"
export CC_GATE_STAGE_POLICY_SOURCES="$WORK/no-such-map"
export CC_METRICS_COLLECTOR="$WORK/bin/metrics-noop"
export CC_METRICS_FILING_FILE="$WORK/no-such-metrics-filing"

# shellcheck source=/dev/null
. "$repo_root/scripts/run-fixture.sh"
FX_PIDS=""
trap 'fx_reap; rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# Fixture repository — `<base>` is its top level, as for a real run.
# ---------------------------------------------------------------------------
REPO="$WORK/repo"
mkdir -p "$REPO"
( cd "$REPO" \
  && git init -q . \
  && git config user.email t@example.invalid \
  && git config user.name T \
  && mkdir -p docs/pipeline-run docs/pipeline-grant \
  && echo one > a.txt && git add -A && git commit -qm one ) >/dev/null 2>&1
( git init -q --bare "$WORK/remote.git" \
  && cd "$REPO" && git remote add origin "$WORK/remote.git" \
  && git branch -M main && git push -q origin main ) >/dev/null 2>&1
WT=$(cd "$REPO" && git rev-parse --show-toplevel)
CG=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir)
BASE="$WT"
if [ -z "$WT" ] || [ -z "$CG" ]; then bad "픽스처" "픽스처 레포를 세우지 못했다"; exit 1; fi

DOC='docs/rk-design.md'
DOC_OPEN='docs/rk-open.md'
printf '# 픽스처 설계\n\n**상태**: 동결됨\n\n## 합의된 아키텍처\n\n본문\n' > "$BASE/$DOC"
printf '# 픽스처 설계\n\n**상태**: 논의 중\n\n본문\n' > "$BASE/$DOC_OPEN"
printf '# 베이스 설계\n\n본문 하나\n' > "$BASE/docs/rk-base.md"
DOCSHA=$(sha "$BASE/$DOC")

INTENT='재킥오프 이어받기를 시험한다'
PLAN4='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["D1", "A1"] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["D1", "I1"] } ] }'
PLANBASE='{ "design_required": true, "design_scope": "base", "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S1", "skill": "split", "summary": "분할", "depends_on": ["A1"] } ] }'
KAT0='2026-10-01T00:00:00Z'
DL0='2030-01-01T09:00:00+09:00'

# gate_direct <id> — the gate's own end decision for that run, asked through
# the same definitions-only seam the helper uses.
gate_direct() {
  local id="$1" rd="$XDG_STATE_HOME/cc-cmds/run/$1"
  cp "$BASE/docs/pipeline-run/$id.plan.md" "$WORK/gd.plan.md"
  CC_GATE_SOURCE_ONLY=1 bash -c '
    g=$1; m=$2; rid=$3; rd=$4; led=$5; gr=$6; set --
    . "$g" >/dev/null 2>&1 || { echo 판정불가; exit 0; }
    set +e
    MANIFEST=$m; RUN_ID=$rid; RUN_DIR=$rd; LEDGER=$led; GRANT=$gr
    rc=0; gate_run_ended_ok skill - 2>/dev/null || rc=$?
    if [ "$rc" = 0 ]; then echo 안끝남; elif [ "$rc" = "$GATE_EXIT_RULE" ]; then echo 끝남; else echo 판정불가; fi
  ' _ "$GATE_SH" "$WORK/gd.plan.md" "$id" "$rd" "$BASE/docs/pipeline-run/$id.md" "$BASE/docs/pipeline-grant/$id.md" 2>/dev/null
}

# detect_case <label> <id> [arg] [gate id] — detect for that run's session, with
# the hash bracket and, when the verdict rests on the gate, the agreement check
# against the gate id's run (the session's run by default: the run the verdict
# names, when the argument picks another run of the session). Sets OUT.
detect_case() {
  local label="$1" id="$2" gid="${4:-$2}" before after verdict g
  before=$(src_sum "$id")
  OUT=$(rk_as "s-$id" detect --arg "${3:-}")
  after=$(src_sum "$id")
  check "$label: 판별 앞뒤로 원천 런 파일·런 디렉터리·색인이 같다" "$after" "$before"
  verdict=$(col "$OUT" 판정)
  if [ "$(col "$OUT" 갈래)" = "게이트 종료" ]; then
    g=$(gate_direct "$gid")
    check "$label: 게이트를 직접 물은 결과와 같다 (끝남)" "$g" "끝남"
  fi
  if [ "$(col "$OUT" 갈래)" = "대기 이어받기" ]; then
    g=$(gate_direct "$gid")
    check "$label: 게이트를 직접 물은 결과와 같다 (안끝남)" "$g" "안끝남"
  fi
  : "$verdict"
}

# ---------------------------------------------------------------------------
# 10. 거절 — 런 안에서는 어느 모드도 읽지 않는다
# ---------------------------------------------------------------------------
for var in CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID CC_PIPELINE_REENTRY; do
  for mode in 'detect --arg x' 'await --arg x --timeout 1' 'judge --prev X --base /x' 'verify --prev X --base /x' 'graph --prev X --base /x' \
              'render-manifest --prev X --base /x' 'render-manifest --auto --prev X --base /x' \
              'render-interview --prev X --base /x' 'hold --prev X --base /x' \
              'verify-subset a b' 'verify-subset --auto a b' \
              "adopt --prev X --base /x --expect-sha256 $(printf '%064d' 0)" \
              "adopt --auto --prev X --base /x --expect-sha256 $(printf '%064d' 0)"; do
    # shellcheck disable=SC2086
    out=$(cd "$WORK" && env "$var=x" "$BASH" "$RK" $mode 2>"$WORK/rk.err"); rc=$?
    check "10: $var 가 있으면 ${mode%% *} 는 3 으로 거부한다" "$rc" "3"
    check "10: $var 거부의 표준 출력은 비어 있다 (${mode%% *})" "$out" ""
  done
done
check "10: 거부의 표준 오류는 한 줄이다" "$(grep -c . "$WORK/rk.err")" "1"
out=$(rk 2>/dev/null); rc=$?
check "모드가 없으면 2" "$rc" "2"
check "용법 오류의 표준 출력은 비어 있다" "$out" ""
Z64=$(printf '%064d' 0)
for mode in 'detect --arg x' 'judge --prev RKX --base /x' 'verify --prev RKX --base /x' 'graph --prev RKX --base /x' \
            'render-interview --prev RKX --base /x'; do
  # shellcheck disable=SC2086
  out=$(rk $mode --auto); rc=$?
  check "10: ${mode%% *} 의 --auto 는 2 로 거부한다" "$rc" "2"
  has "10: ${mode%% *} 의 --auto 거부 문면은 쓰는 세 모드를 든다" "$(cat "$WORK/rk.err")" "--auto 는 render-manifest·verify-subset·adopt 에만 씁니다"
done
out=$(rk adopt --prev RKX --base /x --expect-sha256 "$Z64" --no-adopt); rc=$?
check "10: adopt 의 --no-adopt 는 2 로 거부한다" "$rc" "2"
has "10: --no-adopt 는 render-manifest 에만 쓴다" "$(cat "$WORK/rk.err")" "--no-adopt 는 render-manifest 에만 씁니다"
out=$(rk adopt --prev RKX --base /x); rc=$?
check "10: adopt 에 --expect-sha256 이 없으면 2" "$rc" "2"
out=$(rk adopt --base /x --expect-sha256 "$Z64"); rc=$?
check "10: adopt 에 --prev 가 없으면 2" "$rc" "2"
if grep -nE '^[^#]*\. "\$RK_DIR/gate\.sh"' "$RK" >/dev/null; then
  bad "게이트는 도우미 자신의 셸에 들여오지 않는다" "rekick.sh 가 gate.sh 를 직접 들여온다"
else
  ok "게이트는 도우미 자신의 셸에 들여오지 않는다"
fi
# The reason the gate child exists: a shell that already sourced the driver
# dies sourcing the gate, which sources the driver again.
( CC_ORCH_SOURCE_ONLY=1 . "$DRIVER" >/dev/null 2>&1; CC_GATE_SOURCE_ONLY=1 . "$GATE_SH" >/dev/null 2>&1; echo alive ) >"$WORK/twice.out" 2>/dev/null
if [ "$(cat "$WORK/twice.out")" != "alive" ]; then
  ok "run.sh 를 들여온 셸에서 gate.sh 를 들여오면 죽는다 (자식 프로세스가 필요한 이유)"
else
  bad "run.sh 를 들여온 셸에서 gate.sh 를 들여오면 죽는다" "살아남았다 — 따로 띄운 자식의 근거를 다시 볼 것"
fi

# ---------------------------------------------------------------------------
# 1. 판별 — 인자
# ---------------------------------------------------------------------------
mk_prev RKA; fx_done
for a in '' '다시' '다시 해줘' 'Resume.' "$INTENT"; do
  out=$(rk_as s-RKA detect --arg "$a")
  check "1: 인자 '$a' 는 재킥오프다" "$(col "$out" 판정)" "재킥오프"
done
check "1: 출력 머리는 cc-rekick v1 이다" "$(printf '%s\n' "$out" | sed -n '1p')" "cc-rekick v1"
check "1: 재킥오프 판정 행이 원천 id 를 싣는다" "$(col "$out" 판정 3)" "RKA"
out=$(rk_as s-RKA detect --arg '전혀 다른 일을 한다')
check "1: 다른 문장은 새 런이다" "$(col "$out" 판정)" "새 런"
has "1: 새 런 고지 줄이 있다" "$out" "다른 의도로 보고 새 런으로 시작합니다"

# ---------------------------------------------------------------------------
# 2. 찾기
# ---------------------------------------------------------------------------
out=$(rk_as s-RKA detect --arg '')
check "2: 작업 디렉터리가 원천 레포 밖이어도 ledger-path 로 base 를 찾는다" "$(col "$out" 판정 4)" "$BASE"
out=$(rk_as s-nobody detect --arg ''); rc=$?
check "2: 색인 파일이 없으면 없음이다" "$(col "$out" 판정)" "없음"
check "2: 없음도 0 으로 끝난다" "$rc" "0"
has "2: 없음 고지 줄" "$out" "처음 킥오프처럼 묻습니다"
out=$( ( cd "$WORK" && "$BASH" "$RK" detect --arg '' 2>/dev/null ) )
check "2: 세션 id 가 없으면 없음이다" "$(col "$out" 판정)" "없음"

# An older run with lineage, and a newer one in the index without lineage.
P_KAT='2026-09-01T00:00:00Z' mk_prev RKOLD; fx_done
P_KAT='2026-10-05T00:00:00Z' mk_prev RKNOLIN; fx_done
: > "$XDG_STATE_HOME/cc-cmds/run/RKNOLIN/session-lineage"
fx_session_index s-RKOLD RKNOLIN
out=$(rk_as s-RKOLD detect --arg '')
check "2: 색인에 있으나 계보에 없는 런은 고르지 않는다" "$(col "$out" 판정 3)" "RKOLD"

# The newest candidate is live: no fallback to an older one.
P_KAT='2026-10-06T00:00:00Z' mk_prev RKLIVE2; fx_stage_live I1
printf '%s\n' s-RKOLD >> "$FX_RUN_DIR/session-lineage"
fx_session_index s-RKOLD RKLIVE2
out=$(rk_as s-RKOLD detect --arg '')
check "2: 끝난 더 오래된 런은 후보에 오르지 않아 최신 런 하나로 판정한다" "$(col "$out" 판정)/$(col "$out" 판정 3)" "진행 중/RKLIVE2"
check "2: 끝난 더 오래된 런만 곁에 있으면 후보 줄이 없다" "$(cnt "$out" 후보)" "0"

# The newest candidate is live and an older one did not end: both are offered.
P_KAT='2026-10-10T00:00:00Z' mk_prev 20261020-00b0000a
P_KAT='2026-10-11T00:00:00Z' mk_prev 20261020-00b0000b; fx_stage_live I1
printf '%s\n' s-20261020-00b0000a >> "$FX_RUN_DIR/session-lineage"
fx_session_index s-20261020-00b0000a 20261020-00b0000b
out=$(rk_as s-20261020-00b0000a detect --arg '')
check "2: 최신이 살아 있고 더 오래된 런이 끝나지 않았으면 후보 2 다" "$(col "$out" 판정)/$(col "$out" 판정 3)" "후보/2"
check "2: 그 후보 줄은 최신·살아 있음, 그다음 대기다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "후보" { printf "%s/%s/%s ", $2, $3, $4 }')" \
  "20261020-00b0000b/최신/살아 있음 20261020-00b0000a/-/대기 "

# The newest candidate's ledger-path is missing or of another shape.
P_KAT='2026-09-01T00:00:00Z' mk_prev RKLP1; fx_done
P_KAT='2026-10-07T00:00:00Z' mk_prev RKLP2; fx_done
printf '%s\n' s-RKLP1 >> "$FX_RUN_DIR/session-lineage"
fx_session_index s-RKLP1 RKLP2
rm -f "$FX_RUN_DIR/ledger-path"
out=$(rk_as s-RKLP1 detect --arg '')
check "2: 최신 후보의 ledger-path 가 없으면 없음이고 물러서지 않는다" "$(col "$out" 판정)" "없음"
printf '%s\n' "$BASE/docs/pipeline-run/other.md" > "$FX_RUN_DIR/ledger-path"
out=$(rk_as s-RKLP1 detect --arg '')
check "2: 최신 후보의 ledger-path 가 그 id 의 꼴이 아니면 없음이다" "$(col "$out" 판정)" "없음"

# ---------------------------------------------------------------------------
# 3. 자격
# ---------------------------------------------------------------------------
mk_prev RKINV
fx_blocked '강제 표면 이동' 무효화
fx_approval AP-1 대기
detect_case "3 강제 표면 이동" RKINV
check "3: 강제 표면 이동 무효화 + 열린 승인은 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
check "3: 그 갈래는 강제 표면 이동 무효화다" "$(col "$OUT" 갈래)" "강제 표면 이동 무효화"
has "3: 무효화 굵은 줄" "$OUT" "집행 표면이 옮겨져 무효화됐습니다"

mk_prev RKINVSUB
fx_blocked '강제 표면 이동 비슷한 것' 무효화
detect_case "3 부분 문자열" RKINVSUB 다시
check "3: 사유가 강제 표면 이동을 부분 문자열로만 가지면 무효화 갈래가 아니고 멈춤 대기다" \
  "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"

mk_prev RKDONEPARK; fx_done
fx_blocked '세그먼트 정박' 막힘
detect_case "3 done + 정박" RKDONEPARK
check "3: done + 미해소 정박은 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
check "3: 종료 표시는 done 의 내용이다" "$(col "$OUT" '종료 표시')" "종단 — 픽스처"
has "3: 정박 굵은 줄이 건수와 사유를 싣는다" "$OUT" "남은 정박 1건(세그먼트 정박)"

mk_prev RKROW
fx_row '자율 승인' "결정=종료" "기준=비용 천장" "근거=100% 도달"
detect_case "3 종료 행" RKROW
check "3: done 없이 결정=종료 행만 있어도 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
has "3: 종료 행 갈래의 표시는 원장 종료 행을 든다 (괄호를 품은 표시를 자르지 않는다)" "$(col "$OUT" '종료 표시')" "(원장 종료 행 — 종단 표시는 수거됐습니다)"

P_DL='2026-01-01T00:00:00+09:00' mk_prev RKDL
fx_blocked '세그먼트 정박' 막힘
detect_case "3 마감 경과" RKDL
check "3: 진척 축 미선언 + 지난 ±HH:MM 마감은 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
has "3: 그 표시는 벽시계 마감 경과 (<값>) 이다" "$(col "$OUT" '종료 표시')" "벽시계 마감 경과 (2026-01-01T00:00:00+09:00)"
has "3: 마감 경과 원천의 정박 굵은 줄" "$OUT" "남은 정박 1건"
has "3: 종료 행 없이 마감 경과 표시로 끝난 원천은 끝 토큰이 마감이라 한도 문장을 싣는다" "$OUT" "같은 한도가 다시 바닥날 수 있습니다"

P_DL='2026-01-01T00:00:00+0900' mk_prev RKDLC
detect_case "3 마감 ±HHMM" RKDLC 다시
check "3: 같으나 마감이 ±HHMM 이면 끝나지 않은 멈춤 대기다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"
check "3: 게이트도 그 런을 끝내지 않았다" "$(gate_direct RKDLC)" "안끝남"

mk_prev RKQUIET
detect_case "3 조용한 종단" RKQUIET 다시
check "3: done 없는 조용한 종단은 멈춤 대기다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"
check "3: 대기 판정 행이 원천 id 와 원천 base 를 싣는다" "$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "RKQUIET/$BASE"
check "3: 대기의 갈래는 대기 이어받기다" "$(col "$OUT" 갈래)" "대기 이어받기"
has "3: 그 문면은 끝나지 않은 채 멈춰 있고 이어받는다고 한다" "$OUT" "이전 런 RKQUIET 은 끝나지 않은 채 멈춰 있습니다(멈춤) — 이 새 런이 이어받고, 원천 런은 이어받음으로 닫습니다"
hasnt "3: 멈춤 원인에는 한도 문장이 없다" "$OUT" "같은 한도"
check "3: 게이트도 그 런을 끝내지 않았다 (조용한 종단)" "$(gate_direct RKQUIET)" "안끝남"
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
detect_case "3 조용한 종단 + 충족" RKQUIET
check "3: 같으나 모든 절의 마지막 행이 충족이면 완료다" "$(col "$OUT" 판정)" "완료"

mk_prev RKSLICE
fx_row 'blocked' "대상=-" "스코프=run" "원인=무효화" "사유=슬라이스 선언이 레포 밖을 가리킵니다" "관측=-" \
  "재개 명령=설계 문서의 ## 구현 슬라이싱 을 고쳐 새 런으로 다시 킥오프 — 이 런의 동결 문서는 바뀌지 않습니다"
detect_case "3 슬라이싱 거절" RKSLICE 다시
check "3: 슬라이싱 거절 모양의 무효화는 멈춤 대기다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"
has "3: 그 문장은 끝나지 않은 채 멈춰 있다고 한다" "$OUT" "끝나지 않은 채 멈춰 있습니다(멈춤)"
has "3: 그 뒤에 재개 명령을 축자로 인용한다" "$OUT" "(이전 런이 남긴 재개 명령: 설계 문서의 ## 구현 슬라이싱 을 고쳐 새 런으로 다시 킥오프 — 이 런의 동결 문서는 바뀌지 않습니다)"
hasnt "3: 슬라이싱 거절은 승인 대기 문형이 아니다" "$OUT" "승인 대기"
check "3: 머리 문장이 인용보다 먼저 나온다" \
  "$(printf '%s\n' "$OUT" | grep -n -e '끝나지 않은 채' -e '재개 명령:' | cut -d: -f1 | tr '\n' ' ')" \
  "$(printf '%s\n' "$OUT" | grep -n -e '끝나지 않은 채' -e '재개 명령:' | cut -d: -f1 | sort -n | tr '\n' ' ')"
check "3: 머리 문장과 인용이 둘 다 있다 (순서 단언이 공허하지 않다)" \
  "$(printf '%s\n' "$OUT" | grep -c -e '끝나지 않은 채' -e '재개 명령:')" "2"

mk_prev RKAPPR
fx_approval AP-7 대기
detect_case "3 승인 대기" RKAPPR 다시
check "3: done 없는 승인 대기 정박은 승인 대기로 이어받는다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/승인 대기"
has "3: 열린 승인 줄이 건수와 질문 문면을 싣고 옮기지 않는다고 한다" "$OUT" "이전 런 RKAPPR 의 열린 승인 1건(픽스처)은 옮기지 않습니다"
hasnt "3: 새 런을 열 이유가 아니라는 거절 문장은 없다" "$OUT" "새 런을 열 이유가 아닙니다"
fx_row 'blocked' "대상=-" "스코프=run" "원인=무효화" "사유=다른 무효화" "관측=-" "재개 명령=새 런으로 다시 킥오프"
detect_case "3 승인 대기 + 재개 명령" RKAPPR 다시
has "3: 승인 대기 이어받기도 남은 재개 명령을 인용한다" "$OUT" "(이전 런이 남긴 재개 명령: 새 런으로 다시 킥오프)"
check "3: 이어받기의 마지막 줄은 처음부터 묻는 길이다" "$(printf '%s\n' "$OUT" | tail -n 1)" \
  "고지${TAB}이어받지 않고 처음부터 묻게 하려면 의도를 적어 다시 부르세요"

mk_prev RKLIVE; fx_stage_live I1; fx_done
detect_case "3 살아 있는 스테이지" RKLIVE
check "3: 살아 있는 스테이지가 있고 done 이 있으면 끝남 대기다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "끝남 대기/RKLIVE"
has "3: 그 문면은 끝났지만 아직 도는 프로세스가 있다고 한다" "$OUT" "이전 런 RKLIVE 은 끝났지만 아직 도는 프로세스가 있습니다 — 끝난 뒤 판정합니다"
has "3: 남은 프로세스 줄이 그 스테이지를 든다" "$OUT" "남은 프로세스${TAB}스테이지${TAB}I1"

mk_prev RKSHIFT; fx_done
wait_holder >/dev/null 2>&1 & spid=$!; FX_PIDS="$FX_PIDS$spid "
printf '%s\n%s\n' "$spid" "$(LC_ALL=C ps -o lstart= -p "$spid" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" > "$FX_RUN_DIR/shift.live"
detect_case "3 살아 있는 교대" RKSHIFT
check "3: 살아 있는 교대가 있고 done 이 있으면 끝남 대기다" "$(col "$OUT" 판정)" "끝남 대기"
has "3: 남은 프로세스 줄의 종류는 교대다" "$OUT" "남은 프로세스${TAB}교대${TAB}-"

mk_prev RKBROKEN
rm -f "$FX_LEDGER"; mkdir -p "$FX_LEDGER"
detect_case "3 깨진 원장" RKBROKEN
check "3: 원장 경로를 깨 둔 런은 이어받지 않고 진행 중이다" "$(col "$OUT" 판정)" "진행 중"
rmdir "$FX_LEDGER"; : > "$FX_LEDGER"

# A gate whose answer is neither 0 nor its own refusal, a gate that cannot be
# sourced, and a gate stub that does end the run — the last proves the copy is
# what is asked, and that a mark carrying brackets is not cut at one.
STUBORCH="$WORK/orch-stub"
cp -R "$ORCH" "$STUBORCH"
mk_prev RKSTUB; fx_done
rk_stub() { ( cd "$WORK" && CLAUDE_CODE_SESSION_ID=s-RKSTUB "$BASH" "$STUBORCH/rekick.sh" detect --arg '' 2>/dev/null ); }
printf 'GATE_EXIT_RULE=3\ngate_run_ended_ok() { return 5; }\ngate_check_grant() { return 0; }\n' > "$STUBORCH/gate.sh"
out=$(rk_stub)
check "3: 게이트 함수가 GATE_EXIT_RULE 밖의 비영을 내면 진행 중이다" "$(col "$out" 판정)" "진행 중"
has "3: 그 문면은 게이트에서 종료 여부를 판정하지 못했다고 한다" "$out" "게이트에서 종료 여부를 판정하지 못했습니다"
printf 'return 1\n' > "$STUBORCH/gate.sh"
check "3: 게이트 들여오기가 실패하면 진행 중이다" "$(col "$(rk_stub)" 판정)" "진행 중"
cat > "$STUBORCH/gate.sh" <<'GATESTUB'
GATE_EXIT_RULE=3
gate_run_ended_ok() {
  printf '%s\n' "x [run][warn] the run has already terminated (스텁 (괄호) 표시) — no new stage is launched. A stage already running goes to the end" >&2
  return 3
}
GATESTUB
out=$(rk_stub)
check "3: 스텁 게이트가 끝냈다고 하면 재킥오프다 (사본의 게이트를 묻는다)" "$(col "$out" 판정)" "재킥오프"
check "3: 표시는 고정 접두·접미 사이 전체다" "$(col "$out" '종료 표시')" "스텁 (괄호) 표시"

# ---------------------------------------------------------------------------
# 3b. 이어받기 — 끝나지 않았고 살아 있는 것이 없는 런, 원인별 고지, 닫기
# ---------------------------------------------------------------------------
# rekick.sh writes nothing, so the close the re-kickoff makes after it is called
# here directly, the way rekickoff.md item 7.8 calls it: the gate's own verb on
# the source manifest. What a close must leave is read off the source ledger.
end_rows() { { grep -F '`자율 승인`' "$BASE/docs/pipeline-run/$1.md" 2>/dev/null || true; } | { grep -F '| 결정=종료 |' || true; }; }
close_src() {  # close_src <id> <successor> — sets rc
  ( cd "$WT" && bash "$GATE_SH" end-abandoned --manifest "$BASE/docs/pipeline-run/$1.plan.md" \
      --cause 이어받음 --successor "$2" ) >"$WORK/close.out" 2>&1; rc=$?
}
# unanswered <id> — the driver's own count of that run's unanswered halt records.
unanswered() {
  ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 bash -c 'd="$1"; r="$2"; l="$3"; set --; . "$d" >/dev/null 2>&1; set +e; cc_unanswered_halts "$r" "$l"' \
      _ "$DRIVER" "$XDG_STATE_HOME/cc-cmds/run/$1" "$BASE/docs/pipeline-run/$1.md" 2>/dev/null )
}
# adopt_case <label> <id> <원인> — the source is adopted with that cause, then
# closed `이어받음`, after which detect reads it as gate-ended.
adopt_case() {
  local label="$1" id="$2" cause="$3" ends
  detect_case "$label" "$id" 다시
  check "$label: 판정은 대기이고 원인은 $cause 다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" '대기 원인')" "대기/$id/$cause"
  has "$label: 머리 굵은 줄이 원인을 싣는다" "$OUT" "이전 런 $id 은 끝나지 않은 채 멈춰 있습니다($cause)"
  close_src "$id" "RKSUCC-$id"
  ends=$(end_rows "$id")
  check "$label: 닫기는 0 으로 끝나고 종료 행 하나를 쓴다" "$rc/$(printf '%s' "$ends" | grep -c .)" "0/1"
  case "$ends" in
    *'| 재킥 원인=해당없음 | 종료 부류=이어받음 |'*"후계 런 RKSUCC-$id "*) ok "$label: 종료 행은 이어받음과 후계 런 id 를 싣는다" ;;
    *) bad "$label: 종료 행은 이어받음과 후계 런 id 를 싣는다" "$ends $(tail -2 "$WORK/close.out")" ;;
  esac
  OUT2=$(rk_as "s-$id" detect --arg '')
  check "$label: 닫은 뒤의 판별은 게이트 종료 재킥오프다" "$(col "$OUT2" 판정)/$(col "$OUT2" 갈래)" "재킥오프/게이트 종료"
  hasnt "$label: 이어받음으로 끝난 원천에는 한도 문장이 없다" "$OUT2" "같은 한도"
  check "$label: 원천 원장에 세그먼트 입양 행이 없다" \
    "$(grep -c '세그먼트 입양' "$BASE/docs/pipeline-run/$id.md" 2>/dev/null || true)" "0"
}
# arg_table <label> <id> <원인> — the argument decides adoption of an un-ended
# quiet run: an empty argument, a resume word or the intent verbatim holds it
# `진행 중` with its cause, a re-kickoff word adopts it `대기`. Nothing is closed
# either way, since detect writes nothing and no close follows a hold.
arg_table() {
  local label="$1" id="$2" cause="$3" a
  for a in '' '이어서' '재개' '계속' 'resume' 'Resume.' '재개해줘' "$INTENT"; do
    detect_case "$label 인자 '$a'" "$id" "$a"
    check "$label: 인자 '$a' 는 이어받지 않고 진행 중이며 원인을 싣는다" \
      "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" '대기 원인')" "진행 중/$id/$cause"
    has "$label: 인자 '$a' 의 고지는 재개로 보고 다시 로 이어받는 길을 든다" "$OUT" \
      "이전 런 $id 은 끝나지 않은 채 멈춰 있습니다($cause) — 이 호출은 재개로 보고 이어받지 않습니다"
    hasnt "$label: 인자 '$a' 에는 이어받는 머리 줄이 없다" "$OUT" "원천 런은 이어받음으로 닫습니다"
    hasnt "$label: 인자 '$a' 에는 한도 문장이 없다" "$OUT" "같은 한도"
  done
  for a in '다시' '재킥오프' '다시 킥오프' 'rekick' 'again' 'retry' 'Retry!' '다시 해줘'; do
    detect_case "$label 인자 '$a'" "$id" "$a"
    check "$label: 인자 '$a' 는 대기로 이어받는다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/$cause"
  done
  check "$label: 인자 표를 다 돈 뒤에도 원천에 종료 행이 없다" "$(end_rows "$id" | grep -c . || true)" "0"
  check "$label: 인자 표를 다 돈 뒤에도 게이트는 원천을 끝내지 않았다" "$(gate_direct "$id")" "안끝남"
}

# The #1281 shape: the shift handed off on a stop and a halt record waits.
mk_prev RKW1281
fx_row 'handoff' "교대=1" "사유=중단" "버린 선택지=-"
mkdir -p "$FX_RUN_DIR/halt/shift"
printf '# 정지\n' > "$FX_RUN_DIR/halt/I1#2.md"
printf '# 답\n' > "$FX_RUN_DIR/halt/I1#2.answer.md"
printf '# 정지\n' > "$FX_RUN_DIR/halt/I1#1.md"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/I1#1.md" "답=재수렴"
printf '# 정지\n' > "$FX_RUN_DIR/halt/shift/S1.md"
arg_table "3b 사람 대기" RKW1281 '사람 대기'
detect_case "3b 사람 대기 재개" RKW1281
has "3b 사람 대기 재개: 재개 고지가 답 없는 정지 기록을 나열한다" "$OUT" \
  "이전 런 RKW1281 의 답 없는 정지 기록 2건(I1#2.md, shift/S1.md)에 답하면 그 런이 이어집니다"
detect_case "3b 사람 대기" RKW1281 다시
has "3b 사람 대기: 답 없는 정지 기록을 이름으로 나열한다" "$OUT" \
  "이전 런 RKW1281 의 답 없는 정지 기록 2건(I1#2.md, shift/S1.md)은 옮기지 않습니다"
check "3b 사람 대기: 나열한 수가 cc_unanswered_halts 와 같다" \
  "$(printf '%s\n' "$OUT" | sed -n 's/.*답 없는 정지 기록 \([0-9][0-9]*\)건.*/\1/p')" "$(unanswered RKW1281)"
check "3b 사람 대기: 대조하는 수가 비어 있지 않다" "$(unanswered RKW1281)" "2"
hasnt "3b 사람 대기: 사람 대기에는 한도 문장이 없다" "$OUT" "같은 한도"
adopt_case "3b 사람 대기" RKW1281 '사람 대기'

# TP6 · TP7 — an answer the source carried over to the next run (an `이월` row
# names its `중단 답` line) is listed as coming over, and it is an answered
# record: it neither makes the run wait on a person nor counts as unanswered.
mk_prev RKWCARRY
fx_row 'handoff' "교대=1" "사유=중단" "버린 선택지=-"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/I1#1.md"
fx_row '중단 답' "세그먼트=I1" "중단 기록=$FX_RUN_DIR/halt/I1#1.md" "선택지=재수렴"
rk_def_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'blocked' "스코프=cone" "원인=막힘" "앵커 세그먼트=I1" "사유=중단 답 이월 — I1#1.md — 마감 전 자리 없음" \
  "근거=중단 답 줄 $rk_def_ln" "중단 답 줄=$rk_def_ln"
detect_case "TP6 이월 답 대기" RKWCARRY 다시
has "TP6 이월 답 대기: 이월된 답을 기록과 선택지로 나열한다" "$OUT" \
  "고지${TAB}이전 런 RKWCARRY 의 이월된 중단 답 1건(I1#1.md: 재수렴)은 이 새 런이 같은 스텝을 처음 파견할 때 운반으로 이어받습니다 — 다시 묻지 않습니다. 다만 그 전에 시안이 새로 만들어지면 화면 판정은 다시 묻습니다"
check "TP7 이월 답 대기: 원인은 사람 대기가 아니다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"
hasnt "TP7 이월 답 대기: 답 없는 정지 기록으로 나열하지 않는다" "$OUT" "답 없는 정지 기록"
check "TP7 이월 답 대기: cc_unanswered_halts 도 세지 않는다" "$(unanswered RKWCARRY)" "0"
detect_case "TP6 이월 답 재개" RKWCARRY 재개
has "TP6 이월 답 재개: 붙든 판별도 이월된 답을 나열한다" "$OUT" "이월된 중단 답 1건(I1#1.md: 재수렴)"
check "TP7 이월 답 재개: 붙든 판별의 원인도 사람 대기가 아니다" "$(col "$OUT" '대기 원인')" "멈춤"

# An ended source: the carried-over answer is named as coming over, and its
# `이월` block is not among the parks that do not.
mk_prev RKWCEND; fx_done
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=벽시계 마감" "재킥 원인=마감" "근거=마감 도달"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/A1#2.md"
fx_row '중단 답' "세그먼트=A1" "중단 기록=$FX_RUN_DIR/halt/A1#2.md" "선택지=adopt as a requirement"
rk_def_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'blocked' "스코프=cone" "원인=막힘" "앵커 세그먼트=A1" "사유=중단 답 이월 — A1#2.md — 관측=마감 경과" \
  "근거=중단 답 줄 $rk_def_ln" "중단 답 줄=$rk_def_ln"
detect_case "TP6 끝난 원천의 이월 답" RKWCEND
check "TP6 끝난 원천의 이월 답: 게이트 종료 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 갈래)" "재킥오프/게이트 종료"
has "TP6 끝난 원천의 이월 답: 이월된 답을 나열한다" "$OUT" \
  "이전 런 RKWCEND 의 이월된 중단 답 1건(A1#2.md: adopt as a requirement)은 이 새 런이 같은 스텝을 처음 파견할 때 운반으로 이어받습니다"
hasnt "TP6 끝난 원천의 이월 답: 이월 행은 넘어오지 않는 정박에 들지 않는다" "$OUT" "중단 답 이월 — A1#2.md"

# A source the deadline ended while a stage was running: that stage's row carries
# the park's class, and the record it wrote after the stop was moved aside. It
# asked nothing, so nothing of it comes over and nothing waits on a person.
mk_prev RKWSTOP; fx_done
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=벽시계 마감" "재킥 원인=마감" "근거=마감 도달"
fx_row 'stage-result' "세그먼트=A1" "스테이지=A1" "종류=implement" "실행 버전=2" "세션 id=s-a1" \
  "종단 부류=의도된 park" "런 종료 멈춤=마감" "옮긴 중단 기록=halt/A1#2.md.run-ended"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/A1#2.md.run-ended"
detect_case "3b 런 종료로 멈춘 스테이지" RKWSTOP
check "3b 런 종료로 멈춘 스테이지: 게이트 종료 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 갈래)" "재킥오프/게이트 종료"
hasnt "3b 런 종료로 멈춘 스테이지: 이월할 답으로 나열하지 않는다" "$OUT" "이월된 중단 답"
hasnt "3b 런 종료로 멈춘 스테이지: 답 없는 정지 기록으로 나열하지 않는다" "$OUT" "답 없는 정지 기록"
check "3b 런 종료로 멈춘 스테이지: cc_unanswered_halts 도 세지 않는다" "$(unanswered RKWSTOP)" "0"

# The stopped attempt was carrying a person's answer: its row names the answer in
# `답 운반`, so the answer comes over like one an `이월` row names.
mk_prev RKWSTOPC; fx_done
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=벽시계 마감" "재킥 원인=마감" "근거=마감 도달"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/A1#1.md"
fx_row '중단 답' "세그먼트=A1" "중단 기록=$FX_RUN_DIR/halt/A1#1.md" "선택지=적용"
rk_def_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'stage-result' "세그먼트=A1" "스테이지=A1" "종류=implement" "실행 버전=2" "세션 id=s-a1" \
  "종단 부류=의도된 park" "답 운반=$rk_def_ln" "런 종료 멈춤=마감"
detect_case "3b 답을 실은 채 멈춘 스테이지" RKWSTOPC
has "3b 답을 실은 채 멈춘 스테이지: 싣고 있던 답을 이월된 답으로 나열한다" "$OUT" \
  "이전 런 RKWSTOPC 의 이월된 중단 답 1건(A1#1.md: 적용)은 이 새 런이 같은 스텝을 처음 파견할 때 운반으로 이어받습니다"
printf '# 정지\n' > "$FX_RUN_DIR/halt/A1#2.md"
fx_row '중단 답' "세그먼트=A1" "중단 기록=$FX_RUN_DIR/halt/A1#2.md" "선택지=정리 후 재파견"
detect_case "3b 뒤에 다른 답이 선 멈춘 답" RKWSTOPC
hasnt "3b 뒤에 다른 답이 선 멈춘 답: 이어받지 않을 답을 이어받는다고 하지 않는다" "$OUT" "이월된 중단 답"

# A record whose last answer the routing shift handed back waits on a person
# again: the block the gate stamped with that answer's line names it, so the
# record is listed though a `중단 답` row names it. A person's new answer ends it.
mk_prev RKWRET
fx_row 'handoff' "교대=1" "사유=중단" "버린 선택지=-"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/R1#1.md"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/R1#1.md" "선택지=재수렴"
rk_ret_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'blocked' "스코프=cone" "원인=막힘" "앵커 세그먼트=R1" "사유=중단 답 라우팅 — R1#1.md — 갈래 없음" \
  "근거=중단 답 줄 $rk_ret_ln" "막힌 답 줄=$rk_ret_ln"
detect_case "3b 되돌려진 기록" RKWRET 다시
check "3b 되돌려진 기록: 판정은 대기이고 원인은 사람 대기다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/사람 대기"
has "3b 되돌려진 기록: 되돌려진 기록이 사람 대기로 나열된다" "$OUT" \
  "이전 런 RKWRET 의 답 없는 정지 기록 1건(R1#1.md)은 옮기지 않습니다"
check "3b 되돌려진 기록: cc_unanswered_halts 도 그 기록을 센다" "$(unanswered RKWRET)" "1"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/R1#1.md" "선택지=보류"
check "3b 되돌려진 기록: 사람의 새 답 뒤에는 세지 않는다" "$(unanswered RKWRET)" "0"

mk_prev RKWAP
fx_row '승인' "승인 id=AP-9" "상태=대기" "대상=-" "절단점=경계" "질문 문면=배포 창을 열까" "답변 문면=-" "해소 시각=-"
fx_row '승인' "승인 id=AP-8" "상태=대기" "대상=-" "절단점=경계" "답변 문면=-" "해소 시각=-"
arg_table "3b 승인 대기" RKWAP '승인 대기'
detect_case "3b 승인 대기 재개" RKWAP 재개
has "3b 승인 대기 재개: 재개 고지가 답하면 이어지는 열린 승인을 나열한다" "$OUT" \
  "이전 런 RKWAP 의 열린 승인 2건(AP-8, 배포 창을 열까)에 답하면 그 런이 이어집니다"
detect_case "3b 승인 대기" RKWAP 다시
has "3b 승인 대기: 열린 승인을 질문 문면으로, 없으면 id 로 나열한다" "$OUT" "열린 승인 2건(AP-8, 배포 창을 열까)은 옮기지 않습니다"
adopt_case "3b 승인 대기" RKWAP '승인 대기'
check "3b 승인 대기: 닫은 뒤에도 승인 행은 대기다" \
  "$( ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 bash -c 'd="$1"; l="$2"; set --; . "$d" >/dev/null 2>&1; cc_open_approval_rows "$l"' _ "$DRIVER" "$BASE/docs/pipeline-run/RKWAP.md" 2>/dev/null ) | grep -c .)" "2"

# A shift that had nothing left but waiting on a stage or a CI verdict hands off
# `사유=대기`; once that relay is gone the run is idle on nothing a limit holds,
# with or without the stage's result arriving after.
mk_prev RKWCI
fx_row 'handoff' "교대=1" "사유=대기" "버린 선택지=-" "CI 대기=S1"
detect_case "3b 스테이지·CI 대기 인계" RKWCI 다시
check "3b 스테이지·CI 대기 인계: 사유=대기 는 한도 대기가 아니라 멈춤이다" "$(col "$OUT" 판정)/$(col "$OUT" '대기 원인')" "대기/멈춤"
has "3b 스테이지·CI 대기 인계: 스테이지·CI 결과를 기다리며 끝났다고 한다" "$OUT" "마지막 교대는 스테이지·CI 결과를 기다리며 끝났고"
hasnt "3b 스테이지·CI 대기 인계: 한도 문장이 없다" "$OUT" "같은 한도"
hasnt "3b 스테이지·CI 대기 인계: 사용 한도를 기다렸다고 하지 않는다" "$OUT" "사용 한도"
fx_row 'stage-result' "세그먼트=S1" "스테이지=S1" "종류=implement" "종료 코드=0" "실행 버전=1" "종단 부류=정상 완료"
detect_case "3b 스테이지·CI 대기 인계 + 정상 완료" RKWCI 다시
check "3b 스테이지·CI 대기 인계 + 정상 완료: 여전히 멈춤이다" "$(col "$OUT" '대기 원인')" "멈춤"
hasnt "3b 스테이지·CI 대기 인계 + 정상 완료: 한도 문장이 없다" "$OUT" "같은 한도"
adopt_case "3b 스테이지·CI 대기 인계" RKWCI 멈춤

# A usage limit is read off a stage it cut, and released by either row.
mk_prev RKWLIM
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1" "종류=implement" "종료 코드=1" "실행 버전=1" "종단 부류=한도 종료"
detect_case "3b 한도 대기" RKWLIM 다시
has "3b 한도 대기: 한도 원인은 같은 한도 문장을 싣는다" "$OUT" "사용 한도를 기다리며 멈췄습니다 — 같은 한도가 다시 바닥날 수 있습니다"
adopt_case "3b 한도 대기" RKWLIM '한도 대기'

for rel in '한도 해제' '교대 기동'; do
  for kind in '한도 종료' '한도-형상 회수'; do
    id="RKWREL$(printf '%s%s' "$rel" "$kind" | shasum | cut -c1-6)"
    mk_prev "$id"
    fx_row 'stage-result' "세그먼트=I1" "스테이지=I1" "종류=implement" "종료 코드=1" "실행 버전=1" "종단 부류=$kind"
    detect_case "3b $kind" "$id" 다시
    check "3b $kind: 마지막 스테이지 결과가 $kind 이면 한도 대기다" "$(col "$OUT" '대기 원인')" "한도 대기"
    fx_row "$rel" "근거=픽스처" "기록 시각=2026-10-01T01:00:00Z"
    detect_case "3b $kind 뒤 $rel" "$id" 다시
    check "3b $kind 뒤 $rel: 풀린 한도는 멈춤이다" "$(col "$OUT" '대기 원인')" "멈춤"
    hasnt "3b $kind 뒤 $rel: 한도 문장이 없다" "$OUT" "같은 한도"
  done
done

# A limit-cut stage followed by a shift lost without a handoff: still the limit.
mk_prev RKWLNR
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1" "종류=implement" "종료 코드=1" "실행 버전=1" "종단 부류=한도 종료"
fx_row 'handoff' "교대=1" "사유=무기록" "버린 선택지=-"
detect_case "3b 한도 종료 뒤 무기록" RKWLNR 다시
check "3b 한도 종료 뒤 무기록: 한도가 무기록보다 앞선다" "$(col "$OUT" '대기 원인')" "한도 대기"

# An approval and a halt record together: the approval decides the cause, and
# both are listed.
mk_prev RKWBOTH
fx_row '승인' "승인 id=AP-3" "상태=대기" "대상=-" "절단점=경계" "질문 문면=둘 다 있다" "답변 문면=-" "해소 시각=-"
mkdir -p "$FX_RUN_DIR/halt"
printf '# 정지\n' > "$FX_RUN_DIR/halt/I1#1.md"
detect_case "3b 승인 + 정지 기록" RKWBOTH 다시
check "3b 승인 + 정지 기록: 원인은 승인 대기다" "$(col "$OUT" '대기 원인')" "승인 대기"
has "3b 승인 + 정지 기록: 열린 승인을 나열한다" "$OUT" "열린 승인 1건(둘 다 있다)은 옮기지 않습니다"
has "3b 승인 + 정지 기록: 답 없는 정지 기록도 나열한다" "$OUT" "답 없는 정지 기록 1건(I1#1.md)은 옮기지 않습니다"

mk_prev RKWSR2
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1" "종류=implement" "종료 코드=1" "실행 버전=1" "종단 부류=한도 종료 아님"
detect_case "3b 부분 문자열 종단 부류" RKWSR2 다시
check "3b 부분 문자열 종단 부류: 통 필드가 아니면 한도 대기가 아니다" "$(col "$OUT" '대기 원인')" "멈춤"

mk_prev RKWNR
fx_row 'handoff' "교대=1" "사유=무기록" "버린 선택지=-"
detect_case "3b 무기록" RKWNR 다시
has "3b 무기록: 인계 없이 끝났다고 한다" "$OUT" "마지막 교대가 인계 없이 끝났습니다"
hasnt "3b 무기록: 한도 문장이 없다" "$OUT" "같은 한도"
adopt_case "3b 무기록" RKWNR 무기록

mk_prev RKWQ
arg_table "3b 멈춤" RKWQ 멈춤
detect_case "3b 멈춤" RKWQ 다시
has "3b 멈춤: 기다리는 것 없이 멈췄다고 한다" "$OUT" "기다리는 것 없이 멈췄습니다"
adopt_case "3b 멈춤" RKWQ 멈춤

# A stage or CI wait whose relay is still alive is not adopted, even on a
# re-kickoff word, and the close the re-kickoff would make is refused for the
# same reason.
mk_prev RKWRELAY
fx_row 'handoff' "교대=1" "사유=대기" "버린 선택지=-" "CI 대기=S1"
wait_holder >/dev/null 2>&1 & rpid=$!; FX_PIDS="$FX_PIDS$rpid "
printf '%s\n%s\nrefreshed=%s\n' "$rpid" "$(LC_ALL=C ps -o lstart= -p "$rpid" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" "$(date -u +%s)" > "$FX_RUN_DIR/relay.live"
detect_case "3b 산 중계" RKWRELAY 다시
check "3b 산 중계: 살아 있는 중계가 있는 대기는 재킥 낱말에도 진행 중이다" "$(col "$OUT" 판정)" "진행 중"
has "3b 산 중계: 그 문면은 아직 돌고 있다고 한다" "$OUT" "아직 돌고 있습니다"
close_src RKWRELAY RKSUCC-RKWRELAY
check "3b 산 중계: 같은 런의 닫기도 거절되고 종료 행이 없다" "$rc/$(end_rows RKWRELAY | grep -c .)" "3/0"

mk_prev RKWWAIT
wait_holder >/dev/null 2>&1 & wpid=$!; FX_PIDS="$FX_PIDS$wpid "
printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:I1#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
  "$wpid" "$(LC_ALL=C ps -o lstart= -p "$wpid" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" "$(date -u +%s)" > "$FX_RUN_DIR/I1.waiting"
detect_case "3b 신선한 대기 스테이지" RKWWAIT 다시
check "3b 신선한 대기 스테이지: 진행 중이다" "$(col "$OUT" 판정)" "진행 중"

# An ended source that still holds an open person-decision approval and an
# unlanded segment: the approval is listed and left waiting, and the unlanded
# notice names why it is not adopted — this ledger holds no remote reading of
# the PR — byte for byte.
mk_prev RKWEND; fx_done
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=벽시계 마감" "재킥 원인=마감" "근거=마감 도달"
fx_row '승인' "승인 id=AP-H1" "상태=대기" "대상=-" "절단점=경계" "판단 부류=사람-결정" "질문 문면=스키마를 둘로 나눌까" "답변 문면=-" "해소 시각=-"
fx_row 'segment' "id=I1" "상태=리뷰" "워크트리=$FX_RUN_DIR" "PR=12"
detect_case "3b 끝난 원천의 열린 승인" RKWEND
check "3b 끝난 원천의 열린 승인: 게이트 종료 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 갈래)" "재킥오프/게이트 종료"
has "3b 끝난 원천의 열린 승인: 굵은 줄이 승인의 질문 문면을 싣는다" "$OUT" \
  "굵게${TAB}이전 런 RKWEND 의 열린 승인 1건(스키마를 둘로 나눌까)은 닫거나 옮기지 않습니다"
has "3b 끝난 원천의 열린 승인: 마감으로 끝난 원천은 한도 문장을 싣는다" "$OUT" "같은 한도가 다시 바닥날 수 있습니다"
check "3b 끝난 원천의 열린 승인: 머지되지 않은 작업 고지가 입양불가 사유를 바이트로 싣는다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 12)은 이어받지 않습니다(PR기록없음) — 새 런이 그 세그먼트를 다시 하고 옛 PR 은 그대로 둡니다")" "1"
check "3b 끝난 원천의 열린 승인: 승인 행은 판별 뒤에도 대기다" \
  "$( { grep -F '| 승인 id=AP-H1 |' "$BASE/docs/pipeline-run/RKWEND.md" || true; } | tail -n 1 | grep -c '| 상태=대기 |')" "1"
check "3b 끝난 원천의 열린 승인: 세그먼트 입양 행이 없다" "$(grep -c '세그먼트 입양' "$BASE/docs/pipeline-run/RKWEND.md" || true)" "0"

# An ended source whose end token is not a budget: the boundary sentence only.
mk_prev RKWDEF; fx_done
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=결함" "재킥 원인=결함" "근거=픽스처"
detect_case "3b 결함 종료" RKWDEF
has "3b 결함 종료: 경계 문장은 있다" "$OUT" "이전 런 RKWDEF 을 끝낸 경계는 같은 값으로 다시 주어집니다"
hasnt "3b 결함 종료: 예산 토큰이 아닌 끝에는 한도 문장이 없다" "$OUT" "같은 한도"
# The earliest ending row is the token, as the gate reads it: a later row does
# not turn a budget end into another.
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=마감" "재킥 원인=마감" "근거=나중 행"
detect_case "3b 결함 종료 + 나중 마감 행" RKWDEF
hasnt "3b 결함 종료 + 나중 마감 행: 끝 토큰은 첫 종료 행의 것이다" "$OUT" "같은 한도"

# ---------------------------------------------------------------------------
# 3c. 시각 승인 고지 — 재킥오프·대기 판정만 승인 뒤 문서 변경을 한 줄로 알린다
# ---------------------------------------------------------------------------
# The line is the sibling visual-check.sh `since-approval` output, verbatim, on a
# real sidecar of the fixture document: a document without a sidecar, or without
# an approval line or an earlier run's approval, gives no line, and no other
# verdict carries one.
VSC="$BASE/docs/visual/$(printf '%s' "${DOC%.md}" | tr '/' '-').md"
vsc_write() {  # vsc_write <digest|-> — the sidecar, with an approval line unless the digest is -
  mkdir -p "$(dirname "$VSC")"
  if [ "$1" = "-" ]; then
    printf '# 시각 사이드카\n\n**설계 문서 구속 다이제스트**: %s\n' "$(bash "$ORCH/visual-check.sh" binding "$BASE/$DOC")" > "$VSC"
  else
    printf '# 시각 사이드카\n\n**설계 문서 구속 다이제스트**: %s\n**구현 승인**: 2026-10-01T00:00:00Z\n' "$1" > "$VSC"
  fi
}
vnote() { printf '%s\n' "$1" | awk -F'\t' '$1 == "고지" && index($2, "승인 뒤 문서") == 1 { print $2 }'; }

mk_prev RKVW
detect_case "3c 사이드카 없음" RKVW 다시
check "3c: 사이드카가 없는 대기에는 승인 고지가 없다" "$(col "$OUT" 판정)/$(vnote "$OUT")" "대기/"
hasnt "3c: 해당 없음 은 고지로 나오지 않는다 (사이드카 없음)" "$OUT" "해당 없음"
vsc_write -
detect_case "3c 승인 줄 없음" RKVW 다시
hasnt "3c: 구현 승인 줄이 없는 사이드카의 해당 없음 도 고지로 나오지 않는다" "$OUT" "해당 없음"
check "3c: 그 대기에도 승인 고지가 없다" "$(vnote "$OUT")" ""
vsc_write "$(bash "$ORCH/visual-check.sh" binding "$BASE/$DOC")"
detect_case "3c 승인 뒤 변경 없음" RKVW 다시
check "3c: 승인한 다이제스트가 지금 문서와 같으면 대기가 변경 없음을 알린다" "$(vnote "$OUT")" "승인 뒤 문서 변경 없음"
check "3c: 그 고지는 since-approval 의 출력 그대로다" \
  "$(printf '%s\n' "$OUT" | grep -c "^고지${TAB}$(bash "$ORCH/visual-check.sh" since-approval "$BASE/$DOC")\$")" "1"
vsc_write "$Z64"
detect_case "3c 승인 뒤 바뀜" RKVW 다시
check "3c: 다이제스트가 다르고 구속 문면 사본이 없으면 비교 기준 없음을 알린다" "$(vnote "$OUT")" \
  "승인 뒤 문서 바뀜 — 비교 기준 없음, 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다"

mk_prev RKVE; fx_done
fx_blocked '세그먼트 정박' 막힘
detect_case "3c 재킥오프" RKVE
check "3c: 재킥오프 판정도 같은 고지를 싣는다" "$(col "$OUT" 판정)/$(vnote "$OUT")" \
  "재킥오프/승인 뒤 문서 바뀜 — 비교 기준 없음, 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다"

mk_prev RKVL; fx_stage_live I1
detect_case "3c 진행 중" RKVL
check "3c: 진행 중 판정에는 승인 고지가 없다" "$(col "$OUT" 판정)/$(vnote "$OUT")" "진행 중/"
mk_prev RKVC; fx_done
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
detect_case "3c 완료" RKVC
check "3c: 완료 판정에는 승인 고지가 없다" "$(col "$OUT" 판정)/$(vnote "$OUT")" "완료/"

# A person's screen approval the next run cannot bring in is one more line, and
# one it can is none. The record that approved is named by the sidecar's line.
anote() { printf '%s\n' "$1" | awk -F'\t' '$1 == "고지" && index($2, "승인(") { print $2 }'; }
av_src() {  # av_src <id> — an ended source whose publish step's 시각-판정 a person approved
  local r
  P_PLAN='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S2V", "skill": "visual", "summary": "시각", "depends_on": ["A1"] }, { "id": "S2P", "skill": "visual-publish", "summary": "시각 발행", "depends_on": ["S2V"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["A1", "S2V"] } ] }' \
    mk_prev "$1"
  fx_done
  fx_blocked '세그먼트 정박' 막힘
  mkdir -p "$FX_RUN_DIR/halt"
  r="$FX_RUN_DIR/halt/S2P#1.md"
  printf '%s\n' "<!-- cc-pipeline-halt v1; writer=visual-publish-unattended; reader=orchestrator; stage=S2P#1; run=$1 -->" \
    '**스킬**: visual-publish-unattended' '**스텝**: 시각-판정 — 화면 하나' '**분류**: gate-unanswerable' \
    '**질문 문면**: 픽스처' '**선택지**:' '- `승인` — 이 화면으로 구현한다' '- `거부` — 화면을 만들지 않는다' \
    '**선택지 리스크**: 픽스처' '<!-- /cc-pipeline-halt v1 -->' > "$r"
  fx_row 'stage-result' "세그먼트=-" "스테이지=S2P" "종류=visual-publish" "종료 코드=0" "실행 버전=1" "세션 id=sp1" "종단 부류=의도된 park"
  fx_row '중단 답' "세그먼트=S2P" "중단 기록=$r" "선택지=승인" "답한 주체=사람" "근거=픽스처" "기록 다이제스트=$(sha "$r")"
  fx_row 'stage-result' "세그먼트=-" "스테이지=S2P" "종류=visual-publish" "종료 코드=0" "실행 버전=2" "세션 id=sp2" "종단 부류=정상 완료"
}
printf '# 시각 사이드카\n\n**구현 승인**: 2026-10-01 — 입력 묶음 %s — 금지 목록 %s — 기계 검사 수용 없음 — 사람 답 S2P#1.md\n' "$Z64" "$Z64" > "$VSC"
av_src RKAVK
detect_case "3c 이월할 수 있는 승인" RKAVK
check "3c: 새 런이 들일 수 있는 승인만 있으면 승인 이월 고지가 없다" "$(col "$OUT" 판정)/$(anote "$OUT")" "재킥오프/"
av_src RKAVL; rm -f "$FX_RUN_DIR/halt/S2P#1.md"
detect_case "3c 원본 파일이 없는 승인" RKAVL
check "3c: 원본 파일이 없는 승인은 이어받지 못한다고 한 줄로 알린다" "$(col "$OUT" 판정)/$(anote "$OUT")" \
  "재킥오프/이전 런 RKAVL 의 시각-판정 승인(S2P#1.md)은 새 런으로 이어받지 못합니다 — 기록 파일 없음"
# Over a sidecar of per-screen lines each screen's record is asked on its own: a
# later record that can be brought in does not hide an older one that cannot.
printf '# 시각 사이드카\n\n### 화면 home\n**화면 승인**: 2026-10-01T00:00:00Z — 화면 입력 %s — 금지 목록 %s — 기계 검사 수용 없음 — 사람 답 S2P#1.md\n\n### 화면 detail\n**화면 승인**: 2026-10-01T00:00:00Z — 화면 입력 %s — 금지 목록 %s — 기계 검사 수용 없음 — 사람 답 S2P#3.md\n' \
  "$Z64" "$Z64" "$Z64" "$Z64" > "$VSC"
av_src RKAVM
sed -e 's/S2P#1/S2P#3/' -e 's/^\*\*스텝\*\*:.*$/&\
**대상 화면**: detail/' "$FX_RUN_DIR/halt/S2P#1.md" > "$FX_RUN_DIR/halt/S2P#3.md"
fx_row '중단 답' "세그먼트=S2P" "중단 기록=$FX_RUN_DIR/halt/S2P#3.md" "선택지=승인" "답한 주체=사람" "근거=픽스처" \
  "기록 다이제스트=$(sha "$FX_RUN_DIR/halt/S2P#3.md")"
rm -f "$FX_RUN_DIR/halt/S2P#1.md"
detect_case "3c 옛 화면 승인 기록만 없음" RKAVM
check "3c: 여러 번 나눠 물은 승인은 원본 파일이 없는 기록만 한 줄로 알린다" "$(col "$OUT" 판정)/$(anote "$OUT")" \
  "재킥오프/이전 런 RKAVM 의 시각-판정 승인(S2P#1.md)은 새 런으로 이어받지 못합니다 — 기록 파일 없음"
rm -f "$VSC"

# A sidecar with no approval line whose screens a person approved in the earlier
# run: the notice names that run and the screens when the document changed.
vcarry() { printf '%s\n' "$1" | awk -F'\t' '$1 == "고지" && index($2, " 의 화면 승인(") { print $2 }'; }
VURL='https://claude.ai/artifact/RKhomeaaaaaaaaaaaaaa1'
VCOPY="$BASE/docs/visual/binding/$(basename "$VSC" .md).txt"
cp "$BASE/$DOC" "$WORK/doc.keep"
VDIG=$(bash "$ORCH/visual-check.sh" pin "$BASE/$DOC")
printf '<div>home</div>\n' > "${VSC%.md}.home.html"
printf '# 시각 사이드카\n<!-- cc-visual v1; owner-doc=%s; -->\n\n**상태**: 발행됨\n**설계 문서 구속 다이제스트**: %s\n\n### 화면 home\n**아티팩트**: %s\n' \
  "$DOC" "$VDIG" "$VURL" > "$VSC"
: > "$WORK/v.scan"
VSB=$(bash "$ORCH/visual-check.sh" runtime-repin "$BASE/$DOC" --scan "$WORK/v.scan" | sed -n 's/^화면 묶음 sha256=//p')
# vrun <run id> <url> <bundle> — an earlier run whose visual publish record on that canvas a person approved.
vrun() {
  mk_prev "$1"
  mkdir -p "$FX_RUN_DIR/halt"
  printf '%s\n' '<!-- cc-pipeline-halt v1; writer=visual-publish-unattended; -->' '**스텝**: 시각-판정' "**질문 문면**: $2" \
    '**선택지**:' '- `승인` — 이 화면으로 구현한다' "**관측 상세**: 화면 묶음 sha256=$3" '<!-- /cc-pipeline-halt v1 -->' > "$FX_RUN_DIR/halt/S2P#1.md"
  fx_row '중단 답' "세그먼트=S2P" "중단 기록=$FX_RUN_DIR/halt/S2P#1.md" "선택지=승인" "답한 주체=사람" \
    "기록 다이제스트=$(sha "$FX_RUN_DIR/halt/S2P#1.md")" "근거=픽스처"
}
VTAIL='다음 시각 생성 단계가 재사용과 다시 생성을 묻습니다'
vrun RKVQ "$VURL" "$VSB"
detect_case "3c 이월 승인 · 문서 그대로" RKVQ 다시
check "3c: 이월 승인이 있어도 문서가 그대로면 고지가 없다" "$(vcarry "$OUT")" ""
mv "$VCOPY" "$WORK/v.copy"
detect_case "3c 이월 승인 · 사본만 없음" RKVQ 다시
check "3c: 문서가 그대로이고 구속 문면 사본만 없으면 고지가 없다" "$(vcarry "$OUT")" ""
sed 's/^본문$/본문 바뀜/' "$WORK/doc.keep" > "$BASE/$DOC"
detect_case "3c 이월 승인 · 바뀜 · 사본 없음" RKVQ 다시
check "3c: 문서가 바뀌고 사본이 없으면 비교 기준 없음을 적는다" "$(vcarry "$OUT")" \
  "이전 런 RKVQ 의 화면 승인(home) 뒤 설계 문서가 바뀌었습니다 (비교 기준 없음) — $VTAIL"
mv "$WORK/v.copy" "$VCOPY"
detect_case "3c 이월 승인 · 바뀜" RKVQ 다시
check "3c: 이월 승인 뒤 문서가 바뀌면 런과 화면과 줄 수를 알린다" "$(vcarry "$OUT")" \
  "이전 런 RKVQ 의 화면 승인(home) 뒤 설계 문서가 바뀌었습니다 (+1줄 -1줄) — $VTAIL"
check "3c: 그때 승인 줄 고지는 없다" "$(vnote "$OUT")" ""
printf '\n끝에 붙은 줄\n' >> "$FX_RUN_DIR/halt/S2P#1.md"
detect_case "3c 모름" RKVQ 다시
check "3c: 답한 뒤 바뀐 기록뿐이면(모름) 고지가 없다" "$(vcarry "$OUT")" ""
vrun RKVO "${VURL%1}2" "$Z64"
detect_case "3c 옛 시안" RKVO 다시
check "3c: 옛 시안의 승인이면 고지가 없다" "$(vcarry "$OUT")" ""
vrun RKVB "$VURL" "$VSB"
awk '{ print } /^본문$/ { print "" }' "$WORK/doc.keep" > "$BASE/$DOC"
detect_case "3c 빈 줄만 바뀜" RKVB 다시
check "3c: 빈 줄만 바뀌면 고지가 없다" "$(vcarry "$OUT")" ""
cp "$WORK/doc.keep" "$BASE/$DOC"
rm -f "$VSC" "$VCOPY" "${VSC%.md}.home.html"

# ---------------------------------------------------------------------------
# 3c-2. 계보 — 승인은 원천 뒤의 런에서도 찾고, 끊긴 고리는 한 줄로 알린다
# ---------------------------------------------------------------------------
# The approval's record file is gone in the run it was given in, so the notice
# names that run: a line means the search reached it, silence would not.
anc_note() { printf '%s\n' "$1" | awk -F'\t' '$1 == "고지" && (index($2, "승인(") || index($2, "계보를")) { printf "%s;", $2 }'; }
AV_MID='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S2V", "skill": "visual", "summary": "시각", "depends_on": ["A1"] }, { "id": "S2P", "skill": "visual-publish", "summary": "시각 발행", "depends_on": ["S2V"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["A1", "S2V"] } ] }'
av_mid() {  # av_mid <id> <earlier run> — an ended follow-up of that run with no judgment of its own
  P_PLAN="$AV_MID" P_EXTRA="- \`사전 인가\` | 이어받은 런=$2 | 매니페스트 sha256=$(sha "$BASE/docs/pipeline-run/$2.plan.md") | 인가 기록 sha256=$(sha "$BASE/docs/pipeline-grant/$2.md")" \
    mk_prev "$1"
  fx_done
  fx_blocked '세그먼트 정박' 막힘
}
printf '# 시각 사이드카\n\n**구현 승인**: 2026-10-01 — 입력 묶음 %s — 금지 목록 %s — 기계 검사 수용 없음 — 사람 답 S2P#1.md\n' "$Z64" "$Z64" > "$VSC"
av_src RKAN0; rm -f "$FX_RUN_DIR/halt/S2P#1.md"
anc=RKAN0
for i in 1 2 3 4 5 6 7 8; do av_mid "RKAN$i" "$anc"; anc="RKAN$i"; done
detect_case "3c-2 한 단" RKAN1
check "3c-2: 원천 앞 런의 승인을 들이지 못하면 승인을 준 런을 이름 댄다" "$(col "$OUT" 판정)/$(anc_note "$OUT")" \
  "재킥오프/이전 런 RKAN0 의 시각-판정 승인(S2P#1.md)은 새 런으로 이어받지 못합니다 — 기록 파일 없음;"
detect_case "3c-2 여덟 고리" RKAN7
check "3c-2: 새 런에서 여덟 고리 앞까지 찾는다" "$(anc_note "$OUT")" \
  "이전 런 RKAN0 의 시각-판정 승인(S2P#1.md)은 새 런으로 이어받지 못합니다 — 기록 파일 없음;"
detect_case "3c-2 아홉 고리" RKAN8
check "3c-2: 아홉 고리 앞은 상한 초과로 멈췄다고 부류마다 알린다" "$(anc_note "$OUT")" \
  "이전 런 RKAN1 앞의 계보를 따라가지 못해 시각-판정 승인을 더 찾지 않았습니다 — 계보 상한 초과;이전 런 RKAN1 앞의 계보를 따라가지 못해 디자인-시스템-판정 승인을 더 찾지 않았습니다 — 계보 상한 초과;"
printf '\n' >> "$BASE/docs/pipeline-run/RKAN0.plan.md"
detect_case "3c-2 해시 다름" RKAN1
check "3c-2: 앞 런의 매니페스트가 바뀌었으면 끊긴 계보를 알리고 재킥오프는 그대로다" "$(col "$OUT" 판정)/$(anc_note "$OUT")" \
  "재킥오프/이전 런 RKAN1 앞의 계보를 따라가지 못해 시각-판정 승인을 더 찾지 않았습니다 — 계보 해시 다름;이전 런 RKAN1 앞의 계보를 따라가지 못해 디자인-시스템-판정 승인을 더 찾지 않았습니다 — 계보 해시 다름;"
rm -f "$VSC"

# ---------------------------------------------------------------------------
# 3e. 후속 있음 — 이미 이어진 런의 재킥오프는 첫 검사에서 다시 열 런을 안내한다
# ---------------------------------------------------------------------------
FU_A=20261212-000000a1; FU_B=20261212-000000b1; FU_Z=20261212-000000c1
fu_mark() {  # fu_mark <run> <follow-up> — that run's commit marker
  mkdir -p "$XDG_STATE_HOME/cc-cmds/pace/successor/$1"
  printf '후속\t%s\n행위자\t사람\n세션\tp\n' "$2" > "$XDG_STATE_HOME/cc-cmds/pace/successor/$1/commit.1"
}
fu_started() { mk_prev "$1"; fx_row '교대 기동' "서수=1"; }  # fu_started <run> — a run that began
fu_out() { printf '%s/%s/%s/%s' "$(col "$OUT" 판정)" "$(col "$OUT" 판정 3)" "$(col "$OUT" 판정 4)" "$(col "$OUT" 고지)"; }

mk_prev "$FU_A"; fx_done
fx_blocked '세그먼트 정박' 막힘
fu_mark "$FU_A" "$FU_B"
detect_case "3e 기동되지 않은 후속" "$FU_A" "다시 $FU_A"
check "3e: 개설 표지만 있고 후속이 기동되지 않았으면 그대로 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
fu_started "$FU_B"
detect_case "3e 다른 세션의 후속" "$FU_A" "다시 $FU_A"
check "3e: 다시 열 런을 이 세션이 열지 않았으면 그 런을 연 세션을 안내한다" "$(fu_out)" \
  "후속 있음/$FU_A/$FU_B/런 $FU_A 의 후속 $FU_B 가 이미 기동됐습니다. 「다시 ${FU_B}」 으로 부르세요. 그 런을 연 세션에서 부르세요"
fx_session_index "s-$FU_A" "$FU_B"
detect_case "3e 한 단" "$FU_A" "다시 $FU_A"
check "3e: 후속이 기동됐으면 그 런을 다시 열라고 안내한다" "$(fu_out)" \
  "후속 있음/$FU_A/$FU_B/런 $FU_A 의 후속 $FU_B 가 이미 기동됐습니다. 「다시 ${FU_B}」 으로 부르세요"
check "3e: 그 안내는 머리·판정·고지 세 줄이고 0 으로 끝난다" \
  "$(printf '%s\n' "$OUT" | awk 'NF { n++ } END { print n + 0 }')/$(rk_as "s-$FU_A" detect --arg "다시 $FU_A" >/dev/null; printf '%s' "$?")" "3/0"
fu_mark "$FU_B" "$FU_Z"; fu_started "$FU_Z"
fx_session_index "s-$FU_A" "$FU_Z"
detect_case "3e 두 단" "$FU_A" "다시 $FU_A"
check "3e: 여러 단이면 바로 다음 후속과 마지막 런을 함께 이름 댄다" "$(fu_out)" \
  "후속 있음/$FU_A/$FU_Z/런 $FU_A 의 후속 $FU_B 가 이미 기동됐고 마지막으로 이어진 런은 $FU_Z 입니다. 「다시 ${FU_Z}」 으로 부르세요"

# A run that met every clause is still asked first whether it was carried on; a
# live one is not.
FU_C=20261212-000000a2
mk_prev "$FU_C"; fx_done
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
detect_case "3e 완료" "$FU_C" "다시 $FU_C"
check "3e 픽스처: 후속이 없는 이 런은 완료다 (아래가 공허하지 않다)" "$(col "$OUT" 판정)" "완료"
fu_mark "$FU_C" "$FU_B"
detect_case "3e 완료된 런의 후속" "$FU_C" "다시 $FU_C"
check "3e: 완료된 런도 후속이 기동됐으면 마지막 런을 안내한다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 4)" "후속 있음/$FU_Z"
FU_L=20261212-000000a3
mk_prev "$FU_L"; fx_stage_live I1
fu_mark "$FU_L" "$FU_B"
detect_case "3e 살아 있는 런" "$FU_L" "다시 $FU_L"
check "3e: 살아 있는 런은 후속이 있어도 진행 중이다" "$(col "$OUT" 판정)" "진행 중"

# ---------------------------------------------------------------------------
# 3d. 호스트 선점 — 계보 밖 세션의 judge 는 --claim 이 맞을 때만 L14 를 비킨다
# ---------------------------------------------------------------------------
# The host's judgment session is not in the source's lineage: it passes L14 only
# with the largest, unreleased claim on that source, written by the host for
# that very session and held by a live process.
mk_prev RKCL; fx_done
CLD="$WORK/pace/successor/RKCL"; mkdir -p "$CLD"
wait_holder >/dev/null 2>&1 & clpid=$!; FX_PIDS="$FX_PIDS$clpid "
CLFP=$(LC_ALL=C ps -o lstart= -p "$clpid" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')
# claim_file <n> <actor> <session> <pid> <fingerprint>
claim_file() {
  printf '행위자\t%s\n세션\t%s\npid\t%s\n지문\t%s\n시각\t2026-12-01T00:00:00Z\n' "$2" "$3" "$4" "$5" > "$CLD/claim.$1"
}
l14() { printf '%s\n' "$1" | awk -F'\t' '$1 == "금지선" && $2 == "L14" { n++ } END { print n + 0 }'; }
claim_file 1 호스트 s-HOST "$clpid" "$CLFP"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE")
check "3d: 계보 밖 세션은 --claim 없이 L14 다" "$(l14 "$out")" "1"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 맞는 호스트 선점이면 L14 가 없다" "$(l14 "$out")" "0"
out=$(rk_as s-OTHER judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 선점의 세션이 이 세션이 아니면 L14 다" "$(l14 "$out")" "1"
claim_file 1 좌석 s-HOST "$clpid" "$CLFP"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 행위자가 좌석인 선점은 L14 를 비키지 못한다" "$(l14 "$out")" "1"
claim_file 1 호스트 s-HOST 999999 "$CLFP"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 보유 프로세스가 죽은 선점은 L14 다" "$(l14 "$out")" "1"
claim_file 1 호스트 s-HOST "$clpid" "다른 지문"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 지문이 다른 선점(재사용된 pid)은 L14 다" "$(l14 "$out")" "1"
claim_file 1 호스트 s-HOST "$clpid" "$CLFP"
: > "$CLD/release.1"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 반납한 선점은 L14 다" "$(l14 "$out")" "1"
rm -f "$CLD/release.1"
claim_file 2 호스트 s-NEXT "$clpid" "$CLFP"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$CLD/claim.1")
check "3d: 가장 큰 번호가 아닌 선점은 L14 다" "$(l14 "$out")" "1"
rm -f "$CLD/claim.2"
mkdir -p "$WORK/pace/successor/RKOTHER"; cp "$CLD/claim.1" "$WORK/pace/successor/RKOTHER/claim.1"
out=$(rk_as s-HOST judge --prev RKCL --base "$BASE" --claim "$WORK/pace/successor/RKOTHER/claim.1")
check "3d: 다른 원천 런 디렉터리의 선점은 L14 다" "$(l14 "$out")" "1"
out=$(rk_as s-HOST detect --arg '' --claim "$CLD/claim.1"); rc=$?
check "3d: --claim 은 judge 에만 쓴다 — 다른 모드는 2" "$rc/$out" "2/"
has "3d: 그 거부 문면" "$(cat "$WORK/rk.err")" "--claim 은 judge 에만 씁니다"
kill "$clpid" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 4. 완료와 종료 절
# ---------------------------------------------------------------------------
P_EXTRA='- `종료 절` | id=C2 | 문면=둘째 절 | 근거 처분=런 안 사실' mk_prev RKC2; fx_done
fx_row '종료 절' "id=C1" "상태=충족" "근거=a"
fx_row '종료 절' "id=C2" "상태=충족" "근거=b"
detect_case "4 전부 충족 + done" RKC2
check "4: 모든 절의 마지막 행이 충족이면 게이트 종료가 있어도 완료다" "$(col "$OUT" 판정)" "완료"
check "4: 완료 고지는 두 줄이다" "$(cnt "$OUT" 고지)" "2"

mk_prev RKIMP; fx_done
fx_row '종료 절' "id=C1" "상태=충족" "근거=처음엔 됐다"
fx_row '종료 절' "id=C1" "상태=불가능" "근거=대상 레포에 쓸 수 없다\\n둘째 줄"
detect_case "4 불가능" RKIMP
check "4: 불가능 절이 있는 원천은 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
has "4: 불가능 굵은 줄이 근거의 첫 줄을 축자로 싣는다" "$OUT" "C1 를 불가능으로 끝냈습니다(대상 레포에 쓸 수 없다)"
hasnt "4: 근거의 둘째 줄은 싣지 않는다" "$OUT" "둘째 줄"
mk_prev RKIMP2; fx_done
fx_row '종료 절' "id=C1" "상태=불가능" "근거=처음엔 안 됐다"
fx_row '종료 절' "id=C1" "상태=충족" "근거=됐다"
detect_case "4 불가능 → 충족" RKIMP2
check "4: 불가능 → 충족 순서면 불가능 줄이 없고 완료다" "$(col "$OUT" 판정)" "완료"
P_EXTRA='- `종료 절` | id=C2 | 문면=둘째 절은 아침 보고서에서 읽는다' mk_prev RKHAND; fx_done
fx_row '종료 절' "id=C1" "상태=충족" "근거=a"
fx_row '종료 절' "id=C2" "상태=이관" "근거=종단 재료 픽스처"
detect_case "4 충족 + 이관" RKHAND
check "4: 이관한 절은 충족과 같이 세어 완료다" "$(col "$OUT" 판정)" "완료"
hasnt "4: 이관 절은 불가능·보류 굵은 줄을 내지 않는다" "$OUT" "C2 "

mk_prev RKHOLD
printf '%s\n' "질의 잔여 — 픽스처" > "$FX_RUN_DIR/done"
fx_row '종료 절' "id=C1" "상태=보류" "근거=사람의 답을 기다린다"
detect_case "4 보류" RKHOLD
check "4: 질의 잔여 + 보류 절 원천은 재킥오프다" "$(col "$OUT" 판정)" "재킥오프"
has "4: 보류 굵은 줄" "$OUT" "C1 는 보류(사람의 답 대기)로 끝났습니다"

mk_prev RKNOCL; fx_done
grep -v '^- `종료 절`' "$BASE/docs/pipeline-run/RKNOCL.plan.md" > "$WORK/nocl.md"
cp "$WORK/nocl.md" "$BASE/docs/pipeline-run/RKNOCL.plan.md"
detect_case "4 절 없음" RKNOCL
check "4: 종료 절 id 가 하나도 없는 원천은 완료가 아니다" "$(col "$OUT" 판정)" "재킥오프"

# ---------------------------------------------------------------------------
# 5. 무결성
# ---------------------------------------------------------------------------
mk_prev RKV; fx_done
out=$(rk verify --prev RKV --base "$BASE"); rc=$?
check "5: 깨끗한 원천의 verify 는 통과한다" "$rc/$(col "$out" 판정)" "0/통과"
check "5: verify 가 원천 매니페스트의 전체 sha256 을 낸다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')" "$(sha "$BASE/docs/pipeline-run/RKV.plan.md")"
check "5: verify 가 원천 인가 기록의 전체 sha256 을 낸다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')" "$(sha "$BASE/docs/pipeline-grant/RKV.md")"
check "5: verify 가 인터뷰 기록의 전체 sha256 을 낸다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "해시" && $2 == "인터뷰" { print $3 }')" "$(sha "$BASE/docs/pipeline-run/RKV.interview.md")"
check "5: 깨끗한 원천에는 질문 행이 없다" "$(cnt "$out" 질문)" "0"
check "5: 결정 수거 확정 줄이 없는 원천의 verify 는 그 값을 수동으로 낸다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "값" && $2 == "결정 수거 확정" { print $3 }')" "수동"

vfail() {  # vfail <label> <want check name>
  local o r
  o=$(rk verify --prev "$VID" --base "$BASE"); r=$?
  check "5: $1 — verify 는 1 로 실패한다" "$r/$(col "$o" 판정)" "1/실패"
  has "5: $1 — 실패한 검사 이름 $2 이 나온다" "$(col "$o" 판정 3)" "$2"
}
VID=RKV1; mk_prev RKV1
sed 's/^\*\*종료 지점\*\*: 픽스처가 끝나면$/**종료 지점**: 픽스처가 끝나몀/' "$BASE/docs/pipeline-run/RKV1.plan.md" > "$WORK/t.md"
cp "$WORK/t.md" "$BASE/docs/pipeline-run/RKV1.plan.md"
vfail "매니페스트 한 바이트 변조" 다이제스트
VID=RKV2; mk_prev RKV2; printf 'x' >> "$BASE/docs/pipeline-run/RKV2.interview.md"
vfail "인터뷰 기록 변조" 인터뷰
VID=RKV3; mk_prev RKV3; rm -f "$BASE/docs/pipeline-run/RKV3.interview.md"
vfail "인터뷰 행만 있고 파일 없음" 인터뷰
VID=RKV3B; P_NOIV=1 mk_prev RKV3B
vfail "인터뷰 파일만 있고 행 없음" 인터뷰
VID=RKV4; mk_prev RKV4
grep -v '^\*\*직렬 웨이브 고지\*\*' "$BASE/docs/pipeline-grant/RKV4.md" > "$WORK/t.md"; cp "$WORK/t.md" "$BASE/docs/pipeline-grant/RKV4.md"
vfail "인가 블록 필드 하나 누락" 인가
VID=RKV5; mk_prev RKV5
{ printf '\n'; grant_block OTHERRUN 머지; } >> "$BASE/docs/pipeline-grant/RKV5.md"
vfail "인가 기록에 다른 런의 블록" 인가
VID=RKV6; P_GCUT=커밋 mk_prev RKV6
vfail "대상 절단점이 권한 절단점을 넘음" 인가
VID=RKV7; mk_prev RKV7
sed 's/^\(<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=\)RKV7;/\1RKV7X;/' "$BASE/docs/pipeline-run/RKV7.plan.md" > "$WORK/t.md"
cp "$WORK/t.md" "$BASE/docs/pipeline-run/RKV7.plan.md"
vfail "머리 run-id 가 본문과 다름" 머리

OLDBASESHA=$(printf 'old' | shasum -a 256 | cut -d' ' -f1)
P_EXTRA="- \`베이스 설계\` | 문서=docs/rk-base.md | sha256=$OLDBASESHA | 티켓=T1" mk_prev RKVB; fx_done
out=$(rk verify --prev RKVB --base "$BASE"); rc=$?
check "5: 베이스 설계 해시가 달라진 원천은 실패가 아니다" "$rc/$(col "$out" 판정)" "0/통과"
check "5: 그 원천은 질문 하나를 낸다" "$(cnt "$out" 질문)/$(col "$out" 질문)" "1/베이스설계"
check "5: 질문이 지금 해시를 싣는다" "$(col "$out" 질문 5)" "$(sha "$BASE/docs/rk-base.md")"

# 리뷰어 런은 남의 PR 에 리뷰를 게시한 런이라 이어받지 않는다 — 네 읽기 모드가 모두 거절한다.
P_PLAN='{ "run_profile": "reviewer", "steps": [ { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": [] } ] }' mk_prev RKREV; fx_done
rv_got=""
for rv_mode in detect verify graph judge; do
  if [ "$rv_mode" = detect ]; then
    rk_as s-RKREV detect --arg '' >/dev/null; rc=$?
  else
    rk "$rv_mode" --prev RKREV --base "$BASE" >/dev/null; rc=$?
  fi
  rv_got="$rv_got$rv_mode=$rc/$(grep -c '리뷰어 런은 새 킥오프로 시작합니다' "$WORK/rk.err") "
done
check "5: 리뷰어 런 원천은 네 읽기 모드 모두 3 으로 거절된다" "$rv_got" "detect=3/1 verify=3/1 graph=3/1 judge=3/1 "
unset rv_got rv_mode

# ---------------------------------------------------------------------------
# 11. 검증 표류 — 지금 금지된 자동 채택 부류
# ---------------------------------------------------------------------------
P_AUTOADOPT='설계-골격' mk_prev RKAA; fx_done
out=$(rk verify --prev RKAA --base "$BASE")
check "11: 금지된 부류의 자동 채택 행은 질문 하나를 낸다" "$(cnt "$out" 질문)/$(col "$out" 질문)" "1/자동채택"
has "11: 질문이 그 행을 축자로 싣는다" "$(col "$out" 질문 3)" "판단 부류=설계-골격"
PMAA=$(sha "$BASE/docs/pipeline-run/RKAA.plan.md"); PGAA=$(sha "$BASE/docs/pipeline-grant/RKAA.md")
out=$(rk render-manifest --prev RKAA --base "$BASE" --run-id RKAA2 --kickoff-at 2026-10-10T00:00:00Z \
        --deadline 2030-01-01T00:00:00Z --expect-sha256 "$PMAA" --expect-grant-sha256 "$PGAA")
check "11: 그 행은 답 없이 빼지도 않는다" "$(printf '%s\n' "$out" | grep -c '판단 부류=설계-골격')" "1"

# ---------------------------------------------------------------------------
# 6. 그래프
# ---------------------------------------------------------------------------
P_KAT='2026-10-01T00:00:00Z' mk_prev RKG; fx_done
fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=크래시"
out=$(rk graph --prev RKG --base "$BASE"); rc=$?
check "6: graph 는 0 으로 끝난다" "$rc" "0"
check "6: 동결 문서 + 감사 정상 완료 + 해시 일치면 D1·A1 이 빠진다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "건너뜀" { print $2 }' | tr '\n' ' ')" "D1 A1 "
check "6: 감사 정상 완료 뒤 크래시 행이 와도 완료로 본다" "$(col "$out" 감사)" "뺌"
GPLAN=$(col "$out" 계획)
check "6: design_required 가 false 다" "$(printf '%s' "$GPLAN" | jq -r .design_required)" "false"
check "6: 구현 단계는 빠지지 않는다" "$(printf '%s' "$GPLAN" | jq -r '[.steps[].id] | join(",")')" "I1,R1"
check "6: 남은 단계의 depends_on 에서 지운 id 가 빠진다" "$(printf '%s' "$GPLAN" | jq -c '[.steps[].depends_on]')" '[[],["I1"]]'
check "6: entry_skill 이 남은 첫 단계다" "$(printf '%s' "$GPLAN" | jq -r .entry_skill)" "implement"
check "6: 문서 해시가 지금 문서다" "$(col "$out" 문서해시)" "$DOCSHA"
check "6: 그 빼기는 순수하다" "$(col "$out" 그래프)" "순수"

# Design and audit both removed: the driver still accepts what is drawn.
vg=$(rk verify --prev RKG --base "$BASE")
G_PM=$(printf '%s\n' "$vg" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
G_PG=$(printf '%s\n' "$vg" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
G_KAT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
G_DL=$("$BASH" "$KD" --carry "$BASE/docs/pipeline-run/RKG.plan.md" --kickoff-at "$G_KAT" --expect-sha256 "$G_PM" 2>/dev/null \
  | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
NM0="$BASE/docs/pipeline-run/RKN0.plan.md"
rk render-manifest --prev RKG --base "$BASE" --run-id RKN0 --kickoff-at "$G_KAT" --deadline "$G_DL" \
   --expect-sha256 "$G_PM" --expect-grant-sha256 "$G_PG" > "$NM0"
mf_check "$NM0"; rc=$?
if [ "$rc" = "0" ]; then ok "7: 설계와 감사를 지운 매니페스트가 check_manifest 를 통과한다 (R3)"
else bad "7: 설계와 감사를 지운 매니페스트가 check_manifest 를 통과한다 (R3)" "rc=$rc: $(tail -1 "$WORK/check.err")"; fi
check "7: 설계를 지우면 설계 문서 전체 sha256 줄이 지금 문서 해시로 들어간다" \
  "$(awk -F': ' '$1 == "**설계 문서 전체 sha256**" { print $2 }' "$NM0")" "$DOCSHA"

P_KAT='2026-10-01T00:00:00Z' mk_prev RKGH; fx_done
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$OLDBASESHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
out=$(rk graph --prev RKGH --base "$BASE")
check "6: 해시가 다르면 A1 이 남는다" "$(col "$out" 감사)" "남음"
check "6: 남은 A1 의 depends_on 은 비어 있다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "남음" && $2 == "A1" { print $4 }')" "-"
check "6: 판정할 수 없어 남긴 것은 바뀜이 아니다" "$(col "$out" 그래프)" "순수"

# An audit that asked for its skeletal re-convergence has not concluded, even
# over the same document bytes; a fresh audit after that re-convergence has.
P_KAT='2026-10-01T00:00:00Z' mk_prev RKGS; fx_done
fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "골격급=2" "재수렴 요청=예" "종단 부류=정상 완료"
out=$(rk graph --prev RKGS --base "$BASE")
check "6: 재수렴 요청=예 로 끝난 감사는 해시가 같아도 A1 이 남는다" "$(col "$out" 감사)" "남음"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=reconverge" "종단 부류=정상 완료"
out=$(rk graph --prev RKGS --base "$BASE")
check "6: 골격급 재수렴 뒤 새 감사가 없으면 A1 이 남는다" "$(col "$out" 감사)" "남음"
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "골격급=1" "재수렴 요청=아니오" "종단 부류=정상 완료"
out=$(rk graph --prev RKGS --base "$BASE")
check "6: 재수렴 뒤 재감사가 정상 완료하면 A1 이 빠진다" "$(col "$out" 감사)" "뺌"

P_PLAN="$PLANBASE" mk_prev RKGB; fx_done
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
out=$(rk graph --prev RKGB --base "$BASE")
check "6: base 그래프는 빼지 않는다" "$(cnt "$out" 건너뜀)/$(col "$out" 범위)" "0/base"

out=$(rk graph --prev RKG --base "$BASE" --accepted extra)
check "6: 받아들인 대상 추가가 있으면 바뀜이다" "$(col "$out" 그래프)" "바뀜"
mk_prev RKGT; fx_done
fx_row '대상 추가' "별칭=extra" "원격 슬러그=t/extra" "메인 워크트리=/x" "공통 git 디렉터리=/x/.git" "베이스 브랜치=main" "층=1" "발견 경로=/x" "기록 시각=-"
out=$(rk graph --prev RKGT --base "$BASE")
check "6: 원장의 대상 추가 행을 낸다" "$(col "$out" 대상추가)/$(col "$out" 대상추가 3)" "extra/t/extra"
out=$(rk graph --prev RKG --base "$BASE" --expect-sha256 "$OLDBASESHA" 2>/dev/null); rc=$?
check "6: 검증한 해시와 다르면 graph 는 1 이고 출력이 없다" "$rc/$out" "1/"

# ---------------------------------------------------------------------------
# 7·8. 쓰기와 완료 기준 — 변화 없는 원천에서 그리고, 검사하고, 기동한다
# ---------------------------------------------------------------------------
# The source keeps its audit step (its hash row does not match), so the new
# run's first step is a dispatch the gate can be asked about.
SRC=RKGH
PM="$BASE/docs/pipeline-run/$SRC.plan.md"; PG="$BASE/docs/pipeline-grant/$SRC.md"
SUM_BEFORE=$(src_sum "$SRC")
detect_case "8 인자 없이" "$SRC" ""
check "8: 같은 세션의 인자 없는 호출이 그 런을 재킥오프로 고르고 원천 base 를 낸다" \
  "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "재킥오프/$SRC/$BASE"
vout=$(rk verify --prev "$SRC" --base "$BASE")
PMSHA=$(printf '%s\n' "$vout" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGSHA=$(printf '%s\n' "$vout" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
gout=$(rk graph --prev "$SRC" --base "$BASE" --expect-sha256 "$PMSHA")
KAT1=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cout=$("$BASH" "$KD" --carry "$PM" --kickoff-at "$KAT1" --expect-sha256 "$PMSHA" 2>"$WORK/kd.err")
DL1=$(printf '%s\n' "$cout" | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
QROWS=$(( $(cnt "$vout" 질문) + $(cnt "$cout" 빈칸) + $(printf '%s\n' "$gout" | awk -F'\t' '$1 == "그래프" && $2 != "순수"' | grep -c . || true) ))
[ -n "$DL1" ] || QROWS=$((QROWS + 1))
check "8: 아무것도 달라지지 않은 원천에서 질문 행이 0이다" "$QROWS" "0"
NEW1=RKN1
NM1="$BASE/docs/pipeline-run/$NEW1.plan.md"
: > "$WORK/asked-empty"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id "$NEW1" --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-empty" > "$NM1"; rc=$?
check "7: render-manifest 는 0 으로 끝난다" "$rc" "0"
[ "$rc" = "0" ] || { tail -3 "$WORK/rk.err"; tail -3 "$WORK/kd.err"; printf '%s\n' "$vout" | grep -v '^해시'; } >&2
mf_check "$NM1"; rc=$?
if [ "$rc" = "0" ]; then ok "7: 설계를 지운 매니페스트가 check_manifest 를 통과한다 (R3)"
else bad "7: 설계를 지운 매니페스트가 check_manifest 를 통과한다 (R3)" "rc=$rc: $(tail -1 "$WORK/check.err")"; fi
td=$(drv "$NM1" canonical_targets | shasum -a 256 | cut -d' ' -f1)
bd=$(drv "$NM1" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
check "7: 초안의 두 다이제스트가 다시 유도한 값과 같다" \
  "$(grep -c "^\*\*대상 맵 다이제스트\*\*: $td$" "$NM1")/$(grep -c "^\*\*구속 다이제스트\*\*: $bd$" "$NM1")" "1/1"
hasnt "7: 설계를 지우면 로스터 행이 빠진다" "$(cat "$NM1")" '`설계 로스터`'
hasnt "7: 설계를 지우면 인터뷰 행이 빠진다" "$(cat "$NM1")" '인터뷰 기록='
check "7: 설계 문서 전체 sha256 이 지금 문서 해시다" "$(awk -F': ' '$1 == "**설계 문서 전체 sha256**" { print $2 }' "$NM1")" "$DOCSHA"
check "7: 출처 행이 정확히 하나이고 원천과 두 해시를 가리킨다" \
  "$(grep -c '^- `사전 인가` | 이어받은 런=' "$NM1")/$(grep -cF -- "- \`사전 인가\` | 이어받은 런=$SRC | 매니페스트 sha256=$PMSHA | 인가 기록 sha256=$PGSHA" "$NM1")" "1/1"
check "7: 머리와 본문이 새 run id 를 싣는다" \
  "$(drv "$NM1" manifest_header | sed -n 's/.*run-id=\([^;]*\);.*/\1/p')/$(awk -F': ' '$1 == "**런 id**" { print $2 }' "$NM1")" "$NEW1/$NEW1"
check "7: 사용자 확인 문면은 이번 호출의 말이다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$NM1")" "/cc-cmds:autopilot"
SCOPE_A1=$(cd "$WT" && CC_GATE_SOURCE_ONLY=1 bash -c 'g=$1; m=$2; set --; . "$g" >/dev/null 2>&1 || exit 9; set +e; MANIFEST=$m; gate_run_scope_step audit' _ "$GATE_SH" "$NM1" 2>/dev/null)
check "7: 지운 매니페스트에서 gate_run_scope_step audit 이 A1 을 낸다" "$SCOPE_A1" "A1"

# The interval, measured on the frozen values. The offset is taken off by hand:
# `%z` with `mktime` drops it on glibc and keeps it on macOS.
iv() { jq -rn --arg d "$1" --arg k "$2" '
  def e(s): s | capture("^(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?<z>Z|[+-][0-9]{2}:?[0-9]{2})$")
    | ((.t + "Z") | fromdateiso8601)
      - (if .z == "Z" then 0 else (.z | capture("^(?<s>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2})$")
          | ((.h | tonumber) * 3600 + (.m | tonumber) * 60) * (if .s == "-" then -1 else 1 end)) end);
  e($d) - e($k)'; }
IV0=$(iv "$DL0" "$KAT0")
# 2026-10-01T00:00:00Z to 2030-01-01T00:00:00Z is 1188 days; an empty IV0 would
# make both comparisons below pass on nothing.
check "8: 이전 간격을 시각으로 읽었다" "$IV0" "102643200"
check "8: 새 마감 − 새 킥오프 일시 = 이전 간격이다" \
  "$(iv "$(awk -F': ' '$1 == "**벽시계 마감**" { print $2 }' "$NM1")" "$(awk -F': ' '$1 == "**킥오프 일시**" { print $2 }' "$NM1")")" "$IV0"

# The new authorization block, as Step 6 makes it from the draft.
D_CONFIRM=$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$NM1")
grant_block "$NEW1" 머지 '픽스처가 끝나면' "$D_CONFIRM" "$DOCSHA" > "$WORK/g1.block"
out=$(rk verify-subset "$NM1" "$PM" --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-empty" --grant "$WORK/g1.block"); rc=$?
check "7: verify-subset 이 통과한다 (새 인가 블록 포함)" "$rc/$(col "$out" 판정)/$(col "$out" 판정 3)" "0/통과/"
check "7: 새 인가의 권한 절단점이 새 매니페스트의 런 최대 절단점과 같다" \
  "$(awk -F': ' '$1 == "**권한 절단점**" { print $2 }' "$WORK/g1.block")" "$(awk -F': ' '$1 == "**런 최대 절단점**" { print $2 }' "$NM1")"
check "8: 흐름 전후 원천 파일들의 sha256 이 같다" "$(src_sum "$SRC")" "$SUM_BEFORE"

# The real dispatch: plan, act and wait for the audit step of the new run.
write_grant "$NEW1" "$DOC" "$WORK/g1.block"
GSTATE="$WORK/gstate"; mkdir -p "$GSTATE"
AUDIT_P="/cc-cmds:design-audit-unattended $WT/$DOC"
( cd "$WT" && XDG_STATE_HOME="$GSTATE" bash "$GATE_SH" plan --manifest "$NM1" --kind skill --target rk --segment - \
    --cutpoint 커밋 --surface 워크트리쓰기 -- audit -p "$AUDIT_P" ) >"$WORK/plan.out" 2>&1; rc=$?
check "7: 새 런의 감사 파견 plan 이 통과한다 (R3)" "$rc" "0"
[ "$rc" = "0" ] || printf '%s\n' "$(grep -v '\[run\] ' "$WORK/plan.out" | tail -3)" >&2
H1=$(cd "$WT" && XDG_STATE_HOME="$GSTATE" bash "$GATE_SH" snapshot --manifest "$NM1" 2>/dev/null | jq -r .H)
( cd "$WT" && XDG_STATE_HOME="$GSTATE" CC_CLAUDE_BIN="$WORK/bin/claude-audit" bash "$GATE_SH" act --manifest "$NM1" \
    --kind skill --target rk --segment - --cutpoint 커밋 --surface 워크트리쓰기 --snapshot-digest "$H1" \
    --rationale x -- audit -p "$AUDIT_P" ) >"$WORK/act.out" 2>&1; rc=$?
check "7: 새 런의 감사 act --kind skill 이 허락된다 (R3)" "$rc" "0"
[ "$rc" = "0" ] || printf '%s\n' "$(grep -v '\[run\] ' "$WORK/act.out" | tail -3)" >&2
( cd "$WT" && XDG_STATE_HOME="$GSTATE" bash "$GATE_SH" wait --manifest "$NM1" --segment A1 --interval 1 --timeout 60 ) >/dev/null 2>&1
check "7: 감사 단계의 stage-result 행이 스테이지=A1 · 종류=audit 이다" \
  "$(grep -F '`stage-result`' "$BASE/docs/pipeline-run/$NEW1.md" 2>/dev/null | grep -cF '| 스테이지=A1 | 종류=audit |')" "1"
( cd "$WT" && git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | while IFS= read -r w; do
    [ "$w" = "$WT" ] || git worktree remove --force "$w" >/dev/null 2>&1
  done; git worktree prune >/dev/null 2>&1 )

# Chained: the new run is itself the source of the next one.
write_grant "$NEW1" "$DOC" "$WORK/g1.block"
PM1SHA=$(sha "$NM1"); PG1SHA=$(sha "$BASE/docs/pipeline-grant/$NEW1.md")
KAT2=$(date -u -v+1H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%SZ)
cout2=$("$BASH" "$KD" --carry "$NM1" --kickoff-at "$KAT2" --expect-sha256 "$PM1SHA" 2>/dev/null)
DL2=$(printf '%s\n' "$cout2" | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
NM2="$BASE/docs/pipeline-run/RKN2.plan.md"
rk render-manifest --prev "$NEW1" --base "$BASE" --run-id RKN2 --kickoff-at "$KAT2" --deadline "$DL2" \
   --expect-sha256 "$PM1SHA" --expect-grant-sha256 "$PG1SHA" > "$NM2"
check "8: 두 번 연쇄해도 간격이 같다" \
  "$(iv "$(awk -F': ' '$1 == "**벽시계 마감**" { print $2 }' "$NM2")" "$(awk -F': ' '$1 == "**킥오프 일시**" { print $2 }' "$NM2")")" "$IV0"
check "7: 두 번 연쇄에서도 출처 행은 하나이고 직접 원천을 가리킨다" \
  "$(grep -c '^- `사전 인가` | 이어받은 런=' "$NM2")/$(grep -c "^- \`사전 인가\` | 이어받은 런=$NEW1 |" "$NM2")" "1/1"
mf_check "$NM2"; rc=$?
check "7: 연쇄 초안도 check_manifest 를 통과한다" "$rc" "0"
out=$(rk verify-subset "$NM2" "$NM1" --expect-sha256 "$PM1SHA" --expect-grant-sha256 "$PG1SHA" --asked "$WORK/asked-empty"); rc=$?
check "7: 연쇄 초안도 verify-subset 을 통과한다" "$rc" "0"

# ---------------------------------------------------------------------------
# 9. 대조기 — 출처 행만 가진 매니페스트는 아무것도 인가하지 않는다
# ---------------------------------------------------------------------------
grep -v -e '^- `사전 인가` | 형태=' "$NM1" > "$WORK/prov-only.md"
check "9: 탐침 픽스처에 사전 인가 행은 출처 행 하나뿐이다" "$(grep -c '^- `사전 인가`' "$WORK/prov-only.md")" "1"
for argv in "git push origin main" "이어받은 런=$SRC""매니페스트 sha256=$PMSHA" "rm -rf /"; do
  p=$(GATE_PREAUTH_PROBE=1 GATE_MANIFEST="$WORK/prov-only.md" GATE_ARGV="$argv" GATE_SURFACE=외부상태변경 \
      sh "$ORCH/rules/사전-인가-대조.sh" 2>/dev/null)
  case "$p" in "P=0 "*) ok "9: 출처 행은 '$argv' 를 인가하지 않는다" ;; *) bad "9: 출처 행은 '$argv' 를 인가하지 않는다" "$p" ;; esac
done

# ---------------------------------------------------------------------------
# 7. verify-subset — 넓히지 않음 검사의 통과와 실패
# ---------------------------------------------------------------------------
# vs and vs_again are in tests/fixtures/rekick/common.sh: the seat cases of
# scripts/test-rekick-part2.sh call them too.
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
E="$WORK/asked-empty"
mod() {  # mod <out> <sed expr> — a draft variant of NM1
  sed "$2" "$NM1" > "$1"
}
mod "$WORK/v-dr.md" 's/"design_required": false/"design_required": true/'
vs "design_required=true 를 남긴 초안은 실패한다" 실패 "$WORK/v-dr.md" "$E" 설계
{ cat "$NM1"; printf -- '- `사전 인가` | 형태=gh pr | 사유=더한 행\n'; } > "$WORK/v-pa.md"
vs "원천에 없는 사전 인가 행을 5p 답 없이 더한 초안은 실패한다" 실패 "$WORK/v-pa.md" "$E" 행
printf '5p\t형태=gh pr | 사유=더한 행\n' > "$WORK/asked-5p"
vs "대상 추가 확인 없이 5p 가 있으면 실패한다" 실패 "$WORK/v-pa.md" "$WORK/asked-5p" 대상추가
vs_again "사용자 확인 문면에 없는 5p 답은 실패한다" 실패 확인문면
mod "$WORK/v-cut.md" 's/| 절단점=머지 |/| 절단점=배포 |/'
vs "덮는 답 없이 권한 필드가 바뀐 대상 행은 실패한다" 실패 "$WORK/v-cut.md" "$E" 대상
# 실행 준비·실행 복사는 실행 트리에서 무엇이 도는지를 정하므로 원천과 같아야 한다.
mod "$WORK/v-prep.md" 's/| 절단점=머지 |/| 절단점=머지 | 실행 준비=npm ci --no-audit |/'
vs "원천에 없던 실행 준비를 더한 대상 행은 실패한다" 실패 "$WORK/v-prep.md" "$E" 대상
mod "$WORK/v-copy.md" 's/| 절단점=머지 |/| 절단점=머지 | 실행 복사=.env |/'
vs "원천에 없던 실행 복사를 더한 대상 행은 실패한다" 실패 "$WORK/v-copy.md" "$E" 대상
mod "$WORK/v-cl.md" 's/| 문면=픽스처 절 |/| 문면=바뀐 절 |/'
vs "종료 절 행이 바뀐 초안은 실패한다" 실패 "$WORK/v-cl.md" "$E" 고정값
mod "$WORK/v-ap.md" 's/^\*\*적용 주체\*\*: (해당 없음)$/**적용 주체**: 사람/'
vs "적용 주체가 바뀐 초안은 실패한다" 실패 "$WORK/v-ap.md" "$E" 고정값
# 결정 수거 확정 — 줄이 없는 원천은 수동으로 읽혀, 이어받는 값은 수동뿐이다.
dc_draft() {  # dc_draft <out> <값> — NM1 의 미선언 상황 처분 줄 뒤에 결정 수거 확정 줄
  awk -v v="$2" '{ print } /^\*\*미선언 상황 처분\*\*: / { print "**결정 수거 확정**: " v }' "$NM1" > "$1"
}
dc_draft "$WORK/v-dca.md" 자동
dc_draft "$WORK/v-dcm.md" 수동
check "7: 결정 수거 확정 줄을 하나씩 더한 초안을 만들었다" \
  "$(grep -c '^\*\*결정 수거 확정\*\*: 자동$' "$WORK/v-dca.md")/$(grep -c '^\*\*결정 수거 확정\*\*: 수동$' "$WORK/v-dcm.md")" "1/1"
vs "줄이 없는 원천에 결정 수거 확정 자동을 더한 초안은 실패한다" 실패 "$WORK/v-dca.md" "$E" 고정값
vs "줄이 없는 원천에 결정 수거 확정 수동을 적은 초안은 통과한다" 통과 "$WORK/v-dcm.md" "$E"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$E" \
   --set '런:decision-confirm=자동' > "$WORK/v-dcset.md"; rc=$?
check "7: --set 런:decision-confirm=자동 은 거부된다" "$([ "$rc" != 0 ] && echo 거부)" "거부"
has "7: 그 거부는 수동으로 읽힌 원천을 든다" "$(cat "$WORK/rk.err")" "수동으로 읽혔으므로"
unset -f dc_draft
mod "$WORK/v-dep.md" 's/"depends_on": \[\]/"depends_on": ["D1"]/'
vs "지운 id 를 가리키는 depends_on 은 실패한다" 실패 "$WORK/v-dep.md" "$E" 의존
{ cat "$NM1"; printf -- '- `사전 인가` | 이어받은 런=%s | 매니페스트 sha256=%s | 인가 기록 sha256=%s\n' "$SRC" "$PMSHA" "$PGSHA"; } > "$WORK/v-prov2.md"
vs "출처 행이 둘인 초안은 실패한다" 실패 "$WORK/v-prov2.md" "$E" 출처
mod "$WORK/v-provx.md" "s/| 이어받은 런=$SRC |/| 이어받은 런=RKX |/"
vs "이어받은 런= 이 --prev 와 다른 초안은 실패한다" 실패 "$WORK/v-provx.md" "$E" 출처
mod "$WORK/v-dl.md" "s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2031-01-01T00:00:00+09:00/"
vs "마감 간격이 바뀐 초안은 실패한다" 실패 "$WORK/v-dl.md" "$E" 마감
# 5e answered in a relative form: the draft carries the instant it resolved to.
printf '5e\t다음 날 아침 9시\n5e 값\t2031-01-01T00:00:00+09:00\n' > "$WORK/asked-5e"
mod "$WORK/v-dl5e.md" "s|^\*\*사용자 확인 문면\*\*: .*|**사용자 확인 문면**: /cc-cmds:autopilot / 다음 날 아침 9시 / 2031-01-01T00:00:00+09:00|;s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2031-01-01T00:00:00+09:00/"
vs "5e 를 상대 표기로 답했으면 마감은 그 답을 해석한 시각이면 된다" 통과 "$WORK/v-dl5e.md" "$WORK/asked-5e"
mod "$WORK/v-dl5ez.md" "s|^\*\*사용자 확인 문면\*\*: .*|**사용자 확인 문면**: /cc-cmds:autopilot / 다음 날 아침 9시 / 2031-01-01T00:00:00+09:00|;s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2030-12-31T15:00:00Z/"
vs "같은 시각을 다른 표기로 쓴 마감도 통과한다" 통과 "$WORK/v-dl5ez.md" "$WORK/asked-5e"
mod "$WORK/v-dl5ex.md" "s|^\*\*사용자 확인 문면\*\*: .*|**사용자 확인 문면**: /cc-cmds:autopilot / 다음 날 아침 9시 / 2031-01-01T00:00:00+09:00|;s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2031-01-01T01:00:00+09:00/"
vs "해석한 시각과 다른 마감은 실패한다" 실패 "$WORK/v-dl5ex.md" "$WORK/asked-5e" 마감
printf '5e\t다음 날 아침 9시\n' > "$WORK/asked-5e-only"
mod "$WORK/v-dl5eo.md" "s|^\*\*사용자 확인 문면\*\*: .*|**사용자 확인 문면**: /cc-cmds:autopilot / 다음 날 아침 9시|;s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2031-01-01T00:00:00+09:00/"
vs "5e 답만 있고 해석한 시각(5e 값)이 없으면 실패한다" 실패 "$WORK/v-dl5eo.md" "$WORK/asked-5e-only" 마감
printf '5e\t다음 날 아침 9시\n5e 값\t2031-01-02T00:00:00+09:00\n5e\t+8h\n5e 값\t2031-01-01T00:00:00+09:00\n' > "$WORK/asked-5e2"
mod "$WORK/v-dl5e2.md" "s|^\*\*사용자 확인 문면\*\*: .*|**사용자 확인 문면**: /cc-cmds:autopilot / 다음 날 아침 9시 / 2031-01-02T00:00:00+09:00 / +8h / 2031-01-01T00:00:00+09:00|;s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 2031-01-01T00:00:00+09:00/"
vs "마감 재확인으로 5e 를 다시 물으면 마지막 답의 시각이 마감이다" 통과 "$WORK/v-dl5e2.md" "$WORK/asked-5e2"

# 5o confirmed blanks: the values reach the draft and are compared, not exempted.
printf '5o 런:cost-ceiling\t이대로\n5o rk:deploy-triggers\t이대로\n' > "$WORK/asked-5o"
# The target is labelled by its remote slug, as the 5o output labels it.
blanks "$WORK/blanks-5o" "런${TAB}cost-ceiling${TAB}12" "t/rk${TAB}deploy-triggers${TAB}branch:release"
B5=(--blank-rows "$WORK/blanks-5o")
# vsr <draft> <asked> <args…> — the reason the 확정값 check gives, or 통과.
vsr() {
  local d="$1" a="$2"; shift 2
  rk verify-subset "$d" "$VS_PREV" --expect-sha256 "$VS_PMSHA" --expect-grant-sha256 "$VS_PGSHA" --asked "$a" "$@" \
    | awk -F '\t' '$1 == "검사" && $2 == "확정값" { print ($3 == "통과") ? "통과" : $4 }'
}
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-5o" \
   --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' > "$WORK/v-5o.md"; rc=$?
check "7: --set 을 준 render-manifest 는 0 으로 끝난다" "$rc" "0"
check "7: --set 이 원천에 없던 비용 천장 줄을 확정값으로 쓴다" "$(grep -c '^\*\*비용 천장\*\*: 12$' "$WORK/v-5o.md")" "1"
check "7: --set 이 원천 대상 행에 없던 배포트리거 식별자를 확정값으로 쓴다" \
  "$(grep -E '^- `target`' "$WORK/v-5o.md" | grep -c '| 배포트리거 식별자=branch:release$')" "1"
has "7: 사용자 확인 문면이 확정값을 적는다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$WORK/v-5o.md")" " / 런:cost-ceiling=12 / rk:deploy-triggers=branch:release"
mf_check "$WORK/v-5o.md"; rc=$?
check "7: 확정값을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "5o 확정값을 실은 초안은 같은 --set 으로 통과한다 (원격 슬러그 빈칸 행·별칭 --set)" 통과 "$WORK/v-5o.md" "$WORK/asked-5o" "" \
  --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' "${B5[@]}"
vs "--set 없이는 5o 답만으로 빈칸 차이가 면제되지 않는다" 실패 "$WORK/v-5o.md" "$WORK/asked-5o" 고정값
sed 's/^\*\*비용 천장\*\*: 12$/**비용 천장**: 99/' "$WORK/v-5o.md" > "$WORK/v-5ox.md"
vs "확정값과 다른 값을 실은 초안은 실패한다" 실패 "$WORK/v-5ox.md" "$WORK/asked-5o" 확정값 \
  --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' "${B5[@]}"
vs "5o 에서 묻지 않은 --set 은 실패한다" 실패 "$WORK/v-5o.md" "$E" 확정값 \
  --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' "${B5[@]}"
printf '5o cost-ceiling\t이대로\n5o deploy-triggers\t이대로\n' > "$WORK/asked-5o-bare"
vs "범위 없이 키만 적은 5o 줄은 --set 을 덮지 않는다" 실패 "$WORK/v-5o.md" "$WORK/asked-5o-bare" 확정값 \
  --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' "${B5[@]}"
# (i) The confirmation line lost one confirmed value.
sed 's|^\(\*\*사용자 확인 문면\*\*: .*\) / 런:cost-ceiling=12|\1|' "$WORK/v-5o.md" > "$WORK/v-5onc.md"
check "7: 확인 문면에서 런:cost-ceiling=12 를 지운 초안을 만들었다" "$(grep -c ' / 런:cost-ceiling=12' "$WORK/v-5onc.md")" "0"
has "7: 확인 문면에서 확정값 하나가 빠진 초안은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-5onc.md" "$WORK/asked-5o" --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' "${B5[@]}")" \
  "런:cost-ceiling 의 확정값이 사용자 확인 문면에 없습니다"
# (ii) A confirmed 10 is not a confirmed 100, in the row and in the line.
blanks "$WORK/blanks-10" "런${TAB}cost-ceiling${TAB}10"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-5o" \
   --set '런:cost-ceiling=100' > "$WORK/v-100.md"
has "7: 빈칸 값 10 에 --set 과 초안 값 100 은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-100.md" "$WORK/asked-5o" --set '런:cost-ceiling=100' --blank-rows "$WORK/blanks-10")" \
  "런:cost-ceiling 의 확정값이 5o 에서 확인한 빈칸 행과 다릅니다"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-5o" \
   --set '런:cost-ceiling=10' > "$WORK/v-10.md"
check "7: 빈칸 값 10 을 그대로 실은 초안은 확정값 검사를 통과한다" \
  "$(vsr "$WORK/v-10.md" "$WORK/asked-5o" --set '런:cost-ceiling=10' --blank-rows "$WORK/blanks-10")" "통과"
sed 's|^\(\*\*사용자 확인 문면\*\*: .*\) / 런:cost-ceiling=10$|\1 / 런:cost-ceiling=100|' "$WORK/v-10.md" > "$WORK/v-10c.md"
check "7: 확인 문면에 =100 만 있는 초안을 만들었다" "$(grep -c ' / 런:cost-ceiling=100$' "$WORK/v-10c.md")/$(grep -c ' / 런:cost-ceiling=10$' "$WORK/v-10c.md")" "1/0"
has "7: 확인 문면의 =100 은 확정값 =10 을 덮지 않는다" \
  "$(vsr "$WORK/v-10c.md" "$WORK/asked-5o" --set '런:cost-ceiling=10' --blank-rows "$WORK/blanks-10")" \
  "런:cost-ceiling 의 확정값이 사용자 확인 문면에 없습니다"
# (iii) A --set that differs from the row, with the draft built from it.
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-5o" \
   --set '런:cost-ceiling=13' --set 'rk:deploy-triggers=branch:release' > "$WORK/v-13.md"
has "7: 빈칸 행과 다른 값의 --set 은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-13.md" "$WORK/asked-5o" --set '런:cost-ceiling=13' --set 'rk:deploy-triggers=branch:release' "${B5[@]}")" \
  "런:cost-ceiling 의 확정값이 5o 에서 확인한 빈칸 행과 다릅니다"
# (v) No saved rows, or a file that is not a 5o output.
has "7: --set 이 있는데 --blank-rows 가 없으면 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-5o.md" "$WORK/asked-5o" --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release')" \
  "--blank-rows"
{ printf 'cc-rekick v1\n'; tail -n +2 "$WORK/blanks-5o"; } > "$WORK/blanks-badhdr"
has "7: 머리가 다른 빈칸 행 파일은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-5o.md" "$WORK/asked-5o" --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' --blank-rows "$WORK/blanks-badhdr")" \
  "머리가"
has "7: 읽을 수 없는 빈칸 행 파일은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-5o.md" "$WORK/asked-5o" --set '런:cost-ceiling=12' --set 'rk:deploy-triggers=branch:release' --blank-rows "$WORK/no-such-blanks")" \
  "읽을 수 없습니다"
# (iv) Two targets: the row and its 5o line are for rk, the value is moved to rk2.
awk '{ print } /^- `target` [|] 별칭=rk [|]/ { r = $0; sub(/별칭=rk [|]/, "별칭=rk2 |", r); sub(/원격 슬러그=t\/rk [|]/, "원격 슬러그=t/rk2 |", r); print r }' \
  "$PM" > "$WORK/pm-two.md"
RK2ROW=$(grep -E '^- `target` \| 별칭=rk2 \|' "$WORK/pm-two.md")
check "7: 대상 둘인 원천을 만들었다" "$(grep -cE '^- `target` \| 별칭=rk2? \|' "$WORK/pm-two.md")" "2"
awk -v r2="$RK2ROW | 배포트리거 식별자=branch:release" '
  /^\*\*사용자 확인 문면\*\*: / { sub(/ \/ rk:deploy-triggers=/, " / rk2:deploy-triggers=") }
  /^- `target` [|] 별칭=rk [|]/ { sub(/ [|] 배포트리거 식별자=branch:release$/, ""); print; print r2; next }
  { print }' "$WORK/v-5o.md" > "$WORK/v-two.md"
printf '5o 런:cost-ceiling\t이대로\n5o rk2:deploy-triggers\t이대로\n' > "$WORK/asked-two"
VS_PREV="$WORK/pm-two.md"; VS_PMSHA=$(sha "$WORK/pm-two.md")
has "7: 한 대상의 빈칸 행을 다른 대상 범위로 옮긴 --set 은 확정값 검사에 실패한다" \
  "$(vsr "$WORK/v-two.md" "$WORK/asked-two" --set '런:cost-ceiling=12' --set 'rk2:deploy-triggers=branch:release' "${B5[@]}")" \
  "rk2:deploy-triggers 의 확정값이 5o 에서 확인한 빈칸 행과 다릅니다"
blanks "$WORK/blanks-two" "런${TAB}cost-ceiling${TAB}12" "t/rk2${TAB}deploy-triggers${TAB}branch:release"
check "7: 같은 초안이 그 대상의 빈칸 행으로는 확정값 검사를 통과한다" \
  "$(vsr "$WORK/v-two.md" "$WORK/asked-two" --set '런:cost-ceiling=12' --set 'rk2:deploy-triggers=branch:release' --blank-rows "$WORK/blanks-two")" "통과"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"
# The blanks as `--carry` prints them: a target is labelled by its remote slug,
# and the row goes to --set verbatim.
printf 'cost-ceiling = 12\n[t/rk]\ndeploy-triggers = branch:release\n' > "$WORK/defaults-5o"
cout5=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$WORK/defaults-5o" "$BASH" "$KD" --carry "$PM" --kickoff-at "$KAT1" \
          --expect-sha256 "$PMSHA" 2>>"$WORK/kd.err")
SETS5=$(printf '%s\n' "$cout5" | awk -F'\t' '$1 == "빈칸" { print $2 ":" $3 "=" $4 }' | sort)
check "7: --carry 가 원천의 빈칸을 기본값 파일 값으로 낸다" "$SETS5" \
  "$(printf '%s\n' 't/rk:deploy-triggers=branch:release' '런:cost-ceiling=12' | sort)"
S5=()
while IFS= read -r e; do [ -z "$e" ] || S5+=(--set "$e"); done <<EOF
$SETS5
EOF
printf '%s\n' "$cout5" > "$WORK/blanks-5c"
printf '5o 런:cost-ceiling\t이대로\n5o t/rk:deploy-triggers\t이대로\n' > "$WORK/asked-5c"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-5c" "${S5[@]}" > "$WORK/v-5c.md"; rc=$?
check "7: --carry 빈칸 행을 그대로 옮긴 --set 으로 render-manifest 가 0 으로 끝난다" "$rc" "0"
check "7: 원격 슬러그로 적힌 --set 이 그 슬러그를 선언한 대상 행에 확정값을 쓴다" \
  "$(grep -E '^- `target`' "$WORK/v-5c.md" | grep -c '| 배포트리거 식별자=branch:release$')" "1"
mf_check "$WORK/v-5c.md"; rc=$?
check "7: 원격 슬러그 --set 으로 만든 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "--carry 빈칸 행을 그대로 옮긴 --set 으로 만든 초안은 같은 --set 과 저장한 출력으로 통과한다" 통과 "$WORK/v-5c.md" "$WORK/asked-5c" "" \
  "${S5[@]}" --blank-rows "$WORK/blanks-5c"
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" \
        --set 'rk:deploy-triggers=branch:release' --set 't/rk:deploy-triggers=branch:release' 2>/dev/null); rc=$?
check "7: 같은 대상을 별칭과 원격 슬러그로 두 번 준 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --set 't/zz:dev-ids=host:a' 2>/dev/null); rc=$?
check "7: 어느 대상도 선언하지 않은 원격 슬러그의 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --set '런:ladder-rungs=2' 2>/dev/null); rc=$?
check "7: 원천에 값이 있는 키의 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --set 'zz:dev-ids=host:a' 2>/dev/null); rc=$?
check "7: 원천에 없는 대상의 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN9 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --set 'cost-ceiling=12' 2>/dev/null); rc=$?
check "7: 범위 없는 --set 은 사용법 오류다" "$rc/$out" "2/"
grant_block "$NEW1" 배포 '픽스처가 끝나면' "$D_CONFIRM" "$DOCSHA" > "$WORK/g-up.block"
vs "권한 절단점을 한 단 올린 인가 블록은 실패한다" 실패 "$NM1" "$E" 인가블록 --grant "$WORK/g-up.block"
grant_block "$NEW1" 머지 '다른 종료 지점' "$D_CONFIRM" "$DOCSHA" > "$WORK/g-goal.block"
vs "종료 지점이 초안과 다른 인가 블록은 실패한다" 실패 "$NM1" "$E" 인가블록 --grant "$WORK/g-goal.block"
grant_block "$NEW1" 머지 '픽스처가 끝나면' '다른 확인' "$DOCSHA" > "$WORK/g-conf.block"
vs "사용자 확인 문면이 초안과 다른 인가 블록은 실패한다" 실패 "$NM1" "$E" 인가블록 --grant "$WORK/g-conf.block"
grant_block RKG 머지 '픽스처가 끝나면' "$D_CONFIRM" "$DOCSHA" > "$WORK/g-id.block"
vs "id 가 새 run id 가 아닌 인가 블록은 실패한다" 실패 "$NM1" "$E" 인가블록 --grant "$WORK/g-id.block"

# The source changed last: the provenance hashes no longer hold.
cp "$PG" "$WORK/pg.save"; printf '\n' >> "$PG"
vs "원천 인가 기록을 마지막에 바꾸면 실패한다" 실패 "$NM1" "$E" 원천해시
cp "$WORK/pg.save" "$PG"
cp "$PM" "$WORK/pm.save"; printf '\n' >> "$PM"
vs "원천 매니페스트를 바꾸면 실패한다" 실패 "$NM1" "$E" 원천해시
cp "$WORK/pm.save" "$PM"

# Passing variants from a source that needs an answer.
# (a) A target re-confirmed at Step 2 whose identity fields changed.
sed 's/| 원격 슬러그=t\/rk |/| 원격 슬러그=t\/rk-moved |/' "$PM" | grep -E '^- `target`' > "$WORK/targets-moved"
printf '대상확인 rk\t원격 슬러그는 t/rk-moved 다\n' > "$WORK/asked-tc"
rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN3 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMSHA" --expect-grant-sha256 "$PGSHA" --asked "$WORK/asked-tc" --targets "$WORK/targets-moved" > "$WORK/v-tc.md"
vs "다시 확인해 신원 필드만 바뀐 대상 행은 통과한다" 통과 "$WORK/v-tc.md" "$WORK/asked-tc"
vs "다시 확인하지 않은 대상의 신원 필드가 바뀌면 실패한다" 실패 "$WORK/v-tc.md" "$E" 대상

# (b) A cutpoint out of today's vocabulary, fixed by a 7.7 answer.
P_CUT=병합 P_GCUT=병합 mk_prev RKCUT; fx_done
PMC=$(sha "$BASE/docs/pipeline-run/RKCUT.plan.md"); PGC=$(sha "$BASE/docs/pipeline-grant/RKCUT.md")
sed 's/| 절단점=병합 |/| 절단점=머지 |/' "$BASE/docs/pipeline-run/RKCUT.plan.md" | grep -E '^- `target`' > "$WORK/targets-cut"
printf '7.7 절단점 rk\t머지\n' > "$WORK/asked-cut"
rk render-manifest --prev RKCUT --base "$BASE" --run-id RKN4 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMC" --expect-grant-sha256 "$PGC" --asked "$WORK/asked-cut" --targets "$WORK/targets-cut" > "$WORK/v-cut2.md"
VS_PREV="$BASE/docs/pipeline-run/RKCUT.plan.md"; VS_PMSHA="$PMC"; VS_PGSHA="$PGC"
vs "어휘 밖 절단점을 7.7 답으로 고친 초안은 통과한다" 통과 "$WORK/v-cut2.md" "$WORK/asked-cut"
check "7: 그 초안의 런 최대 절단점은 새 대상 절단점이다" "$(awk -F': ' '$1 == "**런 최대 절단점**" { print $2 }' "$WORK/v-cut2.md")" "머지"
vs "7.7 답 없이 절단점이 바뀌면 실패한다" 실패 "$WORK/v-cut2.md" "$E" 대상

# (c) A rule key changed by a 7.7 answer.
P_RULES='**사전-인가-대조**: 켬' mk_prev RKRULE; fx_done
PMR=$(sha "$BASE/docs/pipeline-run/RKRULE.plan.md"); PGR=$(sha "$BASE/docs/pipeline-grant/RKRULE.md")
printf '7.7 룰 사전-인가-대조\t끔\n' > "$WORK/asked-rule"
rk render-manifest --prev RKRULE --base "$BASE" --run-id RKN5 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMR" --expect-grant-sha256 "$PGR" --asked "$WORK/asked-rule" --rule 사전-인가-대조=끔 > "$WORK/v-rule.md"
VS_PREV="$BASE/docs/pipeline-run/RKRULE.plan.md"; VS_PMSHA="$PMR"; VS_PGSHA="$PGR"
check "7: --rule 이 룰 설정 줄을 그 답으로 쓴다" "$(grep -c '^\*\*사전-인가-대조\*\*: 끔$' "$WORK/v-rule.md")" "1"
vs "룰 설정 키를 7.7 답으로 고친 초안은 통과한다" 통과 "$WORK/v-rule.md" "$WORK/asked-rule"
vs "덮는 답 없이 룰 설정 줄이 바뀐 초안은 실패한다" 실패 "$WORK/v-rule.md" "$E" 고정값

# (c2) 결정 수거 확정 자동을 가진 원천 — 초안이 그 줄을 바이트 그대로 잇는다.
P_AXES='**결정 수거 확정**: 자동' mk_prev RKDCA; fx_done
PMD=$(sha "$BASE/docs/pipeline-run/RKDCA.plan.md"); PGD=$(sha "$BASE/docs/pipeline-grant/RKDCA.md")
check "7: 결정 수거 확정 자동인 원천의 verify 는 그 값을 낸다" \
  "$(rk verify --prev RKDCA --base "$BASE" | awk -F'\t' '$1 == "값" && $2 == "결정 수거 확정" { print $3 }')" "자동"
rk render-manifest --prev RKDCA --base "$BASE" --run-id RKN5D --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMD" --expect-grant-sha256 "$PGD" --asked "$E" > "$WORK/v-dcc.md"
check "7: 초안은 원천의 결정 수거 확정 줄을 그대로 잇는다" "$(grep -c '^\*\*결정 수거 확정\*\*: 자동$' "$WORK/v-dcc.md")" "1"
VS_PREV="$BASE/docs/pipeline-run/RKDCA.plan.md"; VS_PMSHA="$PMD"; VS_PGSHA="$PGD"
vs "결정 수거 확정 자동을 이은 초안은 통과한다" 통과 "$WORK/v-dcc.md" "$E"
sed 's/^\*\*결정 수거 확정\*\*: 자동$/**결정 수거 확정**: 수동/' "$WORK/v-dcc.md" > "$WORK/v-dcc2.md"
vs "원천의 결정 수거 확정과 다른 값의 초안은 실패한다" 실패 "$WORK/v-dcc2.md" "$E" 고정값

# (d) The base binding, re-bound by a 7.8 answer.
NOWBASE=$(sha "$BASE/docs/rk-base.md")
PMB=$(sha "$BASE/docs/pipeline-run/RKVB.plan.md"); PGB=$(sha "$BASE/docs/pipeline-grant/RKVB.md")
printf '7.8\t묶는다\n' > "$WORK/asked-bind"
rk render-manifest --prev RKVB --base "$BASE" --run-id RKN6 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMB" --expect-grant-sha256 "$PGB" --asked "$WORK/asked-bind" --bind-base "$NOWBASE" > "$WORK/v-bind.md"
VS_PREV="$BASE/docs/pipeline-run/RKVB.plan.md"; VS_PMSHA="$PMB"; VS_PGSHA="$PGB"
vs "묶는다 답으로 베이스 설계 행을 지금 해시로 쓴 초안은 통과한다" 통과 "$WORK/v-bind.md" "$WORK/asked-bind"
vs "7.8 답 없이 베이스 설계 해시가 바뀌면 실패한다" 실패 "$WORK/v-bind.md" "$E" 베이스설계
sed "s/sha256=$NOWBASE | 티켓=T1/sha256=$(printf 'other' | shasum -a 256 | cut -d' ' -f1) | 티켓=T1/" "$WORK/v-bind.md" > "$WORK/v-bindx.md"
vs "답이 있어도 지금 해시와 다른 값이면 실패한다" 실패 "$WORK/v-bindx.md" "$WORK/asked-bind" 베이스설계

# (e) A source whose design step stays: the interview row is renamed only.
P_DOC="$DOC_OPEN" mk_prev RKIV; fx_done
PMI=$(sha "$BASE/docs/pipeline-run/RKIV.plan.md"); PGI=$(sha "$BASE/docs/pipeline-grant/RKIV.md")
gi=$(rk graph --prev RKIV --base "$BASE")
check "6: 미동결 문서면 설계 단계가 남는다" "$(col "$gi" 설계)" "남음"
rk render-manifest --prev RKIV --base "$BASE" --run-id RKN7 --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMI" --expect-grant-sha256 "$PGI" > "$WORK/v-iv.md"
VS_PREV="$BASE/docs/pipeline-run/RKIV.plan.md"; VS_PMSHA="$PMI"; VS_PGSHA="$PGI"
check "7: 설계가 남으면 인터뷰 행의 경로만 새 run id 로 바뀐다" \
  "$(grep -c "^- \`사전 인가\` | 인터뷰 기록=docs/pipeline-run/RKN7.interview.md | sha256=$(sha "$BASE/docs/pipeline-run/RKIV.interview.md")$" "$WORK/v-iv.md")" "1"
check "7: 설계가 남으면 로스터 행이 남는다" "$(grep -c '^- `설계 로스터`' "$WORK/v-iv.md")" "1"
vs "인터뷰 행의 경로만 바뀐 초안은 통과한다" 통과 "$WORK/v-iv.md" "$E"
sed 's/\(인터뷰 기록=[^|]*| sha256=\)[0-9a-f]*/\1'"$OLDBASESHA"'/' "$WORK/v-iv.md" > "$WORK/v-iv-sha.md"
vs "인터뷰 행의 sha256 이 다르면 실패한다" 실패 "$WORK/v-iv-sha.md" "$E" 인터뷰
sed 's/인터뷰 기록=docs\/pipeline-run\/RKN7\.interview\.md/인터뷰 기록=docs\/pipeline-run\/RKZZ.interview.md/' "$WORK/v-iv.md" > "$WORK/v-iv-id.md"
vs "인터뷰 행의 경로가 새 run id 가 아니면 실패한다" 실패 "$WORK/v-iv-id.md" "$E" 인터뷰
{ cat "$WORK/v-iv.md"; grep '^- `사전 인가` | 인터뷰 기록=' "$WORK/v-iv.md"; } > "$WORK/v-iv-2.md"
vs "인터뷰 행이 둘이면 실패한다" 실패 "$WORK/v-iv-2.md" "$E" 인터뷰
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
{ cat "$NM1"; printf -- '- `사전 인가` | 인터뷰 기록=docs/pipeline-run/%s.interview.md | sha256=%s\n' "$NEW1" "$OLDBASESHA"; } > "$WORK/v-iv-left.md"
vs "설계가 빠졌는데 인터뷰 행이 남으면 실패한다" 실패 "$WORK/v-iv-left.md" "$E" 인터뷰

# (e2) A source whose design and audit are out but whose visual steps stay: the
# visual stage still reads the interview record, so the row is kept and renamed.
PLANVIS='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S2V", "skill": "visual", "summary": "시각", "depends_on": ["A1"] }, { "id": "S2P", "skill": "visual-publish", "summary": "시각 발행", "depends_on": ["S2V"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["A1", "S2V"] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1"] } ] }'
P_PLAN="$PLANVIS" mk_prev RKVIS; fx_done
fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
PMV=$(sha "$BASE/docs/pipeline-run/RKVIS.plan.md"); PGV=$(sha "$BASE/docs/pipeline-grant/RKVIS.md")
gv=$(rk graph --prev RKVIS --base "$BASE")
check "6: 시각 단계가 남는 원천도 동결 문서면 D1·A1 이 빠진다" \
  "$(printf '%s\n' "$gv" | awk -F'\t' '$1 == "건너뜀" { print $2 }' | tr '\n' ' ')" "D1 A1 "
check "6: 시각 단계는 남는다" "$(col "$gv" 계획 | jq -r '[.steps[].id] | join(",")')" "S2V,S2P,I1,R1"
rk render-manifest --prev RKVIS --base "$BASE" --run-id RKN7V --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMV" --expect-grant-sha256 "$PGV" > "$WORK/v-ivv.md"
VS_PREV="$BASE/docs/pipeline-run/RKVIS.plan.md"; VS_PMSHA="$PMV"; VS_PGSHA="$PGV"
check "7: 시각 단계가 남으면 설계가 빠져도 인터뷰 행이 새 run id 로 남는다" \
  "$(grep -c "^- \`사전 인가\` | 인터뷰 기록=docs/pipeline-run/RKN7V.interview.md | sha256=$(sha "$BASE/docs/pipeline-run/RKVIS.interview.md")$" "$WORK/v-ivv.md")" "1"
check "7: 설계가 빠지면 시각 단계가 남아도 로스터 행은 없다" "$(grep -c '^- `설계 로스터`' "$WORK/v-ivv.md")" "0"
vs "시각 단계가 남아 인터뷰 행을 옮긴 초안은 통과한다" 통과 "$WORK/v-ivv.md" "$E"
grep -v '^- `사전 인가` | 인터뷰 기록=' "$WORK/v-ivv.md" > "$WORK/v-ivv-none.md"
vs "시각 단계가 남는데 인터뷰 행을 뺀 초안은 실패한다" 실패 "$WORK/v-ivv-none.md" "$E" 인터뷰
out=$(rk render-interview --prev RKVIS --base "$BASE" --expect-sha256 "$PMV"); rc=$?
check "7: 시각 단계가 남는 원천의 인터뷰 복사본이 원천 기록과 같다" \
  "$rc/$(printf '%s\n' "$out" | shasum -a 256 | cut -d' ' -f1)" "0/$(sha "$BASE/docs/pipeline-run/RKVIS.interview.md")"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"

# (f) The apply probe code row is carried byte for byte, and the source run's
# pinned plugin copy and its pin record are left alone by the whole flow.
AC_ROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' 'make probe' | shasum -a 256 | cut -d' ' -f1)"
P_PROBE='`make probe`' P_EXTRA="$AC_ROW" mk_prev RKAC; fx_done
AC_RD="$XDG_STATE_HOME/cc-cmds/run/RKAC"
mkdir -p "$AC_RD/plugin/cc-cmds/orchestrator"
printf 'pinned copy\n' > "$AC_RD/plugin/cc-cmds/orchestrator/run.sh"
printf 'digest\t%s\n' "$(printf 'pinned copy\n' | shasum -a 256 | cut -d' ' -f1)" > "$AC_RD/plugin-pin"
pin_sum() {
  { printf '%s\n' "$(sha "$AC_RD/plugin-pin")"
    find "$AC_RD/plugin" -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(sha "$f")"; done
  } | shasum -a 256 | cut -d' ' -f1
}
PIN_BEFORE=$(pin_sum)
mf_check "$BASE/docs/pipeline-run/RKAC.plan.md"; rc=$?
check "7: 적용 프로브 코드 행을 가진 원천이 check_manifest 를 통과한다" "$rc" "0"
detect_case "8 적용 프로브 코드" RKAC ""
vac=$(rk verify --prev RKAC --base "$BASE")
PMA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
rk graph --prev RKAC --base "$BASE" --expect-sha256 "$PMA" >/dev/null
"$BASH" "$KD" --carry "$BASE/docs/pipeline-run/RKAC.plan.md" --kickoff-at "$KAT1" --expect-sha256 "$PMA" >/dev/null 2>&1
rk render-manifest --prev RKAC --base "$BASE" --run-id RKNA --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" > "$WORK/v-ac.md"; rc=$?
check "7: 적용 프로브 코드 행을 가진 원천의 render-manifest 는 0 으로 끝난다" "$rc" "0"
check "7: 적용 프로브 코드 행이 초안에 바이트 그대로 하나 옮겨진다" \
  "$(grep -c '^- `적용 프로브 코드`' "$WORK/v-ac.md")/$(grep -cxF -- "$AC_ROW" "$WORK/v-ac.md")" "1/1"
mf_check "$WORK/v-ac.md"; rc=$?
check "7: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
VS_PREV="$BASE/docs/pipeline-run/RKAC.plan.md"; VS_PMSHA="$PMA"; VS_PGSHA="$PGA"
vs "적용 프로브 코드 행이 원천과 같은 초안은 통과한다" 통과 "$WORK/v-ac.md" "$E"
sed 's/| 필요=21 |/| 필요=22 |/' "$WORK/v-ac.md" > "$WORK/v-ac-ch.md"
vs "적용 프로브 코드 행의 값이 바뀐 초안은 실패한다" 실패 "$WORK/v-ac-ch.md" "$E" 고정값
grep -vF -- "$AC_ROW" "$WORK/v-ac.md" > "$WORK/v-ac-drop.md"
vs "적용 프로브 코드 행을 뺀 초안은 실패한다" 실패 "$WORK/v-ac-drop.md" "$E" 고정값
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
{ cat "$NM1"; printf '%s\n' "$AC_ROW"; } > "$WORK/v-ac-add.md"
vs "원천에 없는 적용 프로브 코드 행을 더한 초안은 실패한다" 실패 "$WORK/v-ac-add.md" "$E" 고정값
check "7: 재킥오프 흐름 전후 원 런의 plugin-pin 과 plugin/cc-cmds 사본이 같다" "$(pin_sum)" "$PIN_BEFORE"

# (g) Where the pipeline runs the probe and the source has no mapping row, or
# one carrying 2, the row is not carried: the draft drops it, and a mapping 5o
# confirmed is written as a new row bound to the probe bytes and compared.
AC_SHA=$(printf '%s' 'make probe' | shasum -a 256 | cut -d' ' -f1)
# A source the pipeline applies never passes its `적용 점검` row on: every draft
# meant to pass carries the row 5c's check gave again, under `5c 점검`.
ACK_N=$(ack_line 'make probe')
ACK_SET=(--set "런:apply-check=$ACK_N")
printf '5o 런:apply-probe-codes\t이대로\n5c 점검\t%s\n' "$ACK_N" > "$WORK/asked-ac"
blanks "$WORK/blanks-ac" "런${TAB}apply-probe-codes${TAB}0/21"
for ac_case in RKAR0:없음 RKAR2:0/2 RKAR3:2/0; do
  ac_id=${ac_case%%:*}; ac_v=${ac_case#*:}; ac_x=""
  [ "$ac_v" = 없음 ] || ac_x="- \`적용 프로브 코드\` | 불필요=${ac_v%%/*} | 필요=${ac_v#*/} | 프로브 sha256=$AC_SHA"
  P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$ac_x" mk_prev "$ac_id"; fx_done
  if [ "$ac_v" = 없음 ]; then
    mf_check "$BASE/docs/pipeline-run/$ac_id.plan.md"; rc=$?
    check "7: 대응 행 없는 파이프라인 원천이 check_manifest 를 통과한다" "$rc" "0"
  fi
  vac=$(rk verify --prev "$ac_id" --base "$BASE")
  PMA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
  PGA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
  VS_PREV="$BASE/docs/pipeline-run/$ac_id.plan.md"; VS_PMSHA="$PMA"; VS_PGSHA="$PGA"
  rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" > "$WORK/v-ar.md"; rc=$?
  check "7: 대응 행 $ac_v 인 파이프라인 원천의 render-manifest 는 0 으로 끝난다" "$rc" "0"
  check "7: 대응 행 $ac_v 인 파이프라인 원천의 초안에는 적용 프로브 코드 행이 없다" \
    "$(grep -c '^- `적용 프로브 코드`' "$WORK/v-ar.md")" "0"
  # With no defaults file the real `--carry` offers no `빈칸` row and names the
  # key `다시 물음`; a draft frozen without 5c's answer would define only
  # 불필요=0, so it is refused, as a seat's draft with no `--set 런:apply-probe-codes` is.
  "$BASH" "$KD" --carry "$VS_PREV" --kickoff-at "$KAT1" --expect-sha256 "$PMA" > "$WORK/carry-ar" 2>/dev/null
  check "7: 대응 행 $ac_v 원천의 실제 --carry 는 기본값 파일 없이 다시 물음을 낸다" \
    "$(awk -F'\t' '$3 == "apply-probe-codes" { print $1"|"$2"|"$4 }' "$WORK/carry-ar")" "이어받지 않음|런|다시 물음"
  vs "대응 행 $ac_v 인 파이프라인 원천에서 5c 답 없이 행을 뺀 초안은 실패한다" 실패 "$WORK/v-ar.md" "$E" 고정값
  vs "대응 행 $ac_v 인 파이프라인 원천의 좌석 초안(--set 없음)도 같은 검사로 실패한다" 실패 "$WORK/v-ar.md" "$E" 고정값 \
    --blank-rows "$WORK/carry-ar"
  printf '5c\t0/21\n5c 점검\t%s\n' "$ACK_N" > "$WORK/asked-ac5c"
  rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-ac5c" \
     --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" > "$WORK/v-ar5c.md"
  vs "다시 물음에 5c 로 답한 대응을 실은 초안은 실제 --carry 출력과 같은 --set 으로 통과한다 ($ac_v)" 통과 \
    "$WORK/v-ar5c.md" "$WORK/asked-ac5c" "" --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" --blank-rows "$WORK/carry-ar"
  printf '5c\t0/22\n5c 점검\t%s\n' "$ACK_N" > "$WORK/asked-ac5x"
  vs "5c 답과 다른 --set 은 실패한다 ($ac_v)" 실패 "$WORK/v-ar5c.md" "$WORK/asked-ac5x" 확정값 \
    --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" --blank-rows "$WORK/carry-ar"
  vs "5o 도 5c 도 묻지 않은 대응의 --set 은 실패한다 ($ac_v)" 실패 "$WORK/v-ar5c.md" "$E" 확정값 \
    --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" --blank-rows "$WORK/carry-ar"
  rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-ac" \
     --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" > "$WORK/v-ars.md"; rc=$?
  check "7: 대응 행 $ac_v 원천에 --set 런:apply-probe-codes 를 준 render-manifest 는 0 으로 끝난다" "$rc" "0"
  check "7: 그 --set 이 지금 적용 프로브 바이트에 묶은 새 행을 하나 쓴다 ($ac_v)" \
    "$(grep -c '^- `적용 프로브 코드`' "$WORK/v-ars.md")/$(grep -cxF -- "$AC_ROW" "$WORK/v-ars.md")" "1/1"
  mf_check "$WORK/v-ars.md"; rc=$?
  check "7: 새 대응 행을 실은 초안이 check_manifest 를 통과한다 ($ac_v)" "$rc" "0"
  vs "확인한 대응을 실은 초안은 같은 --set 으로 통과한다 ($ac_v)" 통과 "$WORK/v-ars.md" "$WORK/asked-ac" "" \
    --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" --blank-rows "$WORK/blanks-ac"
  sed 's/| 필요=21 |/| 필요=22 |/' "$WORK/v-ars.md" > "$WORK/v-ars-ch.md"
  vs "확인한 대응과 다른 행을 실은 초안은 실패한다 ($ac_v)" 실패 "$WORK/v-ars-ch.md" "$WORK/asked-ac" 고정값 \
    --set '런:apply-probe-codes=0/21' "${ACK_SET[@]}" --blank-rows "$WORK/blanks-ac"
  out=$(rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
          --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set '런:apply-probe-codes=0/2' 2>/dev/null); rc=$?
  check "7: 2 를 담은 --set 런:apply-probe-codes 는 render-manifest 가 1 로 거절한다 ($ac_v)" "$rc/$out" "1/"
done
P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$AC_ROW" mk_prev RKARK; fx_done
vac=$(rk verify --prev RKARK --base "$BASE")
PMA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
VS_PREV="$BASE/docs/pipeline-run/RKARK.plan.md"; VS_PMSHA="$PMA"; VS_PGSHA="$PGA"
rk render-manifest --prev RKARK --base "$BASE" --run-id RKARKN --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" > "$WORK/v-ark.md"; rc=$?
check "7: 2 없는 대응 행의 파이프라인 원천은 행을 바이트 그대로 옮긴다" \
  "$rc/$(grep -cxF -- "$AC_ROW" "$WORK/v-ark.md")" "0/1"
out=$(rk render-manifest --prev RKARK --base "$BASE" --run-id RKARKN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set '런:apply-probe-codes=3/0' 2>/dev/null); rc=$?
check "7: 이어받는 대응 행이 있으면 --set 런:apply-probe-codes 는 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
grep -vF -- "$AC_ROW" "$WORK/v-ark.md" > "$WORK/v-ark-drop.md"
vs "이어받는 대응 행을 뺀 초안은 실패한다" 실패 "$WORK/v-ark-drop.md" "$E" 고정값

# (g1) The `적용 점검` row is never carried: it measured the previous run's base.
# The draft carries the row 5c's check gave again (`--set 런:apply-check`, the
# same line under `5c 점검`) or none, and a pipeline-applied draft without it
# fails. The graph's judgment copy keeps the source's row, so the row alone is
# no graph change, with or without one in the source.
ACK_SRC=$(grep '^- `적용 점검`' "$VS_PREV")
check "7: 파이프라인 원천은 적용 점검 행을 하나 갖는다 (다음 단언이 공허하지 않다)" "$(printf '%s\n' "$ACK_SRC" | grep -c .)" "1"
check "7: --set 없는 초안에는 적용 점검 행이 없다" "$(grep -c '^- `적용 점검`' "$WORK/v-ark.md")" "0"
vs "적용 점검 행 없이 파이프라인이 적용하는 초안은 실패한다" 실패 "$WORK/v-ark.md" "$E"
has "7: 그 실패 문면은 5c 로 다시 돌린 점검을 요구한다" "$(cat "$WORK/vs.out")" "5c 로 다시 돌린 점검(--set 런:apply-check)이 필요합니다"
printf '5c 점검\t%s\n' "$ACK_N" > "$WORK/asked-ack"
rk render-manifest --prev RKARK --base "$BASE" --run-id RKARKN --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-ack" "${ACK_SET[@]}" > "$WORK/v-ack.md"; rc=$?
check "7: --set 런:apply-check 의 render-manifest 는 0 이고 그 행 하나를 싣는다 (원천 행이 아니다)" \
  "$rc/$(grep -c '^- `적용 점검`' "$WORK/v-ack.md")/$(grep -cxF -- "$ACK_N" "$WORK/v-ack.md")/$(grep -cxF -- "$ACK_SRC" "$WORK/v-ack.md")" "0/1/1/0"
mf_check "$WORK/v-ack.md"; rc=$?
check "7: 새 적용 점검 행을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
# Every `--set` is checked beside the 5o output the seat saved, so the call
# passes one; the apply check has no `빈칸` row, and the file holds none.
blanks "$WORK/blanks-none"
vs "5c 점검 답과 같은 --set 의 적용 점검 행을 실은 초안은 통과한다" 통과 "$WORK/v-ack.md" "$WORK/asked-ack" "" "${ACK_SET[@]}" \
  --blank-rows "$WORK/blanks-none"
vs "5c 점검 답 없는 --set 런:apply-check 는 실패한다" 실패 "$WORK/v-ack.md" "$E" 확정값 "${ACK_SET[@]}" \
  --blank-rows "$WORK/blanks-none"
ACK_X=$(ack_line 'make probe' 2222222222222222222222222222222222222222)
printf '5c 점검\t%s\n' "$ACK_X" > "$WORK/asked-ackx"
vs "확인한 점검 행과 다른 행을 실은 초안은 실패한다" 실패 "$WORK/v-ack.md" "$WORK/asked-ackx" "" --set "런:apply-check=$ACK_X"
has "7: 그 실패 문면은 두 점검 행이 다르다고 말한다" "$(cat "$WORK/vs.out")" "적용 점검 행이 확인한 점검 행과 다릅니다"
out=$(rk render-manifest --prev RKARK --base "$BASE" --run-id RKARKN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set '런:apply-check=통과' 2>/dev/null); rc=$?
check "7: 행 줄이 아닌 --set 런:apply-check 는 render-manifest 가 초안 없이 거절한다" "$( [ "$rc" != 0 ] && echo 거절 || echo 통과)/$out" "거절/"
has "7: 그 거절 문면은 --apply-check 의 행 줄을 요구한다" "$(cat "$WORK/rk.err")" "--apply-check 가 낸 행 줄"
check "7: 적용 점검 행을 가진 원천의 graph 는 순수 이다" "$(col "$(rk graph --prev RKARK --base "$BASE")" 그래프)" "순수"
P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$AC_ROW" P_NOACK=1 mk_prev RKARKX; fx_done
check "7: 적용 점검 행이 없는 파이프라인 원천의 graph 도 순수 이다" "$(col "$(rk graph --prev RKARKX --base "$BASE")" 그래프)" "순수"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
{ cat "$NM1"; printf '%s\n' "$ACK_N"; } > "$WORK/v-ack-add.md"
vs "파이프라인이 적용하지 않는 초안에 확인 값 없이 적용 점검 행을 더하면 실패한다" 실패 "$WORK/v-ack-add.md" "$E"
has "7: 그 실패 문면은 확인 값 없는 행을 짚는다" "$(cat "$WORK/vs.out")" "적용 점검 행이 확인 값(--set 런:apply-check) 없이 초안에 있습니다"

# (g2) A probe the pipeline runs that names a run id is carried neither as the
# probe nor as its mapping: 5c is asked for a new probe and mapping, and the
# draft carries both, the mapping bound to the new probe's bytes.
RB_OLD='make probe RUN=20261121-4e3d8e05'
RB_NEW='make probe RUN="$CC_APPLY_RUN_ID"'
RB_ROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' "$RB_OLD" | shasum -a 256 | cut -d' ' -f1)"
RB_NROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' "$RB_NEW" | shasum -a 256 | cut -d' ' -f1)"
P_PROBE="\`$RB_OLD\`" P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$RB_ROW" mk_prev RKRB; fx_done
mf_check "$BASE/docs/pipeline-run/RKRB.plan.md"; rc=$?
check "7: 런 id 를 담은 프로브의 원천이 check_manifest 를 통과한다 (다음 단언이 공허하지 않다)" "$rc" "0"
vac=$(rk verify --prev RKRB --base "$BASE")
PMA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
VS_PREV="$BASE/docs/pipeline-run/RKRB.plan.md"; VS_PMSHA="$PMA"; VS_PGSHA="$PGA"
"$BASH" "$KD" --carry "$VS_PREV" --kickoff-at "$KAT1" --expect-sha256 "$PMA" > "$WORK/carry-rb" 2>/dev/null
check "7: 런 id 를 담은 프로브 원천의 실제 --carry 는 프로브와 대응 모두 다시 물음을 낸다" \
  "$(awk -F'\t' '$3 == "apply-probe" || $3 == "apply-probe-codes" { print $1"|"$3"|"$4 }' "$WORK/carry-rb")" \
  "이어받지 않음|apply-probe|다시 물음
이어받지 않음|apply-probe-codes|다시 물음"
rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" > "$WORK/v-rb.md"; rc=$?
check "7: --set 없는 render-manifest 는 0 이고 대응 행을 싣지 않는다" "$rc/$(grep -c '^- `적용 프로브 코드`' "$WORK/v-rb.md")" "0/0"
vs "5c 를 다시 묻지 않은 초안은 실패한다" 실패 "$WORK/v-rb.md" "$E" 고정값 --blank-rows "$WORK/carry-rb"
o=$(cat "$WORK/vs.out")
has "7: 그 실패 문면은 프로브가 담은 런 id 를 든다" "$o" "런 id 20261121-4e3d8e05 를 담고 있어"
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 새 프로브 없이 대응만 준 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
has "7: 그 거절 문면은 런 id 를 든다" "$(cat "$WORK/rk.err")" "런 id 20261121-4e3d8e05"
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set "런:apply-probe=make probe${TAB}x" \
        --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 탭이 든 새 프로브의 --set 은 render-manifest 가 용법 오류 2 로 거절한다" "$rc/$out" "2/"
printf '5c 프로브\t%s\n5c\t0/21\n5c 점검\t%s\n' "$RB_NEW" "$(ack_line "$RB_NEW")" > "$WORK/asked-rb"
RB_SETS=(--set "런:apply-probe=$RB_NEW" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$(ack_line "$RB_NEW")")
rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-rb" "${RB_SETS[@]}" > "$WORK/v-rb5c.md"; rc=$?
check "7: 5c 로 다시 물은 프로브와 대응을 준 render-manifest 는 0 으로 끝난다" "$rc" "0"
check "7: 그 초안은 새 프로브를 역따옴표로 싣는다" \
  "$(grep -c '^\*\*적용 프로브\*\*: ' "$WORK/v-rb5c.md")/$(grep -cxF -- "**적용 프로브**: \`$RB_NEW\`" "$WORK/v-rb5c.md")" "1/1"
check "7: 그 초안의 대응 행은 새 프로브 바이트에 묶인다" \
  "$(grep -c '^- `적용 프로브 코드`' "$WORK/v-rb5c.md")/$(grep -cxF -- "$RB_NROW" "$WORK/v-rb5c.md")" "1/1"
mf_check "$WORK/v-rb5c.md"; rc=$?
check "7: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "5c 로 다시 물은 프로브와 대응을 실은 초안은 같은 --set 으로 통과한다" 통과 "$WORK/v-rb5c.md" "$WORK/asked-rb" "" \
  "${RB_SETS[@]}" --blank-rows "$WORK/carry-rb"
printf '5c 프로브\tmake probe\n5c\t0/21\n5c 점검\t%s\n' "$(ack_line "$RB_NEW")" > "$WORK/asked-rbx"
vs "5c 프로브 답과 다른 프로브 --set 은 실패한다" 실패 "$WORK/v-rb5c.md" "$WORK/asked-rbx" 확정값 \
  "${RB_SETS[@]}" --blank-rows "$WORK/carry-rb"
# The render wraps the new probe in one pair of backticks and the driver
# strips one from each end, so a value that starts or ends with a backtick
# would run as another probe than the one the new mapping row is hashed on.
RB_BT='test "$(cat REV)" = `git rev-parse HEAD`'
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set "런:apply-probe=$RB_BT" \
        --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 끝이 백틱인 새 프로브의 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
has "7: 그 거절 문면은 백틱을 든다" "$(cat "$WORK/rk.err")" "값이 백틱으로 시작하거나 끝납니다"
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set "런:apply-probe=\`$RB_NEW\`" \
        --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 백틱으로 감싼 새 프로브의 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
has "7: 그 거절 문면도 백틱을 든다" "$(cat "$WORK/rk.err")" "값이 백틱으로 시작하거나 끝납니다"
# A new probe with a backslash is compared as bytes: the draft that carries it
# passes the fixed-value and confirmed-value checks.
RB_BS='test -f "rev\.$CC_APPLY_RUN_ID" && printf "%s\n" ok'
RB_BSROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' "$RB_BS" | shasum -a 256 | cut -d' ' -f1)"
printf '5c 프로브\t%s\n5c\t0/21\n5c 점검\t%s\n' "$RB_BS" "$(ack_line "$RB_BS")" > "$WORK/asked-rbbs"
RB_BSSETS=(--set "런:apply-probe=$RB_BS" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$(ack_line "$RB_BS")")
rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-rbbs" "${RB_BSSETS[@]}" > "$WORK/v-rbbs.md"; rc=$?
check "7: 역슬래시가 든 새 프로브의 render-manifest 는 0 이고 대응 행이 그 바이트에 묶인다" \
  "$rc/$(grep -cxF -- "**적용 프로브**: \`$RB_BS\`" "$WORK/v-rbbs.md")/$(grep -cxF -- "$RB_BSROW" "$WORK/v-rbbs.md")" "0/1/1"
mf_check "$WORK/v-rbbs.md"; rc=$?
check "7: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "역슬래시가 든 새 프로브를 실은 초안은 같은 --set 으로 통과한다" 통과 "$WORK/v-rbbs.md" "$WORK/asked-rbbs" "" \
  "${RB_BSSETS[@]}" --blank-rows "$WORK/carry-rb"
VS_PREV="$BASE/docs/pipeline-run/RKARK.plan.md"
vac=$(rk verify --prev RKARK --base "$BASE")
PMA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGA=$(printf '%s\n' "$vac" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
out=$(rk render-manifest --prev RKARK --base "$BASE" --run-id RKARKN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set "런:apply-probe=$RB_NEW" 2>/dev/null); rc=$?
check "7: 런 id 를 담지 않은 프로브에 --set 런:apply-probe 는 지금처럼 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"

# (g3) A source with one apply per target. Every target's lines and rows are
# judged on their own: one target's answer neither serves nor drops another's.
MT_PR='make probe-rk'; MT_PW='make probe-web'
mt_h() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }
# mt_code <alias> <probe> <불필요>/<필요>, mt_ack <alias> <probe> [기준 커밋]
mt_code() { printf -- '- `적용 프로브 코드` | 대상=%s | 불필요=%s | 필요=%s | 프로브 sha256=%s\n' "$1" "${3%%/*}" "${3#*/}" "$(mt_h "$2")"; }
mt_ack() {
  printf -- '- `적용 점검` | 결과=통과 | 명령 sha256=%s | 프로브 sha256=%s | 진입 sha256=%064d | 대상=%s | 기준 커밋=%s | 미룸=0\n' \
    "$(mt_h "픽스처 배포 $1")" "$(mt_h "$2")" 0 "$1" "${3:-1111111111111111111111111111111111111111}"
}
# mt_prev <id> <rk probe> <web probe> [<row>…] — mk_prev's run with a second
# deploying target web and the two apply lines per target; the rows go last.
mt_prev() {
  local id="$1" m="$BASE/docs/pipeline-run/$1.plan.md" a="$2" b="$3"; shift 3
  P_PROBE=- P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_NOACK=1 mk_prev "$id"
  MT_A="$a" MT_B="$b" awk '
    /^\*\*대상 맵 다이제스트\*\*: / { print "**대상 맵 다이제스트**: @TD@"; next }
    /^\*\*구속 다이제스트\*\*: / { print "**구속 다이제스트**: @BD@"; next }
    /^- `target` [|] 별칭=rk [|]/ { print; sub(/별칭=rk [|]/, "별칭=web |"); sub(/홈=예/, "홈=아니오"); sub(/원격 슬러그=t\/rk [|]/, "원격 슬러그=t/web |"); print; next }
    /^\*\*적용 프로브\*\*: / { print "**적용 프로브**: (대상별)"; print "**적용 프로브@rk**: `" ENVIRON["MT_A"] "`"; print "**적용 프로브@web**: `" ENVIRON["MT_B"] "`"; next }
    /^\*\*적용 지점\*\*: / { print "**적용 지점**: (대상별)"; print "**적용 지점@rk**: `픽스처 배포 rk`"; print "**적용 지점@web**: `픽스처 배포 web`"; next }
    { print }' "$m" > "$m.mt" && mv "$m.mt" "$m"
  [ $# -eq 0 ] || printf '%s\n' "$@" >> "$m"
  seal "$m"
}
# mt_src <id> — that run as the source of the render and verify-subset calls.
mt_src() {
  local v; v=$(rk verify --prev "$1" --base "$BASE"); MT_ID="$1"
  VS_PREV="$BASE/docs/pipeline-run/$1.plan.md"
  VS_PMSHA=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
  VS_PGSHA=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
}
mt_render() {
  rk render-manifest --prev "$MT_ID" --base "$BASE" --run-id "${MT_ID}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$VS_PMSHA" --expect-grant-sha256 "$VS_PGSHA" "$@"
}
# mt_refuse <label> <text> <set>… — a render refused with no draft, naming why.
mt_refuse() {
  local l="$1" t="$2" o r; shift 2
  o=$(mt_render "$@"); r=$?
  check "7: $l — 초안 없이 거절한다" "$( [ "$r" != 0 ] && echo 거절 || echo 통과)/$o" "거절/"
  has "7: $l — 문면" "$(cat "$WORK/rk.err")" "$t"
}
mt_lines() { grep -E '^\*\*적용 (지점|프로브)(@[^*]*)?\*\*: ' "$1"; }
mt_count() { printf '%s/%s' "$(grep -c '^- `적용 프로브 코드`' "$1")" "$(grep -c '^- `적용 점검`' "$1")"; }

MT_C0=$(printf '%040d' 0)
MT_CR=$(mt_code rk "$MT_PR" 0/21); MT_CW=$(mt_code web "$MT_PW" 0/22)
MT_KR=$(mt_ack rk "$MT_PR"); MT_KW=$(mt_ack web "$MT_PW")
mt_prev RKMT "$MT_PR" "$MT_PW" "$MT_CR" "$MT_CW" "$(mt_ack rk "$MT_PR" "$MT_C0")" "$(mt_ack web "$MT_PW" "$MT_C0")"; fx_done
mf_check "$BASE/docs/pipeline-run/RKMT.plan.md"; rc=$?
check "7: 적용이 대상별인 원천이 check_manifest 를 통과한다 (다음 단언이 공허하지 않다)" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
check "7: 적용이 대상별인 원천의 graph 는 순수 이다" "$(col "$(rk graph --prev RKMT --base "$BASE")" 그래프)" "순수"
mt_prev RKMTX "$MT_PR" "$MT_PW" "$MT_CR" "$MT_CW"; fx_done
check "7: 적용 점검 행이 없는 대상별 원천의 graph 도 배포 대상마다 대신할 행을 세워 순수 이다" \
  "$(col "$(rk graph --prev RKMTX --base "$BASE")" 그래프)" "순수"
mt_src RKMT
mt_render > "$WORK/v-mt0.md"; rc=$?
check "7: 대상별 원천의 render-manifest 는 대응 행을 모두 옮기고 점검 행은 옮기지 않는다" "$rc/$(mt_count "$WORK/v-mt0.md")" "0/2/0"
check "7: 대상별 원천의 적용 줄이 바이트 그대로 옮겨진다" "$(mt_lines "$WORK/v-mt0.md")" "$(mt_lines "$VS_PREV")"
vs "대상별 원천에서 점검 행이 하나도 없는 초안은 실패한다" 실패 "$WORK/v-mt0.md" "$E"
has "7: 그 실패 문면은 행이 없는 대상을 모두 든다" "$(cat "$WORK/vs.out")" "— 행이 없는 대상: rk, web"
blanks "$WORK/blanks-mt"
printf '5c 점검 rk\t%s\n5c 점검 web\t%s\n' "$MT_KR" "$MT_KW" > "$WORK/asked-mt"
MT_KSETS=(--set "런:apply-check=$MT_KR" --set "런:apply-check=$MT_KW")
mt_render --asked "$WORK/asked-mt" --set "런:apply-check=$MT_KR" > "$WORK/v-mt1.md"
vs "대상 하나의 점검만 실은 대상별 초안은 실패한다" 실패 "$WORK/v-mt1.md" "$WORK/asked-mt" "" --set "런:apply-check=$MT_KR" \
  --blank-rows "$WORK/blanks-mt"
has "7: 그 실패 문면은 빠진 대상만 든다" "$(cat "$WORK/vs.out")" "— 행이 없는 대상: web"
mt_render --asked "$WORK/asked-mt" "${MT_KSETS[@]}" > "$WORK/v-mt2.md"; rc=$?
check "7: 되풀이한 --set 런:apply-check 는 배포 대상마다 한 행을 쓴다" \
  "$rc/$(mt_count "$WORK/v-mt2.md")/$(grep -cxF -- "$MT_KR" "$WORK/v-mt2.md")/$(grep -cxF -- "$MT_KW" "$WORK/v-mt2.md")" "0/2/2/1/1"
mf_check "$WORK/v-mt2.md"; rc=$?
check "7: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
vs "대상마다 점검을 다시 답한 대상별 초안은 통과한다" 통과 "$WORK/v-mt2.md" "$WORK/asked-mt" "" "${MT_KSETS[@]}" --blank-rows "$WORK/blanks-mt"
printf '5c 점검 rk\t%s\n' "$MT_KR" > "$WORK/asked-mt1"
vs "한 대상의 5c 점검 답이 없는 --set 은 실패한다" 실패 "$WORK/v-mt2.md" "$WORK/asked-mt1" 확정값 "${MT_KSETS[@]}" --blank-rows "$WORK/blanks-mt"
awk '/^\*\*적용 지점@web\*\*: / { sub(/배포 web/, "배포 딴것") } { print }' "$WORK/v-mt2.md" > "$WORK/v-mt2c.md"
vs "한 대상의 적용 지점이 바뀐 초안은 실패한다" 실패 "$WORK/v-mt2c.md" "$WORK/asked-mt" "" "${MT_KSETS[@]}" --blank-rows "$WORK/blanks-mt"
has "7: 그 실패 문면은 바뀐 대상의 줄을 든다" "$(cat "$WORK/vs.out")" "적용 지점@web 가 원천과 다릅니다"
sed 's/| 필요=22 |/| 필요=23 |/' "$WORK/v-mt2.md" > "$WORK/v-mt2d.md"
vs "한 대상의 대응 행이 바뀐 초안은 실패한다" 실패 "$WORK/v-mt2d.md" "$WORK/asked-mt" "" "${MT_KSETS[@]}" --blank-rows "$WORK/blanks-mt"
has "7: 그 실패 문면은 대응 행의 대상을 든다" "$(cat "$WORK/vs.out")" "대상 web: 적용 프로브 코드 행이 원천과 다릅니다"
# A target that deploys only in the draft has no line the source could carry.
awk '/^- `target` [|] 별칭=web [|]/ { print; sub(/별칭=web [|]/, "별칭=new |"); sub(/원격 슬러그=t\/web [|]/, "원격 슬러그=t/new |"); print; next } { print }' \
  "$WORK/v-mt2.md" > "$WORK/v-mt2n.md"
vs "원천에서 배포하지 않던 대상이 배포 대상인 대상별 초안은 실패한다" 실패 "$WORK/v-mt2n.md" "$WORK/asked-mt" 고정값 "${MT_KSETS[@]}" \
  --blank-rows "$WORK/blanks-mt"
has "7: 그 실패 문면은 그 대상을 이름으로 든다" "$(cat "$WORK/vs.out")" "대상 new 은 원천에서 배포 대상이 아니라 적용 지점@new 줄이 없습니다"
hasnt "7: 그 실패 문면은 원천에서 배포하던 대상을 들지 않는다" "$(cat "$WORK/vs.out")" "대상 web 은 원천에서 배포 대상이 아니라"
mt_refuse "같은 대상의 점검 행 둘" "--set 런:apply-check 가 대상 rk 로 두 번 주어졌습니다" \
  --set "런:apply-check=$MT_KR" --set "런:apply-check=$(mt_ack rk "$MT_PR" "$MT_C0")"
mt_refuse "대상 칸이 없는 점검 행" "--set 런:apply-check 의 행에 대상이 없습니다" \
  --set "런:apply-check=$(printf '%s' "$MT_KR" | sed 's/ | 대상=rk//')"
mt_refuse "대상별 원천의 런 범위 대응" "--set apply-probe-codes 의 범위는 대상 별칭입니다" --set '런:apply-probe-codes=0/21'
mt_refuse "대상별 원천의 런 범위 프로브" "--set apply-probe 의 범위는 대상 별칭입니다" --set "런:apply-probe=$RB_NEW"
mt_refuse "이어받는 대응 행이 있는 대상의 대응" "빈칸이 아닙니다" --set 'rk:apply-probe-codes=0/23'
mt_src RKARK
mt_refuse "한 줄 원천의 대상 범위 대응" "--set apply-probe-codes 의 범위는 런입니다" --set 'rk:apply-probe-codes=0/21'
mt_refuse "한 줄 원천의 대상 범위 프로브" "--set apply-probe 의 범위는 런입니다" --set "rk:apply-probe=$RB_NEW"
mt_refuse "한 줄 원천의 점검 행 둘" "--set 런:apply-check 가 두 번 주어졌습니다" "${ACK_SET[@]}" "${ACK_SET[@]}"

# One target's probe names a run id: that target alone is asked again, and the
# other target's probe and mapping stay as they are.
mt_prev RKMB "$MT_PR" "$RB_OLD" "$MT_CR" "$(mt_code web "$RB_OLD" 0/22)" \
  "$(mt_ack rk "$MT_PR" "$MT_C0")" "$(mt_ack web "$RB_OLD" "$MT_C0")"; fx_done
mt_src RKMB
"$BASH" "$KD" --carry "$VS_PREV" --kickoff-at "$KAT1" --expect-sha256 "$VS_PMSHA" > "$WORK/carry-mb" 2>/dev/null
check "7: 한 대상의 프로브만 런 id 를 담으면 실제 --carry 는 그 대상만 다시 묻는다" \
  "$(awk -F'\t' '$1 == "이어받지 않음" && ($3 == "apply-probe" || $3 == "apply-probe-codes") { print $2"|"$3 }' "$WORK/carry-mb")" \
  "t/web|apply-probe
t/web|apply-probe-codes"
mt_render > "$WORK/v-mb0.md"; rc=$?
check "7: 그 원천의 --set 없는 초안은 다른 대상의 대응 행만 옮긴다" \
  "$rc/$(mt_count "$WORK/v-mb0.md")/$(grep -cxF -- "$MT_CR" "$WORK/v-mb0.md")" "0/1/0/1"
vs "런 id 를 담은 대상을 다시 묻지 않은 초안은 실패한다" 실패 "$WORK/v-mb0.md" "$E" 고정값 --blank-rows "$WORK/carry-mb"
has "7: 그 실패 문면은 다시 물을 대상과 키를 든다" "$(cat "$WORK/vs.out")" "--set web:apply-probe)가 필요합니다"
hasnt "7: 그 실패 문면은 다른 대상을 다시 묻지 않는다" "$(cat "$WORK/vs.out")" "--set rk:apply-probe"
mt_refuse "새 프로브 없이 대응만 준 대상" "새 프로브(--set web:apply-probe)도 함께" --set 'web:apply-probe-codes=0/22'
MT_KB=$(mt_ack web "$RB_NEW")
printf '5c 프로브 web\t%s\n5c 대응 web\t0/22\n5c 점검 rk\t%s\n5c 점검 web\t%s\n' "$RB_NEW" "$MT_KR" "$MT_KB" > "$WORK/asked-mb"
MT_BSETS=(--set "web:apply-probe=$RB_NEW" --set 'web:apply-probe-codes=0/22' --set "런:apply-check=$MT_KR" --set "런:apply-check=$MT_KB")
mt_render --asked "$WORK/asked-mb" "${MT_BSETS[@]}" > "$WORK/v-mb1.md"; rc=$?
check "7: 다시 답한 대상의 프로브와 대응만 새로 쓰인다" \
  "$rc/$(mt_count "$WORK/v-mb1.md")/$(grep -cxF -- "$MT_CR" "$WORK/v-mb1.md")/$(grep -cxF -- "$(mt_code web "$RB_NEW" 0/22)" "$WORK/v-mb1.md")/$(mt_lines "$WORK/v-mb1.md" | grep -cxF -e "**적용 프로브@rk**: \`$MT_PR\`" -e "**적용 프로브@web**: \`$RB_NEW\`")" \
  "0/2/2/1/1/2"
mf_check "$WORK/v-mb1.md"; rc=$?
check "7: 그 초안이 check_manifest 를 통과한다 (대상별 다시 물음)" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
vs "다시 답한 대상별 초안은 실제 --carry 출력과 같은 --set 으로 통과한다" 통과 "$WORK/v-mb1.md" "$WORK/asked-mb" "" \
  "${MT_BSETS[@]}" --blank-rows "$WORK/carry-mb"
printf '5c 프로브 web\tmake probe\n5c 대응 web\t0/22\n5c 점검 rk\t%s\n5c 점검 web\t%s\n' "$MT_KR" "$MT_KB" > "$WORK/asked-mbx"
vs "그 대상의 5c 프로브 답과 다른 --set 은 실패한다" 실패 "$WORK/v-mb1.md" "$WORK/asked-mbx" 확정값 \
  "${MT_BSETS[@]}" --blank-rows "$WORK/carry-mb"

# A seat's link asks nothing, so it stops at the first render and says which
# targets lack a check.
P_EXTRA='- `재킥오프` | 연쇄 상한=3 | 길이=PT48H0M0S | 사유=픽스처' mt_prev RKMS "$MT_PR" "$MT_PW" "$MT_CR" "$MT_CW" \
  "$(mt_ack rk "$MT_PR" "$MT_C0")" "$(mt_ack web "$MT_PW" "$MT_C0")"
seat_end 마감
P_GCUT=배포 seat_link RKMS RKMS1
check "7: 적용이 대상별인 좌석 원천도 render-manifest --auto 가 1 이다" "$SL_RC/$SL_VS" "1/"
has "7: 그 거절은 점검이 없는 대상을 모두 든다" "$(cat "$WORK/sl.rerr")" "필요합니다 — 행이 없는 대상: rk, web"
P_GCUT=배포 seat_link RKMS RKMS2 --check-draft
check "7: 적용이 대상별인 좌석 원천은 --check-draft 도 1 이다" "$SL_RC/$SL_VS" "1/"
has "7: 그 --check-draft 거절도 점검이 없는 대상을 모두 든다" "$(cat "$WORK/sl.rerr")" "필요합니다 — 행이 없는 대상: rk, web"
hasnt "7: 그 --check-draft 거절은 점검 대상을 내지 않는다" "$(cat "$WORK/sl.rerr")" "점검 대상"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"

# (h) The label acknowledgement rows are carried in the place the shape rows
# are, and a row the previous run did not hold passes only under a 5u answer
# that came with an added target or a cutpoint raised by 7.7.
LA_ROW="- \`라벨 인정\` | 대상=rk | 체크=api-surface-guard | 라벨=surface-change | 사유=픽스처"
P_EXTRA="$LA_ROW" mk_prev RKLA; fx_done
mf_check "$BASE/docs/pipeline-run/RKLA.plan.md"; rc=$?
check "7: 라벨 인정 행을 가진 원천이 check_manifest 를 통과한다" "$rc" "0"
vla=$(rk verify --prev RKLA --base "$BASE")
PML=$(printf '%s\n' "$vla" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGL=$(printf '%s\n' "$vla" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
rk graph --prev RKLA --base "$BASE" --expect-sha256 "$PML" >/dev/null
rk render-manifest --prev RKLA --base "$BASE" --run-id RKNL --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PML" --expect-grant-sha256 "$PGL" > "$WORK/v-la.md"; rc=$?
check "7: 라벨 인정 행을 가진 원천의 render-manifest 는 0 으로 끝난다" "$rc" "0"
check "7: 라벨 인정 행이 초안에 바이트 그대로 하나 옮겨진다" \
  "$(grep -c '^- `라벨 인정`' "$WORK/v-la.md")/$(grep -cxF -- "$LA_ROW" "$WORK/v-la.md")" "1/1"
VS_PREV="$BASE/docs/pipeline-run/RKLA.plan.md"; VS_PMSHA="$PML"; VS_PGSHA="$PGL"
vs "라벨 인정 행이 원천과 같은 초안은 통과한다" 통과 "$WORK/v-la.md" "$E"
# A --rows file replaces the source's shape, auto-adoption and label rows, so
# a re-kickoff that passes one, the seat's included, writes the carried label
# row into it; a file without that row drops it from the draft.
grep -E '^- `(사전 인가` \| 형태=|자동 채택`|라벨 인정`)' "$BASE/docs/pipeline-run/RKLA.plan.md" > "$WORK/rows-la"
rk render-manifest --prev RKLA --base "$BASE" --run-id RKNL --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PML" --expect-grant-sha256 "$PGL" --rows "$WORK/rows-la" > "$WORK/v-la-rows.md"; rc=$?
check "7: 원천의 라벨 인정 행을 담은 --rows 로 render-manifest 는 0 이고 그 행이 하나 남는다" \
  "$rc/$(grep -c '^- `라벨 인정`' "$WORK/v-la-rows.md")/$(grep -cxF -- "$LA_ROW" "$WORK/v-la-rows.md")" "0/1/1"
check "7: 원천의 형태·자동 채택·라벨 인정 행을 모두 담은 --rows 의 초안에 그 행들이 바이트 그대로 남는다" \
  "$(wc -l < "$WORK/rows-la" | tr -d ' ')/$(grep -cxFf "$WORK/rows-la" "$WORK/v-la-rows.md")/$(grep -cE '^- `(사전 인가` \| 형태=|자동 채택`|라벨 인정`)' "$WORK/v-la-rows.md")" "3/3/3"
vs "원천의 라벨 인정 행을 담은 --rows 의 초안은 통과한다" 통과 "$WORK/v-la-rows.md" "$E"
: > "$WORK/rows-none"
rk render-manifest --prev RKLA --base "$BASE" --run-id RKNL --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PML" --expect-grant-sha256 "$PGL" --rows "$WORK/rows-none" > "$WORK/v-la-norows.md"; rc=$?
check "7: 라벨 인정 행이 없는 --rows 는 원천의 라벨 인정 행을 초안에서 뺀다" \
  "$rc/$(grep -c '^- `라벨 인정`' "$WORK/v-la-norows.md")" "0/0"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
{ cat "$NM1"; printf '%s\n' "$LA_ROW"; } > "$WORK/v-la-add.md"
vs "원천에 없는 라벨 인정 행을 5u 답 없이 더한 초안은 실패한다" 실패 "$WORK/v-la-add.md" "$E" 행
# The answers are recorded as the re-kickoff document records them: one key
# per (target, check) pair and the option label as the answer.
printf '5u rk api-surface-guard\t인정함\n' > "$WORK/asked-5u"
vs "대상 추가도 7.7 절단점 답도 없이 5u 가 있으면 실패한다" 실패 "$WORK/v-la-add.md" "$WORK/asked-5u" 대상추가
printf '7.7 절단점 other\t머지\n' >> "$WORK/asked-5u"
vs "다른 대상의 7.7 절단점 답은 5u 답을 받치지 않는다" 실패 "$WORK/v-la-add.md" "$WORK/asked-5u" 대상추가
printf '7.7 절단점 rk\t머지\n' >> "$WORK/asked-5u"
o=$(rk verify-subset "$WORK/v-la-add.md" "$VS_PREV" --expect-sha256 "$VS_PMSHA" --expect-grant-sha256 "$VS_PGSHA" --asked "$WORK/asked-5u")
check "7: 그 쌍의 5u 답 「인정함」으로 덮인 라벨 인정 행은 행 검사를 지난다" \
  "$(printf '%s\n' "$o" | awk -F'\t' '$1 == "검사" && $2 == "행" { print $3 }')" "통과"
check "7: 같은 대상의 7.7 절단점 답과 함께 온 5u 답은 대상추가 검사를 지난다" \
  "$(printf '%s\n' "$o" | awk -F'\t' '$1 == "검사" && $2 == "대상추가" { print $3 }')" "통과"
printf '5u rk api-surface-guard\t행을 두지 않음 — 그 체크가 실패하면 그 세그먼트는 사람에게 멈춥니다\n7.7 절단점 rk\t머지\n' > "$WORK/asked-5u-no"
vs "그 쌍의 5u 답이 「행을 두지 않음」이면 라벨 인정 행은 덮이지 않는다" 실패 "$WORK/v-la-add.md" "$WORK/asked-5u-no" 행
printf '5u rk other-check\t인정함\n7.7 절단점 rk\t머지\n' > "$WORK/asked-5u-other"
vs "다른 체크의 5u 답은 라벨 인정 행을 덮지 않는다" 실패 "$WORK/v-la-add.md" "$WORK/asked-5u-other" 행

# The interview copy.
out=$(rk render-interview --prev RKIV --base "$BASE" --expect-sha256 "$PMI"); rc=$?
check "7: render-interview 는 0 으로 끝난다" "$rc" "0"
check "7: 인터뷰 복사본의 sha256 이 원천 행과 같다" "$(printf '%s\n' "$out" | shasum -a 256 | cut -d' ' -f1)" "$(sha "$BASE/docs/pipeline-run/RKIV.interview.md")"
printf 'x' >> "$BASE/docs/pipeline-run/RKIV.interview.md"
out=$(rk render-interview --prev RKIV --base "$BASE" 2>/dev/null); rc=$?
check "7: 원천 인터뷰가 행과 다르면 render-interview 는 1 이고 출력이 없다" "$rc/$out" "1/"

# render-manifest refuses a source that moved after it was verified.
out=$(rk render-manifest --prev "$SRC" --base "$BASE" --run-id RKN8 --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$OLDBASESHA" --expect-grant-sha256 "$PGSHA" 2>/dev/null); rc=$?
check "7: 검증한 해시와 다른 원천에서 render-manifest 는 1 이고 출력이 없다" "$rc/$out" "1/"
[ "$rc" = "1" ] || tail -2 "$WORK/rk.err" >&2

# (g) `플러그인 허용` rows on the person's path. The account has notion and
# figma; the source carries notion's row, and figma is a default 5o confirmed
# for a blank, appended through --rows with its blank row, its 5o line and its
# answer in the confirmation line.
pa_acct "$PA_N" "$PA_O"
PA_ROW7="- \`플러그인 허용\` | 플러그인=$PA_N | 사유=픽스처"
PA_DEF="- \`플러그인 허용\` | 플러그인=$PA_O | 사유=킥오프 기본값"
P_EXTRA="$PA_ROW7" mk_prev RKPH; fx_done
PMH=$(sha "$BASE/docs/pipeline-run/RKPH.plan.md"); PGH=$(sha "$BASE/docs/pipeline-grant/RKPH.md")
VS_PREV="$BASE/docs/pipeline-run/RKPH.plan.md"; VS_PMSHA="$PMH"; VS_PGSHA="$PGH"
# ph_render <out> <args…> — render-manifest from RKPH.
ph_render() {
  local o="$1"; shift
  rk render-manifest --prev RKPH --base "$BASE" --run-id RKNP --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMH" --expect-grant-sha256 "$PGH" "$@" > "$o"
}
ph_render "$WORK/v-pa0.md" --asked "$E"; rc=$?
check "7: 플러그인 행을 가진 원천의 render-manifest 는 0 이고 그 행을 바이트 그대로 하나 옮긴다" \
  "$rc/$(grep -c '^- `플러그인 허용`' "$WORK/v-pa0.md")/$(grep -cxF -- "$PA_ROW7" "$WORK/v-pa0.md")" "0/1/1"
mf_check "$WORK/v-pa0.md"; rc=$?
check "7: 플러그인 행을 이어 쓴 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "이어 쓴 플러그인 행만 가진 사람 초안은 통과한다" 통과 "$WORK/v-pa0.md" "$E"
grep -vxF -- "$PA_ROW7" "$WORK/v-pa0.md" > "$WORK/v-pa0-drop.md"
vs "키가 켬인 앞선 행을 뺀 사람 초안은 실패한다" 실패 "$WORK/v-pa0-drop.md" "$E" 플러그인
sed '/^- `플러그인 허용`/s/| 사유=픽스처$/| 사유=바뀜/' "$WORK/v-pa0.md" > "$WORK/v-pa0-ch.md"
vs "앞선 행과 바이트가 다른 플러그인 행의 사람 초안은 실패한다" 실패 "$WORK/v-pa0-ch.md" "$E" 플러그인

# The --rows file is the whole set of shape and auto-adoption rows: with no
# question asked about them, the source's rows are copied into it verbatim.
PH_SHAPE=$(grep -E '^- `(사전 인가` \| 형태=|자동 채택`)' "$BASE/docs/pipeline-run/RKPH.plan.md")
{ printf '%s\n' "$PH_SHAPE"; printf '%s\n' "$PA_DEF"; } > "$WORK/rows-pa"
printf '5o 런:plugin-allow=%s\t런:plugin-allow=%s\n' "$PA_O" "$PA_O" > "$WORK/asked-pa"
blanks "$WORK/blanks-pa" "런${TAB}plugin-allow${TAB}$PA_O"
ph_render "$WORK/v-pa1.md" --asked "$WORK/asked-pa" --rows "$WORK/rows-pa"; rc=$?
check "7: --rows 의 플러그인 행을 받은 render-manifest 는 0 이다" "$rc" "0"
[ "$rc" = 0 ] || tail -2 "$WORK/rk.err" >&2
check "7: 덧붙인 행은 이어 쓴 행 뒤, 출처 행 앞에 온다" \
  "$(grep -E '^- `(플러그인 허용` |사전 인가` \| 이어받은 런=)' "$WORK/v-pa1.md" | awk -F' [|] ' '{ print $2 }' | paste -sd/ -)" \
  "플러그인=$PA_N/플러그인=$PA_O/이어받은 런=RKPH"
has "7: 사용자 확인 문면이 5o 의 플러그인 답을 적는다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$WORK/v-pa1.md")" " / 런:plugin-allow=$PA_O"
check "7: 원천에는 사전 인가 형태 행과 자동 채택 행이 하나씩 있다" \
  "$(printf '%s\n' "$PH_SHAPE" | grep -c '^- `사전 인가` | 형태=')/$(printf '%s\n' "$PH_SHAPE" | grep -c '^- `자동 채택`')" "1/1"
check "7: 앞선 형태·자동 채택 행을 옮겨 적은 --rows 는 그 행을 바이트 그대로 잇는다" \
  "$(grep -E '^- `(사전 인가` \| 형태=|자동 채택`)' "$WORK/v-pa1.md")" "$PH_SHAPE"
# The render alone: a --rows file holding one plugin row and no shape or
# auto-adoption row — what a person who declined the carried rows and confirmed
# one plugin default passes — must not let the source's rows survive.
printf '%s\n' "$PA_DEF" > "$WORK/rows-pa-only"
ph_render "$WORK/v-pa2.md" --asked "$WORK/asked-pa" --rows "$WORK/rows-pa-only"; rc=$?
check "7: 플러그인 행만 든 --rows 의 render-manifest 는 0 이고 덧붙인 행을 지닌다" \
  "$rc/$(grep -cxF -- "$PA_DEF" "$WORK/v-pa2.md")" "0/1"
check "7: 플러그인 행만 든 --rows 는 앞선 형태·자동 채택 행을 남기지 않는다" \
  "$(grep -cE '^- `(사전 인가` \| 형태=|자동 채택`)' "$WORK/v-pa2.md")" "0"
: > "$WORK/rows-none"
ph_render "$WORK/v-pa3.md" --asked "$E" --rows "$WORK/rows-none"; rc=$?
check "7: 빈 --rows 는 앞선 형태·자동 채택 행을 남기지 않는다" \
  "$rc/$(grep -cE '^- `(사전 인가` \| 형태=|자동 채택`)' "$WORK/v-pa3.md")" "0/0"
mf_check "$WORK/v-pa1.md"; rc=$?
check "7: 기본값 행을 덧붙인 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "5o 확정 기본값을 덧붙인 초안은 --set 없이 --blank-rows 를 적재해 통과한다" 통과 "$WORK/v-pa1.md" "$WORK/asked-pa" "" \
  --blank-rows "$WORK/blanks-pa"
vs "--blank-rows 가 없으면 덧붙인 플러그인 행은 실패한다" 실패 "$WORK/v-pa1.md" "$WORK/asked-pa" 플러그인
{ printf 'cc-rekick v1\n'; tail -n +2 "$WORK/blanks-pa"; } > "$WORK/blanks-pa-hdr"
vs "머리가 다른 빈칸 행 파일로는 덧붙인 플러그인 행이 실패한다" 실패 "$WORK/v-pa1.md" "$WORK/asked-pa" 플러그인 \
  --blank-rows "$WORK/blanks-pa-hdr"
blanks "$WORK/blanks-pa-other" "런${TAB}cost-ceiling${TAB}12"
vs "빈칸 행에 없는 키를 덧붙인 초안은 실패한다" 실패 "$WORK/v-pa1.md" "$WORK/asked-pa" 플러그인 \
  --blank-rows "$WORK/blanks-pa-other"
vs "5o 줄 없이 덧붙인 플러그인 행은 실패한다" 실패 "$WORK/v-pa1.md" "$E" 플러그인 --blank-rows "$WORK/blanks-pa"
sed '/^- `플러그인 허용`/s/| 사유=킥오프 기본값$/| 사유=다른 사유/' "$WORK/v-pa1.md" > "$WORK/v-pa1-r.md"
vs "사유가 킥오프 기본값이 아닌 덧붙임은 실패한다" 실패 "$WORK/v-pa1-r.md" "$WORK/asked-pa" 플러그인 \
  --blank-rows "$WORK/blanks-pa"
sed "s| / 런:plugin-allow=$PA_O||" "$WORK/v-pa1.md" > "$WORK/v-pa1-c.md"
vs "사용자 확인 문면에 플러그인 답이 없는 덧붙임은 실패한다" 실패 "$WORK/v-pa1-c.md" "$WORK/asked-pa" 플러그인 \
  --blank-rows "$WORK/blanks-pa"
pa_acct "$PA_N"
vs "덧붙인 키가 지금 켬이 아니면 실패한다" 실패 "$WORK/v-pa1.md" "$WORK/asked-pa" 플러그인 --blank-rows "$WORK/blanks-pa"
pa_acct "$PA_N" "$PA_O"
# Rows --rows may not add.
printf '%s\n' '- `플러그인 허용` | 플러그인=badkey | 사유=킥오프 기본값' > "$WORK/rows-pa-bad"
ph_render "$WORK/v-pax.md" --rows "$WORK/rows-pa-bad"; rc=$?
check "7: 모양이 틀린 --rows 플러그인 행은 render-manifest 가 1 이고 출력이 없다" "$rc/$(cat "$WORK/v-pax.md")" "1/"
has "7: 그 거절은 형식을 짚는다" "$(cat "$WORK/rk.err")" "플러그인 허용 행 형식이 어긋났습니다"
printf '%s\n' "- \`플러그인 허용\` | 플러그인=$PA_N | 사유=킥오프 기본값" > "$WORK/rows-pa-dup"
ph_render "$WORK/v-pax.md" --rows "$WORK/rows-pa-dup"; rc=$?
check "7: 이어 쓴 키와 같은 키의 --rows 행은 render-manifest 가 1 이고 출력이 없다" "$rc/$(cat "$WORK/v-pax.md")" "1/"
has "7: 그 거절은 이어 쓰는 행을 짚는다" "$(cat "$WORK/rk.err")" "앞선 런에서 이어 쓰는 행이 이미 있습니다"
printf '%s\n%s\n' "$PA_DEF" "$PA_DEF" > "$WORK/rows-pa-two"
ph_render "$WORK/v-pax.md" --rows "$WORK/rows-pa-two"; rc=$?
check "7: --rows 안에서 같은 키가 두 번이면 render-manifest 가 1 이다" "$rc" "1"
has "7: 그 거절은 두 행을 짚는다" "$(cat "$WORK/rk.err")" "행이 둘 이상입니다"
printf '%s\n' '- `플러그인 허용` | 플러그인=cc-cmds@inline | 사유=킥오프 기본값' > "$WORK/rows-pa-inl"
ph_render "$WORK/v-pax.md" --rows "$WORK/rows-pa-inl"; rc=$?
check "7: @inline 키의 --rows 행은 render-manifest 가 1 이다" "$rc" "1"
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"
rm -rf "$CLAUDE_CONFIG_DIR"; mkdir -p "$CLAUDE_CONFIG_DIR"

# (h) `계정 이전 허용` rows on the person's path. Nothing is judged again: the
# source's row carries byte for byte, and acct-b is a default 5o confirmed for a
# blank, appended through --rows with its blank row, its 5o line and its answer
# in the confirmation line.
FA_ROW7="- \`계정 이전 허용\` | 계정=acct-a | 사유=픽스처"
FA_DEF="- \`계정 이전 허용\` | 계정=acct-b | 사유=킥오프 기본값"
P_EXTRA="$FA_ROW7" mk_prev RKFH; fx_done
FMH=$(sha "$BASE/docs/pipeline-run/RKFH.plan.md"); FGH=$(sha "$BASE/docs/pipeline-grant/RKFH.md")
VS_PREV="$BASE/docs/pipeline-run/RKFH.plan.md"; VS_PMSHA="$FMH"; VS_PGSHA="$FGH"
# fh_render <out> <args…> — render-manifest from RKFH.
fh_render() {
  local o="$1"; shift
  rk render-manifest --prev RKFH --base "$BASE" --run-id RKNF --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$FMH" --expect-grant-sha256 "$FGH" "$@" > "$o"
}
fh_render "$WORK/v-fa0.md" --asked "$E"; rc=$?
check "7: 계정 이전 행을 가진 원천의 render-manifest 는 0 이고 그 행을 바이트 그대로 하나 옮긴다" \
  "$rc/$(grep -c '^- `계정 이전 허용`' "$WORK/v-fa0.md")/$(grep -cxF -- "$FA_ROW7" "$WORK/v-fa0.md")" "0/1/1"
mf_check "$WORK/v-fa0.md"; rc=$?
check "7: 계정 이전 행을 이어 쓴 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "이어 쓴 계정 이전 행만 가진 사람 초안은 통과한다" 통과 "$WORK/v-fa0.md" "$E"
grep -vxF -- "$FA_ROW7" "$WORK/v-fa0.md" > "$WORK/v-fa0-drop.md"
vs "앞선 계정 이전 행을 뺀 사람 초안은 실패한다" 실패 "$WORK/v-fa0-drop.md" "$E" '계정 이전'
sed '/^- `계정 이전 허용`/s/| 사유=픽스처$/| 사유=바뀜/' "$WORK/v-fa0.md" > "$WORK/v-fa0-ch.md"
vs "앞선 행과 바이트가 다른 계정 이전 행의 사람 초안은 실패한다" 실패 "$WORK/v-fa0-ch.md" "$E" '계정 이전'

FH_SHAPE=$(grep -E '^- `(사전 인가` \| 형태=|자동 채택`)' "$BASE/docs/pipeline-run/RKFH.plan.md")
{ printf '%s\n' "$FH_SHAPE"; printf '%s\n' "$FA_DEF"; } > "$WORK/rows-fa"
printf '5o 런:account-failover=acct-b\t런:account-failover=acct-b\n' > "$WORK/asked-fa"
blanks "$WORK/blanks-fa" "런${TAB}account-failover${TAB}acct-b"
fh_render "$WORK/v-fa1.md" --asked "$WORK/asked-fa" --rows "$WORK/rows-fa"; rc=$?
check "7: --rows 의 계정 이전 행을 받은 render-manifest 는 0 이다" "$rc" "0"
[ "$rc" = 0 ] || tail -2 "$WORK/rk.err" >&2
check "7: 덧붙인 계정 이전 행은 이어 쓴 행 뒤에 온다" \
  "$(grep -E '^- `계정 이전 허용` ' "$WORK/v-fa1.md" | awk -F' [|] ' '{ print $2 }' | paste -sd/ -)" "계정=acct-a/계정=acct-b"
has "7: 사용자 확인 문면이 5o 의 계정 이전 답을 적는다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$WORK/v-fa1.md")" " / 런:account-failover=acct-b"
mf_check "$WORK/v-fa1.md"; rc=$?
check "7: 계정 이전 기본값 행을 덧붙인 초안이 check_manifest 를 통과한다" "$rc" "0"
vs "5o 확정 계정 이전 기본값을 덧붙인 초안은 --blank-rows 를 적재해 통과한다" 통과 "$WORK/v-fa1.md" "$WORK/asked-fa" "" \
  --blank-rows "$WORK/blanks-fa"
vs "--blank-rows 가 없으면 덧붙인 계정 이전 행은 실패한다" 실패 "$WORK/v-fa1.md" "$WORK/asked-fa" '계정 이전'
vs "5o 줄 없이 덧붙인 계정 이전 행은 실패한다" 실패 "$WORK/v-fa1.md" "$E" '계정 이전' --blank-rows "$WORK/blanks-fa"
sed '/^- `계정 이전 허용` | 계정=acct-b/s/| 사유=킥오프 기본값$/| 사유=다른 사유/' "$WORK/v-fa1.md" > "$WORK/v-fa1-r.md"
vs "사유가 킥오프 기본값이 아닌 계정 이전 덧붙임은 실패한다" 실패 "$WORK/v-fa1-r.md" "$WORK/asked-fa" '계정 이전' \
  --blank-rows "$WORK/blanks-fa"
sed "s| / 런:account-failover=acct-b||" "$WORK/v-fa1.md" > "$WORK/v-fa1-c.md"
vs "사용자 확인 문면에 계정 이전 답이 없는 덧붙임은 실패한다" 실패 "$WORK/v-fa1-c.md" "$WORK/asked-fa" '계정 이전' \
  --blank-rows "$WORK/blanks-fa"
# Rows --rows may not add.
printf '%s\n' '- `계정 이전 허용` | 계정=Bad_Id | 사유=킥오프 기본값' > "$WORK/rows-fa-bad"
fh_render "$WORK/v-fax.md" --rows "$WORK/rows-fa-bad"; rc=$?
check "7: 모양이 틀린 --rows 계정 이전 행은 render-manifest 가 1 이고 출력이 없다" "$rc/$(cat "$WORK/v-fax.md")" "1/"
has "7: 그 거절은 계정 이전 행 형식을 짚는다" "$(cat "$WORK/rk.err")" "계정 이전 허용 행 형식이 어긋났습니다"
printf '%s\n' '- `계정 이전 허용` | 계정=acct-a | 사유=킥오프 기본값' > "$WORK/rows-fa-dup"
fh_render "$WORK/v-fax.md" --rows "$WORK/rows-fa-dup"; rc=$?
check "7: 이어 쓴 계정과 같은 계정의 --rows 행은 render-manifest 가 1 이다" "$rc" "1"
has "7: 그 거절은 이어 쓰는 계정 이전 행을 짚는다" "$(cat "$WORK/rk.err")" "앞선 런에서 이어 쓰는 행이 이미 있습니다"
printf '%s\n%s\n' "$FA_DEF" "$FA_DEF" > "$WORK/rows-fa-two"
fh_render "$WORK/v-fax.md" --rows "$WORK/rows-fa-two"; rc=$?
check "7: --rows 안에서 같은 계정이 두 번이면 render-manifest 가 1 이다" "$rc" "1"
has "7: 그 거절은 두 계정 이전 행을 짚는다" "$(cat "$WORK/rk.err")" "행이 둘 이상입니다"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
