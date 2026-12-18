#!/usr/bin/env bash
# lint-autoadopt-vocabulary: self-skip
# Test the autopilot kickoff's adoption of a previous run's segments
# (orchestrator/rekick.sh adopt, and the render and verify-subset paths that
# carry an adopted segment and its enforcement-surface approvals onward).
#
# The sources here share one fixture repository and accumulate in it: later
# cases read the ledgers and worktrees earlier ones left, and the planning act
# behind `adopt` walks every ledger of a document. They run in a file of their
# own, so the reader's other cases (scripts/test-rekick.sh) build their sources
# in a repository of their own. The helpers both files call are in
# tests/fixtures/rekick/common.sh.
#
# This file carries forbidden auto-adoption class literals on purpose (they are
# the question case), hence the self-skip line above.
#
# The session id is a fixture value and is never printed.
#
# Usage: bash scripts/test-rekick-adopt.sh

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
KAT0='2026-10-01T00:00:00Z'
DL0='2030-01-01T09:00:00+09:00'

# The consent row of a source the seat may carry on, as the reader suite writes it.
SEAT_ROW='- `재킥오프` | 연쇄 상한=3 | 길이=PT48H0M0S | 사유=픽스처'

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
# The gate's adoption check walks every manifest under `$BASE/docs/pipeline-run/`,
# so each source a group of sub-cases leaves there slows every later call. A
# group whose assertions read no other group's source runs on a BASE of its own:
# a copy of the fixture repository as it stands here, one copy per group. The
# groups that read the sources an earlier group made share the repository above.
# base13 <name> moves REPO, WT, CG and BASE to a fresh copy; hub13 moves them
# back to the shared one.
cp -R "$REPO" "$WORK/repo-seed13"
HUB13="$REPO $WT $CG $BASE"
base13() {
  REPO="$WORK/repo-$1"
  cp -R "$WORK/repo-seed13" "$REPO"
  WT=$(cd "$REPO" && git rev-parse --show-toplevel)
  CG=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir)
  BASE="$WT"
}
hub13() {
  read -r REPO WT CG BASE <<EOF
$HUB13
EOF
}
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

# Variants of the ledger and of the document, each on a source of its own that
# no other group reads, on a BASE of their own.
base13 x13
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
hub13

# A last row of `park`: the seat leaves it, a person is asked with its cause.
# The person's and the seat's paths below render from it, on the shared BASE.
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
# A park with no cause row, and a park after a merge: nothing reads these again.
base13 q13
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
hub13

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
# without that row it stays done and says why I1 is not taken over. The group
# reads only the two sources it makes, on a BASE of its own.
base13 f13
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
# Only a head that moved changes the line: the person reviews the pull request
# or closes it and does the segment again, since a new kickoff would refuse the
# same head.
NH13=20261001-a00000f1
K13_NOANCHOR=1 mk13 "$NH13"
fx_row 'segment' "id=I1" "상태=완료" "워크트리=$S13_W" "브랜치=$S13_B" "커밋=$S13_H" "PR=41"
fx_row '원격 판독' "세그먼트=I1" "브랜치=$S13_B" "워크트리 HEAD=$S13_H" "원격 팁=$S13_H" "PR=41" "PR 상태=OPEN" "PR HEAD=$(printf '%040d' 7)"
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
OUT=$(rk_as "s-$NH13" detect --arg '다시')
check "13 완료 런: PR 머리가 앵커와 다르면 판정은 완료다" "$(col "$OUT" 판정)" "완료"
check "13 완료 런: HEAD불일치 사유 줄은 PR 을 리뷰해 머지하거나 닫고 다시 하라고 든다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 41)은 이어받지 않습니다(HEAD불일치) — 그 PR 을 직접 리뷰해 머지하거나, PR 을 닫고 의도를 적어 새 킥오프로 그 세그먼트를 다시 하세요")" "1"
hasnt "13 완료 런: HEAD불일치 사유 줄은 새 킥오프 입양을 들지 않는다" "$OUT" "새 킥오프에서 입양하세요"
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
hub13
use13 "$SW" "$SB" "$SH"

# A sliced document whose slices end at different cutpoints: I1 at merge, I2
# and I3 at the pull request. Left untaken, the planning act of a new run
# brings in I2's open pull request as done, so 4b marks I2 alone — a `완료`
# carrying `PR` and `커밋` on a `절단점: PR` slice — and the person's second
# answer to it is to leave it. I1 (cutpoint 머지) and I3 (no `PR`) carry no
# cell. The stub answers I2's branch and pull request from files of their own.
# The planning act reads every ledger of this group's document, so the group's
# sources share one BASE, and no other group reads them.
base13 pr13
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
hub13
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
# `이월=불가`. The two runs of the chain share a BASE no other group reads.
base13 c13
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
hub13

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
# anchor no longer carries. Leaves S13_W, S13_B, S13_H and S13_RD. The group
# reads only the sources it makes, on a BASE of its own.
base13 n13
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
# A done run whose pull-request-less segment moved on the remote has no pull
# request to review: the line says to do the segment again.
NX13=20261001-a000001f
mk13n "$NX13"
fx_row 'segment' "id=I1" "상태=완료" "워크트리=$S13_W" "브랜치=$S13_B" "커밋=$S13_H"
fx_row '원격 판독' "세그먼트=I1" "브랜치=$S13_B" "워크트리 HEAD=$S13_H" "원격 팁=$(printf '%040d' 7)" "PR=없음" "PR 상태=없음" "PR HEAD=없음"
fx_row '종료 절' "id=C1" "상태=충족" "근거=픽스처"
OUT=$(rk_as "s-$NX13" detect --arg '다시')
check "13 완료 런: PR 없는 세그먼트의 원격 팁이 다르면 판정은 완료다" "$(col "$OUT" 판정)" "완료"
check "13 완료 런: PR 없는 HEAD불일치 사유 줄은 새 킥오프로 다시 하라고 든다" \
  "$(printf '%s\n' "$OUT" | grep -c -x -F "고지${TAB}이전 런의 머지되지 않은 작업(I1 PR 없음)은 이어받지 않습니다(HEAD불일치) — 의도를 적어 새 킥오프로 그 세그먼트를 다시 하세요")" "1"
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
hub13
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
# answer decides whether the request is still merged at the row's commits. The
# group reads only the sources it makes, on a BASE of its own.
base13 m13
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
# Its manifest carries `설계 문서 전체 sha256: (해당 없음)` as a real manifest
# with no document does, so the seat path's grant block matches the draft.
PLAN13M_SAVE=$PLAN13M
PLAN13M='{ "steps": [ { "id": "I1", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "I2", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "I3", "skill": "implement", "summary": "구현", "depends_on": [] }, { "id": "R1", "skill": "review", "summary": "리뷰", "depends_on": ["I1", "I2", "I3"] } ] }'
S13M7=20261001-a00000d7
P_DOCSHA='(해당 없음)' mk13m "$S13M7" open I1=done I2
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
check "13 머지 입양 셋 좌석: 실패한 검사는 입양 하나다" "$SL_VSN" "입양"
SL_DOC='(없음)' SL_DOCSHA='(해당 없음)' SL_ASKED= seat_link "$S13M7" 20261002-b00000d6 --no-adopt
check "13 머지 입양 셋 좌석: 입양 없이 다시 그린 --no-adopt 초안은 통과한다" "$SL_RC/$SL_VS/$(grep -c -e '^- `머지 입양`' -e '^- `세그먼트 입양`' "$SL_OUT" || true)" "0/통과/0"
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
# row. Section 13's fixture helpers build each source, on a BASE of the
# section's own; the paths of section 13's first source stay where they were.
base13 sa16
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
hub13


printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
