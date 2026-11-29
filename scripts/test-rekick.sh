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

passed=0
failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 가 없다: $(printf '%s' "$2" | tr '\n' ' ' | cut -c1-400)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "'$3' 가 있다" ;; *) ok "$1" ;; esac; }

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
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }
DOCSHA=$(sha "$BASE/$DOC")

INTENT='재킥오프 이어받기를 시험한다'
PLAN4='{ "design_required": true, "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": ["D1", "A1"] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["D1", "I1"] } ] }'
PLANBASE='{ "design_required": true, "design_scope": "base", "entry_skill": "design", "steps": [ { "id": "D1", "skill": "design", "summary": "설계", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "감사", "depends_on": ["D1"] }, { "id": "S1", "skill": "split", "summary": "분할", "depends_on": ["A1"] } ] }'
KAT0='2026-10-01T00:00:00Z'
DL0='2030-01-01T09:00:00+09:00'

# drv <manifest> <function> — one driver function over a manifest, through the
# definitions-only seam, from inside the fixture repository.
drv() {
  ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 bash -c 'd="$1"; m="$2"; f="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; "$f"' \
      _ "$DRIVER" "$1" "$2" 2>/dev/null )
}
# seal <manifest> — fill both digests from the driver's own serializers.
seal() {
  local td bd
  td=$(drv "$1" canonical_targets | shasum -a 256 | cut -d' ' -f1)
  bd=$(drv "$1" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  sed -e "s/@TD@/$td/" -e "s/@BD@/$bd/" "$1" > "$1.t" && mv "$1.t" "$1"
}
# mf_check <manifest> — the driver's `check_manifest`, the second of the two
# steps of the defaults suite's `mf_run` (the digests are already derived).
mf_check() {
  ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 \
    bash -c 'd="$1"; m="$2"; e="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; ( check_manifest ) >/dev/null 2>"$e"' \
      _ "$DRIVER" "$1" "$WORK/check.err" )
}

# write_manifest <path> <id> — the previous run's manifest. Knobs (all optional):
#   P_KAT P_DL P_PLAN P_DOC P_CUT P_AXES P_RULES P_EXTRA P_NOIV P_INTENT P_PROBE
#   P_AA (the apply actor, with an apply point beside it) P_AUTOADOPT (the auto-adoption row's class)
#   P_NOROSTER (no design roster row, as a solo-audit plan has none)
#   P_DOCSHA (the frozen document hash line, as a kickoff whose graph keeps the design writes it)
write_manifest() {
  local m="$1" id="$2" doc="${P_DOC:-$DOC}" cut="${P_CUT:-머지}" ivsha
  ivsha=$(sha "$BASE/docs/pipeline-run/$id.interview.md")
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$id"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$id"
    printf '     anchor-kind=repo; anchor-key=t/rk;\n'
    printf '     owner-doc=%s; origin-worktree=%s;\n' "$doc" "$WT"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: %s\n**런 id**: %s\n' "${P_KAT:-$KAT0}" "$id"
    printf '**앵커 종류**: repo\n**앵커 키**: t/rk\n**사용자 확인 문면**: 재킥오프 픽스처\n\n'
    printf '## 의도\n```text\n%s\n```\n\n' "${P_INTENT:-$INTENT}"
    printf '## 대상\n**대상 맵 다이제스트**: @TD@\n'
    printf -- '- `target` | 별칭=rk | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=t/rk | 절단점=%s | 말단 행위 상한=없음\n\n' "$WT" "$CG" "$cut"
    printf '## 요소\n**설계 문서**: %s\n' "$doc"
    [ -z "${P_DOCSHA:-}" ] || printf '**설계 문서 전체 sha256**: %s\n' "$P_DOCSHA"
    [ -z "${P_PROBE:-}" ] || printf '**적용 프로브**: %s\n' "$P_PROBE"
    [ -z "${P_AA:-}" ] || printf '**적용 지점**: 픽스처 배포\n'
    printf '**적용 주체**: %s\n\n' "${P_AA:-(해당 없음)}"
    printf '## 실행 계획\n**승인 문면**: 진행\n```json\n%s\n```\n\n' "${P_PLAN:-$PLAN4}"
    if [ -n "${P_RULES:-}" ]; then printf '## 룰 설정\n%s\n\n' "$P_RULES"; fi
    printf '## 인가\n**구속 다이제스트**: @BD@\n**런 최대 절단점**: %s\n**종료 지점**: 픽스처가 끝나면\n' "$cut"
    printf '**벽시계 마감**: %s\n**시각 정합 마커**: 없음\n' "${P_DL:-$DL0}"
    [ -z "${P_AXES:-}" ] || printf '%s\n' "$P_AXES"
    printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
    printf -- '- `종료 절` | id=C1 | 문면=픽스처 절\n'
    printf -- '- `사전 인가` | 형태=git worktree | 사유=픽스처\n'
    printf -- '- `자동 채택` | 판단 부류=%s | 상한=없음 | 심각도 상한=minor | 사유=픽스처\n' "${P_AUTOADOPT:-스테이지-재시도}"
    if [ -z "${P_NOIV:-}" ]; then
      printf -- '- `사전 인가` | 인터뷰 기록=docs/pipeline-run/%s.interview.md | sha256=%s\n' "$id" "${ivsha:-0000000000000000000000000000000000000000000000000000000000000000}"
    fi
    [ -n "${P_NOROSTER:-}" ] || printf -- '- `설계 로스터` | 역할=architecture | 범위=구조 | 모델=opus\n'
    [ -z "${P_EXTRA:-}" ] || printf '%s\n' "$P_EXTRA"
  } > "$m"
  seal "$m"
}

# grant_block <id> <cut> [종료 지점] [사용자 확인 문면] [설계 문서 전체 sha256]
grant_block() {
  printf '## 인가 %s\n**인가 일시**: 2026-10-01T00:00:00Z\n**종료 지점**: %s\n' "$1" "${3:-픽스처가 끝나면}"
  printf '**권한 절단점**: %s\n**말단 행위 상한**: 없음\n**직렬 웨이브 고지**: 해당 없음\n' "$2"
  printf '**시각 정합 마커**: 없음\n**사용자 확인 문면**: %s\n' "${4:-재킥오프 픽스처}"
  printf '**설계 문서 전체 sha256**: %s\n**보고서**: %s/docs/pipeline-run/%s.md\n' "${5:-(해당 없음)}" "$BASE" "$1"
}
# write_grant <id> <owner-doc> <block file|-> — the record, header and blocks.
write_grant() {
  {
    printf '# 파이프라인 인가 기록 — %s\n' "$1"
    printf '<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=%s; origin-worktree=%s; NOT a design doc; mechanism-local, never staged by a skill -->\n\n' "$2" "$WT"
    if [ "$3" = "-" ]; then grant_block "$1" "${P_GCUT:-머지}"; else cat "$3"; fi
  } > "$BASE/docs/pipeline-grant/$1.md"
}

# mk_prev <id> — a stopped previous run in full: interview record, manifest,
# authorization record, an empty ledger at `<base>/docs/pipeline-run/<id>.md`,
# its run directory with `ledger-path` and a lineage naming the session `s-<id>`,
# and that session's index naming the run. Leaves FX_* on this run, so the
# fixture row writers append to its ledger.
mk_prev() {
  local id="$1"
  printf '# 파이프라인 런 인터뷰 기록 — %s\n\n픽스처 인터뷰 %s\n' "$id" "$id" > "$BASE/docs/pipeline-run/$id.interview.md"
  write_manifest "$BASE/docs/pipeline-run/$id.plan.md" "$id"
  write_grant "$id" "${P_DOC:-$DOC}" -
  fx_mkrun "$id"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$BASE/docs/pipeline-run/$id.md"
  : > "$FX_LEDGER"
  export FX_LEDGER
  fx_ledger_path
  printf '%s\n' "s-$id" > "$FX_RUN_DIR/session-lineage"
  fx_session_index "s-$id" "$id"
}

# rk_as <sid> <args…> — the helper as a kickoff in that session, from a
# directory outside the fixture repository.
rk_as() {
  local sid="$1"; shift
  ( cd "$WORK" && CLAUDE_CODE_SESSION_ID="$sid" "$BASH" "$RK" "$@" 2>"$WORK/rk.err" )
}
rk() { ( cd "$WORK" && "$BASH" "$RK" "$@" 2>"$WORK/rk.err" ); }
# col <output> <key> [n] — column n (default 2) of the first line keyed <key>.
col() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" -v c="${3:-2}" '$1 == k { print $c; exit }'; }
cnt() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { n++ } END { print n + 0 }'; }

# src_sum <id> — one hash over everything a detection must leave alone.
src_sum() {
  local id="$1" rd="$XDG_STATE_HOME/cc-cmds/run/$1" f
  {
    for f in "$BASE/docs/pipeline-run/$id.plan.md" "$BASE/docs/pipeline-grant/$id.md" \
             "$BASE/docs/pipeline-run/$id.md" "$BASE/docs/pipeline-run/$id.interview.md"; do
      printf '%s %s\n' "$f" "$(sha "$f")"
    done
    find "$rd" "$XDG_STATE_HOME/cc-cmds/session" -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s %s\n' "$f" "$(sha "$f")"
    done
  } | shasum -a 256 | cut -d' ' -f1
}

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
  "고지${TAB}이전 런 RKWCARRY 의 이월된 중단 답 1건(I1#1.md: 재수렴)은 이 새 런이 같은 스텝을 처음 파견할 때 운반으로 이어받습니다 — 다시 묻지 않습니다"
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
# real sidecar of the fixture document: a document without a sidecar or without
# an approval line (`해당 없음`) gives no line, and no other verdict carries one.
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
rm -f "$VSC"

# ---------------------------------------------------------------------------
# 4. 완료와 종료 절
# ---------------------------------------------------------------------------
P_EXTRA='- `종료 절` | id=C2 | 문면=둘째 절' mk_prev RKC2; fx_done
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
# vs <label> <want 통과|실패> <draft> <asked> [want check name] [--grant file]
vs() {
  local label="$1" want="$2" d="$3" a="$4" name="${5:-}" o r
  shift 5 2>/dev/null || shift $#
  o=$(rk verify-subset "$d" "$VS_PREV" --expect-sha256 "$VS_PMSHA" --expect-grant-sha256 "$VS_PGSHA" --asked "$a" "$@"); r=$?
  check "7: $label" "$(col "$o" 판정)" "$want"
  [ "$(col "$o" 판정)" = "$want" ] || printf '%s\n' "$o" | grep -E '^(판정|불일치)' >&2
  if [ -n "$name" ]; then has "7: $label — 실패한 검사는 $name 이다" "$(col "$o" 판정 3)" "$name"; fi
}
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
vs "사용자 확인 문면에 없는 5p 답은 실패한다" 실패 "$WORK/v-pa.md" "$WORK/asked-5p" 확인문면
mod "$WORK/v-cut.md" 's/| 절단점=머지 |/| 절단점=배포 |/'
vs "덮는 답 없이 권한 필드가 바뀐 대상 행은 실패한다" 실패 "$WORK/v-cut.md" "$E" 대상
mod "$WORK/v-cl.md" 's/| 문면=픽스처 절$/| 문면=바뀐 절/'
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
# blanks <out> <scope<TAB>key<TAB>value>… — a saved 5o output holding `빈칸` rows.
blanks() {
  local out="$1"; shift
  { printf 'cc-kickoff-defaults v1\n'
    for r in "$@"; do printf '빈칸\t%s\t기본값 파일\t0\t효과\n' "$r"; done; } > "$out"
}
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
printf '5o 런:apply-probe-codes\t이대로\n' > "$WORK/asked-ac"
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
  # 불필요=0, so it is refused, as the seat's draft — which passes no `--set` — is.
  "$BASH" "$KD" --carry "$VS_PREV" --kickoff-at "$KAT1" --expect-sha256 "$PMA" > "$WORK/carry-ar" 2>/dev/null
  check "7: 대응 행 $ac_v 원천의 실제 --carry 는 기본값 파일 없이 다시 물음을 낸다" \
    "$(awk -F'\t' '$3 == "apply-probe-codes" { print $1"|"$2"|"$4 }' "$WORK/carry-ar")" "이어받지 않음|런|다시 물음"
  vs "대응 행 $ac_v 인 파이프라인 원천에서 5c 답 없이 행을 뺀 초안은 실패한다" 실패 "$WORK/v-ar.md" "$E" 고정값
  vs "대응 행 $ac_v 인 파이프라인 원천의 좌석 초안(--set 없음)도 같은 검사로 실패한다" 실패 "$WORK/v-ar.md" "$E" 고정값 \
    --blank-rows "$WORK/carry-ar"
  printf '5c\t0/21\n' > "$WORK/asked-ac5c"
  rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-ac5c" \
     --set '런:apply-probe-codes=0/21' > "$WORK/v-ar5c.md"
  vs "다시 물음에 5c 로 답한 대응을 실은 초안은 실제 --carry 출력과 같은 --set 으로 통과한다 ($ac_v)" 통과 \
    "$WORK/v-ar5c.md" "$WORK/asked-ac5c" "" --set '런:apply-probe-codes=0/21' --blank-rows "$WORK/carry-ar"
  printf '5c\t0/22\n' > "$WORK/asked-ac5x"
  vs "5c 답과 다른 --set 은 실패한다 ($ac_v)" 실패 "$WORK/v-ar5c.md" "$WORK/asked-ac5x" 확정값 \
    --set '런:apply-probe-codes=0/21' --blank-rows "$WORK/carry-ar"
  vs "5o 도 5c 도 묻지 않은 대응의 --set 은 실패한다 ($ac_v)" 실패 "$WORK/v-ar5c.md" "$E" 확정값 \
    --set '런:apply-probe-codes=0/21' --blank-rows "$WORK/carry-ar"
  rk render-manifest --prev "$ac_id" --base "$BASE" --run-id "${ac_id}N" --kickoff-at "$KAT1" --deadline "$DL1" \
     --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$WORK/asked-ac" \
     --set '런:apply-probe-codes=0/21' > "$WORK/v-ars.md"; rc=$?
  check "7: 대응 행 $ac_v 원천에 --set 런:apply-probe-codes 를 준 render-manifest 는 0 으로 끝난다" "$rc" "0"
  check "7: 그 --set 이 지금 적용 프로브 바이트에 묶은 새 행을 하나 쓴다 ($ac_v)" \
    "$(grep -c '^- `적용 프로브 코드`' "$WORK/v-ars.md")/$(grep -cxF -- "$AC_ROW" "$WORK/v-ars.md")" "1/1"
  mf_check "$WORK/v-ars.md"; rc=$?
  check "7: 새 대응 행을 실은 초안이 check_manifest 를 통과한다 ($ac_v)" "$rc" "0"
  vs "확인한 대응을 실은 초안은 같은 --set 으로 통과한다 ($ac_v)" 통과 "$WORK/v-ars.md" "$WORK/asked-ac" "" \
    --set '런:apply-probe-codes=0/21' --blank-rows "$WORK/blanks-ac"
  sed 's/| 필요=21 |/| 필요=22 |/' "$WORK/v-ars.md" > "$WORK/v-ars-ch.md"
  vs "확인한 대응과 다른 행을 실은 초안은 실패한다 ($ac_v)" 실패 "$WORK/v-ars-ch.md" "$WORK/asked-ac" 고정값 \
    --set '런:apply-probe-codes=0/21' --blank-rows "$WORK/blanks-ac"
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
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"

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
o=$(rk verify-subset "$WORK/v-rb.md" "$VS_PREV" --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --asked "$E" --blank-rows "$WORK/carry-rb")
has "7: 그 실패 문면은 프로브가 담은 런 id 를 든다" "$o" "런 id 20261121-4e3d8e05 를 담고 있어"
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 새 프로브 없이 대응만 준 --set 은 render-manifest 가 1 로 거절한다" "$rc/$out" "1/"
has "7: 그 거절 문면은 런 id 를 든다" "$(cat "$WORK/rk.err")" "런 id 20261121-4e3d8e05"
out=$(rk render-manifest --prev RKRB --base "$BASE" --run-id RKRBN --kickoff-at "$KAT1" --deadline "$DL1" \
        --expect-sha256 "$PMA" --expect-grant-sha256 "$PGA" --set "런:apply-probe=make probe${TAB}x" \
        --set '런:apply-probe-codes=0/21' 2>/dev/null); rc=$?
check "7: 탭이 든 새 프로브의 --set 은 render-manifest 가 용법 오류 2 로 거절한다" "$rc/$out" "2/"
printf '5c 프로브\t%s\n5c\t0/21\n' "$RB_NEW" > "$WORK/asked-rb"
RB_SETS=(--set "런:apply-probe=$RB_NEW" --set '런:apply-probe-codes=0/21')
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
printf '5c 프로브\tmake probe\n5c\t0/21\n' > "$WORK/asked-rbx"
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
printf '5c 프로브\t%s\n5c\t0/21\n' "$RB_BS" > "$WORK/asked-rbbs"
RB_BSSETS=(--set "런:apply-probe=$RB_BS" --set '런:apply-probe-codes=0/21')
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
VS_PREV="$PM"; VS_PMSHA="$PMSHA"; VS_PGSHA="$PGSHA"

# ---------------------------------------------------------------------------
# 12. 좌석 — judge 의 금지선과 기다림, --auto 렌더·검증, 연쇄 계수
# ---------------------------------------------------------------------------
# A source the seat may carry on: the consent row, a progress row, an end row
# whose token is in E, `done`. Every case below starts from it and breaks one
# thing, so each prohibition line is shown firing on its own.
SEAT_ROW='- `재킥오프` | 연쇄 상한=3 | 길이=PT48H0M0S | 사유=픽스처'
HEXA=$(printf 'a' | shasum -a 256 | cut -d' ' -f1)
# seat_end <token> [종료 부류] — progress (unless SEAT_NOPROG), the end row, done.
seat_end() {
  [ -n "${SEAT_NOPROG:-}" ] || fx_row 'cycle' "id=1" "상태=완료"
  if [ -n "${2:-}" ]; then
    fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=$1" "종료 부류=$2" "근거=픽스처"
  else
    fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=$1" "근거=픽스처"
  fi
  fx_done
}
# mk_seat <id> <token> [종료 부류] — P_EXTRA replaces the consent row when set
# (empty: no row).
mk_seat() {
  P_EXTRA="${P_EXTRA-$SEAT_ROW}" mk_prev "$1"
  seat_end "$2" "${3:-}"
}
# prov7 <src> <k> <root> <cause> — a seven-field provenance row (hashes are fixture values).
prov7() { printf -- '- `사전 인가` | 이어받은 런=%s | 매니페스트 sha256=%s | 인가 기록 sha256=%s | 좌석 연쇄=%s | 뿌리 런=%s | 원인=%s' "$1" "$HEXA" "$HEXA" "$2" "$3" "$4"; }
jdg() { local id="$1"; shift; rk_as "s-$id" judge --prev "$id" --base "$BASE" "$@"; }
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
check "12: L9 — E 로 끝났지만 진전 행이 없으면 금지" "$(fired "$out")/$(fact "$out" 진전)" "L9 /0"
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
# seat_link <src> <new> [render args…] — items 2, 5 and 7.1–7.5 of the seat's
# path; SL_AUTO empty takes the person's path instead. Sets SL_RC (render),
# SL_VS (verify-subset verdict), SL_VSN (its failed check names), SL_OUT (the draft, written only on 0). SL_DOC
# and SL_DOCSHA name the design document of a source that is not on DOC. The
# stderr of the render and of verify-subset land in sl.rerr and sl.verr; SL_MID
# names a function run between the two calls.
seat_link() {
  local src="$1" new="$2" auto="${SL_AUTO---auto}" v c conf; shift 2
  : > "$WORK/sl.rerr"; : > "$WORK/sl.verr"
  local pm="$BASE/docs/pipeline-run/$src.plan.md"
  v=$(rk verify --prev "$src" --base "$BASE")
  SL_PMS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
  SL_PGS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
  SL_KAT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # shellcheck disable=SC2086
  c=$("$BASH" "$KD" --carry "$pm" --kickoff-at "$SL_KAT" --expect-sha256 "$SL_PMS" $auto 2>/dev/null)
  SL_DL=$(printf '%s\n' "$c" | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
  [ -f "${SL_ASKED:-}" ] || { SL_ASKED="$WORK/asked-seat"; : > "$SL_ASKED"; }
  SL_OUT="$BASE/docs/pipeline-run/$new.plan.md"; SL_VS=""; SL_VSN=""
  # shellcheck disable=SC2086
  rk render-manifest $auto --prev "$src" --base "$BASE" --run-id "$new" --kickoff-at "$SL_KAT" --deadline "$SL_DL" \
     --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$SL_ASKED" "$@" > "$WORK/sl.draft"; SL_RC=$?
  cp "$WORK/rk.err" "$WORK/sl.rerr"
  [ "$SL_RC" = 0 ] && [ -s "$WORK/sl.draft" ] || return 0
  cp "$WORK/sl.draft" "$SL_OUT"
  if grep -q '^- `사전 인가` | 인터뷰 기록=' "$SL_OUT"; then
    rk render-interview --prev "$src" --base "$BASE" --expect-sha256 "$SL_PMS" > "$BASE/docs/pipeline-run/$new.interview.md"
  fi
  conf=$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")
  grant_block "$new" "${P_GCUT:-머지}" '픽스처가 끝나면' "$conf" "${SL_DOCSHA:-$DOCSHA}" > "$WORK/sl.block"
  [ -z "${SL_MID:-}" ] || "$SL_MID"
  # shellcheck disable=SC2086
  v=$(rk verify-subset "$SL_OUT" "$pm" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" \
        --asked "$SL_ASKED" --grant "$WORK/sl.block" $auto)
  SL_VS=$(col "$v" 판정); SL_VSN=$(col "$v" 판정 3)
  cp "$WORK/rk.err" "$WORK/sl.verr"
  write_grant "$new" "${SL_DOC:-$DOC}" "$WORK/sl.block"
}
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
# show `빈칸` rows, but the seat passes no `--set`, so the draft keeps the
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
sed "s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: $L1FB/" "$L1DRAFT" > "$WORK/v-fb.md"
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

# A seat source whose pipeline-run probe names a run id: the seat asks nothing,
# so it cannot get the new probe 5c would ask for, and no successor passes.
P_PROBE="\`$RB_OLD\`" P_AA=파이프라인 P_CUT=배포 P_GCUT=배포 P_EXTRA="$SEAT_ROW
$RB_ROW" mk_seat RKRBS 마감
seat_link RKRBS RKRBS1
check "12: 런 id 를 담은 프로브의 좌석 원천은 verify-subset --auto 가 실패한다" "$SL_VS" "실패"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
check "12: 키가 켬인 행만 이으면 렌더와 verify-subset 이 플러그인 알림을 내지 않는다" \
  "$(cat "$WORK/sl.rerr" "$WORK/sl.verr" | grep -c '^플러그인 알림' || true)" "0"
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
grep -vxF -- "$PA_ROW" "$WORK/pt-on.md" > "$WORK/pt-drop.md"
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
# 13. 입양 — 이전 런의 착지하지 않은 세그먼트를 새 런이 이어받는가
# ---------------------------------------------------------------------------
# A source shaped like a real one: a linked worktree on `seg/<src>-I1` pushed to
# the bare remote, the gate's planning row and a last `원격 판독` row whose
# three heads agree, and a pull request only the stub `gh` knows. The remote tip
# is read with `git ls-remote https://github.com/t/rk.git`, so the fixture
# repository rewrites that URL to the bare remote and nothing reaches GitHub.
# Source ids have the shape the manifest check holds an adoption row's `출처 런`
# to, and the key is I1, the plan's implement step, since the document declares
# no slicing.
DOC13='docs/rk-adopt.md'
printf '# 입양 픽스처 설계\n\n**상태**: 동결됨\n\n## 합의된 아키텍처\n\n입양 본문\n' > "$BASE/$DOC13"
DOC13SHA=$(sha "$BASE/$DOC13")
( cd "$REPO" && git config "url.$WORK/remote.git.insteadOf" https://github.com/t/rk.git )
GH13="$WORK/gh13"; mkdir -p "$GH13"
cat > "$WORK/bin/gh" <<GHSTUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$GH13/log"
rc=\$(cat "$GH13/rc" 2>/dev/null || echo 0)
[ "\$rc" = 0 ] || exit "\$rc"
case "\$1 \$2" in
  'pr list')
    hb=''; pa=''
    for x in "\$@"; do [ "\$pa" = --head ] && hb=\$x; pa=\$x; done
    hb=\$(printf '%s' "\$hb" | tr '/' '_')
    if [ -n "\$hb" ] && [ -f "$GH13/list.\$hb" ]; then cat "$GH13/list.\$hb"; else cat "$GH13/list"; fi ;;
  'pr view') if [ -f "$GH13/view.\$3" ]; then cat "$GH13/view.\$3"; else cat "$GH13/view"; fi ;;
  *) exit 1 ;;
esac
GHSTUB
chmod +x "$WORK/bin/gh"
export CC_REMOTE_GH="$WORK/bin/gh"

# mk13 <src> — the source run. K13_REUSE="<worktree> <branch> <head>" names a
# worktree another source made instead of making one; K13_NOANCHOR leaves out
# the `원격 판독` row; K13_DOCSHA is the audit's document hash of a source on
# another P_DOC. Leaves S13_W, S13_B, S13_H and S13_RD on this source.
mk13() {
  local s="$1" w="$WORK/repo-run-$1-I1" b="seg/$1-I1" h
  P_DOC="${P_DOC:-$DOC13}" P_EXTRA="${P_EXTRA-$SEAT_ROW}" mk_prev "$s"
  fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
  fx_row '문서 해시' "스테이지=A1 이후" "sha256=${K13_DOCSHA:-$DOC13SHA}" "동결값=-" "관측=-"
  fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
  if [ -n "${K13_REUSE:-}" ]; then
    read -r w b h <<EOF
$K13_REUSE
EOF
  else
    ( cd "$WT" && git worktree add -q -b "$b" "$w" main && cd "$w" && printf '%s\n' "$s" > seg.txt \
        && git add seg.txt && git commit -qm "$s" && git push -q origin "$b" ) >/dev/null 2>&1
    h=$(cd "$w" && git rev-parse HEAD)
  fi
  fx_row 'segment' "id=I1" "상태=계획됨" "레포=t/rk" "워크트리=$w" "브랜치=$b" "선행=없음"
  fx_row 'segment' "id=I1" "상태=리뷰중" "워크트리=$w" "PR=41"
  [ -n "${K13_NOANCHOR:-}" ] || fx_row '원격 판독' "세그먼트=I1" "브랜치=$b" "워크트리 HEAD=$h" "원격 팁=$h" "PR=41" "PR 상태=OPEN" "PR HEAD=$h"
  seat_end 마감
  S13_W=$w; S13_B=$b; S13_H=$h; S13_RD=$FX_RUN_DIR
}
# gh13 [list json] [view json] — the stub's two answers; the defaults are PR 41
# open on S13_B at S13_H, from t, against main.
gh13() {
  if [ -n "${1:-}" ]; then printf '%s\n' "$1" > "$GH13/list"
  else printf '[{"number":41,"state":"OPEN","headRefOid":"%s"}]\n' "$S13_H" > "$GH13/list"; fi
  if [ -n "${2:-}" ]; then printf '%s\n' "$2" > "$GH13/view"; else gh13_view > "$GH13/view"; fi
  printf '0\n' > "$GH13/rc"
}
# gh13_view [state] [branch] [head] [cross] [owner] [base]
gh13_view() {
  printf '{"state":"%s","headRefName":"%s","headRefOid":"%s","isCrossRepository":%s,"headRepositoryOwner":{"login":"%s"},"baseRefName":"%s"}\n' \
    "${1:-OPEN}" "${2:-$S13_B}" "${3:-$S13_H}" "${4:-false}" "${5:-t}" "${6:-main}"
}
# a13 <src> [args…] — adopt over that source, into A13.
a13() {
  local s="$1"; shift
  A13=$(rk adopt --prev "$s" --base "$BASE" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$s.plan.md")" "$@")
}
# why13 [seg] — `후보` for a candidate line of A13, else its reason token.
why13() { printf '%s\n' "$A13" | awk -F'\t' -v k="${1:-I1}" '$2 == k { print ($1 == "입양후보") ? "후보" : $4 }'; }
# tok13 <label> <want> <src> [args…] — one variant, one token.
tok13() {
  local label="$1" want="$2"; shift 2
  a13 "$@"
  check "13: $label 은 $want 이다" "$(why13)" "$want"
}
# use13 <worktree> <branch> <head> — point the stub's defaults at that source.
use13() { S13_W=$1; S13_B=$2; S13_H=$3; gh13; }
# lineof13 <text> <src> — that ledger's line number of the last row matching.
lineof13() { grep -n -F -- "$1" "$BASE/docs/pipeline-run/$2.md" | tail -n 1 | cut -d: -f1; }

S13=20261001-a0000001
mk13 "$S13"; gh13
SW=$S13_W; SB=$S13_B; SH=$S13_H; SRD=$S13_RD
CAND13="입양후보${TAB}I1${TAB}$SB${TAB}$SW${TAB}41${TAB}$SH"
TAKE13="이어받기 — I1 · PR #41 · $SB · $(printf '%s' "$SH" | cut -c1-12)"
REDO13="다시 하기 — I1 · PR #41"
ROW13="- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$SB | 워크트리=$SW | 출처 런=$S13 | PR=41"

# 1 — detect reads no network. The stub ends 99 so a call would show, and the
# git trace would show a remote read the stub does not see.
printf '99\n' > "$GH13/rc"; : > "$GH13/log"
before=$(src_sum "$S13")
OUT=$( export GIT_TRACE="$WORK/trace13-detect"; rk_as "s-$S13" detect --arg '' )
check "13 판별: 앞뒤로 원천 런 파일·런 디렉터리·색인이 같다" "$(src_sum "$S13")" "$before"
check "13 판별: 가짜 gh 가 한 번도 불리지 않는다" "$(grep -c . "$GH13/log" || true)" "0"
check "13 판별: git 추적에 ls-remote 가 없다" "$(cat "$WORK/trace13-detect" 2>/dev/null | grep -c 'ls-remote' || true)" "0"
check "13 판별: 오프라인 조건을 지난 세그먼트는 입양 후보 고지를 낸다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 41)은 입양 후보입니다 — 재킥오프가 디스크와 원격을 다시 확인합니다")" "1"
gh13

# 2 — adopt on the default fixture: one candidate line, nothing written.
: > "$GH13/log"
before=$(src_sum "$S13")
A13=$( export GIT_TRACE="$WORK/trace13-adopt"; rk adopt --prev "$S13" --base "$BASE" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$S13.plan.md")" ); rc=$?
check "13: adopt 는 0 으로 끝나고 머리가 cc-rekick v1 이다" "$rc/$(printf '%s\n' "$A13" | sed -n 1p)" "0/cc-rekick v1"
check "13: adopt 가 기본 픽스처에서 입양후보 한 줄을 낸다" "$(printf '%s\n' "$A13" | sed 1d)" "$CAND13"
check "13: adopt 앞뒤로 원천 런 파일·런 디렉터리·색인이 같다" "$(src_sum "$S13")" "$before"
check "13: adopt 의 원격 팁 판독은 git ls-remote 다 (판별 단언이 공허하지 않다)" \
  "$( [ "$(grep -c 'ls-remote' "$WORK/trace13-adopt" 2>/dev/null || true)" -ge 1 ] && echo 있음)" "있음"
check "13: 가짜 gh 는 -R t/rk 로 PR 목록과 PR 하나를 읽었다" \
  "$(grep -c -e '^pr list -R t/rk --head '"$SB"' --state all' "$GH13/log")/$(grep -c -e '^pr view 41 -R t/rk ' "$GH13/log")" "1/1"
a13 "$S13" --auto
check "13: 좌석(--auto)도 같은 후보 줄을 낸다" "$(printf '%s\n' "$A13" | sed 1d)" "$CAND13"

# 3 — the reason tokens, one variant each, each put back after.
printf '1\n' > "$GH13/rc"
tok13 "가짜 gh 가 0 이 아닌 종료로 끝나면" PR판독불가 "$S13"
gh13 'oops'
tok13 "PR 목록이 JSON 이 아니면" PR판독불가 "$S13"
gh13 '' '{"state":"OPEN"}'
tok13 "PR 하나의 판독이 여섯 칸을 채우지 못하면" PR판독불가 "$S13"
gh13 "[{\"number\":41,\"state\":\"CLOSED\",\"headRefOid\":\"$SH\"}]"
tok13 "브랜치의 PR 이 닫혀 열린 것이 없으면" PR닫힘 "$S13"
gh13 "[{\"number\":41,\"state\":\"MERGED\",\"headRefOid\":\"$SH\"}]"
tok13 "브랜치의 PR 이 머리 h 로 머지된 것뿐이면" PR닫힘 "$S13"
gh13 '' "$(gh13_view CLOSED)"
tok13 "PR 하나의 판독이 CLOSED 면" PR닫힘 "$S13"
gh13 "[{\"number\":42,\"state\":\"OPEN\",\"headRefOid\":\"$SH\"}]"
tok13 "열린 PR 이 다른 번호면" PR불일치 "$S13"
gh13 "[{\"number\":41,\"state\":\"OPEN\",\"headRefOid\":\"$SH\"},{\"number\":43,\"state\":\"OPEN\",\"headRefOid\":\"$SH\"}]"
tok13 "열린 PR 이 둘이면" PR불일치 "$S13"
gh13 '' "$(gh13_view OPEN seg/other)"
tok13 "PR 의 머리 브랜치가 다르면" PR불일치 "$S13"
gh13 '' "$(gh13_view OPEN "$SB" "$SH" true)"
tok13 "isCrossRepository 가 true 면" 포크PR "$S13"
gh13 '' "$(gh13_view OPEN "$SB" "$SH" false other)"
tok13 "머리 저장소의 소유자가 다르면" 포크PR "$S13"
gh13 '' "$(gh13_view OPEN "$SB" "$SH" false t develop)"
tok13 "PR 의 베이스가 대상의 베이스 브랜치가 아니면" 베이스다름 "$S13"
HEXA40=$(printf '%040d' 7)
gh13 '' "$(gh13_view OPEN "$SB" "$HEXA40")"
tok13 "PR 머리가 h 가 아니면" HEAD불일치 "$S13"
gh13
( cd "$SW" && git commit -q --allow-empty -m 더 ) >/dev/null 2>&1
tok13 "워크트리 HEAD 가 앵커와 다르면" HEAD불일치 "$S13"
( cd "$SW" && git reset -q --hard "$SH" ) >/dev/null 2>&1
( cd "$SW" && git push -q origin --delete "$SB" ) >/dev/null 2>&1
tok13 "원격에서 브랜치를 지워 원격 팁이 없음이면" HEAD불일치 "$S13"
( cd "$SW" && git push -q origin "$SB" ) >/dev/null 2>&1
( cd "$REPO" && git config "url.$WORK/remote.git.insteadOf" https://github.com/t/rk.git-off \
    && git config "url.$WORK/no-such-remote.git.insteadOf" https://github.com/t/rk.git )
tok13 "insteadOf 가 없는 로컬 경로를 가리켜 원격 팁 판독이 미상이면" PR판독불가 "$S13"
( cd "$REPO" && git config --unset "url.$WORK/no-such-remote.git.insteadOf" \
    && git config "url.$WORK/remote.git.insteadOf" https://github.com/t/rk.git )
printf 'x\n' > "$SW/untracked.txt"
tok13 "추적되지 않는 파일 하나가 있으면" 작업트리변경 "$S13"
rm -f "$SW/untracked.txt"
( cd "$SW" && git checkout -q -b seg/elsewhere ) >/dev/null 2>&1
tok13 "워크트리에 다른 브랜치가 체크아웃돼 있으면" 브랜치다름 "$S13"
( cd "$SW" && git checkout -q "$SB" && git branch -q -D seg/elsewhere ) >/dev/null 2>&1
mv "$SW" "$SW.off"
tok13 "워크트리가 없으면" 워크트리없음 "$S13"
mv "$SW.off" "$SW"
FX_RUN_DIR="$SRD"; fx_stage_live I1; S13PID=$FX_LAST_PID
tok13 "원천에 그 키의 살아 있는 스테이지가 있으면" 라이브 "$S13"
kill "$S13PID" 2>/dev/null || true; wait "$S13PID" 2>/dev/null || true
rm -f "$SRD/I1.pid" "$SRD/I1.start"
a13 "$S13"
check "13: 변형을 다 되돌리면 다시 후보다" "$(printf '%s\n' "$A13" | sed 1d)" "$CAND13"

# Variants of the ledger, on a source of their own.
X13=20261001-a0000006
mk13 "$X13"; gh13
fx_row '원격 판독' "세그먼트=I1" "브랜치=$S13_B" "워크트리 HEAD=$S13_H" "원격 팁=$S13_H" "PR=41" "PR 상태=CLOSED" "PR HEAD=$S13_H"
tok13 "앵커의 PR 상태가 CLOSED 면" PR닫힘 "$X13"
fx_row '원격 판독' "세그먼트=I1" "브랜치=seg/other" "워크트리 HEAD=$S13_H" "원격 팁=$S13_H" "PR=41" "PR 상태=OPEN" "PR HEAD=$S13_H"
tok13 "앵커 행의 브랜치가 계획 행과 다르면" 브랜치다름 "$X13"
fx_row '원격 판독' "세그먼트=I1" "브랜치=$S13_B" "워크트리 HEAD=$S13_H" "원격 팁=$S13_H" "PR=41" "PR 상태=OPEN" "PR HEAD=$S13_H"
fx_row '원격 판독' "세그먼트=I1" "브랜치=$S13_B" "워크트리 HEAD=$S13_H" "원격 팁=미상" "PR=41" "PR 상태=OPEN" "PR HEAD=$S13_H"
tok13 "마지막 원격 판독 행의 원격 팁이 미상이면 그 앞 행이 앵커라" 후보 "$X13"
fx_row 'segment' "id=I9" "상태=계획됨" "워크트리=$S13_W" "브랜치=$S13_B"
a13 "$X13"
check "13: 계획의 구현 단계가 아닌 키는 슬라이스다름 이다" "$(why13 I9)" "슬라이스다름"
fx_row '중단 답' "세그먼트=I1" "중단 기록=$S13_RD/halt/I1#1.md" "스킬=review-unattended" "선택지=다시 하기" "기록 다이제스트=-" "근거=픽스처"
tok13 "이월할 수 없는 열린 중단 답이 있어도 사람에게는" 후보 "$X13"
check "13: 이월할 수 없는 열린 중단 답은 후보 줄의 이월=불가 칸이다" "$(printf '%s\n' "$A13" | awk -F'\t' '$1 == "입양후보" && $2 == "I1"' | cut -f7-)" "이월=불가"
tok13 "좌석에서 이월할 수 없는 열린 중단 답이 있으면" 중단답이월불가 "$X13" --auto

N13=20261001-a0000005
K13_NOANCHOR=1 mk13 "$N13"; gh13
tok13 "원격 판독 행이 없으면" PR기록없음 "$N13"
D13=20261001-a0000007
P_DOC="$DOC_OPEN" mk13 "$D13"; gh13
tok13 "설계 문서가 동결되지 않아 설계를 다시 하면" 설계재실행 "$D13"
# A plan that never had a design step: the open segment is a candidate, not a
# re-design; a document the graph could not measure as the copy reads it is
# `문서바뀜` — a document gone after the source run is that case on one call.
PLANNOD='{ "design_required": false, "entry_skill": "implement", "steps": [ { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1"] } ] }'
ND13=20261001-a0000008
P_PLAN="$PLANNOD" mk13 "$ND13"; gh13
tok13 "설계 단계가 없는 계획의 열린 PR 세그먼트는" 후보 "$ND13"
DOC13G='docs/rk-adopt-gone.md'
cp "$BASE/$DOC13" "$BASE/$DOC13G"
NG13=20261001-a0000016
P_PLAN="$PLANNOD" P_DOC="$DOC13G" K13_DOCSHA="$DOC13SHA" mk13 "$NG13"; gh13
tok13 "설계 단계가 없는 계획에서 지울 문서가 아직 있으면" 후보 "$NG13"
rm -f "$BASE/$DOC13G"
tok13 "설계 단계가 없는 계획에서 매니페스트의 설계 문서를 읽을 수 없으면" 문서바뀜 "$NG13"
# A document outside the base is keyed by its absolute path without the
# leading separator, and is read where the driver reads it.
mkdir -p "$WORK/outside"
cp "$BASE/$DOC13" "$WORK/outside/rk-adopt-out.md"
DOC13O="${WORK#/}/outside/rk-adopt-out.md"
OD13=20261001-a0000017
P_DOC="$DOC13O" mk13 "$OD13"; gh13
tok13 "base 밖 설계 문서를 앞 구분자 없는 절대 경로로 적은 원천은" 후보 "$OD13"
check "13: base 밖 설계 문서도 graph 가 지금 해시로 읽어 감사를 뺀다" \
  "$(rk graph --prev "$OD13" --base "$BASE" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$OD13.plan.md")" | grep '^감사' | cut -f2)" "뺌"

# A last row of `park`: the seat leaves it, a person is asked with its cause.
P13=20261001-a0000002
mk13 "$P13"; gh13
fx_row 'blocked' "대상=rk" "스코프=cone" "원인=판정 불가" "사유=픽스처" "앵커 세그먼트=I1"
P13NR=$(lineof13 '- `blocked` | ' "$P13")
fx_row 'segment' "id=I1" "상태=park" "워크트리=$S13_W"
PW=$S13_W; PB=$S13_B; PH=$S13_H
tok13 "좌석에서 마지막 행이 park 인 세그먼트(원인 행 있음)는" park "$P13" --auto
a13 "$P13"
check "13: 사람 갈래에서 마지막 행이 park 인 세그먼트는 후보이고 꼬리 칸에 park 와 원인 행을 싣는다" \
  "$(printf '%s\n' "$A13" | sed 1d)" "입양후보${TAB}I1${TAB}$PB${TAB}$PW${TAB}41${TAB}$PH${TAB}마지막행=park${TAB}원인=blocked:$P13NR"
Q13=20261001-a0000003
mk13 "$Q13"; gh13
fx_row 'segment' "id=I1" "상태=park" "워크트리=$S13_W"
tok13 "좌석에서 마지막 행이 park 인 세그먼트(원인 행 없음)는" park "$Q13" --auto
a13 "$Q13"
check "13: 원인 행이 없는 park 의 꼬리 칸은 원인=없음 이다" \
  "$(printf '%s\n' "$A13" | sed 1d | cut -f7-)" "마지막행=park${TAB}원인=없음"
M13=20261001-a0000004
mk13 "$M13"; gh13
fx_row 'segment' "id=I1" "상태=머지됨" "워크트리=$S13_W"
fx_row 'segment' "id=I1" "상태=park" "워크트리=$S13_W"
a13 "$M13"
check "13: 머지됨 뒤 park 인 세그먼트는 adopt 출력에 줄이 없다" "$(printf '%s\n' "$A13" | sed 1d | grep -c . || true)" "0"

# An unanswered halt record on the segment, and an answer the planning act
# would carry: the binding-tier stop answered `재수렴`.
H13=20261001-a0000009
mk13 "$H13"; gh13
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1" "종류=implement" "종단 부류=정상 완료"
mkdir -p "$S13_RD/halt"
{ printf '<!-- cc-pipeline-halt v1; 픽스처 -->\n# 중단\n\n**분류**: gate-unanswerable\n**스텝**: Step 3 CFI-U3 BT-STOP — 픽스처\n'
  printf '**선택지**:\n- `재수렴` — 구속 티어를 옮긴다\n<!-- /cc-pipeline-halt v1 -->\n'; } > "$S13_RD/halt/I1#1.md"
fx_row '중단 답' "세그먼트=I1" "중단 기록=$S13_RD/halt/I1#1.md" "스킬=implement-unattended" "선택지=재수렴" \
  "기록 다이제스트=$(sha "$S13_RD/halt/I1#1.md")" "답한 주체=사람" "근거=픽스처"
printf '# 중단\n\n**분류**: gate-unanswerable\n' > "$S13_RD/halt/I1#2.md"
HRD=$S13_RD; HPM="$BASE/docs/pipeline-run/$H13.plan.md"
HROW="- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$S13_B | 워크트리=$S13_W | 출처 런=$H13 | PR=41"
a13 "$H13"
check "13: 그 세그먼트에 걸린 답 없는 중단 기록은 중단기록 칸, 이월할 답은 이월 칸이 된다" \
  "$(printf '%s\n' "$A13" | sed 1d | cut -f7-)" "중단기록=I1#2.md${TAB}이월=재수렴"

# A source that met every termination clause and left I1 `완료` with no merge
# commit — a cutpoint below merge. With the open pull request its last `원격
# 판독` row recorded, detect re-kicks it to adopt I1, reading no network;
# without that row it stays done and says why I1 is not taken over.
F13=20261001-a000000c
mk13 "$F13"
fx_row 'segment' "id=I1" "상태=완료" "워크트리=$S13_W" "브랜치=$S13_B" "커밋=$S13_H" "PR=41"
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
FW=$S13_W; FB=$S13_B; FH=$S13_H
printf '99\n' > "$GH13/rc"; : > "$GH13/log"
OUT=$(rk_as "s-$F13" detect --arg '다시')
check "13 완료 런: 열린 PR 앵커가 있는 미착지 세그먼트가 있으면 판정은 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 판정 3)" "재킥오프/$F13"
check "13 완료 런: 갈래는 완료 런 입양이다" "$(col "$OUT" 갈래)" "완료 런 입양"
check "13 완료 런: 입양 후보 고지가 한 줄 나온다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 41)은 입양 후보입니다 — 재킥오프가 디스크와 원격을 다시 확인합니다")" "1"
check "13 완료 런: 완료 굵은 줄이 이어받을 세그먼트를 든다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "굵게${TAB}이전 런 $F13 은 완료 기준을 모두 채웠습니다 — 머지되지 않은 세그먼트 1건(I1)을 열린 PR 과 함께 이어받아 그 PR 의 리뷰부터 다시 시작합니다")" "1"
hasnt "13 완료 런: 끝낸 경계 굵은 줄을 내지 않는다" "$OUT" "끝낸 경계는 같은 값으로"
check "13 완료 런: 판별이 가짜 gh 를 부르지 않는다" "$(grep -c . "$GH13/log" || true)" "0"
gh13
NF13=20261001-a000000d
K13_NOANCHOR=1 mk13 "$NF13"
fx_row 'segment' "id=I1" "상태=완료" "워크트리=$S13_W" "브랜치=$S13_B" "커밋=$S13_H" "PR=41"
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
OUT=$(rk_as "s-$NF13" detect --arg '다시')
check "13 완료 런: 열린 PR 기록이 없으면 판정은 완료다" "$(col "$OUT" 판정)" "완료"
check "13 완료 런: 완료 고지는 고정 두 줄과 사유 줄 하나다" "$(cnt "$OUT" 고지)" "3"
check "13 완료 런: 사유 줄은 PR기록없음 과 새 킥오프 입양을 든다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 41)은 이어받지 않습니다(PR기록없음) — 이어받으려면 의도를 적어 새 킥오프에서 입양하세요")" "1"
check "13 완료 런: 사유 줄은 두 고정 줄 사이에 있다" \
  "$(printf '%s\n' "$OUT" | awk -F'\t' '$1 == "고지" { n++; if (index($2, "PR기록없음")) print n }')" "2"
# verify-subset: a draft of the done source that takes over nothing is refused,
# and the same render answered `이어받기` passes (the refusal is not vacuous).
use13 "$FW" "$FB" "$FH"
printf '입양 I1\t다시 하기 — I1 · PR #41\n' > "$WORK/a13-fredo"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-fredo" seat_link "$F13" 20261002-b0000007
check "13 완료 런: 모든 후보를 다시 하기로 답한 초안은 verify-subset 에서 실패한다" "$SL_RC/$SL_VS" "0/실패"
has "13 완료 런: 그 실패의 사유는 이어받는 세그먼트가 없는 초안이다" "$(cat "$WORK/sl.verr") $(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$F13.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13-fredo" --grant "$WORK/sl.block")" "이어받는 세그먼트가 없는 초안은 받지 않습니다"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n' "$FB" "$(printf '%s' "$FH" | cut -c1-12)" > "$WORK/a13-ftake"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-ftake" seat_link "$F13" 20261002-b0000008
check "13 완료 런: 이어받기로 답한 초안은 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
use13 "$SW" "$SB" "$SH"

# A sliced document whose slices end at different cutpoints: I1 at merge, I2
# and I3 at the pull request. Left untaken, the planning act of a new run
# brings in I2's open pull request as done, so 4b marks I2 alone — a `완료`
# carrying `PR` and `커밋` on a `절단점: PR` slice — and the person's second
# answer to it is to leave it. I1 (cutpoint 머지) and I3 (no `PR`) carry no
# cell. The stub answers I2's branch and pull request from files of their own.
DOC13P='docs/rk-adopt-pr.md'
{ printf '# 입양 PR 절단점 픽스처 설계\n\n**상태**: 동결됨\n\n## 합의된 아키텍처\n\n입양 본문\n\n## 구현 슬라이싱\n'
  for x in 'I1 머지' 'I2 PR' 'I3 PR'; do
    printf '\n### 슬라이스 %s — 픽스처\n\n**스킬**: implement\n**레포**: t/rk\n**선언 파일**: `%s.txt`\n**선행**: 없음\n**절단점**: %s\n' \
      "${x% *}" "${x% *}" "${x#* }"
  done; } > "$BASE/$DOC13P"
DOC13PSHA=$(sha "$BASE/$DOC13P")
# mk13p <src> — that source: I1 as mk13 leaves it then `완료` with `PR` and
# `커밋`, I2 on a worktree of its own ending the same way with PR 42, I3 a
# `완료` with `커밋` only. The ledger carries a `run` row naming the document,
# which the gate's prior-run lookup reads to find the ledgers of that document,
# and I2's plan row carries the slice's declaration it compares. K13P_NOANCHOR2 leaves out I2's `원격 판독` row,
# K13P_OPEN the met termination clause, and K13P_START sets the `run` row's
# `시작`. Leaves S13P_W2, S13P_B2, S13P_H2.
mk13p() {
  local s="$1" w2="$WORK/repo-run-$1-I2" b2="seg/$1-I2" h2
  P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$s"
  fx_row 'run' "run-id=$s" "설계 문서=$DOC13P" "시작=${K13P_START:-2026-10-01T00:00:00Z}"
  ( cd "$WT" && git worktree add -q -b "$b2" "$w2" main && cd "$w2" && printf '%s I2\n' "$s" > seg.txt \
      && git add seg.txt && git commit -qm "$s I2" && git push -q origin "$b2" ) >/dev/null 2>&1
  h2=$(cd "$w2" && git rev-parse HEAD)
  fx_row 'segment' "id=I1" "상태=완료" "워크트리=$S13_W" "브랜치=$S13_B" "커밋=$S13_H" "PR=41"
  fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "워크트리=$w2" "브랜치=$b2" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
  fx_row 'segment' "id=I2" "상태=리뷰중" "워크트리=$w2" "PR=42"
  [ -n "${K13P_NOANCHOR2:-}" ] || fx_row '원격 판독' "세그먼트=I2" "브랜치=$b2" "워크트리 HEAD=$h2" "원격 팁=$h2" "PR=42" "PR 상태=OPEN" "PR HEAD=$h2"
  fx_row 'segment' "id=I2" "상태=완료" "워크트리=$w2" "브랜치=$b2" "커밋=$h2" "PR=42"
  fx_row 'segment' "id=I3" "상태=완료" "커밋=$S13_H"
  [ -n "${K13P_OPEN:-}" ] || fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
  S13P_W2=$w2; S13P_B2=$b2; S13P_H2=$h2
  printf '[{"number":42,"state":"OPEN","headRefOid":"%s"}]\n' "$h2" > "$GH13/list.$(printf '%s' "$b2" | tr '/' '_')"
  gh13_view OPEN "$b2" "$h2" > "$GH13/view.42"
}
PF13=20261001-a000000e
mk13p "$PF13"; gh13
PW1=$S13_W; PB1=$S13_B; PH1=$S13_H
PFW2=$S13P_W2; PFB2=$S13P_B2; PFH2=$S13P_H2
a13 "$PF13"
check "13 PR 절단점: 절단점 머지인 I1 의 입양후보 줄에는 칸이 없다" "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I1"')" \
  "입양후보${TAB}I1${TAB}$PB1${TAB}$PW1${TAB}41${TAB}$PH1"
check "13 PR 절단점: PR·커밋 완료인 I2 의 입양후보 줄은 미입양=PR들여오기 로 끝난다" "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" \
  "입양후보${TAB}I2${TAB}$S13P_B2${TAB}$S13P_W2${TAB}42${TAB}$S13P_H2${TAB}미입양=PR들여오기"
check "13 PR 절단점: PR 없는 완료인 I3 의 입양불가 줄에는 칸이 없다" "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I3"')" \
  "입양불가${TAB}I3${TAB}-${TAB}워크트리없음"
# verify-subset: I2 answered `다시 하기` is refused with its own reason, I2 left
# and I1 taken passes, and I2 left with I1 redone takes over nothing.
PTAKE1="이어받기 — I1 · PR #41 · $PB1 · $(printf '%s' "$PH1" | cut -c1-12)"
printf '입양 I1\t%s\n입양 I2\t다시 하기 — I2 · PR #42\n' "$PTAKE1" > "$WORK/a13-predo"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-predo" seat_link "$PF13" 20261002-b000000a
check "13 PR 절단점: 칸을 지닌 후보를 다시 하기로 답한 초안은 verify-subset 에서 실패한다" "$SL_RC/$SL_VS" "0/실패"
has "13 PR 절단점: 그 실패의 사유는 다시 하기를 받지 않는다는 것이다" \
  "$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$PF13.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13-predo" --grant "$WORK/sl.block")" \
  "입양 I2 는 PR 절단점의 열린 PR 이라 다시 하기를 받지 않습니다 — 이어받기 또는 그대로 두기"
printf '입양 I1\t%s\n입양 I2\t그대로 두기 — I2 · PR #42\n' "$PTAKE1" > "$WORK/a13-pkeep"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-pkeep" seat_link "$PF13" 20261002-b000000b
check "13 PR 절단점: I1 이어받기·I2 그대로 두기 초안은 I1 행 하나로 verify-subset 을 통과한다" \
  "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)/$(grep -c '^- `세그먼트 입양` | 세그먼트=I1 |' "$SL_OUT" || true)" "0/통과/1/1"
printf '입양 I1\t다시 하기 — I1 · PR #41\n입양 I2\t그대로 두기 — I2 · PR #42\n' > "$WORK/a13-pnone"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-pnone" seat_link "$PF13" 20261002-b000000c
check "13 PR 절단점: 칸을 지닌 후보를 그대로 두기로 두고 아무것도 이어받지 않는 완료 원천 초안은 실패한다" "$SL_RC/$SL_VS" "0/실패"
VOUT=$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$PF13.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13-pnone" --grant "$WORK/sl.block")
has "13 PR 절단점: 그 실패의 사유는 이어받는 세그먼트가 없는 초안이다" "$VOUT" "이어받는 세그먼트가 없는 초안은 받지 않습니다"
hasnt "13 PR 절단점: 그대로 두기 답은 라벨 불일치로 읽히지 않는다" "$VOUT" "입양 I2 의 답이"
# Without I2's anchor and on a source the gate ended: I2 is `입양불가` and still
# carries the cell, and detect's notice for it says what the new run does. It
# starts before PF13, so the prior-run lookup picks PF13's `완료` below.
PG13=20261001-a000000f
K13P_START=2026-09-30T00:00:00Z K13P_NOANCHOR2=1 K13P_OPEN=1 mk13p "$PG13"; gh13
a13 "$PG13"
check "13 PR 절단점: 앵커가 없는 I2 의 입양불가 줄도 칸을 지닌다" "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" \
  "입양불가${TAB}I2${TAB}42${TAB}PR기록없음${TAB}미입양=PR들여오기"
OUT=$(rk_as "s-$PG13" detect --arg '다시')
check "13 PR 절단점: 게이트가 끝낸 원천은 재킥오프다" "$(col "$OUT" 판정)/$(col "$OUT" 갈래)" "재킥오프/게이트 종료"
check "13 PR 절단점: 칸을 지닌 입양불가 고지는 열린 PR 을 들여온다고 말한다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I2 PR 42)은 이어받지 않습니다(PR기록없음) — PR 이 열려 있고 head 가 행의 커밋과 같거나 PR 이 머지됐으면 새 런이 끝난 것으로 들여오고, 아니면 다시 합니다")" "1"
check "13 PR 절단점: 칸이 없는 입양불가 고지는 그대로 다시 한다고 말한다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I3 PR 없음)은 이어받지 않습니다(워크트리없음) — 새 런이 그 세그먼트를 다시 하고 옛 PR 은 그대로 둡니다")" "1"
# A source that adopted I2 from PF13 and stopped in review, PR 42 still at
# PF13's `커밋`: the source's own ledger holds no `완료` for I2, but the
# planning act walks every ledger of the document and brings PF13's in, so
# the cell is read from the same lookup and the line still carries it.
PH13=20261001-a0000010
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PH13"
fx_row 'run' "run-id=$PH13" "설계 문서=$DOC13P" "시작=2026-10-02T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "워크트리=$PFW2" "브랜치=$PFB2" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=리뷰중" "워크트리=$PFW2" "PR=42"
fx_row '원격 판독' "세그먼트=I2" "브랜치=$PFB2" "워크트리 HEAD=$PFH2" "원격 팁=$PFH2" "PR=42" "PR 상태=OPEN" "PR HEAD=$PFH2"
gh13
gh13_view OPEN "$PFB2" "$PFH2" > "$GH13/view.42"
a13 "$PH13"
check "13 PR 절단점: 원천에 완료 행이 없어도 같은 문서의 앞선 런이 남긴 완료로 칸을 지닌다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PFB2${TAB}$PFW2${TAB}42${TAB}$PFH2${TAB}미입양=PR들여오기"
# The same source after it pushed a review fix to PR 42: the planning act
# compares the head with PF13's `커밋` and does the slice again, so the
# candidate carries no cell and a `다시 하기` answer to it passes.
PJ13=20261001-a0000011
( cd "$PFW2" && printf 'review fix\n' >> seg.txt && git commit -qam "$PJ13 I2 review fix" && git push -q origin "$PFB2" ) >/dev/null 2>&1
PJH2=$(cd "$PFW2" && git rev-parse HEAD)
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PJ13"
fx_row 'run' "run-id=$PJ13" "설계 문서=$DOC13P" "시작=2026-10-03T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "워크트리=$PFW2" "브랜치=$PFB2" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=리뷰중" "워크트리=$PFW2" "PR=42"
fx_row '원격 판독' "세그먼트=I2" "브랜치=$PFB2" "워크트리 HEAD=$PJH2" "원격 팁=$PJH2" "PR=42" "PR 상태=OPEN" "PR HEAD=$PJH2"
gh13
printf '[{"number":42,"state":"OPEN","headRefOid":"%s"}]\n' "$PJH2" > "$GH13/list.$(printf '%s' "$PFB2" | tr '/' '_')"
gh13_view OPEN "$PFB2" "$PJH2" > "$GH13/view.42"
a13 "$PJ13"
check "13 PR 절단점: head 가 앞선 런의 완료 행 커밋에서 움직인 후보에는 칸이 없다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PFB2${TAB}$PFW2${TAB}42${TAB}$PJH2"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n입양 I2\t다시 하기 — I2 · PR #42\n' "$S13_B" "$(printf '%s' "$S13_H" | cut -c1-12)" > "$WORK/a13-jredo"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-jredo" seat_link "$PJ13" 20261002-b000000d
check "13 PR 절단점: head 가 움직인 후보를 다시 하기로 답한 초안은 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
# A source that did I2 again on PR 43 while PF13's PR 42 was merged: the
# planning act brings the merged PR 42 in, so the candidate on PR 43 carries
# the cell naming PR 42 and a `다시 하기` answer to it is refused.
PK13=20261001-a0000012
PKW2="$WORK/repo-run-$PK13-I2"; PKB2="seg/$PK13-I2"
( cd "$WT" && git worktree add -q -b "$PKB2" "$PKW2" main && cd "$PKW2" && printf '%s I2\n' "$PK13" > seg.txt \
    && git add seg.txt && git commit -qm "$PK13 I2" && git push -q origin "$PKB2" ) >/dev/null 2>&1
PKH2=$(cd "$PKW2" && git rev-parse HEAD)
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PK13"
fx_row 'run' "run-id=$PK13" "설계 문서=$DOC13P" "시작=2026-10-04T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "워크트리=$PKW2" "브랜치=$PKB2" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=리뷰중" "워크트리=$PKW2" "PR=43"
fx_row '원격 판독' "세그먼트=I2" "브랜치=$PKB2" "워크트리 HEAD=$PKH2" "원격 팁=$PKH2" "PR=43" "PR 상태=OPEN" "PR HEAD=$PKH2"
gh13
printf '[{"number":43,"state":"OPEN","headRefOid":"%s"}]\n' "$PKH2" > "$GH13/list.$(printf '%s' "$PKB2" | tr '/' '_')"
gh13_view OPEN "$PKB2" "$PKH2" > "$GH13/view.43"
gh13_view MERGED "$PFB2" "$PJH2" > "$GH13/view.42"
a13 "$PK13"
check "13 PR 절단점: 앞선 런의 머지된 다른 PR 을 들여오는 후보는 그 PR 을 이름한 칸을 지닌다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PKB2${TAB}$PKW2${TAB}43${TAB}$PKH2${TAB}미입양=PR들여오기${TAB}들여올PR=42"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n입양 I2\t다시 하기 — I2 · PR #43\n' "$S13_B" "$(printf '%s' "$S13_H" | cut -c1-12)" > "$WORK/a13-kredo"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-kredo" seat_link "$PK13" 20261002-b000000e
check "13 PR 절단점: 그 후보를 다시 하기로 답한 초안은 verify-subset 에서 실패한다" "$SL_RC/$SL_VS" "0/실패"
# The planning act brings a merged PR 42 in only from PF13's row `브랜치` into
# the target's base branch, so PR 42 merged into another base, or from another
# branch of the slice's shape, gives the candidate no cell.
gh13_view MERGED "$PFB2" "$PJH2" false t release > "$GH13/view.42"
a13 "$PK13"
check "13 PR 절단점: 대상 베이스가 아닌 곳으로 머지된 다른 PR 은 칸을 주지 않는다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PKB2${TAB}$PKW2${TAB}43${TAB}$PKH2"
gh13_view MERGED "seg/rk-other-I2" "$PJH2" > "$GH13/view.42"
a13 "$PK13"
check "13 PR 절단점: head 브랜치가 행의 브랜치와 다른 머지된 다른 PR 은 칸을 주지 않는다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PKB2${TAB}$PKW2${TAB}43${TAB}$PKH2"
# A run of the same document opened after PF13 that ended I2 on PR 44 in the
# shape written before the driver recorded `브랜치` (none on its rows): the
# lookup picks its `완료`, and the planning act refuses a merged PR it cannot
# bind to a segment branch, so a later source on PR 45 carries no cell with
# PR 44 merged and a `다시 하기` answer to it passes. The control is the same
# `완료` with `브랜치`, on a run PN13 opened after PM13 so the lookup picks it:
# the branch alone decides.
PM13=20261001-a0000013
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PM13"
fx_row 'run' "run-id=$PM13" "설계 문서=$DOC13P" "시작=2026-10-05T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=완료" "커밋=$PJH2" "PR=44"
PL13=20261001-a0000014
PLW2="$WORK/repo-run-$PL13-I2"; PLB2="seg/$PL13-I2"
( cd "$WT" && git worktree add -q -b "$PLB2" "$PLW2" main && cd "$PLW2" && printf '%s I2\n' "$PL13" > seg.txt \
    && git add seg.txt && git commit -qm "$PL13 I2" && git push -q origin "$PLB2" ) >/dev/null 2>&1
PLH2=$(cd "$PLW2" && git rev-parse HEAD)
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PL13"
fx_row 'run' "run-id=$PL13" "설계 문서=$DOC13P" "시작=2026-10-06T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "워크트리=$PLW2" "브랜치=$PLB2" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=리뷰중" "워크트리=$PLW2" "PR=45"
fx_row '원격 판독' "세그먼트=I2" "브랜치=$PLB2" "워크트리 HEAD=$PLH2" "원격 팁=$PLH2" "PR=45" "PR 상태=OPEN" "PR HEAD=$PLH2"
gh13
printf '[{"number":45,"state":"OPEN","headRefOid":"%s"}]\n' "$PLH2" > "$GH13/list.$(printf '%s' "$PLB2" | tr '/' '_')"
gh13_view OPEN "$PLB2" "$PLH2" > "$GH13/view.45"
gh13_view MERGED "$PFB2" "$PJH2" > "$GH13/view.44"
a13 "$PL13"
check "13 PR 절단점: 브랜치 없는 옛 형식 완료 행이 가리키는 머지된 다른 PR 은 칸을 주지 않는다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PLB2${TAB}$PLW2${TAB}45${TAB}$PLH2"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n입양 I2\t다시 하기 — I2 · PR #45\n' "$S13_B" "$(printf '%s' "$S13_H" | cut -c1-12)" > "$WORK/a13-lredo"
SL_DOC="$DOC13P" SL_DOCSHA="$DOC13PSHA" SL_AUTO= SL_ASKED="$WORK/a13-lredo" seat_link "$PL13" 20261002-b000000f
check "13 PR 절단점: 그 후보를 다시 하기로 답한 초안은 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
# The same `완료` with PR 44 still open at its `커밋`: the open arm reads no
# branch, so the cell names PR 44 — the lookup answered 들여오기 over PM13's
# row without a `브랜치`, and the merged case above lacked only the branch.
gh13_view OPEN "$PFB2" "$PJH2" > "$GH13/view.44"
a13 "$PL13"
check "13 PR 절단점: 브랜치 없는 완료 행의 커밋 그대로 열린 다른 PR 은 그 PR 을 이름한 칸을 준다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PLB2${TAB}$PLW2${TAB}45${TAB}$PLH2${TAB}미입양=PR들여오기${TAB}들여올PR=44"
gh13_view MERGED "$PFB2" "$PJH2" > "$GH13/view.44"
PN13=20261001-a0000015
P_DOC="$DOC13P" K13_DOCSHA="$DOC13PSHA" mk13 "$PN13"
fx_row 'run' "run-id=$PN13" "설계 문서=$DOC13P" "시작=2026-10-07T00:00:00Z"
fx_row 'segment' "id=I2" "상태=계획됨" "레포=t/rk" "선행=없음" "선언 파일 집합=\`I2.txt\`" "절단점=PR"
fx_row 'segment' "id=I2" "상태=완료" "브랜치=$PFB2" "커밋=$PJH2" "PR=44"
a13 "$PL13"
check "13 PR 절단점: 같은 완료 행에 세그먼트 브랜치가 있으면 그 머지된 PR 을 이름한 칸을 지닌다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$2 == "I2"')" "입양후보${TAB}I2${TAB}$PLB2${TAB}$PLW2${TAB}45${TAB}$PLH2${TAB}미입양=PR들여오기${TAB}들여올PR=44"
rm -f "$GH13/view.42" "$GH13/view.43" "$GH13/view.44" "$GH13/view.45"
use13 "$SW" "$SB" "$SH"

# 4·5 — the person's path. The default source, answered `이어받기`.
use13 "$SW" "$SB" "$SH"
SB_PMS=$(sha "$BASE/docs/pipeline-run/$S13.plan.md"); SB_PGS=$(sha "$BASE/docs/pipeline-grant/$S13.md")
printf '입양 I1\t%s\n' "$TAKE13" > "$WORK/a13-take"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-take" seat_link "$S13" 20261002-b0000001
HD13="$WORK/hd13.md"; cp "$SL_OUT" "$HD13"
check "13 사람: render-manifest 와 verify-subset 이 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "13 사람: 이어받기 답이면 입양 행 한 줄을 ## 인가 안에 쓴다" \
  "$(awk '/^## / { sec = $0; next } sec == "## 인가" && /^- `세그먼트 입양`/' "$HD13")" "$ROW13"
check "13 사람: 입양 행은 초안 전체에 한 줄뿐이다" "$(grep -c '^- `세그먼트 입양`' "$HD13")" "1"
mf_check "$HD13"; rc=$?
check "13 사람: 입양 행을 실은 초안이 check_manifest 를 통과한다 (검사 17 포함)" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
HD13NEW=20261002-b0000001
printf '입양 I1\t%s\n' "$REDO13" > "$WORK/a13-redo"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-redo" seat_link "$S13" 20261002-b0000002
check "13 사람: 다시 하기 답이면 입양 행이 없고 검증을 통과한다" "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)" "0/통과/0"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n' "$PB" "$(printf '%s' "$PH" | cut -c1-12)" > "$WORK/a13-ptake"
use13 "$PW" "$PB" "$PH"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-ptake" seat_link "$P13" 20261002-b0000003
use13 "$SW" "$SB" "$SH"
check "13 사람: 마지막 행이 park 인 세그먼트에 이어받기 답이 있으면 행을 쓰고 검증을 통과한다" \
  "$SL_RC/$SL_VS/$(grep -c "^- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$PB | 워크트리=$PW | 출처 런=$P13 | PR=41$" "$SL_OUT" || true)" "0/통과/1"

# v13 <label> <want> <draft> <asked> [args…] — verify-subset over the default
# source; on 실패 the failed list must name 입양.
v13() {
  local label="$1" want="$2" d="$3" a="$4" o; shift 4
  o=$(rk verify-subset "$d" "$BASE/docs/pipeline-run/$S13.plan.md" --expect-sha256 "$SB_PMS" --expect-grant-sha256 "$SB_PGS" --asked "$a" "$@")
  V13_FAILED=$(col "$o" 판정 3)
  check "13: $label" "$(col "$o" 판정)" "$want"
  if [ "$want" = 실패 ]; then has "13: $label — 실패한 검사에 입양 이 있다" "$V13_FAILED" "입양"; fi
}
grep -v '^- `세그먼트 입양`' "$HD13" > "$WORK/hd13-norow.md"
v13 "사람 갈래 초안은 통과한다" 통과 "$HD13" "$WORK/a13-take"
printf '입양 I1\t이어받기\n' > "$WORK/a13-bare"
v13 "맨 답 이어받기 는 실패한다" 실패 "$HD13" "$WORK/a13-bare"
: > "$WORK/a13-none"
v13 "답 없는 행은 실패한다" 실패 "$HD13" "$WORK/a13-none"
v13 "행 없는 이어받기 답은 실패한다" 실패 "$WORK/hd13-norow.md" "$WORK/a13-take"
{ cat "$WORK/a13-take"; printf '입양 I9\t이어받기 — I9 · PR #1\n'; } > "$WORK/a13-extra"
v13 "후보가 아닌 세그먼트의 키는 실패한다" 실패 "$HD13" "$WORK/a13-extra"
awk -v r="$ROW13" '{ print } $0 == "## 요소" { print r }' "$WORK/hd13-norow.md" > "$WORK/hd13-out.md"
v13 "## 인가 밖의 행은 실패한다" 실패 "$WORK/hd13-out.md" "$WORK/a13-take"
sed "s/| 출처 런=$S13 |/| 출처 런=- |/" "$HD13" > "$WORK/hd13-dash.md"
v13 "출처 런=- 인 행은 실패한다" 실패 "$WORK/hd13-dash.md" "$WORK/a13-take"
sed "s/| 출처 런=$S13 |/| 출처 런=$P13 |/" "$HD13" > "$WORK/hd13-other.md"
v13 "출처 런이 다른 런인 행은 실패한다" 실패 "$WORK/hd13-other.md" "$WORK/a13-take"
v13 "후보인데 키가 없으면 실패한다" 실패 "$WORK/hd13-norow.md" "$WORK/a13-none"
gh13 '' "$(gh13_view OPEN "$SB" "$HEXA40")"
v13 "렌더와 검증 사이에 PR 머리가 바뀌면 실패한다" 실패 "$HD13" "$WORK/a13-take"
gh13

# 6 — the seat's path: every candidate, nothing asked.
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$S13" 20261002-b0000004
SD13="$WORK/sd13.md"; cp "$SL_OUT" "$SD13"; SD13NEW=20261002-b0000004
check "13 좌석: render-manifest --auto 와 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "13 좌석: 행 집합이 통과한 후보 전부와 같다" "$(grep '^- `세그먼트 입양`' "$SD13")" "$ROW13"
mf_check "$SD13"; rc=$?
check "13 좌석: 좌석 초안이 check_manifest 를 통과한다" "$rc" "0"
v13 "좌석 초안은 --auto 에서 통과한다" 통과 "$SD13" "$WORK/a13-none" --auto
printf '입양 I1\t%s\n' "$TAKE13" > "$WORK/a13-seatkey"
v13 "좌석에서 --asked 에 입양 키가 있으면 실패한다" 실패 "$SD13" "$WORK/a13-seatkey" --auto
sed 's/| PR=41$/| PR=42/' "$SD13" > "$WORK/sd13-pr.md"
v13 "좌석 초안의 행을 바꾸면(다시 유도한 행과 다름) 실패한다" 실패 "$WORK/sd13-pr.md" "$WORK/a13-none" --auto
use13 "$PW" "$PB" "$PH"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$P13" 20261002-b0000005
check "13 좌석: 마지막 행이 park 인 세그먼트는 좌석 초안에 행이 없다" "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)" "0/통과/0"
{ cat "$SL_OUT"; printf -- '- `세그먼트 입양` | 세그먼트=I1 | 브랜치=%s | 워크트리=%s | 출처 런=%s | PR=41\n' "$PB" "$PW" "$P13"; } > "$WORK/sd13-park.md"
o=$(rk verify-subset "$WORK/sd13-park.md" "$BASE/docs/pipeline-run/$P13.plan.md" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$P13.plan.md")" \
      --expect-grant-sha256 "$(sha "$BASE/docs/pipeline-grant/$P13.md")" --asked "$WORK/a13-none" --auto)
has "13 좌석: 사람 갈래가 쓸 park 세그먼트의 행을 더한 좌석 초안은 입양 검사로 실패한다" "$(col "$o" 판정)/$(col "$o" 판정 3)" "실패/"
has "13 좌석: 그 실패 목록에 입양 이 있다" "$(col "$o" 판정 3)" "입양"
# A live change after the seat's render: only `입양` fails, and the draft
# rendered again with --no-adopt passes the check without a flag.
use13 "$SW" "$SB" "$SH"
gh13 '' "$(gh13_view OPEN "$SB" "$HEXA40")"
v13 "렌더 뒤 PR 머리가 바뀐 좌석 초안은 실패한다" 실패 "$SD13" "$WORK/a13-none" --auto
check "13 좌석: 그 실패는 입양 검사 하나뿐이다" "$V13_FAILED" "입양"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$S13" 20261002-b0000006 --no-adopt
check "13 좌석: --no-adopt 로 다시 렌더한 초안은 행이 없고 플래그 없는 verify-subset --auto 를 통과한다" \
  "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)" "0/통과/0"
gh13

# 7 — a chain: the source adopted I1 itself. The row names the source's own id
# for the segment and the branch of its planning row, the run above it is not
# carried, and the private copy the gate reads carries the candidate row only —
# the run above left an open answer the gate would not carry, so a copy that
# kept the old row (the gate reads a segment's first row) would mark the line
# `이월=불가`.
C1=20261001-a000000a
mk13 "$C1"; gh13
fx_row '중단 답' "세그먼트=I1" "중단 기록=$S13_RD/halt/I1#1.md" "스킬=review-unattended" "선택지=다시 하기" "기록 다이제스트=-" "근거=픽스처"
C1W=$S13_W; C1B=$S13_B; C1H=$S13_H
tok13 "연쇄의 위 원천 그 자체는(이월할 수 없는 답, 좌석)" 중단답이월불가 "$C1" --auto
C2=20261001-a000000b
P_EXTRA="$SEAT_ROW
- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$C1B | 워크트리=$C1W | 출처 런=$C1 | PR=41" K13_REUSE="$C1W $C1B $C1H" mk13 "$C2"
mf_check "$BASE/docs/pipeline-run/$C2.plan.md"; rc=$?
check "13 연쇄: 입양 행을 가진 원천 매니페스트가 check_manifest 를 통과한다 (픽스처)" "$rc" "0"
a13 "$C2"
check "13 연쇄: 새 후보 줄은 원천 원장의 id 와 그 계획 행의 브랜치를 싣는다" \
  "$(printf '%s\n' "$A13" | sed 1d)" "입양후보${TAB}I1${TAB}$C1B${TAB}$C1W${TAB}41${TAB}$C1H"
printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n' "$C1B" "$(printf '%s' "$C1H" | cut -c1-12)" > "$WORK/a13-ctake"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-ctake" seat_link "$C2" 20261002-b0000007
check "13 연쇄: 새 행의 출처 런은 바로 앞 원천이다" "$SL_RC/$SL_VS/$(grep '^- `세그먼트 입양`' "$SL_OUT")" \
  "0/통과/- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$C1B | 워크트리=$C1W | 출처 런=$C2 | PR=41"
check "13 연쇄: 그 위 원천의 입양 행은 옮겨지지 않는다" "$(grep -c "| 출처 런=$C1 |" "$SL_OUT" || true)" "0"

# 8 — the gate plans the adopted segment from each rendered manifest, and the
# snapshot names the run it came from and its pull request.
gate_plan_direct() {  # gate_plan_direct <run id> <worktree> — GP_RC, GP_SNAP
  local m="$BASE/docs/pipeline-run/$1.plan.md"
  [ -f "$BASE/docs/pipeline-run/$1.md" ] || : > "$BASE/docs/pipeline-run/$1.md"
  ( cd "$WT" && bash "$GATE_SH" plan --manifest "$m" --kind segment --target rk --segment I1 --cutpoint 커밋 \
      --surface 읽기 --from-declaration -- 상태=계획됨 "워크트리=$2" ) > "$WORK/gp.out" 2>&1; GP_RC=$?
  [ "$GP_RC" = 0 ] || grep -v '\[run\] ' "$WORK/gp.out" | tail -3 >&2
  GP_SNAP=$( cd "$WT" && bash "$GATE_SH" snapshot --manifest "$m" 2>/dev/null \
    | jq -r '.["슬라이싱"]["세그먼트"][] | select(.id == "I1") | [.["입양"], .["PR"]] | join("|")' 2>/dev/null )
}
use13 "$SW" "$SB" "$SH"
gate_plan_direct "$HD13NEW" "$SW"
check "13 계획: 사람 갈래 매니페스트로 입양 세그먼트의 계획 행위가 0 이다" "$GP_RC" "0"
check "13 계획: 그 스냅샷의 슬라이싱 항목이 입양과 PR 을 싣는다" "$GP_SNAP" "$S13|41"
gate_plan_direct "$SD13NEW" "$SW"
check "13 계획: 좌석 갈래 매니페스트로 입양 세그먼트의 계획 행위가 0 이다" "$GP_RC" "0"
check "13 계획: 그 스냅샷의 슬라이싱 항목이 입양과 PR 을 싣는다 (좌석)" "$GP_SNAP" "$S13|41"

# 8b — a segment the source stopped before its pull request. Its last `원격
# 판독` row reads `없음` in all three pull-request cells, the worktree is clean
# at that row's HEAD, and the stub `gh` lists no pull request for the branch.
# K13N_NOPUSH leaves the branch off the remote (the anchor's tip is then
# `없음`), K13N_SEGPR gives the segment a `PR` on an earlier `segment` row the
# anchor no longer carries. Leaves S13_W, S13_B, S13_H and S13_RD.
mk13n() {
  local s="$1" w="$WORK/repo-run-$1-I1" b="seg/$1-I1" h tip
  P_DOC="${P_DOC:-$DOC13}" P_EXTRA="${P_EXTRA-$SEAT_ROW}" mk_prev "$s"
  fx_row 'stage-result' "세그먼트=-" "스테이지=D1" "종류=design" "종단 부류=정상 완료"
  fx_row '문서 해시' "스테이지=A1 이후" "sha256=$DOC13SHA" "동결값=-" "관측=-"
  fx_row 'stage-result' "세그먼트=-" "스테이지=A1" "종류=audit" "종단 부류=정상 완료"
  ( cd "$WT" && git worktree add -q -b "$b" "$w" main && cd "$w" && printf '%s\n' "$s" > seg.txt \
      && git add seg.txt && git commit -qm "$s" ) >/dev/null 2>&1
  h=$(cd "$w" && git rev-parse HEAD); tip=$h
  if [ -n "${K13N_NOPUSH:-}" ]; then tip='없음'; else ( cd "$w" && git push -q origin "$b" ) >/dev/null 2>&1; fi
  fx_row 'segment' "id=I1" "상태=계획됨" "레포=t/rk" "워크트리=$w" "브랜치=$b" "선행=없음"
  [ -z "${K13N_SEGPR:-}" ] || fx_row 'segment' "id=I1" "상태=리뷰중" "워크트리=$w" "PR=$K13N_SEGPR"
  fx_row '원격 판독' "세그먼트=I1" "브랜치=$b" "워크트리 HEAD=$h" "원격 팁=$tip" "PR=없음" "PR 상태=없음" "PR HEAD=없음"
  seat_end 마감
  printf '[]\n' > "$GH13/list.$(printf '%s' "$b" | tr '/' '_')"
  S13_W=$w; S13_B=$b; S13_H=$h; S13_RD=$FX_RUN_DIR
}
NP13=20261001-a0000018
mk13n "$NP13"; gh13
NPW=$S13_W; NPB=$S13_B; NPH=$S13_H; NPRD=$S13_RD
NPLIST="$GH13/list.$(printf '%s' "$NPB" | tr '/' '_')"
NPCAND="입양후보${TAB}I1${TAB}$NPB${TAB}$NPW${TAB}-${TAB}$NPH"
NPROW="- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$NPB | 워크트리=$NPW | 출처 런=$NP13 | PR=-"
: > "$GH13/log"
a13 "$NP13"
check "13 PR 없음: PR 칸이 없음 인 앵커의 세그먼트는 PR 칸 - 의 입양후보 줄이다" "$(printf '%s\n' "$A13" | sed 1d)" "$NPCAND"
check "13 PR 없음: PR 없는 앵커에는 PR 하나의 판독(pr view)을 하지 않는다" "$(grep -c '^pr view' "$GH13/log" || true)" "0"
a13 "$NP13" --auto
check "13 PR 없음: 좌석(--auto)도 같은 후보 줄을 낸다" "$(printf '%s\n' "$A13" | sed 1d)" "$NPCAND"
NN13=20261001-a0000019
K13N_NOPUSH=1 mk13n "$NN13"; gh13
tok13 "원격에 브랜치가 없고 앵커의 원격 팁도 없음이면" 후보 "$NN13"
check "13 PR 없음: 그 후보 줄의 PR 칸도 - 이다" "$(printf '%s\n' "$A13" | sed 1d | cut -f5)" "-"
use13 "$NPW" "$NPB" "$NPH"
# The rejections, each put back after.
( cd "$NPW" && git commit -q --allow-empty -m 원격만 && git push -q origin "$NPB" && git reset -q --hard "$NPH" ) >/dev/null 2>&1
tok13 "원격 팁이 앵커의 HEAD 와 다른 sha 면" HEAD불일치 "$NP13"
( cd "$NPW" && git push -q -f origin "$NPH:refs/heads/$NPB" ) >/dev/null 2>&1
printf 'x\n' > "$NPW/untracked.txt"
tok13 "커밋되지 않은 변경이 있으면" 작업트리변경 "$NP13"
rm -f "$NPW/untracked.txt"
printf '[{"number":50,"state":"OPEN","headRefOid":"%s"}]\n' "$NPH" > "$NPLIST"
tok13 "앵커 뒤에 열린 PR 이 생겼으면" PR불일치 "$NP13"
printf '[{"number":50,"state":"MERGED","headRefOid":"%s"}]\n' "$NPH" > "$NPLIST"
tok13 "앵커 뒤에 그 HEAD 로 머지된 PR 이 있으면" PR닫힘 "$NP13"
printf '[{"number":50,"state":"CLOSED","headRefOid":"%s"}]\n' "$NPH" > "$NPLIST"
tok13 "닫히고 머지되지 않은 PR 만 있으면 그대로" 후보 "$NP13"
printf '[]\n' > "$NPLIST"
a13 "$NP13"
check "13 PR 없음: 변형을 다 되돌리면 다시 후보다" "$(printf '%s\n' "$A13" | sed 1d)" "$NPCAND"
NQ13=20261001-a000001a
K13N_SEGPR=41 mk13n "$NQ13"; gh13
a13 "$NQ13"
check "13 PR 없음: 앞선 segment 행이 PR 번호를 실어도 PR 없는 앵커의 후보 줄 PR 칸은 - 다" \
  "$(printf '%s\n' "$A13" | sed 1d | cut -f1,5)" "입양후보${TAB}-"
# The person's path: the label, the row, the manifest check and the gate's
# planning act; the seat's path renders and verifies the same row.
use13 "$NPW" "$NPB" "$NPH"
NPTAKE="이어받기 — I1 · PR 없음 · $NPB · $(printf '%s' "$NPH" | cut -c1-12)"
printf '입양 I1\t%s\n' "$NPTAKE" > "$WORK/a13-nptake"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-nptake" seat_link "$NP13" 20261002-b0000011
NPD13="$WORK/npd13.md"; cp "$SL_OUT" "$NPD13"
check "13 PR 없음 사람: PR 없음 라벨의 이어받기 답이면 render-manifest 와 verify-subset 이 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "13 PR 없음 사람: 입양 행은 PR=- 이다" "$(grep '^- `세그먼트 입양`' "$NPD13")" "$NPROW"
mf_check "$NPD13"; rc=$?
check "13 PR 없음 사람: PR=- 입양 행을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2
printf '입양 I1\t다시 하기 — I1 · PR 없음\n' > "$WORK/a13-npredo"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a13-npredo" seat_link "$NP13" 20261002-b0000012
check "13 PR 없음 사람: 다시 하기 답이면 행이 없고 검증을 통과한다" "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)" "0/통과/0"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$NP13" 20261002-b0000013
check "13 PR 없음 좌석: --auto 렌더와 검증이 통과하고 같은 PR=- 행을 쓴다" "$SL_RC/$SL_VS/$(grep '^- `세그먼트 입양`' "$SL_OUT")" "0/통과/$NPROW"
gate_plan_direct 20261002-b0000011 "$NPW"
check "13 PR 없음 계획: PR=- 입양 세그먼트의 계획 행위가 0 이다" "$GP_RC" "0"
check "13 PR 없음 계획: 스냅샷의 슬라이싱 항목이 입양과 PR - 를 싣는다" "$GP_SNAP" "$NP13|-"
# The run the reproduction describes: the stage halted for a seat run, the seat
# answered `좌석 실행`, the deadline parked the stage before any session took
# the answer, and the ledger holds no `이월` row. The planning act would carry
# that answer, so the candidate line says `이월=재수렴`.
NC13=20261001-a000001b
mk13n "$NC13"; gh13
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1#1" "종류=implement" "종단 부류=의도된 park"
mkdir -p "$S13_RD/halt"
{ printf '<!-- cc-pipeline-halt v1; 픽스처 -->\n# 중단\n\n**스킬**: implement-unattended\n**분류**: gate-unanswerable\n**스텝**: Step 3 잔여 검증 좌석 실행 — 픽스처\n**좌석 실행 항목**: R1\n'
  printf '**선택지**:\n- `좌석 실행` — 좌석이 R1 의 레시피를 이 호스트에서 돌린다\n<!-- /cc-pipeline-halt v1 -->\n'; } > "$S13_RD/halt/I1#1.md"
NC13_REC="$S13_RD/halt/I1#1.md"
fx_row '중단 답' "세그먼트=I1" "중단 기록=$S13_RD/halt/I1#1.md" "스킬=implement-unattended" "선택지=좌석 실행" \
  "기록 다이제스트=$(sha "$S13_RD/halt/I1#1.md")" "답한 주체=좌석" "근거 종류=좌석 실행" "근거=좌석 실행 — R1 검증됨(통과)"
fx_row 'blocked' "대상=rk" "스코프=cone" "원인=막힘" "사유=마감 초과 — I1" "앵커 세그먼트=I1" "세그먼트=I1" "스테이지=I1"
a13 "$NC13"
check "13 재현: 이월 행 없이 마감 cone 행이 뒤따른 좌석 실행 답은 이월=재수렴 꼬리의 입양후보 줄이 된다" \
  "$(printf '%s\n' "$A13" | sed 1d)" "입양후보${TAB}I1${TAB}$S13_B${TAB}$S13_W${TAB}-${TAB}$S13_H${TAB}이월=재수렴"
# The same answer with no deadline cone row after it is one the halted session
# was to take up: it does not carry.
ND13=20261001-a000001c
mk13n "$ND13"; gh13
fx_row 'stage-result' "세그먼트=I1" "스테이지=I1#1" "종류=implement" "종단 부류=의도된 park"
mkdir -p "$S13_RD/halt"
cp "$NC13_REC" "$S13_RD/halt/I1#1.md"
fx_row '중단 답' "세그먼트=I1" "중단 기록=$S13_RD/halt/I1#1.md" "스킬=implement-unattended" "선택지=좌석 실행" \
  "기록 다이제스트=$(sha "$S13_RD/halt/I1#1.md")" "답한 주체=좌석" "근거 종류=좌석 실행" "근거=좌석 실행 — R1 검증됨(통과)"
a13 "$ND13"
check "13 재현: 마감 cone 행이 없는 좌석 실행 답은 이월=불가 꼬리다" \
  "$(printf '%s\n' "$A13" | sed 1d | cut -f7-)" "이월=불가"
use13 "$SW" "$SB" "$SH"

# 9 — the gate child's modes, called through the helper's own definitions: the
# tokens, the source files' hashes before and after, the stub's arguments, a
# wrong context, and the shapes a value mode refuses.
RKG13="$WORK/rk-gate-defs.sh"
{ printf 'RK_DIR=%q\nTAB=$(printf "\\t")\n' "$ORCH"
  awk '/^rk_gate\(\) \{/,/^}/' "$RK"
  awk '/^rk_num\(\) |^rk_sha40\(\) /' "$RK"
  awk '/^rk_prview_ok\(\) \{/,/^}/' "$RK"
} > "$RKG13"
rkg() { ( . "$RKG13"; rk_gate "$@" ) 2>/dev/null; }
SPM="$BASE/docs/pipeline-run/$S13.plan.md"; SPL="$BASE/docs/pipeline-run/$S13.md"; SPG="$BASE/docs/pipeline-grant/$S13.md"
{ cat "$SPM"; printf '%s\n' "$ROW13"; } > "$WORK/copy13.md"
fsum13() { cat "$SPM" "$SPL" "$HPM" "$BASE/docs/pipeline-run/$H13.md" | shasum -a 256 | cut -d' ' -f1; }
before=$(fsum13); : > "$GH13/log"
check "13 자식: landed 는 착지하지 않은 세그먼트에 미착지 를 낸다" "$(rkg landed "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" I1)" "미착지"
check "13 자식: adopt-check 는 사설 사본에서 통과 를 낸다" "$(rkg adopt-check "$WORK/copy13.md" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" I1 rk "$ROW13")" "통과"
check "13 자식: halt-source 는 열린 답이 없으면 없음 을 낸다" "$(rkg halt-source "$WORK/copy13.md" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" I1)" "없음"
check "13 자식: tip-of 는 원격 팁 40자를 낸다" "$(rkg tip-of "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" "$SW" t/rk "$SB")" "$SH"
check "13 자식: pr-of 는 번호·OPEN·머리를 낸다" "$(rkg pr-of "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" "$SW" t/rk "$SB" "$SH")" "41${TAB}OPEN${TAB}$SH"
check "13 자식: pr-view 는 여섯 칸을 낸다" "$(rkg pr-view "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" 41 t/rk)" \
  "OPEN${TAB}$SB${TAB}$SH${TAB}false${TAB}t${TAB}main"
check "13 자식: 가짜 gh 가 받은 인자가 -R t/rk 를 싣는다" "$(grep -c -e '-R t/rk' "$GH13/log")" "2"
HCOPY="$WORK/hcopy13.md"; { cat "$HPM"; printf '%s\n' "$HROW"; } > "$HCOPY"
HPL="$BASE/docs/pipeline-run/$H13.md"; HPG="$BASE/docs/pipeline-grant/$H13.md"
check "13 자식: halt-source 는 이월할 재수렴 답에 이월 을 낸다" "$(rkg halt-source "$HCOPY" "$H13" "$HRD" "$HPL" "$HPG" "$WORK/rkg.err" I1)" "이월"
mkdir -p "$WORK/elsewhere13"; cp "$SPL" "$WORK/elsewhere13/other.md"
# The source run's ledger is found through the `ledger-path` its run directory
# holds, so a LEDGER in another directory still reaches it. With that file gone,
# or naming a file of another run id, the lookup falls back to the ledger's own
# directory and finds nothing there.
check "13 자식: LEDGER 가 다른 디렉터리여도 adopt-check 는 출처 런의 ledger-path 로 원장을 찾아 통과 를 낸다" \
  "$(rkg adopt-check "$WORK/copy13.md" "$S13" "$SRD" "$WORK/elsewhere13/other.md" "$SPG" "$WORK/rkg.err" I1 rk "$ROW13")" "통과"
check "13 자식: LEDGER 가 다른 디렉터리여도 halt-source 는 출처 런의 ledger-path 로 원장을 찾아 이월 을 낸다" \
  "$(rkg halt-source "$HCOPY" "$H13" "$HRD" "$WORK/elsewhere13/other.md" "$HPG" "$WORK/rkg.err" I1)" "이월"
cp "$SRD/ledger-path" "$WORK/lp13-s.bak"; cp "$HRD/ledger-path" "$WORK/lp13-h.bak"
rm -f "$SRD/ledger-path" "$HRD/ledger-path"
check "13 자식: 출처 런의 ledger-path 가 없고 LEDGER 가 다른 디렉터리면 adopt-check 는 원장없음 이다" \
  "$(rkg adopt-check "$WORK/copy13.md" "$S13" "$SRD" "$WORK/elsewhere13/other.md" "$SPG" "$WORK/rkg.err" I1 rk "$ROW13")" "원장없음"
check "13 자식: 출처 런의 ledger-path 가 없고 LEDGER 가 다른 디렉터리면 halt-source 는 이월 하지 않는다" \
  "$(rkg halt-source "$HCOPY" "$H13" "$HRD" "$WORK/elsewhere13/other.md" "$HPG" "$WORK/rkg.err" I1)" "없음"
# An existing file whose name is not `<source run>.md`, so only the name check refuses it.
cp "$SPL" "$WORK/elsewhere13/20261001-a00000ff.md"
printf '%s\n' "$WORK/elsewhere13/20261001-a00000ff.md" > "$SRD/ledger-path"
printf '%s\n' "$WORK/elsewhere13/20261001-a00000ff.md" > "$HRD/ledger-path"
check "13 자식: 출처 런의 ledger-path 가 다른 런 id 의 꼴이면 adopt-check 는 원장없음 이다" \
  "$(rkg adopt-check "$WORK/copy13.md" "$S13" "$SRD" "$WORK/elsewhere13/other.md" "$SPG" "$WORK/rkg.err" I1 rk "$ROW13")" "원장없음"
check "13 자식: 출처 런의 ledger-path 가 다른 런 id 의 꼴이면 halt-source 는 이월 하지 않는다" \
  "$(rkg halt-source "$HCOPY" "$H13" "$HRD" "$WORK/elsewhere13/other.md" "$HPG" "$WORK/rkg.err" I1)" "없음"
cp "$WORK/lp13-s.bak" "$SRD/ledger-path"; cp "$WORK/lp13-h.bak" "$HRD/ledger-path"
rm -f "$WORK/lp13-s.bak" "$WORK/lp13-h.bak"
check "13 자식: RUN_DIR 을 없는 디렉터리로 넘기면 halt-source 는 이월 하지 않는다" \
  "$(rkg halt-source "$HCOPY" "$H13" "$WORK/no-such-run/$H13" "$HPL" "$HPG" "$WORK/rkg.err" I1)" "불가"
check "13 자식: MANIFEST 를 사설 사본이 아닌 원천 매니페스트로 넘기면 halt-source 는 이월 하지 않는다" \
  "$(rkg halt-source "$HPM" "$H13" "$HRD" "$HPL" "$HPG" "$WORK/rkg.err" I1)" "없음"
mkdir -p "$WORK/landed13"; cp "$SPL" "$WORK/landed13/$S13.md"
printf -- '- `segment` | id=I1 | 상태=머지됨 | 워크트리=%s\n' "$SW" >> "$WORK/landed13/$S13.md"
check "13 자식: 원천 원장 사본에 머지됨 행을 더하면 landed 는 착지됨 이다 (방어 토큰)" \
  "$(rkg landed "$SPM" "$S13" "$SRD" "$WORK/landed13/$S13.md" "$SPG" "$WORK/rkg.err" I1)" "착지됨"
check "13 자식: 자식 호출 앞뒤로 원천 원장과 매니페스트의 해시가 같다" "$(fsum13)" "$before"
gh13 'not a list'
check "13 자식: pr-of 는 모양 밖의 출력을 미상 세 칸으로 바꾼다" "$(rkg pr-of "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" "$SW" t/rk "$SB" "$SH")" "미상${TAB}미상${TAB}미상"
gh13 '' '아무 문자열'
check "13 자식: pr-view 는 모양 밖의 출력을 미상 으로 바꾼다" "$(rkg pr-view "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" 41 t/rk)" "미상"
gh13 '' "$(gh13_view 'OPEN X')"
check "13 자식: pr-view 는 칸에 공백이 든 출력을 미상 으로 바꾼다" "$(rkg pr-view "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" 41 t/rk)" "미상"
gh13
check "13 자식: 모르는 모드는 판정불가 다" "$(rkg no-such-mode "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err")" "판정불가"

# 13 머지 입양 — a source with no design document whose manifest carries a
# `머지 입양` row per segment, and whose ledger carries the obligation the
# planning act issued and the `사후리뷰` row after it. The stub's `pr view <n>`
# answer decides whether the request is still merged at the row's commits.
PLAN13M='{ "steps": [ { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "I2", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1", "I2"] } ] }'
M13M=$(printf 'c%.0s' $(seq 40)); H13M=$(printf 'd%.0s' $(seq 40)); F13M=$(printf 'e%.0s' $(seq 40))
# pr13m <seg> — the pull request number the fixture gives that segment.
pr13m() { case "$1" in I1) printf 7 ;; *) printf 8 ;; esac; }
# mk13m <src> <open|done|merged|doneopen|fulfilpark> <seg[=how]…> — the source
# run, one `머지 입양` row and one obligation per segment; `done` fulfils each
# obligation and ends it `완료`, `merged` fulfils it and ends on `머지됨`,
# `doneopen` ends `완료` with it open, `fulfilpark` fulfils it and ends `park`.
# A segment written `<seg>=<how>` takes that ending instead of the run's.
mk13m() {
  local s="$1" how="$2" a k h rows=''; shift 2
  for a in "$@"; do
    k=${a%%=*}
    rows="$rows$(printf -- '- `머지 입양` | 세그먼트=%s | 대상=rk | PR=%s | 머지 커밋=%s | PR 헤드=%s | 출처 런=-' "$k" "$(pr13m "$k")" "$M13M" "$H13M")
"
  done
  P_DOC='(없음)' P_PLAN="$PLAN13M" P_NOROSTER=1 P_EXTRA="$SEAT_ROW
${rows%
}" mk_prev "$s"
  for a in "$@"; do
    k=${a%%=*}; h=$how
    case "$a" in *=*) h=${a#*=} ;; esac
    fx_row '리뷰 의무' "의무 id=RO-$k" "상태=미이행" "세그먼트=$k" "대상=rk" "머지 커밋=$M13M" "분기점=$F13M" "생성 등급=-"
    fx_row 'segment' "id=$k" "상태=계획됨" "레포=t/rk" "워크트리=$WORK/repo-run-$s-$k" "선행=없음" "리뷰 정책=선리뷰후머지"
    fx_row 'segment' "id=$k" "상태=사후리뷰" "워크트리=$WORK/repo-run-$s-$k"
    case "$h" in
      done)
        fx_row '리뷰 의무' "의무 id=RO-$k" "상태=이행" "세그먼트=$k" "대상=rk" "머지 커밋=$M13M" "분기점=$F13M" "생성 등급=-"
        fx_row 'segment' "id=$k" "상태=완료" "워크트리=$WORK/repo-run-$s-$k" ;;
      merged)
        fx_row '리뷰 의무' "의무 id=RO-$k" "상태=이행" "세그먼트=$k" "대상=rk" "머지 커밋=$M13M" "분기점=$F13M" "생성 등급=-"
        fx_row 'segment' "id=$k" "상태=머지됨" "워크트리=$WORK/repo-run-$s-$k" ;;
      doneopen)
        fx_row 'segment' "id=$k" "상태=완료" "워크트리=$WORK/repo-run-$s-$k" ;;
      fulfilpark)
        fx_row '리뷰 의무' "의무 id=RO-$k" "상태=이행" "세그먼트=$k" "대상=rk" "머지 커밋=$M13M" "분기점=$F13M" "생성 등급=-"
        fx_row 'segment' "id=$k" "상태=park" "워크트리=$WORK/repo-run-$s-$k" ;;
    esac
  done
  seat_end 마감
}
# view13m <merge commit> — the stub's answer to `pr view` of both requests.
view13m() {
  local n
  for n in 7 8; do
    printf '{"state":"MERGED","mergeCommit":{"oid":"%s"},"headRefOid":"%s"}\n' "$1" "$H13M" > "$GH13/view.$n"
  done
}
# md13m — the adopt output's lines about merged requests.
md13m() { printf '%s\n' "$A13" | awk -F'\t' '$1 == "머지입양후보" || ($1 == "입양불가" && $4 ~ /^머지입양/)'; }
S13M=20261001-a00000d1
mk13m "$S13M" open I1
gh13; view13m "$M13M"
a13 "$S13M"
check "13 머지 입양: 리뷰가 열린 머지된 PR 은 머지입양후보 한 줄이다" "$(md13m)" \
  "머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
check "13 머지 입양: 수정 PR 이 없는 세그먼트는 다른 입양불가 줄을 내지 않는다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$1 == "입양불가"')" ""
view13m "$F13M"
a13 "$S13M"
check "13 머지 입양: 머지 커밋이 행과 다르면 머지입양다름 이다" "$(md13m)" "입양불가${TAB}I1${TAB}7${TAB}머지입양다름"
printf '1\n' > "$GH13/rc"
a13 "$S13M"
check "13 머지 입양: PR 을 읽지 못하면 머지입양판독불가 다" "$(md13m)" "입양불가${TAB}I1${TAB}7${TAB}머지입양판독불가"
gh13; view13m "$M13M"
S13M2=20261001-a00000d2
mk13m "$S13M2" done I1
a13 "$S13M2"
check "13 머지 입양: 의무를 이행하고 완료 로 끝난 세그먼트는 줄이 없다" "$(md13m)" ""
# A fix flow that merged its fix ends on `머지됨`, and its fulfilled obligation
# ends the candidacy as a `완료` does.
S13M4=20261001-a00000d4
mk13m "$S13M4" merged I1
a13 "$S13M4"
check "13 머지 입양: 의무를 이행하고 머지됨 으로 끝난 세그먼트는 줄이 없다" "$(md13m)" ""
# The open-obligation count reads the Korean keys whatever awk counts in, so
# a `완료` whose obligation is still open stays a candidate.
S13M5=20261001-a00000d5
mk13m "$S13M5" doneopen I1
a13 "$S13M5"
check "13 머지 입양: 의무가 열린 채 완료 로 끝난 세그먼트는 후보 한 줄이다" "$(md13m)" \
  "머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
# An obligation fulfilled before the fix merged leaves the segment unended when
# its run stopped on a `park`, so the next run still sees it.
S13M6=20261001-a00000d6
mk13m "$S13M6" fulfilpark I1
a13 "$S13M6"
check "13 머지 입양: 의무를 이행했어도 park 로 멈춘 세그먼트는 후보 한 줄이다" "$(md13m)" \
  "머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
# A merge-adopted segment whose fix branch carries a request of its own (9, not
# the row's 7) that fails the fix-branch checks reports that request beside its
# candidate line, while the one with no such request above printed nothing more.
S13M8=20261001-a00000d8
mk13m "$S13M8" open I1
fx_row '원격 판독' "세그먼트=I1" "브랜치=seg/rk-fix-I1" "워크트리 HEAD=$H13M" "원격 팁=$H13M" "PR=9" "PR 상태=CLOSED" "PR HEAD=$H13M"
a13 "$S13M8"
check "13 머지 입양: 자기 수정 PR 이 검사에 걸린 세그먼트는 후보 줄 곁에 그 PR 의 입양불가 줄이 선다" \
  "$(printf '%s\n' "$A13" | awk -F'\t' '$1 == "머지입양후보" || $1 == "입양불가"')" \
  "입양불가${TAB}I1${TAB}9${TAB}PR닫힘
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
# A merge-adopted segment whose fix branch has an open fix pull request (41)
# is paired with that branch only when the source's first review after the
# obligation read the merged request on the adoption line (`입양 줄=예`). The
# new run's gate exempts a paired segment from that check, and its review of
# base...fix branch leaves the merge commit's own changes out, so a source
# whose first review was not on the adoption line (`아니오`), or that never
# reviewed (no `cycle` row), gives the fix branch `머지입양미리뷰` and a
# `머지입양후보` line with no worktree.
# mk13mfix <src> <예|아니오|없음> [how] — that source, with the fix branch
# pushed and its pull request open at the branch's head; `how` is mk13m's
# ending of the merged request (`open` when left out).
mk13mfix() {
  local s="$1" line="$2" w="$WORK/repo-run-$1-I1" b="seg/$1-I1" h
  mk13m "$s" "${3:-open}" I1
  ( cd "$WT" && git worktree add -q -b "$b" "$w" main && cd "$w" && printf '%s\n' "$s" > seg.txt \
      && git add seg.txt && git commit -qm "$s" && git push -q origin "$b" ) >/dev/null 2>&1
  h=$(cd "$w" && git rev-parse HEAD)
  fx_row 'segment' "id=I1" "상태=리뷰중" "워크트리=$w" "브랜치=$b" "PR=41"
  [ "$line" = 없음 ] || fx_row 'cycle' "세그먼트=I1" "리뷰 HEAD=$h" "입양 줄=$line"
  fx_row '원격 판독' "세그먼트=I1" "브랜치=$b" "워크트리 HEAD=$h" "원격 팁=$h" "PR=41" "PR 상태=OPEN" "PR HEAD=$h"
  use13 "$w" "$b" "$h"
}
# mfix13m — the adopt output's lines: a candidate's kind, segment, worktree and
# PR, a refusal's first four cells, and the merged request line whole.
mfix13m() {
  printf '%s\n' "$A13" | awk -F'\t' '
    $1 == "머지입양후보" { print; next }
    $1 == "입양후보" { print $1 "\t" $2 "\t" $4 "\t" $5; next }
    $1 == "입양불가" { print $1 "\t" $2 "\t" $3 "\t" $4 }'
}
SAVE13="$SW $SB $SH"
S13MA=20261001-a00000da
mk13mfix "$S13MA" 예
a13 "$S13MA"
check "13 머지 입양: 첫 사후 리뷰가 입양 줄=예 인 원천의 열린 수정 PR 은 머지입양후보와 짝을 이룬다" "$(mfix13m)" \
  "입양후보${TAB}I1${TAB}$S13_W${TAB}41
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M${TAB}$S13_W"
S13MB=20261001-a00000db
mk13mfix "$S13MB" 아니오
a13 "$S13MB"
check "13 머지 입양: 첫 사후 리뷰가 입양 줄=아니오 인 원천의 수정 브랜치는 머지입양미리뷰 이고 머지입양후보는 짝이 없다" "$(mfix13m)" \
  "입양불가${TAB}I1${TAB}41${TAB}머지입양미리뷰
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
a13 "$S13MB" --auto
check "13 머지 입양: 좌석(--auto)도 입양 줄=아니오 인 원천의 수정 브랜치를 짝짓지 않는다" "$(mfix13m)" \
  "입양불가${TAB}I1${TAB}41${TAB}머지입양미리뷰
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
S13MC=20261001-a00000dc
mk13mfix "$S13MC" 없음
a13 "$S13MC"
check "13 머지 입양: 의무 뒤 cycle 행이 없는 원천의 수정 브랜치도 머지입양미리뷰 다" "$(mfix13m)" \
  "입양불가${TAB}I1${TAB}41${TAB}머지입양미리뷰
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M"
# An obligation the source fulfilled was closed by a review the gate accepted,
# so its fix branch still pairs whatever `입양 줄` the later cycle carries.
S13MD=20261001-a00000dd
mk13mfix "$S13MD" 아니오 fulfilpark
a13 "$S13MD"
check "13 머지 입양: 의무를 이행한 원천의 열린 수정 PR 은 입양 줄=아니오 여도 머지입양후보와 짝을 이룬다" "$(mfix13m)" \
  "입양후보${TAB}I1${TAB}$S13_W${TAB}41
머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M${TAB}$S13_W"
# shellcheck disable=SC2086
use13 $SAVE13
S13M3=20261001-a00000d3
mk13m "$S13M3" open I1 I2
a13 "$S13M3"
check "13 머지 입양: 리뷰가 열린 머지 입양 세그먼트마다 후보 한 줄이다" "$(md13m)" \
  "머지입양후보${TAB}I1${TAB}7${TAB}$M13M${TAB}$H13M
머지입양후보${TAB}I2${TAB}8${TAB}$M13M${TAB}$H13M"
# A person's re-kickoff that takes the merged request over keeps the target's
# `머지` cutpoint and passes; one whose hook check lowered that cutpoint to `PR`
# (the `7.7 절단점` answer with the rewritten target row) fails `입양` here,
# before 7.8 would close the source in favour of a run the driver refuses.
printf '입양 I1\t이어받기 — I1 · PR #7 · 머지됨 · %s\n' "$(printf '%s' "$M13M" | cut -c1-12)" > "$WORK/a13m-take"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' SL_AUTO= SL_ASKED="$WORK/a13m-take" seat_link "$S13M" 20261002-b00000d1
out=$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$S13M.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13m-take")
check "13 머지 입양 사람: 절단점을 그대로 두고 이어받으면 render-manifest 가 0, verify-subset 이 통과하고 머지 입양 행이 하나다" \
  "$SL_RC/$(col "$out" 판정)/$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $2 == "입양" { print $3 }')/$(grep -c '^- `머지 입양` | 세그먼트=I1 |' "$SL_OUT" || true)" "0/통과/통과/1"
grep -E '^- `target`' "$BASE/docs/pipeline-run/$S13M.plan.md" | sed 's/| 절단점=머지 |/| 절단점=PR |/' > "$WORK/targets-13m-pr"
cp "$WORK/a13m-take" "$WORK/a13m-low"; printf '7.7 절단점 rk\tPR\n' >> "$WORK/a13m-low"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' P_GCUT=PR SL_AUTO= SL_ASKED="$WORK/a13m-low" seat_link "$S13M" 20261002-b00000d2 --targets "$WORK/targets-13m-pr"
out=$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$S13M.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13m-low")
check "13 머지 입양 사람: 훅 점검이 절단점을 PR 로 낮춘 초안은 render-manifest 가 0 이고 verify-subset 이 실패한다" \
  "$SL_RC/$(col "$out" 판정)/$(grep -c '| 절단점=PR |' "$SL_OUT" || true)" "0/실패/1"
check "13 머지 입양 사람: 실패한 검사는 입양 하나다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $3 == "실패" { print $2 }')" "입양"
has "13 머지 입양 사람: 입양 검사의 사유가 머지 입양 대상의 절단점을 든다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $2 == "입양" { print $4 }')" "세그먼트 I1 의 머지 입양 대상 rk 의 절단점이 「PR」입니다"
# The source's target row carries no `리뷰 정책 상한`, so a carried blank
# `review-ceiling` row confirmed at `리뷰없음` reaches the draft through `--set`
# and passes the target check; the `입양` check refuses that ceiling on a
# merge-adopted target, as the driver's manifest check would on the run's first
# gate call.
cp "$WORK/a13m-take" "$WORK/a13m-ceil"; printf '5o rk:review-ceiling\t이대로\n' >> "$WORK/a13m-ceil"
blanks "$WORK/blanks-13m-ceil" "t/rk${TAB}review-ceiling${TAB}리뷰없음"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' SL_AUTO= SL_ASKED="$WORK/a13m-ceil" seat_link "$S13M" 20261002-b00000d3 --set 'rk:review-ceiling=리뷰없음'
out=$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$S13M.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13m-ceil" \
  --set 'rk:review-ceiling=리뷰없음' --blank-rows "$WORK/blanks-13m-ceil")
check "13 머지 입양 사람: 빈 상한을 리뷰없음 으로 확정한 초안은 render-manifest 가 0 이고 verify-subset 이 실패한다" \
  "$SL_RC/$(col "$out" 판정)/$(grep -E '^- `target`' "$SL_OUT" | grep -c '| 리뷰 정책 상한=리뷰없음' || true)" "0/실패/1"
check "13 머지 입양 사람: 빈 상한을 리뷰없음 으로 확정한 초안에서 실패한 검사는 입양 하나다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $3 == "실패" { print $2 }')" "입양"
has "13 머지 입양 사람: 입양 검사의 사유가 머지 입양 대상의 리뷰없음 상한을 든다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $2 == "입양" { print $4 }')" "세그먼트 I1 의 머지 입양 대상 rk 의 리뷰 정책 상한이 「리뷰없음」입니다"
# A source with no design document and three implementation steps, I1 and I2
# merge-adopted and I3 left free: I1 fulfilled its obligation and ended
# `완료`, so it derives no candidate and its row is not carried, while I2 is
# taken over. The draft then leaves I1 and I3 without an adoption row, which
# the driver's manifest check refuses, so `입양` fails on both paths here,
# before 7.8 would close the source in favour of a run the driver refuses.
PLAN13M_SAVE=$PLAN13M
PLAN13M='{ "steps": [ { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "I2", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "I3", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1", "I2", "I3"] } ] }'
S13M7=20261001-a00000d7
mk13m "$S13M7" open I1=done I2
PLAN13M=$PLAN13M_SAVE
a13 "$S13M7"
check "13 머지 입양 셋: 의무를 마친 I1 은 줄이 없고 I2 만 후보다" "$(md13m)" \
  "머지입양후보${TAB}I2${TAB}8${TAB}$M13M${TAB}$H13M"
printf '입양 I2\t이어받기 — I2 · PR #8 · 머지됨 · %s\n' "$(printf '%s' "$M13M" | cut -c1-12)" > "$WORK/a13m-two"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' SL_AUTO= SL_ASKED="$WORK/a13m-two" seat_link "$S13M7" 20261002-b00000d4
out=$(rk verify-subset "$SL_OUT" "$BASE/docs/pipeline-run/$S13M7.plan.md" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$WORK/a13m-two")
check "13 머지 입양 셋 사람: 행 없는 구현 단계가 둘인 초안은 render-manifest 가 0 이고 verify-subset 이 실패한다" \
  "$SL_RC/$(col "$out" 판정)/$(grep -c '^- `머지 입양`' "$SL_OUT" || true)" "0/실패/1"
check "13 머지 입양 셋 사람: 실패한 검사는 입양 하나다" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $3 == "실패" { print $2 }')" "입양"
has "13 머지 입양 셋 사람: 입양 검사의 사유가 드라이버 매니페스트 검사의 거절을 든다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "검사" && $2 == "입양" { print $4 }')" "입양 행 없는 구현 단계가 2개입니다"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' SL_ASKED= seat_link "$S13M7" 20261002-b00000d5
check "13 머지 입양 셋 좌석: 같은 초안을 좌석 경로도 verify-subset 에서 거절한다" "$SL_RC/$SL_VS" "0/실패"
rm -f "$GH13/view.7" "$GH13/view.8"
unset -f pr13m mk13m view13m md13m
unset PLAN13M M13M H13M F13M S13M S13M2 S13M3 S13M4 S13M5 S13M6 S13M7 S13M8 PLAN13M_SAVE
unset CC_REMOTE_GH

# ---------------------------------------------------------------------------
# 16. 강제 표면 승인 — 입양되는 세그먼트의 승인이 새 런으로 이어지는가
# ---------------------------------------------------------------------------
# The adopted branch adds `CLAUDE.md`, an instruction file the classifier
# names, so the kickoff listing of the branch holds one `승인 가능` line. An
# approval of it rides the previous manifest (copied byte for byte) or the
# previous ledger (rewritten as a manifest row with `근거=이월 <run> 원장
# <line>`), and a person's `승인 <sha256>` answer adds a `근거=킥오프 확인`
# row. Section 13's fixture helpers build each source.
export CC_REMOTE_GH="$WORK/bin/gh"
# mksa <src> — a worktree on seg/<src>-I1 whose commit adds seg.txt and
# CLAUDE.md, pushed; leaves "<worktree> <branch> <head>" in MKSA.
mksa() {
  local w="$WORK/repo-run-$1-I1" b="seg/$1-I1"
  ( cd "$WT" && git worktree add -q -b "$b" "$w" main && cd "$w" && printf '%s\n' "$1" > seg.txt \
      && printf '# 지침 %s\n' "$1" > CLAUDE.md && git add seg.txt CLAUDE.md && git commit -qm "$1" && git push -q origin "$b" ) >/dev/null 2>&1
  MKSA="$w $b $(cd "$w" && git rev-parse HEAD)"
}
# sa_ledger <record> — the gate's writes for a person's `승인` at the shift's
# `강제 표면 승인` stop: the cone `blocked` row naming the record, the
# approval row, and the `중단 답` row last. SA_APPROVED replaces the approved
# entry; SA_NOANSWER leaves out the answer row.
sa_ledger() {
  local rec="$1" dig
  mkdir -p "$(dirname "$rec")"
  printf '# 교대 정지\n\n**분류**: gate-unanswerable\n**스텝**: 교대 정지 — 강제 표면 승인\n' > "$rec"
  dig=$(sha "$rec")
  fx_row 'blocked' "대상=rk" "스코프=cone" "원인=막힘" "앵커 세그먼트=I1" "자리=강제 표면 승인" "중단 기록=$rec" "기록 다이제스트=$dig" "사유=픽스처"
  fx_row '강제 표면 승인' "세그먼트=I1" "브랜치=$S13_B" "경로=CLAUDE.md" "분류=지침파일" "베이스 항목=없음" \
    "승인 항목=${SA_APPROVED:-$SAEH}" "근거=교대 정지 승인" "중단 기록=$rec" "기록 다이제스트=$dig" "승인 프레임=F1"
  [ -n "${SA_NOANSWER:-}" ] || fx_row '중단 답' "세그먼트=I1" "중단 기록=$rec" "스킬=autopilot" "선택지=승인" "답한 주체=사람" \
    "승인 프레임=F1" "기록 다이제스트=$dig" "근거=픽스처"
}
# under14 <draft> — the `## 인가` lines right under its `세그먼트 입양` row
# that are `강제 표면 승인` rows.
under14() {
  awk '/^## / { sec = $0; inb = 0; next }
       sec == "## 인가" && /^- `세그먼트 입양`/ { inb = 1; next }
       sec == "## 인가" && inb && /^- `강제 표면 승인`/ { print; next }
       { inb = 0 }' "$1"
}
# note14 <verdict> — the render's notice line for CLAUDE.md, counted in sl.rerr.
note14() { grep -c -x -F "강제 표면 승인 알림${TAB}$1${TAB}I1${TAB}CLAUDE.md" "$WORK/sl.rerr" || true; }
# take14 <file> — the person's `이어받기` answer for the current S13_* source.
take14() { printf '입양 I1\t이어받기 — I1 · PR #41 · %s · %s\n' "$S13_B" "$(printf '%s' "$S13_H" | cut -c1-12)" > "$1"; }
# v14 <label> <want> <draft> <src> <asked> [args…] — verify-subset over that
# source; on 실패 the failed list must name 강제표면.
v14() {
  local label="$1" want="$2" d="$3" s="$4" a="$5" o; shift 5
  o=$(rk verify-subset "$d" "$BASE/docs/pipeline-run/$s.plan.md" --expect-sha256 "$(sha "$BASE/docs/pipeline-run/$s.plan.md")" \
        --expect-grant-sha256 "$(sha "$BASE/docs/pipeline-grant/$s.md")" --asked "$a" "$@")
  check "16: $label" "$(col "$o" 판정)" "$want"
  if [ "$want" = 실패 ]; then has "16: $label — 실패한 검사에 강제표면 이 있다" "$(col "$o" 판정 3)" "강제표면"; fi
}

# The ledger source: a person approved CLAUDE.md at the shift's stop.
L14=20261001-a0000021
mksa "$L14"; K13_REUSE="$MKSA" mk13 "$L14"; gh13
LW=$S13_W; LB=$S13_B; LH=$S13_H
SAEH=$(cd "$LW" && git ls-tree HEAD -- CLAUDE.md | awk '{ print $1 " " $3 }')
sa_ledger "$S13_RD/halt/shift/I1-1.md"
LLN=$(lineof13 '- `강제 표면 승인` | ' "$L14")
ROWL="- \`강제 표면 승인\` | 세그먼트=I1 | 브랜치=$LB | 경로=CLAUDE.md | 분류=지침파일 | 베이스 항목=없음 | 승인 항목=$SAEH | 근거=이월 $L14 원장 $LLN"
bash "$ORCH/enforcement-surface-screen.sh" --between "$LW" refs/remotes/origin/main "$LH" > "$WORK/sa14.list" 2>/dev/null
check "16 픽스처: 목록 도구가 CLAUDE.md 를 승인 가능 한 줄로 낸다" \
  "$(cat "$WORK/sa14.list")" "CLAUDE.md${TAB}지침파일${TAB}없음${TAB}$SAEH${TAB}승인 가능"
LSHA=$(sha "$WORK/sa14.list")

# 9 — a run that ended right after the person's `승인` is adopted by the seat.
a13 "$L14" --auto
check "16 좌석: 승인 답 직후 끝난 런의 세그먼트는 --auto 입양 후보다" "$(why13)" "후보"

# 2 — the person's path: the ledger row becomes a manifest row under the adoption row.
take14 "$WORK/a14-take"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-take" seat_link "$L14" 20261003-c0000001
HD14="$WORK/hd14.md"; cp "$SL_OUT" "$HD14"
check "16 사람: render-manifest 와 verify-subset 이 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "16 사람: 원장 승인 행이 근거=이월 <런> 원장 <줄> 의 행으로 입양 행 바로 아래에 온다" "$(under14 "$HD14")" "$ROWL"
check "16 사람: 그 행이 초안 전체에 한 줄뿐이다" "$(grep -c '^- `강제 표면 승인`' "$HD14")" "1"
check "16 사람: 바이트가 같은 이월 행은 이어받음 알림 한 줄을 낸다" "$(note14 이어받음)" "1"
mf_check "$HD14"; rc=$?
check "16 사람: 승인 행을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
[ "$rc" = 0 ] || tail -1 "$WORK/check.err" >&2

# 3 — the seat's path carries the same row.
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$L14" 20261003-c0000002
SD14="$WORK/sd14.md"; cp "$SL_OUT" "$SD14"
check "16 좌석: render-manifest --auto 와 verify-subset --auto 가 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "16 좌석: --auto 도 같은 이월 행을 입양 행 바로 아래에 쓴다" "$(under14 "$SD14")" "$ROWL"
check "16 좌석: 승인 답 직후 끝난 런을 다시 킥오프한 초안에 그 세그먼트의 입양 행이 있다" \
  "$(grep -c "^- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$LB | 워크트리=$LW | 출처 런=$L14 | PR=41$" "$SD14" || true)" "1"
mf_check "$SD14"; rc=$?
check "16 좌석: 좌석 초안이 check_manifest 를 통과한다" "$rc" "0"

# 5 — verify-subset refuses a row only the draft holds, a changed row and a row
# away from its adoption row.
: > "$WORK/a14-none"
v14 "좌석 초안은 --auto 에서 통과한다" 통과 "$SD14" "$L14" "$WORK/a14-none" --auto
EXTRA14="- \`강제 표면 승인\` | 세그먼트=I1 | 브랜치=$LB | 경로=sub/CLAUDE.md | 분류=지침파일 | 베이스 항목=없음 | 승인 항목=$SAEH | 근거=킥오프 확인"
RE_ROW="$ROWL" RE_X="$EXTRA14" awk '{ print } $0 == ENVIRON["RE_ROW"] { print ENVIRON["RE_X"] }' "$SD14" > "$WORK/sd14-extra.md"
v14 "초안에만 있는 승인 행은 실패한다" 실패 "$WORK/sd14-extra.md" "$L14" "$WORK/a14-none" --auto
RE_ROW="$ROWL" awk '$0 == ENVIRON["RE_ROW"] { sub(/ 원장 [0-9]+$/, " 원장 1") } { print }' "$SD14" > "$WORK/sd14-line.md"
v14 "원장 줄 번호를 바꾼 승인 행은 실패한다" 실패 "$WORK/sd14-line.md" "$L14" "$WORK/a14-none" --auto
RE_ROW="$ROWL" awk '$0 == ENVIRON["RE_ROW"] { next } { print } $0 == "## 요소" { print ENVIRON["RE_ROW"] }' "$SD14" > "$WORK/sd14-away.md"
v14 "## 인가 밖으로 옮긴 승인 행은 실패한다" 실패 "$WORK/sd14-away.md" "$L14" "$WORK/a14-none" --auto
grep -v '^- `강제 표면 승인`' "$SD14" > "$WORK/sd14-drop.md"
v14 "이어 나를 승인 행을 뺀 초안은 실패한다" 실패 "$WORK/sd14-drop.md" "$L14" "$WORK/a14-none" --auto

# 12 — the seat never asks: a `강제 표면` key under --auto is refused by both.
printf '강제 표면 I1\t승인 %s\n' "$LSHA" > "$WORK/a14-seatkey"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="$WORK/a14-seatkey" seat_link "$L14" 20261003-c0000003
check "16 좌석: --asked 에 강제 표면 키가 있으면 render-manifest --auto 가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
has "16 좌석: 그 거부 사유가 강제 표면 키를 이름한다" "$(cat "$WORK/sl.rerr")" "강제 표면 키"
v14 "좌석에서 --asked 에 강제 표면 키가 있으면 실패한다" 실패 "$SD14" "$L14" "$WORK/a14-seatkey" --auto

# 7 — the private copy the adoption check reads carries no approval row.
RAM14="$WORK/rk-adopt-defs.sh"
awk '/^rk_adopt_manifest\(\) \{/,/^}/' "$RK" > "$RAM14"
( . "$RAM14"; MANIFEST="$HD14" rk_adopt_manifest "$ROW13" "$WORK/copy14.md" )
check "16: 입양 검사용 사본에는 강제 표면 승인 행이 없다" \
  "$(grep -c '^- `강제 표면 승인`' "$WORK/copy14.md" || true)/$(grep -c '^- `세그먼트 입양`' "$WORK/copy14.md" || true)" "0/1"

# 6 — a segment that is not adopted carries nothing.
printf '입양 I1\t다시 하기 — I1 · PR #41\n' > "$WORK/a14-redo"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-redo" seat_link "$L14" 20261003-c0000004
check "16 사람: 다시 하기 답이면 입양 행도 승인 행도 없고 검증을 통과한다" \
  "$SL_RC/$SL_VS/$(grep -c -e '^- `세그먼트 입양`' -e '^- `강제 표면 승인`' "$SL_OUT" || true)" "0/통과/0"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$L14" 20261003-c0000005 --no-adopt
check "16 좌석: --no-adopt 초안에는 승인 행이 없다" "$SL_RC/$SL_VS/$(grep -c '^- `강제 표면 승인`' "$SL_OUT" || true)" "0/통과/0"
check "16 좌석: 입양하지 않으면 승인 알림도 없다" "$(grep -c '^강제 표면 승인 알림' "$WORK/sl.rerr" || true)" "0"

# 8 and 13 — a person's new answer: a hash of another listing is refused, the
# hash of this one writes a `킥오프 확인` row that replaces the carried one.
{ cat "$WORK/a14-take"; printf '강제 표면 I1\t승인 %s\n' 0000000000000000000000000000000000000000000000000000000000000000; } > "$WORK/a14-badsha"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-badsha" seat_link "$L14" 20261003-c0000006
check "16 사람: 보여 준 목록과 sha256 이 다른 승인 답은 렌더가 거부한다" "$( [ "$SL_RC" != 0 ] && echo 거부)" "거부"
has "16 사람: 그 거부 사유가 목록이 다르다고 말한다" "$(cat "$WORK/sl.rerr")" "질문 때 보인 것과 다릅니다"
{ cat "$WORK/a14-take"; printf '강제 표면 I1\t승인 %s\n' "$LSHA"; } > "$WORK/a14-ok"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-ok" seat_link "$L14" 20261003-c0000007
ROWK="- \`강제 표면 승인\` | 세그먼트=I1 | 브랜치=$LB | 경로=CLAUDE.md | 분류=지침파일 | 베이스 항목=없음 | 승인 항목=$SAEH | 근거=킥오프 확인"
check "16 사람: 목록 해시가 맞는 승인 답은 render-manifest 와 verify-subset 을 통과한다" "$SL_RC/$SL_VS" "0/통과"
check "16 사람: 새로 답한 행이 같은 경로의 이월 행을 대신한다" "$(under14 "$SL_OUT")" "$ROWK"
check "16 사람: 새 답의 행에는 이어받음 알림이 없다" "$(grep -c '^강제 표면 승인 알림' "$WORK/sl.rerr" || true)" "0"
mf_check "$SL_OUT"; rc=$?
check "16 사람: 새 답의 행을 실은 초안이 check_manifest 를 통과한다" "$rc" "0"
v14 "새 답의 행을 실은 초안에서 그 답을 빼면 실패한다" 실패 "$SL_OUT" "$L14" "$WORK/a14-take"
{ cat "$WORK/a14-ok"; printf '강제 표면 I9\t승인 %s\n' "$LSHA"; } > "$WORK/a14-other"
v14 "입양 행이 없는 세그먼트의 강제 표면 키는 실패한다" 실패 "$SL_OUT" "$L14" "$WORK/a14-other"

# 10 — a ledger row whose `중단 답` never landed is not carried.
N14=20261001-a0000022
mksa "$N14"; K13_REUSE="$MKSA" mk13 "$N14"; gh13
SA_NOANSWER=1 sa_ledger "$S13_RD/halt/shift/I1-1.md"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$N14" 20261003-c0000008
check "16 좌석: 중단 답이 없는 원장 승인 행은 옮겨지지 않는다" \
  "$SL_RC/$SL_VS/$(grep -c '^- `세그먼트 입양`' "$SL_OUT" || true)/$(grep -c '^- `강제 표면 승인`' "$SL_OUT" || true)" "0/통과/1/0"

# 4 and 11 — the branch end is not the approved bytes: the row is carried and
# the notice says 내용 다름, as the gate's own verdict function says.
D14=20261001-a0000023
mksa "$D14"; K13_REUSE="$MKSA" mk13 "$D14"; gh13
DEH=$(cd "$S13_W" && git ls-tree HEAD -- CLAUDE.md | awk '{ print $1 " " $3 }')
SA_APPROVED="100644 $HEXA40" sa_ledger "$S13_RD/halt/shift/I1-1.md"
DLN=$(lineof13 '- `강제 표면 승인` | ' "$D14")
ROWD="- \`강제 표면 승인\` | 세그먼트=I1 | 브랜치=$S13_B | 경로=CLAUDE.md | 분류=지침파일 | 베이스 항목=없음 | 승인 항목=100644 $HEXA40 | 근거=이월 $D14 원장 $DLN"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$D14" 20261003-c0000009
check "16 좌석: 브랜치 항목이 승인과 다르면 행은 이어지고 검증을 통과한다" "$SL_RC/$SL_VS/$(under14 "$SL_OUT")" "0/통과/$ROWD"
check "16 좌석: 그때 알림은 내용 다름 이다" "$(note14 '내용 다름')/$(note14 이어받음)" "1/0"
GV14=$( ( CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY; . "$GATE_SH" >/dev/null 2>&1; set +e
          gate_surface_path_verdict CLAUDE.md "$DEH" 없음 없음 "$ROWD" ) 2>/dev/null )
check "16: 같은 입력의 게이트 판정 함수도 승인 가능/내용 다름 이다" "$GV14" "승인 가능${TAB}내용 다름"
RKS14="$WORK/rk-sa-defs.sh"
{ printf 'RK_DIR=%q\nTAB=$(printf "\\t")\n' "$ORCH"; awk '/^rk_gate\(\) \{/,/^}/' "$RK"; } > "$RKS14"
check "16 자식: sa-verdict 는 게이트 판정 함수의 출력을 그대로 낸다" \
  "$( ( . "$RKS14"; rk_gate sa-verdict "$SPM" "$S13" "$SRD" "$SPL" "$SPG" "$WORK/rkg.err" CLAUDE.md "$DEH" 없음 없음 "$ROWD" ) 2>/dev/null )" "$GV14"

# 4 — only the base end moved: it now holds a CLAUDE.md of its own, so the path
# is changed on both sides; the row is still carried and the notice says 내용 다름.
use13 "$LW" "$LB" "$LH"
OLDMAIN=$(cd "$WT" && git rev-parse refs/remotes/origin/main)
NEWMAIN=$(cd "$LW" && blob=$(printf '# 베이스 지침\n' | git hash-object -w --stdin) \
  && tree=$(printf '100644 blob %s\tCLAUDE.md\n' "$blob" | git mktree) \
  && git commit-tree "$tree" -p "$OLDMAIN" -m base)
( cd "$WT" && git update-ref refs/remotes/origin/main "$NEWMAIN" )
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_ASKED="" seat_link "$L14" 20261003-c0000010
check "16 좌석: 베이스 쪽만 바뀌어도 행은 이어지고 검증을 통과한다" "$SL_RC/$SL_VS/$(under14 "$SL_OUT")" "0/통과/$ROWL"
check "16 좌석: 그때 알림은 내용 다름 이다 (베이스 쪽)" "$(note14 '내용 다름')/$(note14 이어받음)" "1/0"
( cd "$WT" && git update-ref refs/remotes/origin/main "$OLDMAIN" )

# 1 — a source that adopted the segment itself: its manifest row is copied byte
# for byte under the new adoption row.
M14=20261001-a0000024
ROWM="- \`강제 표면 승인\` | 세그먼트=I1 | 브랜치=$LB | 경로=CLAUDE.md | 분류=지침파일 | 베이스 항목=없음 | 승인 항목=$SAEH | 근거=킥오프 확인"
P_EXTRA="$SEAT_ROW
- \`세그먼트 입양\` | 세그먼트=I1 | 브랜치=$LB | 워크트리=$LW | 출처 런=$L14 | PR=41
$ROWM" K13_REUSE="$LW $LB $LH" mk13 "$M14"; gh13
mf_check "$BASE/docs/pipeline-run/$M14.plan.md"; rc=$?
check "16 연쇄: 승인 행을 가진 원천 매니페스트가 check_manifest 를 통과한다 (픽스처)" "$rc" "0"
take14 "$WORK/a14-mtake"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-mtake" seat_link "$M14" 20261003-c0000011
check "16 연쇄: 이전 매니페스트의 승인 행이 새 입양 행 바로 아래로 바이트 그대로 옮겨진다" "$SL_RC/$SL_VS/$(under14 "$SL_OUT")" "0/통과/$ROWM"
check "16 연쇄: 그 행의 알림은 이어받음 이다" "$(note14 이어받음)" "1"
mf_check "$SL_OUT"; rc=$?
check "16 연쇄: 그 초안이 check_manifest 를 통과한다" "$rc" "0"
{ cat "$WORK/a14-mtake"; printf '강제 표면 I1\t승인 %s\n' "$LSHA"; } > "$WORK/a14-mnew"
SL_DOC="$DOC13" SL_DOCSHA="$DOC13SHA" SL_AUTO= SL_ASKED="$WORK/a14-mnew" seat_link "$M14" 20261003-c0000012
check "16 연쇄: 새로 답한 행이 같은 경로의 매니페스트 행보다 앞선다 (한 줄만 남는다)" \
  "$SL_RC/$SL_VS/$(under14 "$SL_OUT" | grep -c . || true)/$(grep -c '^강제 표면 승인 알림' "$WORK/sl.rerr" || true)" "0/통과/1/0"
unset CC_REMOTE_GH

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
