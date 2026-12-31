#!/usr/bin/env bash
# lint-autoadopt-vocabulary: self-skip
# Test the autopilot kickoff's reader of a previous run (orchestrator/rekick.sh):
# the second half of scripts/test-rekick.sh, from the seat's cases on (12: the
# seat, 14: lineage, 15 and 15b: ticket delivery, 17: several runs in one
# session, 18: urgency). The halves run side by side; each builds its sources
# in a fixture repository of its own.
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
# scripts/test-rekick-adopt.sh, and the helpers the three files call are in
# tests/fixtures/rekick/common.sh.
#
# This file carries forbidden auto-adoption class literals on purpose (they are
# the question case), hence the self-skip line above.
#
# The session id is a fixture value and is never printed.
#
# Usage: bash scripts/test-rekick-part2.sh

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
# What the cases below take from the cases of scripts/test-rekick.sh
# ---------------------------------------------------------------------------
# The fixed values, as the first file spells them: a base-design hash no
# document has, the document's hash now, the plan with a visual step, and a
# probe whose bytes name a run id with its `적용 프로브 코드` row.
OLDBASESHA=$(printf 'old' | shasum -a 256 | cut -d' ' -f1)
NOWBASE=$(sha "$BASE/docs/rk-base.md")
PLANVIS='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S2V", "skill": "visual", "summary": "시각", "depends_on": ["A1"] }, { "id": "S2P", "skill": "visual-publish", "summary": "시각 발행", "depends_on": ["S2V"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["A1", "S2V"] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1"] } ] }'
RB_OLD='make probe RUN=20261121-4e3d8e05'
RB_ROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' "$RB_OLD" | shasum -a 256 | cut -d' ' -f1)"
: > "$WORK/asked-empty"
E="$WORK/asked-empty"
# The kickoff time and the deadline a re-kickoff of the unchanged source carries,
# taken the way the first file's write case takes them: the same source, the
# same kickoff-defaults call.
P_KAT='2026-10-01T00:00:00Z' mk_prev RKGH; fx_done
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$OLDBASESHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
vout=$(rk verify --prev RKGH --base "$BASE")
PMSHA=$(printf '%s\n' "$vout" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
KAT1=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cout=$("$BASH" "$KD" --carry "$BASE/docs/pipeline-run/RKGH.plan.md" --kickoff-at "$KAT1" --expect-sha256 "$PMSHA" 2>"$WORK/kd.err")
DL1=$(printf '%s\n' "$cout" | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
if [ -z "$DL1" ]; then bad "픽스처" "재킥오프 마감을 유도하지 못했다: $(tail -1 "$WORK/kd.err")"; exit 1; fi

# ---------------------------------------------------------------------------
# 12. 좌석 — judge 의 금지선과 기다림, --auto 렌더·검증, 연쇄 계수
# ---------------------------------------------------------------------------
# A source the seat may carry on: the consent row, a progress row, an end row
# whose token is in E, `done`. Every case below starts from it and breaks one
# thing, so each prohibition line is shown firing on its own.
SEAT_ROW='- `재킥오프` | 연쇄 상한=3 | 길이=PT48H0M0S | 사유=픽스처'
HEXA=$(printf 'a' | shasum -a 256 | cut -d' ' -f1)
# mk_seat <id> <token> [종료 부류] — P_EXTRA replaces the consent row when set
# (empty: no row).
mk_seat() {
  P_EXTRA="${P_EXTRA-$SEAT_ROW}" mk_prev "$1"
  seat_end "$2" "${3:-}"
}
# prov7 <src> <k> <root> <cause> — a seven-field provenance row (hashes are fixture values).
prov7() { printf -- '- `사전 인가` | 이어받은 런=%s | 매니페스트 sha256=%s | 인가 기록 sha256=%s | 좌석 연쇄=%s | 뿌리 런=%s | 원인=%s' "$1" "$HEXA" "$HEXA" "$2" "$3" "$4"; }
jdg() { local id="$1"; shift; rk_as "s-$id" judge --prev "$id" --base "$BASE" "$@"; }
# reseal <manifest> — the binding digest measured again over a draft edited by
# hand, so the seat's manifest check on `--auto` judges the edit and not the
# stale digest.
reseal() {
  local bd
  bd=$(drv "$1" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  sed "s/^\*\*구속 다이제스트\*\*: .*/**구속 다이제스트**: $bd/" "$1" > "$1.t" && mv "$1.t" "$1"
}
fired() { printf '%s\n' "$1" | awk -F'\t' '$1 == "금지선" { printf "%s ", $2 }'; }
fact() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == "사실" && $2 == k { print $3; exit }'; }

n=0
for tok in 마감 천장 무진전; do
  n=$((n + 1))
  mk_seat "RKJ-E$n" "$tok"
  before=$(src_sum "RKJ-E$n")
  out=$(jdg "RKJ-E$n"); rc=$?
  check "12: E 의 $tok 로 끝난 원천은 허용이다" "$rc/${out%%$'\n'*}/$(col "$out" 판정)/$(fired "$out")" "0/cc-rekick v1/허용/"
  [ "$(col "$out" 판정)" = "허용" ] || { printf '%s\n' "$out"; tail -2 "$WORK/rk.err"; } >&2
  check "12: judge 는 원천 파일·런 디렉터리·색인을 바꾸지 않는다 ($tok)" "$(src_sum "RKJ-E$n")" "$before"
done
check "12: 허용의 사실 줄 — 종료 토큰·연쇄·진전·종료 절" \
  "$(fact "$out" '종료 토큰')/$(fact "$out" 연쇄)/$(fact "$out" 진전)/$(fact "$out" '종료 절')" "무진전/1/3/1/0/1"
check "12: 사람 경로의 원천(출처 행 없음)은 링크 1 부터 센다 — 허용에 대기 줄이 없다" "$(cnt "$out" 대기)" "0"

# Each prohibition line, in the table's order.
mk_seat RKJ-L14 마감
out=$(rk_as s-OTHER judge --prev RKJ-L14 --base "$BASE")
check "12: L14 — 계보에 없는 세션은 금지" "$(col "$out" 판정)/$(fired "$out")" "금지/L14 "

mk_prev RKJ-L1; fx_row 'cycle' "id=1" "상태=완료"
out=$(jdg RKJ-L1)
has "12: L1 — 끝나지 않은 원천은 금지" "$(col "$out" 판정)/$(fired "$out")" "금지/L1 "

mk_seat RKJ-L2 마감; fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
out=$(jdg RKJ-L2)
has "12: L2 — 종료 절을 모두 채운 원천은 금지" "$(fired "$out")" "L2 "
P_EXTRA="$SEAT_ROW" mk_prev RKJ-L2B; fx_row 'cycle' "id=1" "상태=완료"
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=해당없음" "종료 부류=완료" "근거=픽스처"; fx_done
out=$(jdg RKJ-L2B)
check "12: L2 — 해당없음 + 종료 부류=완료 는 L2 하나로만 금지 (L11 은 겹치지 않는다)" "$(fired "$out")" "L2 "

n=0
for k in 포기 이어받음; do
  n=$((n + 1))
  mk_seat "RKJ-L3$n" 해당없음 "$k"
  out=$(jdg "RKJ-L3$n")
  has "12: L3 — 종료 부류 $k 는 금지" "$(fired "$out")" "L3 "
done

mk_seat RKJ-L5 마감; fx_approval AP-9 대기
out=$(jdg RKJ-L5)
check "12: 열린 승인이 있으면 금지가 아니라 대기다" "$(col "$out" 판정)/$(cnt "$out" 금지선)/$(fact "$out" '열린 승인')" "대기/0/1"
check "12: 그 대기 줄은 원천승인 키와 질문 문면을 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" { printf "%s/%s/%s", $2, $3, $4 }')" \
  "원천승인/원천승인 AP-9/픽스처 — 이 기록은 원천에 남고, 새 런이 같은 자리에 이르면 다시 묻습니다"

P_EXTRA="$SEAT_ROW
$(prov7 RKJROOT0 3 RKJROOT 마감)" mk_seat RKJ-L6 마감
out=$(jdg RKJ-L6)
check "12: L6 — 좌석 연쇄 3 인 원천의 후속(k=4)은 상한 3 을 넘어 금지" "$(fact "$out" 연쇄)" "4/3"
has "12: L6 줄이 발화한다" "$(fired "$out")" "L6 "
P_EXTRA="$SEAT_ROW
$(prov7 RKJROOT0 0 RKJROOT 마감)" mk_seat RKJ-L6X 마감
out=$(jdg RKJ-L6X)
has "12: L6 — 출처 행이 어긋나 k 를 낼 수 없어도 금지" "$(fired "$out")" "L6 "

P_EXTRA= mk_seat RKJ-L7 마감
out=$(jdg RKJ-L7)
has "12: L7 — 동의 행이 없으면 금지" "$(fired "$out")" "L7 "

SEAT_NOPROG=1 mk_seat RKJ-L9 천장
out=$(jdg RKJ-L9)
check "12: L9 — E 로 끝났지만 진전 행이 없으면 금지가 아니라 대기다" "$(col "$out" 판정)/$(fired "$out")/$(fact "$out" 진전)" "대기//0"
check "12: L9 의 대기 줄은 종류 진전없음 · 키 진전 없음 · 후속 런 질문을 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" { printf "%s/%s/%s", $2, $3, $4 }')" \
  "진전없음/진전 없음/원천 런 RKJ-L9 은 진전 없이 천장 로 끝났습니다. 후속 런을 열까요?"
printf '진전 없음\t후속 런 열기\n' > "$WORK/asked-l9"
out=$(jdg RKJ-L9 --asked "$WORK/asked-l9")
check "12: L9 — 진전 없음 을 답한 judge 는 허용이고 대기 줄이 없다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
printf '진전 없음\t후속 런을 열지 않음\n' > "$WORK/asked-l9no"
SL_ASKED="$WORK/asked-l9no"; seat_link RKJ-L9 RKJ-L9N1
check "12: L9 — 진전 없음 에 후속 런을 열지 않음을 답한 좌석 경로는 verify-subset 이 원천기록으로 거절한다" \
  "$SL_RC/$SL_VS/$SL_VSN" "0/실패/원천기록"
SL_ASKED="$WORK/asked-l9"; seat_link RKJ-L9 RKJ-L9N2
check "12: L9 — 진전 없음 에 후속 런 열기를 답한 좌석 경로는 렌더와 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
SL_ASKED=""
P_EXTRA="$SEAT_ROW
$(prov7 RKJROOT0 1 RKJROOT 무진전)" SEAT_NOPROG=1 mk_seat RKJ-L915 무진전
out=$(jdg RKJ-L915)
check "12: L9 와 L15 가 함께 서면 금지가 대기보다 먼저다" "$(col "$out" 판정)/$(fired "$out")" "금지/L15 "
P_EXTRA="$SEAT_ROW
- \`종료 절\` | id=C2 | 문면=둘째 절" SEAT_NOPROG=1 mk_seat RKJ-L9H 천장
fx_row '종료 절' "id=C1" "상태=이관" "근거=종단 재료 픽스처"
out=$(jdg RKJ-L9H)
check "12: L9 — 이관한 종료 절 행은 진전 행이고 종료 절 사실에 충족과 같이 센다" \
  "$(fired "$out")/$(fact "$out" 진전)/$(fact "$out" '종료 절')" "/1/1/2"
mk_seat RKJ-L2H 마감; fx_row '종료 절' "id=C1" "상태=이관" "근거=종단 재료 픽스처"
out=$(jdg RKJ-L2H)
check "12: L2 — 종료 절을 모두 이관·충족으로 끝낸 원천은 금지" "$(fired "$out")/$(fact "$out" '종료 절')" "L2 /1/1"

P_EXTRA="$SEAT_ROW
$(prov7 RKJROOT0 1 RKJROOT 무진전)" mk_seat RKJ-L15 무진전
out=$(jdg RKJ-L15)
has "12: L15 — 좌석 연쇄 안에서 무진전 두 번 연속은 금지" "$(fired "$out")" "L15 "
P_EXTRA="$SEAT_ROW
$(prov7 RKJROOT0 1 RKJROOT 마감)" mk_seat RKJ-L15X 무진전
out=$(jdg RKJ-L15X)
check "12: L15 — 앞 링크가 마감이면 무진전 한 번은 허용" "$(col "$out" 판정)/$(fired "$out")" "허용/"

# L16 — the source's design document at the lowest size threshold or above.
# The threshold is read from run.sh's table, so the fixture document is sized
# from it rather than from a literal; one byte under it does not fire.
L16_T=$( ( CC_ORCH_SOURCE_ONLY=1 . "$ORCH/run.sh" >/dev/null 2>&1; doc_size_min_threshold 1 ) )
awk -v n="$L16_T" 'BEGIN { l = sprintf("%099d", 0); for (i = 0; i * 100 < n; i++) print l }' > "$BASE/docs/rk-big.md"
P_DOC='docs/rk-big.md' mk_seat RKJ-L16 마감
out=$(jdg RKJ-L16)
check "12: L16 — 문턱 이상인 원천 설계 문서는 L16 하나로 금지" "$(col "$out" 판정)/$(fired "$out")" "금지/L16 "
has "12: L16 — 금지선 줄이 바이트와 문턱을 싣는다" "$out" "문턱 $L16_T 를 넘습니다"
head -c $((L16_T - 1)) "$BASE/docs/rk-big.md" > "$BASE/docs/rk-big-under.md"
P_DOC='docs/rk-big-under.md' mk_seat RKJ-L16U 마감
out=$(jdg RKJ-L16U)
check "12: L16 — 문턱보다 한 바이트 작으면 허용" "$(col "$out" 판정)/$(fired "$out")" "허용/"

mk_seat RKJ-L10 마감; fx_blocked '강제 표면 이동' 무효화
out=$(jdg RKJ-L10)
has "12: L10 — 무효화 갈래는 금지" "$(fired "$out")" "L10 "

# Every end token outside E, read from the gate's own list so a token added
# later is covered too; `표면이동` meets L10 first.
GATE_CAUSES=$(CC_GATE_SOURCE_ONLY=1 bash -c '. "$1" >/dev/null 2>&1; printf "%s" "$GATE_REKICK_CAUSES"' _ "$GATE_SH" 2>/dev/null)
check "12: 게이트의 끝 원인 목록을 읽었다" "$( [ -n "$GATE_CAUSES" ] && echo ok)" "ok"
n=0
for tok in $GATE_CAUSES 죽은토큰; do
  case "$tok" in 마감|천장|무진전) continue ;; esac
  n=$((n + 1))
  mk_seat "RKJ-T$n" "$tok"
  out=$(jdg "RKJ-T$n")
  if [ "$tok" = "표면이동" ]; then
    check "12: L10 — 끝 원인 $tok 는 L10 하나로 금지" "$(fired "$out")" "L10 "
  else
    has "12: L11 — E 밖 끝 원인 $tok 는 금지" "$(col "$out" 판정)/$(fired "$out")" "금지/"
    has "12: L11 줄이 발화한다 ($tok)" "$(fired "$out")" "L11 "
  fi
done

mk_seat RKJ-L12 마감
printf 'x' >> "$BASE/docs/pipeline-run/RKJ-L12.interview.md"
out=$(jdg RKJ-L12)
has "12: L12 — verify 가 실패하는 원천은 금지" "$(fired "$out")" "L12 "

# L13 — a successor manifest under this base that names the source.
mk_seat RKJ-L13S 마감
{ printf '# 후속\n'; prov7 RKJ-L13S 1 RKJ-L13S 마감; printf '\n'; } > "$BASE/docs/pipeline-run/RKJ-L13S-next.plan.md"
out=$(jdg RKJ-L13S)
has "12: L13 — 좌석 경로 후속(일곱 필드)이 있는 원천은 금지" "$(fired "$out")" "L13 "
mk_seat RKJ-L13H 마감
printf -- '- `사전 인가` | 이어받은 런=RKJ-L13H | 매니페스트 sha256=%s | 인가 기록 sha256=%s\n' "$HEXA" "$HEXA" > "$BASE/docs/pipeline-run/RKJ-L13H-next.plan.md"
out=$(jdg RKJ-L13H)
has "12: L13 — 사람 경로 후속(네 필드)이 있는 원천은 금지" "$(fired "$out")" "L13 "
mk_seat RKJ-L13O 마감
mkdir -p "$WORK/other-base/docs/pipeline-run"
printf -- '- `사전 인가` | 이어받은 런=RKJ-L13O | 매니페스트 sha256=%s | 인가 기록 sha256=%s\n' "$HEXA" "$HEXA" > "$WORK/other-base/docs/pipeline-run/RKJ-L13O-next.plan.md"
out=$(jdg RKJ-L13O)
check "12: L13 — 다른 베이스의 후속은 보지 못한다 (밝힌 한계)" "$(col "$out" 판정)/$(fired "$out")" "허용/"
printf -- '- `사전 인가` | 이어받은 런=RKJ-L13OX | 매니페스트 sha256=%s | 인가 기록 sha256=%s\n' "$HEXA" "$HEXA" > "$BASE/docs/pipeline-run/RKJ-L13PFX.plan.md"
out=$(jdg RKJ-L13O)
check "12: L13 — 원천 id 를 접두로만 가진 출처 행은 그 원천이 아니다" "$(fired "$out")" ""

# Waits — only the two question lines of verify, cleared by their keys.
P_EXTRA="$SEAT_ROW
- \`베이스 설계\` | 문서=docs/rk-base.md | sha256=$OLDBASESHA | 티켓=T1" P_AUTOADOPT='설계-골격' mk_seat RKJ-W 마감
out=$(jdg RKJ-W)
check "12: 두 기다림이 함께인 원천은 대기이고 줄이 둘이다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "대기/2"
check "12: 베이스설계 기다림의 키는 7.8 이다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" && $2 == "베이스설계" { print $3 }')" "7.8"
check "12: 어휘 기다림의 키는 7.7 자동채택 이다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" && $2 == "어휘" { print $3 }')" "7.7 자동채택"
printf '7.8\t묶는다\n' > "$WORK/asked-w1"
out=$(jdg RKJ-W --asked "$WORK/asked-w1")
check "12: 하나만 답하면 대기이고 남은 줄은 어휘다" "$(col "$out" 판정)/$(cnt "$out" 대기)/$(col "$out" 대기)" "대기/1/어휘"
printf '7.8\t묶는다\n7.7 자동채택\t빼고 간다\n' > "$WORK/asked-w2"
out=$(jdg RKJ-W --asked "$WORK/asked-w2")
check "12: 둘 다 답하면 허용이다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
P_EXTRA="$SEAT_ROW
- \`베이스 설계\` | 문서=docs/rk-base.md | sha256=$OLDBASESHA | 티켓=T1" P_AUTOADOPT='설계-골격' mk_seat RKJ-WL3 해당없음 포기
out=$(jdg RKJ-WL3 --asked "$WORK/asked-w2")
has "12: 금지선이 있으면 답해도 금지다" "$(col "$out" 판정)/$(fired "$out")" "금지/L3 "
hasnt "12: 마감에 관한 금지선은 없다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "금지선"')" "마감을"

# detect and judge agree on whether a run ended, fixture by fixture.
agree() {  # agree <label> <id> — detect's 재킥오프 iff judge fires neither L1 nor L2
  local d j
  d=$(col "$(rk_as "s-$2" detect --arg '')" 판정)
  j=$(fired "$(jdg "$2")")
  case "$j" in *"L1 "*|*"L2 "*) j=막힘 ;; *) j=열림 ;; esac
  case "$d" in 재킥오프) d=열림 ;; *) d=막힘 ;; esac
  check "12: detect 와 judge 가 끝남을 같게 읽는다 ($1)" "$j" "$d"
}
agree "게이트 종료" RKJ-E1
agree "끝나지 않음" RKJ-L1
agree "완료" RKJ-L2
agree "무효화" RKJ-L10
agree "열린 승인" RKJ-L5
mk_prev RKJ-LIVE; fx_stage_live I1; fx_done
agree "살아 있음" RKJ-LIVE
mk_seat RKJ-HALT 마감
mkdir -p "$FX_RUN_DIR/halt"; printf '# 중단\n\n**분류**: gate-unanswerable\n' > "$FX_RUN_DIR/halt/I1#1.md"
agree "답 없는 중단" RKJ-HALT
out=$(jdg RKJ-HALT)
check "12: 답 없는 중단 기록은 미답 중단 사실로 센다" "$(fact "$out" '미답 중단')" "1"

# ---------------------------------------------------------------------------
# 12d. 미룸과 hold — 끝 행의 재킥 하한이 후속 런을 미루는가
# ---------------------------------------------------------------------------
# A source whose previous deadline sits two hours after its kickoff: the kickoff
# helper's `--carry --auto` gives a run opened now the same two hours, so W is
# 7200 and the start floor is the floor less 7200.
ep()  { jq -rn --arg s "$1" '$s | fromdateiso8601' 2>/dev/null; }
iso() { jq -rn --argjson e "$1" '$e | todate'; }
FL_KAT='2026-10-01T00:00:00Z'
FL_DL='2026-10-01T02:00:00Z'
# seat_floor <id> <재킥 하한> — a seat source ended on `마감` whose end row
# carries that floor. P_KAT and P_DL default to the two-hour pair above.
seat_floor() {
  P_KAT="${P_KAT:-$FL_KAT}" P_DL="${P_DL:-$FL_DL}" P_EXTRA="${P_EXTRA-$SEAT_ROW}" mk_prev "$1"
  fx_row 'cycle' "id=1" "상태=완료"
  fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=마감" "재킥 하한=$2" "근거=픽스처"
  fx_done
}
# kd_window <id> — W as the kickoff helper itself gives it for that source now.
kd_window() {
  local m="$WORK/kdw-$1.plan.md" s
  cp "$BASE/docs/pipeline-run/$1.plan.md" "$m"
  s=$(sha "$m")
  ( cd "$WORK" && "$BASH" "$KD" --carry "$m" --kickoff-at "$(iso "$(date -u +%s)")" --expect-sha256 "$s" --auto 2>/dev/null ) \
    | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $4; exit }'
}

NOW_D=$(date -u +%s)
FL1=$(iso $((NOW_D + 10800)))
seat_floor RKJ-D1 "$FL1"
before=$(src_sum RKJ-D1)
out=$(jdg RKJ-D1); rc=$?
check "12d: 하한이 지금+W 보다 뒤면 미룸이다" "$rc/$(col "$out" 판정)/$(fired "$out")" "0/미룸/"
check "12d: 미룸의 사실 줄 — 재킥 하한은 끝 행의 값 그대로다" "$(fact "$out" '재킥 하한')" "$FL1"
check "12d: 미룸의 사실 줄 — 시작 하한은 하한에서 W 를 뺀 시각이다" \
  "$(ep "$(fact "$out" '시작 하한')")" "$(( $(ep "$FL1") - 7200 ))"
check "12d: W 는 킥오프 보조의 --carry --auto 간격과 같다" "$(kd_window RKJ-D1)" "7200"
check "12d: judge 는 미룸에서도 원천을 바꾸지 않는다" "$(src_sum RKJ-D1)" "$before"

seat_floor RKJ-D2 "$(iso $((NOW_D + 3600)))"
out=$(jdg RKJ-D2)
check "12d: 하한이 지금+W 안이면 허용이다" "$(col "$out" 판정)/$(fact "$out" '재킥 하한')/$(fact "$out" '시작 하한')" "허용//"

out=$(jdg RKJ-E1)
check "12d: 하한이 없는 마감 끝은 허용이고 하한 줄이 없다" "$(col "$out" 판정)/$(fact "$out" '재킥 하한')" "허용/"

seat_floor RKJ-D4 "$FL1"
fx_approval AP-D4 대기
out=$(jdg RKJ-D4)
check "12d: 원천이 기다리는 기록이 있으면 하한이 있어도 대기다" "$(col "$out" 판정)/$(fact "$out" '시작 하한')" "대기/"

P_KAT="$FL_KAT" P_DL="$FL_DL" P_EXTRA="$SEAT_ROW" mk_prev RKJ-D4B
fx_row 'cycle' "id=1" "상태=완료"
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=마감" "종료 부류=포기" "재킥 하한=$FL1" "근거=픽스처"
fx_done
out=$(jdg RKJ-D4B)
check "12d: 금지선이 있으면 하한이 있어도 금지다" "$(col "$out" 판정)/$(fact "$out" '시작 하한')" "금지/"
has "12d: 그 금지선은 종료 부류의 L3 이다" "$(fired "$out")" "L3 "

# The interval cannot be carried (deadline not after kickoff), so the helper
# falls back to the consent row's 길이 of 48 hours; the judge takes that W too.
FL5=$(iso $((NOW_D + 259200)))
P_DL="$FL_KAT" seat_floor RKJ-D5 "$FL5"
out=$(jdg RKJ-D5)
W5=$(kd_window RKJ-D5)
check "12d: 길이 대체 W 는 172800 이다" "$W5" "172800"
check "12d: 길이 대체 W 로도 시작 하한은 하한에서 W 를 뺀 시각이다" \
  "$(col "$out" 판정)/$(ep "$(fact "$out" '시작 하한')")" "미룸/$(( $(ep "$FL5") - W5 ))"

# No W: the kickoff helper is absent from the orchestrator the judge runs from.
NOKD="$WORK/orch-nokd"
cp -R "$ORCH" "$NOKD"; rm -f "$NOKD/kickoff-defaults.sh"
out=$( cd "$WORK" && CLAUDE_CODE_SESSION_ID=s-RKJ-D1 "$BASH" "$NOKD/rekick.sh" judge --prev RKJ-D1 --base "$BASE" 2>"$WORK/rk.err" )
check "12d: W 를 얻지 못하면 하한은 판정을 바꾸지 않는다" "$(col "$out" 판정)/$(fact "$out" '재킥 하한')" "허용/"

# A run-scope `blocked` end row never carries a floor the judge reads.
P_KAT="$FL_KAT" P_DL="$FL_DL" P_EXTRA="$SEAT_ROW" mk_prev RKJ-D7
fx_row 'cycle' "id=1" "상태=완료"
fx_row 'blocked' "대상=-" "스코프=run" "원인=막힘" "사유=픽스처" "재킥 원인=마감" "재킥 하한=$FL1"
fx_done
out=$(jdg RKJ-D7)
hasnt "12d: 스코프=run blocked 끝 행의 하한은 읽지 않는다" "$(col "$out" 판정)/$(fact "$out" '재킥 하한')" "미룸"

seat_floor RKJ-D8 "$(iso $((NOW_D + 604800 + 86400)))"
out=$(jdg RKJ-D8)
check "12d: L17 — 하한이 판정에서 604800초 밖이면 L17 하나로 금지" "$(col "$out" 판정)/$(fired "$out")" "금지/L17 "

# hold — sleeps up to RK_HOLD_CAP and says whether S has come.
before=$(src_sum RKJ-D1)
out=$(RK_HOLD_CAP=1 rk_as s-RKJ-D1 hold --prev RKJ-D1 --base "$BASE"); rc=$?
check "12d: S 전의 hold 는 상한만큼 자고 이어짐을 낸다" "$rc/${out%%$'\n'*}/$(col "$out" 보류)" "0/cc-rekick v1/이어짐"
check "12d: 이어짐 줄은 시작 하한을 싣는다" "$(ep "$(col "$out" 보류 3)")" "$(( $(ep "$FL1") - 7200 ))"
check "12d: hold 는 원천을 바꾸지 않는다" "$(src_sum RKJ-D1)" "$before"
out=$(RK_HOLD_CAP=1 rk_as s-RKJ-D2 hold --prev RKJ-D2 --base "$BASE"); rc=$?
check "12d: S 뒤의 hold 는 곧바로 도래를 낸다" "$rc/$(col "$out" 보류)" "0/도래"
out=$(rk_as s-RKJ-E1 hold --prev RKJ-E1 --base "$BASE"); rc=$?
check "12d: 하한이 없는 원천의 hold 는 도래 - 를 낸다" "$rc/$(col "$out" 보류)/$(col "$out" 보류 3)" "0/도래/-"

# ---------------------------------------------------------------------------
# 12. render-manifest --auto · verify-subset --auto — 좌석 경로 끝까지
# ---------------------------------------------------------------------------
# adopt_run <id> — the run directory, ledger, lineage and index of a run whose
# manifest and grant already exist, so it can be judged as a source.
adopt_run() {
  fx_mkrun "$1"; rm -f "$FX_LEDGER"
  FX_LEDGER="$BASE/docs/pipeline-run/$1.md"; : > "$FX_LEDGER"; export FX_LEDGER
  fx_ledger_path
  printf '%s\n' "s-$1" > "$FX_RUN_DIR/session-lineage"
  fx_session_index "s-$1" "$1"
}
prov_of() { grep -E '^- `사전 인가` \| 이어받은 런=' "$1"; }

# An ended source with something still running: detect says `끝남 대기`, await
# polls until it stops (or its ceiling), and only then does the seat's path
# open. For each end token the seat may carry on from.
n=0
for tok in 마감 천장 무진전; do
  n=$((n + 1))
  aw="20261101-aa00000$n"
  mk_seat "$aw" "$tok"; fx_stage_live I1; aw_pid=$FX_LAST_PID
  detect_case "12 끝남 대기 ($tok)" "$aw"
  check "12: 끝난 원천에 살아 있는 스테이지가 있으면 끝남 대기다 ($tok)" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "끝남 대기/$aw"
  has "12: 끝남 대기의 남은 프로세스 줄 ($tok)" "$OUT" "남은 프로세스${TAB}스테이지${TAB}I1"
  before=$(src_sum "$aw")
  out=$(rk_as "s-$aw" await --arg "$aw" --timeout 2); rc=$?
  check "12: 도는 동안 await 은 상한으로 0 을 낸다 ($tok)" "$rc/${out%%$'\n'*}/$(col "$out" '대기 결과')" "0/cc-rekick v1/상한"
  has "12: 상한 뒤에 남은 프로세스 줄이 온다 ($tok)" "$out" "남은 프로세스${TAB}스테이지${TAB}I1"
  check "12: await 은 원천 파일·런 디렉터리·색인을 바꾸지 않는다 ($tok)" "$(src_sum "$aw")" "$before"
  kill "$aw_pid" 2>/dev/null; wait "$aw_pid" 2>/dev/null
  out=$(rk_as "s-$aw" await --arg "$aw" --timeout 5); rc=$?
  check "12: 프로세스가 끝나면 await 은 끝남이다 ($tok)" "$rc/$(col "$out" '대기 결과')/$(cnt "$out" '남은 프로세스')" "0/끝남/0"
  detect_case "12 끝남 대기 뒤 ($tok)" "$aw"
  check "12: 끝난 뒤 detect 는 재킥오프다 ($tok)" "$(col "$OUT" 판정)" "재킥오프"
  out=$(jdg "$aw")
  check "12: 끝난 뒤 judge 는 허용이다 ($tok)" "$(col "$out" 판정)/$(fired "$out")" "허용/"

  # A supervisor alone — the stage CLI exited, its result row not yet written.
  mk_seat "20261101-ab00000$n" "$tok"; fx_supervisor_live I1; sv_pid=$FX_LAST_PID
  detect_case "12 감독자만 ($tok)" "20261101-ab00000$n"
  check "12: 감독자만 남아도 끝남 대기다 ($tok)" "$(col "$OUT" 판정)" "끝남 대기"
  out=$(rk_as "s-20261101-ab00000$n" await --arg "20261101-ab00000$n" --timeout 1)
  check "12: 감독자만 남으면 await 은 상한이고 종류는 감독자다 ($tok)" \
    "$(col "$out" '대기 결과')/$(col "$out" '남은 프로세스')/$(col "$out" '남은 프로세스' 3)" "상한/감독자/I1"
  kill "$sv_pid" 2>/dev/null; wait "$sv_pid" 2>/dev/null

  # No `done`, or an empty one: the run did not end, so it is in progress.
  mk_seat "20261101-ac00000$n" "$tok"; fx_stage_live I1
  rm -f "$FX_RUN_DIR/done"
  detect_case "12 done 없음 ($tok)" "20261101-ac00000$n"
  check "12: done 이 없으면 살아 있는 원천은 진행 중이다 ($tok)" "$(col "$OUT" 판정)" "진행 중"
  : > "$FX_RUN_DIR/done"
  detect_case "12 빈 done ($tok)" "20261101-ac00000$n"
  check "12: 빈 done 이면 살아 있는 원천은 진행 중이다 ($tok)" "$(col "$OUT" 판정)" "진행 중"

  # Usage: the ceiling is 1..570 and an argument is a run id; inside a run, 3.
  for t in 0 571 x 1000; do
    out=$(rk await --arg "$aw" --timeout "$t"); rc=$?
    check "12: await --timeout $t 은 2 다 ($tok)" "$rc/$out" "2/"
  done
  out=$(rk await --arg "$aw"); rc=$?
  check "12: --timeout 없는 await 은 2 다 ($tok)" "$rc" "2"
  out=$(rk await --arg "다시 $aw" --timeout 1); rc=$?
  check "12: 런 id 하나가 아닌 await 인자는 2 다 ($tok)" "$rc" "2"
  out=$(rk detect --arg "$aw" --timeout 1); rc=$?
  check "12: --timeout 을 detect 에 주면 2 다 ($tok)" "$rc" "2"
  out=$(cd "$WORK" && env CC_PIPELINE_RUN_ID=x "$BASH" "$RK" await --arg "$aw" --timeout 1 2>/dev/null); rc=$?
  check "12: 런 안의 await 은 3 으로 거부한다 ($tok)" "$rc/$out" "3/"
done
out=$(rk_as s-OTHER await --arg 20261101-ffffffff --timeout 1); rc=$?
check "12: 찾지 못한 런의 await 은 지정 불가이고 대기 결과 줄이 없다" \
  "$rc/$(col "$out" 판정)/$(cnt "$out" '대기 결과')" "0/지정 불가/0"

# The source's open records are the seat's questions, not a prohibition.
OR=20261101-ad000001
mk_seat "$OR" 마감; fx_approval AP-5 대기
mkdir -p "$FX_RUN_DIR/halt"
printf '# 중단\n\n**분류**: gate-unanswerable\n**질문 문면**: 픽스처 중단 질문\n' > "$FX_RUN_DIR/halt/I1#1.md"
out=$(jdg "$OR")
check "12: 열린 승인과 답 없는 중단 기록이 있으면 대기 둘이고 금지선이 없다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(cnt "$out" 금지선)" "대기/2/0"
check "12: 두 대기의 종류와 키" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" { printf "%s=%s ", $2, $3 }')" \
  "원천승인=원천승인 AP-5 원천중단=원천중단 I1#1.md "
has "12: 중단 기록의 대기는 그 질문 문면을 싣는다" "$out" "픽스처 중단 질문 — 이 기록은 원천에 남고"
check "12: 사실 줄 값은 그대로다" "$(fact "$out" '열린 승인')/$(fact "$out" '미답 중단')" "1/1"
printf '원천승인 AP-5\t원천에 두고 새 런 열기\n' > "$WORK/asked-or1"
out=$(jdg "$OR" --asked "$WORK/asked-or1")
check "12: 하나만 답하면 남은 대기는 원천중단 하나다" "$(col "$out" 판정)/$(cnt "$out" 대기)/$(col "$out" 대기)" "대기/1/원천중단"
printf '원천승인 AP-5\t원천에 두고 새 런 열기\n원천중단 I1#1.md\t원천에 두고 새 런 열기\n' > "$WORK/asked-or2"
out=$(jdg "$OR" --asked "$WORK/asked-or2")
check "12: 둘 다 답하면 허용이다 (열린 기록)" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
# A person's no under either key still counts as answered for the judge (the
# key is there); what refuses it is verify-subset, below. Judged before any
# link exists, since a successor draft of this source fires L13.
for or_no in '원천승인 AP-5' '원천중단 I1#1.md'; do
  { printf '원천승인 AP-5\t원천에 두고 새 런 열기\n원천중단 I1#1.md\t원천에 두고 새 런 열기\n'
    printf '%s\t후속 런을 열지 않음\n' "$or_no"; } > "$WORK/asked-or-no-${or_no%% *}"
  out=$(jdg "$OR" --asked "$WORK/asked-or-no-${or_no%% *}")
  check "12: ${or_no%% *} 에 후속 런을 열지 않음을 답해도 judge 는 키를 답한 것으로 센다" \
    "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
done
SL_ASKED="$WORK/asked-or2"; seat_link "$OR" 20261101-ad000002
check "12: 열린 기록에 답한 좌석 경로는 렌더와 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
# A person's no under either key is not an answer that opens the successor run:
# verify-subset refuses the draft on 원천기록 and on nothing else.
or_new=3
for or_no in '원천승인 AP-5' '원천중단 I1#1.md'; do
  SL_ASKED="$WORK/asked-or-no-${or_no%% *}"; seat_link "$OR" "20261101-ad00000$or_new"
  check "12: ${or_no%% *} 에 후속 런을 열지 않음을 답한 좌석 경로는 verify-subset 이 원천기록으로 거절한다" \
    "$SL_RC/$SL_VS/$SL_VSN" "0/실패/원천기록"
  or_new=$((or_new + 1))
done
SL_ASKED=""

# ---------------------------------------------------------------------------
# 12e. 이어감 — 사람이 이어 가기로 정산한 무효화 종료의 원인 해소
# ---------------------------------------------------------------------------
# A void end a person chose to continue (`재킥 원인=해당없음`, `종료 부류=이어감`)
# opens a successor only once every cause it stopped on is gone: the record a
# parked segment's `세그먼트 park` answer names, judged by that record's own
# confirmation command, or else a person's answer. The judge runs the command
# through the gate's probe and leaves the source as it found it.
CR_BR=$(cd "$WT" && git rev-parse --abbrev-ref HEAD)
CR_CMD='git rev-parse --abbrev-ref HEAD'
CR_GH='gh pr view 7 --repo t/rk --json state --jq .state'
# The fake gh logs the GH_CONFIG_DIR it ran under, makes a file there as the
# real one does, and answers MERGED. The probe is told of it by name
# (CC_GATE_CONFIRM_GH): the driver puts the system directories first on PATH,
# so a real gh in one of them would run instead of a stub placed ahead.
CR_GHLOG="$WORK/cr-gh.log"; : > "$CR_GHLOG"
mkdir -p "$WORK/cr-ghbin"
cat > "$WORK/cr-ghbin/gh" <<CRGH
#!/bin/sh
printf '%s\n' "\${GH_CONFIG_DIR:-}" >> "$CR_GHLOG"
if [ -n "\${GH_CONFIG_DIR:-}" ]; then mkdir -p "\$GH_CONFIG_DIR" && : > "\$GH_CONFIG_DIR/hosts.yml"; fi
printf 'MERGED\n'
CRGH
chmod +x "$WORK/cr-ghbin/gh"
# cr_rec <name> [<command> <expected line>] [옵션] — a stage's halt record under
# the current fixture run's halt/: no option and classed precondition-failed,
# with both confirmation fields when a command is given; `옵션` gives it an
# option line, so the probe does not read it whatever its fields say.
cr_rec() {
  local f="$FX_RUN_DIR/halt/$1"
  mkdir -p "${f%/*}"
  {
    printf '<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator; stage=%s; run=%s -->\n' "${1%.md}" "$FX_RUN_ID"
    printf '**중단 시각**: 2026-11-04T00:00:00Z\n**스킬**: implement-unattended\n**스텝**: Step 1 외부 선행 미충족 — 다른 PR 의 머지\n'
    printf '**분류**: precondition-failed\n**질문 문면**: %s 의 선행 대기\n' "${1%.md}"
    if [ "${4:-}" = 옵션 ]; then printf '**선택지**:\n%s\n' '- `재시도` — 세션을 다시 붙인다'; else printf '**선택지**:\n'; fi
    [ -z "${2:-}" ] || printf '**해소 확인 명령**: `%s`\n**해소 기대 출력**: `%s`\n' "$2" "$3"
    printf '**하네스 오류**: (없음)\n**재호출 명령**: (없음)\n**후속**: 보류 큐\n<!-- /cc-pipeline-halt v1 -->\n'
  } > "$f"
}
# cr_park <segment> <record name> [무다이제스트] — the segment runs, a person
# answers its record `세그먼트 park`, and the segment parks. The answer row
# carries the record's sha256 at that moment, as the gate's own writers do; the
# third argument leaves the field out.
cr_park() {
  fx_segment "$1" 구현
  if [ "${3:-}" = 무다이제스트 ]; then
    fx_row '중단 답' "세그먼트=$1" "중단 기록=$FX_RUN_DIR/halt/$2" '선택지=세그먼트 park' '답한 주체=사람'
  else
    fx_row '중단 답' "세그먼트=$1" "중단 기록=$FX_RUN_DIR/halt/$2" '선택지=세그먼트 park' '답한 주체=사람' \
      "기록 다이제스트=$(sha "$FX_RUN_DIR/halt/$2")"
  fi
  fx_segment "$1" park
}
# cr_dep <segment> <predecessor> — the segment parks behind that predecessor.
cr_dep() {
  fx_segment "$1" 구현
  fx_row 'blocked' "대상=$1" "스코프=cone" "원인=무효화" "사유=선행 무효화" "미완 선행=$2"
  fx_segment "$1" park
}
# cr_settle <n> <option> [무주체] — a person's answer to clause C1's n-th
# evidence request, the record made first; CR_LN is the answer's ledger line.
# The third argument leaves `답한 주체` out, as a row written before that field
# existed has none.
cr_settle() {
  local r="$FX_RUN_DIR/halt/shift/clause-C1#$1.md"
  mkdir -p "${r%/*}"
  printf '# 종료 절 근거 요청\n\n**질문 문면**: 종료 절 C1 의 근거를 내 주세요\n' > "$r"
  if [ "${3:-}" = 무주체 ]; then
    fx_row '중단 답' "세그먼트=clause-C1" "중단 기록=$r" "선택지=$2" "기록 다이제스트=$(sha "$r")"
  else
    fx_row '중단 답' "세그먼트=clause-C1" "중단 기록=$r" "선택지=$2" '답한 주체=사람' "기록 다이제스트=$(sha "$r")"
  fi
  CR_LN=$(wc -l < "$FX_LEDGER" | tr -d ' ')
}
# cr_clause <n> — clause C1 settled `불가능` on ledger line n.
cr_clause() { fx_row '종료 절' "id=C1" "상태=불가능" "근거=중단 답 줄 $1"; }
cr_src() { P_EXTRA="$SEAT_ROW" mk_prev "$1"; }
cr_end() { seat_end 해당없음 이어감; }
# cjdg <id> [args…] — judge with a read credential and the fake gh.
cjdg() { CC_GATE_TOKEN_RO=rk-fixture-ro CC_GATE_CONFIRM_GH="$WORK/cr-ghbin/gh" jdg "$@"; }
# cwait <output> <key> — the question of the wait under that key.
cwait() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == "대기" && $3 == k { print $4; exit }'; }
cbasis() { printf '%s\n' "$1" | awk -F'\t' '$1 == "사실" && $2 == "원인 해소 근거" { printf "%s|%s|%s|%s\n", $3, $4, $5, $6 }'; }
cgh_n() { wc -l < "$CR_GHLOG" | tr -d ' '; }

# basis_lines <judge output> — its cause lines, as printed.
basis_lines() { printf '%s\n' "$1" | grep "^사실${TAB}원인 해소 근거${TAB}" || true; }
# mk_stub <file> — a successor run's report stub as the seat writes it.
mk_stub() {
  printf '%s\n' '# 파이프라인 런 보고서 — 20261102-00000001' '' '런 20261102-00000001 · 픽스처' \
    '좌석 재킥오프 근거: 원인이 풀려 이어 갑니다' '재킥오프 입양: B — 픽스처' > "$1"
}
# below <file> — the line right below the stub's reason line.
below() { awk 'f { print; exit } index($0, "좌석 재킥오프 근거: ") == 1 { f = 1 }' "$1"; }
# stub_refused <label> <basis> <report> — stub-basis exits 2 with nothing on
# stdout, one line on stderr and the report's bytes as they were.
stub_refused() {
  local o r h
  h=$(sha "$3")
  o=$(rk stub-basis --basis "$2" --report "$3"); r=$?
  check "$1" "$r/$o/$(wc -l < "$WORK/rk.err" | tr -d ' ')/$(sha "$3")" "2//1/$h"
}

# 1 — the parked segment's record has a confirmation command that matches now.
CR=20261101-ae000001
cr_src "$CR"; cr_rec 'B#1.md' "$CR_CMD" "$CR_BR"; cr_park B 'B#1.md'; cr_end
before=$(src_sum "$CR")
plain=$(cjdg "$CR")
out=$(cjdg "$CR" --basis-out "$WORK/cr1.basis")
check "12e: --basis-out 을 주어도 판정의 표준 출력은 같다" "$out" "$plain"
check "12e: 근거 파일은 판정이 낸 근거 줄 하나와 같다" \
  "$(wc -l < "$WORK/cr1.basis" | tr -d ' ')/$(cat "$WORK/cr1.basis")" "1/$(basis_lines "$out")"
check "12e: 원인 기록의 해소 확인 명령이 기대 출력과 맞으면 허용이고 L11 이 없다" "$(col "$out" 판정)/$(fired "$out")" "허용/"
[ "$(col "$out" 판정)" = "허용" ] || { printf '%s\n' "$out"; tail -2 "$WORK/rk.err"; } >&2
check "12e: 사실 줄 원인 해소는 1/1 이다" "$(fact "$out" '원인 해소')" "1/1"
check "12e: 원인 해소 근거 줄은 기록·명령·작업 디렉터리·일치를 싣는다" "$(cbasis "$out")" "B#1.md|$CR_CMD|$WT|일치"
# 7 — the probe leaves the source as it was: files, run directory and index.
check "12e: 확인 명령을 실행한 판정도 원천 파일·런 디렉터리·색인을 바꾸지 않는다" "$(src_sum "$CR")" "$before"
check "12e: 원천 런 디렉터리에 confirm·gh-ro 가 생기지 않는다" \
  "$(ls -d "$FX_RUN_DIR/confirm" "$FX_RUN_DIR/gh-ro" 2>/dev/null)" ""
# The seat judges through successor.sh, which hands the variable on.
out=$( cd "$WORK" && CLAUDE_CODE_SESSION_ID="s-$CR" FLEET_PACE_ROOT="$WORK/cr-pace" CC_CMDS_ATTENTION_ROOT="$WORK/cr-att" \
  CC_GATE_TOKEN_RO=rk-fixture-ro CC_GATE_CONFIRM_GH="$WORK/cr-ghbin/gh" CC_REKICK_BASIS_OUT="$WORK/cr-sc.basis" \
  "$BASH" "$ORCH/successor.sh" judge --source "$CR" --base "$BASE" --actor 좌석 2>"$WORK/rk.err" ); rc=$?
check "12e: successor.sh 를 거친 좌석의 판정도 같은 출력과 같은 근거 파일을 낸다" \
  "$rc/$([ "$out" = "$plain" ] && echo 같음)/$(cat "$WORK/cr-sc.basis" 2>/dev/null)" "0/같음/$(basis_lines "$plain")"
check "12e: 그 판정도 원천 파일·런 디렉터리·색인을 바꾸지 않는다" "$(src_sum "$CR")" "$before"
CC_REKICK_BASIS_OUT="$WORK/cr-env.basis" cjdg "$CR" --basis-out "$WORK/cr-arg.basis" >/dev/null
check "12e: 인자와 변수가 함께 오면 인자의 파일에만 쓴다" \
  "$([ -e "$WORK/cr-env.basis" ] && echo 있음)/$(cat "$WORK/cr-arg.basis" 2>/dev/null)" "/$(basis_lines "$plain")"
# A path inside the source is not written: its run directory, and the source
# base's docs/pipeline-run/.
for t in "$FX_RUN_DIR/seat.basis" "$BASE/docs/pipeline-run/seat.basis"; do
  out=$(cjdg "$CR" --basis-out "$t")
  check "12e: 원천 자리의 --basis-out 은 쓰지 않고 판정은 같다 (${t#"$WORK"/})" \
    "$([ -e "$t" ] && echo 있음)/$([ "$out" = "$plain" ] && echo 같음)/$(src_sum "$CR")" "/같음/$before"
  has "12e: 그 거부는 표준 오류에 남는다 (${t#"$WORK"/})" "$(cat "$WORK/rk.err")" "원천 런의 자리에는"
done

# The cause line goes right below the stub's reason line.
mk_stub "$WORK/cr1.md"; chmod 644 "$WORK/cr1.md"
grep -v '^재킥오프 입양: ' "$WORK/cr1.md" > "$WORK/cr1.want"
printf '%s\n' "좌석 재킥오프 원인 근거: 기록=B#1.md · 확인 명령=$CR_CMD · 워크트리=$WT · 결과=일치" '재킥오프 입양: B — 픽스처' >> "$WORK/cr1.want"
out=$(rk stub-basis --basis "$WORK/cr1.basis" --report "$WORK/cr1.md"); rc=$?
check "12e: stub-basis 는 넣은 줄 수를 낸다" "$rc/$out" "0/cc-rekick v1
근거${TAB}1"
check "12e: 근거 줄 바로 아래에 네 값이 실린다 (일치)" "$(below "$WORK/cr1.md")" \
  "좌석 재킥오프 원인 근거: 기록=B#1.md · 확인 명령=$CR_CMD · 워크트리=$WT · 결과=일치"
check "12e: 스텁의 다른 줄은 그대로다" "$(cat "$WORK/cr1.md")" "$(cat "$WORK/cr1.want")"
check "12e: 스텁의 권한은 그대로다" "$(ls -l "$WORK/cr1.md" | cut -c1-10)" "-rw-r--r--"
h=$(sha "$WORK/cr1.md")
out=$(rk stub-basis --basis "$WORK/cr1.basis" --report "$WORK/cr1.md"); rc=$?
check "12e: 다시 부른 stub-basis 는 0 이고 리포트를 바꾸지 않는다" \
  "$rc/$(col "$out" 근거)/$(sha "$WORK/cr1.md")" "0/1/$h"

# Two causes keep the judge's order, and other cause lines already there refuse.
{ cat "$WORK/cr1.basis"; printf '사실\t원인 해소 근거\tA#1.md\t-\t-\t사람 답\n'; } > "$WORK/cr-two.basis"
stub_refused "12e: 다른 원인 근거 줄이 이미 있는 리포트는 거부한다" "$WORK/cr-two.basis" "$WORK/cr1.md"
mk_stub "$WORK/cr-two.md"
out=$(rk stub-basis --basis "$WORK/cr-two.basis" --report "$WORK/cr-two.md")
check "12e: 원인이 둘이면 판정이 낸 순서로 두 줄이 실린다" \
  "$(col "$out" 근거)/$(grep -n '^좌석 재킥오프 원인 근거: ' "$WORK/cr-two.md" | sed 's/ · .*//' | tr '\n' ' ')" \
  "2/5:좌석 재킥오프 원인 근거: 기록=B#1.md 6:좌석 재킥오프 원인 근거: 기록=A#1.md "

# What stub-basis refuses, the report untouched.
mk_stub "$WORK/cr-row.md"; printf -- '- `run` | 교대=0 | prev=0\n' >> "$WORK/cr-row.md"
stub_refused "12e: 원장 행이 있는 리포트는 거부한다" "$WORK/cr1.basis" "$WORK/cr-row.md"
mk_stub "$WORK/cr-none.md.src"; grep -v '^좌석 재킥오프 근거: ' "$WORK/cr-none.md.src" > "$WORK/cr-none.md"
stub_refused "12e: 좌석 재킥오프 근거 줄이 없는 리포트는 거부한다" "$WORK/cr1.basis" "$WORK/cr-none.md"
mk_stub "$WORK/cr-bad.md"
printf '사실\t원인 해소 근거\tB#1.md\t-\t사람 답\n' > "$WORK/cr-bad5.basis"
stub_refused "12e: 칸이 모자란 근거 파일은 거부한다" "$WORK/cr-bad5.basis" "$WORK/cr-bad.md"
{ cat "$WORK/cr1.basis"; printf '사실\t원인 해소 근거\tA#1.md\t-\t-\t불일치\n'; } > "$WORK/cr-badv.basis"
stub_refused "12e: 결과 값이 어긋난 줄이 하나라도 있으면 거부한다" "$WORK/cr-badv.basis" "$WORK/cr-bad.md"
stub_refused "12e: 없는 근거 파일은 거부한다" "$WORK/cr-no-such.basis" "$WORK/cr-bad.md"

# A source that did not end 이어감 leaves an empty file, an earlier judgment's
# lines gone, and an empty file leaves the report as it is.
cp "$WORK/cr1.basis" "$WORK/cr-e1.basis"
out=$(jdg RKJ-E1 --basis-out "$WORK/cr-e1.basis")
check "12e: 이어감이 아닌 원천의 원인 해소 사실은 - 다" "$(fact "$out" '원인 해소')/$(cnt "$out" '원인 해소 근거')" "-/0"
check "12e: 그 판정은 앞 판정의 줄을 지우고 빈 근거 파일을 남긴다" \
  "$([ -f "$WORK/cr-e1.basis" ] && wc -c < "$WORK/cr-e1.basis" | tr -d ' ')" "0"
h=$(sha "$WORK/cr-bad.md")
out=$(rk stub-basis --basis "$WORK/cr-e1.basis" --report "$WORK/cr-bad.md"); rc=$?
check "12e: 빈 근거 파일이면 0 줄이고 리포트를 바꾸지 않는다" "$rc/$(col "$out" 근거)/$(sha "$WORK/cr-bad.md")" "0/0/$h"

# The seat's and the morning report's instructions name the same line and calls.
SKR="$repo_root/plugins/cc-cmds/skills/autopilot/references"
has "12e: 아침 보고서의 이어받은 인가 항목이 원인 근거 줄을 보이라고 적는다" \
  "$(grep '^- \*\*이어받은 인가\*\*' "$SKR/act3-report.md")" '좌석 재킥오프 원인 근거:'
has "12e: 좌석 판정 항목이 --basis-out 을 준다" "$(grep '^2\. \*\*Judge\.\*\*' "$SKR/act2-seat.md")" '--basis-out'
has "12e: 좌석 판정 항목이 그 값을 successor.sh judge 에 변수로 준다" "$(grep '^2\. \*\*Judge\.\*\*' "$SKR/act2-seat.md")" \
  'CC_REKICK_BASIS_OUT="${TMPDIR:-/tmp}/cc-rekick-seat-<원천 런 id>.basis" bash <plugin root>/orchestrator/successor.sh judge'
has "12e: 스텁 작성 항목이 stub-basis 를 부른다" \
  "$(grep '^1\. \*\*Create the morning-report stub\*\*' "$SKR/act2-seat.md")" 'rekick.sh stub-basis --basis'

# 2 — the same cause, the output differs from the expected line.
CR2=20261101-ae000002
cr_src "$CR2"; cr_rec 'B#1.md' "$CR_CMD" release; cr_park B 'B#1.md'; cr_end
out=$(cjdg "$CR2")
check "12e: 출력이 기대와 다르면 대기이고 키는 원인해소 <기록 이름> 이다" \
  "$(col "$out" 판정)/$(col "$out" 대기)/$(col "$out" 대기 3)/$(fired "$out")" "대기/원인해소/원인해소 B#1.md/"
check "12e: 그 질문은 기록의 질문 문면과 다르다는 문장이다" "$(cwait "$out" '원인해소 B#1.md')" \
  "B#1 의 선행 대기 — 해소 확인 명령 \`$CR_CMD\` 의 출력이 기대 출력 \`release\` 와 다릅니다(출력 ${#CR_BR} 바이트)"
check "12e: 풀리지 않은 원인은 원인 해소 0/1 이다" "$(fact "$out" '원인 해소')" "0/1"
# 4 — a person's answer under the key resolves it.
printf '원인해소 B#1.md\t원인이 풀렸음 — 새 런 열기\n' > "$WORK/asked-cr-yes"
out=$(cjdg "$CR2" --asked "$WORK/asked-cr-yes" --basis-out "$WORK/cr2.basis")
check "12e: 원인해소 키에 답하면 허용이고 근거는 사람 답이다" \
  "$(col "$out" 판정)/$(fact "$out" '원인 해소')/$(cbasis "$out")" "허용/1/1/B#1.md|-|-|사람 답"
mk_stub "$WORK/cr2.md"
rk stub-basis --basis "$WORK/cr2.basis" --report "$WORK/cr2.md" >/dev/null
check "12e: 근거 줄 바로 아래에 네 값이 실린다 (사람 답)" "$(below "$WORK/cr2.md")" \
  "좌석 재킥오프 원인 근거: 기록=B#1.md · 확인 명령=- · 워크트리=- · 결과=사람 답"
# 8 — verify-subset takes only 「원인이 풀렸음 — 새 런 열기」 under that key.
printf '원인해소 B#1.md\t후속 런을 열지 않음\n' > "$WORK/asked-cr-no"
SL_ASKED="$WORK/asked-cr-no"; seat_link "$CR2" 20261101-ae000102
check "12e: 원인해소 키에 다른 답을 단 좌석 경로는 verify-subset 이 원인해소로 거절한다" "$SL_RC/$SL_VS/$SL_VSN" "0/실패/원인해소"
[ "$SL_VS" = "실패" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
SL_ASKED="$WORK/asked-cr-yes"; seat_link "$CR2" 20261101-ae000202
check "12e: 원인이 풀렸음으로 답한 좌석 경로는 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
SL_ASKED=""

# 3 — no confirmation fields, or a record with an option: nothing runs.
CR3=20261101-ae000003
cr_src "$CR3"; cr_rec 'B#1.md'; cr_park B 'B#1.md'; cr_end
out=$(cjdg "$CR3")
check "12e: 해소 확인 필드가 없는 원인 기록은 대기이고 명령이 없다는 질문이다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')" "대기/B#1 의 선행 대기 — 이 기록에는 해소 확인 명령이 없습니다 — 원인이 풀렸는지 확인해 주세요"
CR3B=20261101-ae000013
cr_src "$CR3B"; cr_rec 'B#1.md' "$CR_GH" MERGED 옵션; cr_park B 'B#1.md'; cr_end
n0=$(cgh_n)
out=$(cjdg "$CR3B")
has "12e: 선택지가 있는 기록의 필드 모양 줄은 명령으로 읽지 않는다" "$(cwait "$out" '원인해소 B#1.md')" "이 기록에는 해소 확인 명령이 없습니다"
check "12e: 그 기록의 명령은 실행되지 않는다" "$(cgh_n)" "$n0"

# 5 — no parked segment: the cause is the clause settled 「…이어 가기」.
CR5=20261101-ae000005
cr_src "$CR5"; cr_settle 1 '불가능으로 정산하고 이어 가기'; cr_clause "$CR_LN"; cr_end
out=$(cjdg "$CR5")
check "12e: park 없이 이어 가기로 정산한 절만 있으면 그 근거 기록이 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/원인해소 shift/clause-C1#1.md/0/1"
has "12e: 그 대기의 질문은 근거 기록의 질문 문면을 싣는다" "$(cwait "$out" '원인해소 shift/clause-C1#1.md')" "종료 절 C1 의 근거를 내 주세요 — "

# 6 · 11 — the other kinds of a void end, and none.
mk_seat 20261101-ae000006 해당없음 포기
out=$(jdg 20261101-ae000006)
has "12e: 무효화 갈래의 포기는 L3 이다" "$(fired "$out")" "L3 "
mk_seat 20261101-ae000016 해당없음 단계닫힘
out=$(jdg 20261101-ae000016)
check "12e: 단계닫힘은 L11 이고 원인 해소를 판정하지 않는다" "$(fired "$out")/$(fact "$out" '원인 해소')" "L11 /-"
mk_seat 20261101-ae000011 해당없음
out=$(jdg 20261101-ae000011)
check "12e: 부류 없는 무효화 종료는 L11 이다" "$(fired "$out")" "L11 "

# 7 — a gh confirmation runs with its configuration directory outside the source.
CR7=20261101-ae000007
cr_src "$CR7"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'; cr_end
before=$(src_sum "$CR7")
n0=$(cgh_n)
out=$(cjdg "$CR7")
check "12e: gh 확인 명령을 실행한 판정도 원천 파일·런 디렉터리·색인을 바꾸지 않는다" "$(src_sum "$CR7")" "$before"
check "12e: gh 실행 뒤에도 원천 런 디렉터리에 gh-ro 가 없다" "$(ls -d "$FX_RUN_DIR/gh-ro" 2>/dev/null)" ""
gdir=$(tail -n 1 "$CR_GHLOG")
check "12e: 가짜 gh 가 한 번 돌고 판정은 허용이다" "$(( $(cgh_n) - n0 ))/$(col "$out" 판정)" "1/허용"
case "$gdir" in
  ''|"$FX_RUN_DIR"*) bad "12e: gh 의 GH_CONFIG_DIR 은 원천 런 디렉터리 밖이다" "got '$gdir'" ;;
  *) ok "12e: gh 의 GH_CONFIG_DIR 은 원천 런 디렉터리 밖이다" ;;
esac
check "12e: 그 임시 설정 디렉터리는 판정 뒤에 지워진다" "$(ls -d "$gdir" 2>/dev/null)" ""

# 9 — a parked segment with no `세그먼트 park` answer is asked of a person.
CR9=20261101-ae000009
cr_src "$CR9"; fx_segment B 구현; fx_segment B park; cr_end
out=$(cjdg "$CR9")
check "12e: park 답 없는 park 세그먼트는 원인해소 세그먼트 <키> 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 세그먼트 B')" \
  "대기/세그먼트 \`B\` 는 \`세그먼트 park\` 답 없이 park 되었습니다 — 원인이 풀렸는지 확인해 주세요"

# 10 — two causes, one cleared.
CR10=20261101-ae000010
cr_src "$CR10"; cr_rec 'A#1.md' "$CR_CMD" "$CR_BR"; cr_rec 'B#1.md' "$CR_CMD" release
cr_park A 'A#1.md'; cr_park B 'B#1.md'; cr_end
out=$(cjdg "$CR10")
check "12e: 원인 둘 가운데 하나만 풀리면 대기 줄 하나와 원인 해소 1/2 다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/1/원인해소 B#1.md/1/2"

# 12 — an end row earlier than the void one decides the token.
CR12=20261101-ae000012
cr_src "$CR12"; fx_row 'cycle' "id=1" "상태=완료"
fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=마감" "근거=픽스처"
cr_rec 'B#1.md' "$CR_CMD" release; cr_park B 'B#1.md'; cr_end
out=$(cjdg "$CR12")
check "12e: 더 이른 끝 행이 있으면 그 토큰으로 판정하고 원인 해소는 판정하지 않는다" \
  "$(fact "$out" '종료 토큰')/$(fact "$out" '원인 해소')/$(cnt "$out" 대기)" "마감/-/0"

# 13 — a record answered otherwise, or before a lifted park, is not this park's cause.
CR13=20261101-ae000113
cr_src "$CR13"; cr_rec 'B#1.md' "$CR_GH" MERGED
fx_segment B 구현
fx_row '중단 답' "세그먼트=B" "중단 기록=$FX_RUN_DIR/halt/B#1.md" '선택지=원인 해소 후 재개' '답한 주체=사람'
fx_segment B park; cr_end
n0=$(cgh_n)
out=$(cjdg "$CR13")
check "12e: 원인 해소 후 재개로 답한 기록 뒤의 park 는 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(cgh_n)" "대기/원인해소 세그먼트 B/$n0"
CR13B=20261101-ae000213
cr_src "$CR13B"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'
fx_segment B 구현; fx_segment B park; cr_end
n0=$(cgh_n)
out=$(cjdg "$CR13B")
check "12e: 사람이 풀었다가 다시 park 된 세그먼트는 옛 기록을 실행하지 않고 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(cgh_n)" "대기/원인해소 세그먼트 B/$n0"

# 14 — a dependency park stands for its predecessor's cause.
CR14=20261101-ae000014
cr_src "$CR14"; cr_rec 'A#1.md' "$CR_CMD" "$CR_BR"; cr_park A 'A#1.md'
fx_segment B 구현
fx_row 'blocked' "대상=B" "스코프=cone" "원인=무효화" "사유=선행 무효화" "미완 선행=A"
fx_segment B park; cr_end
out=$(cjdg "$CR14")
check "12e: 의존 park 는 선행의 원인 기록 하나로 판정되고 B 몫의 대기가 없다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(fact "$out" '원인 해소')/$(fired "$out")" "허용/0/1/1/"
[ "$(col "$out" 판정)" = "허용" ] || { printf '%s\n' "$out"; tail -2 "$WORK/rk.err"; } >&2
CR14B=20261101-ae000114
cr_src "$CR14B"; fx_segment C 구현; fx_segment B 구현
fx_row 'blocked' "대상=B" "스코프=cone" "원인=무효화" "사유=선행 무효화" "미완 선행=C"
fx_segment B park; cr_end
out=$(cjdg "$CR14B")
check "12e: 의존 park 의 선행이 park 가 아니면 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)" "대기/원인해소 세그먼트 B"

# 14C–14G — a router run's dependency park. The router's cone act writes its
# row through `gate_record_cone`, which this helper calls in the gate sourced
# for its definitions, on the source run's files; the row names the target
# alias in `대상`, so only the cone reading can tell the park.
# cr_cone <label> <anchor> [field…] — one cone row, asserted to be the only
# row the call added and to carry the router's shape. The chain variable is
# moved onto the gate's row so later fixture rows link to it.
cr_cone() {
  local label="$1" a="$2" n0 n1 rc=0 last
  shift 2
  n0=$(grep -c '^- `blocked` ' "$FX_LEDGER")
  CC_GATE_SOURCE_ONLY=1 bash -c '
    g=$1; m=$2; rid=$3; rd=$4; led=$5; gr=$6; a=$7; shift 7
    . "$g" >/dev/null 2>&1 || exit 97
    set +e
    unset CC_GATE_SOURCE_ONLY
    MANIFEST=$m; RUN_ID=$rid; RUN_DIR=$rd; LEDGER=$led; GRANT=$gr
    gate_record_cone cc-cmds 스코프=cone 원인=막힘 "사유=선행 park" 근거=픽스처 "앵커 세그먼트=$a" "$@"
  ' _ "$GATE_SH" "$BASE/docs/pipeline-run/$FX_RUN_ID.plan.md" "$FX_RUN_ID" "$FX_RUN_DIR" "$FX_LEDGER" \
    "$BASE/docs/pipeline-grant/$FX_RUN_ID.md" "$a" "$@" 2>"$WORK/cr-cone.err" || rc=$?
  n1=$(grep -c '^- `blocked` ' "$FX_LEDGER")
  last=$(grep '^- `blocked` ' "$FX_LEDGER" | tail -n 1)
  check "12e: $label — 기록기가 종료 0 이고 blocked 행 하나만 늘린다" "$rc/$((n1 - n0))" "0/1"
  [ "$rc/$((n1 - n0))" = "0/1" ] || tail -3 "$WORK/cr-cone.err" >&2
  check "12e: $label — 늘어난 행은 대상=cc-cmds 인 cone 행이다" \
    "$(cr_has "$last" '대상=cc-cmds')/$(cr_has "$last" '스코프=cone')/$(cr_has "$last" "앵커 세그먼트=$a")" "예/예/예"
  FX_PREV=$(tail -n 1 "$FX_LEDGER" | tr -d '\n' | shasum -a 256 | cut -d' ' -f1)
}
# cr_has <row> <field> — 예 when the row carries that field exactly.
cr_has() { case " | $1 | " in *" | $2 | "*) printf '예' ;; *) printf '아니오' ;; esac; }
# cr_seg <id> <상태> [머지 순서] — a segment row that may carry `머지 순서`.
cr_seg() {
  if [ -n "${3:-}" ]; then fx_row segment "id=$1" "상태=$2" "워크트리=$FX_RUN_DIR" "머지 순서=$3"
  else fx_segment "$1" "$2"; fi
}
# cr_pred <run> — the run with A parked on a record whose cause has cleared.
cr_pred() { cr_src "$1"; cr_rec 'A#1.md' "$CR_CMD" "$CR_BR"; cr_park A 'A#1.md'; }

# 14C — A's cone names its merge-order successor B, and no row says why B
# parked: a cause of B's own that left no row reads the same, so it is asked.
CR14C=20261101-ae000314
cr_pred "$CR14C"; cr_seg B 구현 A; cr_cone 14C A; cr_seg B park A; cr_end
out=$(cjdg "$CR14C")
check "12e: 선행의 cone 에 담겼을 뿐 자기 cone 이 없는 후속은 의존 park 인지 판별하지 못했다는 대기다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(cwait "$out" '원인해소 세그먼트 B')/$(fact "$out" '원인 해소')" \
  "대기/1/세그먼트 \`B\` 가 의존 park 인지 판별하지 못했습니다 — 원인이 풀렸는지 확인해 주세요/1/2"
# 14D — B also anchors a cone of its own that names no `미완 선행`.
CR14D=20261101-ae000414
cr_pred "$CR14D"; cr_seg B 구현 A; cr_cone 14D A; cr_cone 14D-자기 B; cr_seg B park A; cr_end
out=$(cjdg "$CR14D")
check "12e: 후속이 미완 선행 없는 자기 cone 을 가지면 자기 원인으로 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)" "대기/원인해소 세그먼트 B"
# 14E — B's own cone names A in `미완 선행`.
CR14E=20261101-ae000514
cr_pred "$CR14E"; cr_seg B 구현 A; cr_cone 14E B '미완 선행=A'; cr_seg B park A; cr_end
out=$(cjdg "$CR14E")
check "12e: 미완 선행 을 실은 자기 cone 의 후속은 선행의 원인으로 판정되고 대기가 없다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
check "12e: 그 cone 행에 미완 선행 이 그대로 남는다" \
  "$(cr_has "$(grep '^- `blocked` ' "$FX_LEDGER" | tail -n 1)" '미완 선행=A')" "예"
# 14F — A ran again after B parked.
CR14F=20261101-ae000614
cr_pred "$CR14F"; cr_seg B 구현 A; cr_cone 14F B '미완 선행=A'; cr_seg B park A; fx_segment A 구현; cr_end
out=$(cjdg "$CR14F")
check "12e: 자기 cone 이 적은 선행이 park 에서 풀려 진행했으면 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)" "대기/원인해소 세그먼트 B"
# 14G — the router declared B in A's cone, but B's `선행`/`머지 순서` does not reach A.
CR14G=20261101-ae000714
cr_pred "$CR14G"; cr_seg B 구현; cr_seg B park; cr_cone 14G A '의존 세그먼트=A,B'; cr_end
out=$(cjdg "$CR14G")
check "12e: 선언 축으로 앵커에 닿지 않는 cone 구성원은 원인해소 세그먼트 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)" "대기/원인해소 세그먼트 B"

# 14H — a person's answer to a question on B parked it while A's cone held B,
# so B's park is its own. cr_ask issues the question on B, cr_ans closes it the
# way the gate does (the closing row names neither the class nor the segment),
# and cr_spend is the router's row that spends the answer after the park.
cr_ask() {
  fx_row '승인' "승인 id=$1" '상태=대기' '대상=cc-cmds' '절단점=판단' '막는 세그먼트=B' '질문 문면=픽스처 물음' "판단 부류=${2:-사람-결정}"
}
cr_ans() { fx_row '승인' "승인 id=$1" "상태=$2" '질문 문면=픽스처 물음' "처분 사유=${3:--}"; }
cr_spend() { fx_row '자율 승인' 'kind=judgment' "결정=$2" '세그먼트=B' "해소 승인=$1" '등급=2' '판단 부류=사람-결정' '근거=픽스처'; }
# cr_bwait <label> <run> — B's own question stays and A's cause is the one met.
cr_bwait() {
  local o; o=$(cjdg "$2")
  check "12e: $1" \
    "$(col "$o" 판정)/$(cnt "$o" 대기)/$(cwait "$o" '원인해소 세그먼트 B')/$(fact "$o" '원인 해소')" \
    "대기/1/세그먼트 \`B\` 는 \`세그먼트 park\` 답 없이 park 되었습니다 — 원인이 풀렸는지 확인해 주세요/1/2"
}
CR14H=20261101-ae000814
cr_pred "$CR14H"; cr_seg B 구현 A; cr_ask ap-h1; cr_cone 14H A; cr_ans ap-h1 거부; cr_seg B park A; cr_spend ap-h1 '거절 소비'; cr_end
cr_bwait "사람이 거부해 park 된 후속은 선행의 cone 이 담고 있어도 원인해소 세그먼트 대기다" "$CR14H"
CR14H2=20261101-ae000914
cr_pred "$CR14H2"; cr_seg B 구현 A; cr_ask ap-h2; cr_ans ap-h2 거부; cr_seg B park A; cr_spend ap-h2 '거절 소비'; cr_end
cr_bwait "사람이 거부해 park 된 후속은 선행의 cone 이 담지 않아도 같은 대기다" "$CR14H2"
CR14H3=20261101-ae001014
cr_pred "$CR14H3"; cr_seg B 구현 A; cr_ask ap-h3; cr_cone 14H-자유입력 A; cr_ans ap-h3 승인 '자유 입력'; cr_seg B park A; cr_spend ap-h3 '자유 입력 소비'; cr_end
cr_bwait "자유 입력 답을 소비한 park 도 원인해소 세그먼트 대기다" "$CR14H3"
# The run ended between the park and the row that spends the answer.
CR14H4=20261101-ae001114
cr_pred "$CR14H4"; cr_seg B 구현 A; cr_ask ap-h4 시각-승인; cr_cone 14H-미소비 A; cr_ans ap-h4 무효; cr_seg B park A; cr_end
cr_bwait "소비되지 않은 무효 답을 가진 후속은 원인해소 세그먼트 대기다" "$CR14H4"
CR14H5=20261101-ae001214
cr_pred "$CR14H5"; cr_seg B 구현 A; cr_ask ap-h5; cr_cone 14H-미소비-자유입력 A; cr_ans ap-h5 승인 '자유 입력'; cr_seg B park A; cr_end
cr_bwait "소비되지 않은 자유 입력 답을 가진 후속도 원인해소 세그먼트 대기다" "$CR14H5"
# An act's approval carries no `판단 부류`, and no row spends its refusal.
cr_act() { fx_row '승인' "승인 id=$1" '상태=대기' '대상=cc-cmds' '절단점=PR' '막는 세그먼트=B' '질문 문면=사전 인가 밖 행위를 수행할까요'; }
CR14H7=20261101-ae001414
cr_pred "$CR14H7"; cr_seg B 구현 A; cr_act ap-h8; cr_cone 14H-행위거부 A; cr_ans ap-h8 거부; cr_seg B park A; cr_end
cr_bwait "행위 승인이 거부된 뒤 park 된 후속도 원인해소 세그먼트 대기다" "$CR14H7"
# An answer that cannot be this park's cause leaves the dependency park alone:
# a refusal spent before the segment ran again, an act refused before it, and
# an adopted recommendation.
CR14H6=20261101-ae001314
cr_pred "$CR14H6"; cr_seg B 구현 A; cr_ask ap-h6; cr_ans ap-h6 거부; cr_seg B park A; cr_spend ap-h6 '거절 소비'
cr_act ap-h9; cr_ans ap-h9 거부; cr_seg B 구현 A; cr_ask ap-h7; cr_ans ap-h7 승인; cr_spend ap-h7 채택; cr_cone 14H-옛거부 B '미완 선행=A'; cr_seg B park A; cr_end
out=$(cjdg "$CR14H6")
check "12e: 다시 진행하기 전의 거부와 채택된 답은 의존 park 를 막지 않는다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(fact "$out" '원인 해소')" "허용/0/1/1"

# 14I — an act-scope `blocked` row names the segment in `세그먼트` and the alias
# in `대상`. One on B inside its park stretch is B's own cause, though A's cone
# holds B. cr_route <segment> [원인] writes the row the gate writes when it does
# not launch a stage.
cr_route() {
  fx_row 'blocked' '대상=cc-cmds' '스코프=act' "원인=${2:-막힘}" '사유=라우터 판정' "세그먼트=$1" "스테이지=$1" \
    "근거=계보=B:$1#1 픽스처" '관측=2026-11-01T00:00:00Z' '재개 명령=라우터가 부여할 때 같은 세그먼트를 다시 파견하세요'
}
# cr_deponly <label> <run> — B stands only on A, whose cause has cleared.
cr_deponly() {
  local o; o=$(cjdg "$2")
  check "12e: $1" "$(col "$o" 판정)/$(cnt "$o" 대기)/$(fact "$o" '원인 해소')" "허용/0/1/1"
}
CR14I=20261101-ae001514
cr_pred "$CR14I"; cr_seg B 구현 A; cr_route B; cr_cone 14I A; cr_seg B park A; cr_end
cr_bwait "라우터 판정 행이 지목한 후속은 선행의 cone 이 담고 있어도 원인해소 세그먼트 대기다" "$CR14I"
CR14I2=20261101-ae001614
cr_pred "$CR14I2"; cr_seg B 구현 A; cr_route B; cr_seg B 구현 A; cr_cone 14I-지난구간 B '미완 선행=A'; cr_seg B park A; cr_end
cr_deponly "다시 진행하기 전의 라우터 판정 행은 의존 park 를 막지 않는다" "$CR14I2"
CR14I3=20261101-ae001714
cr_pred "$CR14I3"; cr_seg B 구현 A; cr_route A; cr_cone 14I-다른세그먼트 B '미완 선행=A'; cr_seg B park A; cr_end
cr_deponly "다른 세그먼트를 지목한 라우터 판정 행은 의존 park 를 막지 않는다" "$CR14I3"
CR14I4=20261101-ae001814
cr_pred "$CR14I4"; cr_seg B 구현 A; cr_route B 해소; cr_cone 14I-해소 B '미완 선행=A'; cr_seg B park A; cr_end
cr_deponly "원인=해소 인 행은 의존 park 를 막지 않는다" "$CR14I4"

# 14J — a halt answer other than `세그먼트 park` that is carried out by parking
# B is B's own cause, though the router's own cone row for it is missing and
# A's cone holds B. cr_step <스텝> makes B's halt record with that step line, and
# cr_bans <선택지> [field…] is the answer row to it.
cr_step() {
  mkdir -p "$FX_RUN_DIR/halt"
  printf '# 중단\n\n**스킬**: implement-unattended\n**스텝**: %s\n**분류**: gate-unanswerable\n**질문 문면**: 픽스처 물음\n' "$1" \
    > "$FX_RUN_DIR/halt/B#1.md"
}
cr_bans() {
  local opt="$1"; shift
  fx_row '중단 답' '세그먼트=B' "중단 기록=$FX_RUN_DIR/halt/B#1.md" '스킬=implement-unattended' "선택지=$opt" '답한 주체=사람' '근거=픽스처' "$@"
}
CR14J=20261101-ae001914
cr_pred "$CR14J"; cr_seg B 구현 A; cr_step '파견 전 / 문서 크기 초과'; cr_bans '런 밖에서 처리'; cr_cone 14J-크기 A; cr_seg B park A; cr_end
cr_bwait "크기 정지에 런 밖에서 처리로 답해 park 된 후속은 원인해소 세그먼트 대기다" "$CR14J"
CR14J2=20261101-ae002014
cr_pred "$CR14J2"; cr_seg B 구현 A; cr_step 'Step 3 강제 표면 좌석 적용 — 픽스처'; cr_bans 보류; cr_cone 14J-적용보류 A; cr_seg B park A; cr_end
cr_bwait "좌석 적용 기록에 보류로 답해 park 된 후속은 원인해소 세그먼트 대기다" "$CR14J2"
CR14J3=20261101-ae002114
cr_pred "$CR14J3"; cr_seg B 구현 A; cr_step 'Step 3 구현 중 반증 — R2'; cr_bans 파킹; cr_cone 14J-파킹 A; cr_seg B park A; cr_end
cr_bwait "반증 기록에 파킹으로 답해 park 된 후속은 원인해소 세그먼트 대기다" "$CR14J3"
CR14J4=20261101-ae002214
cr_pred "$CR14J4"; cr_seg B 구현 A; cr_step 'Step 3 잔여 검증 좌석 실행 — R2'; cr_bans 보류 '라우팅=외부-보류'; cr_cone 14J-외부보류 A; cr_seg B park A; cr_end
cr_bwait "라우팅이 외부-보류인 답으로 park 된 후속은 원인해소 세그먼트 대기다" "$CR14J4"
CR14J5=20261101-ae002314
cr_pred "$CR14J5"; cr_seg B 구현 A; cr_bans 보류; cr_cone 14J-기록없음 A; cr_seg B park A; cr_end
cr_bwait "보류로 답한 기록 파일이 없어도 그 후속은 원인해소 세그먼트 대기다" "$CR14J5"
CR14J6=20261101-ae002414
cr_pred "$CR14J6"; cr_seg B 구현 A; cr_step 'Step 3 강제 표면 좌석 적용 — 픽스처'; cr_cone 14J-뒤늦은답 A; cr_seg B park A; cr_bans 보류; cr_end
cr_bwait "park 행 뒤에 선 보류 답도 후속의 제 원인이다" "$CR14J6"
# An answer no park carries out leaves the dependency park alone, and so does a
# park answer from before the segment ran again.
CR14J7=20261101-ae002514
cr_pred "$CR14J7"; cr_seg B 구현 A; cr_step 'Step 3 강제 표면 좌석 적용 — 픽스처'; cr_bans 재시도; cr_cone 14J-재시도 B '미완 선행=A'; cr_seg B park A; cr_end
cr_deponly "park 가 아닌 재시도 답은 의존 park 를 막지 않는다" "$CR14J7"
CR14J8=20261101-ae002614
cr_pred "$CR14J8"; cr_seg B 구현 A; cr_step 'Step 3 강제 표면 좌석 적용 — 픽스처'; cr_bans 보류; cr_seg B park A; cr_seg B 구현 A; cr_cone 14J-지난구간 B '미완 선행=A'; cr_seg B park A; cr_end
cr_deponly "다시 진행하기 전의 보류 답은 의존 park 를 막지 않는다" "$CR14J8"

# 14K — the shapes the router leaves when a parked predecessor holds a merge.
# No cone names B at all: its park is asked as one with no answer.
CR14K=20261101-ae002714
cr_pred "$CR14K"; cr_seg B 구현 A; cr_seg B park A; cr_end
cr_bwait "어느 cone 에도 담기지 않은 후속은 원인해소 세그먼트 대기다" "$CR14K"
# A's cone row precedes B's own park stretch; B's own row still tells the park.
CR14K2=20261101-ae002814
cr_pred "$CR14K2"; cr_cone 14K-앞선선행 A; cr_seg B 구현 A; cr_seg B park A; cr_cone 14K-자기 B '미완 선행=A'; cr_end
cr_deponly "선행의 cone 이 후속의 park 구간보다 앞서도 자기 cone 이 있으면 의존 park 다" "$CR14K2"
# The park row stands first and B's own cone row after it, beside A's cone.
CR14K3=20261101-ae002914
cr_pred "$CR14K3"; cr_seg B 구현 A; cr_cone 14K-선행 A; cr_seg B park A; cr_cone 14K-뒤 B '미완 선행=A'; cr_end
cr_deponly "park 행 뒤에 쓴 자기 cone 도 의존 park 로 읽는다" "$CR14K3"
# A chain A ← B ← C, written from the predecessor's side.
CR14K4=20261101-ae003014
cr_pred "$CR14K4"; cr_seg B 구현 A; cr_seg C 구현 B
cr_seg B park A; cr_cone 14K-사슬B B '미완 선행=A'; cr_seg C park B; cr_cone 14K-사슬C C '미완 선행=B'; cr_end
cr_deponly "두 단계 사슬은 맨 앞 선행의 원인 하나로 판정된다" "$CR14K4"

# 15 — the record the answer names is not in the run directory.
CR15=20261101-ae000015
cr_src "$CR15"; cr_park B 'B#1.md'; cr_end
out=$(cjdg "$CR15")
check "12e: 원인 기록 파일이 없으면 기록을 읽지 못했다는 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')" "대기/해소 확인 명령을 실행할 수 없습니다(기록을 읽지 못함)"

# 16 — three ways the probe cannot run the command.
CR16=20261101-ae00016a
cr_src "$CR16"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'; cr_end
n0=$(cgh_n)
out=$(CC_GATE_TOKEN_RO='' CC_GATE_KEYCHAIN=cc-cmds-rk-absent CC_GATE_CONFIRM_GH="$WORK/cr-ghbin/gh" jdg "$CR16")
check "12e: 읽기 자격이 없으면 실행하지 않고 판정불가 사유로 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')/$(cgh_n)" \
  "대기/B#1 의 선행 대기 — 해소 확인 명령을 실행할 수 없습니다(읽기 자격 없음)/$n0"
CR16B=20261101-ae00016b
cr_src "$CR16B"; cr_rec 'B#1.md' "$CR_CMD" "$CR_BR"; cr_park B 'B#1.md'; cr_end
awk -v l="- \`target\` | 별칭=rk2 | 메인 워크트리=$WT | 공통 git 디렉터리=$CG | 베이스 브랜치=main | 홈=아니오 | 원격 슬러그=t/rk2 | 절단점=머지 | 말단 행위 상한=없음" \
  '{ print } index($0, "- `target` | 별칭=rk |") == 1 { print l }' \
  "$BASE/docs/pipeline-run/$CR16B.plan.md" > "$WORK/cr16b.plan.md" && mv "$WORK/cr16b.plan.md" "$BASE/docs/pipeline-run/$CR16B.plan.md"
out=$(cjdg "$CR16B")
has "12e: 대상이 둘이고 세그먼트의 대상 별칭이 없으면 판정불가 사유로 대기다" \
  "$(cwait "$out" '원인해소 B#1.md')" "해소 확인 명령을 실행할 수 없습니다(대상 별칭 없음)"
CR16C=20261101-ae00016c
cr_src "$CR16C"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'; cr_end
out=$(CC_GATE_TOKEN_RO=rk-fixture-ro CC_GATE_CONFIRM_GH="$WORK/cr-ghbin/no-such-gh" jdg "$CR16C")
check "12e: 명령이 시작되지 못하면(127) 판정불가 사유로 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')" "대기/B#1 의 선행 대기 — 해소 확인 명령을 실행할 수 없습니다(명령 시작 실패)"

# 17 — a settle answer with no `답한 주체` is a person's, as the gate reads it.
CR17=20261101-ae000017
cr_src "$CR17"; cr_settle 1 '불가능으로 정산하고 이어 가기' 무주체; cr_clause "$CR_LN"; cr_end
out=$(cjdg "$CR17")
check "12e: 답한 주체가 없는 이어 가기 답도 그 근거 기록이 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/원인해소 shift/clause-C1#1.md/0/1"

# 18 — a run whose causes the ledger does not show is asked of a person.
CR18=20261101-ae000018
cr_src "$CR18"; cr_end
out=$(cjdg "$CR18")
check "12e: 원인을 하나도 찾지 못한 이어감 런은 원인 미상 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/원인해소 원인 미상/0/1"
check "12e: 그 질문은 원장에서 원인을 확인하지 못했다는 문장이다" "$(cwait "$out" '원인해소 원인 미상')" \
  "이 런이 멈춘 원인을 원장에서 확인하지 못했습니다 — 원인이 풀렸는지 확인해 주세요"
printf '원인해소 원인 미상\t원인이 풀렸음 — 새 런 열기\n' > "$WORK/asked-cr-unknown"
out=$(cjdg "$CR18" --asked "$WORK/asked-cr-unknown")
check "12e: 원인 미상 키에 답하면 허용이고 원인 해소 1/1 이다" "$(col "$out" 판정)/$(fact "$out" '원인 해소')" "허용/1/1"

# 19 — two parks waiting on each other name no cause, whatever else the run holds.
CR19=20261101-ae000019
cr_src "$CR19"; cr_dep A B; cr_dep B A; cr_end
out=$(cjdg "$CR19")
check "12e: 서로를 선행으로 둔 의존 park 둘은 세그먼트 대기 둘이다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(printf '%s\n' "$out" | awk -F'\t' '$1 == "대기" { printf "%s,", $3 }')" \
  "대기/2/원인해소 세그먼트 A,원인해소 세그먼트 B,"
CR19B=20261101-ae000119
cr_src "$CR19B"; cr_rec 'C#1.md' "$CR_CMD" "$CR_BR"; cr_park C 'C#1.md'; cr_dep A B; cr_dep B A; cr_end
out=$(cjdg "$CR19B")
check "12e: 풀린 원인이 따로 있어도 의존 park 순환은 대기이고 원인 해소 1/3 이다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(fact "$out" '원인 해소')" "대기/2/1/3"

# 20 — the record changed after the answer, or cannot be told unchanged.
CR20=20261101-ae000020
cr_src "$CR20"; cr_rec 'B#1.md' "$CR_GH" OPEN; cr_park B 'B#1.md'; cr_end
d0=$(sha "$FX_RUN_DIR/halt/B#1.md"); cr_rec 'B#1.md' "$CR_GH" MERGED; d1=$(sha "$FX_RUN_DIR/halt/B#1.md")
n0=$(cgh_n)
out=$(cjdg "$CR20")
check "12e: 답한 뒤 바뀐 기록은 명령을 실행하지 않고 바뀌었다는 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')/$(( $(cgh_n) - n0 ))" \
  "대기/답한 뒤 기록이 바뀌었습니다(답한 때 $(printf '%.12s' "$d0"), 지금 $(printf '%.12s' "$d1")) — 원인이 풀렸는지 확인해 주세요/0"
CR20B=20261101-ae000120
cr_src "$CR20B"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md' 무다이제스트; cr_end
n0=$(cgh_n)
out=$(cjdg "$CR20B")
check "12e: 답 행에 기록 다이제스트가 없으면 명령을 실행하지 않고 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')/$(( $(cgh_n) - n0 ))" \
  "대기/답한 뒤 기록이 바뀌었습니다(답 행에 기록 다이제스트가 없어 같은 기록인지 확인하지 못함) — 원인이 풀렸는지 확인해 주세요/0"

# 21 — the last answer a person gave on the clause decides, not the one cited.
CR21=20261101-ae000021
cr_src "$CR21"; cr_settle 1 '불가능으로 정산하고 이어 가기'; n1=$CR_LN
cr_settle 2 '불가능으로 정산'; cr_clause "$n1"; cr_end
out=$(cjdg "$CR21")
check "12e: 사람의 마지막 답이 불가능으로 정산 이면 이어감 종료라도 L3 이다" \
  "$(col "$out" 판정)/$(fired "$out")/$(fact "$out" '원인 해소')" "금지/L3 /-"
has "12e: 그 L3 은 절과 마지막 답을 말한다" "$out" \
  "원천 런 $CR21 의 종료 절 C1 에 사람이 마지막으로 준 답이 \`불가능으로 정산\` 입니다"
CR21B=20261101-ae000121
cr_src "$CR21B"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'
cr_settle 1 '불가능으로 정산하고 이어 가기'; n1=$CR_LN
cr_settle 2 '불가능으로 정산'; cr_clause "$n1"; cr_end
n0=$(cgh_n)
out=$(cjdg "$CR21B")
check "12e: park 의 원인이 풀렸어도 마지막 답이 불가능으로 정산 이면 L3 이고 명령은 돌지 않는다" \
  "$(col "$out" 판정)/$(fired "$out")/$(( $(cgh_n) - n0 ))" "금지/L3 /0"
CR21C=20261101-ae000221
cr_src "$CR21C"; cr_settle 1 '불가능으로 정산하고 이어 가기'; n1=$CR_LN
cr_settle 2 '근거를 더 모은다'; cr_clause "$n1"; cr_end
out=$(cjdg "$CR21C")
check "12e: 사람의 마지막 답이 두 정산 답이 아니면 원인 미상 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/원인해소 원인 미상/0/1"

# 21a — one request asked about two clauses: its record is named after the
# first, so both clauses' answers name it and it is one cause.
CR21D=20261101-ae000321
P_EXTRA="$SEAT_ROW
- \`종료 절\` | id=C2 | 문면=둘째 절" mk_prev "$CR21D"
fx_row 'blocked' "대상=rk" "스코프=cone" "원인=막힘" "앵커 세그먼트=clause-C1" "사유=교대 정지 — 종료 절 근거" \
  "중단 기록=$FX_RUN_DIR/halt/shift/clause-C1#1.md" "기록 다이제스트=abc" "자리=종료 절 근거" "묶인 절=C1,C2" "park 세그먼트=Z"
cr_settle 1 '불가능으로 정산하고 이어 가기'; cr_clause "$CR_LN"
fx_row '종료 절' "id=C2" "상태=불가능" "근거=중단 답 줄 $CR_LN"; cr_end
out=$(cjdg "$CR21D")
check "12e: 두 절을 묶은 요청의 답은 원인 하나이고 대기다" \
  "$(col "$out" 판정)/$(cnt "$out" 대기)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/1/원인해소 shift/clause-C1#1.md/0/1"
CR21E=20261101-ae000421
cr_src "$CR21E"
mkdir -p "$FX_RUN_DIR/halt/shift"; printf '# 종료 절 근거 요청\n' > "$FX_RUN_DIR/halt/shift/clause-ZZ#1.md"
fx_row 'blocked' "대상=rk" "스코프=cone" "원인=막힘" "앵커 세그먼트=clause-ZZ" "사유=교대 정지 — 종료 절 근거" \
  "중단 기록=$FX_RUN_DIR/halt/shift/clause-ZZ#1.md" "기록 다이제스트=abc" "자리=종료 절 근거" "묶인 절=C1" "park 세그먼트=Z"
fx_row '중단 답' "세그먼트=clause-ZZ" "중단 기록=$FX_RUN_DIR/halt/shift/clause-ZZ#1.md" \
  '선택지=불가능으로 정산하고 이어 가기' '답한 주체=사람'
cr_clause "$(wc -l < "$FX_LEDGER" | tr -d ' ')"; cr_end
out=$(cjdg "$CR21E")
check "12e: 선언되지 않은 절 이름의 기록을 가리키는 정산 답은 읽지 않고 원인 미상 대기다" \
  "$(col "$out" 판정)/$(col "$out" 대기 3)/$(fact "$out" '원인 해소')" "대기/원인해소 원인 미상/0/1"

# 22 — the judgment's time cap stops before the command.
CR22=20261101-ae000022
cr_src "$CR22"; cr_rec 'B#1.md' "$CR_GH" MERGED; cr_park B 'B#1.md'; cr_end
n0=$(cgh_n)
out=$(CC_REKICK_CAUSE_CAP_TEST_SECONDS=0 cjdg "$CR22")
check "12e: 시간 상한을 넘긴 원인은 명령을 실행하지 않고 판정 시간 상한 대기다" \
  "$(col "$out" 판정)/$(cwait "$out" '원인해소 B#1.md')/$(fact "$out" '원인 해소')/$(( $(cgh_n) - n0 ))" \
  "대기/B#1 의 선행 대기 — 해소 확인 명령을 실행할 수 없습니다(판정 시간 상한)/0/1/0"
out=$(cjdg "$CR22")
check "12e: 상한을 줄이지 않으면 같은 런은 허용이다" "$(col "$out" 판정)/$(( $(cgh_n) - n0 ))" "허용/1"

# The seat's procedure gives await its own tool ceiling.
has "12: 좌석 절차가 await 을 도구 timeout 600000 으로 부른다" \
  "$(grep -F 'await --arg' "$repo_root/plugins/cc-cmds/skills/autopilot/references/act2-seat.md")" "600000"

# Link 0 (a person's kickoff) → links 1, 2, 3 by the seat; the fourth is refused.
mk_seat RKS0 마감
SL_ASKED=""; seat_link RKS0 RKS1
check "12: 링크 1 — render-manifest --auto 는 0 이고 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "12: 링크 1 의 출처 행은 일곱 필드이고 좌석 연쇄=1 · 뿌리 런=원천 · 원인=끝 토큰이다" "$(prov_of "$SL_OUT")" \
  "- \`사전 인가\` | 이어받은 런=RKS0 | 매니페스트 sha256=$SL_PMS | 인가 기록 sha256=$SL_PGS | 좌석 연쇄=1 | 뿌리 런=RKS0 | 원인=마감"
check "12: 승인 문면은 좌석 재킥오프 로 고정된다" "$(awk -F': ' '$1 == "**승인 문면**" { print $2 }' "$SL_OUT")" "좌석 재킥오프"
check "12: 사용자 확인 문면은 좌석 재킥오프 <원천 id> 다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")" "좌석 재킥오프 RKS0"
check "12: 재킥오프 행을 원천과 바이트로 같게 옮긴다" "$(grep -c '^- `재킥오프` | ' "$SL_OUT")/$(grep -cxF -- "$SEAT_ROW" "$SL_OUT")" "1/1"
mf_check "$SL_OUT"; rc=$?
check "12: 링크 1 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
GPLAN0=$(col "$(rk graph --prev RKS0 --base "$BASE")" 계획)
check "12: 그린 계획의 단계 id 는 원천 계획의 부분집합이다" \
  "$(jq -n --argjson g "$GPLAN0" --argjson p "$(drv "$BASE/docs/pipeline-run/RKS0.plan.md" manifest_plan_json)" '([$g.steps[].id] - [$p.steps[].id]) | length')" "0"
check "12: 초안의 계획이 graph 가 그린 계획이다" "$(drv "$SL_OUT" manifest_plan_json | jq -c .)" "$(printf '%s' "$GPLAN0" | jq -c .)"
L1DRAFT="$WORK/link1.md"; cp "$SL_OUT" "$L1DRAFT"; L1PMS=$SL_PMS; L1PGS=$SL_PGS
# A kickoff default is not applied on the seat's path: `--carry --auto` may
# show `빈칸` rows, but the seat passes no `--set` for a kickoff default (only
# its three apply keys, none here), so the draft keeps the
# source's empty fields and still passes.
printf 'cost-ceiling = 12\n[t/rk]\ndeploy-triggers = branch:release\n' > "$WORK/defaults-seat"
cout=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$WORK/defaults-seat" "$BASH" "$KD" --carry "$BASE/docs/pipeline-run/RKS0.plan.md" \
         --kickoff-at "$SL_KAT" --expect-sha256 "$L1PMS" --auto 2>/dev/null)
check "12: 기본값 파일이 있으면 --carry --auto 도 빈칸 행을 보인다 (다음 단언이 공허하지 않다)" "$(cnt "$cout" 빈칸)" "2"
check "12: 좌석 초안에는 기본값 파일의 값이 들어가지 않는다" "$(grep -cE 'branch:release|cost-ceiling|비용 천장\*\*: 12' "$L1DRAFT")" "0"
out=$(jdg RKS0)
has "12: 링크 1 이 생긴 뒤 같은 원천의 judge 는 L13 으로 금지" "$(fired "$out")" "L13 "

adopt_run RKS1; seat_end 마감
out=$(jdg RKS1)
check "12: 링크 1 을 원천으로 한 judge 는 허용 · 연쇄 2/3" "$(col "$out" 판정)/$(fact "$out" 연쇄)" "허용/2/3"
[ "$(col "$out" 판정)" = 허용 ] || printf '%s\n' "$out" >&2
seat_link RKS1 RKS2
check "12: 링크 2 의 출처 행은 좌석 연쇄=2 · 뿌리 런=RKS0" "$SL_RC/$SL_VS/$(prov_of "$SL_OUT" | sed 's/.*| 좌석 연쇄=/좌석 연쇄=/')" "0/통과/좌석 연쇄=2 | 뿌리 런=RKS0 | 원인=마감"
mf_check "$SL_OUT"; rc=$?
check "12: 링크 2 초안도 check_manifest 를 통과한다" "$rc" "0"
adopt_run RKS2; seat_end 천장
out=$(jdg RKS2)
check "12: 링크 2 를 원천으로 한 judge 는 허용 · 연쇄 3/3" "$(col "$out" 판정)/$(fact "$out" 연쇄)" "허용/3/3"
[ "$(col "$out" 판정)" = 허용 ] || printf '%s\n' "$out" >&2
seat_link RKS2 RKS3
check "12: 링크 3 의 출처 행은 좌석 연쇄=3 · 원인=천장" "$SL_RC/$SL_VS/$(prov_of "$SL_OUT" | sed 's/.*| 좌석 연쇄=/좌석 연쇄=/')" "0/통과/좌석 연쇄=3 | 뿌리 런=RKS0 | 원인=천장"
mf_check "$SL_OUT"; rc=$?
check "12: 링크 3 초안도 check_manifest 를 통과한다" "$rc" "0"
sed 's/| 좌석 연쇄=3 |/| 좌석 연쇄=1 |/' "$SL_OUT" > "$WORK/rkc3-low.md"
VS_PREV="$BASE/docs/pipeline-run/RKS2.plan.md"; VS_PMSHA="$SL_PMS"; VS_PGSHA="$SL_PGS"
vs "링크 3 초안의 좌석 연쇄를 3 에서 1 로 낮추면 --auto 검사 3 이 실패한다" 실패 "$WORK/rkc3-low.md" "$SL_ASKED" 출처 --auto
mf_check "$WORK/rkc3-low.md"; rc=$?
check "12: 얼린 매니페스트에서 좌석 연쇄를 고치면 check_manifest 가 거부한다" "$( [ "$rc" != 0 ] && echo 거부)" "거부"
adopt_run RKS3; seat_end 마감
out=$(jdg RKS3)
check "12: 링크 3 을 원천으로 한 judge 는 L6 으로 금지 · 연쇄 4/3" "$(fired "$out")/$(fact "$out" 연쇄)" "L6 /4/3"
seat_link RKS3 RKS4
check "12: 링크 3 을 원천으로 render-manifest --auto 는 3 이고 초안이 없다" "$SL_RC/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)/$( [ -f "$BASE/docs/pipeline-run/RKS4.plan.md" ] && echo 있음 || echo 없음)" "3/없음/없음"
has "12: 그 거부는 상한을 짚는다" "$(cat "$WORK/rk.err")" "연쇄 상한 3"

# A person's re-kickoff in the middle starts the count again.
SL_AUTO= seat_link RKS1 RKH2
check "12: 사람 경로 링크는 네 필드 출처 행을 쓴다" "$SL_RC/$SL_VS/$(prov_of "$SL_OUT" | awk -F' [|] ' '{ print NF }')" "0/통과/4"
adopt_run RKH2; seat_end 마감
seat_link RKH2 RKH3
check "12: 사람 링크 뒤 --auto 링크의 출처 행은 좌석 연쇄=1 · 뿌리 런=사람 링크" "$SL_RC/$(prov_of "$SL_OUT" | sed 's/.*| 좌석 연쇄=/좌석 연쇄=/')" "0/좌석 연쇄=1 | 뿌리 런=RKH2 | 원인=마감"
adopt_run RKH3; seat_end 마감
out=$(jdg RKH3)
check "12: 그 링크를 원천으로 한 judge 는 L6 없이 허용 · 연쇄 2/3" "$(col "$out" 판정)/$(fact "$out" 연쇄)" "허용/2/3"

# 5x — a carried `종료 절` row with no disposition. A person's re-kickoff
# answers it, and the answer reaches the row as its disposition fields.
P_CLSFX= mk_seat RKX0 마감
check "12: 5x 원천의 종료 절 행에는 처분이 없다" "$(grep -c '^- `종료 절` | id=C1 | 문면=픽스처 절$' "$BASE/docs/pipeline-run/RKX0.plan.md")" "1"
x5_link() {  # x5_link <new id> [rows file] — 5x answers from $WORK/asked-<new id>
  local new="$1" rows="${2:-}"
  if [ -n "$rows" ]; then
    SL_ASKED="$WORK/asked-$new" SL_AUTO= seat_link RKX0 "$new" --rows "$rows"
  else
    SL_ASKED="$WORK/asked-$new" SL_AUTO= seat_link RKX0 "$new"
  fi
}
x5_row() { grep -E '^- `종료 절` \| id=C1 ' "$SL_OUT"; }
for x5 in '런 안 사실|근거 처분=런 안 사실|RKX1' '사람이 확인|근거 처분=사람 확인|RKX2' '종단 뒤|근거 시점=종단 뒤|RKX3'; do
  x5a=${x5%%|*}; x5r=${x5#*|}; x5id=${x5r#*|}; x5r=${x5r%|*}
  printf '5x C1\t%s\n' "$x5a" > "$WORK/asked-$x5id"
  x5_link "$x5id"
  check "12: 5x 답 「${x5a}」 은 렌더와 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
  [ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
  check "12: 5x 답 「${x5a}」 이 종료 절 행에 ${x5r} 을 붙인다" "$(x5_row)" "- \`종료 절\` | id=C1 | 문면=픽스처 절 | $x5r"
  mf_check "$SL_OUT"; rc=$?
  check "12: 5x 답 「${x5a}」 의 초안이 check_manifest 를 통과한다" "$rc" "0"
done
printf '5x C1\t사전 인가 행 추가 — make check\n' > "$WORK/asked-RKX4"
printf -- '- `사전 인가` | 형태=make check | 사유=5x 로 정한 근거 실행\n' > "$WORK/rows-RKX4"
x5_link RKX4 "$WORK/rows-RKX4"
check "12: 5x 의 사전 인가 행 추가 답은 그 행과 함께 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
check "12: 그 답이 종료 절 행에 근거 실행을 붙인다" "$(x5_row)" "- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 실행=make check"
printf '5x C1\t사전 인가 행 추가 — make check\n5x C1\t사전 인가 행 추가 — make lint\n' > "$WORK/asked-RKX5"
printf -- '- `사전 인가` | 형태=make check | 사유=5x\n- `사전 인가` | 형태=make lint | 사유=5x\n' > "$WORK/rows-RKX5"
x5_link RKX5 "$WORK/rows-RKX5"
check "12: 5x 에 두 형태를 고르면 종료 절 행에 근거 실행이 둘 붙는다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 실행=make check | 근거 실행=make lint"
# 「외부 조회」 needs no other row; 「외부 쓰기 — <형태>」 is covered by the
# `사전 인가` row of that shape, and the clause row carries the disposition alone.
printf '5x C1\t외부 조회\n' > "$WORK/asked-RKXS"
x5_link RKXS
check "12: 5x 답 「외부 조회」 이 종료 절 행에 근거 처분=외부 조회 를 붙여 통과한다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 처분=외부 조회"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
printf '5x C1\t외부 쓰기 — 쓰기 clickup-comment T2\n' > "$WORK/asked-RKXT"
printf -- '- `사전 인가` | 형태=쓰기 clickup-comment T2 | 사유=5x\n' > "$WORK/rows-RKXT"
x5_link RKXT "$WORK/rows-RKXT"
check "12: 5x 답 「외부 쓰기 — <형태>」 은 그 형태의 사전 인가 행과 함께 근거 처분=외부 쓰기 로 통과한다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 처분=외부 쓰기"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
mf_check "$SL_OUT"; rc=$?
check "12: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
printf -- '- `사전 인가` | 형태=쓰기 clickup-status T3 complete | 사유=5x\n' > "$WORK/rows-RKXU"
cp "$WORK/asked-RKXT" "$WORK/asked-RKXU"
x5_link RKXU "$WORK/rows-RKXU"
check "12: 「외부 쓰기」 답이 고른 형태와 다른 사전 인가 행은 덮이지 않는다" "$SL_VS/$SL_VSN" "실패/행"
# The answer is recorded as the kickoff showed the label: the default option
# carries ` ← 기본값`, the person option its 「 — 밤에 …」 tail. Both read as the
# short label, in render and in check 7's covering read alike.
printf '5x C1\t사전 인가 행 추가 — make check ← 기본값\n' > "$WORK/asked-RKXA"
cp "$WORK/rows-RKX4" "$WORK/rows-RKXA"
x5_link RKXA "$WORK/rows-RKXA"
check "12: ← 기본값 표지가 붙은 5x 답은 그 형태로 읽혀 통과한다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 실행=make check"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
printf '5x C1\t사람이 확인 — 밤에 그 절에서 명령 초안과 함께 멈춥니다\n' > "$WORK/asked-RKXB"
x5_link RKXB
check "12: 설명 꼬리가 붙은 「사람이 확인」 답은 근거 처분=사람 확인 으로 읽혀 통과한다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 처분=사람 확인"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
printf '5x C1\t사전 인가 행 추가 — make check ← 기본값\n5x C1\t사전 인가 행 추가 — make check' > "$WORK/asked-RKXC"
cp "$WORK/rows-RKX4" "$WORK/rows-RKXC"
x5_link RKXC "$WORK/rows-RKXC"
check "12: 같은 형태를 두 번 고르면 근거 실행은 하나 붙고, 줄바꿈 없는 마지막 줄도 읽힌다" "$SL_RC/$(x5_row)" \
  "0/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 실행=make check"
printf '5x C1\t사전 인가 행 추가 — make check ← 추천 ← 기본값\n' > "$WORK/asked-RKXD"
x5_link RKXD "$WORK/rows-RKX4"
check "12: 표지를 뗀 뒤에도 ← 가 남은 형태는 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
printf -- '- `사전 인가` | 형태=make test | 사유=5x\n' > "$WORK/rows-RKX6"
cp "$WORK/asked-RKX4" "$WORK/asked-RKX6"
x5_link RKX6 "$WORK/rows-RKX6"
check "12: 5x 가 고른 형태와 다른 사전 인가 행은 덮이지 않는다" "$SL_VS/$SL_VSN" "실패/행"
printf '5x C1\t나중에 정함\n' > "$WORK/asked-RKX7"
x5_link RKX7
check "12: 처분 선택지 밖의 5x 답은 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
has "12: 그 거부는 절 id 를 든다" "$(cat "$WORK/sl.rerr")" "5x 답이 처분 선택지"
: > "$WORK/asked-RKX8"
x5_link RKX8
check "12: 5x 답 없이 처분 없는 종료 절을 이어받은 사람 초안은 실패한다" "$SL_RC/$SL_VS" "0/실패"
has "12: 그 실패는 처분 검사의 거절을 싣는다" "$(cat "$WORK/sl.verr")$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/RKX0.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/asked-RKX8" --grant "$WORK/sl.block")" "처분이 없습니다"
# A CI answer names one check per line. The alias ends at the first ` · `, so a
# check's own ` · ` and ` — ` stay in its name; the same check counts once.
printf '5x C1\tCI 결과 — rk · unit (1, 2) ← 기본값\n5x C1\tCI 결과 — rk · lint · a — b\n5x C1\tCI 결과 — rk · unit (1, 2)\n' > "$WORK/asked-RKXE"
x5_link RKXE
check "12: 5x 의 CI 결과 답이 처분·대상·체크들을 붙인다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 처분=CI 결과 | 근거 대상=rk | 근거 체크=unit (1, 2) | 근거 체크=lint · a — b"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
printf '5x C1\tCI 결과 — rk · unit\n5x C1\tCI 결과 — other · lint\n' > "$WORK/asked-RKXF"
x5_link RKXF
check "12: 별칭이 다른 CI 결과 답은 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
printf '5x C1\tCI 결과 — rk\n' > "$WORK/asked-RKXG"
x5_link RKXG
check "12: 체크가 없는 CI 결과 답은 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
printf '5x C1\tCI 결과 — rk · unit\n5x C1\t사람이 확인\n' > "$WORK/asked-RKXH"
x5_link RKXH
check "12: CI 결과와 사람이 확인 을 함께 고른 초안은 실패한다" "$SL_RC/$SL_VS" "0/실패"
# A scoped answer splits into the shape and its scope, and the `사전 인가` row
# it covers is the shape alone.
printf '5x C1\t사전 인가 행 추가 — npx jest --findRelatedTests · 변경 범위 src/**/*.ts src/**/*.tsx ← 기본값\n' > "$WORK/asked-RKXI"
printf -- '- `사전 인가` | 형태=npx jest --findRelatedTests | 사유=5x\n' > "$WORK/rows-RKXI"
x5_link RKXI "$WORK/rows-RKXI"
check "12: 변경 범위가 붙은 5x 답이 형태만의 사전 인가 행을 덮고 두 필드를 붙인다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 실행=npx jest --findRelatedTests | 변경 범위=src/**/*.ts src/**/*.tsx"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
printf '5x C1\t사전 인가 행 추가 — npx jest --findRelatedTests · 변경 범위 src/**\n5x C1\t사전 인가 행 추가 — npx jest --findRelatedTests · 변경 범위 lib/**\n' > "$WORK/asked-RKXJ"
x5_link RKXJ "$WORK/rows-RKXI"
check "12: 같은 형태에 다른 변경 범위를 고른 답은 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
# A source row that already has the fields is carried byte for byte.
P_CLSFX=' | 근거 처분=CI 결과 | 근거 대상=rk | 근거 체크=unit (1, 2) | 근거 체크=lint · a — b' mk_seat RKXP 마감
: > "$WORK/asked-RKXQ"
SL_ASKED="$WORK/asked-RKXQ" SL_AUTO= seat_link RKXP RKXQ
check "12: CI 결과 필드를 가진 원천 행은 바이트 그대로 이어받는다" "$SL_RC/$SL_VS/$(x5_row)" \
  "0/통과/$(grep -E '^- `종료 절` \| id=C1 ' "$BASE/docs/pipeline-run/RKXP.plan.md")"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
# The seat answers a bare source row only with its own `5x <id>` answer
# `사람이 확인`: with none, render-manifest names the row and draws nothing.
SL_ASKED=""; seat_link RKX0 RKX9
check "12: 좌석의 render-manifest --auto 는 5x 답 없는 처분 없는 종료 절에 3 이고 매니페스트 초안이 없다" \
  "$SL_RC/$(grep -c '^\*\*' "$WORK/sl.draft")" "3/0"
check "12: 처분 없는 절 줄은 표준 오류에 하나로 절 id 를 들고 표준 출력은 비어 있다" \
  "$(grep -c "^처분 없는 절${TAB}" "$WORK/sl.rerr")/$(grep "^처분 없는 절${TAB}" "$WORK/sl.rerr")/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)" \
  "1/처분 없는 절${TAB}C1/없음"
# The plan's shape refusal comes before the missing answer: a source whose
# plan fails the shape check and whose clause is bare is refused for the shape,
# with no `처분 없는 절` line.
P_CLSFX='' P_PLAN='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["D1", "X9"] } ] }' \
  mk_seat RKXG0 마감
SL_ASKED=""; seat_link RKXG0 RKXG1
check "12: 모양 검사에 걸리고 처분 없는 절도 있는 원천은 모양 거부가 먼저이고 처분 없는 절 줄이 없다" \
  "$SL_RC/$(grep -c "^처분 없는 절${TAB}" "$WORK/sl.rerr")" "3/0"
has "12: 그 거부는 모양 검사를 든다" "$(cat "$WORK/sl.rerr")" "빼고 난 그래프가 모양 검사를 통과하지 않습니다"
printf '5x C1\t사람이 확인\n' > "$WORK/asked-RKXS1"
SL_ASKED="$WORK/asked-RKXS1"; seat_link RKX0 RKXS1
check "12: 좌석이 5x 에 사람이 확인 을 쓰면 렌더와 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || tail -3 "$WORK/sl.rerr" "$WORK/sl.verr" >&2
check "12: 그 답이 종료 절 행에 근거 처분=사람 확인 을 붙인다" "$(x5_row)" "- \`종료 절\` | id=C1 | 문면=픽스처 절 | 근거 처분=사람 확인"
check "12: 그 초안의 사용자 확인 문면은 좌석 재킥오프 <원천> / 사람이 확인 이다" \
  "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")" "좌석 재킥오프 RKX0 / 사람이 확인"
mf_check "$SL_OUT"; rc=$?
check "12: 그 좌석 초안이 check_manifest 를 통과한다" "$rc" "0"
XS1_OUT="$SL_OUT"; XS1_PMS="$SL_PMS"; XS1_PGS="$SL_PGS"
: > "$WORK/asked-xs0"
has "12: 5x 답 없는 좌석 검증은 사람의 5x 를 가리켜 거부한다" "$(rk verify-subset "$XS1_OUT" "$BASE/docs/pipeline-run/RKX0.plan.md" --expect-sha256 "$XS1_PMS" --expect-grant-sha256 "$XS1_PGS" --asked "$WORK/asked-xs0" --grant "$WORK/sl.block" --auto)" "좌석은 처분 없는 종료 절을 이어받지 않습니다"
for xs_bad in '런 안 사실' '사람이 확인 — 밤에 그 절에서 명령 초안과 함께 멈춥니다'; do
  printf '5x C1\t%s\n' "$xs_bad" > "$WORK/asked-RKXS2"
  SL_ASKED="$WORK/asked-RKXS2"; seat_link RKX0 RKXS2
  check "12: 좌석의 5x 답이 사람이 확인 이 아니면 render-manifest --auto 가 3 이다 ($xs_bad)" \
    "$SL_RC/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)" "3/없음"
  has "12: 그 거부는 사람이 확인 하나뿐임을 짚는다 ($xs_bad)" "$(cat "$WORK/sl.rerr")" "좌석의 5x 답은 사람이 확인 하나뿐입니다"
  has "12: verify-subset --auto 도 그 답을 거부한다 ($xs_bad)" "$(rk verify-subset "$XS1_OUT" "$BASE/docs/pipeline-run/RKX0.plan.md" --expect-sha256 "$XS1_PMS" --expect-grant-sha256 "$XS1_PGS" --asked "$WORK/asked-RKXS2" --grant "$WORK/sl.block" --auto)" "좌석의 5x 답은 사람이 확인 하나뿐입니다"
done
# A row that already has a disposition takes no seat 5x.
mk_seat RKXV 마감
SL_ASKED="$WORK/asked-RKXS1"; seat_link RKXV RKXW
check "12: 처분이 있던 절에 좌석이 5x 를 쓰면 render-manifest --auto 가 3 이다" "$SL_RC" "3"
has "12: 그 거부는 처분 없는 종료 절에만 답한다고 짚는다" "$(cat "$WORK/sl.rerr")" "좌석의 5x 는 처분 없는 종료 절에만 답합니다"
SL_ASKED=""; seat_link RKXV RKXW
check "12: 5x 없는 같은 좌석 링크는 통과한다 (다음 단언이 공허하지 않다)" "$SL_RC/$SL_VS" "0/통과"
has "12: verify-subset --auto 도 처분이 있던 절의 5x 키를 거부한다" "$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/RKXV.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/asked-RKXS1" --grant "$WORK/sl.block" --auto)" "좌석의 5x 는 처분 없는 종료 절에만 답합니다"
SL_ASKED=""
unset -f x5_link x5_row

# verify-subset --auto check 3 — five drafts against the seat source RKS0.
VS_PREV="$BASE/docs/pipeline-run/RKS0.plan.md"; VS_PMSHA="$L1PMS"; VS_PGSHA="$L1PGS"
: > "$WORK/asked-seat0"
vs "--auto 가 만든 일곱 필드 초안은 --auto 에서 통과한다" 통과 "$L1DRAFT" "$WORK/asked-seat0" "" --auto
vs "같은 일곱 필드 초안은 --auto 없이 실패한다" 실패 "$L1DRAFT" "$WORK/asked-seat0" 출처
sed 's/ | 좌석 연쇄=1 | 뿌리 런=RKS0 | 원인=마감$//' "$L1DRAFT" > "$WORK/v-p4.md"
vs "세 필드를 지운 네 필드 초안은 --auto 에서 실패한다" 실패 "$WORK/v-p4.md" "$WORK/asked-seat0" 출처 --auto
sed 's/| 원인=마감$/| 원인=마감 | 덧=1/' "$L1DRAFT" > "$WORK/v-p8.md"
vs "필드가 하나 더 붙은 출처 행은 --auto 에서 실패한다" 실패 "$WORK/v-p8.md" "$WORK/asked-seat0" 출처 --auto
sed 's/| 원인=마감$/| 원인=결함/' "$L1DRAFT" > "$WORK/v-pc.md"
vs "원인이 원천의 끝 토큰과 다른 출처 행은 --auto 에서 실패한다" 실패 "$WORK/v-pc.md" "$WORK/asked-seat0" 출처 --auto
sed 's/| 좌석 연쇄=1 |/| 좌석 연쇄=2 |/' "$L1DRAFT" > "$WORK/v-pk.md"
vs "좌석 연쇄가 다시 낸 값과 다른 출처 행은 --auto 에서 실패한다" 실패 "$WORK/v-pk.md" "$WORK/asked-seat0" 출처 --auto
# The consent row stays the source's.
sed 's/연쇄 상한=3/연쇄 상한=9/' "$L1DRAFT" > "$WORK/v-cap.md"
vs "연쇄 상한을 넓힌 초안은 --auto 에서 실패한다" 실패 "$WORK/v-cap.md" "$WORK/asked-seat0" 동의 --auto
sed 's/길이=PT48H0M0S/길이=PT96H0M0S/' "$L1DRAFT" > "$WORK/v-len.md"
vs "길이를 늘린 초안은 --auto 에서 실패한다" 실패 "$WORK/v-len.md" "$WORK/asked-seat0" 동의 --auto
# Check 10 — the length fallback, measured from the draft's kickoff.
L1KAT=$(awk -F': ' '$1 == "**킥오프 일시**" { print $2 }' "$L1DRAFT")
L1FB=$(jq -rn --arg k "$L1KAT" '($k | fromdateiso8601) + 172800 | todateiso8601')
sed "s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: $L1FB/" "$L1DRAFT" > "$WORK/v-fb.md"; reseal "$WORK/v-fb.md"
vs "킥오프 일시 + 원천 길이 의 마감은 --auto 에서 통과한다" 통과 "$WORK/v-fb.md" "$WORK/asked-seat0" "" --auto
sed 's/ | 좌석 연쇄=1 | 뿌리 런=RKS0 | 원인=마감$//' "$WORK/v-fb.md" > "$WORK/v-fb4.md"
vs "같은 마감은 --auto 없이 검사 10 에서 실패한다" 실패 "$WORK/v-fb4.md" "$WORK/asked-seat0" 마감
L1FBX=$(jq -rn --arg k "$L1KAT" '($k | fromdateiso8601) + 172800 + 3600 | todateiso8601')
sed "s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: $L1FBX/" "$L1DRAFT" > "$WORK/v-fbx.md"
vs "킥오프 일시가 아닌 다른 순간에 길이를 붙인 마감은 --auto 에서도 실패한다" 실패 "$WORK/v-fbx.md" "$WORK/asked-seat0" 마감 --auto

# A graph `graph` calls changed: no draft on the seat's path.
P_PLAN='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["D1", "X9"] } ] }' \
  mk_seat RKCG 마감
check "12: 빼고 난 계획의 의존이 끊긴 원천은 graph 가 바뀜 이다" "$(col "$(rk graph --prev RKCG --base "$BASE")" 그래프)" "바뀜"
SL_ASKED=""; seat_link RKCG RKCG1
check "12: 그 원천에서 render-manifest --auto 는 3 이고 초안이 없다" "$SL_RC/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)" "3/없음"
L1DL=$(awk -F': ' '$1 == "**벽시계 마감**" { print $2 }' "$L1DRAFT")
out=$(rk render-manifest --auto --accepted extra --prev RKS0 --base "$BASE" --run-id RKSA --kickoff-at "$L1KAT" --deadline "$L1DL" \
        --expect-sha256 "$L1PMS" --expect-grant-sha256 "$L1PGS" --asked "$WORK/asked-seat0" 2>/dev/null); rc=$?
check "12: --auto 에 --accepted 는 용법 오류다" "$rc/$out" "2/"

# An answered base-design wait reaches the draft and verify-subset --auto.
P_EXTRA="$SEAT_ROW
- \`베이스 설계\` | 문서=docs/rk-base.md | sha256=$OLDBASESHA | 티켓=T1" mk_seat RKCB 마감
out=$(jdg RKCB)
check "12: 베이스 설계가 바뀐 원천의 judge 는 대기 · 베이스설계 · 7.8" \
  "$(col "$out" 판정)/$(col "$out" 대기)/$(col "$out" 대기 3)" "대기/베이스설계/7.8"
printf '7.8\t묶는다\n' > "$WORK/asked-cb"
out=$(jdg RKCB --asked "$WORK/asked-cb")
check "12: 7.8 을 답한 judge 는 허용이고 기다림 줄이 없다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
SL_ASKED="$WORK/asked-cb"; seat_link RKCB RKCB1 --bind-base "$NOWBASE"
check "12: 답한 7.8 과 --bind-base 로 그린 초안이 verify-subset --auto 를 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "12: 그 초안의 사용자 확인 문면은 좌석 재킥오프 <원천> / 묶는다" \
  "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")" "좌석 재킥오프 RKCB / 묶는다"

# An answered target confirmation, with and without --targets.
mk_seat RKCT 마감
sed 's/| 원격 슬러그=t\/rk |/| 원격 슬러그=t\/rk-moved |/' "$BASE/docs/pipeline-run/RKCT.plan.md" | grep -E '^- `target`' > "$WORK/targets-ct"
printf '대상확인 rk\t원격 슬러그는 t/rk-moved 다\n' > "$WORK/asked-ct"
SL_ASKED="$WORK/asked-ct"; seat_link RKCT RKCT1 --targets "$WORK/targets-ct"
check "12: 답한 대상 확인과 --targets 로 그린 초안이 verify-subset --auto 를 통과한다" "$SL_RC/$SL_VS" "0/통과"
SL_ASKED="$WORK/asked-ct"; seat_link RKCT RKCT2
check "12: --targets 없이 그리면 원천 대상 행이 그대로 옮겨진다" \
  "$(grep -E '^- `target`' "$SL_OUT")" "$(grep -E '^- `target`' "$BASE/docs/pipeline-run/RKCT.plan.md")"
SL_ASKED=""

# A seat source whose design and audit are out but whose visual steps stay: the
# seat's draft keeps the interview row, and its copy equals the source record.
P_PLAN="$PLANVIS" P_EXTRA="$SEAT_ROW" mk_prev RKSV
fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
seat_end 마감
seat_link RKSV RKSV1
check "12: 시각 단계가 남는 좌석 원천의 render-manifest --auto 는 0 이고 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "12: 그 좌석 초안은 인터뷰 행을 새 run id 로 하나 싣는다" \
  "$(grep -c '^- `사전 인가` | 인터뷰 기록=docs/pipeline-run/RKSV1\.interview\.md | ' "$SL_OUT")" "1"
check "12: 그 좌석 초안의 인터뷰 복사본이 원천 기록과 같다" \
  "$(sha "$BASE/docs/pipeline-run/RKSV1.interview.md")" "$(sha "$BASE/docs/pipeline-run/RKSV.interview.md")"

# A `플러그인 허용` row whose key an account has now carries byte for byte, and
# the successor passes its checks.
PA_ROW="- \`플러그인 허용\` | 플러그인=$PA_N | 사유=픽스처"
pa_acct "$PA_N"
P_EXTRA="$SEAT_ROW
$PA_ROW" mk_seat RKPA 마감
check "12: 원천 매니페스트에 플러그인 허용 행이 있다 (다음 단언이 공허하지 않다)" \
  "$(grep -cxF -- "$PA_ROW" "$BASE/docs/pipeline-run/RKPA.plan.md")" "1"
seat_link RKPA RKPA1
check "12: 플러그인 허용 행이 있는 원천도 render-manifest --auto 가 0 이고 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "12: 후속 매니페스트에는 플러그인 허용 행이 바이트 그대로 하나 있다" \
  "$(grep -c '^- `플러그인 허용`' "$SL_OUT")/$(grep -cxF -- "$PA_ROW" "$SL_OUT")" "1/1"
mf_check "$SL_OUT"; rc=$?
check "12: 플러그인 허용 행을 이어 쓴 후속 초안이 check_manifest 를 통과한다" "$rc" "0"

# A seat source whose pipeline-run probe names a run id: with no `--set`, the
# seat's link has neither the new probe nor the check 5c would give, and no
# successor passes.
P_PROBE="\`$RB_OLD\`" P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$SEAT_ROW
$RB_ROW" mk_seat RKRBS 마감
seat_link RKRBS RKRBS1
check "12: 런 id 를 담은 프로브의 좌석 원천은 render-manifest --auto 가 1 이고 후속 초안이 없다" \
  "$SL_RC/$SL_VS/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)" "1//없음"
# A source the pipeline applies reaches a successor only on the seat's own
# check: its `적용 점검` row is not carried, and with no `--set 런:apply-check`
# the render refuses before verify-subset.
has "12: 그 거절은 5c 로 다시 돌린 적용 점검을 요구한다" "$(cat "$WORK/sl.rerr")" "5c 로 다시 돌린 점검(--set 런:apply-check)이 필요합니다"
AC_ROW="- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' 'make probe' | shasum -a 256 | cut -d' ' -f1)"
P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$SEAT_ROW
$AC_ROW" mk_seat RKACS 마감
seat_link RKACS RKACS1
check "12: 런 id 없는 프로브라도 파이프라인이 적용하는 좌석 원천은 --set 없이 render-manifest --auto 가 1 이다" "$SL_RC/$SL_VS" "1/"
has "12: 그 거절도 적용 점검을 든다" "$(cat "$WORK/sl.rerr")" "원천의 적용 점검 행을 이어받을 수 없어"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
check "12: 키가 켬인 행만 이으면 렌더와 verify-subset 이 플러그인 알림을 내지 않는다" \
  "$(cat "$WORK/sl.rerr" "$WORK/sl.verr" | grep -c '^플러그인 알림' || true)" "0"

# seat_set <src> <new> <asked> [--set …]… — the seat's link with `--set`: the
# render and verify-subset --auto get the same list, and no `--blank-rows`.
# Sets SS_RC (render), SS_OUT (the draft, written only on 0), SS_V (the
# verify-subset output) and keeps what ss_vs needs to verify the draft again.
seat_set() {
  local src="$1" new="$2" asked="$3" v kat dl conf; shift 3
  SS_PM="$BASE/docs/pipeline-run/$src.plan.md"
  v=$(rk verify --prev "$src" --base "$BASE")
  SS_PMS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
  SS_PGS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
  kat=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  dl=$("$BASH" "$KD" --carry "$SS_PM" --kickoff-at "$kat" --expect-sha256 "$SS_PMS" --auto 2>/dev/null | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
  SS_OUT="$BASE/docs/pipeline-run/$new.plan.md"; SS_V=""
  rk render-manifest --auto --prev "$src" --base "$BASE" --run-id "$new" --kickoff-at "$kat" --deadline "$dl" \
     --expect-sha256 "$SS_PMS" --expect-grant-sha256 "$SS_PGS" --asked "$asked" "$@" > "$WORK/ss.draft"; SS_RC=$?
  cp "$WORK/rk.err" "$WORK/ss.rerr"
  [ "$SS_RC" = 0 ] && [ -s "$WORK/ss.draft" ] || return 0
  cp "$WORK/ss.draft" "$SS_OUT"
  if grep -q '^- `사전 인가` | 인터뷰 기록=' "$SS_OUT"; then
    rk render-interview --prev "$src" --base "$BASE" --expect-sha256 "$SS_PMS" > "$BASE/docs/pipeline-run/$new.interview.md"
  fi
  conf=$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SS_OUT")
  grant_block "$new" "${P_GCUT:-머지}" '픽스처가 끝나면' "$conf" "$DOCSHA" > "$WORK/ss.block"
  SS_V=$(ss_vs "$SS_OUT" "$asked" "$@")
}
# ss_vs <draft> <asked> [--set …]… — verify-subset --auto of that draft against
# the last seat_set source.
ss_vs() {
  local d="$1" a="$2"; shift 2
  rk verify-subset "$d" "$SS_PM" --expect-sha256 "$SS_PMS" --expect-grant-sha256 "$SS_PGS" \
    --asked "$a" --grant "$WORK/ss.block" --auto "$@"
}

# The seat's own check: `--set 런:apply-check` whose row passed on the source's
# command, entry script and probe, with the same line under `5c 점검`.
ACKS=$(ack_line 'make probe')
RB_NEW='make probe RUN="$CC_APPLY_RUN_ID"'
check "12: 좌석의 점검 행은 원천 행과 기준 커밋만 다르다 (다음 단언이 공허하지 않다)" \
  "$(grep -c '^- `적용 점검`' "$BASE/docs/pipeline-run/RKACS.plan.md")/$(grep -cxF -- "$ACKS" "$BASE/docs/pipeline-run/RKACS.plan.md")" "1/0"
printf '5c 점검\t%s\n' "$ACKS" > "$WORK/asked-acs"
P_GCUT=배포 seat_set RKACS RKACS2 "$WORK/asked-acs" --set "런:apply-check=$ACKS"
check "12: 좌석의 --set 런:apply-check 는 렌더와 --blank-rows 없는 verify-subset --auto 를 통과한다" "$SS_RC/$(col "$SS_V" 판정)" "0/통과"
[ "$(col "$SS_V" 판정)" = "통과" ] || { tail -2 "$WORK/ss.rerr"; printf '%s\n' "$SS_V" | grep -F 실패; } >&2
check "12: 그 초안은 좌석의 점검 행을 하나 싣는다" "$(grep -c '^- `적용 점검`' "$SS_OUT")/$(grep -cxF -- "$ACKS" "$SS_OUT")" "1/1"
check "12: 그 초안의 사용자 확인 문면은 답 뒤에 --set 항목을 잇는다" \
  "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SS_OUT")" "좌석 재킥오프 RKACS / $ACKS / 런:apply-check=$ACKS"
mf_check "$SS_OUT"; rc=$?
check "12: 좌석의 점검 행을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
ACS_OUT="$WORK/acs-link.md"; cp "$SS_OUT" "$ACS_OUT"
ZERO64=$(printf '%064d' 0); ONE64=$(printf '%064d' 1)
CMD_SHA=$(printf '%s' '픽스처 배포' | shasum -a 256 | cut -d' ' -f1)
for acs in "프로브 sha256|프로브 sha256 이 점검해야 할 프로브와 다릅니다|$(ack_line 'make other')" \
           "진입 sha256|진입 sha256 이 원천의 진입도 5c 점검 승인으로 넘긴 진입도 아닙니다|${ACKS/진입 sha256=$ZERO64/진입 sha256=$ONE64}" \
           "명령 sha256|명령 sha256 이 원천의 적용 지점과 다릅니다|${ACKS/명령 sha256=$CMD_SHA/명령 sha256=$ONE64}" \
           "대상|대상이 점검할 대상 rk 이 아닙니다|${ACKS/대상=rk/대상=other}"; do
  acs_f=${acs%%|*}; acs_r=${acs#*|}; acs_m=${acs_r%%|*}; acs_v=${acs_r#*|}
  printf '5c 점검\t%s\n' "$acs_v" > "$WORK/asked-acsx"
  v=$(ss_vs "$ACS_OUT" "$WORK/asked-acsx" --set "런:apply-check=$acs_v")
  check "12: 원천 행과 $acs_f 가 다른 좌석의 점검 행은 verify-subset --auto 가 거절한다" "$(col "$v" 판정)" "실패"
  has "12: 그 거절은 $acs_f 를 짚는다" "$v" "좌석의 --set 런:apply-check 의 $acs_m"
done
ACKF=${ACKS/결과=통과/결과=실패}
printf '5c 점검\t%s\n' "$ACKF" > "$WORK/asked-acsf"
v=$(ss_vs "$ACS_OUT" "$WORK/asked-acsf" --set "런:apply-check=$ACKF")
has "12: 결과가 통과가 아닌 좌석의 점검 행은 verify-subset --auto 가 거절한다" "$(col "$v" 판정)/$v" "실패/"
has "12: 그 거절은 결과를 짚는다" "$v" "좌석의 --set 런:apply-check 의 결과가 통과가 아닙니다"
v=$(ss_vs "$ACS_OUT" "$WORK/asked-acsx" --set "런:apply-check=$ACKS")
has "12: 5c 점검 답과 다른 좌석의 --set 런:apply-check 는 거절된다" "$v" "런:apply-check 의 확정값이 5c 점검 답과 다릅니다"
v=$(ss_vs "$ACS_OUT" "$WORK/asked-acs" --set "런:apply-check=$ACKS" --set '런:cost-ceiling=12'); rc=$?
check "12: --auto 의 세 키 밖 --set 은 verify-subset 의 용법 오류다" "$rc/$v" "2/"
has "12: 그 오류는 받는 세 키를 든다" "$(cat "$WORK/rk.err")" "--auto 의 --set 은 런:apply-check·런:apply-probe-codes·런:apply-probe 만 받습니다"
P_GCUT=배포 seat_set RKACS RKACS3 "$WORK/asked-acs" --set "런:apply-check=$ACKS" --set '런:cost-ceiling=12'
check "12: --auto 의 세 키 밖 --set 은 render-manifest 의 용법 오류이고 초안이 없다" \
  "$SS_RC/$( [ -s "$WORK/ss.draft" ] && echo 있음 || echo 없음)" "2/없음"
# The texts render-manifest fixes, the plan's shape and the manifest check are
# held again on the seat's draft.
sed 's/^\*\*승인 문면\*\*: .*/**승인 문면**: 다른 승인/' "$ACS_OUT" > "$WORK/acs-appr.md"
v=$(ss_vs "$WORK/acs-appr.md" "$WORK/asked-acs" --set "런:apply-check=$ACKS")
has "12: 승인 문면이 좌석 재킥오프 가 아닌 좌석 초안은 좌석고정 검사가 거절한다" "$(col "$v" 판정 3)/$v" "좌석고정"
has "12: 그 거절은 승인 문면을 짚는다" "$v" "승인 문면이 좌석 재킥오프 가 아닙니다"
v=$(ss_vs "$ACS_OUT" "$WORK/asked-acs" --set "런:apply-check=$ACKS" --set "런:apply-check=$ACKS")
has "12: 다시 만든 확인 문면과 다른 좌석 초안은 거절된다" "$v" "사용자 확인 문면이 좌석의 고정 문면과 다릅니다"
sed 's/"depends_on": \[\]/"depends_on": ["ZZ9"]/' "$ACS_OUT" > "$WORK/acs-shape.md"
check "12: 모양을 깬 초안은 원본과 다르다 (다음 단언이 공허하지 않다)" "$(cmp -s "$ACS_OUT" "$WORK/acs-shape.md" && echo 같음 || echo 다름)" "다름"
v=$(ss_vs "$WORK/acs-shape.md" "$WORK/asked-acs" --set "런:apply-check=$ACKS")
has "12: 의존이 끊긴 계획의 좌석 초안은 모양 검사로 거절된다" "$v" "초안의 실행 계획이 모양 검사를 통과하지 않습니다"
sed "s/^\*\*구속 다이제스트\*\*: .*/**구속 다이제스트**: $ZERO64/" "$ACS_OUT" > "$WORK/acs-mf.md"
check "12: 다이제스트를 깬 초안은 원본과 다르다 (다음 단언이 공허하지 않다)" "$(cmp -s "$ACS_OUT" "$WORK/acs-mf.md" && echo 같음 || echo 다름)" "다름"
v=$(ss_vs "$WORK/acs-mf.md" "$WORK/asked-acs" --set "런:apply-check=$ACKS")
has "12: 구속 다이제스트가 맞지 않는 좌석 초안은 매니페스트 검사로 거절된다" "$(col "$v" 판정 3)/$v" "좌석고정"
has "12: 그 거절은 드라이버의 매니페스트 검사를 짚는다" "$v" "초안이 드라이버의 매니페스트 검사를 통과하지 않습니다"

# The mapping a pipeline source with no mapping row needs again: the seat asks
# 5c and carries its answer as `--set 런:apply-probe-codes`.
P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 mk_seat RKARS 마감
printf '5c\t0/21\n5c 점검\t%s\n' "$ACKS" > "$WORK/asked-ars"
P_GCUT=배포 seat_set RKARS RKARS1 "$WORK/asked-ars" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$ACKS"
check "12: 좌석이 5c 로 답한 대응은 렌더와 verify-subset --auto 를 통과한다" "$SS_RC/$(col "$SS_V" 판정)" "0/통과"
[ "$(col "$SS_V" 판정)" = "통과" ] || { tail -2 "$WORK/ss.rerr"; printf '%s\n' "$SS_V" | grep -F 실패; } >&2
check "12: 그 초안은 대응 행을 지금 프로브 바이트에 묶어 하나 싣는다" "$(grep -cxF -- "$AC_ROW" "$SS_OUT")" "1"
ARS_OUT="$WORK/ars-link.md"; cp "$SS_OUT" "$ARS_OUT"
printf '5c 점검\t%s\n' "$ACKS" > "$WORK/asked-ars-no5c"
v=$(ss_vs "$ARS_OUT" "$WORK/asked-ars-no5c" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$ACKS")
has "12: 이번에 물은 5c 답 없는 좌석의 --set 런:apply-probe-codes 는 거절된다" "$v" "좌석의 --set 런:apply-probe-codes 는 이번에 물은 5c 답이 있어야 합니다"
printf '5c\t0/22\n5c 점검\t%s\n' "$ACKS" > "$WORK/asked-ars-x"
v=$(ss_vs "$ARS_OUT" "$WORK/asked-ars-x" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$ACKS")
has "12: 5c 답과 다른 좌석의 --set 런:apply-probe-codes 는 거절된다" "$v" "런:apply-probe-codes 의 확정값이 5c 답과 다릅니다"
# The person's 「후속 런을 열지 않음」 under 5c gives no mapping: a link that
# still carries one is refused.
printf '5c\t후속 런을 열지 않음\n5c 점검\t%s\n' "$ACKS" > "$WORK/asked-ars-no"
v=$(ss_vs "$ARS_OUT" "$WORK/asked-ars-no" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$ACKS")
has "12: 5c 에 후속 런을 열지 않음 을 답한 좌석 링크는 대응을 싣지 못해 거절된다" "$(col "$v" 판정)/$v" "실패/"
has "12: 그 거절은 5c 답과 다른 대응을 짚는다" "$v" "런:apply-probe-codes 의 확정값이 5c 답과 다릅니다"
# The probe bound to a run: the seat's `--set 런:apply-probe` stands on its own
# `5c 프로브` answer, and its check row still has to match the source probe.
printf '5c\t0/21\n5c 점검\t%s\n' "$(ack_line "$RB_NEW")" > "$WORK/asked-rbs-np"
P_GCUT=배포 seat_set RKRBS RKRBS2 "$WORK/asked-rbs-np" --set "런:apply-probe=$RB_NEW" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$(ack_line "$RB_NEW")"
has "12: 이번에 물은 5c 프로브 답 없는 좌석의 --set 런:apply-probe 는 거절된다" "$SS_RC/$SS_V" "좌석의 --set 런:apply-probe 는 이번에 물은 5c 프로브 답이 있어야 합니다"
printf '5c 프로브\t%s\n5c\t0/21\n5c 점검\t%s\n' "$RB_NEW" "$(ack_line "$RB_NEW")" > "$WORK/asked-rbs"
P_GCUT=배포 seat_set RKRBS RKRBS3 "$WORK/asked-rbs" --set "런:apply-probe=$RB_NEW" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$(ack_line "$RB_NEW")"
check "12: 5c 프로브 답을 실은 좌석 링크는 렌더가 0 이다" "$SS_RC" "0"
case "$SS_V" in *"이번에 물은 5c 프로브 답이 있어야"*) bad "12: 5c 프로브 답이 있으면 그 거절은 없다" "$SS_V" ;; *) ok "12: 5c 프로브 답이 있으면 그 거절은 없다" ;; esac
check "12: 새 프로브로 돈 점검 행은 그 프로브의 해시를 싣고 verify-subset --auto 를 통과한다" "$(col "$SS_V" 판정)" "통과"
[ "$(col "$SS_V" 판정)" = "통과" ] || { tail -2 "$WORK/ss.rerr"; printf '%s\n' "$SS_V" | grep -F 실패; } >&2
RBS_OUT="$WORK/rbs-link.md"; [ -s "$SS_OUT" ] && cp "$SS_OUT" "$RBS_OUT"
printf '5c 프로브\t%s\n5c\t0/21\n5c 점검\t%s\n' "$RB_NEW" "$(ack_line "$RB_OLD")" > "$WORK/asked-rbs-old"
v=$(ss_vs "$RBS_OUT" "$WORK/asked-rbs-old" --set "런:apply-probe=$RB_NEW" --set '런:apply-probe-codes=0/21' --set "런:apply-check=$(ack_line "$RB_OLD")")
has "12: 묶인 원천 프로브의 해시를 실은 점검 행은 새 프로브와 달라 거절된다" "$(col "$v" 판정)/$v" "실패/"
has "12: 그 거절은 점검해야 할 프로브를 짚는다" "$v" "좌석의 --set 런:apply-check 의 프로브 sha256 이 점검해야 할 프로브와 다릅니다"

# An entry script the source row did not measure: the seat passes the check
# run again only under the person's `5c 점검 승인` with the entry they saw.
ACKA=${ACKS/진입 sha256=$ZERO64/진입 sha256=$ONE64}
printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검 승인 진입\t%s\n5c 점검\t%s\n' "$ONE64" "$ACKA" > "$WORK/asked-acap"
P_GCUT=배포 seat_set RKACS RKACS4 "$WORK/asked-acap" --set "런:apply-check=$ACKA"
check "12: 5c 점검 승인 으로 넘긴 진입을 실은 점검 행은 렌더와 verify-subset --auto 를 통과한다" "$SS_RC/$(col "$SS_V" 판정)" "0/통과"
[ "$(col "$SS_V" 판정)" = "통과" ] || { tail -2 "$WORK/ss.rerr"; printf '%s\n' "$SS_V" | grep -F 실패; } >&2
ACAP_OUT="$WORK/acap-link.md"; [ -s "$SS_OUT" ] && cp "$SS_OUT" "$ACAP_OUT"
TWO64=$(printf '%064d' 2)
for acap in "승인 진입 없음|$(printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검\t%s' "$ACKA")" \
            "승인 진입 잴수없음|$(printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검 승인 진입\t잴수없음\n5c 점검\t%s' "$ACKA")" \
            "승인 진입이 행과 다름|$(printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검 승인 진입\t%s\n5c 점검\t%s' "$TWO64" "$ACKA")"; do
  printf '%s\n' "${acap#*|}" > "$WORK/asked-acapx"
  v=$(ss_vs "$ACAP_OUT" "$WORK/asked-acapx" --set "런:apply-check=$ACKA")
  has "12: ${acap%%|*} 인 좌석의 점검 행은 진입을 짚어 거절된다" "$(col "$v" 판정)/$v" "실패/"
  has "12: 그 거절의 사유 (${acap%%|*})" "$v" "좌석의 --set 런:apply-check 의 진입 sha256 이 원천의 진입도 5c 점검 승인으로 넘긴 진입도 아닙니다"
done
printf '5c 점검 승인\t후속 런을 열지 않음\n5c 점검 승인 진입\t%s\n5c 점검\t%s\n' "$ONE64" "$ACKA" > "$WORK/asked-acapn"
v=$(ss_vs "$ACAP_OUT" "$WORK/asked-acapn" --set "런:apply-check=$ACKA")
has "12: 5c 점검 승인 에 후속 런을 열지 않음 을 답한 좌석 링크는 거절된다" "$(col "$v" 판정)/$v" "실패/"
has "12: 그 거절은 승인 답이 넘기기가 아님을 짚는다" "$v" "5c 점검 승인 의 답이 「점검 다시 돌려 넘기기」 가 아닙니다"
P_GCUT=배포 seat_set RKACS RKACS5 "$WORK/asked-acapn" --set "런:apply-check=$ACKA"
check "12: 같은 답에서 렌더는 초안을 그려도 verify-subset --auto 가 실패한다" "$(col "$SS_V" 판정)" "실패"

# A source with no `적용 점검` row: the seat's row is held to the source's own
# apply point and probe, and its entry stands only on the approval.
P_NOACK=1 P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$SEAT_ROW
$AC_ROW" mk_seat RKACN 마감
check "12: 점검 행 없는 원천이다 (다음 단언이 공허하지 않다)" "$(grep -c '^- `적용 점검`' "$BASE/docs/pipeline-run/RKACN.plan.md")" "0"
printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검 승인 진입\t%s\n5c 점검\t%s\n' "$ZERO64" "$ACKS" > "$WORK/asked-acn"
P_GCUT=배포 seat_set RKACN RKACN1 "$WORK/asked-acn" --set "런:apply-check=$ACKS"
check "12: 점검 행 없는 원천에서 적용 지점·프로브와 같은 점검 행은 승인으로 통과한다" "$SS_RC/$(col "$SS_V" 판정)" "0/통과"
[ "$(col "$SS_V" 판정)" = "통과" ] || { tail -2 "$WORK/ss.rerr"; printf '%s\n' "$SS_V" | grep -F 실패; } >&2
ACN_OUT="$WORK/acn-link.md"; [ -s "$SS_OUT" ] && cp "$SS_OUT" "$ACN_OUT"
ACKN=${ACKS/명령 sha256=$CMD_SHA/명령 sha256=$ONE64}
printf '5c 점검 승인\t점검 다시 돌려 넘기기\n5c 점검 승인 진입\t%s\n5c 점검\t%s\n' "$ZERO64" "$ACKN" > "$WORK/asked-acnx"
v=$(ss_vs "$ACN_OUT" "$WORK/asked-acnx" --set "런:apply-check=$ACKN")
has "12: 점검 행 없는 원천에서 적용 지점과 다른 명령의 점검 행은 거절된다" "$v" "좌석의 --set 런:apply-check 의 명령 sha256 이 원천의 적용 지점과 다릅니다"
printf '5c 점검\t%s\n' "$ACKS" > "$WORK/asked-acn0"
v=$(ss_vs "$ACN_OUT" "$WORK/asked-acn0" --set "런:apply-check=$ACKS")
has "12: 점검 행 없는 원천에서 승인 없는 점검 행은 진입을 짚어 거절된다" "$v" "좌석의 --set 런:apply-check 의 진입 sha256 이 원천의 진입도 5c 점검 승인으로 넘긴 진입도 아닙니다"

# The check draft: the seat's render before it has a check row draws the draft
# and names the target to run the check on — the source row's, not the home.
: > "$WORK/asked-cd"
SL_ASKED="$WORK/asked-cd"; seat_link RKACS RKACD --check-draft
check "12: --check-draft 는 점검 행 없이 0 이고 초안을 그린다" \
  "$SL_RC/$(grep -c '^- `적용 점검`' "$WORK/sl.draft")/$(grep -c '^## 대상' "$WORK/sl.draft")" "0/0/1"
check "12: 그 렌더는 표준 오류에 점검 대상 줄을 하나 낸다" "$(grep "^점검 대상${TAB}" "$WORK/sl.rerr")" "점검 대상${TAB}rk${TAB}$WT"
P_PROBE='`make probe`' P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$SEAT_ROW
$AC_ROW" mk_seat RKACT 마감
sed 's/| 대상=rk | 기준 커밋=/| 대상=rk2 | 기준 커밋=/' "$BASE/docs/pipeline-run/RKACT.plan.md" > "$WORK/rkact.md"
cp "$WORK/rkact.md" "$BASE/docs/pipeline-run/RKACT.plan.md"; reseal "$BASE/docs/pipeline-run/RKACT.plan.md"
SL_ASKED="$WORK/asked-cd"; seat_link RKACT RKACT1 --check-draft
check "12: 원천 점검 행의 대상이 홈과 다르면 --check-draft 는 그 대상을 골라 초안에 없음을 거부한다" \
  "$SL_RC/$(grep -c "^점검 대상${TAB}" "$WORK/sl.rerr")" "3/0"
has "12: 그 거부는 원천 행의 대상을 든다" "$(cat "$WORK/sl.rerr")" "점검할 대상 rk2 이 초안의 ## 대상 에 없습니다"
SL_ASKED="$WORK/asked-cd"; seat_link RKACS RKACD2
check "12: --check-draft 없이는 같은 렌더가 점검 행을 요구해 1 이다" "$SL_RC" "1"
SL_ASKED="$WORK/asked-cd"; seat_link RKACS RKACD3 --check-draft --set "런:apply-check=$ACKS"
check "12: --check-draft 와 --set 런:apply-check 를 함께 주면 용법 오류다" "$SL_RC" "2"
has "12: 그 오류는 함께 쓰지 않는다고 짚는다" "$(cat "$WORK/sl.rerr")" "--check-draft 는 --set 런:apply-check 와 함께 쓰지 않습니다"
SL_AUTO='' SL_ASKED="$WORK/asked-cd" seat_link RKACS RKACD4 --check-draft
check "12: --auto 없는 --check-draft 는 용법 오류다" "$SL_RC" "2"
has "12: 그 오류는 render-manifest --auto 에만 쓴다고 짚는다" "$(cat "$WORK/sl.rerr")" "--check-draft 는 render-manifest --auto 에만 씁니다"
SL_ASKED=""
printf '%s\n' "- \`플러그인 허용\` | 플러그인=$PA_O | 사유=킥오프 기본값" > "$WORK/rows-seat"
seat_link RKPA RKPAR --rows "$WORK/rows-seat"
check "12: --auto 의 --rows 에 플러그인 행이 있으면 render-manifest 가 1 이고 초안이 없다" \
  "$SL_RC/$( [ -s "$WORK/sl.draft" ] && echo 있음 || echo 없음)" "1/없음"
has "12: 그 거절은 좌석이 기본값을 확정하지 않는다고 짚는다" "$(cat "$WORK/sl.rerr")" "좌석은 기본값을 확정하지 않습니다"

# The seat neither asks 5u nor changes the `라벨 인정` rows: it carries the
# source's rows byte for byte, and verify-subset --auto refuses a 5u key of its
# own and any draft whose label rows differ from the source's — added under its
# own 5u answer, or dropped.
LA_SROW='- `라벨 인정` | 대상=rk | 체크=api-surface-guard | 라벨=surface-change | 사유=픽스처'
LA_SROW2='- `라벨 인정` | 대상=rk | 체크=other-guard | 라벨=surface-change | 사유=좌석이 더한 행'
P_EXTRA="$SEAT_ROW
$LA_SROW" mk_seat RKLS 마감
check "12: 원천 매니페스트에 라벨 인정 행이 있다 (다음 단언이 공허하지 않다)" \
  "$(grep -cxF -- "$LA_SROW" "$BASE/docs/pipeline-run/RKLS.plan.md")" "1"
SL_ASKED=""; seat_link RKLS RKLS1
check "12: 라벨 인정 행을 가진 원천에서 render-manifest --auto 는 0, 그 행이 바이트 그대로 하나, verify-subset --auto 가 통과한다" \
  "$SL_RC/$(grep -c '^- `라벨 인정`' "$SL_OUT")/$(grep -cxF -- "$LA_SROW" "$SL_OUT")/$SL_VS" "0/1/1/통과"
vsa12() {  # vsa12 <라벨> <초안> <asked> — verify-subset --auto 가 실패하고 실패한 검사에 행 이 든다
  local o
  o=$(rk verify-subset "$2" "$BASE/docs/pipeline-run/RKLS.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" \
        --asked "$3" --grant "$WORK/sl.block" --auto)
  check "12: $1" "$(col "$o" 판정)" "실패"
  has "12: $1 — 실패한 검사는 행 이다" "$(col "$o" 판정 3)" "행"
}
printf '5u rk api-surface-guard\t인정함\n7.7 절단점 rk\t머지\n' > "$WORK/asked-la-seat"
vsa12 "좌석의 --asked 에 5u 키가 있으면 원천 그대로의 초안도 실패한다" "$SL_OUT" "$WORK/asked-la-seat"
{ cat "$SL_OUT"; printf '%s\n' "$LA_SROW2"; } > "$WORK/v-la-seat-add.md"
printf '5u rk other-guard\t인정함\n7.7 절단점 rk\t머지\n' > "$WORK/asked-la-seat2"
vsa12 "좌석 초안이 자기 5u 답으로 원천에 없는 라벨 인정 행을 더하면 실패한다" "$WORK/v-la-seat-add.md" "$WORK/asked-la-seat2"
grep -vxF -- "$LA_SROW" "$SL_OUT" > "$WORK/v-la-seat-drop.md"
: > "$WORK/asked-la-none"
vsa12 "좌석 초안이 원천의 라벨 인정 행을 빼면 실패한다" "$WORK/v-la-seat-drop.md" "$WORK/asked-la-none"

# The transition table: the key's state at the render, then at verify-subset,
# made by changing the fixture account between the two calls. 켬 installs the
# key, 미설치 leaves only another key, 불가 makes the installed record unreadable.
pa_to() { case "$1" in 켬) pa_acct "$PA_N" ;; 미설치) pa_acct ;; 불가) pa_broken ;; esac; }
pa_mid() { pa_to "$PA_V"; }
pn() { grep '^플러그인 알림' "$1" | paste -sd'~' -; }
PN_UNSURE=$(printf '플러그인 알림\t판정 불가 이월\t%s\t%s' "$PA_N" "$PA_IP")
PN_LEFT=$(printf '플러그인 알림\t초안에 남은 미설치 행\t%s' "$PA_N")
PN_ON=$(printf '플러그인 알림\t초안에서 빠진 켬 행\t%s' "$PA_N")
PN_OUT=$(printf '플러그인 알림\t초안에서 빠진 판정 불가 행\t%s\t%s' "$PA_N" "$PA_IP")
P_EXTRA="$SEAT_ROW
$PA_ROW" mk_seat RKPT 마감
n=0
for tr in 켬:켬 켬:불가 불가:켬 불가:불가 켬:미설치 불가:미설치 미설치:켬 미설치:불가 미설치:미설치; do
  n=$((n + 1)); r=${tr%%:*}; PA_V=${tr#*:}
  case "$r" in 미설치) want_d=0 ;; *) want_d=1 ;; esac
  case "$r" in 불가) want_r=$PN_UNSURE ;; *) want_r='' ;; esac
  case "$r:$PA_V" in
    켬:미설치|불가:미설치) want_v=$PN_LEFT ;;
    미설치:켬) want_v=$PN_ON ;;
    미설치:불가) want_v=$PN_OUT ;;
    *) want_v='' ;;
  esac
  pa_to "$r"; SL_MID=pa_mid seat_link RKPT "RKPT$n"
  check "12: 전이 ${r}→${PA_V} — 렌더 0 · 초안의 행 수 · verify-subset --auto 통과" \
    "$SL_RC/$(grep -cxF -- "$PA_ROW" "$SL_OUT" || true)/$SL_VS" "0/$want_d/통과"
  check "12: 전이 ${r}→${PA_V} — 렌더 표준 오류의 플러그인 알림" "$(pn "$WORK/sl.rerr")" "$want_r"
  check "12: 전이 ${r}→${PA_V} — verify-subset 표준 오류의 플러그인 알림" "$(pn "$WORK/sl.verr")" "$want_v"
  [ "$r:$PA_V" = 켬:켬 ] && cp "$SL_OUT" "$WORK/pt-on.md"
done
PA_SEED=$(grep -E '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$' "$ORCH/plugin-allow.seed" | sed -n 1p)
PA_ROW_S="- \`플러그인 허용\` | 플러그인=$PA_SEED | 사유=시드"
P_EXTRA="$SEAT_ROW
$PA_ROW_S" mk_seat RKPS 마감
n=0
for st in 켬 불가; do
  n=$((n + 1)); pa_to "$st"; seat_link RKPS "RKPS$n"
  check "12: 시드 키의 앞선 행은 버린다 (계정 $st) — 렌더 0 · 행 0 · verify-subset --auto 통과 · 알림 없음" \
    "$SL_RC/$(grep -c '^- `플러그인 허용`' "$SL_OUT" || true)/$SL_VS/$(pn "$WORK/sl.rerr")$(pn "$WORK/sl.verr")" "0/0/통과/"
done

# Differences no transition explains fail; a row taken out by hand passes with
# its notice, which the check cannot tell from a state change.
VS_PREV="$BASE/docs/pipeline-run/RKPT.plan.md"; VS_PMSHA=$(sha "$VS_PREV"); VS_PGSHA=$(sha "$BASE/docs/pipeline-grant/RKPT.md")
: > "$WORK/asked-pt"
pa_acct "$PA_N" "$PA_O"
vs "켬→켬 초안은 다시 검사해도 --auto 에서 통과한다" 통과 "$WORK/pt-on.md" "$WORK/asked-pt" "" --auto
sed '/^- `플러그인 허용`/s/| 사유=픽스처$/| 사유=바뀜/' "$WORK/pt-on.md" > "$WORK/pt-ch.md"
vs "앞선 행과 바이트가 다른 플러그인 행은 --auto 에서 실패한다" 실패 "$WORK/pt-ch.md" "$WORK/asked-pt" 플러그인 --auto
awk -v r="- \`플러그인 허용\` | 플러그인=$PA_O | 사유=킥오프 기본값" '{ print } $0 ~ /^- `플러그인 허용`/ { print r }' "$WORK/pt-on.md" > "$WORK/pt-add.md"
vs "앞선 런에 없던 플러그인 행은 --auto 에서 실패한다" 실패 "$WORK/pt-add.md" "$WORK/asked-pt" 플러그인 --auto
awk -v r="$PA_ROW_S" '{ print } $0 ~ /^- `플러그인 허용`/ { print r }' "$WORK/pt-on.md" > "$WORK/pt-seed.md"
vs "키가 시드인 플러그인 행은 --auto 에서 실패한다" 실패 "$WORK/pt-seed.md" "$WORK/asked-pt" 플러그인 --auto
grep -vxF -- "$PA_ROW" "$WORK/pt-on.md" > "$WORK/pt-drop.md"; reseal "$WORK/pt-drop.md"
vs "상태를 바꾸지 않고 켬 행을 뺀 초안은 --auto 에서 통과한다" 통과 "$WORK/pt-drop.md" "$WORK/asked-pt" "" --auto
check "12: 그 통과는 초안에서 빠진 켬 행 알림 한 줄을 낸다" "$(pn "$WORK/rk.err")" "$PN_ON"
pa_broken
vs "상태를 바꾸지 않고 판정 불가 행을 뺀 초안은 --auto 에서 통과한다" 통과 "$WORK/pt-drop.md" "$WORK/asked-pt" "" --auto
check "12: 그 통과는 초안에서 빠진 판정 불가 행 알림 한 줄을 읽지 못한 경로와 함께 낸다" "$(pn "$WORK/rk.err")" "$PN_OUT"
rm -rf "$CLAUDE_CONFIG_DIR"; mkdir -p "$CLAUDE_CONFIG_DIR"

# The seat's wording that no helper prints: the stub's reason line and the
# notice for a failure on the immediate path.
SEATDOC="$repo_root/plugins/cc-cmds/skills/autopilot/references/act2-seat.md"
has "12: 좌석 문서 — 리포트 스텁에 좌석의 근거 한 줄이 들어간다" "$(cat "$SEATDOC")" "「좌석 재킥오프 근거: <근거>」"
has "12: 좌석 문서 — 즉시 경로 실패 고지는 새 런 id 와 매니페스트 경로를 적는다" "$(cat "$SEATDOC")" "The notice names the new run id and its manifest path"
has "12: 좌석 문서 — 첫 snapshot 전이면 즉시 경로를 다시 수행한다" "$(cat "$SEATDOC")" "before the first \`snapshot\`, perform Step 7's immediate path again for the new run"
has "12: 좌석 문서 — 그 뒤면 빈 인자 진행 중 뒤 재개한다" "$(cat "$SEATDOC")" "shows the run as \`진행 중\` and it continues by 「Resuming after a break」"
has "12: 좌석 문서 — 원천을 다시 재킥오프하지 말라고 적는다" "$(cat "$SEATDOC")" "It also says not to re-kick the source"
has "12: 좌석 문서 — L13 의 다른 베이스 한계를 적는다" "$(cat "$SEATDOC")" "**L13 sees only this base.**"

# ---------------------------------------------------------------------------
# 14. 계보 — 인터뷰 행도 기록 파일도 없는 원천은 조상의 기록을 이어받는다
# ---------------------------------------------------------------------------
# A run opened by an older re-kickoff that dropped the interview row is the
# source here. The record is found by walking the `이어받은 런` rows back to the
# nearest ancestor holding a row, every link matched by hash; any link that
# does not hold stops the re-kickoff with one line naming that link.
LIN_E="$WORK/asked-lin"; : > "$LIN_E"
# lin_prov <parent> — the four-field provenance row naming <parent> by the
# hashes of its manifest and authorization record as they are now.
lin_prov() {
  printf -- '- `사전 인가` | 이어받은 런=%s | 매니페스트 sha256=%s | 인가 기록 sha256=%s' \
    "$1" "$(sha "$BASE/docs/pipeline-run/$1.plan.md")" "$(sha "$BASE/docs/pipeline-grant/$1.md")"
}
# lin_anc <id> — an ancestor with its interview row and record (P_* knobs pass through).
lin_anc() { P_DOC="${P_DOC:-$DOC_OPEN}" mk_prev "$1"; fx_done; }
# mk_lin <id> <parent|-> — a run with neither an interview row nor a record,
# carried from <parent> (`-`: no provenance row). Knobs: LIN_PROV replaces the
# provenance row, LIN_PRE goes before it, LIN_KEEPIV keeps the record file,
# LIN_PLAN the plan (default PLAN4 on the open document, so the design stays),
# LIN_VIS the frozen document with D1 and A1 done, so they are out (plan
# default PLANVIS, whose visual step stays), LIN_SEAT ends it as a seat source
# (`마감`).
mk_lin() {
  local extra="" doc="$DOC_OPEN" plan="${LIN_PLAN:-$PLAN4}"
  if [ -n "${LIN_PROV+x}" ]; then extra=$LIN_PROV
  elif [ "$2" != "-" ]; then extra=$(lin_prov "$2"); fi
  if [ -n "${LIN_PRE:-}" ]; then extra="$LIN_PRE${extra:+
$extra}"; fi
  if [ -n "${LIN_VIS:-}" ]; then doc=$DOC; plan=${LIN_PLAN:-$PLANVIS}; fi
  P_NOIV=1 P_DOC="$doc" P_PLAN="$plan" P_EXTRA="$extra" mk_prev "$1"
  [ -n "${LIN_KEEPIV:-}" ] || rm -f "$BASE/docs/pipeline-run/$1.interview.md"
  if [ -n "${LIN_VIS:-}" ]; then
    fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
    fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
    fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
  fi
  if [ -n "${LIN_SEAT:-}" ]; then seat_end 마감; else fx_done; fi
}
# lin_v <src> — verify; LV (output), LV_RC.
lin_v() { LV=$(rk verify --prev "$1" --base "$BASE"); LV_RC=$?; }
lv_iv()   { printf '%s\n' "$LV" | awk -F'\t' '$1 == "검사" && $2 == "인터뷰" { print $3 "/" $4; exit }'; }
lv_line() { printf '%s\n' "$LV" | awk -F'\t' '$1 == "계보" { print $2 " " $3 " " $4 }'; }
lv_hash() { printf '%s\n' "$LV" | awk -F'\t' '$1 == "해시" && $2 == "인터뷰" { print $3 }'; }
# lin_render <src> <new> — render-manifest on the person's path; LR_RC, LR_OUT.
lin_render() {
  LR_OUT="$WORK/lin-$2.md"
  rk render-manifest --prev "$1" --base "$BASE" --run-id "$2" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$1.plan.md")" \
     --expect-grant-sha256 "$(sha "$BASE/docs/pipeline-grant/$1.md")" > "$LR_OUT"; LR_RC=$?
}
# lin_iv <src> — render-interview into lin.iv; LI_RC.
lin_iv() {
  rk render-interview --prev "$1" --base "$BASE" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$1.plan.md")" \
    > "$WORK/lin.iv"; LI_RC=$?
}
# lin_vs <draft> <src> — verify-subset on the person's path; LS (판정[/실패 검사]),
# LS_IV (the interview check's reason).
lin_vs() {
  local o
  o=$(rk verify-subset "$1" "$BASE/docs/pipeline-run/$2.plan.md" \
        --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$2.plan.md")" \
        --expect-grant-sha256 "$(sha "$BASE/docs/pipeline-grant/$2.md")" --asked "$LIN_E")
  LS=$(col "$o" 판정)
  [ "$LS" = "통과" ] || LS="$LS/$(col "$o" 판정 3)"
  LS_IV=$(printf '%s\n' "$o" | awk -F'\t' '$1 == "검사" && $2 == "인터뷰" { print $4; exit }')
}
lin_ivrows() { grep -c '^- `사전 인가` | 인터뷰 기록=' "$1" || true; }
# lin_carried <label> <src> <ancestor> <depth> <new> — the whole person's path
# of a lineage that holds: verify, the draft's one row, the record's bytes and
# verify-subset.
lin_carried() {
  local ivh
  ivh=$(sha "$BASE/docs/pipeline-run/$3.interview.md")
  lin_v "$2"
  check "14: $1 — verify 가 통과하고 인터뷰 검사도 통과다" "$LV_RC/$(col "$LV" 판정)/$(lv_iv)" "0/통과/통과/-"
  check "14: $1 — 해시 인터뷰는 조상 기록의 sha256 이다" "$(lv_hash)" "$ivh"
  check "14: $1 — 계보 인터뷰 줄이 조상과 대수를 싣는다" "$(lv_line)" "인터뷰 $3 $4"
  lin_render "$2" "$5"
  check "14: $1 — render-manifest 는 0 이다" "$LR_RC" "0"
  [ "$LR_RC" = 0 ] || tail -1 "$WORK/rk.err" >&2
  check "14: $1 — 초안의 인터뷰 행은 정확히 하나이고 새 런 경로에 조상 해시다" \
    "$(lin_ivrows "$LR_OUT")/$(grep -c "^- \`사전 인가\` | 인터뷰 기록=docs/pipeline-run/$5.interview.md | sha256=$ivh$" "$LR_OUT")" "1/1"
  check "14: $1 — 인터뷰 행은 출처 행보다 앞이다" \
    "$(awk '/^- `사전 인가` \| 인터뷰 기록=/ { i = NR } /^- `사전 인가` \| 이어받은 런=/ { p = NR } END { print (i && p && i < p) ? "앞" : "아님" }' "$LR_OUT")" "앞"
  lin_iv "$2"
  check "14: $1 — render-interview 의 출력은 조상 기록과 바이트가 같다" \
    "$LI_RC/$(cmp -s "$WORK/lin.iv" "$BASE/docs/pipeline-run/$3.interview.md" && echo 같음)" "0/같음"
  lin_vs "$LR_OUT" "$2"
  check "14: $1 — verify-subset 이 통과한다" "$LS" "통과"
  [ "$LS" = "통과" ] || printf '%s\n' "$LS_IV" >&2
}
# lin_broken <label> <src> <reason> — the walk stops at that link: verify fails
# on the interview check alone with the reason verbatim, and render-interview and
# render-manifest end 1 with nothing on stdout and the reason on stderr.
lin_broken() {
  lin_v "$2"
  check "14: $1 — verify 는 인터뷰 검사에서 그 사유로 실패한다" \
    "$LV_RC/$(col "$LV" 판정 3)/$(lv_iv)" "1/인터뷰/실패/$3"
  check "14: $1 — 계보 인터뷰 줄은 없다" "$(lv_line)" ""
  lin_iv "$2"
  check "14: $1 — render-interview 는 1 이고 출력이 없다" "$LI_RC/$(wc -c < "$WORK/lin.iv" | tr -d ' ')" "1/0"
  has "14: $1 — render-interview 의 사유" "$(cat "$WORK/rk.err")" "$3"
  lin_render "$2" "${2}N"
  check "14: $1 — render-manifest 는 1 이고 출력이 없다" "$LR_RC/$(wc -c < "$LR_OUT" | tr -d ' ')" "1/0"
  has "14: $1 — render-manifest 의 사유" "$(cat "$WORK/rk.err")" "$3"
}

# 1 — the shape before the fix: one link back to an ancestor holding the row.
lin_anc RKL0
mk_lin RKL1 RKL0
lin_carried "한 대" RKL1 RKL0 1 RKLN1
mf_check "$LR_OUT"; rc=$?
check "14: 한 대 — 조상 행을 넣은 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
LIN_R1_RC=$rc

# 4 — a link that changes after the draft was drawn is caught by verify-subset.
LIN_DRAFT="$LR_OUT"
for f in "pipeline-run/RKL0.plan.md|조상 매니페스트 sha256 이 이어받은 런 행과 다릅니다" \
         "pipeline-grant/RKL0.md|조상 인가 기록 sha256 이 이어받은 런 행과 다릅니다" \
         "pipeline-run/RKL0.interview.md|조상 인터뷰 기록 sha256 이 조상 행과 다릅니다"; do
  p="$BASE/docs/${f%%|*}"
  cp "$p" "$WORK/lin.bak"; printf 'x' >> "$p"
  lin_vs "$LIN_DRAFT" RKL1
  check "14: 동결 직전 변경 (${f%%|*}) — verify-subset 의 인터뷰 검사가 실패한다" "$LS/$LS_IV" "실패/인터뷰/계보 고리 RKL1 → RKL0: ${f#*|}"
  cp "$WORK/lin.bak" "$p"
done
lin_vs "$LIN_DRAFT" RKL1
check "14: 동결 직전 변경 — 되돌리면 다시 통과한다" "$LS" "통과"

# 2 — two links back.
mk_lin RKL2 RKL1
lin_carried "두 대" RKL2 RKL0 2 RKLN2

# 7 — a design and a visual step both remain (check 8 counts 2).
LIN_PLAN="$PLANVIS" mk_lin RKLDV RKL0
lin_carried "설계와 시각이 함께 남음" RKLDV RKL0 1 RKLNDV
check "14: 설계와 시각이 함께 남음 — 초안 계획에 설계와 시각 단계가 둘 다 있다" \
  "$(awk '/^```json/ { f = 1; next } f && /^```/ { exit } f' "$LR_OUT" | jq -r '[.steps[] | select(.skill == "design" or .skill == "visual")] | length')" "2"

# 5 — nothing in the remaining plan reads the record: no walk, no lineage line,
# even when the provenance row names a run that has no files at all.
LIN_PROV="- \`사전 인가\` | 이어받은 런=RKLGONE | 매니페스트 sha256=$HEXA | 인가 기록 sha256=$HEXA" \
  LIN_VIS=1 LIN_PLAN="$PLAN4" mk_lin RKLOFF -
check "14: 발동하지 않음 — 남는 계획에 설계·시각 단계가 없다" "$(col "$(rk graph --prev RKLOFF --base "$BASE")" 계획 | jq -r '[.steps[].id] | join(",")')" "I1,R1"
lin_v RKLOFF
check "14: 발동하지 않음 — verify 통과이고 계보 줄이 없다" "$LV_RC/$(col "$LV" 판정)/$(lv_line)/$(lv_hash)" "0/통과//-"

# 3 — every way a link breaks, each named at the first link that does not hold.
LIN_PROV= mk_lin RKBRT0 -
mk_lin RKBRT1 RKBRT0
lin_broken "뿌리까지 행 없음" RKBRT1 "계보 RKBRT0: 뿌리 런까지 인터뷰 행이 없습니다"

lin_anc RKB0
LIN_PRE="$(lin_prov RKB0)" mk_lin RKBTWO RKB0
lin_broken "출처 행 2개" RKBTWO "계보 RKBTWO: 출처 행이 2개입니다"
LIN_PROV="- \`사전 인가\` | 이어받은 런=RKB0 | 매니페스트 sha256=zz | 인가 기록 sha256=zz" mk_lin RKBBAD -
lin_broken "출처 행을 읽지 못함" RKBBAD "계보 RKBBAD: 출처 행을 읽지 못했습니다 — 출처 행의 런 id 나 해시가 형식에 맞지 않습니다"

LIN_PROV="- \`사전 인가\` | 이어받은 런=RKBCY2 | 매니페스트 sha256=$HEXA | 인가 기록 sha256=$HEXA" mk_lin RKBCY1 -
mk_lin RKBCY2 RKBCY1
lin_broken "순환" RKBCY2 "계보 고리 RKBCY1 → RKBCY2: 순환합니다 — RKBCY2 을 이미 지났습니다"

lin_anc RKBZ0
i=1
while [ "$i" -le 9 ]; do mk_lin "RKBZ$i" "RKBZ$((i - 1))"; i=$((i + 1)); done
lin_v RKBZ8
check "14: 8대 계보는 통과한다" "$LV_RC/$(col "$LV" 판정)/$(lv_line)" "0/통과/인터뷰 RKBZ0 8"
lin_broken "9대 계보" RKBZ9 "계보 고리 RKBZ1 → RKBZ0: 8대를 넘습니다"

lin_anc RKBM0; mk_lin RKBM1 RKBM0
mv "$BASE/docs/pipeline-run/RKBM0.plan.md" "$WORK/lin.moved"
lin_broken "조상 매니페스트 없음" RKBM1 "계보 고리 RKBM1 → RKBM0: 조상 매니페스트가 없습니다: $BASE/docs/pipeline-run/RKBM0.plan.md"
mv "$WORK/lin.moved" "$BASE/docs/pipeline-run/RKBM0.plan.md"

lin_anc RKBH0; mk_lin RKBH1 RKBH0
printf 'x' >> "$BASE/docs/pipeline-run/RKBH0.plan.md"
lin_broken "조상 매니페스트 해시 불일치" RKBH1 "계보 고리 RKBH1 → RKBH0: 조상 매니페스트 sha256 이 이어받은 런 행과 다릅니다"

lin_anc RKBIH0
sed 's/run-id=RKBIH0;/run-id=RKBIHX;/' "$BASE/docs/pipeline-run/RKBIH0.plan.md" > "$WORK/lin.t" && mv "$WORK/lin.t" "$BASE/docs/pipeline-run/RKBIH0.plan.md"
mk_lin RKBIH1 RKBIH0
lin_broken "조상 매니페스트 머리 run-id 불일치" RKBIH1 "계보 고리 RKBIH1 → RKBIH0: 조상 매니페스트의 run-id 가 맞지 않습니다 — 머리 run-id=RKBIHX · 본문 런 id=RKBIH0"
lin_anc RKBIB0
sed 's/^\*\*런 id\*\*: RKBIB0$/**런 id**: RKBIBX/' "$BASE/docs/pipeline-run/RKBIB0.plan.md" > "$WORK/lin.t" && mv "$WORK/lin.t" "$BASE/docs/pipeline-run/RKBIB0.plan.md"
mk_lin RKBIB1 RKBIB0
lin_broken "조상 매니페스트 본문 런 id 불일치" RKBIB1 "계보 고리 RKBIB1 → RKBIB0: 조상 매니페스트의 run-id 가 맞지 않습니다 — 머리 run-id=RKBIB0 · 본문 런 id=RKBIBX"

lin_anc RKBG0; mk_lin RKBG1 RKBG0
rm -f "$BASE/docs/pipeline-grant/RKBG0.md"
lin_broken "조상 인가 기록 없음" RKBG1 "계보 고리 RKBG1 → RKBG0: 조상 인가 기록이 없습니다"
lin_anc RKBGH0; mk_lin RKBGH1 RKBGH0
printf 'x' >> "$BASE/docs/pipeline-grant/RKBGH0.md"
lin_broken "조상 인가 기록 해시 불일치" RKBGH1 "계보 고리 RKBGH1 → RKBGH0: 조상 인가 기록 sha256 이 이어받은 런 행과 다릅니다"

LIN_IVSHA=$(printf '# 파이프라인 런 인터뷰 기록 — %s\n\n픽스처 인터뷰 %s\n' RKBI20 RKBI20 | shasum -a 256 | cut -d' ' -f1)
P_EXTRA="- \`사전 인가\` | 인터뷰 기록=docs/pipeline-run/RKBI20.interview.md | sha256=$LIN_IVSHA" lin_anc RKBI20
mk_lin RKBI21 RKBI20
lin_broken "조상 인터뷰 행 2개" RKBI21 "계보 고리 RKBI21 → RKBI20: 조상 인터뷰 행이 2개입니다"

mkdir -p "$BASE/docs/other"
printf '# 다른 자리의 기록\n' > "$BASE/docs/other/RKBIP0.interview.md"
P_NOIV=1 P_EXTRA="- \`사전 인가\` | 인터뷰 기록=docs/other/RKBIP0.interview.md | sha256=$(sha "$BASE/docs/other/RKBIP0.interview.md")" lin_anc RKBIP0
mk_lin RKBIP1 RKBIP0
lin_broken "조상 인터뷰 행 경로가 관례 경로가 아님" RKBIP1 \
  "계보 고리 RKBIP1 → RKBIP0: 조상 인터뷰 행의 경로가 docs/pipeline-run/RKBIP0.interview.md 가 아닙니다: docs/other/RKBIP0.interview.md"

lin_anc RKBIF0; mk_lin RKBIF1 RKBIF0
rm -f "$BASE/docs/pipeline-run/RKBIF0.interview.md"
lin_broken "조상 인터뷰 기록 파일 없음" RKBIF1 "계보 고리 RKBIF1 → RKBIF0: 조상 인터뷰 기록 파일이 없습니다: docs/pipeline-run/RKBIF0.interview.md"
lin_anc RKBIS0; mk_lin RKBIS1 RKBIS0
printf 'x' >> "$BASE/docs/pipeline-run/RKBIS0.interview.md"
lin_broken "조상 인터뷰 기록 해시 불일치" RKBIS1 "계보 고리 RKBIS1 → RKBIS0: 조상 인터뷰 기록 sha256 이 조상 행과 다릅니다"

lin_anc RKBW0
LIN_KEEPIV=1 mk_lin RKBW1 RKBW0
mk_lin RKBW2 RKBW1
lin_broken "중간 조상에 기록 파일만 있음" RKBW2 "계보 고리 RKBW2 → RKBW1: 조상에 인터뷰 기록 파일은 있는데 인터뷰 행이 없습니다"
hasnt "14: 끊긴 고리 문구는 더 먼 조상 id 를 싣지 않는다" "$(col "$LV" 판정 3)$(lv_iv)" "RKBW0"

# 1 (seat) and 8 — the same lineage as the seat's source, and a broken one.
LIN_VIS=1 LIN_SEAT=1 LIN_PRE="$SEAT_ROW" mk_lin RKLS1 RKL0
out=$(jdg RKLS1)
hasnt "14: 좌석 — 수정 전 모양 계보에서는 L12 가 뜨지 않는다" "$(fired "$out")" "L12 "
SL_ASKED=""; seat_link RKLS1 RKLS2
check "14: 좌석 — render-manifest --auto 는 0 이고 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
[ "$SL_VS" = "통과" ] || { tail -1 "$WORK/sl.rerr"; tail -1 "$WORK/sl.verr"; } >&2
check "14: 좌석 — 새 런의 인터뷰 기록은 조상 기록과 바이트가 같다" \
  "$(cmp -s "$BASE/docs/pipeline-run/RKLS2.interview.md" "$BASE/docs/pipeline-run/RKL0.interview.md" && echo 같음)" "같음"
mf_check "$SL_OUT"; rc=$?
check "14: 좌석 — 조상 행을 넣은 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2

lin_anc RKLSB0
LIN_VIS=1 LIN_SEAT=1 LIN_PRE="$SEAT_ROW" mk_lin RKLSB1 RKLSB0
printf 'x' >> "$BASE/docs/pipeline-run/RKLSB0.plan.md"
out=$(jdg RKLSB1)
check "14: 좌석의 끊긴 고리 — judge 의 L12 줄이 고리 사유를 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "금지선" && $2 == "L12" { print $3 }')" \
  "verify 가 실패했습니다 (인터뷰 — 계보 고리 RKLSB1 → RKLSB0: 조상 매니페스트 sha256 이 이어받은 런 행과 다릅니다)"

# ---------------------------------------------------------------------------
# 15. 티켓 배달 — 그래프 보존, 출처 티켓 행, 개정한 상위 문서의 해시 이월
# ---------------------------------------------------------------------------
TK_STEPS='"steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S1", "skill": "split", "summary": "분할", "depends_on": ["D1", "A1"] } ]'
TK_HEAD='"design_required": true, "design_tier_judged": "team-4", "design_tier": "team-4", "design_heavy_reasons": ["세 티켓의 계약"], "estimated_files": 9, "design_scope": "single", "design_path": "solo-audit", "entry_skill": "design"'
PLANTK="{ $TK_HEAD, \"design_delivery\": \"tickets\", $TK_STEPS }"
PLANTKS="{ $TK_HEAD, \"design_delivery\": \"slices\", $TK_STEPS }"
TK_PUB='- `베이스 발행` | 트래커=없음 | 대상=-'
TK_SRC='- `출처 티켓` | 트래커=github | 참조=t/rk#7
- `출처 티켓` | 트래커=clickup | 참조=https://app.clickup.com/t/86ab'
# tk_design_done — the design and the audit of the current fixture run are done.
tk_design_done() {
  fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
  fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOCSHA" "동결값=-" "관측=-"
  fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
}

P_NOROSTER=1 P_PLAN="$PLANTK" P_CUT=커밋 P_GCUT=커밋 P_EXTRA="$TK_PUB
$TK_SRC" mk_prev RKTG
tk_design_done; fx_done
mf_check "$BASE/docs/pipeline-run/RKTG.plan.md"; rc=$?
check "15: 티켓 배달 원천이 check_manifest 를 통과한다 (아래가 공허하지 않다)" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
out=$(rk graph --prev RKTG --base "$BASE")
check "15: 티켓 배달 그래프는 설계와 감사가 끝나도 빼지 않는다" \
  "$(cnt "$out" 건너뜀)/$(col "$out" 범위)/$(col "$out" 그래프)" "0/single/순수"
has "15: 남긴 이유를 티켓 배달로 적는다" "$out" "티켓 배달 런의 그래프는 빼지 않습니다"
P_PLAN="$PLANTKS" P_CUT=커밋 P_GCUT=커밋 mk_prev RKTGS
tk_design_done; fx_done
out=$(rk graph --prev RKTGS --base "$BASE")
case "$(cnt "$out" 건너뜀)" in
  0) bad "15: 같은 그래프의 slices 런은 끝난 설계를 뺀다" "건너뜀 줄이 없다" ;;
  *) ok "15: 같은 그래프의 slices 런은 끝난 설계를 뺀다" ;;
esac

P_DOCSHA='(해당 없음)' P_NOROSTER=1 P_PLAN="$PLANTK" P_CUT=커밋 P_GCUT=커밋 P_EXTRA="$SEAT_ROW
$TK_PUB
$TK_SRC" mk_prev RKTS
tk_design_done; seat_end 마감
out=$(jdg RKTS)
check "15: 티켓 배달 좌석 원천의 judge 는 허용이다" "$(col "$out" 판정)" "허용"
SL_ASKED=""; SL_DOCSHA='(해당 없음)' P_GCUT=커밋 seat_link RKTS RKTS1
check "15: 티켓 배달 원천의 초안이 verify-subset --auto 를 통과한다" "$SL_RC/$SL_VS" "0/통과"
TKS_PM="$BASE/docs/pipeline-run/RKTS.plan.md"
check "15: 출처 티켓 행이 바이트 그대로 옮겨진다" \
  "$(grep -F -- '- `출처 티켓`' "$SL_OUT")" "$(grep -F -- '- `출처 티켓`' "$TKS_PM")"
check "15: 초안의 실행 계획 JSON 이 원천과 같다" \
  "$(awk '/^```json$/ { f = 1; next } /^```$/ { f = 0 } f' "$SL_OUT")" "$(awk '/^```json$/ { f = 1; next } /^```$/ { f = 0 } f' "$TKS_PM")"
check "15: 출처 티켓 행이 초안의 구속 집합에 든다" \
  "$(drv "$SL_OUT" binding_set_bytes | grep -c '^srcticket')" "2"
check "15: 초안의 구속 다이제스트는 초안의 구속 집합으로 다시 잰 값이다" \
  "$(awk -F': ' '$1 == "**구속 다이제스트**" { print $2 }' "$SL_OUT")" "$(drv "$SL_OUT" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)"
mf_check "$SL_OUT"; rc=$?
check "15: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2

# vs_tk <label> <want> <draft> [check name] — verify-subset against RKTS with the
# seat's own answers, so only the row each draft changed can fail it.
TKS_V=$(rk verify --prev RKTS --base "$BASE")
TKS_MS=$(printf '%s\n' "$TKS_V" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
TKS_GS=$(printf '%s\n' "$TKS_V" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
: > "$WORK/asked-tk"
vs_tk() {
  local o
  o=$(rk verify-subset "$3" "$TKS_PM" --expect-sha256 "$TKS_MS" --expect-grant-sha256 "$TKS_GS" \
        --asked "$WORK/asked-tk" --grant "$WORK/sl.block" --auto)
  check "15: $1" "$(col "$o" 판정)" "$2"
  [ "$(col "$o" 판정)" = "$2" ] || printf '%s\n' "$o" | grep -E '^(판정|불일치)' >&2
  [ -z "${4:-}" ] || has "15: $1 — 실패한 검사는 $4 다" "$(col "$o" 판정 3)" "$4"
}
TKS_DRAFT="$BASE/docs/pipeline-run/RKTS1.plan.md"
vs_tk "그린 초안 그대로는 통과한다" 통과 "$TKS_DRAFT"
grep -vF -- '- `출처 티켓` | 트래커=clickup' "$TKS_DRAFT" > "$WORK/tk-less.md"
vs_tk "출처 티켓 행을 뺀 초안은 실패한다" 실패 "$WORK/tk-less.md" 출처티켓
{ cat "$TKS_DRAFT"; printf -- '- `출처 티켓` | 트래커=github | 참조=t/rk#8\n'; } > "$WORK/tk-more.md"
vs_tk "출처 티켓 행을 더한 초안은 실패한다" 실패 "$WORK/tk-more.md" 출처티켓
sed 's/참조=t\/rk#7/참조=t\/rk#9/' "$TKS_DRAFT" > "$WORK/tk-swap.md"
vs_tk "출처 티켓 참조를 바꾼 초안은 실패한다" 실패 "$WORK/tk-swap.md" 출처티켓
awk '/^- `출처 티켓` \| 트래커=github/ { held = $0; next }
     { print }
     /^- `출처 티켓` \| 트래커=clickup/ { print held }' "$TKS_DRAFT" > "$WORK/tk-order.md"
vs_tk "출처 티켓 행의 순서만 다른 초안은 통과한다" 통과 "$WORK/tk-order.md"

# The `확인 스크립트` rows are carried as a set, and the kickoff helper's
# `--probe-check` reads the draft again; a run with no such row on either side
# prints neither check.
vs_lines() {  # vs_lines <draft> — the two verify-script checks' name and verdict, `|`-joined
  rk verify-subset "$1" "$TKS_PM" --expect-sha256 "$TKS_MS" --expect-grant-sha256 "$TKS_GS" \
     --asked "$WORK/asked-tk" --grant "$WORK/sl.block" --auto \
    | awk -F'\t' '$1 == "검사" && ($2 == "확인스크립트" || $2 == "확인스크립트대조") { print $2 ":" $3 }' | paste -sd'|' -
}
check "15: 확인 스크립트 행이 어느 쪽에도 없으면 두 검사 줄을 내지 않는다" "$(vs_lines "$TKS_DRAFT")" ""
TKS_VS="- \`확인 스크립트\` | 대상=$(awk -F' \\| ' '/^- `target` \|/ { sub(/^별칭=/, "", $2); print $2; exit }' "$TKS_DRAFT") | 경로=docs/pipeline-run/RKTS.verify/c1.sh | sha256=$(printf 'a%.0s' $(seq 64))"
{ cat "$TKS_DRAFT"; printf '%s\n' "$TKS_VS"; } > "$WORK/vs-more.md"
vs_tk "원천에 없는 확인 스크립트 행을 더한 초안은 실패한다" 실패 "$WORK/vs-more.md" 확인스크립트
check "15: 그 초안의 다시 대조는 묶인 근거 실행이 없어 통과한다" "$(vs_lines "$WORK/vs-more.md")" "확인스크립트:실패|확인스크립트대조:통과"
{ cat "$WORK/vs-more.md"; printf '%s\n' '- `종료 절` | id=ZV | 문면=확인 | 근거 실행=bash docs/pipeline-run/RKTS.verify/c1.sh'; } > "$WORK/vs-bound.md"
check "15: 복사 목록에 없는 확인 스크립트에 묶인 근거 실행은 다시 대조에서 실패한다" \
  "$(vs_lines "$WORK/vs-bound.md")" "확인스크립트:실패|확인스크립트대조:실패"
has "15: 다시 대조의 실패 사유는 그 절과 사유를 적는다" \
  "$(rk verify-subset "$WORK/vs-bound.md" "$TKS_PM" --expect-sha256 "$TKS_MS" --expect-grant-sha256 "$TKS_GS" \
       --asked "$WORK/asked-tk" --grant "$WORK/sl.block" --auto | awk -F'\t' '$2 == "확인스크립트대조" { print $4 }')" \
  "스크립트 ZV bash docs/pipeline-run/RKTS.verify/c1.sh — 추적도 복사도 아님"

# The upper document a child run revises, bound by a `베이스 설계` row at the hash
# it had when the run froze. up_doc writes it with an empty revision history;
# up_entry appends one entry; up_src opens a seat source bound to it.
up_doc() { printf '# 상위 문서\n\n본문\n\n## 개정 이력\n없음\n' > "$BASE/docs/$1.md"; }
up_entry() {  # up_entry <name> <date> <run>
  local f="$BASE/docs/$1.md"
  if [ "$(tail -n 1 "$f")" = "없음" ]; then sed '$d' "$f" > "$f.t" && mv "$f.t" "$f"; fi
  printf '### 개정 1 — %s · 런 %s · 티켓 T1\n**바꾼 절**: 설계 절\n\n' "$2" "$3" >> "$f"
}
up_row() { printf -- '- `베이스 설계` | 문서=docs/%s.md | sha256=%s | 티켓=T1' "$1" "$(sha "$BASE/docs/$1.md")"; }
up_src() {  # up_src <run> <name> — stopped at the deadline, not yet ended
  P_EXTRA="$SEAT_ROW
$(up_row "$2")" mk_prev "$1"
}
up_row_sha() {  # up_row_sha <manifest> — the hash its `베이스 설계` row carries
  awk -F' \\| ' '/^- `베이스 설계`/ { for (i = 2; i <= NF; i++) if ($i ~ /^sha256=/) { sub(/^sha256=/, "", $i); print $i } }' "$1"
}

up_doc rk-up1; up_src RKUL rk-up1
UL_OLD=$(sha "$BASE/docs/rk-up1.md")
up_entry rk-up1 2026-11-03 RKUL
seat_end 마감
out=$(rk verify --prev RKUL --base "$BASE")
check "15: 계보가 개정했으면 verify 는 질문하지 않고 베이스설계 줄만 낸다" \
  "$(col "$out" 베이스설계 3)/$(col "$out" 베이스설계 4)/$(printf '%s\n' "$out" | awk -F'\t' '$1 == "질문" && $2 == "베이스설계"' | grep -c .)" \
  "$UL_OLD/$(sha "$BASE/docs/rk-up1.md")/0"
out=$(jdg RKUL)
check "15: 계보가 개정했으면 judge 는 7.8 을 기다리지 않는다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
SL_ASKED=""; seat_link RKUL RKUL1
check "15: 계보가 개정한 초안은 --bind-base 없이 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "15: 그 초안의 베이스 설계 행은 지금 해시를 싣는다" "$(up_row_sha "$SL_OUT")" "$(sha "$BASE/docs/rk-up1.md")"
hasnt "15: 7.8 을 묻지 않았으니 확인 문면에 답이 없다" "$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")" "묶는다"

# A revision made by an earlier run of the same lineage counts too.
up_doc rk-up2; lin_anc RKUA0
UL_ROW=$(up_row rk-up2)
up_entry rk-up2 2026-11-03 RKUA0
LIN_VIS=1 LIN_SEAT=1 LIN_PRE="$SEAT_ROW
$UL_ROW" mk_lin RKUA1 RKUA0
out=$(jdg RKUA1)
check "15: 이어받은 런이 개정했어도 7.8 을 기다리지 않는다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"

# up_waits <label> <source> — the seat stops at 7.8 before anything is frozen, and
# a draft that took the present hash anyway is refused.
up_waits() {
  local o draft="$WORK/up-wait.md" doc nowsha
  o=$(jdg "$2")
  check "15: $1 — judge 는 7.8 을 기다린다" "$(col "$o" 판정)/$(col "$o" 대기)/$(col "$o" 대기 3)" "대기/베이스설계/7.8"
  SL_ASKED=""; seat_link "$2" "$2-x"
  doc=$(awk -F' \\| ' '/^- `베이스 설계`/ { sub(/^문서=/, "", $2); print $2 }' "$SL_OUT")
  nowsha=$(sha "$BASE/$doc")
  check "15: $1 — 초안은 원천의 해시를 그대로 둔다" "$(up_row_sha "$SL_OUT")" "$(up_row_sha "$BASE/docs/pipeline-run/$2.plan.md")"
  sed "s/^\(- \`베이스 설계\` .*sha256=\)[0-9a-f]*/\1$nowsha/" "$SL_OUT" > "$draft"
  o=$(rk verify-subset "$draft" "$BASE/docs/pipeline-run/$2.plan.md" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$2.plan.md")" \
        --expect-grant-sha256 "$(sha "$BASE/docs/pipeline-grant/$2.md")" --asked "$SL_ASKED" --grant "$WORK/sl.block" --auto)
  check "15: $1 — 지금 해시를 넣은 초안은 거부된다" "$(col "$o" 판정)" "실패"
  has "15: $1 — 거부 사유는 베이스설계다" "$(col "$o" 판정 3)" "베이스설계"
}
up_doc rk-up3; up_src RKUF rk-up3
up_entry rk-up3 2026-11-03 RKSOMEONE
seat_end 마감
up_waits "다른 런이 개정했으면" RKUF
up_doc rk-up4; up_src RKUN rk-up4
printf '덧붙인 줄\n' >> "$BASE/docs/rk-up4.md"
seat_end 마감
up_waits "개정 이력 없이 문서가 바뀌었으면" RKUN
up_doc rk-up5; up_src RKUB rk-up5
printf '### 개정 어긋난 꼴\n' >> "$BASE/docs/rk-up5.md"
seat_end 마감
up_waits "이력 항목의 꼴이 어긋났으면" RKUB
up_doc rk-up6; up_src RKUM rk-up6
up_entry rk-up6 2026-11-03 RKUM; up_entry rk-up6 2026-11-04 RKSOMEONE
seat_end 마감
up_waits "계보와 다른 런이 함께 개정했으면" RKUM
# Dated before the day before the kickoff, an entry was in the document when the
# row was frozen; on that day the zone-less date cannot tell, so it counts.
up_doc rk-up7; up_entry rk-up7 2026-09-29 RKSOMEONE; up_src RKUO rk-up7
up_entry rk-up7 2026-11-03 RKUO
seat_end 마감
out=$(jdg RKUO)
check "15: 킥오프 전전날의 다른 런 항목은 계보 판정에 들지 않는다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
up_doc rk-up8; up_entry rk-up8 2026-09-30 RKSOMEONE; up_src RKUE rk-up8
up_entry rk-up8 2026-11-03 RKUE
seat_end 마감
up_waits "킥오프 전날의 다른 런 항목이 있으면" RKUE

# ---------------------------------------------------------------------------
# 15b. 상위 개정 경로 관통 — 착수 행, 게이트를 지나는 개정, 좌석 재킥오프의 해시 이월
# ---------------------------------------------------------------------------
TH_DOC="$BASE/docs/rk-thru.md"
# 게이트는 argv0 의 부모가 자기 플러그인 경로와 문자열로 같을 때만 실행으로 읽으므로,
# 복제본이 심볼릭 링크 아래 있어도 같도록 물리 경로로 쓴다.
TH_BS="$(cd "$ORCH" && pwd -P)/base-split.py"
cat > "$WORK/th-pristine.md" <<'THDOC'
# 상태 파일 티켓 배달

**문서 종류**: 티켓 배달 설계
**상태**: 동결됨

## 팀이 정한 요구 결정
요구 하나: 상태 파일은 하나다.

## 합의된 아키텍처
상태 파일과 그 위의 소비자.

### 저장 형식
이름과 크기 두 필드.

### 읽기, 쓰기 경로
한 번에 하나의 쓰기.

### 화면
목록 하나.

## 주요 결정사항과 근거

### 읽기
읽기는 잠그지 않는다.

## 미해결 이슈 / 트레이드오프

### 열린 항목 하나
**상태**: 보류
**구현 처분**: 구현 전 결정

### 열린 항목 둘
**상태**: 구현 재량

## 검증 기록
V1 관측한 사실.

## 구현 시 검증 항목

### R1. 형식 확인
**검증 레시피**: §저장 형식 의 필드를 본다.

### R2. 화면 확인
**검증 레시피**: R1 을 먼저 본다.

## 티켓 간 계약

### 계약 C1 — 형식
**제공 티켓**: T1
**소비 티켓**: T2
**형태**: 파일 형식
**인터페이스**:
````text
name=<이름>
````

## 티켓 분할
**티켓 수**: 2
**임계 경로**: T1 → T2
**병렬 폭**: 1
**분할 사유**: 형식과 화면이 다른 시점에 나간다.

### 베이스 티켓
**발행 제목**: 상태 파일 도입
**발행 본문**:
````text
상태 파일을 들인다.
````

### 티켓 T1 — 형식
**종류**: 계약
**레포**: t/rk
**선행**: 없음
**제공 계약**: C1
**소비 계약**: 없음
**소유 파일**: `src/fmt.py`
**공유 파일**: 없음
**설계 절**: 「### 저장 형식」, 「### 읽기, 쓰기 경로」
**하위 설계**: 생략 가능
**잔여 항목**: 「### R1. 형식 확인」
**미해결 항목**: 「### 열린 항목 하나」
**범위**: 형식 의 범위.
**완료 기준**:
- 시험이 통과한다.
**발행 제목**: 형식 구현
**발행 본문**:
````text
이 작업은 상태 파일의 형식 을 맡는다.
````

### 티켓 T2 — 화면
**종류**: 구현
**레포**: t/rk
**선행**: T1
**제공 계약**: 없음
**소비 계약**: C1
**소유 파일**: `ui/`
**공유 파일**: 없음
**설계 절**: 「### 화면」, 「### 읽기, 쓰기 경로」
**하위 설계**: 필요
**잔여 항목**: 「### R2. 화면 확인」
**미해결 항목**: 「### 열린 항목 둘」
**범위**: 화면 의 범위.
**완료 기준**:
- 시험이 통과한다.
**발행 제목**: 화면 구현
**발행 본문**:
````text
이 작업은 상태 파일의 화면 을 맡는다.
````

## 개정 이력
없음
THDOC
cp "$WORK/th-pristine.md" "$TH_DOC"
TH_OLD=$(sha "$TH_DOC")
"$TH_BS" check "$TH_DOC" >"$WORK/th.out" 2>&1; rc=$?
check "15b: 상위 문서가 분할 검사를 통과한다 (아래가 공허하지 않다)" "$rc" "0"
[ "$rc" = 0 ] || cat "$WORK/th.out" >&2
"$TH_BS" record "$TH_DOC" --row "$TK_PUB" --doc-only >/dev/null 2>"$WORK/th.err"; rc=$?
check "15b: 레지스트리를 만든다" "$rc" "0"

# The child run: its manifest is frozen bound to the document, and the kickoff
# leaves the started row.
P_EXTRA="$SEAT_ROW
- \`베이스 설계\` | 문서=docs/rk-thru.md | sha256=$TH_OLD | 티켓=T1" mk_prev RKTH
"$TH_BS" record --started "$TH_DOC" --ticket T1 --run RKTH >/dev/null 2>"$WORK/th.err"; rc=$?
check "15b: 착수 행을 남긴다" "$rc" "0"
has "15b: 레지스트리에 그 런의 착수 행이 있다" "$(cat "$BASE/docs/design-base/rk-thru.tickets.md")" '- `착수` | id=T1 | 런=RKTH'

awk 'BEGIN { first = 1 }
     first && $0 == "**설계 절**: 「### 저장 형식」, 「### 읽기, 쓰기 경로」" { print "**설계 절**: 「### 저장 형식」"; first = 0; next }
     $0 == "## 개정 이력" { print; getline
       print "### 개정 1 — 2026-11-03 · 런 RKTH · 티켓 T1"
       print "**바꾼 절**: 설계 절"
       print "**영향 티켓**: T1"
       print "**완료 티켓 차이**: 없음"
       next }
     { print }' "$WORK/th-pristine.md" > "$WORK/th-candidate.md"

# The revision goes through the gate as a child design stage's act: the verb's
# own grade and a run-local reach, with the run id the command checks.
TH_M="$BASE/docs/pipeline-run/RKTH.plan.md"
TH_H=$( cd "$WT" && "$BASH" "$GATE_SH" snapshot --manifest "$TH_M" --fields H 2>"$WORK/th.snap.err" )
has "15b: 게이트가 그 런의 스냅숏을 낸다" "$TH_H" "-"
( cd "$WT" && CC_PIPELINE_RUN_ID=RKTH "$BASH" "$GATE_SH" exec --manifest "$TH_M" --target rk --segment - --cutpoint 커밋 \
    --surface 워크트리쓰기 --reach 런로컬 --snapshot-digest "$TH_H" --rationale '픽스처 — 상위 문서를 개정한다' \
    -- "$TH_BS" revise "$TH_DOC" --from "$WORK/th-pristine.md" --to "$WORK/th-candidate.md" --ticket T1 --run RKTH ) \
  >"$WORK/th.exec" 2>&1; rc=$?
check "15b: 게이트를 지난 revise 가 성공한다" "$rc" "0"
[ "$rc" = 0 ] || tail -5 "$WORK/th.exec" >&2
check "15b: 문서는 후보 그대로다" "$(sha "$TH_DOC")" "$(sha "$WORK/th-candidate.md")"
# 행의 argv 는 길이 예산에서 잘려 긴 경로에서는 헬퍼 이름이 남지 않으므로 근거로 고른다.
TH_ROW=$(grep -F '근거=픽스처 — 상위 문서를 개정한다' "$BASE/docs/pipeline-run/RKTH.md" | tail -n 1)
has "15b: 원장의 그 행은 선언한 표면을 적는다" "$TH_ROW" "선언=워크트리쓰기"
has "15b: 원장의 그 행은 선언한 도달을 적는다" "$TH_ROW" "도달=런로컬"

seat_end 마감
TH_V=$(rk verify --prev RKTH --base "$BASE")
check "15b: verify 는 질문하지 않는다" \
  "$(printf '%s\n' "$TH_V" | awk -F'\t' '$1 == "질문" && $2 == "베이스설계"' | grep -c .)" "0"
out=$(jdg RKTH)
check "15b: judge 는 7.8 을 기다리지 않는다" "$(col "$out" 판정)/$(cnt "$out" 대기)" "허용/0"
SL_ASKED=""; seat_link RKTH RKTH1
check "15b: 초안이 verify-subset --auto 를 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "15b: 베이스 설계 행의 해시는 개정한 상위 문서의 sha256 이다" "$(up_row_sha "$SL_OUT")" "$(sha "$TH_DOC")"
case "$(up_row_sha "$SL_OUT")" in
  "$TH_OLD") bad "15b: 그 해시는 개정 전 값이 아니다" "개정 전 값이다" ;;
  *) ok "15b: 그 해시는 개정 전 값이 아니다" ;;
esac
mf_check "$SL_OUT"; rc=$?
check "15b: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2

# ---------------------------------------------------------------------------
# 17. 여러 런 세션 — 후보 목록, 런 id 인자, 좌석의 자기 런 지정
# ---------------------------------------------------------------------------
# join_sess <sid> <id> — the run mk_prev made last also joins that session's
# lineage and index.
join_sess() { printf '%s\n' "$1" >> "$FX_RUN_DIR/session-lineage"; fx_session_index "$1" "$2"; }
# cands <output> — `<id>/<최신|->/<상태>` of each `후보` line, in order.
cands() { printf '%s\n' "$1" | awk -F'\t' '$1 == "후보" { printf "%s/%s/%s ", $2, $3, $4 }'; }
# cand_field <output> <n> <column> — that column of the n-th `후보` line.
cand_field() { printf '%s\n' "$1" | awk -F'\t' -v n="$2" -v c="$3" '$1 == "후보" && ++i == n { print $c; exit }'; }

# A — an earlier run that did not end; B — a later run that ended.
MA='20261020-00a0000a'; MB='20261020-00a0000b'
IA='앞선 대기 런의 의도'; IB='나중에 끝난 런의 의도'
P_KAT='2026-10-20T00:00:00Z' P_INTENT="$IA" mk_prev "$MA"
P_KAT='2026-10-21T00:00:00Z' P_INTENT="$IB" mk_prev "$MB"; fx_done
join_sess "s-$MA" "$MB"

for a in '' '다시' '재개'; do
  detect_case "17 (C1) 인자 '$a'" "$MA" "$a"
  check "17 (C1): 인자 '$a' 는 후보 2 다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "후보/2"
  check "17 (C1): 인자 '$a' 의 첫 후보는 B·최신·끝남, 둘째는 A·대기다" "$(cands "$OUT")" "$MB/최신/끝남 $MA/-/대기 "
done
check "17 (C1): 후보 판정에는 --prev 로 쓸 base 칸이 없다" "$(col "$OUT" 판정 4)" ""
check "17 (C1): 대기 후보는 대기 원인을 싣는다" "$(cand_field "$OUT" 2 5)" "멈춤"
check "17 (C1): 끝난 후보의 대기 원인 칸은 - 다" "$(cand_field "$OUT" 1 5)" "-"
check "17 (C1): 후보 줄은 킥오프 일시를 싣는다" "$(cand_field "$OUT" 2 6)" "2026-10-20T00:00:00Z"
check "17 (C1): 후보 줄은 의도 첫 줄을 싣는다" "$(cand_field "$OUT" 2 7)" "$IA"
check "17 (C1): 후보 고지는 한 줄이다" "$(cnt "$OUT" 고지)" "1"
has "17 (C1): 후보 고지는 런 id 를 붙여 부르는 길을 말한다" "$OUT" "이 세션에 이어받거나 재개할 수 있는 런이 2개 있습니다 — 런 id 를 붙여 다시 부르면 그 런 하나로 판정합니다"

detect_case "17 (C2) 다시 B" "$MA" "다시 $MB" "$MB"
check "17 (C2): '다시 <B>' 는 B 의 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "재킥오프/$MB/$BASE"
check "17 (C2): '다시 <B>' 에는 후보 줄이 없다" "$(cnt "$OUT" 후보)" "0"
detect_case "17 (C2) 다시 A" "$MA" "다시 $MA"
check "17 (C2): '다시 <A>' 는 A 의 대기다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "대기/$MA/$BASE"
detect_case "17 (C2) A" "$MA" "$MA"
check "17 (C2): '<A>' 는 A 의 진행 중이다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "진행 중/$MA"
check "17 (C2): '<A>' 는 대기 원인을 싣는다" "$(col "$OUT" '대기 원인')" "멈춤"
has "17 (C2): '<A>' 의 고지는 「다시 <A>」 를 가리킨다" "$OUT" "인자 「다시 ${MA}」 로 부르세요"
detect_case "17 (C2) 재개 A" "$MA" "재개 $MA"
check "17 (C2): '재개 <A>' 도 A 의 진행 중이다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "진행 중/$MA"

# C3 — the seat's own run S ended, and the same session holds a later run T.
MS='20261020-00c0000a'; MT='20261020-00c0000b'
P_KAT='2026-10-22T00:00:00Z' mk_prev "$MS"; fx_done
P_KAT='2026-10-23T00:00:00Z' mk_prev "$MT"
join_sess "s-$MS" "$MT"
detect_case "17 (C3) 좌석" "$MS" "$MS"
check "17 (C3): 좌석이 자기 런 id 를 넘기면 그 런의 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "재킥오프/$MS/$BASE"
check "17 (C3): 그 판정에는 후보 줄이 없다" "$(cnt "$OUT" 후보)" "0"
out=$(rk_as "s-$MS" detect --arg '')
check "17 (C3): 런 id 없이는 더 늦은 런이 판정을 가져간다" "$(col "$out" 판정)/$(col "$out" 판정 3)" "진행 중/$MT"

# 지정 불가 — an id not in the index, and an id in the index whose lineage
# lacks the session.
out=$(rk_as "s-$MA" detect --arg '다시 20261020-00f0000f'); rc=$?
check "17: 색인에 없는 id 는 지정 불가다" "$(col "$out" 판정)/$(col "$out" 판정 3)" "지정 불가/20261020-00f0000f"
check "17: 지정 불가는 0 으로 끝난다" "$rc" "0"
check "17: 지정 불가 고지는 한 줄이다" "$(cnt "$out" 고지)" "1"
has "17: 지정 불가 고지는 이유를 든다 (색인)" "$out" "이 세션의 색인에 없습니다"
MX='20261020-00d0000a'
P_KAT='2026-10-19T00:00:00Z' mk_prev "$MX"
fx_session_index "s-$MA" "$MX"
out=$(rk_as "s-$MA" detect --arg "$MX"); rc=$?
check "17: 계보에 이 세션이 없는 id 는 지정 불가다" "$(col "$out" 판정)/$(col "$out" 판정 3)" "지정 불가/$MX"
check "17: 그 지정 불가도 0 으로 끝난다" "$rc" "0"
check "17: 그 지정 불가 고지도 한 줄이다" "$(cnt "$out" 고지)" "1"
has "17: 지정 불가 고지는 이유를 든다 (계보)" "$out" "계보에 이 세션이 없습니다"
out=$(rk_as "s-$MA" detect --arg '')
check "17: 계보에 없는 색인 런은 후보에 오르지 않는다" "$(cands "$out")" "$MB/최신/끝남 $MA/-/대기 "

# 빼기 — an ended run, a run that met every termination clause and a reviewer
# run are not offered when they are not the latest.
ML='20261020-00e0000f'; MU='20261020-00e0000a'
P_KAT='2026-10-24T00:00:00Z' mk_prev "$MU"
P_KAT='2026-10-25T00:00:00Z' mk_prev 20261020-00e0000b; fx_done
join_sess "s-$MU" 20261020-00e0000b
P_KAT='2026-10-26T00:00:00Z' mk_prev 20261020-00e0000c
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
join_sess "s-$MU" 20261020-00e0000c
P_KAT='2026-10-27T00:00:00Z' \
  P_PLAN='{ "run_profile": "reviewer", "steps": [ { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": [] } ] }' \
  mk_prev 20261020-00e0000d
join_sess "s-$MU" 20261020-00e0000d
P_KAT='2026-10-28T00:00:00Z' mk_prev "$ML"
join_sess "s-$MU" "$ML"
detect_case "17 빼기" "$MU" ''
check "17: 끝난 런·종료 절을 채운 런·리뷰어 런은 후보에 오르지 않는다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(cands "$OUT")" \
  "후보/2/$ML/최신/대기 $MU/-/대기 "

# 의도 — A's intent verbatim picks A; an intent no candidate holds is a new run.
detect_case "17 의도 A" "$MA" "$IA"
check "17: A 의 의도를 축자로 넘기면 A 가 골라진다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "진행 중/$MA"
has "17: 의도로 고른 런의 고지는 「다시 <A>」 를 가리킨다" "$OUT" "인자 「다시 ${MA}」 로 부르세요"
detect_case "17 의도 B" "$MA" "$IB" "$MB"
check "17: B 의 의도를 축자로 넘기면 B 가 골라진다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "재킥오프/$MB"
detect_case "17 다른 의도" "$MA" '어느 런과도 다른 일을 한다'
check "17: 어느 후보와도 다른 의도는 새 런이다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "새 런/$MB"
has "17: 새 런 고지는 끝나지 않은 다른 런의 id 를 든다" "$OUT" "이 세션의 끝나지 않은 다른 런($MA)과 다른 의도로 보고 새 런으로 시작합니다"
has "17: 새 런 고지는 「다시 <런 id>」 를 가리킨다" "$OUT" "「다시 <런 id>」 로 부르세요"

# 의도 동점 — a source left waiting and its later follow-up share one intent
# byte for byte, so that intent matches both. The kickoff then asks, and calls
# detect again with the chosen id alone: an id after the intent is not a run id
# argument.
MQA='20261020-00b1000a'; MQB='20261020-00b1000b'
IQ='같은 의도를 이어받은 두 런'
P_KAT='2026-10-30T00:00:00Z' P_INTENT="$IQ" mk_prev "$MQA"
P_KAT='2026-10-31T00:00:00Z' P_INTENT="$IQ" mk_prev "$MQB"; fx_done
join_sess "s-$MQA" "$MQB"
detect_case "17 의도 동점" "$MQA" "$IQ"
check "17: 두 후보와 축자로 같은 의도는 후보 2 다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(cands "$OUT")" \
  "후보/2/$MQB/최신/끝남 $MQA/-/대기 "
detect_case "17 의도 동점 뒤 고른 id" "$MQA" "$MQA"
check "17: 의도 동점에서 고른 앞선 런의 id 만으로 다시 부르면 그 런의 진행 중이다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "진행 중/$MQA"
detect_case "17 의도 동점 뒤 고른 최신 id" "$MQA" "$MQB" "$MQB"
check "17: 의도 동점에서 고른 최신 런의 id 만으로 다시 부르면 그 런의 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)/$(col "$OUT" 판정 4)" "재킥오프/$MQB/$BASE"
detect_case "17 의도 뒤 id" "$MQA" "$IQ $MQA"
check "17: 의도 문면 뒤에 붙인 id 는 런 id 인자가 아니어서 인자 전체가 의도로 비교된다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "새 런/$MQB"

# The single-run session keeps its notice byte for byte.
P_KAT='2026-10-29T00:00:00Z' mk_prev 20261020-00f0000a; fx_done
out=$(rk_as s-20261020-00f0000a detect --arg '전혀 다른 일을 한다')
check "17: 후보가 하나인 세션의 새 런 고지는 그대로다" "$(col "$out" 고지)" "이 세션이 연 런(20261020-00f0000a)과 다른 의도로 보고 새 런으로 시작합니다 — 이어받으려면 인자 없이 다시 부르세요"

# ---------------------------------------------------------------------------
# 18. 급함 — 사람의 도중 표시(mark-urgent)와 재킥오프의 급함 이어받기
# ---------------------------------------------------------------------------
# ur_rd <id> [route.sh 원천|none] — 그 런의 런 디렉터리와 고정 라우터 사본. none 이면 사본이 없다.
ur_rd() {
  local rd="$XDG_STATE_HOME/cc-cmds/run/$1"
  mkdir -p "$rd/plugin/cc-cmds/orchestrator"
  [ "${2:-}" = none ] || cp "${2:-$ORCH/route.sh}" "$rd/plugin/cc-cmds/orchestrator/route.sh"
  printf '%s' "$rd"
}
ur_sum() { find "$1" -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(sha "$f")"; done | shasum -a 256 | cut -d' ' -f1; }
# ur_mark <id> [세션] — 다른 세션에서 부른 mark-urgent. UR_OUT 에 출력, UR_V 에 판정과 런 id.
# 명령 치환 안에서 부르면 UR_OUT 이 부모 셸에 남지 않으므로 그대로 부른다.
ur_mark() {
  UR_OUT=$(rk_as "${2:-s-ur-other}" mark-urgent --run "$1")
  UR_V="$(col "$UR_OUT" 판정)/$(col "$UR_OUT" 판정 3)"
}
UR1=20261101-0000a001
UR1D=$(ur_rd "$UR1")
ur_mark "$UR1"
check "18: 다른 세션이 연 런도 표시한다" "$UR_V" "표시함/$UR1"
has "18: 표시함의 고지는 다음 라우터 판정을 말한다" "$(col "$UR_OUT" 고지)" "다음 라우터 판정부터 급한 런으로 판정합니다"
check "18: 표지는 사람 출처의 세 줄이다" \
  "$(sed -n '1p;2p' "$UR1D/urgent" | paste -sd'|' -)/$(sed -n '3p' "$UR1D/urgent" | grep -cE '^시각=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')/$(wc -l < "$UR1D/urgent" | tr -d ' ')" \
  "cc-run-urgent v1|출처=사람/1/3"
check "18: 임시 파일이 남지 않는다" "$(find "$UR1D" -maxdepth 1 -name 'urgent.tmp.*' | wc -l | tr -d ' ')" "0"
before=$(ur_sum "$UR1D")
ur_mark "$UR1"
check "18: 다시 부르면 이미" "$UR_V" "이미/$UR1"
has "18: 이미의 고지는 표지의 출처를 든다" "$(col "$UR_OUT" 고지)" "출처=사람"
check "18: 이미는 아무것도 쓰지 않는다" "$(ur_sum "$UR1D")" "$before"

UR2=20261101-0000a002
UR2D=$(ur_rd "$UR2")
printf 'garbage\n' > "$UR2D/urgent"
before=$(ur_sum "$UR2D")
ur_mark "$UR2"
check "18: 급함으로 읽히지 않는 표지 자리는 거부" "$UR_V" "거부/$UR2"
has "18: 그 거부는 파일을 지우라고 경로를 든다" "$(col "$UR_OUT" 고지)" "$UR2D/urgent"
check "18: 그 거부는 표지를 덮어쓰지 않는다" "$(ur_sum "$UR2D")" "$before"

ur_mark RKUR-bad
check "18: 런 id 의 꼴이 아니면 거부" "$UR_V" "거부/RKUR-bad"
ur_mark 20261101-0000a0ff
check "18: 런 디렉터리가 없으면 거부" "$UR_V" "거부/20261101-0000a0ff"
check "18: 없는 런 디렉터리를 만들지 않는다" "$([ -e "$XDG_STATE_HOME/cc-cmds/run/20261101-0000a0ff" ] && echo 있음 || echo 없음)" "없음"
UR3=20261101-0000a003
UR3D=$(ur_rd "$UR3")
printf '끝\n' > "$UR3D/done"
ur_mark "$UR3"
check "18: 끝난 런은 거부" "$UR_V" "거부/$UR3"
check "18: 끝난 런에 표지를 쓰지 않는다" "$([ -e "$UR3D/urgent" ] && echo 있음 || echo 없음)" "없음"
UR4=20261101-0000a004
UR4D=$(ur_rd "$UR4" none)
ur_mark "$UR4"
check "18: 고정 라우터 사본이 없으면 거부" "$UR_V" "거부/$UR4"
printf '#!/usr/bin/env bash\n# def rt_urgent( 는 주석이라 세지 않는다\ndef rt_other: 1;\n' > "$WORK/route-old.sh"
UR5=20261101-0000a005
UR5D=$(ur_rd "$UR5" "$WORK/route-old.sh")
ur_mark "$UR5"
check "18: 급함을 읽지 않는 고정 사본은 거부" "$UR_V" "거부/$UR5"
has "18: 그 거부는 이전 플러그인 사본을 말한다" "$(col "$UR_OUT" 고지)" "이전 플러그인 사본"
check "18: 거부한 런들에 표지가 없다" "$([ -e "$UR4D/urgent" ] || [ -e "$UR5D/urgent" ] && echo 있음 || echo 없음)" "없음"

# 옮기기에서 앞선 쓰기에 진 표시는 그 쓰기의 표지를 분류한다. mv 대역은 표지 자리에 킥오프
# 출처의 표지를 먼저 놓고 옮기지 않는다. 운전자가 PATH 앞에 시스템 경로를 두므로 대역은
# PATH 의 파일이 아니라 내보낸 셸 함수다.
UR6=20261101-0000a006
UR6D=$(ur_rd "$UR6")
UR_OUT=$( cd "$WORK" \
  && mv() { printf 'cc-run-urgent v1\n출처=킥오프\n시각=2026-11-01T00:00:00Z\n' > "$3"; return 1; } \
  && export -f mv \
  && CLAUDE_CODE_SESSION_ID=s-ur-other "$BASH" "$RK" mark-urgent --run "$UR6" 2>"$WORK/rk.err" )
check "18: 옮기기에서 진 표시는 이미" "$(col "$UR_OUT" 판정)" "이미"
has "18: 그 이미는 앞선 쓰기의 출처를 든다" "$(col "$UR_OUT" 고지)" "출처=킥오프"
check "18: 진 표시의 임시 파일은 남지 않는다" "$(find "$UR6D" -maxdepth 1 -name 'urgent.tmp.*' | wc -l | tr -d ' ')" "0"

# render-manifest — 앞선 런의 급한 런 행은 바이트 그대로 하나 옮긴다.
UR_ROW="- \`급한 런\` | 출처=킥오프 | 사유=픽스처"
P_EXTRA="$UR_ROW" mk_prev RKUR; fx_done
mf_check "$BASE/docs/pipeline-run/RKUR.plan.md"; rc=$?
check "18: 급한 런 행을 가진 원천이 check_manifest 를 통과한다" "$rc" "0"
vur=$(rk verify --prev RKUR --base "$BASE")
PMU=$(printf '%s\n' "$vur" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGU=$(printf '%s\n' "$vur" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
rk graph --prev RKUR --base "$BASE" --expect-sha256 "$PMU" >/dev/null
rk render-manifest --prev RKUR --base "$BASE" --run-id RKNU --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMU" --expect-grant-sha256 "$PGU" > "$WORK/v-ur.md"; rc=$?
check "18: 급한 런 행이 초안에 바이트 그대로 하나 옮겨진다" \
  "$rc/$(grep -c '^- `급한 런`' "$WORK/v-ur.md")/$(grep -cxF -- "$UR_ROW" "$WORK/v-ur.md")" "0/1/1"
VS_PREV="$BASE/docs/pipeline-run/RKUR.plan.md"; VS_PMSHA="$PMU"; VS_PGSHA="$PGU"
vs "급한 런 행이 원천과 같은 초안은 통과한다" 통과 "$WORK/v-ur.md" "$E"
sed 's/^\(- `급한 런` | 출처=킥오프 | 사유=\)픽스처$/\1바꿈/' "$WORK/v-ur.md" > "$WORK/v-ur-mod.md"
vs "원천과 다른 급한 런 행은 표지 없이 실패한다" 실패 "$WORK/v-ur-mod.md" "$E" "급한 런"

# render-manifest — 행이 없는 앞선 런에 사람이 도중에 단 급함은 이어받음 행 하나가 된다.
mk_prev RKUH; fx_done
UHD="$XDG_STATE_HOME/cc-cmds/run/RKUH"
printf 'cc-run-urgent v1\n출처=사람\n시각=2026-11-01T00:00:00Z\n' > "$UHD/urgent"
vuh=$(rk verify --prev RKUH --base "$BASE")
PMUH=$(printf '%s\n' "$vuh" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
PGUH=$(printf '%s\n' "$vuh" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
rk graph --prev RKUH --base "$BASE" --expect-sha256 "$PMUH" >/dev/null
rk render-manifest --prev RKUH --base "$BASE" --run-id RKNH --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMUH" --expect-grant-sha256 "$PGUH" > "$WORK/v-uh.md"; rc=$?
check "18: 사람 표지는 초안에 이어받음 행 하나가 된다" \
  "$rc/$(grep -c '^- `급한 런`' "$WORK/v-uh.md")/$(grep -cxF -- '- `급한 런` | 출처=이어받음 | 사유=RKUH 에 사람이 도중에 단 급함' "$WORK/v-uh.md")" "0/1/1"
VS_PREV="$BASE/docs/pipeline-run/RKUH.plan.md"; VS_PMSHA="$PMUH"; VS_PGSHA="$PGUH"
vs "사람 표지가 받치는 이어받음 행은 통과한다" 통과 "$WORK/v-uh.md" "$E"
mv "$UHD/urgent" "$UHD/urgent.off"
vs "표지가 없으면 원천에 없는 급한 런 행은 실패한다" 실패 "$WORK/v-uh.md" "$E" "급한 런"
printf 'garbage\n' > "$UHD/urgent"
vs "유효하지 않은 표지는 원천에 없는 급한 런 행을 받치지 않는다" 실패 "$WORK/v-uh.md" "$E" "급한 런"
printf 'cc-run-urgent v1\n출처=킥오프\n시각=2026-11-01T00:00:00Z\n' > "$UHD/urgent"
rk render-manifest --prev RKUH --base "$BASE" --run-id RKNH --kickoff-at "$KAT1" --deadline "$DL1" \
   --expect-sha256 "$PMUH" --expect-grant-sha256 "$PGUH" > "$WORK/v-uk.md"; rc=$?
check "18: 사람이 아닌 출처의 표지는 행을 만들지 않는다" "$rc/$(grep -c '^- `급한 런`' "$WORK/v-uk.md")" "0/0"
rm -f "$UHD/urgent" "$UHD/urgent.off"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
