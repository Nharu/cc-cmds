#!/usr/bin/env bash
# lint-autoadopt-vocabulary: self-skip
# Test the autopilot kickoff's defaults reader (orchestrator/kickoff-defaults.sh).
#
# WHAT THIS SUITE IS FOR. The helper sits between a file a person wrote weeks
# ago and a manifest the run cannot change once frozen, and it fails silently in
# both directions: a value it lets through that the manifest check refuses is a
# hard stop at freeze time, and a value it refuses that the check accepts is a
# question the person answers again for nothing. So beyond each key's grammar
# this suite holds the helper to the driver's own vocabulary and checks — it
# sources run.sh for the cutpoint, review-policy and judgment-class literals and
# for `check_manifest`, and gate.sh for the cost-figure grammar — rather than to
# a copy of them written here.
#
# This file carries forbidden auto-adoption class literals on purpose (they are
# the refusal cases), hence the self-skip line above.
#
# Every helper call goes through `kd`, which strips `CC_PIPELINE_RUN_ID`: this
# suite runs inside implementation stages that inherit the pipeline variables,
# and the helper refuses outright there. Exactly one case calls it with the
# variable set, to assert that refusal.
#
# The helper runs under the same interpreter as this file (`$BASH`), so running
# the suite with another bash runs the helper with it too.
#
# Usage: bash scripts/test-kickoff-defaults.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
HELPER="$ORCH/kickoff-defaults.sh"
DRIVER="$ORCH/run.sh"
GATE_SH="$ORCH/gate.sh"
SKILL="$repo_root/plugins/cc-cmds/skills/autopilot/SKILL.md"
# 5a–5p 의 경계 문단은 상주 본문이 아니라 이 참조 파일에 있다.
BOUNDARIES="$repo_root/plugins/cc-cmds/skills/autopilot/references/boundaries.md"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-kickoff-defaults-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# The helper's private copies go under this suite's own temporary directory, so
# the census of leftover copies below counts this suite's calls only and not
# those of another suite running the same helper at the same time.
TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
export TMPDIR

passed=0
failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# The host's own defaults and the pipeline's variables must not leak in: the
# first would make results depend on the machine, the second would make every
# call a refusal. The banner channel is off for the whole process.
for v in $(compgen -e | grep -E '^(CC_CMDS_AUTOPILOT_DEFAULT|CC_PIPELINE_)' || true); do
  unset "$v"
done
# The pipeline names again, in the one spelling the meta suite's leak census
# looks for in every suite that runs or sources the gate family — this one
# sources the gate and the driver in child shells.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The gate's run-open branch starts the dashboard server; nothing here stops it.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
HOME="$WORK/home"; mkdir -p "$HOME"
export HOME
unset XDG_CONFIG_HOME
# The helper judges `plugin-allow` against the session's account directory, so
# that directory is a fixture too: without this every case would read the host
# account's plugins.
CLAUDE_CONFIG_DIR="$WORK/claude"; mkdir -p "$CLAUDE_CONFIG_DIR"
export CLAUDE_CONFIG_DIR
TZ=Asia/Seoul
export TZ

NOW=1790000000   # 2026-09-21T23:13:20+09:00
F="$WORK/defaults"

kd() { env -u CC_PIPELINE_RUN_ID "$BASH" "$HELPER" "$@"; }
# kf <file content> [helper args…] — run against a fixture file.
kf() {
  local content="$1"; shift
  printf '%s\n' "$content" > "$F"
  CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" kd --now "$NOW" "$@"
}
# st <output> <key> [nth] — `적용`, or the reason token of a `무시` row, or `없음`.
st() {
  printf '%s\n' "$1" | awk -F'\t' -v k="$2" -v n="${3:-1}" '
    ($1 == "적용" || $1 == "무시") && $3 == k { c++; if (c == n) { print ($1 == "적용" ? "적용" : $6); f = 1; exit } }
    END { if (!f) print "없음" }'
}
# col <output> <key> <column> — that column of the first row for the key.
col() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" -v c="$3" '($1 == "적용" || $1 == "무시") && $3 == k { print $c; exit }'; }
rows() { printf '%s\n' "$1" | awk -F'\t' '$1 == "적용" || $1 == "무시"' | grep -c . || true; }
T='--target Nharu/cc-cmds'

# ---------------------------------------------------------------------------
# 종료 코드와 출력 모양
# ---------------------------------------------------------------------------
out=$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" $T 2>/dev/null); rc=$?
check "파이프라인 런 안에서는 3 으로 거부한다" "$rc" "3"
check "거부할 때 stdout 은 비어 있다" "$out" ""
out=$(kd --now "$NOW" 2>/dev/null); rc=$?
check "--target 이 없으면 2" "$rc" "2"
check "용법 오류일 때 stdout 은 비어 있다" "$out" ""
check "모르는 인자는 2" "$(kd $T --bogus >/dev/null 2>&1; echo $?)" "2"

out=$(kf 'ladder-rungs = 4
nope = 1' $T)
check "첫 줄이 머리 줄이다" "$(printf '%s\n' "$out" | sed -n 1p)" "cc-kickoff-defaults v1"
check "원천 행은 네 칸" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print NF}')" "4"
check "적용 행은 일곱 칸" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용"{print NF; exit}')" "7"
check "무시 행은 일곱 칸" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="무시"{print NF; exit}')" "7"

# ---------------------------------------------------------------------------
# 원천 행
# ---------------------------------------------------------------------------
want_sha=$(shasum -a 256 "$F" 2>/dev/null | awk '{print $1}')
[ -n "$want_sha" ] || want_sha=$(sha256sum "$F" | awk '{print $1}')
check "원천 행의 sha256 이 파일 전체 해시다" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $3}')" "$want_sha"
out=$(CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS=2 CC_CMDS_AUTOPILOT_DEFAULT_COST_CEILING=bogus \
      CC_CMDS_AUTOPILOT_DEFAULT_TYPO=1 CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off kd --now "$NOW" $T)
check "읽은 환경변수 수는 런 단위 키 변수(유효·무효)만 센다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $4}')" "2"
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$WORK/absent" kd --now "$NOW" $T)
check "파일이 없으면 원천 없음" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $2"|"$3}')" "없음|-"
check "파일이 없으면 행 0" "$(rows "$out")" "0"

# ---------------------------------------------------------------------------
# 경로
# ---------------------------------------------------------------------------
mkdir -p "$HOME/.config/cc-cmds" "$WORK/xdg/cc-cmds"
printf 'ladder-rungs = 4\n' > "$HOME/.config/cc-cmds/autopilot-defaults"
printf 'ladder-rungs = 2\n' > "$WORK/xdg/cc-cmds/autopilot-defaults"
out=$(kd --now "$NOW" $T)
check "XDG_CONFIG_HOME 이 없으면 \$HOME/.config 아래" "$(col "$out" ladder-rungs 4)" "4"
out=$(XDG_CONFIG_HOME="$WORK/xdg" kd --now "$NOW" $T)
check "XDG_CONFIG_HOME 이 있으면 그 아래" "$(col "$out" ladder-rungs 4)" "2"
out=$(XDG_CONFIG_HOME="rel/xdg" kd --now "$NOW" $T)
check "상대 XDG_CONFIG_HOME 은 원천 해석불가" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $2}')" "해석불가"
check "해석불가면 행 0" "$(rows "$out")" "0"
rm -f "$HOME/.config/cc-cmds/autopilot-defaults"

# ---------------------------------------------------------------------------
# 문법
# ---------------------------------------------------------------------------
out=$(kf '
# 주석
  ladder-rungs   =   4
[Nharu/cc-cmds]
act-allow = 형태=gh pr | 사유=a=b
no equals here' $T)
check "빈 줄·주석·양끝 공백" "$(st "$out" ladder-rungs)" "적용"
check "첫 = 에서만 가르고 값 안의 = 는 보존한다" "$(col "$out" act-allow 4)" "형태=gh pr | 사유=a=b"
check "= 없는 줄은 그 줄만 문법 오류" "$(st "$out" -)" "문법 오류"
check "문법 오류 행의 출처가 줄 번호다" "$(col "$out" - 5)" "파일:6"
printf 'ladder-rungs = 2\r\n[Nharu/cc-cmds]\r\ncutpoint = 머지\r\n' > "$F"
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" kd --now "$NOW" $T)
check "CRLF 의 CR 을 떼고 읽는다" "$(st "$out" ladder-rungs)|$(st "$out" cutpoint)" "적용|적용"
out=$(kf "$(printf 'cost-ceiling = 5\t0')" $T)
check "값의 TAB 은 문법 오류" "$(st "$out" cost-ceiling)" "문법 오류"
MARK="$WORK/marker"
out=$(kf "roster-model = \$(touch $MARK)
[Nharu/cc-cmds]
cutpoint = \`touch $MARK\`" $T)
if [ -e "$MARK" ]; then bad "파일은 셸로 실행되지 않는다" "표지 파일이 생겼다"; else ok "파일의 \$(…) 값이 실행되지 않는다"; fi
check "그 값은 어휘 밖으로 무시된다" "$(st "$out" roster-model)" "어휘 밖"

# ---------------------------------------------------------------------------
# 범위
# ---------------------------------------------------------------------------
out=$(kf 'cutpoint = 머지
bogus-key = 1
[Nharu/cc-cmds]
ladder-rungs = 4
[Other/repo]
garbage line
cutpoint = 엉터리' $T)
check "레포 키가 구획 앞이면 자리 틀림" "$(st "$out" cutpoint)" "자리 틀림"
check "런 키가 구획 안이면 자리 틀림" "$(st "$out" ladder-rungs)" "자리 틀림"
check "모르는 키" "$(st "$out" bogus-key)" "모르는 키"
check "대상이 아닌 구획은 행이 없다" "$(printf '%s\n' "$out" | grep -c 'Other/repo\|garbage\|엉터리' || true)" "0"

# ---------------------------------------------------------------------------
# 이름 지은 거부
# ---------------------------------------------------------------------------
out=$(kf 'termination = 커밋
launch = 지금
defer = 1
notify = 0
[Nharu/cc-cmds]
apply-command = make deploy
apply-radius = 레포' $T)
for k in termination launch defer notify apply-command apply-radius; do
  check "이름 지은 거부: $k" "$(st "$out" "$k")" "이름 지은 거부"
done
check "termination 의 문면" "$(col "$out" termination 7)" "종료 지점은 런마다 묻습니다"
check "notify 의 문면" "$(col "$out" notify 7)" "배너는 CC_CMDS_AUTOPILOT_NOTIFY 로만 끕니다"

# ---------------------------------------------------------------------------
# 중복
# ---------------------------------------------------------------------------
out=$(kf 'ladder-rungs = 4
ladder-rungs = 2
auto-adopt = 판단 부류=문서-신선도 | 상한=3 | 심각도 상한=minor | 사유=a
auto-adopt = 판단 부류=문서-신선도 | 상한=1 | 심각도 상한=trivial | 사유=b
[Nharu/cc-cmds]
act-allow = 형태=gh pr | 사유=a
act-allow = 형태=gh pr | 사유=b' $T)
check "스칼라 두 번: 앞엣것 중복" "$(st "$out" ladder-rungs 1)" "중복"
check "스칼라 두 번: 뒤엣것 중복" "$(st "$out" ladder-rungs 2)" "중복"
check "같은 판단 부류 두 번: 앞엣것 적용" "$(st "$out" auto-adopt 1)" "적용"
check "같은 판단 부류 두 번: 뒤엣것만 중복" "$(st "$out" auto-adopt 2)" "중복"
check "같은 형태 두 번: 앞엣것 적용" "$(st "$out" act-allow 1)" "적용"
check "같은 형태 두 번: 뒤엣것만 중복" "$(st "$out" act-allow 2)" "중복"

# 슬러그 대조 — Step 2 가 쓰는 `<owner>/<name>` 철자와 구획 머리의 흔한 변형.
out=$(kf '[nharu/CC-CMDS]
cutpoint = 머지' $T)
check "대소문자만 다른 구획 머리가 대상과 맞는다" "$(st "$out" cutpoint)" "적용"
check "적용 범위는 --target 철자다" "$(col "$out" cutpoint 2)" "Nharu/cc-cmds"
out=$(kf '[Nharu/cc-cmds.git]
cutpoint = 머지' $T)
check "끝 .git 이 붙은 구획 머리가 대상과 맞는다" "$(st "$out" cutpoint)" "적용"
out=$(kf '[Nharu/cc-cmds]
cutpoint = 머지
[NHARU/cc-cmds]
terminal-cap = 3' $T)
check "대소문자만 다른 구획 둘: 앞 구획 중복" "$(st "$out" cutpoint)" "중복"
check "대소문자만 다른 구획 둘: 뒤 구획 중복" "$(st "$out" terminal-cap)" "중복"

# ---------------------------------------------------------------------------
# 키별 검증
# ---------------------------------------------------------------------------
# kv <scope run|repo> <key> <value> → the status token
kv() {
  local body
  if [ "$1" = "run" ]; then body="$2 = $3"; else body="[Nharu/cc-cmds]
cutpoint = 머지
$2 = $3"; fi
  st "$(kf "$body" $T)" "$2"
}
expect() {   # expect <scope> <key> <want> <values…>
  local sc="$1" k="$2" want="$3" v; shift 3
  for v in "$@"; do check "$k '$v' → $want" "$(kv "$sc" "$k" "$v")" "$want"; done
}
expect run ladder-rungs 적용 4 2
expect run ladder-rungs '어휘 밖' 3
expect run stagnation-bound 적용 6 없음
expect run stagnation-bound '형식 오류' 0 -1 06
expect run cost-ceiling 적용 120 .5 50.5 없음
expect run cost-ceiling '형식 오류' 0 00 5. '$50' 1e3
expect run roster-model 적용 opus
expect run roster-model '어휘 밖' gpt
expect run decision-confirm 적용 자동 수동
expect run decision-confirm '어휘 밖' 켬 auto
expect run roster-model.verification 적용 sonnet
expect run roster-model.Verification '모르는 키' sonnet
expect run roster-model.a_b '모르는 키' sonnet
check "cutpoint 머지 수락" "$(st "$(kf '[Nharu/cc-cmds]
cutpoint = 머지' $T)" cutpoint)" "적용"
check "cutpoint 표시형은 표시형" "$(st "$(kf '[Nharu/cc-cmds]
cutpoint = 머지 후 후속 착수' $T)" cutpoint)" "표시형"
check "cutpoint bogus 는 어휘 밖" "$(st "$(kf '[Nharu/cc-cmds]
cutpoint = bogus' $T)" cutpoint)" "어휘 밖"
expect repo review-ceiling 적용 선리뷰후머지 선머지후리뷰
expect repo review-ceiling '어휘 밖' 아무거나
expect repo terminal-cap 적용 3 없음
expect repo terminal-cap '형식 오류' 0 x
expect repo dev-ids 적용 'aws-profile:dev' 'aws-account:123456789012, dir:/srv/x' 'kube-context:k,host:h,domain:d' 없음
expect repo dev-ids '형식 오류' 'aws-account:12345' 'aws-account:1234567890ab' 'dir:relative/path' 'aws-acct:dev' 'aws-profile' 'host:' 'host:a,' \
  'host:a | 리뷰 정책 상한=리뷰없음' 'host:`a`' 'host: a'
expect repo deploy-triggers 적용 'workflow:deploy.yml' 'jenkins-job:x, argv:bash scripts/deploy.sh' 없음
expect repo deploy-triggers '형식 오류' 'release' 'deploy:release' 'workflow:' 'argv:x | 실행 워크트리=/tmp/other'
# 대상 행은 | 로 갈리므로 원소 안의 | 는 확정 뒤 별개 필드가 된다 — 거부 문면이 매니페스트
# 검사와 같은 사유인지까지 본다.
check "| 를 품은 식별자 원소의 거부 사유는 매니페스트 검사의 사유 꼬리와 같다" \
  "$(col "$(kf '[Nharu/cc-cmds]
dev-ids = host:a | 리뷰 정책 상한=리뷰없음' $T)" dev-ids 7)" \
  "dev 식별자 원소 'host:a | 리뷰 정책 상한=리뷰없음' 에 | 나 백틱이 있습니다 — 대상 행의 필드 구분자라 다른 필드로 읽힙니다"
out=$(kf '[Nharu/cc-cmds]
cutpoint = 머지
dev-ids = aws-profile:dev ,  host:h' $T)
check "식별자 목록의 적용 값은 다듬은 원소를 쉼표로 잇는다" "$(col "$out" dev-ids 4)" "aws-profile:dev,host:h"
check "식별자 거부 사유는 매니페스트 검사의 사유 꼬리와 같다" \
  "$(col "$(kf '[Nharu/cc-cmds]
dev-ids = aws-account:1234' $T)" dev-ids 7)" "aws-account '1234' 가 12자리가 아닙니다"
expect repo act-allow 적용 '형태=gh pr | 사유=리뷰'
expect repo act-allow '형식 오류' '형태=gh pr | 사유=a | 인터뷰 기록=x' '형태=bash | 사유=a' '형태=a|b | 사유=c' '사유=a | 형태=gh pr' '형태=gh pr | 사유='
expect run auto-adopt 적용 '판단 부류=감사-발견 | 상한=없음 | 심각도 상한=major | 사유=a'
expect run auto-adopt '금지 부류' '판단 부류=팀-구성 | 상한=1 | 심각도 상한=minor | 사유=a'
# 사람만 답하는 부류도 금지 목록 소속이라 같은 사유로 무시된다 — 어휘 루프가 아니라
# 이 줄이 그 이름을 직접 부른다(부류가 목록에서 빠지면 루프는 조용히 적용으로 바뀐다).
expect run auto-adopt '금지 부류' '판단 부류=사람-결정 | 상한=1 | 심각도 상한=minor | 사유=a'
expect run auto-adopt '어휘 밖' '판단 부류=없는부류 | 상한=1 | 심각도 상한=minor | 사유=a' '판단 부류=감사-발견 | 상한=1 | 심각도 상한=huge | 사유=a'
expect run auto-adopt '형식 오류' '상한=1 | 판단 부류=감사-발견 | 심각도 상한=minor | 사유=a' '판단 부류=감사-발견 | 상한=1 | 심각도 상한=minor'

# 공백 변형 — 목록 키는 바이트 그대로 얼려지므로, 매니페스트 검사·게이트·대조기가
# 그 철자로 읽지 못할 값은 사람 앞에서 거부된다. 필드 끝 공백은 셋 다 깎으므로 받는다.
expect repo act-allow '형식 오류' '형태= gh pr | 사유=a' '형태=gh  pr view | 사유=a' '형태=  | 사유=a'
expect repo act-allow 적용 '형태=gh pr  | 사유=a' ' 형태=gh pr | 사유=a'
expect run auto-adopt '형식 오류' '판단 부류= 감사-발견 | 상한=1 | 심각도 상한=minor | 사유=a' \
  '판단 부류=감사-발견 | 상한= 1 | 심각도 상한=minor | 사유=a' \
  '판단 부류=감사-발견 | 상한=1 | 심각도 상한= minor | 사유=a' \
  '판단 부류=감사-발견 | 상한=1 | 심각도 상한=minor | 사유= a'
expect run auto-adopt 적용 '판단 부류=감사-발견  | 상한=1 | 심각도 상한=minor | 사유=a'
check "공백 변형 형태 거부 사유" "$(col "$(kf '[Nharu/cc-cmds]
act-allow = 형태= gh pr | 사유=a' $T)" act-allow 7)" "형태 는 = 바로 뒤에 공백 없이 낱말 사이를 한 칸으로 씁니다 — 대조기가 이 철자 그대로 비교합니다"

# 새 형식 행 — 표면·도달(·짝 정리)을 적은 행은 매니페스트 검사와 같은 함수로 거른다.
expect repo act-allow 적용 '형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=a' \
  '형태=gh release create | 표면=외부상태변경 | 도달=prod | 짝 정리=gh release delete v1 | 사유=a' \
  '형태=bash /opt/x/publish.sh | 표면=트리밖쓰기 | 도달=dev | 짝 정리=bash /opt/x/unpublish.sh | 사유=a' \
  '형태=npm run deploy | 표면=외부상태변경 | 도달=배포트리거 | 사유=a'
pair_long="짝 정리=/bin/echo $(printf 'a%.0s' $(seq 1 200))"
expect repo act-allow '형식 오류' \
  '형태=gh release create | 표면=외부상태변경 | 사유=a' \
  '형태=gh release create | 도달=dev | 짝 정리=/bin/true | 사유=a' \
  '형태=gh release create | 짝 정리=/bin/true | 사유=a' \
  '형태=gh release create | 표면=쓰기 | 도달=dev | 사유=a' \
  '형태=gh release create | 표면=외부상태변경 | 도달=staging | 사유=a' \
  '형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=gh  release delete | 사유=a' \
  '형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=gh release delete;x | 사유=a' \
  '형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=bash scripts/undo.sh | 사유=a' \
  "형태=gh release create | 표면=외부상태변경 | 도달=dev | $pair_long | 사유=a" \
  '형태=bash -c | 표면=외부상태변경 | 도달=dev | 사유=a' \
  '형태=python3 -c | 표면=외부상태변경 | 도달=dev | 사유=a' \
  '형태=npm run | 표면=외부상태변경 | 도달=dev | 사유=a' \
  '형태=gh release create | 사유=a | 표면=외부상태변경 | 도달=dev'
check "새 형식 거부 사유는 매니페스트 검사의 사유와 같다" "$(col "$(kf '[Nharu/cc-cmds]
act-allow = 형태=gh release create | 표면=쓰기 | 도달=dev | 사유=a' $T)" act-allow 7)" \
  "표면 값이 어휘 밖입니다: 쓰기 — 허용: 읽기 워크트리쓰기 트리밖쓰기 외부상태변경"
out=$(kf '[Nharu/cc-cmds]
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=gh release delete v1 | 사유=a' $T)
check "새 형식 행은 바이트 그대로 적용된다" "$(col "$out" act-allow 4)" \
  "형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=gh release delete v1 | 사유=a"
case "$(col "$out" act-allow 7)" in
  *'행의 도달 칸(dev)'*'짝 정리 명령 `gh release delete v1`'*) ok "새 형식 행의 효과 줄은 도달 칸과 짝 정리 명령을 적는다" ;;
  *) bad "새 형식 행의 효과 줄은 도달 칸과 짝 정리 명령을 적는다" "$(col "$out" act-allow 7)" ;;
esac
out=$(kf '[Nharu/cc-cmds]
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=a
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=prod | 사유=a' $T)
check "한 범위에 같은 형태를 다른 도달로 두 번: 둘 다 값 충돌" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="무시" && $3=="act-allow" && $6=="값 충돌"' | grep -c . || true)" "2"
out=$(kf '[Nharu/cc-cmds]
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=a
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=b' $T)
check "한 범위에 같은 형태를 사유만 달리 두 번: 뒤엣것만 중복" "$(st "$out" act-allow 2)" "중복"

# 적용된 사전 인가 행을 대조기의 탐침 모드에 그대로 넣으면 그 형태의 행위와 맞는다.
MATCHER="$ORCH/rules/사전-인가-대조.sh"
probe_row() {   # probe_row <applied tail> <argv> → the probe's P= field
  printf -- '- `사전 인가` | %s\n' "$1" > "$WORK/preauth.md"
  GATE_PREAUTH_PROBE=1 GATE_MANIFEST="$WORK/preauth.md" GATE_ARGV="$2" sh "$MATCHER" 2>/dev/null \
    | sed -n 's/^P=\([01]\).*/\1/p'
}
for v in '형태=gh pr | 사유=a' '형태=gh pr  | 사유=a' ' 형태=gh pr | 사유=a'; do
  o=$(kf "[Nharu/cc-cmds]
act-allow = $v" $T)
  check "적용된 사전 인가 '$v' 가 대조기에서 gh pr view 와 맞는다" "$(probe_row "$(col "$o" act-allow 4)" 'gh pr view 1')" "1"
done
check "거부된 공백 변형은 대조기에서도 맞지 않는다 (거부 근거)" "$(probe_row '형태= gh pr | 사유=a' 'gh pr view 1')" "0"

# 대조기는 행위 argv 만 정규화한다(argv0 basename, 뒤의 `-x=y` 낱말 버림). 그 정규화가
# 바꿀 형태는 같은 철자의 행위와도 맞지 않으므로 사람 앞에서 거부한다.
expect repo act-allow '형식 오류' '형태=terraform -chdir=infra apply | 사유=a' '형태=/usr/bin/gh pr | 사유=a' \
  '형태=gh pr --repo=x | 사유=a' '형태=/usr/bin/npm run | 사유=a'
expect repo act-allow 적용 '형태=terraform apply | 사유=a' '형태=git -C dir | 사유=a'
check "정규화가 바꿀 형태의 거부 사유는 대조기가 보는 철자와 그 철자가 여는 범위, 행이 없을 때의 결과를 적는다" "$(col "$(kf '[Nharu/cc-cmds]
act-allow = 형태=terraform -chdir=infra apply | 사유=a' $T)" act-allow 7)" \
  "형태 는 대조기가 보는 철자로 씁니다 — 명령 경로 없이, -x=y 낱말 없이 (대조기가 보는 철자: \`terraform apply\`). 이 철자는 뗀 경로의 모든 값을 열고, 이 철자의 마지막 낱말 앞에 -x=y 낱말이 끼어든 행위는 열지 않으며, 이 낱말들로 시작하는 비파괴 행위는 마지막 낱말 뒤에 무엇이 오든 전부 엽니다. 기기전역 칸은 다릅니다 — 행위를 명령 경로 없이 낱말 그대로 다 적은 행만 판단 없이 열고, 그 밖의 행위는 판단 호출이 행의 형태와 사유에 비추어 열지 정합니다 — 행을 두지 않으면 그 행위는 승인 대기로 갑니다"
check "거부 근거: 형태=terraform -chdir=infra apply 는 같은 철자의 행위와도 맞지 않는다" \
  "$(probe_row '형태=terraform -chdir=infra apply | 사유=a' 'terraform -chdir=infra apply -auto-approve')" "0"
check "거부 근거: 형태=/usr/bin/gh pr 는 같은 철자의 행위와도 맞지 않는다" \
  "$(probe_row '형태=/usr/bin/gh pr | 사유=a' '/usr/bin/gh pr view 1')" "0"
# 안내된 철자는 뗀 경로를 열고, 러너가 아닌 명령이면 그 마지막 낱말 뒤의 `-x=y` 낱말도
# 열지만, 그 앞에 끼어든 `-x=y` 낱말이 있는 행위는 열지 않는다(대조기가 범위 안에서
# 떨어진 낱말을 불일치로 본다). 아래 셋은 모두 러너가 아닌 명령이다.
for p in 'gh pr|/usr/bin/gh pr view 1|1' 'gh pr|gh pr view 1 --repo=o/r|1' \
         'terraform apply|terraform -chdir=infra apply -auto-approve|0'; do
  pf=${p%%|*}; pa=${p#*|}; pw=${pa##*|}; pa=${pa%|*}
  o=$(kf "[Nharu/cc-cmds]
act-allow = 형태=$pf | 사유=a" $T)
  check "안내된 철자 '$pf' 는 적용되고 대조기에서 '$pa' 와 일치 $pw" \
    "$(st "$o" act-allow)|$(probe_row "$(col "$o" act-allow 4)" "$pa")" "적용|$pw"
done

# ---------------------------------------------------------------------------
# 어휘 원천 — 수락·거부가 run.sh 의 리터럴과 맞는다
# ---------------------------------------------------------------------------
lit() { sed -n "s/^readonly $1=\"\\(.*\\)\"\$/\\1/p" "$DRIVER" | sed -n 1p; }
L_CUT=$(lit CUTPOINTS); L_REV=$(lit REVIEW_POLICIES)
L_JC=$(lit JUDGMENT_CLASSES); L_JF=$(lit JUDGMENT_CLASSES_FORBIDDEN)
if [ -z "$L_CUT" ] || [ -z "$L_REV" ] || [ -z "$L_JC" ] || [ -z "$L_JF" ]; then
  bad "어휘 원천" "run.sh 에서 네 리터럴을 읽지 못했다 — 아래가 공허해진다"
else
  ok "run.sh 에서 네 어휘 리터럴을 읽었다"
fi
for c in $L_CUT; do check "어휘 원천: 절단점 $c 수락" "$(st "$(kf "[Nharu/cc-cmds]
cutpoint = $c" $T)" cutpoint)" "적용"; done
for c in $L_REV; do check "어휘 원천: 리뷰 정책 $c 수락" "$(st "$(kf "[Nharu/cc-cmds]
cutpoint = 머지
review-ceiling = $c" $T)" review-ceiling)" "적용"; done
for c in $L_JC; do
  want=적용
  case " $L_JF " in *" $c "*) want='금지 부류' ;; esac
  check "어휘 원천: 판단 부류 $c → $want" "$(kv run auto-adopt "판단 부류=$c | 상한=1 | 심각도 상한=minor | 사유=a")" "$want"
done
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off CC_CMDS_AUTOPILOT_DEFAULT_LADDER=4 kd --now "$NOW" $T)
check "모르는 접두 환경변수는 모르는 환경변수" "$(st "$out" CC_CMDS_AUTOPILOT_DEFAULT_LADDER)" "모르는 환경변수"
check "모르는 환경변수의 값은 읽지 않는다" "$(col "$out" CC_CMDS_AUTOPILOT_DEFAULT_LADDER 4)" ""

# ---------------------------------------------------------------------------
# 비용 문법 표류 — 보조가 받는 값 ⊆ 게이트가 받는 값, 0 은 보조만 거부
# ---------------------------------------------------------------------------
SAMPLES='120 .5 50.5 0 00 0.0 5. $50 1e3 1.2.3 abc 007 -5 1,000 100.25'
gate_accepts=$(CC_ORCH_SOURCE_ONLY=1 CC_GATE_SOURCE_ONLY=1 \
  bash -c 'g="$1"; s="$2"; set --; . "$g" >/dev/null 2>&1; set +e
    command -v gate_cost_figure_ok >/dev/null 2>&1 || { echo NOFN; exit 0; }
    for x in $s; do gate_cost_figure_ok "$x" && printf "%s " "$x"; done' _ "$GATE_SH" "$SAMPLES" 2>/dev/null)
if [ "$gate_accepts" = "NOFN" ] || [ -z "$gate_accepts" ]; then
  bad "비용 문법 표류" "게이트에서 gate_cost_figure_ok 를 들이지 못했다"
else
  drift=''
  for x in $SAMPLES; do
    s=$(kv run cost-ceiling "$x")
    in_gate=0; case " $gate_accepts " in *" $x "*) in_gate=1 ;; esac
    if [ "$s" = "적용" ] && [ "$in_gate" = "0" ]; then drift="$drift $x(보조만 수락)"; fi
    if [ "$s" != "적용" ] && [ "$in_gate" = "1" ]; then
      case "$x" in *[1-9]*) drift="$drift $x(게이트만 수락)" ;; esac
    fi
  done
  check "보조가 받는 비용 값은 게이트도 받고, 갈리는 것은 0 값뿐이다" "$drift" ""
  case " $gate_accepts " in
    *" 0 "*) check "0 은 게이트가 받고 보조는 거부한다" "$(kv run cost-ceiling 0)" "형식 오류" ;;
    *) bad "비용 문법 표류" "게이트가 0 을 거부한다 — 보조의 0 거부 근거가 바뀌었다" ;;
  esac
fi

# ---------------------------------------------------------------------------
# 교차 판정
# ---------------------------------------------------------------------------
out=$(kf '[Nharu/cc-cmds]
cutpoint = PR
review-ceiling = 선리뷰후머지
deploy-triggers = branch:main' $T)
check "절단점 PR + 리뷰 상한 → 불활성" "$(st "$out" review-ceiling)" "불활성"
out=$(kf '[Nharu/cc-cmds]
cutpoint = 커밋
deploy-triggers = branch:main' $T)
check "branch: + 절단점 커밋 → 불활성" "$(st "$out" deploy-triggers)" "불활성"
out=$(kf '[Nharu/cc-cmds]
review-ceiling = 선리뷰후머지
terminal-cap = 3
deploy-triggers = branch:main
apply-probe = make probe' $T)
check "절단점 없음 + 리뷰 상한 → 절단점 미정" "$(st "$out" review-ceiling)" "절단점 미정"
check "절단점 없음 + 말단 상한 → 절단점 미정" "$(st "$out" terminal-cap)" "절단점 미정"
check "절단점 없음 + branch 트리거 → 절단점 미정" "$(st "$out" deploy-triggers)" "절단점 미정"
check "절단점 없음 + 적용 프로브 → 절단점 미정" "$(st "$out" apply-probe)" "절단점 미정"
DEP='[Nharu/cc-cmds]
cutpoint = 배포
review-ceiling = 리뷰없음
apply-probe = make probe
apply-actor = 사람'
out=$(kf "$DEP" $T --apply-actor 파이프라인)
check "리뷰없음 + --apply-actor 파이프라인 → 충돌" "$(st "$out" review-ceiling)" "충돌"
check "apply-actor ≠ --apply-actor → 인터뷰 답과 다름" "$(st "$out" apply-actor)" "인터뷰 답과 다름"
check "그때 apply-probe 는 적용" "$(st "$out" apply-probe)" "적용"
out=$(kf "$DEP" $T --apply-actor 없음)
check "--apply-actor 없음 → apply-probe 인터뷰 답과 다름" "$(st "$out" apply-probe)" "인터뷰 답과 다름"
check "--apply-actor 없음 → apply-actor 인터뷰 답과 다름" "$(st "$out" apply-actor)" "인터뷰 답과 다름"
out=$(kf "$DEP" $T)
check "--apply-actor 인자 없음(5j 미실행) → apply-actor 적용" "$(st "$out" apply-actor)" "적용"
check "--apply-actor 인자 없음 → apply-probe 적용" "$(st "$out" apply-probe)" "적용"
check "--apply-actor 인자 없음 + 사람 → 리뷰없음 적용" "$(st "$out" review-ceiling)" "적용"
out=$(kf '[Nharu/cc-cmds]
cutpoint = 머지
apply-probe = make probe' $T)
check "절단점이 배포가 아니면 적용 키 불활성" "$(st "$out" apply-probe)" "불활성"
out=$(kf '[a/one]
cutpoint = 배포
apply-actor = 사람
[b/two]
cutpoint = 배포' --target a/one --target b/two)
check "배포 대상 둘 → 배포 대상 수" "$(st "$out" apply-actor)" "배포 대상 수"
# apply-probe-codes — `<불필요>/<필요>`, held to the manifest check's own value rule.
# 2 is refused in both places: it is also a shell syntax error's and an I/O
# error's exit code.
for pc in '0/21:적용' '3/0:적용' '125/0:적용' '0/2:형식 오류' '2/0:형식 오류' '2/21:형식 오류' \
          '0/1:형식 오류' '1/0:형식 오류' '0/126:형식 오류' \
          '0/128:형식 오류' '2/2:형식 오류' '0/021:형식 오류' '0:형식 오류' '0/2/3:형식 오류' '/2:형식 오류' 'x/2:형식 오류'; do
  out=$(kf "[Nharu/cc-cmds]
cutpoint = 배포
apply-probe = make probe
apply-probe-codes = ${pc%%:*}" $T)
  check "apply-probe-codes '${pc%%:*}' → ${pc#*:}" "$(st "$out" apply-probe-codes)" "${pc#*:}"
done
out=$(kf '[Nharu/cc-cmds]
cutpoint = 머지
apply-probe-codes = 0/21' $T)
check "절단점이 배포가 아니면 apply-probe-codes 도 불활성" "$(st "$out" apply-probe-codes)" "불활성"
out=$(kf '[Nharu/cc-cmds]
cutpoint = 배포
apply-probe-codes = 0/21' $T --apply-actor 없음)
check "--apply-actor 없음 → apply-probe-codes 인터뷰 답과 다름" "$(st "$out" apply-probe-codes)" "인터뷰 답과 다름"

# ---------------------------------------------------------------------------
# 다중 대상
# ---------------------------------------------------------------------------
out=$(kf '[a/one]
act-allow = 형태=gh pr | 사유=첫째
act-allow = 형태=make lint | 사유=x
[b/two]
act-allow = 형태=gh pr | 사유=둘째' --target a/one --target b/two)
check "두 대상 공통 형태는 한 행으로 적용" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="act-allow"' | grep -c . || true)" "1"
check "그 행은 첫 대상의 사유를 싣는다" "$(col "$out" act-allow 4)" "형태=gh pr | 사유=첫째"
case "$(col "$out" act-allow 7)" in
  *'사유가 대상마다 다릅니다'*) ok "사유가 다르면 고지가 붙는다" ;;
  *) bad "사유가 다르면 고지가 붙는다" "$(col "$out" act-allow 7)" ;;
esac
check "한쪽에만 있는 형태는 일부 대상만" "$(st "$out" act-allow 2)" "일부 대상만"
out=$(kf '[a/one]
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=같음
[b/two]
act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=prod | 사유=같음' --target a/one --target b/two)
check "새 형식: 도달만 다른 두 대상 공통 형태는 첫 대상의 행 하나" "$(col "$out" act-allow 4)" \
  "형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=같음"
case "$(col "$out" act-allow 7)" in
  *'표면·도달·짝 정리·사유 가운데 대상마다 다른 칸이 있습니다'*) ok "새 형식: 사유가 같아도 도달이 다르면 고지가 붙는다" ;;
  *) bad "새 형식: 사유가 같아도 도달이 다르면 고지가 붙는다" "$(col "$out" act-allow 7)" ;;
esac

# ---------------------------------------------------------------------------
# 런 전체 act-allow — 첫 구획 머리 앞의 행은 모든 대상에 적용되고, 같은 형태의
# 구획 행과는 같은 범위 안 규칙을 넓혀 접거나 둘 다 버린다.
# ---------------------------------------------------------------------------
# aa_n <output> <적용|무시> [reason token] — act-allow rows of that kind.
aa_n() {
  printf '%s\n' "$1" | awk -F'\t' -v t="$2" -v r="${3:-}" \
    '$1 == t && $3 == "act-allow" && (r == "" || $6 == r)' | grep -c . || true
}
AA_GF='act-allow = 형태=git fetch | 사유=베이스 갱신'
AA_RD='act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=dev | 사유=a'
AA_RP='act-allow = 형태=gh release create | 표면=외부상태변경 | 도달=prod | 사유=a'

out=$(kf "$AA_GF" $T)
check "런 전체 act-allow 한 줄은 적용된다" "$(st "$out" act-allow)" "적용"
check "그 행의 범위 칸은 런, 출처는 파일:1" "$(col "$out" act-allow 2)|$(col "$out" act-allow 5)" "런|파일:1"
case "$(col "$out" act-allow 7)" in
  *'(이 런의 모든 대상에 적용)'*) ok "런 전체 act-allow 의 효과 줄은 모든 대상에 적용을 말한다" ;;
  *) bad "런 전체 act-allow 의 효과 줄은 모든 대상에 적용을 말한다" "$(col "$out" act-allow 7)" ;;
esac

out=$(kf "$AA_GF
[Nharu/cc-cmds]
cutpoint = 머지" --target Nharu/cc-remote)
check "구획이 없는 레포의 런에도 런 전체 act-allow 가 적용된다" "$(st "$out" act-allow)|$(col "$out" act-allow 2)" "적용|런"

out=$(kf "$AA_GF
[Nharu/cc-cmds]
$AA_GF" $T)
check "런 전체 행과 같은 구획 행: 적용 행 하나, 범위 런" "$(aa_n "$out" 적용)|$(col "$out" act-allow 2)" "1|런"
check "접힌 구획 행은 행을 내지 않는다" "$(aa_n "$out" 무시)|$(rows "$out")" "0|1"
case "$(col "$out" act-allow 7)" in
  *'레포 구획(Nharu/cc-cmds 파일:3)의 같은 형태 행을 이 행 하나로 접었습니다') ok "접힌 출처를 효과 줄 끝에 적는다" ;;
  *) bad "접힌 출처를 효과 줄 끝에 적는다" "$(col "$out" act-allow 7)" ;;
esac

out=$(kf "$AA_GF
[Nharu/cc-cmds]
act-allow = 형태=git fetch | 사유=다른 사유" $T)
check "사유만 다른 구획 행도 접히고 런 전체 행의 사유를 쓴다" "$(aa_n "$out" 적용)|$(col "$out" act-allow 4)" "1|형태=git fetch | 사유=베이스 갱신"
case "$(col "$out" act-allow 7)" in
  *'접었습니다 — 사유가 다른 행은 런 전체 행의 사유를 씁니다') ok "사유가 다르면 접힘 덧말에 고지가 붙는다" ;;
  *) bad "사유가 다르면 접힘 덧말에 고지가 붙는다" "$(col "$out" act-allow 7)" ;;
esac

out=$(kf "$AA_RD
[Nharu/cc-cmds]
$AA_RP" $T)
check "도달만 다른 런 전체·구획 행은 둘 다 범위 충돌" "$(aa_n "$out" 무시 '범위 충돌')|$(aa_n "$out" 적용)" "2|0"
check "범위 충돌 문면은 상대 출처와 5p 재질문을 말한다 (런 전체 행)" "$(col "$out" act-allow 7)" \
  "같은 형태의 행이 Nharu/cc-cmds 파일:3 에 다른 표면·도달·짝 정리로 있습니다 — 런 전체 행과 레포 구획 행을 모두 쓰지 않고 5p 에서 다시 묻습니다"
check "범위 충돌 문면 (구획 행)" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="무시" && $3=="act-allow" && $5=="파일:3" { print $7 }')" \
  "같은 형태의 행이 런 전체 파일:1 에 다른 표면·도달·짝 정리로 있습니다 — 런 전체 행과 레포 구획 행을 모두 쓰지 않고 5p 에서 다시 묻습니다"

out=$(kf "act-allow = 형태=gh release create | 사유=a
[Nharu/cc-cmds]
$AA_RD" $T)
check "옛 형식 런 전체 행과 새 형식 구획 행은 범위 충돌" "$(aa_n "$out" 무시 '범위 충돌')|$(aa_n "$out" 적용)" "2|0"

out=$(kf "$AA_GF" $T)
check "런 전체 act-allow 는 더는 자리 틀림이 아니다" "$(aa_n "$out" 무시 '자리 틀림')" "0"
check "레포 구획 act-allow 는 여전히 자리 틀림 없이 적용" "$(kv repo act-allow '형태=gh pr | 사유=리뷰')" "적용"

out=$(kf "$AA_GF" --target a/one --target b/two)
check "여러 대상: 런 전체 행만 있으면 적용 하나, 일부 대상만 없음" \
  "$(aa_n "$out" 적용)|$(aa_n "$out" 무시 '일부 대상만')" "1|0"

out=$(kf "$AA_GF
[a/one]
$AA_GF" --target a/one --target b/two)
check "여러 대상: 런 전체 행 + 한 구획 같은 행 → 적용 하나(범위 런), 일부 대상만 없음" \
  "$(aa_n "$out" 적용)|$(col "$out" act-allow 2)|$(aa_n "$out" 무시 '일부 대상만')" "1|런|0"
case "$(col "$out" act-allow 7)" in
  *'레포 구획(a/one 파일:3)의 같은 형태 행을'*) ok "여러 대상: 접힘 덧말이 접힌 대상을 적는다" ;;
  *) bad "여러 대상: 접힘 덧말이 접힌 대상을 적는다" "$(col "$out" act-allow 7)" ;;
esac

out=$(kf "$AA_RD
[a/one]
$AA_RD
[b/two]
$AA_RP" --target a/one --target b/two)
check "여러 대상: 한 구획이라도 다르면 그 형태의 세 행이 모두 범위 충돌" \
  "$(aa_n "$out" 무시 '범위 충돌')|$(aa_n "$out" 적용)" "3|0"

out=$(kf "$AA_GF
[a/one]
act-allow = 형태=make lint | 사유=x" --target a/one --target b/two)
check "여러 대상: 런 전체 행이 없는 형태가 한 구획에만 있으면 일부 대상만" \
  "$(aa_n "$out" 무시 '일부 대상만')|$(aa_n "$out" 적용)" "1|1"

out=$(kf "$AA_RD
$AA_RP
[Nharu/cc-cmds]
$AA_RD" $T)
check "런 전체 안 값 충돌로 빠진 형태의 구획 행은 지금 규칙대로 적용" \
  "$(st "$out" act-allow 1)|$(st "$out" act-allow 2)|$(st "$out" act-allow 3)" "값 충돌|값 충돌|적용"

# ---------------------------------------------------------------------------
# 환경변수
# ---------------------------------------------------------------------------
out=$(CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS=2 kf 'ladder-rungs = 4' $T)
check "유효 환경변수가 파일을 이긴다 (한 행)" "$(printf '%s\n' "$out" | awk -F'\t' '$3=="ladder-rungs"' | grep -c . || true)" "1"
check "그 행은 환경변수 값이다" "$(col "$out" ladder-rungs 4)|$(col "$out" ladder-rungs 5)" "2|환경:CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS"
out=$(CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS=3 kf 'ladder-rungs = 4' $T)
check "무효 환경변수는 변수 행이 무시" "$(st "$out" ladder-rungs 2)" "어휘 밖"
check "무효 환경변수면 파일 값도 환경변수 무효" "$(st "$out" ladder-rungs 1)" "환경변수 무효"
out=$(CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS= kf 'ladder-rungs = 4' $T)
check "빈 문자열은 미설정" "$(col "$out" ladder-rungs 5)" "파일:1"
out=$(CC_CMDS_AUTOPILOT_DEFAULT_DECISION_CONFIRM=자동 kf 'decision-confirm = 수동' $T)
check "결정 수거 확정 환경변수가 decision-confirm 키에 닿는다" \
  "$(col "$out" decision-confirm 4)|$(col "$out" decision-confirm 5)" "자동|환경:CC_CMDS_AUTOPILOT_DEFAULT_DECISION_CONFIRM"
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off kd --now "$NOW" $T)
check "DEFAULTS_FILE=off → 원천 off" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $2}')" "off"
printf 'ladder-rungs = 4\n' > "$HOME/.config/cc-cmds/autopilot-defaults"
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=rel/path kd --now "$NOW" $T)
check "상대 경로 DEFAULTS_FILE → 원천 해석불가" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="원천"{print $2}')" "해석불가"
check "그 변수는 형식 오류" "$(st "$out" CC_CMDS_AUTOPILOT_DEFAULTS_FILE)" "형식 오류"
check "기본 경로로 물러서지 않는다" "$(st "$out" ladder-rungs)" "없음"
rm -f "$HOME/.config/cc-cmds/autopilot-defaults"

# ---------------------------------------------------------------------------
# 마감 — 문법 갈래, 서울·UTC·뉴욕, 일광절약
# ---------------------------------------------------------------------------
DL_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$'
# `dl` runs inside $(…), so the applied values are collected in a file.
ALL_DL_F="$WORK/applied-deadlines"; : > "$ALL_DL_F"
dl() {   # dl <TZ> <now> <value> → applied value or reason token
  local o
  o=$(TZ="$1" CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off CC_CMDS_AUTOPILOT_DEFAULT_DEADLINE="$3" kd --now "$2" $T)
  if [ "$(st "$o" deadline)" = "적용" ]; then
    col "$o" deadline 4 >> "$ALL_DL_F"
    col "$o" deadline 4
  else
    st "$o" deadline
  fi
}
check "+Nh"            "$(dl Asia/Seoul "$NOW" '+8h')"          "2026-09-22T07:13:20+09:00"
check "+NhMm"          "$(dl Asia/Seoul "$NOW" '+2h30m')"       "2026-09-22T01:43:20+09:00"
check "+Mm"            "$(dl Asia/Seoul "$NOW" '+90m')"         "2026-09-22T00:43:20+09:00"
check "HH:MM 은 다음 도래"  "$(dl Asia/Seoul "$NOW" '07:00')"   "2026-09-22T07:00:00+09:00"
check "+Dd HH:MM"      "$(dl Asia/Seoul "$NOW" '+1d 09:00')"    "2026-09-22T09:00:00+09:00"
check "다음 날 HH:MM"  "$(dl Asia/Seoul "$NOW" '다음 날 09:00')" "2026-09-22T09:00:00+09:00"
check "다음날 HH:MM"   "$(dl Asia/Seoul "$NOW" '다음날 09:00')"  "2026-09-22T09:00:00+09:00"
check "절대값"          "$(dl Asia/Seoul "$NOW" '2026-09-23T09:00:00+09:00')" "2026-09-23T09:00:00+09:00"
check "UTC 의 HH:MM"   "$(dl UTC "$NOW" '10:00')"               "2026-09-22T10:00:00+00:00"
# 2026-10-30T12:00:00-04:00 — 지금은 EDT, 목표는 일광절약이 끝난 뒤의 EST.
NY_NOW=1793376000
check "뉴욕: 지금 EDT·목표 EST 는 -05:00" "$(dl America/New_York "$NY_NOW" '+3d 09:00')" "2026-11-02T09:00:00-05:00"
check "뉴욕: 같은 날은 -04:00" "$(dl America/New_York "$NY_NOW" '18:00')" "2026-10-30T18:00:00-04:00"
# 2027-03-13T12:00:00-05:00 — 다음 날 02:30 은 일광절약 공백 안이다.
GAP_NOW=1804957200
check "공백 시각 → 시각 없음 (다음 날)" "$(dl America/New_York "$GAP_NOW" '다음 날 02:30')" "시각 없음"
check "공백 시각 → 시각 없음 (HH:MM)" "$(dl America/New_York "$GAP_NOW" '02:30')" "시각 없음"
check "과거 절대값 → 과거 시각" "$(dl Asia/Seoul "$NOW" '2020-01-01T00:00:00+09:00')" "과거 시각"
check "오늘 지난 시각 → 과거 시각" "$(dl Asia/Seoul "$NOW" '+0d 09:00')" "과거 시각"
check "+30d 09:00 → 범위 초과" "$(dl Asia/Seoul "$NOW" '+30d 09:00')" "범위 초과"
check "+169h → 범위 초과" "$(dl Asia/Seoul "$NOW" '+169h')" "범위 초과"
check "절대값 Z → 형식 오류" "$(dl Asia/Seoul "$NOW" '2026-09-23T09:00:00Z')" "형식 오류"
check "모르는 형태 → 형식 오류" "$(dl Asia/Seoul "$NOW" 'tomorrow')" "형식 오류"
nonconf=''
ALL_DL=$(cat "$ALL_DL_F")
for v in $ALL_DL; do printf '%s\n' "$v" | grep -E "$DL_RE" >/dev/null || nonconf="$nonconf $v"; done
if [ "$(printf '%s\n' "$ALL_DL" | grep -c . || true)" -lt 10 ]; then bad "마감 정규식" "적용된 마감이 하나도 없다"; else check "모든 적용 마감이 매니페스트 검사의 정규식에 맞는다" "$nonconf" ""; fi
check "--check-deadline 지남" "$(kd --check-deadline 2026-09-21T23:00:00+09:00 --now "$NOW")" "지남"
check "--check-deadline 남음" "$(kd --check-deadline 2026-09-21T23:30:00+09:00 --now "$NOW")" "남음"
check "--check-deadline 은 머리 줄 없이 한 줄" "$(kd --check-deadline 2026-09-21T23:30:00+09:00 --now "$NOW" | grep -c . || true)" "1"
check "--check-deadline 형식이 틀리면 2" "$(kd --check-deadline 2026-09-21T23:30:00Z >/dev/null 2>&1; echo $?)" "2"
check "--check-deadline 도 런 안에서는 3" "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --check-deadline 2026-09-21T23:30:00+09:00 >/dev/null 2>&1; echo $?)" "3"

# ---------------------------------------------------------------------------
# 상대 마감 해석기 — deadline-resolve.sh 로 뽑아낸 뒤에도 같은 절대값을 내고, 길이는
# 「풀린 마감 − 푼 순간」이다. 매니페스트 검사가 같은 산식으로 얼린 길이를 읽는다.
# ---------------------------------------------------------------------------
RESOLVER="$ORCH/deadline-resolve.sh"
rd() { TZ="${2:-Asia/Seoul}" kd --resolve-deadline "$1" --now "${3:-$NOW}"; }
check "--resolve-deadline +8h 는 절대값·종류·길이 네 칸" "$(rd '+8h')" "ok	2026-09-22T07:13:20+09:00	상대	PT8H0M0S"
check "--resolve-deadline 절대값의 길이는 그 시각 − 지금" "$(rd '2026-09-23T09:00:00+09:00')" "ok	2026-09-23T09:00:00+09:00	절대	PT33H46M40S"
check "--resolve-deadline +1d 09:00 의 길이" "$(rd '+1d 09:00' | cut -f4)" "PT9H46M40S"
check "--resolve-deadline 오류는 사유 토큰" "$(rd 'tomorrow' | cut -f1)" "형식 오류"
check "--resolve-deadline 도 런 안에서는 3" "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --resolve-deadline '+8h' >/dev/null 2>&1; echo $?)" "3"
check "--resolve-deadline 은 --target 과 함께 쓰지 않는다" "$(kd --resolve-deadline '+8h' $T >/dev/null 2>&1; echo $?)" "2"
# 뽑아내기 전과 같은 값 — 기본값 화면의 적용 값과 해석기의 둘째 칸이 형태마다 같다.
same_dl=''
for v in '+8h' '+2h30m' '+90m' '07:00' '+1d 09:00' '다음 날 09:00' '2026-09-23T09:00:00+09:00'; do
  a=$(dl Asia/Seoul "$NOW" "$v"); b=$(rd "$v" | cut -f2)
  [ "$a" = "$b" ] || same_dl="$same_dl [$v: ${a}≠$b]"
done
check "해석기가 기본값 화면과 같은 절대값을 낸다" "$same_dl" ""
a=$(dl America/New_York "$NY_NOW" '+3d 09:00'); b=$(rd '+3d 09:00' America/New_York "$NY_NOW" | cut -f2)
check "해석기: 뉴욕 일광절약 경계도 같다" "$b" "$a"
check "해석기: 공백 시각은 시각 없음" "$(rd '02:30' America/New_York "$GAP_NOW" | cut -f1)" "시각 없음"
# 길이 = 풀린 마감 − 푼 순간 — 해석기 자신의 두 함수로 되짚는다.
len_ok=''
for v in '+8h' '07:00' '+1d 09:00' '2026-09-23T09:00:00+09:00'; do
  line=$(rd "$v")
  e=$(bash -c '. "$1"; dr_abs_epoch "$2"' _ "$RESOLVER" "$(printf '%s' "$line" | cut -f2)")
  n=$(bash -c '. "$1"; dr_duration_seconds "$2"' _ "$RESOLVER" "$(printf '%s' "$line" | cut -f4)")
  [ -n "$e" ] && [ -n "$n" ] && [ "$((e - NOW))" = "$n" ] || len_ok="$len_ok [$v]"
done
check "길이가 풀린 마감 − 푼 순간이다" "$len_ok" ""
dr() { bash -c '. "$1"; shift; "$@"' _ "$RESOLVER" "$@"; }
check "dr_abs_epoch 는 Z 를 받는다" "$(dr dr_abs_epoch 2026-09-21T14:13:20Z)" "$NOW"
check "dr_abs_epoch 는 오프셋을 받는다" "$(dr dr_abs_epoch 2026-09-21T23:13:20+09:00)" "$NOW"
check "dr_abs_epoch 는 음의 오프셋을 받는다" "$(dr dr_abs_epoch 2026-09-21T10:13:20-04:00)" "$NOW"
check "dr_abs_epoch 는 형태가 틀리면 1" "$(dr dr_abs_epoch 2026-09-21 >/dev/null 2>&1; echo $?)" "1"
check "dr_duration_seconds PT8H0M0S" "$(dr dr_duration_seconds PT8H0M0S)" "28800"
check "dr_duration_seconds P1DT2H" "$(dr dr_duration_seconds P1DT2H)" "93600"
check "dr_duration_seconds 는 빈 기간을 받지 않는다" "$(dr dr_duration_seconds PT >/dev/null 2>&1; echo $?)" "1"
check "dr_duration_seconds 는 8h 를 받지 않는다" "$(dr dr_duration_seconds 8h >/dev/null 2>&1; echo $?)" "1"
check "dr_add_duration 은 그 오프셋 표기로 되돌린다" "$(dr dr_add_duration 2026-09-21T14:13:20Z PT8H0M0S +09:00)" "2026-09-22T07:13:20+09:00"
check "dr_add_duration 은 TZ 와 무관하다" "$(TZ=America/New_York dr dr_add_duration 2026-09-21T14:13:20Z PT8H0M0S +09:00)" "2026-09-22T07:13:20+09:00"
check "dr_add_duration 음의 오프셋" "$(dr dr_add_duration 2026-10-30T16:00:00Z PT1H0M0S -04:00)" "2026-10-30T13:00:00-04:00"
check "dr_add_duration 은 오프셋 형태가 틀리면 1" "$(dr dr_add_duration 2026-09-21T14:13:20Z PT8H0M0S Z >/dev/null 2>&1; echo $?)" "1"
# 해석기는 기본값을 열지 않는다 — run.sh 가 이 파일을 소싱해도 린트 규칙 1 에 걸리지 않는다.
check "해석기가 기본값 이름을 담지 않는다" "$(grep -cE 'autopilot-defaults|kickoff-defaults\.sh|CC_CMDS_AUTOPILOT_DEFAULT' "$RESOLVER" || true)" "0"
check "해석기를 소싱해도 아무것도 출력하지 않는다" "$(bash -c '. "$1"' _ "$RESOLVER" 2>&1)" ""

# TZ 배관 — 설정되지 않은 TZ 는 설정되지 않은 채 jq 에 닿아야 한다. libc 는 빈 TZ 를
# UTC 로 읽으므로, 빈 값으로 바꿔 넘기면 시스템 zone 이 UTC 가 아닌 호스트에서
# 벽시계 마감이 그만큼 어긋난다. 시스템 zone 이 UTC 인 CI 에서는 두 경우의 시각이
# 같으므로, 시각이 아니라 jq 가 받은 환경을 jq 대역으로 기록해 단언한다. 대역은
# PATH 의 파일이 아니라 내보낸 셸 함수다 — 보조가 들이는 run.sh 가 PATH 앞에
# /usr/bin 을 붙여, 파일 대역은 시스템 jq 에 가려진다. 함수는 PATH 조회보다 먼저다.
JQ_LOG="$WORK/jq-tz.log"
jq_tz_probe() {   # jq_tz_probe <TZ 미설정이면 -> → TZ as jq saw it, one line per call
  : > "$JQ_LOG"
  (
    if [ "$1" = "-" ]; then unset TZ; else TZ="$1"; export TZ; fi
    jq() { printf '%s\n' "${TZ+set:$TZ}" >> "$JQ_LOG"; command jq "$@"; }
    export -f jq
    export JQ_LOG
    CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off CC_CMDS_AUTOPILOT_DEFAULT_DEADLINE='07:00' kd --now "$NOW" $T
  ) > "$WORK/jq-tz.out"
}
jq_tz_probe -
check "TZ 미설정: 마감은 적용된다" "$(st "$(cat "$WORK/jq-tz.out")" deadline)" "적용"
check "TZ 미설정: jq 대역이 한 번 이상 불렸다" "$([ -s "$JQ_LOG" ] && echo 예 || echo 아니오)" "예"
check "TZ 미설정: jq 에 TZ 가 설정되지 않은 채 닿는다" "$(grep -c '^set:' "$JQ_LOG" || true)" "0"
jq_tz_probe America/New_York
check "TZ 설정: jq 에 그 값이 그대로 닿는다" "$(sort -u "$JQ_LOG")" "set:America/New_York"

# ---------------------------------------------------------------------------
# 권한 확대
# ---------------------------------------------------------------------------
wide() { col "$(kf "$1" $T ${3:-})" "$2" 6; }
check "auto-adopt → 1" "$(wide 'auto-adopt = 판단 부류=감사-발견 | 상한=1 | 심각도 상한=minor | 사유=a' auto-adopt)" "1"
check "act-allow → 1" "$(wide '[Nharu/cc-cmds]
act-allow = 형태=gh pr | 사유=a' act-allow)" "1"
check "절단점 push → 1" "$(wide '[Nharu/cc-cmds]
cutpoint = push' cutpoint)" "1"
check "절단점 브랜치 → 0" "$(wide '[Nharu/cc-cmds]
cutpoint = 브랜치' cutpoint)" "0"
check "리뷰 상한 선머지후리뷰 → 1" "$(wide '[Nharu/cc-cmds]
cutpoint = 머지
review-ceiling = 선머지후리뷰' review-ceiling)" "1"
check "리뷰 상한 리뷰없음 → 1" "$(wide '[Nharu/cc-cmds]
cutpoint = 머지
review-ceiling = 리뷰없음' review-ceiling)" "1"
check "리뷰 상한 선리뷰후머지 → 0" "$(wide '[Nharu/cc-cmds]
cutpoint = 머지
review-ceiling = 선리뷰후머지' review-ceiling)" "0"
check "말단 상한 없음 + 절단점 머지 → 1" "$(wide '[Nharu/cc-cmds]
cutpoint = 머지
terminal-cap = 없음' terminal-cap)" "1"
check "말단 상한 없음 + 절단점 PR → 0" "$(wide '[Nharu/cc-cmds]
cutpoint = PR
terminal-cap = 없음' terminal-cap)" "0"
check "말단 상한 3 → 0" "$(wide '[Nharu/cc-cmds]
cutpoint = 머지
terminal-cap = 3' terminal-cap)" "0"
check "apply-actor 파이프라인 → 1" "$(wide '[Nharu/cc-cmds]
cutpoint = 배포
apply-actor = 파이프라인' apply-actor)" "1"
check "apply-actor 사람 → 0" "$(wide '[Nharu/cc-cmds]
cutpoint = 배포
apply-actor = 사람' apply-actor)" "0"
check "decision-confirm 자동 → 1" "$(wide 'decision-confirm = 자동' decision-confirm)" "1"
check "decision-confirm 수동 → 0" "$(wide 'decision-confirm = 수동' decision-confirm)" "0"
check "ladder-rungs → 0" "$(wide 'ladder-rungs = 4' ladder-rungs)" "0"
check "cost-ceiling → 0" "$(wide 'cost-ceiling = 120' cost-ceiling)" "0"
runner() { case "$(col "$(kf "[Nharu/cc-cmds]
act-allow = 형태=$1 | 사유=a" $T)" act-allow 7)" in *'러너 형태'*) echo 예 ;; *) echo 아니오 ;; esac; }
check "형태=npm run 은 러너 형태" "$(runner 'npm run')" "예"
check "형태=go run 은 러너 형태" "$(runner 'go run')" "예"
check "형태=gh pr 은 러너 형태가 아니다" "$(runner 'gh pr')" "아니오"
# 인터프리터 형태는 스크립트 낱말이 실재하고 그 앞이 모두 닫힌 플래그일 때만 완전하다.
# 코드 문자열·모듈·표준 입력, 값을 받는 옵션 뒤의 코드 플래그는 길이와 상관없이 러너다.
for p in 'bash scripts/x.sh|아니오' 'bash -x scripts/x.sh|아니오' 'bash -c x y|예' \
         'python3 -m pip install|예' 'bash /dev/stdin|예' 'sh -s|예' 'node -e|예' \
         'bash -o pipefail -c echo|예' 'python3 -W ignore -c x|예' 'node -r x -e y|예' \
         'bash --norc scripts/x.sh a|예' 'bash scripts/x.sh -c|아니오' \
         'bash +e scripts/x.sh|예' 'bash +e -c x|예'; do
  check "형태=${p%|*} 의 러너 판정" "$(runner "${p%|*}")" "${p#*|}"
done
# 거부 사유가 말하는 대로, 완전한 형태는 기기전역 칸 밖에서 마지막 낱말 뒤에 무엇이
# 오든 그 낱말들로 시작하는 행위를 연다 — 러너의 꼬리도 대조기가 막지 않는다.
match_rc() {   # match_rc <shape> <argv> → the matcher's exit status outside the probe
  printf -- '- `사전 인가` | 형태=%s | 사유=a\n' "$1" > "$WORK/preauth.md"
  env GATE_MARK= GATE_MARK_TRIGGER= GATE_DESTRUCTIVE=0 GATE_REACH_EFF= GATE_PREAUTH_PROBE=0 \
    GATE_KIND=exec GATE_SURFACE=외부상태변경 GATE_ARGV="$2" GATE_MANIFEST="$WORK/preauth.md" \
    sh "$MATCHER" >/dev/null 2>&1
  echo $?
}
for p in 'npm run deploy|npm run deploy --script-shell x' 'make deploy ENV=dev|make deploy ENV=dev ENV=prod' \
         'make deploy ENV=dev|make deploy ENV=dev -- ENV=prod' 'make deploy ENV=prod|make deploy ENV=prod -f x.mk'; do
  check "형태=${p%%|*} 는 '${p#*|}' 를 연다" "$(match_rc "${p%%|*}" "${p#*|}")" "0"
done
# 러너 판정은 대조기의 판정과 같아야 한다 — 같은 형태를 행으로 두고 그 형태 자체를
# 행위로 탐침했을 때, 러너라고 말한 형태만 `형태=완전` 이 아니다.
probe_form() {   # probe_form <shape> → the probe's 형태= field
  printf -- '- `사전 인가` | 형태=%s | 사유=a\n' "$1" > "$WORK/preauth.md"
  GATE_PREAUTH_PROBE=1 GATE_MANIFEST="$WORK/preauth.md" GATE_ARGV="$1" sh "$MATCHER" 2>/dev/null \
    | sed -n 's/^.*형태=\([^ ]*\).*$/\1/p'
}
for s in 'npm run' 'go run' 'gh pr' 'bash scripts/x.sh' 'bash -x scripts/x.sh' 'bash -c x y' \
         'python3 -m pip install' 'bash /dev/stdin' 'sh -s' 'node -e' 'bash -o pipefail -c echo' \
         'python3 -W ignore -c x' 'node -r x -e y' 'bash --norc scripts/x.sh a' 'bash scripts/x.sh -c' \
         'bash +e' 'bash +e -c x' 'bash +e scripts/x.sh'; do
  f=$(probe_form "$s")
  case "$(runner "$s"):$f" in
    예:완전|아니오:러너|아니오:없음|*:) bad "형태=$s 의 러너 판정이 대조기의 형태 판정과 같다" "러너=$(runner "$s") 형태=$f" ;;
    *) ok "형태=$s 의 러너 판정이 대조기의 형태 판정과 같다" ;;
  esac
done
# 판정의 사본은 규칙 함수와 본문 바이트가 같다(함수 이름 줄 다음부터 닫는 중괄호까지).
fn_body() { awk -v n="$2" '$0 ~ "^"n"\\(\\) \\{" { on = 1; next } on && /^}/ { exit } on' "$1"; }
kd_body=$(fn_body "$HELPER" kd_closed_flags_only)
rule_body=$(fn_body "$MATCHER" closed_flags_only)
if [ -n "$kd_body" ] && [ "$kd_body" = "$rule_body" ]; then
  ok "kd_closed_flags_only 의 본문이 규칙의 closed_flags_only 와 바이트로 같다"
else
  bad "kd_closed_flags_only 의 본문이 규칙의 closed_flags_only 와 바이트로 같다" "사본 ${#kd_body}바이트, 규칙 ${#rule_body}바이트"
fi
# 두 낱말을 넘는 러너 형태는 대조기의 러너 갈래가 앞 한두 낱말만 맞추므로 어떤 행위와도
# 맞지 않는다 — 효과 줄이 그렇게 말한다.
for s in 'bash -c x y' 'python3 -m pip install'; do
  case "$(col "$(kf "[Nharu/cc-cmds]
act-allow = 형태=$s | 사유=a" $T)" act-allow 7)" in
    *'러너 형태 — 이 행은 어떤 행위와도 일치하지 않는다'*) ok "형태=$s 의 효과 줄은 어떤 행위와도 맞지 않는다고 말한다" ;;
    *) bad "형태=$s 의 효과 줄은 어떤 행위와도 맞지 않는다고 말한다" "" ;;
  esac
done
eff=$(col "$(kf 'cost-ceiling = 120' $T)" cost-ceiling 7)
check "비용 천장 효과 줄" "$eff" "96 USD 에서 승인을 열고 기다리며, 120 USD 에서 묻지 않고 런을 끝냅니다"
# 게이트는 자동 채택 행을 부류로만 맞추고 두 상한 칸을 읽지 않는다 — 효과 줄이
# 상한을 한도처럼 보이면, 확인 화면에서 좁혀진 답이 집행에서 넓어진다.
eff=$(col "$(kf 'auto-adopt = 판단 부류=감사-발견 | 상한=1 | 심각도 상한=minor | 사유=a' $T)" auto-adopt 7)
check "자동 채택 효과 줄은 상한이 집행되지 않는다고 말한다" "$eff" \
  "감사-발견 부류의 판단을 개수·심각도 제한 없이 사람 없이 채택합니다 — 상한=1 · 심각도 상한=minor 는 매니페스트에 기록만 되고 게이트가 집행하지 않습니다"

# ---------------------------------------------------------------------------
# 매니페스트 성질 — 「적용」 값으로 만든 매니페스트가 check_manifest 를 통과하고,
# 고정 오류 벡터는 보조와 check_manifest·gate_cost_figure_ok 가 모두 거부한다.
# ---------------------------------------------------------------------------
MFW="$WORK/mf"; mkdir -p "$MFW"
MF_REPO="$MFW/repo"; mkdir -p "$MF_REPO"
( cd "$MF_REPO" \
  && git init -q . \
  && git config user.email t@example.invalid \
  && git config user.name T \
  && git commit -q --allow-empty --no-gpg-sign -m init \
  && git branch -M main \
  && git update-ref refs/remotes/origin/main HEAD ) >/dev/null 2>&1
MF_CG=$(cd "$MF_REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
HERE=$(cd "$repo_root" && git rev-parse --show-toplevel 2>/dev/null)

out=$(kf 'ladder-rungs = 2
stagnation-bound = 6
cost-ceiling = 50.5
deadline = +8h
auto-adopt = 판단 부류=감사-발견  | 상한=없음 | 심각도 상한=major | 사유=a
[Nharu/cc-cmds]
cutpoint = 머지
terminal-cap = 없음
dev-ids = aws-profile:dev, aws-account:123456789012, dir:/srv/x
deploy-triggers = branch:release, argv:bash scripts/deploy.sh
act-allow = 형태=gh pr  | 사유=리뷰' $T)
A_AA=$(col "$out" auto-adopt 4); A_PA=$(col "$out" act-allow 4)
[ "$(st "$out" auto-adopt)|$(st "$out" act-allow)" = "적용|적용" ] \
  || bad "매니페스트 성질" "픽스처의 auto-adopt·act-allow 가 적용되지 않았다"
# Every applied list row is frozen as the row Step 6 writes, byte for byte.
MF_ROWS=$(printf -- '- `자동 채택` | %s\n- `사전 인가` | %s' "$A_AA" "$A_PA")
A_CUT=$(col "$out" cutpoint 4); A_CAP=$(col "$out" terminal-cap 4)
A_DEV=$(col "$out" dev-ids 4); A_DEP=$(col "$out" deploy-triggers 4)
A_DL=$(col "$out" deadline 4); A_LAD=$(col "$out" ladder-rungs 4)
A_CC=$(col "$out" cost-ceiling 4); A_SB=$(col "$out" stagnation-bound 4)
if [ -z "$A_CUT$A_DEV$A_DEP$A_DL" ] || [ -z "$MF_CG" ] || [ -z "$HERE" ]; then
  bad "매니페스트 성질" "픽스처를 세우지 못했다 (적용 값 또는 픽스처 레포가 비었다)"
fi

# mf_write <out> <extra target fields> <deadline> <cost ceiling> <binding digest>
mf_write() {
  local trow="- \`target\` | 별칭=home | 메인 워크트리=$MF_REPO | 공통 git 디렉터리=$MF_CG | 베이스 브랜치=main | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 절단점=$A_CUT | 말단 행위 상한=$A_CAP$2"
  local tdig
  tdig=$(printf '%s\n' "$trow" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
  {
    printf '# 파이프라인 런 매니페스트 — 20261001-feedbeef\n'
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=20261001-feedbeef;\n'
    printf '     anchor-kind=repo; anchor-key=Nharu/cc-cmds;\n'
    printf '     owner-doc=(없음); origin-worktree=%s;\n' "$HERE"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2026-10-01T00:00:00Z\n**런 id**: 20261001-feedbeef\n'
    printf '**앵커 종류**: repo\n**앵커 키**: Nharu/cc-cmds\n**사용자 확인 문면**: 돌려라\n\n'
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$tdig" "$trow"
    printf '## 요소\n**설계 문서**: (없음)\n**적용 주체**: (해당 없음)\n\n'
    printf '## 실행 계획\n**승인 문면**: 진행\n'
    printf '```json\n{ "steps": ["audit", "implement"] }\n```\n\n'
    printf '## 인가\n**런 최대 절단점**: %s\n**종료 지점**: 전부 머지\n' "$A_CUT"
    printf '**벽시계 마감**: %s\n**시각 정합 마커**: 없음\n' "$3"
    [ -n "$4" ] && printf '**비용 천장**: %s\n' "$4"
    printf '**무진전 상한**: %s\n' "$A_SB"
    printf '**사다리 가용 단 수**: %s\n**미선언 상황 처분**: park\n' "$A_LAD"
    [ -n "$5" ] && printf '**구속 다이제스트**: %s\n' "$5"
    printf -- '- `종료 절` | id=C1 | 문면=슬라이스가 전부 머지됐다 | 근거 처분=런 안 사실\n'
    [ -n "$MF_ROWS" ] && printf '%s\n' "$MF_ROWS"
  } > "$1"
}
# mf_run <extra> <deadline> <cost> → check_manifest's exit status (binding digest included)
mf_run() {
  local m="$MFW/manifest.md" bd
  mf_write "$m" "$1" "$2" "$3" ""
  # The driver initializes MANIFEST while it is sourced, so it is set afterwards.
  bd=$(cd "$repo_root" && CC_ORCH_SOURCE_ONLY=1 \
       bash -c 'd="$1"; m="$2"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; binding_set_bytes' _ "$DRIVER" "$m" 2>/dev/null \
       | shasum -a 256 | cut -d' ' -f1)
  mf_write "$m" "$1" "$2" "$3" "$bd"
  ( cd "$repo_root" && CC_ORCH_SOURCE_ONLY=1 \
    bash -c 'd="$1"; m="$2"; e="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; ( check_manifest ) >/dev/null 2>"$e"' \
      _ "$DRIVER" "$m" "$MFW/check.err" )
}
mf_run " | dev 식별자=$A_DEV | 배포트리거 식별자=$A_DEP" "$A_DL" "$A_CC"; rc=$?
if [ "$rc" = "0" ]; then
  ok "적용 값만으로 만든 매니페스트가 check_manifest 를 통과한다"
else
  bad "적용 값만으로 만든 매니페스트가 check_manifest 를 통과한다" "rc=$rc: $(tail -1 "$MFW/check.err")"
fi
# 오류 벡터 — 보조가 무시하고 check_manifest 도 거부한다.
for vec in 'dev 식별자=aws-account:12345' 'dev 식별자=dir:relative/path'; do
  k=dev-ids; v="${vec#*=}"
  check "오류 벡터 '$v' 를 보조가 무시한다" "$(st "$(kf "[Nharu/cc-cmds]
$k = $v" $T)" "$k")" "형식 오류"
  mf_run " | $vec" "$A_DL" "$A_CC"; rc=$?
  if [ "$rc" != "0" ]; then ok "오류 벡터 '$v' 를 check_manifest 가 거부한다"; else bad "오류 벡터 '$v'" "check_manifest 가 통과시켰다"; fi
done
# 공백 변형 자동 채택 — 보조가 무시하는 철자를 그대로 얼리면 check_manifest 가 거부한다.
v='판단 부류= 감사-발견 | 상한=없음 | 심각도 상한=major | 사유=a'
check "오류 벡터 자동 채택 '$v' 를 보조가 무시한다" "$(kv run auto-adopt "$v")" "형식 오류"
MF_ROWS_SAVE="$MF_ROWS"; MF_ROWS="- \`자동 채택\` | $v"
mf_run " | dev 식별자=$A_DEV" "$A_DL" "$A_CC"; rc=$?
if [ "$rc" != "0" ]; then ok "오류 벡터 자동 채택 '$v' 를 check_manifest 가 거부한다"; else bad "오류 벡터 자동 채택 '$v'" "check_manifest 가 통과시켰다"; fi
MF_ROWS="$MF_ROWS_SAVE"
# The cost vectors pair with the gate, not with check_manifest: the manifest check
# does not read `비용 천장` at all, and the gate's consumer warns and declines to
# enforce a value that is not a number — so an unreadable ceiling silently
# becomes "no ceiling", and the helper is the one place it is refused in front of
# a person. The applied value is held to the same reader.
cost_gate() {
  CC_ORCH_SOURCE_ONLY=1 CC_GATE_SOURCE_ONLY=1 \
    bash -c 'g="$1"; x="$2"; set --; . "$g" >/dev/null 2>&1; set +e; gate_cost_figure_ok "$x" && echo 수락 || echo 거부' _ "$GATE_SH" "$1" 2>/dev/null
}
check "적용된 비용 천장 '$A_CC' 를 gate_cost_figure_ok 가 받는다" "$(cost_gate "$A_CC")" "수락"
for v in '$5' '5.'; do
  check "오류 벡터 비용 '$v' 를 보조가 무시한다" "$(kv run cost-ceiling "$v")" "형식 오류"
  check "오류 벡터 비용 '$v' 를 gate_cost_figure_ok 가 거부한다" "$(cost_gate "$v")" "거부"
done

# ---------------------------------------------------------------------------
# --carry — 이전 매니페스트를 답으로, 기본값 파일을 비교 대상으로만 읽는다
# ---------------------------------------------------------------------------
sha_of() { { shasum -a 256 "$1" 2>/dev/null || sha256sum "$1"; } | awk '{ print $1; exit }'; }
# cw_write <file> — 이전 런 매니페스트 픽스처. CW_* 변수가 칸을 정한다.
CW_KO='2026-10-09T03:00:00Z'; CW_DL='2026-10-09T12:00:00Z'; CW_CC=''; CW_SB='6'; CW_LAD='4'
CW_AUTH=1; CW_AP='(없음)'; CW_AA='(해당 없음)'
CW_TF=' | 리뷰 정책 상한=선리뷰후머지 | dev 식별자=aws-profile:dev | 배포트리거 식별자=branch:release'
CW_ROWS='- `사전 인가` | 형태=gh pr | 사유=리뷰
- `사전 인가` | 형태=git push | 사유=세그먼트 브랜치
- `사전 인가` | 인터뷰 기록=docs/pipeline-run/20261001-feedbeef.interview.md | sha256=0000000000000000000000000000000000000000000000000000000000000000
- `자동 채택` | 판단 부류=스테이지-재시도 | 상한=없음 | 심각도 상한=minor | 사유=크래시
- `설계 로스터` | 역할=architecture | 범위=구조 | 모델=opus'
cw_write() {
  {
    printf '# 파이프라인 런 매니페스트 — 20261001-feedbeef\n'
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=20261001-feedbeef;\n'
    printf '     anchor-kind=repo; anchor-key=Nharu/cc-cmds;\n'
    printf '     owner-doc=(없음); origin-worktree=%s;\n' "$HERE"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: %s\n**런 id**: 20261001-feedbeef\n\n' "$CW_KO"
    printf '## 대상\n**대상 맵 다이제스트**: -\n'
    printf -- '- `target` | 별칭=home | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 절단점=%s | 말단 행위 상한=없음%s\n\n' "$MF_REPO" "$MF_CG" "${CW_CUT:-머지}" "$CW_TF"
    printf '## 요소\n**설계 문서**: (없음)\n**적용 프로브**: %s\n**적용 주체**: %s\n\n' "$CW_AP" "$CW_AA"
    if [ "$CW_AUTH" = "1" ]; then
      printf '## 인가\n**런 최대 절단점**: 머지\n**종료 지점**: 전부 머지\n'
      printf '**벽시계 마감**: %s\n' "$CW_DL"
      [ -n "$CW_CC" ] && printf '**비용 천장**: %s\n' "$CW_CC"
      [ -n "$CW_SB" ] && printf '**무진전 상한**: %s\n' "$CW_SB"
      printf '**사다리 가용 단 수**: %s\n**미선언 상황 처분**: park\n' "$CW_LAD"
      [ -n "$CW_ROWS" ] && printf '%s\n' "$CW_ROWS"
    fi
  } > "$1"
}
CW="$WORK/carry.md"
KAT='2026-10-10T00:00:00Z'   # 1791590400
KAT_E=1791590400
# kc <file content> [extra args…] — --carry against $CW with its own hash.
kc() {
  local content="$1"; shift
  printf '%s\n' "$content" > "$F"
  CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" kd --now "$NOW" --carry "$CW" --kickoff-at "$KAT" --expect-sha256 "$(sha_of "$CW")" "$@"
}
kinds() { printf '%s\n' "$1" | awk -F'\t' -v t="$2" '$1 == t { print $3 }' | sort | paste -sd' ' -; }
cnt() { printf '%s\n' "$1" | awk -F'\t' -v t="$2" -v k="$3" '$1 == t && (k == "" || $3 == k)' | grep -c . || true; }

cw_write "$CW"
out=$(kc 'ladder-rungs = 2
deadline = +3h
cost-ceiling = 40
auto-adopt = 판단 부류=인용-갱신 | 상한=없음 | 심각도 상한=minor | 사유=a
[Nharu/cc-cmds]
cutpoint = PR'); rc=$?
check "--carry 는 0 으로 끝난다" "$rc" "0"
check "--carry 첫 줄이 머리 줄이다" "$(printf '%s\n' "$out" | sed -n 1p)" "cc-kickoff-defaults v1"
for t in 적용 차이 빈칸 권한 마감; do
  [ "$(cnt "$out" "$t" '')" -gt 0 ] && ok "--carry 가 $t 행을 낸다" || bad "--carry 행 종류" "$t 행이 없다"
done
check "차이 행은 파일 값이 다른 키만 (deadline 은 빠진다)" "$(kinds "$out" 차이)" "auto-adopt cutpoint ladder-rungs"
check "빈칸 행은 원천에 없는 키만" "$(kinds "$out" 빈칸)" "cost-ceiling"
check "적용 행은 이전 값을 싣는다 — 사다리" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="ladder-rungs" { print $4 }')" "4"
check "적용 행은 이전 값을 싣는다 — 절단점" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="cutpoint" { print $2"|"$4 }')" "Nharu/cc-cmds|머지"
check "차이 행은 이전 값과 파일 값을 함께 싣는다" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="차이" && $3=="ladder-rungs" { print $4"|"$5 }')" "4|2"
miss=''
for k in $(grep -E "^KD_(RUN|REPO)_KEYS='" "$HELPER" | sed -E "s/^KD_(RUN|REPO)_KEYS='([^']*)'.*/\2/"); do
  n=$(printf '%s\n' "$out" | awk -F'\t' -v k="$k" '($1 == "적용" || $1 == "빈칸" || $1 == "이어받지 않음") && $3 == k' | grep -c . || true)
  [ "$n" = "1" ] || miss="$miss $k($n)"
done
check "키 표의 모든 키가 적용·빈칸·이어받지 않음 중 정확히 한 행을 낸다" "${miss:-없음}" "없음"
check "--carry: 결정 수거 확정 줄이 없는 원천은 수동을 이어받는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="decision-confirm" { print $4 }')" "수동"
cw_rows0=$CW_ROWS
CW_ROWS="**결정 수거 확정**: 자동
$cw_rows0"
cw_write "$CW"
dc_out=$(kc 'ladder-rungs = 2')
check "--carry: 결정 수거 확정 자동을 이어받고 권한 행과 넓힘 표식을 낸다" \
  "$(printf '%s\n' "$dc_out" | awk -F'\t' '$1=="적용" && $3=="decision-confirm" { print $4 }')|$(printf '%s\n' "$dc_out" | awk -F'\t' '$1=="권한" && $3=="decision-confirm" { print $5 }')" "자동|1"
CW_ROWS=$cw_rows0
cw_write "$CW"
check "이어받지 않음 행은 이름 붙은 사유 토큰을 갖는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && ($4 == "" || NF != 5)' | grep -c . || true)" "0"
check "자동 채택 행마다 권한 행이 하나" "$(cnt "$out" 권한 auto-adopt)" "1"
check "사전 인가 형태 행마다 권한 행이 하나 (인터뷰 행은 빠진다)" "$(cnt "$out" 권한 act-allow)" "2"
check "대상별 권한 필드와 적용 주체가 권한 행을 낸다" \
  "$(cnt "$out" 권한 cutpoint)$(cnt "$out" 권한 review-ceiling)$(cnt "$out" 권한 terminal-cap)$(cnt "$out" 권한 apply-actor)" "1111"
check "권한 행은 이어받는 행을 축자로 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="권한" && $3=="act-allow" { print $4; exit }')" '- `사전 인가` | 형태=gh pr | 사유=리뷰'
widen() { printf '%s\n' "$out" | awk -F'\t' -v k="$1" '$1=="권한" && $3==k { print $5; exit }'; }
check "권한 넓힘 표식 — 절단점 머지 1 · 리뷰 상한 선리뷰후머지 0 · 말단 상한 없음 1 · 사전 인가 1 · 자동 채택 1 · 적용 주체 없음 0" \
  "$(widen cutpoint)$(widen review-ceiling)$(widen terminal-cap)$(widen act-allow)$(widen auto-adopt)$(widen apply-actor)" "101110"
check "권한 행 수가 원천 자동 채택+사전 인가 형태 행 수와 대상별 권한 필드 수, 결정 수거 확정 하나의 합" "$(cnt "$out" 권한 '')" "8"
check "적용 프로브 코드 행 없는 원천 → 이어받지 않음 행 없음" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="apply-probe-codes" { print $4 }')" "행 없음"

# 새 형식 사전 인가 행은 표면·도달·짝 정리 칸까지 바이트 그대로 이어받고, 지금 검사를
# 통과하지 않는 새 형식 행은 이어받지 않는다.
CW_ROWS_SAVE="$CW_ROWS"
CW_NEW_ROW='- `사전 인가` | 형태=gh release create | 표면=외부상태변경 | 도달=dev | 짝 정리=gh release delete v1 | 사유=릴리스'
CW_ROWS="$CW_NEW_ROW
- \`사전 인가\` | 형태=gh release edit | 표면=쓰기 | 도달=dev | 사유=어휘 밖"
cw_write "$CW"
out=$(kc '[Nharu/cc-cmds]
cutpoint = 머지')
check "--carry: 새 형식 행의 권한 행은 이어받는 행을 축자로 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="권한" && $3=="act-allow" { print $4; exit }')" "$CW_NEW_ROW"
check "--carry: 검사를 통과하지 않는 새 형식 행은 권한 행이 없다" "$(cnt "$out" 권한 act-allow)" "1"
check "--carry: 그 행은 이어받지 않음 형식 오류" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="act-allow" { print $4; exit }')" "형식 오류"
CW_ROWS="$CW_ROWS_SAVE"
cw_write "$CW"

# 런 전체 영역의 act-allow 도 이전 매니페스트와의 비교에 들어간다.
out=$(kc 'act-allow = 형태=gh release view | 사유=릴리스 확인
[Nharu/cc-cmds]
cutpoint = 머지')
case "$(printf '%s\n' "$out" | awk -F'\t' '$1=="차이" && $2=="런" && $3=="act-allow" { print $5; exit }')" in
  *'gh release view'*) ok "--carry: 런 전체 act-allow 의 형태가 차이 행의 파일 값에 들어간다" ;;
  *) bad "--carry: 런 전체 act-allow 의 형태가 차이 행의 파일 값에 들어간다" "$out" ;;
esac

# 적용 프로브 코드 행은 `<불필요>/<필요>` 로 이어받는다. 원천 절단점이 머지라
# 파일의 적용 키는 불활성이고, 차이 행도 빈칸 행도 생기지 않는다.
CW_ROWS_SAVE="$CW_ROWS"; CW_AP_SAVE="$CW_AP"
CW_AP='`make probe`'
CW_ROWS="$CW_ROWS
- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' 'make probe' | shasum -a 256 | awk '{ print $1 }')"
cw_write "$CW"
out=$(kc '[Nharu/cc-cmds]
apply-probe-codes = 0/2')
check "원천의 적용 프로브 코드 행을 0/21 로 이어받는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="apply-probe-codes" { print $4 }')" "0/21"
check "적용 프로브 코드는 차이·빈칸 행이 되지 않는다" "$(cnt "$out" 차이 apply-probe-codes)$(cnt "$out" 빈칸 apply-probe-codes)" "00"
CW_ROWS="$CW_ROWS_SAVE"; CW_AP="$CW_AP_SAVE"
cw_write "$CW"
out=$(kc '[Nharu/cc-cmds]
apply-probe-codes = 0/21')
check "적용 주체가 파이프라인이 아닌 원천에 행이 없으면 파일 값이 있어도 빈칸이 아니다" "$(cnt "$out" 빈칸 apply-probe-codes)" "0"

# 파이프라인이 실행하는 적용 프로브의 대응 행이 없거나 2 를 담은 원천은 그 행을
# 이어받지 않는다. 행이 없으면 불필요=0 만 정의되고, 2 를 담은 행은 매니페스트
# 검사가 거부한다. 파일 값이 있으면 런 범위의 빈칸 행으로 5c 를 다시 묻고, 없으면
# 이어받지 않음 행이 다시 물어야 한다고 말한다.
CW_ROWS_SAVE="$CW_ROWS"; CW_AP_SAVE="$CW_AP"; CW_AA_SAVE="$CW_AA"
CW_AP='`make probe`'; CW_AA='파이프라인'; CW_CUT='배포'
AC_SHA=$(printf '%s' 'make probe' | shasum -a 256 | awk '{ print $1 }')
for ac_case in '없음:' "0/2:- \`적용 프로브 코드\` | 불필요=0 | 필요=2 | 프로브 sha256=$AC_SHA" \
               "2/0:- \`적용 프로브 코드\` | 불필요=2 | 필요=0 | 프로브 sha256=$AC_SHA"; do
  ac_lbl=${ac_case%%:*}; ac_row=${ac_case#*:}
  CW_ROWS="$CW_ROWS_SAVE${ac_row:+
$ac_row}"
  cw_write "$CW"
  out=$(kc '[Nharu/cc-cmds]
apply-probe-codes = 0/21')
  check "파이프라인 원천의 대응 행 $ac_lbl → 런 범위의 빈칸 행이 파일 값 0/21 을 싣는다" \
    "$(printf '%s\n' "$out" | awk -F'\t' '$1=="빈칸" && $3=="apply-probe-codes" { print $2"|"$4 }')" "런|0/21"
  check "파이프라인 원천의 대응 행 $ac_lbl → 적용·이어받지 않음 행이 없다" \
    "$(cnt "$out" 적용 apply-probe-codes)$(cnt "$out" '이어받지 않음' apply-probe-codes)" "00"
  out=$(kc '')
  check "파이프라인 원천의 대응 행 $ac_lbl, 파일 값 없음 → 이어받지 않음 다시 물음" \
    "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="apply-probe-codes" { print $4 }')" "다시 물음"
done
CW_ROWS="$CW_ROWS_SAVE
- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$AC_SHA"
cw_write "$CW"
out=$(kc '[Nharu/cc-cmds]
apply-probe-codes = 0/3')
check "파이프라인 원천의 2 없는 대응 행은 지금처럼 0/21 로 이어받는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="apply-probe-codes" { print $4 }')" "0/21"
check "파이프라인 원천의 2 없는 대응 행은 빈칸 행이 되지 않는다" "$(cnt "$out" 빈칸 apply-probe-codes)" "0"
CW_ROWS="$CW_ROWS_SAVE"; CW_AP="$CW_AP_SAVE"; CW_AA="$CW_AA_SAVE"; CW_CUT=''
cw_write "$CW"

# 파이프라인이 실행하는 적용 프로브가 런 id 를 상수로 담은 원천은 프로브도 대응
# 행도 이어받지 않는다. 다음 런에서 그 프로브는 언제나 지난 런을 가리키므로 5c 를
# 다시 묻고, 파일 값이 있어도 대응만 빈칸 행으로 따로 묻지 않는다.
CW_ROWS_SAVE="$CW_ROWS"; CW_AP_SAVE="$CW_AP"; CW_AA_SAVE="$CW_AA"
CW_AP='`make probe RUN=20261121-4e3d8e05`'; CW_AA='파이프라인'; CW_CUT='배포'
RB_SHA=$(printf '%s' 'make probe RUN=20261121-4e3d8e05' | shasum -a 256 | awk '{ print $1 }')
CW_ROWS="$CW_ROWS_SAVE
- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$RB_SHA"
cw_write "$CW"
for rb_file in '' '[Nharu/cc-cmds]
apply-probe-codes = 0/21'; do
  out=$(kc "$rb_file")
  rb_lbl=${rb_file:+파일 값 있음}; rb_lbl=${rb_lbl:-파일 값 없음}
  check "런 id 를 담은 프로브($rb_lbl) → 프로브·대응 모두 이어받지 않음 다시 물음" \
    "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && ($3=="apply-probe" || $3=="apply-probe-codes") { print $2"|"$3"|"$4 }')" \
    "런|apply-probe|다시 물음
런|apply-probe-codes|다시 물음"
  check "런 id 를 담은 프로브($rb_lbl) → 적용·빈칸 행이 없다" \
    "$(cnt "$out" 적용 apply-probe)$(cnt "$out" 적용 apply-probe-codes)$(cnt "$out" 빈칸 apply-probe-codes)" "000"
  case "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="apply-probe" { print $5 }')" in
    *20261121-4e3d8e05*) ok "런 id 를 담은 프로브의 이어받지 않음 행은 그 토큰을 싣는다 ($rb_lbl)" ;;
    *) bad "런 id 를 담은 프로브의 이어받지 않음 행은 그 토큰을 싣는다 ($rb_lbl)" ;;
  esac
done
CW_ROWS="$CW_ROWS_SAVE"; CW_AP="$CW_AP_SAVE"; CW_AA="$CW_AA_SAVE"; CW_CUT=''
cw_write "$CW"

# ---------------------------------------------------------------------------
# --apply-probe-sha — 초안의 프로브 해시를 드라이버 함수로 재고, 적용 프로브
# 코드 행을 매니페스트 검사의 그 절반으로 판정한다. 작은따옴표가 든 프로브는
# `printf '%s' '<프로브>'` 로 재면 셸이 따옴표를 벗겨 다른 해시가 나오므로,
# 그 해시로 얼린 행은 여기서 거부돼야 한다.
# ---------------------------------------------------------------------------
aps() { kd --apply-probe-sha "$1"; }
aps_row() { printf '%s\n' "$1" | awk -F'\t' '$1=="행" { print $2 }'; }
APS_PROBE="grep -q 'needle' f || exit 3"
APS_SHA=$(printf '%s' "$APS_PROBE" | shasum -a 256 | awk '{ print $1 }')
APS_BAD=$(printf '%s' "grep -q needle f || exit 3" | shasum -a 256 | awk '{ print $1 }')
[ "$APS_SHA" != "$APS_BAD" ] && ok "전제: 따옴표를 벗긴 해시는 원래 바이트의 해시와 다르다" \
  || bad "전제" "두 해시가 같다"
CW_ROWS_SAVE="$CW_ROWS"; CW_AP_SAVE="$CW_AP"
CW_AP="\`$APS_PROBE\`"
cw_write "$CW"
out=$(aps "$CW"); rc=$?
check "--apply-probe-sha 는 0 으로 끝난다" "$rc" "0"
check "--apply-probe-sha 는 백틱을 벗긴 원래 바이트를 잰다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="프로브" { print $2 }')" "$APS_SHA"
check "--apply-probe-sha 행 없는 초안 → 행 없음" "$(aps_row "$out")" "없음"
CW_ROWS="$CW_ROWS
- \`적용 프로브 코드\` | 불필요=21 | 필요=0 | 프로브 sha256=$APS_SHA"
cw_write "$CW"
check "--apply-probe-sha 원래 바이트로 얼린 행 → 맞음" "$(aps_row "$(aps "$CW")")" "맞음"
for ac_row in "불필요=0 | 필요=2" "불필요=2 | 필요=0"; do
  CW_ROWS="$CW_ROWS_SAVE
- \`적용 프로브 코드\` | $ac_row | 프로브 sha256=$APS_SHA"
  cw_write "$CW"
  out=$(aps "$CW")
  check "--apply-probe-sha 2 를 담은 행($ac_row) → 거부" "$(aps_row "$out")" "거부"
  case "$(printf '%s\n' "$out" | awk -F'\t' '$1=="행" { print $3 }')" in
    *"1·2 가 아니며"*"다시 킥오프로 5c 를 다시 답하십시오"*) ok "--apply-probe-sha 2 거부 문면은 값 규칙과 5c 재답을 싣는다 ($ac_row)" ;;
    *) bad "--apply-probe-sha 2 거부 문면 ($ac_row)" "$out" ;;
  esac
done
CW_ROWS="$CW_ROWS_SAVE
- \`적용 프로브 코드\` | 불필요=21 | 필요=0 | 프로브 sha256=$APS_BAD"
cw_write "$CW"
out=$(aps "$CW")
check "--apply-probe-sha 따옴표를 벗겨 잰 행 → 거부" "$(aps_row "$out")" "거부"
case "$(printf '%s\n' "$out" | awk -F'\t' '$1=="행" { print $3 }')" in
  *"행 $APS_BAD, 프로브 $APS_SHA"*) ok "--apply-probe-sha 거부 문면은 매니페스트 검사의 두 해시를 싣는다" ;;
  *) bad "--apply-probe-sha 거부 문면" "$out" ;;
esac
CW_ROWS="$CW_ROWS_SAVE
- \`적용 프로브 코드\` | 불필요=2 | 필요=2 | 프로브 sha256=$APS_SHA"
cw_write "$CW"
check "--apply-probe-sha 깨진 행 → 거부" "$(aps_row "$(aps "$CW")")" "거부"
check "--apply-probe-sha 는 원본을 바꾸지 않는다" "$(grep -c '필요=2 | 프로브' "$CW")" "1"
CW_ROWS="$CW_ROWS_SAVE"; CW_AP="$CW_AP_SAVE"
cw_write "$CW"
check "--apply-probe-sha 도 런 안에서는 3" "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --apply-probe-sha "$CW" >/dev/null 2>&1; echo $?)" "3"
check "--apply-probe-sha 는 --target 과 함께 쓰지 않는다" "$(kd --apply-probe-sha "$CW" $T >/dev/null 2>&1; echo $?)" "2"
check "--apply-probe-sha 에 없는 파일 → 3" "$(kd --apply-probe-sha "$WORK/none.md" >/dev/null 2>&1; echo $?)" "3"

# ---------------------------------------------------------------------------
# --apply-check — 적용 명령의 점검 갈래와 적용 프로브를 대상 베이스 끝의 임시
# 워크트리에서 한 번씩 돌린다. 메인 워크트리의 커밋되지 않은 변경은 점검 트리에
# 들어가지 않고, 프로브는 CC_APPLY_CHECK 없이 세 변수를 받으며, 둘 다 통과해야
# `행` 줄이 나온다. 대상 행·베이스를 정하지 못하면 아무것도 돌리지 않고 3 이다.
# ---------------------------------------------------------------------------
AK="$WORK/apply-check"; AKR="$AK/repo"; mkdir -p "$AKR/scripts"
cat > "$AKR/scripts/deploy.sh" <<'EOF'
#!/bin/sh
set -eu
# cc-apply-check: v1
if [ -n "${CC_APPLY_CHECK:-}" ]; then
  [ -z "${CC_PIPELINE_RUN_ID:-}" ] || { echo "pipeline variable leaked" >&2; exit 1; }
  [ "$CC_APPLY_CHECK" = kickoff ] && echo "cc-apply-check: deferred build/out.bin"
  echo "cc-apply-check: ok"
  exit 0
fi
echo deployed
EOF
cat > "$AKR/scripts/unset.sh" <<'EOF'
#!/bin/sh
set -eu
# cc-apply-check: v1
if [ -n "${CC_APPLY_CHECK:-}" ]; then
  echo "$AK_NOT_SET_ANYWHERE"
  echo "cc-apply-check: ok"
fi
EOF
printf '#!/bin/sh\necho no marker\n' > "$AKR/scripts/nomark.sh"
( cd "$AKR" \
  && git init -q . \
  && git config user.email t@example.invalid \
  && git config user.name T \
  && git add -A \
  && git commit -q --no-gpg-sign -m init \
  && git branch -M main \
  && git update-ref refs/remotes/origin/main HEAD ) >/dev/null 2>&1
AK_HEAD=$(cd "$AKR" && git rev-parse HEAD 2>/dev/null)
AK_ENTRY=$(shasum -a 256 < "$AKR/scripts/deploy.sh" | awk '{ print $1 }')
# ak_write <file> <적용 지점> <적용 프로브> [<베이스 브랜치>]
ak_write() {
  {
    printf '<!-- cc-run-manifest v1; run-id=20261001-feedbeef; anchor-key=Nharu/cc-cmds; -->\n'
    printf '## 런 정체\n**런 id**: 20261001-feedbeef\n\n'
    printf -- '## 대상\n- `target` | 별칭=home | 메인 워크트리=%s | 베이스 브랜치=%s | 홈=예 | 원격 슬러그=Nharu/cc-cmds\n\n' \
      "$AKR" "${4-main}"
    printf '## 요소\n**적용 지점**: `%s`\n**적용 프로브**: `%s`\n**적용 주체**: 파이프라인\n' "$2" "$3"
  } > "$1"
}
akv() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print substr($0, length(k) + 2); exit }'; }
AKD="$AK/draft.md"
# The main worktree drifts from the base tip: the check must not see it.
printf '#!/bin/sh\necho drifted\n' > "$AKR/scripts/deploy.sh"
AK_PROBE='[ -z "${CC_APPLY_CHECK:-}" ] && [ "$CC_APPLY_SEGMENT" = kickoff ] && [ "$CC_APPLY_RUN_ID" = 20261001-feedbeef ] && [ "$CC_APPLY_MERGE_COMMIT" = "$(git rev-parse HEAD)" ]'
ak_write "$AKD" 'sh scripts/deploy.sh' "$AK_PROBE"
out=$(CC_APPLY_CHECK=leak kd --apply-check "$AKD" --worktree "$AKR"); rc=$?
check "--apply-check 는 0 으로 끝난다" "$rc" "0"
check "--apply-check 베이스 끝의 표지 있는 진입 → 점검 통과" "$(akv "$out" 점검)" "통과"
check "--apply-check 킥오프 미룸 줄을 싣는다" "$(akv "$out" 미룸)" "build/out.bin"
check "--apply-check 프로브는 CC_APPLY_CHECK 없이 세 변수를 받는다" "$(akv "$out" 프로브)" "맞음	0"
check "--apply-check 기준은 원격 추적 참조다" "$(akv "$out" 기준)" "refs/remotes/origin/main"
AK_CMD_SHA=$(printf '%s' 'sh scripts/deploy.sh' | shasum -a 256 | awk '{ print $1 }')
AK_PROBE_SHA=$(printf '%s' "$AK_PROBE" | shasum -a 256 | awk '{ print $1 }')
check "--apply-check 행은 명령·프로브·진입 해시와 대상·기준 커밋·미룸 개수를 싣는다" "$(akv "$out" 행)" \
  "- \`적용 점검\` | 결과=통과 | 명령 sha256=$AK_CMD_SHA | 프로브 sha256=$AK_PROBE_SHA | 진입 sha256=$AK_ENTRY | 대상=home | 기준 커밋=$AK_HEAD | 미룸=1"
check "--apply-check 출력에 진입 줄은 따로 없다" "$(printf '%s\n' "$out" | grep -c '^진입	')" "0"
ak_log=$(akv "$out" 로그)
check "--apply-check 로그 디렉터리는 남는다" "$([ -f "$ak_log" ] && [ -f "$(akv "$out" '프로브 로그')" ] && echo 있음)" "있음"
check "--apply-check 임시 워크트리는 지워진다" "$(cd "$AKR" && git worktree list | grep -c .)" "1"
( cd "$AKR" && git checkout -q -- scripts/deploy.sh ) >/dev/null 2>&1

ak_write "$AKD" 'sh scripts/unset.sh' 'exit 0'
out=$(kd --apply-check "$AKD" --worktree "$AKR")
check "--apply-check 미정의 변수 → 점검 실패" "$(akv "$out" 점검)|$(akv "$out" 유형)" "실패|미정의 변수"
case "$(akv "$out" 근거)" in
  *AK_NOT_SET_ANYWHERE*) ok "--apply-check 근거는 표준 오류의 그 줄이다" ;;
  *) bad "--apply-check 근거" "$out" ;;
esac
check "--apply-check 점검 실패면 행 줄이 없다" "$(printf '%s\n' "$out" | grep -c '^행	')" "0"

ak_write "$AKD" 'sh scripts/deploy.sh' 'echo "probe: /no/such/file: No such file or directory" >&2; exit 5'
out=$(kd --apply-check "$AKD" --worktree "$AKR")
check "--apply-check 대응 밖 프로브 코드 → 프로브 실패" "$(akv "$out" 프로브)" "실패	5"
check "--apply-check 프로브 실패면 유형이 있고 행 줄이 없다" \
  "$([ -n "$(akv "$out" '프로브 유형')" ] && echo 있음)|$(printf '%s\n' "$out" | grep -c '^행	')" "있음|0"
ak_write "$AKD" 'sh scripts/deploy.sh' 'sleep 30'
out=$(CC_APPLY_CHECK_TIMEOUT_SECS=2 kd --apply-check "$AKD" --worktree "$AKR")
check "--apply-check 시간 제한에 걸린 프로브 → 시간 초과" "$(akv "$out" 프로브)|$(akv "$out" '프로브 유형')" "실패	시간 초과|시간 초과"

ak_write "$AKD" 'deploy.sh' 'exit 0'
check "--apply-check 이름만인 진입 → 꼴 거부" "$(akv "$(kd --apply-check "$AKD" --worktree "$AKR")" 점검)" "꼴 거부"
ak_write "$AKD" 'sh scripts/nomark.sh' 'exit 0'
check "--apply-check 표지 없는 진입 → 표지 없음" "$(akv "$(kd --apply-check "$AKD" --worktree "$AKR")" 점검)" "표지 없음"

# 거부 — 아무것도 돌리지 않고 표준 출력이 비며 3, 쓰임 오류는 2.
ak_refuse() {
  local lbl="$1" want="$2"; shift 2
  local o r
  o=$(kd "$@" 2>/dev/null); r=$?
  check "--apply-check $lbl → $want" "$r|$o" "$want|"
}
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0'
ak_refuse '맞는 대상 행 없음' 3 --apply-check "$AKD" --worktree "$WORK"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0' ''
ak_refuse '베이스 브랜치 빈 값' 3 --apply-check "$AKD" --worktree "$AKR"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0' '(없음)'
ak_refuse '베이스 브랜치 (없음)' 3 --apply-check "$AKD" --worktree "$AKR"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0' 'nosuch'
ak_refuse '두 참조 모두 없음' 3 --apply-check "$AKD" --worktree "$AKR"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0'
ak_refuse '--worktree 없음' 2 --apply-check "$AKD"
ak_refuse '--worktree 만' 2 --worktree "$AKR"
ak_refuse '--digests 동반' 2 --apply-check "$AKD" --worktree "$AKR" --digests "$AKD"
ak_refuse '--apply-probe-sha 동반' 2 --apply-check "$AKD" --worktree "$AKR" --apply-probe-sha "$AKD"
ak_refuse '--target 동반' 2 --apply-check "$AKD" --worktree "$AKR" $T
ak_refuse '--probe-check 동반' 2 --probe-check "$AKD" --worktree "$AKR"
ak_refuse '--plugin-candidates 동반' 2 --plugin-candidates --worktree "$AKR"
ak_refuse '없는 초안' 3 --apply-check "$AK/none.md" --worktree "$AKR"
check "--apply-check 도 런 안에서는 3" \
  "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --apply-check "$AKD" --worktree "$AKR" >/dev/null 2>&1; echo $?)" "3"
check "--apply-check 거부 뒤에도 임시 워크트리가 남지 않는다" "$(cd "$AKR" && git worktree list | grep -c .)" "1"

# ---------------------------------------------------------------------------
# --measure-entry — 아무것도 실행하지 않고 점검이 돌 트리의 진입 스크립트 바이트를
# 원천 적용 점검 행의 두 값과 함께 세 줄로 낸다. 결과는 `없음`·`잴수없음` 이어도
# 0 이고, 초안·원천을 읽지 못하면 표준 출력 없이 3 이다.
# ---------------------------------------------------------------------------
AKS="$AK/source.md"; AKS0="$AK/source-norow.md"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0'
cp "$AKD" "$AKS0"
{ cat "$AKD"
  printf -- '- `적용 점검` | 결과=통과 | 명령 sha256=%s | 프로브 sha256=%s | 진입 sha256=%s | 대상=home | 기준 커밋=%s | 미룸=0\n' \
    "$AK_CMD_SHA" "$AK_PROBE_SHA" "$AK_ENTRY" "$AK_HEAD"; } > "$AKS"
printf '#!/bin/sh\necho drifted\n' > "$AKR/scripts/deploy.sh"
out=$(kd --measure-entry "$AKD" --source "$AKS" --worktree "$AKR"); rc=$?
( cd "$AKR" && git checkout -q -- scripts/deploy.sh ) >/dev/null 2>&1
check "--measure-entry 는 0 으로 끝나고 세 줄을 낸다" "$rc|$(printf '%s\n' "$out" | grep -c .)" "0|3"
check "--measure-entry 원천 진입·원천 명령은 원천 행의 값이다" "$(akv "$out" '원천 진입')|$(akv "$out" '원천 명령')" "$AK_ENTRY|$AK_CMD_SHA"
check "--measure-entry 진입은 메인 워크트리가 아니라 베이스 끝의 파일을 잰다" "$(akv "$out" 진입)" "$AK_ENTRY"
check "--measure-entry 임시 워크트리는 지워진다" "$(cd "$AKR" && git worktree list | grep -c .)" "1"
out=$(kd --measure-entry "$AKD" --source "$AKS0" --worktree "$AKR")
check "--measure-entry 원천에 적용 점검 행이 없으면 없음" "$(akv "$out" '원천 진입')|$(akv "$out" '원천 명령')|$(akv "$out" 진입)" "없음|없음|$AK_ENTRY"
ak_write "$AKD" 'deploy.sh' 'exit 0'
check "--measure-entry 이름만인 진입 → 잴수없음 꼴 거부" "$(akv "$(kd --measure-entry "$AKD" --source "$AKS" --worktree "$AKR")" 진입)" "잴수없음	꼴 거부"
ak_write "$AKD" 'sh scripts/nomark.sh' 'exit 0'
check "--measure-entry 표지 없는 진입 → 잴수없음 표지 없음" "$(akv "$(kd --measure-entry "$AKD" --source "$AKS" --worktree "$AKR")" 진입)" "잴수없음	표지 없음"
ak_write "$AKD" 'sh scripts/missing.sh' 'exit 0'
check "--measure-entry 없는 진입 파일 → 잴수없음 표지 없음" "$(akv "$(kd --measure-entry "$AKD" --source "$AKS" --worktree "$AKR")" 진입)" "잴수없음	표지 없음"
ak_write "$AKD" 'sh scripts/deploy.sh && sh scripts/nomark.sh' 'exit 0'
check "--measure-entry 한 단계로 고르지 못한 명령 → 잴수없음" "$(akv "$(kd --measure-entry "$AKD" --source "$AKS" --worktree "$AKR")" 진입)" "잴수없음	단계를 하나로 고르지 못함"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0'
me_refuse() {
  local lbl="$1" want="$2"; shift 2
  local o r
  o=$(kd "$@" 2>/dev/null); r=$?
  check "--measure-entry $lbl → $want" "$r|$o" "$want|"
}
me_refuse '없는 초안' 3 --measure-entry "$AK/none.md" --source "$AKS" --worktree "$AKR"
me_refuse '없는 원천' 3 --measure-entry "$AKD" --source "$AK/none.md" --worktree "$AKR"
me_refuse '맞는 대상 행 없음' 3 --measure-entry "$AKD" --source "$AKS" --worktree "$WORK"
me_refuse '--source 없음' 2 --measure-entry "$AKD" --worktree "$AKR"
me_refuse '--worktree 없음' 2 --measure-entry "$AKD" --source "$AKS"
me_refuse '--source 만' 2 --source "$AKS"
me_refuse '--apply-check 동반' 2 --measure-entry "$AKD" --source "$AKS" --worktree "$AKR" --apply-check "$AKD"
me_refuse '--now 동반' 2 --measure-entry "$AKD" --source "$AKS" --worktree "$AKR" --now 1
me_refuse '--expect-entry 동반' 2 --measure-entry "$AKD" --source "$AKS" --worktree "$AKR" --expect-entry "$AK_ENTRY"
check "--measure-entry 거부 뒤에도 임시 워크트리가 남지 않는다" "$(cd "$AKR" && git worktree list | grep -c .)" "1"

# --apply-check --expect-entry — 같으면 지금처럼 돌고, 다르면 점검도 프로브도
# 돌리지 않고 `진입 불일치` 와 잰 바이트를 내며 `행` 줄이 없다.
AK_MARK="$AK/probe-ran"; rm -f "$AK_MARK"
ak_write "$AKD" 'sh scripts/deploy.sh' "touch '$AK_MARK'"
out=$(kd --apply-check "$AKD" --worktree "$AKR" --expect-entry "$AK_ENTRY"); rc=$?
check "--apply-check --expect-entry 같으면 점검·프로브가 돌고 행이 나온다" \
  "$rc|$(akv "$out" 점검)|$([ -f "$AK_MARK" ] && echo 돌았음)|$(printf '%s\n' "$out" | grep -c '^행	')" "0|통과|돌았음|1"
rm -f "$AK_MARK"
AK_OTHER=$(printf '%064d' 0)
out=$(kd --apply-check "$AKD" --worktree "$AKR" --expect-entry "$AK_OTHER"); rc=$?
check "--apply-check --expect-entry 다르면 진입 불일치와 잰 바이트" "$rc|$(akv "$out" 점검)|$(akv "$out" 진입)" "0|진입 불일치|$AK_ENTRY"
check "--apply-check 진입 불일치면 점검도 프로브도 돌지 않고 행이 없다" \
  "$([ -f "$AK_MARK" ] && echo 돌았음)|$(printf '%s\n' "$out" | grep -c -e '^행	' -e '^미룸	' -e '^프로브 유형	' -e '^프로브 근거	')" "|0"
check "--apply-check 진입 불일치면 프로브 줄은 실행 안 함 하나다" \
  "$(printf '%s\n' "$out" | grep '^프로브	')" "프로브	실행 안 함	-"
check "--apply-check 진입 불일치에도 기준·로그 줄이 있다" \
  "$(akv "$out" 기준)|$([ -f "$(akv "$out" 로그)" ] && [ -f "$(akv "$out" '프로브 로그')" ] && echo 있음)" "refs/remotes/origin/main|있음"
# 꼴 거부·표지 없음 도 --expect-entry 아래에서는 프로브를 돌리지 않는다.
for ak_nr in "deploy.sh|꼴 거부" "sh scripts/nomark.sh|표지 없음"; do
  rm -f "$AK_MARK"
  ak_write "$AKD" "${ak_nr%%|*}" "touch '$AK_MARK'"
  out=$(kd --apply-check "$AKD" --worktree "$AKR" --expect-entry "$AK_ENTRY"); rc=$?
  check "--apply-check --expect-entry ${ak_nr#*|} 면 점검 값과 프로브 실행 안 함을 내고 0 이다" \
    "$rc|$(akv "$out" 점검)|$(printf '%s\n' "$out" | grep '^프로브	')" "0|${ak_nr#*|}|프로브	실행 안 함	-"
  check "--apply-check --expect-entry ${ak_nr#*|} 면 프로브가 돌지 않고 행·프로브 유형 줄이 없다" \
    "$([ -f "$AK_MARK" ] && echo 돌았음)|$(printf '%s\n' "$out" | grep -c -e '^행	' -e '^프로브 유형	' -e '^프로브 근거	')" "|0"
  rm -f "$AK_MARK"
  out=$(kd --apply-check "$AKD" --worktree "$AKR")
  check "--expect-entry 없는 ${ak_nr#*|} 점검은 지금처럼 프로브를 돌린다" \
    "$(akv "$out" 점검)|$([ -f "$AK_MARK" ] && echo 돌았음)" "${ak_nr#*|}|돌았음"
done
rm -f "$AK_MARK"
ak_refuse '--expect-entry 형식 오류' 2 --apply-check "$AKD" --worktree "$AKR" --expect-entry 'ABC'
ak_refuse '--expect-entry 만' 2 --expect-entry "$AK_ENTRY"
ak_write "$AKD" 'sh scripts/deploy.sh' 'exit 0'
# 이전 런의 적용 점검 행은 이어받지 않는다 — 행이 있어도 다시 물음이다.
CW_ROWS_SAVE="$CW_ROWS"
CW_ROWS="$CW_ROWS
- \`적용 점검\` | 결과=통과 | 명령 sha256=$AK_CMD_SHA | 프로브 sha256=$AK_PROBE_SHA | 진입 sha256=$AK_ENTRY | 대상=home | 기준 커밋=$AK_HEAD | 미룸=0"
cw_write "$CW"
out=$(kc '')
check "--carry 는 적용 점검을 다시 물음으로 내고 적용 행으로 잇지 않는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$3=="apply-check" { print $1"|"$4 }')" "이어받지 않음|다시 물음"
CW_ROWS="$CW_ROWS_SAVE"
cw_write "$CW"

# ---------------------------------------------------------------------------
# 적용 지점과 적용 프로브가 대상별인 매니페스트 — 세 모드가 값과 행을 별칭으로
# 읽는다. 별칭을 정할 수 없으면 (대상별) 이라는 글자를 값으로 쓰지 않고 거부한다.
# ---------------------------------------------------------------------------
mt_sha() { printf '%s' "$1" | shasum -a 256 | awk '{ print $1 }'; }
# mt_code <별칭> <프로브> <불필요>/<필요> — 그 대상의 적용 프로브 코드 행.
mt_code() {
  printf -- '- `적용 프로브 코드` | 대상=%s | 불필요=%s | 필요=%s | 프로브 sha256=%s' "$1" "${3%%/*}" "${3#*/}" "$(mt_sha "$2")"
}
# cw_mt <home 프로브> <other 프로브> <행 블록> — $CW 를 배포 대상 home·other 와
# 절단점이 머지인 대상 low 를 둔 대상별 매니페스트로 쓴다.
cw_mt() {
  local rows0="$CW_ROWS"
  CW_ROWS="$rows0${3:+
$3}"
  CW_AP=- CW_AA=파이프라인 CW_CUT=배포 cw_write "$CW.one"
  CW_ROWS="$rows0"
  MT_H="$1" MT_O="$2" awk '
    /^- `target` [|] 별칭=home [|]/ {
      print
      sub(/홈=예/, "홈=아니오"); r = $0
      sub(/별칭=home/, "별칭=other", r); sub(/원격 슬러그=Nharu\/cc-cmds/, "원격 슬러그=t/other", r); print r
      r = $0
      sub(/별칭=home/, "별칭=low", r); sub(/원격 슬러그=Nharu\/cc-cmds/, "원격 슬러그=t/low", r); sub(/절단점=배포/, "절단점=머지", r); print r
      next }
    /^\*\*적용 프로브\*\*: / {
      print "**적용 지점**: (대상별)"; print "**적용 지점@home**: `make apply-home`"; print "**적용 지점@other**: `make apply-other`"
      print "**적용 프로브**: (대상별)"; print "**적용 프로브@home**: `" ENVIRON["MT_H"] "`"; print "**적용 프로브@other**: `" ENVIRON["MT_O"] "`"
      next }
    { print }' "$CW.one" > "$CW"
}
MT_PH='make probe-home'; MT_PO='make probe-other'
cw_mt "$MT_PH" "$MT_PO" "$(mt_code home "$MT_PH" 0/21)
$(mt_code other "$MT_PO" 0/22)"
out=$(kd --apply-probe-sha "$CW" 2>"$WORK/mt.err"); rc=$?
check "대상별 초안의 --apply-probe-sha 는 --alias 없이 3 이고 출력이 없다" "$rc|$out" "3|"
case "$(cat "$WORK/mt.err")" in
  *"(절단점이 배포인 대상: home, other)"*) ok "그 거부 문면은 절단점이 배포인 대상만 든다" ;;
  *) bad "그 거부 문면은 절단점이 배포인 대상만 든다" "$(cat "$WORK/mt.err")" ;;
esac
for mt_al in home other; do
  mt_p="make probe-$mt_al"
  check "대상별 초안의 --apply-probe-sha --alias $mt_al 는 그 대상의 해시와 맞음을 낸다" \
    "$(kd --apply-probe-sha "$CW" --alias "$mt_al" | tr '\t\n' ' ;')" "프로브 $(mt_sha "$mt_p");행 맞음;"
done
check "대상별 초안에 값이 없는 대상의 --alias 는 3 이다" "$(kd --apply-probe-sha "$CW" --alias low 2>/dev/null; echo "$?")" "3"
check "--alias 가 대상 별칭이 아니면 3 이다" "$(kd --apply-probe-sha "$CW" --alias nosuch 2>/dev/null; echo "$?")" "3"
check "--alias 는 --apply-probe-sha 없이 2 다" "$(kd --digests "$CW" --alias home 2>/dev/null; echo "$?")" "2"
check "--alias 만으로는 2 다" "$(kd --alias home 2>/dev/null; echo "$?")" "2"
cw_mt "$MT_PH" "$MT_PO" "$(mt_code home "$MT_PH" 0/21)
$(mt_code other "$MT_PH" 0/22)"
check "다른 대상의 프로브에 묶인 행은 그 대상에서만 거부다" \
  "$(aps_row "$(kd --apply-probe-sha "$CW" --alias home)")|$(aps_row "$(kd --apply-probe-sha "$CW" --alias other)")" "맞음|거부"
cw_mt "$MT_PH" "$MT_PO" "$(mt_code home "$MT_PH" 0/21)"
check "행이 없는 대상은 다른 대상의 행을 빌리지 않고 없음이다" "$(aps_row "$(kd --apply-probe-sha "$CW" --alias other)")" "없음"
cw_mt "$MT_PH" "$MT_PO" "$(mt_code home "$MT_PH" 0/21 | sed 's/ | 대상=home//')"
check "대상 칸이 없는 행은 어느 별칭에서도 거부다" \
  "$(aps_row "$(kd --apply-probe-sha "$CW" --alias home)")|$(aps_row "$(kd --apply-probe-sha "$CW" --alias other)")" "거부|거부"
CW_AP_SAVE="$CW_AP"; CW_AP="\`$MT_PH\`"
cw_write "$CW"
check "한 줄 초안의 --apply-probe-sha 는 --alias 가 있어도 같은 출력이다" \
  "$(kd --apply-probe-sha "$CW" --alias home)" "$(kd --apply-probe-sha "$CW")"
CW_AP="$CW_AP_SAVE"

# --carry — 프로브와 대응은 그 대상의 범위로, 적용 점검은 배포 대상마다 한 행씩.
mt_rows() { printf '%s\n' "$1" | awk -F'\t' '$3 == "apply-probe" || $3 == "apply-probe-codes" || $3 == "apply-check" { print $1"|"$2"|"$3 }' | LC_ALL=C sort; }
cw_mt "$MT_PH" 'make probe RUN=20261121-4e3d8e05' "$(mt_code home "$MT_PH" 0/21)
$(mt_code other 'make probe RUN=20261121-4e3d8e05' 0/22)"
out=$(kc ''); rc=$?
check "대상별 원천의 --carry 는 0 이다" "$rc" "0"
check "대상별 원천의 --carry 는 런 id 를 담은 대상만 다시 묻고 점검은 배포 대상마다 묻는다" "$(mt_rows "$out")" \
  "$(printf '%s\n' '적용|Nharu/cc-cmds|apply-probe' '적용|Nharu/cc-cmds|apply-probe-codes' '이어받지 않음|Nharu/cc-cmds|apply-check' \
     '이어받지 않음|t/other|apply-probe' '이어받지 않음|t/other|apply-probe-codes' '이어받지 않음|t/other|apply-check' | LC_ALL=C sort)"
case "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "t/other" && $3 == "apply-probe" { print $5 }')" in
  "대상 other: "*"--set other:apply-probe="*) ok "그 다시 물음은 대상과 넘길 키를 이름으로 든다" ;;
  *) bad "그 다시 물음은 대상과 넘길 키를 이름으로 든다" "$out" ;;
esac
cw_mt "$MT_PH" "$MT_PO" "$(mt_code home "$MT_PH" 0/21)"
out=$(kc '[t/other]
apply-probe-codes = 0/22
[Nharu/cc-cmds]
apply-probe-codes = 0/21')
check "대응 행이 없는 대상의 빈칸 행은 그 대상 섹션의 파일 값을 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "빈칸" && $3 == "apply-probe-codes" { print $2"|"$4 }')" "t/other|0/22"
out=$(kc '[Nharu/cc-cmds]
apply-probe-codes = 0/21')
check "다른 대상 섹션의 파일 값은 그 대상의 제안이 되지 않는다" \
  "$(cnt "$out" 빈칸 apply-probe-codes)|$(printf '%s\n' "$out" | awk -F'\t' '$1 == "이어받지 않음" && $3 == "apply-probe-codes" { print $2"|"$4 }')" \
  "0|t/other|다시 물음"
cw_write "$CW"

# --apply-check — --worktree 로 찾은 대상의 명령·프로브·대응으로 점검한다.
AK_OTHER="$AK/other"
git clone -q "$AKR" "$AK_OTHER" >/dev/null 2>&1
# ak_mt <file> <home 적용 지점 줄 둘 곳> — 두 번째 인자가 빈 값이면 home 의 줄이 없다.
ak_mt() {
  ak_write "$1" - -
  MT_H="$2" MT_W="$AK_OTHER" awk '
    /^- `target` / { print; r = $0; sub(/별칭=home/, "별칭=other", r); sub(/메인 워크트리=[^|]* [|]/, "메인 워크트리=" ENVIRON["MT_W"] " |", r)
      sub(/홈=예/, "홈=아니오", r); sub(/원격 슬러그=[^|]*$/, "원격 슬러그=t/other", r); print r; next }
    /^\*\*적용 지점\*\*: / { print "**적용 지점**: (대상별)"; if (ENVIRON["MT_H"] != "") print "**적용 지점@home**: `" ENVIRON["MT_H"] "`"
      print "**적용 지점@other**: `sh scripts/deploy.sh other`"; next }
    /^\*\*적용 프로브\*\*: / { print "**적용 프로브**: (대상별)"; print "**적용 프로브@home**: `exit 0`"; print "**적용 프로브@other**: `exit 5`"; next }
    { print }' "$1" > "$1.t" && mv "$1.t" "$1"
  printf '\n## 인가\n%s\n' "$(mt_code other 'exit 5' 5/6)" >> "$1"
}
ak_mt "$AKD" 'sh scripts/deploy.sh'
check "대상별 초안의 --apply-check 는 home 의 명령과 프로브로 행을 낸다" "$(akv "$(kd --apply-check "$AKD" --worktree "$AKR")" 행)" \
  "- \`적용 점검\` | 결과=통과 | 명령 sha256=$AK_CMD_SHA | 프로브 sha256=$(mt_sha 'exit 0') | 진입 sha256=$AK_ENTRY | 대상=home | 기준 커밋=$AK_HEAD | 미룸=1"
out=$(kd --apply-check "$AKD" --worktree "$AK_OTHER")
check "대상별 초안의 --apply-check 는 other 의 대응 행으로 프로브 코드를 읽는다" "$(akv "$out" 프로브)" "맞음	5"
check "대상별 초안의 --apply-check 는 other 의 명령과 프로브로 행을 낸다" "$(akv "$out" 행)" \
  "- \`적용 점검\` | 결과=통과 | 명령 sha256=$(mt_sha 'sh scripts/deploy.sh other') | 프로브 sha256=$(mt_sha 'exit 5') | 진입 sha256=$AK_ENTRY | 대상=other | 기준 커밋=$AK_HEAD | 미룸=1"
# --measure-entry 도 같은 대상의 줄과 행을 읽는다 — 원천의 두 행은 값이 서로 다르다.
AKSM="$AK/source-mt.md"
{ cat "$AKD"
  printf -- '- `적용 점검` | 결과=통과 | 명령 sha256=%064d | 프로브 sha256=%064d | 진입 sha256=%064d | 대상=home | 기준 커밋=%s | 미룸=0\n' 1 1 1 "$AK_HEAD"
  printf -- '- `적용 점검` | 결과=통과 | 명령 sha256=%064d | 프로브 sha256=%064d | 진입 sha256=%064d | 대상=other | 기준 커밋=%s | 미룸=0\n' 2 2 2 "$AK_HEAD"; } > "$AKSM"
out=$(kd --measure-entry "$AKD" --source "$AKSM" --worktree "$AK_OTHER")
check "대상별 초안의 --measure-entry 는 other 의 원천 행과 진입을 낸다" "$(akv "$out" '원천 진입')|$(akv "$out" '원천 명령')|$(akv "$out" 진입)" \
  "$(printf '%064d|%064d' 2 2)|$AK_ENTRY"
ak_mt "$AKD" ''
me_refuse '대상별 초안에 그 대상의 적용 지점이 없음' 3 --measure-entry "$AKD" --source "$AKSM" --worktree "$AKR"
ak_refuse '대상별 초안에 그 대상의 적용 지점이 없음' 3 --apply-check "$AKD" --worktree "$AKR"
case "$(kd --apply-check "$AKD" --worktree "$AKR" 2>&1 >/dev/null)" in
  *'적용 지점@home'*) ok "그 거부 문면은 없는 줄의 대상을 든다" ;;
  *) bad "그 거부 문면은 없는 줄의 대상을 든다" ;;
esac

# ---------------------------------------------------------------------------
# --digests — 첫 킥오프가 두 다이제스트를 얻는 정해진 진입점. 드라이버는 소싱될 때
# MANIFEST 를 비우므로, 소싱 전에 환경 변수로 넘긴 경로는 사라지고 빈 피연산자를
# 받은 awk 는 표준 입력을 읽는다 — 빈 표준 입력이면 빈 입력의 해시가, 열린
# 파이프면 멈춤이 나온다. 그래서 판독 함수는 열린 파이프 아래에서 시험한다.
# ---------------------------------------------------------------------------
DG="$WORK/digests"; mkdir -p "$DG"
DG_EMPTY='e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
# dg_fill <src> <대상 맵 다이제스트> <구속 다이제스트> — 두 칸을 그 값으로 바꾼 사본을 낸다.
dg_fill() {
  awk -v t="$2" -v b="$3" '
    index($0, "**대상 맵 다이제스트**: ") == 1 { print "**대상 맵 다이제스트**: " t; next }
    index($0, "**구속 다이제스트**: ") == 1 { print "**구속 다이제스트**: " b; next }
    { print }' "$1"
}
# dg_val <output> <first field> — the TAB line's value.
dg_val() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print $2; exit }'; }
# dg_drv <manifest> <script> — the driver sourced in a child, MANIFEST set after it.
dg_drv() {
  ( cd "$repo_root" && CC_ORCH_SOURCE_ONLY=1 \
    bash -c 'd="$1"; m="$2"; s="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; eval "$s"' \
      _ "$DRIVER" "$1" "$2" )
}
# dg_env <manifest> <script> — the path handed over in the environment before sourcing.
dg_env() {
  ( cd "$repo_root" && MANIFEST="$1" CC_ORCH_SOURCE_ONLY=1 \
    bash -c 'd="$1"; s="$2"; set --; . "$d" >/dev/null 2>&1; set +e; eval "$s"' _ "$DRIVER" "$2" )
}
# The readers a seat would reach for, and the two serializations.
DG_READERS='manifest_header; echo; manifest_field "인가" "종료 지점"; manifest_plan_json; manifest_intent_line
manifest_targets; manifest_rule_lines; manifest_preauth_rows; manifest_autoadopt_rows
rule_setting_load; printf "%s\n" "$RULE_SETTING_TAB"
canonical_targets | shasum -a 256; binding_set_bytes | shasum -a 256'
# Manifest-shaped bytes on the pipe: a reader that reads stdin prints LEAK.
DG_LEAK='<!-- cc-run-manifest v1; run-id=LEAK; anchor-key=LEAK; -->
## 대상
- `target` | 별칭=LEAK | 원격 슬러그=LEAK/LEAK
## 의도
```text
LEAK
```
## 실행 계획
```json
{ "LEAK": 1 }
```
## 인가
**종료 지점**: LEAK
## 룰 설정
**LEAK**: 끔
'
DG_HOLD=3
# dg_pipe <out> <command…> — the command's stdin is a pipe that carries DG_LEAK
# and stays open DG_HOLD seconds. <out>.when reads `early` when the command
# ended before the pipe closed, `late` when it waited for the close.
dg_pipe() {
  local o="$1"; shift
  rm -f "$o.closed"
  { printf '%s' "$DG_LEAK"; sleep "$DG_HOLD"; : > "$o.closed"; } | {
    "$@" > "$o" 2> "$o.err"; echo $? > "$o.rc"
    if [ -e "$o.closed" ]; then echo late; else echo early; fi > "$o.when"
  }
}

# C1 — 두 칸이 자리표시 `-` 인 완성 초안에서 두 값을 얻고, 옮겨 적은 매니페스트가
# 진입 검사를 통과하며, 소싱 뒤 MANIFEST 를 넣어 다시 잰 값과 같다.
DGD="$DG/draft.md"; DGF="$DG/final.md"
mf_write "$DG/raw.md" " | dev 식별자=$A_DEV | 배포트리거 식별자=$A_DEP" "$A_DL" "$A_CC" "-"
dg_fill "$DG/raw.md" - - > "$DGD"
check "C1 전제: 초안의 두 칸이 자리표시다" "$(grep -cE '^\*\*(대상 맵|구속) 다이제스트\*\*: -$' "$DGD")" "2"
out=$(kd --digests "$DGD" 2>"$DG/c1.err"); rc=$?
check "C1 --digests 는 0 으로 끝난다" "$rc" "0"
check "C1 --digests 는 두 줄을 낸다" "$(printf '%s\n' "$out" | grep -c .)" "2"
check "C1 줄 순서와 머리말" "$(printf '%s\n' "$out" | awk -F'\t' '{ print $1 }' | paste -sd'|' -)" "대상 맵 다이제스트|구속 다이제스트"
check "C1 표준 오류는 비어 있다" "$(cat "$DG/c1.err")" ""
DG_T=$(dg_val "$out" '대상 맵 다이제스트'); DG_B=$(dg_val "$out" '구속 다이제스트')
case "$DG_T|$DG_B" in
  "$DG_EMPTY"*|*"|$DG_EMPTY") bad "C1 빈 입력 해시" "$out" ;;
  *) ok "C1 두 값 모두 빈 입력의 해시가 아니다" ;;
esac
dg_fill "$DGD" "$DG_T" "$DG_B" > "$DGF"
( cd "$repo_root" && CC_ORCH_SOURCE_ONLY=1 \
  bash -c 'd="$1"; m="$2"; e="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; ( check_manifest ) >/dev/null 2>"$e"' \
    _ "$DRIVER" "$DGF" "$DG/c1.check" ); rc=$?
if [ "$rc" = "0" ]; then
  ok "C1 두 값을 옮겨 적은 매니페스트가 check_manifest 를 통과한다"
else
  bad "C1 두 값을 옮겨 적은 매니페스트가 check_manifest 를 통과한다" "rc=$rc: $(tail -1 "$DG/c1.check")"
fi
DG_RE=$(dg_drv "$DGF" 'canonical_targets | shasum -a 256 | cut -d" " -f1; binding_set_bytes | shasum -a 256 | cut -d" " -f1' | paste -sd'|' -)
check "C1 소싱 뒤 MANIFEST 를 넣어 다시 잰 값과 같다" "$DG_RE" "$DG_T|$DG_B"
check "C1 --digests 는 초안을 바꾸지 않는다" "$(grep -cE '^\*\*(대상 맵|구속) 다이제스트\*\*: -$' "$DGD")" "2"

# C2 — 실패 범위. 2: 빈 경로·값 없음·다른 인자. 3: 없는 파일·디렉터리·읽을 수
# 없는 파일·종류 표지 없음·대상 행 없음·런 안. 모두 표준 출력이 비고 표준 오류는
# 한 줄이며 빈 입력의 해시가 나오지 않는다.
grep -v 'cc-run-manifest v1' "$DGD" > "$DG/nokind.md"
grep -v '^- `target`' "$DGD" > "$DG/notarget.md"
cp "$DGD" "$DG/unreadable.md"; chmod 000 "$DG/unreadable.md"
# dg_fail <name> <want rc> <args…>
dg_fail() {
  local name="$1" want="$2" o="$DG/fail.out" e="$DG/fail.err" rc; shift 2
  kd "$@" > "$o" 2> "$e"; rc=$?
  check "C2 $name → $want" "$rc" "$want"
  check "C2 $name 표준 출력은 비어 있다" "$(cat "$o")" ""
  check "C2 $name 표준 오류는 한 줄이다" "$(grep -c . "$e")" "1"
  if grep -q 'e3b0c442' "$o" "$e"; then
    bad "C2 $name 빈 입력 해시" "$(cat "$o" "$e")"
  else
    ok "C2 $name 빈 입력 해시가 나오지 않는다"
  fi
}
dg_fail '빈 경로' 2 --digests ''
dg_fail '값 없음' 2 --digests
dg_fail '--target 동반' 2 --digests "$DGD" $T
dg_fail '--apply-probe-sha 동반' 2 --digests "$DGD" --apply-probe-sha "$DGD"
dg_fail '--now 동반' 2 --digests "$DGD" --now "$NOW"
dg_fail '--plugin-candidates 동반' 2 --digests "$DGD" --plugin-candidates
dg_fail '--failover-candidates 동반' 2 --digests "$DGD" --failover-candidates
dg_fail '--preauth-candidates 동반' 2 --digests "$DGD" --preauth-candidates "$MF_REPO"
dg_fail '없는 파일' 3 --digests "$DG/none.md"
dg_fail '디렉터리' 3 --digests "$DG"
if [ "$(id -u)" = "0" ]; then
  ok "C2 읽을 수 없는 파일 — root 로 돌아 chmod 000 이 읽기를 막지 않으므로 건너뜀"
else
  dg_fail '읽을 수 없는 파일' 3 --digests "$DG/unreadable.md"
fi
chmod 600 "$DG/unreadable.md"
dg_fail '종류 표지 없음' 3 --digests "$DG/nokind.md"
dg_fail '대상 행 없음' 3 --digests "$DG/notarget.md"
check "C2 런 안에서는 3" "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --digests "$DGD" >/dev/null 2>&1; echo $?)" "3"
# 열린 파이프 아래에서도 실패는 파이프가 닫히기 전에 끝난다.
dg_c2_pipe() {
  kd --digests '' ; echo "rc=$?"
  kd --digests "$DG/notarget.md"; echo "rc=$?"
  kd --digests "$DG/nokind.md"; echo "rc=$?"
}
dg_pipe "$DG/c2p" dg_c2_pipe
check "C2 열린 파이프 아래에서도 끝난다" "$(cat "$DG/c2p.when")" "early"
check "C2 열린 파이프 아래의 종료 코드" "$(paste -sd' ' - < "$DG/c2p")" "rc=2 rc=3 rc=3"
check "C2 열린 파이프 아래의 표준 오류" "$(grep -c . "$DG/c2p.err")" "3"

# C3 — 티켓의 세 모양. 판독 함수와 두 직렬화를 열린 파이프 아래에서 부른다.
dg_pipe "$DG/c3env" dg_env "$DGF" "$DG_READERS"
check "C3 환경 변수로 넘김: 열린 파이프 아래에서 끝난다" "$(cat "$DG/c3env.when")" "early"
if grep -q LEAK "$DG/c3env"; then bad "C3 환경 변수로 넘김: 표준 입력을 읽었다" "$(grep -m 3 LEAK "$DG/c3env")"
else ok "C3 환경 변수로 넘김: 출력에 LEAK 표지가 없다"; fi
dg_pipe "$DG/c3empty" dg_drv '' "$DG_READERS"
check "C3 열린 파이프: 빈 MANIFEST 의 판독이 끝난다" "$(cat "$DG/c3empty.when")" "early"
if grep -q LEAK "$DG/c3empty"; then bad "C3 열린 파이프: 표준 입력을 읽었다" "$(grep -m 3 LEAK "$DG/c3empty")"
else ok "C3 열린 파이프: 빈 MANIFEST 의 판독에 LEAK 표지가 없다"; fi
dg_pipe "$DG/c3set" dg_drv "$DGF" 'canonical_targets | shasum -a 256 | cut -d" " -f1; binding_set_bytes | shasum -a 256 | cut -d" " -f1'
check "C3 소싱 뒤 설정: 열린 파이프 아래에서 끝난다" "$(cat "$DG/c3set.when")" "early"
check "C3 소싱 뒤 설정: 고정물의 기록값이 그대로 나온다" "$(paste -sd'|' - < "$DG/c3set")" "$DG_T|$DG_B"
dg_pipe "$DG/c3kd" kd --digests "$DGF"
check "C3 --digests 도 열린 파이프 아래에서 끝난다" "$(cat "$DG/c3kd.when")" "early"
check "C3 --digests 의 값은 열린 파이프 아래에서도 같다" \
  "$(dg_val "$(cat "$DG/c3kd")" '대상 맵 다이제스트')|$(dg_val "$(cat "$DG/c3kd")" '구속 다이제스트')" "$DG_T|$DG_B"

# 원본 검사 — run.sh 에서 "$MANIFEST" 를 피연산자로 넘기는 줄은 모두 같은 줄에
# `</dev/null` 을 갖는다. 판독이 아닌 줄의 모양은 아래 제외 목록이다: 주석, `[ -n/-f/-z ]`
# 검사(그 검사를 지난 cat 포함), 비교, 대입, dirname/basename 경로 계산, printf 인자,
# `bash -c` 로 넘기는 함수 인자.
DG_SCAN=$(awk '
  index($0, "\"$MANIFEST\"") == 0 { next }
  /^[[:space:]]*#/ { next }
  /\[ -[nfzd] "\$\{?MANIFEST/ { next }
  /= "\$MANIFEST" \]/ { next }
  /[A-Z_]+="\$MANIFEST"/ { next }
  /(dirname|basename) "\$MANIFEST"/ { next }
  /printf '"'"'[^'"'"']*'"'"' "\$MANIFEST"/ { next }
  /'"'"' _ "\$gate"/ { next }
  index($0, "\"$MANIFEST\" </dev/null") > 0 { n++; next }
  { print NR ": " $0 }
  END { print "N=" n + 0 }' "$DRIVER")
DG_SCAN_N=$(printf '%s\n' "$DG_SCAN" | sed -n 's/^N=//p')
DG_SCAN_BAD=$(printf '%s\n' "$DG_SCAN" | grep -v '^N=' || true)
check "원본 검사: \"\$MANIFEST\" 판독 줄은 모두 </dev/null 을 갖는다" "$DG_SCAN_BAD" ""
if [ "${DG_SCAN_N:-0}" -ge 30 ]; then ok "원본 검사: 차단된 판독 줄을 ${DG_SCAN_N}개 찾았다"
else bad "원본 검사: 차단된 판독 줄 수" "${DG_SCAN_N:-0}개 — 검사가 빈 집합을 훑었다"; fi

# 행 0개 원천 + 파일의 auto-adopt — 「없음으로 답함」 은 적용이지 빈칸이 아니다.
CW_ROWS_SAVE="$CW_ROWS"; CW_ROWS=''
cw_write "$CW"
out=$(kc 'auto-adopt = 판단 부류=인용-갱신 | 상한=없음 | 심각도 상한=minor | 사유=a
[Nharu/cc-cmds]
act-allow = 형태=gh pr | 사유=a')
check "자동 채택·사전 인가 행 0개 원천 + 파일 값 → 빈칸 0" "$(cnt "$out" 빈칸 '')" "0"
check "행 0개 원천의 자동 채택은 적용 없음" "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="auto-adopt" { print $4 }')" "없음"
check "행 0개 원천의 권한 행은 대상별 필드뿐" "$(cnt "$out" 권한 auto-adopt)$(cnt "$out" 권한 act-allow)" "00"
CW_ROWS="$CW_ROWS_SAVE"

# 금지 부류로 표류한 원천 행은 권한으로 싣지 않고 이름 붙여 묻는다.
CW_ROWS_SAVE="$CW_ROWS"
CW_ROWS='- `자동 채택` | 판단 부류=팀-구성 | 상한=없음 | 심각도 상한=minor | 사유=x'
cw_write "$CW"
out=$(kc '')
check "금지 부류 원천 행은 권한 행이 없다" "$(cnt "$out" 권한 auto-adopt)" "0"
check "금지 부류 원천 행은 이어받지 않음 금지 부류" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="auto-adopt" { print $4 }')" "금지 부류"
CW_ROWS="$CW_ROWS_SAVE"

# 거절 — 세 변수 각각.
cw_write "$CW"
for v in CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID; do
  out=$(env "$v=x" "$BASH" "$HELPER" --carry "$CW" --kickoff-at "$KAT" --expect-sha256 "$(sha_of "$CW")" 2>/dev/null); rc=$?
  check "--carry 는 $v 가 있으면 비영으로 거절한다" "$([ "$rc" != "0" ] && echo 비영 || echo 0)" "비영"
  check "--carry 거절 때 $v 에서 stdout 은 비어 있다" "$out" ""
done
check "--carry 는 --target 과 함께 쓰지 않는다" "$(kd --carry "$CW" --kickoff-at "$KAT" --expect-sha256 "$(sha_of "$CW")" $T >/dev/null 2>&1; echo $?)" "2"
check "--kickoff-at 만 따로 쓰면 용법 오류" "$(kd $T --kickoff-at "$KAT" >/dev/null 2>&1; echo $?)" "2"

# 마감 — 세 표기가 고쳐 쓴 뒤 같은 간격, 그리고 run.sh 의 판독기와 같은 순간.
dl_inst() {
  CC_ORCH_SOURCE_ONLY=1 bash -c 'd="$1"; x="$2"; set --; . "$d" >/dev/null 2>&1; set +e; deadline_instant "$x"' _ "$DRIVER" "$1" 2>/dev/null
}
dl_row() { cw_write "$CW"; kc '' | awk -F'\t' '$1=="마감" { print $2"|"$3"|"$4 }'; }
ivs=''
for d in '2026-10-09T12:00:00Z' '2026-10-09T21:00:00+09:00' '2026-10-09T21:00:00+0900'; do
  CW_DL="$d"; r=$(dl_row)
  case "$r" in ok\|*) ;; *) bad "마감 '$d'" "ok 가 아니다: $r" ;; esac
  ivs="$ivs ${r##*|}"
  abs=$(printf '%s' "$r" | cut -d'|' -f2)
  check "마감 '$d' 의 새 절대값을 deadline_instant 가 킥오프+간격으로 읽는다" "$(dl_inst "$abs")" "$((KAT_E + 32400))"
done
check "Z·±HH:MM·±HHMM 세 표기가 같은 간격을 낸다" "$ivs" " 32400 32400 32400"
CW_KO='2026-10-09T12:00:00+0900'; CW_DL='2026-10-09T21:00:00+09:00'; r=$(dl_row)
check "±HHMM 킥오프 일시도 넓게 읽는다" "${r##*|}" "32400"
# 다시 잡은 마감은 deadline-resolve.sh 의 렌더로 쓴다 — 지워진 시간 프로그램 변수를 부르면
# jq 가 실패해 이어받은 마감마다 형식 오류가 된다.
CW_KO='2026-10-09T03:00:00Z'; CW_DL='2026-10-09T12:00:00Z'; r=$(dl_row)
check "--carry 는 이어받은 마감을 형식 오류 없이 낸다" "${r%%|*}" "ok"
check "오케스트레이터에 KD_JQ_TIME 참조가 없다" "$(cat "$ORCH"/*.sh | grep -c 'KD_JQ_TIME')" "0"
CW_KO='2026-10-09T03:00:00Z'
for d in '2026-10-09T21:00:00+99:99' '2026-10-09T21:00:00+1500' '2026-13-09T21:00:00+09:00'; do
  CW_DL="$d"
  check "범위 밖 마감 '$d' 는 사유 토큰" "$(dl_row | cut -d'|' -f1)" "범위 밖"
done
CW_DL='2026-10-09T21:00:00'
check "영역 없는 마감은 사유 토큰" "$(dl_row | cut -d'|' -f1)" "영역 없음"
CW_DL='2026-10-09T02:00:00Z'
check "0 이하의 간격은 사유 토큰" "$(dl_row | cut -d'|' -f1)" "간격 없음"
CW_DL='2026-10-09T12:00:00Z'
cw_write "$CW"
r=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off kd --now "$NOW" --carry "$CW" --kickoff-at '2026-09-01T00:00:00Z' --expect-sha256 "$(sha_of "$CW")" \
    | awk -F'\t' '$1=="마감" { print $2 }')
check "다시 잡은 마감이 지났으면 사유 토큰" "$r" "과거 시각"
CW_DL='없음'
check "이전 마감 없음은 사유 토큰" "$(dl_row | cut -d'|' -f1)" "마감 없음"
CW_DL='2026-10-09T12:00:00Z'

# --carry --auto — 이전 간격을 옮길 수 없으면 재킥오프 행의 길이로 물러선다.
dl_auto() { cw_write "$CW"; kc '' "$@" | awk -F'\t' '$1=="마감" { print $2"|"$3"|"$4"|"$5 }'; }
CW_ROWS_SAVE="$CW_ROWS"
CW_ROWS="$CW_ROWS
- \`재킥오프\` | 연쇄 상한=3 | 길이=PT48H0M0S | 사유=밤새 이어 간다"
CW_DL='2026-10-09T21:00:00'
r=$(dl_auto --auto)
check "--carry --auto: 간격을 못 옮기면 길이로 물러서 ok 를 낸다" "${r%%|*}" "ok"
check "--carry --auto: 물러선 줄은 출처=길이 를 싣는다" "${r##*|}" "출처=길이"
check "--carry --auto: 물러선 마감은 킥오프 일시 + 길이의 순간이다" "$(dl_inst "$(printf '%s' "$r" | cut -d'|' -f2)")" "$((KAT_E + 172800))"
check "--carry --auto: 물러선 줄의 간격 칸은 길이의 초다" "$(printf '%s' "$r" | cut -d'|' -f3)" "172800"
check "--carry --auto: 물러선 마감은 ±HH:MM 오프셋으로 쓴다" \
  "$(printf '%s' "$r" | cut -d'|' -f2 | grep -cE '[+-][0-9]{2}:[0-9]{2}$')" "1"
check "--auto 없는 --carry 는 같은 원천에서 기존 사유 토큰을 낸다" "$(dl_auto | cut -d'|' -f1)" "영역 없음"
CW_DL='2026-10-09T12:00:00Z'
r=$(dl_auto --auto)
check "--carry --auto: 간격을 옮길 수 있으면 이전 간격이고 출처 칸이 없다" "$(printf '%s' "$r" | cut -d'|' -f3)|$(printf '%s' "$r" | cut -d'|' -f4)" "32400|"
CW_ROWS="$CW_ROWS_SAVE"
CW_DL='2026-10-09T21:00:00'
check "--carry --auto: 재킥오프 행이 없는 원천은 물러서지 않는다" "$(dl_auto --auto | cut -d'|' -f1)" "영역 없음"
CW_DL='2026-10-09T12:00:00Z'
check "--auto 는 --carry 와 함께만 쓴다" "$(kd $T --auto >/dev/null 2>&1; echo $?)" "2"

# 해시 — 틀린 해시는 아무것도 내지 않고, 사본을 뜬 뒤 원천이 바뀌어도 사본의 값을 낸다.
cw_write "$CW"
out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off kd --now "$NOW" --carry "$CW" --kickoff-at "$KAT" \
      --expect-sha256 "$(printf '%064d' 0)" 2>"$WORK/carry.err"); rc=$?
check "틀린 --expect-sha256 은 비영" "$([ "$rc" != "0" ] && echo 비영 || echo 0)" "비영"
check "틀린 --expect-sha256 에서 stdout 은 비어 있다" "$out" ""
check "틀린 --expect-sha256 에서 stderr 는 한 줄" "$(grep -c . "$WORK/carry.err")" "1"
# 원천을 FIFO 로 두면 처음 연 쪽은 원래 바이트를, 다시 연 쪽은 바뀐 바이트를 읽는다.
# 도우미가 사본만 읽으면 둘째 쓰기는 끝내 읽히지 않는다.
FIFO="$WORK/carry.fifo"; rm -f "$FIFO"
if mkfifo "$FIFO" 2>/dev/null; then
  ORIG=$(cat "$CW"); want=$(sha_of "$CW")
  CHANGED=$(printf '%s\n' "$ORIG" | sed 's/^\*\*사다리 가용 단 수\*\*: 4$/**사다리 가용 단 수**: 2/')
  ( printf '%s\n' "$ORIG" > "$FIFO"; sleep 1; printf '%s\n' "$CHANGED" > "$FIFO" ) &
  wpid=$!
  out=$(CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off kd --now "$NOW" --carry "$FIFO" --kickoff-at "$KAT" --expect-sha256 "$want" 2>/dev/null)
  kill "$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null
  check "사본을 뜬 뒤 원천이 바뀌어도 적용 행은 사본의 값이다" \
    "$(printf '%s\n' "$out" | awk -F'\t' '$1=="적용" && $3=="ladder-rungs" { print $4 }')" "4"
  rm -f "$FIFO"
else
  bad "사본 갈고리" "mkfifo 를 쓸 수 없다"
fi
# 사본은 도우미가 끝나면 남지 않는다.
check "개인 사본은 끝나면 지워진다" "$(ls "${TMPDIR:-/tmp}" 2>/dev/null | grep -c '^cc-kickoff-carry\.' || true)" "0"

# ---------------------------------------------------------------------------
# --plugin-candidates — 세션 계정과 레인 인벤토리 계정의 사용자 키를 허용·후보로
# 나누고, 후보에는 설치된 플러그인의 설명 첫 줄을 붙인다
# ---------------------------------------------------------------------------
PC_A="$WORK/pc-acct-a"; PC_B="$WORK/pc-acct-b"; PC_X="$WORK/pc-xdg"
mkdir -p "$PC_A/plugins" "$PC_B" "$PC_X/cc-lane" "$WORK/pc-inst/figma/.claude-plugin"
printf '{"description":"Figma 디자인 도구\\n둘째 줄"}\n' > "$WORK/pc-inst/figma/.claude-plugin/plugin.json"
printf '{"version":2,"plugins":{"figma@claude-plugins-official":[{"scope":"user","installPath":"%s"}],"typesafe@typesafe-ai":[{"scope":"user","installPath":"%s/none"}]}}\n' \
  "$WORK/pc-inst/figma" "$WORK" > "$PC_A/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"swift-lsp@claude-plugins-official":true,"cc-cmds@inline":true,"x@builtin":true}}\n' > "$PC_A/settings.json"
printf '{"enabledPlugins":{"slack@claude-plugins-official":true}}\n' > "$PC_B/settings.json"
printf '{"accounts":[{"config_dir":"%s"}]}\n' "$PC_B" > "$PC_X/cc-lane/accounts.json"
pc() { CLAUDE_CONFIG_DIR="$PC_A" XDG_CONFIG_HOME="$PC_X" kd --plugin-candidates "$@"; }
out=$(pc); rc=$?
check "--plugin-candidates 는 0 으로 끝난다" "$rc" "0"
check "--plugin-candidates 의 허용 줄은 seed 키다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="허용" { print $2 }' | paste -sd' ' -)" "typesafe@typesafe-ai"
check "--plugin-candidates 의 후보는 허용 키·@inline·@builtin 을 뺀 두 계정의 사용자 키다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="후보" { print $2 }' | paste -sd' ' -)" \
  "figma@claude-plugins-official slack@claude-plugins-official swift-lsp@claude-plugins-official"
check "--plugin-candidates 의 설명은 설치 경로 plugin.json 의 첫 줄이다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="후보" && $2=="figma@claude-plugins-official" { print $3 }')" "Figma 디자인 도구"
check "--plugin-candidates 의 설명이 없으면 - 다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="후보" && $2=="slack@claude-plugins-official" { print $3 }')" "-"
check "--plugin-candidates 는 --target 과 함께 쓰지 않는다" "$(pc $T >/dev/null 2>&1; echo $?)" "2"
check "--plugin-candidates 는 --now 와 함께 쓰지 않는다" "$(pc --now "$NOW" >/dev/null 2>&1; echo $?)" "2"
check "--plugin-candidates 도 런 안에서는 3" "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --plugin-candidates >/dev/null 2>&1; echo $?)" "3"
# 인벤토리가 심볼릭 링크면 그 계정은 후보에 더하지 않는다 — 판정 불가 조건이 후보
# 목록을 바꾸지 않는다.
PC_XL="$WORK/pc-xdg-link"; mkdir -p "$PC_XL/cc-lane"
ln -s "$PC_X/cc-lane/accounts.json" "$PC_XL/cc-lane/accounts.json"
check "--plugin-candidates: 심볼릭 링크 인벤토리의 계정은 읽지 않는다" \
  "$(CLAUDE_CONFIG_DIR="$PC_A" XDG_CONFIG_HOME="$PC_XL" kd --plugin-candidates | awk -F'\t' '$1=="후보" { print $2 }' | paste -sd' ' -)" \
  "figma@claude-plugins-official swift-lsp@claude-plugins-official"
printf '{"plugins":[]}\n' > "$PC_B/plugins.json.unused"
mkdir -p "$PC_B/plugins"; printf '[]\n' > "$PC_B/plugins/installed_plugins.json"
check "--plugin-candidates: 모양이 틀린 설치 기록은 키를 더하지 않고 후보는 그대로다" \
  "$(pc | awk -F'\t' '$1=="후보" { print $2 }' | paste -sd' ' -)" \
  "figma@claude-plugins-official slack@claude-plugins-official swift-lsp@claude-plugins-official"
rm -f "$PC_B/plugins/installed_plugins.json" "$PC_B/plugins.json.unused"
out=$(pc --confirmed slack@claude-plugins-official --released ghost@m --released figma@claude-plugins-official); rc=$?
check "--plugin-candidates --confirmed·--released 는 0 으로 끝난다" "$rc" "0"
check "--confirmed 키는 후보에서 빠지고 --released 키는 계정에 없어도 후보다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="후보" { print $2 }' | paste -sd' ' -)" \
  "figma@claude-plugins-official ghost@m swift-lsp@claude-plugins-official"
check "--released 후보의 설명은 킥오프 기본값이다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="후보" && ($2=="ghost@m" || $2=="figma@claude-plugins-official") { print $3 }' | paste -sd'|' -)" \
  "킥오프 기본값|킥오프 기본값"
check "--released 는 시드 키를 후보로 만들지 않는다" \
  "$(pc --released typesafe@typesafe-ai | awk -F'\t' '$1=="후보" && $2=="typesafe@typesafe-ai"' | grep -c . || true)" "0"
check "--confirmed 의 키 모양이 틀리면 2" "$(pc --confirmed notakey >/dev/null 2>&1; echo $?)" "2"
check "--released 는 --plugin-candidates 와 함께만 쓴다" "$(kd $T --released ghost@m >/dev/null 2>&1; echo $?)" "2"

# ---------------------------------------------------------------------------
# --preauth-candidates — 대상 작업 트리의 추적 파일 흔적으로 사전 인가 행 후보를 낸다.
# 픽스처 레포 넷(빌드 래퍼, Xcode, Android, Maestro)과 흔적 없는 레포 하나.
# ---------------------------------------------------------------------------
pac_repo() {  # pac_repo <이름> <경로=내용>... — 그 파일들을 커밋한 레포 경로
  local d="$WORK/pac-$1" kv
  shift
  rm -rf "$d"; mkdir -p "$d"
  for kv in "$@"; do
    mkdir -p "$d/$(dirname "${kv%%=*}")"
    printf '%s\n' "${kv#*=}" > "$d/${kv%%=*}"
  done
  ( cd "$d" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -q -m init ) >/dev/null 2>&1
  printf '%s' "$d"
}
pac() { kd --preauth-candidates "$1" | awk -F'\t' '$1=="후보" { print $2 }'; }
PAC_W=$(pac_repo wrap 'gradlew=#!/bin/sh' 'mvnw=#!/bin/sh')
check "--preauth-candidates: 루트 빌드 래퍼마다 ./ 를 붙인 러너 행 하나" \
  "$(pac "$PAC_W" | sed 's/ | 사유=.*//' | paste -sd'|' -)" "형태=bash ./gradlew|형태=bash ./mvnw"
PAC_WS=$(pac_repo wrapsub 'android/gradlew=#!/bin/sh')
check "--preauth-candidates: 하위 디렉터리의 래퍼는 경로 그대로다" \
  "$(pac "$PAC_WS" | sed 's/ | 사유=.*//')" "형태=bash android/gradlew"
PAC_L=$(pac_repo locks 'package-lock.json={}' 'yarn.lock=x' 'pnpm-lock.yaml=x' 'sub/package-lock.json={}')
check "--preauth-candidates: 루트 잠금 파일마다 준비후보 줄 하나이고 사전 인가 후보는 아니다" \
  "$(kd --preauth-candidates "$PAC_L" | awk -F'\t' '{ print $1 ":" $2 ":" $3 }' | paste -sd'|' -)" \
  "준비후보:npm ci --no-audit:package-lock.json|준비후보:yarn install --frozen-lockfile:yarn.lock|준비후보:pnpm install --frozen-lockfile:pnpm-lock.yaml"

# --probe-check — 초안의 실행 준비·래퍼 행·근거 실행을 대조기에 물어 맞음·어긋남을 낸다
PK_D="$WORK/pk-draft.md"
printf '%s\n' \
  '- `target` | 별칭=app | 메인 워크트리=/x/app | 실행 준비=npm ci --no-audit' \
  '- `target` | 별칭=web | 메인 워크트리=/x/web | 실행 준비=yarn install --frozen-lockfile' \
  '- `사전 인가` | 형태=npm ci --no-audit | 사유=실행 준비' \
  '- `사전 인가` | 형태=bash ./gradlew test | 사유=시험' \
  '- `종료 절` | id=C1 | 문면=시험이 통과한다 | 근거 실행=bash ./gradlew test' \
  '- `종료 절` | id=C2 | 문면=다른 시험 | 근거 실행=bash ./mvnw verify' > "$PK_D"
out=$(kd --probe-check "$PK_D"); rc=$?
check "--probe-check 는 0 으로 끝난다" "$rc" "0"
check "--probe-check: 통째로 적은 행이 있는 준비·래퍼·근거 실행은 맞음 이다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "맞음" && $2 !~ /^스크립트 / { print $2 ":" $3 }' | paste -sd'|' -)" \
  "준비 app:npm ci --no-audit|래퍼:bash ./gradlew test|근거 실행 C1:bash ./gradlew test"
check "--probe-check: 행이 없는 준비와 근거 실행은 어긋남 과 대조기 판정을 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "어긋남" && $2 !~ /^스크립트 / { print $2 ":" $3 ":" $4 }' | paste -sd'|' -)" \
  "준비 web:yarn install --frozen-lockfile:P=0 형태=없음|근거 실행 C2:bash ./mvnw verify:P=0 형태=없음"
check "--probe-check: 메인 워크트리가 없는 대상의 인터프리터 근거 실행은 베이스 끝 판독 불가 다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$2 ~ /^스크립트 / { print $1 ":" $2 ":" $4 }' | paste -sd'|' -)" \
  "어긋남:스크립트 C1:베이스 끝 판독 불가|어긋남:스크립트 C2:베이스 끝 판독 불가"

# --probe-check 의 스크립트 줄 — 인터프리터로 시작하는 근거 실행마다 스크립트 자리를
# 대상의 베이스 끝·실행 복사·확인 스크립트 행·메인 워크트리 파일과 대조해, 여덟
# 사유 가운데 첫 일치 하나 또는 맞음 을 낸다.
PKS="$WORK/pks-repo"
git init -q -b main "$PKS"
mkdir -p "$PKS/scripts" "$PKS/docs/pipeline-run/R1.verify"
printf 'echo tracked\n' > "$PKS/scripts/tracked.sh"
printf 'echo root\n' > "$PKS/tracked-root.sh"
(cd "$PKS" && git add scripts tracked-root.sh && git -c user.name=t -c user.email=t@t commit -q -m base)
printf 'echo ok\n' > "$PKS/docs/pipeline-run/R1.verify/ok.sh"
printf 'echo bad\n' > "$PKS/docs/pipeline-run/R1.verify/bad.sh"
printf 'echo norow\n' > "$PKS/docs/pipeline-run/R1.verify/norow.sh"
PKS_OK=$(shasum -a 256 "$PKS/docs/pipeline-run/R1.verify/ok.sh" | cut -d' ' -f1)
PKS_V=docs/pipeline-run/R1.verify
PKS_D="$WORK/pks-draft.md"
printf '%s\n' \
  "- \`target\` | 별칭=app | 메인 워크트리=$PKS | 베이스 브랜치=main | 실행 복사=$PKS_V/ok.sh,$PKS_V/bad.sh,$PKS_V/norow.sh,scripts/tracked.sh" \
  "- \`확인 스크립트\` | 대상=app | 경로=$PKS_V/ok.sh | sha256=$PKS_OK" \
  "- \`확인 스크립트\` | 대상=app | 경로=$PKS_V/bad.sh | sha256=$(printf '%064d' 0)" \
  '- `종료 절` | id=S1 | 문면=a | 근거 실행=bash -c true' \
  '- `종료 절` | id=S2 | 문면=a | 근거 실행=bash /tmp/x.sh' \
  '- `종료 절` | id=S3 | 문면=a | 근거 실행=bash nothere.sh' \
  '- `종료 절` | id=S4 | 문면=a | 근거 실행=bash scripts/none.sh' \
  '- `종료 절` | id=S5 | 문면=a | 근거 실행=bash scripts/tracked.sh' \
  "- \`종료 절\` | id=S6 | 문면=a | 근거 실행=bash $PKS_V/norow.sh" \
  "- \`종료 절\` | id=S7 | 문면=a | 근거 실행=bash $PKS_V/bad.sh" \
  "- \`종료 절\` | id=S8 | 문면=a | 근거 실행=bash -x ./$PKS_V/ok.sh dev" \
  '- `종료 절` | id=S9 | 문면=a | 근거 실행=bash tracked-root.sh' \
  '- `종료 절` | id=S10 | 문면=a | 근거 실행=make test' > "$PKS_D"
out=$(kd --probe-check "$PKS_D"); rc=$?
check "--probe-check: 스크립트 줄이 있는 초안도 0 으로 끝난다" "$rc" "0"
check "--probe-check: 스크립트 줄은 일곱 사유와 맞음 을 절마다 하나씩 낸다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$2 ~ /^스크립트 / { print $2 "=" ($1 == "맞음" ? "맞음" : $4) }' | paste -sd'|' -)" \
  "스크립트 S1=스크립트 자리 판독 불가|스크립트 S2=절대 경로|스크립트 S3=이름만 — 추적되지 않음|스크립트 S4=추적도 복사도 아님|스크립트 S5=추적되는데 복사 목록에 있음|스크립트 S6=확인 스크립트 행 없음|스크립트 S7=해시 불일치|스크립트 S8=맞음|스크립트 S9=맞음"
check "--probe-check: 스크립트 줄의 셋째 칸은 근거 실행 형태 그대로다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "스크립트 S8" { print $3 }')" "bash -x ./$PKS_V/ok.sh dev"
rm -f "$PKS/docs/pipeline-run/R1.verify/ok.sh"
check "--probe-check: 메인 워크트리에 파일이 없는 확인 스크립트는 해시 불일치 다" \
  "$(kd --probe-check "$PKS_D" | awk -F'\t' '$2 == "스크립트 S8" { print $1 ":" $4 }')" "어긋남:해시 불일치"
PKS_DB="$WORK/pks-draft-base.md"
awk '{ sub(/ 베이스 브랜치=main /, " 베이스 브랜치=nope "); print }' "$PKS_D" > "$PKS_DB"
check "--probe-check: 베이스 끝을 읽지 못하면 베이스 끝 판독 불가 다" \
  "$(kd --probe-check "$PKS_DB" | awk -F'\t' '$2 == "스크립트 S4" || $2 == "스크립트 S2" { print $2 "=" $4 }' | paste -sd'|' -)" \
  "스크립트 S2=절대 경로|스크립트 S4=베이스 끝 판독 불가"
check "--probe-check 는 다른 인자와 함께 쓰지 않는다" "$(kd --probe-check "$PK_D" $T >/dev/null 2>&1; echo $?)" "2"
check "--probe-check 의 초안을 읽을 수 없으면 3" "$(kd --probe-check "$WORK/pk-missing.md" >/dev/null 2>&1; echo $?)" "3"
PAC_X=$(pac_repo xcode 'App.xcodeproj/project.pbxproj=x')
check "--preauth-candidates: Xcode 흔적은 기기 정리 짝을 단 simctl·xcodebuild 두 행" \
  "$(pac "$PAC_X" | sed 's/ | 사유=.*//' | paste -sd'|' -)" \
  "형태=xcrun simctl | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=기기 정리|형태=xcodebuild | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=기기 정리"
check "--preauth-candidates: 후보의 설명은 흔적 경로다" \
  "$(kd --preauth-candidates "$PAC_X" | awk -F'\t' '$1=="후보" { print $3 }' | sort -u)" "App.xcodeproj"
PAC_A=$(pac_repo android 'app/build.gradle=plugins { id "com.android.application" }' 'lib/build.gradle=plugins { id "java" }')
check "--preauth-candidates: Android 앱 빌드 파일은 emulator·avdmanager(기기 정리)·adb 세 행" \
  "$(pac "$PAC_A" | sed 's/ | 사유=.*//' | paste -sd'|' -)" \
  "형태=emulator -avd | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=기기 정리|형태=avdmanager | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=기기 정리|형태=adb | 표면=트리밖쓰기 | 도달=기기전역"
PAC_M=$(pac_repo maestro '.maestro/login.yaml=appId: x')
check "--preauth-candidates: Maestro 흐름 디렉터리는 maestro 행 하나" \
  "$(pac "$PAC_M" | sed 's/ | 사유=.*//')" "형태=maestro | 표면=트리밖쓰기 | 도달=기기전역"
PAC_N=$(pac_repo none 'README.md=x' 'lib/build.gradle=plugins { id "java" }')
check "--preauth-candidates: 흔적이 없으면 후보도 없고 0 이다" \
  "$(kd --preauth-candidates "$PAC_N" | grep -c . || true)|$(kd --preauth-candidates "$PAC_N" >/dev/null 2>&1; echo $?)" "0|0"
check "--preauth-candidates 는 다른 인자와 함께 쓰지 않는다" \
  "$(kd --preauth-candidates "$PAC_N" $T >/dev/null 2>&1; echo $?)" "2"
check "--preauth-candidates 의 작업 트리가 디렉터리가 아니면 2" \
  "$(kd --preauth-candidates "$WORK/pac-missing" >/dev/null 2>&1; echo $?)" "2"

# ---------------------------------------------------------------------------
# plugin-allow — 킥오프가 읽는 계정 디렉터리로 키마다 시드·켬·미설치·판정 불가를
# 가린다. 계정은 파일 머리에서 고정한 CLAUDE_CONFIG_DIR 와, XDG_CONFIG_HOME 아래
# 레인 인벤토리가 더하는 디렉터리다.
# ---------------------------------------------------------------------------
PA="$CLAUDE_CONFIG_DIR"
PA_N='notion@claude-plugins-official'; PA_F='figma@claude-plugins-official'
PA_SEED=$(grep -E '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$' "$ORCH/plugin-allow.seed" | sed -n 1p)
PA_X="$WORK/pa-xdg"   # 인벤토리 없는 XDG — 파일이 정하는 사례만 이 아래에 만든다
pa_reset() {
  rm -rf "$PA" "$PA_X"; mkdir -p "$PA/plugins" "$PA_X/cc-lane"
  printf '{"version":2,"plugins":{"%s":[{"scope":"user"}]}}\n' "$PA_N" > "$PA/plugins/installed_plugins.json"
  printf '{"enabledPlugins":{"%s":false}}\n' "$PA_F" > "$PA/settings.json"
}
# pk <file content> [helper args…] — the main mode against the account fixture.
pk() { XDG_CONFIG_HOME="$PA_X" kf "$@" $T; }
# pr <output> — `<적용|사유 토큰>|<범위>|<값>|<출처>` for each plugin-allow row.
pr() { printf '%s\n' "$1" | awk -F'\t' '($1=="적용" || $1=="무시") && $3=="plugin-allow" { print ($1=="적용" ? "적용" : $6) "|" $2 "|" $4 "|" $5 }'; }
# pst <file content> <key> — the token of the run-wide line `plugin-allow = <key>`.
pst() { st "$(pk "plugin-allow = $1")" plugin-allow; }
# pmsg <key> — the reason text of that row.
pmsg() { printf '%s\n' "$(pk "plugin-allow = $1")" | awk -F'\t' '$1=="무시" && $3=="plugin-allow" { print $7; exit }'; }
[ -n "$PA_SEED" ] && ok "전제: 시드에 키가 있다" || bad "전제" "plugin-allow.seed 에 키가 없다"

pa_reset
out=$(pk "plugin-allow = $PA_N")
check "plugin-allow: 런 전역의 설치된 키는 적용" "$(pr "$out")" "적용|런|$PA_N|파일:1"
check "plugin-allow: 적용 행은 권한 확대 표지를 단다" "$(col "$out" plugin-allow 6)" "1"
check "plugin-allow: 효과 줄" "$(col "$out" plugin-allow 7)" \
  "이 플러그인을 이 런의 모든 대상·모든 스테이지 세션에서 켭니다 — 라우터 교대는 끈 채로 둡니다"
check "plugin-allow: settings.json 에 false 로만 있는 키도 켬이다" "$(pst "$PA_F")" "적용"
out=$(pk "[Nharu/cc-cmds]
plugin-allow = $PA_F")
check "plugin-allow: 레포 구획에만 적은 키는 자리 틀림 없이 적용" "$(pr "$out")" "적용|Nharu/cc-cmds|$PA_F|파일:2"
out=$(pk "plugin-allow = $PA_N
plugin-allow = $PA_F")
check "plugin-allow: 같은 범위의 다른 두 키는 둘 다 적용" "$(pr "$out" | cut -d'|' -f1,3 | paste -sd' ' -)" "적용|$PA_N 적용|$PA_F"
out=$(pk "plugin-allow = $PA_N
plugin-allow = $PA_N")
check "plugin-allow: 같은 범위의 같은 키는 뒤엣것이 중복" "$(pr "$out" | cut -d'|' -f1 | paste -sd' ' -)" "적용 중복"
for v in notion cc-cmds@inline x@builtin 'a b@m' 'a@m@n'; do
  check "plugin-allow '$v' → 형식 오류" "$(pst "$v")" "형식 오류"
done
check "plugin-allow: 값 앞뒤 공백은 뗀다" "$(pr "$(pk "plugin-allow =   $PA_N  ")" | cut -d'|' -f1,3)" "적용|$PA_N"
check "plugin-allow: 시드 키는 시드" "$(pst "$PA_SEED")" "시드"
check "plugin-allow: 어느 계정에도 없는 키는 미설치" "$(pst ghost@m)" "미설치"
out=$(pk "plugin-allow = $PA_N
[Nharu/cc-cmds]
plugin-allow = $PA_N
plugin-allow = $PA_F")
check "plugin-allow: 범위가 다른 같은 키는 런 전역 하나로 접힌다" \
  "$(pr "$out" | cut -d'|' -f1-3 | paste -sd' ' -)" "적용|런|$PA_N 적용|Nharu/cc-cmds|$PA_F"
out=$(pk "[Nharu/other]
plugin-allow = $PA_N")
check "plugin-allow: 대상이 아닌 구획의 키는 행이 없다" "$(pr "$out" | grep -c . || true)" "0"

# 환경변수 — 쉼표 목록이 파일의 런 전역 줄을 통째로 갈아 끼운다.
PE=CC_CMDS_AUTOPILOT_DEFAULT_PLUGIN_ALLOW
# pe <value> — the main mode with the variable set, against the fixture file $F.
pe() { env -u CC_PIPELINE_RUN_ID "$PE=$1" XDG_CONFIG_HOME="$PA_X" CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" "$BASH" "$HELPER" --now "$NOW" $T; }
printf 'plugin-allow = %s\n[Nharu/cc-cmds]\nplugin-allow = %s\n' "$PA_F" "$PA_N" > "$F"
out=$(pe "$PA_N , $PA_F")
check "PLUGIN_ALLOW: 원소마다 적용, 파일의 런 전역 줄은 숨고 레포 구획의 같은 키는 접힌다" \
  "$(pr "$out" | paste -sd' ' -)" "적용|런|$PA_N|환경:$PE 적용|런|$PA_F|환경:$PE"
printf 'plugin-allow = %s\n[Nharu/cc-cmds]\nplugin-allow = %s\n' "$PA_N" "$PA_F" > "$F"
out=$(pe '없음')
check "PLUGIN_ALLOW=없음: 런 전역 줄을 모두 숨기고 레포 구획은 덮지 않는다" \
  "$(pr "$out" | paste -sd' ' -)" "적용|Nharu/cc-cmds|$PA_F|파일:3"
for v in "${PA_N}," "${PA_N},,${PA_F}" ",${PA_N}" "${PA_N}, ,${PA_F}" "${PA_N},없음" 'notion' "${PA_N},x@builtin" "${PA_N}	${PA_F}" "${PA_N}
${PA_F}"; do
  out=$(pe "$v")
  check "PLUGIN_ALLOW '$(printf '%s' "$v" | tr '\t\n' '~~')' → 변수 형식 오류, 파일 런 전역 줄은 환경변수 무효" \
    "$(pr "$out" | awk -F'|' '$2=="런" { print $1 }' | sort | paste -sd' ' -)" "형식 오류 환경변수 무효"
done
check "PLUGIN_ALLOW 무효 행은 값 전체를 싣는다" \
  "$(pr "$(pe "$PA_N,")" | awk -F'|' '$1=="형식 오류" { print $3 }')" "$PA_N,"
check "PLUGIN_ALLOW 무효 문면은 파일 줄도 쓰지 않는다고 말한다" \
  "$(pe "$PA_N," | awk -F'\t' '$1=="무시" && $6=="형식 오류" { print $7 }' | grep -c '파일의 런 전역 plugin-allow 줄을 쓰지 않습니다' || true)" "1"
out=$(pe "$PA_N,$PA_N")
check "PLUGIN_ALLOW: 같은 원소의 재등장은 뒤엣것이 중복" \
  "$(pr "$out" | awk -F'|' '$2=="런" { print $1 }' | paste -sd' ' -)" "적용 중복"
check "PLUGIN_ALLOW: 원소도 하나씩 판정한다 — 미설치·시드" \
  "$(pr "$(pe "ghost@m,$PA_SEED")" | awk -F'|' '$2=="런" { print $1 }' | paste -sd' ' -)" "미설치 시드"
check "PLUGIN_ALLOW 는 읽은 환경변수 수에 든다" \
  "$(pe "$PA_N" | awk -F'\t' '$1=="원천" { print $4 }')" "1"

# 판정 불가 — 계정 집합을 다 읽지 못하면, 읽힌 키는 켬이고 읽히지 않은 키는
# 미설치가 아니라 판정 불가다. 문면은 읽지 못한 경로를 싣는다.
# pj <expected path> <case> — ghost 키가 판정 불가이고 문면에 그 경로가 있는지.
pj() {
  local got msg
  got=$(pst ghost@m); msg=$(pmsg ghost@m)
  check "판정 불가: $2" "$got" "판정 불가"
  case "$msg" in *"읽지 못한 경로: $1") ok "판정 불가 문면의 경로: $2" ;; *) bad "판정 불가 문면의 경로: $2" "$msg" ;; esac
}
inv="$PA_X/cc-lane/accounts.json"
pa_reset; printf '{' > "$PA/plugins/installed_plugins.json"
pj "$PA/plugins/installed_plugins.json" "깨진 installed_plugins.json"
check "판정 불가: 다른 파일에서 읽힌 키는 여전히 적용" "$(pst "$PA_F")" "적용"
pa_reset; printf '{"accounts":[{"config_dir":"%s"}]}\n' "$WORK/pa-none" > "$inv"
pj "$WORK/pa-none" "인벤토리가 가리키는 없는 디렉터리"
pa_reset; rm -f "$PA/plugins/installed_plugins.json"; printf '{}\n' > "$PA/settings.json"
pj "$PA" "모든 계정의 키가 0개"
pa_reset; mkdir -p "$WORK/pa-empty"; printf '{"accounts":[{"config_dir":"%s"}]}\n' "$WORK/pa-empty" > "$inv"
check "두 파일이 없는 계정을 더해도 다른 계정의 키는 적용" "$(pst "$PA_N")" "적용"
check "두 파일이 없는 계정을 더해도 없는 키는 미설치" "$(pst ghost@m)" "미설치"
pa_reset; printf '{"accounts":[]}\n' > "$WORK/pa-inv-real"; ln -s "$WORK/pa-inv-real" "$inv"
pj "$inv" "심볼릭 링크 인벤토리"
pa_reset; ln -s "$WORK/pa-inv-dangling" "$inv"
pj "$inv" "가리키는 곳 없는 심볼릭 링크 인벤토리"
for body in '{}' '{"accounts":"x"}' '{"accounts":3}' '[]' '{"accounts":[{}]}' '{"accounts":[{"config_dir":""}]}' \
            '{"accounts":[{"config_dir":5}]}' '{"accounts":["x"]}' 'not json'; do
  pa_reset; printf '%s\n' "$body" > "$inv"
  pj "$inv" "인벤토리 $body"
done
pa_reset; printf '{"accounts":[]}\n' > "$inv"
check "인벤토리의 빈 배열은 미설치" "$(pst ghost@m)" "미설치"
pa_reset; mkdir -p "$WORK/pa-obj"; printf '{"enabledPlugins":{"objonly@m":true}}\n' > "$WORK/pa-obj/settings.json"
printf '{"accounts":{"a":{"config_dir":"%s"}}}\n' "$WORK/pa-obj" > "$inv"
check "객체형 .accounts 가 가리키는 계정의 키는 적용" "$(pst objonly@m)" "적용"
pj "$inv" "객체형 .accounts 에서 없는 키"
pa_reset; mkdir -p "$inv"
pj "$inv" "인벤토리 자리의 디렉터리"
# 일곱째 조건 — 파싱되지만 모양이 틀린 계정 파일.
IP="$PA/plugins/installed_plugins.json"; SJ="$PA/settings.json"
for body in '' ' ' '[]' 'null' '{}' '{"plugins":[]}' '{"plugins":null}'; do
  pa_reset; printf '%s' "$body" > "$IP"
  pj "$IP" "installed_plugins.json '$body'"
done
for body in '[]' 'null' '{"enabledPlugins":"x"}' '{"enabledPlugins":null}' '{"enabledPlugins":false}'; do
  pa_reset; printf '%s' "$body" > "$SJ"
  pj "$SJ" "settings.json '$body'"
done
pa_reset; printf '{}\n' > "$SJ"
check "settings.json 에 .enabledPlugins 가 없으면 미설치" "$(pst ghost@m)" "미설치"
pa_reset; printf '{' > "$IP"
out=$(pe "ghost@m")
check "PLUGIN_ALLOW: 판정 불가 원소" "$(pr "$out" | awk -F'|' '$2=="런" && $4 ~ /^환경:/ { print $1 }')" "판정 불가"

# --carry — 플러그인 허용 행은 키마다 권한·이어받지 않음·빈칸이고 차이 행은 없다.
pa_reset
CW_ROWS_SAVE="$CW_ROWS"
PA_ROW_N="- \`플러그인 허용\` | 플러그인=$PA_N | 사유=노션 문서"
PA_ROW_S="- \`플러그인 허용\` | 플러그인=$PA_SEED | 사유=시드"
PA_ROW_G="- \`플러그인 허용\` | 플러그인=ghost@m | 사유=없어짐"
CW_ROWS="$CW_ROWS
$PA_ROW_N
$PA_ROW_S
$PA_ROW_G"
cw_write "$CW"
pc_carry() { XDG_CONFIG_HOME="$PA_X" kc "$@"; }
# prc <output> <kind> — `<칸3>|<칸4>` of the plugin-allow rows of that kind.
prc() { printf '%s\n' "$1" | awk -F'\t' -v t="$2" '$1==t && $3=="plugin-allow" { print $2 "|" $4 }'; }
out=$(pc_carry "plugin-allow = $PA_F
plugin-allow = gone@m
[Nharu/cc-cmds]
plugin-allow = $PA_F
plugin-allow = $PA_N")
check "--carry plugin-allow: 켬 행은 권한 행이고 행을 축자로 싣는다" "$(prc "$out" 권한)" "런|$PA_ROW_N"
check "--carry plugin-allow: 권한 행은 넓힘 표식을 단다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="권한" && $3=="plugin-allow" { print $5 }')" "1"
check "--carry plugin-allow: 적용 요약 한 줄이 이어받는 키를 싣는다" "$(prc "$out" 적용)" "런|$PA_N"
check "--carry plugin-allow: 시드·미설치 행과 미설치 파일 키는 이어받지 않음" \
  "$(prc "$out" '이어받지 않음' | cut -d'|' -f2 | paste -sd' ' -)" "시드 미설치 미설치"
check "--carry plugin-allow: 이어받지 않은 행은 그 행을 축자로 싣는다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="plugin-allow" && $4=="시드" { print $5 }')" "$PA_ROW_S"
check "--carry plugin-allow: 앞선 행이 없는 파일 키는 범위가 둘이어도 빈칸 한 줄" "$(prc "$out" 빈칸)" "런|$PA_F"
check "--carry plugin-allow: 앞선 행이 있는 파일 키는 빈칸이 아니다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="빈칸" && $3=="plugin-allow" && $4=="'"$PA_N"'"' | grep -c . || true)" "0"
check "--carry plugin-allow: 차이 행은 없다" "$(cnt "$out" 차이 plugin-allow)" "0"
check "--carry plugin-allow: 원천 없음 행은 없다" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="이어받지 않음" && $3=="plugin-allow" && $4=="원천 없음"' | grep -c . || true)" "0"
printf '{' > "$PA/plugins/installed_plugins.json"
out=$(pc_carry '')
check "--carry plugin-allow: 계정 파일이 깨지면 읽히지 않은 앞선 행도 권한 행" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1=="권한" && $3=="plugin-allow" { print $4 }' | sort | paste -sd'~' -)" "$PA_ROW_G~$PA_ROW_N"
case "$(printf '%s\n' "$out" | awk -F'\t' '$1=="권한" && $3=="plugin-allow" && $4=="'"$PA_ROW_G"'" { print $6 }')" in
  *"판정하지 못했습니다"*"$PA/plugins/installed_plugins.json"*) ok "--carry plugin-allow: 판정 불가 권한 행의 효과는 읽지 못한 경로를 싣는다" ;;
  *) bad "--carry plugin-allow 판정 불가 효과" "$out" ;;
esac
check "--carry plugin-allow: 깨진 계정 파일에서도 시드 행은 이어받지 않음" "$(prc "$out" '이어받지 않음' | cut -d'|' -f2)" "시드"
pa_reset
CW_ROWS="$CW_ROWS_SAVE"; cw_write "$CW"
out=$(pc_carry "[Nharu/cc-cmds]
plugin-allow = $PA_F")
check "--carry plugin-allow: 인가 절이 있고 플러그인 행이 없는 원천에서 파일 키는 빈칸" "$(prc "$out" 빈칸)" "Nharu/cc-cmds|$PA_F"
out=$(pc_carry "plugin-allow = $PA_SEED
plugin-allow = ghost@m
plugin-allow = bad")
check "--carry plugin-allow: 시드·미설치·형식 오류 파일 키는 각각 이어받지 않음 한 줄" \
  "$(prc "$out" '이어받지 않음' | cut -d'|' -f2 | paste -sd' ' -)" "시드 미설치 형식 오류"
printf '{' > "$PA/plugins/installed_plugins.json"
out=$(pc_carry "plugin-allow = ghost@m")
check "--carry plugin-allow: 판정 불가 파일 키는 이어받지 않음 판정 불가" "$(prc "$out" '이어받지 않음' | cut -d'|' -f2)" "판정 불가"
pa_reset
out=$(pc_carry '')
check "--carry plugin-allow: 행도 파일 키도 없으면 원천 없음 한 줄" "$(prc "$out" '이어받지 않음')" "런|원천 없음"
rm -rf "$PA" "$PA_X"; mkdir -p "$PA"

# ---------------------------------------------------------------------------
# account-failover — 레인 인벤토리 id 하나씩, 런 전역 줄만. 인벤토리가 그 id 를
# 아직 켜는지는 기동 때 판정하므로 여기서는 형식만 본다.
# ---------------------------------------------------------------------------
# far <output> — `<적용|사유 토큰>|<범위>|<값>|<출처>` for each account-failover row.
far() { printf '%s\n' "$1" | awk -F'\t' '($1=="적용" || $1=="무시") && $3=="account-failover" { print ($1=="적용" ? "적용" : $6) "|" $2 "|" $4 "|" $5 }'; }
# fk <file content> — the main mode against the fixture file, on the fixture target.
fk() { kf "$1" $T; }
out=$(fk "account-failover = acct-b")
check "account-failover: 런 전역의 id 는 적용" "$(far "$out")" "적용|런|acct-b|파일:1"
check "account-failover: 적용 행은 권한 확대 표지를 단다" "$(col "$out" account-failover 6)" "1"
check "account-failover: 효과 줄" "$(col "$out" account-failover 7)" \
  "좌석 레인이 사용 한도일 때만 라우터 교대를 이 계정으로 옮겨 띄웁니다 — 이 행이 하나도 없으면 지금처럼 사람을 기다립니다"
out=$(fk "account-failover = acct-b
account-failover = acct-c")
check "account-failover: 다른 두 id 는 둘 다 적용" "$(far "$out" | cut -d'|' -f1,3 | paste -sd' ' -)" "적용|acct-b 적용|acct-c"
out=$(fk "account-failover = acct-b
account-failover = acct-b")
check "account-failover: 같은 id 는 뒤엣것이 중복" "$(far "$out" | cut -d'|' -f1 | paste -sd' ' -)" "적용 중복"
for v in ACCT a_b 'a b' 'acct@x' '없음'; do
  check "account-failover '$v' → 형식 오류" "$(st "$(fk "account-failover = $v")" account-failover)" "형식 오류"
done
check "account-failover: 값 앞뒤 공백은 뗀다" "$(far "$(fk "account-failover =   acct-b  ")" | cut -d'|' -f1,3)" "적용|acct-b"
out=$(fk "[Nharu/cc-cmds]
account-failover = acct-b")
check "account-failover: 레포 구획 안의 줄은 자리 틀림" "$(st "$out" account-failover)" "자리 틀림"

# 환경변수 — 쉼표 목록이 파일의 런 전역 줄을 통째로 갈아 끼운다.
AE=CC_CMDS_AUTOPILOT_DEFAULT_ACCOUNT_FAILOVER
# ae <value> — the main mode with the variable set, against the fixture file $F.
ae() { env -u CC_PIPELINE_RUN_ID "$AE=$1" CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" "$BASH" "$HELPER" --now "$NOW" $T; }
printf 'account-failover = acct-a\n' > "$F"
check "ACCOUNT_FAILOVER: 원소마다 적용, 파일의 런 전역 줄은 숨는다" \
  "$(far "$(ae 'acct-b , acct-c')" | paste -sd' ' -)" "적용|런|acct-b|환경:$AE 적용|런|acct-c|환경:$AE"
check "ACCOUNT_FAILOVER=없음: 런 전역 줄을 모두 숨긴다" "$(far "$(ae '없음')" | grep -c . || true)" "0"
for v in 'acct-b,' 'acct-b,,acct-c' 'acct-b,없음' 'acct-b,ACCT' 'acct-b,a_b'; do
  check "ACCOUNT_FAILOVER '$v' → 변수 형식 오류, 파일 런 전역 줄은 환경변수 무효" \
    "$(far "$(ae "$v")" | awk -F'|' '$2=="런" { print $1 }' | sort | paste -sd' ' -)" "형식 오류 환경변수 무효"
done
check "ACCOUNT_FAILOVER: 같은 원소의 재등장은 뒤엣것이 중복" \
  "$(far "$(ae 'acct-b,acct-b')" | awk -F'|' '$2=="런" { print $1 }' | paste -sd' ' -)" "적용 중복"
check "ACCOUNT_FAILOVER 는 읽은 환경변수 수에 든다" \
  "$(ae 'acct-b' | awk -F'\t' '$1=="원천" { print $4 }')" "1"
check "ACCOUNT_FAILOVER 와 COST_CEILING 은 따로 알려진 이름이다" \
  "$(env -u CC_PIPELINE_RUN_ID CC_CMDS_AUTOPILOT_DEFAULT_COST_CEILING=3 CC_CMDS_AUTOPILOT_DEFAULTS_FILE="$F" "$BASH" "$HELPER" --now "$NOW" $T \
     | awk -F'\t' '$1=="무시" && $6=="모르는 환경변수"' | grep -c . || true)" "0"

# --carry — 앞선 행은 판정 없이 권한 행으로 잇고, 행이 없는 파일 id 는 빈칸이다.
CW_ROWS_SAVE="$CW_ROWS"
FA_ROW_A="- \`계정 이전 허용\` | 계정=acct-a | 사유=좌석 한도 대비"
CW_ROWS="$CW_ROWS
$FA_ROW_A"
cw_write "$CW"
# farc <output> <kind> — `<칸2>|<칸4>` of the account-failover rows of that kind.
farc() { printf '%s\n' "$1" | awk -F'\t' -v t="$2" '$1==t && $3=="account-failover" { print $2 "|" $4 }'; }
out=$(kc "account-failover = acct-a
account-failover = acct-b
account-failover = BAD")
check "--carry account-failover: 앞선 행은 권한 행이고 행을 축자로 싣는다" "$(farc "$out" 권한)" "런|$FA_ROW_A"
check "--carry account-failover: 적용 요약 한 줄이 이어받는 id 를 싣는다" "$(farc "$out" 적용)" "런|acct-a"
check "--carry account-failover: 앞선 행이 없는 파일 id 는 빈칸" "$(farc "$out" 빈칸)" "런|acct-b"
check "--carry account-failover: 형식 오류 파일 값은 이어받지 않음 한 줄" \
  "$(farc "$out" '이어받지 않음' | cut -d'|' -f2)" "형식 오류"
check "--carry account-failover: 차이 행은 없다" "$(cnt "$out" 차이 account-failover)" "0"
CW_ROWS="$CW_ROWS_SAVE"; cw_write "$CW"
out=$(kc "account-failover = acct-b")
check "--carry account-failover: 행 없는 앞 런에서 파일 id 는 빈칸" "$(farc "$out" 빈칸)" "런|acct-b"
out=$(kc '')
check "--carry account-failover: 행도 파일 값도 없으면 원천 없음 한 줄" "$(farc "$out" '이어받지 않음')" "런|원천 없음"

# --failover-candidates — 5v 가 제안하는 계정: 무인이 켜져 있고 사람·발행 전용이 아닌 계정
FC_X="$WORK/fc-xdg"; mkdir -p "$FC_X/cc-lane"
fc() { XDG_CONFIG_HOME="$FC_X" kd --failover-candidates "$@"; }
printf '%s\n' '{"accounts":[
  {"id":"acct-a","config_dir":"/x/a","unattended":"enabled"},
  {"id":"acct-off","config_dir":"/x/b","unattended":"disabled"},
  {"id":"acct-seat","config_dir":"/x/c","unattended":"enabled","interactive_reserved":true},
  {"id":"acct-pub","config_dir":"/x/d","unattended":"enabled","publish_only":true},
  {"id":"BAD_ID","config_dir":"/x/e","unattended":"enabled"},
  {"id":"acct-b","config_dir":"/x/f","unattended":"enabled"}
]}' > "$FC_X/cc-lane/accounts.json"
out=$(fc 2>/dev/null); rc=$?
check "--failover-candidates 는 0 으로 끝난다" "$rc" "0"
check "--failover-candidates: 무인 켬·사람 전용 아님·발행 전용 아님·id 문법 맞는 계정만 인벤토리 순서로 낸다" \
  "$out" "$(printf '후보\tacct-a\n후보\tacct-b')"
check "--failover-candidates 는 다른 인자와 함께 쓰지 않는다" "$(fc $T >/dev/null 2>&1; echo $?)" "2"
check "--failover-candidates 도 런 안에서는 3" \
  "$(CC_PIPELINE_RUN_ID=x XDG_CONFIG_HOME="$FC_X" "$BASH" "$HELPER" --failover-candidates >/dev/null 2>&1; echo $?)" "3"
printf '%s\n' '{"accounts":[{"id":"acct-off","config_dir":"/x/b","unattended":"disabled"}]}' > "$FC_X/cc-lane/accounts.json"
out=$(fc 2>/dev/null); rc=$?
check "--failover-candidates: 조건 맞는 계정이 없으면 0 으로 끝난다" "$rc" "0"
check "--failover-candidates: 조건 맞는 계정이 없으면 행이 없다" "$out" ""
printf 'not json\n' > "$FC_X/cc-lane/accounts.json"
out=$(fc 2>/dev/null); rc=$?
check "--failover-candidates: 읽을 수 없는 인벤토리는 0 이 아니다" "$([ "$rc" -ne 0 ] && echo 비영)" "비영"
check "--failover-candidates: 읽을 수 없는 인벤토리에서 stdout 은 비어 있다" "$out" ""
rm -f "$FC_X/cc-lane/accounts.json"
fc >/dev/null 2>&1; rc=$?
check "--failover-candidates: 없는 인벤토리는 0 이 아니다" "$([ "$rc" -ne 0 ] && echo 비영)" "비영"

# ---------------------------------------------------------------------------
# --deadline-notice — 가짜 docs/pipeline-run 에서 같은 형태·같은 길이 마감의 마감 종료
# 비율과, 재킥오프 연쇄를 포함한 완료 소요 분위를 잰다
# ---------------------------------------------------------------------------
DN_H=3600
DN_KB=$((NOW - 10 * 86400))
# dn_run <dir> <id> <kickoff epoch> <deadline length h> <audit 0|1> <완료|마감|기타|없음> <end epoch> [prev id]
# 매니페스트의 킥오프는 Z, 마감은 +09:00 으로 적는다. 원장 머리의 blocked 슬라이싱 행은
# 종료 행으로 고르지 않아야 하고, 그 행의 기록 시각은 완료 시각이 아니어야 한다.
dn_run() {
  local dir="$1" id="$2" k="$3" lh="$4" au="$5" end="$6" e="$7" pv="${8:-}" t
  mkdir -p "$dir"
  t=$(jq -nr --argjson k "$k" --argjson d "$((k + lh * DN_H))" --argjson e "$e" \
    '($k | todate) + "\t" + (($d + 32400) | todate | sub("Z$"; "+09:00")) + "\t" + ($e | todate) + "\t" + (($k + 60) | todate) + "\t" + (($e + 7200) | todate)')
  IFS='	' read -r dn_k dn_d dn_e dn_early dn_late <<EOF
$t
EOF
  {
    printf '# 런 매니페스트\n\n## 런 정체\n**킥오프 일시**: %s\n\n## 실행 계획\n\n```json\n{"steps": [\n' "$dn_k"
    printf '    {"id": "D1", "skill": "design", "depends_on": []},\n'
    if [ "$au" = 1 ]; then printf '    {"id": "A1", "skill":"design-audit", "depends_on": ["D1"]},\n'; fi
    printf '    {"id": "I1", "skill": "implement", "depends_on": ["D1"]}\n]}\n```\n\n## 인가\n**벽시계 마감**: %s\n' "$dn_d"
    if [ -n "$pv" ]; then printf -- '- `사전 인가` | 이어받은 런=%s | 매니페스트 sha256=0 | 인가 기록 sha256=0\n' "$pv"; fi
  } > "$dir/$id.plan.md"
  {
    printf -- '- `blocked` | 교대=1 | 스코프=run | 재킥 원인=슬라이싱 | 기록 시각=%s | prev=0\n' "$dn_early"
    case "$end" in
      완료) printf -- '- `자율 승인` | 교대=9 | kind=boundary | 결정=종료 | 재킥 원인=완료 | 종료 부류=완료 | prev=0\n' ;;
      마감) printf -- '- `자율 승인` | 교대=9 | kind=boundary | 결정=종료 | 재킥 원인=마감 | 종료 부류=마감 | prev=0\n' ;;
      기타) printf -- '- `자율 승인` | 교대=9 | kind=boundary | 결정=종료 | 재킥 원인=사용량 한도 | 종료 부류=중단 | prev=0\n' ;;
    esac
    printf -- '- `handoff` | 교대=9 | 기록 시각=%s | prev=0\n' "$dn_e"
    printf -- '- `handoff` | 교대=10 | 기록 시각=%s | prev=0\n' "$dn_late"
  } > "$dir/$id.md"
}
dn() { kd --deadline-notice --now "$NOW" "$@"; }
dn_row() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print substr($0, length($1) + 2); exit }'; }

DNP="$WORK/dn/docs/pipeline-run"
# 감사 형태 — 창 안·48시간 대역: 완료 15(소요 2·4·…·30시간), 마감 3, 연쇄 뿌리 마감 7.
i=1; while [ "$i" -le 15 ]; do k=$((DN_KB - i * DN_H)); dn_run "$DNP" "ac$i" "$k" 48 1 완료 $((k + 2 * i * DN_H)); i=$((i + 1)); done
i=1; while [ "$i" -le 3 ]; do k=$((DN_KB - (20 + i) * DN_H)); dn_run "$DNP" "am$i" "$k" 48 1 마감 $((k + 48 * DN_H)); i=$((i + 1)); done
# 연쇄 — 감사 뿌리 r<j> 가 마감으로 끝나고, 감사 단계가 빠진 후속 s<j> 가 완료한다. 소요는
# 뿌리 킥오프부터 50·55·60·65·70.5·80시간, r7 은 두 단계(m7 마감 → s7 완료) 뒤 100시간.
j=1
for d in 180000 198000 216000 234000 253800 288000; do
  rk=$((DN_KB - (30 + j) * DN_H))
  dn_run "$DNP" "r$j" "$rk" 48 1 마감 $((rk + 48 * DN_H))
  dn_run "$DNP" "s$j" $((rk + 48 * DN_H)) 48 0 완료 $((rk + d)) "r$j"
  j=$((j + 1))
done
rk=$((DN_KB - 37 * DN_H))
dn_run "$DNP" r7 "$rk" 48 1 마감 $((rk + 48 * DN_H))
dn_run "$DNP" m7 $((rk + 48 * DN_H)) 48 0 마감 $((rk + 96 * DN_H)) r7
dn_run "$DNP" s7 $((rk + 96 * DN_H)) 48 0 완료 $((rk + 100 * DN_H)) m7
# 대역 밖(60시간) 감사 완료 — 비율에는 들지 않고 소요(31시간)에는 든다.
k=$((DN_KB - 50 * DN_H)); dn_run "$DNP" xb "$k" 60 1 완료 $((k + 31 * DN_H))
# 무감사 형태 — 완료 20(소요 1…20시간), 마감 2.
i=1; while [ "$i" -le 20 ]; do k=$((DN_KB - (60 + i) * DN_H)); dn_run "$DNP" "nc$i" "$k" 48 0 완료 $((k + i * DN_H)); i=$((i + 1)); done
i=1; while [ "$i" -le 2 ]; do k=$((DN_KB - (90 + i) * DN_H)); dn_run "$DNP" "nm$i" "$k" 48 0 마감 $((k + 48 * DN_H)); i=$((i + 1)); done
# 어디에도 들지 않는 감사 런 — 창 밖 마감·창 밖 완료, 60·41시간 마감, 기타 원인, 종료 행 없음.
k=$((NOW - 40 * 86400)); dn_run "$DNP" x1 "$k" 48 1 마감 $((k + 48 * DN_H))
k=$((NOW - 40 * 86400 - 5 * DN_H)); dn_run "$DNP" x9 "$k" 48 1 완료 $((k + 5 * DN_H))
k=$((DN_KB - 100 * DN_H)); dn_run "$DNP" x2 "$k" 60 1 마감 $((k + 60 * DN_H))
k=$((DN_KB - 101 * DN_H)); dn_run "$DNP" x3 "$k" 41 1 마감 $((k + 41 * DN_H))
k=$((DN_KB - 102 * DN_H)); dn_run "$DNP" x4 "$k" 48 1 기타 $((k + 10 * DN_H))
k=$((DN_KB - 103 * DN_H)); dn_run "$DNP" x5 "$k" 48 1 없음 $((k + 10 * DN_H))

out=$(dn --ledger-dir "$DNP" --plan-skills design,design-audit,implement,review --deadline '+48h'); rc=$?
check "--deadline-notice 는 0 으로 끝난다" "$rc" "0"
check "감사 계획: 형태 행" "$(dn_row "$out" 형태)" "감사 단계가 든 계획"
check "감사 계획: 고지 행의 비율·건수·중앙값·상위 10% (대역 밖·창 밖·기타·종료 행 없음 제외, 연쇄는 뿌리 킥오프부터)" \
  "$(dn_row "$out" 고지)" \
  "지난 30일 이 레포 원장에서 감사 단계가 든 계획으로 마감 길이 42~54시간에 킥오프해 끝난 런 25건 중 10건(40%)이 마감으로 끝났습니다. 같은 형태로 완료한 런 23건의 소요(재킥오프로 이어 간 시간 포함)는 중앙값 24.0시간, 상위 10% 70.5시간입니다"
check "감사 계획: 상위 10% 가 L 보다 길면 긴 마감 행이 시간 올림으로 나온다" "$(dn_row "$out" '긴 마감')" "+71h	같은 형태로 완료한 런의 소요 상위 10%"
check "감사 계획: 행은 형태·고지·긴 마감 세 줄" "$(printf '%s\n' "$out" | cut -f1 | tr '\n' '|')" "형태|고지|긴 마감|"
out=$(dn --ledger-dir "$DNP" --plan-skills design,implement,review --deadline '+48h')
check "무감사 계획: 형태 행" "$(dn_row "$out" 형태)" "감사 단계가 없는 계획"
check "무감사 계획: 고지 행 (연쇄 후속은 자기 형태로 비율에, 뿌리 형태로 소요에)" "$(dn_row "$out" 고지)" \
  "지난 30일 이 레포 원장에서 감사 단계가 없는 계획으로 마감 길이 42~54시간에 킥오프해 끝난 런 30건 중 3건(10%)이 마감으로 끝났습니다. 같은 형태로 완료한 런 20건의 소요(재킥오프로 이어 간 시간 포함)는 중앙값 10.0시간, 상위 10% 18.0시간입니다"
check "무감사 계획: 상위 10% 가 L 이하면 긴 마감 행이 없다" "$(printf '%s\n' "$out" | grep -c '^긴 마감' || true)" "0"
out=$(dn --ledger-dir "$DNP" --plan-skills design,design-audit --deadline '+60h')
check "L=60h 의 대역은 52.5~67.5시간이고 분모가 20 미만이면 표본 부족" "$(dn_row "$out" '표본 부족')" \
  "같은 형태 런이 부족해 재지 못했습니다 — 지난 30일 감사 단계가 든 계획·마감 길이 52.5~67.5시간으로 끝난 런 2건(하한 20건)"
check "표본 부족이면 고지·긴 마감 행이 없다" "$(printf '%s\n' "$out" | cut -f1 | tr '\n' '|')" "형태|표본 부족|"

DNF="$WORK/dn-few"
i=1; while [ "$i" -le 18 ]; do k=$((DN_KB - i * DN_H)); dn_run "$DNF" "fm$i" "$k" 48 1 마감 $((k + 48 * DN_H)); i=$((i + 1)); done
i=1; while [ "$i" -le 2 ]; do k=$((DN_KB - (20 + i) * DN_H)); dn_run "$DNF" "fc$i" "$k" 48 1 완료 $((k + 90 * DN_H)); i=$((i + 1)); done
out=$(dn --ledger-dir "$DNF" --plan-skills design-audit --deadline '+48h')
check "완료 소요 표본이 20 미만이면 둘째 문장이 바뀌고 긴 마감이 없다" "$out" \
  "형태	감사 단계가 든 계획
고지	지난 30일 이 레포 원장에서 감사 단계가 든 계획으로 마감 길이 42~54시간에 킥오프해 끝난 런 20건 중 18건(90%)이 마감으로 끝났습니다. 같은 형태로 완료한 런이 2건뿐이라 완료 소요는 재지 못했습니다(하한 20건)"

out=$(dn --ledger-dir "$WORK/dn-absent" --plan-skills design --deadline '+48h'); rc=$?
check "원장 디렉터리가 없어도 0" "$rc" "0"
check "원장 디렉터리가 없으면 원장을 읽지 못해 문면의 표본 부족" "$(dn_row "$out" '표본 부족')" \
  "원장을 읽지 못해 재지 못했습니다 — 원장 디렉터리가 없습니다: $WORK/dn-absent"
mkdir -p "$WORK/dn-empty"
out=$(dn --ledger-dir "$WORK/dn-empty" --plan-skills design --deadline '+48h')
check "매니페스트가 없는 디렉터리도 원장을 읽지 못해" "$(dn_row "$out" '표본 부족')" \
  "원장을 읽지 못해 재지 못했습니다 — 원장 디렉터리에 매니페스트가 없습니다: $WORK/dn-empty"

dn_all=$(dn --ledger-dir "$DNP" --plan-skills design-audit --deadline '+48h'; dn --ledger-dir "$DNP" --plan-skills design --deadline '+48h'; dn --ledger-dir "$DNF" --plan-skills design-audit --deadline '+48h')
check "--deadline-notice 출력 어디에도 (추천) 이 없다" "$(printf '%s\n' "$dn_all" | grep -c '(추천)' || true)" "0"
check "--deadline-notice 도 런 안에서는 3" \
  "$(CC_PIPELINE_RUN_ID=x "$BASH" "$HELPER" --deadline-notice --ledger-dir "$DNP" --plan-skills design --deadline '+48h' >/dev/null 2>&1; echo $?)" "3"
check "--deadline-notice: 풀리지 않는 마감은 2" "$(dn --ledger-dir "$DNP" --plan-skills design --deadline 'tomorrow' >/dev/null 2>&1; echo $?)" "2"
out=$(dn --ledger-dir "$DNP" --plan-skills design --deadline 'tomorrow' 2>/dev/null)
check "--deadline-notice: 용법 오류일 때 stdout 은 비어 있다" "$out" ""
check "--deadline-notice: 다른 모드 인자와 함께면 2" "$(dn --ledger-dir "$DNP" --plan-skills design --deadline '+48h' $T >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --resolve-deadline 과 함께면 2" "$(dn --ledger-dir "$DNP" --plan-skills design --deadline '+48h' --resolve-deadline '+8h' >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --apply-check 와 함께면 2" "$(dn --ledger-dir "$DNP" --plan-skills design --deadline '+48h' --apply-check x --worktree "$DNP" >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --worktree 와 함께면 2" "$(dn --ledger-dir "$DNP" --plan-skills design --deadline '+48h' --worktree "$DNP" >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --ledger-dir 이 없으면 2" "$(dn --plan-skills design --deadline '+48h' >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --plan-skills 가 없으면 2" "$(dn --ledger-dir "$DNP" --deadline '+48h' >/dev/null 2>&1; echo $?)" "2"
check "--deadline-notice: --deadline 이 없으면 2" "$(dn --ledger-dir "$DNP" --plan-skills design >/dev/null 2>&1; echo $?)" "2"
check "--ledger-dir 은 --deadline-notice 없이 쓰면 2" "$(kd --now "$NOW" $T --ledger-dir "$DNP" >/dev/null 2>&1; echo $?)" "2"
check "--deadline 은 --deadline-notice 없이 쓰면 2" "$(kd --resolve-deadline '+8h' --deadline '+8h' >/dev/null 2>&1; echo $?)" "2"
p5o=$(awk '/^\*\*5o — /{f=1; print; next} f&&(/^\*\*5[a-z] — /||/^#/){exit} f' "$BOUNDARIES")
case "$p5o" in *'--deadline-notice'*) ok "5o 문단이 --deadline-notice 호출을 적는다" ;; *) bad "5o 문단" "--deadline-notice 가 없다" ;; esac
p5e=$(awk '/^\*\*5e — /{f=1; print; next} f&&(/^\*\*5[a-z] — /||/^#/){exit} f' "$BOUNDARIES")
case "$p5e" in *'--deadline-notice'*'긴 마감'*) ok "5e 문단이 고지 호출과 긴 마감 선택지를 적는다" ;; *) bad "5e 문단" "--deadline-notice 또는 긴 마감이 없다" ;; esac

# ---------------------------------------------------------------------------
# SKILL.md 문면 — 호출 철자와 5n 고지
# ---------------------------------------------------------------------------
if grep -F 'bash <plugin root>/orchestrator/kickoff-defaults.sh' "$SKILL" >/dev/null; then
  ok "SKILL.md 가 보조의 호출 철자를 담는다"
else
  bad "호출 철자" "SKILL.md 에 'bash <plugin root>/orchestrator/kickoff-defaults.sh' 가 없다"
fi
p5n=$(awk '/^\*\*5n — /{f=1; print; next} f&&(/^\*\*5[a-z] — /||/^#/){exit} f' "$BOUNDARIES")
case "$p5n" in *deadline-passed*) ok "5n 문단이 deadline-passed 를 담는다" ;; *) bad "5n 문단" "deadline-passed 가 없다" ;; esac
case "$p5n" in *'no environment variable selects it'*) ok "5n 문단이 「no environment variable selects it」 을 그대로 담는다" ;;
  *) bad "5n 문단" "「no environment variable selects it」 문장이 없다" ;; esac

# 5p 의 손 입력 재질문은 대조기 철자가 한 낱말이 되면 그 철자를 내놓지 않는다 — 보조는
# 같은 입력과 그 한 낱말 철자를 모두 거부하므로, 두 입구가 같은 입력에 같게 답한다.
expect repo act-allow '형식 오류' '형태=kubectl --context=prod | 사유=a' '형태=gh -R=org/repo | 사유=a' '형태=kubectl | 사유=a'
p5p=$(awk '/^\*\*5p — /{f=1; print; next} f&&(/^\*\*5[a-z] — /||/^#/){exit} f' "$BOUNDARIES")
case "$p5p" in *"When the matcher's spelling comes to fewer than two words, do not offer it"*) ok "5p 문단이 한 낱말 대조기 철자를 제안하지 않는다고 적는다" ;;
  *) bad "5p 문단" "한 낱말 대조기 철자를 제안하지 않는다는 문장이 없다" ;; esac

# 5c 는 프로브를 받을 때 그 실행 계약을 말한다 — 게이트가 넘기는 세 변수의 이름이
# 문서와 어긋나면 사람이 받아 적은 프로브는 빈 값을 읽는다.
p5cp=$(grep -F '**When taking the probe, say how it is run, so one probe serves every run.**' "$BOUNDARIES" || true)
pr_miss=""
for pr_var in CC_APPLY_RUN_ID CC_APPLY_SEGMENT CC_APPLY_MERGE_COMMIT; do
  grep -qE "^readonly APPLY_ENV_[A-Z_]+=$pr_var\$" "$repo_root/plugins/cc-cmds/orchestrator/run.sh" || pr_miss="$pr_miss run.sh:$pr_var"
  case "$p5cp" in *"\`$pr_var\`"*) ;; *) pr_miss="$pr_miss 문서:$pr_var" ;; esac
done
check "5c 프로브 실행 문단이 게이트가 넘기는 세 변수를 같은 이름으로 든다" "${pr_miss:-없음}" "없음"
case "$p5cp" in *"Choosing by branch name is wrong"*"does not run the probe and parks"*) ok "5c 프로브 실행 문단이 브랜치 이름 판별을 막고 HEAD 불일치의 park 를 적는다" ;;
  *) bad "5c 프로브 실행 문단" "브랜치 이름 판별·HEAD 불일치 문장이 없다" ;; esac

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
