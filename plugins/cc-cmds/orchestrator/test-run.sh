#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test the autonomous pipeline driver's guards, predicates, and tables.
#
# Two things this harness does that a happy-path run cannot:
#
#   1. It runs the driver's own self-check under a SANITIZED PATH, on the
#      interpreter that PATH actually resolves. That is the whole point of the
#      exercise — a bash-4 builtin passes `make lint`, passes every hand-run
#      test, and dies only in the detached run, so the only test that catches
#      it is one run in the environment the detached run has.
#   2. It exercises the branches a successful pipeline never reaches: the
#      teardown guard's refusal arms, the hollow-success row of the termination
#      table, a truncated halt record, a held lock, and the backoff cap.
#
# Usage: bash plugins/cc-cmds/orchestrator/test-run.sh            (whole suite)
#        bash plugins/cc-cmds/orchestrator/test-run.sh --part 1   (head, sections 1-2, setup,
#                                                                   section 4 up to the T13 boundary)
#        bash plugins/cc-cmds/orchestrator/test-run.sh --part 2   (head, setup, boundary barrier,
#                                                                   T13 marker to the end)
#
# The two parts together run every assertion of the whole suite exactly once;
# the macOS leg runs them side by side so the job's wall clock is not one
# suite's length. The boundary barrier runs in the whole suite and in part 2;
# part 1 ends just before it. So a later section that leans on state an earlier
# section left behind fails on the leg that runs the whole suite as well, not
# only on the one that runs part 2 alone.

set -uo pipefail

# THE WHOLE PIPELINE ENVIRONMENT IS CLEARED BEFORE ANYTHING ELSE RUNS. This suite
# can run inside a pipeline stage, which exports its `CC_PIPELINE_*` names, and
# the hook-decision sections (T13 onward) call the real pre-tool hook: an
# inherited `CC_PIPELINE_MANIFEST` reaches it, and the hook opens the real
# manifest's ledger and appends fixture rows to the run that is executing this
# suite. Every name with the prefix is cleared, not just that one and not a list
# of them, because which name a gate path reads next — or exports next — is not
# something this file can know. The top of the file is the only place that
# covers every section.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

# THE RUN NOTIFIER IS OFF FOR THIS WHOLE PROCESS. The gate, the driver and the
# watcher all raise real banners, and their fire path prepends the Homebrew
# directories to PATH itself — so a stub this suite puts on PATH is shadowed by
# whatever is really installed, and an ordinary `make test` reaches the user.
# Measured on this tree: two banners arrived from a test run, one with sound.
#
# Exported rather than set per call, because the call sites cannot be made
# exhaustive — a new invocation is a normal thing to write and would silently
# not carry the guard. This suite asserts nothing about banner content, so
# turning the channel off costs it nothing.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The dashboard server is off for the same reason: the gate's run-open branch
# starts one, and nothing in this suite stops it.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
# The run-end attention seat is off for the same reason: an ending would start a
# detached round that calls the CLI and writes into a fixture ledger.
CC_CMDS_ATTENTION=off
export CC_CMDS_ATTENTION

# Which part of the suite this process runs: 0 is the whole suite.
case "$#:${1:-}:${2:-}" in
  0::)        TR_PART=0 ;;
  2:--part:1) TR_PART=1 ;;
  2:--part:2) TR_PART=2 ;;
  *) printf 'usage: bash %s [--part 1|--part 2]\n' "$0" >&2; exit 2 ;;
esac

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../.." && pwd)
DRIVER="$script_dir/run.sh"

# The sanitized PATH the driver normalizes to, plus the interpreter it picks.
SANITIZED_PATH="/usr/bin:/bin:/usr/sbin:/sbin"

# Scratch for the pre-source assertions; the post-source ones get their own.
WORK_EARLY=$(mktemp -d "${TMPDIR:-/tmp}/cc-orch-test-early.XXXXXX")
trap 'rm -rf "$WORK_EARLY"' EXIT

# `grep -q` on the right of a pipe exits as soon as it matches, which kills the
# writer with SIGPIPE — and under `pipefail` the whole pipeline then reports
# failure even though the match was found. GNU sed makes it loud ("couldn't
# flush stdout: Broken pipe") and BSD sed usually does not, so this failed only
# on the Linux leg and only once a scanned function grew long enough for the
# race to be real.
#
# `grep -c` has the same truth value and consumes its input to the end, so the
# writer never sees a closed pipe. The count goes to /dev/null; only the exit
# status is wanted.
grep_all_q() {
  # The count is CAPTURED, not redirected to /dev/null: BSD grep short-circuits
  # when its output is being discarded, which reintroduces the very SIGPIPE this
  # helper exists to avoid. Measured — `sed … | grep -c … >/dev/null` returns
  # 141 while `n=$(grep -c …)` returns 0.
  local n
  n=$(grep -c "$@" || true)
  [ "${n:-0}" != "0" ]
}

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
# The closing summary, shared by the end of the file and the end of part 1.
tr_summary() {
  printf '\ntest-run: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = "0" ]
}

# Every wait in this file ends on its event, under the shared ceiling of the
# wait fixture: `wait_until` for a condition, `wait_holder &` for a process that
# must stay alive until the test itself kills it. Sourced before the setup
# snapshot, so the boundary barrier keeps the functions for part 2.
. "$repo_root/scripts/wait-fixture.sh"

if [ "$TR_PART" != 2 ]; then
# ---------------------------------------------------------------------------
# 1. Parse and self-check on the sanitized interpreter
# ---------------------------------------------------------------------------
if env -i PATH="$SANITIZED_PATH" /usr/bin/env bash -n "$DRIVER" 2>/dev/null; then
  ok "정제 PATH가 고르는 인터프리터에서 전체 파일이 파싱된다"
else
  bad "정제 PATH 파싱" "bash -n 실패 — bash 4 전용 문법이 섞였을 수 있음"
fi

# Positive host-OS injection, the same convention the notification helper's
# tests use: the Linux runner takes the Darwin branch so the selection logic is
# verified WITHOUT darwin, and the opposite branch gets its own case below.
sc_out=$(env -i PATH="$SANITIZED_PATH" HOME="$HOME" CC_CMDS_ORCH_HOST_OS=Darwin \
           /usr/bin/env bash "$DRIVER" --self-check 2>&1)
sc_rc=$?
check "정제 환경 self-check 통과 (Darwin 주입)" "$sc_rc" "0"
case "$sc_out" in
  *"bash: 3."*) ok "self-check가 실제로 bash 3.2 위에서 돌았다 (하한이 실측된다)" ;;
  *)            printf 'NOTE: self-check ran on %s\n' "$(printf '%s' "$sc_out" | awk 'NR<=1')" ;;
esac
case "$sc_out" in
  *"잠금 소스 선택 -> /usr/bin/lockf"*) ok "Darwin 분기가 잠금 소스를 선택한다 (주입으로 검증)" ;;
  *) bad "잠금 소스 선택" "Darwin 주입인데 선택 행이 없음" ;;
esac
case "$sc_out" in
  *"부팅 시각 소스 선택 -> kern.boottime"*) ok "Darwin 분기가 부팅 시각 소스를 선택한다" ;;
  *) bad "부팅 시각 소스 선택" "Darwin 주입인데 선택 행이 없음" ;;
esac

# --- the opposite branch, on the same runner ------------------------------
lx_out=$(env -i PATH="$SANITIZED_PATH" HOME="$HOME" CC_CMDS_ORCH_HOST_OS=Linux \
           /usr/bin/env bash "$DRIVER" --self-check 2>&1)
check "비-darwin 주입에서도 self-check는 진단으로서 성립" "$?" "0"
case "$lx_out" in
  *"비지원 플랫폼: 소스 미선택"*) ok "비-darwin 분기는 소스를 선택하지 않는다" ;;
  *) bad "비-darwin 선택" "소스 미선택 행이 없음 — 조용한 열화 경로" ;;
esac

# The refusal is at ENTRY and is the whole point of the seam: a driver that
# silently does less on an unmeasured platform is the failure mode this design
# exists to prevent. Verified on any runner by injection.
env -i PATH="$SANITIZED_PATH" HOME="$HOME" CC_CMDS_ORCH_HOST_OS=Linux \
  /usr/bin/env bash "$DRIVER" --doc /dev/null >/dev/null 2>"$WORK_EARLY/refuse.txt"
check "비-darwin 기동은 진입에서 거부된다" "$?" "4"
if grep -q "재지 않은 것" "$WORK_EARLY/refuse.txt" 2>/dev/null; then
  ok "거부 사유가 「닫힘」이 아니라 「미측정」으로 진술된다"
else
  bad "거부 문면" "리눅스가 왜 거부되는지를 미측정으로 진술하지 않음"
fi

# ---------------------------------------------------------------------------
# 2. Interpreter floor guard is the first executable block
# ---------------------------------------------------------------------------
first_exec=$(grep -nE '^[^#[:space:]]' "$DRIVER" | awk 'NR<=1' | cut -d: -f1)
guard_line=$(grep -n 'BASH_VERSINFO+set' "$DRIVER" | awk 'NR<=1' | cut -d: -f1)
if [ -n "$guard_line" ] && [ "$guard_line" = "$first_exec" ]; then
  ok "인터프리터 하한 가드가 첫 실행 블록이다"
else
  bad "가드 위치" "first executable line=$first_exec, guard=$guard_line"
fi
fi

# ---------------------------------------------------------------------------
# 3. Load the definitions without running a pipeline
# ---------------------------------------------------------------------------
CC_ORCH_SOURCE_ONLY=1
export CC_ORCH_SOURCE_ONLY
# Drive the darwin branch for the sourced definitions too, so the assertions
# below exercise the same arm on every runner.
CC_CMDS_ORCH_HOST_OS=Darwin
export CC_CMDS_ORCH_HOST_OS
# shellcheck disable=SC1090
. "$DRIVER"
# The driver sets `-euo pipefail` for its own run, and sourcing imports it. A
# test harness must NOT inherit -e: every negative assertion here runs a
# command expected to fail, and under -e the first one aborts the whole suite
# instead of failing one line. That is how a Linux leg lost 30 assertions to a
# single missing sysctl key.
set +e
# Setup runs in both parts, its assertions in one: the two parts together count
# each assertion of the whole suite once.
if [ "$TR_PART" != 2 ]; then
ok "소싱 시임으로 정의만 로드된다"
ok "하네스가 드라이버의 set -e 를 물려받지 않는다"
fi

# Native-kernel seam for the harness itself. Sourcing the driver normalizes
# PATH, so a stubbed `uname` earlier in PATH stops being visible from here —
# which means the only way to rehearse the non-darwin runner locally is an
# explicit injection. Same spelling convention as the driver's own seam.
NATIVE_OS="${CC_CMDS_ORCH_TEST_NATIVE_OS:-$(uname -s)}"
printf 'native(harness): %s\n' "$NATIVE_OS"

# Environment facts, printed unconditionally and early. A runner whose awk
# mishandles multibyte text does not announce itself — it just stops matching,
# and the resulting failure names the assertion rather than the cause. These
# three lines are what turned "a manifest was rejected" into "this runner's
# locale was C and its awk lost the Korean heading".
printf 'locale(driver): LC_CTYPE=%s LC_COLLATE=%s %s=%s (locale -a 후보 %s개)\n' \
  "${LC_CTYPE:-unset}" "${LC_COLLATE:-unset}" "${ORCH_LOCALE_SOURCE:-미해결}" \
  "${ORCH_UTF8_LOCALE:-없음}" "$(locale -a 2>/dev/null | grep -c . || printf 0)"
# UTF-8 이 어느 경로로도 서지 않았다면 그 자체가 발견이다. 이 하네스가 도는
# 호스트에서 한국어 어휘 비교가 성립하지 않는다는 뜻이고, 아래 프로브가 그것을
# 확인한다 — 선택이 조용히 아무것도 하지 않은 경우와 통한 경우를 가르려고
# 출처를 함께 찍는다.
if [ "$TR_PART" != 2 ]; then
if [ -n "${ORCH_UTF8_LOCALE:-}" ]; then
  ok "UTF-8 LC_CTYPE 이 선다 (${ORCH_LOCALE_SOURCE})"
else
  bad "로케일" "UTF-8 LC_CTYPE 이 선택으로도 상속으로도 서지 않았다"
fi
# 이 하네스는 소싱 전에 이미 pipefail 을 켜므로, 여기서 「선택」이 나온다는 것은
# 드라이버의 로케일 탐색이 pipefail 아래에서도 발화한다는 뜻이다. `grep -q` 는
# 첫 매치에서 종료해 왼쪽에 SIGPIPE 를 남기고, pipefail 은 그 파이프라인을
# 실패로 보고한다 — 답이 「예」일 때 정확히 조건이 거짓이 된다.
if [ "${ORCH_LOCALE_SOURCE:-}" = "선택" ]; then
  ok "로케일 탐색이 pipefail 아래에서 발화한다"
else
  bad "로케일 탐색" "pipefail 아래에서 탐색이 조용히 비었다 (출처=${ORCH_LOCALE_SOURCE:-미해결}) — 상속이 가려 주고 있을 뿐이다"
fi
# 조기 종료 읽기가 남아 있으면 같은 함정이 다시 생긴다. 파일을 읽는 `grep -q` 는
# 파이프라인이 아니므로 대상이 아니고, 걸러야 할 것은 파이프의 오른쪽이다.
EARLY=$(sed 's/#.*//' "$DRIVER" | grep -nE '\| *(head -|grep -[A-Za-z]*q)' || true)
if [ -z "$EARLY" ]; then
  ok "파이프 오른쪽에 조기 종료 읽기가 없다"
else
  bad "pipefail 함정" "$(printf '%s' "$EARLY" | awk 'NR<=3' | tr '\n' ' ')"
fi
fi
printf 'awk(harness): %s\n' "$(awk --version 2>&1 | awk 'NR<=1' || printf unknown)"
if [ "$TR_PART" != 2 ]; then
if printf '한글\n' | awk '/^한글$/{print "hit"}' | grep_all_q hit \
   && [ "$(printf '한글\n' | awk -v k=한글 '$0==k{print "hit"}')" = "hit" ]; then
  ok "러너의 awk 가 멀티바이트 정규식과 -v 대입을 모두 처리한다"
else
  bad "awk 멀티바이트" "이 러너에서 한국어 어휘 비교가 조용히 실패한다 — 아래 실패들의 원인일 수 있다"
fi
fi

# The fixture the sections after setup start from. Setup builds it here and the
# boundary barrier builds a fresh one, so a section past the boundary never
# reads files an earlier section left in the old one. Every old `WORK` is kept
# on `TR_OLD_WORKS`, one per line, for the exit trap to remove.
#
# The manifest fixture repository lives in it as well: `write_manifest` names
# that repository in its target row, and sections on both sides of the boundary
# write manifests.
#
# The target row points at a fixture repository. This suite's green must not
# depend on which branches the surrounding clone has — the default shallow
# single-ref checkout of `actions/checkout` has neither `refs/heads/master` nor
# `refs/remotes/origin/master`, and a target row pointing at the real checkout
# breaks this suite on CI. The sibling snapshot fixtures pin their branch for
# the same reason and the same way.
#
# `origin-worktree=` has to be the running repository (it is compared with the
# current common git directory), so the header keeps `$HERE` and only the target
# row is moved off it.
#
# The remote-tracking ref is made by hand. The base-branch check accepts only a
# shape `base_sha` can consume — `refs/remotes/origin/…` — so a fixture with only
# a local head would not pass it.
TR_OLD_WORKS=""
HERE=$(git rev-parse --show-toplevel)
tr_make_work() {
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-orch-test.XXXXXX")
  RUN_ID="testrun"
  RUN_DIR="$WORK/rundir"; mkdir -p "$RUN_DIR/halt" "$RUN_DIR/log"
  LEDGER="$WORK/ledger.md"; : > "$LEDGER"
  BASE="$WORK/base"; mkdir -p "$BASE/docs"
  DOC_KEY="docs/x.md"; SLUG="docs-x"
  SC_OUT="$WORK/selfcheck.out"
  MF_REPO="$WORK/manifest-repo"; mkdir -p "$MF_REPO"
  ( cd "$MF_REPO" \
    && git init -q . \
    && git config user.email t@example.invalid \
    && git config user.name  T \
    && git commit -q --allow-empty --no-gpg-sign -m init \
    && git branch -M main \
    && git update-ref refs/remotes/origin/main HEAD ) >/dev/null 2>&1
  MF_CG=$(cd "$MF_REPO" && git rev-parse --path-format=absolute --git-common-dir)
}
tr_make_work
# Replaces the earlier trap rather than adding to it — a bare `trap ... EXIT`
# overwrites, so every directory is named here or the first one leaks.
cleanup() {
  local w
  rm -rf "$WORK" "$WORK_EARLY" "${IVW:-}" "${TR_SNAP:-}"
  while IFS= read -r w; do
    [ -z "$w" ] || rm -rf "$w"
  done <<TR_OLD
$TR_OLD_WORKS
TR_OLD
}
trap cleanup EXIT

write_manifest() {   # write_manifest <출력> [대상맵다이제스트override] [계획다이제스트override] [베이스브랜치] [설계문서] [대상행추가필드] [대상절단점]
  # 넷째 인자는 베이스 브랜치를 갈아 끼운다. 기본값은 픽스처 레포에 고정해 둔 이름이라
  # 기존 호출은 넷을 세지 않은 채 그대로 성립하고, 해소되지 않는 값을 넣어야만 하는
  # 절만 명시한다. 다섯째는 헤더의 `owner-doc=` 과 본문의 「설계 문서」를 함께 움직인다
  # — 프리플라이트가 그 둘을 대조하므로 한쪽만 바꾸면 검사가 그 불일치에서 멈춘다.
  # 여섯째는 대상 행 끝에 선택 필드를 덧붙인다 — `dev 식별자`·`배포트리거 식별자`
  # 처럼 부재가 기본인 필드를 시험하려면 행 자체가 달라져야 하고, 그 행이 두
  # 다이제스트의 입력이라 여기서 함께 만들어야 값이 맞는다. 일곱째는 대상 행의
  # 절단점이며 기본값은 `머지` 다 — 원격 없는 대상의 절단점 상한을 재는 절만 바꾼다.
  local out="$1" tdig="${2:-}" pdig="${3:-}" bb="${4:-main}" doc="${5:-(없음)}" extra="${6:-}" cut="${7:-머지}"
  local trow="- \`target\` | 별칭=home | 메인 워크트리=$MF_REPO | 공통 git 디렉터리=$MF_CG | 베이스 브랜치=$bb | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 절단점=$cut | 말단 행위 상한=없음${extra}"
  local plan='{ "steps": ["audit", "implement"] }'
  [ -n "$tdig" ] || tdig=$(printf '%s\n' "$trow" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
  # An empty third argument means "omit the binding digest"; a non-empty one is
  # written verbatim so a WRONG value can be exercised.
  {
    printf '# 파이프라인 런 매니페스트 — 20260825-deadbeef\n'
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=20260825-deadbeef;\n'
    printf '     anchor-kind=repo; anchor-key=Nharu/cc-cmds;\n'
    printf '     owner-doc=%s; origin-worktree=%s;\n' "$doc" "$HERE"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2026-08-25T00:00:00Z\n**런 id**: 20260825-deadbeef\n'
    printf '**앵커 종류**: repo\n**앵커 키**: Nharu/cc-cmds\n**사용자 확인 문면**: 돌려라\n\n'
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$tdig" "$trow"
    printf '## 요소\n**설계 문서**: %s\n**적용 주체**: (해당 없음)\n\n' "$doc"
    printf '## 실행 계획\n**승인 문면**: 진행\n'
    printf '```json\n%s\n```\n\n' "$plan"
    printf '## 인가\n**런 최대 절단점**: 머지\n**종료 지점**: 전부 머지\n'
    printf '**벽시계 마감**: 2026-08-26T09:00:00Z\n**시각 정합 마커**: 없음\n'
    printf '**사다리 가용 단 수**: 2\n**미선언 상황 처분**: park\n'
    [ -n "$pdig" ] && printf '**구속 다이제스트**: %s\n' "$pdig"
    printf -- '- `종료 절` | id=C1 | 문면=네 슬라이스가 전부 머지됐다 | 근거 처분=런 안 사실\n'
  } > "$out"
}

# --- snapshot at the end of setup -------------------------------------------
# The boundary barrier puts the shell back to exactly this state: the function
# set and bodies, the variables, the options, the directory and the exit trap.
# It is top-level code, not a function, because bash 3.2 has no `declare -g`:
# a `declare` run inside a function makes a local, so a restore from inside one
# would restore nothing. Names starting `_trb_` are this code's own and are not
# recorded.
TR_SNAP=$(mktemp -d "${TMPDIR:-/tmp}/cc-orch-test-snap.XXXXXX")
mkdir -p "$TR_SNAP/f" "$TR_SNAP/v"
TR_SNAP_PWD=$PWD
compgen -A function | LC_ALL=C sort > "$TR_SNAP/fnames"
_trb_i=0
while IFS= read -r _trb_n; do
  _trb_i=$((_trb_i + 1)); declare -f "$_trb_n" > "$TR_SNAP/f/$_trb_i"
done < "$TR_SNAP/fnames"
compgen -v | LC_ALL=C sort > "$TR_SNAP/vnames"
_trb_i=0
while IFS= read -r _trb_n; do
  _trb_i=$((_trb_i + 1)); declare -p "$_trb_n" > "$TR_SNAP/v/$_trb_i" 2>/dev/null
done < "$TR_SNAP/vnames"

if [ "$TR_PART" != 2 ]; then
# ---------------------------------------------------------------------------
# 4. Permission cutpoint is ordered, and the order is the authorization
# ---------------------------------------------------------------------------
check "절단점 인덱스 커밋" "$(cutpoint_index 커밋)" "1"
check "절단점 인덱스 머지" "$(cutpoint_index 머지)" "5"

# 사전 인가 새 형식 행 — 도달 기기전역 은 표면 트리밖쓰기 에서만, 예약 값 `기기 정리` 는
# 도달 기기전역 행에서만 받는다. 예약 값은 단일 argv 검사 전에 알아본다(공백이 든 두 낱말).
pr_rc() { preauth_row_refusal "$1" >/dev/null 2>&1; printf '%s' "$?"; }
check "기기전역·트리밖쓰기 행에 기기 정리 짝을 받는다" \
  "$(pr_rc '형태=xcrun simctl | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=기기 정리 | 사유=시험')" "0"
check "기기전역 행은 트리밖쓰기 밖의 표면을 받지 않는다" \
  "$(pr_rc '형태=xcrun simctl | 표면=외부상태변경 | 도달=기기전역 | 사유=시험')" "1"
check "기기 정리 짝은 기기전역 밖의 도달에서 받지 않는다" \
  "$(pr_rc '형태=bash scripts/p.sh | 표면=외부상태변경 | 도달=dev | 짝 정리=기기 정리 | 사유=시험')" "1"
check "기기 정리 아닌 짝은 여전히 단일 argv 검사를 받는다" \
  "$(pr_rc '형태=bash /opt/x/p.sh | 표면=외부상태변경 | 도달=dev | 짝 정리=rm -rf ~/x; true | 사유=시험')" "1"
# 기기전역 칸은 예약 값의 정리 서수만 싣는다 — 깨끗한 일반 argv 짝도 받으면 행위만 열리고
# 정리는 끝내 돌지 않으므로, 행 검사가 그 행을 거절한다.
check "기기전역 행은 기기 정리 아닌 일반 짝 정리를 받지 않는다" \
  "$(pr_rc '형태=brew services start postgresql | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=brew services stop postgresql | 사유=시험')" "1"
case "$(preauth_row_refusal '형태=brew services start postgresql | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=brew services stop postgresql | 사유=시험' 2>&1)" in
  *'예약 값 기기 정리 만 받습니다'*) pr_why=예약값 ;;
  *) pr_why=다른사유 ;;
esac
check "기기전역 행의 일반 짝 정리 거절 사유는 예약 값만 받는다는 것" "$pr_why" "예약값"
check "같은 깨끗한 일반 짝 정리는 도달=dev 행에서 받는다" \
  "$(pr_rc '형태=bash /opt/x/start.sh | 표면=외부상태변경 | 도달=dev | 짝 정리=bash /opt/x/stop.sh | 사유=시험')" "0"
# 드라이버는 구현 파견 직전에 게이트의 결정 수거를 부르고, 실패나 보류면 그 세그먼트를
# 게이트 park 로 막는다.
if grep -qF 'run_gate_call gate_decision_collect_holds "$DOC"' "$DRIVER"; then
  ok "드라이버가 구현 파견 전에 결정 수거를 게이트에 묻는다"
else bad "드라이버가 구현 파견 전에 결정 수거를 게이트에 묻는다" "호출 줄이 없다"; fi

# 미인식 토큰은 조용한 0이 아니라 실패다. 0을 돌려주면 authorized()가 그것을
# 「인가 없음」으로 읽어 조용히 전부 거부하고, 오타 하나가 밤 전체의 산출을
# 착지시키지 못한 채 아무 원인도 보고하지 않는다.
if cutpoint_index 없는것 >/dev/null 2>&1; then
  bad "미인식 절단점" "0을 돌려주고 성공했다 — 조용한 거부 경로가 살아 있다"
else
  ok "미인식 절단점 토큰은 실패로 신호된다 (조용한 0 아님)"
fi

# 표시 문면과 저장 토큰은 다른 문자열이고, 그 차이가 실제로 출하 결함이었다 —
# 사람이 읽는 사다리는 `머지 후 후속 착수`인데 저장 토큰은 `머지후착수`라
# 표시 문면으로 쓰인 인가가 아무것도 인가하지 못했다.
check "표시 문면 -> 토큰"        "$(cutpoint_token '머지 후 후속 착수')" "머지후착수"
check "토큰 -> 표시 문면"        "$(cutpoint_display 머지후착수)"        "머지 후 후속 착수"
check "표시 문면도 색인된다"     "$(cutpoint_index '머지 후 후속 착수')" "7"
check "저장 토큰도 색인된다"     "$(cutpoint_index 머지후착수)"          "7"
if cutpoint_display 없는것 >/dev/null 2>&1; then
  bad "표시 매핑" "어휘 밖 토큰에 표시 문면을 돌려줬다"
else
  ok "표시 매핑은 어휘 밖 토큰을 거부한다"
fi

grant_field() { printf 'PR'; }          # stub the grant read: cutpoint = PR
if authorized 커밋 && authorized PR && ! authorized 머지 && ! authorized 배포; then
  ok "절단점 PR: 커밋·PR 자율, 머지·배포는 초과"
else
  bad "절단점 판정" "PR 절단점에서의 자율 범위가 틀림"
fi

# ---------------------------------------------------------------------------
# 5. Termination classification — all four rows, including the measured one
# ---------------------------------------------------------------------------
check "종단: 정상 완료"   "$(classify_termination Sx 0 0)" "정상 완료"
check "종단: 공허한 성공" "$(classify_termination Sx 0 1)" "공허한 성공"
check "종단: 크래시"      "$(classify_termination Sx 1 1)" "크래시"

cat > "$RUN_DIR/halt/Sx.md" <<'EOF'
<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator; stage=Sx; run=testrun -->
**중단 시각**: 2026-08-23T00:00:00Z
**분류**: gate-unanswerable
**후속**: 보류 큐
<!-- /cc-pipeline-halt v1 -->
EOF
check "종단: 의도된 park (중단 기록 우선)" "$(classify_termination Sx 0 1)" "의도된 park"

# A record whose closing fence is missing is a crash mid-write, not a halt —
# the fence is the terminator, and without this the driver would read a
# half-written file as a deliberate stop and never retry.
sed '$d' "$RUN_DIR/halt/Sx.md" > "$RUN_DIR/halt/Sy.md"
if halt_record_present Sy; then bad "잘린 중단 기록" "종결자 없는 기록을 halt로 읽음"; else ok "종결자 없는 중단 기록은 halt가 아니다"; fi
check "잘린 기록의 종단 부류" "$(classify_termination Sy 0 1)" "공허한 성공"

# A design stage that answered its own ladder record through the gate and froze
# in the same session left a record that is no longer a reason to park: the
# ledger's `중단 답` row naming that record with `답한 주체=스테이지` lets the
# predicate decide. Only that row does — a seat's answer to the same record,
# or a stage's answer to another record whose path merely starts the same,
# leaves the attempt `의도된 park`.
# The fixture ledger is not named for a run and carries no `## 실행 ` heading,
# so the whole file is read as this run's rows, as a gate ledger is.
SL_LEDGER_SAVE="$LEDGER"; SL_SCOPE_SAVE="${LEDGER_SCOPE:-}"
LEDGER="$WORK/ledger-stage-answer.md"; : > "$LEDGER"; LEDGER_SCOPE=파일
cat > "$RUN_DIR/halt/Sl.md" <<'EOF'
<!-- cc-pipeline-halt v1; writer=design-discuss-unattended; reader=orchestrator; stage=Sl; run=testrun -->
**중단 시각**: 2026-11-17T00:00:00Z
**스킬**: design-discuss-unattended
**스텝**: Step 7U / ladder-unsettled
**분류**: gate-unanswerable
**후속**: 보류 큐
<!-- /cc-pipeline-halt v1 -->
EOF
SL_REC="$RUN_DIR/halt/Sl.md"
check "종단: 답이 없는 사다리 기록은 의도된 park" "$(classify_termination Sl 0 0)" "의도된 park"
printf -- '- `중단 답` | 세그먼트=Sl | 중단 기록=%s | 선택지=잔여로 두고 동결 | 답한 주체=좌석 | 기록 시각=x\n' "$SL_REC" >> "$LEDGER"
check "종단: 좌석이 답한 사다리 기록은 여전히 의도된 park" "$(classify_termination Sl 0 0)" "의도된 park"
printf -- '- `중단 답` | 세그먼트=Sl | 중단 기록=%sx | 선택지=잔여로 두고 동결 | 답한 주체=스테이지 | 기록 시각=x\n' "${SL_REC%.md}" >> "$LEDGER"
check "종단: 경로 앞부분만 같은 다른 기록의 스테이지 답은 park 를 풀지 않는다" "$(classify_termination Sl 0 0)" "의도된 park"
printf -- '- `중단 답` | 세그먼트=Sl | 중단 기록=%s | 선택지=잔여로 두고 동결 | 답한 주체=스테이지 | 기록 시각=x\n' "$SL_REC" >> "$LEDGER"
check "종단: 스테이지가 답하고 동결한 사다리 기록은 술어대로 정상 완료" "$(classify_termination Sl 0 0)" "정상 완료"
check "종단: 스테이지가 답한 기록이어도 산출물이 없으면 공허한 성공" "$(classify_termination Sl 0 1)" "공허한 성공"
LEDGER="$SL_LEDGER_SAVE"; LEDGER_SCOPE="$SL_SCOPE_SAVE"
check "종단: 원장이 바뀌면 같은 기록이 다시 의도된 park" "$(classify_termination Sl 0 0)" "의도된 park"
rm -f "$SL_REC"

# The sixth class. A stage that REACHED a decision point and declined to decide
# for the user is not a stage that attempted nothing — and until this class
# existed the two were byte-identical to the driver: exit 0, no artifact, no
# halt record. The correct refusal was classified hollow, retried once, and
# parked for "no artifact" with the real cause recorded nowhere.
mkdir -p "$RUN_DIR/log"
printf '%s\n' '{"type":"tool_use","name":"ToolSearch","input":{"query":"select:AskUserQuestion"}}' \
  > "$RUN_DIR/log/Sz.json"
check "종단: 산출물 없는 정지" "$(classify_termination Sz 0 1)" "산출물 없는 정지"

# The distinction is the ndjson trace and nothing else — same exit code, same
# absent artifact, same absent halt record.
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}' \
  > "$RUN_DIR/log/Sw.json"
check "흔적이 없으면 여전히 공허한 성공" "$(classify_termination Sw 0 1)" "공허한 성공"
if decision_point_reached Snone; then bad "결정 지점 탐지기" "ndjson 이 없는데 참을 냈다"; else ok "결정 지점 탐지기는 ndjson 이 없으면 거짓"; fi
# 질문지만 담은 흔적도 결정 지점이다. AskUserQuestion 이라는 이름이 한 번도 나오지
# 않으므로, 탐지기가 그 이름만 찾으면 이 스테이지는 공허한 성공으로 떨어진다.
printf '%s\n' '{"type":"tool_use","name":"ToolSearch","input":{"query":"select:mcp__cc-cmds__question_form"}}' \
  > "$RUN_DIR/log/Sqf.json"
if decision_point_reached Sqf; then ok "결정 지점 탐지기는 질문지만 담은 흔적에서도 참"; else bad "결정 지점 탐지기" "질문지 흔적을 결정 지점으로 보지 않았다"; fi
check "종단: 질문지에 닿은 정지도 산출물 없는 정지" "$(classify_termination Sqf 0 1)" "산출물 없는 정지"

# 탐지기는 스테이지 자신의 행위만 읽는다. 실제 스트림 꼴(assistant 프레임 안의
# tool_use)의 질문 도구 호출과 ToolSearch 질의, 결과 봉투의 질문 도구 권한 거부는
# 결정 지점이다. 스테이지가 읽은 파일 글(user 프레임의 tool_result)이나 assistant 의
# 산문에 질문 도구 이름이 있는 것은 결정 지점이 아니다 — 이 저장소의 설계 문서와
# 스킬 본문은 그 이름을 늘 담고 있어, 원문 검색은 모든 스트림에서 발화했다.
DP_READ='{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"grep -q -e AskUserQuestion -e mcp__cc-cmds__question_form \"$out\""}]}}'
DP_PROSE='{"type":"assistant","message":{"content":[{"type":"text","text":"AskUserQuestion 은 이 갈래에 없다"}]}}'
printf '%s\n' "$DP_READ" "$DP_PROSE" 'not json AskUserQuestion' '{"type":"result","num_turns":3,"permission_denials":[]}' \
  > "$RUN_DIR/log/Sread.json"
if decision_point_reached Sread; then bad "결정 지점 탐지기" "읽은 글·산문 속 질문 도구 이름에 발화했다"; else ok "결정 지점 탐지기는 읽은 글·산문 속 질문 도구 이름에 발화하지 않는다"; fi
check "종단: 질문 도구 이름을 읽기만 한 시도는 공허한 성공" "$(classify_termination Sread 0 1)" "공허한 성공"
printf '%s\n' "$DP_READ" '{"type":"assistant","message":{"content":[{"type":"text","text":"묻는다"},{"type":"tool_use","id":"t2","name":"AskUserQuestion","input":{}}]}}' \
  > "$RUN_DIR/log/Sask.json"
if decision_point_reached Sask; then ok "결정 지점 탐지기는 assistant 프레임의 질문 도구 tool_use 에서 참"; else bad "결정 지점 탐지기" "assistant 프레임의 질문 도구 호출을 보지 않았다"; fi
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t3","name":"ToolSearch","input":{"query":"select:mcp__cc-cmds__question_form"}}]}}' \
  > "$RUN_DIR/log/Stsq.json"
if decision_point_reached Stsq; then ok "결정 지점 탐지기는 assistant 프레임의 질문 도구 ToolSearch 에서 참"; else bad "결정 지점 탐지기" "질문 도구 ToolSearch 를 보지 않았다"; fi
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t4","name":"ToolSearch","input":{"query":"select:TaskCreate"}}]}}' \
  > "$RUN_DIR/log/Stso.json"
if decision_point_reached Stso; then bad "결정 지점 탐지기" "질문 도구가 아닌 ToolSearch 에 발화했다"; else ok "결정 지점 탐지기는 다른 도구의 ToolSearch 에 발화하지 않는다"; fi
printf '%s\n' "$DP_READ" '{"type":"result","num_turns":3,"permission_denials":[{"tool_name":"AskUserQuestion","tool_use_id":"t5","tool_input":{}}]}' \
  > "$RUN_DIR/log/Sden.json"
if decision_point_reached Sden; then ok "결정 지점 탐지기는 질문 도구의 권한 거부에서 참"; else bad "결정 지점 탐지기" "질문 도구 권한 거부를 보지 않았다"; fi
check "종단: 질문 도구 권한 거부는 산출물 없는 정지" "$(classify_termination Sden 0 1)" "산출물 없는 정지"

# 중단 기록의 모양. 옵션 줄 규칙은 run.sh 한 곳에 있고, 형식 술어는 닫힌 결함
# 낱말 일곱만 낸다. 형식이 어긋난 기록은 정지가 아니라 공허한 성공이고, 옮겨
# 둔 `.malformed` 가 있으면 다시 분류해도 같은 답이 나온다.
HF="$WORK/hf"; mkdir -p "$HF"
hf_rec() {  # hf_rec <이름> <줄>... — 머리줄과 닫는 펜스 사이에 줄을 둔 기록
  local n="$1"; shift
  { printf '%s\n' '<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator; stage=X; run=R -->'
    printf '%s\n' "$@"
    printf '%s\n' '<!-- /cc-pipeline-halt v1 -->'; } > "$HF/$n.md"
}
hf_def() { halt_record_wellformed "$HF/$1.md" | awk 'NF { printf "%s%s", (n++ ? "," : ""), $0 }'; }
hf_rec ok '**스텝**: Step 1 — 픽스처' '**선택지**:' '- `계속` — 이어서 한다' '- `중단`'
check "옵션 줄은 선택지 블록의 두 꼴만 센다" \
  "$(halt_option_lines < "$HF/ok.md" | awk 'END { print NR }')" "2"
hf_rec quoted '**스텝**: Step 3 — 픽스처' '**질문 문면**: 다음 줄을 보라' '- `인용` — 블록 밖' '**선택지**:' '- `계속`' '**추천**: `계속`' '- `추천 뒤` — 블록 밖'
check "블록 밖의 옵션 모양 줄은 옵션이 아니다" "$(halt_option_lines < "$HF/quoted.md")" '- `계속`'
check "올바른 기록에는 결함이 없다" "$(hf_def ok)" ""
hf_rec none '**스텝**: Step 1 외부 선행 미충족 — 픽스처' '**선택지**: (없음) — 원인이 풀리면 다시 띄운다' '- `옵션 모양` — 없음 아래'
check "(없음) 꼴과 그 아래 옵션 모양 줄은 결함이 아니다" "$(hf_def none)$(halt_option_lines < "$HF/none.md")" ""
hf_rec inline '**스텝**: Step 1 — 픽스처' '**선택지**: 계속, 중단'
check "선택지를 콜론 뒤에 적으면 선택지 줄 밖" "$(hf_def inline)" "선택지 줄 밖"
printf '%s\n' '**스텝**: Step 1' '<!-- /cc-pipeline-halt v1 -->' > "$HF/nohead.md"
check "머리줄이 없으면 머리줄 없음" "$(hf_def nohead)" "머리줄 없음"
printf '%s\n' '<!-- cc-pipeline-halt v1; writer=x -->' '**스텝**: Step 1' > "$HF/nofence.md"
check "닫는 펜스가 없으면 닫는 펜스 없음" "$(hf_def nofence)" "닫는 펜스 없음"
hf_rec twofence '**스텝**: Step 1' '<!-- /cc-pipeline-halt v1 -->'
check "닫는 펜스가 두 번이면 닫는 펜스 중복" "$(hf_def twofence)" "닫는 펜스 중복"
hf_rec nostep '**분류**: gate-unanswerable' '**선택지**:' '- `계속`'
check "스텝 줄이 없으면 스텝 없음" "$(hf_def nostep)" "스텝 없음"
hf_rec conf '**스텝**: Step 1 외부 선행 미충족 — 픽스처' '**선택지**: (없음) — x' \
  '**해소 확인 명령**: `gh pr view 259 --repo Nharu/cc-cmds --json state --jq .state`' '**해소 기대 출력**: `MERGED`'
check "문법에 맞는 해소 확인 두 줄은 결함이 아니다" "$(hf_def conf)" ""
hf_rec conf1 '**스텝**: Step 1' '**선택지**: (없음) — x' '**해소 확인 명령**: `git status`'
check "해소 확인 한 줄만 있으면 해소 확인 문법" "$(hf_def conf1)" "해소 확인 문법"
hf_rec confpipe '**스텝**: Step 1' '**선택지**: (없음) — x' '**해소 확인 명령**: `git log | head`' '**해소 기대 출력**: `x`'
check "확인 명령의 금지 문자는 해소 확인 문법" "$(hf_def confpipe)" "해소 확인 문법"
hf_rec confsp '**스텝**: Step 1' '**선택지**: (없음) — x' '**해소 확인 명령**: `git  status`' '**해소 기대 출력**: `x`'
check "확인 명령의 연속 공백은 해소 확인 문법" "$(hf_def confsp)" "해소 확인 문법"
if halt_record_wellformed "$HF/missing.md" >/dev/null; then bad "없는 기록" "없는 파일을 올바르다고 읽음"; else ok "없는 기록 파일은 형식 술어를 통과하지 못한다"; fi
# 일곱째 결함: 구현 스테이지의 반증 정지(네 토큰)는 늘 선택지를 싣는다. 선택지 없는
# 다른 기록 — 외부 선행 대기, 화면 조각의 사람 전용 BT-STOP, 베이스 이동 정지, 고정 답의
# precondition-failed — 은 결함이 아니고, 다른 스킬의 같은 스텝도 결함이 아니다.
hf_ref() {  # hf_ref <이름> <스킬> <스텝> [선택지 줄…] — 대상 항목 줄을 단 반증 모양의 기록
  local n="$1" sk="$2" st="$3"; shift 3
  if [ "$#" -gt 0 ]; then
    hf_rec "$n" "**스킬**: $sk" '**분류**: precondition-failed' "**스텝**: $st" '**질문 문면**: q' '**대상 항목**: R1 · 반증됨(실패)' '**선택지**:' "$@"
  else
    hf_rec "$n" "**스킬**: $sk" '**분류**: precondition-failed' "**스텝**: $st" '**질문 문면**: q' '**대상 항목**: R1 · 반증됨(실패)' '**선택지**: (없음)'
  fi
}
for t in 'Step 1.5d' 'Step 1.5a 반증 대기' 'Step 3 구현 중 반증' 'Step 3 구현 결함 반증'; do
  hf_ref refnone implement-unattended "$t — 픽스처"
  check "선택지 없는 반증 정지는 반증 정지 선택지 없음 — $t" "$(hf_def refnone)" "반증 정지 선택지 없음"
done
hf_ref refopts implement-unattended 'Step 1.5d — 픽스처' '- `재수렴` — 항목을 재수렴한다' '- `파킹` — 세그먼트를 파킹한다'
check "선택지를 실은 반증 정지는 결함이 아니다" "$(hf_def refopts)" ""
hf_ref refpark implement-unattended 'Step 1.5a 반증 대기 — 픽스처' '- `파킹` — 세그먼트를 파킹한다'
check "파킹 하나만 실은 반증 정지도 결함이 아니다" "$(hf_def refpark)" ""
hf_ref refother review-unattended 'Step 1.5d — 픽스처'
check "다른 스킬의 같은 스텝은 결함이 아니다" "$(hf_def refother)" ""
for t in 'Step 1 외부 선행 미충족' 'Step 2 CFI-U3 BT-STOP' 'Step 0 베이스 이동' '종료 조건 11 판독 불가'; do
  hf_ref nonref implement-unattended "$t — 픽스처"
  check "선택지 없는 반증 밖 기록은 결함이 아니다 — $t" "$(hf_def nonref)" ""
done
check "드라이버의 반증 토큰은 넷이다" \
  "$(for t in 'Step 1.5d' 'Step 1.5a 반증 대기' 'Step 3 구현 중 반증' 'Step 3 구현 결함 반증' 'Step 1.5b'; do hf_ref tok implement-unattended "$t — x" '- `파킹`'; halt_refutation_token "$HF/tok.md" && printf 1 || printf 0; done)" "11110"
hf_ref refnone implement-unattended 'Step 3 구현 중 반증 — 픽스처'
cp "$HF/refnone.md" "$HF/refnone.md.malformed"
case "$(halt_record_format_message "$HF/refnone.md.malformed")" in
  *'결함: 반증 정지 선택지 없음'*'`재수렴`'*'`파킹`'*'(없음)'*) ok "반증 정지 결함의 이어가기 문구는 실을 선택지를 말한다" ;;
  *) bad "반증 정지 결함의 이어가기 문구" "결함 낱말이나 실을 선택지가 빠졌다" ;;
esac
case "$(halt_record_format_message "$HF/inline.md")" in
  *'반증 정지는'*) bad "다른 결함의 이어가기 문구" "반증 정지 안내가 섞였다" ;;
  *) ok "다른 결함의 이어가기 문구에는 반증 정지 안내가 없다" ;;
esac
printf '1\n' > "$RUN_DIR/Srf.attempt"
cp "$HF/refnone.md" "$RUN_DIR/halt/Srf#1.md"
check "종단: 선택지 없는 반증 정지는 공허한 성공" "$(classify_termination Srf 0 1)" "공허한 성공"
cp "$HF/refopts.md" "$RUN_DIR/halt/Srf#1.md"
check "종단: 선택지를 실은 반증 정지는 의도된 park" "$(classify_termination Srf 0 1)" "의도된 park"

# 분류: 시도 번호가 붙은 경로의 결함 있는 기록은 의도된 park 보다 앞서 공허한
# 성공이다. 옛 경로(시도 표지 없음)의 기록은 판정하지 않는다.
printf '1\n' > "$RUN_DIR/Smf.attempt"
cp "$HF/inline.md" "$RUN_DIR/halt/Smf#1.md"
check "종단: 형식이 어긋난 기록은 공허한 성공" "$(classify_termination Smf 0 1)" "공허한 성공"
check "형식 결함 단서는 고정 문구다" "$(halt_record_format_clue Smf)" "중단 기록 형식 결함"
check "분류기는 기록을 옮기지 않는다" "$( [ -f "$RUN_DIR/halt/Smf#1.md" ] && printf 그대로)" "그대로"
check "옮기기는 .malformed 경로를 낸다" "$(halt_record_settle_malformed Smf)" "$RUN_DIR/halt/Smf#1.md.malformed"
check "옮긴 뒤에도 같은 분류가 나온다(동치 규칙)" "$(classify_termination Smf 0 1)" "공허한 성공"
check "옮기기는 멱등이다" "$(halt_record_settle_malformed Smf)" "$RUN_DIR/halt/Smf#1.md.malformed"
cp "$HF/inline.md" "$RUN_DIR/halt/Smf#1.md"
check "이름이 차 있으면 -2 를 붙이고 덮어쓰지 않는다" "$(halt_record_settle_malformed Smf)" "$RUN_DIR/halt/Smf#1.md.malformed-2"
check "옮긴 마지막 파일을 읽는다" "$(halt_record_malformed_of "$RUN_DIR/halt/Smf#1.md")" "$RUN_DIR/halt/Smf#1.md.malformed-2"
case "$(halt_record_format_message "$RUN_DIR/halt/Smf#1.md.malformed-2")" in
  *'결함: 선택지 줄 밖'*"$RUN_DIR/halt/Smf#1.md.malformed-2"*'printenv CC_PIPELINE_STAGE_ID'*) ok "이어가기 문구는 결함·옮긴 경로·경로 다시 읽기를 싣는다" ;;
  *) bad "이어가기 문구" "결함·옮긴 경로·경로 다시 읽기 중 빠진 것이 있다" ;;
esac
cp "$HF/ok.md" "$RUN_DIR/halt/Smf#1.md"
check "올바른 기록은 다시 의도된 park" "$(classify_termination Smf 0 1)" "의도된 park"
cp "$HF/inline.md" "$RUN_DIR/halt/Sleg.md"
if halt_record_format_clue Sleg >/dev/null; then bad "옛 경로" "시도 표지 없는 기록을 판정했다"; else ok "시도 표지 없는 옛 경로의 기록은 형식 판정을 하지 않는다"; fi
check "형식 결함은 rc 0 에서만 공허한 성공으로 바꾼다" "$(printf '1\n' > "$RUN_DIR/Smr.attempt"; cp "$HF/inline.md" "$RUN_DIR/halt/Smr#1.md"; classify_termination Smr 1 1)" "의도된 park"

# 실패 서명: 두 원인이 모두 형식 결함 단서이면 진척을 빼고 비교한다.
FMTH=$(printf '%s\n' '중단 기록 형식 결함' | sig_sha12)
check "형식 결함 서명은 진척이 달라도 같은 실패" \
  "$(same_failure_reason "implement/공허한 성공/$FMTH/a1" "implement/공허한 성공/$FMTH/b2" && printf 1 || printf 0)" "1"
check "다른 원인은 지금처럼 넷을 비교" \
  "$(same_failure_reason "implement/공허한 성공/abc/a1" "implement/공허한 성공/abc/b2" && printf 1 || printf 0)" "0"
check "형식 결함과 다른 원인은 같은 실패가 아니다" \
  "$(same_failure_reason "implement/공허한 성공/$FMTH/a1" "implement/공허한 성공/abc/a1" && printf 1 || printf 0)" "0"

# 외부 대기 정지: precondition-failed 이고 스텝이 `Step 1 외부 선행 미충족` 으로 시작할 때만.
hf_rec ext '**분류**: precondition-failed' '**스텝**: Step 1 외부 선행 미충족 — PR 259 머지 대기' '**선택지**: (없음) — x'
hf_rec extg '**분류**: gate-unanswerable' '**스텝**: Step 1 외부 선행 미충족 — x' '**선택지**: (없음) — x'
hf_rec pre '**분류**: precondition-failed' '**스텝**: Step 1 — 설계 문서 없음' '**선택지**: (없음) — x'
check "외부 선행 미충족만 외부 대기다" \
  "$(halt_step_is_external_wait "$HF/ext.md" && printf 1 || printf 0)$(halt_step_is_external_wait "$HF/extg.md" && printf 1 || printf 0)$(halt_step_is_external_wait "$HF/pre.md" && printf 1 || printf 0)" "100"

# 한도 종료 판정. 스테이지가 사용량 한도로 스스로 끝났는지는 그 시도 자신의
# 스트림에서 타입이 있는 필드로만 읽는다. 최소 한도 스트림은 init · allowed
# 프레임 · rejected 프레임 · 429 봉투 네 줄이고, 아래 변형은 그중 적힌 부분만
# 바꿔 기대한 글자 하나만 거짓이 되게 한다.
LIM_INIT='{"type":"system","subtype":"init","session_id":"s-lim"}'
LIM_ALLOWED='{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1790390000}}'
LIM_REJECTED='{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1790390000,"overageStatus":"rejected"}}'
LIM_ENV429='{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"session_id":"s-lim","result":"You have hit your session limit · resets 3pm (Asia/Seoul)"}'
LIM_OK='{"type":"result","subtype":"success","is_error":false,"session_id":"s-lim","result":"done"}'
LIMD="$WORK/limit"; mkdir -p "$LIMD"
sle() { local out rc; out=$(stage_limit_exit "$@"); rc=$?; printf '%s:%s' "$rc" "$out"; }

# a. 실제 사망 모양 — rejected 가 뒤따르는 init 셋보다 앞이고 봉투가 파일 끝에
# 몰려 있으며 init 8 / result 9 다. init 으로 창을 자르는 판정은 이것을 놓친다.
{ for i in 1 2 3 4 5; do printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_OK"; done
  printf '%s\n' "$LIM_INIT" "$LIM_REJECTED" "$LIM_INIT" "$LIM_INIT" "$LIM_OK" "$LIM_OK" "$LIM_OK" "$LIM_ENV429"
} > "$LIMD/a.json"
check "한도 판정 a: 실제 사망 모양은 한도" "$(sle "$LIMD/a.json")" "0:"
printf '%s\n' "$LIM_INIT" "$LIM_REJECTED" > "$LIMD/b.json"
check "한도 판정 b: 봉투 없음은 한도 아님" "$(sle "$LIMD/b.json")" "1:"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1790390000}}' \
  "$LIM_ENV429" > "$LIMD/c.json"
check "한도 판정 c: 마지막 프레임이 rejected 가 아니면 F" "$(sle "$LIMD/c.json")" "3:F"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_REJECTED" "$LIM_ENV429" "$LIM_ENV429" \
  '{"type":"result","subtype":"succ' > "$LIMD/d.json"
check "한도 판정 d: 봉투 뒤의 찢긴 줄은 T" "$(sle "$LIMD/d.json")" "3:T"
printf '%s\n' "$LIM_INIT" "$LIM_REJECTED" \
  '{"type":"result","subtype":"success","is_error":true,"api_error_status":529,"result":"Overloaded"}' \
  > "$LIMD/e.json"
check "한도 판정 e: 429 가 아닌 오류 봉투는 옛 rejected 가 있어도 한도 아님" "$(sle "$LIMD/e.json")" "1:"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_REJECTED" "$LIM_ENV429" "$LIM_INIT" > "$LIMD/f.json"
check "한도 판정 f: 옛 한도 뒤 봉투 없는 init 은 P" "$(sle "$LIMD/f.json")" "3:P"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_REJECTED" \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"allowed\"}}"}]}}' \
  "$LIM_ENV429" \
  '{"type":"assistant","message":{"content":[{"type":"result","subtype":"success","is_error":false}]}}' \
  > "$LIMD/g.json"
check "한도 판정 g: 이스케이프된 프레임 문자열과 중첩 result 객체는 영향 없음" "$(sle "$LIMD/g.json")" "0:"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected"}}' "$LIM_ENV429" > "$LIMD/h.json"
check "한도 판정 h: resetsAt 없는 rejected 는 R" "$(sle "$LIMD/h.json")" "3:R"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_REJECTED" "$LIM_ENV429" \
  "$LIM_INIT" "$LIM_ALLOWED" "$LIM_OK" > "$LIMD/i.json"
check "한도 판정 i: 앞선 한도 뒤 성공 봉투와 allowed 는 한도 아님" "$(sle "$LIMD/i.json")" "1:"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_ENV429" > "$LIMD/j.json"
check "한도 판정 j: resetsAt 를 가진 allowed 프레임과 429 봉투는 F" "$(sle "$LIMD/j.json")" "3:F"
check "한도 판정 k: 없는 파일은 한도 아님" "$(sle "$LIMD/none.json")" "1:"
check "한도 판정 k: 빈 인자는 한도 아님" "$(sle '')" "1:"
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_REJECTED" "$LIM_ENV429" 'null' > "$LIMD/l.json"
check "한도 판정 l: 봉투 뒤 객체가 아닌 JSON 줄은 건너뛴다" "$(sle "$LIMD/l.json")" "0:"
# 찢김 글자는 다른 거짓 글자와 함께 순서대로 이어진다.
printf '%s\n' "$LIM_INIT" "$LIM_ENV429" '{"torn' > "$LIMD/m.json"
check "한도 판정: 거짓 글자는 F,R,P,T 순서로 이어진다" "$(sle "$LIMD/m.json")" "3:F,R,T"

# 일시 원인 판정. 연결 단절로 죽었는지는 그 시도 자신의 스트림에서 **종단 객체**
# (마지막 최상위 result 나 error) 의 문면으로만 읽는다. 아래 변형은 「연결 오류
# 문구가 어디에 있느냐」와 「한도·429 인가」만 바꾼다.
ste() { if stage_transient_exit "$@"; then printf '0'; else printf '1'; fi; }
TR_CONN='{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s-tr","result":"API Error: Connection error."}'
printf '%s\n' "$LIM_INIT" "$TR_CONN" > "$LIMD/t1.json"
check "일시 원인 판정 1: 종단 result 의 Connection error 는 참" "$(ste "$LIMD/t1.json")" "0"
printf '%s\n' "$LIM_INIT" '{"type":"error","error":{"message":"getaddrinfo ENOTFOUND api.anthropic.com"}}' > "$LIMD/t2.json"
check "일시 원인 판정 2: 종단 error 객체의 ENOTFOUND 는 참" "$(ste "$LIMD/t2.json")" "0"
printf '%s\n' "$LIM_INIT" "$TR_CONN" '{"type":"result","subt' > "$LIMD/t3.json"
check "일시 원인 판정 3: 종단 객체 뒤의 찢긴 줄은 종단 객체가 아니다" "$(ste "$LIMD/t3.json")" "0"
printf '%s\n' "$LIM_INIT" \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"curl: (6) getaddrinfo ENOTFOUND example.invalid"}]}}' \
  "$LIM_OK" > "$LIMD/t4.json"
check "일시 원인 판정 4: 도구 출력 안의 ENOTFOUND 는 거짓 (종단은 성공)" "$(ste "$LIMD/t4.json")" "1"
printf '%s\n' "$LIM_INIT" \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"socket hang up"}]}}' \
  '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"tool loop aborted"}' > "$LIMD/t5.json"
check "일시 원인 판정 5: 도구 출력에만 단절 문구가 있는 크래시는 거짓" "$(ste "$LIMD/t5.json")" "1"
printf '%s\n' "$LIM_INIT" \
  '{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"API Error: Connection error."}' > "$LIMD/t6.json"
check "일시 원인 판정 6: 429 봉투는 문구가 맞아도 거짓" "$(ste "$LIMD/t6.json")" "1"
# a 의 실제 사망 모양에서 봉투 문면만 연결 오류 문구로 바꾼다.
{ for i in 1 2 3 4 5; do printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_OK"; done
  printf '%s\n' "$LIM_INIT" "$LIM_REJECTED" "$LIM_INIT" "$LIM_INIT" "$LIM_OK" "$LIM_OK" "$LIM_OK" \
    '{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"session_id":"s-lim","result":"Connection error · resets 3pm"}'
} > "$LIMD/t7.json"
check "일시 원인 판정 7: 한도 사망 모양은 거짓 (한도 경로가 기다린다)" "$(ste "$LIMD/t7.json")" "1"
check "일시 원인 판정 7 대조: 같은 스트림은 한도 판정에서 참" "$(sle "$LIMD/t7.json")" "0:"
printf '%s\n' "$LIM_INIT" "$TR_CONN" "$LIM_OK" > "$LIMD/t8.json"
check "일시 원인 판정 8: 단절 뒤 성공 봉투가 종단이면 거짓" "$(ste "$LIMD/t8.json")" "1"
printf '%s\n' "$LIM_INIT" '{"type":"result","is_error":true,"result":"Can'"'"'t reach the API"}' > "$LIMD/t9.json"
check "일시 원인 판정 9: Can't reach 문구도 참 (따옴표가 든 문구)" "$(ste "$LIMD/t9.json")" "0"
check "일시 원인 판정 10: 없는 파일과 빈 인자는 거짓" "$(ste "$LIMD/none.json")$(ste '')" "11"
# 서버 오류(5xx) 는 문면이 아니라 종단 객체의 상태 값으로 읽는다. 실제 500 종단은
# 숫자 상태를 싣고, 문자열로 직렬화된 상태도 같은 값으로 읽는다.
TR_500='{"type":"result","subtype":"success","is_error":true,"api_error_status":500,"session_id":"s-tr","result":"API Error: 500 Internal server error. This is a server-side issue, usually temporary — try again in a moment."}'
printf '%s\n' "$LIM_INIT" "$TR_500" > "$LIMD/t11.json"
check "일시 원인 판정 11: 실제 꼴의 500 종단은 참" "$(ste "$LIMD/t11.json")" "0"
printf '%s\n' "$LIM_INIT" \
  '{"type":"result","subtype":"success","is_error":true,"api_error_status":529,"result":"Overloaded"}' > "$LIMD/t12.json"
check "일시 원인 판정 12: 529 종단은 참" "$(ste "$LIMD/t12.json")" "0"
check "일시 원인 판정 13: 옛 rejected 뒤 529 종단(한도 판정 e 꼴)은 참" "$(ste "$LIMD/e.json")" "0"
check "일시 원인 판정 13 대조: 같은 스트림은 한도 판정에서 거짓" "$(sle "$LIMD/e.json")" "1:"
printf '%s\n' "$LIM_INIT" \
  '{"type":"result","subtype":"success","is_error":true,"api_error_status":"503","result":"Service Unavailable"}' > "$LIMD/t14.json"
check "일시 원인 판정 14: 문자열 \"503\" 상태도 참" "$(ste "$LIMD/t14.json")" "0"
printf '%s\n' "$LIM_INIT" \
  '{"type":"result","subtype":"success","is_error":true,"api_error_status":400,"result":"API Error: 400 invalid_request_error"}' > "$LIMD/t15.json"
check "일시 원인 판정 15: 400 종단은 거짓" "$(ste "$LIMD/t15.json")" "1"
printf '%s\n' "$LIM_INIT" \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"{\"api_error_status\":500,\"result\":\"API Error: 500\"}"}]}}' \
  "$LIM_OK" > "$LIMD/t16.json"
check "일시 원인 판정 16: 도구 출력 안의 500 은 거짓 (종단은 성공)" "$(ste "$LIMD/t16.json")" "1"
printf '%s\n' "$LIM_INIT" "$TR_500" "$LIM_OK" > "$LIMD/t17.json"
check "일시 원인 판정 17: 500 오류 객체 뒤 성공 봉투가 종단이면 거짓" "$(ste "$LIMD/t17.json")" "1"

check "읽기 사상: 한도 종료 는 크래시로 읽는다" "$(terminal_route_class '한도 종료')" "크래시"
for rc_class in '정상 완료' '의도된 park' '산출물 없는 정지' '공허한 성공' '크래시' \
                '적용 불명' '외부 종료' '한도-형상 회수' '거절 종료'; do
  check "읽기 사상: $rc_class 는 그대로" "$(terminal_route_class "$rc_class")" "$rc_class"
done

# 경로 A. 판정은 시도 핀과 거둔 종료(`.rc`)가 함께 있을 때만 서고, stdout 은
# 부류만 싣는다 — 호출부가 `$(classify_termination …)` 로 부류를 받는다.
lim_pin() {  # lim_pin <stage> <attempt> <stream-file> [rc]
  printf '%s\n' "$2" > "$RUN_DIR/$1.attempt"
  cp "$3" "$RUN_DIR/log/$1#$2.json"
  if [ -n "${4:-}" ]; then printf '%s\n' "$4" > "$RUN_DIR/$1.rc"; fi
}
lim_pin Lk1 1 "$LIMD/a.json" 1
check "경로 A: 한도 스트림 rc 1 은 한도 종료 (stdout 은 부류뿐)" \
  "$(classify_termination Lk1 1 1 2>"$WORK/lk1.err")" "한도 종료"
check "경로 A: 한도 종료는 경고를 내지 않는다" "$(grep -c . "$WORK/lk1.err")" "0"
lim_pin Lk2 1 "$LIMD/a.json"
check "경로 A: 거두지 않은 스테이지(.rc 없음)는 크래시" "$(classify_termination Lk2 1 1)" "크래시"
lim_pin Lk3 1 "$LIMD/c.json" 1
check "경로 A: 형상 불완전은 정확히 크래시" \
  "$(classify_termination Lk3 1 1 2>"$WORK/lk3.err")" "크래시"
check "경로 A: 형상 불완전 경고는 stderr 에 F 를 이름하는 한 줄" \
  "$(grep -c "\[warn\] 한도 형상 불완전 (F) $RUN_DIR/log/Lk3#1.json\$" "$WORK/lk3.err")" "1"
lim_pin Lk4 1 "$LIMD/a.json" 1; reap_mark Lk4 한도형상
check "경로 A: 회수 표지는 한도 스트림보다 앞선다" "$(classify_termination Lk4 1 1)" "한도-형상 회수"
lim_pin Lk5 1 "$LIMD/a.json" 1
cp "$RUN_DIR/halt/Sx.md" "$RUN_DIR/halt/Lk5#1.md"
check "경로 A: 멈춤 기록은 한도 스트림보다 앞선다" "$(classify_termination Lk5 1 1)" "의도된 park"
lim_pin Lk6 1 "$LIMD/a.json" 0
check "경로 A: rc 0 은 rc=0 부류 (정상 완료)" "$(classify_termination Lk6 0 0)" "정상 완료"
check "경로 A: rc 0 은 rc=0 부류 (공허한 성공)" "$(classify_termination Lk6 0 1)" "공허한 성공"
cp "$LIMD/a.json" "$RUN_DIR/log/Lk7.json"; printf '1\n' > "$RUN_DIR/Lk7.rc"
check "경로 A: 핀 없는 범위 밖 스트림은 크래시" "$(classify_termination Lk7 1 1)" "크래시"
printf '%s\n' "$LIM_INIT" > "$LIMD/crash.json"
cp "$LIMD/a.json" "$RUN_DIR/log/Lk8#1.json"
lim_pin Lk8 2 "$LIMD/crash.json" 1
check "경로 A: 핀이 가리키는 시도 2 가 보통 크래시면 시도 1 의 한도는 읽지 않는다" \
  "$(classify_termination Lk8 1 1)" "크래시"
# 한 세션을 재부착으로 이어 간 세 시도는 session_id 를 공유하면서 부류가 다르다.
# 시도의 정체는 핀이 가리키는 파일이다.
printf '%s\n' "$LIM_INIT" "$LIM_ALLOWED" "$LIM_OK" > "$LIMD/ok.json"
lim_pin Lk9 1 "$LIMD/a.json" 1;  lk9_1=$(classify_termination Lk9 1 1)
lim_pin Lk9 2 "$LIMD/ok.json" 0; lk9_2=$(classify_termination Lk9 0 0)
lim_pin Lk9 3 "$LIMD/a.json" 1;  lk9_3=$(classify_termination Lk9 1 1)
check "경로 A: 한 세션의 세 시도는 시도별로 분류된다" "$lk9_1/$lk9_2/$lk9_3" "한도 종료/정상 완료/한도 종료"

# 거절 종료 판정. num_turns 가 0 보다 큰 마지막 result 봉투의 stop_reason 만 읽는다.
# 실측 모양: 거절 봉투(47턴) 뒤에 새 init 과 0턴짜리 빈 봉투가 붙어 파일 끝이 거절이
# 아니다. 마지막 봉투만 읽으면 이것을 놓치고, 아무 봉투나 읽으면 거절 뒤 정상으로
# 끝난 세션을 잘못 잡는다.
REF_INIT='{"type":"system","subtype":"init","session_id":"s-ref"}'
REF_ENV='{"type":"result","subtype":"success","is_error":false,"num_turns":47,"stop_reason":"refusal","session_id":"s-ref","result":""}'
REF_EMPTY='{"type":"result","subtype":"success","is_error":false,"num_turns":0,"session_id":"s-ref","result":""}'
REF_OK='{"type":"result","subtype":"success","is_error":false,"num_turns":2,"stop_reason":"end_turn","session_id":"s-ref","result":"done"}'
REFD="$WORK/refusal"; mkdir -p "$REFD"
srx() { if stage_refusal_exit "$@"; then printf 0; else printf 1; fi; }
printf '%s\n' "$REF_INIT" "$REF_OK" "$REF_INIT" "$REF_ENV" "$REF_INIT" "$REF_EMPTY" > "$REFD/a.json"
check "거절 판정 a: 0턴 빈 봉투 뒤에 숨은 거절도 거절" "$(srx "$REFD/a.json")" "0"
printf '%s\n' "$REF_INIT" "$REF_ENV" "$REF_INIT" "$REF_OK" > "$REFD/b.json"
check "거절 판정 b: 거절 뒤 정상으로 끝난 세션은 거절 아님" "$(srx "$REFD/b.json")" "1"
printf '%s\n' "$REF_INIT" "$REF_OK" > "$REFD/c.json"
check "거절 판정 c: 거절 없는 스트림은 거절 아님" "$(srx "$REFD/c.json")" "1"
printf '%s\n' "$REF_INIT" "$REF_ENV" '{"type":"result","subt' > "$REFD/d.json"
check "거절 판정 d: 찢긴 꼬리는 건너뛴다" "$(srx "$REFD/d.json")" "0"
check "거절 판정 e: 없는 파일은 거절 아님" "$(srx "$REFD/none.json")" "1"
check "거절 판정 e: 빈 인자는 거절 아님" "$(srx '')" "1"
lim_pin Rf1 1 "$REFD/a.json" 1
check "종단: 거절 스트림 rc 1 은 거절 종료 (크래시 아님)" "$(classify_termination Rf1 1 1)" "거절 종료"
lim_pin Rf2 1 "$REFD/a.json" 0
check "종단: 거절 스트림 rc 0 은 거절 종료 (공허한 성공 아님)" "$(classify_termination Rf2 0 1)" "거절 종료"
check "종단: 술어가 서면 거절 스트림도 정상 완료" "$(classify_termination Rf2 0 0)" "정상 완료"
lim_pin Rf3 1 "$REFD/a.json" 1
cp "$RUN_DIR/halt/Sx.md" "$RUN_DIR/halt/Rf3#1.md"
check "종단: 멈춤 기록은 거절 스트림보다 앞선다" "$(classify_termination Rf3 1 1)" "의도된 park"
lim_pin Rf4 1 "$REFD/b.json" 1
check "종단: 거절 뒤 정상으로 끝난 크래시는 크래시" "$(classify_termination Rf4 1 1)" "크래시"
check "읽기 사상: 거절 종료 는 크래시로 접지 않는다" "$(terminal_route_class '거절 종료')" "거절 종료"
case "$(refusal_message)" in
  *'한 번뿐'*'거절 소진'*) ok "거절 재부착 문면은 1회와 거절 소진 park 를 말한다" ;;
  *) bad "거절 재부착 문면" "$(refusal_message)" ;;
esac

# 잔여 결과 줄. 몫·제외·결과 줄의 유무를 축자 표제로 돌려준다.
RSD="$WORK/residual"; mkdir -p "$RSD/halt"
rs_doc() {  # rs_doc <file> <구현 슬라이스 수 1|2> [A 의 잔여 항목 줄]
  {
    printf '# 문서\n\n## 구현 시 검증 항목\n\n'
    printf '### R1. 첫 항목\n\n**분류**: 결정론적\n**검증 등급**: 구현 시 검증\n\n'
    printf '### R2. 기록된 항목\n\n**분류**: 결정론적\n**검증 등급**: 검증됨(통과)\n**구현 시 검증 기록**: 2026-10-12 — 통과\n\n'
    printf '### R3. 주의 항목\n\n**분류**: 결정론적\n**실행 주의**: 비용이 든다\n**검증 등급**: 구현 시 검증\n\n'
    printf '### R4. 구현 후 항목\n\n**분류**: 결정론적\n**검증 시점**: 구현 후\n**검증 등급**: 구현 시 검증\n\n'
    printf '### R5. 미니 구현 항목\n\n**분류**: 미니 구현\n**검증 등급**: 구현 시 검증\n\n'
    printf '### R6. 외부 항목\n\n**분류**: 외부 환경\n**검증 등급**: 구현 시 검증\n\n'
    printf '### R7. 좌석 항목\n\n**분류**: 결정론적\n**검증 등급**: 구현 시 검증\n\n'
    printf '## 구현 슬라이싱\n\n### 슬라이스 A\n\n**스킬**: implement\n'
    [ -z "${3:-}" ] || printf '%s\n' "$3"
    if [ "$2" = "2" ]; then printf '\n### 슬라이스 B\n\n**스킬**: implement\n'; fi
  } > "$1"
}
rs_doc "$RSD/one.md" 1
check "잔여: 구현 슬라이스 하나는 전부가 몫, 제외 뒤 남는 표제" \
  "$(residual_share_missing "$RSD/one.md" A | tr '\n' '|')" "### R1. 첫 항목|### R6. 외부 항목|### R7. 좌석 항목|"
printf '**좌석 실행 항목**: R7\n' > "$RSD/halt/A#2.md"
# (c) 의 제외는 스킬이 계획에 쓰라고 지시한 고정 줄 하나만 읽는다. 산문으로 (c) 와
# R<n> 을 함께 적은 줄은 아무것도 빼지 않는다.
printf -- '- R6 은 (c) 외부 프로브로 이 스테이지에서 돌리지 않는다\n' > "$RSD/A.plan.md"
check "잔여: 산문으로 밝힌 (c) 는 빠지지 않는다 (고정 줄만 읽는다)" \
  "$(residual_share_missing "$RSD/one.md" A "$RSD/halt" "$RSD/A.plan.md" | tr '\n' '|')" "### R1. 첫 항목|### R6. 외부 항목|"
printf 'Scope: x\n\n미실행 잔여: R6\n' > "$RSD/A.plan.md"
check "잔여: 좌석 실행 항목과 미실행 잔여 줄의 (c) 항목은 빠진다" \
  "$(residual_share_missing "$RSD/one.md" A "$RSD/halt" "$RSD/A.plan.md" | tr '\n' '|')" "### R1. 첫 항목|"
printf '미실행 잔여: R1, R60\n' > "$RSD/A.plan.md"
check "잔여: 미실행 잔여 줄은 (c) 가 아닌 항목을 빼지 않고 표지를 통째로 비교한다" \
  "$(residual_share_missing "$RSD/one.md" A "$RSD/halt" "$RSD/A.plan.md" | tr '\n' '|')" "### R1. 첫 항목|### R6. 외부 항목|"
rs_doc "$RSD/two.md" 2 '**잔여 항목**: 「### R1. 첫 항목」, 「### R2. 기록된 항목」'
check "잔여 항목 필드는 축자 표제 줄로 읽힌다" \
  "$(slice_residual_headings "$RSD/two.md" A | tr '\n' '|')" "### R1. 첫 항목|### R2. 기록된 항목|"
check "잔여: 구현 슬라이스가 둘이면 필드에 적힌 몫만" \
  "$(residual_share_missing "$RSD/two.md" A | tr '\n' '|')" "### R1. 첫 항목|"
check "잔여: 필드 없는 슬라이스는 몫이 없다" "$(residual_share_missing "$RSD/two.md" B)" ""
check "잔여: 없는 문서는 빈 몫" "$(residual_share_missing "$RSD/none.md" A)" ""
rs_doc "$RSD/none-share.md" 2 '**잔여 항목**: 없음'
check "잔여: 없음 은 몫이 없다는 표기다" \
  "$(slice_residual_headings "$RSD/none-share.md" A)/$(residual_share_missing "$RSD/none-share.md" A)" "/"
rs_doc "$RSD/wide.md" 2 '**잔여 항목**: 「### R1. 첫 항목」,「### R6. 외부 항목」 ， 「### R7. 좌석 항목」'
check "잔여 항목: 쉼표 앞뒤 공백과 전각 쉼표도 구분자다" \
  "$(slice_residual_headings "$RSD/wide.md" A | tr '\n' '|')" "### R1. 첫 항목|### R6. 외부 항목|### R7. 좌석 항목|"
# 선언이 없는 문서 — 라우터는 세그먼트 하나를 계획하고 그 세그먼트가 전부를 갖는다.
# 이 런의 원장에 세그먼트가 둘 이상이면 몫을 정한 곳이 없으니 아무도 갖지 않는다.
{ printf '# 문서\n\n## 구현 시 검증 항목\n\n### R1. 첫 항목\n\n**분류**: 결정론적\n**검증 등급**: 구현 시 검증\n'; } > "$RSD/nodecl.md"
check "잔여: 선언 없는 문서에서 세그먼트가 하나면 전부가 몫" \
  "$( ( LEDGER="$RSD/l1.md"; LEDGER_SCOPE=파일; printf -- '- `segment` | id=A | 워크트리=/x\n' > "$LEDGER"
        residual_share_missing "$RSD/nodecl.md" A ) )" "### R1. 첫 항목"
check "잔여: 선언 없는 문서에서 세그먼트가 둘이면 몫이 없다" \
  "$( ( LEDGER="$RSD/l2.md"; LEDGER_SCOPE=파일; printf -- '- `segment` | id=A | 워크트리=/x\n- `segment` | id=B | 워크트리=/y\n' > "$LEDGER"
        residual_share_missing "$RSD/nodecl.md" A ) )" ""

# 닫히지 않은 결정. `## 미해결 이슈 / 트레이드오프` 에서 해결이 아닌 항목 가운데
# 이 세그먼트에 닿는 `구현 전 결정`(실패 닫힘으로 읽힌 것 포함)의 표제를 문서 순서로 낸다.
UCD="$WORK/unclosed"; mkdir -p "$UCD"
uc_slicing() { printf '## 구현 슬라이싱\n\n**슬라이스 수**: 2\n\n### 슬라이스 A\n\n**스킬**: implement\n\n### 슬라이스 B\n\n**스킬**: implement\n'; }
uc_five() {  # uc_five <file> [기준 없는 재량 항목을 넣는가 1|0]
  {
    printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n안내 줄은 항목이 아니다.\n\n'
    printf '### 미결 1. A 에 닿는 결정\n**상태**: 대기\n**구현 처분**: 구현 전 결정\n**닿는 슬라이스**: A\n\n'
    printf '### 미결 2. 기준 있는 재량\n**상태**: 대기\n**구현 처분**: 구현 재량\n**재량 기준**: 짧은 쪽을 고른다\n\n'
    [ "${2:-1}" = "0" ] || printf '### 미결 3. 기준 없는 재량\n상태: 보류\n구현 처분: 구현 재량\n\n'
    printf '### 미결 4. 구현 무관\n**상태**: 대기\n**구현 처분**: 구현 무관\n\n'
    printf '### 미결 5. 해결된 항목\n**상태**: 해결\n\n'
    uc_slicing
  } > "$1"
}
uc_five "$UCD/five.md"
check "미결: A 에는 A 에 닿는 결정과 기준 없는 재량이 닿는다" \
  "$(unresolved_closure_pending "$UCD/five.md" A | tr '\n' '|')" "### 미결 1. A 에 닿는 결정|### 미결 3. 기준 없는 재량|"
check "미결: B 에는 기준 없는 재량만 닿는다" \
  "$(unresolved_closure_pending "$UCD/five.md" B | tr '\n' '|')" "### 미결 3. 기준 없는 재량|"
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 옛 항목\n**상태**: 대기\n\n'; uc_slicing; } > "$UCD/old.md"
check "미결: 필드 없는 옛 항목은 A·B 모두에 닿는다" \
  "$(unresolved_closure_pending "$UCD/old.md" A)/$(unresolved_closure_pending "$UCD/old.md" B)" "### 미결 1. 옛 항목/### 미결 1. 옛 항목"
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 없는 슬라이스\n**상태**: 대기\n**구현 처분**: 구현 전 결정\n**닿는 슬라이스**: Z\n\n'; uc_slicing; } > "$UCD/noid.md"
check "미결: 문서에 없는 슬라이스 id 는 전체로 읽힌다" \
  "$(unresolved_closure_pending "$UCD/noid.md" B)" "### 미결 1. 없는 슬라이스"
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 골격급\n**상태**: 대기\n**골격급**: 예\n**구현 처분**: 구현 재량\n**재량 기준**: 아무거나\n\n'
  printf '### 미결 2. 합성\n**상태**: 대기\n**사유**: 감사 합성 요구 — 사람 판단\n**구현 처분**: 구현 무관\n\n'; uc_slicing; } > "$UCD/forced.md"
check "미결: 골격급·합성 요구는 적힌 처분과 무관하게 구현 전 결정" \
  "$(unresolved_closure_pending "$UCD/forced.md" B | tr '\n' '|')" "### 미결 1. 골격급|### 미결 2. 합성|"
printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n없음\n' > "$UCD/none-items.md"
check "미결: 본문이 없음 한 줄이면 항목 없음" "$(unresolved_closure_pending "$UCD/none-items.md" A)" ""
printf '# 문서\n\n## 합의된 아키텍처\n\n본문\n' > "$UCD/no-section.md"
check "미결: 절이 없으면 항목 없음" "$(unresolved_closure_pending "$UCD/no-section.md" A)" ""
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 빈 값\n**상태**: 대기\n**구현 처분**:   \n\n'; uc_slicing; } > "$UCD/empty-value.md"
check "미결: 빈 처분 값은 실패 닫힘으로 닿는다" "$(unresolved_closure_pending "$UCD/empty-value.md" B)" "### 미결 1. 빈 값"
printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n```\n### 미결 1. 울타리 안\n' > "$UCD/unclosed-fence.md"
case "$(unresolved_closure_pending "$UCD/unclosed-fence.md" A)" in
  '문서 판독 불가 — '*) ok "미결: 울타리가 닫히지 않은 문서는 판독 불가 한 줄" ;;
  *) bad "미결: 울타리 미닫힘" "$(unresolved_closure_pending "$UCD/unclosed-fence.md" A)" ;;
esac
case "$(unresolved_closure_pending "$UCD/missing.md" A)" in
  '문서 판독 불가 — '*) ok "미결: 없는 문서 경로는 판독 불가 한 줄" ;;
  *) bad "미결: 없는 문서" "$(unresolved_closure_pending "$UCD/missing.md" A)" ;;
esac
check "미결: 문서 인자가 비면 빈 출력" "$(unresolved_closure_pending '' A)" ""
printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n| 항목 | 상태 | 비고 |\n| --- | --- | --- |\n| 표 항목 하나 | 대기 | x |\n| 표 항목 둘 | 해결 | y |\n\n### 미결 9. 표 아래 항목\n**상태**: 대기\n**구현 처분**: 구현 무관\n' > "$UCD/table.md"
check "미결: 표 행은 해결이 아니면 첫 셀을 표제로 전체에 닿고, 표 아래 하위 표제는 제 규칙대로" \
  "$(unresolved_closure_pending "$UCD/table.md" A | tr '\n' '|')" "표 항목 하나|"
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 앞 절\n**상태**: 대기\n\n## 미해결 이슈 / 트레이드오프 (두 번째)\n\n없음\n'; } > "$UCD/last.md"
check "미결: 절은 표제의 마지막 일치다" "$(unresolved_closure_pending "$UCD/last.md" A)" ""
printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n### 미결 1. 선언 없음\n**상태**: 대기\n**구현 처분**: 구현 전 결정\n**닿는 슬라이스**: A\n' > "$UCD/nodecl.md"
check "미결: 슬라이싱이 없는 문서는 모든 세그먼트가 전체에 닿는다" "$(unresolved_closure_pending "$UCD/nodecl.md" B)" "### 미결 1. 선언 없음"
# 작성자가 같은 줄에 메모를 단 해결 값. 재수렴이 실제로 남긴 철자 그대로 닫히고,
# `해결` 로 시작할 뿐인 다른 값은 열린 채로 남는다.
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n'
  printf '| 항목 | 상태 |\n| --- | --- |\n| 표 메모 | 해결 — x |\n\n'
  printf '### 미결 1. 줄표 메모\n**상태**: 해결 — 사람이 재수렴을 고른 뒤 결정을 문서에 썼다\n\n'
  printf '### 미결 2. 괄호 메모\n- **상태**: 해결 (사용자 확인)\n\n'
  printf '### 미결 3. 붙은 괄호\n상태: 해결(팀 결정)\n\n'
  printf '### 미결 4. 가운뎃점\n**상태**: 해결 · **Closed by**: 감사\n\n'
  printf '### 미결 5. 됨\n**상태**: 해결됨\n\n'
  printf '### 미결 6. 키와 값을 함께 굵게\n- **상태: 해결** — 메모\n'; } > "$UCD/note.md"
check "미결: 같은 줄에 메모를 단 해결 값은 ### 항목과 표 칸 모두 닫힌다" "$(unresolved_closure_pending "$UCD/note.md" A)" ""
{ printf '# 문서\n\n## 미해결 이슈 / 트레이드오프\n\n'
  printf '| 항목 | 상태 |\n| --- | --- |\n| 표 대기 | 해결 대기 |\n\n'
  printf '### 미결 1. 해결 대기\n**상태**: 해결 대기\n\n'
  printf '### 미결 2. 해결책\n**상태**: 해결책 검토 중\n\n'
  printf '### 미결 3. 굵은 대기\n- **상태: 대기** — 메모\n'; } > "$UCD/note-open.md"
check "미결: 해결 로 시작할 뿐인 값은 열린 채로 남는다" \
  "$(unresolved_closure_pending "$UCD/note-open.md" A | tr '\n' '|')" "표 대기|### 미결 1. 해결 대기|### 미결 2. 해결책|### 미결 3. 굵은 대기|"
check "미결 이어가기 문구는 표제를 축자로 싣는다" \
  "$(unclosed_unmet_message "$(printf '### 미결 1. A 에 닿는 결정\n### 미결 3. 기준 없는 재량')")" \
  "닫히지 않은 결정 항목이 있어 계획을 받을 수 없다 — 「### 미결 1. A 에 닿는 결정」, 「### 미결 3. 기준 없는 재량」; 정지 기록을 쓰라"

# 억제·덮어쓰기 판정. 프로세스 A 이고 판독 출력이 있으면 부류(정상 완료만 공허한
# 성공으로)와 첫 표제를 내고, 그 밖에는 아무것도 내지 않는다.
uc_five "$UCD/five-b.md" 0
ucv() { local o; if o=$(unresolved_closure_verdict "$@"); then printf 'Y:%s' "$(printf '%s' "$o" | tr '\n' '|')"; else printf 'N:%s' "$o"; fi; }
check "미결 판정: 프로세스 A·A 의 정상 완료는 억제와 공허한 성공" \
  "$(ucv '정상 완료' 0 "$UCD/five.md" A)" "Y:공허한 성공|### 미결 1. A 에 닿는 결정"
check "미결 판정: B 의 판독이 빈 문서면 억제하지 않는다" "$(ucv '정상 완료' 0 "$UCD/five-b.md" B)" "N:"
check "미결 판정: 프로세스 B 는 억제하지 않는다" "$(ucv '정상 완료' 1 "$UCD/five.md" A)" "N:"
check "미결 판정: 의도된 park·크래시·거절 종료·산출물 없는 정지는 덮지 않는다" \
  "$(ucv '의도된 park' 0 "$UCD/five.md" A)/$(ucv '크래시' 0 "$UCD/five.md" A)/$(ucv '거절 종료' 0 "$UCD/five.md" A)/$(ucv '산출물 없는 정지' 0 "$UCD/five.md" A)" \
  "Y:의도된 park|### 미결 1. A 에 닿는 결정/Y:크래시|### 미결 1. A 에 닿는 결정/Y:거절 종료|### 미결 1. A 에 닿는 결정/Y:산출물 없는 정지|### 미결 1. A 에 닿는 결정"
( RUN_DIR="$UCD/run"; mkdir -p "$RUN_DIR"; printf 'plan\n' > "$RUN_DIR/A.plan.md"
  unresolved_plan_suppress "$RUN_DIR" A
  [ ! -e "$RUN_DIR/A.plan.md" ] && [ -f "$RUN_DIR/A.plan.md.suppressed" ] && [ -z "$(stage_plan_sha256 '' A)" ] ) \
  && ok "미결 억제: 계획 파일은 .suppressed 로 옮겨져 대체 해시의 원천에서 빠진다" \
  || bad "미결 억제: 계획 파일 이동" "A.plan.md 가 남았거나 대체 해시가 나왔다"
# 세 자리가 판정 함수를 부르는가 — 정적 단언.
check "미결 판정은 segment_cycle 첫 시도와 continue_attempt 에서 불린다" \
  "$(grep -c 'unresolved_closure_verdict "\$class" "\$procb" "\$DOC" "\$seg"\|unresolved_closure_verdict "\$CONTINUE_CLASS" "\$uprocb"' "$DRIVER" || true)" "2"
printf '**스킬**: implement-unattended\n**스텝**: Step 1 CFI-U3 BT-STOP — 미결 결정\n' > "$UCD/h1.md"
printf '**스킬**: implement-unattended\n**스텝**: Step 3 CFI-U3 BT-STOP — 미결 결정 아님\n' > "$UCD/h2.md"
check "미결 결정 정지 판별은 스텝 값 전체를 비교한다" \
  "$(halt_step_is_unclosed_decision "$UCD/h1.md" && printf y || printf n)$(halt_step_is_unclosed_decision "$UCD/h2.md" && printf y || printf n)" "yn"
# 사람 둔 어긋남 판독은 첫 스텝 값의 공백을 모두 지우고 dash 다섯 종을 - 로 바꾼 뒤
# CFI-U3BT-STOP 과 그 뒤 사람둔어긋남 을 찾는다. 철자가 조금 어긋난 기록도 참이고,
# 꼬리 없는 BT-STOP·미결 결정·강제 표면 정지·뒤집힌 순서는 거짓이다.
kd_n=0 kd_got='' kd_want=''
while IFS='|' read -r kd_w kd_step; do
  kd_n=$((kd_n + 1))
  printf '%s\n' '**스킬**: implement-unattended' "**스텝**: $kd_step" '**분류**: gate-unanswerable' > "$UCD/kd$kd_n.md"
  kd_want="$kd_want$kd_w"
  if halt_step_is_kept_drift "$UCD/kd$kd_n.md"; then kd_got="${kd_got}y"; else kd_got="${kd_got}n"; fi
done <<EOF
y|Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남 (2줄)
y|Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남 아님
y|Step 2 CFI-U3 BT-STOP – 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP —  사람  둔 어긋남
y|Step 2 CFI-U3  BT-STOP — 사람 둔 어긋남
y|Step 2 CFI–U3 BT–STOP — 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP - 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP —$(printf '\302\240')사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP$(printf '\343\200\200')—$(printf '\342\200\203')사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP ‒ 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP ― 사람 둔 어긋남
y|Step 2 CFI-U3 BT-STOP − 사람 둔 어긋남
n|Step 2 CFI-U3 BT-STOP
n|Step 1 CFI-U3 BT-STOP — 미결 결정
n|Step 3 강제 표면 좌석 적용 — 사람 둔 어긋남
n|사람 둔 어긋남 — Step 2 CFI-U3 BT-STOP
EOF
check "사람 둔 어긋남 판독은 꼬리·dash 종류·겹친 공백·유니코드 공백 변형을 받고 다른 정지는 받지 않는다" "$kd_got" "$kd_want"
printf '%s\n' '**스텝**: Step 1 CFI-U3 BT-STOP — 미결 결정' '**스텝**: Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남' > "$UCD/kd-two.md"
check "사람 둔 어긋남 판독은 첫 스텝 줄만 읽고, 없는 파일은 거짓이다 (둘째 스텝 줄·미결 결정 정지는 아님)" \
  "$(for f in kd-two kd-none h1; do halt_step_is_kept_drift "$UCD/$f.md" && printf y || printf n; done)" "nnn"
# 검증기 — 설계 스킬이 쓰라고 한 표기는 통과하고, 그 밖의 값은 이유를 대며 거절된다.
rs_full() {  # rs_full <file> <잔여 항목 값>
  {
    printf '# 문서\n\n## 구현 시 검증 항목\n\n### R1. 첫 항목\n\n**검증 등급**: 구현 시 검증\n\n'
    printf '## 구현 슬라이싱\n\n'
    for rs_id in A B; do
      printf '### 슬라이스 %s\n**스킬**: implement\n**레포**: `o/r`\n**선언 파일**: `a.txt`\n**선행**: 없음\n**절단점**: 커밋\n' "$rs_id"
      [ "$rs_id" != A ] || printf '**잔여 항목**: %s\n' "$2"
      printf '\n'
    done
  } > "$1"
}
rs_sfo() { local e rc=0; e=$(slicing_fields_ok "$1" 2>&1 >/dev/null) || rc=$?; printf '%s:%s' "$rc" "$e"; }
rs_full "$RSD/v-list.md" '「### R1. 첫 항목」'
check "검증기: 잔여 절에 있는 표제 목록은 통과한다" "$(rs_sfo "$RSD/v-list.md")" "0:"
rs_full "$RSD/v-none.md" '없음'
check "검증기: 없음 은 통과한다" "$(rs_sfo "$RSD/v-none.md")" "0:"
rs_full "$RSD/v-tail.md" '「### R1. 첫 항목」 그리고 나머지'
case "$(rs_sfo "$RSD/v-tail.md")" in 1:*'잔여 항목이'*) ok "검증기: 마지막 」 뒤 덧붙임 글은 거절된다" ;; *) bad "덧붙임 글 거절" "$(rs_sfo "$RSD/v-tail.md")" ;; esac
rs_full "$RSD/v-gone.md" '「### R9. 없는 항목」'
case "$(rs_sfo "$RSD/v-gone.md")" in 1:*'구현 시 검증 항목'*'없음'*) ok "검증기: 잔여 절에 없는 표제는 거절된다" ;; *) bad "없는 표제 거절" "$(rs_sfo "$RSD/v-gone.md")" ;; esac
# `**화면**` — 문법을 소유한 설계 스킬의 예시 줄을 직접 읽어 검증기에 넣는다. 예시가
# 없으면 실패한다: 문법과 검증기를 잇는 것이 이 단언이라, 건너뛰면 아무것도 재지 않는다.
SCR_SKILLS="$(dirname "$DRIVER")/../skills"
SCR_EX=$(sed -nE 's/^[[:space:]]*(\*\*화면\*\*: .*)$/\1/p' "$SCR_SKILLS/design/SKILL.md")
scr_doc() {  # scr_doc <file> <A 의 화면 줄, 빈 값이면 줄 없음>
  {
    printf '# 문서\n\n## 구현 슬라이싱\n\n'
    printf '### 슬라이스 A\n**스킬**: implement\n**레포**: `o/r`\n**선언 파일**: `a.txt`\n**선행**: 없음\n**절단점**: 커밋\n'
    [ -z "$2" ] || printf '%s\n' "$2"
    printf '\n'
  } > "$1"
}
check "화면: 설계 스킬의 문법 예시는 두 모양(없음, 화면 id 목록) 두 줄이다" \
  "$(printf '%s\n' "$SCR_EX" | grep -c . | tr -d ' '):$(printf '%s\n' "$SCR_EX" | grep -c '^\*\*화면\*\*: 없음$' | tr -d ' ')" "2:1"
scr_n=0
while IFS= read -r scr_line; do
  [ -n "$scr_line" ] || continue
  scr_n=$((scr_n + 1))
  scr_doc "$RSD/scr-ex$scr_n.md" "$scr_line"
  check "화면: 문법 예시 「${scr_line}」 는 검증기를 통과한다" "$(rs_sfo "$RSD/scr-ex$scr_n.md")" "0:"
done <<EOF
$SCR_EX
EOF
scr_doc "$RSD/scr-absent.md" ""
check "화면: 필드가 없는 슬라이스는 거절되지 않는다 (선택 필드)" "$(rs_sfo "$RSD/scr-absent.md")" "0:"
for scr_bad in 'Order-List' 'order-list,order-detail' 'order-list, ' '모두' 'order_list'; do
  scr_doc "$RSD/scr-bad.md" "**화면**: $scr_bad"
  case "$(rs_sfo "$RSD/scr-bad.md")" in
    1:*'화면이'*) ok "화면: 모양이 틀린 값 「${scr_bad}」 는 거절된다" ;;
    *) bad "화면 모양 거절 「${scr_bad}」" "$(rs_sfo "$RSD/scr-bad.md")" ;;
  esac
done
check "화면: 모양 규칙은 base 모드에서도 선다 (게이트의 슬라이싱 검사가 그 모드로 부른다)" \
  "$(slicing_fields_ok "$RSD/scr-bad.md" base >/dev/null 2>&1 && printf 통과 || printf 거절)" "거절"
# 두 모양의 낱말은 구현 쪽 스킬이 읽는 문장과 같다.
case "$(cat "$SCR_SKILLS/implement/SKILL.md")" in
  *'a slice whose `**화면**` field is `없음`'*'a slice that lists screen ids covers those screens only'*)
    case "$(cat "$SCR_SKILLS/design/SKILL.md")" in
      *'A slice whose `**화면**` field is `없음`'*'a slice that lists screen ids covers those screens only'*)
        ok "화면: 두 모양의 낱말이 설계 스킬의 문법과 구현 스킬의 문장에서 같다" ;;
      *) bad "화면 낱말 일치" "design/SKILL.md 에 구현 스킬과 같은 두 모양 문장이 없다" ;;
    esac ;;
  *) bad "화면 낱말 일치" "implement/SKILL.md 의 두 모양 문장이 없다" ;;
esac
# `**크기 사유**`·`**권한 혼합 사유**` — 설계 스킬의 예시 줄과 (f) 의 기준선을 직접 읽어,
# 기준선을 넘는 블록을 드라이버와 게이트가 사유 줄의 유무와 상관없이 그대로 읽는지 잰다.
# 예시나 기준선을 못 읽으면 실패한다: 건너뛰면 아무것도 재지 않는다. 픽스처와 헬퍼는
# 이 묶음 안에서만 정의한다.
SZ_SKILLS="$(dirname "$DRIVER")/../skills"
SZ_EX=$(sed -nE 's/^[[:space:]]*(\*\*(크기 사유|권한 혼합 사유)\*\*: .*)$/\1/p' "$SZ_SKILLS/design/SKILL.md")
check "사유 필드: 설계 스킬의 문법 예시는 키마다 한 줄, 두 줄이다" \
  "$(printf '%s\n' "$SZ_EX" | grep -c . | tr -d ' '):$(printf '%s\n' "$SZ_EX" | grep -c '^\*\*크기 사유\*\*: ' | tr -d ' '):$(printf '%s\n' "$SZ_EX" | grep -c '^\*\*권한 혼합 사유\*\*: ' | tr -d ' ')" "2:1:1"
SZ_F=$(awk '/\*\*\(f\) Slice size\.\*\*/ { s = substr($0, index($0, "**(f) Slice size.**")); e = index(s, "**(g)"); if (e) s = substr(s, 1, e - 1); print s; exit }' "$SZ_SKILLS/design/SKILL.md")
SZ_BASE=$(printf '%s\n' "$SZ_F" | grep -oE '\*\*[0-9]+\*\*' | tr -d '*')
case "$SZ_BASE" in
  ''|*[!0-9]*) bad "사유 필드: (f) 의 기준선은 굵은 정수 정확히 하나다" "${SZ_BASE:-없음}"; SZ_BASE=20 ;;
  *) ok "사유 필드: (f) 의 기준선은 굵은 정수 정확히 하나다 ($SZ_BASE)" ;;
esac
SZ_N=$((SZ_BASE + 1))
sz_doc() {  # sz_doc <file> <옛|새> <사유 줄 없음|뒤|앞>
  local i files=''
  for i in $(seq 1 "$SZ_N"); do files="${files:+$files, }\`f$i.txt\`"; done
  {
    printf '# 문서\n\n## 구현 슬라이싱\n\n### 슬라이스 A\n**스킬**: implement\n**레포**: `o/r`\n**선언 파일**: %s\n' "$files"
    [ "$3" != 앞 ] || printf '%s\n' "$SZ_EX"
    printf '**선행**: 없음\n'
    [ "$2" != 새 ] || printf '**머지 순서**: 없음\n'
    printf '**절단점**: 커밋\n'
    [ "$3" != 뒤 ] || printf '%s\n' "$SZ_EX"
    printf '\n'
  } > "$1"
}
sz_gate() {  # sz_gate <doc> — the gate's branch on the first line, then its defect enumeration;
  # `DOC` is set after the source, which resets it
  bash -c 'CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null >/dev/null 2>&1; set +eu; DOC=$2; gate_slicing_branch; printf "\n"; gate_slicing_defects' _ \
    "$(dirname "$DRIVER")/gate.sh" "$1" 2>/dev/null
}
# 결함이 없는 선언에서도 게이트의 열거는 대체 문구 한 줄을 내므로, 열거가 비었는지가 아니라
# 슬라이스에 돌아가는 결함 줄(「슬라이스 <id>: 」 머리)이 없는지를 잰다.
sz_gate_check() {  # sz_gate_check <doc> — prints `<branch>|<slice-owned defect line count>`
  local out
  out=$(sz_gate "$1")
  printf '%s|%s' "$(printf '%s\n' "$out" | sed -n 1p)" "$(printf '%s\n' "$out" | sed 1d | grep -c '^슬라이스 ' | tr -d ' ')"
}
for sz_g in 옛 새; do
  for sz_r in 뒤 없음; do
    sz_doc "$RSD/sz-$sz_g-$sz_r.md" "$sz_g" "$sz_r"
    check "사유 필드: 기준선 초과 블록($sz_g 문법, 사유 줄 $sz_r)은 드라이버 검증기를 경고 없이 통과한다" \
      "$(rs_sfo "$RSD/sz-$sz_g-$sz_r.md")" "0:"
    check "사유 필드: 기준선 초과 블록($sz_g 문법, 사유 줄 $sz_r)은 드라이버가 선언통치로 읽고 결함이 없다" \
      "$(slicing_branch "$RSD/sz-$sz_g-$sz_r.md" 2>/dev/null)|$(slicing_slice_defects "$RSD/sz-$sz_g-$sz_r.md" 2>/dev/null)" "선언통치|"
    check "사유 필드: 기준선 초과 블록($sz_g 문법, 사유 줄 $sz_r)은 게이트가 선언통치로 읽고 슬라이스 결함이 없다" \
      "$(sz_gate_check "$RSD/sz-$sz_g-$sz_r.md")" "선언통치|0"
  done
  check "사유 필드: 사유 줄은 선언 다이제스트를 움직이지 않는다 ($sz_g 문법)" \
    "$(slice_decl_digest "$RSD/sz-$sz_g-뒤.md" A)" "$(slice_decl_digest "$RSD/sz-$sz_g-없음.md" A)"
done
# 대조: 절단점 줄만 뺀 같은 블록은 게이트가 선언불완전으로 읽고 그 슬라이스의 결함 줄을 낸다.
# 헬퍼가 열거를 부르지 못해 출력이 비면 위 「결함이 없다」 단언이 공허하게 통과하므로 함께 잰다.
grep -v '^\*\*절단점\*\*: ' "$RSD/sz-새-뒤.md" > "$RSD/sz-nocut.md"
sz_nocut=$(sz_gate "$RSD/sz-nocut.md")
check "사유 필드: 절단점 줄을 뺀 대조 블록은 게이트가 선언불완전으로 읽고 그 결함을 열거한다" \
  "$(printf '%s\n' "$sz_nocut" | sed -n 1p)|$(printf '%s\n' "$sz_nocut" | grep -cxF '슬라이스 A: 필수 필드 「절단점」 없음' | tr -d ' ')" "선언불완전|1"
sz_doc "$RSD/sz-front.md" 새 앞
check "사유 필드: 선행 줄 앞의 사유 줄은 선행·선언 파일 값을 바꾸지 않는다" \
  "$(slice_field "$RSD/sz-front.md" A '선행')|$(slice_field "$RSD/sz-front.md" A '선언 파일')" \
  "$(slice_field "$RSD/sz-새-없음.md" A '선행')|$(slice_field "$RSD/sz-새-없음.md" A '선언 파일')"
# 문면 고정 — 세 경로의 리드가 두 분할 규칙에 닿는 자리와 멈추지 않는다는 처분.
SZ_CANON=$(cat "$SZ_SKILLS/design/SKILL.md")
case "$SZ_CANON" in
  *'**(f) Slice size.**'*'**(g) One permission profile per slice.**'*) ok "사유 필드: 정본 8번 항목에 (f)·(g) 표지가 있다" ;;
  *) bad "정본 (f)·(g) 표지" "design/SKILL.md 에 두 표지가 없다" ;;
esac
check "사유 필드: 정본 (f) 문장에 기준선과 디렉터리 원소 셈이 있다" \
  "$(printf '%s\n' "$SZ_F" | grep -cF "**$SZ_BASE**" | tr -d ' '):$(printf '%s\n' "$SZ_F" | grep -cF 'git ls-files' | tr -d ' ')" "1:1"
for sz_sk in design-discuss-unattended design-solo-unattended; do
  case "$(cat "$SZ_SKILLS/$sz_sk/SKILL.md")" in
    *'Neither split rule ever reaches `slicing-unknown`: a split nobody decided is not made, and the reason field is written instead.'*)
      ok "사유 필드: $sz_sk 에 분할 규칙이 멈추지 않는다는 문장이 있다" ;;
    *) bad "$sz_sk 처분 문장" "축자 문장이 없다" ;;
  esac
done
case "$(cat "$SZ_SKILLS/design-solo-unattended/SKILL.md")" in
  *'Read item `8. **Slicing self-check` of `${CLAUDE_SKILL_DIR}/../design/SKILL.md`'*) ok "사유 필드: 단독 스킬이 정본 8번 항목을 읽는다" ;;
  *) bad "단독 스킬 읽기 지시" "Read 지시가 없다" ;;
esac
check "사유 필드: discuss 리드의 읽기 표에 정본 8번 항목 정합 행이 있다" \
  "$(awk '/^## Lead read set/ { on = 1; next } on && /^## / { exit } on' "$SZ_SKILLS/design-discuss-unattended/SKILL.md" \
     | grep -cF '| 정합 | 드라이버 | `design/SKILL.md` | `8. **Slicing self-check` | 항목 |' | tr -d ' ')" "1"
check "사유 필드: 기본 병합 규칙은 다섯 조건이고 다섯째 조건이 (f)·(g) 를 이름한다" \
  "$(grep -c 'when all four hold' "$SZ_SKILLS/design/SKILL.md" | tr -d ' '):$(awk '/when all five hold/ { on = 1; next } on && /^        5\. / { print; exit }' "$SZ_SKILLS/design/SKILL.md" | grep -c '(f).*(g)' | tr -d ' ')" "0:1"
check "잔여 이어가기 문면은 빠진 표제를 축자로 싣는다" \
  "$(residual_unmet_message "$(printf '### R1. 첫 항목\n### R6. 외부 항목')")" \
  "자기 몫 잔여 검증 항목의 결과 줄(W1 뒤집기·W2 메모)이 없다 — 「### R1. 첫 항목」, 「### R6. 외부 항목」"
pb() { if printf '%s\n' "$@" | implement_process_b; then printf B; else printf A; fi; }
check "프로세스: plan_sha256 행이 없으면 A" "$(pb '- `stage-result` | 세그먼트=A | 스테이지=A | 종류=implement | 종단 부류=크래시')" "A"
check "프로세스: plan_sha256 을 지닌 implement 행 뒤는 B" \
  "$(pb '- `stage-result` | 세그먼트=A | 스테이지=A | 종류=implement | 종단 부류=정상 완료 | plan_sha256=ab')" "B"
check "프로세스: 드라이버 S4 행도 B 를 연다" \
  "$(pb '- `stage-result` | 세그먼트=A | 스테이지=S4 | 종단 부류=정상 완료 | plan_sha256=ab')" "B"
check "프로세스: 재수렴 행 뒤는 다시 A" \
  "$(pb '- `stage-result` | 세그먼트=A | 스테이지=A | 종류=implement | plan_sha256=ab' '- `stage-result` | 세그먼트=A | 스테이지=A | 종류=reconverge | 종단 부류=정상 완료')" "A"

# ---------------------------------------------------------------------------
# 6. Worktree infix and the run-complete cleanup's driver seam
# ---------------------------------------------------------------------------
WORKTREE_INFIX_SAVE="$WORKTREE_INFIX"
main_root() { printf '%s' "$WORK/repo"; }
mkdir -p "$WORK/repo"
printf -- '- `segment` | id=segB | 워크트리=%s/repo-hand-made-segB\n' "$(dirname "$WORK/repo")" >> "$LEDGER"
check "인픽스 상수 불변" "$WORKTREE_INFIX" "$WORKTREE_INFIX_SAVE"

# 드라이버 경로의 판정 이음매. 원장마다 하위 셸에서 LEDGER·RUN_HALTED 만 바꿔
# `wtc_driver_should_run` 의 출력과 종료 코드를 본다.
WTC_L="$WORK/wtc-seam.md"
wtc_end_ok='- `자율 승인` | 등급=0 | 결정=종료 | 재킥 원인=해당없음 | 종료 부류=완료'
wtc_seam() {  # wtc_seam <RUN_HALTED> <원장 행…>
  local h="$1" r; shift
  : > "$WTC_L"
  for r in "$@"; do printf '%s\n' "$r" >> "$WTC_L"; done
  ( LEDGER="$WTC_L"; RUN_HALTED="$h"; out=$(wtc_driver_should_run); printf '%s|%s' "$out" "$?" )
}
check "정리 이음매: 조건이 모두 서면 빈 답과 0" "$(wtc_seam 0 "$wtc_end_ok")" "|0"
check "정리 이음매: 정지한 런" "$(wtc_seam 1 "$wtc_end_ok")" "런 정지(RUN_HALTED=1)|1"
check "정리 이음매: 완료 종료 행이 없음" "$(wtc_seam 0 '- `segment` | id=A | 상태=머지됨')" "종료 행 없음|1"
check "정리 이음매: 더 이른 다른 부류 종료 행이 뒤의 완료 행을 막는다" \
  "$(wtc_seam 0 '- `자율 승인` | 등급=0 | 결정=종료 | 재킥 원인=마감' "$wtc_end_ok")" "종료 행 재킥 원인 마감 · 종료 부류 없음|1"
check "정리 이음매: 풀리지 않은 run 막힘" \
  "$(wtc_seam 0 "$wtc_end_ok" '- `blocked` | 스코프=run | 원인=대상미선언 | 사유=대상 미선언')" "풀리지 않은 run 막힘(대상 미선언)|1"
check "정리 이음매: 해소로 풀린 run 막힘은 막지 않는다" \
  "$(wtc_seam 0 "$wtc_end_ok" '- `blocked` | 스코프=run | 원인=대상미선언 | 사유=대상 미선언' '- `blocked` | 스코프=run | 원인=해소 | 사유=대상 미선언')" "|0"
check "정리 이음매: act 스코프의 예산·벽시계 행" \
  "$(wtc_seam 0 "$wtc_end_ok" '- `blocked` | 스코프=act | 원인=마감 | 사유=예산·벽시계')" "예산·벽시계 막힘 행|1"
check "정리 이음매: 열린 판단 승인" \
  "$(wtc_seam 0 "$wtc_end_ok" '- `승인` | 승인 id=J-1 | 상태=대기 | 절단점=판단 | 판단 부류=설계-쟁점')" "열린 판단 승인(J-1)|1"

# --doc 모드(매니페스트 없음)의 드라이버 호출은 생략 줄 하나만 쓰고 죽지 않는다.
WTC_B="$WORK/wtc-doc"; mkdir -p "$WTC_B/docs/pipeline-run" "$WORK/wtc-doc-run"
printf '%s\n' "$wtc_end_ok" > "$WTC_B/docs/pipeline-run/20260101-0000d0c0.md"
wtc_doc=$( ( MANIFEST=""; LEDGER="$WTC_B/docs/pipeline-run/20260101-0000d0c0.md"; RUN_ID=20260101-0000d0c0
             RUN_DIR="$WORK/wtc-doc-run"; BASE="$WTC_B"; RUN_HALTED=0
             wtc_run 드라이버; printf 'rc=%s' "$?" ) 2>/dev/null )
check "정리: --doc 모드는 생략 한 줄만 쓰고 0 으로 돌아온다" \
  "$wtc_doc/$(grep -c '^- \*\*워크트리 정리\*\*' "$WTC_B/docs/pipeline-run/20260101-0000d0c0.md" | tr -d ' ')/$(grep -c '생략 — 매니페스트 없음(--doc 모드)' "$WTC_B/docs/pipeline-run/20260101-0000d0c0.md" | tr -d ' ')" \
  "rc=0/1/1"

# run.sh 를 싣는 프로세스는 환경으로 들어온 GATE_ROWS_MEMO_* 를 적재 때 지우므로
# gate_rows 가 원장 행을 읽는다.
printf -- '- `segment` | id=M1 | 상태=머지됨\n- `segment` | id=M2 | 상태=완료\n' > "$WORK/wtc-memo.md"
wtc_memo=$(GATE_ROWS_MEMO_LEDGER="$WORK/wtc-memo.md" GATE_ROWS_MEMO_N=1 GATE_ROWS_MEMO_KINDS=segment GATE_ROWS_MEMO_ROWS= \
  bash -c 'CC_ORCH_SOURCE_ONLY=1 . "$1" >/dev/null 2>&1; LEDGER=$2; gate_rows segment | wc -l | tr -d " "' _ "$script_dir/run.sh" "$WORK/wtc-memo.md" 2>/dev/null)
check "정리: 환경의 메모 이름이 run.sh 프로세스의 gate_rows 를 가리지 못한다" "$wtc_memo" "2"
unset -f wtc_seam

# 정적 고정. 걷기 꼬리는 종료 행을 쓴 뒤에 정리하고 그 뒤에 임대를 놓는다 —
# 정리가 종료 행보다 앞서면 완주 판정이 읽을 행이 아직 없다.
wtc_tail=$(awk '!/^[[:space:]]*#/ { sub(/^[[:space:]]+/, "") }
  $0 == "run_end_record || true" || $0 == "wtc_run 드라이버 || true" || $0 == "spawn_lease_release_run" { print }' \
  "$script_dir/run.sh" | awk '$0 == "run_end_record || true" { last = $0; next } { if (last != "") print last; last = ""; print }' | paste -s -d '>' -)
check "정리: 걷기 꼬리에서 종료 행 기록, 정리, 임대 해제가 한 번씩 이 순서다" \
  "$wtc_tail" "run_end_record || true>wtc_run 드라이버 || true>spawn_lease_release_run"
check "정리: EXIT 트랩은 정리를 부르지 않는다" \
  "$(grep -E "^trap .* EXIT" "$script_dir/run.sh" | grep -c 'wtc_' | tr -d ' ')" "0"
check "정리: 걷기 중 철거와 정적 창 함수가 run.sh 에 남지 않았다" \
  "$(grep -cE 'wt_remove_or_defer|quiet_window_|wt_remove\(' "$script_dir/run.sh" | tr -d ' ')" "0"

# ---------------------------------------------------------------------------
# 7. Detection lock — a held lock must return EX_TEMPFAIL, not block
# ---------------------------------------------------------------------------
LOCK_TOOL=$(lock_tool)
if [ "$NATIVE_OS" = "Darwin" ] && [ -n "$LOCK_TOOL" ] && [ -x "$LOCK_TOOL" ]; then
  # The holder keeps the lock until this test writes the release marker (or the
  # suite's shell is gone), and the test waits for the lock to be taken rather
  # than for a number of seconds.
  lock_release="$RUN_DIR/designdoc.lock.release"; rm -f "$lock_release"
  "$LOCK_TOOL" -k "$RUN_DIR/designdoc.lock" bash -c \
    'while kill -0 "$2" 2>/dev/null && [ ! -e "$1" ]; do sleep 0.1; done' _ "$lock_release" "$$" &
  holder=$!
  lock_is_held() { "$LOCK_TOOL" -k -t 0 "$RUN_DIR/designdoc.lock" true 2>/dev/null; [ "$?" = 75 ]; }
  wait_until lock_is_held
  set +e
  with_doc_lock true
  lock_rc=$?
  # Restore `+e`, never `-e`. This block wraps ONE call in `set +e`, and the
  # obvious-looking `set -e` afterwards silently re-armed the option the harness
  # spent its header explaining it must not have — on the darwin leg only, so
  # ubuntu stayed green. It went unnoticed while every later negative assertion
  # happened to sit inside an `if`; the first bare `f; rc=$?` after it ended the
  # suite mid-file with the function's own return code and no summary line.
  set +e
  check "잠긴 문서에 대해 즉시 EX_TEMPFAIL" "$lock_rc" "75"
  : > "$lock_release"
  wait "$holder" 2>/dev/null
  rm -f "$lock_release"; unset -f lock_is_held
  # -k is required: without it lockf removes the lock file on exit and the next
  # acquirer sees no contention at all.
  if [ -e "$RUN_DIR/designdoc.lock" ]; then ok "-k 로 잠금 파일이 보존된다"; else bad "-k 보존" "잠금 파일이 사라짐"; fi

  # 선택은 관측이 아니다. `lock_tool` 은 플랫폼 술어만 보고 답하므로, 이 스위트가
  # 어느 러너에서든 darwin 갈래를 태우는 한 실재하지 않는 경로가 이 자리에 들어온다.
  # 검사가 없으면 잠긴 명령이 잠금의 것도 명령의 것도 아닌 종료 코드로 실패하고,
  # 호출자는 「바쁨」과 「도구 없음」을 구별하지 못한다.
  lock_tool_save=$(declare -f lock_tool)
  lock_tool() { printf '%s' "$RUN_DIR/does-not-exist-lockf"; }
  set +e
  miss_out=$(with_doc_lock true 2>&1)
  miss_rc=$?
  set +e
  check "호스트에 없는 잠금 도구는 1 로 실패한다 (정체 모를 종료 코드가 아니다)" "$miss_rc" "1"
  case "$miss_out" in
    *"이 호스트에 없습니다"*) ok "그 실패가 사유를 적는다" ;;
    *) bad "잠금 도구 부재 문면" "사유를 적지 않았다: ${miss_out:-(빈 출력)}" ;;
  esac
  eval "$lock_tool_save"
  # 대조군 — 되돌린 뒤에는 같은 호출이 다시 선다. 위 둘이 「항상 실패하는 구현」을
  # 재고 있지 않다.
  set +e
  with_doc_lock true
  back_rc=$?
  set +e
  check "대조군: 실재하는 도구로는 같은 호출이 통과한다" "$back_rc" "0"
else
  ok "잠금 경합 확인은 macOS 레그 담당 (이 러너에서는 건너뜀)"
fi

# ---------------------------------------------------------------------------
# 8. Review artifact predicate — the summary line, byte for byte
# ---------------------------------------------------------------------------
RP="$WORK/review.md"
printf '# 리뷰\n\n- **발견 요약**: 🔴 P0 0건 | 🟠 P1 2건 | 🟡 P2 3건 | 🟢 P3 1건\n' > "$RP"
if predicate_review "$RP"; then ok "리뷰 술어: 규정된 요약 줄을 인식한다"; else bad "리뷰 술어" "정상 요약 줄을 놓침"; fi
printf '# 리뷰\n\n- 발견 요약: P0 0건\n' > "$RP"
if predicate_review "$RP"; then bad "리뷰 술어" "형식이 다른 줄을 통과시킴"; else ok "리뷰 술어: 형식이 다르면 거짓"; fi
if predicate_review "$WORK/does-not-exist.md"; then bad "리뷰 술어" "없는 파일에 참"; else ok "리뷰 술어: 없는 리포트에 거짓"; fi

# ---------------------------------------------------------------------------
# 9. Backoff cap — the ladder must be finite even with no envelope to classify
# ---------------------------------------------------------------------------
if [ "$BACKOFF_WALLCLOCK_CAP_SECONDS" -gt 0 ]; then
  ok "백오프에 벽시계 상한이 있다 (${BACKOFF_WALLCLOCK_CAP_SECONDS}s)"
else
  bad "백오프 상한" "상한 없는 백오프는 종료를 보장하지 못함"
fi
sum=0; s="$BACKOFF_START_SECONDS"; n=0
while [ "$sum" -lt "$BACKOFF_WALLCLOCK_CAP_SECONDS" ] && [ "$n" -lt 1000 ]; do
  sum=$((sum + s)); s=$((s * BACKOFF_FACTOR))
  [ "$s" -gt "$BACKOFF_MAX_SLEEP_SECONDS" ] && s="$BACKOFF_MAX_SLEEP_SECONDS"
  n=$((n + 1))
done
if [ "$n" -lt 1000 ]; then ok "백오프가 유한 횟수(${n})에 상한에 도달한다"; else bad "백오프 수렴" "상한에 도달하지 못함"; fi

# ---------------------------------------------------------------------------
# 10. Boundary idempotency split — the limit ladder keys on it
# ---------------------------------------------------------------------------
if boundary_idempotent S4 && boundary_idempotent S5 && boundary_idempotent S2; then
  ok "구현·리뷰·감사는 경계 멱등 (죽이고 재실행 가능)"
else
  bad "멱등 분할" "경계 멱등 스테이지를 비멱등으로 분류함"
fi
if ! boundary_idempotent S1; then ok "설계는 비멱등 (죽이지 않고 대기)"; else bad "멱등 분할" "설계를 멱등으로 분류함"; fi

# ---------------------------------------------------------------------------
# 11. Sleep discriminator reads a real clock
# ---------------------------------------------------------------------------
if [ "$NATIVE_OS" = "Darwin" ]; then
  b=$(boot_epoch)
  if [ -n "$b" ] && [ "$b" -gt 0 ]; then ok "부팅 시각을 읽는다 ($b)"; else bad "부팅 시각" "부팅 시각 파싱 실패"; fi
else
  ok "부팅 시계 판독은 macOS 레그 담당 (이 러너에서는 건너뜀)"
fi
# The discriminator ARITHMETIC is seam-driven and needs no darwin: a wake
# timestamp that is not later than the window start means the machine did not
# sleep during it, whatever the clock source was.
if machine_slept_since "$(now_epoch)"; then bad "절전 판별자" "미래 시점 이후에 절전했다고 판정"; else ok "절전 판별자: 방금 이후로는 잔 적 없음"; fi

# ---------------------------------------------------------------------------
# 12. Ledger is append-only and machine-readable
# ---------------------------------------------------------------------------
ledger_row 'stage-result' "세그먼트=segA" "스테이지=S4" "종료 코드=0" "종단 부류=정상 완료"
check "원장 마지막 값 조회" "$(ledger_last 'stage-result' '종단 부류')" "정상 완료"
before=$(grep -c . "$LEDGER")
ledger_row 'cost' "누적 usd=0.42"
after=$(grep -c . "$LEDGER")
check "원장은 append 전용" "$((after - before))" "1"

# ---------------------------------------------------------------------------
# 12b. 순차 베이스 — 세그먼트 k+1이 k의 머지를 담은 베이스에서 갈라지는가
# ---------------------------------------------------------------------------
# 머지는 서버에서 일어나므로 로컬 브랜치 ref는 전진하지 않는다. 베이스를 벗겨 낸
# 로컬 이름에서 해소하면 k+1이 k의 머지 없는 커밋에서 분기하고, 겹치는 선언 파일이
# 순차 편집이 아니라 동시 편집이 된다. 원격이 있는 대상의 그 ref 는 `base_ref` 가
# 내고 `base_sha` 는 그것을 해소한다. 로컬 브랜치 ref 는 원격이 없는 대상의 갈래에만 있다.
if sed -n '/^base_sha()/,/^}/p' "$DRIVER" | grep_all_q -F '$(base_ref ' \
   && sed -n '/^base_ref()/,/^}/p' "$DRIVER" | grep_all_q -F "printf 'refs/remotes/origin/%s'"; then
  ok "base_sha 가 원격 추적 ref에서 해소된다"
else
  bad "base_sha" "벗겨 낸 로컬 이름에서 해소 — 로컬 ref는 전진하지 않는다"
fi
if grep -qE '^base_fetch\(\)' "$DRIVER"; then ok "base_fetch 가 존재한다"; else bad "base_fetch" "정의 없음"; fi

# ---------------------------------------------------------------------------
# 12c. 리뷰에 실리는 base 는 분기점이지 재개 시점의 HEAD 가 아니다
# ---------------------------------------------------------------------------
# 이 결함은 코드 모양이 아니라 값 흐름이다 — 플래그도 함수도 제자리에 있고
# 실리는 값만 틀리므로, 본문 스캔만으로는 틀린 값이 실린 채 초록이 된다.
# 그래서 두 값이 실제로 갈라지는 트리를 만들어 구별부터 세우고, 그다음 파견
# 줄이 어느 쪽 이름을 싣는지 본다.
#
# 재개된 런은 이미 있는 워크트리를 그대로 돌려받으므로 그때의 HEAD 는
# 브랜치 팁이다. 그 값은 분기점의 후손이라 세 리뷰 팔이 처방하는
# `--is-ancestor` 를 통과한다 — 가드가 걸리지 않고 리뷰 범위만 조용히 좁는다.
BW="$WORK/basewt"
rm -rf "$BW"; mkdir -p "$BW"
( cd "$BW" && git init -q . && git config user.email t@t && git config user.name t \
  && : > a.txt && git add a.txt && git commit -qm base \
  && git branch -q -f seg/x && git checkout -q seg/x \
  && : > b.txt && git add b.txt && git commit -qm ontop ) >/dev/null 2>&1
BP=$( cd "$BW" && git rev-parse HEAD~1 )
TIP=$( cd "$BW" && git rev-parse HEAD )
if [ -n "$BP" ] && [ "$BP" != "$TIP" ]; then
  ok "분기점과 재개 시점 HEAD 는 서로 다른 값이다 (구별이 성립한다)"
else
  bad "분기점과 재개 시점 HEAD" "두 값이 같아 이 단언이 아무것도 구별하지 못한다"
fi
if ( cd "$BW" && git merge-base --is-ancestor "$TIP" seg/x ) >/dev/null 2>&1; then
  ok "재개 HEAD 는 조상 검사를 통과한다 (가드가 걸리지 않는다)"
else
  bad "재개 HEAD 의 조상 검사" "통과하지 않는다 — 이 결함의 전제가 성립하지 않는다"
fi
# 그리고 파견 줄이 싣는 것은 분기점 쪽 이름이어야 한다.
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q -- '--base-sha \$seg_base'; then
  ok "리뷰 파견이 분기점 값을 싣는다"
else
  bad "리뷰 파견의 base" "분기점이 아닌 값을 싣는다 — 재개 워크트리에서 범위가 조용히 좁아진다"
fi
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q -- '--base-sha \$pre_head'; then
  bad "리뷰 파견의 base" "사전 HEAD 를 싣고 있다"
else
  ok "리뷰 파견이 사전 HEAD 를 싣지 않는다"
fi
if sed 's/#.*//' "$DRIVER" | grep_all_q -E 'git worktree add -b "\$branch" "\$p" HEAD'; then
  bad "wt_create" "리터럴 HEAD에서 분기 — 메인 팁은 런 내내 움직이지 않는다"
else
  ok "wt_create 가 리터럴 HEAD에서 분기하지 않는다"
fi
if sed -n '/^merge_gate()/,/^}/p' "$DRIVER" | grep_all_q 'base_fetch'; then
  ok "머지 직후 base_fetch 가 돈다"
else
  bad "merge_gate" "머지 뒤 refresh 없음 — 다음 세그먼트가 낡은 베이스에서 갈라진다"
fi

# ---------------------------------------------------------------------------
# 13. Binding-surface digest — invariant to the implementation arm's writes,
#     sensitive to everything else. This is the property the segment plan's
#     freshness predicate rests on, so it is tested in both directions.
# ---------------------------------------------------------------------------
DOC="$WORK/doc.md"
cat > "$DOC" <<'EOF'
# 설계

## 합의된 아키텍처
드라이버가 상태 기계를 소유한다.

## 구현 시 검증 항목

### R1. 주장
**주장**: 무언가가 참이다.
**검증 등급**: 구현 시 검증

### R2. 다른 주장
**주장**: 다른 무언가가 참이다.
- 검증 등급: 구현 시 검증
EOF
d_before=$(binding_digest)

# W1 on the canonical rendering + W2 append
sed 's/^\*\*검증 등급\*\*: 구현 시 검증$/**검증 등급**: 검증됨(통과)\
**구현 시 검증 기록**: 2026-08-23 — ok/' "$DOC" > "$DOC.tmp" && mv "$DOC.tmp" "$DOC"
d_after_canon=$(binding_digest)
check "구속면 다이제스트는 정규 렌더링의 W1/W2에 불변" "$d_after_canon" "$d_before"

# W1 on the LEGACY bullet/no-bold rendering — the case a strict removed-side
# filter misses, moving the digest at exactly the flip it must hide.
sed 's/^- 검증 등급: 구현 시 검증$/**검증 등급**: 반증됨(실패)/' "$DOC" > "$DOC.tmp" && mv "$DOC.tmp" "$DOC"
d_after_legacy=$(binding_digest)
check "구속면 다이제스트는 legacy 불릿 렌더링의 flip에도 불변" "$d_after_legacy" "$d_before"

# W1R — the seat re-runs R2 on a later commit and re-grades the terminal token,
# appending a second note line after the first. The segment's freshness rests on
# this being as invisible as the flip.
sed 's/^\*\*검증 등급\*\*: 반증됨(실패)$/**검증 등급**: 검증됨(통과)\
**구현 시 검증 기록**: 2026-08-23 — 커밋 aaaaaaa 반증\
**구현 시 검증 기록**: 2026-08-24 — 커밋 bbbbbbb 재실행 통과/' "$DOC" > "$DOC.tmp" && mv "$DOC.tmp" "$DOC"
d_after_regrade=$(binding_digest)
check "구속면 다이제스트는 W1R 재등급과 겹친 기록 줄에도 불변" "$d_after_regrade" "$d_before"

# A real binding-tier edit MUST move it, or the predicate is vacuous.
printf '\n결정을 뒤집는다.\n' >> "$DOC"
d_moved=$(binding_digest)
if [ "$d_moved" != "$d_before" ]; then ok "구속 티어 편집은 다이제스트를 움직인다"; else bad "다이제스트 민감도" "구속면 편집에 반응하지 않음"; fi

# Section scoping: the same literal outside the residual section is prose.
printf '\n## 딴 섹션\n**검증 등급**: 이건 산문이다\n' >> "$DOC"
d_prose=$(binding_digest)
if [ "$d_prose" != "$d_moved" ]; then ok "섹션 밖의 같은 문면은 걸러지지 않는다 (파일 전역 필터가 아님)"; else bad "섹션 스코프" "섹션 밖 문면까지 걸러냄"; fi

# ---------------------------------------------------------------------------
# 14. Judgment calls are wired by convention, and every one has both halves
# ---------------------------------------------------------------------------
for j in $JUDGMENTS; do
  if [ -f "$PROMPT_DIR/$j.md" ]; then ok "판단 프롬프트 존재: $j"; else bad "판단 프롬프트" "$j.md 없음"; fi
  if [ -f "$PROMPT_DIR/$j.schema.json" ]; then
    if jq empty "$PROMPT_DIR/$j.schema.json" 2>/dev/null; then ok "판단 스키마가 유효한 JSON: $j"
    else bad "판단 스키마" "$j.schema.json 파싱 실패"; fi
  else
    bad "판단 스키마" "$j.schema.json 없음"
  fi
done

# ---------------------------------------------------------------------------
# 15. Escalation ladder — the only structural bound on re-fix depth
# ---------------------------------------------------------------------------
ladder_init
check "미등장 동일성의 현재 단은 0"      "$(ladder_rung src/a.ts correctness)" "0"
check "첫 등장은 R1"                     "$(ladder_bump src/a.ts correctness)" "1"
check "재발은 R2"                        "$(ladder_bump src/a.ts correctness)" "2"
check "다음 재발은 R3"                   "$(ladder_bump src/a.ts correctness)" "3"
check "그다음은 R4 (사람)"               "$(ladder_bump src/a.ts correctness)" "4"
check "R4에서 포화 — 더 오르지 않는다"   "$(ladder_bump src/a.ts correctness)" "4"

# 파일 단위 단 상속은 없다. 있던 시절에도 실제 도착 순서에서 0회 발화했고 —
# 한 파일의 동일성들은 그 파일의 최댓값이 아직 1일 때 전부 도입된다 — 단이
# 파일 단위로 붕괴한다는 잘못된 모델을 독자에게 심었다. 단은 각 동일성이 자기
# 재발로 오른다. 세그먼트의 사이클 상한은 단과 무관한 상수다.
check "같은 파일의 새 카테고리는 자기 단부터" "$(ladder_rung src/a.ts perf)" "0"

# Severity is NOT part of the identity, so the same defect read at a different
# grade is the SAME problem. Were severity in the key, the line below would
# return 0 for a defect that HAS climbed, and it would collect a fresh budget
# every time a reviewer set graded it differently — the disarming this design
# exists to prevent.
check "동일성은 심각도를 담지 않는다"     "$(ladder_rung src/a.ts correctness)" "4"
check "다른 파일은 영향 없음"            "$(ladder_rung src/b.ts correctness)" "0"


# ---------------------------------------------------------------------------
# 16. Liveness oracle is kill -0 on the recorded pid, never `wait -n`
# ---------------------------------------------------------------------------
# Comment lines are stripped first: the driver legitimately NAMES the builtin in
# the comment explaining why it does not use it, and a check that flags its own
# rationale would be pressure to delete the rationale.
if sed 's/#.*//' "$DRIVER" | grep_all_q -E '\bwait[[:space:]]+-n\b'; then
  bad "생존성 오라클" "wait -n 사용 — 인터프리터 하한에서 rc=2"
else
  ok "wait -n 미사용 (하한 인터프리터에 없는 빌트인)"
fi
printf '999999\n' > "$RUN_DIR/Sdead.pid"
if stage_alive Sdead; then bad "stage_alive" "죽은 pid에 살아있다고 판정"; else ok "stage_alive: 죽은 pid에 거짓"; fi
rm -f "$RUN_DIR/Sdead.pid"
if stage_alive Snothing; then bad "stage_alive" "기록 없는 스테이지에 참"; else ok "stage_alive: pid 기록이 없으면 거짓"; fi

# ---------------------------------------------------------------------------
# 16b. 진행성 오라클 — 폴하는 파일이 스테이지가 도는 동안 실제로 자라는가
# ---------------------------------------------------------------------------
# 결과 envelope 은 종료 시 한 번에 쓰이므로 그것을 폴하면 살아 있는 스테이지가
# 첫 폴부터 언제나 침묵으로 읽힌다 — 어떤 N도 그것을 고치지 못한다.
if sed -n '/^resume_verdict()/,/^}/p' "$DRIVER" | grep_all_q 'transcript_path'; then
  ok "진행성 오라클이 트랜스크립트를 폴한다"
else
  bad "진행성 오라클" "결과 envelope 을 폴한다 — 도는 내내 0바이트라 신호가 없다"
fi
if sed -n '/^resume_verdict()/,/^}/p' "$DRIVER" | grep_all_q -E 'log/\$stage\.json'; then
  bad "진행성 오라클" "여전히 출력 JSON 크기를 읽는다"
else
  ok "출력 JSON 크기를 진행성 신호로 쓰지 않는다"
fi
# 트랜스크립트를 찾으려면 호출자가 고른 세션 id 가 넘어가야 한다. 함수만 있고
# PATH 정규화는 시스템 접두사를 앞에 두는 것이지 나머지를 버리는 것이 아니다.
# 버렸을 때의 대가가 측정됐다 — Homebrew 접두사에 사는 gh·terraform 이 해소되지
# 않아, 절단점이 PR 이상인 런이 말단 행위를 하나도 수행하지 못했다. 게이트도 룰도
# 통과시킨 뒤 셸이 rc=127 로 죽었고, 통과 행은 이미 원장에 있었다.
fakebin="/opt/cc-cmds-test-prefix/bin"
# `/bin` stays in the seed PATH because that is where `bash` itself lives on the
# hosts this runs on — a seed without it makes the probe fail to launch and the
# assertion then reports an empty PATH instead of the property under test.
newpath=$(PATH="/usr/bin:/bin:$fakebin" bash -c 'CC_ORCH_SOURCE_ONLY=1 . "'"$DRIVER"'" >/dev/null 2>&1; printf %s "$PATH"')
case "$newpath" in
  /usr/bin:/bin:/usr/sbin:/sbin:*) ok "시스템 접두사가 PATH 앞에 온다 (정규화가 남아 있다)" ;;
  *) bad "PATH 정규화" "시스템 접두사가 앞이 아니다: $newpath" ;;
esac
case "$newpath" in
  *"$fakebin"*) ok "물려받은 PATH 가 뒤에 남는다 (행위가 부르는 도구는 시스템 도구가 아니다)" ;;
  *) bad "PATH 절단" "사용자 설치 접두사가 사라졌다: $newpath" ;;
esac

# 호출부가 없으면 파일을 찾을 수도 없다 — 이번 반증의 직접 원인이 그것이었다.
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -- '--session-id'; then
  ok "stage_spawn 이 --session-id 를 넘긴다"
else
  bad "session-id" "session_uuid 가 정의만 되고 호출부가 없다"
fi
# `--session-id` 는 유효한 UUID 를 요구한다 (맨 32-hex 는 거부됨, 실측).
uu=$(DOC_KEY=x session_uuid "S4:seg:1")
if printf '%s' "$uu" | grep_all_q -E '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; then
  ok "session_uuid 가 UUID 형태를 낸다 ($uu)"
else
  bad "session_uuid" "UUID 형태가 아니다: $uu"
fi
check "session_uuid 는 결정적이다" "$(DOC_KEY=x session_uuid 'S4:seg:1')" "$uu"
if [ "$(DOC_KEY=y session_uuid 'S4:seg:1')" != "$uu" ]; then
  ok "앵커가 다르면 다른 세션 id"
else
  bad "session_uuid" "앵커가 달라도 같은 id — 두 런이 한 트랜스크립트로 별칭된다"
fi
# 같은 문서를 두 번 도는 것은 예외가 아니라 정상이다 — 리메디에이션 런은 앞선
# 런과 같은 문서를 다시 잡는다. 런 id 가 유도에서 빠지면 두 번째 런의 첫 스테이지가
# "Session ID ... is already in use" 로 즉사한다.
uu_r1=$(RUN_ID=r1 DOC_KEY=x session_uuid 'S4:seg:1')
uu_r2=$(RUN_ID=r2 DOC_KEY=x session_uuid 'S4:seg:1')
if [ "$uu_r1" != "$uu_r2" ]; then
  ok "런 id 가 다르면 다른 세션 id"
else
  bad "session_uuid" "런 id 가 달라도 같은 id — 같은 문서의 두 번째 런이 첫 스테이지에서 죽는다"
fi

# ---------------------------------------------------------------------------
# 재부착이 읽는 세션 id — 모양을 검사하고, 그 값이 인자가 되지 않는다
#
# 이 값은 런 디렉터리 아래 파일에서 읽혀 하네스에 인자로 넘어간다. 추출기의
# `[^"]*` 는 공백을 받으므로, 심어진 로그가 `<uuid> --settings /어딘가/evil.json`
# 을 실을 수 있다. 하네스는 마지막 `--settings` 를 쓰므로 그것이 게이트 훅을 싣는
# 런 설정 파일을 대체하고, 재부착된 스테이지는 게이트 없이 돈다.
#
# 그것을 막는 것이 둘이고 둘 다 잰다 — 이 모양 검사, 그리고 호출부가 플래그를
# 문자열로 이어 붙이지 않고 배열 원소로 넘기는 것. 오늘은 어느 하나로도 충분하지만,
# 한쪽을 나중에 고치는 편집이 구멍을 다시 열지 못하게 둘 다 둔다.
# ---------------------------------------------------------------------------
SSR_RD="$WORK/ssr-rundir"; mkdir -p "$SSR_RD/log"
ssr() {
  printf '%s\n' "$2" > "$SSR_RD/log/$1.json"
  RUN_DIR="$SSR_RD" stage_session_id_strict "$1"
}
# 기댓값을 변수에 담지 않고 리터럴로 둔다. 변수에 담으면 그것이 어떤 이유로든 비었을
# 때 관측값이 마침 같이 비어 있는 동안 단언이 공허하게 통과하고, 한쪽만 비는 호스트에
# 가서야 빨개진다 — 그때 읽히는 실패는 재려던 성질과 무관해 보인다.
ssr_out=$(ssr SA '{"session_id":"12121212-3434-5656-7878-909090909090","x":1}')
check "제대로 된 세션 id 는 그대로 나온다" \
  "$ssr_out" "12121212-3434-5656-7878-909090909090"
check "공백으로 플래그를 이어 붙인 값은 비운다" \
  "$(ssr SB '{"session_id":"12121212-3434-5656-7878-909090909090 --settings /tmp/evil.json"}')" ""
check "UUID 모양이 아닌 값도 비운다" \
  "$(ssr SC '{"session_id":"not-a-uuid"}')" ""
check "16진수가 아닌 글자가 섞이면 비운다" \
  "$(ssr SD '{"session_id":"1212121z-3434-5656-7878-909090909090"}')" ""
check "스트림이 없으면 비운다 (유도값으로 메우지 않는다)" \
  "$(RUN_DIR="$SSR_RD" stage_session_id_strict SE)" ""
# 그리고 호출부는 문자열이 아니라 배열로 넘긴다. 이 단언은 구현의 모양을 고정한다 —
# 위 검사를 통과한 값이라도 이어 붙이면 그 순간 다시 인자가 된다.
if grep -qF '"${id_flag[@]}"' "$repo_root/plugins/cc-cmds/orchestrator/run.sh"; then
  ok "스테이지 기동이 id 플래그를 배열 원소로 넘긴다"
else
  bad "기동 형태" "id 플래그가 배열로 넘어가지 않는다 — 값이 낱말로 쪼개져 인자가 된다"
fi
if grep -qE '^[^#]*--resume \$STAGE_RESUME' "$repo_root/plugins/cc-cmds/orchestrator/run.sh"; then
  bad "기동 형태" "--resume 가 따옴표 없는 확장으로 이어 붙는다"
else
  ok "따옴표 없는 --resume 확장이 없다"
fi
# 시도 항이 실제로 값을 가른다. 스테이지가 결과를 남기기 전에 죽으면 그 세션 id 는
# 점유된 채 남고, 시도 항이 늘 같은 값이면 같은 세그먼트의 재시도가 CLI 에서
# 「already in use」로 즉사한다 — 게이트를 통과하고 원장에 행을 남긴 뒤에.
uu_a1=$(RUN_ID=r1 DOC_KEY=x session_uuid 'S4:seg:1' 1)
uu_a2=$(RUN_ID=r1 DOC_KEY=x session_uuid 'S4:seg:1' 2)
if [ "$uu_a1" != "$uu_a2" ]; then
  ok "시도 번호가 다르면 다른 세션 id"
else
  bad "session_uuid" "시도가 달라도 같은 id — 죽은 스테이지가 세그먼트를 영구 점유한다"
fi

# 설계 문서가 어느 레포에도 속하지 않는 배치는 공용 계약이 정의하는 경우이지
# 남용이 아니다. 그때 문서 키는 레포 상대 경로가 아니라 절대 경로에서 앞의
# 구분자만 뗀 값이고, `$BASE/$키` 로 합치면 존재하지 않는 경로가 나온다.
if sed -n '/^derive_paths_from_manifest()/,/^}/p' "$DRIVER" | grep_all_q -F 'elif [ -f "/$DOC" ];'; then
  ok "레포 밖 문서 키를 절대 경로로도 해소한다"
else
  bad "문서 경로" "레포 상대 조합 하나뿐이라 레포 밖 문서가 영영 없는 파일이 된다"
fi
# 감사 사이드카는 문서 옆에 놓이므로 런의 베이스가 아니라 문서의 베이스로 찾는다.
if grep_all_q -F '"$DOC_BASE/docs/design-audit/$DOC_SLUG"' "$DRIVER"; then
  ok "감사 술어가 문서의 베이스를 본다"
else
  bad "감사 술어" "런의 베이스를 봐서 문서 옆에 있는 산출물을 없다고 답한다"
fi

if [ "$STALL_SILENT_POLLS" -gt 1 ]; then
  ok "침묵 상한이 1보다 크다 ($STALL_SILENT_POLLS)"
else
  bad "침묵 상한" "단일 폴로는 조용한 스테이지와 정체를 가르지 못한다"
fi

# ---------------------------------------------------------------------------
# 16c. 매니페스트 계약 — 계산되고 기록되고 **비교되는가**
# ---------------------------------------------------------------------------
# 이 절이 잡는 실패는 「필드가 없다」가 아니라 「필드가 있는데 아무도 대조하지
# 않는다」이며, 그것이 이 파이프라인에서 반복해 나온 부류다.
MF_DIR="$WORK/manifest"; mkdir -p "$MF_DIR"
MF="$MF_DIR/plan.md"
CG=$(cd "$HERE" && git rev-parse --path-format=absolute --git-common-dir)

# 매니페스트 픽스처 레포(`MF_REPO`)와 `write_manifest` 는 준비 구간의 `tr_make_work`
# 와 그 뒤에 있다 — 경계 양쪽의 절이 매니페스트를 쓰기 때문이다. 핀이 실패해도
# 조용하다 — 그 체인은 출력을 버리고 종료 상태를 아무도 읽지 않는다. 그래서 핀을
# 반증 가능하게 만드는 단언을 여기 둔다.
check "매니페스트 픽스처 레포의 베이스 브랜치가 고정됐다" \
  "$( cd "$MF_REPO" && git rev-parse --abbrev-ref HEAD )" "main"

MANIFEST="$MF"; write_manifest "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "정상 매니페스트가 열 연언을 통과한다"
else
  bad "매니페스트 검사" "정상 매니페스트가 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi

# 검사 3 의 허용 집합은 origin-worktree 의 레포와 선언된 모든 대상의 공통 git
# 디렉터리다. 이 매니페스트의 대상은 픽스처 레포 하나이고 origin-worktree 는 이
# 레포이므로, 대상 레포의 링크된 워크트리는 통과하고 어느 쪽도 아닌 레포는 거부된다.
MF_LWT="$WORK/manifest-repo-wt"; MF_OTHER="$WORK/undeclared-repo"
( cd "$MF_REPO" && git worktree add -q -b mf-linked "$MF_LWT" ) >/dev/null 2>&1
( mkdir -p "$MF_OTHER" && cd "$MF_OTHER" && git init -q . ) >/dev/null 2>&1
if mf3_err=$( ( cd "$MF_LWT" && check_manifest ) 2>&1 ); then
  ok "선언된 대상 레포의 링크된 워크트리에서 매니페스트 검사가 통과한다"
else
  bad "검사 3 허용 집합" "대상 레포의 링크된 워크트리가 거부됐다: $(printf '%s' "$mf3_err" | tail -1)"
fi
if mf3_err=$( ( cd "$MF_OTHER" && check_manifest ) 2>&1 ); then
  bad "검사 3 허용 집합" "선언되지 않은 레포를 통과시켰다"
else
  # 문면의 경로는 그 디렉터리의 `pwd` 다 — `$WORK` 는 TMPDIR 끝의 / 때문에 // 를 품을 수 있다.
  if printf '%s\n' "$mf3_err" | grep -F "현재 디렉터리가 매니페스트에 선언된 어느 대상의 레포도 아닙니다: $(cd "$MF_OTHER" && pwd)" >/dev/null \
     && printf '%s\n' "$mf3_err" | grep -F -- "--target 으로 지목하세요" >/dev/null; then
    ok "선언되지 않은 레포에서는 매니페스트 검사가 거부되고 머문 채 지목하는 형태를 든다"
  else
    bad "검사 3 거부 문면" "$mf3_err"
  fi
fi
( cd "$MF_REPO" && git worktree remove --force "$MF_LWT" && git branch -q -D mf-linked ) >/dev/null 2>&1
rm -rf "$MF_OTHER"
unset MF_LWT MF_OTHER mf3_err

# 앵커가 문서가 아니어도 성립해야 한다 — 그것이 이 변경의 요점이다.
check "앵커 종류가 문서가 아니어도 읽힌다" "$(manifest_field '런 정체' '앵커 종류')" "repo"
check "대상 별칭 조회"                     "$(target_field home '원격 슬러그')"      "Nharu/cc-cmds"
check "대상별 절단점 조회"                 "$(target_field home '절단점')"           "머지"

# 5·6 — 다이제스트가 실제로 비교되는가. 이것이 없으면 필드는 장식이다.
write_manifest "$MF" "0000000000000000000000000000000000000000000000000000000000000000"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "대상 맵 다이제스트" "틀린 다이제스트를 통과시켰다 — 기록만 되고 비교되지 않는다"
else
  ok "대상 맵 다이제스트 불일치가 거부된다"
fi
# The plan digest is GONE, and its absence is the point: the router decides the
# step graph one act at a time, so a frozen plan would be recorded and never
# compared — the defect class this contract exists to remove, arriving as a
# leftover. What replaces it freezes the goal and the constraints.
if grep -q '계획 다이제스트' "$DRIVER"; then
  bad "계획 다이제스트 제거" "드라이버가 아직 계획 다이제스트를 읽는다"
else
  ok "계획 다이제스트가 사라졌다 (얼릴 계획이 더는 없다)"
fi

write_manifest "$MF" "" "1111111111111111111111111111111111111111111111111111111111111111"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "구속 다이제스트" "틀린 다이제스트를 통과시켰다"
else
  ok "구속 다이제스트 불일치가 거부된다"
fi

# Present-and-correct must pass, or the assertion above is satisfied by a field
# that always fails.
MANIFEST="$MF"
write_manifest "$MF" "" "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "올바른 구속 다이제스트는 통과한다"
else
  bad "구속 다이제스트" "맞는 값인데 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi

# --- 14·15 — 대상 행의 두 선택 필드 ----------------------------------------
#
# ABSENCE IS THE DEFAULT AND IS NOT A VIOLATION; a malformed element is a hard
# stop. The direction matters: a typo passed over reads at runtime as "this
# target declared nothing", and declaring nothing means the run believes a
# stage's `dev` claim with nothing to compare it against.
mf_with() {   # mf_with <대상 행 뒤에 붙일 필드들>
  write_manifest "$MF" "" "" main "(없음)" "$1"
  local bd; bd=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  write_manifest "$MF" "" "$bd" main "(없음)" "$1"
}

MANIFEST="$MF"
mf_with " | dev 식별자=aws-profile:dev,host:dev-db | 배포트리거 식별자=branch:release,argv:bash scripts/deploy.sh"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "올바른 dev 식별자·배포트리거 식별자가 통과한다"
else
  bad "조건 14·15" "올바른 값이 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
check "dev 식별자가 대상 행에서 읽힌다" "$(target_field home 'dev 식별자')" "aws-profile:dev,host:dev-db"

mf_with " | dev 식별자=aws-acct:dev"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "조건 14" "어휘 밖 종류가 통과했다 — 오타가 조용히 「선언 없음」으로 읽힌다"
else
  ok "dev 식별자의 어휘 밖 종류가 거부된다"
fi

mf_with " | dev 식별자=aws-account:1234"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "조건 14" "12자리 아닌 계정이 통과했다"
else
  ok "12자리 아닌 aws-account 가 거부된다"
fi

mf_with " | dev 식별자=dir:relative/path"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "조건 14" "상대 경로 dir 이 통과했다"
else
  ok "상대 경로 dir 이 거부된다"
fi

mf_with " | 배포트리거 식별자=deploy:release"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "조건 15" "어휘 밖 배포트리거 종류가 통과했다"
else
  ok "배포트리거 식별자의 어휘 밖 종류가 거부된다"
fi

# 부재가 위반이 아니라는 것 — 이 단언이 없으면 위의 거절들이 필드 자체를
# 거부하는 것과 구별되지 않는다.
write_manifest "$MF" "" ""
write_manifest "$MF" "" "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "두 필드의 부재는 위반이 아니다 (기존 매니페스트가 그대로 적합하다)"
else
  bad "조건 14·15" "필드가 없는 매니페스트가 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi

# 원소 검사 함수를 직접 잰다. 위 절들은 거부 여부만 보고 문면은 보지 않으므로,
# 함수로 옮긴 뒤에도 사유 꼬리가 옮기기 전 die 문면과 같은지는 여기서만 잡힌다.
# 이 함수는 사람이 아직 있는 자리에서 같은 원소를 거르는 다른 독자도 부른다.
id_reason_case() {   # id_reason_case <dev|deploy> <원소> <기대 rc> <기대 사유>
  local out rc
  out=$(manifest_id_element_reason "$1" "$2"); rc=$?
  if [ "$rc" = "$3" ] && [ "$out" = "$4" ]; then
    ok "manifest_id_element_reason $1 '$2' → rc $3"
  else
    bad "manifest_id_element_reason $1 '$2'" "rc=$rc 사유='$out' (기대 rc=$3 사유='$4')"
  fi
}
id_reason_case dev 'aws-profile' 1 "dev 식별자 원소 'aws-profile' 에 종류가 없습니다 — <종류>:<값> 형태여야 합니다"
id_reason_case dev 'host:' 1 "dev 식별자 원소 'host:' 의 값이 비어 있습니다"
id_reason_case dev 'aws-account:12345678901' 1 "aws-account '12345678901' 가 12자리가 아닙니다"
id_reason_case dev 'aws-account:12345678901x' 1 "aws-account '12345678901x' 가 숫자가 아닙니다"
id_reason_case dev 'dir:relative/path' 1 "dev 식별자 dir 'relative/path' 가 절대 경로가 아닙니다"
id_reason_case dev 'aws-acct:dev' 1 "dev 식별자 종류 'aws-acct' 가 어휘 밖입니다 — 허용: aws-profile aws-account kube-context host domain dir"
id_reason_case deploy 'release' 1 "배포트리거 식별자 원소 'release' 에 종류가 없습니다 — <종류>:<값> 형태여야 합니다"
id_reason_case deploy 'workflow:' 1 "배포트리거 식별자 원소 'workflow:' 의 값이 비어 있습니다"
id_reason_case deploy 'deploy:release' 1 "배포트리거 식별자 종류 'deploy' 가 어휘 밖입니다 — 허용: branch workflow jenkins-job argv"
id_reason_case dev 'aws-profile:x' 0 ""
id_reason_case dev 'aws-account:123456789012' 0 ""
id_reason_case dev 'dir:/abs' 0 ""
id_reason_case dev 'kube-context:ctx' 0 ""
id_reason_case deploy 'branch:main' 0 ""
id_reason_case deploy 'workflow:w' 0 ""
id_reason_case deploy 'argv:bash scripts/deploy.sh' 0 ""
# 한쪽의 종류가 다른 쪽에서 통과하지 않는다 — 두 어휘가 한 집합으로 접히면 잡힌다.
id_reason_case deploy 'aws-profile:x' 1 "배포트리거 식별자 종류 'aws-profile' 가 어휘 밖입니다 — 허용: branch workflow jenkins-job argv"
id_reason_case dev 'branch:main' 1 "dev 식별자 종류 'branch' 가 어휘 밖입니다 — 허용: aws-profile aws-account kube-context host domain dir"
# 대상 행은 | 로 갈리므로 원소 안의 | 는 동결 뒤 별개 필드가 된다 — 리뷰 정책 상한이나
# 실행 워크트리를 원소에 실어 들이는 경로가 여기서 막힌다.
id_reason_case dev 'host:a | 리뷰 정책 상한=리뷰없음' 1 "dev 식별자 원소 'host:a | 리뷰 정책 상한=리뷰없음' 에 | 나 백틱이 있습니다 — 대상 행의 필드 구분자라 다른 필드로 읽힙니다"
id_reason_case deploy 'argv:x | 실행 워크트리=/tmp/other' 1 "배포트리거 식별자 원소 'argv:x | 실행 워크트리=/tmp/other' 에 | 나 백틱이 있습니다 — 대상 행의 필드 구분자라 다른 필드로 읽힙니다"
id_reason_case dev 'host:`a`' 1 "dev 식별자 원소 'host:\`a\`' 에 | 나 백틱이 있습니다 — 대상 행의 필드 구분자라 다른 필드로 읽힙니다"
id_reason_case dev 'host:a ' 1 "dev 식별자 원소 'host:a ' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다"
id_reason_case dev ' host:a' 1 "dev 식별자 원소 ' host:a' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다"
id_reason_case dev 'host: a' 1 "dev 식별자 원소 'host: a' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다"

# 조립된 거부 문면도 옮기기 전과 바이트가 같다.
mf_with " | dev 식별자=aws-account:1234"
check "dev 식별자 거부 문면이 대상 별칭과 사유 꼬리로 조립된다" \
  "$( ( check_manifest ) 2>&1 | grep -o "대상 'home' 의 .*" | tail -1 )" \
  "대상 'home' 의 aws-account '1234' 가 12자리가 아닙니다"
mf_with " | 배포트리거 식별자=deploy:release"
check "배포트리거 식별자 거부 문면이 대상 별칭과 사유 꼬리로 조립된다" \
  "$( ( check_manifest ) 2>&1 | grep -o "대상 'home' 의 .*" | tail -1 )" \
  "대상 'home' 의 배포트리거 식별자 종류 'deploy' 가 어휘 밖입니다 — 허용: branch workflow jenkins-job argv"
# 쉼표 앞 공백은 행 끝 공백과 달리 필드 읽기가 깎지 않으므로 원소 규칙이 잡아야 한다.
mf_with " | dev 식별자=host:a ,host:b"
check "쉼표 앞 공백 원소가 매니페스트 검사에서 거부된다" \
  "$( ( check_manifest ) 2>&1 | grep -o "대상 'home' 의 .*" | tail -1 )" \
  "대상 'home' 의 dev 식별자 원소 'host:a ' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다"
write_manifest "$MF" "" ""
write_manifest "$MF" "" "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)"

# --- 종료 절 행의 선택 필드 「근거 시점」 -------------------------------------
#
# A clause whose evidence exists only after the run ends carries the marker
# `근거 시점=종단 뒤`. The check takes that one value, once per row, and never
# beside `근거 실행`: a clause bound to an execution run during the run is not
# one whose evidence comes only after the run. Each case is written with its
# binding digest recomputed, so a refusal is the field's and not the digest's.
pt_with() {   # pt_with <종료 절 행> [<사전 인가 행>] — the manifest with that clause row in place of C1
  local bd
  write_manifest "$MF" "" ""
  awk -v r="$1" -v a="${2:-}" '/^- `종료 절` /{ print r; if (a != "") print a; next } { print }' "$MF" > "$MF.t" \
    && mv "$MF.t" "$MF"
  bd=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  awk -v d="$bd" '/^- `종료 절` / && !w { print "**구속 다이제스트**: " d; w = 1 } { print }' "$MF" > "$MF.t" \
    && mv "$MF.t" "$MF"
}
pt_case() {   # pt_case <이름> <기대: 통과|거부 문면 조각> <종료 절 행> [<사전 인가 행>]
  local out rc
  pt_with "$3" "${4:-}"
  out=$( ( check_manifest ) 2>&1 ); rc=$?
  if [ "$2" = "통과" ]; then
    if [ "$rc" = "0" ]; then ok "$1"; else bad "$1" "거부됐다: $(printf '%s' "$out" | tail -1)"; fi
  else
    case "$rc|$out" in
      0\|*) bad "$1" "통과했다" ;;
      *"$2"*) ok "$1" ;;
      *) bad "$1" "다른 사유로 거부됐다: $(printf '%s' "$out" | tail -1)" ;;
    esac
  fi
}
MANIFEST="$MF"
pt_case "근거 시점=종단 뒤 가 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=아침에 사람이 남김 목록을 본다 | 근거 시점=종단 뒤'
pt_case "근거 시점의 다른 값은 거부된다" "「근거 시점」 값은 「종단 뒤」 하나입니다" \
  '- `종료 절` | id=C1 | 문면=아침에 사람이 남김 목록을 본다 | 근거 시점=머지 뒤'
pt_case "근거 시점을 두 번 쓴 행은 거부된다" "「근거 시점」이 둘 이상입니다" \
  '- `종료 절` | id=C1 | 문면=아침에 사람이 남김 목록을 본다 | 근거 시점=종단 뒤 | 근거 시점=종단 뒤'
pt_case "근거 실행과 함께 쓴 근거 시점은 거부된다" "「근거 시점」과 「근거 실행」을 함께 둘 수 없습니다" \
  '- `종료 절` | id=C1 | 문면=아침에 사람이 남김 목록을 본다 | 근거 실행=sh scripts/probe.sh | 근거 시점=종단 뒤' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'
pt_case "근거 실행만 단 같은 행은 통과한다 (위 거부가 근거 실행 쪽 결함이 아님)" 통과 \
  '- `종료 절` | id=C1 | 문면=아침에 사람이 남김 목록을 본다 | 근거 실행=sh scripts/probe.sh' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'
pt_case "근거 실행을 둘 단 행은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=두 검사가 통과한다 | 근거 실행=sh scripts/probe.sh | 근거 실행=sh scripts/other.sh' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행\n- `사전 인가` | 형태=sh scripts/other.sh | 사유=절 근거 실행'
pt_case "같은 근거 실행을 두 번 쓴 행은 거부된다" "「근거 실행」이 중복됩니다: sh scripts/probe.sh" \
  '- `종료 절` | id=C1 | 문면=검사가 통과한다 | 근거 실행=sh scripts/probe.sh | 근거 실행=sh scripts/probe.sh' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'
pt_case "둘째 근거 실행이 사전 인가 행에 없으면 거부된다" "sh scripts/other.sh" \
  '- `종료 절` | id=C1 | 문면=두 검사가 통과한다 | 근거 실행=sh scripts/probe.sh | 근거 실행=sh scripts/other.sh' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'

# --- 종료 절 처분 — 킥오프가 요구하는 한 종류의 처분 ----------------------------
#
# The disposition check runs at a run's start (and in --preflight), outside
# check_manifest, so a resumed run of an earlier manifest is not refused.
pd_case() {   # pd_case <이름> <기대: 통과|거부 문면 조각> <종료 절 행> [<사전 인가 행>]
  local out rc
  pt_with "$3" "${4:-}"
  out=$( ( check_manifest && clause_disposition_check ) 2>&1 ); rc=$?
  if [ "$2" = "통과" ]; then
    if [ "$rc" = "0" ]; then ok "$1"; else bad "$1" "거부됐다: $(printf '%s' "$out" | tail -1)"; fi
  else
    case "$rc|$out" in
      0\|*) bad "$1" "통과했다" ;;
      *"$2"*) ok "$1" ;;
      *) bad "$1" "다른 사유로 거부됐다: $(printf '%s' "$out" | tail -1)" ;;
    esac
  fi
}
pd_case "처분 — 근거 처분=런 안 사실 은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=PR 이 열렸다 | 근거 처분=런 안 사실'
pd_case "처분 — 근거 처분=사람 확인 은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=화면이 바뀌었다 | 근거 처분=사람 확인'
pd_case "처분 — 근거 실행만 단 행은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=검사가 통과한다 | 근거 실행=sh scripts/probe.sh' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'
pd_case "처분 — 근거 시점=종단 뒤 만 단 행은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=아침에 남김 목록을 본다 | 근거 시점=종단 뒤'
pd_case "처분 — 필드 없이 문면이 런 보고서에서 읽는 행은 통과한다" 통과 \
  '- `종료 절` | id=C1 | 문면=남김 목록을 런 보고서에서 읽는다'
pd_case "처분 — 처분 없는 행은 거부된다" "행에 처분이 없습니다" \
  '- `종료 절` | id=C1 | 문면=PR 이 열렸다'
pd_case "처분 — 어휘 밖의 근거 처분은 거부된다" "「근거 처분」 값은 「사람 확인」 또는 「런 안 사실」입니다" \
  '- `종료 절` | id=C1 | 문면=PR 이 열렸다 | 근거 처분=나중에'
pd_case "처분 — 근거 처분을 두 번 쓴 행은 거부된다" "「근거 처분」이 둘 이상입니다" \
  '- `종료 절` | id=C1 | 문면=PR 이 열렸다 | 근거 처분=런 안 사실 | 근거 처분=런 안 사실'
pd_case "처분 — 근거 처분과 근거 시점을 섞은 행은 거부된다" "처분 두 종류" \
  '- `종료 절` | id=C1 | 문면=아침에 본다 | 근거 처분=사람 확인 | 근거 시점=종단 뒤'
pd_case "처분 — 근거 처분과 근거 실행을 섞은 행은 거부된다" "처분 두 종류" \
  '- `종료 절` | id=C1 | 문면=검사가 통과한다 | 근거 실행=sh scripts/probe.sh | 근거 처분=런 안 사실' \
  '- `사전 인가` | 형태=sh scripts/probe.sh | 사유=절 근거 실행'
pt_case "처분 없는 행도 check_manifest 는 통과한다 (이어받는 런이 거부되지 않는다)" 통과 \
  '- `종료 절` | id=C1 | 문면=PR 이 열렸다'
# When the start check runs: --preflight always, a resume (--run-id) never,
# and a --manifest start only while its ledger holds no row a walk writes. The
# fleet writes a stub ledger at the same path and takes one gate snapshot before
# a deferred start, so a file holding only the rows that snapshot appends is a
# run that has not started.
check "처분 검사 시점 — --preflight 는 검사한다" "$(clause_disposition_due 1 "" && echo 검사 || echo 건너뜀)" "검사"
check "처분 검사 시점 — --run-id 로 이어받으면 검사하지 않는다" "$(clause_disposition_due 0 20260825-deadbeef && echo 검사 || echo 건너뜀)" "건너뜀"
check "처분 검사 시점 — 원장이 없는 새 킥오프는 검사한다" \
  "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-absent.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "검사"
printf '# 파이프라인 런 %s\n\n런 id: %s · 파견 레인: %s · 파견 시각: %s\n' 20260825-deadbeef 20260825-deadbeef lane-a 2026-08-25T00:00:00Z > "$WORK/cd-stub.md"
check "처분 검사 시점 — fleet 가 먼저 써 둔 스텁 원장뿐인 미룬 시작은 검사한다" \
  "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-stub.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "검사"
{ cat "$WORK/cd-stub.md"; printf -- '- `run` | run-id=20260825-feedbeef | 시작=2026-08-25T00:00:01Z\n'; } > "$WORK/cd-other.md"
check "처분 검사 시점 — 다른 런 id 의 run 행만 있는 원장은 검사한다" \
  "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-other.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "검사"
# What the fleet's preparation leaves: the stub, then the rows the gate's
# snapshot appends when it opens the run, in the row frame the gate writes with.
{ cat "$WORK/cd-stub.md"
  printf '%s\n' "$(run_row_body '인벤토리 기준선' '형태=사본' '지문=0')"
  printf '%s\n' "$(run_row_body 'run' 'run-id=20260825-deadbeef' '시작=2026-08-25T00:00:01Z' '설계 문서=(없음)')"
  printf '%s\n' "$(run_row_body '설계 티어' '판정=solo' '확정=solo')"
} > "$WORK/cd-opened.md"
check "처분 검사 시점 픽스처 — 게이트의 run 행이 원장에 있다" \
  "$(grep -c '^- `run` | 교대=[0-9]* | run-id=20260825-deadbeef |' "$WORK/cd-opened.md")" "1"
check "처분 검사 시점 — 스텁에 snapshot 이 연 게이트의 run 행만 더한 미룬 시작은 검사한다" \
  "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-opened.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "검사"
for cd_row in '`segment` | 교대=0 | id=A | 상태=계획됨' '`교대 기동` | 교대=0 | 서수=1' '`stage-lease` | 교대=0 | 파견 id=d1' '`stage-result` | 교대=0 | 스테이지=S'; do
  { cat "$WORK/cd-opened.md"; printf -- '- %s\n' "$cd_row"; } > "$WORK/cd-routed.md"
  check "처분 검사 시점 — 게이트로 몬 런의 ${cd_row%% |*} 행이 있는 원장은 검사하지 않는다" \
    "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-routed.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "건너뜀"
done
# The driver's own `run` row (`ledger_row` in `main_loop_body`) has no field
# before `run-id=`.
{ cat "$WORK/cd-opened.md"; printf -- '- `run` | run-id=20260825-deadbeef | 시작=2026-08-25T00:00:01Z\n'; } > "$WORK/cd-driver.md"
check "처분 검사 시점 — 드라이버가 쓴 이 런의 run 행이 있는 원장은 검사하지 않는다" \
  "$( derive_paths_from_manifest() { LEDGER="$WORK/cd-driver.md"; RUN_ID=20260825-deadbeef; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "건너뜀"
check "처분 검사 시점 — 원장 경로를 도출하지 못하면 검사하지 않는다" \
  "$( derive_paths_from_manifest() { return 1; }; clause_disposition_due 0 "" && echo 검사 || echo 건너뜀)" "건너뜀"
write_manifest "$MF" "" ""
write_manifest "$MF" "" "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)"

# A goal edit must move it — otherwise the digest is over something that cannot
# change and the check is vacuous.
bd_before=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
sed 's/\*\*종료 지점\*\*: 전부 머지/**종료 지점**: 하나만 머지/' "$MF" > "$MF.g" && mv "$MF.g" "$MF"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_before" ]; then
  bad "구속 집합 감도" "종료 지점을 바꿨는데 다이제스트가 그대로다"
else
  ok "종료 지점이 바뀌면 구속 다이제스트가 움직인다"
fi
write_manifest "$MF"

# 비용 천장은 이제 런을 끝내는 경계이므로 얼린 집합에 든다 — 런 도중에 올릴 수 있는
# 천장은 천장이 아니다. 그리고 그 편입이 기존 매니페스트를 부적합으로 만들지 않아야
# 한다: 필드가 없으면 바이트를 하나도 내지 않는다는 것이 그 조건이고, 아래 마지막
# 단언이 정확히 그것을 잰다 — 필드를 뺀 뒤의 다이제스트가 넣기 전과 같은 값이다.
bd_nocost=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
awk '/^\*\*벽시계 마감\*\*: /{print; print "**비용 천장**: 100"; next} {print}' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "픽스처가 실제로 천장 줄을 얻었다 (아래 셋이 공허하지 않다)" \
  "$( { grep -c '^\*\*비용 천장\*\*: 100$' "$MF" || true; } )" "1"
bd_cost=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_cost" = "$bd_nocost" ]; then
  bad "구속 집합 감도" "비용 천장을 선언했는데 다이제스트가 그대로다"
else
  ok "비용 천장이 생기면 구속 다이제스트가 움직인다"
fi
sed 's/^\*\*비용 천장\*\*: 100$/**비용 천장**: 200/' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_cost" ]; then
  bad "구속 집합 감도" "천장 값을 바꿨는데 다이제스트가 그대로다 — 런 도중 천장을 올릴 수 있다"
else
  ok "비용 천장 값이 바뀌면 구속 다이제스트가 움직인다"
fi
grep -v '^\*\*비용 천장\*\*: ' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "천장 필드가 없으면 그 필드를 얼리기 전과 같은 바이트다 (기존 매니페스트가 그대로 적합하다)" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_nocost"
# 계정 이전 목록은 교대가 다른 계정을 쓰게 하므로 같은 조건으로 같은 집합에 든다.
cp "$MF" "$MF.fo-save"
printf -- '- `계정 이전 허용` | 계정=u-a | 사유=픽스처\n' >> "$MF"
bd_fo=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_fo" = "$bd_nocost" ]; then
  bad "구속 집합 감도" "계정 이전 허용 행을 더했는데 다이제스트가 그대로다"
else
  ok "계정 이전 허용 행이 생기면 구속 다이제스트가 움직인다"
fi
printf -- '- `계정 이전 허용` | 계정=u-b | 사유=픽스처\n' >> "$MF"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_fo" ]; then
  bad "구속 집합 감도" "목록에 계정을 더했는데 다이제스트가 그대로다"
else
  ok "목록의 계정이 늘면 구속 다이제스트가 움직인다"
fi
mv "$MF.fo-save" "$MF"
check "계정 이전 허용 행이 없으면 그 행을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_nocost"
# 급한 런 행은 한도 대기 순번과 기증 계정 입장을 바꾸므로 같은 조건으로 같은 집합에 든다.
cp "$MF" "$MF.ur-save"
printf -- '- `급한 런` | 출처=킥오프 | 사유=픽스처\n' >> "$MF"
bd_ur=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_ur" = "$bd_nocost" ]; then
  bad "구속 집합 감도" "급한 런 행을 더했는데 다이제스트가 그대로다"
else
  ok "급한 런 행이 생기면 구속 다이제스트가 움직인다"
fi
sed 's/출처=킥오프 | 사유=픽스처$/출처=핫픽스 | 사유=픽스처/' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_ur" ]; then
  bad "구속 집합 감도" "급한 런 행의 출처를 바꿨는데 다이제스트가 그대로다"
else
  ok "급한 런 행의 출처가 바뀌면 구속 다이제스트가 움직인다"
fi
mv "$MF.ur-save" "$MF"
check "급한 런 행이 없으면 그 행을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_nocost"
# 무진전 상한도 런을 끝내므로 같은 조건으로 같은 집합에 든다.
awk '/^\*\*벽시계 마감\*\*: /{print; print "**무진전 상한**: 7"; next} {print}' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "픽스처가 실제로 상한 줄을 얻었다 (아래 둘이 공허하지 않다)" \
  "$( { grep -c '^\*\*무진전 상한\*\*: 7$' "$MF" || true; } )" "1"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_nocost" ]; then
  bad "구속 집합 감도" "무진전 상한을 선언했는데 다이제스트가 그대로다"
else
  ok "무진전 상한이 생기면 구속 다이제스트가 움직인다"
fi
grep -v '^\*\*무진전 상한\*\*: ' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "상한 필드가 없어도 그 필드를 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_nocost"
# 결정 수거 확정은 좌석이 사람 없이 답하게 하므로 같은 조건으로 같은 집합에 든다.
awk '/^\*\*벽시계 마감\*\*: /{print; print "**결정 수거 확정**: 자동"; next} {print}' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "픽스처가 실제로 결정 수거 확정 줄을 얻었다 (아래 셋이 공허하지 않다)" \
  "$( { grep -c '^\*\*결정 수거 확정\*\*: 자동$' "$MF" || true; } )" "1"
bd_dc=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_dc" = "$bd_nocost" ]; then
  bad "구속 집합 감도" "결정 수거 확정을 선언했는데 다이제스트가 그대로다"
else
  ok "결정 수거 확정이 생기면 구속 다이제스트가 움직인다"
fi
sed 's/^\*\*결정 수거 확정\*\*: 자동$/**결정 수거 확정**: 수동/' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_dc" ]; then
  bad "구속 집합 감도" "결정 수거 확정 값을 바꿨는데 다이제스트가 그대로다 — 런 도중 자동으로 넓힐 수 있다"
else
  ok "결정 수거 확정 값이 바뀌면 구속 다이제스트가 움직인다"
fi
grep -v '^\*\*결정 수거 확정\*\*: ' "$MF" > "$MF.c" && mv "$MF.c" "$MF"
check "결정 수거 확정 줄이 없으면 그 줄을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_nocost"

# 수리 사건 행 — 플러그인 기본 동의로 띄운 수리 런의 사건은 얼린 집합에 든다. 행이
# 없으면 바이트를 하나도 내지 않아 기존 매니페스트의 다이제스트가 그대로이고, 있으면
# 정확히 한 줄을 낸다. 둘 이상이거나 칸이 다섯이 아닌 행은 런 시작에서 거부된다.
RE_ROW="- \`수리 사건\` | Nharu/cc-cmds | main | 0123456789ab | $(printf 'x' | shasum -a 256 | cut -d' ' -f1)"
re_mf() {   # re_mf [<행>...] — 주어진 행을 얹은 매니페스트
  local r
  write_manifest "$MF"
  for r in "$@"; do printf '%s\n' "$r" >> "$MF"; done
}
re_mf
bd_nore=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
check "수리 사건 행이 없으면 다이제스트 입력에 그 줄이 없다" \
  "$( { binding_set_bytes | grep -c '^repair' || true; } )" "0"
re_mf "$RE_ROW"
check "수리 사건 행이 있으면 다이제스트 입력에 정확히 한 줄이 든다" \
  "$( { binding_set_bytes | grep -c '^repair' || true; } )" "1"
bd_re=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_re" = "$bd_nore" ]; then
  bad "구속 집합 감도" "수리 사건 행을 더했는데 다이제스트가 그대로다"
else
  ok "수리 사건 행이 생기면 구속 다이제스트가 움직인다"
fi
re_mf "${RE_ROW/0123456789ab/0123456789ac}"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_re" ]; then
  bad "구속 집합 감도" "사건 id 를 바꿨는데 다이제스트가 그대로다 — 런 도중 다른 사건으로 옮길 수 있다"
else
  ok "수리 사건 행의 값이 바뀌면 구속 다이제스트가 움직인다"
fi
re_mf "$RE_ROW"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "수리 사건 행 하나는 매니페스트 검사를 통과한다"
else
  bad "수리 사건 행" "올바른 행이 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
re_mf "$RE_ROW" "$RE_ROW"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "수리 사건 행" "행 둘이 통과했다 — 런 하나가 사건 둘을 고친다"
else
  ok "수리 사건 행이 둘이면 런 시작에서 거부된다"
fi
re_mf "$RE_ROW | 여섯째"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "수리 사건 행" "칸이 여섯인 행이 통과했다 — 게이트는 그 행을 건너뛴다"
else
  ok "칸이 다섯이 아닌 수리 사건 행은 런 시작에서 거부된다"
fi

# 급한 런 행 — 많아야 한 행, 출처는 킥오프·핫픽스·이어받음 셋 가운데 하나, 사유는
# `|` 가 없고 공백으로 끝나지 않는 비지 않은 한 줄. 사람의 도중 표시(`사람`)는 표지 파일에만 있고 행이 되지 않는다.
UR_ROW='- `급한 런` | 출처=킥오프 | 사유=픽스처 의도'
ur_case() {   # ur_case <기대 통과 0|1> <이름> [<행>...]
  local want="$1" name="$2"
  shift 2
  re_mf "$@"
  if ( check_manifest ) >/dev/null 2>&1; then
    if [ "$want" = "0" ]; then ok "$name"; else bad "급한 런 행" "$name — 통과했다"; fi
  else
    if [ "$want" = "1" ]; then ok "$name"; else bad "급한 런 행" "$name — 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"; fi
  fi
}
ur_case 0 "급한 런 행 하나는 매니페스트 검사를 통과한다" "$UR_ROW"
ur_case 0 "출처=핫픽스 행도 통과한다" '- `급한 런` | 출처=핫픽스 | 사유=핫픽스 킥오프는 언제나 급한 런이다'
ur_case 0 "출처=이어받음 행도 통과한다" '- `급한 런` | 출처=이어받음 | 사유=20261101-0123abcd 에 사람이 도중에 단 급함'
ur_case 1 "급한 런 행이 둘이면 런 시작에서 거부된다" "$UR_ROW" "$UR_ROW"
ur_case 1 "출처=사람 행은 런 시작에서 거부된다" '- `급한 런` | 출처=사람 | 사유=x'
ur_case 1 "사유가 빈 급한 런 행은 거부된다" '- `급한 런` | 출처=킥오프 | 사유='
ur_case 1 "칸이 넷인 급한 런 행은 거부된다" "$UR_ROW | 넷째"
# 킥오프는 의도 첫 줄의 `|` 를 `/` 로 바꾸고 앞뒤 공백을 걷어 사유를 쓴다. 접지 않은
# 첫 줄은 거부되고, 접은 사유와 첫 줄이 비었을 때의 고정 문자열은 통과한다.
ur_case 1 "사유 안에 | 가 든 급한 런 행은 거부된다" '- `급한 런` | 출처=킥오프 | 사유=git log|head 결과를 고친다'
ur_case 1 "사유가 공백으로 끝나는 급한 런 행은 거부된다" '- `급한 런` | 출처=킥오프 | 사유=픽스처 의도 '
re_mf '- `급한 런` | 출처=킥오프 | 사유=git log|head 결과를 고친다'
ur_msg=$( ( check_manifest ) 2>&1 | tail -1 )
case "$ur_msg" in
  *"「급한 런」 행의 형식이 어긋났습니다"*) ok "사유 안의 | 는 급한 런 행 형식 검사가 거부한다" ;;
  *) bad "급한 런 행" "사유 안의 | 가 다른 이유로 거부됐다: $ur_msg" ;;
esac
ur_case 0 "| 를 / 로 접은 사유는 통과한다" '- `급한 런` | 출처=킥오프 | 사유=git log/head 결과를 고친다'
ur_case 0 "첫 줄이 비었을 때의 고정 사유는 통과한다" '- `급한 런` | 출처=킥오프 | 사유=의도 첫 줄이 비어 있는 급한 킥오프'
re_mf "$UR_ROW"
check "급한 런 행의 출처를 읽는다" "$(manifest_urgent_source)" "킥오프"
re_mf
check "급한 런 행이 없으면 출처가 비어 있다" "$(manifest_urgent_source)" ""

# 급함 표지 파일 — 운전자는 행이 있고 표지가 없을 때만 행의 출처로 쓰고, 먼저 있던
# 표지는 바꾸지 않는다. 판독은 첫 줄이 `cc-run-urgent v1` 인 일반 파일만 급함으로 읽는다.
UM="$WORK/urgent-mark"; rm -rf "$UM"; mkdir -p "$UM/a" "$UM/b" "$UM/c" "$UM/d"
um_saved_rd="${RUN_DIR:-}"
re_mf "$UR_ROW"
RUN_DIR="$UM/a"; run_urgent_mark
check "행이 있고 표지가 없으면 운전자가 행의 출처로 표지를 쓴다" \
  "$(sed -n '1p;2p' "$UM/a/urgent" 2>/dev/null | paste -sd'|' -)/$(run_urgent_source "$UM/a")" \
  "cc-run-urgent v1|출처=킥오프/킥오프"
check "표지의 셋째 줄은 UTC 시각이다" \
  "$( { grep -cE '^시각=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$UM/a/urgent" || true; } )" "1"
check "표지를 쓰고 임시 파일을 남기지 않는다" "$(find "$UM/a" -name 'urgent.tmp.*' | wc -l | tr -d ' ')" "0"
printf 'cc-run-urgent v1\n출처=사람\n시각=2026-11-01T00:00:00Z\n' > "$UM/b/urgent"
RUN_DIR="$UM/b"; run_urgent_mark
check "표지가 이미 있으면 운전자는 바꾸지 않는다" "$(run_urgent_source "$UM/b")" "사람"
re_mf
RUN_DIR="$UM/c"; run_urgent_mark
check "행이 없으면 표지를 쓰지 않는다" "$( [ -e "$UM/c/urgent" ] && printf 있음 || printf 없음)" "없음"
RUN_DIR="$um_saved_rd"
printf 'cc-run-urgent v2\n출처=킥오프\n' > "$UM/d/urgent"
check "첫 줄이 다른 표지는 급하지 않음으로 읽는다" "$(run_urgent_source "$UM/d")" ""
: > "$UM/d/urgent"
check "빈 표지는 급하지 않음으로 읽는다" "$(run_urgent_source "$UM/d")" ""
rm -f "$UM/d/urgent"; mkdir "$UM/d/urgent"
check "일반 파일이 아닌 표지는 급하지 않음으로 읽는다" "$(run_urgent_source "$UM/d")" ""
rmdir "$UM/d/urgent"
printf 'cc-run-urgent v1\n' > "$UM/d/urgent"
check "출처 줄이 없는 유효한 표지는 출처 미상의 급함이다" "$(run_urgent_source "$UM/d")" "미상"
check "표지가 없으면 급하지 않다" "$(run_urgent_source "$UM/c")" ""
write_manifest "$MF"

# 적용 프로브 코드 행 — 프로브의 종료 코드 대응은 `## 인가` 의 행으로 얼린다. 행이
# 없으면 바이트를 하나도 내지 않아 기존 매니페스트의 다이제스트가 그대로이고, 있으면
# 정확히 한 줄을 낸다. 깨진 행은 0/2 로 떨어지지 않고 런 시작에서 거부된다.
AC_SHA=$(printf '%s' 'make probe' | shasum -a 256 | cut -d' ' -f1)
ac_mf() {   # ac_mf [<행>...] — 적용 프로브 `make probe` 와 주어진 행을 얹은 매니페스트
  local r
  write_manifest "$MF"
  awk '/^\*\*설계 문서\*\*: /{print; print "**적용 프로브**: `make probe`"; next} {print}' "$MF" > "$MF.a" && mv "$MF.a" "$MF"
  for r in "$@"; do printf '%s\n' "$r" >> "$MF"; done
}
ac_mf
bd_noac=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
check "적용 프로브 필드만으로는 구속 다이제스트가 움직이지 않는다 (요소 필드는 얼리지 않는다)" \
  "$bd_noac" "$bd_nocost"
check "적용 프로브 코드 행이 없으면 다이제스트 입력에 그 줄이 없다" \
  "$( { binding_set_bytes | grep -c '^applycodes' || true; } )" "0"
ac_mf "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$AC_SHA"
check "적용 프로브 코드 행이 있으면 다이제스트 입력에 정확히 한 줄이 든다" \
  "$( { binding_set_bytes | grep -c '^applycodes' || true; } )" "1"
bd_ac=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_ac" = "$bd_noac" ]; then
  bad "구속 집합 감도" "적용 프로브 코드 행을 더했는데 다이제스트가 그대로다"
else
  ok "적용 프로브 코드 행이 생기면 구속 다이제스트가 움직인다"
fi
ac_mf "- \`적용 프로브 코드\` | 불필요=0 | 필요=22 | 프로브 sha256=$AC_SHA"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_ac" ]; then
  bad "구속 집합 감도" "대응 값을 바꿨는데 다이제스트가 그대로다 — 런 도중 대응을 바꿀 수 있다"
else
  ok "적용 프로브 코드 값이 바뀌면 구속 다이제스트가 움직인다"
fi
ac_mf "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$AC_SHA"
MANIFEST="$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "올바른 적용 프로브 코드 행이 매니페스트 검사를 통과한다"
else
  bad "조건 9" "올바른 대응 행이 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
check "대응 행은 같은 바이트의 프로브에 대응을 준다" "$(apply_probe_codes 'make probe')" "0 21"
ac_rc=0; ac_out=$(apply_probe_codes 'make other') || ac_rc=$?
check "대응 행은 다른 프로브에 0/2 를 주지 않고 상태 2 와 두 해시를 낸다" "$ac_rc/$ac_out" \
  "2/$AC_SHA $(printf '%s' 'make other' | shasum -a 256 | cut -d' ' -f1)"
ac_mf
check "대응 행이 없으면 불필요=0 만 정의되고 필요 코드는 없다" "$(apply_probe_codes 'make probe')" "0 -"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "적용 프로브 코드 행의 부재는 위반이 아니다"
else
  bad "조건 9" "대응 행이 없는 매니페스트가 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
ac_reject() {   # ac_reject <설명> <행>...
  local what="$1"; shift
  ac_mf "$@"
  if ( check_manifest ) >/dev/null 2>&1; then
    bad "조건 9" "$what 이 통과했다 — 깨진 대응이 조용히 0/2 로 읽힌다"
  else
    ok "적용 프로브 코드 행: $what 은 런 시작에서 거부된다"
  fi
}
ac_reject "불필요=1" "- \`적용 프로브 코드\` | 불필요=1 | 필요=21 | 프로브 sha256=$AC_SHA"
ac_reject "필요=1" "- \`적용 프로브 코드\` | 불필요=0 | 필요=1 | 프로브 sha256=$AC_SHA"
ac_reject "필요=126" "- \`적용 프로브 코드\` | 불필요=0 | 필요=126 | 프로브 sha256=$AC_SHA"
ac_reject "같은 두 값" "- \`적용 프로브 코드\` | 불필요=21 | 필요=21 | 프로브 sha256=$AC_SHA"
ac_reject "앞자리 0" "- \`적용 프로브 코드\` | 불필요=0 | 필요=021 | 프로브 sha256=$AC_SHA"
ac_reject "프로브 sha256 불일치" "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' 'make other' | shasum -a 256 | cut -d' ' -f1)"
ac_reject "대문자 hex" "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$(printf '%s' "$AC_SHA" | tr 'a-f' 'A-F')"
ac_reject "행 둘" "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$AC_SHA" \
  "- \`적용 프로브 코드\` | 불필요=0 | 필요=21 | 프로브 sha256=$AC_SHA"
write_manifest "$MF"

# 라벨 인정 행 — 사람이 킥오프에서 인정한 (대상, 체크, 라벨) 은 같은 집합에 얼린다.
# 행이 없으면 바이트를 하나도 내지 않아 기존 매니페스트의 다이제스트가 그대로이고,
# 있으면 행마다 정확히 한 줄을 낸다. 깨진 행은 런 시작에서 거부된다.
la_mf() {   # la_mf [<행>...] — 기본 매니페스트에 주어진 행을 얹는다
  local r
  write_manifest "$MF"
  for r in "$@"; do printf '%s\n' "$r" >> "$MF"; done
}
LA_ROW="- \`라벨 인정\` | 대상=home | 체크=api-surface-guard | 라벨=surface-change | 사유=의도된 표면 변경"
la_mf
bd_nola=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
check "라벨 인정 행이 없으면 다이제스트 입력에 그 줄이 없다" \
  "$( { binding_set_bytes | grep -c '^labelack' || true; } )" "0"
la_mf "$LA_ROW"
check "라벨 인정 행이 있으면 다이제스트 입력에 정확히 한 줄이 든다" \
  "$( { binding_set_bytes | grep -c '^labelack' || true; } )" "1"
if [ "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" = "$bd_nola" ]; then
  bad "구속 집합 감도" "라벨 인정 행을 더했는데 다이제스트가 그대로다 — 런 도중 인정을 넓힐 수 있다"
else
  ok "라벨 인정 행이 생기면 구속 다이제스트가 움직인다"
fi
MANIFEST="$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "올바른 라벨 인정 행이 매니페스트 검사를 통과한다"
else
  bad "라벨 인정 형식" "올바른 행이 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
check "라벨 인정 판독기는 대상 별칭으로 체크를 낸다" "$(manifest_label_ack_checks home)" "api-surface-guard"
check "라벨 인정 판독기는 다른 별칭에 아무것도 내지 않는다" "$(manifest_label_ack_checks other)" ""
check "라벨 인정 판독기는 (대상, 체크) 의 라벨을 낸다" "$(manifest_label_ack_label home api-surface-guard)" "surface-change"
la_reject() {   # la_reject <설명> <행>...
  local what="$1"; shift
  la_mf "$@"
  if ( check_manifest ) >/dev/null 2>&1; then
    bad "라벨 인정 형식" "$what 이 통과했다"
  else
    ok "라벨 인정 행: $what 은 런 시작에서 거부된다"
  fi
}
la_reject "쉼표가 든 체크" "- \`라벨 인정\` | 대상=home | 체크=build (a, b) | 라벨=surface-change | 사유=x"
la_reject "별칭이 아닌 대상" "- \`라벨 인정\` | 대상=nohome | 체크=api-surface-guard | 라벨=surface-change | 사유=x"
la_reject "빈 라벨" "- \`라벨 인정\` | 대상=home | 체크=api-surface-guard | 라벨= | 사유=x"
la_reject "사유 없음" "- \`라벨 인정\` | 대상=home | 체크=api-surface-guard | 라벨=surface-change"
la_reject "값 앞 공백" "- \`라벨 인정\` | 대상=home | 체크= api-surface-guard | 라벨=surface-change | 사유=x"
la_reject "중복 쌍" "$LA_ROW" "- \`라벨 인정\` | 대상=home | 체크=api-surface-guard | 라벨=other | 사유=y"
write_manifest "$MF"

# 10 — 소유 증명은 여전히 fail-closed 다. 증명을 바꾼 것이지 뺀 것이 아니다.
write_manifest "$MF"; sed 's/run-id=20260825-deadbeef;//' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "소유 증명" "run-id= 없이 통과했다 — fail-closed 가 아니다"
else
  ok "run-id= 부재는 fail-closed"
fi
write_manifest "$MF"; sed 's/^\*\*런 id\*\*: .*/**런 id**: 다른값/' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "소유 증명" "헤더와 본문의 런 id 가 달라도 통과했다"
else
  ok "헤더와 본문의 런 id 불일치가 거부된다"
fi

# 헤더의 `owner-doc=` 은 게이트가 인가 판정의 유일 권위로 쓰는 필드인데, 프리플라이트가
# 다른 헤더 필드는 전부 본문과 대조하면서 이 하나만 보지 않았다. 그런 매니페스트는
# 검사를 통과해 런이 시작되고, 그다음 게이트가 그 런의 모든 행위를 거부한다.
write_manifest "$MF"; sed 's/ owner-doc=[^;]*;//' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "소유 증명" "owner-doc= 없이 통과했다 — 게이트가 빈 값으로 모든 행위를 거부한다"
else
  ok "헤더 owner-doc= 부재는 fail-closed"
fi
write_manifest "$MF"; sed 's/^\*\*설계 문서\*\*: .*/**설계 문서**: docs\/다른문서.md/' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "소유 증명" "헤더 owner-doc= 와 본문 설계 문서가 달라도 통과했다"
else
  ok "헤더 owner-doc= 와 본문 설계 문서의 불일치가 거부된다"
fi
write_manifest "$MF" "" "" "" "docs/x.md"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "헤더와 본문이 같은 문서를 가리키면 통과한다 (검사가 공허하지 않다)"
else
  bad "소유 증명" "일치하는데 거부됐다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi

# 8 — 「없음」을 받는 검증자가 있으면 필수성은 성립하지 않는다.
write_manifest "$MF"; sed 's/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: 없음/' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "벽시계 마감" "「없음」을 받아들였다 — 최외곽 상한이 성립하지 않는다"
else
  ok "벽시계 마감의 「없음」이 거부된다"
fi

# 드라이버가 마감을 읽는 쪽. 검사 8 은 모양만 보므로 위 절들이 초록이어도 드라이버가
# 그 값을 시각으로 읽는지는 말해 주지 않는다. 한 순간(2026-10-02T09:00:00Z)을 세
# 표기로 적어 호스트 TZ 를 바꿔 가며 같은 참값이 나오는지 잰다. `Z` 를 호스트 로컬로
# 읽으면 비 UTC 존에서, 오프셋을 떼기만 하면 모든 존에서 어긋난다.
DL_TRUE=1790931600
dl_set() {   # dl_set <벽시계 마감 값>
  write_manifest "$MF"
  sed "s/^\*\*벽시계 마감\*\*: .*/**벽시계 마감**: $1/" "$MF" > "$MF.x" && mv "$MF.x" "$MF"
  MANIFEST="$MF"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
}
for dl_tz in UTC Asia/Seoul America/New_York; do
  for dl_v in 2026-10-02T09:00:00Z 2026-10-02T18:00:00+09:00 2026-10-02T04:00:00-05:00 2026-10-02T14:30:00+05:30 \
              2026-10-02T09:00:00+00:00 2026-10-02T09:00:00-00:00 2026-10-02T23:00:00+14:00; do
    dl_set "$dl_v"
    check "deadline_epoch '$dl_v' (TZ=$dl_tz) 가 참값이다" \
      "$( export TZ="$dl_tz"; deadline_epoch 2>/dev/null )" "$DL_TRUE"
  done
done

# 시각으로 읽히지 않는 값. 앞의 둘은 검사 8 의 모양에서 걸리지만, 뒤의 다섯은 모양을
# 통과한다 — 하루 끝 표기 `T24`, 13월, 달력에 없는 9월 31일, 범위 밖 오프셋 둘. 이
# 값들이 「지나지 않음」으로 읽히면 마감 집행이 아무 말 없이 꺼진다. 드라이버는
# 경고하고 epoch 0 을 내어 지난 것으로 다루며, 검사 8 은 같은 해석기로 물어 기동
# 전에 거부한다.
DL_BAD_SHAPE="2026-10-02T09:00:00 2026-10-02T18:00:00+0900"
DL_BAD_VALUE="2026-10-02T24:00:00+09:00 2026-13-01T09:00:00Z 2026-09-31T10:00:00+09:00 2026-10-02T09:00:00+99:99 2026-10-02T09:00:00+14:01"
for dl_v in $DL_BAD_SHAPE $DL_BAD_VALUE; do
  dl_set "$dl_v"
  check "읽히지 않는 마감 '$dl_v' 은 epoch 0 이다" "$(deadline_epoch 2>/dev/null)" "0"
  dl_warn=$(deadline_epoch 2>&1 >/dev/null)
  case "$dl_warn" in
    *'벽시계 마감을 시각으로 읽지 못했습니다'*) ok "읽히지 않는 마감 '$dl_v' 은 경고를 남긴다" ;;
    *) bad "벽시계 마감" "'$dl_v' 을 경고 없이 넘겼다" ;;
  esac
done
for dl_v in $DL_BAD_VALUE; do
  dl_set "$dl_v"
  if dl_err=$( ( check_manifest ) 2>&1 ); then
    bad "벽시계 마감" "모양만 맞는 '$dl_v' 을 검사 8 이 받아들였다 — 드라이버가 읽지 못하는 마감으로 기동한다"
  else
    case "$dl_err" in
      *'벽시계 마감이 실제 시각이 아닙니다'*) ok "검사 8 이 모양만 맞는 '$dl_v' 을 실제 시각이 아니라며 거부한다" ;;
      *) bad "벽시계 마감" "'$dl_v' 이 다른 이유로 거부됐다: $(printf '%s' "$dl_err" | tail -1)" ;;
    esac
  fi
done
dl_set 2026-10-02T23:00:00+14:00
if ( check_manifest ) >/dev/null 2>&1; then
  ok "검사 8 이 경계 오프셋 +14:00 을 받아들인다"
else
  bad "벽시계 마감" "+14:00 을 거부했다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
dl_set 없음
check "「없음」 마감은 빈 값이다" "$(deadline_epoch)" ""

# past_deadline 은 원래 정의 그대로 쓰고 시계만 고정한다. 마감 1초 전은 거짓,
# 마감 시각과 그 뒤는 참이다. 고정은 서브셸 안에서만 하므로 뒤 절의 now_epoch 는
# 드라이버의 것이다.
dl_pd() {   # dl_pd <마감 값> <now epoch> <TZ> → 지남|남음
  dl_set "$1"
  ( export TZ="$3"; DL_NOW="$2"; now_epoch() { printf '%s' "$DL_NOW"; }
    if past_deadline 2>/dev/null; then printf '지남'; else printf '남음'; fi )
}
for dl_tz in UTC Asia/Seoul; do
  for dl_v in 2026-10-02T09:00:00Z 2026-10-02T18:00:00+09:00 2026-10-02T04:00:00-05:00; do
    check "past_deadline '$dl_v' 1초 전 (TZ=$dl_tz)" "$(dl_pd "$dl_v" $((DL_TRUE - 1)) "$dl_tz")" "남음"
    check "past_deadline '$dl_v' 그 시각 (TZ=$dl_tz)" "$(dl_pd "$dl_v" "$DL_TRUE" "$dl_tz")" "지남"
    check "past_deadline '$dl_v' 한 시간 뒤 (TZ=$dl_tz)" "$(dl_pd "$dl_v" $((DL_TRUE + 3600)) "$dl_tz")" "지남"
  done
done
check "형식이 틀린 마감에서 past_deadline 은 참이다 (닫힌 쪽으로 실패)" "$(dl_pd 2026-10-02T09:00:00 $((DL_TRUE - 3600)) UTC)" "지남"
check "모양만 맞는 마감에서 past_deadline 은 참이다 (닫힌 쪽으로 실패)" "$(dl_pd 2026-10-02T24:00:00+09:00 $((DL_TRUE - 3600)) UTC)" "지남"
check "「없음」 마감에서 past_deadline 은 거짓이다" "$(dl_pd 없음 $((DL_TRUE + 3600)) UTC)" "남음"
write_manifest "$MF"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""

# 2 — append 형식이 없으므로 둘째 인가 블록은 잔재가 아니라 변조다.
write_manifest "$MF"; printf '\n## 인가\n**런 최대 절단점**: 배포\n' >> "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "인가 블록" "둘째 인가 블록을 통과시켰다 — 더 넓은 인가가 조용히 들어온다"
else
  ok "둘째 인가 블록이 거부된다"
fi

# 4 — 검증 없는 레포 집합 선언은 조용한 폴백을 살려 둔다.
write_manifest "$MF"; sed "s|메인 워크트리=$MF_REPO|메인 워크트리=/없는/경로|" "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "대상 프리플라이트" "실재하지 않는 워크트리를 통과시켰다"
else
  ok "대상 프리플라이트가 실재하지 않는 워크트리를 거부한다"
fi

# 7 — 미인식 절단점은 조용한 0이 아니라 하드 오류다.
write_manifest "$MF"; sed 's/절단점=머지 |/절단점=없는토큰 |/' "$MF" > "$MF.x" && mv "$MF.x" "$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  bad "절단점 토큰" "어휘 밖 토큰을 통과시켰다"
else
  ok "대상 행의 어휘 밖 절단점이 거부된다"
fi

MANIFEST=""

# ---------------------------------------------------------------------------
# 17. 워크플로 선언 파스 — 펜스 역학 넷과 3분기 술어
# ---------------------------------------------------------------------------
# 네 역학은 각각 「정답을 구성으로 아는」 픽스처로 잰다. 코퍼스 대조는 두 구현이
# 서로 맞는지만 말해 주지 둘 다 틀린 경우를 가르지 못하므로, 정답을 만들어 두고
# 파서에게 묻는 쪽이 이 항목이 요구하는 판정이다.
SLI="$WORK/slicing"; mkdir -p "$SLI"

# (a) ~~~ 펜스 — 백틱과 섞이지 않는다. 안의 표제는 보이지 않아야 한다.
cat > "$SLI/tilde.md" <<'FIXA'
# t
~~~
## 구현 슬라이싱
~~~
## 구현 슬라이싱

**슬라이스 수**: 1

### 슬라이스 A

**스킬**: implement
**레포**: `o/r`
**선언 파일**: `a.txt`
**선행**: 없음
**절단점**: 머지
FIXA
slicing_present "$SLI/tilde.md"; rc=$?
check "(a) ~~~ 펜스 안의 표제는 파스에 들어가지 않는다" "$rc" "0"
check "(a) 펜스 밖 표제 하나만 남는다" "$(defenced "$SLI/tilde.md" | grep -cxF '## 구현 슬라이싱')" "1"

# (b) 백틱 넷 이상 — 안에 중첩된 ``` 는 닫지 못한다. 이 설계 문서 자신의 형태다.
cat > "$SLI/nested.md" <<'FIXB'
# n
````markdown
## 구현 슬라이싱

```text
## 구현 슬라이싱
```
````
## 구현 슬라이싱

**슬라이스 수**: 1

### 슬라이스 A

**스킬**: implement
**레포**: `o/r`
**선언 파일**: `a.txt`
**선행**: 없음
**절단점**: 머지
FIXB
check "(b) 중첩 펜스에서 파서가 「밖」으로 빠지지 않는다" \
  "$(defenced "$SLI/nested.md" | grep -cxF '## 구현 슬라이싱')" "1"
slicing_present "$SLI/nested.md"; rc=$?
check "(b) 백틱4+ 문서의 존재 판정" "$rc" "0"

# (c) 들여쓴 펜스 — 여는 줄이 들여써져도 같은 span 이다.
cat > "$SLI/indent.md" <<'FIXC'
# i

- 목록 안:

    ```
    ## 구현 슬라이싱
    ```

## 구현 슬라이싱

**슬라이스 수**: 1

### 슬라이스 A

**스킬**: implement
**레포**: `o/r`
**선언 파일**: `a.txt`
**선행**: 없음
**절단점**: 머지
FIXC
check "(c) 들여쓴 펜스 안의 표제도 보이지 않는다" \
  "$(defenced "$SLI/indent.md" | grep -cxF '## 구현 슬라이싱')" "1"

# (d) 닫히지 않은 펜스 — 조용한 강등이 아니라 하드 오류(rc=3)다. 이후 전부가
#     「안」으로 읽히므로 선언한 문서가 통치되지 않은 것으로 취급된다.
cat > "$SLI/unclosed.md" <<'FIXD'
# u
```
## 구현 슬라이싱
FIXD
slicing_present "$SLI/unclosed.md"; rc=$?
check "(d) 닫히지 않은 펜스는 하드 오류로 판정된다" "$rc" "3"
if fence_unclosed "$SLI/nested.md"; then
  bad "(d) 대조군" "닫힌 문서를 닫히지 않았다고 판정했다"
else
  ok "(d) 대조군: 닫힌 문서는 하드 오류가 아니다"
fi

# 모호 — 펜스 밖 매치 둘. last-wins 로 조용히 하나를 고르지 않는다.
printf '## 구현 슬라이싱\n\n## 구현 슬라이싱\n' > "$SLI/dup.md"
slicing_present "$SLI/dup.md"; rc=$?
check "펜스 밖 매치 둘은 모호 오류다" "$rc" "2"

# 꼬리 텍스트가 붙은 표제는 선언이 아니다 — 전체줄 정확 일치.
printf '## 구현 슬라이싱 (단일 레포 먼저)\n' > "$SLI/tail.md"
slicing_present "$SLI/tail.md"; rc=$?
check "꼬리 텍스트가 붙은 표제는 선언으로 읽지 않는다" "$rc" "1"

# 3분기 술어.
check "부재 → 미통치" "$(slicing_branch "$SLI/tail.md")" "미통치"
check "필드 완전 → 선언통치" "$(slicing_branch "$SLI/tilde.md")" "선언통치"
sed 's/^\*\*레포\*\*: .*$//' "$SLI/tilde.md" > "$SLI/incomplete.md"
check "필드 불완전 → 선언불완전" "$(slicing_branch "$SLI/incomplete.md" 2>/dev/null)" "선언불완전"

# 필드 접근과 합성 규칙.
check "필드 조회" "$(slice_field "$SLI/tilde.md" A '레포')" '`o/r`'
check "슬라이스 id 열거" "$(slice_ids "$SLI/tilde.md" | tr '\n' ' ')" "A "

# 한 id 가 다른 id 의 앞부분일 때 — `B` 는 앞에 선언된 `B0` 의 블록을 읽지 않는다.
cat > "$SLI/prefix.md" <<'FIXP'
## 구현 슬라이싱

**슬라이스 수**: 2

### 슬라이스 B0 — 입력 먼저

**스킬**: implement
**레포**: `o/r`
**선언 파일**: `b0.txt`
**선행**: 없음
**절단점**: 머지

### 슬라이스 B — 배포

**스킬**: implement
**레포**: `o/r`
**선언 파일**: `b.txt`
**선행**: B0
**절단점**: 머지
FIXP
check "앞부분이 겹치는 id: B 의 필드는 B 블록에서 읽는다" "$(slice_field "$SLI/prefix.md" B '선언 파일')" '`b.txt`'
check "앞부분이 겹치는 id: B 의 선행" "$(slice_field "$SLI/prefix.md" B '선행')" "B0"
check "앞부분이 겹치는 id: B0 는 그대로" "$(slice_field "$SLI/prefix.md" B0 '선언 파일')" '`b0.txt`'
if [ "$(slice_decl_digest "$SLI/prefix.md" B)" != "$(slice_decl_digest "$SLI/prefix.md" B0)" ]; then
  ok "앞부분이 겹치는 id: 두 슬라이스의 선언 다이제스트가 다르다"
else
  bad "앞부분이 겹치는 id" "B 와 B0 의 선언 다이제스트가 같다"
fi

# 선언 뒤에 파이프 버퍼보다 큰 꼬리가 붙은 문서 — pipefail 아래에서 판독기가
# 일찍 끝나 앞 단계를 SIGPIPE 로 죽이면 맞게 읽은 값이 상태 141 로 돌아온다.
{
  printf '## 구현 슬라이싱\n\n**슬라이스 수**: 1\n\n### 슬라이스 A — 하나\n\n'
  printf '**스킬**: implement\n**레포**: `o/r`\n**선언 파일**: `a.txt`\n**선행**: 없음\n**절단점**: 머지\n\n## 뒤 절\n\n'
  awk 'BEGIN { for (i = 0; i < 20000; i++) print "뒤 절 본문 줄 " i " — 파이프 버퍼를 넘기는 꼬리" }'
} > "$SLI/bigtail.md"
bt_out=$(slice_field "$SLI/bigtail.md" A '선언 파일'); bt_rc=$?
check "큰 꼬리 문서: slice_field 가 상태 0 으로 끝난다" "$bt_rc" "0"
check "큰 꼬리 문서: slice_field 가 값을 읽는다" "$bt_out" '`a.txt`'
slicing_body "$SLI/bigtail.md" >/dev/null; bt_rc=$?
check "큰 꼬리 문서: slicing_body 가 상태 0 으로 끝난다" "$bt_rc" "0"
check "큰 꼬리 문서: 꼬리 절은 본문에 들지 않는다" "$(slicing_body "$SLI/bigtail.md" | grep -c '뒤 절 본문' || true)" "0"

# id 바로 뒤에 다중 바이트 글자가 오거나 줄이 id 로 끝나는 헤딩 — macOS awk 가
# 잘라 낸 UTF-8 선두 바이트에서 죽지 않고, `slice_ids` 와 같은 id 로 읽는다.
cat > "$SLI/mbtail.md" <<'FIXM'
## 구현 슬라이싱

**슬라이스 수**: 4

### 슬라이스 C—제목

**선언 파일**: `c.txt`

### 슬라이스 D·E

**선언 파일**: `d.txt`

### 슬라이스 F가

**선언 파일**: `f.txt`

### 슬라이스 G

**선언 파일**: `g.txt`
FIXM
check "다중 바이트 후행 글자: id 열거" "$(slice_ids "$SLI/mbtail.md" | tr '\n' ' ')" "C D F G "
check "다중 바이트 후행 글자: — 뒤" "$(slice_field "$SLI/mbtail.md" C '선언 파일')" '`c.txt`'
check "다중 바이트 후행 글자: · 뒤" "$(slice_field "$SLI/mbtail.md" D '선언 파일')" '`d.txt`'
check "다중 바이트 후행 글자: 한글 뒤" "$(slice_field "$SLI/mbtail.md" F '선언 파일')" '`f.txt`'
check "id 로 끝나는 헤딩" "$(slice_field "$SLI/mbtail.md" G '선언 파일')" '`g.txt`'
check "체크섬은 PR 이상 블록 수에서 파생된다" "$(slicing_pr_count "$SLI/tilde.md")" "1"
sed 's|^\*\*선언 파일\*\*: .*$|**선언 파일**: `x/SKILL.md`|' "$SLI/tilde.md" > "$SLI/skillonly.md"
check "SKILL.md 만 선언해도 필드 검사는 통과한다(README 선언은 설계 판단)" "$(slicing_branch "$SLI/skillonly.md" 2>/dev/null)" "선언통치"
sed 's|^\*\*선언 파일\*\*: .*$|**선언 파일**: `x/SKILL.md`, `README.md`|' "$SLI/tilde.md" > "$SLI/skillreadme.md"
check "SKILL.md + README.md 는 통과한다" "$(slicing_branch "$SLI/skillreadme.md")" "선언통치"

# 커밋 절단점 슬라이스는 체크섬에 세지 않는다.
sed 's/^\*\*절단점\*\*: 머지$/**절단점**: 커밋/' "$SLI/tilde.md" > "$SLI/commitonly.md"
check "커밋 절단점은 PR 이상 블록 수에 들어가지 않는다" "$(slicing_pr_count "$SLI/commitonly.md")" "0"

# `선행`의 `없음` 은 독립성의 적극적 진술이다.
DONE_SAVE="$RUN_DIR/done.txt"; : > "$DONE_SAVE"
if deps_satisfied '없음'; then ok "선행 없음 은 즉시 만족된다"; else bad "선행" "없음 이 거부됐다"; fi
if deps_satisfied '슬라이스 A'; then
  bad "선행" "완료되지 않은 선행이 만족으로 판정됐다"
else
  ok "완료되지 않은 선행은 만족되지 않는다"
fi
printf 'A\n' > "$DONE_SAVE"
if deps_satisfied '슬라이스 A'; then ok "완료된 선행은 만족된다"; else bad "선행" "완료된 선행이 거부됐다"; fi
rm -f "$DONE_SAVE"

# 실물 설계 문서 — 이 변경 자신의 선언이 자기 파서를 통과해야 한다.
SELF_DOC="$repo_root/docs/autopilot-generalization.md"
if [ -f "$SELF_DOC" ]; then
  check "실물 문서: 분기" "$(slicing_branch "$SELF_DOC")" "선언통치"
  check "실물 문서: 체크섬 일치" \
    "$(slicing_body "$SELF_DOC" | sed -n 's/^\*\*슬라이스 수\*\*: //p')" "$(slicing_pr_count "$SELF_DOC")"
fi

# ---------------------------------------------------------------------------
# 18. 다중 레포 실행 — 별칭이 대상 집합의 키다
# ---------------------------------------------------------------------------
# N=1 에서 통과하는 것으로는 아무것도 말하지 못한다. 이 절의 모든 단언은 대상이
# **둘**인 매니페스트 위에서 돌고, 잡는 실패는 「두 번째 레포가 첫 번째 레포의
# 값을 물려받는다」 부류다.
MR_DIR="$WORK/multirepo"; mkdir -p "$MR_DIR"
MR_A="$MR_DIR/alpha"; MR_B="$MR_DIR/beta"
for d in "$MR_A" "$MR_B"; do
  mkdir -p "$d"
  ( cd "$d" && git init -q . && git config user.email t@t && git config user.name t \
      && git commit -q --allow-empty -m init ) >/dev/null 2>&1
done
# Canonicalize. `git rev-parse --path-format=absolute` resolves symlinks, and on
# this platform TMPDIR is one (/var -> /private/var), so the declared value and
# the resolved value differ by a prefix that has nothing to do with the code.
MR_A=$(cd "$MR_A" && pwd -P); MR_B=$(cd "$MR_B" && pwd -P)
MR_DIR=$(cd "$MR_DIR" && pwd -P)
MR_CG_A=$(cd "$MR_A" && git rev-parse --path-format=absolute --git-common-dir)
MR_CG_B=$(cd "$MR_B" && git rev-parse --path-format=absolute --git-common-dir)
MR_MF="$MR_DIR/plan.md"
{
  printf '# m\n<!-- cc-run-manifest v1; run-id=mr; anchor-key=k -->\n\n'
  printf '## 대상\n'
  printf -- '- `target` | 별칭=fe | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=o/alpha | 절단점=머지 | 말단 행위 상한=없음\n' "$MR_A" "$MR_CG_A"
  printf -- '- `target` | 별칭=be | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=trunk | 홈=아니오 | 원격 슬러그=o/beta | 절단점=PR | 말단 행위 상한=3\n' "$MR_B" "$MR_CG_B"
} > "$MR_MF"
MANIFEST="$MR_MF"

check "홈 별칭은 홈=예 인 행이다" "$(home_alias)" "fe"
check "별칭 → 레포 루트 (홈)"     "$(alias_root fe)" "$MR_A"
check "별칭 → 레포 루트 (비홈)"   "$(alias_root be)" "$MR_B"
check "별칭 → 원격 슬러그"        "$(alias_slug be)" "o/beta"
check "슬러그 → 별칭"             "$(alias_for_slug o/beta)" "be"
if alias_for_slug o/gamma >/dev/null 2>&1; then
  bad "미선언 슬러그" "선언되지 않은 슬러그가 별칭으로 해소됐다"
else
  ok "선언되지 않은 슬러그는 별칭으로 해소되지 않는다"
fi
# 베이스 브랜치는 선언값을 쓰고 레포마다 다르다 — 전역 하나면 둘째 레포가
# 첫째의 값을 물려받는다.
check "베이스 브랜치는 별칭별 선언값 (홈)"   "$(base_branch fe)" "main"
check "베이스 브랜치는 별칭별 선언값 (비홈)" "$(base_branch be)" "trunk"

# 계획 행의 `레포` 가 세그먼트의 별칭을 정한다. 백틱은 선언 렌더링의 일부다.
printf 'segA\t`o/alpha`\ta.txt\t없음\nsegB\t`o/beta`\tb.txt\t슬라이스 segA\nsegX\t`o/gamma`\tx.txt\t없음\nsegN\t-\tn.txt\t없음\n' > "$RUN_DIR/plan.tsv"
check "세그먼트 별칭 (홈 레포)"    "$(seg_alias segA)" "fe"
check "세그먼트 별칭 (다른 레포)"  "$(seg_alias segB)" "be"
check "레포 미선언 세그먼트는 빈 별칭" "$(seg_alias segX 2>/dev/null)" ""
check "레포 열이 빈 계획은 홈으로"  "$(seg_alias segN)" "fe"
check "세그먼트 루트가 레포를 따라간다" "$(seg_root segB)" "$MR_B"
check "세그먼트 슬러그가 레포를 따라간다" "$(seg_slug segB)" "o/beta"

# 워크트리 경로가 레포마다 갈린다 — 한 부모 밑에 같은 이름으로 겹치면 두 레포의
# 세그먼트가 서로의 트리를 가져간다.
SLUG_SAVE="$SLUG"; SLUG="mr"
if [ "$(wt_path segA)" != "$(wt_path segB)" ]; then
  ok "워크트리 경로가 레포마다 갈린다"
else
  bad "워크트리 경로" "두 레포의 세그먼트가 같은 경로를 받는다"
fi
case "$(wt_path segB)" in
  "$MR_DIR"/beta*) ok "비홈 세그먼트의 워크트리가 그 레포 옆에 선다" ;;
  *) bad "워크트리 경로" "비홈 세그먼트가 홈 레포 옆에 놓였다: $(wt_path segB)" ;;
esac
# 미선언 별칭에는 워크트리를 만들지 않는다. 이 거부가 없으면 실패가 조용한
# 워크트리 누출로 나타난다 — 어떤 대상에도 귀속되지 않아 철거되지도 않는다.
if wt_create segX seg/mr-segX >/dev/null 2>&1; then
  bad "미선언 별칭" "선언되지 않은 레포에 워크트리를 만들었다"
else
  ok "미선언 별칭에는 워크트리를 만들지 않는다"
fi
SLUG="$SLUG_SAVE"
rm -f "$RUN_DIR/plan.tsv"

# stash 는 명시적 cwd 로 읽는다. 비레포 cwd 에서 전후가 모두 `none` 이면
# 가드가 공허하게 통과한다 — 정확히 잡아야 할 상황에서 성공을 보고한다.
check "stash_ref 는 대상 레포에서 읽는다" "$(stash_ref "$MR_A")" "none"
check "stash_ref 는 비레포 경로에서 none" "$(stash_ref "$MR_DIR/nope")" "none"
if sed -n '/^stash_ref()/,/^}/p' "$DRIVER" | grep_all_q 'cd "\$root"'; then
  ok "stash_ref 가 명시적 cwd 를 쓴다"
else
  bad "stash_ref" "상속 cwd 로 읽는다 — 비레포에서 가드가 공허하게 통과한다"
fi
if sed -n '/^stash_attribution_check()/,/^}/p' "$DRIVER" | grep_all_q 'cd "\$root"'; then
  ok "귀속 검사가 명시적 cwd 를 쓴다"
else
  bad "귀속 검사" "상속 cwd 로 stash 목록을 읽는다"
fi

# 모든 `gh` 호출이 `-R` 을 지나가는가. 주석은 먼저 걷어낸다 — 드라이버가 옛 형태를
# 설명하는 주석을 정당하게 담고, 자기 근거를 적발하는 검사는 근거를 지우라는 압력이 된다.
BARE_GH=$(sed 's/#.*//' "$DRIVER" | grep -nE '(^|[^_[:alnum:]])gh[[:space:]]+(pr|api|issue|repo)\b' | grep -v 'gh -R' || true)
if [ -z "$BARE_GH" ]; then
  ok "모든 gh 호출이 -R 을 지나간다"
else
  bad "gh -R" "cwd 상속 호출이 남았다: $(printf '%s' "$BARE_GH" | awk 'NR<=3' | tr '\n' ' ')"
fi
if sed -n '/^gh_q()/,/^}/p' "$DRIVER" | grep_all_q '2>"\$errf"'; then
  ok "gh_q 가 stderr 를 캡처한다"
else
  bad "gh_q" "stderr 를 버린다 — 비레포 오류가 빈 PR 번호로 삼켜진다"
fi
if sed -n '/^merge_gate()/,/^}/p' "$DRIVER" | grep_all_q 'GH_STDERR'; then
  ok "머지 게이트의 park 사유가 캡처한 stderr 를 싣는다"
else
  bad "merge_gate" "원인을 버리고 park 한다"
fi
# 술어는 세그먼트의 레포에서 평가돼야 한다. 홈에서 평가하면 홈이 아닌 레포의
# 모든 세그먼트가 만들어진 적 없는 브랜치를 조회당해 공허한 성공으로 떨어진다.
if sed -n '/^predicate_implement()/,/^}/p' "$DRIVER" | grep_all_q 'seg_root'; then
  ok "구현 술어가 세그먼트의 레포에서 평가된다"
else
  bad "predicate_implement" "홈 레포에서 평가된다 — N>1 에서 전부 공허한 성공"
fi

MANIFEST=""

# ---------------------------------------------------------------------------
# 19. S9 apply — 네 처분이 두 프로브에서 갈린다
# ---------------------------------------------------------------------------
# exit 2 는 apply 전후로 반대를 뜻하므로(전=변경 대기, 후=여전히 대기) 양쪽을
# 재고, 네 조합이 네 처분에 1:1 로 대응하는지 본다. 여기서 잡는 실패는
# 「실행했는데 결과를 모른다」가 조용히 성공으로 읽히는 것이다.
AP_DIR="$WORK/apply"; mkdir -p "$AP_DIR"
AP_REPO="$AP_DIR/repo"
mkdir -p "$AP_REPO"
( cd "$AP_REPO" && git init -q . && git config user.email t@t && git config user.name t \
    && git commit -q --allow-empty -m init ) >/dev/null 2>&1
AP_REPO=$(cd "$AP_REPO" && pwd -P); AP_DIR=$(cd "$AP_DIR" && pwd -P)
AP_CG=$(cd "$AP_REPO" && git rev-parse --path-format=absolute --git-common-dir)
AP_SHA=$(cd "$AP_REPO" && git rev-parse HEAD)
AP_ST="$AP_DIR/state"; AP_CNT="$AP_DIR/ran"

ap_manifest() {   # ap_manifest <적용명령> <적용주체>
  {
    printf '# a\n<!-- cc-run-manifest v1; run-id=ap; anchor-key=k -->\n\n'
    printf '## 대상\n'
    printf -- '- `target` | 별칭=only | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=o/repo | 절단점=배포 | 말단 행위 상한=없음\n\n' "$AP_REPO" "$AP_CG"
    printf '## 요소\n**적용 지점**: %s\n**적용 프로브**: %s\n**적용 주체**: %s\n' \
      "$1" "sh -c 'exit \$(cat $AP_ST)'" "$2"
  } > "$AP_DIR/plan.md"
  MANIFEST="$AP_DIR/plan.md"
}

AP_DOC_SAVE="${DOC:-}"; DOC=""
AP_LEDGER_SAVE="$LEDGER"; LEDGER="$AP_DIR/ledger.md"
AP_BASE_SAVE="$BASE"; BASE="$AP_DIR/base"; mkdir -p "$BASE/docs"
AP_SLUG_SAVE="$SLUG"; SLUG="ap"
printf 'segA\t`o/repo`\ta.txt\t없음\n' > "$RUN_DIR/plan.tsv"
grant_field() { printf '배포'; }        # 이 절에서만 배포까지 인가
MERGE_COMMIT="$AP_SHA"

# (0) 선언이 없으면 스테이지 자체가 없다 — 빈 명령에 대해 아무 일도 하지 않는다.
ap_manifest "(없음)" "파이프라인"
: > "$LEDGER"; : > "$AP_CNT"
if apply_stage segA && [ ! -s "$AP_CNT" ] && [ ! -s "$LEDGER" ]; then
  ok "적용 선언이 없으면 S9 는 아무것도 하지 않는다"
else
  bad "S9 부재" "선언이 없는데 스테이지가 돌았다"
fi

# (1) 적용 주체가 사람 — 인계다. 명령은 축자로 보고되고 실행되지 않는다.
ap_manifest "touch $AP_DIR/SHOULD_NOT_EXIST" "사람"
: > "$LEDGER"; printf '2\n' > "$AP_ST"
apply_stage segA
if [ ! -e "$AP_DIR/SHOULD_NOT_EXIST" ]; then
  ok "적용 주체가 사람이면 파이프라인은 명령을 실행하지 않는다"
else
  bad "인계" "사람 인계인데 드라이버가 실행했다"
fi
if grep -q '적용 인계' "$(report_path)" 2>/dev/null; then
  ok "인계 명령이 아침 보고서에 축자로 실린다"
else
  bad "인계" "보고서에 인계가 없다"
fi

# (2) 사전 프로브 0 — 적용할 변경이 없으므로 명령을 아예 돌리지 않는다.
ap_manifest "sh -c 'echo x >> $AP_CNT'" "파이프라인"
: > "$LEDGER"; : > "$AP_CNT"; printf '0\n' > "$AP_ST"
if apply_stage segA && [ ! -s "$AP_CNT" ]; then
  ok "사전 프로브 0: apply 를 건너뛴다"
else
  bad "사전 0" "변경이 없는데 apply 를 실행했다"
fi

# (3) 사전 프로브 1 — 프로브 자체의 실패다. 아무것도 건드리기 전에 거부한다.
: > "$LEDGER"; : > "$AP_CNT"; printf '1\n' > "$AP_ST"
if apply_stage segA; then
  bad "사전 1" "프로브가 실패했는데 성공을 돌려줬다"
else
  ok "사전 프로브 1: 거부한다"
fi
if [ ! -s "$AP_CNT" ]; then
  ok "사전 프로브 1: 아무것도 건드리기 전에 거부한다"
else
  bad "사전 1" "프로브 실패인데 apply 가 실행됐다"
fi

# (3b) 대응 행이 없으면 「불필요=0」 만 정의된다 — 사전 2 는 「필요」 가 아니라
# 사전 실패이고, 명령은 돌지 않으며, 마지막 segment 행이 그 park 를 말한다.
ap_manifest "sh -c 'echo x >> $AP_CNT'" "파이프라인"
check "대응 행이 없으면 판독기는 불필요 0 과 정의되지 않은 필요를 낸다" \
  "$(apply_probe_codes "$(apply_probe_cmd segA)")" "0 -"
: > "$LEDGER"; : > "$AP_CNT"; printf '2\n' > "$AP_ST"
if apply_stage segA; then
  bad "대응 행 없음 사전 2" "정의되지 않은 필요 코드가 적용으로 읽혔다"
else
  ok "대응 행 없음: 사전 2 는 사전 실패로 거부된다"
fi
check "대응 행 없음: 사전 실패에서 명령은 돌지 않는다" "$(grep -c . "$AP_CNT")" "0"
check "대응 행 없음: 마지막 segment 행이 park 적용=사전 실패 다" \
  "$( { grep -F '`segment`' "$LEDGER" || true; } | tail -1 | grep -c '상태=park | 적용=사전 실패' || true)" "1"
check "대응 행 없음: 사전 실패 사유가 대응 행 부재를 말한다" \
  "$( { grep -c '적용 프로브 코드 행이 없어 필요 코드가 정의되지 않았다' "$LEDGER" || true; } )" "1"
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

ap_manifest_codes() {   # ap_manifest_codes <적용명령> <불필요> <필요>
  ap_manifest "$1" "파이프라인"
  printf -- '\n## 인가\n- `적용 프로브 코드` | 불필요=%s | 필요=%s | 프로브 sha256=%s\n' "$2" "$3" \
    "$(apply_probe_sha "$(apply_probe_cmd segA)")" >> "$MANIFEST"
}

# (4) 사전 「필요」 → 사후 「불필요」 — 수렴. 유일한 성공이다.
ap_manifest_codes "sh -c 'echo x >> $AP_CNT; echo 0 > $AP_ST'" 0 21
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
if apply_stage segA && [ "$(grep -c . "$AP_CNT")" = "1" ]; then
  ok "사전 21 → 사후 0: 수렴, apply 1회 실행"
else
  bad "수렴" "사전 21 → 사후 0 이 성공으로 판정되지 않았다"
fi
if grep -q '종단 부류=정상 완료' "$LEDGER"; then
  ok "수렴이 정상 완료로 기록된다"
else
  bad "수렴 기록" "정상 완료 행이 없다"
fi

# (5) 사전 21 → 명령 exit 1 → 사후 21 — 적용 불명. 재시도 0회, 워크트리 보존, 사람
# 대조 표시. 명령이 실패했으니 대상 결함 신호(exit 0 인데 사후가 「필요」)가 아니고,
# 선언된 반경 정지가 그대로 선다.
ap_manifest_codes "sh -c 'echo x >> $AP_CNT; exit 1'" 0 21
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
if apply_stage segA; then
  bad "적용 불명" "사후에도 변경이 남았는데 성공을 돌려줬다"
else
  ok "사전 21 → 사후 21: 적용 불명으로 실패를 돌려준다"
fi
check "적용 불명에도 재시도는 0회 (apply 1회 실행)" "$(grep -c . "$AP_CNT")" "1"
check "적용 불명: 마지막 segment 행이 park 적용=불명 이다" \
  "$( { grep -F '`segment`' "$LEDGER" || true; } | tail -1 | grep -c '상태=park | 적용=불명' || true)" "1"
if grep -q '종단 부류=적용 불명' "$LEDGER"; then
  ok "적용 불명이 자기 종단 부류로 기록된다"
else
  bad "적용 불명" "게이트 park 아래 묻혔다 — 가장 무거운 결과가 가장 흔한 토큰을 쓴다"
fi
AP_WT="$(apply_worktree segA)"
if [ -d "$AP_WT" ]; then
  ok "실패한 apply 의 워크트리는 보존된다"
else
  bad "워크트리 보존" "절반 적용된 상태의 유일한 재현본을 지웠다"
fi
if grep -q '사람 대조 필요' "$(report_path)" 2>/dev/null; then
  ok "적용 불명이 아침 보고서에 사람 대조 필요로 표시된다"
else
  bad "보고서" "적용 불명이 표시되지 않았다"
fi
check "park 이 선언된 폭발 반경을 싣는다" \
  "$(grep -c "폭발 반경 '레포'" "$LEDGER")" "1"
check "명령이 실패한 적용 불명에는 고칠 곳이 없다" "$( { grep -c '고칠 곳=' "$LEDGER" || true; } )" "0"
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

# (5e) 사전 21 → 명령 exit 0 → 사후 21 — 대상 결함. 명령은 끝났다고 하는데 대상은
# 아무것도 바뀌지 않았다고 말한다. 반경이 `런` 이 아니고 다른 레포가 기대지 않으면
# 반경 정지 대신 반환 코드 3 으로 그 대상의 적용만 멈추고, park 행이 게이트 판정
# 세 필드를 싣는다. 같은 대상의 다음 적용은 명령 전에 act 스코프로 막힌다.
ap_manifest_codes "sh -c 'echo x >> $AP_CNT'" 0 21
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
RUN_HALTED=0; rm -f "$RUN_DIR/halted-repo.txt" "$RUN_DIR/halted-segments.txt"
ap_rc=0; apply_stage segA || ap_rc=$?
check "대상 결함: 반환 코드 3 을 돌려준다" "$ap_rc" "3"
check "대상 결함: 명령은 한 번 돈다" "$(grep -c . "$AP_CNT")" "1"
check "대상 결함: segment park 행이 판정 세 필드와 대상 별칭을 싣는다" \
  "$( { grep -F '`segment`' "$LEDGER" || true; } | tail -1 \
      | grep -c '상태=park | 적용=불명 .*| 고칠 곳=대상 레포 | 판정 주체=게이트 | 판정 신호=종료 코드·사후 프로브 불일치 | 대상=only' || true)" "1"
check "대상 결함: park 의 blocked 행이 12번째 인자로 판정 세 필드를 싣는다" \
  "$( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1 \
      | grep -c '스코프=act | 원인=불명 .*| 고칠 곳=대상 레포 | 판정 주체=게이트 | 판정 신호=종료 코드·사후 프로브 불일치' || true)" "1"
check "대상 결함: 런 스코프 막힘이 없다" "$( { grep -F '`blocked`' "$LEDGER" | grep -c '스코프=run' || true; } )" "0"
check "대상 결함: 반경 정지를 기록하지 않는다" \
  "$( [ -e "$RUN_DIR/halted-repo.txt" ] || [ -e "$RUN_DIR/halted-segments.txt" ] || [ "$RUN_HALTED" = 1 ] && echo 있다 || echo 없다 )" "없다"
check "대상 결함: 정지 술어가 그 세그먼트를 낸다" "$(apply_target_stopped only)" "segA"
: > "$AP_CNT"
ap_rc=0; apply_stage segA || ap_rc=$?
check "대상 정지: 같은 대상의 다음 적용도 반환 코드 3" "$ap_rc" "3"
check "대상 정지: 명령 전에 막혀 명령이 돌지 않는다" "$(grep -c . "$AP_CNT")" "0"
check "대상 정지: act 스코프 대상 적용 정지 막힘을 쓴다" \
  "$( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1 \
      | grep -c '대상=only | 세그먼트=segA | 스코프=act | 원인=막힘 | 사유=대상 적용 정지 only' || true)" "1"
ledger_row 'segment' 'id=segA' '상태=완료' '적용=정산'
if apply_target_stopped only >/dev/null; then
  bad "대상 정지 풀림" "완료 행 뒤에도 정지가 남았다"
else
  ok "대상 정지: 그 세그먼트의 완료 행이 정지를 푼다"
fi
check "드라이버 호출자: 반환 코드 3 은 세그먼트 반환 5 로 옮겨진다" \
  "$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep -cF '[ "$arc" = "3" ] && return 5')" "1"
check "드라이버 걷기: 반환 5 는 landed 가 아니라 parked 로 센다" \
  "$(awk '/^      5\) # A target stop/{f=1} f && /parked=\$\(\(parked \+ 1\)\) ;;/{print "parked"; exit} f && /landed=/{print "landed"; exit}' "$DRIVER")" "parked"
check "대상 결함: 반경 런이면 대상만 멈추지 않는다" "$(apply_target_only_stop segA 런 && echo 대상만 || echo 반경)" "반경"
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

# (5f) 반경 `런` 이 선언된 대상 결함 — 반경 정지가 이긴다. 대상 정지 없이 예전처럼
# 반환 1 로 반경 정지에 넘기고, park 행에 고칠 곳을 싣지 않는다.
eval "ap_field_orig() $(declare -f apply_field | sed '1d')"
apply_field() { if [ "$2" = '폭발 반경' ]; then printf '런'; else ap_field_orig "$@"; fi; }
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
ap_rc=0; apply_stage segA || ap_rc=$?
check "반경 런 대상 결함: 반경 정지(반환 1)로 간다" "$ap_rc" "1"
check "반경 런 대상 결함: park 이 반경 런을 싣는다" "$(grep -c "폭발 반경 '런'" "$LEDGER")" "1"
check "반경 런 대상 결함: 고칠 곳 필드가 없다" "$( { grep -c '고칠 곳=' "$LEDGER" || true; } )" "0"
eval "apply_field() $(declare -f ap_field_orig | sed '1d')"
unset -f ap_field_orig
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

# (5b) 처분 함수는 대응을 인자로 받는 순수 함수다. 기본 0/2 에서 옛 처분과 같고,
# 다른 대응에서는 「불필요」·「필요」 코드로만 가른다. 사후 프로브도 같은 대응으로 읽는다.
ap_disp() {   # ap_disp <기대> <인자>...
  local want="$1"; shift
  check "apply_disposition $*" "$(apply_disposition "$@")" "$want"
}
ap_disp 건너뜀 0 - 0
ap_disp '사전 실패' 0 - 2
ap_disp '사전 실패' 0 - 21
ap_disp 건너뜀 0 2 0
ap_disp '적용 불명' 0 2 2
ap_disp 수렴 0 2 2 0 0
ap_disp '적용 불명' 0 2 2 0 2
ap_disp '적용 불명' 0 2 2 1 0
ap_disp '사전 실패' 0 2 1
ap_disp '사전 실패' 0 2 21
ap_disp '적용 불명' 0 21 21
ap_disp 수렴 0 21 21 0 0
ap_disp '적용 불명' 0 21 21 0 21
ap_disp '사전 실패' 0 21 2
ap_disp '사전 실패' 0 21 3
ap_disp 건너뜀 3 21 3
ap_disp 수렴 3 21 21 0 3
ap_disp '적용 불명' 3 21 21 0 0

# (5c) 「필요=21」 을 얼린 매니페스트 — 사전 21 은 적용 필요이고 사전 21·명령 0·사후 0 은
# 수렴이다. 대응 밖의 코드는 사전 실패이며 그 문면에 실제 코드와 대응이 실린다.
ap_manifest_codes "sh -c 'echo x >> $AP_CNT; echo 0 > $AP_ST'" 0 21
check "픽스처의 대응 행이 이 프로브에 묶였다 (아래가 공허하지 않다)" "$(apply_probe_codes "$(apply_probe_cmd segA)")" "0 21"
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
if apply_stage segA && [ "$(grep -c . "$AP_CNT")" = "1" ]; then
  ok "필요=21: 사전 21 → 사후 0 이 수렴하고 apply 가 1회 돈다"
else
  bad "필요=21 수렴" "사전 21 이 적용 필요로 읽히지 않았다"
fi
check "필요=21 수렴 행이 실제 코드와 대응을 싣는다" \
  "$( { grep -c '관측=사전 21 → 사후 0 (대응 불필요=0·필요=21), 수렴' "$LEDGER" || true; } )" "1"
: > "$LEDGER"; : > "$AP_CNT"; printf '3\n' > "$AP_ST"
if apply_stage segA; then
  bad "필요=21 사전 3" "대응 밖 코드가 성공으로 읽혔다"
else
  ok "필요=21: 사전 3 은 사전 실패로 거부된다"
fi
check "필요=21: 사전 실패에서 명령은 돌지 않는다" "$(grep -c . "$AP_CNT")" "0"
check "사전 실패 문면이 실제 코드와 대응을 싣는다" \
  "$( { grep -c 'exit 3, 대응 불필요=0·필요=21' "$LEDGER" || true; } )" "1"
: > "$LEDGER"; : > "$AP_CNT"; printf '2\n' > "$AP_ST"
if apply_stage segA; then
  bad "필요=21 사전 2" "대응 밖이 된 기본 「필요」 코드가 적용으로 읽혔다"
else
  ok "필요=21: 사전 2 는 대응 밖이라 사전 실패다"
fi
: > "$LEDGER"; : > "$AP_CNT"; printf '0\n' > "$AP_ST"
apply_stage segA
check "건너뜀 문면이 실제 코드와 대응을 싣는다" \
  "$( { grep -c '관측=사전 프로브 0 (대응 불필요=0·필요=21) — 적용할 변경 없음' "$LEDGER" || true; } )" "1"

# (5d) 해시 불일치 — 매니페스트 프로브 A 에 얼린 뒤집힌 대응(불필요=21·필요=0)이 있고
# 설계 문서 슬라이스가 프로브 B 를 선언하면, 대응 행이 없는 것으로 떨어지지 않고 사전
# 프로브 전에 park 한다. 행이 없는 것으로 읽으면 사전 0 이 「필요」 가 아니라 건너뜀이
# 되고, 사전 21 은 「불필요」 코드인데 사전 실패로 거부된다. 같은 행에 프로브 A 가 돌면
# 대응대로 처분된다.
ap_manifest_codes "sh -c 'echo x >> $AP_CNT; echo 21 > $AP_ST'" 21 0
AP_SHA_A=$(apply_probe_sha "$(apply_probe_cmd segA)")
AP_PROBE_B="touch $AP_DIR/probe-b-ran; exit 0"
AP_SHA_B=$(apply_probe_sha "$AP_PROBE_B")
AP_SLICE_DOC="$AP_DIR/slice-doc.md"
printf '# 픽스처\n\n## 구현 슬라이싱\n\n### 슬라이스 segA — 적용\n\n**스킬**: implement\n**레포**: o/repo\n**선언 파일**: `a.txt`\n**선행**: 없음\n**적용 프로브**: `%s`\n' \
  "$AP_PROBE_B" > "$AP_SLICE_DOC"
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )
DOC="$AP_SLICE_DOC"
check "슬라이스 선언이 실행 프로브를 B 로 바꾼다 (아래가 공허하지 않다)" "$(apply_probe_cmd segA)" "$AP_PROBE_B"
apc_rc=0; apc_out=$(apply_probe_codes "$(apply_probe_cmd segA)") || apc_rc=$?
check "해시 불일치에서 판독기는 상태 2 와 두 해시를 낸다" "$apc_rc/$apc_out" "2/$AP_SHA_A $AP_SHA_B"
: > "$LEDGER"; : > "$AP_CNT"; rm -f "$AP_DIR/probe-b-ran"; printf '0\n' > "$AP_ST"
if apply_stage segA; then
  bad "해시 불일치" "얼린 행과 다른 프로브인데 처분이 났다"
else
  ok "해시 불일치: 구동기가 적용을 거부한다"
fi
case "$( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1 )" in
  *"$AP_SHA_A"*"$AP_SHA_B"*"사전 프로브도 apply 도 실행하지 않는다"*) ok "해시 불일치 park 사유가 두 해시를 싣는다" ;;
  *) bad "해시 불일치 park" "$( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1 )" ;;
esac
check "해시 불일치: 사전 프로브가 돌지 않는다" "$( [ -e "$AP_DIR/probe-b-ran" ] && echo 돌았다 || echo 안돌았다 )" "안돌았다"
check "해시 불일치: 적용 명령이 돌지 않는다" "$(grep -c . "$AP_CNT")" "0"
check "해시 불일치: 적용 준비 행이 없다" "$( { grep -c '상태=적용 준비' "$LEDGER" || true; } )" "0"
check "해시 불일치: 적용 워크트리를 만들지 않는다" "$( [ -e "$AP_WT" ] && echo 있다 || echo 없다 )" "없다"
check "해시 불일치: 건너뜀·정상 완료 행이 없다" "$( { grep -c '종단 부류=정상 완료' "$LEDGER" || true; } )" "0"
DOC=""
: > "$LEDGER"; : > "$AP_CNT"; printf '21\n' > "$AP_ST"
if apply_stage segA && [ ! -s "$AP_CNT" ]; then
  ok "불필요=21·필요=0: 프로브 A 의 사전 21 은 건너뜀이고 명령이 돌지 않는다"
else
  bad "뒤집힌 대응 건너뜀" "사전 21 이 「불필요」 로 읽히지 않았다"
fi
: > "$LEDGER"; : > "$AP_CNT"; printf '0\n' > "$AP_ST"
if apply_stage segA && [ "$(grep -c . "$AP_CNT")" = "1" ]; then
  ok "불필요=21·필요=0: 프로브 A 의 사전 0 은 적용 필요이고 명령이 1회 돈다"
else
  bad "뒤집힌 대응 수렴" "사전 0 이 「필요」 로 읽히지 않았다"
fi

# (5g) 프로브의 런 정보와 HEAD 보장 — 프로브는 머지 커밋이 HEAD 인 워크트리에서만
# 돌고 CC_APPLY_RUN_ID·CC_APPLY_SEGMENT·CC_APPLY_MERGE_COMMIT 을 받으며, 적용 명령은
# 그 셋을 받지 않는다. HEAD 가 머지 커밋이 아니면 프로브를 돌리지 않고 관측에
# 「HEAD 불일치」 를 적는다.
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )
AP_ALT="$AP_DIR/alt-wt"
( cd "$AP_REPO" && git worktree add -q --detach "$AP_ALT" "$AP_SHA" >/dev/null 2>&1 ) \
  && ( cd "$AP_ALT" && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m moved ) >/dev/null 2>&1
AP_SHA2=$(cd "$AP_ALT" && git rev-parse HEAD)
check "HEAD 표본: 다른 커밋의 워크트리가 있다 (아래가 공허하지 않다)" "$( [ "$AP_SHA2" != "$AP_SHA" ] && echo 다름 || echo 같음 )" "다름"
check "apply_probe_head_ok: 맞으면 전체 이름을 찍는다" "$(apply_probe_head_ok "$AP_REPO" "$AP_SHA")" "$AP_SHA"
check "apply_probe_head_ok: 짧은 이름도 전체 이름으로 푼다" "$(apply_probe_head_ok "$AP_REPO" "$(printf '%s' "$AP_SHA" | cut -c1-12)")" "$AP_SHA"
ho_rc=0; ho_out=$(apply_probe_head_ok "$AP_ALT" "$AP_SHA") || ho_rc=$?
check "apply_probe_head_ok: HEAD 가 다르면 1 이고 찍지 않는다" "$ho_rc/$ho_out" "1/"
ho_rc=0; ho_out=$(apply_probe_head_ok "$AP_REPO" "0123456789abcdef0123456789abcdef01234567") || ho_rc=$?
check "apply_probe_head_ok: 풀리지 않는 커밋이면 1" "$ho_rc/$ho_out" "1/"
ho_rc=0; apply_probe_head_ok "$AP_REPO" "" >/dev/null || ho_rc=$?
check "apply_probe_head_ok: 머지 커밋이 비면 1" "$ho_rc" "1"
ho_rc=0; apply_probe_head_ok "$AP_DIR/no-such-wt" "$AP_SHA" >/dev/null || ho_rc=$?
check "apply_probe_head_ok: 워크트리가 없으면 1" "$ho_rc" "1"
( cd "$AP_REPO" && git worktree remove --force "$AP_ALT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

ap_manifest_probe() {   # ap_manifest_probe <적용명령> <프로브> <불필요> <필요>
  {
    printf '# a\n<!-- cc-run-manifest v1; run-id=ap; anchor-key=k -->\n\n'
    printf '## 대상\n'
    printf -- '- `target` | 별칭=only | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=o/repo | 절단점=배포 | 말단 행위 상한=없음\n\n' "$AP_REPO" "$AP_CG"
    printf '## 요소\n**적용 지점**: %s\n**적용 프로브**: %s\n**적용 주체**: 파이프라인\n' "$1" "$2"
  } > "$AP_DIR/plan.md"
  MANIFEST="$AP_DIR/plan.md"
  printf -- '\n## 인가\n- `적용 프로브 코드` | 불필요=%s | 필요=%s | 프로브 sha256=%s\n' "$3" "$4" \
    "$(apply_probe_sha "$(apply_probe_cmd segA)")" >> "$MANIFEST"
}
AP_RUNID_SAVE="${RUN_ID:-}"; RUN_ID="ap-env-run"
AP_ENV="$AP_DIR/probe-env"; AP_CMDENV="$AP_DIR/cmd-env"
ap_manifest_probe "sh -c 'env > $AP_CMDENV; echo 0 > $AP_ST'" \
  "printf '%s:%s:%s:%s\n' \"\$CC_APPLY_RUN_ID\" \"\$CC_APPLY_SEGMENT\" \"\$CC_APPLY_MERGE_COMMIT\" \"\$(git rev-parse HEAD)\" >> $AP_ENV; exit \$(cat $AP_ST)" 0 21
check "런 정보 픽스처의 대응 행이 이 프로브에 묶였다 (아래가 공허하지 않다)" "$(apply_probe_codes "$(apply_probe_cmd segA)")" "0 21"
: > "$LEDGER"; : > "$AP_ENV"; rm -f "$AP_CMDENV"; printf '21\n' > "$AP_ST"
if apply_stage segA; then ok "런 정보: 사전 21 → 사후 0 이 수렴한다"; else bad "런 정보 수렴" "수렴하지 않았다"; fi
check "런 정보: 사전·사후 프로브가 세 변수와 HEAD 를 받는다" \
  "$(cat "$AP_ENV")" "ap-env-run:segA:$AP_SHA:$AP_SHA
ap-env-run:segA:$AP_SHA:$AP_SHA"
check "런 정보: 적용 명령은 세 변수를 받지 않는다" \
  "$( { grep -c '^CC_APPLY_' "$AP_CMDENV" || true; } )" "0"

# 이미 있는 워크트리의 HEAD 가 머지 커밋이 아니면 사전 프로브가 돌지 않고 사전 실패다.
AP_WT="$(apply_worktree segA)"
( cd "$AP_REPO" && git worktree add -q --detach "$AP_WT" "$AP_SHA" >/dev/null 2>&1 ) \
  && ( cd "$AP_WT" && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m drift ) >/dev/null 2>&1
check "재사용 워크트리의 HEAD 가 머지 커밋과 다르다 (아래가 공허하지 않다)" \
  "$( [ "$(cd "$AP_WT" && git rev-parse HEAD)" != "$AP_SHA" ] && echo 다름 || echo 같음 )" "다름"
: > "$LEDGER"; : > "$AP_ENV"; rm -f "$AP_CMDENV"; printf '21\n' > "$AP_ST"
if apply_stage segA; then bad "HEAD 불일치 재사용" "어긋난 워크트리에서 처분이 났다"; else ok "HEAD 불일치 재사용: 적용을 거부한다"; fi
check "HEAD 불일치 재사용: 프로브가 돌지 않는다" "$(grep -c . "$AP_ENV")" "0"
check "HEAD 불일치 재사용: 적용 명령이 돌지 않는다" "$( [ -e "$AP_CMDENV" ] && echo 돌았다 || echo 안돌았다 )" "안돌았다"
check "HEAD 불일치 재사용: 마지막 segment 행이 park 적용=사전 실패 다" \
  "$( { grep -F '`segment`' "$LEDGER" || true; } | tail -1 | grep -c '상태=park | 적용=사전 실패' || true)" "1"
check "HEAD 불일치 재사용: 관측이 HEAD 불일치를 적는다" "$( { grep -c 'HEAD 불일치' "$LEDGER" || true; } )" "1"
( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )

# 명령이 HEAD 를 옮기면 사후 프로브가 돌지 않고 적용 불명이며 관측이 HEAD 불일치를 적는다.
ap_manifest_probe "git -c user.email=t@t -c user.name=t commit -q --allow-empty -m moved; echo 0 > $AP_ST" \
  "printf '%s\n' \"\$CC_APPLY_SEGMENT\" >> $AP_ENV; exit \$(cat $AP_ST)" 0 21
: > "$LEDGER"; : > "$AP_ENV"; printf '21\n' > "$AP_ST"
ap_rc=0; apply_stage segA || ap_rc=$?
check "HEAD 이동 명령: 적용 불명으로 반경 정지에 넘긴다" "$ap_rc" "1"
check "HEAD 이동 명령: 사후 프로브가 돌지 않는다 (사전 한 번만)" "$(grep -c . "$AP_ENV")" "1"
check "HEAD 이동 명령: 종단 부류 적용 불명 행이 HEAD 불일치를 적는다" \
  "$( { grep '종단 부류=적용 불명' "$LEDGER" | grep -c 'HEAD 불일치' || true; } )" "1"
RUN_HALTED=0; rm -f "$RUN_DIR/halted-repo.txt" "$RUN_DIR/halted-segments.txt"; APPLY_PARKED_RADIUS=""
AP_WT="$(apply_worktree segA)"
[ -d "$AP_WT" ] && ( cd "$AP_REPO" && git worktree remove --force "$AP_WT" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1 )
RUN_ID="$AP_RUNID_SAVE"

# (5h) 런 묶임 판정 — 원천 매니페스트의 프로브 문자열에 런 id 토큰이 16진 글자가
# 아닌 경계 사이에 있으면 묶였다. 두 문법을 받고, 주체가 사람이거나 프로브가 없으면
# 묶이지 않는다. 묶인 프로브는 대응 행이 온전해도 재질문 대상이다.
ap_bound() {   # ap_bound <프로브> <주체> — 토큰 또는 「아님」
  {
    printf '# a\n<!-- cc-run-manifest v1; run-id=ap; anchor-key=k -->\n\n## 요소\n'
    printf '**적용 지점**: make deploy\n**적용 프로브**: %s\n**적용 주체**: %s\n' "$1" "$2"
  } > "$AP_DIR/bound.md"
  MANIFEST="$AP_DIR/bound.md" apply_probe_run_bound || printf '아님'
}
check "런 묶임: 백틱 꼴 프로브 경로의 8-8 토큰" \
  "$(ap_bound '`bash /t/docs/pipeline-deploy/20261112-ab8884f1-probe.sh`' 파이프라인)" "20261112-ab8884f1"
check "런 묶임: 날짜 꼴 토큰" "$(ap_bound 'bash /t/2026-11-12-0bd7f01a/probe.sh' 파이프라인)" "2026-11-12-0bd7f01a"
check "런 묶임: 문자열 끝의 토큰" "$(ap_bound 'check-run 20261113-bd6cfe75' 파이프라인)" "20261113-bd6cfe75"
check "런 묶임: 문자열 시작의 토큰" "$(ap_bound '20261113-bd6cfe75.sh' 파이프라인)" "20261113-bd6cfe75"
check "런 묶임: 앞에 16진 글자가 붙으면 아니다" "$(ap_bound 'x a20261113-bd6cfe75' 파이프라인)" "아님"
check "런 묶임: 뒤에 16진 글자가 붙으면 아니다" "$(ap_bound 'x 20261113-bd6cfe75c' 파이프라인)" "아님"
check "런 묶임: 붙은 토큰 뒤의 경계 토큰은 잡는다" "$(ap_bound 'a20261113-bd6cfe75 /20261114-0000abcd/' 파이프라인)" "20261114-0000abcd"
check "런 묶임: 토큰이 없으면 아니다" "$(ap_bound 'make probe' 파이프라인)" "아님"
check "런 묶임: 주체가 사람이면 아니다" "$(ap_bound 'bash 20261112-ab8884f1-probe.sh' 사람)" "아님"
check "런 묶임: 프로브가 (없음) 이면 아니다" "$(ap_bound '(없음)' 파이프라인)" "아님"
ap_bound 'bash 20261112-ab8884f1-probe.sh' 파이프라인 >/dev/null
printf -- '\n## 인가\n- `적용 프로브 코드` | 불필요=0 | 필요=21 | 프로브 sha256=%s\n' \
  "$(apply_probe_sha 'bash 20261112-ab8884f1-probe.sh')" >> "$AP_DIR/bound.md"
check "런 묶임: 온전한 대응 행이 있어도 재질문 대상이다" \
  "$(MANIFEST="$AP_DIR/bound.md" apply_code_row_reask && echo 재질문 || echo 이어받음)" "재질문"
ap_bound 'make probe' 파이프라인 >/dev/null
printf -- '\n## 인가\n- `적용 프로브 코드` | 불필요=0 | 필요=21 | 프로브 sha256=%s\n' \
  "$(apply_probe_sha 'make probe')" >> "$AP_DIR/bound.md"
check "런 묶임: 묶이지 않은 프로브의 온전한 대응 행은 이어받는다" \
  "$(MANIFEST="$AP_DIR/bound.md" apply_code_row_reask && echo 재질문 || echo 이어받음)" "이어받음"

# (6) 반경 판정 — 런은 전부 멈추고, 레포는 같은 레포만, 슬라이스 목록은 그 셋만.
RUN_HALTED=0; rm -f "$RUN_DIR/halted-repo.txt" "$RUN_DIR/halted-segments.txt"
radius_park segA '레포'
if in_halted_radius segA; then ok "반경 레포: 같은 레포의 세그먼트가 반경 안"; else bad "반경 레포" "반경 안인데 아니라고 판정"; fi
rm -f "$RUN_DIR/halted-repo.txt"
radius_park segA '슬라이스 segC, 슬라이스 segD'
if in_halted_radius segC && in_halted_radius segD; then
  ok "반경 슬라이스 목록: 지명된 것만 반경 안"
else
  bad "반경 목록" "지명된 슬라이스가 반경 안으로 읽히지 않는다"
fi
if in_halted_radius segE; then bad "반경 목록" "지명되지 않은 것까지 멈췄다"; else ok "지명되지 않은 슬라이스는 계속 돈다"; fi
rm -f "$RUN_DIR/halted-segments.txt"
radius_park segA '런'
if in_halted_radius segZ; then ok "반경 런: 이후 전부 디스패치 중단"; else bad "반경 런" "런 반경인데 계속 돈다"; fi
RUN_HALTED=0

# (7) S9 는 경계 멱등이 아니다 — 되돌릴 수 없는 행위에 kill 허가를 주지 않는다.
if boundary_idempotent S9; then
  bad "S9 멱등성" "apply 가 경계 멱등 허용목록에 들어갔다"
else
  ok "S9 는 경계 멱등 허용목록에 없다"
fi
if kill_permitted "S9:segA:1"; then
  bad "S9 kill" "apply 스테이지에 kill 이 허용됐다"
else
  ok "apply 스테이지에는 kill 이 허용되지 않는다"
fi
# (8) 사다리 단을 소비하지 않는다. 소비하면 결함용 단이 말단 행위 실패로 닳는다.
if sed -n '/^apply_stage()/,/^}/p' "$DRIVER" | grep_all_q 'ladder_bump'; then
  bad "사다리" "apply 실패가 사다리 단을 소비한다"
else
  ok "apply 는 사다리 단을 소비하지 않는다"
fi
# (9) 실행자가 드라이버여야 한다 — 즉흥하는 스테이지는 프로브를 돌리고 아무 말이나 할 수 있다.
if sed -n '/^apply_stage()/,/^}/p' "$DRIVER" | grep_all_q 'stage_spawn\|dispatch_stage'; then
  bad "실행자" "apply 를 모델에 디스패치한다 — 날조 가능한 표면"
else
  ok "apply 는 드라이버가 직접 실행한다"
fi

MANIFEST=""; DOC="$AP_DOC_SAVE"; LEDGER="$AP_LEDGER_SAVE"; BASE="$AP_BASE_SAVE"; SLUG="$AP_SLUG_SAVE"
grant_field() { printf 'PR'; }          # 이후 절을 위해 원래 스텁으로 되돌린다
rm -f "$RUN_DIR/plan.tsv"

# 킥오프 판정은 드라이버가 아니라 스킬이 쓰지만 프롬프트와 스키마는 여기 산다.
# 짝이 깨지면 1막이 계약 없이 판정하게 되고, 그 판정 위에 매니페스트가 동결된다.
for pair in entry-plan; do
  if [ -f "$script_dir/prompts/$pair.md" ]; then ok "킥오프 프롬프트 존재: $pair"; else bad "프롬프트" "$pair.md 없음"; fi
  if jq empty "$script_dir/prompts/$pair.schema.json" 2>/dev/null; then
    ok "킥오프 스키마가 유효한 JSON: $pair"
  else
    bad "스키마" "$pair.schema.json 가 유효한 JSON 이 아님"
  fi
  # 단계 id 의 하한은 세 자리에 흩어진 산문 술어(「비어 있지 않은 id」)가 기대는 성질이다.
  # 하한이 빠지면 빈 문자열 id 가 스키마를 통과해 계획이 그대로 얼고, 그 계획에서 두 판독기가
  # 갈린다 — 게이트는 빈 줄을 지워 「설계 단계 없음」으로 거절하고 라우터는 값 하나를 받는다.
  if [ "$(jq -r '.properties.steps.items.properties.id.minLength' "$script_dir/prompts/$pair.schema.json" 2>/dev/null)" = "1" ]; then
    ok "킥오프 스키마의 단계 id 에 최소 길이 1 이 있다: $pair"
  else
    bad "스키마" "$pair.schema.json 의 steps[].id 에 minLength 1 이 없음"
  fi
done

# ---------------------------------------------------------------------------
# 20. 종료 불변식 — 스코프와 원인을 지명하지 못하는 park 은 버그다
# ---------------------------------------------------------------------------
TI_DIR="$WORK/term"; mkdir -p "$TI_DIR"
TI_LEDGER_SAVE="$LEDGER"; LEDGER="$TI_DIR/ledger.md"; : > "$LEDGER"
TI_BASE_SAVE="$BASE"; BASE="$TI_DIR/base"; mkdir -p "$BASE/docs"

# 모든 park 호출부가 어휘 안의 스코프·원인을 싣는가. 주석은 먼저 걷어낸다.
UNSCOPED=$(sed 's/#.*//' "$DRIVER" | grep -nE '(^|[^_a-z])park "' \
  | grep -vE 'park "[^"]*" (act|cone|run) (막힘|무효화|불명|"거절 소진") ' | grep -v radius_park || true)
if [ -z "$UNSCOPED" ]; then
  ok "모든 park 호출부가 스코프와 원인을 지명한다"
else
  bad "park 스코프" "지명하지 않은 호출부: $(printf '%s' "$UNSCOPED" | awk 'NR<=3' | tr '\n' ' ')"
fi
# 어휘 밖 값은 조용한 기본값이 아니라 하드 오류다.
if ( park t 없는스코프 막힘 r o ) >/dev/null 2>&1; then
  bad "park 어휘" "어휘 밖 스코프를 받아들였다"
else
  ok "어휘 밖 스코프는 하드 오류다"
fi
if ( park t act 없는원인 r o ) >/dev/null 2>&1; then
  bad "park 어휘" "어휘 밖 원인을 받아들였다"
else
  ok "어휘 밖 원인은 하드 오류다"
fi
: > "$LEDGER"
park tgt act 막힘 "인가 한도" "관측문" "재호출"
if grep -q '스코프=act' "$LEDGER" && grep -q '원인=막힘' "$LEDGER"; then
  ok "원장 blocked 행이 스코프와 원인을 싣는다"
else
  bad "원장" "blocked 행에 스코프·원인이 없다"
fi
# 일곱째·여덟째 인자는 줄 때만 실린다 — 인자 여섯의 호출은 전과 같은 행이다.
pk6=$(tail -1 "$LEDGER")
case "$pk6" in
  *"앵커 세그먼트="*|*"근거="*) bad "인자 여섯의 park" "새 필드가 실렸다: $pk6" ;;
  *"| 재개 명령=재호출"*) ok "인자 여섯의 park 은 새 필드 없이 재개 명령으로 끝난다" ;;
  *) bad "인자 여섯의 park" "$pk6" ;;
esac
park tgt cone 막힘 "마감 초과 — K" "관측문" "재호출" K "계보=B:K#1"
case "$(tail -1 "$LEDGER")" in
  *"| 재개 명령=재호출 | 앵커 세그먼트=K | 근거=계보=B:K#1"*) ok "일곱째·여덟째 인자가 앵커와 근거로 실린다" ;;
  *) bad "앵커·근거" "$(tail -1 "$LEDGER")" ;;
esac
park K cone 막힘 "시각 승인 대기" "관측문" "" K "" "" "" 시각승인대기
case "$(tail -1 "$LEDGER")" in
  *"| 사유=시각 승인 대기 | 관측=관측문 | 재개 명령=(없음) | 앵커 세그먼트=K | 재킥 원인=시각승인대기"*)
    ok "열한째 인자가 재킥 원인으로 실리고 빈 인자는 필드를 남기지 않는다" ;;
  *) bad "재킥 원인 인자" "$(tail -1 "$LEDGER")" ;;
esac

# 라우터 파킹 도우미 — 마감 판정은 사이트의 스코프와 무관하게 앵커의 cone 이고,
# 그 밖의 판정은 사이트의 스코프를 지킨다. 어느 쪽이든 라우터의 회복과 ready_at 을 싣는다.
: > "$LEDGER"
( STAGE_SPAWN_ALREADY_PARKED=0 STAGE_SPAWN_PARK_REASON="라우터 판정 PARK deadline 마감 앞" \
  STAGE_SPAWN_PARK_UNTIL="2030-01-01T00:00:00Z" STAGE_SPAWN_PARK_RECOVERY="회복문" SPAWN_LINEAGE="B:K#1"
  park_router S4:K:1 K run ) >/dev/null 2>&1
case "$(tail -1 "$LEDGER")" in
  *"스코프=cone"*"사유=마감 초과 — K"*"재개 명령=회복문 — ready_at=2030-01-01T00:00:00Z — "*"앵커 세그먼트=K | 근거=계보=B:K#1 라우터 마감 판정 ready_at=2030-01-01T00:00:00Z"*)
    ok "마감 판정은 사이트 스코프가 run 이어도 앵커의 cone 행이다" ;;
  *) bad "마감 파킹" "$(tail -1 "$LEDGER")" ;;
esac
( STAGE_SPAWN_ALREADY_PARKED=0 STAGE_SPAWN_PARK_REASON="라우터 판정 PARK no-enabled-account" \
  STAGE_SPAWN_PARK_UNTIL="" STAGE_SPAWN_PARK_RECOVERY="회복문"
  park_router S2 S2 run ) >/dev/null 2>&1
case "$(tail -1 "$LEDGER")" in
  *"앵커 세그먼트="*) bad "보통 파킹" "앵커가 실렸다: $(tail -1 "$LEDGER")" ;;
  *"스코프=run"*"사유=게이트 park"*"재개 명령=회복문 — ready_at=- — "*) ok "그 밖의 판정은 사이트 스코프를 지키고 회복을 싣는다" ;;
  *) bad "보통 파킹" "$(tail -1 "$LEDGER")" ;;
esac
pk_n=$(grep -c '' "$LEDGER")
( STAGE_SPAWN_ALREADY_PARKED=1 STAGE_SPAWN_PARK_REASON="라우터 판정 PARK deadline 마감 앞"
  park_router S4:K:1 K cone ) >/dev/null 2>&1
check "대기 루프가 이미 파킹했으면 도우미는 행을 더 쓰지 않는다" "$(grep -c '' "$LEDGER")" "$pk_n"
# 대기 루프의 마감 파킹 — 설계 스텝은 스텝 id 를 앵커로 한 cone 행 하나다.
( SPAWN_WAIT_TARGET=S1design SPAWN_WAIT_KEY=S1design
  spawn_wait_deadline "2030-01-01T00:00:00Z" "계보=S1design ready_at=2030-01-01T00:00:00Z" "회복문"
  printf '%s' "$STAGE_SPAWN_ALREADY_PARKED" > "$TI_DIR/already" ) >/dev/null 2>&1
check "설계 스텝의 마감 파킹은 행 하나다" "$(( $(grep -c '' "$LEDGER") - pk_n ))" "1"
case "$(tail -1 "$LEDGER")" in
  *"대상=S1design"*"스코프=cone"*"사유=마감 초과 — S1design"*"재개 명령=회복문 — ready_at=2030-01-01T00:00:00Z — "*"앵커 세그먼트=S1design | 근거=계보=S1design "*)
    ok "그 행은 스텝 id 앵커의 cone 이다" ;;
  *) bad "설계 스텝 마감 파킹" "$(tail -1 "$LEDGER")" ;;
esac
check "마감 파킹은 이미 파킹함을 남긴다" "$(cat "$TI_DIR/already" 2>/dev/null)" "1"
# 라우터 파킹은 모두 도우미를 지난다 — 열여섯 자리, 그리고 그 중 실패 id 자리는
# 대상이 실패 id 이고 앵커가 세그먼트다. S4 의 계속·거절·크래시·한도-형상 회수
# 갈래는 `s4_park_unfinished` 한 자리를 함께 쓴다. 리드 수정(S5F)이 기동 파킹과
# 계속 경로 파킹 두 자리를 갖고, 설계 수준 잔여의 재수렴(S1R), P0 잔존 후속
# 런의 첫 단계 재수렴(S0R), 감사 골격급 재수렴(S2R)이 기동 파킹 한 자리씩을 갖는다.
check "드라이버의 라우터 파킹 자리는 열여섯 곳이다" \
  "$(sed 's/#.*//' "$DRIVER" | grep -c 'park_router "' || true)" "16"
check "실패 id 자리는 대상과 앵커를 나눠 싣는다" \
  "$(grep -c 'park_router "\$fid" "\$seg" cone' "$DRIVER" || true)" "1"
# 계속 경로의 여섯 자리(구현은 `s4_park_unfinished` 하나, 그 밖에 공허한 성공
# 둘과 거절 재부착 둘 — 리뷰·설계 — 과 리드 수정 하나)는 라우터 판정으로 막힌
# 계속만 도우미로 보낸다 — 판단 승인 대기나 앞 호출에서 남은 부류로는 도우미를
# 쓰지 않는다.
check "계속 경로의 라우터 파킹은 여섯이고 모두 부류를 묻는다" \
  "$(grep -c '\[ "\$CONTINUE_CLASS" != "라우터 판정" \] || { park_router ' "$DRIVER" || true)" "6"

# 기소된 여덟 — 말단 행위가 막히면 세그먼트를 버리지 않는다. merge_gate 의
# ACT 팔은 1(=CONE) 이 아니라 2 를 돌려주고, segment_cycle 이 그것을
# 완성-미착지(4)로 옮긴다.
if [ "$(sed -n '/^merge_gate()/,/^}/p' "$DRIVER" | grep -c '^    return 2$')" -ge 3 ]; then
  ok "머지 게이트의 막힌 행위가 ACT 팔로 빠진다"
else
  bad "ACT 팔" "머지 실패가 여전히 세그먼트를 버린다 — 절단점 오타 하나가 밤 전체를 비운다"
fi
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q 'return 4'; then
  ok "완성-미착지가 자기 반환 코드를 가진다"
else
  bad "완성-미착지" "막힌 말단 행위가 park 과 구별되지 않는다"
fi
if sed -n '/^main_loop_body()/,/^}/p' "$DRIVER" | grep_all_q '완성-미착지'; then
  ok "아침 보고서가 완성-미착지를 따로 센다"
else
  bad "보고서" "완성-미착지가 보류에 섞인다"
fi

# 사이클 상한은 자기 사유를 쓴다 — 가장 흔한 park 이 가장 드문 사유로
# 분류되면 원장이 사다리가 소진됐다고 말하는데 사다리는 시작도 안 했다.
if grep -q '"사이클 예산 소진"' "$DRIVER"; then
  ok "사이클 상한이 사이클 예산 소진으로 라벨링된다"
else
  bad "오라벨" "사이클 상한이 여전히 사다리 R4 로 기록된다"
fi
if sed -n '/^  if \[ "\$cycle" -ge "\$cap" \]/,/^  fi$/p' "$DRIVER" | grep_all_q '사다리 R4'; then
  bad "오라벨" "사이클 상한 자리에 사다리 R4 가 남았다"
else
  ok "사이클 상한 자리에 사다리 R4 라벨이 없다"
fi

# 사다리의 단 수와 재구현 상한은 서로 다른 상수다. 상한은 선언 파일 수에 기대지
# 않고 게이트와 같은 REIMPL_CYCLE_CAP 하나를 읽는다.
check "동일성당 단 수가 상수다" "$LADDER_RUNGS" "4"
check "재구현 상한은 상수 2 다" "$REIMPL_CYCLE_CAP" "2"
check "세그먼트 상한은 선언 파일 수와 무관하다 (F=3)" "$(segment_cap 3)" "2"
check "세그먼트 상한은 선언 파일 수와 무관하다 (F=1)" "$(segment_cap 1)" "2"
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q -E 'cap=\$\(\( *[0-9]+ \*'; then
  bad "상한" "세그먼트 상한이 리터럴 곱을 쓴다 — 게이트와 상한이 갈라진다"
else
  ok "세그먼트 상한이 상수를 참조한다"
fi
# 세그먼트마다 상한만큼의 구현 사이클과 리드 수정·확인 리뷰 한 회차, 그리고 바깥 상한
# 까지의 사다리 회차를 센다 — 상한만 세면 마지막 세그먼트의 사다리가 런 예산에 걸려
# park 된다.
printf 'a\t-\tx.txt,y.txt\t없음\nb\t-\tz.txt\t없음\n' > "$RUN_DIR/plan.tsv"
check "런 사이클 예산은 세그먼트마다 (상한+1+RECHECK_ROUND_CAP) 의 합" "$(run_cycle_budget)" "10"
if sed -n '/^plan_from_declaration()/,/^}/p' "$DRIVER" | grep_all_q 'plan_cell' \
   && sed -n '/^plan_via_planner()/,/^}/p' "$DRIVER" | grep_all_q 'plan_cell'; then
  ok "두 계획 생성기가 모두 빈 칸을 - 로 쓴다"
else
  bad "빈 칸" "한쪽 생성기가 빈 칸을 그대로 쓴다"
fi
rm -f "$RUN_DIR/plan.tsv"

# 문제 동일성에 레포 성분이 있는가. 없으면 같은 경로를 가진 두 레포가 한
# 동일성으로 무너져 한쪽 결함이 다른 쪽 단을 소비한다.
printf 'segA\t`o/alpha`\ta.txt\t없음\n' > "$RUN_DIR/plan.tsv"
MANIFEST="$MR_MF"
check "동일성이 레포를 싣는다" "$(identity_of segA src/x.ts logic)" "o/alpha::src/x.ts::logic"
MANIFEST=""
rm -f "$RUN_DIR/plan.tsv"

# 사다리 가용 단은 매니페스트에서 읽고, 클램프가 아니라 park 이다.
LADDER_SAVE="$LADDER"; LADDER="$TI_DIR/ladder.tsv"; : > "$LADDER"
check "가용 단 기본값" "$(ladder_available)" "4"
check "첫 등장은 R1" "$(ladder_bump p logic)" "1"
check "재발은 R2"   "$(ladder_bump p logic)" "2"
: > "$LADDER"
ap_manifest_rungs() {
  { printf '# r\n<!-- cc-run-manifest v1 -->\n\n## 인가\n**사다리 가용 단 수**: 2\n'; } > "$TI_DIR/plan.md"
  MANIFEST="$TI_DIR/plan.md"
}
ap_manifest_rungs
check "가용 단을 매니페스트에서 읽는다" "$(ladder_available)" "2"
check "가용 집합 안: R1" "$(ladder_bump p logic)" "1"
check "가용 집합 안: R2" "$(ladder_bump p logic)" "2"
check "가용 집합 밖으로의 전이는 클램프가 아니라 신호" "$(ladder_bump p logic)" "99"
if sed -n '/^ladder_bump()/,/^}/p' "$DRIVER" | grep_all_q 'printf .99'; then
  ok "가용 집합 밖은 park 신호로 나온다 (클램프하면 종단 단이 무장 해제된다)"
else
  bad "사다리" "가용 단을 클램프한다 — 출하된 종단 단 분기에 영영 도달하지 못한다"
fi
MANIFEST=""; LADDER="$LADDER_SAVE"

# 세대 상한.
rm -f "$RUN_DIR/generation"
check "첫 세대는 1" "$(generation_now)" "1"
check "재계획이 세대를 올린다" "$(generation_bump)" "2"
check "상한을 넘는 세대가 관측된다" "$(generation_bump)" "3"
if [ "$(generation_now)" -gt "$GENERATION_MAX" ]; then
  ok "세대 상한 초과가 판정 가능하다 ($GENERATION_MAX)"
else
  bad "세대 상한" "상한을 넘겨도 판정되지 않는다"
fi
rm -f "$RUN_DIR/generation"
if grep -q '"세대=1"' "$DRIVER"; then
  bad "세대" "하드코딩된 세대=1 이 남았다 — 행이 세대를 말하면서 아무것도 재지 않는다"
else
  ok "세대 행이 실제 세대를 싣는다"
fi

# 벽시계 마감은 디스패치 게이트이지 kill 신호가 아니다.
if sed -n '/^past_deadline()/,/^}/p' "$DRIVER" | grep_all_q -E 'kill|reap_orphan'; then
  bad "마감" "마감이 kill 신호로 쓰인다 — 비행 중 스테이지를 죽이면 모호한 반쯤 상태가 생긴다"
else
  ok "마감은 kill 신호가 아니다"
fi
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep -B8 'merge_gate "\$seg"' | grep_all_q 'past_deadline'; then
  ok "마감 이후에는 머지하지 않는다 (인라인 실행이라 「비행 중 완주」에 덮이지 않는다)"
else
  bad "마감" "마감 뒤에도 머지가 난다"
fi

# REPLAN_NEEDED latch 제거 + 다이제스트 비교 배선.
if grep -q 'REPLAN_NEEDED' "$DRIVER"; then
  bad "latch" "latch 하는 REPLAN_NEEDED 가 남았다 — 한 번 서면 이후 전 세그먼트를 park 한다"
else
  ok "latch 하는 REPLAN_NEEDED 가 제거됐다"
fi
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q 'plan_digest'; then
  ok "재계획 판정이 다이제스트 측정에 키잉된다"
else
  bad "재계획" "모델 자기 보고에 키잉된다"
fi
# 정규화가 실제로 걸렸는가 — 공백에 흔들리면 비교 술어로 부적격이다.
TI_DOC_SAVE="${DOC:-}"; DOC="$TI_DIR/d.md"
printf '# t\n\n\n본문\n' > "$DOC"; TI_D1=$(binding_digest)
printf '# t\r\n\n\n\n본문   \r\n' > "$DOC"; TI_D2=$(binding_digest)
check "정규화: CRLF·후행 공백·빈 줄 런에 불변" "$TI_D2" "$TI_D1"
printf '# t\n\n\n본문 다름\n' > "$DOC"; TI_D3=$(binding_digest)
if [ "$TI_D3" != "$TI_D1" ]; then
  ok "정규화가 실제 변경까지 지우지는 않는다"
else
  bad "정규화" "내용이 달라도 같은 다이제스트 — 술어가 공허하다"
fi
DOC="$TI_DOC_SAVE"

# 파일 집합 이탈 — 양쪽 집합을 다 적어야 과소 선언과 배회를 구별할 수 있다.
if sed -n '/^fileset_escape()/,/^}/p' "$DRIVER" | grep_all_q '실제 편집 집합'; then
  ok "이탈 행이 선언 집합과 실제 집합을 모두 적는다"
else
  bad "이탈 행" "이탈만 적어 과소 선언과 배회를 구별할 수 없다"
fi
if sed -n '/^fileset_escape()/,/^}/p' "$DRIVER" | grep_all_q '형제'; then
  bad "이탈 팔" "웨이브 형제 팔이 남았다 — 겹치는 선언 파일은 이제 설계된 정상이라 올바른 계획을 park 한다"
else
  ok "웨이브 형제 팔이 없다 (2분기)"
fi

# declared_files 가 디스패치 줄에 실린다.
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q '선언 파일: \$files'; then
  ok "declared_files 가 디스패치 줄에 실린다"
else
  bad "디스패치" "스테이지가 자기가 대조당할 계약을 듣지 못한다"
fi

LEDGER="$TI_LEDGER_SAVE"; BASE="$TI_BASE_SAVE"

# ---------------------------------------------------------------------------
# 20. 인수 테스트 — 백오프 수정과 kill 가드는 하나의 변경이다
# ---------------------------------------------------------------------------
# 이 테스트는 **반쪽 트리에서 통과할 수 없다.**
#   - 백오프만 고친 트리: 누산기가 자라 상한에 도달하고, 가드가 없으므로 그
#     경로가 비멱등 스테이지에 신호를 보낸다 → 아래 「신호 0회」가 실패한다.
#   - 가드만 넣은 트리: 누산기가 매 호출 버려져 상한이 도달 불가라 정체 경로가
#     끝나지 않는다 → 이 테스트는 작성조차 되지 않는다(도달 가능한 상한이 없다).
#
# S9를 이름으로 요구하지 않는 것은 의도다. 이 테스트는 결합을 지는 슬라이스에
# 실리고 S9는 나중에 오므로, S9를 지명하면 자기 슬라이스에서 실행 불가가 되어
# 강제가 그 창에서 사라진다. 요구하는 것은 「비멱등으로 분류된 스테이지」다.
ACC_DIR="$WORK/acceptance"; mkdir -p "$ACC_DIR"
RUN_DIR_SAVE="$RUN_DIR"; RUN_DIR="$ACC_DIR"; mkdir -p "$RUN_DIR/log"
LEDGER_SAVE="$LEDGER"; LEDGER="$ACC_DIR/ledger.md"; : > "$LEDGER"
BASE_SAVE="$BASE"; BASE="$ACC_DIR/base"; mkdir -p "$BASE/docs"

# 비멱등 스테이지를 하나 고른다 — 이름이 아니라 술어로.
NONIDEM=""
for cand in S1 S3 S6 S7 S9; do
  if ! boundary_idempotent "$cand"; then NONIDEM="$cand"; break; fi
done
if [ -n "$NONIDEM" ]; then
  ok "비멱등으로 분류된 스테이지가 존재한다 ($NONIDEM)"
else
  bad "인수 테스트 전제" "비멱등 스테이지가 하나도 없다 — 결합을 시험할 대상이 없음"
fi

# (1) 누산기가 지속돼 상한이 실제로 도달 가능한가. 도달 불가면 정체 경로가
#     끝나지 않아 이 테스트 자체가 성립하지 않는다.
ACC_STAGE="acc-$NONIDEM"
printf '%s %s\n' "$BACKOFF_WALLCLOCK_CAP_SECONDS" "1" > "$RUN_DIR/$ACC_STAGE.backoff"
if backoff_wait "$ACC_STAGE"; then
  bad "백오프 상한" "누산기가 상한을 넘겼는데도 계속 대기했다 — 상한 도달 불가"
else
  ok "백오프 누산기가 지속되고 상한이 도달 가능하다"
fi
printf '0 1\n' > "$RUN_DIR/$ACC_STAGE.backoff"
backoff_wait "$ACC_STAGE" >/dev/null 2>&1
read -r acc_e acc_s < "$RUN_DIR/$ACC_STAGE.backoff"
if [ "$acc_e" -gt 0 ] && [ "$acc_s" -gt 1 ]; then
  ok "누산기와 간격이 둘 다 호출을 가로질러 지속된다 (elapsed=$acc_e sleep=$acc_s)"
else
  bad "누산기 지속" "elapsed=$acc_e sleep=$acc_s — 둘 다 자라야 한다"
fi

# (2) 그 상한에 도달했을 때, 비멱등 스테이지에는 어떤 신호도 가지 않는가.
#     reap_orphan 을 감시 스텁으로 갈아 끼워 호출 자체를 관측한다.
REAPED=""
reap_orphan() { REAPED="$REAPED $1"; }
printf '99999\n' > "$RUN_DIR/$ACC_STAGE.pid"     # 살아있지 않은 pid (신호는 어차피 안 감)
if kill_permitted "$ACC_STAGE"; then
  bad "kill 가드" "비멱등 스테이지에 kill 이 허용됐다"
else
  ok "kill 가드가 비멱등 스테이지를 거부한다"
fi
if [ -z "$REAPED" ]; then
  ok "정체 상한 경로에서 비멱등 스테이지에 신호 0회"
else
  bad "신호 0회" "reap_orphan 이 호출됐다:$REAPED"
fi

# (3) 그러면 무엇을 하는가 — park 하고 사람 대조를 표시한다.
human_reconcile "$ACC_STAGE"
if grep -q '사유=외부 상태 불확정' "$LEDGER"; then
  ok "원장에 외부 상태 불확정으로 park 된다"
else
  bad "park 사유" "원장에 외부 상태 불확정 행이 없다"
fi
if grep -q '사람 대조 필요' "$(report_path)" 2>/dev/null; then
  ok "아침 보고서에 사람 대조 필요가 표시된다"
else
  bad "보고서 표시" "사람 대조 필요가 보고서에 없다"
fi

# (4) 대조군 — 경계 멱등 스테이지에는 같은 경로가 kill 을 허용해야 한다.
if kill_permitted "S4"; then
  ok "대조군: 경계 멱등 스테이지에는 kill 이 허용된다"
else
  bad "kill 가드" "경계 멱등 스테이지까지 막았다 — 가드가 과도하다"
fi

# (5) 여유 좌석 판정 — 센서가 발행한 상태를 읽을 뿐 여기서 계산하지 않는다.
# 모름은 「여유 없음」이다: 상태가 없거나, 오래됐거나, 스키마가 다르거나, 이 좌석
# 항목이 없으면 1 — 센서 없는 기기가 이 함수를 두기 전과 같은 답을 받는다. 좌석은
# 호출마다 다시 풀리므로 1층(환경)으로 고정해 어느 항목과 결합하는지를 정한다.
ACC_PACE="$ACC_DIR/pace"; mkdir -p "$ACC_PACE"
acc_state() {  # acc_state <오프셋 초> <allow> <session_pct> [schema] [home]
  jq -cn --arg schema "${4:-cc-pace-state v1}" --arg home "${5:-$ACC_DIR/seat}" \
     --argjson now "$(( $(date -u +%s) - $1 ))" --argjson allow "$2" --argjson pct "$3" \
     '{schema: $schema, computed_at_epoch: $now, burn_per_stage_4h: 0.5,
       seats: [{home: $home, allow: $allow, session_pct: $pct}]}' > "$ACC_PACE/state.json"
}
acc_room() {
  ( CLAUDE_CONFIG_DIR="$ACC_DIR/seat" RUN_PACE_ROOT="$ACC_PACE" account_has_headroom; printf '%s' "$?" )
}
rm -f "$ACC_PACE/state.json"
check "센서 상태가 없으면 여유 없음(1)" "$(acc_room)" "1"
acc_state 400 1 10
check "세 주기(180초)보다 오래된 상태는 여유 없음(1)" "$(acc_room)" "1"
acc_state 0 1 10
check "신선한 상태에서 allow 가 한 스테이지 소모 이상이고 창이 80% 미만이면 여유(0)" "$(acc_room)" "0"
acc_state 0 1 80
check "세션 창이 80% 에 닿으면 allow 가 남아도 여유 없음(1)" "$(acc_room)" "1"
acc_state 0 0.1 10
check "allow 가 한 스테이지 소모(0.5)에 못 미치면 여유 없음(1)" "$(acc_room)" "1"
acc_state 0 1 10 'cc-pace-state v1' "$ACC_DIR/other-seat"
check "이 좌석 항목이 없는 상태는 여유 없음(1)" "$(acc_room)" "1"
acc_state 0 1 10 'cc-pace-state v2'
check "다른 스키마의 상태는 여유 없음(1)" "$(acc_room)" "1"
check "정지 임계가 센서의 것과 같은 값으로 박혀 있다" "$RUN_PACE_STALE_SECONDS" "180"

# (6) 조인이 성립하는 상태에서 `stage_wait_all` 을 실제로 지난다 — 센서는 사다리를
#     줄일 수 있을 뿐 0 으로 만들지 못한다.
# 위 (5) 는 술어만 잰다. 술어가 참을 내는 순간 회수 갈래가 살아나므로, 여기서는
# 좌석 조인(`CLAUDE_CONFIG_DIR` = `seats[].home`)과 여유 있는 상태를 그대로 두고
# 대기 루프를 돌린다. `resume_verdict` 는 「한도-형상」 만 내고, `stage_alive` 는
# 정해진 횟수만 살아 있다고 답하며, `sleep` 은 함수로 가려 백오프 단이 벽시계를
# 쓰지 않게 한다. `reap_orphan` 은 (2) 의 감시 스텁이 그대로 관측한다.
eval "swa_real_backoff_wait() $(declare -f backoff_wait | sed 1d)"
SWA_BW=0; SWA_POLLS=0; SWA_ALIVE_FOR=0
backoff_wait()    { SWA_BW=$(( SWA_BW + 1 )); swa_real_backoff_wait "$@"; }
resume_verdict()  { printf '한도-형상'; }
stage_alive()     { SWA_POLLS=$(( SWA_POLLS + 1 )); [ "$SWA_POLLS" -le "$SWA_ALIVE_FOR" ]; }
stage_collect()   { SWA_COLLECTED="$SWA_COLLECTED $1"; rm -f "$RUN_DIR/$1.pid"; }
sleep()           { :; }
swa_run() {  # swa_run <stage> <살아 있는 폴 수>
  REAPED=""; SWA_BW=0; SWA_POLLS=0; SWA_ALIVE_FOR="$2"; SWA_COLLECTED=""
  rm -f "$RUN_DIR/$1.backoff" "$RUN_DIR/$1.reap-cause" "$RUN_DIR/$1.reaped"
  printf '99999\n' > "$RUN_DIR/$1.pid"
  CLAUDE_CONFIG_DIR="$ACC_DIR/seat" RUN_PACE_ROOT="$ACC_PACE" stage_wait_all "$1" 2>/dev/null
}
SWA_STAGE="S4:acc:1"
acc_state 0 1 10
check "전제: 조인이 성립하고 여유가 있다" "$(acc_room)" "0"
if kill_permitted "$SWA_STAGE"; then ok "전제: $SWA_STAGE 는 경계 멱등이라 회수 대상이다"; else bad "전제" "$SWA_STAGE 가 회수 대상이 아니다"; fi

# 첫 관측: 여유가 있어도 죽이지 않고 백오프 한 단을 잔다.
swa_run "$SWA_STAGE" 1
check "첫 한도-형상 관측은 여유 계정이라도 회수하지 않는다" "$REAPED" ""
check "대신 백오프 한 단을 잔다" "$SWA_BW" "1"
check "그 뒤 스테이지가 스스로 끝나면 수거된다" "$SWA_COLLECTED" " $SWA_STAGE"
if [ -e "$RUN_DIR/$SWA_STAGE.reap-cause" ]; then bad "회수 표시" "회수하지 않았는데 reap-cause 가 있다"; else ok "회수하지 않은 스테이지에는 reap-cause 가 없다"; fi

# 둘째 관측: 한 단을 지속한 뒤에야 여유 계정이 회수 근거가 된다.
swa_run "$SWA_STAGE" 2
check "백오프 한 단을 넘겨 지속된 한도-형상은 여유 계정에서 회수된다" "$REAPED" " $SWA_STAGE"
check "회수는 둘째 단을 자기 전에 일어난다" "$SWA_BW" "1"
check "회수 사유가 파일로 남는다" "$(cat "$RUN_DIR/$SWA_STAGE.reap-cause")" "여유 계정"
check "회수된 스테이지의 종단 부류는 크래시가 아니다" "$(classify_termination "$SWA_STAGE" 1 1)" "한도-형상 회수"
check "회수는 백오프 누산기를 비운다" "$(ls "$RUN_DIR/$SWA_STAGE.backoff" 2>/dev/null)" ""
if [ -e "$RUN_DIR/$SWA_STAGE.rc" ]; then bad "rc" "회수 경로가 .rc 를 썼다"; else ok "회수 경로는 .rc 를 쓰지 않는다 — 부류는 표시 파일이 진다"; fi

# 대조군: 여유가 없으면 한 단을 넘겨도 사다리를 계속 오른다.
acc_state 0 1 80
check "전제: 세션 창이 80% 라 여유 없음" "$(acc_room)" "1"
swa_run "$SWA_STAGE" 2
check "여유 없는 좌석은 한 단을 넘겨도 회수하지 않는다" "$REAPED" ""
check "사다리는 둘째 단으로 오른다" "$SWA_BW" "2"
check "회수하지 않은 스테이지는 종단 부류가 rc 로 정해진다" "$(classify_termination "$SWA_STAGE" 1 1)" "크래시"

# 대조군: 상한 갈래도 같은 표시를 남긴다 — 누산기를 상한에 두고 여유 없는 상태로 한 번 관측.
printf '%s 1\n' "$BACKOFF_WALLCLOCK_CAP_SECONDS" > "$RUN_DIR/$SWA_STAGE.backoff"
REAPED=""; SWA_BW=0; SWA_POLLS=0; SWA_ALIVE_FOR=1; SWA_COLLECTED=""
printf '99999\n' > "$RUN_DIR/$SWA_STAGE.pid"
CLAUDE_CONFIG_DIR="$ACC_DIR/seat" RUN_PACE_ROOT="$ACC_PACE" stage_wait_all "$SWA_STAGE" 2>/dev/null
check "백오프 상한에서는 경계 멱등 스테이지를 회수한다" "$REAPED" " $SWA_STAGE"
check "상한 회수의 사유도 파일로 남는다" "$(cat "$RUN_DIR/$SWA_STAGE.reap-cause")" "백오프 상한"
check "상한 회수의 종단 부류도 한도-형상 회수다" "$(classify_termination "$SWA_STAGE" 1 1)" "한도-형상 회수"

# 대조군: 비멱등 스테이지는 여유가 있고 한 단을 넘겨도 회수되지 않는다.
acc_state 0 1 10
swa_run "$ACC_STAGE" 3
check "비멱등 스테이지는 여유 계정에서도 회수되지 않는다" "$REAPED" ""
check "비멱등 스테이지는 사다리만 오른다" "$SWA_BW" "3"

# 재기동은 앞 점유자의 표시를 물려받지 않는다.
printf '%s\n' '여유 계정' > "$RUN_DIR/$SWA_STAGE.reap-cause"
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F '.reap-cause'; then
  ok "stage_spawn 이 .rc 와 함께 .reap-cause 를 지운다"
else
  bad "표시 상속" "stage_spawn 이 .reap-cause 를 지우지 않는다 — 같은 id 의 재기동이 앞 회수로 분류된다"
fi
rm -f "$RUN_DIR/$SWA_STAGE.reap-cause" "$RUN_DIR/$SWA_STAGE.reaped" "$RUN_DIR/$SWA_STAGE.backoff"

# 파견 경계의 한 단 보장 — 「첫 한도-형상 관측은 언제나 한 단을 기다린다」가 두
# 번째 파견에서도 성립한다.
#
# 위 (6) 의 단언들은 이것을 재지 못한다. `swa_run` 이 자기 전제로 `.backoff` 를
# 지우므로 거기서 성립하는 한 단 보장은 **단일 파견 수명 안**의 것이고, 실제로
# 깨지는 자리는 파견 경계다. 앞 파견이 누산기를 남기는 경로는 실재한다 — 비멱등
# 갈래(`human_reconcile`)는 신호를 보내지 않고 빠지면서 누산기를 지우지 않는다.
# 그래서 여기서는 그 잔여를 전제로 두고, 대조군으로 빨간불을 먼저 확인한 뒤,
# `stage_spawn` 이 실제로 선적한 청소 줄만 돌려 보장이 회복되는지 잰다.
acc_state 0 1 10
check "전제: 조인이 성립하고 여유가 있다" "$(acc_room)" "0"

# 대조군 — 누산기가 남아 있으면 첫 관측이 한 단도 자지 않고 곧바로 회수된다.
# 이 블록이 없으면 아래 단언이 「청소가 듣는다」가 아니라 「원래 회수되지
# 않는다」로도 통과해 공허해진다.
printf '60 2\n' > "$RUN_DIR/$SWA_STAGE.backoff"
REAPED=""; SWA_BW=0; SWA_POLLS=0; SWA_ALIVE_FOR=1; SWA_COLLECTED=""
printf '99999\n' > "$RUN_DIR/$SWA_STAGE.pid"
CLAUDE_CONFIG_DIR="$ACC_DIR/seat" RUN_PACE_ROOT="$ACC_PACE" stage_wait_all "$SWA_STAGE" 2>/dev/null
check "대조군: 앞 파견의 누산기가 남으면 첫 관측이 곧바로 회수된다" "$REAPED" " $SWA_STAGE"
check "대조군: 그때는 한 단도 자지 않는다" "$SWA_BW" "0"
rm -f "$RUN_DIR/$SWA_STAGE.reap-cause" "$RUN_DIR/$SWA_STAGE.reaped" "$RUN_DIR/$SWA_STAGE.backoff"

# 같은 잔여를 다시 두고, 이번에는 그 사이에 파견이 일어난다. 선적된 청소 줄을
# 원문에서 뽑아 그대로 돌리므로 이 단언은 소스 문자열 대조가 아니라 그 줄의
# 효과를 잰다 — 목록에서 `.backoff` 가 빠지면 뽑힌 줄이 그것을 남기고 아래 둘이
# 함께 뒤집힌다.
printf '60 2\n' > "$RUN_DIR/$SWA_STAGE.backoff"
spawn_cleanup=$(sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep -E '^[[:space:]]*rm -f "\$RUN_DIR/\$stage\.rc"')
check "stage_spawn 의 청소 줄을 정확히 하나 뽑았다" "$(printf '%s' "$spawn_cleanup" | grep -c .)" "1"
( stage="$SWA_STAGE"; eval "$spawn_cleanup" )
if backoff_served "$SWA_STAGE"; then
  bad "파견 경계" "stage_spawn 청소가 .backoff 를 남긴다 — 두 번째 파견의 첫 관측이 앞 파견의 사다리 위에서 판정된다"
else
  ok "stage_spawn 이 파견마다 .backoff 를 비운다"
fi

REAPED=""; SWA_BW=0; SWA_POLLS=0; SWA_ALIVE_FOR=1; SWA_COLLECTED=""
printf '99999\n' > "$RUN_DIR/$SWA_STAGE.pid"
CLAUDE_CONFIG_DIR="$ACC_DIR/seat" RUN_PACE_ROOT="$ACC_PACE" stage_wait_all "$SWA_STAGE" 2>/dev/null
check "두 번째 파견의 첫 한도-형상 관측도 회수하지 않는다" "$REAPED" ""
check "두 번째 파견의 첫 관측도 백오프 한 단을 잔다" "$SWA_BW" "1"

unset spawn_cleanup
rm -f "$RUN_DIR/$SWA_STAGE.reap-cause" "$RUN_DIR/$SWA_STAGE.reaped" "$RUN_DIR/$SWA_STAGE.pid" "$RUN_DIR/$SWA_STAGE.backoff" "$RUN_DIR/$ACC_STAGE.pid" "$RUN_DIR/$ACC_STAGE.backoff"
unset -f swa_run backoff_wait resume_verdict stage_alive stage_collect sleep
eval "backoff_wait() $(declare -f swa_real_backoff_wait | sed 1d)"
unset -f swa_real_backoff_wait
unset -f acc_state acc_room

# `unset -f` REMOVES the watcher rather than restoring the driver's definition —
# bash has no function shadowing, so the original is gone for the rest of this
# process. That is why this block sits last: a later assertion calling it would
# die loudly rather than silently observing nothing.
unset -f reap_orphan
RUN_DIR="$RUN_DIR_SAVE"; LEDGER="$LEDGER_SAVE"; BASE="$BASE_SAVE"

# ---------------------------------------------------------------------------
# 21. 장식 삭제와 미배선 탐지기
# ---------------------------------------------------------------------------
# 이 절이 지키는 것은 「지금 깨끗하다」가 아니라 「다시 더러워지면 실패한다」다.
# `predicate_design` 은 이 목록에서 나갔다 — 이 목록이 금하는 것은 이름이 아니라
# **부르는 이 없는 장식**이고, 그 술어는 설계 스테이지가 착지하면서 실제로 배선됐다.
# 그래서 아래에 부재 대신 배선을 단언한다: 정의와 호출이 둘 다 있어야 한다.
for gone in STAGE_IDS CRASH_RETRIES HOLLOW_SUCCESS_RETRIES WAVE_DEMOTED wave_mode; do
  if grep -q "$gone" "$DRIVER"; then
    bad "장식 삭제" "$gone 이 남았다"
  else
    ok "삭제됨: $gone"
  fi
done
if grep -q '^predicate_design()' "$DRIVER" \
   && sed -n '/^design_arm()/,/^}/p' "$DRIVER" | grep_all_q 'predicate_design ' \
   && sed -n '/^main_loop_body()/,/^}/p' "$DRIVER" | grep_all_q 'design_arm '; then
  ok "배선됨: predicate_design (정의가 있고 main_loop 이 부르는 설계 팔이 그것을 부른다)"
else
  bad "미배선 탐지기" "predicate_design 이 정의만 있고 불리지 않거나 그 반대다 — 장식으로 되돌아갔다"
fi
if sed 's/#.*//' "$DRIVER" | grep_all_q '형제'; then
  bad "웨이브 어휘" "형제 팔이 남았다 — 도달 불가한 분기이고 그 플래그는 참이 될 수 없다"
else
  ok "형제 충돌 팔이 삭제됐다 (병렬 웨이브가 없으므로 도달 불가였다)"
fi
if grep -q '"mode"\|serial_reason' "$script_dir/prompts/segment-plan.schema.json"; then
  bad "스키마 어휘" "계획기가 계약상 웨이브 어휘를 방출해야 하는 상태로 남았다"
else
  ok "계획기 스키마에서 웨이브 어휘가 사라졌다"
fi
if grep -qi 'antichain' "$script_dir/prompts/segment-plan.md"; then
  bad "계획기 프롬프트" "antichain 스케줄링 문면이 남았다"
else
  ok "계획기 프롬프트에서 antichain 문면이 사라졌다"
fi
# 규칙의 실질은 살아 있어야 한다 — 삭제가 규칙까지 가져가면 설계 문서가 두
# 세그먼트의 공유 쓰기 대상이 되어 diff 게이트가 터진다.
if grep -q '잔여\|residual' "$script_dir/prompts/segment-plan.md"; then
  ok "잔여 항목을 한 세그먼트에 모으는 규칙은 존치한다"
else
  bad "계획기 프롬프트" "웨이브 어휘와 함께 규칙의 실질까지 사라졌다"
fi

# 탐지기 — 자기 자신에 대해 통과해야 하고, 결함을 심으면 실패해야 한다. 출력
# 파일 `SC_OUT` 은 T17 도 쓰므로 준비 구간의 `tr_make_work` 가 정한다.
env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin bash "$DRIVER" --self-check > "$SC_OUT" 2>&1
if grep -q '선언된 것에 전부 독자·호출부·비교자가 있다' "$SC_OUT"; then
  ok "미배선 탐지기가 이 드라이버에 대해 통과한다"
else
  bad "탐지기" "$(grep '^FAIL' "$SC_OUT" | awk 'NR<=3' | tr '\n' ' ')"
fi
if grep -q '조건부 배선 예외' "$SC_OUT"; then
  ok "예외 등재 목록의 상태가 원장에 남는다 (비어 있어도 그 사실이 보인다)"
else
  bad "탐지기" "예외 목록이 보이지 않는다 — 아무도 못 보는 예외는 검사가 안 도는 것과 구별되지 않는다"
fi
# 결함을 심고 실제로 잡히는지 — 이 확인이 없으면 위 통과가 공허할 수 있다.
SC_DIRTY="$WORK/dirty-driver.sh"
sed 's/^readonly LADDER_RUNGS=4$/readonly LADDER_RUNGS=4\nreadonly NOBODY_READS_THIS=1/' "$DRIVER" > "$SC_DIRTY"
env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin bash "$SC_DIRTY" --self-check > "$SC_OUT" 2>&1
if grep -q 'NOBODY_READS_THIS' "$SC_OUT"; then
  ok "독자 없는 상수를 심으면 탐지기가 잡는다"
else
  bad "탐지기" "독자 없는 상수를 놓쳤다 — 통과가 공허하다"
fi
sed 's/^ladder_init() {/nobody_calls_this() { :; }\nladder_init() {/' "$DRIVER" > "$SC_DIRTY"
env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin bash "$SC_DIRTY" --self-check > "$SC_OUT" 2>&1
if grep -q 'nobody_calls_this' "$SC_OUT"; then
  ok "호출부 0 인 함수를 심으면 탐지기가 잡는다"
else
  bad "탐지기" "호출부 0 인 함수를 놓쳤다 — 이번 반증의 직접 원인이 그 부류였다"
fi

# ---------------------------------------------------------------------------
# N. Run identity vs document identity — the two must not share one variable
#
# A manifest run set SLUG to the run id and a document run set it to the
# document key, while ONE consumer (the audit artifact predicate) needs the
# document key in both. Whichever value went in, the other consumer read a path
# that does not exist: the manifest run's audit predicate globbed
# `docs/design-audit/<run-id>.reader-*.md`, always missed, and every run died at
# its first stage as a hollow success. These assertions pin the split.
# ---------------------------------------------------------------------------
MFD="$MF_DIR/plan-doc.md"
write_manifest "$MFD"
# Same fixture, but naming a document — the arm that must yield a DOC_SLUG.
sed 's#^\*\*설계 문서\*\*: (없음)$#**설계 문서**: docs/some/design-note.md#' "$MFD" > "$MFD.tmp" && mv "$MFD.tmp" "$MFD"

MANIFEST="$MFD"; RUN_ID="20260825-deadbeef"
derive_paths_from_manifest
check "매니페스트 진입: SLUG 는 런 정체다" "$SLUG" "20260825-deadbeef"
check "매니페스트 진입: DOC_SLUG 는 문서 정체다" "$DOC_SLUG" "docs-some-design-note"
if [ "$SLUG" != "$DOC_SLUG" ]; then
  ok "두 정체가 실제로 다른 값을 갖는다 (한 변수였다면 불가능하다)"
else
  bad "정체 분리" "SLUG 와 DOC_SLUG 가 같다 — 분리가 이름뿐이다"
fi

# The DISCRIMINATING assertion: a manifest run whose audit really did publish
# its reader reports. The reports land at the DOCUMENT slug, because the shared
# sidecar contract keys that one path on the document. Reading them at the run
# id — what the single-variable version did — misses every time, and the miss is
# classified as a hollow success, which is a run-scope park at the first stage.
# A negative-only test cannot see this: with no reports on disk BOTH versions
# return false, so the assertion passes while the bug is fully present.
RUN_DIR_SAVE="${RUN_DIR:-}"; BASE_SAVE="$BASE"
MANIFEST="$MFD"; RUN_ID="20260825-deadbeef"
derive_paths_from_manifest
# 산출물은 문서의 베이스 아래에 놓는다. 런의 베이스와 문서의 베이스는 문서가 어느
# 레포에도 속하지 않을 때 서로 다른 디렉터리이고, 사이드카는 문서 옆에 놓인다.
BASE="$WORK/audit-run-base"; DOC_BASE="$WORK/audit-doc-base"
RUN_DIR="$WORK/audit-pred"
mkdir -p "$RUN_DIR/log" "$BASE/docs/design-audit" "$DOC_BASE/docs/design-audit"
printf '%s\n' "$LIT_AUDIT_TERMINAL" > "$RUN_DIR/log/S2.json"
: > "$DOC_BASE/docs/design-audit/$DOC_SLUG.reader-1.md"
# 감사 보고서의 골격급 울타리도 산출물의 일부다 — 없으면 술어가 서지 않는다.
printf '%s\n' '# 감사 보고서' "$LIT_AUDIT_SKELETAL_BEGIN" '**골격급 수**: 0' '**합성 요구 후보 수**: 0' \
  '**합성 요구 골격급 수**: 0' '**회차**: 최초' "**문서 sha256**: $(printf '%064d' 0)" "$LIT_AUDIT_SKELETAL_END" \
  > "$DOC_BASE/docs/design-audit/$DOC_SLUG.md"
if predicate_audit S2; then
  ok "감사 산출물이 문서 슬러그에 있으면 매니페스트 런의 술어가 통과한다"
else
  bad "감사 술어" "문서 슬러그의 리더 리포트를 찾지 못했다 — 런 id 로 보고 있다"
fi
# 울타리가 없거나 둘이면 리더 리포트와 종단 문면이 있어도 술어가 서지 않는다.
au_rep="$DOC_BASE/docs/design-audit/$DOC_SLUG.md"
cp "$au_rep" "$au_rep.keep"
printf '# 감사 보고서\n' > "$au_rep"
if predicate_audit S2; then
  bad "감사 술어" "골격급 울타리 없는 보고서로 통과했다"
else
  ok "골격급 울타리가 없는 감사 보고서로는 술어가 서지 않는다"
fi
cat "$au_rep.keep" "$au_rep.keep" > "$au_rep"
if predicate_audit S2; then
  bad "감사 술어" "울타리가 둘인 보고서로 통과했다"
else
  ok "울타리가 둘인 감사 보고서로는 술어가 서지 않는다"
fi
check "울타리가 둘이면 골격급 수를 읽지 않는다" "$(audit_skeleton_fence_skeletal)" ""
mv "$au_rep.keep" "$au_rep"
check "울타리 하나의 골격급 수는 두 골격급 필드의 합이다" "$(audit_skeleton_fence_skeletal)" "0"
# And the same run must NOT pass by looking at the run id.
: > "$DOC_BASE/docs/design-audit/$RUN_ID.reader-1.md"
rm -f "$DOC_BASE/docs/design-audit/$DOC_SLUG.reader-1.md"
if predicate_audit S2; then
  bad "감사 술어" "런 id 경로의 파일로 통과했다 — 문서 파생이 아니다"
else
  ok "런 id 경로에만 산출물이 있으면 통과하지 않는다"
fi
# 그리고 런의 베이스 아래에만 있으면 통과하지 않는다 — 레포 밖 문서에서는 이 둘이
# 갈리고, 런의 베이스를 보면 문서 옆에 있는 산출물을 없다고 답한다.
rm -f "$DOC_BASE/docs/design-audit/$RUN_ID.reader-1.md"
: > "$BASE/docs/design-audit/$DOC_SLUG.reader-1.md"
if predicate_audit S2; then
  bad "감사 술어" "런의 베이스로 통과했다 — 문서의 베이스를 보지 않는다"
else
  ok "런의 베이스에만 산출물이 있으면 통과하지 않는다 (사이드카는 문서 옆에 있다)"
fi

MANIFEST="$MF"; RUN_ID="20260825-deadbeef"
derive_paths_from_manifest
check "문서 없는 런은 DOC_SLUG 가 비어 있다" "$DOC_SLUG" ""
BASE="$WORK/audit-base"
if predicate_audit S2; then
  bad "감사 술어" "DOC_SLUG 가 빈데도 통과했다 — 빈 슬러그로 디렉터리를 글로빙한 것이다"
else
  ok "DOC_SLUG 가 비면 감사 술어는 통과하지 않는다"
fi
RUN_DIR="$RUN_DIR_SAVE"; BASE="$BASE_SAVE"

# 아직 쓰이지 않은 문서의 키도 두 갈래 중 맞는 쪽으로 해소한다. 설계를 런의 첫
# 스테이지로 두는 런은 경로를 파생하는 시점에 문서가 없으므로 파일 존재로는 두
# 갈래가 갈리지 않는다. 담을 디렉터리가 레포 밖에만 있는 키가 레포 상대로 떨어지면
# 설계 스테이지는 `<repo>/Users/…` 아래에 문서를 쓰고, 그 뒤 누구도 그것을 찾지 못한다.
DOC_SAVE_N="$DOC"; DOC_KEY_SAVE_N="${DOC_KEY:-}"; DOC_DIR_SAVE_N="${DOC_DIR:-}"; BASE_SAVE_N="$BASE"
PW_DIR="$WORK/polyrepo-ws/docs/server"; mkdir -p "$PW_DIR"
PW_KEY="${PW_DIR#/}/not-yet-written.md"
MFP="$MF_DIR/plan-doc-pending.md"
write_manifest "$MFP" "" "" "" "$PW_KEY"
MANIFEST="$MFP"; RUN_ID="20260825-deadbeef"
derive_paths_from_manifest
check "아직 없는 레포 밖 문서는 절대 경로로 해소한다" "$DOC" "/$PW_KEY"
RB_KEY="plugins/cc-cmds/orchestrator/not-yet-written.md"
write_manifest "$MFP" "" "" "" "$RB_KEY"
derive_paths_from_manifest
check "아직 없는 레포 안 문서는 레포 상대 경로로 해소한다" "$DOC" "$BASE/$RB_KEY"
MANIFEST="$MF"; DOC="$DOC_SAVE_N"; DOC_KEY="$DOC_KEY_SAVE_N"; DOC_DIR="$DOC_DIR_SAVE_N"; BASE="$BASE_SAVE_N"

# --- 21b 설계 스테이지의 술어와 발화 조건 ------------------------------------
# 설계 스테이지는 문서만 내므로 위조 불가능한 술어가 없다. 그래서 저작된 사실
# **둘**을 교차한다 — 스트림의 동결 리터럴과 문서의 동결 상태 줄. 하나만 보면
# 「동결했다고 말하고 쓰지 않은」 스테이지와 「쓰고 말하기 전에 죽은」 스테이지가
# 둘 다 통과한다. 그리고 그 문서 쪽 절반이 재실행 가드이기도 하다 — 동결된 문서
# 위로 다시 디스패치하면 워크스루·리파인먼트 결정을 덮어쓰기 때문이다.
DOC_SAVE21b="$DOC"; RUN_DIR_SAVE21b="${RUN_DIR:-}"
RUN_DIR="$WORK/design-pred"; mkdir -p "$RUN_DIR/log"
DOC="$WORK/design-pred/doc.md"; mkdir -p "$(dirname "$DOC")"
printf '# 문서\n\n**상태**: 수렴중\n' > "$DOC"
if doc_is_frozen "$DOC"; then
  bad "설계 술어" "동결되지 않은 문서를 동결로 읽었다"
else
  ok "동결 상태 줄이 없으면 문서는 동결이 아니다"
fi
printf '%s\n' "$LIT_DESIGN_TERMINAL" > "$RUN_DIR/log/S1design.json"
if predicate_design S1design; then
  bad "설계 술어" "스트림만 동결을 말하는데 통과했다 — 문서 쪽 절반을 보지 않는다"
else
  ok "스트림이 동결을 말해도 문서가 동결이 아니면 통과하지 않는다"
fi
printf '# 문서\n\n**상태**: 동결됨\n' > "$DOC"
if doc_is_frozen "$DOC"; then
  ok "동결 상태 줄이 있으면 문서는 동결이다 (재실행 가드가 서는 자리)"
else
  bad "설계 술어" '동결 상태 줄을 읽지 못했다'
fi
if predicate_design S1design; then
  ok "스트림과 문서가 둘 다 동결을 말하면 술어가 통과한다"
else
  bad "설계 술어" "두 사실이 다 있는데 통과하지 않았다"
fi
: > "$RUN_DIR/log/S1design.json"
if predicate_design S1design; then
  bad "설계 술어" "문서만 동결인데 통과했다 — 스트림 쪽 절반을 보지 않는다"
else
  ok "문서가 동결이어도 스트림이 동결을 말하지 않으면 통과하지 않는다"
fi
DOC="$DOC_SAVE21b"; RUN_DIR="$RUN_DIR_SAVE21b"

# 발화 조건의 나머지 절반은 매니페스트의 얼린 실행 계획이다. `design_required` 는
# `false` 가 유의미한 값이라 `// ` 기본값으로 접으면 안 된다 — jq 의 `//` 는
# `false` 를 부재로 다루므로 그 접기가 곧 「선언된 false 를 못 읽음」이다.
MFDSG="$WORK/mf-design.md"
write_manifest "$MFDSG" "" "" main "docs/x.md"
MANIFEST_SAVE21b="$MANIFEST"; MANIFEST="$MFDSG"
check "실행 계획 JSON 이 통째로 읽힌다" \
  "$(manifest_plan_json | tr -d ' \n')" '{"steps":["audit","implement"]}'
check "선언되지 않은 design_required 는 null 이다" \
  "$(manifest_plan_field '.design_required')" "null"
MFDSG2="$WORK/mf-design2.md"
sed 's/{ "steps": \["audit", "implement"\] }/{ "design_required": false, "steps": ["audit"] }/' "$MFDSG" > "$MFDSG2"
MANIFEST="$MFDSG2"
check "선언된 false 는 false 로 읽힌다 (부재로 접히지 않는다)" \
  "$(manifest_plan_field '.design_required')" "false"
MANIFEST="$MANIFEST_SAVE21b"

# 구속 집합의 설계 로스터 행. 무인 설계 스테이지가 이 행으로 팀을 기계적으로 짜므로
# 런 도중 행을 덧붙일 수 있으면 사람 없이 팀을 짠 것과 같다 — 그래서 다이제스트가
# 움직여야 한다. 그리고 행이 없는 매니페스트는 0바이트여야 진행 중인 런이 부적합이
# 되지 않는다. 메모 판독기와 파일 판독기가 같은 바이트를 내는지도 함께 잰다 — 메모
# 태그의 구분자가 탭이 아니면 메모 쪽만 조용히 빈 값을 낸다.
MFROS="$WORK/mf-roster.md"
write_manifest "$MFROS"
MANIFEST_SAVE21r="$MANIFEST"; MANIFEST="$MFROS"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
bd_noros=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
printf -- '- `설계 로스터` | 역할=architecture | 범위=구조 | 모델=opus\n' >> "$MFROS"
check "픽스처가 실제로 로스터 행을 얻었다 (아래가 공허하지 않다)" \
  "$(manifest_design_roster_rows_anywhere | grep -c .)" "1"
bd_ros=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_ros" = "$bd_noros" ]; then
  bad "구속 집합 감도" "설계 로스터 행을 더했는데 다이제스트가 그대로다 — 런 도중 팀을 바꿀 수 있다"
else
  ok "설계 로스터 행이 생기면 구속 다이제스트가 움직인다"
fi
manifest_snapshot_take
check "메모 판독기가 파일 판독기와 같은 로스터 행을 낸다" \
  "$(manifest_design_roster_rows_anywhere)" "$(grep -E '^- `설계 로스터`' "$MFROS")"
check "메모가 켜진 상태의 다이제스트가 파일 판독과 같다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_ros"
MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
grep -v '^- `설계 로스터`' "$MFROS" > "$MFROS.t" && mv "$MFROS.t" "$MFROS"
check "로스터 행이 없으면 그 행을 얼리기 전과 같은 바이트다 (진행 중인 런이 부적합이 되지 않는다)" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_noros"

# 구속 집합의 선행 착지 행. 계획 행위가 이 행으로 원장 밖에서 착지한 선행을 들여오므로
# 런 도중 행을 덧붙일 수 있으면 사람이 확인하지 않은 선행 위에 슬라이스가 파견된다 —
# 그래서 다이제스트가 움직여야 하고, 행이 없으면 0바이트여야 한다.
printf -- '- `선행 착지` | 슬라이스=SA | 원격 슬러그=o/r | 머지 커밋=%s\n' 0123456789abcdef0123456789abcdef01234567 >> "$MFROS"
check "픽스처가 실제로 선행 착지 행을 얻었다 (아래가 공허하지 않다)" \
  "$(manifest_predecessor_landing_rows | grep -c .)" "1"
bd_pl=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_pl" = "$bd_noros" ]; then
  bad "구속 집합 감도" "선행 착지 행을 더했는데 다이제스트가 그대로다 — 런 도중 선행을 들일 수 있다"
else
  ok "선행 착지 행이 생기면 구속 다이제스트가 움직인다"
fi
manifest_snapshot_take
check "메모 판독기가 파일 판독기와 같은 선행 착지 행을 낸다" \
  "$(manifest_predecessor_landing_rows)" "$(grep -E '^- `선행 착지`' "$MFROS")"
check "메모가 켜진 상태의 선행 착지 다이제스트가 파일 판독과 같다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_pl"
MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
grep -v '^- `선행 착지`' "$MFROS" > "$MFROS.t" && mv "$MFROS.t" "$MFROS"
check "선행 착지 행이 없으면 그 행을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_noros"

# 구속 집합의 출처 티켓 행. 이 런의 PR 이 닫거나 참조할 이슈를 이 행이 정하므로 런
# 도중 행을 덧붙일 수 있으면 사람이 지목하지 않은 이슈가 닫힌다. 그래서 다이제스트가
# 움직여야 하고, 행이 없으면 0바이트여야 진행 중인 런이 부적합이 되지 않는다.
printf -- '- `출처 티켓` | 트래커=github | 참조=Nharu/cc-cmds#7\n' >> "$MFROS"
check "픽스처가 실제로 출처 티켓 행을 얻었다 (아래가 공허하지 않다)" \
  "$(manifest_source_ticket_rows | grep -c .)" "1"
bd_st=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_st" = "$bd_noros" ]; then
  bad "구속 집합 감도" "출처 티켓 행을 더했는데 다이제스트가 그대로다 — 런 도중 닫을 이슈를 바꿀 수 있다"
else
  ok "출처 티켓 행이 생기면 구속 다이제스트가 움직인다"
fi
check "구속 집합이 출처 티켓 행을 자기 접두로 싣는다" \
  "$( { binding_set_bytes | grep -c '^srcticket' || true; } )" "1"
manifest_snapshot_take
check "메모 판독기가 파일 판독기와 같은 출처 티켓 행을 낸다" \
  "$(manifest_source_ticket_rows)" "$(grep -E '^- `출처 티켓`' "$MFROS")"
check "메모가 켜진 상태의 출처 티켓 다이제스트가 파일 판독과 같다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_st"
MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
MFST_DIG="$WORK/mf-st-digest.md"
write_manifest "$MFST_DIG" "" "$bd_st"
printf -- '- `출처 티켓` | 트래커=github | 참조=Nharu/cc-cmds#8\n' >> "$MFST_DIG"
st_dig_out=$( ( MANIFEST="$MFST_DIG"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 ); st_dig_rc=$?
case "$st_dig_rc/$st_dig_out" in
  0/*) bad "구속 다이제스트 불일치" "얼린 뒤 바뀐 출처 티켓 행이 통과했다" ;;
  *"구속 다이제스트가 얼린 집합과 일치하지 않습니다"*"베이스 설계·출처 티켓·세그먼트 입양"*)
    ok "얼린 뒤 바뀐 출처 티켓 행은 구속 다이제스트에서 거부되고 문면이 그 행을 부른다" ;;
  *) bad "구속 다이제스트 불일치" "$st_dig_out" ;;
esac
grep -v '^- `출처 티켓`' "$MFROS" > "$MFROS.t" && mv "$MFROS.t" "$MFROS"
check "출처 티켓 행이 없으면 그 행을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_noros"

# 구속 집합의 머지 입양 행. 행의 머지 커밋과 PR 헤드가 계획 act 의 리뷰 의무가 되므로,
# 런 도중 행을 고쳐 쓸 수 있으면 사람이 지목하지 않은 머지를 리뷰하고 그 의무를 닫는다.
md_a=$(printf 'a%.0s' $(seq 40)); md_b=$(printf 'b%.0s' $(seq 40))
printf -- '- `머지 입양` | 세그먼트=I1 | 대상=main | PR=7 | 머지 커밋=%s | PR 헤드=%s | 출처 런=-\n' "$md_a" "$md_b" >> "$MFROS"
check "픽스처가 실제로 머지 입양 행을 얻었다 (아래가 공허하지 않다)" \
  "$(manifest_merge_adoption_rows | grep -c .)" "1"
bd_md=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
if [ "$bd_md" = "$bd_noros" ]; then
  bad "구속 집합 감도" "머지 입양 행을 더했는데 다이제스트가 그대로다 — 런 도중 리뷰할 머지를 바꿀 수 있다"
else
  ok "머지 입양 행이 생기면 구속 다이제스트가 움직인다"
fi
check "구속 집합이 머지 입양 행을 자기 접두로 싣는다" \
  "$( { binding_set_bytes | grep -c '^mergeadopt' || true; } )" "1"
manifest_snapshot_take
check "메모 판독기가 파일 판독기와 같은 머지 입양 행을 낸다" \
  "$(manifest_merge_adoption_rows)" "$(grep -E '^- `머지 입양`' "$MFROS")"
MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
grep -v '^- `머지 입양`' "$MFROS" > "$MFROS.t" && mv "$MFROS.t" "$MFROS"
check "머지 입양 행이 없으면 그 행을 얼리기 전과 같은 바이트다" \
  "$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)" "$bd_noros"
unset md_a md_b bd_md
MANIFEST="$MANIFEST_SAVE21r"

# --- 21c 설계 팔의 발화 조건과 재개 판별 — 팔을 태운다 ------------------------
# 발화 조건은 문서 부재이고, 재개 판별은 이 런 원장의 설계 스테이지 stage-result
# 행이다. 동결 줄은 둘 중 어느 쪽도 아니다 — 사람이 쓴 문서에도 그 줄이 없어서, 그
# 줄의 부재를 가드로 읽던 판본은 기존 문서마다 발화했다. 앞 판본의 단언은 문자열
# grep 이라 분기 순서가 바뀌어도 초록이었으므로, 여기서는 파견을 스텁하고 팔을
# 실제로 부른다. 스텁이 하네스의 정의를 덮지 않도록 한 케이스를 한 서브셸에서 돈다.
ARM21="$WORK/design-arm"; mkdir -p "$ARM21"
MFARM="$ARM21/manifest.md"
write_manifest "$MFARM" "" "" main "docs/x.md"
sed 's/{ "steps": \["audit", "implement"\] }/{ "design_required": true, "steps": ["design", "audit"] }/' \
  "$MFARM" > "$MFARM.t" && mv "$MFARM.t" "$MFARM"
MFARM_OFF="$ARM21/manifest-off.md"
write_manifest "$MFARM_OFF" "" "" main "docs/x.md"
check "팔 픽스처가 실제로 design_required=true 를 얻었다 (아래가 공허하지 않다)" \
  "$(MANIFEST="$MFARM"; manifest_plan_field '.design_required')" "true"

arm21_case() {
  # arm21_case <라벨> <매니페스트> <문서: 없음|사람|동결> <앞선 행 종단 부류 | -> <스테이지 종단 부류> [오케스트레이터 디렉터리]
  local d="$ARM21/$1" mf="$2" docst="$3" prior="$4"
  ARM21_CLASS="$5"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=armrun
    MANIFEST="$mf"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds
    : > "$LEDGER"
    case "$docst" in
      사람) printf '# 사람이 쓴 설계\n\n## 합의된 아키텍처\n\n본문\n' > "$DOC" ;;
      동결) printf '# 설계\n\n**상태**: 동결됨\n' > "$DOC" ;;
      스텁) printf '# 설계\n\n<!-- cc-design-ledger v3\nrow: agentId | state\n- a1 | running\n-->\n' > "$DOC" ;;
    esac
    [ "$prior" = "-" ] || printf -- '- `stage-result` | 세그먼트=- | 스테이지=S1design | 파견 id=S1design | 종단 부류=%s\n' "$prior" >> "$LEDGER"
    [ -z "${6:-}" ] || ORCH_DIR="$6"
    CLI_BIN=true
    dispatch_stage() { printf '%s\t%s\n' "$1" "$2" >> "$d/dispatched"; printf '0' > "$RUN_DIR/$1.rc"; }
    classify_termination() { printf '%s' "$ARM21_CLASS"; }
    predicate_design() { return 0; }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { :; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    # 흡수 호출이 행을 쓴 **뒤에** 오는지를 호출 시점의 원장으로 잰다.
    absorb_stage_judgment() {
      printf '%s %s\n' "$1" "$( { grep -F '스테이지=S1design ' "$LEDGER" || true; } | grep -c .)" >> "$d/absorbed"
    }
    design_arm; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>/dev/null
}
arm21_rc()   { sed -n 's/^rc=//p' "$ARM21/$1/out" | tail -1; }
arm21_disp() { [ -f "$ARM21/$1/dispatched" ] && grep -c . "$ARM21/$1/dispatched" || printf '0'; }

arm21_case off "$MFARM_OFF" 없음 - '정상 완료'
check "design_required 가 없으면 팔은 아무것도 하지 않는다" \
  "$(arm21_rc off)/$(arm21_disp off)/$(grep -c . "$ARM21/off/ledger.md" || true)" "0/0/0"

# P0 의 실측 형태 — 사람이 쓴 동결 줄 없는 문서가 있는 매니페스트.
arm21_case human "$MFARM" 사람 - '정상 완료'
check "사람이 쓴 미동결 문서가 있으면 파견하지 않고 감사로 넘긴다" \
  "$(arm21_rc human)/$(arm21_disp human)" "0/0"
if grep_all_q -F 'kind=design-composition' "$ARM21/human/ledger.md" \
   && grep_all_q -F '기준=문서가 이미 있다' "$ARM21/human/ledger.md" \
   && grep_all_q -F '등급=1' "$ARM21/human/ledger.md"; then
  ok "있는 문서를 건너뛴 결정이 등급 1 자율 승인 행으로 남는다"
else
  bad "설계 팔" "있는 문서를 건너뛰었는데 자율 승인 행이 없다 — 아침에 「설계 불요」와 구별되지 않는다"
fi
arm21_case frozen "$MFARM" 동결 - '정상 완료'
check "동결된 문서도 같은 부재 가드로 건너뛴다 (동결 줄은 가드가 아니다)" \
  "$(arm21_rc frozen)/$(arm21_disp frozen)" "0/0"

arm21_case fresh "$MFARM" 없음 - '정상 완료'
check "문서가 없고 앞선 행이 없으면 한 번 파견한다" \
  "$(arm21_rc fresh)/$(arm21_disp fresh)" "0/1"
check "설계 스테이지는 홈 별칭 루트에서 돈다" \
  "$(cut -f2 "$ARM21/fresh/dispatched" 2>/dev/null)" "$(MANIFEST="$MFARM"; alias_root "$(home_alias)")"
check "파견 뒤 흡수 호출이 stage-result 행이 쓰인 다음에 온다" \
  "$(cat "$ARM21/fresh/absorbed" 2>/dev/null)" "S1design 1"

arm21_case resumed-ok "$MFARM" 동결 '정상 완료' '정상 완료'
check "이 런이 설계를 완주했으면 재개에서 다시 파견하지 않고 이어간다" \
  "$(arm21_rc resumed-ok)/$(arm21_disp resumed-ok)" "0/0"

# P1 의 형태 — 앞선 시도가 중단해 반쯤 진행된 문서를 남겼다. 부재 가드만으로는 이
# 문서가 감사로 넘어간다.
arm21_case resumed-halt "$MFARM" 사람 '의도된 park' '정상 완료'
check "앞선 시도가 중단한 런은 다시 설계하지도 감사로 넘기지도 않고 park 한다" \
  "$(arm21_rc resumed-halt)/$(arm21_disp resumed-halt)/$(grep -c 'S1design run' "$ARM21/resumed-halt/parked" 2>/dev/null || printf 0)" "1/0/1"

# 스폰 시점 스텁은 앞의 셋과 다른 부류다 — 설계가 스스로 만든 파일이고 아직
# 아무 내용도 없다. 존재만으로 건너뛰면 스폰 뒤 죽은 설계가 자기 스텁 때문에
# 다시 파견되지 않으므로, 그 한 부류만 통과시키는지 잰다.
arm21_case stub "$MFARM" 스텁 - '정상 완료'
check "스폰 시점 스텁만 있으면 건너뛰지 않고 파견한다" \
  "$(arm21_rc stub)/$(arm21_disp stub)" "0/1"

# 한도 소진 같은 런 밖 원인은 크래시나 한도 종료로 기록되는데, 그 시도가 남긴 것이
# 스텁뿐이면 덮어쓸 것이 없다. park 하면 런이 그 자리에서 끝난다.
arm21_case resumed-crash "$MFARM" 스텁 '크래시' '정상 완료'
check "앞선 시도가 크래시로 끝났고 저장된 문서가 없으면 다시 파견한다" \
  "$(arm21_rc resumed-crash)/$(arm21_disp resumed-crash)/$(grep -c 'S1design run' "$ARM21/resumed-crash/parked" 2>/dev/null || printf 0)" "0/1/0"

# 반대쪽 — 크래시라도 저장된 문서가 남았으면 덮어쓸 것이 있으므로 park 그대로다.
arm21_case resumed-crash-saved "$MFARM" 사람 '크래시' '정상 완료'
check "크래시라도 저장된 문서가 남았으면 park 한다" \
  "$(arm21_rc resumed-crash-saved)/$(arm21_disp resumed-crash-saved)/$(grep -c 'S1design run' "$ARM21/resumed-crash-saved/parked" 2>/dev/null || printf 0)" "1/0/1"

# 한도 종료 는 크래시와 똑같이 읽는다 — 두 짝 모두.
arm21_case resumed-limit "$MFARM" 스텁 '한도 종료' '정상 완료'
check "앞선 시도가 한도 종료로 끝났고 저장된 문서가 없으면 다시 파견한다" \
  "$(arm21_rc resumed-limit)/$(arm21_disp resumed-limit)/$(grep -c 'S1design run' "$ARM21/resumed-limit/parked" 2>/dev/null || printf 0)" "0/1/0"
arm21_case resumed-limit-saved "$MFARM" 사람 '한도 종료' '정상 완료'
check "한도 종료라도 저장된 문서가 남았으면 park 한다" \
  "$(arm21_rc resumed-limit-saved)/$(arm21_disp resumed-limit-saved)/$(grep -c 'S1design run' "$ARM21/resumed-limit-saved/parked" 2>/dev/null || printf 0)" "1/0/1"

# 프로세스가 죽지 않고 rc 0 으로 끝났는데 산출물이 없는 경우도 같은 모양이다 —
# 팀원이 증인 없이 턴을 끝내 기다릴 작업이 사라졌거나, 저장 직전 턴 경계에서
# 끝났거나, 토론 중에 대기 천장에 잘렸거나. 죽었는지 아닌지는 재시도가 무엇을
# 덮어쓸지에 대해 아무것도 말하지 않으므로, 판별자는 크래시 쪽과 같이 문서다.
arm21_case resumed-hollow "$MFARM" 스텁 '공허한 성공' '정상 완료'
check "앞선 시도가 공허한 성공으로 끝났고 저장된 문서가 없으면 다시 파견한다" \
  "$(arm21_rc resumed-hollow)/$(arm21_disp resumed-hollow)/$(grep -c 'S1design run' "$ARM21/resumed-hollow/parked" 2>/dev/null || printf 0)" "0/1/0"

arm21_case resumed-hollow-saved "$MFARM" 사람 '공허한 성공' '정상 완료'
check "공허한 성공이라도 저장된 문서가 남았으면 park 한다" \
  "$(arm21_rc resumed-hollow-saved)/$(arm21_disp resumed-hollow-saved)/$(grep -c 'S1design run' "$ARM21/resumed-hollow-saved/parked" 2>/dev/null || printf 0)" "1/0/1"

arm21_case halted "$MFARM" 없음 - '의도된 park'
check "파견한 스테이지가 중단하면 런을 park 한다" \
  "$(arm21_rc halted)/$(arm21_disp halted)/$(grep -c 'S1design run' "$ARM21/halted/parked" 2>/dev/null || printf 0)" "1/1/1"

# 존재하지 않는 스킬로 디스패치하면 CLI 가 조용히 종단할 수 있고 게이트는 스킬
# 파일 존재를 검사하지 않는다. 파견 앞의 하드스톱이 그 분기를 닫는지 태워서 본다.
mkdir -p "$ARM21/noskill/orchestrator"
arm21_case noskill "$MFARM" 없음 - '정상 완료' "$ARM21/noskill/orchestrator"
check "스킬 파일이 없으면 파견하지 않고 park 한다" \
  "$(arm21_rc noskill)/$(arm21_disp noskill)/$(grep -c '스킬 파일 부재' "$ARM21/noskill/parked" 2>/dev/null || printf 0)" "1/0/1"

# --- 21c-b 베이스 런 — 설계 → 감사 → 분할에서 끝난다 --------------------------
# 베이스 런에는 세그먼트가 없다. 감사가 끝나면(또는 리더 리포트가 있어 건너뛰면)
# 분할을 띄우고, 어느 경로든 세그먼트 계획 앞에서 돌아온다. 설계 팔은 위에서 따로
# 쟀으므로 여기서는 통과로 스텁하고, 세그먼트 계획의 두 입구에 표지를 단다.
ARMB="$WORK/base-arm"; mkdir -p "$ARMB"
MFB="$ARMB/manifest.md"
write_manifest "$MFB" "" "" main "docs/x.md"
sed 's/{ "steps": \["audit", "implement"\] }/{ "design_required": true, "design_tier": "team-4", "design_scope": "base", "steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "s", "depends_on": ["D1"] }, { "id": "S1", "skill": "split", "summary": "s", "depends_on": ["D1", "A1"] } ] }/' \
  "$MFB" > "$MFB.t" && mv "$MFB.t" "$MFB"
check "베이스 팔 픽스처가 실제로 design_scope=base 를 얻었다 (아래가 공허하지 않다)" \
  "$(MANIFEST="$MFB"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_scope)" "base"

# 「베이스 발행」 행의 선택 필드 ` | 원 티켓=<task id>` — 대상 뒤에, clickup 행에만,
# 영문·숫자·_·- 로. 그 밖은 행 형식 오류이거나 clickup 행 전용이라는 거부다.
bp_check() {   # bp_check <행> — 「rc 마지막줄」
  local m="$ARMB/bp.md" out rc
  cp "$MFB" "$m"; printf '%s\n' "$1" >> "$m"
  out=$( ( MANIFEST="$m"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 ); rc=$?
  printf '%s %s' "$rc" "$(printf '%s\n' "$out" | tail -1)"
}
bp_r=$(bp_check '- `베이스 발행` | 트래커=clickup | 대상=900')
case "$bp_r" in 0\ *) ok "원 티켓 없는 clickup 행이 통과한다 (아래가 공허하지 않다)" ;; *) bad "원 티켓 없는 clickup 행" "$bp_r" ;; esac
bp_r=$(bp_check '- `베이스 발행` | 트래커=clickup | 대상=900 | 원 티켓=86ab_c-1')
case "$bp_r" in 0\ *) ok "원 티켓을 단 clickup 행이 통과한다" ;; *) bad "원 티켓을 단 clickup 행" "$bp_r" ;; esac
for bp_row in '- `베이스 발행` | 트래커=github | 대상=Nharu/cc-cmds | 원 티켓=86ab' '- `베이스 발행` | 트래커=없음 | 대상=- | 원 티켓=86ab'; do
  bp_r=$(bp_check "$bp_row")
  case "$bp_r" in
    0\ *) bad "clickup 이 아닌 행의 원 티켓" "통과했다: $bp_row" ;;
    *"원 티켓 은 clickup 행에만 둡니다"*) ok "clickup 이 아닌 행의 원 티켓은 거부된다 (${bp_row#*트래커=})" ;;
    *) bad "clickup 이 아닌 행의 원 티켓" "$bp_r" ;;
  esac
done
for bp_row in '- `베이스 발행` | 트래커=clickup | 대상=900 | 원 티켓=' '- `베이스 발행` | 트래커=clickup | 원 티켓=86ab | 대상=900'; do
  bp_r=$(bp_check "$bp_row")
  case "$bp_r" in
    0\ *) bad "원 티켓 형식 오류" "통과했다: $bp_row" ;;
    *"「베이스 발행」 행의 형식이 어긋났습니다"*"원 티켓=<task id>"*) ok "원 티켓 형식 오류는 행 형식 오류다 (${bp_row#*트래커=})" ;;
    *) bad "원 티켓 형식 오류" "$bp_r" ;;
  esac
done

# 티켓 배달 런 — 그래프는 베이스 런과 같고 분할에서 끝난다. 절단점은 전 대상 커밋이고
# 대상 맵 다이제스트가 대상 행을 덮으므로 그 값을 행과 함께 다시 잰다.
TKD="$WORK/ticket-delivery"; mkdir -p "$TKD"
TK_STEPS='"steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "s", "depends_on": ["D1"] }, { "id": "S1", "skill": "split", "summary": "s", "depends_on": ["D1", "A1"] } ]'
TK_HEAD='"design_required": true, "design_tier_judged": "team-4", "design_tier": "team-4", "design_heavy_reasons": ["세 티켓의 계약"], "estimated_files": 9'
TK_PLAN="{ $TK_HEAD, \"design_scope\": \"single\", \"design_path\": \"solo-audit\", \"design_delivery\": \"tickets\", $TK_STEPS }"
TK_PUB='- `베이스 발행` | 트래커=없음 | 대상=-'
tk_manifest() {   # tk_manifest <출력> <계획 json> [절단점] — 대상 절단점과 그 다이제스트를 함께 맞춘다
  local out="$1" plan="$2" cut="${3:-커밋}" trow tdig
  write_manifest "$out" "" "" main "docs/x.md"
  awk -v p="$plan" -v c="$cut" '
    $0 == "{ \"steps\": [\"audit\", \"implement\"] }" { print p; next }
    index($0, "- `target`") == 1 { sub(/절단점=머지/, "절단점=" c) }
    { print }' "$out" > "$out.t" && mv "$out.t" "$out"
  trow=$(grep -F -- '- `target`' "$out")
  tdig=$(printf '%s\n' "$trow" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
  awk -v d="$tdig" 'index($0, "**대상 맵 다이제스트**:") == 1 { print "**대상 맵 다이제스트**: " d; next } { print }' "$out" > "$out.t" \
    && mv "$out.t" "$out"
}
tk_verdict() {   # tk_verdict <매니페스트> — 「rc 마지막줄」
  local out rc
  out=$( ( MANIFEST="$1"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 ); rc=$?
  printf '%s %s' "$rc" "$(printf '%s\n' "$out" | tail -1)"
}
tk_refused() {   # tk_refused <라벨> <매니페스트> <기대 문면>
  local r; r=$(tk_verdict "$2")
  case "$r" in
    0\ *) bad "$1" "통과했다" ;;
    *"$3"*) ok "$1" ;;
    *) bad "$1" "$r" ;;
  esac
}
MFTK="$TKD/ok.md"; tk_manifest "$MFTK" "$TK_PLAN"; printf '%s\n' "$TK_PUB" >> "$MFTK"
check "티켓 배달 계획은 design_delivery 를 tickets 로, 범위를 single 로 읽는다" \
  "$(MANIFEST="$MFTK"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_delivery)/$(MANIFEST="$MFTK"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_scope)" "tickets/single"
tk_r=$(tk_verdict "$MFTK")
case "$tk_r" in 0\ *) ok "티켓 배달 그래프와 베이스 발행 행 하나가 통과한다" ;; *) bad "티켓 배달 그래프" "$tk_r" ;; esac
if ( MANIFEST="$MFTK"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_split_run ); then
  ok "티켓 배달 런은 분할에서 끝나는 런이다"
else
  bad "manifest_split_run" "티켓 배달 런을 분할 런으로 읽지 않았다"
fi
MFTK_NOKEY="$TKD/nokey.md"; write_manifest "$MFTK_NOKEY"
check "키 없는 계획은 slices 로 읽고 분할 런이 아니다" \
  "$(MANIFEST="$MFTK_NOKEY"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_delivery)/$( (MANIFEST="$MFTK_NOKEY"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_split_run) && echo 분할 || echo 아님)" "slices/아님"

MFTK_NOPUB="$TKD/nopub.md"; tk_manifest "$MFTK_NOPUB" "$TK_PLAN"
tk_refused "티켓 배달 런은 베이스 발행 행을 요구한다" "$MFTK_NOPUB" "design_delivery 가 tickets 인데 「베이스 발행」 행이 0개입니다"

MFTK_G="$TKD/graph.md"; tk_manifest "$MFTK_G" "{ $TK_HEAD, \"design_scope\": \"single\", \"design_path\": \"solo-audit\", \"design_delivery\": \"tickets\", \"steps\": [ { \"id\": \"D1\", \"skill\": \"design\", \"summary\": \"s\", \"depends_on\": [] }, { \"id\": \"A1\", \"skill\": \"design-audit\", \"summary\": \"s\", \"depends_on\": [\"D1\"] }, { \"id\": \"I1\", \"skill\": \"implement\", \"summary\": \"s\", \"depends_on\": [\"D1\", \"A1\"] } ] }"
printf '%s\n' "$TK_PUB" >> "$MFTK_G"
tk_refused "분할로 끝나지 않는 티켓 배달 그래프는 거부된다" "$MFTK_G" "design_delivery 가 tickets 인 런의 단계 그래프는"

MFTK_B="$TKD/base.md"; tk_manifest "$MFTK_B" "{ $TK_HEAD, \"design_scope\": \"base\", \"design_path\": \"none\", \"design_delivery\": \"tickets\", $TK_STEPS }"
printf '%s\n' "$TK_PUB" >> "$MFTK_B"
tk_refused "tickets 이면서 범위가 base 인 계획은 거부된다" "$MFTK_B" "design_delivery 가 tickets 인데 design_scope 가 base 입니다"

MFTK_BD="$TKD/basedesign.md"; tk_manifest "$MFTK_BD" "$TK_PLAN"; printf '%s\n' "$TK_PUB" >> "$MFTK_BD"
printf -- '- `베이스 설계` | 문서=docs/u.md | sha256=%064d | 티켓=T1\n' 0 >> "$MFTK_BD"
tk_refused "베이스 설계 행이 있는 하위 런은 티켓 배달을 고르지 못한다" "$MFTK_BD" "하위 런은 티켓 배달을 고르지 않습니다"

MFTK_C="$TKD/cut.md"; tk_manifest "$MFTK_C" "$TK_PLAN" 머지; printf '%s\n' "$TK_PUB" >> "$MFTK_C"
tk_refused "절단점이 커밋이 아닌 대상은 거부된다" "$MFTK_C" "대상 home 의 절단점이 커밋이 아닙니다"

MFTK_V="$TKD/value.md"; tk_manifest "$MFTK_V" "{ $TK_HEAD, \"design_scope\": \"single\", \"design_path\": \"solo-audit\", \"design_delivery\": \"chunks\", \"steps\": [ { \"id\": \"D1\", \"skill\": \"design\", \"summary\": \"s\", \"depends_on\": [] }, { \"id\": \"A1\", \"skill\": \"design-audit\", \"summary\": \"s\", \"depends_on\": [\"D1\"] }, { \"id\": \"I1\", \"skill\": \"implement\", \"summary\": \"s\", \"depends_on\": [\"D1\", \"A1\"] } ] }"
tk_refused "목록 밖 design_delivery 값은 검사기에서 거부된다" "$MFTK_V" "(h) design_delivery 가 slices · tickets 중 하나가 아닙니다"

# design_tier_judged 가 없어도 design_delivery 가 있으면 검사기가 돈다. 검사기가 돌지
# 않으면 (h) 가 그 계획에는 공허하다.
MFTK_NJ="$TKD/nojudged.md"; tk_manifest "$MFTK_NJ" "{ \"design_required\": true, \"design_tier\": \"team-4\", \"design_delivery\": \"tickets\", \"design_scope\": \"single\", $TK_STEPS }"
printf '%s\n' "$TK_PUB" >> "$MFTK_NJ"
tk_refused "판정 키 없이 design_delivery 만 있는 계획도 검사기를 지난다" "$MFTK_NJ" "(h) tickets 계획의 design_path 가"
MFTK_NJS="$TKD/nojudged-slices.md"; tk_manifest "$MFTK_NJS" '{ "design_required": false, "design_delivery": "slices", "steps": ["audit", "implement"] }' 머지
tk_r=$(tk_verdict "$MFTK_NJS")
case "$tk_r" in 0\ *) ok "판정 키 없이 slices 만 있는 계획은 통과한다" ;; *) bad "판정 키 없는 slices 계획" "$tk_r" ;; esac

# 출처 티켓 행의 형식. 값은 이 런의 PR 본문에 그대로 들어가므로 형식 밖은 킥오프에서 멈춘다.
st_check() {   # st_check <행> — 「rc 마지막줄」
  local m="$TKD/st.md"
  write_manifest "$m"; printf '%s\n' "$1" >> "$m"
  tk_verdict "$m"
}
for st_row in '- `출처 티켓` | 트래커=github | 참조=Nharu/cc-cmds#12' '- `출처 티켓` | 트래커=clickup | 참조=https://app.clickup.com/t/86ab'; do
  st_r=$(st_check "$st_row")
  case "$st_r" in 0\ *) ok "출처 티켓 행이 통과한다 (${st_row#*트래커=})" ;; *) bad "출처 티켓 행" "$st_r" ;; esac
done
for st_row in '- `출처 티켓` | 트래커=github | 참조=cc-cmds#12' '- `출처 티켓` | 트래커=github | 참조=Nharu/cc-cmds' '- `출처 티켓` | 트래커=clickup | 참조=86ab' '- `출처 티켓` | 트래커=jira | 참조=X-1' '- `출처 티켓` | 참조=Nharu/cc-cmds#12 | 트래커=github'; do
  st_r=$(st_check "$st_row")
  case "$st_r" in
    0\ *) bad "출처 티켓 형식 오류" "통과했다: $st_row" ;;
    *"「출처 티켓」 행의 형식이 어긋났습니다"*) ok "출처 티켓 형식 오류가 거부된다 (${st_row#*| })" ;;
    *) bad "출처 티켓 형식 오류" "$st_r" ;;
  esac
done

armb_case() {
  # armb_case <라벨> <리더 리포트: 있음|없음> <감사 종단 부류> <분할 종단 부류> <분할 술어 0|1> [앞선 감사 행의 종단 부류]
  # 분할 종단 부류는 쉼표로 이어 시도마다 하나씩 준다(마지막 값이 이후 시도에 반복된다).
  local d="$ARMB/$1"
  ARMB_AUDIT="$3"; ARMB_SPLIT="$4"; ARMB_PRED="$5"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=armbrun
    MANIFEST="$MFB"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; DOC_SLUG=x; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG=x; BASE="$d"
    : > "$LEDGER"
    [ -z "${6:-}" ] || printf -- '- `stage-result` | 세그먼트=- | 스테이지=S2 | 파견 id=S2 | 종류=audit | 재수렴 요청=아니오 | 종단 부류=%s |\n' "$6" > "$LEDGER"
    printf '# 설계\n\n**상태**: 동결됨\n' > "$DOC"
    if [ "$2" = "있음" ]; then
      mkdir -p "$d/docs/design-audit"; : > "$d/docs/design-audit/x.reader-1.md"
    fi
    CLI_BIN=true
    design_arm() { return 0; }
    dispatch_stage() { printf '%s\t%s\n' "$1" "$3" >> "$d/dispatched"; printf '0' > "$RUN_DIR/$1.rc"; }
    classify_termination() {
      case "$1" in
        S2) printf '%s' "$ARMB_AUDIT" ;;
        S2split) armb_split_class ;;
        *) printf '크래시' ;;
      esac
    }
    predicate_audit() { return 0; }
    # 지금 시도의 종단 부류 — 파견 기록에 쌓인 S2split 줄 수가 시도 번호다.
    # 드라이버는 술어를 분류보다 먼저 물으므로 둘 다 이것으로 같은 시도를 읽는다.
    armb_split_class() {
      local n c
      n=$( { grep -c "^S2split$(printf '\t')" "$d/dispatched" 2>/dev/null || true; } ); n=${n:-1}
      c=$(printf '%s' "$ARMB_SPLIT" | tr ',' '\n' | sed -n "${n}p")
      [ -n "$c" ] || c=$(printf '%s' "$ARMB_SPLIT" | tr ',' '\n' | tail -1)
      printf '%s' "$c"
    }
    # `시도별` — 그 시도의 종단 부류가 정상 완료일 때만 술어가 선다.
    predicate_split() {
      if [ "$ARMB_PRED" = "시도별" ]; then
        [ "$(armb_split_class)" = "정상 완료" ]
      else
        return "$ARMB_PRED"
      fi
    }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { printf '%s\n' "$*" >> "$d/report"; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    spawn_lineage_release() { :; }
    continue_or_park() { CONTINUE_BLOCKED=""; CONTINUE_PARK_REASON="계속 없음"; return 1; }
    whole_digest() { printf 'x'; }
    grant_field() { printf 'x'; }
    report_path() { printf '%s' "$d/report"; }
    slicing_branch() { printf 'S3\n' >> "$d/s3"; printf '미통치'; }
    plan_via_planner() { printf 'S3\n' >> "$d/s3"; return 1; }
    plan_from_declaration() { printf 'S3\n' >> "$d/s3"; }
    main_loop; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>/dev/null
}
armb_disp()  { { cut -f1 "$ARMB/$1/dispatched" 2>/dev/null || true; } | tr '\n' ' ' | sed 's/ $//'; }
armb_s3()    { [ -f "$ARMB/$1/s3" ] && printf '도달' || printf '없음'; }
armb_row()   { { grep -F '`stage-result`' "$ARMB/$1/ledger.md" 2>/dev/null || true; } | { grep -F -- "$2" || true; } | grep -c . || true; }

armb_case full 없음 '정상 완료' '정상 완료' 0
check "베이스 런은 감사와 분할을 차례로 띄우고 세그먼트 계획 앞에서 돌아온다" \
  "$(armb_disp full)/$(armb_s3 full)/$(sed -n 's/^rc=//p' "$ARMB/full/out")" "S2 S2split/없음/0"
check "베이스 런의 감사는 --base 를 싣는다" \
  "$(grep -c -x -F "S2$(printf '\t')/cc-cmds:design-audit-unattended $ARMB/full/docs/x.md --base" "$ARMB/full/dispatched" || true)" "1"
check "분할은 그 문서로 --split 을 띄운다" \
  "$(grep -c -x -F "S2split$(printf '\t')/cc-cmds:design-base-unattended --split $ARMB/full/docs/x.md" "$ARMB/full/dispatched" || true)" "1"
check "분할 행이 스테이지=S2split · 종류=split 이다" \
  "$(armb_row full '| 세그먼트=- | 스테이지=S2split | 파견 id=S2split | 종류=split |')" "1"
check "감사 행이 스테이지=S2 · 파견 id=S2 · 종류=audit 이다" \
  "$(armb_row full '| 세그먼트=- | 스테이지=S2 | 파견 id=S2 | 종류=audit |')" "1"
check "감사 행이 골격급 과 재수렴 요청 을 싣는다" \
  "$( { grep -F '| 스테이지=S2 |' "$ARMB/full/ledger.md" || true; } | { grep -c -F '| 골격급=미상 | 재수렴 요청=아니오 | 종단 부류=정상 완료 |' || true; })" "1"
check "분할이 끝나면 보고서가 레지스트리 경로를 든다" \
  "$(grep -c "베이스 분할 완료 — $ARMB/full/docs/design-base/x.tickets.md" "$ARMB/full/report" 2>/dev/null || true)" "1"
check "정상 완료한 분할은 park 하지 않는다" "$(grep -c . "$ARMB/full/parked" 2>/dev/null || printf 0)" "0"

armb_case skipped 없음 '정상 완료' '정상 완료' 0 '정상 완료'
check "이 런의 감사가 이미 완주한 베이스 런은 감사를 건너뛰고 분할을 띄운 뒤 돌아온다" \
  "$(armb_disp skipped)/$(armb_s3 skipped)" "S2split/없음"

# 디스크의 리더 리포트는 슬러그만 말하고 어느 판본을 읽었는지는 말하지 않는다 —
# 베이스 런은 그것으로 감사를 건너뛰지 않는다.
armb_case reader-only 있음 '정상 완료' '정상 완료' 0
check "리더 리포트만 있는 베이스 런은 감사를 다시 띄운다" \
  "$(armb_disp reader-only)/$(armb_s3 reader-only)" "S2 S2split/없음"

armb_case split-hollow 없음 '정상 완료' '공허한 성공' 1
check "공허한 성공 분할은 한 번 다시 시도하고, 그것도 서지 않으면 재시도 소진으로 park 한다" \
  "$(armb_disp split-hollow)/$(armb_s3 split-hollow)/$(grep -c '^S2split run 무효화 게이트 park 재시도 소진 — 새 시도도 분할 술어 불성립' "$ARMB/split-hollow/parked" 2>/dev/null || true)" "S2 S2split S2split/없음/1"

armb_case split-retry 없음 '정상 완료' '공허한 성공,정상 완료' 시도별
check "공허한 성공 뒤 새 시도가 완주하면 park 하지 않는다" \
  "$(armb_disp split-retry)/$(grep -c . "$ARMB/split-retry/parked" 2>/dev/null || printf 0)" "S2 S2split S2split/0"

armb_case split-halt 없음 '정상 완료' '의도된 park' 1
check "중단한 분할은 중단 기록을 들고 park 한다" \
  "$(grep -c '^S2split run 무효화 게이트 park 중단 기록 존재' "$ARMB/split-halt/parked" 2>/dev/null || true)" "1"

armb_case audit-halt 없음 '의도된 park' '정상 완료' 0
check "감사가 중단하면 분할을 띄우지 않고 park 한다" \
  "$(armb_disp audit-halt)/$(armb_s3 audit-halt)/$(grep -c '^S2 run 무효화 게이트 park 중단 기록 존재' "$ARMB/audit-halt/parked" 2>/dev/null || true)" "S2/없음/1"

# 드라이버가 쓴 그 행들을 게이트의 종료 조건 1 베이스 갈래가 읽는다. 드라이버의 감사
# 스테이지 이름은 `S2`, 분할은 `S2split` 이고 계획의 단계 id 는 A1·S1 이므로, 갈래가
# 그 대응을 모르면 감사가 죽은 드라이버 런이 무효로 정산되지 못한다.
armb_c1() {
  local d="$ARMB/$1"
  bash -c 'CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null; MANIFEST="$2"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
           LEDGER="$3"; RUN_DIR="$4"; DOC="$5"; gate_base_split_unmet' \
    _ "$(dirname "$DRIVER")/gate.sh" "$MFB" "$d/ledger.md" "$d/run" "$d/docs/x.md" 2>/dev/null
}
case "$(armb_c1 audit-halt)" in
  "1 베이스 분할이 더는 파견되지 않습니다 — A1 · 종단 부류 의도된 park · "*) ok "드라이버의 감사 park 행으로 조건 1 이 무효 줄을 낸다" ;;
  *) bad "드라이버의 감사 park 행으로 조건 1 이 무효 줄을 낸다" "$(armb_c1 audit-halt)" ;;
esac
# 감사를 건너뛴 런에는 감사 행이 없다 — 분할 행만으로 판정한다. 술어가 읽는 두 산출물
# (분할 스트림의 종단 문면과 문서에 맞는 레지스트리)을 드라이버가 두는 자리에 둔다.
mkdir -p "$ARMB/skipped/run/log" "$ARMB/skipped/docs/design-base"
printf '%s\n' "$LIT_SPLIT_TERMINAL" > "$ARMB/skipped/run/log/S2split.json"
{
  printf '<!-- cc-design-base-tickets v1; doc-sha256=%s; tracker=없음; -->\n' "$(shasum -a 256 "$ARMB/skipped/docs/x.md" | cut -d' ' -f1)"
  printf -- '- `베이스` | id=B | 상태=문서만 | 대상=-\n'
  printf '<!-- cc-design-base-tickets: end -->\n'
} > "$ARMB/skipped/docs/design-base/x.tickets.md"
check "감사를 건너뛴 드라이버 런은 분할 행만으로 조건 1 이 선다" "$(armb_c1 skipped)" ""
rm -f "$ARMB/skipped/docs/design-base/x.tickets.md"
case "$(armb_c1 skipped)" in
  "1 베이스 분할이 끝나지 않았습니다 — S1 · 종단 부류 정상 완료, 분할 술어 불성립") ok "레지스트리가 없으면 같은 런이 미충족 줄을 낸다" ;;
  *) bad "레지스트리가 없으면 같은 런이 미충족 줄을 낸다" "$(armb_c1 skipped)" ;;
esac

# 레지스트리 술어 — 분할 행의 종단 부류와 조건 1 이 함께 기대는 한 함수. 첫 줄이 이
# 문서의 현재 바이트를 가리키고, 트래커에 맞는 상태로 모든 행이 닫히고, 끝 줄이
# 있어야 완결이다.
REGB="$ARMB/reg"; rm -rf "$REGB"; mkdir -p "$REGB/docs/design-base"
printf '# 베이스\n' > "$REGB/docs/b.md"
regb_sha=$(shasum -a 256 "$REGB/docs/b.md" | cut -d' ' -f1)
regb_write() {
  # regb_write <트래커> <베이스·티켓 상태> <관계 상태> [끝 줄 생략]
  {
    printf '<!-- cc-design-base-tickets v1; doc-sha256=%s; tracker=%s; -->\n' "$regb_sha" "$1"
    printf -- '- `베이스` | id=B | 상태=%s | 대상=x\n' "$2"
    printf -- '- `티켓` | id=T1 | 상태=%s | 제목=하나\n' "$2"
    printf -- '- `관계` | T1 → B | 상태=%s\n' "$3"
    [ -n "${4:-}" ] || printf '<!-- cc-design-base-tickets: end -->\n'
  } > "$REGB/docs/design-base/b.tickets.md"
}
regb_rc() { split_registry_complete "$REGB/docs/b.md" && printf 0 || printf 1; }
regb_write 없음 문서만 문서만
check "레지스트리 — 트래커 없음에서 모두 문서만이면 완결이다" "$(regb_rc)" "0"
regb_write github 발행됨 걸림
check "레지스트리 — github 에서 모두 발행됨·걸림이면 완결이다" "$(regb_rc)" "0"
regb_write github 문서만 걸림
check "레지스트리 — github 인데 문서만 행이 남으면 미완결이다" "$(regb_rc)" "1"
regb_write 없음 문서만 문서만 끝없음
check "레지스트리 — 끝 줄이 없으면 미완결이다" "$(regb_rc)" "1"
regb_write 없음 문서만 문서만
printf '바뀐 줄\n' >> "$REGB/docs/b.md"
check "레지스트리 — 첫 줄의 sha256 이 문서와 다르면 미완결이다" "$(regb_rc)" "1"

# --- 21c-b2 골격급 재수렴 — 감사가 센 골격급이 상한까지 재수렴과 재감사를 부른다 ---
# 감사 보고서 울타리의 골격급 수가 1 이상이고 이 런에서 감사 키의 재수렴 행이
# 상한(`AUDIT_SKELETAL_RECONVERGE_CAP`) 미만이면 감사 행이 `재수렴 요청=예` 를 싣고,
# 드라이버는 `S2R` 재수렴 뒤 같은 스테이지 id 로 다시 감사한다. 재수렴 행이 상한에
# 닿으면 고리가 멈추고, 남은 골격급은 보고서의 상한 도달 줄과 함께 미해결 이슈로 남는다.
SKD="$WORK/skeletal-arm"
skd_case() {
  # skd_case <라벨> <감사 시도별 골격급, 쉼표> [재수렴 술어 0|1] [앞선 원장 행]
  local d="$SKD/$1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs/design-audit"
  SKD_SEQ="$2"; SKD_RPRED="${3:-0}"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=skdrun
    MANIFEST="$MFB"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; DOC_SLUG=docs-x; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG=x; BASE="$d"
    : > "$LEDGER"
    [ -z "${4:-}" ] || printf '%s\n' "$4" > "$LEDGER"
    printf '# 설계\n\n**상태**: 동결됨\n' > "$DOC"
    CLI_BIN=true
    skd_n() { { grep -c "^$1$(printf '\t')" "$d/dispatched" 2>/dev/null || true; }; }
    dispatch_stage() {
      local n k
      printf '%s\t%s\t%s\n' "$1" "$3" "${CC_PIPELINE_AUDIT_PASS-unset}" >> "$d/dispatched"
      printf '0' > "$RUN_DIR/$1.rc"
      n=$(skd_n S2)
      k=$(printf '%s' "$SKD_SEQ" | tr ',' '\n' | sed -n "${n}p")
      [ -n "$k" ] || k=$(printf '%s' "$SKD_SEQ" | tr ',' '\n' | tail -1)
      : > "$d/docs/design-audit/docs-x.reader-1.md"
      printf '%s\n' '# 감사 보고서' "$LIT_AUDIT_SKELETAL_BEGIN" "**골격급 수**: $k" '**합성 요구 후보 수**: 0' \
        '**합성 요구 골격급 수**: 0' '**회차**: 최초' "**문서 sha256**: $(printf '%064d' 0)" "$LIT_AUDIT_SKELETAL_END" \
        > "$d/docs/design-audit/docs-x.md"
    }
    stage_spawn() { printf '%s\t%s\t-\n' "$1" "$3" >> "$d/dispatched"; printf '0' > "$RUN_DIR/$1.rc"; }
    stage_wait_all() { :; }
    predicate_audit() { return 0; }
    predicate_reconverge() { return "$SKD_RPRED"; }
    classify_termination() { [ "$3" = 0 ] && printf '정상 완료' || printf '공허한 성공'; }
    reconverge_row() {
      printf -- "- \`stage-result\` | 세그먼트=- | 스테이지=S1' | 파견 id=%s | 종류=reconverge | 종단 부류=%s |\n" "$2" "$3" >> "$LEDGER"
    }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { printf '%s\n' "$*" >> "$d/report"; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    park_router() { printf 'router %s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    spawn_lineage_release() { :; }
    continue_or_park() { CONTINUE_BLOCKED=""; CONTINUE_PARK_REASON="계속 없음"; return 1; }
    s2_audit_run "/cc-cmds:design-audit-unattended $DOC" "${SKD_FIRST:-audit}"; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>/dev/null
}
skd_disp() { { cut -f1 "$SKD/$1/dispatched" 2>/dev/null || true; } | tr '\n' ' ' | sed 's/ $//'; }
skd_pass() { { awk -F'\t' '$1 == "S2" { print $3 }' "$SKD/$1/dispatched" 2>/dev/null || true; } | tr '\n' ' ' | sed 's/ $//'; }
skd_req()  {
  { grep -F '| 스테이지=S2 |' "$SKD/$1/ledger.md" 2>/dev/null || true; } \
    | sed -n 's/.*| 골격급=\([^ |]*\) | 재수렴 요청=\([^ |]*\) |.*/\1:\2/p' | tr '\n' ' ' | sed 's/ $//'
}
skd_rc()   { sed -n 's/^rc=//p' "$SKD/$1/out"; }

skd_case two-zero '2,0'
check "골격급 2건 감사는 재수렴과 재감사를 한 번 부른다" \
  "$(skd_disp two-zero)/$(skd_rc two-zero)" "S2 S2R S2/0"
check "재수렴 스테이지는 감사 골격급 범위로 뜬다" \
  "$(awk -F'\t' '$1 == "S2R" { print $2 }' "$SKD/two-zero/dispatched")" "/cc-cmds:design-reconverge $SKD/two-zero/docs/x.md 감사 골격급"
check "감사 행 둘이 골격급과 재수렴 요청을 싣는다" "$(skd_req two-zero)" "2:예 0:아니오"
check "감사 스테이지가 최초와 재감사 회차를 받는다" "$(skd_pass two-zero)" "first reaudit"
check "골격급 재수렴이 보고서에 남는다" \
  "$(grep -c '감사가 센 골격급 항목으로 문서를 다시 수렴했다 (S2R)' "$SKD/two-zero/report" 2>/dev/null || true)" "1"

skd_case one-one '1,1,1'
check "재감사가 골격급을 남기면 고리는 상한(재수렴 2회)까지 돈다" \
  "$(skd_disp one-one)/$(skd_req one-one)/$(skd_rc one-one)" "S2 S2R S2 S2R S2/1:예 1:예 1:아니오/0"
check "상한에 닿은 감사는 보고서에 상한 도달 줄을 하나 남긴다" \
  "$(grep -c '재수렴 상한(2회)에 닿아 골격급 1건' "$SKD/one-one/report" 2>/dev/null || true)" "1"
check "상한까지 도는 동안 S2R 은 두 번 뜬다" \
  "$(awk -F'\t' '$1 == "S2R"' "$SKD/one-one/dispatched" | grep -c . || true)" "2"

# 상한은 감사 키의 재수렴 행을 쓴 쪽과 상관없이 센다 — 게이트 모양 행 하나가 한 몫을 쓴다.
skd_case gate-seeded '1,1' 0 "- \`stage-result\` | 세그먼트=- | 스테이지=S2 | 종류=reconverge | 종단 부류=정상 완료 |"
check "게이트 모양 재수렴 행이 있으면 S2R 은 한 번만 더 뜬다" \
  "$(skd_disp gate-seeded)/$(skd_req gate-seeded)/$(skd_rc gate-seeded)/$(skd_pass gate-seeded)" "S2 S2R S2/1:예 1:아니오/0/reaudit reaudit"

skd_case zero '0'
check "골격급 0건 감사는 재수렴 없이 끝난다" \
  "$(skd_disp zero)/$(skd_req zero)/$(skd_pass zero)" "S2/0:아니오/first"

skd_case reconv-hollow '2' 1
check "공허한 골격급 재수렴은 재감사 없이 park 한다" \
  "$(skd_disp reconv-hollow)/$(skd_rc reconv-hollow)/$(grep -c '^S2R run 무효화 게이트 park 골격급 재수렴이 종단 부류 공허한 성공 로 끝났다' "$SKD/reconv-hollow/parked" 2>/dev/null || true)" "S2 S2R/1/1"

SKD_FIRST=reconverge skd_case resumed '0' 0 "- \`stage-result\` | 세그먼트=- | 스테이지=S1' | 파견 id=S2R | 종류=reconverge | 종단 부류=정상 완료 |"
check "이미 정상 종단한 S2R 은 다시 띄우지 않고 재감사한다" \
  "$(skd_disp resumed)/$(skd_pass resumed)/$(skd_rc resumed)" "S2/reaudit/0"

SKD_FIRST=reconverge skd_case resumed-bad '0' 0 "- \`stage-result\` | 세그먼트=- | 스테이지=S1' | 파견 id=S2R | 종류=reconverge | 종단 부류=크래시 |"
check "다르게 끝난 S2R 이 있으면 다시 띄우지 않고 park 한다" \
  "$(skd_disp resumed-bad)/$(skd_rc resumed-bad)/$(grep -c '이 런의 골격급 재수렴이 이미 종단 부류 크래시 로 끝났다' "$SKD/resumed-bad/parked" 2>/dev/null || true)" "/1/1"

# 이 런에 감사 행이 없을 때 보고서 울타리가 다음 행위를 정한다.
skd_fence() {
  # skd_fence <골격급 수> <회차> <sha: 현재|다름>
  local d="$SKD/fence" sha
  mkdir -p "$d/docs/design-audit"
  printf '# 설계\n' > "$d/docs/x.md"
  sha=$(printf '%064d' 0)
  [ "$3" = 현재 ] && sha=$(shasum -a 256 "$d/docs/x.md" | cut -d' ' -f1)
  printf '%s\n' "$LIT_AUDIT_SKELETAL_BEGIN" "**골격급 수**: $1" '**합성 요구 후보 수**: 0' \
    '**합성 요구 골격급 수**: 0' "**회차**: $2" "**문서 sha256**: $sha" "$LIT_AUDIT_SKELETAL_END" \
    > "$d/docs/design-audit/docs-x.md"
  ( DOC="$d/docs/x.md"; DOC_SLUG=docs-x; DOC_BASE="$d"; s2_audit_next_from_fence )
}
check "최초 회차 울타리가 지금 문서에 골격급을 세면 재수렴부터 한다" "$(skd_fence 2 최초 현재)" "reconverge"
check "다른 바이트를 센 울타리면 다시 감사한다" "$(skd_fence 2 최초 다름)" "audit"
check "재감사 회차 울타리는 보고서를 그대로 둔다" "$(skd_fence 2 재감사 현재)" ""
check "재감사 회차 울타리는 문서가 바뀌어도 다시 감사하지 않는다" "$(skd_fence 2 재감사 다름)" ""
check "골격급 0건 울타리는 보고서를 그대로 둔다" "$(skd_fence 0 최초 현재)" ""

# --- 21c-c solo 티어 — 스킬을 고르는 한 함수, 감사를 건너뛰는 갈래, 진입 판정 검사 ---
# 계획의 `design_tier` 가 설계 스킬을 정한다. `solo` 계획은 리드 단독 스킬로 설계하고
# 감사를 띄우지 않으며, 그 밖의 계획은 지금처럼 토론 스킬로 설계하고 감사를 돈다.
# 감사를 건너뛰는 갈래는 동결 줄을 묻는다 — 그 뒤의 세그먼트 계획은 동결을 읽지 않으므로,
# 동결되지 않은 문서는 거기서 멈추지 않으면 감사도 동결도 없이 구현으로 간다.
# `설계 티어` 행은 게이트가 런 개시에 쓰는 행이라 이 드라이버 픽스처의 원장에는 하나도
# 없어야 한다 — 게이트 행의 수는 test-gate 의 티어 절이 센다.
ARMS="$WORK/solo-arm"; mkdir -p "$ARMS"
SOLO_PLAN='{ "design_required": true, "design_tier_judged": "solo", "design_tier": "solo", "design_heavy_reasons": [], "estimated_files": 3, "design_tier_rationale": "한 스크립트 안의 작은 변경", "steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "I1", "skill": "implement", "summary": "s", "depends_on": ["D1"] } ] }'
TEAM2_PLAN='{ "design_required": true, "design_tier": "team-2", "steps": ["design", "audit"] }'
arms_manifest() {
  # arms_manifest <출력> <계획 json> — write_manifest 의 기본 계획 한 줄만 갈아 끼운다.
  write_manifest "$1" "" "" main "docs/x.md"
  awk -v p="$2" '{ if ($0 == "{ \"steps\": [\"audit\", \"implement\"] }") print p; else print }' "$1" > "$1.t" \
    && mv "$1.t" "$1"
}
MFSOLO="$ARMS/solo.md";   arms_manifest "$MFSOLO" "$SOLO_PLAN"
MFTEAM2="$ARMS/team2.md"; arms_manifest "$MFTEAM2" "$TEAM2_PLAN"
check "solo 픽스처가 실제로 design_tier=solo 를 얻었다 (아래가 공허하지 않다)" \
  "$(MANIFEST="$MFSOLO"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_tier)" "solo"
check "선택 함수 — solo 계획은 리드 단독 스킬이다" \
  "$(MANIFEST="$MFSOLO"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_skill)" "design-solo-unattended"
check "선택 함수 — team-2 계획은 토론 스킬이다" \
  "$(MANIFEST="$MFTEAM2"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_skill)" "design-discuss-unattended"
check "선택 함수 — 베이스 계획은 베이스 스킬이다" \
  "$(MANIFEST="$MFB"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_skill)" "design-base-unattended"

arms_arm() {
  # arms_arm <라벨> <매니페스트> <문서: 없음|초안> <스테이지 종단 부류> [이어 진입: 이어]
  # 설계 팔을 한 번 태운다. 파견은 프롬프트를 기록하고, `초안` 이면 스테이지가 `## ` 절과
  # `**상태**: 초안` 을 가진 문서를 쓰고 동결 문구 없이 끝난 모양을 파견 안에서 만든다.
  # 다섯째 인자가 `이어` 이면 디렉터리를 비우지 않고 같은 원장 위로 다시 진입한다.
  local d="$ARMS/$1" mf="$2"
  ARMS_DOC="$3"; ARMS_CLASS="$4"
  [ "${5:-}" = "이어" ] || { rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"; : > "$d/ledger.md"; }
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=armsrun
    MANIFEST="$mf"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds
    CLI_BIN=true
    dispatch_stage() {
      printf '%s\t%s\n' "$1" "$3" >> "$d/dispatched"; printf '0' > "$RUN_DIR/$1.rc"
      [ "$ARMS_DOC" != "초안" ] || printf '# 설계\n\n**상태**: 초안\n\n## 문제\n\n본문\n' > "$DOC"
    }
    classify_termination() { printf '%s' "$ARMS_CLASS"; }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { :; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    continue_or_park() { CONTINUE_BLOCKED=""; CONTINUE_CLASS=""; CONTINUE_PARK_REASON="계속 없음"; return 1; }
    design_arm; printf 'rc=%s\n' "$?"
  ) >> "$d/out" 2>/dev/null
}
arms_disp() { [ -f "$ARMS/$1/dispatched" ] && grep -c . "$ARMS/$1/dispatched" || printf '0'; }

arms_arm solo "$MFSOLO" 없음 '정상 완료'
check "solo 계획의 설계 팔은 리드 단독 스킬을 그 문서로 띄운다" \
  "$( { cut -f2 "$ARMS/solo/dispatched" 2>/dev/null || true; } | { grep -c -F "/cc-cmds:design-solo-unattended $ARMS/solo/docs/x.md " || true; })" "1"
arms_arm team2 "$MFTEAM2" 없음 '정상 완료'
check "team-2 계획의 설계 팔은 토론 스킬을 띄운다 (대조군)" \
  "$( { cut -f2 "$ARMS/team2/dispatched" 2>/dev/null || true; } | { grep -c '^/cc-cmds:design-discuss-unattended ' || true; })" "1"

# 쓰기와 동결 사이에서 끝난 가벼운 스테이지. 첫 진입은 그 시도를 공허한 성공으로 적고
# 멈추며, 다시 들어오면 그 문서 위로 두 번째 파견을 하지 않고 같은 park 갈래로 멈춘다.
arms_arm draft "$MFSOLO" 초안 '공허한 성공'
check "동결 없이 끝난 solo 설계가 공허한 성공 행을 남긴다 (아래가 공허하지 않다)" \
  "$(arms_disp draft)/$( { grep -F '스테이지=S1design ' "$ARMS/draft/ledger.md" || true; } | { grep -c -F '종단 부류=공허한 성공' || true; })" "1/1"
check "그 문서는 동결되지 않은 저장된 문서다" \
  "$(grep -c -x -F '**상태**: 초안' "$ARMS/draft/docs/x.md")/$(grep -c '^## ' "$ARMS/draft/docs/x.md")" "1/1"
: > "$ARMS/draft/parked"
arms_arm draft "$MFSOLO" 초안 '정상 완료' 이어
check "다시 들어온 설계 팔은 두 번째로 파견하지 않는다" "$(arms_disp draft)" "1"
check "그 진입은 S1design 을 런 범위 무효화 게이트 park 로 멈춘다" \
  "$(grep -c '^S1design run 무효화 게이트 park 이 런의 설계 스테이지가 이미 종단 부류 공허한 성공 로 끝났다' "$ARMS/draft/parked" 2>/dev/null || true)" "1"

# 드라이버가 직접 띄운 설계 스테이지가 자기 사다리 기록에 스스로 답하는 흐름. 파견은
# 스테이지가 하는 일을 흉내 낸다 — 자기 시도의 `/ ladder-unsettled` 기록을 쓰고, `selfans`
# 이면 게이트의 스테이지 갈래가 쓰는 꼴의 `답한 주체=스테이지` 중단 답 행을 원장에 더한 뒤
# 문서를 동결하고 동결 문구를 스트림에 낸다. `none` 이면 추천이 (없음) 인 기록만 남긴다.
# 분류기·술어·행 쓰기는 실제 함수라, 드라이버 행 꼴(`파견 id=S1design`, `종류` 없음)의
# `종단 부류` 가 드라이버 경로의 판정이다.
arms_self() {  # arms_self <라벨> <selfans|none>
  local d="$ARMS/$1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"; : > "$d/ledger.md"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=armsself
    MANIFEST="$MFTEAM2"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds
    CLI_BIN=true; ARMS_SELF="$2"
    dispatch_stage() {
      local rec log
      printf '%s\n' "$1" >> "$d/dispatched"
      printf '1\n' > "$RUN_DIR/$1.attempt"; printf '0' > "$RUN_DIR/$1.rc"
      rec=$(halt_record_path "$1"); log=$(stage_log_path "$1")
      printf '# 설계\n\n**상태**: 초안\n\n## 문제\n\n본문\n' > "$DOC"
      printf '%s\n' "<!-- cc-pipeline-halt v1; writer=design-discuss-unattended; reader=orchestrator; stage=$1#1; run=armsself -->" \
        '**스킬**: design-discuss-unattended' '**스텝**: Step 7U / ladder-unsettled' '**분류**: gate-unanswerable' \
        '<!-- /cc-pipeline-halt v1 -->' > "$rec"
      : > "$log"
      if [ "$ARMS_SELF" = selfans ]; then
        printf -- '- `중단 답` | 세그먼트=%s | 중단 기록=%s | 선택지=잔여로 두고 동결 | 답한 주체=스테이지 | 기록 시각=x\n' \
          "$1" "$rec" >> "$LEDGER"
        printf '# 설계\n\n**상태**: 동결됨\n\n## 문제\n\n본문\n' > "$DOC"
        printf '%s\n' "$LIT_DESIGN_TERMINAL" >> "$log"
      fi
      printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"session_id":"sid","total_cost_usd":0}' >> "$log"
    }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { printf '%s\n' "$*" >> "$d/report"; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    continue_or_park() { CONTINUE_BLOCKED=""; CONTINUE_CLASS=""; CONTINUE_PARK_REASON="계속 없음"; return 1; }
    design_arm; printf 'rc=%s\n' "$?"
  ) >> "$d/out" 2>/dev/null
}
arms_self_class() {  # arms_self_class <라벨> — 드라이버 행 꼴 설계 행의 종단 부류들
  { grep -F '| 세그먼트=- | 스테이지=S1design | 파견 id=S1design |' "$ARMS/$1/ledger.md" 2>/dev/null || true; } \
    | sed -n 's/.*종단 부류=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | paste -sd, -
}
arms_self self selfans
check "드라이버 직접 기동에서 스스로 답하고 동결한 설계 시도는 정상 완료 행 하나다" \
  "$(arms_disp self)/$(arms_self_class self)" "1/정상 완료"
check "그 설계 팔은 park 하지 않고 동결을 보고한 뒤 0 으로 끝나 감사로 넘어간다" \
  "$(grep -c . "$ARMS/self/parked" 2>/dev/null || printf 0)/$(grep -c '^설계 문서 동결 — docs/x.md$' "$ARMS/self/report" 2>/dev/null || printf 0)/$(grep -c '^rc=0$' "$ARMS/self/out")" "0/1/1"
arms_self none none
check "드라이버 직접 기동에서 답 행 없이 기록만 남긴 설계 시도는 의도된 park 이고 설계 팔이 멈춘다" \
  "$(arms_self_class none)/$(grep -c '^S1design run 무효화 게이트 park 중단 기록 존재' "$ARMS/none/parked" 2>/dev/null || printf 0)/$(grep -c '^rc=1$' "$ARMS/none/out")" \
  "의도된 park/1/1"

# S2 — 주 루프를 태운다. 설계 팔은 통과로 두고 문서의 동결 여부만 바꾼다.
arms_loop() {
  # arms_loop <라벨> <매니페스트> <문서: 동결|초안> [원장에 미리 둘 행]
  local d="$ARMS/$1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=armsloop
    MANIFEST="$2"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; GRANT=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; DOC_SLUG=x; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG=x; BASE="$d"
    : > "$LEDGER"
    [ -z "${4:-}" ] || printf '%s\n' "$4" >> "$LEDGER"
    case "$3" in
      동결) printf '# 설계\n\n**상태**: 동결됨\n\n## 문제\n\n본문\n' > "$DOC" ;;
      초안) printf '# 설계\n\n**상태**: 초안\n\n## 문제\n\n본문\n' > "$DOC" ;;
    esac
    CLI_BIN=true
    design_arm() { return 0; }
    dispatch_stage() { printf '%s\t%s\n' "$1" "$3" >> "$d/dispatched"; printf '0' > "$RUN_DIR/$1.rc"; }
    classify_termination() { printf '정상 완료'; }
    predicate_audit() { return 0; }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { printf '%s\n' "$*" >> "$d/report"; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    spawn_lineage_release() { :; }
    whole_digest() { printf 'x'; }
    grant_field() { printf 'x'; }
    report_path() { printf '%s' "$d/report"; }
    slicing_branch() { printf 'S3\n' >> "$d/s3"; printf '미통치'; }
    plan_via_planner() { printf 'S3\n' >> "$d/s3"; return 1; }
    main_loop; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>&1
}
arms_s3() { [ -f "$ARMS/$1/s3" ] && printf '도달' || printf '없음'; }
arms_s2() { { cut -f1 "$ARMS/$1/dispatched" 2>/dev/null || true; } | { grep -c -x 'S2' || true; }; }

arms_loop s2-frozen "$MFSOLO" 동결
check "solo 런의 동결 문서는 감사를 띄우지 않고 세그먼트 계획으로 간다" \
  "$(arms_s2 s2-frozen)/$(arms_s3 s2-frozen)" "0/도달"
check "그 건너뜀이 로그 한 줄과 보고서 한 줄로 남는다" \
  "$(grep -c 'S2 감사 건너뜀 — solo 티어 런이 설계한 동결 문서다' "$ARMS/s2-frozen/out" || true)/$(grep -c '^감사 건너뜀 — solo 티어 런이 설계한 문서는 감사하지 않는다' "$ARMS/s2-frozen/report" 2>/dev/null || true)" "1/1"
# 다른 감사 건너뜀 갈래는 `kind=audit-composition` 자율 승인 행을 쓰지만 이 갈래는
# 쓰지 않는다 — 감사를 빼는 것은 얼린 계획의 결정이지 이 런의 결정이 아니다.
check "그 건너뜀은 감사 구성 자율 승인 행을 쓰지 않는다" \
  "$(grep -c -F 'kind=audit-composition' "$ARMS/s2-frozen/ledger.md" || true)" "0"
arms_loop s2-draft "$MFSOLO" 초안
check "solo 런의 동결되지 않은 문서는 감사도 세그먼트 계획도 없이 S2 에서 멈춘다" \
  "$(arms_s2 s2-draft)/$(arms_s3 s2-draft)/$(grep -c '^S2 run 무효화 게이트 park 설계 문서가 동결돼 있지 않다' "$ARMS/s2-draft/parked" 2>/dev/null || true)" "0/없음/1"
arms_loop s2-team2 "$MFTEAM2" 동결
check "team-2 런은 같은 동결 문서로 감사를 띄운다 (대조군)" "$(arms_s2 s2-team2)" "1"
check "드라이버 픽스처의 원장에는 설계 티어 행이 하나도 없다" \
  "$(cat "$ARMS"/*/ledger.md 2>/dev/null | { grep -c -F -e '- `설계 티어` |' || true; })" "0"

# 검사 21 — 진입 판정의 구조. 내린 계획은 드라이버의 시작에서 죽는다.
MFLOW="$ARMS/lowered.md"
arms_manifest "$MFLOW" '{ "design_required": true, "design_tier_judged": "team-4", "design_tier": "solo", "design_heavy_reasons": ["여러 레포에 걸친 계약 변경"], "estimated_files": 9, "steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "I1", "skill": "implement", "summary": "s", "depends_on": ["D1"] } ] }'
if ( MANIFEST="$MFSOLO"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) >/dev/null 2>&1; then
  ok "검사 21 — solo 판정 계획이 매니페스트 검사를 통과한다"
else
  bad "검사 21" "solo 판정 계획이 거부됐다: $( ( MANIFEST="$MFSOLO"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 | tail -1 )"
fi
arms_low=$( ( MANIFEST="$MFLOW"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 ); arms_low_rc=$?
case "$arms_low_rc/$arms_low" in
  0/*) bad "검사 21 — team-4 판정을 solo 로 내린 계획은 죽는다" "통과했다" ;;
  *"진입 판정이 검사기를 통과하지 못했습니다"*"보다 낮습니다"*) ok "검사 21 — team-4 판정을 solo 로 내린 계획은 죽는다" ;;
  *) bad "검사 21 — team-4 판정을 solo 로 내린 계획은 죽는다" "$arms_low" ;;
esac

# 설계 경로 — team-4 단일 설계를 리드 혼자 쓰는 `solo-audit` 는 리드 단독 스킬로 설계하고
# 감사는 그대로 돈다. 키 없는 team-4 계획은 키 이전 계획이라 토론 경로로 읽힌다.
ARMS_T4='"design_required": true, "design_tier_judged": "team-4", "design_tier": "team-4", "design_heavy_reasons": ["세 레포의 계약"], "estimated_files": 12, "design_scope": "single"'
ARMS_T4_STEPS='"steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "A1", "skill": "design-audit", "summary": "s", "depends_on": ["D1"] }, { "id": "I1", "skill": "implement", "summary": "s", "depends_on": ["D1", "A1"] } ]'
MFSPATH="$ARMS/solo-audit.md"; arms_manifest "$MFSPATH" "{ $ARMS_T4, \"design_path\": \"solo-audit\", $ARMS_T4_STEPS }"
MFT4OLD="$ARMS/team4-nokey.md"; arms_manifest "$MFT4OLD" "{ $ARMS_T4, $ARMS_T4_STEPS }"
check "선택 함수 — team-4 solo-audit 계획은 리드 단독 스킬이다" \
  "$(MANIFEST="$MFSPATH"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_path)/$(MANIFEST="$MFSPATH"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_skill)" \
  "solo-audit/design-solo-unattended"
check "선택 함수 — 키 없는 team-4 단일 설계 계획은 discuss-audit 로 읽혀 토론 스킬이다" \
  "$(MANIFEST="$MFT4OLD"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_path)/$(MANIFEST="$MFT4OLD"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; manifest_design_skill)" \
  "discuss-audit/design-discuss-unattended"
arms_arm spath "$MFSPATH" 없음 '정상 완료'
check "solo-audit 계획의 설계 팔은 리드 단독 스킬을 띄운다" \
  "$( { cut -f2 "$ARMS/spath/dispatched" 2>/dev/null || true; } | { grep -c -F "/cc-cmds:design-solo-unattended $ARMS/spath/docs/x.md " || true; })" "1"
if ( MANIFEST="$MFSPATH"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) >/dev/null 2>&1; then
  ok "검사 22 — 로스터 없는 solo-audit 계획은 매니페스트 검사를 통과한다"
else
  bad "검사 22" "solo-audit 계획이 거부됐다: $( ( MANIFEST="$MFSPATH"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 | tail -1 )"
fi
MFSPATHR="$ARMS/solo-audit-roster.md"; cp "$MFSPATH" "$MFSPATHR"
printf -- '- `설계 로스터` | 역할=architecture | 범위=구조 | 모델=opus\n' >> "$MFSPATHR"
arms_ros=$( ( MANIFEST="$MFSPATHR"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; check_manifest ) 2>&1 ); arms_ros_rc=$?
case "$arms_ros_rc/$arms_ros" in
  0/*) bad "검사 22 — 로스터를 지닌 solo-audit 계획은 죽는다" "통과했다" ;;
  *"solo-audit 계획에 「설계 로스터」 행이 있습니다"*) ok "검사 22 — 로스터를 지닌 solo-audit 계획은 죽는다" ;;
  *) bad "검사 22 — 로스터를 지닌 solo-audit 계획은 죽는다" "$arms_ros" ;;
esac

# 감사 공시 — 드라이버의 S2 행 뒤에 행 하나. 앞선 재수렴 행이 있는 키면 회차는 재감사다.
arms_loop s2-spath "$MFSPATH" 동결
arms_disc=$( { grep -F -e '- `감사 공시` |' "$ARMS/s2-spath/ledger.md" 2>/dev/null || true; } )
check "solo-audit 런은 동결 문서로 감사를 띄우고 세그먼트 계획으로 간다" "$(arms_s2 s2-spath)/$(arms_s3 s2-spath)" "1/도달"
check "그 감사가 감사 공시 행 하나를 남긴다" "$(printf '%s' "$arms_disc" | grep -c . || true)" "1"
arms_disc_f() { printf '%s\n' "$arms_disc" | tr '|' '\n' | sed -n "s/^ *$1=//p" | sed 's/[[:space:]]*$//'; }
if [ "$(arms_disc_f 스테이지)/$(arms_disc_f 경로)/$(arms_disc_f 회차)" = "S2/solo-audit/최초" ]; then
  ok "그 행은 S2 의 최초 회차이고 경로는 solo-audit 다"
else
  bad "그 행은 S2 의 최초 회차이고 경로는 solo-audit 다" "${arms_disc:-행 없음}"
fi
check "감사 공시 행은 S2 의 stage-result 행 뒤에 온다" \
  "$(awk '/`stage-result`/ && /스테이지=S2 / { s = NR } /`감사 공시`/ { c = NR } END { print (s && c > s) ? "뒤" : "아님" }' "$ARMS/s2-spath/ledger.md")" "뒤"
arms_loop s2-reaudit "$MFSPATH" 동결 \
  "- \`stage-result\` | 세그먼트=- | 스테이지=S1' | 파견 id=S2R | 종류=reconverge | 종단 부류=정상 완료"
check "재수렴 행이 앞선 키의 감사 공시 행은 재감사 회차다" \
  "$( { grep -F -e '- `감사 공시` |' "$ARMS/s2-reaudit/ledger.md" 2>/dev/null || true; } | { grep -c -F '| 회차=재감사 |' || true; })" "1"

# 토론 패스 — 드라이버의 S1design 행 뒤에 행 하나. 그 행에는 `종류=` 가 없으므로 자리는
# 스테이지 id 로 고르고, 행의 `스테이지` 도 S1design 이다. 말뭉치가 없으면 행이 없다.
arms_dp_arm() {
  # arms_dp_arm <라벨> <말뭉치: 있음|없음> — 토론 계획의 설계 팔을 한 번 태운다.
  local d="$ARMS/$1" w
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/docs"; : > "$d/ledger.md"
  if [ "$2" = "있음" ]; then
    w="$d/run/design/x/witness"; mkdir -p "$w"
    for m in arch risk; do
      printf '제안\n' > "$w/$m.round-1.md"
      printf '입장\nround-3: none\n' > "$w/$m.round-2.md"
    done
  fi
  ( DOC_SLUG=x; arms_arm "$1" "$MFTEAM2" 없음 '정상 완료' 이어 )
}
arms_dp_arm dp-corpus 있음
check "토론 계획의 설계 팔이 토론 패스 행 하나를 남긴다" \
  "$( { grep -F -e '- `토론 패스` |' "$ARMS/dp-corpus/ledger.md" 2>/dev/null || true; } | grep -c . || true)" "1"
check "그 행은 S1design 의 stage-result 행 바로 뒤에 오고 스테이지·팀원·R3 사유를 싣는다" \
  "$(awk 'hit { print; exit } /`stage-result`/ && /스테이지=S1design / { hit = 1 }' "$ARMS/dp-corpus/ledger.md" \
     | tr '|' '\n' | sed -n -e 's/^ *스테이지=//p' -e 's/^ *팀원=//p' -e 's/^ *R3 사유=//p' | sed 's/[[:space:]]*$//' | paste -s -d / -)" \
  "S1design/2/해당 없음"
arms_dp_arm dp-none 없음
check "말뭉치가 없는 설계 팔은 토론 패스 행을 남기지 않는다" \
  "$( { grep -F -e '- `토론 패스` |' "$ARMS/dp-none/ledger.md" 2>/dev/null || true; } | grep -c . || true)" "0"

# --- 21c-2 라우터 경로가 같은 계획을 읽는 자리 — 스냅숏 직렬화와 설계 단계 id ------
# 라우터가 구동하는 런에서는 위 팔이 돌지 않고, 교대는 스냅숏 말고 입력이 없다. 그래서
# 드라이버가 `manifest_plan_field` 로 읽는 같은 얼린 계획을 게이트가 스냅숏의
# `design_required`·`steps` 로 싣고, `--segment -` 설계 파견의 파일 키를 그 계획의 설계
# 단계 id 로 정한다. 드라이버와 게이트가 한 계획을 서로 다르게 읽으면 두 경로가 한 행
# 모양으로 모이지 않으므로, 여기서는 위 팔이 읽은 바로 그 픽스처들을 게이트에 넣는다.
# 선언된 `false` 가 부재로 접히지 않는지도 같은 이유로 잰다.
# 별도 프로세스인 이유는 25h 와 같다 — 게이트를 소싱하면 드라이버가 다시 소싱되며 이
# 하네스의 경로 변수가 초기화된다.
SER21="$WORK/plan-serialize"; mkdir -p "$SER21"
MFOBJ="$SER21/manifest-obj.md"
write_manifest "$MFOBJ" "" "" main "docs/x.md"
sed 's/{ "steps": \["audit", "implement"\] }/{ "design_required": true, "steps": [ { "id": "D1", "skill": "design", "summary": "s", "depends_on": [] }, { "id": "A2", "skill": "design-audit", "summary": "s", "depends_on": ["D1"] } ] }/' \
  "$MFOBJ" > "$MFOBJ.t" && mv "$MFOBJ.t" "$MFOBJ"
MFTWO="$SER21/manifest-two.md"
sed 's/"id": "A2", "skill": "design-audit"/"id": "D2", "skill": "design"/' "$MFOBJ" > "$MFTWO"
cat > "$SER21/burn.sh" <<'SEREOF'
#!/usr/bin/env bash
set -uo pipefail
GATE="$1"; shift
HP="$PATH"
CC_GATE_SOURCE_ONLY=1
export CC_GATE_SOURCE_ONLY
# shellcheck disable=SC1090
. "$GATE" || exit 9
PATH="$HP"
unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
set +e
for mf in "$@"; do
  MANIFEST="$mf"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
  step=$(gate_run_scope_step design) || step="(없음)"
  printf '%s\t%s\t%s\n' "$(gate_snapshot_design_required_json)" "$(gate_snapshot_steps_json)" "$step"
done
SEREOF
ser21=$(bash "$SER21/burn.sh" "$script_dir/gate.sh" "$MFDSG" "$MFDSG2" "$MFARM" "$MFOBJ" "$MFTWO" 2>/dev/null)
ser21_line() { printf '%s\n' "$ser21" | sed -n "${1}p"; }
check "스냅숏 직렬화 — 선언되지 않은 design_required 는 null, 단계는 이름만 있고 id 가 없다" \
  "$(ser21_line 1)" "$(printf 'null\t[{"id":null,"skill":"audit","depends_on":[]},{"id":null,"skill":"implement","depends_on":[]}]\t(없음)')"
check "스냅숏 직렬화 — 선언된 false 는 false 로 실린다 (부재로 접히지 않는다)" \
  "$(ser21_line 2 | cut -f1)" "false"
check "드라이버 팔이 설계를 요구한다고 읽은 픽스처를 게이트도 true 로 싣는다" \
  "$(ser21_line 3 | cut -f1)" "true"
check "id 없는 옛 모양의 설계 단계로는 --segment - 의 파일 키를 정하지 않는다" \
  "$(ser21_line 3 | cut -f3)" "(없음)"
check "스냅숏 직렬화 — 객체 단계의 id·skill·depends_on 이 그대로 실리고 설계 단계 id 가 정해진다" \
  "$(ser21_line 4)" "$(printf 'true\t[{"id":"D1","skill":"design","depends_on":[]},{"id":"A2","skill":"design-audit","depends_on":["D1"]}]\tD1')"
check "설계 단계가 둘인 계획에서는 게이트가 하나를 고르지 않는다" \
  "$(ser21_line 5 | cut -f3)" "(없음)"

# --- 21d 드라이버가 파견한 스테이지의 판단 흡수 --------------------------------
# 흡수는 별도 프로세스가 게이트를 소싱해 한다. 드라이버 셸에 게이트를 들이면 게이트가
# 드라이버를 다시 소싱하며 RUN_DIR·LEDGER·MANIFEST 를 비운다 — 그래서 부른 뒤에도
# 부른 쪽의 값이 그대로인지를 함께 단언한다.
AB21="$WORK/absorb"; mkdir -p "$AB21/log"
MFAB="$AB21/manifest.md"; write_manifest "$MFAB"
printf -- '- `자동 채택` | 판단 부류=설계-쟁점 | 근거=픽스처\n' >> "$MFAB"
ab21_txt='설계 문서를 동결했습니다.
**판단 부류**: 설계-쟁점
**판단 등급**: 1
**판단 기준**: 골격 술어 통과
**판단 되돌리는 법**: cp /tmp/pre.md /tmp/doc.md
**판단 근거**: 항목 3·7 해결'
jq -cn --arg r "$ab21_txt" '{type:"result",subtype:"success",is_error:false,result:$r}' > "$AB21/log/S2ab.json"
jq -cn --arg r '설계 문서를 동결했습니다.' '{type:"result",subtype:"success",is_error:false,result:$r}' > "$AB21/log/S2none.json"
AB21_OUT=$(
  RUN_DIR="$AB21"; LEDGER="$AB21/ledger.md"; MANIFEST="$MFAB"; RUN_ID=abrun; GRANT="$AB21/grant.md"
  : > "$LEDGER"
  absorb_stage_judgment S2none - home >/dev/null 2>&1
  printf 'N %s\n' "$( { grep -F '`자율 승인`' "$LEDGER" || true; } | grep -c .)"
  absorb_stage_judgment S2ab - home >/dev/null 2>&1
  printf 'R %s\n' "$RUN_DIR"
  printf 'L %s\n' "$( { grep -F '`자율 승인`' "$LEDGER" || true; } | tail -1)"
)
check "판단 마커가 없는 종단 메시지는 행을 남기지 않는다" \
  "$(printf '%s\n' "$AB21_OUT" | sed -n 's/^N //p')" "0"
ab21_row=$(printf '%s\n' "$AB21_OUT" | sed -n 's/^L //p')
case "$ab21_row" in
  *kind=judgment*판단\ 부류=설계-쟁점*출처=스테이지\ 방출*)
    ok "드라이버 경로에서 스테이지가 방출한 판단이 자율 승인 행으로 흡수된다" ;;
  *) bad "판단 흡수" "흡수 행이 없거나 모양이 다르다: ${ab21_row:-없음}" ;;
esac
check "흡수 뒤에도 부른 쪽의 RUN_DIR 이 그대로다 (게이트를 드라이버 셸에 들이지 않았다)" \
  "$(printf '%s\n' "$AB21_OUT" | sed -n 's/^R //p')" "$AB21"
if sed 's/#.*//' "$DRIVER" | grep_all_q -E '^[[:space:]]*(\.|source)[[:space:]]+"?\$(ORCH_DIR|GATE_DIR)/gate\.sh'; then
  bad "판단 흡수" "드라이버가 게이트를 자기 셸에 소싱한다 — 런 상태가 조용히 덮인다"
else
  ok "드라이버는 게이트를 자기 셸에 소싱하지 않는다"
fi

# 흡수는 한 팔이 아니라 파견된 스테이지의 stage-result 행 **전부** 바로 다음에 선다.
# 한 팔에서 빠지면 그 팔의 판단은 증상 없이 사라진다. S9 는 스테이지를 띄우지 않는
# 셸 적용이고, `차단=파견 전` 행은 세션을 띄우기 전에 크기로 막은 시도라 대상이 아니다.
AB21_SITES=$(awk -v needle="ledger_row 'stage-result'" '
  pend && !cont {
    if ($0 ~ /^[[:space:]]*$/) next
    if (index($0, "absorb_stage_judgment") == 0) print "MISS " prevln
    pend = 0
  }
  index($0, needle) && index($0, "스테이지=S9") == 0 && index($0, "차단=파견 전") == 0 { pend = 1; prevln = NR; n++ }
  pend { cont = ($0 ~ /\\$/) }
  END { print "N " n+0 }
' "$DRIVER")
check "파견 팔의 stage-result 행 자리가 열이다 — 계속 시도 하나, 베이스 분할 하나, 시각 단계 하나, 재수렴 하나, 리드 수정 하나 포함 (아래 단언이 공허하지 않다)" \
  "$(printf '%s\n' "$AB21_SITES" | sed -n 's/^N //p')" "10"
check "파견 팔의 stage-result 행마다 바로 다음 문장이 흡수 호출이다" \
  "$(printf '%s\n' "$AB21_SITES" | grep -c '^MISS' || true)" "0"

# 드라이버의 stage-result 행 전부(S9 셸 적용 넷, 계속 시도 하나, 베이스 분할 하나, 시각 단계 하나, 재수렴 하나, 리드 수정 하나, 파견 전 크기 차단 하나를 포함해 열다섯)가 압축
# 창·레인·기록자 셋을 싣는다. 게이트 쪽 필드표 린트는 gate.sh 만 읽으므로, 드라이버 열의 방어는
# 이 정적 계수뿐이다 — 한 자리에서 빠지면 그 행은 필드 없는 「실험 이전 행」으로 읽힌다.
# 시각 단계 자리는 조각을 visual_row_pieces 로 VISUAL_ROW_PIECES 배열에 모은 뒤 그 배열로
# 행을 쓰므로, 그 자리는 바로 앞 visual_row_pieces 문장이 싣는 조각으로 판정한다. 앞에 그
# 문장이 없으면 빠진 것으로 센다.
WIN_SITES=$(awk -v needle="ledger_row 'stage-result'" '
  function judge(s, ln) { print (index(s, "압축 창=") && index(s, "레인=") && index(s, "기록자=드라이버") ? "OK" : "MISS " ln) }
  function close_stmt() {
    if (kind == "row") { n++; if (index(buf, "VISUAL_ROW_PIECES")) { judge(vbuf, start); vbuf = "" } else judge(buf, start) }
    else vbuf = buf
    kind = ""; buf = ""
  }
  index($0, needle) { kind = "row"; start = NR; buf = $0; if ($0 !~ /\\$/) close_stmt(); next }
  $0 ~ /^[[:space:]]*visual_row_pieces[[:space:]]/ { kind = "pieces"; buf = $0; if ($0 !~ /\\$/) close_stmt(); next }
  kind != "" { buf = buf " " $0; if ($0 !~ /\\$/) close_stmt() }
  END { print "N " n+0 }
' "$DRIVER")
check "드라이버의 stage-result 호출부가 열다섯이다 (아래 단언이 공허하지 않다)" \
  "$(printf '%s\n' "$WIN_SITES" | sed -n 's/^N //p')" "15"
check "열다섯 호출부 전부가 압축 창·레인·기록자=드라이버 를 싣는다" \
  "$(printf '%s\n' "$WIN_SITES" | grep -c '^MISS' || true)" "0"
# 대기 표지도 같은 문면의 키를 싣는다 — 그 줄은 보유자의 지문과 함께 쓰이므로 뺀다.
check "기록자=드라이버 리터럴 수가 호출부 수와 같다" \
  "$(grep '"기록자=드라이버"' "$DRIVER" | grep -vc '"지문=' || true)" "15"

# The driver hands the run id and both sidecar paths down to every stage. The
# arms re-derived them from the document key, which resolves only for a run
# started from a document, so a manifest run's arm could not reach the grant it
# must read to write a halt record.
for v in CC_PIPELINE_RUN_ID CC_PIPELINE_GRANT CC_PIPELINE_LEDGER CC_PIPELINE_RUN_DIR; do
  if grep -q "$v=" "$DRIVER"; then
    ok "스테이지에 $v 를 넘긴다"
  else
    bad "환경 전달" "$v 가 스테이지로 넘어가지 않는다"
  fi
done

# ---------------------------------------------------------------------------
# 22. 원장의 둘째 필자도 게이트와 같은 필드 정규화를 받는다
#
# `ledger_row` 는 게이트와 같은 파일에 쓰면서 게이트의 바닥을 하나도 거치지
# 않았다. `|` 는 필드를 가르고 개행은 행을 끝내므로, 그 둘을 담은 값은 행 문법을
# 스플라이스한다 — 그리고 이 함수에 닿는 값은 설계 문서의 `선행`·`선언 파일
# 집합`과 모델 출력이라 한국어 산문의 파이프가 예사롭다. 스플라이스된 `segment`
# 행은 지저분한 정도가 아니다: 모든 판독기가 행 텍스트를 `|` 로 가르고 `id=` 를
# 탐욕적으로 잡으므로, 그 행이 어느 세그먼트에 대한 것인지가 바뀐다.
# ---------------------------------------------------------------------------
LEDGER_SAVE="$LEDGER"
LEDGER="$WORK/ledger-norm.md"; : > "$LEDGER"
ledger_row 'segment' "id=SP" "선행=SA|SB" "사유=파이프 | 가 든 산문"
# 행 텍스트를 직접 본다 — `ledger_last` 는 마지막 필드가 아닌 값에 후행 공백을
# 남기므로, 그것으로 재면 정규화가 아니라 판독기의 손질을 재게 된다.
case "$(grep -F 'id=SP' "$LEDGER")" in
  *'| 선행=SA/SB |'*) ok "값 안의 파이프가 슬래시로 바뀐다" ;;
  *) bad "필드 정규화" "$(grep -F 'id=SP' "$LEDGER")" ;;
esac
check "그 행은 여전히 한 줄이다" "$(grep -c . "$LEDGER")" "1"
case "$(grep -F 'id=SP' "$LEDGER")" in
  *'사유=파이프 / 가 든 산문'*) ok "산문 안의 파이프도 새 필드를 만들지 못한다" ;;
  *) bad "필드 정규화" "$(grep -F 'id=SP' "$LEDGER")" ;;
esac
: > "$LEDGER"
ledger_row 'segment' "id=SN" "사유=첫 줄
둘째 줄"
check "값 안의 개행이 행을 끊지 못한다" "$(grep -c . "$LEDGER")" "1"
# 정규화가 값에만 걸리던 동안 두 갈래가 그대로 지나갔다 — 첫 `=` 앞에 든 파이프는
# 키 절반이라 원문으로 다시 붙었고, `=` 가 아예 없는 인자는 `case` 를 통째로 건너뛰었다.
# 첫째는 필드 경계를, 둘째의 개행은 체인된 행 하나를 통째로 위조한다. 필드는 행 텍스트를
# ` | ` 로 갈라 센다 — 판독기가 보는 단위가 그것이다. 마지막 필드는 사슬의 `prev=` 이고,
# 그 값은 원장의 앞 행에 따라 달라지므로 꼴만 잰다.
: > "$LEDGER"
ledger_row 'problem' 'z | 해소 승인=A9'
LR_KEY=$(LC_ALL=C awk -F ' [|] ' '{ print NF; for (i = 2; i <= NF; i++) print $i }' "$LEDGER" \
  | sed -E 's/^prev=[0-9a-f]{64}$/prev=<sha>/')
check "키 절반의 파이프도 슬래시로 바뀌어 필드를 새로 만들지 못한다" \
  "$LR_KEY" "$(printf '3\nz / 해소 승인=A9\nprev=<sha>')"
: > "$LEDGER"
# 위조하는 둘째 줄에도 `=` 를 두지 않는다 — 하나라도 있으면 인자 전체가 키 절반의
# 경로를 타서, 이 단언이 키 절반을 두 번 재고 `=` 없는 갈래는 재지 않는다.
ledger_row 'problem' "id=SQ" 'x
- `자율 승인` | 위조된 행'
check "= 없는 인자의 개행도 행을 끊지 못한다" "$(wc -l < "$LEDGER" | tr -d ' ')" "1"
# 게이트의 작성자도 같은 두 인자를 같은 바이트로 받는다. 별도 프로세스인 이유는 21c-2
# 와 같다 — 게이트를 소싱하면 드라이버가 다시 소싱되며 이 하네스의 경로 변수가 초기화된다.
GA22="$WORK/gate-append-norm"; mkdir -p "$GA22"
cat > "$GA22/burn.sh" <<'GA22EOF'
#!/usr/bin/env bash
set -uo pipefail
GATE="$1"; RD="$2"
HP="$PATH"
CC_GATE_SOURCE_ONLY=1
export CC_GATE_SOURCE_ONLY
# shellcheck disable=SC1090
. "$GATE" || exit 9
PATH="$HP"
unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
set +e
RUN_DIR="$RD"
LEDGER="$RD/ledger-key.md"; : > "$LEDGER"
gate_append 'problem' 'z | 해소 승인=A9' >/dev/null 2>&1
LEDGER="$RD/ledger-bare.md"; : > "$LEDGER"
gate_append 'problem' "id=SQ" 'x
- `자율 승인` | 위조된 행' >/dev/null 2>&1
GA22EOF
bash "$GA22/burn.sh" "$script_dir/gate.sh" "$GA22" </dev/null >/dev/null 2>&1
GA22_KEY=$(LC_ALL=C awk -F ' [|] ' '{ for (i = 2; i <= NF; i++) print $i }' "$GA22/ledger-key.md" 2>/dev/null \
  | grep -cxF 'z / 해소 승인=A9' || true)
check "게이트의 작성자도 키 절반의 파이프를 같은 필드로 접는다" "$GA22_KEY" "1"
check "게이트의 작성자도 = 없는 인자의 개행으로 행을 끊지 않는다" \
  "$(wc -l < "$GA22/ledger-bare.md" 2>/dev/null | tr -d ' ')" "1"
# 두 작성자가 한 원장에 번갈아 써도 사슬이 끊기지 않는다. 드라이버의 행에 `prev=` 가
# 없던 동안에는 드라이버가 한 번 쓰면 그 뒤 게이트의 다음 행부터 사슬이 끊겼다. 판정은
# 게이트의 사슬 검사가 내린다 — 이 하네스가 사슬을 다시 구현하면 같은 착오를 두 번 한다.
GAX="$WORK/gate-alternate"; mkdir -p "$GAX"
GAX_LEDGER="$GAX/ledger.md"
printf '## 실행 %s\n' "$RUN_ID" > "$GAX_LEDGER"
cat > "$GAX/gate.sh" <<'GAXEOF'
#!/usr/bin/env bash
set -uo pipefail
GATE="$1"; RD="$2"; LED="$3"; RID="$4"; VERB="$5"
HP="$PATH"
CC_GATE_SOURCE_ONLY=1
export CC_GATE_SOURCE_ONLY
# shellcheck disable=SC1090
. "$GATE" || exit 9
PATH="$HP"
unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
set +e
RUN_DIR="$RD"; LEDGER="$LED"; RUN_ID="$RID"
case "$VERB" in
  append) gate_append 'problem' "id=GX$6" "사유=게이트 행" >/dev/null 2>&1 ;;
  verify) gate_chain_verify "$LED" "$RID" >/dev/null 2>&1 ;;
esac
GAXEOF
GAX_SAVE="$LEDGER"; LEDGER="$GAX_LEDGER"
ledger_row 'segment' "id=DX1" "상태=계획됨"
bash "$GAX/gate.sh" "$script_dir/gate.sh" "$GAX" "$GAX_LEDGER" "$RUN_ID" append 1 </dev/null >/dev/null 2>&1
ledger_row 'segment' "id=DX2" "상태=계획됨"
bash "$GAX/gate.sh" "$script_dir/gate.sh" "$GAX" "$GAX_LEDGER" "$RUN_ID" append 2 </dev/null >/dev/null 2>&1
LEDGER="$GAX_SAVE"
check "두 작성자가 번갈아 쓴 행이 넷이다" "$(grep -c '^- `' "$GAX_LEDGER")" "4"
bash "$GAX/gate.sh" "$script_dir/gate.sh" "$GAX" "$GAX_LEDGER" "$RUN_ID" verify </dev/null >/dev/null 2>&1
check "게이트와 드라이버가 번갈아 쓴 원장의 사슬이 끊기지 않는다" "$?" "0"
# 위 판정이 무엇이든 0 을 돌려주는 것이 아님을 같은 원장에서 잰다 — 드라이버 행 하나의
# `prev=` 꼬리를 떼면 예전 형상이 되고, 검사는 그것을 끊김으로 읽어야 한다.
sed -E '/id=DX1 /s/ [|] prev=[0-9a-f]{64}$//' "$GAX_LEDGER" > "$GAX/ledger-cut.md"
bash "$GAX/gate.sh" "$script_dir/gate.sh" "$GAX" "$GAX/ledger-cut.md" "$RUN_ID" verify </dev/null >/dev/null 2>&1
GAX_CUT=$?
if [ "$GAX_CUT" != "0" ]; then
  ok "드라이버 행의 prev 를 떼면 사슬 검사가 끊김을 보고한다"
else
  bad "사슬 검사 대조" "prev 를 뗀 원장도 온전하다고 판정함"
fi
# 상한을 넘는 값 하나는 이제 거절이 아니라 사이드카로 빠지고, 행은 기록된다. 이
# 절이 재는 것은 그 처분이 아니라 이 절의 전제다 — 값이 아무리 길어도 행 문법은
# 한 줄로 남는다. 처분 자체는 22b 가 잰다.
LONGV=$(printf '%1100s' '' | tr ' ' 'x')
( ledger_row 'segment' "id=SL" "사유=$LONGV" ) >/dev/null 2>&1
check "상한을 넘는 값 하나는 행을 죽이지 않는다" "$?" "0"
check "그 행은 원장에 한 줄로 남는다" "$(grep -cF 'id=SL' "$LEDGER" || true)" "1"
LEDGER="$LEDGER_SAVE"

# ---------------------------------------------------------------------------
# 22a. 킥오프의 경계 없는 필드는 사이드카로 빠지고 행은 상한 안에 든다
#
# 앞 절의 마지막 단언은 이미 상한을 넘긴 값을 밀어 넣고 거절되는지만 본다. 그것은
# 바닥이 있다는 사실을 재지 여유를 재지 않는다. 그런데 이 상한은 `die` 이고
# `die` 는 `exit 1` 이라, 선언 파일이 스무 개인 평범한 킥오프 하나가 무인 런
# 전체를 첫 행에서 끝냈다 — 한글 경로는 글자당 세 바이트라 그 수는 멀리 있지
# 않다. 게이트는 같은 상한을 도입할 때 목록을 런 디렉터리로 빼는 탈출구를 함께
# 두었고, 이쪽은 바닥만 복제하고 그 탈출구를 복제하지 않았다.
# ---------------------------------------------------------------------------
LEDGER_SAVE="$LEDGER"; RUN_DIR_SAVE="${RUN_DIR:-}"
LEDGER="$WORK/ledger-headroom.md"; : > "$LEDGER"
RUN_DIR="$WORK/rundir-headroom"; mkdir -p "$RUN_DIR"
DECL=""; i=1
while [ "$i" -le 20 ]; do
  DECL="${DECL:+$DECL, }plugins/cc-cmds/오케스트레이터/구현-파일-$i.sh"
  i=$((i + 1))
done
DECLN=$(printf '%s' "$DECL" | wc -c | tr -d ' ')
if [ "${DECLN:-0}" -gt "$RUN_ROW_MAX" ]; then
  ok "선언 목록 자체가 행 상한보다 길다 ($DECLN 바이트 — 여유를 재는 전제다)"
else
  bad "여유 전제" "선언 목록이 $DECLN 바이트뿐이라 이 절이 아무것도 재지 못한다"
fi
( ledger_row 'segment' "id=SH" "상태=계획됨" \
    "선언 파일 집합=$(declared_field_for_row SH "$DECL")" \
    "레포=cc-cmds" "선행=없음" "절단점=커밋" \
    "plan-binding-digest=0000000000000000000000000000000000000000000000000000000000000000" \
    "워크트리=$WORK/wt-SH" ) >/dev/null 2>&1
check "선언 파일이 스무 개인 킥오프 행은 드라이버를 죽이지 않는다" "$?" "0"
ROWLEN=$( { grep -F 'id=SH ' "$LEDGER" || true; } | wc -c | tr -d ' ')
if [ "${ROWLEN:-0}" -gt 0 ] && [ "${ROWLEN:-0}" -le "$RUN_ROW_MAX" ]; then
  ok "그 행은 원장 행 상한 안에 든다 ($ROWLEN 바이트)"
else
  bad "행 길이" "$ROWLEN 바이트 (상한 $RUN_ROW_MAX)"
fi
if [ -f "$RUN_DIR/declared.SH" ] && grep -qF "$DECL" "$RUN_DIR/declared.SH"; then
  ok "전체 목록이 런 디렉터리에 축자로 남는다"
else
  bad "사이드카" "$RUN_DIR/declared.SH 에 전체 목록이 없다"
fi
case "$( { grep -F 'id=SH ' "$LEDGER" || true; } )" in
  *"declared.SH"*) ok "행이 전체 목록이 있는 자리를 지목한다" ;;
  *) bad "사이드카 지목" "$( { grep -F 'id=SH ' "$LEDGER" || true; } )" ;;
esac
# 사이드카를 쓸 수 없을 때 킥오프가 죽으면 고치려는 것과 같은 형상이 된다.
RUN_DIR="$WORK/rundir-absent"
( ledger_row 'segment' "id=SH2" "상태=계획됨" \
    "선언 파일 집합=$(declared_field_for_row SH2 "$DECL")" ) >/dev/null 2>&1
check "런 디렉터리가 없어도 킥오프 행은 써진다" "$?" "0"
# 그리고 바닥 자체는 백스톱으로 남는다. 닿는 조건은 「긴 필드 하나」가 아니라
# 「빼낼 곳이 없고 필드가 여럿」이다 — 사이드카가 써지면 행에는 지목만 남아 넷을
# 실어도 상한 아래로 내려가므로, 런 디렉터리가 없는 상태를 그대로 이어 쓴다. 그
# 때는 이 층에서 더 할 수 있는 것이 없으므로 여전히 거절하고, 거절 문면은 어느
# 필드가 넘쳤는지 이름으로 지목한다.
LONGV2=$(printf '%1100s' '' | tr ' ' 'x')
LONGOUT=$( { ledger_row 'segment' "id=SL2" "사유=$LONGV2" "관측=$LONGV2" \
               "근거=$LONGV2" "비고=$LONGV2"; } 2>&1 || true)
case "$LONGOUT" in
  *"가장 긴 필드는 「사유」"*) ok "상한 거절이 어느 필드가 넘쳤는지 지목한다" ;;
  *) bad "상한 문면" "$LONGOUT" ;;
esac
RUN_DIR="$RUN_DIR_SAVE"
LEDGER="$LEDGER_SAVE"

# ---------------------------------------------------------------------------
# 22b. 상한이 죽이던 자리는 park 로 가는 길이었다
#
# 22a 는 킥오프의 선언 집합 하나에 탈출구를 뒀고 이탈 행에는 두지 않았다. 그
# 행은 선언 집합·실제 편집 집합·이탈 목록 셋을 함께 싣고 셋 다 같은 선언과 함께
# 자라므로, 선언이 긴 세그먼트에서 이탈이 나면 그 행이 상한을 넘었다 — 그리고
# 그 상한은 `die` 였다. 죽는 자리가 하필 park 로 가는 길이라, 정지해야 할 런이
# 정지하는 대신 드라이버째 끝났다.
#
# 그래서 탈출구를 호출부마다 배선하는 대신 `ledger_row` 자신이 흘리게 한다.
# 호출부 배선은 새 writer 가 생길 때마다 같은 누락을 되풀이하고, 그 되풀이가
# 바로 이 절이 재는 결함의 이력이다.
# ---------------------------------------------------------------------------
LEDGER_SAVE="$LEDGER"; RUN_DIR_SAVE="$RUN_DIR"; BASE_SAVE="$BASE"
LEDGER="$WORK/ledger-escape.md"; : > "$LEDGER"
RUN_DIR="$WORK/rundir-escape"; mkdir -p "$RUN_DIR"
BASE="$WORK/base-escape"; mkdir -p "$BASE/docs"
ESC_WT="$WORK/wt-escape"; mkdir -p "$ESC_WT"
( cd "$ESC_WT" && git init -q . && git config user.email t@t && git config user.name t ) \
  >/dev/null 2>&1
# 선언 스무 개와 선언 밖 스무 개. 셋 다 경계가 필요하다는 것이 이 절의 전제이므로
# 세 필드가 모두 필드 상한을 넘도록 양쪽을 함께 키운다. 한글 경로는 글자당 세
# 바이트라 그 수는 멀리 있지 않다.
ESC_DECL=""; i=1
while [ "$i" -le 20 ]; do
  printf 'x\n' > "$ESC_WT/오케스트레이터-구현-$i.sh"
  printf 'x\n' > "$ESC_WT/오케스트레이터-선언밖-$i.sh"
  ESC_DECL="${ESC_DECL:+$ESC_DECL, }오케스트레이터-구현-$i.sh"
  i=$((i + 1))
done
( cd "$ESC_WT" && git add -A && git commit -q -m init ) >/dev/null 2>&1
i=1
while [ "$i" -le 20 ]; do
  printf 'y\n' > "$ESC_WT/오케스트레이터-선언밖-$i.sh"
  i=$((i + 1))
done
# 서브셸로 부르는 것은 실패 처분이 `die` 로 되돌아가도 스위트가 그 자리에서
# 끝나지 않게 하려는 것이다 — 원장·사이드카는 파일이라 서브셸 밖에 남는다.
( fileset_escape SE "$ESC_DECL" "$ESC_WT" ) >/dev/null 2>&1
check "선언이 긴 세그먼트의 이탈이 드라이버를 죽이지 않고 park 를 반환한다" "$?" "1"
ESC_ROW=$( { grep -F 'id=SE ' "$LEDGER" || true; } | tail -1)
case "$ESC_ROW" in
  *'상태=park'*) ok "이탈이 세그먼트를 park 상태로 원장에 남긴다" ;;
  *) bad "이탈 행" "$ESC_ROW" ;;
esac
ESC_LEN=$(printf '%s' "$ESC_ROW" | wc -c | tr -d ' ')
if [ "${ESC_LEN:-0}" -gt 0 ] && [ "${ESC_LEN:-0}" -le "$RUN_ROW_MAX" ]; then
  ok "그 행은 원장 행 상한 안에 든다 ($ESC_LEN 바이트)"
else
  bad "이탈 행 길이" "$ESC_LEN 바이트 (상한 $RUN_ROW_MAX)"
fi
# 세 필드가 각자 제 사이드카를 갖는다. 접두사가 `declared` 로 고정돼 있던 동안은
# 셋 중 하나만 경계를 받았고, 나머지 둘이 같은 행을 그대로 넘겼다.
for pfx in declared actual escape; do
  if [ -f "$RUN_DIR/$pfx.SE" ]; then
    ok "이탈 행의 $pfx 필드가 런 디렉터리에 전체로 남는다"
  else
    bad "이탈 사이드카" "$RUN_DIR/$pfx.SE 가 없다"
  fi
done
# park 에 넘긴 관측 문자열도 같은 경계를 받는다 — `park` 는 제 원장 행을 쓰므로
# 여기서 경계를 주지 않으면 이탈 행을 살려 두고 그 다음 행에서 죽는다.
BLOCKED_ROW=$( { grep -F '대상=SE ' "$LEDGER" || true; } | tail -1)
BLOCKED_LEN=$(printf '%s' "$BLOCKED_ROW" | wc -c | tr -d ' ')
if [ "${BLOCKED_LEN:-0}" -gt 0 ] && [ "${BLOCKED_LEN:-0}" -le "$RUN_ROW_MAX" ]; then
  ok "park 이 쓴 blocked 행도 상한 안에 든다 ($BLOCKED_LEN 바이트)"
else
  bad "blocked 행 길이" "$BLOCKED_LEN 바이트 (상한 $RUN_ROW_MAX)"
fi
# 그리고 `ledger_row` 자신이 흘린다 — 경계를 거치지 않고 들어온 값 하나로 직접
# 부른다. 호출부가 아무것도 하지 않아도 행이 남고 전체 값을 지목한다는 것이
# 구조적 폐쇄의 내용이다.
: > "$LEDGER"
RAWV=$(printf '%1100s' '' | tr ' ' 'z')
( ledger_row 'segment' "id=SR" "사유=$RAWV" ) >/dev/null 2>&1
check "경계 없는 값을 직접 실어도 ledger_row 는 죽지 않는다" "$?" "0"
RAW_ROW=$( { grep -F 'id=SR ' "$LEDGER" || true; } | tail -1)
RAW_LEN=$(printf '%s' "$RAW_ROW" | wc -c | tr -d ' ')
if [ "${RAW_LEN:-0}" -gt 0 ] && [ "${RAW_LEN:-0}" -le "$RUN_ROW_MAX" ]; then
  ok "그 행도 상한 안에 든다 ($RAW_LEN 바이트)"
else
  bad "흘린 행 길이" "$RAW_LEN 바이트 (상한 $RUN_ROW_MAX)"
fi
case "$RAW_ROW" in
  *"(전체: $RUN_DIR/row.segment."*) ok "흘린 행이 전체 값이 있는 자리를 지목한다" ;;
  *) bad "흘림 지목" "$RAW_ROW" ;;
esac
# 상한 아래의 행은 바이트가 달라지지 않는다 — 이것이 흘림이 기존 단언을 조용히
# 바꾸지 않았다는 상한이다. 붙는 것은 사슬의 `prev=` 꼬리 하나뿐이고, 그 해시는 빈
# 원장의 첫 행이므로 이 런의 `## 실행` 표제에서 정해진다.
: > "$LEDGER"
ledger_row 'segment' "id=SS" "상태=계획됨" "레포=cc-cmds"
SS_PREV=$(printf '%s' "## 실행 $RUN_ID" | shasum -a 256 | cut -d' ' -f1)
check "상한 아래 행은 바이트가 그대로다" \
  "$( { grep -F 'id=SS ' "$LEDGER" || true; } )" \
  "- \`segment\` | id=SS | 상태=계획됨 | 레포=cc-cmds | prev=$SS_PREV"
LEDGER="$LEDGER_SAVE"; RUN_DIR="$RUN_DIR_SAVE"; BASE="$BASE_SAVE"

# ---------------------------------------------------------------------------
# 23. `선행` 판독기는 하나이고, 게이트의 것과 같은 어휘를 쓴다
#
# 이 필드의 판독기가 두 파일에 넷 있었고 어느 둘도 일치하지 않았다. 이쪽 셋은
# 널 sentinel 을 토큰이 아니라 값 전체에 대고 검사해 `없음,SA` 가 한쪽에는 실제
# 목록이고 다른 쪽에는 아무것도 아니었으며, 게이트의 판독기는 `-` 를 널로 받지도
# 설계 문서가 적는 `슬라이스 ` 접두사를 벗기지도 않아 한 의존의 한 철자가 이쪽에선
# 한 토큰이고 저쪽에선 미지 토큰 둘이었다 — 그리고 저쪽이 행을 쓸 수 있는지를
# 정하는 바닥이다.
# ---------------------------------------------------------------------------
check "쉼표와 공백 철자가 같은 토큰 집합으로 읽힌다" "$(dep_tokens 'SA, SB')" "SA SB"
check "공백만으로 구분한 철자도 같다" "$(dep_tokens 'SA SB')" "SA SB"
check "슬라이스 접두사가 벗겨진다" "$(dep_tokens '슬라이스 SA, 슬라이스 SB')" "SA SB"
check "널 sentinel 은 토큰 단위로 떨어진다" "$(dep_tokens '없음,SA')" "SA"
check "괄호 친 없음도 널이다" "$(dep_tokens '(없음)')" ""
check "대시도 널이다" "$(dep_tokens '-')" ""
check "빈 값도 널이다" "$(dep_tokens '')" ""
# 세 소비처가 전부 그 하나를 거치는지 — 이 항목의 값은 정규화 자체가 아니라
# 정규화가 한 곳에 있다는 사실이므로, 판독기가 다시 갈라지면 여기서 잡힌다.
for fn in deps_satisfied cross_repo_deps radius_park; do
  if sed -n "/^$fn()/,/^}/p" "$DRIVER" | grep_all_q 'dep_tokens'; then
    ok "$fn 이 dep_tokens 를 거친다"
  else
    bad "선행 판독기" "$fn 이 자기 정규화를 갖고 있다"
  fi
done
# 그리고 게이트의 sentinel 집합과 축자로 같은지. 두 번 적은 합의는 누군가 한쪽을
# 고치기 전까지만 합의이므로, 우연처럼 보이게 두지 않는다.
GATE_SH="$(dirname "$DRIVER")/gate.sh"
sent_run=$(sed -n '/^dep_tokens()/,/^}/p' "$DRIVER" | grep -cF "''|'-'|'없음'|'(없음)'" || true)
sent_gate=$(sed -n '/^gate_dep_tokens()/,/^}/p' "$GATE_SH" | grep -cF "''|'-'|'없음'|'(없음)'" || true)
if [ "${sent_run:-0}" -ge 1 ] && [ "$sent_run" = "$sent_gate" ]; then
  ok "두 판독기의 널 sentinel 집합이 축자로 같다"
else
  bad "sentinel 일치" "run.sh ${sent_run}회 vs gate.sh ${sent_gate}회"
fi
if sed -n '/^gate_dep_tokens()/,/^}/p' "$GATE_SH" | grep_all_q '슬라이스'; then
  ok "게이트의 판독기도 슬라이스 접두사를 벗긴다"
else
  bad "접두사 일치" "게이트 쪽은 여전히 슬라이스 접두사를 토큰의 일부로 읽는다"
fi
# `선행` 하나짜리 목록이 공허하게 충족되지 않는지. 옛 형태는 파이프 오른쪽의
# `read` 가 개행 없는 마지막 줄에서 비영으로 끝나 마지막 항목을 건너뛰었고, 그래서
# 원소가 하나면 의존 가드가 전부 통과해 위상 순회가 임의 순서로 무너졌다.
DONE_SAVE="${RUN_DIR}"
RUN_DIR="$WORK/deps-run"; mkdir -p "$RUN_DIR"
printf 'SA\n' > "$RUN_DIR/done.txt"
if deps_satisfied '없음'; then ok "없음 은 충족으로 읽힌다"; else bad "선행 충족" "없음 이 미충족이 됐다"; fi
if deps_satisfied 'SA'; then ok "착지한 선행 하나는 충족이다"; else bad "선행 충족" "SA 가 done 에 있는데 미충족이다"; fi
if deps_satisfied 'SZ'; then bad "선행 충족" "착지하지 않은 원소 하나짜리 목록이 공허하게 통과했다"; else ok "착지하지 않은 원소 하나짜리 목록은 미충족이다"; fi
if deps_satisfied 'SA,SZ'; then bad "선행 충족" "뒤쪽 원소를 건너뛰었다"; else ok "목록의 뒤쪽 원소도 검사된다"; fi
if deps_satisfied '슬라이스 SA'; then ok "슬라이스 접두사를 쓴 선행도 충족으로 해소된다"; else bad "선행 충족" "접두사가 붙으면 미충족이 된다"; fi
# 둘째 인자는 plan.tsv 다섯째 열의 `머지 순서` 다. 주 루프는 두 목록의 합집합을 읽고,
# 다섯째 열이 없던 계획은 인자 하나로 불려 전과 같이 읽힌다.
if deps_satisfied 'SA' 'SZ'; then bad "선행 충족" "머지 순서 목록을 읽지 않았다"; else ok "머지 순서 의 착지하지 않은 토큰도 미충족이다"; fi
if deps_satisfied '-' '슬라이스 SA'; then ok "착지한 머지 순서 앞 슬라이스는 충족이다"; else bad "선행 충족" "머지 순서 SA 가 done 에 있는데 미충족이다"; fi
if deps_satisfied 'SA' '-'; then ok "대시인 다섯째 열은 널이다"; else bad "선행 충족" "다섯째 열의 - 가 토큰으로 읽혔다"; fi
check "park 문면은 두 종류를 나눠 적는다" "$(deps_unmet_desc 'SA, SB' '슬라이스 SC')" "구현 선행 SA, SB · 머지 순서 SC"
check "머지 순서 만 있는 park 문면" "$(deps_unmet_desc '-' 'SC')" "머지 순서 SC"
RUN_DIR="$DONE_SAVE"

# ---------------------------------------------------------------------------
# 24. 아침 리포트가 게이트의 종단 줄을 싣는다
#
# 열린 물음과 그것이 붙들고 있는 종료 절은 전부 `done` 파일에만 있었고, 사람이
# 읽는 유일한 면인 아침 리포트에는 한 글자도 닿지 않았다. 물음 셋을 남기고 끝난
# 런과 하나도 남기지 않은 런이 같은 리포트를 썼다.
# ---------------------------------------------------------------------------
RUN_DIR_SAVE3="$RUN_DIR"; BASE_SAVE3="$BASE"; RUN_ID_SAVE3="$RUN_ID"
RUN_DIR="$WORK/res-run"; mkdir -p "$RUN_DIR"
BASE="$WORK/res-base"; RUN_ID="resrun"
report_run_residual
if [ -f "$(report_path)" ]; then
  bad "종료 잔여" "done 파일이 없는데 리포트를 만들었다"
else
  ok "done 파일이 없으면 조용히 건너뛴다 (제안하지 않은 런의 정상 경로다)"
fi
printf '2026-09-02T00:00:00Z 종단 — 질의 잔여 2건 · 승인 J-aaaa1111 J-bbbb2222 · 보류 절 K1(J-aaaa1111) K2(J-bbbb2222) · 근거 x\n' \
  > "$RUN_DIR/done"
report_run_residual
RES_REPORT="$(report_path)"
if [ -f "$RES_REPORT" ] && grep_all_q -F '질의 잔여 2건' < "$RES_REPORT"; then
  ok "종단 줄의 질의 잔여가 리포트에 도달한다"
else
  bad "종료 잔여" "$(cat "$RES_REPORT" 2>/dev/null || printf '(리포트 없음)')"
fi
if grep_all_q -F '보류 절 K1(J-aaaa1111) K2(J-bbbb2222)' < "$RES_REPORT"; then
  ok "보류 절 항목과 승인 id 가 축자로 도달한다 (재구성이 아니라 전달이다)"
else
  bad "종료 잔여" "$(cat "$RES_REPORT" 2>/dev/null || printf '(리포트 없음)')"
fi
# 순회 꼬리와 EXIT 경로가 둘 다 이 보고를 부른다. 정상으로 끝난 런에서는 두 경로가
# 겹치므로, 겹침이 아침에 같은 잔여를 두 줄로 만들지 않는지가 두 경로를 둔 값을
# 결정한다.
report_run_residual
res_n=$( { grep -cF '종단 — 질의 잔여 2건' "$RES_REPORT" || true; } )
if [ "${res_n:-0}" = "1" ]; then
  ok "겹쳐 불려도 종단 줄은 리포트에 한 번만 실린다"
else
  bad "종료 잔여" "종단 줄이 ${res_n}회 실렸다 — 두 경로가 같은 줄을 두 번 쓴다"
fi
# 그 두 경로 중 하나가 EXIT 경로다. 순회 꼬리 하나만 있던 동안은 die·신호·예산으로
# 끝난 런이 `done` 파일을 쓰고도 아침 리포트에는 한 글자도 넘기지 못했다 — 무언가
# 잘못된 밤에만 잔여가 사라졌다.
if grep -qF "trap 'run_end_record || true; report_run_residual || true' EXIT" "$DRIVER"; then
  ok "드라이버가 종료 잔여 보고를 EXIT 경로에 건다"
else
  bad "종료 잔여" "EXIT 경로에 보고가 걸려 있지 않다 — 순회 꼬리에 닿지 못한 런의 잔여는 아침에 도달하지 않는다"
fi
RUN_DIR="$RUN_DIR_SAVE3"; BASE="$BASE_SAVE3"; RUN_ID="$RUN_ID_SAVE3"
# 한도 종료 는 런 끝 정산에서 따로 센다. 정산 블록은 main_loop 끝에 있어 그대로
# 구동할 수 없으므로, 그 블록만 뽑아 원장 읽기와 리포트 쓰기를 대신한 채 돌린다.
# N=0 인 런의 보고는 이 줄이 생기기 전과 바이트가 같아야 한다.
settle_block=$(sed -n '/^  local last_cost settled limit_n refusal_n$/,/^  report_run_residual$/p' "$DRIVER" | sed '$d')
settle_run() {  # settle_run <stage-result 행 파일> — 보고 줄을 출력한다
  (
    SETTLE_ROWS="$1"
    run_section_rows() { if [ "$1" = 'stage-result' ]; then cat "$SETTLE_ROWS"; fi; }
    report_append() { printf '%s: %s\n' "$1" "$2"; }
    ledger_row() { :; }
    eval "settle_body() {
$settle_block
}"
    settle_body
  )
}
printf -- '- `stage-result` | 스테이지=S2 | 종단 부류=크래시 |\n- `stage-result` | 스테이지=S3 | 종단 부류=외부 종료 |\n' \
  > "$WORK/settle0.md"
{ cat "$WORK/settle0.md"
  printf -- '- `stage-result` | 스테이지=S4 | 종단 부류=한도 종료 |\n- `stage-result` | 스테이지=S5 | 종단 부류=한도 종료 |\n'
} > "$WORK/settle2.md"
SETTLE_COST='비용: 비용 불명 — 이 런의 cost 행이 없다 · 정산됨(비용 불명) 1건'
if [ -n "$settle_block" ]; then ok "정산 블록을 드라이버에서 뽑았다 (아래가 공허하지 않다)"; else bad "정산 블록" "뽑힌 블록이 비었다"; fi
check "한도 종료 가 없는 런의 정산 보고는 비용 줄 하나뿐이다" "$(settle_run "$WORK/settle0.md")" "$SETTLE_COST"
check "한도 종료 가 있는 런은 그 수를 따로 한 줄로 보고한다" "$(settle_run "$WORK/settle2.md")" \
  "$SETTLE_COST
한도 종료: 2건 — 크래시와 같게 처분, 계정 이동 없음"
{ cat "$WORK/settle0.md"
  printf -- '- `stage-result` | 스테이지=S4 | 종단 부류=거절 종료 |\n'
} > "$WORK/settle3.md"
check "거절 종료 가 있는 런은 그 수를 따로 한 줄로 보고한다" "$(settle_run "$WORK/settle3.md")" \
  "$SETTLE_COST
거절 종료: 1건 — 같은 세션 재부착 1회, 두 번째 거절은 거절 소진 park"
# 종료 요약의 단어. `보류` 는 사람의 답을 기다리는 종료 절의 처분이고 이 계수기는
# 드라이버가 park 한 세그먼트를 센다 — 같은 리포트에 둘 다 나오므로, 한 단어가 두
# 뜻을 가지면 읽는 사람이 줄마다 어느 쪽인지 짐작해야 한다.
if grep -qF 'park ${parked}건' "$DRIVER"; then
  ok "종료 요약이 park 된 세그먼트를 park 이라 부른다"
else
  bad "종료 요약" "park 계수기의 이름이 park 이 아니다"
fi
if grep -qF '보류 ${parked}건' "$DRIVER"; then
  bad "종료 요약" "park 계수기를 아직 보류 라고 부른다 — 종료 절의 보류와 한 단어다"
else
  ok "park 계수기가 종료 절의 보류와 다른 단어를 쓴다"
fi

# ---------------------------------------------------------------------------
# 24b. 고정 그래프 런의 종료 행 — 어느 길로 끝나든 한 자리에서 한 번
#
# 고정 그래프는 종료 행을 하나도 쓰지 않았다. 그래서 단계가 멈춘 런도 토큰도
# `done` 도 표지도 남기지 않았고, 마감 뒤 `end-overdue` 에 닿아 자동 갈래인 `마감`
# 으로 닫혔다 — 사람에게 가야 할 정지가 자동 재킥으로 샜다. 여기서는 종료 자리를
# 진짜 게이트와 함께 태워 토큰을 잰다. 게이트 함수는 `run_gate_call` 이 자식 셸에서
# 소싱하므로 원장과 런 디렉터리만 픽스처로 둔다.
# ---------------------------------------------------------------------------
RE24="$WORK/run-end"; mkdir -p "$RE24"
MFRE="$RE24/manifest.md"
write_manifest "$MFRE" "" "" main "docs/x.md"

re_end_rows() {   # re_end_rows <픽스처 디렉터리> — 종료 행 수
  { grep -F '| 결정=종료 |' "$1/ledger.md" 2>/dev/null || true; } | grep -c . || true
}
re_end_field() {  # re_end_field <픽스처 디렉터리> <키> — 첫 종료 행의 그 필드 값
  { grep -F '| 결정=종료 |' "$1/ledger.md" 2>/dev/null || true; } | sed -n 1p \
    | tr '|' '\n' | sed -n "s/^ *$2=//p" | sed 's/[[:space:]]*$//'
}
re_fresh() {      # re_fresh <라벨> — 새 런 디렉터리와 빈 원장, 플러그인 핀
  local d="$RE24/$1"
  rm -rf "$d"; mkdir -p "$d/run/halt" "$d/run/log" "$d/docs"; : > "$d/ledger.md"
  printf 'digest\tpin0123\n' > "$d/run/plugin-pin"
}
re_case() {
  # re_case <라벨> <셸 본문> — 새 픽스처 위에서 본문을 한 서브셸로 돈다. 본문은
  # 종료 자리가 읽는 RUN_END_* 를 정하고 드라이버 함수를 부른다.
  local d="$RE24/$1"
  re_fresh "$1"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=rerun
    MANIFEST="$MFRE"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; GRANT=""
    RUN_END_ARMED=1; RUN_END_HALT_STAGE=""; RUN_END_ALL_LANDED=""; RUN_END_LOOP_DONE=""; RUN_DEADLINE_ENDED=""
    eval "$2"
  ) > "$d/out" 2>&1
}

# 첫 마감 park 가 런을 끝낸다. 같은 런의 둘째 마감 park 와 주 루프의 끝 자리는 이미
# 종료 토큰이 있으므로 행을 늘리지 않는다.
re_case deadline 'run_deadline_end "첫 마감 park"; run_deadline_end "둘째 마감 park"; run_end_record'
check "고정 그래프 첫 마감 park 가 재킥 원인=마감 종료 행을 한 번만 쓴다" \
  "$(re_end_rows "$RE24/deadline")/$(re_end_field "$RE24/deadline" '재킥 원인')" "1/마감"
check "그 종료 행이 done 을 남긴다" \
  "$([ -s "$RE24/deadline/run/done" ] && printf done)" "done"
re_dl_pair=$(awk '
  /^ *park .*"벽시계 마감 경과/ { open = NR }
  /^ *run_deadline_end "/ { if (open && NR - open <= 2) n++; open = 0 }
  END { print n + 0 }' "$DRIVER")
check "드라이버의 마감 park 세 자리 모두 바로 뒤에서 종료를 부른다" \
  "$( { grep -cE '^ *park .*"벽시계 마감 경과' "$DRIVER" || true; } )/$re_dl_pair" "3/3"

# 단계 정지 기록의 `분류` 가 토큰을 정한다. 대응되지 않은 분류와 읽지 못한 기록은
# 자동 갈래로 가지 않고 `해당없음` 이다.
re_halt() {  # re_halt <라벨> <분류 | -없음 | -기록없음>
  local body='RUN_END_HALT_STAGE=S2'
  case "$2" in
    -기록없음) : ;;
    -없음) body="$body; printf '# 정지 기록\n' > \"\$RUN_DIR/halt/S2.md\"" ;;
    *) body="$body; printf '**분류**: %s\n' '$2' > \"\$RUN_DIR/halt/S2.md\"" ;;
  esac
  re_case "$1" "$body; run_end_record"
}
re_halt h-tool tool-unavailable
re_halt h-pre precondition-failed
re_halt h-gate gate-unanswerable
re_halt h-freeze freeze-mismatch
re_halt h-nofield -없음
re_halt h-norecord -기록없음
check "tool-unavailable 정지는 결함 과 재킥 지문(종류/스테이지/핀)을 쓴다" \
  "$(re_end_rows "$RE24/h-tool")/$(re_end_field "$RE24/h-tool" '재킥 원인')/$(re_end_field "$RE24/h-tool" '재킥 지문')" \
  "1/결함/audit/S2/pin0123"
check "precondition-failed 정지도 결함 과 재킥 지문을 쓴다" \
  "$(re_end_field "$RE24/h-pre" '재킥 원인')/$(re_end_field "$RE24/h-pre" '재킥 지문')" "결함/audit/S2/pin0123"
check "gate-unanswerable 정지는 판단정지 이고 지문이 없다" \
  "$(re_end_rows "$RE24/h-gate")/$(re_end_field "$RE24/h-gate" '재킥 원인')/$(re_end_field "$RE24/h-gate" '재킥 지문')" \
  "1/판단정지/"
# P0 잔존 후속 런의 첫 단계 재수렴이 멈추면 같은 분류로 끝난다. 지문의 스테이지 종류는
# `stage_kind_of` 가 그 id 에서 읽은 `reconverge` 다.
re_case h-s0r 'RUN_END_HALT_STAGE="S0R:A:reconverge"
  printf "**분류**: precondition-failed\n" > "$RUN_DIR/halt/S0R:A:reconverge.md"; run_end_record'
check "S0 재수렴의 precondition-failed 정지는 결함 과 reconverge 지문으로 끝난다" \
  "$(re_end_field "$RE24/h-s0r" '재킥 원인')/$(re_end_field "$RE24/h-s0r" '재킥 지문')" "결함/reconverge/S0R:A:reconverge/pin0123"
check "S0 재수렴과 감사 골격급 재수렴의 비정상 종단 두 자리씩(이번 종단·재개 때 앞 종단)이 정지 스테이지를 그 id 로 둔다" \
  "$(sed 's/#.*//' "$DRIVER" | grep -c 'RUN_END_HALT_STAGE="\$sid"' || true)" "4"
check "freeze-mismatch · 분류 없는 기록 · 기록 없음은 모두 해당없음 이다" \
  "$(re_end_field "$RE24/h-freeze" '재킥 원인')/$(re_end_field "$RE24/h-nofield" '재킥 원인')/$(re_end_field "$RE24/h-norecord" '재킥 원인')" \
  "해당없음/해당없음/해당없음"

# 종료 토큰이 이미 있으면(표면 이동의 런 범위 `blocked` 행) 정지 분류가 무엇이든 새로
# 쓰지 않는다 — 가장 먼저 쓰인 행이 토큰이다.
re_case surface 'printf -- "- \`blocked\` | 대상=- | 스코프=run | 원인=무효화 | 사유=강제 표면 이동 | 재킥 원인=표면이동\n" >> "$LEDGER"
  RUN_END_HALT_STAGE=S2; printf "**분류**: tool-unavailable\n" > "$RUN_DIR/halt/S2.md"; run_end_record'
check "종료 토큰이 이미 있는 런에는 종료 행을 덧쓰지 않는다" "$(re_end_rows "$RE24/surface")" "0"

# 디스패치할 슬라이스 없이 끝난 주 루프. 슬라이스 park 의 토큰, 모두 착지한 정상 완료,
# 그 밖의 끝을 가른다.
re_case p-target 'printf -- "- \`blocked\` | 대상=other | 스코프=act | 원인=막힘 | 사유=대상 미선언 | 재킥 원인=대상미선언\n" >> "$LEDGER"
  RUN_END_LOOP_DONE=1; run_end_record'
re_case p-slice 'printf -- "- \`blocked\` | 대상=home | 세그먼트=B | 스코프=act | 원인=막힘 | 사유=선언 불완전 | 재킥 원인=슬라이싱\n" >> "$LEDGER"
  RUN_END_LOOP_DONE=1; run_end_record'
re_case p-visual 'park B cone 막힘 "시각 승인 대기" "화면 슬라이스의 화면이 구현 승인되지 않았다" "" B "" "" "" 시각승인대기
  RUN_END_LOOP_DONE=1; run_end_record'
re_case landed 'RUN_END_LOOP_DONE=1; RUN_END_ALL_LANDED=1; run_end_record'
re_case loop-plain 'RUN_END_LOOP_DONE=1; run_end_record'
check "슬라이스 park 만 남긴 주 루프는 그 park 의 토큰으로 끝난다 (대상미선언 · 슬라이싱)" \
  "$(re_end_field "$RE24/p-target" '재킥 원인')/$(re_end_field "$RE24/p-slice" '재킥 원인')" "대상미선언/슬라이싱"
check "시각 대기 park 로 끝난 주 루프는 시각승인대기 로 끝나고 종료 행 사유가 그 park 원인을 담는다" \
  "$(re_end_field "$RE24/p-visual" '재킥 원인')/$(re_end_field "$RE24/p-visual" '근거')" \
  "시각승인대기/디스패치할 슬라이스 없이 끝났다 — 슬라이스 park 의 원인 시각승인대기"
check "모두 착지한 주 루프는 해당없음 과 종료 부류=완료 를 쓴다" \
  "$(re_end_rows "$RE24/landed")/$(re_end_field "$RE24/landed" '재킥 원인')/$(re_end_field "$RE24/landed" '종료 부류')" \
  "1/해당없음/완료"
check "그 밖의 주 루프 끝은 종료 부류 없는 해당없음 이다" \
  "$(re_end_field "$RE24/loop-plain" '재킥 원인')/$(re_end_field "$RE24/loop-plain" '종료 부류')" "해당없음/"
re_case unarmed 'RUN_END_ARMED=""; run_end_record'
check "주 루프가 시작하기 전(원장이 없는 거부)에는 아무것도 쓰지 않는다" "$(re_end_rows "$RE24/unarmed")" "0"

# 스테이지 종단 뒤의 `문서 해시` 행. 같은 (스테이지, 값) 짝은 한 번만 쓰고, 문서가
# 바뀌면 새 행을 쓴다.
re_case dochash 'DOC="$RUN_DIR/../docs/x.md"; printf "a\n" > "$DOC"
  driver_doc_hash_row 세그먼트=A 스테이지=S4-A; driver_doc_hash_row 세그먼트=A 스테이지=S4-A
  printf "b\n" > "$DOC"; driver_doc_hash_row 세그먼트=A 스테이지=S4-A
  driver_doc_hash_row 세그먼트=- 스테이지=S1design'
re_dh_a=$(printf 'a\n' | shasum -a 256 | cut -d' ' -f1)
re_dh_b=$(printf 'b\n' | shasum -a 256 | cut -d' ' -f1)
re_dh_rows=$( { grep -F -- '- `문서 해시` |' "$RE24/dochash/ledger.md" || true; } )
check "구동기 문서 해시 행은 같은 짝을 한 번만 쓰고 바뀐 값과 런 범위 스테이지를 새로 쓴다" \
  "$(printf '%s\n' "$re_dh_rows" | grep -c . || true)/$(printf '%s\n' "$re_dh_rows" | grep -cF "| 스테이지=A 이후 | sha256=$re_dh_a |" || true)/$(printf '%s\n' "$re_dh_rows" | grep -cF "| 스테이지=A 이후 | sha256=$re_dh_b |" || true)/$(printf '%s\n' "$re_dh_rows" | grep -cF "| 스테이지=S1design 이후 | sha256=$re_dh_b |" || true)" \
  "3/1/1/1"
check "구동기 문서 해시 행은 게이트 행과 같은 필드를 같은 순서로 싣는다" \
  "$(printf '%s\n' "$re_dh_rows" | sed -n 1p | tr '|' '\n' | sed -n 's/^ *\([^=]*\)=.*/\1/p' | grep -vxE '교대|prev' | tr '\n' ',')" \
  "스테이지,sha256,동결값,관측,"

# 의존 park 는 세그먼트 자신을 앵커로 두고 아직 착지하지 않은 선행을 선언 순서로 싣는다.
re_case deppark 'printf "A\n" > "$RUN_DIR/done.txt"
  park S3 cone 무효화 "게이트 park" "선행 슬라이스가 완료되지 않음" "" S3 "" "" "$(deps_unmet_ids "슬라이스A,C,B" "C")"'
check "의존 park 행이 앵커 세그먼트와 미완 선행(선언 순서, 중복 없음)을 싣는다" \
  "$( { grep -F -- '- `blocked` |' "$RE24/deppark/ledger.md" || true; } | grep -cF '| 앵커 세그먼트=S3 | 미완 선행=C,B |' || true)" "1"
check "미완 선행을 넘기는 park 호출은 의존 park 한 자리뿐이고 그 값은 선행 목록에서 만든다" \
  "$(sed 's/#.*//' "$DRIVER" | grep -c '"\$_unmet"' || true)/$(sed 's/#.*//' "$DRIVER" | grep -c 'deps_unmet_ids "\$deps"' || true)" "1/1"

# 주 루프를 태운다. 슬라이스 루프에 닿기 전에 반환하는 감사 정지와 계획 실패도 반환
# 직전의 한 자리를 지난다.
re_loop() {
  # re_loop <라벨> <감사 종단 부류> <정지 기록 분류 | -> — 계획 단계는 늘 실패한다.
  local d="$RE24/$1"
  re_fresh "$1"
  [ "$3" = "-" ] || printf '**분류**: %s\n' "$3" > "$d/run/halt/S2.md"
  RE_AUDIT="$2"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=reloop
    MANIFEST="$MFRE"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; GRANT=""
    DOC="$d/docs/x.md"; DOC_KEY="docs/x.md"; DOC_SLUG=x; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG=x; BASE="$d"
    printf '# 설계\n\n**상태**: 동결됨\n' > "$DOC"
    CLI_BIN=true
    design_arm() { return 0; }
    dispatch_stage() { printf '0' > "$RUN_DIR/$1.rc"; }
    classify_termination() { printf '%s' "$RE_AUDIT"; }
    predicate_audit() { return 0; }
    stage_session_id() { printf 'sid'; }
    stage_parent_id() { printf 'parent'; }
    report_append() { :; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    absorb_stage_judgment() { :; }
    spawn_lineage_release() { :; }
    whole_digest() { printf 'x'; }
    grant_field() { printf 'x'; }
    report_path() { printf '%s' "$d/report"; }
    slicing_branch() { printf '미통치'; }
    plan_via_planner() { return 1; }
    main_loop; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>&1
}
re_loop l-gate '의도된 park' gate-unanswerable
re_loop l-tool '의도된 park' tool-unavailable
re_loop l-plan '정상 완료' -
check "감사가 질문으로 멈춘 런은 주 루프 끝에서 판단정지 종료 행을 하나 쓴다" \
  "$(re_end_rows "$RE24/l-gate")/$(re_end_field "$RE24/l-gate" '재킥 원인')/$(grep -c 'S2 run' "$RE24/l-gate/parked" 2>/dev/null || printf 0)" \
  "1/판단정지/1"
check "감사가 도구 부재로 멈춘 런은 결함 과 감사 스테이지의 지문을 쓴다" \
  "$(re_end_rows "$RE24/l-tool")/$(re_end_field "$RE24/l-tool" '재킥 원인')/$(re_end_field "$RE24/l-tool" '재킥 지문')" \
  "1/결함/audit/S2/pin0123"
check "계획 단계 실패는 정지 기록이 없으므로 해당없음 종료 행 하나다" \
  "$(re_end_rows "$RE24/l-plan")/$(re_end_field "$RE24/l-plan" '재킥 원인')/$(sed -n 's/^rc=//p' "$RE24/l-plan/out")" \
  "1/해당없음/0"
# 21c-b 의 베이스 런은 분할에서 반환한다. 그 픽스처들도 같은 자리를 지났다.
check "베이스 런은 분할 뒤 반환하며 해당없음 종료 행을 하나 쓴다" \
  "$(re_end_rows "$ARMB/full")/$(re_end_field "$ARMB/full" '재킥 원인')/$(re_end_field "$ARMB/full" '종료 부류')" \
  "1/해당없음/"
check "베이스 런의 감사 정지도 종료 행을 하나 쓴다" "$(re_end_rows "$ARMB/audit-halt")" "1"

# 반환하지 않고 끝나는 길 — `die`, `set -e` 로 끝나는 보호되지 않은 실패, 신호 — 은
# EXIT 트랩이 같은 종료 자리를 부른다. 드라이버를 소싱한 새 bash 에 드라이버 파일의
# 트랩 줄을 그대로 걸고 드라이버와 같은 `set -euo pipefail` 아래에서 주 루프를 돈다.
# 정상 반환한 런은 주 루프 끝과 트랩이 겹치므로 행이 하나인지가 그 겹침을 잰다.
re_trap() {
  # re_trap <라벨> <스텁 정의> — 스텁은 주 루프가 어디서 끝날지를 정한다.
  local d="$RE24/$1"
  re_fresh "$1"
  bash -c '
    drv=$1; dir=$2; mf=$3; stubs=$4
    set --
    CC_ORCH_SOURCE_ONLY=1
    . "$drv" >/dev/null 2>&1
    set -euo pipefail
    eval "$(grep -E "^trap .* EXIT\$" "$drv" | tail -1)"
    RUN_DIR="$dir/run"; LEDGER="$dir/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=retrap
    MANIFEST="$mf"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; GRANT=""
    DOC=""; DOC_KEY=""; DOC_SLUG=""; DOC_BASE="$dir"
    ANCHOR_KIND=intent; ANCHOR_KEY=x; SLUG=x; BASE="$dir"
    whole_digest() { printf x; }
    grant_field() { printf x; }
    report_path() { printf "%s" "$dir/report"; }
    eval "$stubs"
    main_loop
  ' _ "$DRIVER" "$d" "$MFRE" "$2" > "$d/out" 2>&1
}
re_trap t-die 'design_arm() { die "시험 die"; }'
re_trap t-errexit 'report_append() { return 1; }'
re_trap t-signal 'design_arm() { kill -TERM $$; sleep 1; }'
re_trap t-return 'design_arm() { return 1; }'
check "die 로 끝난 런도 EXIT 트랩에서 해당없음 종료 행을 하나 쓴다" \
  "$(re_end_rows "$RE24/t-die")/$(re_end_field "$RE24/t-die" '재킥 원인')" "1/해당없음"
check "set -e 로 끝난 보호되지 않은 실패도 종료 행을 하나 쓴다" \
  "$(re_end_rows "$RE24/t-errexit")/$(re_end_field "$RE24/t-errexit" '재킥 원인')" "1/해당없음"
check "신호로 끝난 런도 종료 행을 하나 쓴다" \
  "$(re_end_rows "$RE24/t-signal")/$(re_end_field "$RE24/t-signal" '재킥 원인')" "1/해당없음"
check "정상 반환한 런은 주 루프 끝과 트랩이 겹쳐도 종료 행이 하나다" "$(re_end_rows "$RE24/t-return")" "1"

# 구동기 자신의 run 범위 park 를 담은 함수는 모두 주 루프 아래에서만 불린다. run 범위
# park 를 직접 담은 함수에서 시작해 그것을 부르는 함수로 닫은 집합 가운데, 파일
# 최상위가 부르는 것은 `main_loop` 하나여야 한다. 그래야 그 park 들이 전부 반환 직전의
# 한 자리를 지난다.
re_park_census() {
  awk '
    /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{ *$/ { fn = $0; sub(/\(\).*/, "", fn); names[++nn] = fn; next }
    /^\}/ && fn != "" { fn = ""; next }
    /^[[:space:]]*#/ { next }
    fn != "" { body[fn] = body[fn] "\n" $0; if ($0 ~ /park [^ ]+ run /) { inset[fn] = 1; direct++ } ; next }
    { top = top "\n" $0 }
    END {
      do {
        changed = 0
        for (i = 1; i <= nn; i++) {
          f = names[i]
          if (f in inset) continue
          for (g in inset) {
            if (body[f] ~ ("(^|[^A-Za-z0-9_])" g "([^A-Za-z0-9_]|$)")) { inset[f] = 1; changed = 1; break }
          }
        }
      } while (changed)
      n = 0; for (g in inset) n++
      printf "direct=%d\n", direct
      for (g in inset) if (top ~ ("(^|[^A-Za-z0-9_])" g "([^A-Za-z0-9_]|$)")) print "top=" g
    }' "$DRIVER"
}
RE_CENSUS=$(re_park_census)
if [ "$(printf '%s\n' "$RE_CENSUS" | sed -n 's/^direct=//p')" -ge 20 ] 2>/dev/null; then
  ok "run 범위 park 센서스가 공허하지 않다 (직접 자리 20 개 이상)"
else
  bad "run 범위 park 센서스" "$RE_CENSUS"
fi
check "run 범위 park 에 닿는 함수 가운데 파일 최상위가 부르는 것은 main_loop 하나다" \
  "$(printf '%s\n' "$RE_CENSUS" | sed -n 's/^top=//p' | tr '\n' ' ' | sed 's/ $//')" "main_loop"

# ---------------------------------------------------------------------------
# 25. 설계 문서 없는 런, 그리고 전사가 실행 버전을 갖는다
#
# 이 절이 잡는 부류는 둘이다. 하나는 「매니페스트 문법이 1급으로 받는 형태에 실행
# 경로가 없다」 — 문서 없는 런은 다섯 앵커 중 넷의 정상 형태인데 원장 첫 행에서
# 죽거나 감사에서 런 스코프로 park 됐다. 다른 하나는 「재파견이 앞 시도의 유일한
# 관측을 지운다」 — 무인 런에서 그 전사를 대체할 관측은 없다.
# ---------------------------------------------------------------------------
DOC_SAVE25="${DOC:-}"; DOC_KEY_SAVE25="${DOC_KEY:-}"
RUN_DIR_SAVE25="$RUN_DIR"; LEDGER_SAVE25="$LEDGER"
MANIFEST_SAVE25="${MANIFEST:-}"; RUN_ID_SAVE25="$RUN_ID"
GRANT_SAVE25="${GRANT:-}"

# --- 25a 문서 없는 런의 다이제스트 ------------------------------------------
# 두 다이제스트 함수가 `$DOC` 를 가드 없이 넘겨, 문서 없는 런은 첫 원장 행에서
# 죽었다. `binding_digest` 쪽은 더 나쁘다 — awk 에 파일 피연산자가 없으면 stdin 을
# 읽으므로 죽는 대신 영원히 멈춘다. 그래서 이 단언은 `</dev/null` 로 돌려, 가드가
# 없을 때 하네스가 매달리는 대신 틀린 값으로 실패하게 한다.
DOC=""
check "문서 없는 런의 전체 다이제스트는 센티널이다"   "$(whole_digest)"              "(없음)"
check "문서 없는 런의 구속 다이제스트는 센티널이다" "$(binding_digest </dev/null)" "(없음)"
# 가드는 접근자 안에만 있어야 한다. 호출부가 원시 해시를 다시 쓰면 그 자리만 다시
# 문서 없는 런에서 죽고, 접근자는 통과하므로 위 두 단언은 아무 말도 하지 않는다.
RAW25=$( { grep -cF 'shasum -a 256 "$DOC"' "$DRIVER" || true; } )
check "문서 다이제스트의 원시 호출은 접근자 안 한 곳뿐" "$RAW25" "1"

# --- 25b 문서 없는 런의 owner-doc -------------------------------------------
# 쓰는 쪽 틀은 `owner-doc=<document key> | (없음)` 이라 문서가 없으면 `(없음)` 을
# 넣게 되는데, 읽는 쪽은 앵커 키를 기대했다. 두 값이 같은 런을 가리키는데 하나만
# 통과했다.
#
# 그리고 이 필드의 판독기는 둘이다 — 드라이버의 킥오프 대조와 게이트의 매 행위 대조.
# 한쪽만 통과한 런은 시작된 뒤 모든 행위가 거부되고, 스테이지는 아무것도 못 한 채
# 깨끗이 끝나 공허한 성공으로 분류되므로 원장에 진짜 원인이 남지 않는다. 그래서 이
# 절은 두 판독기가 공유하는 수용 집합(`owner_doc_match`)을 재고, 권위를 매니페스트
# 헤더 하나로 고정한다.
GR25="$WORK/grant-docless.md"
write_grant25() {   # write_grant25 <owner-doc 값>
  { printf '# 인가 기록\n'
    printf '<!-- cc-pipeline-grant v1; owner-doc=%s; writer=autopilot -->\n\n' "$1"
    printf '## 인가 %s\n**권한 절단점**: PR\n' "$RUN_ID"
  } > "$GR25"
}
# 매니페스트가 권위이므로 이 절은 그것을 명시적으로 세운다. 문서 없는 런의 헤더는
# `(없음)` 이다.
write_manifest "$MF"; MANIFEST="$MF"
RUN_ID="docless-run"; GRANT="$GR25"; DOC=""; DOC_KEY="Nharu/cc-cmds"
# 두 철자가 같은 값으로 접히는지부터 잰다 — 두 판독기가 이 함수를 함께 쓰므로, 여기서
# 갈리면 그 아래 단언들은 한쪽 판독기만 재게 된다.
if owner_doc_match '(없음)' '(없음)' && owner_doc_match '(없음)' 'Nharu/cc-cmds'; then
  ok "문서 없는 런의 두 철자가 같은 수용 집합에 든다"
else
  bad "인가 owner-doc" "두 철자 중 하나가 수용 집합 밖이다 — 판독기 둘이 갈린다"
fi
if owner_doc_match 'docs/x.md' '(없음)'; then
  bad "인가 owner-doc" "문서 있는 런에서 (없음) 이 접혔다 — 인가가 아무 문서에나 붙는다"
else
  ok "접기는 문서 없는 런에 한정된다"
fi
# 게이트 쪽 판독기가 같은 함수를 지난다. 다른 철자로 다시 쓰면 두 집합이 또 갈린다.
if sed -n '/^gate_check_grant()/,/^}/p' "$script_dir/gate.sh" | grep_all_q -F 'owner_doc_match "$mowner" "$gowner"'; then
  ok "게이트의 owner-doc 판정이 드라이버와 같은 수용 집합을 지난다"
else
  bad "인가 owner-doc" "게이트가 자기 철자로 다시 비교한다 — 두 판독기가 갈린다"
fi
write_grant25 '(없음)'
if ( check_grant ) >/dev/null 2>&1; then
  ok "문서 없는 런에서 owner-doc=(없음) 이 통과한다"
else
  bad "인가 owner-doc" "킥오프 틀이 지시하는 값이 거부된다: $( ( check_grant ) 2>&1 | tail -1 )"
fi
write_grant25 'Nharu/cc-cmds'
if ( check_grant ) >/dev/null 2>&1; then
  ok "문서 없는 런에서 앵커 키 표기도 통과한다"
else
  bad "인가 owner-doc" "드라이버가 채우는 값이 거부된다: $( ( check_grant ) 2>&1 | tail -1 )"
fi
# 완화가 아니라 두 표기의 수용이다 — 어긋난 키는 여전히 하드 스톱이어야 한다.
write_grant25 'other/repo#9'
if ( check_grant ) >/dev/null 2>&1; then
  bad "인가 owner-doc" "다른 런의 문서 키가 통과했다 — 출처 가드가 무력해졌다"
else
  ok "문서 없는 런에서도 어긋난 키는 거부된다"
fi
# `(없음)` 의 수용은 문서가 실제로 없을 때로 한정된다. 이 조건이 빠지면 문서 있는
# 런의 인가가 아무 문서에나 붙는다.
write_manifest "$MF" "" "" "" "docs/x.md"
DOC="$WORK/base/docs/x.md"; DOC_KEY="docs/x.md"
write_grant25 '(없음)'
if ( check_grant ) >/dev/null 2>&1; then
  bad "인가 owner-doc" "문서 있는 런이 (없음) 인가를 물려받았다"
else
  ok "문서 있는 런에서는 (없음) 이 여전히 거부된다"
fi
# 앵커 키 철자도 문서 있는 런에서는 접히지 않는다 — 접기가 문서 유무와 무관해지면
# 위 단언 하나만으로는 그 사실이 드러나지 않는다.
write_grant25 'Nharu/cc-cmds'
if ( check_grant ) >/dev/null 2>&1; then
  bad "인가 owner-doc" "문서 있는 런이 앵커 키 인가를 물려받았다"
else
  ok "문서 있는 런에서는 앵커 키 표기도 거부된다"
fi
write_manifest "$MF"
DOC=""; DOC_KEY="Nharu/cc-cmds"

# --- 25c 문서 없는 런의 실행 경로 -------------------------------------------
# 소비자는 전부 경로를 받는다 — 판단 호출은 입력을 파일에서 읽고, 스테이지 프롬프트는
# 첫 토큰으로 문서 경로를 끼운다. 빈 문자열을 넘기면 뒤따르는 인용 인자가 문서 경로
# 자리로 읽힌다.
RUN_DIR="$WORK/docless-run"; mkdir -p "$RUN_DIR"
MANIFEST="$MF"; ANCHOR_KIND="repo"; ANCHOR_KEY="Nharu/cc-cmds"
BRIEF25=$(doc_arg)
if [ -f "$BRIEF25" ]; then
  ok "문서 없는 런의 문서 인자가 실재하는 파일이다"
else
  bad "앵커 브리프" "문서 인자가 실재하지 않는다: '$BRIEF25'"
fi
case "$BRIEF25" in
  *.md) ok "문서 인자가 .md 토큰으로 읽힌다 (스킬의 첫 토큰 파스가 성립한다)" ;;
  *)    bad "앵커 브리프" ".md 로 끝나지 않는다: $BRIEF25" ;;
esac
if grep_all_q -F "$ANCHOR_KEY" < "$BRIEF25"; then
  ok "브리프가 앵커 키를 담는다 (계획기가 무엇에 대한 런인지 읽을 수 있다)"
else
  bad "앵커 브리프" "앵커 키가 브리프에 없다"
fi
check "브리프는 런당 하나이고 재호출에 같은 경로를 낸다" "$(doc_arg)" "$BRIEF25"
DOC="$WORK/base/docs/x.md"
check "문서가 있으면 접근자는 그 문서를 낸다" "$(doc_arg)" "$WORK/base/docs/x.md"
DOC=""
# 접근자가 있어도 호출부가 `$DOC` 를 그대로 끼우면 아무것도 달라지지 않는다.
check "구현 스테이지 네 자리(첫 파견·새 프로세스 재시도·크래시 재시도·한도-형상 회수 뒤 재파견)가 접근자를 쓴다" \
  "$( { grep -cF 'implement-unattended $(doc_arg)' "$DRIVER" || true; } )/$( { grep -cF 'implement-unattended $DOC' "$DRIVER" || true; } )" "4/0"
check "리뷰 스테이지 세 자리(리뷰·복구 리뷰·리드 수정)가 접근자를 쓴다" \
  "$( { grep -cF '설계는 $(doc_arg)' "$DRIVER" || true; } )" "3"
check "재수렴 스테이지 네 자리(항목 사다리·설계 수준 잔여·상한 P0 잔여·감사 골격급)가 접근자를 쓴다" \
  "$( { grep -cF 'design-reconverge $(doc_arg)' "$DRIVER" || true; } )" "4"
check "리드 수정 스테이지가 접근자를 쓴다" \
  "$( { grep -cF -- '--lead-fix $crp \"설계는 $(doc_arg)\"' "$DRIVER" || true; } )" "1"
# 설계·감사·계획, 세 지점 모두가 문서 부재를 분기해야 한다. 하나만 있으면 런은 앞
# 지점을 지나고 다음 지점에서 같은 이유로 멈춘다 — 감사만 고쳤을 때가 정확히
# 그랬다. 설계 지점이 셋째이고, 그 자리에서 문서 경로가 없다는 것은 스테이지가
# 쓸 자리가 없다는 뜻이라 같은 부류의 분기다. 설계 지점은 main_loop 이 부르는 팔
# 함수 안에 있다.
check "main_loop 이 감사·계획 두 지점에서 문서 부재를 분기한다" \
  "$( sed -n '/^main_loop_body()/,/^}/p' "$DRIVER" | { grep -cF 'if [ -z "$DOC" ]; then' || true; } )" "2"
check "설계 팔이 셋째 지점에서 문서 부재를 분기한다" \
  "$( sed -n '/^design_arm()/,/^}/p' "$DRIVER" | { grep -cF 'if [ -z "$DOC" ]; then' || true; } )" "1"

# --- 25d 베이스 브랜치는 얼기 전에 대조된다 ---------------------------------
# 이 필드만 디스크와 대조되지 않은 채 구속 다이제스트에 얼었다. 그래서 오타나 다른
# 레포의 브랜치명이 「검증된 값」과 구별되지 않게 고정됐고, 어디서도 그 사실이
# 드러나지 않았다.
#
# 원격이 없는 대상은 원격 추적 ref 가 아니라 로컬 브랜치 ref 로 대조되므로, 원격 추적
# ref 를 재는 아래 경우들은 픽스처 레포에 원격을 **먼저** 단다. 픽스처가 손수 심어 둔
# `refs/remotes/origin/main` 만으로는 원격 없는 대상으로 읽혀, 로컬 헤드에만 있는
# 이름이 통과하고 거부 문면도 달라진다.
#
# 원격은 `$MF_REPO` 에서 **클론**한다. 별도 `git init` 으로 만들면 공통 조상이 없는
# 커밋이 나오고, 바로 아래 `check_base_branches` 가 부르는 `base_fetch` 가 기본
# refspec 의 강제 갱신으로 픽스처가 맨 처음 손수 심어 둔 `refs/remotes/origin/main`
# (= 이 레포 자신의 HEAD) 을 그 무관한 커밋으로 갈아 끼운다. 그러면 픽스처의 기본
# 불변식이 절 중간에서 조용히 뒤집혀, 나중에 여기 단언을 더하는 쪽이 재현하기 어려운
# 자리에서 막힌다. 클론이면 fetch 뒤에도 같은 커밋이라 불변식이 유지된다.
#
# 클론은 대상 디렉터리를 스스로 만들고, HEAD 도 원본의 것을 따라가므로 호스트의
# `init.defaultBranch` 에 기대지 않는다.
MF_ORIGIN="$WORK/manifest-origin"
git clone -q "$MF_REPO" "$MF_ORIGIN" >/dev/null 2>&1
( cd "$MF_ORIGIN" \
  && git config user.email t@example.invalid \
  && git config user.name  T ) >/dev/null 2>&1
check "픽스처 원격이 이 레포에서 클론돼 같은 커밋을 가리킨다" \
  "$( cd "$MF_ORIGIN" && git rev-parse --abbrev-ref HEAD )/$( cd "$MF_ORIGIN" && git rev-parse HEAD )" \
  "main/$( cd "$MF_REPO" && git rev-parse HEAD )"
( cd "$MF_REPO" && git remote add origin "$MF_ORIGIN" ) >/dev/null 2>&1
# 원격 판정은 런마다 `$RUN_DIR/target-origin.<별칭>` 에 고정되므로, 앞 절이 원격 없던
# 이 레포를 이미 잰 사본이 있으면 방금 단 원격이 읽히지 않는다. 같은 런 디렉터리에서
# 원격을 바꾸는 것은 픽스처뿐이므로 그 사본을 지운다.
rm -f "$RUN_DIR"/target-origin.*
write_manifest "$MF" "" "" "존재하지-않는-브랜치"
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  bad "베이스 브랜치 검증" "레포에 없는 브랜치명이 통과했다 — 대조 없이 불변식으로 승격된다"
else
  BBMSG25=$( ( check_base_branches ) 2>&1 | tail -1 )
  case "$BBMSG25" in
    *"원격 추적 ref 로 해소되지 않습니다"*) ok "레포에 없는 베이스 브랜치가 지명되어 거부된다" ;;
    *) bad "베이스 브랜치 검증" "거부는 됐으나 다른 이유였다: $BBMSG25" ;;
  esac
fi
write_manifest "$MF"
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  ok "실재하는 베이스 브랜치는 그대로 통과한다 (검사가 공허하지 않다)"
else
  bad "베이스 브랜치 검증" "실재하는 브랜치가 거부됐다: $( ( check_base_branches ) 2>&1 | tail -1 )"
fi
# 수용 집합이 소비 집합보다 넓으면 거절이 아니라 과수용으로 샌다. `base_sha` 는
# `refs/remotes/origin/…` 만 해소하므로, 로컬 헤드에만 있는 이름은 킥오프를 통과한 뒤
# 세그먼트 워크트리 생성에서 죽는다 — 얼기 전에 대조한다는 취지가 정확히 거기서 깨진다.
( cd "$MF_REPO" && git branch local-only-branch ) >/dev/null 2>&1
check "픽스처에 로컬 헤드만 있는 이름을 만들었다" \
  "$( cd "$MF_REPO" && git rev-parse --verify --quiet refs/heads/local-only-branch >/dev/null 2>&1 && printf 있음 )" "있음"
write_manifest "$MF" "" "" "local-only-branch"
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  bad "베이스 브랜치 검증" "로컬 헤드에만 있는 이름이 통과했다 — 소비자가 해소하지 못하는 값을 얼린다"
else
  ok "로컬 헤드에만 있는 베이스 브랜치가 거부된다 (소비 집합과 같은 집합을 받는다)"
fi
# 원격이 없는 대상은 반대로 로컬 브랜치 ref 가 소비 집합이다 — `base_sha` 가 그 대상에서
# `refs/heads/…` 를 해소하므로, 같은 검사가 그 집합을 받아야 원격 없는 레포의 런이
# 킥오프에서 막히지 않는다. 원격을 단 위 레포와 섞이지 않게 레포를 따로 만든다.
NR25="$WORK/noremote-repo"
mkdir -p "$NR25"
( cd "$NR25" && git init -q . && git config user.email t@example.invalid \
  && git config user.name T && printf 'a\n' > a.txt && git add -A \
  && git commit -qm one && git branch -M main ) >/dev/null 2>&1
NR25_CG=$(cd "$NR25" && git rev-parse --path-format=absolute --git-common-dir)
check "원격 없는 픽스처 레포다" \
  "$( cd "$NR25" && git remote get-url origin >/dev/null 2>&1 && printf 원격있음 || printf 원격없음 )/$( cd "$NR25" && git rev-parse --abbrev-ref HEAD )" "원격없음/main"
( MF_REPO="$NR25"; MF_CG="$NR25_CG"; write_manifest "$MF" "" "" "main" )
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  ok "원격 없는 대상의 로컬 베이스 브랜치가 통과한다"
else
  bad "베이스 브랜치 (원격 없음)" "로컬 브랜치 ref 로 해소되는 베이스가 거부됐다: $( ( check_base_branches ) 2>&1 | tail -1 )"
fi
( MF_REPO="$NR25"; MF_CG="$NR25_CG"; write_manifest "$MF" "" "" "존재하지-않는-브랜치" )
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  bad "베이스 브랜치 (원격 없음)" "원격 없는 레포에 없는 브랜치명이 통과했다"
else
  BBMSG25N=$( ( check_base_branches ) 2>&1 | tail -1 )
  case "$BBMSG25N" in
    *"로컬 브랜치 ref 로 해소되지 않습니다"*) ok "원격 없는 대상의 없는 베이스 브랜치가 로컬 브랜치 ref 를 지명해 거부된다" ;;
    *) bad "베이스 브랜치 (원격 없음)" "거부는 됐으나 다른 이유였다: $BBMSG25N" ;;
  esac
fi
write_manifest "$MF"
MANIFEST="$MF"
# 원격 판정은 한 런 안에서 처음 잰 값으로 고정된다. 판정을 행위마다 다시 재면 스테이지가
# `git remote add origin` 한 번으로 원격 없는 대상을 원격 있음으로 바꿔 게이트의 베이스
# 이동 검사를 끌 수 있다. 같은 루트에서는 동결이 이기고, 루트가 바뀌면 다시 재며, 실행
# 디렉터리가 없으면 아무것도 적지 않는다. 위 레포들과 섞이지 않게 레포를 따로 만든다.
NR5="$WORK/freeze-repo"; NR5B="$WORK/freeze-repo-b"
for r5d in "$NR5" "$NR5B"; do
  mkdir -p "$r5d"
  ( cd "$r5d" && git init -q . && git config user.email t@example.invalid \
    && git config user.name T && printf 'a\n' > a.txt && git add -A \
    && git commit -qm one && git branch -M main ) >/dev/null 2>&1
done
( cd "$NR5B" && git remote add origin "$MF_ORIGIN" ) >/dev/null 2>&1
NR5_CG=$(cd "$NR5" && git rev-parse --path-format=absolute --git-common-dir)
NR5B_CG=$(cd "$NR5B" && git rev-parse --path-format=absolute --git-common-dir)
MF5="$WORK/freeze.plan.md"; MF5B="$WORK/freeze-b.plan.md"
( MF_REPO="$NR5"; MF_CG="$NR5_CG"; write_manifest "$MF5" "" "" "main" )
( MF_REPO="$NR5B"; MF_CG="$NR5B_CG"; write_manifest "$MF5B" "" "" "main" )
R5RUN="$WORK/freeze-run"; mkdir -p "$R5RUN"
r5_judge() { # <run dir> <manifest> → 있음|없음
  ( RUN_DIR="$1"; MANIFEST="$2"; target_has_origin "$(home_alias)" && printf 있음 || printf 없음 )
}
check "원격 판정 동결 — 원격 없는 대상의 첫 판정은 없음이다" "$(r5_judge "$R5RUN" "$MF5")" "없음"
R5F=$(ls "$R5RUN"/target-origin.* 2>/dev/null | sed -n '1p')
check "원격 판정 동결 — 첫 판정이 루트와 함께 실행 디렉터리에 적힌다" \
  "$( [ -n "$R5F" ] && cat "$R5F" )" "$(dirname "$NR5_CG")	없음"
( cd "$NR5" && git remote add origin "$MF_ORIGIN" ) >/dev/null 2>&1
check "원격 판정 동결 — 같은 루트에서 origin 을 더해도 판정은 그대로 없음이다" \
  "$(r5_judge "$R5RUN" "$MF5")" "없음"
check "원격 판정 동결 — 대상 루트가 바뀌면 다시 잰다" "$(r5_judge "$R5RUN" "$MF5B")" "있음"
check "원격 판정 동결 — 다시 잰 값이 새 루트로 적힌다" \
  "$( [ -n "$R5F" ] && cat "$R5F" )" "$(dirname "$NR5B_CG")	있음"
R5NONE="$WORK/freeze-run-absent"
check "원격 판정 동결 — 실행 디렉터리가 없으면 잰 값을 돌려준다" "$(r5_judge "$R5NONE" "$MF5")" "있음"
check "원격 판정 동결 — 실행 디렉터리가 없으면 아무것도 적지 않는다" \
  "$( [ -e "$R5NONE" ] && printf 있음 || printf 없음 )/$(r5_judge "" "$MF5")" "없음/있음"
# `run.sh --preflight` 는 원격 없는 대상의 `커밋` 보다 높은 절단점을 기동 전에 거부한다.
# `브랜치` 도 `커밋` 보다 높다. 원격 있는 대상은 높은 절단점에서도 통과하고, 어느
# 경우든 실행 디렉터리와 원장을 만들지 않는다. 드라이버를 하위 프로세스로 돌리되 런
# 상태 디렉터리와 홈을 픽스처 아래로 격리하고 파이프라인 환경은 물려주지 않는다.
# 원격 있는 경우는 `$MF_REPO` 의 원격이 아직 유효한 이 자리, 서버 쪽 브랜치를 만들기
# 전에 둔다.
NRPF="$WORK/preflight-noremote"
mkdir -p "$NRPF"
( cd "$NRPF" && git init -q . && git config user.email t@example.invalid \
  && git config user.name T && printf 'a\n' > a.txt && git add -A \
  && git commit -qm one && git branch -M main ) >/dev/null 2>&1
NRPF_CG=$(cd "$NRPF" && git rev-parse --path-format=absolute --git-common-dir)
check "사전 점검 픽스처 — 원격 없는 레포다" \
  "$( cd "$NRPF" && git remote get-url origin >/dev/null 2>&1 && printf 원격있음 || printf 원격없음 )" "원격없음"
PF_HOME="$WORK/preflight-home"; PF_STATE="$WORK/preflight-state"; PF_ERR="$WORK/preflight.err"
mkdir -p "$PF_HOME" "$PF_STATE"
PF_MF="$WORK/preflight.plan.md"
PF_LEDGER="$HERE/docs/pipeline-run/20260825-deadbeef.md"
PF_LEDGER_BEFORE=$( [ -e "$PF_LEDGER" ] && printf 있음 || printf 없음 )
pf_run() {   # pf_run [인자…] — 격리된 환경에서 드라이버를 돌려 종료 코드를 찍는다
  ( cd "$HERE" && env -i PATH="$SANITIZED_PATH" HOME="$PF_HOME" XDG_STATE_HOME="$PF_STATE" \
      CC_CMDS_ORCH_HOST_OS=Darwin /usr/bin/env bash "$DRIVER" "$@" ) >/dev/null 2>"$PF_ERR"
  printf '%s' "$?"
}
pf_nothing_made() {   # 실행 디렉터리도 원장도 생기지 않았으면 `없음`
  if [ -n "$(ls -A "$PF_STATE" 2>/dev/null)" ]; then printf '상태 디렉터리 생김'
  elif [ "$( [ -e "$PF_LEDGER" ] && printf 있음 || printf 없음 )" != "$PF_LEDGER_BEFORE" ]; then printf '원장 생김'
  else printf 없음; fi
}
for pf_cut in PR 브랜치; do
  ( MF_REPO="$NRPF"; MF_CG="$NRPF_CG"; write_manifest "$PF_MF" "" "" "main" "" "" "$pf_cut" )
  pf_rc=$(pf_run --manifest "$PF_MF" --preflight)
  pf_last=$(tail -1 "$PF_ERR" 2>/dev/null)
  case "$pf_rc:$pf_last" in
    0:*) bad "사전 점검 ($pf_cut)" "원격 없는 대상의 절단점 $pf_cut 이 통과했다" ;;
    *"원격이 없어 절단점 커밋까지만 갈 수 있습니다: $pf_cut"*)
      ok "사전 점검 — 원격 없는 대상의 절단점 $pf_cut 이 기동 전에 거부된다" ;;
    *) bad "사전 점검 ($pf_cut)" "거부는 됐으나 다른 이유였다 (rc=$pf_rc): $pf_last" ;;
  esac
  check "사전 점검 — 절단점 $pf_cut 거부가 실행 디렉터리와 원장을 만들지 않는다" "$(pf_nothing_made)" "없음"
done
( MF_REPO="$NRPF"; MF_CG="$NRPF_CG"; write_manifest "$PF_MF" "" "" "main" "" "" "커밋" )
pf_rc=$(pf_run --manifest "$PF_MF" --preflight)
check "사전 점검 — 원격 없는 대상의 절단점 커밋은 통과한다" "$pf_rc" "0"
[ "$pf_rc" = 0 ] || printf 'NOTE: preflight stderr: %s\n' "$(tail -1 "$PF_ERR" 2>/dev/null)"
check "사전 점검 — 통과도 실행 디렉터리와 원장을 만들지 않는다" "$(pf_nothing_made)" "없음"
write_manifest "$PF_MF" "" "" "main" "" "" "PR"
pf_rc=$(pf_run --manifest "$PF_MF" --preflight)
check "사전 점검 — 원격 있는 대상은 절단점 PR 에서도 통과한다" "$pf_rc" "0"
[ "$pf_rc" = 0 ] || printf 'NOTE: preflight stderr: %s\n' "$(tail -1 "$PF_ERR" 2>/dev/null)"
check "사전 점검 — 원격 있는 대상의 통과도 실행 디렉터리와 원장을 만들지 않는다" "$(pf_nothing_made)" "없음"
check "사전 점검 — --manifest 없는 --preflight 는 사용법 오류 2 다" "$(pf_run --preflight)" "2"
write_manifest "$PF_MF" "" "" "main" "" "" "PR"
awk '/^- `종료 절` /{ sub(/ \| 근거 처분=런 안 사실$/, "") } { print }' "$PF_MF" > "$PF_MF.t" && mv "$PF_MF.t" "$PF_MF"
check "사전 점검 픽스처 — 처분 없는 종료 절 행을 만들었다" "$(grep -c '^- `종료 절` | id=C1 | 문면=네 슬라이스가 전부 머지됐다$' "$PF_MF")" "1"
pf_rc=$(pf_run --manifest "$PF_MF" --preflight)
pf_last=$(tail -1 "$PF_ERR" 2>/dev/null)
case "$pf_rc:$pf_last" in
  0:*) bad "사전 점검 (처분)" "처분 없는 종료 절이 통과했다" ;;
  *"행에 처분이 없습니다"*) ok "사전 점검 — 처분 없는 종료 절이 기동 전에 거부된다" ;;
  *) bad "사전 점검 (처분)" "거부는 됐으나 다른 이유였다 (rc=$pf_rc): $pf_last" ;;
esac
check "사전 점검 — 처분 거부가 실행 디렉터리와 원장을 만들지 않는다" "$(pf_nothing_made)" "없음"
# 소비 집합은 fetch **이후**의 원격 추적 ref 집합이다 — 소비 지점이 `base_fetch` 를
# 먼저 부르고 그다음 `base_sha` 를 부른다. 킥오프가 fetch 이전의 것을 보면 수용 집합이
# 진부분집합이 되어, 서버에는 있는데 이 클론이 아직 가져오지 않은 베이스 브랜치가
# 완주하던 자리에서 하드 스톱된다 — 단일 브랜치 클론, 클론 이후 서버에서 만들어진
# 브랜치, 좁혀진 fetch refspec 이 전부 그 형상이다.
#
# 서버 쪽 브랜치는 이 자리에서 만든다. 원격을 절 머리에서 달았으므로 앞의 경우들이
# 부른 fetch 가 그보다 먼저 만든 브랜치를 이미 가져온다.
( cd "$MF_ORIGIN" && git branch server-only ) >/dev/null 2>&1
if ( cd "$MF_REPO" && git rev-parse --verify --quiet refs/remotes/origin/server-only >/dev/null 2>&1 ); then
  bad "베이스 브랜치 검증" "픽스처가 이미 가져온 상태다 — fetch 이전 상태를 재지 못한다"
else
  ok "픽스처에 서버에만 있고 아직 가져오지 않은 브랜치를 만들었다"
fi
write_manifest "$MF" "" "" "server-only"
MANIFEST="$MF"
if ( check_base_branches ) >/dev/null 2>&1; then
  ok "아직 가져오지 않은 베이스 브랜치가 킥오프를 통과한다 (소비자가 부르는 fetch 를 검사도 부른다)"
else
  bad "베이스 브랜치 검증" "가져오지 않은 ref 가 거부됐다 — 완주하던 형태가 하드 스톱된다: $( ( check_base_branches ) 2>&1 | tail -1 )"
fi
# 위 fetch 가 픽스처의 기본 불변식을 뒤집지 않았는지 확인한다 — 원격이 클론이 아니면
# 여기서 두 값이 갈린다.
check "fetch 뒤에도 origin/main 은 이 레포 자신의 HEAD 다" \
  "$( cd "$MF_REPO" && git rev-parse refs/remotes/origin/main )" \
  "$( cd "$MF_REPO" && git rev-parse HEAD )"
# 이 검사가 모든 게이트 호출마다 돌면, 베이스 브랜치가 런 도중 해소 불가가 됐을 때
# 이후 모든 행위가 하드 스톱되고 값이 구속 다이제스트에 얼어 있어 복구할 길이 없다.
# 그래서 검사는 킥오프 경로에만 있어야 한다 — 게이트가 부르는 것은 `check_manifest` 다.
write_manifest "$MF" "" "" "존재하지-않는-브랜치"
MANIFEST="$MF"
if ( check_manifest ) >/dev/null 2>&1; then
  ok "매니페스트 검사는 베이스 브랜치를 보지 않는다 (게이트 경로가 런 중에 막히지 않는다)"
else
  bad "베이스 브랜치 검증" "게이트가 부르는 검사에 남아 있다: $( ( check_manifest ) 2>&1 | tail -1 )"
fi
if sed -n '/^check_manifest()/,/^}/p' "$DRIVER" | grep_all_q -F 'refs/remotes/origin/$bb'; then
  bad "베이스 브랜치 검증" "매니페스트 검사 안에 베이스 브랜치 해소가 남아 있다"
else
  ok "베이스 브랜치 해소가 매니페스트 검사 밖에 있다"
fi
# `(없음)` 은 검사에서만 면제되고 소비 경로에서는 면제되지 않았다 — 검사가 유일하게
# 확인하지 않기로 한 철자가 정확히 소비자가 다루지 못하는 철자였다.
write_manifest "$MF" "" "" "(없음)"
MANIFEST="$MF"
if [ "$( ( RUN_DIR=""; BASE_BRANCH=""; base_branch home ) )" = "(없음)" ]; then
  bad "베이스 브랜치 (없음)" "센티널이 브랜치명으로 새어 나간다 — base_sha 가 refs/remotes/origin/(없음) 을 찾는다"
else
  ok "베이스 브랜치 (없음) 은 선언 부재로 읽혀 유도로 넘어간다"
fi
# 넘어간 그 파생값도 검증된다. 파생은 `origin/HEAD` 의 축약 이름이고, 그 심볼릭 ref 는
# `git clone` 이 만들고 `git init` + `remote add` 로 만든 레포에는 없으므로 파생은
# **메인 워크트리에 사람이 체크아웃해 둔 HEAD 의 이름**으로 내려간다. 그 값은
# `$RUN_DIR/base-branch.<별칭>` 으로 동결돼 워크트리 분기점·원장의 베이스 sha·외부
# 드리프트 비교·rebase 대상에 전부 실린다 — 검증에서 면제하면 시끄럽게 실패하던 경로가
# 조용한 호스트 의존 추측이 된다.
#
# 그 전제는 이 절이 **직접 세운다.** 앞 절들이 이 레포에 `refs/remotes/origin/HEAD` 를
# 남기고, 그것이 있으면 유도는 첫 팔에서 해소돼 체크아웃된 이름까지 내려가지 않는다 —
# 즉 이 절이 재려는 상태가 아예 만들어지지 않는다. 실측: 그 ref 가 남은 채로는
# 유도가 `main` 으로 해소되고 `refs/remotes/origin/main` 이 실재해 검사가 통과한다.
# ref 만 지우면 `check_base_branches` 가 맨 먼저 부르는 `base_fetch` 가 실제 origin 에서
# 그것을 되살려, 유도가 다시 첫 팔에서 해소된다 — 실측: 지운 직후
# `refs/remotes/origin/HEAD` 가 없다가 그 호출 뒤 되살아났다. 그래서 원격의 주소를 없는
# 경로로 돌려 fetch 를 실패시킨다. 원격을 떼어 내지는 않는다 — 원격이 없는 대상은 로컬
# 브랜치 ref 로 대조되어, 체크아웃된 `derived-only` 가 그대로 해소돼 버린다.
( cd "$MF_REPO" \
  && git remote set-url origin "$WORK/없는-원격.git" \
  && git update-ref -d refs/remotes/origin/HEAD \
  && git checkout -q -b derived-only ) >/dev/null 2>&1
# 전제가 실제로 섰는지 반증 가능하게 확인한다 — 위 체인은 출력을 버리므로 실패해도 조용하다.
check "유도가 체크아웃된 이름으로 내려가는 상태다" \
  "$( cd "$MF_REPO" && git rev-parse --abbrev-ref HEAD )/$( cd "$MF_REPO" && git rev-parse --verify --quiet refs/remotes/origin/HEAD >/dev/null 2>&1 && printf 있음 || printf 없음 )/$( cd "$MF_REPO" && git remote get-url origin >/dev/null 2>&1 && printf 원격있음 || printf 원격없음 )/$( cd "$MF_REPO" && git rev-parse --verify --quiet refs/remotes/origin/derived-only >/dev/null 2>&1 && printf 있음 || printf 없음 )" \
  "derived-only/없음/원격있음/없음"
write_manifest "$MF" "" "" "(없음)"
MANIFEST="$MF"
# `RUN_DIR` 를 비워 부른다 — 동결된 사본이 있으면 유도 자체가 일어나지 않아 이 절이
# 재려는 것을 재지 못한다.
if ( RUN_DIR=""; BASE_BRANCH=""; check_base_branches ) >/dev/null 2>&1; then
  bad "베이스 브랜치 (없음)" "해소되지 않는 유도값이 킥오프를 통과했다 — 런이 조용히 체크아웃된 브랜치를 베이스로 삼는다"
else
  ok "해소되지 않는 유도값이 거부된다 ((없음) 분기가 검증에서 면제되지 않는다)"
fi
# 그 거절 문면이 fetch 의 성패를 진술하는가. `base_fetch` 는 `2>/dev/null` 과 `|| true`
# 로 오프라인·자격 만료·원격 부재·해소 불가 별칭을 전부 같은 침묵으로 만드는데, 킥오프는
# 그 침묵에 하드 스톱을 거는 유일한 자리다 — 「fetch 이후에도 없음」이라고 단정하면
# 무인 런에서 아침에 이 줄을 읽는 사람이 브랜치 이름 쪽으로 간다. 이 픽스처는 지금
# 원격이 없는 경로를 가리키므로 fetch 는 실패한 쪽이어야 한다.
BBMSG25F=$( ( RUN_DIR=""; BASE_BRANCH=""; check_base_branches ) 2>&1 | tail -1 )
case "$BBMSG25F" in
  *"fetch 가 실패했습니다"*) ok "하드 스톱 문면이 fetch 의 성패를 관측대로 진술한다" ;;
  *) bad "베이스 브랜치 문면" "fetch 실패를 브랜치명 오류와 구별하지 않는다: $BBMSG25F" ;;
esac
# 원격을 되돌린다 — 아래 절은 유도값이 해소되는 쪽을 재므로 원격 추적 ref 가 필요하다.
#
# **`main` 을 체크아웃하지 않고 `derived-only` 에 남긴다.** 되돌린 뒤 `main` 위에 서면
# 유도의 두 팔이 — `origin/HEAD` 로 해소하는 팔과 체크아웃된 이름으로 내려가는 팔이 —
# 둘 다 `main` 을 내어, 절 끝의 단언이 자기 라벨이 주장하는 구별을 하지 못한다.
#
# **`origin/HEAD` 는 명시적으로 세운다.** fetch 가 원격 HEAD 를 따라 그것을 만들어 주는
# 것은 비교적 최근 동작이고, 만들지 않는 판본에서는 유도가 둘째 팔로 내려간다. 그러면
# 어느 팔이 답했는지가 호스트마다 갈리는데 두 팔의 답이 같으면 어느 쪽이든 통과해서,
# 그 갈림이 어디에도 드러나지 않는다.
( cd "$MF_REPO" \
  && git remote set-url origin "$MF_ORIGIN" \
  && git fetch -q origin \
  && git remote set-head origin -a ) >/dev/null 2>&1
# 두 팔이 실제로 다른 값을 내는 상태인지 반증 가능하게 확인한다 — 위 체인도 출력을 버린다.
check "복원 뒤 체크아웃된 이름과 해소되는 이름이 갈린다" \
  "$( cd "$MF_REPO" && git rev-parse --abbrev-ref HEAD )/$( cd "$MF_REPO" && git rev-parse --abbrev-ref origin/HEAD 2>/dev/null )" \
  "derived-only/origin/main"
if ( RUN_DIR=""; BASE_BRANCH=""; check_base_branches ) >/dev/null 2>&1; then
  ok "해소되는 유도값은 그대로 통과한다 (파생값 검증이 공허하지 않다)"
else
  bad "베이스 브랜치 (없음)" "실재하는 유도값이 거부됐다: $( ( check_base_branches ) 2>&1 | tail -1 )"
fi
# 체크아웃된 이름은 `derived-only` 이므로 기대값 `main` 은 첫 팔에서만 나온다.
check "유도된 이름이 체크아웃된 HEAD 가 아니라 해소되는 이름이다" \
  "$( ( RUN_DIR=""; BASE_BRANCH=""; base_branch home ) )" "main"
# 절이 만든 지역 브랜치를 치운다. 되돌림이 ref 집합만 복원하고 지역 브랜치를 남기면
# 다음에 이 레포를 쓰는 절이 「절 이전 형상」을 전제할 수 없다.
( cd "$MF_REPO" \
  && git checkout -q main \
  && git branch -D derived-only ) >/dev/null 2>&1
check "절이 만든 지역 브랜치가 남지 않는다" \
  "$( cd "$MF_REPO" && git rev-parse --abbrev-ref HEAD )/$( cd "$MF_REPO" && git rev-parse --verify --quiet refs/heads/derived-only >/dev/null 2>&1 && printf 있음 || printf 없음 )" \
  "main/없음"
write_manifest "$MF"
MANIFEST="$MF"

# --- 25e 드라이버의 problem 행이 게이트의 동일성 축에 걸린다 ----------------
# 픽스처는 게이트가 쓴 행을 게이트가 읽는 닫힌 고리를 재는데, 실물은 드라이버가 쓴
# 행을 게이트가 읽는다. 그 간극에서 `세그먼트=` 가 통째로 빠져 있었고, 앵커 조회와
# 멤버 추출이 양방향으로 죽어 있었다.
LEDGER="$WORK/ledger-problem.md"; : > "$LEDGER"
ledger_row 'problem' "세그먼트=S4" "동일성=결함-A" "현재 단=R2" "생성 등급=워크트리쓰기" "payload=근본원인"
PIDENT25=$( { grep -F '세그먼트=S4 |' "$LEDGER" || true; } \
            | tr '|' '\n' | sed -n 's/^ *동일성=//p' | sed 's/[[:space:]]*$//' )
check "게이트의 앵커 조회가 드라이버 problem 행을 잡는다" "$PIDENT25" "결함-A"
PSEG25=$( { grep -F '동일성=결함-A |' "$LEDGER" || true; } \
          | sed -n 's/.*세그먼트=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' )
check "게이트의 멤버 추출이 드라이버 problem 행에서 id 를 낸다" "$PSEG25" "S4"
# 위 둘은 필드가 그 자리에 있으면 성립하는 형상 단언이다. 실제 작성 지점이 그 필드를
# 내는지는 따로 봐야 한다 — 빠져 있던 것이 바로 그 지점이었다.
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" \
     | grep_all_q -F "ledger_row 'problem' \"세그먼트=\$seg\""; then
  ok "드라이버의 problem 작성 지점이 세그먼트를 첫 필드로 낸다"
else
  bad "problem 행" "작성 지점에 세그먼트= 가 없다 — 동일성 축이 실물 런에서 발화하지 않는다"
fi
# 같은 축의 세 번째 판독기. 게이트 자신의 problem 작성기는 `동일성`·`현재 단`·`생성 등급`
# 셋을 필수로 선언하고, 면제 규칙이 그 `생성 등급` 을 읽는다. 드라이버가 그 필드를
# 빠뜨리면 실물 런이 만든 의무는 닫히지도 면제되지도 않고, 그 런은 done 을 제안할 수
# 없다.
PGRADE25=$( { grep -F '동일성=결함-A |' "$LEDGER" || true; } \
            | tr '|' '\n' | sed -n 's/^ *생성 등급=//p' | sed 's/[[:space:]]*$//' )
case "$PGRADE25" in
  읽기|워크트리쓰기) ok "드라이버 problem 행의 생성 등급이 면제 가능한 축2 등급이다 ($PGRADE25)" ;;
  '') bad "problem 행" "생성 등급이 비어 있다 — 종료 조건 3 이 이 의무를 영원히 면제하지 못한다" ;;
  *)  bad "problem 행" "생성 등급이 면제 어휘 밖이다: $PGRADE25" ;;
esac
if sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep_all_q -F '"생성 등급=워크트리쓰기"'; then
  ok "드라이버의 problem 작성 지점이 생성 등급을 낸다"
else
  bad "problem 행" "작성 지점에 생성 등급= 이 없다 — 픽스처만 그 필드를 싣는다"
fi

# --- 25f 전사는 시도로 스코프되고 잘리지 않는다 -----------------------------
# 이 절은 **드라이버가 실제로 파견하는 id 로** 잰다. 앞 판본은 `SLOG` 같은 종류 하나짜리
# 이름으로 쟀는데, 실물의 파견 id 는 `S4:<세그먼트>:<사이클>` 이고 원장 결과 행은
# 종류(`스테이지=S4`)만 실었다. 그래서 시도 계수가 실물에서는 영원히 1 이었는데도 이
# 절은 전부 초록이었다.
#
# 그리고 파견을 흉내 내는 것이 아니라 **파견이 실제로 쓰는 핀 함수를 태운다**. 앞
# 판본은 하네스가 손으로 쓴 핀을 자기가 다시 읽었을 뿐이라, 스코프를 통째로 되돌려도
# 여덟 단언 중 하나만 빨개졌다.
RUN_DIR="$WORK/logscope"; mkdir -p "$RUN_DIR/log"
LEDGER="$WORK/ledger-logscope.md"; : > "$LEDGER"
SEG25="S4:segA:1"           # 드라이버가 실제로 파견하는 철자
KIND25=S4                   # 원장 결과 행이 싣는 종류
# 핀이 없을 때는 스코프 없는 이름이 답이다 — 이 스코프를 몰랐던 드라이버가 남긴
# 전사와, 하네스가 직접 써 넣는 전사가 그 형태다.
printf '옛 전사\n' > "$RUN_DIR/log/$SEG25.json"
check "핀이 없으면 스코프 없는 전사를 읽는다" "$(stage_log_path "$SEG25")" "$RUN_DIR/log/$SEG25.json"
rm -f "$RUN_DIR/log/$SEG25.json"

# 1회차 파견. 파견이 부르는 함수를 그대로 부른다.
stage_pin_attempt "$SEG25" >/dev/null
P1_25=$(stage_log_path "$SEG25")
printf '{"session_id":"AAAA-attempt1"}\n1회차 전사 %s\n' "$LIT_RECONVERGE_TERMINAL" >> "$P1_25"
BYTES1_25=$(wc -c < "$P1_25" | tr -d ' ')
# 1회차가 park 하고 그 결과가 원장에 남은 뒤 2회차가 파견된다 — 손실이 가장 큰 조합이
# 정확히 이것이다. 왜 멈췄는지는 정지 기록에 남지만 거기까지 어떻게 갔는지는 이
# 전사에만 있다. 행은 드라이버가 쓰는 철자 그대로 — 종류와 파견 id 를 둘 다 싣는다.
ledger_row 'stage-result' "세그먼트=segA" "스테이지=$KIND25" "파견 id=$SEG25" \
  "종료 코드=0" "종단 부류=의도된 park"
check "결과 행이 남으면 시도 계수가 실제 파견 id 로 올라간다" "$(stage_attempt "$SEG25")" "2"

# 2회차 파견. 같은 세그먼트, 같은 사이클 — 재개하면 실제로 이 형태가 된다.
stage_pin_attempt "$SEG25" >/dev/null
P2_25=$(stage_log_path "$SEG25")
printf '{"session_id":"BBBB-attempt2"}\n2회차 전사\n' >> "$P2_25"
if [ "$P1_25" != "$P2_25" ]; then
  ok "재파견이 앞 시도와 다른 전사 경로를 쓴다"
else
  bad "전사 스코프" "두 시도가 같은 경로를 쓴다: $P1_25"
fi
# 아래 넷이 이 이슈의 본론이다. 경로가 갈리지 않으면 덧붙임이 두 전사를 이어 붙이고,
# 파일을 통째로 훑는 판독기들이 앞 시도의 내용을 돌려준다 — 잘림 시절에는 없던 오독이다.
check "1회차 전사가 재파견 뒤에도 바이트 그대로 남아 있다" "$(wc -c < "$P1_25" | tr -d ' ')" "$BYTES1_25"
if grep_all_q -F '2회차 전사' < "$P1_25"; then
  bad "전사 스코프" "2회차가 1회차 파일에 이어 붙었다 — 판독기가 두 시도를 한 전사로 읽는다"
else
  ok "2회차가 1회차 파일에 이어 붙지 않는다"
fi
check "세션 id 판독기가 이 시도의 것을 낸다" "$(stage_session_id "$SEG25")" "BBBB-attempt2"
# `predicate_reconverge` 는 제어 흐름이다. 1회차의 종단 리터럴이 2회차 자리에서 읽히면
# 크래시한 재수렴이 참으로 통과하고 park 가 건너뛰어진다.
if predicate_reconverge "$SEG25"; then
  bad "전사 스코프" "재수렴 술어가 앞 시도의 종단 리터럴로 참이 된다 — park 가 건너뛰어진다"
else
  ok "재수렴 술어가 앞 시도의 종단 리터럴을 읽지 않는다"
fi
# 원장 행이 유실된 재개에서도 핀은 올라가야 한다. 계수만으로는 1 에 머물러 두 파견이
# 한 경로로 떨어지고, 열기가 덧붙임이라 두 전사가 이어 붙는다.
: > "$LEDGER"
stage_pin_attempt "$SEG25" >/dev/null
P3_25=$(stage_log_path "$SEG25")
if [ "$P3_25" != "$P1_25" ] && [ "$P3_25" != "$P2_25" ]; then
  ok "결과 행이 없는 재개에서도 핀이 앞 시도들을 넘어간다"
else
  bad "전사 스코프" "원장 행이 없으면 앞 시도의 경로로 되돌아간다: $P3_25"
fi
# 크기 단조. 세 시도를 태운 뒤 이 스테이지의 전사 코퍼스는 1회차 바이트를 여전히 담고
# 있어야 한다 — 「크기가 단조 증가한다」가 재는 것이 이것이다.
printf '3회차 전사\n' >> "$P3_25"
CORPUS25=$(cat "$RUN_DIR/log/$SEG25"#*.json | wc -c | tr -d ' ')
if [ "$CORPUS25" -gt "$BYTES1_25" ]; then
  ok "전사 코퍼스의 크기가 시도를 거치며 단조 증가한다"
else
  bad "스테이지 스트림" "코퍼스가 1회차보다 작거나 같다 ($CORPUS25 <= $BYTES1_25) — 어느 시도의 바이트가 사라졌다"
fi
# 파견이 핀을 쓰지 않으면 위 단언들은 하네스가 손으로 쓴 핀만 재고 실물은 재지
# 않는다.
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'attempt=$(stage_pin_attempt "$stage")'; then
  ok "파견이 이 시도의 번호를 핀으로 고정한다"
else
  bad "전사 스코프" "파견이 시도 번호를 고정하지 않는다 — 결과 행이 쌓이면 판독이 어긋난다"
fi
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'out=$(stage_log_path "$stage")'; then
  ok "파견이 판독기와 같은 경로 규칙을 쓴다"
else
  bad "전사 스코프" "파견과 판독이 다른 경로 규칙을 쓴다"
fi
# 세션 id 도 같은 핀에서 유도돼야 한다. 다시 세면 결과 행이 늘어난 뒤 값이 어긋나고,
# CLI 가 중복 세션을 거부해 재파견이 즉시 죽는다.
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'session_uuid "$stage" "$attempt"'; then
  ok "파견이 전사 경로와 같은 핀에서 세션 id 를 유도한다"
else
  bad "세션 id" "파견이 세션 id 를 다시 세어 유도한다 — 재파견이 같은 UUID 로 죽는다"
fi
# 드라이버가 실제로 쓰는 결과 행에 파견 id 가 없으면 계수기는 종류만 보게 되고, 이
# 절의 계수 단언은 하네스가 손으로 실은 필드만 재게 된다.
# 개수로 잰다. 존재형이면 세그먼트가 파견하는 두 스테이지 중 하나만 필드를 잃어도
# 나머지 하나가 단언을 통과시킨다 — 잃은 쪽의 시도 계수는 실물에서 다시 1 에 묶인다.
check "드라이버의 세그먼트 결과 행 두 자리가 파견 id 를 싣는다" \
  "$( sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | { grep -cF '"파견 id=$sid"' || true; } )" "2"
check "감사 결과 행도 파견 id 를 싣는다" \
  "$( { grep -cF '"파견 id=S2"' "$DRIVER" || true; } )" "1"
# 경로가 갈려도 열기가 잘림이면 두 번째 결함은 그대로다. 잘림은 조용하다 — 오프셋을
# 들고 tail 하는 소비자는 파일이 자라는 중에도 영원히 빈 결과를 받는다.
if grep_all_q -F '>> "$out" 2>> "$err"' < "$DRIVER"; then
  ok "스테이지 스트림이 덧붙임으로 열린다"
else
  bad "스테이지 스트림" "잘림 모드로 열린다 — 오프셋 리더가 조용히 귀머거리가 된다"
fi
if grep_all_q -F '> "$out" 2> "$RUN_DIR/log/$stage.err"' < "$DRIVER"; then
  bad "스테이지 스트림" "잘림 리다이렉션이 남아 있다"
else
  ok "잘림 리다이렉션이 남아 있지 않다"
fi

# 중단 기록은 분류의 첫 축이다. 스트림만 시도로 갈리고 이 축이 안 갈리면, 같은 run id
# 로 재개했을 때 `segment_cycle` 이 사이클 0 에서 시작해 같은 파견 id 를 다시 쓰므로
# 2회차가 아무리 정상 종료해도 1회차가 남긴 기록 때문에 `의도된 park` 이 되고, 첫 시도가
# park 한 세그먼트는 재개로 되살아나지 않는다.
mkdir -p "$RUN_DIR/halt"
HALT25=$(halt_record_path "$SEG25")
check "중단 기록 경로가 이 시도로 스코프된다" "$HALT25" "$RUN_DIR/halt/$SEG25#3.md"
printf '# 정지\n**재호출 명령**: /cc-cmds:x\n<!-- /cc-pipeline-halt v1 -->\n' > "$HALT25"
if halt_record_present "$SEG25"; then
  ok "이 시도가 남긴 중단 기록은 이 시도의 판정 입력이다"
else
  bad "중단 기록 스코프" "자기 시도의 중단 기록을 읽지 못한다"
fi
stage_pin_attempt "$SEG25" >/dev/null
if halt_record_present "$SEG25"; then
  bad "중단 기록 스코프" "재파견이 앞 시도의 중단 기록을 자기 것으로 읽는다"
else
  ok "재파견이 앞 시도의 중단 기록을 읽지 않는다"
fi
check "앞 시도가 park 해도 정상 종료한 재파견은 정상 완료로 분류된다" \
  "$(classify_termination "$SEG25" 0 0)" "정상 완료"
# 그 이름은 스테이지가 스스로 짓는다 — 파견이 넘기는 id 에 시도가 없으면 모든 시도의
# 기록이 한 경로에 앉고 위 단언들이 잴 것이 없어진다.
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'CC_PIPELINE_STAGE_ID="$stage#$attempt"'; then
  ok "파견이 스테이지에 시도까지 실은 id 를 넘긴다"
else
  bad "중단 기록 스코프" "파견이 무스코프 id 를 넘겨 모든 시도의 중단 기록이 한 경로에 앉는다"
fi

# --- 25g 세그먼트 결과 행의 세션 계보 ---------------------------------------
# `segment_cycle` 의 지역 변수는 `sid` 다. 스코프에 없는 이름을 넘기면 `set -u` 아래에서
# 명령 치환 서브셸이 죽고 필드가 조용히 빈 값이 된다 — 부모 셸은 계속 돈다.
check "세그먼트 결과 행 두 자리가 스코프 안의 파견 id 로 세션 id 를 유도한다" \
  "$( sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | { grep -cF 'stage_session_id "$sid"' || true; } )" "2"
check "세그먼트 안에 스코프 밖 이름으로 세션 id 를 유도하는 자리가 없다" \
  "$( sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | { grep -cF 'stage_session_id "$stage"' || true; } )" "0"
check "세그먼트 결과 행 두 자리가 부모를 싣는다" \
  "$( sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | { grep -cF '"부모=$(stage_parent_id)"' || true; } )" "2"
# 그 값에 하중을 건 소비자 둘을 실제로 태운다. 형상 단언만으로는 필드가 실려도 소비자가
# 요구하는 형태인지 알 수 없다 — 재부착 검증은 값 뒤의 공백을 요구하고, 머지 규칙은 빈
# 계보를 통과가 아니라 거절로 처리한다.
LEDGER="$WORK/ledger-lineage.md"; : > "$LEDGER"
ledger_row 'stage-result' "세그먼트=segL" "스테이지=S4" "파견 id=S4:segL:0" "종료 코드=0" \
  "아티팩트 술어 결과=0" "세션 id=SID-IMPL" "부모=SID-ROUTER" "종단 부류=정상 완료"
ledger_row 'stage-result' "세그먼트=segL" "스테이지=S5" "파견 id=S5:segL:0" "종료 코드=0" \
  "아티팩트 술어 결과=0" "세션 id=SID-REV" "부모=SID-ROUTER" "종단 부류=정상 완료"
check "게이트의 재부착 검증이 리뷰 스테이지의 세션을 이 세그먼트의 것으로 찾는다" \
  "$( { grep -E '^- `stage-result`' "$LEDGER" | grep -F '세그먼트=segL ' || true; } \
      | { grep -cF '세션 id=SID-REV ' || true; } )" "1"
if GATE_ACT=머지 GATE_SEGMENT=segL GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>/dev/null; then
  ok "세션 계보가 실리면 고정 그래프 경로의 머지가 통과한다"
else
  bad "세션 계보" "계보가 실려도 머지가 거절된다: $( GATE_ACT=머지 GATE_SEGMENT=segL GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>&1 | tail -1 )"
fi
# 반대 방향 — 필드가 비면 그 규칙은 통과가 아니라 거절이다. 이것이 이 절이 재는 손실의
# 실체이며, 이 단언이 없으면 위 통과가 규칙이 공허해서 나온 것인지 구별되지 않는다.
: > "$LEDGER"
ledger_row 'stage-result' "세그먼트=segL" "스테이지=S4" "파견 id=S4:segL:0" "종료 코드=0" \
  "아티팩트 술어 결과=0" "세션 id=" "부모=SID-ROUTER" "종단 부류=정상 완료"
ledger_row 'stage-result' "세그먼트=segL" "스테이지=S5" "파견 id=S5:segL:0" "종료 코드=0" \
  "아티팩트 술어 결과=0" "종단 부류=정상 완료"
if GATE_ACT=머지 GATE_SEGMENT=segL GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>/dev/null; then
  bad "세션 계보" "빈 계보를 통과로 처리한다 — 규칙이 공허하게 참이 된다"
else
  ok "빈 계보는 통과가 아니라 거절이다 (필드가 비면 머지가 매번 막힌다)"
fi
# 라우터 경로의 행은 `스테이지=` 에 세그먼트 id 를 싣는다. 세그먼트 이름이 고정 그래프의
# 리뷰 번호와 같은 `S5` 여도 구현 행 하나가 리뷰 행으로 집히면 안 된다 — 집히면 같은
# 세션을 두 번 읽어 리뷰가 없는데도 그 세그먼트의 머지 등급 행위가 전부 거절된다.
: > "$LEDGER"
ledger_row 'stage-result' "세그먼트=S5" "스테이지=S5" "종류=implement" "종료 코드=0" \
  "아티팩트 술어 결과=0" "세션 id=SID-IMPL" "부모=SID-SHIFT" "종단 부류=정상 완료"
if GATE_ACT=머지 GATE_SEGMENT=S5 GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>/dev/null; then
  ok "세그먼트 이름이 S5 여도 라우터 경로의 구현 행은 리뷰 행으로 집히지 않는다"
else
  bad "세션 계보" "S5 이름의 구현 행 하나를 리뷰로도 읽어 자기 리뷰로 거절한다: $( GATE_ACT=머지 GATE_SEGMENT=S5 GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>&1 | tail -1 )"
fi
# 같은 세그먼트에 리뷰 행이 실리면 계보 대조는 그대로 돈다 — 위 통과가 폴백을 꺼서 규칙을
# 공허하게 만든 결과가 아님을 가른다.
ledger_row 'stage-result' "세그먼트=S5" "스테이지=S5" "종류=review" "종료 코드=0" \
  "아티팩트 술어 결과=0" "세션 id=SID-REV" "부모=SID-IMPL" "종단 부류=정상 완료"
if GATE_ACT=머지 GATE_SEGMENT=S5 GATE_LEDGER="$LEDGER" /bin/sh "$script_dir/rules/구현-리뷰-분리.sh" 2>/dev/null; then
  bad "세션 계보" "구현 세션을 부모로 둔 리뷰를 통과시킨다"
else
  ok "라우터 경로에서도 구현 세션을 부모로 둔 리뷰는 거절된다"
fi

# --- 25h 게이트의 스테이지 런처도 같은 규칙으로 연다 ------------------------
# 스테이지 스트림의 작성자가 둘인데 위 스트림 단언 둘은 `run.sh` 만 본다. 라우터 경로에서
# 실제로 스테이지를 띄우는 것은 게이트이고, 그쪽이 무스코프 잘림으로 열면 한 세그먼트의
# 모든 파견이 같은 파일 하나를 매번 잘라 쓴다 — 구현 스테이지의 전사가 같은 세그먼트의
# 리뷰 스테이지에 지워진다.
GATE25="$script_dir/gate.sh"
if grep_all_q -F '> "$RUN_DIR/log/$seg.json" 2> "$RUN_DIR/log/$seg.err"' < "$GATE25"; then
  bad "스테이지 스트림" "게이트 런처에 무스코프 잘림 경로가 남아 있다"
else
  ok "게이트 런처에 무스코프 잘림 경로가 남아 있지 않다"
fi
# 런처가 그 두 함수를 **부른다**는 사실. 아래 번인은 함수를 직접 태우므로 런처와 함수
# 사이의 이음매는 재지 않고, 드라이버 쪽 대칭 자리(`stage_spawn()`)가 같은 두 줄을 재는
# 동안 게이트 쪽만 비어 있었다 — 시도 번호를 상수로, 전사 경로를 무스코프 이름으로
# 되돌려도 전 스위트가 초록이었다. 그 이음매가 정확히 이 절이 고치려던 실패 양상이다.
if sed -n '/^gate_launch_stage()/,/^}/p' "$GATE25" | grep_all_q -F 'attempt=$(gate_pin_attempt "$seg")'; then
  ok "게이트 런처가 이 시도의 번호를 핀으로 고정한다"
else
  bad "전사 스코프" "게이트 런처가 시도 번호를 고정하지 않는다 — 두 파견이 한 경로에 앉는다"
fi
if sed -n '/^gate_launch_stage()/,/^}/p' "$GATE25" | grep_all_q -F 'out=$(stage_log_path "$seg")'; then
  ok "게이트 런처가 판독기와 같은 경로 규칙을 쓴다"
else
  bad "전사 스코프" "게이트 런처와 판독이 다른 경로 규칙을 쓴다"
fi
# 아래 두 줄은 형상 단언으로 남고, 이유는 둘이 서로 다르다.
#
# **두 줄이 사는 함수가 바뀌었다.** 스테이지의 수명이 라우팅 세션에서 떨어져 나가면서
# 래퍼 기동과 결과 기록은 파견 절반이 아니라 분리된 감독자(`gate_verb_supervise_stage`)
# 안에 있다. 추출 범위를 옮기지 않으면 두 grep 은 바뀐 코드를 보지 못해 **결정적으로**
# 빨개지고, 그것이 지키던 성질은 아무도 지키지 않는다. 그래서 지우지 않고 옮긴다 —
# 성질 자체는 옮겨간 자리에서 그대로 유효하다.
#
# 리다이렉션 연산자 — 태워도 갈리지 않는다. 전진 루프가 이미 있는 `.json`·`.err` 를
# 건너뛰므로 감독자가 여는 것은 언제나 **아직 없는 경로**이고, 없는 파일에 대해 잘림과
# 덧붙임의 관측 결과는 같다. 덧붙임은 핀이 틀렸을 때를 위한 두 번째 방어선이라 소스 문면
# 말고는 증인이 없다.
#
# 결과 기록기 인자 — 이쪽은 태울 수 있고, 게이트 스위트가 스텁 CLI 로 실제로 태운다.
# 인자를 빼면 기록기가 무스코프 이름으로 되돌아가 결과 줄을 못 읽고 세션 id 가 `미상` 이
# 되며, 그 자리에서 빨개진다. 여섯째 인자는 「기동 전 행 수」가 아니라 이 시도의 파견
# 인가 행 줄 번호(`$dispatch_line`)이며, 파견이 즉시 반환하게 된 뒤로는 그것만이
# 「스테이지 자신이 게이트를 불렀다」를 뜻한다. 여기 남는 형상 단언은 인자 나열 자체를
# 이름으로 집을 뿐 하중은 그 실행 단언이 진다.
if sed -n '/^gate_verb_supervise_stage()/,/^}/p' "$GATE25" | grep_all_q -F '>> "$out" 2>> "$err"'; then
  ok "감독자가 스테이지 스트림을 덧붙임으로 연다"
else
  bad "스테이지 스트림" "감독자가 잘림 모드로 연다"
fi
if sed -n '/^gate_verb_supervise_stage()/,/^}/p' "$GATE25" \
     | grep_all_q -F 'gate_record_stage_outcome "$alias" "$seg" "$kind" "$attempt" "$rc" "$dispatch_line" "$out"'; then
  ok "감독자의 결과 기록기가 이 파견이 실제로 쓴 스트림을 받는다"
else
  bad "스테이지 스트림" "결과 기록기가 스트림 경로를 다시 유도한다"
fi

# 여기부터는 게이트의 함수를 **실제로 태운다.**
#
# 앞 판본의 다섯 단언은 전부 `gate.sh` 소스를 `grep -F` 하는 형상 단언이었고, 형상은
# 리터럴만 보존되면 초록이다 — 시도 전진 루프만 지워 두 파견이 한 경로로 떨어지게 만들어도
# 다섯이 전부 통과했다. 「고쳤다」가 거짓이었던 자리가 정확히 여기인데 새 펜스가 그 거짓을
# 잡지 못했다.
#
# 별도 프로세스인 이유: 게이트를 소싱하면 드라이버가 다시 소싱되며 이 하네스가 이미 세워
# 둔 `RUN_DIR`·`LEDGER`·`PATH` 가 초기화된다. 소싱 시임은 게이트가 이미 싣고 있다.
GB25="$WORK/gate-burn"
mkdir -p "$GB25/log"
# 1회차의 바이트를 디스크에 심어 둔다. 전진 루프가 없으면 2회차가 이 경로에 앉는다.
printf 'ATTEMPT1\n' > "$GB25/log/segB#1.json"
: > "$GB25/log/segB#1.err"
: > "$GB25/ledger.md"
cat > "$GB25/burn.sh" <<'GBEOF'
#!/usr/bin/env bash
# 25h 번인 — 하네스가 런타임에 쓰고 별도 프로세스로 태운다.
set -uo pipefail
GATE="$1"; RD="$2"; MFP="$3"
# 드라이버는 자기 하위 프로세스를 위해 PATH 를 정제 집합으로 고정하고, 소싱하면 그것까지
# 들어온다 — 그러면 `jq` 가 사라져 결과 줄 파싱이 조용히 빈 값을 낸다.
HP="$PATH"
CC_GATE_SOURCE_ONLY=1
export CC_GATE_SOURCE_ONLY
# shellcheck disable=SC1090
. "$GATE" || exit 9
PATH="$HP"
unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
# 소싱은 드라이버의 `-e` 도 들여온다. 아래는 실패를 기대하는 호출을 포함한다.
set +e
# 경로 변수는 소싱 **뒤에** 세운다 — 드라이버가 로딩 중 자기 경로 변수를 빈 문자열로
# 다시 초기화하므로 앞에 세우면 조용히 지워진다.
RUN_DIR="$RD"
LEDGER="$RD/ledger.md"
MANIFEST="$MFP"
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY

# (A) 시도 유도가 디스크에 있는 1회차를 넘어 전진하는가, 그 번호를 핀으로 남기는가,
#     1회차 바이트는 그대로인가, 그리고 판독기의 경로 함수가 같은 이름을 내는가.
a=$(gate_pin_attempt segB)
p=$(stage_log_path segB)
printf 'A %s %s %s %s\n' \
  "$a" "$(cat "$RUN_DIR/segB.attempt" 2>/dev/null)" \
  "$(cat "$RUN_DIR/log/segB#1.json" 2>/dev/null)" "${p#$RUN_DIR/}"

# (B) 핀이 2 이고 접미 중단 기록이 없는데 **무접미 기록만** 디스크에 있을 때, 결과
#     기록기가 그것을 자기 것으로 읽지 않는가. 읽으면 `의도된 park` 이 나온다.
mkdir -p "$RUN_DIR/halt"
printf '# 정지\n<!-- /cc-pipeline-halt v1 -->\n' > "$RUN_DIR/halt/segB.md"
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"session_id":"SID-B","total_cost_usd":0}' > "$p"
gate_record_stage_outcome home segB review 2 0 0 "$p" >/dev/null 2>&1
printf 'B %s\n' "$( { grep -E '^- `stage-result`' "$LEDGER" 2>/dev/null || true; } \
                    | sed -n 's/.*종단 부류=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | tail -1)"

# (C) 반대 방향 — 자기 시도의 기록은 읽어야 한다. 이것이 없으면 (B) 는 「중단 기록을
#     아예 안 본다」로도 통과한다.
b1=없음; b2=있음
printf '# 정지\n<!-- /cc-pipeline-halt v1 -->\n' > "$RUN_DIR/halt/segB#2.md"
halt_record_present segB && b1=있음
rm -f "$RUN_DIR/halt/segB#2.md"
halt_record_present segB || b2=없음
printf 'C %s/%s\n' "$b1" "$b2"

# (D) 게이트 정산 쪽 분류 사슬도 드라이버 분류기와 같은 원장 판독으로 스테이지가 스스로
#     답한 사다리 기록을 park 근거에서 뺀다. 설계 스테이지의 1회차를 두 분류기에 함께
#     태운다 — 게이트는 `gate_record_stage_outcome` 이 쓴 `stage-result` 행, 드라이버는
#     설계 술어의 rc 를 받은 `classify_termination`. 기록만 → 의도된 park, 좌석 답 행 →
#     그대로 의도된 park, 스테이지 답 행에 동결 문구와 동결된 문서 → 정상 완료, 스테이지
#     답 행이지만 스트림에 동결 문구가 없음 → 공허한 성공. 픽스처 원장은 런 이름도
#     `## 실행 ` 표제도 없으므로 게이트 원장처럼 파일 전체를 이 런의 행으로 읽게 둔다.
LEDGER_SCOPE=파일
DOC="$RUN_DIR/design-doc.md"
printf '# 문서\n\n**상태**: 동결됨\n' > "$DOC"
d_class() {  # d_class <seg> <답한 주체|-> <동결 문구 있음|없음> — 그 seg 의 1회차 「게이트:드라이버」 부류
  local s="$1" by="$2" rec="$RUN_DIR/halt/$1#1.md" q g pr=0
  printf '1\n' > "$RUN_DIR/$s.attempt"
  printf '%s\n' '<!-- cc-pipeline-halt v1; writer=design-discuss-unattended; reader=orchestrator; stage='"$s"'#1; run=testrun -->' \
    '**스킬**: design-discuss-unattended' '**스텝**: Step 7U / ladder-unsettled' '**분류**: gate-unanswerable' \
    '<!-- /cc-pipeline-halt v1 -->' > "$rec"
  [ "$by" = "-" ] || printf -- '- `중단 답` | 세그먼트=%s | 중단 기록=%s | 선택지=잔여로 두고 동결 | 답한 주체=%s | 기록 시각=x\n' \
    "$s" "$rec" "$by" >> "$LEDGER"
  # 스스로 답한 스테이지는 게이트를 거쳐 행위했으므로, 게이트 쪽 행 계수 갈래가 세는
  # 행위자=스테이지 의 `자율 승인` 행을 그 행 꼴 세그먼트로 남긴다.
  [ "$by" != "스테이지" ] || printf -- '- `자율 승인` | 세그먼트=%s | 행위자=스테이지 | 기록 시각=x\n' \
    "$(gate_stage_row_segment "$s" design)" >> "$LEDGER"
  q="$RUN_DIR/log/$s#1.json"
  { [ "$3" = "없음" ] || printf '%s\n' "$LIT_DESIGN_TERMINAL"
    printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"session_id":"SID-'"$s"'","total_cost_usd":0}'; } > "$q"
  gate_record_stage_outcome home "$s" design 1 0 0 "$q" >/dev/null 2>&1
  g=$( { grep -E '^- `stage-result`' "$LEDGER" 2>/dev/null || true; } | { grep -E "(세그먼트|스테이지)=$s \|" || true; } \
    | sed -n 's/.*종단 부류=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | tail -1)
  predicate_design "$s" || pr=$?
  printf '%s:%s' "$g" "$(classify_termination "$s" 0 "$pr" 2>/dev/null)"
}
printf 'D %s/%s/%s/%s\n' "$(d_class segL1 - 있음)" "$(d_class segL2 좌석 있음)" \
  "$(d_class segL3 스테이지 있음)" "$(d_class segL4 스테이지 없음)"
GBEOF
GB25_OUT=$(bash "$GB25/burn.sh" "$GATE25" "$GB25" "$MF" </dev/null 2>/dev/null)
check "게이트의 시도 유도가 디스크의 1회차를 넘어 전진하고 핀과 판독기 경로가 그 번호로 맞는다" \
  "$(printf '%s\n' "$GB25_OUT" | sed -n 's/^A //p')" "2 2 ATTEMPT1 log/segB#2.json"
check "핀이 있으면 결과 기록기가 앞 시도의 무접미 중단 기록을 자기 것으로 읽지 않는다" \
  "$(printf '%s\n' "$GB25_OUT" | sed -n 's/^B //p')" "공허한 성공"
check "자기 시도의 중단 기록은 읽는다 (B 가 중단 기록을 무시해서 통과한 것이 아니다)" \
  "$(printf '%s\n' "$GB25_OUT" | sed -n 's/^C //p')" "있음/없음"
GB25_D=$(printf '%s\n' "$GB25_OUT" | sed -n 's/^D //p')
check "게이트 정산 사슬과 드라이버 분류기가 기록만·좌석 답 행인 설계 사다리 기록을 함께 의도된 park 으로 읽는다" \
  "$(printf '%s' "$GB25_D" | cut -d/ -f1-2)" "의도된 park:의도된 park/의도된 park:의도된 park"
check "스테이지가 답하고 동결을 마친 설계 시도는 두 분류기 모두 정상 완료다" \
  "$(printf '%s' "$GB25_D" | cut -d/ -f3)" "정상 완료:정상 완료"
check "스테이지가 답했지만 동결 문구 없이 끝난 설계 시도는 두 분류기 모두 공허한 성공이다" \
  "$(printf '%s' "$GB25_D" | cut -d/ -f4)" "공허한 성공:공허한 성공"

DOC="$DOC_SAVE25"; DOC_KEY="$DOC_KEY_SAVE25"
RUN_DIR="$RUN_DIR_SAVE25"; LEDGER="$LEDGER_SAVE25"
MANIFEST="$MANIFEST_SAVE25"; RUN_ID="$RUN_ID_SAVE25"; GRANT="$GRANT_SAVE25"

# ---------------------------------------------------------------------------
# 26. 진행 중인 런에 다시 부르면 조용히 재계획하지 않는다
#
# 이 절은 전부 함수를 **태운다**. 소스를 `grep` 하는 형상 단언은 가드가 실제로
# 발화하는지에 대해 아무 말도 하지 않고, 이 부류의 결함이 정확히 「고쳤다고
# 적혀 있는데 실물에서 발화하지 않는다」였다.
# ---------------------------------------------------------------------------
RUN_DIR_SAVE26="$RUN_DIR"; LEDGER_SAVE26="$LEDGER"; RUN_ID_SAVE26="$RUN_ID"
IF26="$WORK/inflight"; mkdir -p "$IF26"
LEDGER="$IF26/ledger.md"; RUN_ID="R26"
cat > "$LEDGER" <<'EOF'
# 파이프라인 런 원장 — docs-x

## 계획 R26

## 실행 R25
- `segment` | id=OLD | 상태=머지됨 | 워크트리=/w/old

## 실행 R26
- `segment` | id=s1 | 상태=계획됨 | 워크트리=/w/s1
- `segment` | id=s1 | 상태=머지됨 | 워크트리=/w/s1
- `segment` | id=s2 | 상태=실행중 | 워크트리=/w/s2
EOF
# 원장은 문서로 키가 잡혀 있어 한 파일에 여러 런이 산다. 스코프 없는 판독이면
# 다른 밤의 세그먼트를 세고, 그 위에 세운 가드는 문서의 두 번째 런을 전부
# 거절한다 — 가드가 있으나 마나가 아니라 반대 방향으로 틀린다.
check "이 런의 세그먼트만 읽는다" "$(run_segment_ids | tr '\n' ' ')" "s1 s2 "
check "세그먼트 상태는 마지막 행이 이긴다" "$(run_segment_field s1 '상태')" "머지됨"

REPLAN=0
IF26_ERR="$IF26/refuse.err"
( check_inflight ) 2>"$IF26_ERR" >/dev/null; RC26=$?
check "이미 계획된 run-id 로 부르면 거절한다" "$RC26" "2"
if grep_all_q -F '이어받기가 아니라 재계획입니다' < "$IF26_ERR"; then
  ok "거절 문면이 이 호출을 재계획이라고 이름으로 말한다"
else
  bad "진행 중 런" "거절 문면이 재계획을 이름으로 말하지 않는다"
fi
check "거절이 이미 있는 세그먼트와 그 상태를 열거한다" \
  "$(grep -c '세그먼트 s[12] — 상태' "$IF26_ERR" || printf 0)" "2"

REPLAN=1
if ( check_inflight ) >/dev/null 2>&1; then
  ok "--replan 이 있으면 진행한다 (두 의도가 호출부에서 갈린다)"
else
  bad "진행 중 런" "--replan 인데도 거절했다"
fi
if grep_all_q -F 'kind=replan' < "$LEDGER"; then
  ok "--replan 재계획이 자율 승인 행으로 남는다"
else
  bad "진행 중 런" "재계획이 아무 기록도 남기지 않는다"
fi

REPLAN=0
LEDGER="$IF26/fresh.md"
printf '# 원장\n\n## 실행 R26\n' > "$LEDGER"
if ( check_inflight ) >/dev/null 2>&1; then
  ok "세그먼트가 없는 런은 그대로 진행한다 (가드가 새 런을 막지 않는다)"
else
  bad "진행 중 런" "세그먼트가 없는 런을 거절했다"
fi

# 여기까지의 픽스처는 전부 표제를 **먼저 심고** 시작한다. 그래서 표제가 없는
# 원장은 한 번도 이 가드에 닿지 않았고, 실측된 원장의 다수파가 정확히 그것이다 —
# `docs/pipeline-run/` 에서 `segment` 행을 가진 원장 68개 중 65개에 `## 실행` 줄이
# 없고, 없는 것 중 하나가 세그먼트 하나와 열린 PR 을 담은 살아 있는 런의 원장이다.
# 아래는 그 형태를 그대로 먹인다. 표제를 심지 않고, 실제 원장이 그렇듯 파일 이름이
# run-id 인 채로, 드라이버의 진입 순서(scope→init→guard)를 그대로 밟는다.
LEDGER_SCOPE_SAVE26="$LEDGER_SCOPE"
LEDGER="$IF26/R26X.md"; RUN_ID="R26X"; REPLAN=0
cat > "$LEDGER" <<'EOF'
# 파이프라인 런 보고서 — R26X

**런 id**: R26X · **앵커**: repo:o/r
- `run` | 교대=0 | run-id=R26X | 시작=2026-09-09T06:53:37Z
- `segment` | 교대=1 | id=S1 | 상태=계획됨 | 워크트리=/w/S1 | 브랜치=b
- `segment` | 교대=3 | id=S1 | 상태=리뷰중 | 워크트리=/w/S1 | 브랜치=b | PR=709
EOF
LEDGER_SCOPE=""
ledger_scope_resolve
check "표제가 하나도 없고 파일 이름이 run-id 면 파일 전체가 이 런의 것이다" \
  "$LEDGER_SCOPE" "파일"
ledger_init
check "앵커 없는 원장에 표제를 덧붙이지 않는다 (덧붙이면 다음 호출이 다시 빈 블록을 읽는다)" \
  "$(grep -c '^## 실행 ' "$LEDGER" || true)" "0"
check "표제가 없어도 이 런의 세그먼트를 읽는다" "$(run_segment_ids | tr '\n' ' ')" "S1 "
check "표제가 없어도 상태는 마지막 행이 이긴다" "$(run_segment_field S1 '상태')" "리뷰중"
IF26_ANCHORLESS="$IF26/anchorless.err"
( check_inflight ) 2>"$IF26_ANCHORLESS" >/dev/null; RC26A=$?
# 이 한 줄이 이 절의 하중이다. 고치기 전에는 여기서 0 이 나왔다 — 세그먼트 하나와
# 열린 PR 을 담은 원장을 가리켜도 가드가 통과했고, 그것이 이 가드가 막으려던 바로
# 그 시나리오다.
check "표제 없는 원장의 진행 중 런도 거절한다" "$RC26A" "2"
check "그 거절도 이미 있는 세그먼트와 상태를 열거한다" \
  "$(grep -c '세그먼트 S1 — 상태 리뷰중' "$IF26_ANCHORLESS" || printf 0)" "1"

# 같은 판독기를 「선행」 단조성도 쓴다. 앵커가 없으면 그것도 빈 값을 받아 절반이
# 조용히 무효가 되므로, 여기서 함께 잰다.
check "표제가 없어도 「선행」 단조성이 읽을 값을 받는다" \
  "$(run_segment_field S1 '브랜치')" "b"

# 셋째 형태 — 표제도 없고 파일 이름도 이 런이 아니다. 그 행들은 어느 런의 것으로도
# 읽을 수 없으므로, 0 을 답하는 것만은 하지 않는다.
LEDGER="$IF26/foreign.md"; RUN_ID="R26Y"
printf '# 원장\n- `segment` | id=S1 | 상태=계획됨 | 워크트리=/w/S1\n' > "$LEDGER"
LEDGER_SCOPE=""
ledger_scope_resolve
check "표제도 파일 이름도 이 런을 가리키지 않으면 스코프 판정 불가다" "$LEDGER_SCOPE" "불명"
ledger_init
check "판정 불가한 원장에는 아무것도 쓰지 않는다" \
  "$(grep -c '^## 실행 ' "$LEDGER" || true)" "0"
IF26_FOREIGN="$IF26/foreign.err"
( check_inflight ) 2>"$IF26_FOREIGN" >/dev/null; RC26B=$?
check "귀속할 수 없는 세그먼트 행에 0 을 답하지 않고 거절한다" "$RC26B" "2"
if grep_all_q -F '어느 런의 것인지 정할 수 없습니다' < "$IF26_FOREIGN"; then
  ok "거절 문면이 새 런이 아니라 스코프 판정 불가라고 말한다"
else
  bad "진행 중 런" "판정 불가 거절이 그 사유를 이름으로 말하지 않는다"
fi

# 반대 방향의 통제 — 표제가 서 있는 원장은 종전 그대로 블록으로 읽고, 내 블록이
# 비어 있으면 새 런으로 통과시킨다. 이것이 없으면 위 단언들은 「무엇이든
# 거절한다」로도 초록이 된다.
LEDGER="$IF26/blockform.md"; RUN_ID="R26Z"
printf '# 원장\n\n## 실행 R24\n- `segment` | id=OLD | 상태=머지됨 | 워크트리=/w/old\n' > "$LEDGER"
LEDGER_SCOPE=""
ledger_scope_resolve
check "표제가 있는 원장은 종전대로 블록으로 읽는다" "$LEDGER_SCOPE" "블록"
ledger_init
check "블록 형태에서는 이 런의 표제를 세운다" "$(grep -c '^## 실행 R26Z$' "$LEDGER" || true)" "1"
if ( check_inflight ) >/dev/null 2>&1; then
  ok "표제가 있는 원장의 다른 런 세그먼트는 이 런을 막지 않는다"
else
  bad "진행 중 런" "다른 런의 블록 때문에 새 런을 거절했다"
fi

# 가드가 정의만 되고 진입점에 걸려 있지 않으면 위 단언들은 전부 초록인 채로
# 아무것도 지키지 않는다. 이 두 줄만 형상 단언이고, 하중은 위가 진다.
if grep_all_q -E '^check_inflight$' < "$DRIVER"; then
  ok "가드가 진입점에서 실제로 불린다"
else
  bad "진행 중 런" "check_inflight 가 정의만 되고 진입점에 없다"
fi
# 스코프 판정은 `ledger_init` 이 표제를 덧붙이기 **전에** 서야 한다. 뒤에 서면 모든
# 원장이 블록 규율을 지키는 것처럼 보여 위 단언들이 재는 상태가 진입점에서 아예
# 발생하지 않는다.
ORDER26=$(grep -nE '^(ledger_scope_resolve|ledger_init|check_inflight)$' "$DRIVER" \
  | sed 's/^[0-9]*://' | tr '\n' ' ')
check "진입점 순서가 scope→init→guard 다" "$ORDER26" \
  "ledger_scope_resolve ledger_init check_inflight "
RUN_DIR="$RUN_DIR_SAVE26"; LEDGER="$LEDGER_SAVE26"; RUN_ID="$RUN_ID_SAVE26"
LEDGER_SCOPE="$LEDGER_SCOPE_SAVE26"

# ---------------------------------------------------------------------------
# 27. 진행 중인 체크는 실패가 아니고, 정착할 때까지 기다린다
#
# `gh pr checks` 는 진행 중을 8, 실패를 1 로 알린다. 참/거짓으로 읽으면 둘이
# 같은 값이 되고, 이 레포의 macOS 다리가 30~45분이라 무인 런이 push 뒤 곧바로
# 머지로 가면 거의 언제나 8 을 받는다 — 아침에 남는 것은 실패하지 않은 체크에
# 대한 실패 기록이다.
# ---------------------------------------------------------------------------
GH27="$WORK/ghseq"; mkdir -p "$GH27"
# 이 절은 자기 전제를 스스로 세운다. 벽시계 마감은 대기 예산보다 위이므로, 앞
# 절이 남긴 매니페스트의 마감이 이미 지났으면 대기가 첫 조회에서 끊기고 아래
# 단언은 「기다리지 않는다」를 관측한 채로 빨개진다 — 측정된 그대로다.
MANIFEST_SAVE27="$MANIFEST"; MANIFEST=""
# 호출 계수는 파일이다. `gh_q` 가 명령 치환 안에서 부르므로 서브셸이고, 변수로
# 세면 증가분이 그 자리에서 사라져 「기다렸다」가 늘 참이 된다.
gh() {
  local n code
  printf 'x\n' >> "$GH27/calls"
  n=$(grep -c . "$GH27/calls" || printf 0)
  code=$(sed -n "${n}p" "$GH27/codes")
  [ -n "$code" ] || code=$(tail -1 "$GH27/codes")
  return "$code"
}

: > "$GH27/calls"; printf '8\n8\n0\n' > "$GH27/codes"
CC_ORCH_CHECKS_POLL_SEC=0; CC_ORCH_CHECKS_WAIT_SEC=5
export CC_ORCH_CHECKS_POLL_SEC CC_ORCH_CHECKS_WAIT_SEC
check "진행 중이면 정착할 때까지 다시 묻는다" "$(pr_checks_settle o/r 1 0)" "0"
check "그 대기가 실제로 세 번 물었다"        "$(grep -c . "$GH27/calls" || printf 0)" "3"

: > "$GH27/calls"; printf '8\n' > "$GH27/codes"
CC_ORCH_CHECKS_WAIT_SEC=0; export CC_ORCH_CHECKS_WAIT_SEC
check "예산이 없으면 진행 중을 그대로 돌려준다" "$(pr_checks_settle o/r 1 0)" "8"
check "예산이 없으면 재조회하지 않는다"         "$(grep -c . "$GH27/calls" || printf 0)" "1"

: > "$GH27/calls"; printf '1\n' > "$GH27/codes"
CC_ORCH_CHECKS_WAIT_SEC=5; export CC_ORCH_CHECKS_WAIT_SEC
check "실패는 기다리지 않는다"       "$(pr_checks_settle o/r 1 0)" "1"
check "실패에는 재조회가 없다"       "$(grep -c . "$GH27/calls" || printf 0)" "1"

# 벽시계 마감은 이 예산보다 위다. 마감 뒤의 머지는 그 시각에 아무도 인가하지
# 않은 말단 행위이므로, 마감을 넘겨 기다리는 것은 그것을 만드는 일밖에 못 한다.
: > "$GH27/calls"; printf '8\n' > "$GH27/codes"
CC_ORCH_CHECKS_WAIT_SEC=5; export CC_ORCH_CHECKS_WAIT_SEC
PD27_SAVE=$(declare -f past_deadline)
past_deadline() { return 0; }
check "마감이 지났으면 예산이 남아도 기다리지 않는다" "$(pr_checks_settle o/r 1 0)" "8"
check "마감이 지났으면 재조회가 없다" "$(grep -c . "$GH27/calls" || printf 0)" "1"
eval "$PD27_SAVE"

# 그리고 머지 게이트가 그 값을 실제로 갈라 읽는가. 위 셋이 전부 초록인 채로
# 게이트가 여전히 참/거짓으로 읽으면 밤은 그대로 잃는다.
#
# 이 스텁 넷은 드라이버가 같은 이름으로 정의한 함수다. 파일 스코프에 두면 이 절
# 아래의 모든 절이 드라이버 대신 스텁을 받고, 걷어내려고 `unset -f` 를 쓰면
# 스텁이 아니라 드라이버의 정의가 지워져 뒤쪽 절은 그 함수 없이 돈다 — 어느
# 쪽이든 조용히 무력화되며 통과 개수에는 드러나지 않는다. 그래서 스텁은 서브셸
# 안에서만 살리고, 관측은 파일로 꺼낸다. 서브셸이라 변수로는 나오지 못한다.
PARK27_FILE="$WORK/park27"; : > "$PARK27_FILE"
CC_ORCH_CHECKS_WAIT_SEC=0; export CC_ORCH_CHECKS_WAIT_SEC
(
  park() { printf '%s | %s\n' "$4" "$5" > "$PARK27_FILE"; }
  seg_alias()  { printf 'home'; }
  alias_slug() { printf 'o/r'; }
  authorized() { return 0; }
  gh() {
    case "$*" in
      *"pr list"*)   printf '77\n'; return 0 ;;
      *"pr checks"*) return 8 ;;
    esac
    return 1
  }
  merge_gate seg27 br27 >/dev/null 2>&1
)
RC27=$?
PARK27=$(cat "$PARK27_FILE")
check "진행 중인 체크에서 머지 게이트는 2로 park 한다" "$RC27" "2"
case "$PARK27" in
  *"체크가 아직 진행 중"*) ok "park 사유가 진행 중이라고 적는다" ;;
  *) bad "머지 게이트" "park 사유가 진행 중을 말하지 않는다: $PARK27" ;;
esac
# 실패 쪽 문면은 「… 체크 실패」와 「… 체크가 실패」 두 철자로 갈리므로 둘 다
# 건다. 좁게 걸었더니 변이가 고른 쪽이 빠져나가 이 부정 펜스만 초록이었다 —
# 위 긍정 단언이 잡아 준 것이지 이 줄이 잡은 것이 아니었다.
case "$PARK27" in
  *"체크 실패"*|*"체크가 실패"*) bad "머지 게이트" "진행 중인 체크를 실패로 적었다: $PARK27" ;;
  *) ok "진행 중인 체크를 실패로 적지 않는다" ;;
esac
# 그리고 `--required` 를 쓸지 말지를 고르는 선택자가 실제로 갈리는가. 위 스텁은
# `*"pr checks"*` 한 팔로 두 철자를 모두 받으므로 이 배선에 커버리지가 0 이었고,
# 그 사이 `required_rows` 는 어떤 입력으로도 "0" 이 되지 않아 선택자가 1 에
# 고정돼 있었다 — 정착 대기가 언제나 `--required` 만 폴링하고, 그 호출은 살아 있는
# PR 에서 0행 + rc=1 을 돌려주므로 한 번도 기다리지 않고 「필수 체크 실패」로
# park 했다. 아래는 네 조합을 각각 태워 폴링된 철자와 park 문면을 관측한다.
REQ27="$WORK/req27"; mkdir -p "$REQ27"
CC_ORCH_CHECKS_POLL_SEC=0; CC_ORCH_CHECKS_WAIT_SEC=0
export CC_ORCH_CHECKS_POLL_SEC CC_ORCH_CHECKS_WAIT_SEC

req27_run() {
  # req27_run <필수 행 수> <필수 rc> <무지정 rc> — merge_gate 를 한 번 태우고
  # 폴링된 철자와 park 문면을 파일로 꺼낸다. 스텁은 27절의 규율대로 서브셸
  # 안에서만 살리고, 서브셸이라 변수로는 나오지 못한다.
  : > "$REQ27/park"; : > "$REQ27/calls"
  (
    REQ27_ROWS="$1"; REQ27_RRC="$2"; REQ27_PRC="$3"
    park() { printf '%s | %s\n' "$4" "$5" > "$REQ27/park"; }
    seg_alias()  { printf 'home'; }
    alias_slug() { printf 'o/r'; }
    authorized() { return 0; }
    gh() {
      local i=0
      case "$*" in
        *"pr list"*) printf '77\n'; return 0 ;;
        *"pr checks"*)
          case "$*" in
            *--required*)
              printf 'required\n' >> "$REQ27/calls"
              while [ "$i" -lt "$REQ27_ROWS" ]; do
                printf 'c%s\tpass\n' "$i"; i=$((i + 1))
              done
              return "$REQ27_RRC" ;;
            *)
              printf 'all\n' >> "$REQ27/calls"
              return "$REQ27_PRC" ;;
          esac ;;
      esac
      return 1
    }
    merge_gate seg27 br27 >/dev/null 2>&1
  )
}
# 첫 줄은 개수를 세는 프로브 자신이라 언제나 `required` 다. 선택자가 무엇을 골랐는지
# 말하는 것은 그 다음 줄 — 정착 대기가 실제로 부른 철자다.
req27_polled() { tail -n +2 "$REQ27/calls" | sort -u | tr '\n' ' '; }

# 조합 1 — 실측된 형상: `--required` 가 0행 + rc=1. 필수 지정이 없다는 뜻이므로
# 무지정으로 폴링해야 하고, 진행 중(8)이면 실패가 아니라 진행 중으로 park 해야
# 한다. 고치기 전에는 여기서 「필수 체크 실패」가 나왔다.
req27_run 0 1 8
check "필수 0행이면 무지정으로 폴링한다 (rc=1)" "$(req27_polled)" "all "
case "$(cat "$REQ27/park")" in
  *"체크가 아직 진행 중"*) ok "필수 지정이 없는 PR 을 실패로 적지 않는다" ;;
  *) bad "머지 게이트" "필수 0행에서 park 문면이 진행 중을 말하지 않는다: $(cat "$REQ27/park")" ;;
esac

# 조합 2 — 0행인데 종료 코드는 0. 개수가 같으므로 처분도 같아야 한다.
req27_run 0 0 8
check "필수 0행이면 무지정으로 폴링한다 (rc=0)" "$(req27_polled)" "all "

# 조합 3 — 행이 있고 종료 코드가 비영(8). `pipefail` 때문에 값이 오염되던 자리다.
# 행이 있으므로 선택자는 1 이어야 하고 `--required` 를 폴링해야 한다.
req27_run 2 8 0
check "필수 행이 있으면 --required 로 폴링한다 (rc=8)" "$(req27_polled)" "required "

# 조합 4 — 행이 있고 종료 코드가 0. 선택자가 반대 방향으로 고정되지 않았는지 잰다.
req27_run 2 0 0
check "필수 행이 있으면 --required 로 폴링한다 (rc=0)" "$(req27_polled)" "required "

# 그리고 죽어 있던 팔이 실제로 살아났는가. 필수 지정이 없고 비필수 체크가 실패한
# 형상은 선택자가 1 에 고정돼 있는 동안 도달 불가였다.
req27_run 0 1 1
case "$(cat "$REQ27/park")" in
  *"필수 지정이 없고 비필수 체크가 실패"*) ok "필수 지정 없는 레포의 실패 팔에 실제로 도달한다" ;;
  *) bad "머지 게이트" "비필수 실패 팔에 도달하지 못했다: $(cat "$REQ27/park")" ;;
esac
unset -f req27_run req27_polled
unset CC_ORCH_CHECKS_POLL_SEC CC_ORCH_CHECKS_WAIT_SEC

# `gh` 만 걷는다 — 이것은 드라이버의 함수가 아니라 PATH 의 실물이라 지워야 뒤쪽
# 절이 실물을 본다. 나머지 넷은 서브셸과 함께 이미 사라졌고, 여기서 이름을 부르면
# 스텁이 아니라 드라이버의 정의를 지우게 된다.
unset -f gh
unset CC_ORCH_CHECKS_POLL_SEC CC_ORCH_CHECKS_WAIT_SEC
MANIFEST="$MANIFEST_SAVE27"

# ---------------------------------------------------------------------------
# 28. 킥오프가 쓰는 「선행」도 두 바닥을 지난다
#
# 게이트는 `act --kind segment` 에서 미지 토큰과 단조성을 막지만, 원뿔이 읽는
# `선행` 값의 최초 판본은 전부 킥오프가 쓴다 — 게이트가 그 세그먼트를 보기
# 전이다. 두 바닥이 쓰기 시점일 수밖에 없는 이유는 되돌릴 수 없어서다.
# ---------------------------------------------------------------------------
RUN_DIR_SAVE28="$RUN_DIR"; LEDGER_SAVE28="$LEDGER"; RUN_ID_SAVE28="$RUN_ID"
RUN_DIR="$WORK/dep28"; mkdir -p "$RUN_DIR"
LEDGER="$WORK/dep28-ledger.md"; RUN_ID="R28"
printf '# 원장\n\n## 실행 R28\n' > "$LEDGER"

printf 'A\t-\t-\t없음\nB\t-\t-\t슬라이스 A\n' > "$RUN_DIR/plan.tsv"
check "성립하는 계획은 아무 거절도 내지 않는다" \
  "$(plan_dep_floor | grep -c . || true)" "0"

printf 'A\t-\t-\t없음\nB\t-\t-\tZZ\n' > "$RUN_DIR/plan.tsv"
DEP28=$(plan_dep_floor)
check "계획에 없는 선행 토큰이 한 건 잡힌다" \
  "$(printf '%s\n' "$DEP28" | grep -c . || true)" "1"
case "$DEP28" in
  *"이 계획에 없습니다: ZZ"*) ok "거절이 미지 토큰을 이름으로 지목한다" ;;
  *) bad "선행 바닥" "미지 토큰 거절 문면이 토큰을 지목하지 않는다: $DEP28" ;;
esac

# 단조성 — 앞선 행이 A 를 들고 있는데 이번 계획이 그것을 뺐다.
printf -- '- `segment` | id=B | 상태=계획됨 | 선행=A | 워크트리=/w/B\n' >> "$LEDGER"
printf 'A\t-\t-\t없음\nB\t-\t-\t없음\n' > "$RUN_DIR/plan.tsv"
DEP28M=$(plan_dep_floor)
check "앞선 행의 선행을 빼면 한 건 잡힌다" \
  "$(printf '%s\n' "$DEP28M" | grep -c . || true)" "1"
case "$DEP28M" in
  *단조*) ok "거절이 단조성 위반이라고 적는다" ;;
  *) bad "선행 바닥" "단조성 거절 문면이 아니다: $DEP28M" ;;
esac

# 반대 방향 — 더하는 것은 막지 않는다. 이것이 없으면 위 단언은 「무엇이든
# 거절한다」로도 통과한다.
printf 'A\t-\t-\t없음\nB\t-\t-\tA, C\nC\t-\t-\t없음\n' > "$RUN_DIR/plan.tsv"
check "선행을 더하는 것은 막지 않는다" \
  "$(plan_dep_floor | grep -c . || true)" "0"

# 바닥이 첫 `segment` 행보다 **먼저** 서는가. 뒤에 서면 되돌릴 수 없는 행이 이미
# 원장에 있고, 그것이 이 바닥이 막으려는 바로 그 상태다.
for fn28 in plan_from_declaration plan_via_planner; do
  FIRST28=$(sed -n "/^$fn28()/,/^}/p" "$DRIVER" \
    | grep -oE "plan_dep_floor_or_park|ledger_row 'segment'" | awk 'NR==1')
  if [ "$FIRST28" = "plan_dep_floor_or_park" ]; then
    ok "$fn28: 「선행」 바닥이 첫 segment 행보다 먼저 선다"
  else
    bad "선행 바닥" "$fn28 에서 먼저 오는 것은 '${FIRST28:-없음}' 이다"
  fi
done
RUN_DIR="$RUN_DIR_SAVE28"; LEDGER="$LEDGER_SAVE28"; RUN_ID="$RUN_ID_SAVE28"

# ---------------------------------------------------------------------------
# The detach path is gone, and its absence is asserted rather than assumed.
# 26. The detach flag stays absent — in the driver AND in the gate.
#
# THE SUCCESS LINE NAMES THE FILE IT ACTUALLY SCANNED. It used to read "the
# router is this session, so there is nothing to detach", which stated a premise
# rather than a finding — and under the headless-shift shape that premise
# evaporated while this check went on printing green. A false sentence in a CI
# log is worse than a wrong comment: nobody re-reads a comment, and everybody
# trusts a green line.
#
# AND THE SCOPE IS BOTH FILES. The shift launcher lives in `gate.sh`, not in the
# driver, so a driver-only scan can only ever say something about a file the
# change does not touch. The range is not the launcher alone either — it is
# every enforcement device that goes into the gate.
# ---------------------------------------------------------------------------
for detach_f in "$DRIVER" "$GATE_SH"; do
  if grep -qE '(^[^#]*--detach\)|DETACH=)' "$detach_f"; then
    bad "detach 제거" "$(basename "$detach_f") 에 --detach 가 다시 들어왔다 — 판단하는 턴이 보이지 않는 곳으로 간다"
  else
    ok "$(basename "$detach_f") 에 detach 경로가 없다"
  fi
done

# ---------------------------------------------------------------------------
# 27. The three shift-safety properties, asserted rather than assumed.
#
# Each of these is a property the shift shape rests on and that nothing else in
# this suite would notice breaking. They replace what the detach assertion used
# to be standing in for.
# ---------------------------------------------------------------------------

# (a) THE SNAPSHOT DIGEST DOES NOT MOVE WITH THE SESSION ID. This is what makes
# a successor shift able to act at all: it reads the snapshot and carries `H`
# into its first gate call, and if the session id were an input the digest would
# differ by construction and every shift would be refused with exit 4. The
# fixture is a ledger and a manifest, so the ONLY thing differing between the
# two runs below is the session id.
SNAPFIX="$WORK/snapdig"; mkdir -p "$SNAPFIX"
cat > "$SNAPFIX/manifest.md" <<'SNAPMF'
# 파이프라인 매니페스트 — fixture

## 인가 fixrun
- 종료 지점: 픽스처 종료 지점
SNAPMF
cat > "$SNAPFIX/ledger.md" <<'SNAPLG'
# 파이프라인 런 원장 — fixture

## 실행 fixrun
- `run` | 교대=0 | run-id=fixrun | prev=aaaa
- `segment` | 교대=0 | id=SA | 상태=계획됨 | 워크트리=/tmp/x | 선행=없음 | prev=bbbb
SNAPLG
# ONLY the gate is sourced. It sources the driver itself, and the driver
# declares `readonly` names — so sourcing both makes the second one die on a
# readonly reassignment, and the digest comes back empty. That failure looks
# exactly like "the digest does not depend on the session id", which is why the
# emptiness check below is a `bad` rather than a skip.
#
# `set --` clears the positional parameters before either file is read: `.`
# leaves the caller's arguments in place, and a sourced driver that sees a stray
# argument parses it.
snapdig_of() {
  MANIFEST="$SNAPFIX/manifest.md" LEDGER="$SNAPFIX/ledger.md" \
  RUN_DIR="$SNAPFIX" CLAUDE_CODE_SESSION_ID="$1" \
  CC_ORCH_SOURCE_ONLY=1 CC_GATE_SOURCE_ONLY=1 \
  bash -c 'g="$1"; set --; . "$g" >/dev/null 2>&1; gate_snapshot_digest' \
    _ "$GATE_SH" 2>/dev/null
}
snapdig_a=$(snapdig_of 11111111-1111-1111-1111-111111111111)
snapdig_b=$(snapdig_of 22222222-2222-2222-2222-222222222222)
if [ -z "$snapdig_a" ]; then
  bad "스냅숏 다이제스트" "픽스처에서 다이제스트가 나오지 않았다 — 이 단언은 공허하게 통과할 뻔했다"
elif [ "$snapdig_a" = "$snapdig_b" ]; then
  ok "세션 id 가 달라도 스냅숏 다이제스트가 같다 (교대가 exit 4 를 내지 않는다)"
else
  bad "스냅숏 다이제스트" "세션 id 로 값이 갈렸다 — 후임 샤드의 모든 행위가 exit 4 로 거절된다"
fi

# (b) THE SHIFT MARKER KEEPS THE SHIFT OUT OF `session-lineage`. Lineage is what
# the approval reader searches, so every id in it is an id allowed to ANSWER. A
# shift is a router by every other measure and walks straight through a guard
# that tests only for the stage marker — and once enrolled, its own transcript
# is read as a person's reply. That is the self-approval path the whole
# separation exists to keep shut.
# The needle is the RECORDING call, which is a different function from the
# reader: enrolment is a side effect no read path may have, so the writer has
# its own name and this is the one call site of it. Located with `awk` rather
# than `grep -n | head -1` — an early-terminating reader on the right of a pipe
# fails the pipeline under `pipefail` for the case where it found something.
lineage_ln=$(awk 'index($0, "|| gate_session_lineage_record") { print NR; exit }' "$GATE_SH")
if [ -n "$lineage_ln" ]; then
  lineage_txt=$(sed -n "$((lineage_ln - 1)),$((lineage_ln))p" "$GATE_SH")
  if printf '%s' "$lineage_txt" | grep_all_q -F 'CC_PIPELINE_STAGE_ID' \
     && printf '%s' "$lineage_txt" | grep_all_q -F 'CC_PIPELINE_SHIFT_ID'; then
    ok "lineage 등재 관문이 스테이지와 샤드를 둘 다 배제한다"
  else
    bad "샤드 lineage" "관문이 두 마커를 함께 보지 않는다: $lineage_txt"
  fi
else
  bad "샤드 lineage" "lineage 등재 지점을 찾지 못했다"
fi
if sed -n '/^gate_launch_shift()/,/^}/p' "$GATE_SH" | grep_all_q -F 'CC_PIPELINE_SHIFT_ID='; then
  ok "교대 런처가 샤드 마커를 실제로 내보낸다 (관문이 볼 값이 존재한다)"
else
  bad "샤드 마커" "런처가 마커를 내보내지 않으면 위 관문은 아무것도 배제하지 않는다"
fi

# (c) `shift.in-progress` SUPPRESSES THE AFTER-STAGE ARM, AND IT EXPIRES. The
# arm's condition is "a stage's terminal row is the last row, nothing is alive,
# and the router has not acted" — which is a shift changeover exactly. But
# `RUN_DIR` is never pruned, so a marker tested with `[ -f ]` alone survives a
# shift that died right after its handoff and disarms the arm for the rest of
# the night. The three cases below are the whole of that distinction.
WATCH_SH="$(dirname "$DRIVER")/watch.sh"
if sed -n '/watch.announced-after-stage/,/^  fi$/p' "$WATCH_SH" | grep_all_q -F 'shift_active' \
   || sed -n '/^  if \[ "\$live\(_w\)\{0,1\}" = "0" \] \&\& \[ "\$pend" = "0" \] \&\& \[ "\$age" -ge "\$AFTER_STAGE" \]/,/^  fi$/p' "$WATCH_SH" | grep_all_q -F 'shift_active'; then
  ok "after-stage 아암이 교대 가드를 거친다"
else
  bad "교대 가드" "after-stage 아암이 shift_active 를 보지 않는다 — 교대가 라우터 무응답으로 기록된다"
fi
SHIFT_SAVE="${RUN_DIR:-}"
RUN_DIR="$WORK/shift-run"; mkdir -p "$RUN_DIR"
eval "$(sed -n '/^now_epoch()/,/^}/p' "$WATCH_SH")"
eval "$(sed -n '/^shift_active()/,/^}/p' "$WATCH_SH")"
if shift_active; then
  bad "교대 가드" "마커가 없는데 교대 중이라고 답했다"
else
  ok "마커가 없으면 교대 중이 아니다"
fi
printf '%s\n' "$(( $(date +%s) + 300 ))" > "$RUN_DIR/shift.in-progress"
if shift_active; then
  ok "만료 전 마커는 교대 중으로 읽힌다"
else
  bad "교대 가드" "살아 있는 마커를 못 읽었다 — 가드가 아무것도 막지 못한다"
fi
printf '%s\n' "$(( $(date +%s) - 10 ))" > "$RUN_DIR/shift.in-progress"
if shift_active; then
  bad "교대 가드" "만료된 마커가 아직 교대 중으로 읽힌다 — RUN_DIR 은 prune 되지 않으므로 아암이 밤 내내 죽는다"
else
  ok "만료된 마커는 스스로 풀린다 (죽은 샤드가 아암을 영구 무력화하지 않는다)"
fi
RUN_DIR="$SHIFT_SAVE"

# ---------------------------------------------------------------------------
# 28. The detached run-scope processes the sections below drive.
# ---------------------------------------------------------------------------
FEED_SH="$(dirname "$DRIVER")/feed.sh"
CHECKS_SH="$(dirname "$DRIVER")/checks.sh"

# ---------------------------------------------------------------------------
# 28c. The poller's pid record is not an orphan.
#
# `cc_orphan_stages` asks only "is the process this record names still here", so
# nothing about `checks.pid` exempts it structurally the way the live census's
# sibling requirement does. Left unnamed there, every normal exit of the poller
# raises a false orphan alarm — once per run, every run.
# ---------------------------------------------------------------------------
# `cc_orphan_stages` lives in `liveness.sh`. Sourced here rather than relied on
# from the driver's own sourcing, so this section stands when it is run alone.
# shellcheck source=/dev/null
. "$(dirname "$DRIVER")/liveness.sh"
ORPH_RD=$(mktemp -d "${TMPDIR:-/tmp}/cc-orphan-checks.XXXXXX")
orph_dead=99999
while kill -0 "$orph_dead" 2>/dev/null; do orph_dead=$((orph_dead - 1)); done
printf '%s' "$orph_dead" > "$ORPH_RD/checks.pid"
orph_out=$(cc_orphan_stages "$ORPH_RD")
# COUNTED, NOT `grep -q` ON THE RIGHT OF A PIPE. An early-exiting reader kills the
# writer with SIGPIPE and `pipefail` then reports the whole pipeline as failed —
# the same trap the suite's own static check refuses everywhere else in this tree.
orph_hit=$( { printf '%s\n' "$orph_out" | grep -cx 'checks' || true; } | tr -d ' ')
if [ "$orph_hit" != "0" ]; then
  bad "고아 탐지" "죽은 checks.pid 가 고아로 보고된다 — 폴러가 정상 종료할 때마다 매 런 거짓 경보가 난다"
else
  ok "죽은 checks.pid 는 고아로 보고되지 않는다 (이름 면제)"
fi
# THE POSITIVE CONTROL, so the exemption is not read as the detector being
# broken: a record of the same shape under a stage-like name IS reported.
printf '%s' "$orph_dead" > "$ORPH_RD/S1.pid"
orph_out2=$(cc_orphan_stages "$ORPH_RD")
orph_hit2=$( { printf '%s\n' "$orph_out2" | grep -cx 'S1' || true; } | tr -d ' ')
if [ "$orph_hit2" != "0" ]; then
  ok "같은 모양의 스테이지 이름은 그대로 고아로 보고된다 (양성 대조)"
else
  bad "고아 탐지" "죽은 S1.pid 가 고아로 보고되지 않는다 — 면제가 이름을 넘어 번졌다"
fi
# WHILE THE RESIDENT OBSERVER HOLDS THE JOB, `checks.pid` NAMES THE OBSERVER — a
# live pid that does not run `checks.sh`. The relay's poller-liveness test asks
# only whether the pid exists, so it must keep reading "a poller is alive", and
# the orphan census must keep the record exempt by name. A live process that is
# not the poller stands in for the observer.
rm -f "$ORPH_RD/S1.pid"
wait_holder & orph_obs=$!
printf '%s' "$orph_obs" > "$ORPH_RD/checks.pid"
orph_live=$(
  RUN_DIR=$ORPH_RD
  eval "$(sed -n '/^gate_relay_poller_live()/,/^}/p' "$(dirname "$DRIVER")/gate.sh")"
  if gate_relay_poller_live; then printf 'live'; else printf 'dead'; fi
)
check "관측기 pid 를 담은 checks.pid 를 교대 대기가 산 폴러로 읽는다" "$orph_live" "live"
orph_out3=$(cc_orphan_stages "$ORPH_RD")
orph_hit3=$( { printf '%s\n' "$orph_out3" | grep -cx 'checks' || true; } | tr -d ' ')
check "관측기 pid 를 담은 checks.pid 는 고아로 보고되지 않는다" "$orph_hit3" "0"
kill "$orph_obs" 2>/dev/null; wait "$orph_obs" 2>/dev/null
rm -rf "$ORPH_RD"

# ---------------------------------------------------------------------------
# 28d. The poller, driven for real against a `gh` stub.
#
# `--once` runs exactly one pass, so the loop's own exits are not exercised here
# — what is exercised is every judgment inside a pass: deriving the branch from
# the worktree, skipping a detached HEAD, writing nothing when there is no PR,
# writing only on a transition, surviving a restart without duplicating,
# keeping a broken call out of `미등록`, and holding back a `실패` until its
# `필수 집합` question settles.
# ---------------------------------------------------------------------------
if [ -f "$CHECKS_SH" ] && command -v git >/dev/null 2>&1; then
  CK_RD=$(mktemp -d "${TMPDIR:-/tmp}/cc-checks-run.XXXXXX")
  CK_BIN="$CK_RD/bin"; mkdir -p "$CK_BIN"
  CK_WT="$CK_RD/wt"; mkdir -p "$CK_WT"
  CK_LG="$CK_RD/ledger.md"
  CK_MF="$CK_RD/manifest.md"
  CK_OB="$CK_RD/checks.observed"
  CK_LONG=$(LC_ALL=C awk 'BEGIN { s = ""; for (i = 0; i < 400; i++) s = s "x"; print s }')

  cat > "$CK_BIN/gh" <<'GHSTUB'
#!/bin/sh
# A stand-in for `gh`, driven by the `mode` file the section writes. It accepts
# only the one call shape the poller is allowed to make.
mode=$(cat "$GH_STUB_DIR/mode" 2>/dev/null || printf 'empty')
[ "$1" = "-R" ] || exit 2
shift 2
[ "$1" = "pr" ] || exit 2
verb="$2"; shift 2
case "$verb" in
  list)
    [ "$mode" = "empty" ] && { printf '[]\n'; exit 0; }
    printf '[{"number":7,"headRefOid":"0123456789abcdef0123456789abcdef01234567"}]\n'
    exit 0 ;;
  checks)
    req=0
    for a in "$@"; do [ "$a" = "--required" ] && req=1; done
    if [ "$mode" = "broken" ]; then
      printf 'HTTP 502\n' >&2; exit 4
    fi
    # Only the SECOND question breaks: the status call answers `실패`.
    if [ "$mode" = "reqbroken" ]; then
      [ "$req" = "1" ] && { printf 'HTTP 502\n' >&2; exit 4; }
      printf 'lint\tfail\t1s\thttp://x\n'; exit 1
    fi
    if [ "$req" = "1" ]; then
      printf 'no required checks reported on the branch\n' >&2; exit 1
    fi
    case "$mode" in
      pending) exit 8 ;;
      pass)    printf 'lint\tpass\t1s\thttp://x\n'; exit 0 ;;
      fail)    printf 'lint\tfail\t1s\thttp://x\n'; exit 1 ;;
      faillong) printf '%s\tfail\t1s\thttp://x\n' "$GH_STUB_LONG"; exit 1 ;;
    esac
    exit 1 ;;
esac
exit 2
GHSTUB
  chmod +x "$CK_BIN/gh"

  ( cd "$CK_WT" \
    && git init -q . >/dev/null 2>&1 \
    && git config user.email 't@example.invalid' \
    && git config user.name 'checks test' \
    && git config remote.origin.url 'https://github.com/Nharu/cc-cmds.git' \
    && git commit -q --allow-empty -m 'x' \
    && git checkout -q -b 'seg/ck' ) >/dev/null 2>&1

  printf -- '- `run` | 교대=0 | run-id=ck | prev=aaaa\n' > "$CK_LG"
  printf -- '- `segment` | 교대=0 | id=S1 | 상태=실행중 | 워크트리=%s | prev=bbbb\n' "$CK_WT" >> "$CK_LG"
  printf -- '- `target` | 별칭=home | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 베이스 브랜치=master\n' > "$CK_MF"

  ck_run() {
    printf '%s' "$1" > "$CK_RD/mode"
    GH_STUB_DIR="$CK_RD" GH_STUB_LONG="$CK_LONG" PATH="$CK_BIN:$PATH" \
      bash "$CHECKS_SH" --run-dir "$CK_RD" --ledger "$CK_LG" --manifest "$CK_MF" --once \
      > "$CK_RD/out" 2> "$CK_RD/err"
  }
  # THE ABSENT FILE IS A REAL ANSWER HERE — the first pass has no PR and writes
  # nothing, so the file does not exist yet. `2>/dev/null` on the reader does not
  # cover that: the redirection is the SHELL's, and its "No such file or
  # directory" goes to the section's own stderr, printing a spurious error line
  # in the middle of a passing run.
  ck_lines() {
    if [ -f "$CK_OB" ]; then { grep -c '' < "$CK_OB" || true; } | tr -d ' '; else printf '0'; fi
  }

  ck_run empty
  if [ "$(ck_lines)" = "0" ] || [ ! -f "$CK_OB" ]; then
    ok "PR 이 없으면 폴러가 한 줄도 쓰지 않는다 (기동 직후의 정상 상태)"
  else
    bad "폴러 패스" "PR 이 없는데 줄이 생겼다: $(cat "$CK_OB")"
  fi

  ck_run pending
  if [ "$(ck_lines)" = "1" ] && { grep -q "$(printf '\t대기\t')" "$CK_OB"; }; then
    ok "첫 관측이 전이로 기록된다 (상태=대기, 한 줄)"
  else
    bad "폴러 패스" "첫 대기 전이가 한 줄로 기록되지 않았다: $(cat "$CK_OB" 2>/dev/null)"
  fi
  # The branch came from the worktree, not from a row — the segment row above
  # carries no `브랜치` field at all, which is the router path.
  if grep -q 'Nharu/cc-cmds#7' "$CK_OB"; then
    ok "브랜치와 슬러그가 워크트리에서 유도된다 (행에 브랜치 필드가 없는 라우터 경로)"
  else
    bad "폴러 패스" "워크트리 유도가 PR 신원을 만들지 못했다"
  fi

  ck_run pending
  if [ "$(ck_lines)" = "1" ]; then
    ok "같은 상태의 두 번째 패스는 줄을 늘리지 않는다 (전이에서만 쓴다)"
  else
    bad "폴러 패스" "같은 상태가 두 줄이 됐다 — 40분 대기가 40행을 남긴다: $(cat "$CK_OB")"
  fi

  ck_run faillong
  if [ "$(ck_lines)" = "2" ]; then
    ok "상태 전이가 새 줄을 만든다 (대기 → 실패)"
  else
    bad "폴러 패스" "전이가 새 줄을 만들지 않았다: $(cat "$CK_OB")"
  fi
  ck_cols=$(LC_ALL=C awk -F'\t' '{ if (NF != 9) c++ } END { print c + 0 }' "$CK_OB")
  if [ "$ck_cols" = "0" ]; then
    ok "관측 파일의 모든 줄이 정확히 아홉 열이다 (탭이 열을 밀지 않는다)"
  else
    bad "폴러 패스" "열 수가 아홉이 아닌 줄이 ${ck_cols}개다 — 원장 행의 상태 자리에 엉뚱한 값이 앉는다"
  fi
  ck_fail_bytes=$(LC_ALL=C awk -F'\t' 'END { print length($9) }' "$CK_OB")
  if [ "${ck_fail_bytes:-0}" -le 300 ]; then
    ok "실패 체크 필드가 300 바이트 이하로 클립된다 (${ck_fail_bytes} 바이트)"
  else
    bad "폴러 패스" "실패 체크 필드가 ${ck_fail_bytes} 바이트다 — 행 예산을 넘긴다"
  fi

  # THE RESTART. The observations are transcribed into the ledger and the file is
  # emptied, exactly as a drain leaves things; a poller that did not seed from the
  # ledger would re-emit the current state as if it were a transition.
  printf -- '- `checks` | 교대=0 | PR=Nharu/cc-cmds#7 | head sha=0123456789abcdef0123456789abcdef01234567 | 상태=실패 | 필수 집합=없음 | 실패 체크=lint | 관측=t | 세그먼트=S1 | prev=cccc\n' >> "$CK_LG"
  : > "$CK_OB"
  ck_run fail
  if [ "$(ck_lines)" = "0" ]; then
    ok "재시작 시 원장 시드가 중복을 막는다 (드레인된 상태가 다시 전이로 읽히지 않는다)"
  else
    bad "폴러 패스" "재시작이 이미 드레인된 상태를 다시 썼다: $(cat "$CK_OB")"
  fi

  : > "$CK_OB"
  ck_run broken
  if grep -q "$(printf '\t판정 불가\t')" "$CK_OB" 2>/dev/null; then
    ok "깨진 호출이 미등록이 아니라 판정 불가로 떨어진다"
  else
    bad "폴러 패스" "깨진 호출의 상태가 판정 불가가 아니다: $(cat "$CK_OB" 2>/dev/null)"
  fi

  # A `실패` WHOSE `필수 집합` QUESTION BROKE IS NOT COMMITTED. Written, it read
  # as `실패 | 필수 집합=판정 불가`, the gate did not refuse on it, and the
  # transition key — `상태` alone — skipped every later pass, so the correcting
  # row never came. The pass after the question settles has to be the one that
  # writes, and it has to write the settled value.
  ck_before=$(ck_lines)
  ck_run reqbroken
  if [ "$(ck_lines)" = "$ck_before" ]; then
    ok "필수 집합 조회만 깨진 실패는 기록하지 않고 다음 패스로 미룬다"
  else
    bad "폴러 패스" "필수 집합이 판정 불가인 실패가 그대로 기록됐다 — 그 헤드의 머지 거절이 영구히 꺼진다: $(cat "$CK_OB")"
  fi
  ck_run fail
  if [ "$(ck_lines)" = "$((ck_before + 1))" ] \
     && [ "$(tail -1 "$CK_OB" | LC_ALL=C awk -F'\t' '{ print $5 "|" $8 }')" = "실패|없음" ]; then
    ok "필수 집합이 정착한 다음 패스가 실패를 정착된 값으로 기록한다"
  else
    bad "폴러 패스" "미뤄진 실패가 정착된 쌍으로 기록되지 않았다: $(cat "$CK_OB" 2>/dev/null)"
  fi

  # DETACHED HEAD. `git rev-parse --abbrev-ref HEAD` prints `HEAD` and exits 0,
  # so a `|| fallback` never fires and the segment would be polled for a branch
  # named `HEAD`.
  ( cd "$CK_WT" && git checkout -q --detach HEAD ) >/dev/null 2>&1
  : > "$CK_OB"
  ck_run pending
  if [ "$(ck_lines)" = "0" ]; then
    ok "detached HEAD 워크트리는 핸들 없음으로 건너뛴다"
  else
    bad "폴러 패스" "detached HEAD 에서도 폴링했다: $(cat "$CK_OB")"
  fi

  # A SEGMENT WITH NO `origin` IS NEVER ASKED ABOUT. Its manifest slug is a local
  # identifier (`local/<이름>`) that names nothing on GitHub, and the poller used
  # to borrow it for a worktree with no remote and for a segment with no worktree
  # yet. The stub above is wrapped by one that logs every call, so "asked
  # nothing" is measured as an empty log rather than read off a quiet output.
  CKL_RD="$CK_RD/local"; mkdir -p "$CKL_RD"
  CKL_BIN="$CKL_RD/bin"; mkdir -p "$CKL_BIN"
  CKL_CALLS="$CKL_RD/gh.calls"
  CKL_OB="$CKL_RD/checks.observed"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$CKL_CALLS" "$CK_BIN/gh" > "$CKL_BIN/gh"
  chmod +x "$CKL_BIN/gh"
  CKL_WT="$CKL_RD/wt"; CKL_MAIN="$CKL_RD/main"
  for ckl_d in "$CKL_WT" "$CKL_MAIN"; do
    mkdir -p "$ckl_d"
    ( cd "$ckl_d" \
      && git init -q . >/dev/null 2>&1 \
      && git config user.email 't@example.invalid' \
      && git config user.name 'checks test' \
      && git commit -q --allow-empty -m 'x' \
      && git checkout -q -b 'seg/ckl' ) >/dev/null 2>&1
  done
  check "원격 없는 폴러 픽스처 두 레포에 origin 이 없다" \
    "$( cd "$CKL_WT" && git remote get-url origin >/dev/null 2>&1 && printf 있음 || printf 없음 )/$( cd "$CKL_MAIN" && git remote get-url origin >/dev/null 2>&1 && printf 있음 || printf 없음 )" \
    "없음/없음"
  ckl_run() {   # ckl_run <ledger> <manifest> — one pass with a fresh call log and observation file
    rm -f "$CKL_CALLS" "$CKL_OB"
    printf 'pending' > "$CKL_RD/mode"
    GH_STUB_DIR="$CKL_RD" GH_STUB_LONG="$CK_LONG" PATH="$CKL_BIN:$PATH" \
      bash "$CHECKS_SH" --run-dir "$CKL_RD" --ledger "$1" --manifest "$2" --once \
      > "$CKL_RD/out" 2> "$CKL_RD/err"
  }
  ckl_calls() {
    if [ -f "$CKL_CALLS" ]; then { grep -c '' < "$CKL_CALLS" || true; } | tr -d ' '; else printf '0'; fi
  }
  ckl_obs() { if [ -e "$CKL_OB" ]; then printf 있음; else printf 없음; fi; }
  CKL_MF_LOCAL="$CKL_RD/manifest-local.md"
  printf -- '- `target` | 별칭=home | 메인 워크트리=%s | 홈=예 | 원격 슬러그=local/main | 베이스 브랜치=main\n' "$CKL_MAIN" > "$CKL_MF_LOCAL"
  CKL_MF_REMOTE="$CKL_RD/manifest-remote.md"
  printf -- '- `target` | 별칭=home | 메인 워크트리=%s | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 베이스 브랜치=master\n' "$CK_WT" > "$CKL_MF_REMOTE"

  # The segment's own worktree exists and has no remote.
  CKL_LG_WT="$CKL_RD/ledger-wt.md"
  printf -- '- `run` | 교대=0 | run-id=ckl | prev=aaaa\n' > "$CKL_LG_WT"
  printf -- '- `segment` | 교대=0 | id=L1 | 상태=실행중 | 워크트리=%s | prev=bbbb\n' "$CKL_WT" >> "$CKL_LG_WT"
  ckl_run "$CKL_LG_WT" "$CKL_MF_LOCAL"
  check "원격 없는 세그먼트 워크트리 — 폴러가 gh 를 한 번도 부르지 않고 관측 파일도 만들지 않는다" \
    "$(ckl_calls)/$(ckl_obs)" "0/없음"

  # No worktree yet: the home target's main worktree decides, and it has no remote.
  CKL_LG_NOWT="$CKL_RD/ledger-nowt.md"
  printf -- '- `run` | 교대=0 | run-id=ckl | prev=aaaa\n' > "$CKL_LG_NOWT"
  printf -- '- `segment` | 교대=0 | id=L2 | 상태=실행중 | 브랜치=seg/ckl | 워크트리=%s | prev=bbbb\n' "$CKL_RD/absent-wt" >> "$CKL_LG_NOWT"
  ckl_run "$CKL_LG_NOWT" "$CKL_MF_LOCAL"
  check "워크트리 없는 세그먼트, 홈 대상에 원격 없음 — 폴러가 gh 를 한 번도 부르지 않고 관측 파일도 만들지 않는다" \
    "$(ckl_calls)/$(ckl_obs)" "0/없음"

  # The controls: the same two shapes on a repository with `origin` still ask.
  ckl_run "$CKL_LG_NOWT" "$CKL_MF_REMOTE"
  if [ "$(ckl_calls)" -ge 1 ]; then
    ok "대조군 — 워크트리 없는 세그먼트의 홈 대상에 원격이 있으면 폴러가 gh 를 부른다"
  else
    bad "폴러 패스 (원격 없음)" "대조군이 gh 를 부르지 않았다 — 원격 없음 단언이 공허하다: $(cat "$CKL_RD/err" 2>/dev/null)"
  fi
  CKL_LG_RWT="$CKL_RD/ledger-rwt.md"
  printf -- '- `run` | 교대=0 | run-id=ckl | prev=aaaa\n' > "$CKL_LG_RWT"
  printf -- '- `segment` | 교대=0 | id=L3 | 상태=실행중 | 브랜치=seg/ck | 워크트리=%s | prev=bbbb\n' "$CK_WT" >> "$CKL_LG_RWT"
  ckl_run "$CKL_LG_RWT" "$CKL_MF_LOCAL"
  if [ "$(ckl_calls)" -ge 1 ]; then
    ok "대조군 — 원격 있는 세그먼트 워크트리는 홈 대상에 원격이 없어도 폴러가 gh 를 부른다"
  else
    bad "폴러 패스 (원격 없음)" "원격 있는 세그먼트 워크트리를 건너뛰었다: $(cat "$CKL_RD/err" 2>/dev/null)"
  fi

  rm -rf "$CK_RD"
fi

# ---------------------------------------------------------------------------
# 28e. The poller keys the rerun round, and the relay reads the current round.
#
# The table is seeded once a process and judged on `(PR, sha)` alone, so a
# `실패` after a rerun was the same state as the `실패` before it and was never
# written — the re-failure that sends a segment back to implementation stayed
# invisible. The round comes from the ledger's `CI 처분` rows through
# `cc_ci_round` and rises on `수락` only: a `요청` with no `수락` yet, and a round
# closed `실패`, keep the earlier key. Every `--once` pass below is its own
# process, so each one also seeds from the observation file the pass before it
# wrote — the seeding of the two new columns is exercised on every step.
# ---------------------------------------------------------------------------
if [ -f "$CHECKS_SH" ] && command -v git >/dev/null 2>&1; then
  CR_RD=$(mktemp -d "${TMPDIR:-/tmp}/cc-checks-round.XXXXXX")
  CR_BIN="$CR_RD/bin"; mkdir -p "$CR_BIN"
  CR_WT="$CR_RD/wt"; mkdir -p "$CR_WT"
  CR_LG="$CR_RD/ledger.md"
  CR_MF="$CR_RD/manifest.md"
  CR_OB="$CR_RD/checks.observed"
  CR_SHA=0123456789abcdef0123456789abcdef01234567

  cat > "$CR_BIN/gh" <<'GHSTUB'
#!/bin/sh
mode=$(cat "$GH_STUB_DIR/mode" 2>/dev/null || printf 'pending')
[ "$1" = "-R" ] || exit 2
shift 2
[ "$1" = "pr" ] || exit 2
verb="$2"; shift 2
case "$verb" in
  list)
    printf '[{"number":7,"headRefOid":"0123456789abcdef0123456789abcdef01234567"}]\n'
    exit 0 ;;
  checks)
    for a in "$@"; do
      [ "$a" = "--required" ] && { printf 'no required checks reported on the branch\n' >&2; exit 1; }
    done
    # A row planted in `accept-row` is appended to the ledger while this answer
    # is being given, once: the gate's `수락` landing in the middle of a pass.
    if [ -f "$GH_STUB_DIR/accept-row" ]; then
      cat "$GH_STUB_DIR/accept-row" >> "$GH_STUB_DIR/ledger.md"; rm -f "$GH_STUB_DIR/accept-row"
    fi
    case "$mode" in
      pending)  exit 8 ;;
      pass)     printf 'lint\tpass\t1s\thttp://x\n'; exit 0 ;;
      fail)     printf 'lint\tfail\t1s\thttp://x\n'; exit 1 ;;
      failpend) printf 'lint\tfail\t1s\thttp://x\nshard\tpending\t0\thttp://y\n'; exit 1 ;;
      cancel)   printf 'lint\tcancel\t1s\thttp://x\n'; exit 1 ;;
    esac
    exit 1 ;;
esac
exit 2
GHSTUB
  chmod +x "$CR_BIN/gh"

  ( cd "$CR_WT" \
    && git init -q . >/dev/null 2>&1 \
    && git config user.email 't@example.invalid' \
    && git config user.name 'checks test' \
    && git config remote.origin.url 'https://github.com/Nharu/cc-cmds.git' \
    && git commit -q --allow-empty -m 'x' \
    && git checkout -q -b 'seg/cr' ) >/dev/null 2>&1

  cr_reset() {
    printf -- '- `run` | 교대=0 | run-id=cr | prev=aaaa\n' > "$CR_LG"
    printf -- '- `segment` | 교대=0 | id=S1 | 상태=실행중 | 워크트리=%s | prev=bbbb\n' "$CR_WT" >> "$CR_LG"
    printf -- '- `target` | 별칭=home | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 베이스 브랜치=master\n' > "$CR_MF"
    rm -f "$CR_OB"
  }
  cr_run() {
    printf '%s' "$1" > "$CR_RD/mode"
    GH_STUB_DIR="$CR_RD" PATH="$CR_BIN:$PATH" \
      bash "$CHECKS_SH" --run-dir "$CR_RD" --ledger "$CR_LG" --manifest "$CR_MF" --once \
      > "$CR_RD/out" 2> "$CR_RD/err"
  }
  cr_lines() {
    if [ -f "$CR_OB" ]; then { grep -c '' < "$CR_OB" || true; } | tr -d ' '; else printf '0'; fi
  }
  # The `상태`, round and running count of the last line, as `상태|g|pend`.
  cr_last() {
    [ -f "$CR_OB" ] || return 0
    tail -1 "$CR_OB" | LC_ALL=C awk -F'\t' '{ print $5 "|" $6 "|" $7 }'
  }
  cr_round_row() {
    # cr_round_row <상태> <회차> [<sha>] — one `CI 처분 처분=재실행` row of S1,
    # on the stub's head unless a sha is given.
    printf -- '- `CI 처분` | 교대=0 | 세그먼트=S1 | PR=Nharu/cc-cmds#7 | head sha=%s | 처분=재실행 | 상태=%s | 회차=%s | prev=dddd\n' \
      "${3:-$CR_SHA}" "$1" "$2" >> "$CR_LG"
  }

  # (T-P1) fail → pending → pass on one sha: three transitions, three lines.
  cr_reset
  cr_run fail; cr_run pending; cr_run pass
  if [ "$(cr_lines)" = "3" ] && [ "$(cr_last)" = "통과|0|0" ]; then
    ok "T-P1: 한 sha 의 실패 → 대기 → 통과가 세 줄이다"
  else
    bad "폴러 회차" "T-P1: 세 전이가 세 줄로 기록되지 않았다: $(cat "$CR_OB" 2>/dev/null)"
  fi

  # (T-P2) A `요청` row alone keeps round 0; `수락` makes the g=1 key, whose first
  # observation is a line even though the state did not change; a round closed
  # `실패` does not move the key again.
  cr_reset
  cr_run fail
  cr_round_row 요청 1
  cr_run fail
  if [ "$(cr_lines)" = "1" ]; then
    ok "T-P2: 요청 행만 있는 동안의 실패는 새 줄을 쓰지 않는다 (키가 회차 0 그대로)"
  else
    bad "폴러 회차" "T-P2: 요청 뒤 수락 전의 패스가 옛 실패를 새 줄로 썼다 — 살아 있는 재실행이 재실패로 읽힌다: $(cat "$CR_OB")"
  fi
  cr_round_row 수락 1
  cr_run fail
  if [ "$(cr_lines)" = "2" ] && [ "$(cr_last)" = "실패|1|0" ]; then
    ok "T-P2: 수락 행 뒤의 실패가 g=1 의 둘째 실패 줄이다 (prev 를 회차 0 에서 물려받지 않는다)"
  else
    bad "폴러 회차" "T-P2: 수락 뒤의 재실패가 g=1 줄로 기록되지 않았다: $(cat "$CR_OB")"
  fi
  cr_round_row 요청 2
  cr_round_row 실패 2
  cr_run fail
  if [ "$(cr_lines)" = "2" ]; then
    ok "T-P2: 닫는 실패 행 뒤의 실패는 새 줄을 쓰지 않는다 (g 는 수락에서만 오른다)"
  else
    bad "폴러 회차" "T-P2: 받아들여지지 않은 회차가 키를 옮겼다: $(cat "$CR_OB")"
  fi

  # (T-P2b) A `수락` written while a pass is asking `gh pr checks` belongs to the
  # next pass: the straddling pass keys its answer — the screen from before the
  # rerun — under the round it read first, and g=1's first line is the answer of
  # the pass after it.
  cr_reset
  cr_run fail
  printf -- '- `CI 처분` | 교대=0 | 세그먼트=S1 | PR=Nharu/cc-cmds#7 | head sha=%s | 처분=재실행 | 상태=수락 | 회차=1 | prev=dddd\n' \
    "$CR_SHA" > "$CR_RD/accept-row"
  cr_run fail
  cr_p2b_mid="$(cr_lines)|$(cr_last)"
  cr_run fail
  if [ "$cr_p2b_mid" = "1|실패|0|0" ] && [ "$(cr_lines)" = "2" ] && [ "$(cr_last)" = "실패|1|0" ]; then
    ok "T-P2b: 패스 도중에 쓰인 수락은 그 패스의 화면을 g=1 의 첫 관측으로 만들지 않는다"
  else
    bad "폴러 회차" "T-P2b: 수락에 걸친 패스가 재실행 전 화면을 새 회차로 기록했다 (도중 $cr_p2b_mid): $(cat "$CR_OB")"
  fi
  rm -f "$CR_RD/accept-row"

  # (T-P3) The new columns are read back by the seeding: a fresh process on the
  # same state writes nothing, and a line of the earlier seven-column shape seeds
  # round 0.
  cr_run fail
  if [ "$(cr_lines)" = "2" ]; then
    ok "T-P3: 새 프로세스가 관측 줄의 g·pend 열로 씨 뿌려 같은 상태를 다시 쓰지 않는다"
  else
    bad "폴러 회차" "T-P3: seed_table 이 g 열을 읽지 않아 같은 상태를 다시 썼다: $(cat "$CR_OB")"
  fi
  cr_reset
  printf '2026-10-17T00:00:00Z\tS1\tNharu/cc-cmds#7\t%s\t실패\t없음\tlint\n' "$CR_SHA" > "$CR_OB"
  cr_run fail
  if [ "$(cr_lines)" = "1" ]; then
    ok "T-P3: 일곱 열의 옛 관측 줄은 회차 0·진행 0 으로 씨 뿌려진다"
  else
    bad "폴러 회차" "T-P3: 옛 일곱 열 줄을 씨로 읽지 못해 같은 실패를 다시 썼다: $(cat "$CR_OB")"
  fi

  # (T-N2) A failed check beside a pending one is `실패 pend=1`; the settled
  # failure that follows it is a second line.
  cr_reset
  cr_run failpend
  if [ "$(cr_last)" = "실패|0|1" ]; then
    ok "T-N2: 실패와 대기가 섞인 답은 실패·pend=1 을 쓴다"
  else
    bad "폴러 회차" "T-N2: 섞인 답의 진행 중이 세어지지 않았다: $(cat "$CR_OB" 2>/dev/null)"
  fi
  cr_run fail
  if [ "$(cr_lines)" = "2" ] && [ "$(cr_last)" = "실패|0|0" ]; then
    ok "T-N2: 뒤의 실패만의 답이 둘째 줄을 쓴다 (가라앉은 실패)"
  else
    bad "폴러 회차" "T-N2: 가라앉은 실패가 새 줄로 기록되지 않았다: $(cat "$CR_OB")"
  fi

  # The cancel-only answer: what the poller records today for a tip whose only
  # non-passing checks were cancelled. Recorded, not prescribed — it must not be
  # `실패`, because the poller writes `실패` from `fail` rows only.
  cr_reset
  cr_run cancel
  cr_cancel=$(cr_last)
  case "$cr_cancel" in
    실패\|*) bad "폴러 회차" "취소 버킷만 낸 답이 실패로 기록됐다: $cr_cancel" ;;
    *) ok "취소 버킷만 낸 답(rc=1)의 오늘 판정: ${cr_cancel:-줄 없음} — 실패가 아니다" ;;
  esac

  # (T-L1) The relay's verdict reader counts the current round only, on the
  # head the segment's worktree is at. The observations are stamped now, so the
  # wait cap stands nowhere below.
  # shellcheck source=/dev/null
  . "$(dirname "$DRIVER")/liveness.sh"
  cr_reset
  cr_now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cr_h0=$(cd "$CR_WT" && git rev-parse HEAD)
  printf '%s\n%s\nci=S1\n' "$$" "rec" > "$CR_RD/relay.live"
  printf '%s\tS1\tNharu/cc-cmds#7\t%s\t실패\t0\t0\t없음\tlint\n' "$cr_now" "$cr_h0" > "$CR_OB"
  cr_v=$(cc_ci_latest_verdict "$CR_RD" "$CR_LG" S1)
  cr_keys=$( { cc_relay_wake_keys "$CR_RD" "$CR_LG" | grep -c '^ci:S1' || true; } | tr -d ' ')
  if [ "${cr_v%%"$(printf '\t')"*}" = "실패" ] && [ "$cr_keys" = "1" ]; then
    ok "T-L1: 재실행이 없으면 회차 0 의 실패가 그대로 판정이고 깨우기 키다 (양성 대조)"
  else
    bad "폴러 회차" "T-L1: 회차 0 의 실패를 판정으로 읽지 못했다 (판정=$cr_v, 키 수=$cr_keys)"
  fi
  cr_round_row 요청 1 "$cr_h0"
  cr_round_row 수락 1 "$cr_h0"
  cr_keys=$( { cc_relay_wake_keys "$CR_RD" "$CR_LG" | grep -c '^ci:S1' || true; } | tr -d ' ')
  if [ "$cr_keys" = "0" ]; then
    ok "T-L1: 수락 행 뒤의 회차 0 실패는 CI 대기=<id> 의 깨우기 키가 아니다"
  else
    bad "폴러 회차" "T-L1: 옛 회차의 실패가 릴레이를 깨운다 (키 수=$cr_keys)"
  fi
  printf '%s\tS1\tNharu/cc-cmds#7\t%s\t실패\t0\t0\t없음\tlint\n' "$cr_now" \
    fedcba9876543210fedcba9876543210fedcba98 >> "$CR_OB"
  cr_keys=$( { cc_relay_wake_keys "$CR_RD" "$CR_LG" | grep -c '^ci:S1' || true; } | tr -d ' ')
  if [ "$cr_keys" = "0" ]; then
    ok "T-L1: 워크트리 head 가 아닌 sha 의 실패는 깨우기 키가 아니다"
  else
    bad "폴러 회차" "T-L1: 워크트리에 없는 head 의 실패가 릴레이를 깨운다"
  fi
  ( cd "$CR_WT" && git commit -q --allow-empty -m 'y' ) >/dev/null 2>&1
  cr_h1=$(cd "$CR_WT" && git rev-parse HEAD)
  printf '%s\tS1\tNharu/cc-cmds#7\t%s\t실패\t0\t0\t없음\tlint\n' "$cr_now" "$cr_h1" >> "$CR_OB"
  cr_keys=$( { cc_relay_wake_keys "$CR_RD" "$CR_LG" | grep -c '^ci:S1' || true; } | tr -d ' ')
  if [ "$cr_keys" = "1" ]; then
    ok "T-L1: head 가 바뀌면 옛 head 의 수락 회차가 새 head 의 회차 0 관측을 거르지 않는다"
  else
    bad "폴러 회차" "T-L1: 새 head 의 회차 0 실패가 깨우기 키가 아니다 — 옛 head 의 회차가 새 head 를 걸렀다"
  fi
  printf '%s\tS1\tNharu/cc-cmds#7\t%s\t실패\t0\t2\t없음\tlint\n' "$cr_now" "$cr_h1" >> "$CR_OB"
  cr_keys=$( { cc_relay_wake_keys "$CR_RD" "$CR_LG" | grep -c '^ci:S1' || true; } | tr -d ' ')
  if [ "$cr_keys" = "0" ]; then
    ok "T-L1: 체크가 아직 도는 실패(진행 중=2)는 대기로 읽혀 깨우지 않는다"
  else
    bad "폴러 회차" "T-L1: 진행 중인 실패가 릴레이를 깨운다"
  fi

  rm -rf "$CR_RD"
fi

# ---------------------------------------------------------------------------
# 29. The progress channel survives its own unclean death.
#
# `feed.lock` used to be removed only by a trap installed AFTER the lock was
# taken, and no trap covers SIGKILL or SIGHUP. A feed that died uncleanly left the
# file behind, every later re-arm took the "the lock is here and its owner is not"
# branch and exited 3, and the instruction that branch printed was to delete the
# file by hand — on a path that runs while the only person who could is asleep.
# The watcher's sixth arm exists to DETECT that death and then tells the lead to
# re-arm, so detection and recovery sat on two sides of one defect. §27 asserts
# the fence; nothing asserted the lifecycle.
# ---------------------------------------------------------------------------
if [ -f "$FEED_SH" ]; then
  FEED_RD=$(mktemp -d "${TMPDIR:-/tmp}/cc-feed-lock.XXXXXX")
  FEED_LG="$FEED_RD/ledger.md"
  FEED_LD="$FEED_RD/feed.lock.d"
  printf -- '- `run` | 교대=0 | run-id=feedlock | prev=aaaa\n' > "$FEED_LG"
  feed_once() {  # feed_once <suffix> — one `--once` run, status in feed_rc
    feed_rc=0
    bash "$FEED_SH" --run-dir "$FEED_RD" --ledger "$FEED_LG" --once \
      > "$FEED_RD/out$1" 2> "$FEED_RD/err$1" || feed_rc=$?
  }
  # A pid that is certainly gone: started and reaped right here.
  ( : ) & dead_pid=$!
  wait "$dead_pid" 2>/dev/null || true

  # --- THE ACQUISITION WINDOW, AND IT IS THE DEFECT ITSELF -------------------
  #
  # Token present, ownership record absent: the state a holder passes through
  # between winning the `mkdir` and writing down who it is. While the record
  # lived in a separate file the liveness test opened by asking whether that file
  # existed, so this state answered "nobody holds this" and an arriving instance
  # reclaimed a lock whose owner was alive and running. Nothing asserted it,
  # because every fixture created the two artifacts together and so never stood
  # in the window the two-artifact design opened.
  rm -rf "$FEED_LD"
  mkdir -p "$FEED_LD"
  feed_once _win
  check "획득이 진행 중인 락 앞에서는 물러난다" "$feed_rc" "0"
  if grep -q '회수' "$FEED_RD/err_win" 2>/dev/null; then
    bad "피드 락" "기록을 아직 쓰지 않은 살아 있는 주인의 락을 회수했다 — 락이 막으려던 이중 실행이 바로 그 상태다"
  else
    ok "기록을 아직 쓰지 않은 주인의 락은 회수하지 않는다"
  fi
  if [ -d "$FEED_LD" ]; then
    ok "그 락은 손대지 않은 채로 남는다"
  else
    bad "피드 락" "물러나면서 획득 중인 락을 지웠다"
  fi

  # --- AND THE SETTLED ORPHAN IS STILL RECLAIMED ----------------------------
  #
  # The recovery this section was written for, moved to the new layout rather
  # than dropped: an unclean death must not turn every later re-arm into a
  # failure on a path where nobody is awake to clear it by hand.
  rm -rf "$FEED_LD"
  mkdir -p "$FEED_LD"
  printf '%s\n' "$dead_pid" > "$FEED_LD/holder"
  feed_once _orphan
  if [ "$feed_rc" = "0" ]; then
    ok "주인이 사라진 락을 회수하고 재장전이 성공한다"
  else
    bad "피드 락" "고아 락에서 재장전이 rc=$feed_rc 로 실패했다 — 무인 경로에는 손으로 지울 사람이 없다: $(tr '\n' ' ' < "$FEED_RD/err_orphan")"
  fi
  if grep -q '회수' "$FEED_RD/err_orphan" 2>/dev/null; then
    ok "회수했다는 사실이 한 줄로 남는다"
  else
    bad "피드 락" "락을 조용히 덮어썼다 — 앞선 채널이 깨끗하지 않게 죽었다는 사실이 아침에 남지 않는다"
  fi
  if [ -d "$FEED_LD" ]; then
    bad "피드 락" "깨끗하게 끝난 실행이 자기 락을 남겼다"
  else
    ok "깨끗하게 끝난 실행은 자기 락을 한 걸음으로 지운다"
  fi

  # --- THE RECLAIM RACE HAS EXACTLY ONE WINNER ------------------------------
  #
  # The losing side of the election, driven deterministically: the orphan has
  # already been renamed away by another reclaimer, so this instance must win the
  # empty name through `mkdir` like anyone else and must NOT report a reclaim it
  # did not perform. Under the old three-step path — judge gone, overwrite the
  # record, declare ownership — both racers passed all three and both continued
  # as owner, so the branch that recovers from a duplicate feed could create one.
  rm -rf "$FEED_LD" "$FEED_LD.dead.test"
  mkdir -p "$FEED_LD.dead.test"
  printf '%s\n' "$dead_pid" > "$FEED_LD.dead.test/holder"
  feed_once _race
  check "회수의 승자가 이미 정해졌으면 진 쪽은 빈자리를 깨끗이 얻는다" "$feed_rc" "0"
  if grep -q '회수' "$FEED_RD/err_race" 2>/dev/null; then
    bad "피드 락" "회수하지 않았는데 회수 문면을 찍었다 — 한 번의 불결한 죽음이 여러 줄로 보고된다"
  else
    ok "회수하지 않은 인스턴스는 회수 문면을 찍지 않는다"
  fi
  rm -rf "$FEED_LD" "$FEED_LD.dead.test"

  # THE OTHER BRANCH MUST NOT REGRESS. A live holder still stops a second
  # instance, and it does so with 0 — the lead re-arms up to three times on a
  # healthy night, and a non-zero there files three false failures.
  mkdir -p "$FEED_LD"
  printf '%s\n%s\n' "$$" \
    "$(LC_ALL=C ps -o lstart= -p $$ 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" \
    > "$FEED_LD/holder"
  feed_once _live
  if [ "$feed_rc" = "0" ]; then
    ok "살아 있는 주인이 있으면 재장전은 0 으로 물러난다"
  else
    bad "피드 락" "건강한 밤의 재장전이 rc=$feed_rc 로 실패를 보고했다"
  fi
  if [ -d "$FEED_LD" ]; then
    ok "물러난 인스턴스는 살아 있는 주인의 락을 지우지 않는다"
  else
    bad "피드 락" "물러나면서 남의 락을 지웠다 — 락이 막으려던 이중 실행이 바로 그 상태다"
  fi
  rm -rf "$FEED_LD"

  # --- THE SOURCE AXIS ------------------------------------------------------
  #
  # THE ARTIFACT IS SINGULAR, and that is asserted directly because it is the
  # observation the defect was found from: both names existed at once. Comment
  # lines are excluded — the header explains the shape that was removed, and
  # naming it there is not a breach of the rule, which is the same exclusion §28
  # makes for the emitter it refuses to load.
  feed_lockf_code=$( { grep -n 'LOCKF' "$FEED_SH" || true; } \
                     | { grep -vE '^[0-9]+:[[:space:]]*#' || true; } )
  if [ -n "$feed_lockf_code" ]; then
    bad "피드 락" "실행 줄이 아직 두 번째 락 아티팩트를 만든다: $feed_lockf_code"
  else
    ok "락 아티팩트는 하나다 — 소유의 증거가 획득 토큰 밖에 있지 않다"
  fi
  if grep -q 'LOCKD/holder' "$FEED_SH"; then
    ok "소유의 증거가 획득 토큰 아래에 있다"
  else
    bad "피드 락" "소유 증거의 경로가 획득 토큰 아래가 아니다"
  fi

  # OWNERSHIP IS GRANTED BY THE `mkdir` AND BY NOTHING ELSE, asserted by line
  # order inside `take_lock` the way the trap ordering below already is. The old
  # path fell out of a FAILED `mkdir` into `LOCK_OWNED=1`, so the flag meant "I
  # got past the check" rather than "I created the directory" — and only the
  # second of those is a claim one process can hold alone.
  # COMMENT LINES ARE DROPPED BEFORE ANYTHING IS COUNTED. The function's own
  # header explains the shape it replaced and names `LOCK_OWNED=1` while doing
  # so, so a count over raw lines counts prose and a line-order comparison
  # anchors on a sentence. Measured: the header put the flag eleven lines above
  # the `mkdir` that actually grants it.
  feed_take=$( { awk '/^take_lock\(\) \{/,/^\}/' "$FEED_SH" || true; } \
               | { grep -vE '^[[:space:]]*#' || true; } )
  feed_own_n=$( printf '%s\n' "$feed_take" | { grep -c 'LOCK_OWNED=1' || true; } )
  feed_own_ln=$( printf '%s\n' "$feed_take" \
                 | { grep -n -m1 'LOCK_OWNED=1' || true; } | cut -d: -f1)
  feed_mk_ln=$( printf '%s\n' "$feed_take" \
                | { grep -n -m1 'mkdir "\$LOCKD"' || true; } | cut -d: -f1)
  feed_mv_ln=$( printf '%s\n' "$feed_take" \
                | { grep -n -m1 'mv "\$LOCKD"' || true; } | cut -d: -f1)
  check "소유 선언은 take_lock 안에 단 하나다" "$feed_own_n" "1"
  if [ -n "$feed_own_ln" ] && [ -n "$feed_mk_ln" ] \
     && [ "$feed_mk_ln" -lt "$feed_own_ln" ] \
     && [ $((feed_own_ln - feed_mk_ln)) -le 3 ]; then
    ok "소유 선언이 mkdir 성공 갈래 안에만 있다"
  else
    bad "피드 락" "소유 선언이 mkdir 성공 갈래 밖에 있다 (mkdir=$feed_mk_ln own=$feed_own_ln)"
  fi
  if [ -n "$feed_mv_ln" ]; then
    ok "회수가 rename 한 걸음으로 승자를 정한다"
  else
    bad "피드 락" "회수에 원자적 단계가 없다 — 안정된 고아 하나에 두 재장전이 닿으면 둘 다 소유자가 된다"
  fi

  # The ordering, and the signal set. Neither closes the SIGKILL window — nothing
  # in a shell can — but installing the trap after the lock widens a window that
  # costs nothing to close.
  # `-m1` AND NOT `| head -1`. `head` closes the pipe on its first line, `cut`
  # takes SIGPIPE, and `pipefail` hands the whole substitution a non-zero status
  # — so the line lookup failed on exactly the files where the pattern matched
  # more than once. Stopping the search at the first match asks for the same
  # value without anyone closing a pipe early.
  # The first trap line is the EXIT trap, so the ordering is read off the first
  # `trap` at the start of a line whatever its handler says.
  feed_trap_ln=$( { grep -n -m1 '^trap ' "$FEED_SH" || true; } | cut -d: -f1)
  feed_take_ln=$( { grep -n -m1 '^take_lock$' "$FEED_SH" || true; } | cut -d: -f1)
  if [ -n "$feed_trap_ln" ] && [ -n "$feed_take_ln" ] && [ "$feed_trap_ln" -lt "$feed_take_ln" ]; then
    ok "트랩이 락 획득보다 먼저 설치된다"
  else
    bad "피드 락" "트랩이 락 획득 뒤에 설치된다 (trap=$feed_trap_ln take=$feed_take_ln)"
  fi
  # RELEASE IS THE EXIT TRAP'S ALONE, AND A SIGNAL TRAP ONLY EXITS. A handler
  # that released and returned gave control back to the loop: a feed sent TERM
  # kept polling with its lock gone, and the next start found no holder.
  if grep -qxF "trap '[ -z \"\$sp\" ] || kill \"\$sp\" 2>/dev/null; release_lock' EXIT" "$FEED_SH"; then
    ok "해제는 EXIT 트랩 하나가 하고, 그 트랩이 잠자는 자식을 거둔다"
  else
    bad "피드 락" "EXIT 트랩 줄이 해제와 sleep 자식 정리를 함께 싣지 않는다"
  fi
  if grep -qxF "trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM" "$FEED_SH"; then
    ok "신호 트랩은 HUP·INT·TERM 을 덮고 끝내기만 한다"
  else
    bad "피드 락" "신호 트랩이 끝내기만 하는 세 갈래가 아니다 — 처리 뒤 루프로 돌아가면 락 없는 피드가 남는다"
  fi
  feed_sp_ln=$( { grep -n -m1 '^sp=""$' "$FEED_SH" || true; } | cut -d: -f1)
  if [ -n "$feed_sp_ln" ] && [ -n "$feed_trap_ln" ] && [ "$feed_sp_ln" -lt "$feed_trap_ln" ]; then
    ok "자식 pid 변수가 트랩보다 먼저 비워진다 (set -u 아래 --once 의 EXIT 트랩이 끊기지 않는다)"
  else
    bad "피드 락" "sp 초기화가 트랩 앞에 없다 (sp=$feed_sp_ln trap=$feed_trap_ln)"
  fi

  # --- THE REAL PROCESS ENDS ON TERM, MID-SLEEP, AND RELEASES ONCE ----------
  #
  # The source lines above say what the traps are; this runs the script. A
  # feed is started with a short interval, TERM goes to the pid this test
  # started while it sleeps between passes, and the process has to be gone
  # within one interval with status 143, no lock and no `sleep` left behind.
  # After each way of ending, a second start must not find a holder.
  feed_second_clean() {  # feed_second_clean <label>
    feed_once "_2nd$1"
    if grep -q '이미 돌고 있습니다' "$FEED_RD/out_2nd$1" "$FEED_RD/err_2nd$1" 2>/dev/null; then
      bad "피드 종료" "$1 뒤의 두 번째 기동이 살아 있는 주인을 보았다"
    else
      ok "$1 뒤의 두 번째 기동은 주인을 보지 않는다"
    fi
  }
  rm -rf "$FEED_LD" "$FEED_RD/done"
  FEED_IV=3
  bash "$FEED_SH" --run-dir "$FEED_RD" --ledger "$FEED_LG" --interval "$FEED_IV" \
    > "$FEED_RD/out_term" 2> "$FEED_RD/err_term" &
  feed_pid=$!
  feed_child=""
  feed_child_found() {
    feed_child=$( { pgrep -P "$feed_pid" sleep || true; } | sed -n 1p)
    [ -n "$feed_child" ]
  }
  wait_until feed_child_found 2>/dev/null
  if [ -n "$feed_child" ]; then
    ok "피드가 패스 사이의 sleep 에 들어갔다 (아래 TERM 이 잠든 중에 닿는다)"
  else
    bad "피드 종료" "피드의 sleep 자식을 찾지 못했다 — 아래 단언이 잠든 중의 신호를 재지 않는다"
  fi
  feed_t0=$(date +%s)
  kill -TERM "$feed_pid" 2>/dev/null
  feed_rc=0; wait "$feed_pid" 2>/dev/null || feed_rc=$?
  feed_t1=$(date +%s)
  check "TERM 을 받은 피드는 상태 143 으로 끝난다" "$feed_rc" "143"
  if [ $((feed_t1 - feed_t0)) -le "$FEED_IV" ]; then
    ok "TERM 뒤 한 간격 안에 끝난다"
  else
    bad "피드 종료" "TERM 뒤 $((feed_t1 - feed_t0))초가 걸렸다 (간격 ${FEED_IV}초)"
  fi
  check "TERM 으로 끝난 피드는 락을 남기지 않는다" "$( [ -d "$FEED_LD" ] && printf left || printf gone )" "gone"
  feed_orphan=alive
  feed_child_gone() { [ -z "$feed_child" ] || ! kill -0 "$feed_child" 2>/dev/null; }
  if wait_until feed_child_gone 2>/dev/null; then feed_orphan=gone; fi
  check "TERM 으로 끝난 피드의 sleep 자식이 남지 않는다" "$feed_orphan" "gone"
  feed_second_clean "TERM 종료"
  # `--once`: no sleep is ever started, and the EXIT trap still releases.
  rm -rf "$FEED_LD"
  feed_once _once
  check "--once 실행은 0 으로 끝난다" "$feed_rc" "0"
  check "--once 실행은 락을 남기지 않는다" "$( [ -d "$FEED_LD" ] && printf left || printf gone )" "gone"
  feed_second_clean "--once 종료"
  # The run-over exit: the loop leaves through `done` and the EXIT trap releases.
  rm -rf "$FEED_LD"
  : > "$FEED_RD/done"
  feed_rc=0
  bash "$FEED_SH" --run-dir "$FEED_RD" --ledger "$FEED_LG" --interval 1 \
    > "$FEED_RD/out_done" 2> "$FEED_RD/err_done" || feed_rc=$?
  check "런이 끝난 것을 본 피드는 0 으로 끝난다" "$feed_rc" "0"
  check "런 종료로 끝난 피드는 락을 남기지 않는다" "$( [ -d "$FEED_LD" ] && printf left || printf gone )" "gone"
  feed_second_clean "런 종료"
  rm -f "$FEED_RD/done"
  rm -rf "$FEED_RD"
fi

# ---------------------------------------------------------------------------
# 29b. The progress channel and the poller on a quiet run.
#
# 감시자가 런을 조용하다고 적어 두는 동안(`watch.mode` 의 `quiet <epoch>`, 그 epoch 이
# 간격 세 번 안) 진행 채널은 마지막 읽기보다 오래된 원장을 건너뛰고 감시자 침묵 판정도
# 건너뛰며, 폴러는 PR 을 묻지 않는다. 둘 다 `CC_QUIET_PASS_EVERY` 주기마다는 건너뛰지
# 않는다. 진짜 루프를 `--interval 1` 로 띄우고 주기마다 무엇이 돌았는지를 PATH 스텁으로
# 센다 — 채널의 원장 읽기는 `awk` 한 번(`A`), 침묵 판정은 감시자 하트비트의 `date -r`
# (`M`), 폴러의 폴링은 `gh` 호출(`G`), 주기의 끝은 `sleep`(`S`). 이 줄들은 루프의 자식이
# 차례로 쓰므로 `S` 하나 앞에 무엇이 있었는지가 그 주기를 말한다. 글자는 주기마다
# 하나다: 읽기와 판정 둘 다 `X`, 읽기(폴러는 폴링)만 `R`, 판정만 `C`, 둘 다 아님 `-`.
#
# `watch.mode` 는 시험이 대신 쓰며, 그 epoch 을 반 초마다 새로 적어 간격 세 번의 신선도
# 안에 둔다. 낡은 epoch 과 없는 파일은 일하는 런이다 — 감시자가 죽거나 멎었을 때
# 동반 프로세스가 느린 주기에 남지 않게 하는 쪽이다.
# ---------------------------------------------------------------------------
if [ -f "$FEED_SH" ] && [ -f "$CHECKS_SH" ] && command -v git >/dev/null 2>&1; then
  QR_RD=$(mktemp -d "${TMPDIR:-/tmp}/cc-quiet-run.XXXXXX")
  QR_FBIN="$QR_RD/fbin"; QR_CBIN="$QR_RD/cbin"; mkdir -p "$QR_FBIN" "$QR_CBIN"
  QR_LOG="$QR_RD/cycles.log"
  qr_awk=$(command -v awk); qr_sleep=$(command -v sleep); qr_date=$(command -v date)
  # The ledger read's `awk` also appends the rows waiting in `QR_INJECT` once it
  # has counted — a row that lands after the count, in the same pass.
  cat > "$QR_FBIN/awk" <<STUB
#!/usr/bin/env bash
printf 'A\n' >> "\$QR_LOG"
"$qr_awk" "\$@"; qr_rc=\$?
if [ -n "\${QR_INJECT:-}" ] && [ -f "\$QR_INJECT" ]; then
  cat "\$QR_INJECT" >> "\$QR_LEDGER"; rm -f "\$QR_INJECT"
fi
exit \$qr_rc
STUB
  cat > "$QR_FBIN/date" <<STUB
#!/usr/bin/env bash
case " \$* " in *" -r "*) printf 'M\n' >> "\$QR_LOG" ;; esac
exec "$qr_date" "\$@"
STUB
  for qr_b in "$QR_FBIN" "$QR_CBIN"; do
    cat > "$qr_b/sleep" <<STUB
#!/usr/bin/env bash
printf 'S\n' >> "\$QR_LOG"
exec "$qr_sleep" "\$@"
STUB
  done
  cat > "$QR_CBIN/gh" <<'STUB'
#!/usr/bin/env bash
printf 'G\n' >> "$QR_LOG"
[ "$1" = "-R" ] || exit 2
shift 2
[ "$1" = "pr" ] || exit 2
case "$2" in list) printf '[]\n'; exit 0 ;; esac
exit 2
STUB
  chmod +x "$QR_FBIN"/* "$QR_CBIN"/*

  QR_WT="$QR_RD/wt"; mkdir -p "$QR_WT"
  ( cd "$QR_WT" \
    && git init -q . >/dev/null 2>&1 \
    && git config user.email 't@example.invalid' \
    && git config user.name 'quiet test' \
    && git config remote.origin.url 'https://github.com/Nharu/cc-cmds.git' \
    && git commit -q --allow-empty -m 'x' \
    && git checkout -q -b 'seg/qr' ) >/dev/null 2>&1
  QR_MF="$QR_RD/manifest.md"
  printf -- '- `target` | 별칭=home | 홈=예 | 원격 슬러그=Nharu/cc-cmds | 베이스 브랜치=master\n' > "$QR_MF"

  qr_n=0
  qr_fresh() {  # qr_fresh <mode: quiet|work|stale|none> — a new run directory and ledger
    qr_n=$((qr_n + 1))
    QR_D="$QR_RD/run$qr_n"; mkdir -p "$QR_D"
    QR_LG="$QR_D/ledger.md"
    printf -- '- `run` | 교대=0 | run-id=qr | prev=aaaa\n' > "$QR_LG"
    printf -- '- `segment` | 교대=0 | id=S1 | 상태=실행중 | 워크트리=%s | prev=bbbb\n' "$QR_WT" >> "$QR_LG"
    # Older than any mark a pass leaves, so the only reason to read it again is a
    # forced cycle or a row written by the case.
    touch -t 202001010000 "$QR_LG"
    : > "$QR_D/watch.heartbeat"
    : > "$QR_LOG"
    QR_MODE="$1"
  }
  qr_mode_loop() {  # keeps watch.mode at the case's mode, every half second
    while :; do
      case "$QR_MODE" in
        quiet) printf 'quiet %s\n' "$("$qr_date" -u +%s)" > "$QR_D/watch.mode" ;;
        work)  printf 'work %s\n' "$("$qr_date" -u +%s)" > "$QR_D/watch.mode" ;;
        stale) printf 'quiet %s\n' "$(( $("$qr_date" -u +%s) - 600 ))" > "$QR_D/watch.mode" ;;
        none)  rm -f "$QR_D/watch.mode" ;;
      esac
      : > "$QR_D/watch.heartbeat"
      "$qr_sleep" 0.5
    done
  }
  qr_start() {  # qr_start feed|checks — the real loop, pid in QR_PID, mode keeper in QR_KEEP
    qr_mode_loop & QR_KEEP=$!
    "$qr_sleep" 0.2
    if [ "$1" = feed ]; then
      QR_LOG="$QR_LOG" QR_LEDGER="$QR_LG" QR_INJECT="$QR_D/inject" PATH="$QR_FBIN:$PATH" \
        bash "$FEED_SH" --run-dir "$QR_D" --ledger "$QR_LG" --interval 1 \
        > "$QR_D/out" 2> "$QR_D/err" &
    else
      QR_LOG="$QR_LOG" PATH="$QR_CBIN:$PATH" \
        bash "$CHECKS_SH" --run-dir "$QR_D" --ledger "$QR_LG" --manifest "$QR_MF" --interval 1 \
        > "$QR_D/out" 2> "$QR_D/err" &
    fi
    QR_PID=$!
  }
  # KILL, not TERM: the poller's TERM trap releases its pid record and returns
  # to the loop, so a TERM leaves it running and the `wait` below never ends.
  qr_stop() {
    kill -KILL "$QR_PID" 2>/dev/null; wait "$QR_PID" 2>/dev/null
    kill "$QR_KEEP" 2>/dev/null; wait "$QR_KEEP" 2>/dev/null
    return 0
  }
  qr_done() { { grep -c '^S$' "$QR_LOG" 2>/dev/null || true; } | tr -d ' '; }
  qr_wait() {  # qr_wait <cycles> — until that many have ended, at most 60 seconds
    local i=0
    while [ "$i" -lt 600 ]; do
      [ "$(qr_done)" -ge "$1" ] && return 0
      "$qr_sleep" 0.1; i=$((i + 1))
    done
    return 0
  }
  qr_seq() {
    "$qr_awk" '$1 == "A" || $1 == "G" { a = 1 } $1 == "M" { m = 1 }
      $1 == "S" { printf "%s", (a && m ? "X" : (a ? "R" : (m ? "C" : "-"))); a = 0; m = 0 }' "$QR_LOG"
  }
  qr_first_read_from() {  # qr_first_read_from <cycle> — index of the first reading cycle at or after it
    qr_seq | "$qr_awk" -v c="$1" '{ for (i = c + 1; i <= length($0); i++) { ch = substr($0, i, 1); if (ch == "R" || ch == "X") { print i - 1; exit } } print "없음" }'
  }

  # --- the progress channel ------------------------------------------------
  qr_fresh quiet
  qr_start feed
  qr_wait 9
  qr_stop
  check "진행 채널: 조용한 런은 4주기마다만 원장을 읽고 감시자 침묵을 판정한다" "$(qr_seq | cut -c1-9)" "X---X---X"
  check "진행 채널: 그 동안 감시자 침묵 줄을 내지 않는다" \
    "$( { grep -c '감시자 침묵' "$QR_D/out" || true; } | tr -d ' ')" "0"

  for qr_m in work stale none; do
    qr_fresh "$qr_m"
    qr_start feed
    qr_wait 5
    qr_stop
    # The forced read every `CC_QUIET_PASS_EVERY` cycles does not depend on the
    # mode, so a working run also reads an unchanged ledger on cycle 4.
    check "진행 채널: watch.mode 가 ${qr_m} 이면 지금처럼 주기마다 침묵을 판정하고, 바뀌지 않은 원장은 4주기마다만 읽는다" \
      "$(qr_seq | cut -c1-5)" "XCCCX"
  done

  # A row written the next second after a read is read on the next cycle, not on
  # the forced one; a row that lands after the count in the same pass — the same
  # second as the mark — is read on the cycle after that pass, and once.
  qr_fresh quiet
  qr_start feed
  qr_wait 1
  "$qr_sleep" 1.2
  qr_c0=$(qr_done)
  printf -- '- `segment` | 교대=0 | id=S3 | 상태=실행중 | prev=cccc\n' >> "$QR_LG"
  qr_wait $((qr_c0 + 2))
  qr_j=$(qr_first_read_from "$qr_c0")
  if [ "$qr_j" = "$qr_c0" ] || [ "$qr_j" = "$((qr_c0 + 1))" ]; then
    ok "진행 채널: 마지막 읽기 다음 초에 붙은 행은 다음 주기에 읽힌다 (주기 $qr_j, $(qr_seq))"
  else
    bad "진행 채널의 조용한 주기" "다음 초에 붙은 행을 주기 $qr_j 에 읽었다 — 붙인 뒤 첫 주기는 $qr_c0 ($(qr_seq))"
  fi
  printf -- '- `segment` | 교대=0 | id=S2 | 상태=실행중 | prev=dddd\n' > "$QR_D/inject"
  qr_wait 7
  qr_stop
  check "진행 채널: 읽은 패스 안에서 센 뒤에 붙은 행은 바로 다음 주기에 읽힌다 (강제 읽기 4주기 다음)" \
    "$(qr_seq | cut -c5-6)" "XR"
  check "진행 채널: 그 행은 한 번만 방송된다" \
    "$( { grep -c '세그먼트 S2 없음 → 실행중' "$QR_D/out" || true; } | tr -d ' ')" "1"
  check "진행 채널: 다음 초의 행도 한 번만 방송된다" \
    "$( { grep -c '세그먼트 S3 없음 → 실행중' "$QR_D/out" || true; } | tr -d ' ')" "1"

  # --- the poller ----------------------------------------------------------
  qr_fresh quiet
  qr_start checks
  qr_wait 9
  qr_stop
  check "폴러: 조용한 런은 4주기마다만 PR 을 묻는다" "$(qr_seq | cut -c1-9)" "R---R---R"

  for qr_m in work stale; do
    qr_fresh "$qr_m"
    qr_start checks
    qr_wait 4
    qr_stop
    check "폴러: watch.mode 가 ${qr_m} 이면 주기마다 PR 을 묻는다" "$(qr_seq | cut -c1-4)" "RRRR"
  done

  qr_fresh quiet
  qr_start checks
  qr_wait 1
  "$qr_sleep" 1.2
  qr_c0=$(qr_done)
  printf -- '- `segment` | 교대=0 | id=S1 | 상태=실행중 | 워크트리=%s | prev=eeee\n' "$QR_WT" >> "$QR_LG"
  qr_wait $((qr_c0 + 2))
  qr_stop
  qr_j=$(qr_first_read_from "$qr_c0")
  if [ "$qr_j" = "$qr_c0" ] || [ "$qr_j" = "$((qr_c0 + 1))" ]; then
    ok "폴러: 마지막 폴링보다 새 원장은 곧바로 폴링한다 (주기 $qr_j, $(qr_seq))"
  else
    bad "폴러의 조용한 주기" "새 원장을 주기 $qr_j 에 폴링했다 — 원장을 쓴 뒤 첫 주기는 $qr_c0 ($(qr_seq))"
  fi
  unset -f qr_fresh qr_mode_loop qr_start qr_stop qr_done qr_wait qr_seq qr_first_read_from
  rm -rf "$QR_RD"
fi

# ---------------------------------------------------------------------------
# 크래시 갈래도 1회 재시도한다 — 인접한 「공허한 성공」 갈래와 같은 패턴으로.
#
# 두 갈래는 세 줄 떨어져 있고 오래 서로 다른 재시도 의미를 가졌다: 깨끗한 종료에
# 산출물이 없는 쪽은 1회 재시도했고, 프로세스가 죽은 쪽은 0회였다. 근거는 반대
# 방향을 가리킨다 — 커밋된 원장 전수에서 크래시한 스테이지의 57.8%가 바로 다음
# 시도에서, 67.0%가 나중 시도에서 정상 완료했다. 그 재시도는 전부 실제로
# 일어났고, 사람이 알아채고 손으로 했다.
#
# 소스 문면으로 단언하는 이유는 이 자리가 세그먼트 루프 한가운데라 스테이지를
# 실제로 띄우지 않고는 구동할 수 없기 때문이며, 이 파일의 다른 갈래 단언들이
# 이미 같은 형태를 쓴다.
# ---------------------------------------------------------------------------
# 구현 팔은 리드 수정·확인 리뷰 회차에서 건너뛰는 `if` 안에 있어 갈래가 여덟 칸 들여 쓰인다.
crash_arm=$(sed -n "/^        '크래시')/,/;;/p" "$DRIVER")
if [ -n "$crash_arm" ]; then
  ok "크래시가 자기 case 갈래를 갖는다 (와일드카드에 묻히지 않는다)"
else
  bad "크래시 갈래" "'크래시') 갈래가 없다 — 와일드카드로 park 하면 재시도가 없다"
fi
if printf '%s' "$crash_arm" | grep_all_q 's4_retry "\$sid"'; then
  ok "크래시 갈래가 1회 재시도를 띄운다"
else
  bad "크래시 재시도" "크래시 갈래에 s4_retry \"\$sid\" 가 없다"
fi
if printf '%s' "$crash_arm" | grep_all_q 'predicate_implement'; then
  ok "재시도 뒤 산출물 술어로 판정한다"
else
  bad "재시도 판정" "재시도 후 predicate_implement 검사가 없다"
fi
if printf '%s' "$crash_arm" | grep_all_q '크래시 2회'; then
  ok "두 번째 실패는 구별되는 park 사유를 쓴다"
else
  bad "park 사유" "크래시 2회의 park 사유가 첫 실패와 구별되지 않는다"
fi
# 재시도는 갈래당 정확히 1회다. 갈래마다 하나씩 세고 총합도 함께 재는 이유는,
# 총합만 재면 한 갈래가 둘을 갖고 다른 갈래가 0 을 갖는 배분도 통과하기 때문이다.
# 새로 띄우는 재시도 갈래는 둘이다 — 「크래시」·「한도-형상 회수」. 둘째는 드라이버
# 자신이 신호를 보낸 스테이지의 갈래이고, 크래시 예산과 별도로 1회를 갖는다. 둘 다
# `s4_retry` 를 거치고, 그 함수가 `$sid.retry` 를 한 번 띄운다. 재시도가 텍스트나
# 거절로 끝났을 때의 계속은 그 함수 안에서만 일어난다(아래 절에서 동작으로 잰다).
# 「공허한 성공」은 스스로 스폰하지 않고 `continue_or_park` 를 거친다(아래 절).
for retry_arm in '크래시' '한도-형상 회수'; do
  # `${...}` 를 쓰는 것은 취향이 아니다 — 뒤따르는 닫는 낫표가 ASCII 가 아니라서
  # 하한 인터프리터가 그 바이트를 이름에 붙여 읽고 unbound variable 로 죽는다.
  check "재시도가 「${retry_arm}」 갈래에 정확히 1회" \
    "$( { sed -n "/^        '$retry_arm')/,/;;/p" "$DRIVER" | grep -c 's4_retry "\$sid"'; } || true)" "1"
  check "「${retry_arm}」 갈래는 계속을 직접 부르지 않는다" \
    "$( { sed -n "/^        '$retry_arm')/,/;;/p" "$DRIVER" | grep -c 'continue_or_park'; } || true)" "0"
done
check "재시도는 드라이버 전체에서 갈래 수와 같다 (전체 2회)" \
  "$(grep -c 's4_retry "\$sid"' "$DRIVER")" "2"
check "s4_retry 는 \$sid.retry 를 정확히 1회 띄운다" \
  "$( { sed -n '/^s4_retry() {/,/^}/p' "$DRIVER" | grep -c 'continue_attempt "\$sid\.retry"'; } || true)" "1"
# 한도 종료 는 제 갈래를 갖지 않고 크래시 갈래를 타서 그 1회 재시도를 공유한다.
# 위 핀들은 이 행동이 없어도 초록이라 그것을 배제하지 못하므로, 구현 팔의 case
# 주어가 읽기 사상을 거치는지를 같은 소스 문면 형태로 단언한다. 같은 사상이
# `공허한 성공` 은 그대로 두므로 그 갈래는 여전히 `continue_or_park` 로 간다.
check "구현 팔의 case 주어가 읽기 사상을 거친다 (한도 종료 가 크래시 갈래를 탄다)" \
  "$( { grep -cxF '      case "$(terminal_route_class "$class")" in' "$DRIVER" || true; } )" "1"
check "읽기 사상은 공허한 성공 을 바꾸지 않는다 (한도 종료 만 크래시로 읽는다)" \
  "$(terminal_route_class '공허한 성공'):$(terminal_route_class '한도 종료'):$(terminal_route_class '크래시')" \
  "공허한 성공:크래시:크래시"

# ---------------------------------------------------------------------------
# 텍스트로 끝난 턴의 계속 — `continue_or_park`
#
# `공허한 성공` 은 새로 다시 돌리지 않고 같은 세션을 계속 메시지로 재개한다. 새
# 프로세스는 문맥을 잃고 그 값을 다시 낸다. 트랜스크립트가 없거나 0턴이면 재개할
# 곳이 없으므로 새 프로세스 재시도 1회를 쓴다. 구현·설계·감사 세 스테이지가 한
# 헬퍼를 거치고, 계속과 재시도는 모두 자기 시도 번호의 `stage-result` 행을 쓴다.
#
# `stage_spawn` 만 스텁한다 — `dispatch_stage`·`stage_wait_all`·분류기·행 기록은
# 실물이 돈다. 스텁은 이 시도의 핀을 잡고, 재개 세션 id 와 프롬프트를 적고, 시나리오
# 대로 스트림을 쓴다.
# ---------------------------------------------------------------------------
check "구현 갈래의 공허한 성공이 continue_or_park 를 거친다" \
  "$( { sed -n "/^        '공허한 성공')/,/;;/p" "$DRIVER" | grep -c 'continue_or_park "\$sid" "\$jkey" "\$seg" S4'; } || true)" "1"
check "설계 갈래의 공허한 성공이 continue_or_park 를 거친다" \
  "$( { sed -n "/^    '공허한 성공')/,/;;/p" "$DRIVER" | grep -c 'continue_or_park S1design S1design - S1design'; } || true)" "1"
check "감사 갈래의 공허한 성공이 continue_or_park 를 거친다" \
  "$( { sed -n "/^    '공허한 성공')/,/;;/p" "$DRIVER" | grep -c 'continue_or_park S2 S2 - S2'; } || true)" "1"
# 판단 키는 그 판단을 낸 스테이지다. 맨 세그먼트나 런 범위 `-` 로 흡수하면 대기
# 판정이 그 세그먼트·런의 아무 판단에나 걸리고, 답 재부착(`<종류>:<세그먼트>:`
# 꼴만 고른다)은 그 판단을 영영 고르지 못한다.
check "구현 스테이지의 흡수기는 판단 키로 흡수한다 (맨 세그먼트가 아니다)" \
  "$(grep -c 'absorb_stage_judgment "\$sid" "\$jkey"' "$DRIVER")" "1"
check "설계·감사 스테이지의 흡수기는 런 범위 - 를 넘기지 않는다" \
  "$(grep -cE 'absorb_stage_judgment (S1design|S2) - ' "$DRIVER" || true)" "0"
check "설계·감사 스테이지의 흡수기는 자기 이름으로 흡수한다" \
  "$(grep -cE 'absorb_stage_judgment (S1design S1design|S2 S2) ' "$DRIVER")" "2"
check "계속 시도의 흡수기는 판단 키로 흡수한다 (행 세그먼트가 아니다)" \
  "$(sed -n '/^continue_attempt() {/,/^}/p' "$DRIVER" | grep -c 'absorb_stage_judgment "\$did" "\$jkey"')" "1"
check "답을 재부착하는 사이클은 질문한 스테이지의 키를 유지한다" \
  "$(grep -c 'jkey="\$aj_stage"' "$DRIVER")" "1"
# 재개는 최초 기동과 같은 합성 경로를 탄다 — 시도 하나를 띄우는 곳은
# `dispatch_stage`(→ `stage_spawn`) 하나뿐이고, 재개는 STAGE_RESUME 로만 갈린다.
check "계속 시도는 dispatch_stage 로만 띄운다 (재개 전용 기동 경로가 없다)" \
  "$(sed -n '/^continue_attempt() {/,/^}/p' "$DRIVER" | grep -c 'dispatch_stage "\$did" "\$cwd" "\$prompt"')" "1"
check "계속 헬퍼 안에 CLI 직접 호출이 없다" \
  "$(sed -n '/^continue_or_park() {/,/^}/p;/^continue_attempt() {/,/^}/p' "$DRIVER" | grep -c 'CLI_BIN\|stage-wrapper')" "0"

CONT="$WORK/continue"; mkdir -p "$CONT"
# cont_case <라벨> <모드> <앞선 계속 수> — 모드: hollow(끝까지 산출물 없음) ·
# done1(첫 계속에서 산출) · notr(트랜스크립트 없음) · zero(0턴) · judg(이 파견
# id 로 대기 판단) · diedwork/died(첫 계속이 산출한 뒤/산출 없이 0 이 아닌 코드로
# 죽음) · notrdiedwork/notrdied(트랜스크립트가 없어 띄운 새 프로세스 재시도가 같은
# 모양으로 죽음). 환경으로 파견 id(CONT_DID, 기본 S4:sg:1)·행 세그먼트
# (CONT_RSEG, 기본 sg)·행 종류(CONT_RKIND, 기본 S4)와, 다른 스테이지가 낸 대기
# 판단의 `막는 세그먼트` 목록(CONT_OPEN, 공백 구분)을 사례마다 준다. 판단 키는
# 드라이버 호출부와 같이 파견 id 다.
cont_case() {
  local d="$CONT/$1" mode="$2" spent="${3:-0}"
  local did="${CONT_DID:-S4:sg:1}" rseg="${CONT_RSEG:-sg}" rkind="${CONT_RKIND:-S4}" k n=0
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/cfg/projects/p"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
    DOC_KEY="docs/x.md"
    : > "$LEDGER"
    CONT_SID="11111111-2222-3333-4444-555555555555"
    resolve_account() { printf '%s' "$d/cfg"; }
    stage_parent_id() { printf 'parent'; }
    absorb_stage_judgment() { :; }
    log() { :; }
    stage_spawn() {
      local s="$1" att turns
      att=$(stage_pin_attempt "$s")
      printf '%s\t%s\t%s\n' "$s" "${STAGE_RESUME:-}" "$3" >> "$d/spawned"
      turns=7; [ "$mode" = "zero" ] && turns=0
      # 실물 스폰이 남기는 것 — `.window` 셋째 줄의 effort 와 init 프레임의 모델.
      printf '300000\nmain\nmedium\n' > "$RUN_DIR/$s.window"
      if [ "$mode" = "plan" ]; then
        # 프로세스 A 의 실물 형상 — 계획 다이제스트를 산문 종단 문면에 싣는다.
        printf '{"type":"system","subtype":"init","model":"claude-opus-5-5[1m]","session_id":"%s"}\n{"type":"result","num_turns":%s,"result":"계획 방출\\n**plan_sha256**: %s\\n"}\n' \
          "$CONT_SID" "$turns" "$CONT_PSHA" > "$(stage_log_path "$s")"
      else
        printf '{"type":"system","subtype":"init","model":"claude-opus-5-5[1m]","session_id":"%s"}\n{"type":"result","num_turns":%s}\n' \
          "$CONT_SID" "$turns" > "$(stage_log_path "$s")"
      fi
      # CONT_ERR — 마지막 결과 줄 앞에 오류 결과 이벤트 하나를 둔다. same 은 요청 id·
      # uuid·시각만 시도마다 다른 한 문면이고, diff 는 시도마다 문면이 다르다.
      if [ -n "${CONT_ERR:-}" ]; then
        local host=api.example
        [ "$CONT_ERR" = "diff" ] && host="api$att.example"
        { printf '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"API Error: getaddrinfo ENOTFOUND %s (req_A%sb 0000000%s-1111-2222-3333-444444444444 2026-10-14T0%s:00:00.000Z)"}\n' \
            "$host" "$att" "$att" "$att"
          cat "$(stage_log_path "$s")"; } > "$d/err.tmp"
        mv "$d/err.tmp" "$(stage_log_path "$s")"
      fi
      [ "$mode" = "done1" ] && [ -n "${STAGE_RESUME:-}" ] && : > "$d/artifact"
      # died 계열 — 첫 시도 뒤의 시도(계속이든 새 프로세스 재시도든)가 0 이 아닌
      # 코드로 죽는다. *diedwork 는 그 전에 커밋했다.
      if [ "$3" != "/cc-cmds:implement-unattended 원래 프롬프트" ]; then
        case "$mode" in
          *died|*diedwork)
            printf '{"type":"system","subtype":"init","model":"claude-opus-5-5[1m]","session_id":"%s"}\n{"type":"result","num_turns":%s,"stop_reason":"end_turn"}\n' \
              "$CONT_SID" "$turns" > "$(stage_log_path "$s")"
            case "$mode" in *diedwork) : > "$d/artifact" ;; esac
            printf '1' > "$RUN_DIR/$s.rc"; return 0 ;;
        esac
      fi
      printf '0' > "$RUN_DIR/$s.rc"
      return 0
    }
    cont_pred() { [ -f "$d/artifact" ]; }
    case "$mode" in notr*) : ;; *) : > "$d/cfg/projects/p/$CONT_SID.jsonl" ;; esac
    if [ "$mode" = "judg" ]; then
      printf -- '- `승인` | 승인 id=J-1 | 상태=대기 | 절단점=판단 | 막는 세그먼트=%s\n' "$did" >> "$LEDGER"
    fi
    for k in ${CONT_OPEN:-}; do
      n=$((n + 1))
      printf -- '- `승인` | 승인 id=J-o%s | 상태=대기 | 절단점=판단 | 막는 세그먼트=%s\n' "$n" "$k" >> "$LEDGER"
    done
    # 첫 시도 — 호출자가 하는 일을 그대로 한다.
    stage_spawn "$did" "$d" "/cc-cmds:implement-unattended 원래 프롬프트"
    local cls0; cls0=$(classify_termination "$did" 0 1)
    ledger_row 'stage-result' "세그먼트=$rseg" "스테이지=$rkind" "파견 id=$did" "종료 코드=0" \
      "아티팩트 술어 결과=1" "실행 버전=$(stage_attempt_pinned "$did")" \
      "종단 부류=$cls0" ${CONT_ERR:+"실패 서명=$(row_signature "$did" implement "$cls0" "$d" -)"}
    [ "$spent" = "0" ] || { mkdir -p "$RUN_DIR/continue"; printf '%s\n' "$spent" > "$(continue_counter_file "$did")"; }
    : > "$d/spawned"
    if continue_or_park "$did" "$did" "$rseg" "$rkind" "$d" "/cc-cmds:implement-unattended 재시도 프롬프트" \
         "세그먼트 브랜치에 새 커밋도 정지 기록도 없다" home -- cont_pred; then
      printf 'rc=0\n'
    else
      printf 'rc=1\nblocked=%s\nreason=%s\n' "$CONTINUE_BLOCKED" "$CONTINUE_PARK_REASON"
    fi
    if segment_process_b "$rseg"; then printf 'procb=1\n'; else printf 'procb=0\n'; fi
  ) > "$d/out" 2>/dev/null
}
cont_field() { sed -n "s/^$2=//p" "$CONT/$1/out" | tail -1; }
cont_spawns() { grep -c . "$CONT/$1/spawned" 2>/dev/null || true; }
cont_rows() { grep -F '`stage-result`' "$CONT/$1/ledger.md" | tr '|' '\n' | sed -n 's/^ *실행 버전=//p' | sed 's/[[:space:]]*$//' | tr '\n' ' '; }

check "계속 메시지가 충족되지 않은 술어를 이름으로 댄다" \
  "$(continue_message '동결된 설계 문서도 정지 기록도 없다' | grep -c '동결된 설계 문서도 정지 기록도 없다')" "1"
check "계속 메시지는 스테이지 프롬프트(슬래시 명령)를 싣지 않는다" \
  "$(continue_message 'x' | grep -c '/cc-cmds:')" "0"
check "계속 메시지가 종단 집합을 닫는다 (산출물 · 정지 기록 · 판단 표지)" \
  "$(continue_message 'x' | grep -c '산출물을 쓴다, 정지 기록을 쓴다, 판단 표지를 게이트에 낸다')" "1"

printf '{"type":"result","num_turns":85}\n{"type":"assistant"}\n{"type":"result","num_turns":6}\n' > "$CONT/nt.json"
check "num_turns 는 마지막 result 줄에서 읽는다 (단조가 아니다)" "$(stream_last_num_turns "$CONT/nt.json")" "6"
check "result 줄이 없으면 num_turns 는 빈 값이다" "$(stream_last_num_turns "$CONT/none.json")" ""

cont_case hollow hollow
check "산출물 없는 공허한 성공은 같은 세션을 두 번 재개한 뒤 park 한다" \
  "$(cont_field hollow rc)/$(cont_spawns hollow)" "1/2"
check "재개는 직전 행의 세션 id 로 붙는다" \
  "$(cut -f2 "$CONT/hollow/spawned" | sort -u)" "11111111-2222-3333-4444-555555555555"
check "재개 프롬프트는 계속 메시지다 — 스테이지 프롬프트를 다시 싣지 않는다" \
  "$(cut -f3 "$CONT/hollow/spawned" | grep -c '^이 스테이지의 턴이 끝났지만 산출물 술어가 충족되지 않았다: 세그먼트 브랜치에 새 커밋도 정지 기록도 없다')" "2"
# `cut -c` 는 바이트로 자르는 구현이 있어 한글 접두를 비교하지 못한다 — 접두는 grep 으로 잰다.
check "계속 소진은 구별되는 park 사유다" "$(cont_field hollow reason | grep -c '^계속 소진 — ' || true)" "1"
check "계속 시도마다 새 시도 번호의 stage-result 행이 하나씩 쓰인다 (실행 버전 = 시도 번호)" \
  "$(cont_rows hollow)" "1 2 3 "
if grep -F '| `공허한 성공` |' "$repo_root/plugins/cc-cmds/skills/_common/pipeline-sidecar.md" | grep_all_q -F '`계속 소진`'; then
  ok "계약 5.2 표의 공허한 성공 행이 드라이버와 같은 park 사유를 적는다"
else
  bad "계약·드라이버 일치" "5.2 표 공허한 성공 행에 「계속 소진」이 없다"
fi
# 계속은 재개 기동이다 — 그 행도 첫 시도의 행처럼 그 시도의 effort 와 서빙 모델을 싣는다.
check "계속 시도의 stage-result 행이 effort 와 서빙 모델을 싣는다" \
  "$(grep -F '`stage-result`' "$CONT/hollow/ledger.md" | grep -F '실행 버전=2 ' | grep -cF '| effort=medium | 서빙 모델=claude-opus-5-5 |' || true)" "1"
check "계속 계수기가 디스크에 남는다 (드라이버 재시작을 넘긴다)" \
  "$(cat "$CONT/hollow/run/continue/S4:sg:1" 2>/dev/null)" "2"

# 같은 실패 사유. 시도마다 오류 결과 이벤트가 하나씩 있고, 그 문면이 요청 id·uuid·시각만
# 다르면 서명이 같아 계속 사슬이 한 번 뒤 멈춘다. 문면이 다르면 지금 횟수대로 두 번,
# 오류 이벤트가 없어 원인이 `-` 인 hollow 도 두 번이다(위).
CONT_ERR=same cont_case sigsame hollow
CONT_ERR=diff cont_case sigdiff hollow
check "서명이 같은 공허한 성공은 계속 한 번 뒤 park 한다" \
  "$(cont_field sigsame rc)/$(cont_spawns sigsame)" "1/1"
check "그 park 사유는 계속 소진 — 같은 실패 사유 와 서명이다" \
  "$(cont_field sigsame reason | grep -c '^계속 소진 — 같은 실패 사유: 직전 시도와 실패 서명이 같다 (implement/공허한 성공/[0-9a-f]\{12\}/-)$' || true)" "1"
check "서명이 다른 공허한 성공은 지금 횟수대로 두 번 계속한다" \
  "$(cont_field sigdiff rc)/$(cont_spawns sigdiff)" "1/2"
check "서명이 다르면 park 사유는 횟수 소진이다" \
  "$(cont_field sigdiff reason | grep -c '같은 실패 사유' || true)" "0"
check "원인이 - 인 hollow 의 park 사유는 횟수 소진이다" \
  "$(cont_field hollow reason | grep -c '같은 실패 사유' || true)" "0"

# 실패 서명 헬퍼 자체. 원인은 마지막 is_error 결과 이벤트에서 고르고, 요청 id·uuid·ISO
# 시각을 지운 문면을 해시한다. 한도 봉투는 `-`, 공허한 성공은 정렬한 잔여 표제의 해시다.
SIGD="$WORK/sig"; mkdir -p "$SIGD"
sig_err() {  # sig_err <파일> <문면> — 오류 결과 이벤트 하나와 마지막 결과 줄
  printf '{"type":"result","is_error":true,"result":"%s"}\n{"type":"result","num_turns":3}\n' "$2" > "$1"
}
sig_err "$SIGD/a5" 'API Error: getaddrinfo ENOTFOUND api.anthropic.com req_011CA5 at 2026-10-11T01:02:03.456Z'
sig_err "$SIGD/c24" 'API Error: getaddrinfo ENOTFOUND api.anthropic.com req_011CC24x at 2026-10-12T23:59:59Z'
sig_err "$SIGD/other" 'API Error: socket hang up req_011CA5 at 2026-10-11T01:02:03.456Z'
sig_err "$SIGD/uuid1" 'tool failed 0f8fad5b-d9cb-469f-a165-70867728950e'
sig_err "$SIGD/uuid2" 'tool failed 7c9e6679-7425-40de-944b-e07fc1f90ae7'
printf '{"type":"result","is_error":true,"result":"앞 오류"}\n{"type":"result","is_error":true,"api_error_status":429,"result":"limit"}\n' > "$SIGD/b15"
printf '{"type":"result","is_error":true,"result":"앞 오류"}\n{"type":"result","is_error":true,"error":"usage_limit_reached"}\n' > "$SIGD/ulr"
printf '{"type":"result","is_error":true,"result":"앞 오류"}\n{"type":"result","is_error":true,"result":"뒤 오류"}\n' > "$SIGD/two"
sig_err "$SIGD/back" '뒤 오류'
printf '{"type":"result","num_turns":3}\n' > "$SIGD/clean"
sigc() { failure_signature implement 크래시 "$1" abc1234 | cut -d/ -f3; }
check "같은 오류 문면은 요청 id·시각이 달라도 원인이 같다" \
  "$( [ "$(sigc "$SIGD/a5")" = "$(sigc "$SIGD/c24")" ] && printf same || printf diff)" "same"
check "uuid 만 다른 문면도 원인이 같다" \
  "$( [ "$(sigc "$SIGD/uuid1")" = "$(sigc "$SIGD/uuid2")" ] && printf same || printf diff)" "same"
check "다른 오류 문면은 원인이 다르다" \
  "$( [ "$(sigc "$SIGD/a5")" = "$(sigc "$SIGD/other")" ] && printf same || printf diff)" "diff"
check "원인은 마지막 is_error 이벤트에서 고른다" \
  "$( [ "$(sigc "$SIGD/two")" = "$(sigc "$SIGD/back")" ] && printf same || printf diff)" "same"
check "429·usage_limit_reached 봉투와 오류 없는 스트림·없는 스트림의 원인은 - 다" \
  "$(sigc "$SIGD/b15")/$(sigc "$SIGD/ulr")/$(sigc "$SIGD/clean")/$(sigc -)" "-/-/-/-"
check "원인은 sha256 앞 12자다" "$(sigc "$SIGD/a5" | grep -cE '^[0-9a-f]{12}$')" "1"
check "공허한 성공의 원인은 잔여 표제를 정렬한 해시라 순서에 상관없다" \
  "$( [ "$(failure_signature implement '공허한 성공' - - "$(printf 'R2\nR1')")" = "$(failure_signature implement '공허한 성공' - - "$(printf 'R1\nR2')")" ] && printf same || printf diff)" "same"
check "빈 잔여 표제의 공허한 성공은 원인 - 다 (둘을 같은 사유로 묶지 않는다)" \
  "$(failure_signature implement '공허한 성공' "$SIGD/clean" -)" "implement/공허한 성공/-/-"
check "승인 id 단서는 그대로 원인이다" "$(failure_signature implement 크래시 "$SIGD/a5" abc1234 J-7)" "implement/크래시/J-7/abc1234"
check "같은 사유는 네 부분이 같고 원인이 - 가 아닐 때만이다" \
  "$(same_failure_reason a/b/c/d a/b/c/d && printf 1 || printf 0)$(same_failure_reason a/b/-/d a/b/-/d && printf 1 || printf 0)$(same_failure_reason a/b/c/d a/b/c/e && printf 1 || printf 0)$(same_failure_reason '' '' && printf 1 || printf 0)" "1000"
printf '보고서\n' > "$SIGD/report.md"
check "리뷰의 진척은 리포트의 sha256 앞 12자다" \
  "$(stage_progress_of review - "$SIGD/report.md")" "$(shasum -a 256 < "$SIGD/report.md" | cut -c1-12)"
check "진척을 잴 것이 없으면 - 다" "$(stage_progress_of implement "$SIGD/none" -)/$(stage_progress_of review - -)/$(stage_progress_of apply - -)" "-/-/-"
# 행 크기 — 가장 긴 종류·부류와 64자 단서를 실은 서명이 드라이버의 구현 행 최악 틀에 든다.
sigw=$(failure_signature reconverge '한도-형상 회수' - 0123456789ab "$(printf 'x%.0s' $(seq 1 80))")
sigrow="- \`stage-result\` | 교대=999 | 세그먼트=S12 | 스테이지=S4 | 파견 id=S4:S12:10.retry | 종료 코드=1 | 아티팩트 술어 결과=1 | 실행 버전=10 | 세션 id=0f8fad5b-d9cb-469f-a165-70867728950e | 부모=7c9e6679-7425-40de-944b-e07fc1f90ae7 | 압축 창=1000000 | 레인=/Users/someone-long/.claude-account-b | 계정=account-b | 기록자=드라이버 | effort=xhigh | 서빙 모델=claude-opus-5-5 | plan_sha256=$(printf '%064d' 0) | 종단 부류=한도-형상 회수 | 실패 서명=$sigw"
check "64자를 넘는 단서는 64자로 잘린다" "$(printf '%s' "$sigw" | cut -d/ -f3 | awk '{ print length($0) }')" "64"
check "가장 긴 서명을 실은 구현 행이 행 크기 상한 안에 든다" \
  "$( [ "$(run_row_bytes_of_body "$sigrow")" -le "$RUN_ROW_MAX" ] && printf in || printf over)" "in"

# 답한 판단의 재부착. 같은 승인으로 붙인 두 시도가 같은 서명으로 끝났으면 그 승인을 다시
# 붙이지 않는다 — 원장의 마지막 두 S4 행이 원인 자리에 그 승인 id 를 싣는다.
sig_rows() {  # sig_rows <서명…> — 그 서명들을 실은 S4 행의 원장에서 same_failure_rows
  (
    RUN_DIR="$SIGD/run"; LEDGER="$SIGD/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=sigrun
    rm -rf "$RUN_DIR"; mkdir -p "$RUN_DIR"; : > "$LEDGER"
    local s n=0
    for s in "$@"; do
      n=$((n + 1))
      ledger_row 'stage-result' 세그먼트=sg 스테이지=S4 "파견 id=S4:sg:$n" '종료 코드=1' \
        '아티팩트 술어 결과=1' "실행 버전=$n" '종단 부류=크래시' "실패 서명=$s" >/dev/null 2>&1
    done
    same_failure_rows '| 세그먼트=sg |' '| 스테이지=S4 |' && printf '|0' || printf '|1'
  )
}
check "같은 승인으로 같은 서명에 끝난 두 S4 행은 같은 사유로 읽힌다" \
  "$(sig_rows implement/크래시/J-7/abc1234 implement/크래시/J-7/abc1234)" "implement/크래시/J-7/abc1234|0"
check "진척이 다르거나 원인이 - 면 같은 사유가 아니다" \
  "$(sig_rows implement/크래시/J-7/abc1234 implement/크래시/J-7/def5678)/$(sig_rows implement/크래시/-/abc1234 implement/크래시/-/abc1234)" "|1/|1"
check "재부착 자리는 같은 사유의 원인이 그 승인 id 일 때 재부착 상한 검사 전에 평범한 디스패치로 떨어진다" \
  "$(sed -n '/^segment_cycle() {/,/^}/p' "$DRIVER" | awk '
      /aj_sig=\$\(same_failure_rows "\| 세그먼트=\$seg \|" "\| 스테이지=S4 \|"\)/ { s = NR }
      s && /\[ "\$aj_cause" = "\$aj_id" \]/ && !c { c = NR }
      c && /aj=""/ && !z { z = NR }
      z && /redispatch_spend "\$aj_id" S4/ && !r { r = NR }
      END { print (s && c > s && z > c && r > z) ? "순서" : "어긋남" }')" "순서"

# 프로세스 B 는 구동기 자신의 S4 행으로 열린다. 계속 시도가 쓰는 실제 행이 스테이지가
# 방출한 계획 다이제스트를 싣고, 그 행이 선 뒤의 다음 시도는 프로세스 B 로 판정된다.
# 다이제스트를 싣지 않는 다른 스테이지 종류의 행으로는 열리지 않는다.
CONT_PSHA=$(printf '%064d' 7)
cont_case planA plan
check "구동기 계속 시도의 S4 행이 방출된 plan_sha256 을 싣는다" \
  "$(grep -F '`stage-result`' "$CONT/planA/ledger.md" | grep -F '실행 버전=2 ' | grep -cF "| plan_sha256=$CONT_PSHA |" || true)" "1"
check "그 행이 선 뒤의 다음 시도는 프로세스 B 다" "$(cont_field planA procb)" "1"
check "다이제스트 없는 계속 행만으로는 프로세스 B 가 아니다" "$(cont_field hollow procb)" "0"
# 구동기 재수렴이 문서를 고친 뒤의 계획은 무효다 — 실제 재수렴 행 기록기가 쓴 행이
# 그 뒤의 다음 시도를 프로세스 A 로 돌리고, 그 뒤에 다이제스트를 실은 S4 행이 서야
# 다시 프로세스 B 다. 같은 원장 위에서 앞뒤를 함께 단언한다.
check "구동기 재수렴 행 뒤의 다음 시도는 프로세스 A, 새 계획 행 뒤에는 다시 B 다" \
  "$( ( RUN_DIR="$CONT/planA/run"; LEDGER="$CONT/planA/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
        stage_parent_id() { printf 'parent'; }; absorb_stage_judgment() { :; }
        rsid="S1':sg:1:plugins-x.md"; printf '0' > "$RUN_DIR/$rsid.rc"
        segment_process_b sg && printf B || printf A
        reconverge_row sg "$rsid"
        segment_process_b sg && printf B || printf A
        ledger_row 'stage-result' '세그먼트=sg' '스테이지=S4' '파견 id=S4:sg:2' "plan_sha256=$CONT_PSHA" '종단 부류=정상 완료'
        segment_process_b sg && printf B || printf A
        grep -F '`stage-result`' "$LEDGER" | grep -F "| 스테이지=S1' |" | grep -cF '| 종류=reconverge |' ) 2>/dev/null )" "BAB1"
check "다른 세그먼트의 재수렴 행은 이 세그먼트의 계획을 무효로 하지 않는다" \
  "$( ( RUN_DIR="$CONT/planA/run"; LEDGER="$CONT/planA/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
        stage_parent_id() { printf 'parent'; }; absorb_stage_judgment() { :; }
        reconverge_row other "S1':other:1:plugins-x.md"
        segment_process_b sg && printf B || printf A ) 2>/dev/null )" "B"
CONT_RKIND=S5 cont_case planS5 plan
check "S4 가 아닌 행은 다이제스트를 싣지 않는다" \
  "$(grep -cF 'plan_sha256=' "$CONT/planS5/ledger.md" || true)/$(cont_field planS5 procb)" "0/0"
check "스트림에 줄이 없으면 계획 파일의 해시로 물러선다" \
  "$( ( RUN_DIR="$CONT/planA/run"; printf 'x\n' > "$RUN_DIR/sgf.plan.md"
        stage_plan_sha256 "$CONT/none.json" sgf ) )" "$(printf 'x\n' | shasum -a 256 | cut -d' ' -f1)"
check "줄도 파일도 없으면 빈 값이다" "$(stage_plan_sha256 "$CONT/none.json" nosuchseg)" ""
# 재수렴 행은 계획 파일도 무효로 한다. 파일이 남으면 새 계획을 내기 전에 크래시한
# 프로세스 A 의 행이 파일 폴백으로 옛 다이제스트를 싣고, 다음 시도가 무효화된 계획
# 위에서 프로세스 B 로 입장한다. 실제 재수렴 행 기록기 뒤에 다이제스트 없는 스트림의
# 행을 실제 행 구성 그대로 쓰고, 그 행에 다이제스트가 없고 판정이 A 인지 본다.
check "재수렴 행 뒤의 다이제스트 없는 시도는 옛 계획 파일의 해시를 싣지 않고 프로세스 A 로 남는다" \
  "$( ( d="$CONT/voidplan"; rm -rf "$d"; mkdir -p "$d/run"
        RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun; : > "$LEDGER"
        stage_parent_id() { printf 'parent'; }; absorb_stage_judgment() { :; }
        printf '옛 계획\n' > "$RUN_DIR/sv.plan.md"
        ledger_row 'stage-result' '세그먼트=sv' '스테이지=S4' '파견 id=S4:sv:1' \
          "plan_sha256=$(shasum -a 256 "$RUN_DIR/sv.plan.md" | cut -d' ' -f1)" '종단 부류=정상 완료'
        rsid="S1':sv:1:plugins-x.md"; printf '0' > "$RUN_DIR/$rsid.rc"
        reconverge_row sv "$rsid"
        psha=$(stage_plan_sha256 "$CONT/none.json" sv)
        ledger_row 'stage-result' '세그먼트=sv' '스테이지=S4' '파견 id=S4:sv:2' ${psha:+"plan_sha256=$psha"} '종단 부류=크래시'
        printf '%s/' "${psha:-빈값}"
        segment_process_b sv && printf B || printf A
        printf '/%s' "$(ls "$RUN_DIR" | grep -c '^sv\.plan\.md\.void-' || true)" ) 2>/dev/null )" "빈값/A/1"
check "게이트의 행 기록기도 재수렴 행 뒤에 계획 파일을 무효로 한다" \
  "$(sed -n '/^gate_record_stage_outcome() {/,/^}/p' "$repo_root/plugins/cc-cmds/orchestrator/gate.sh" \
     | grep -c '\[ "\$kind" != "reconverge" \] || void_segment_plan "\$rowseg"' || true)" "1"

# 구동기 사이클 1에서 프로세스 B 는 프로세스 A 의 계속으로 들어간다. 그 계속이 커밋은
# 하되 자기 몫 결과 줄을 빠뜨리면, 다음 계속 메시지는 빠진 표제를 축자로 대고, 상한의
# 원인은 첫 시도(프로세스 A, 늘 빈 목록)가 아니라 마지막 시도의 목록에서 나온다. 첫
# 행은 스테이지가 방출한 다이제스트를 실은 실제 계획 행이고, 계속은 실제
# `predicate_implement_share` 로 판정된다 — git 사다리와 잔여 몫 판독만 스텁한다.
# 스텁 스트림은 질문 도구 이름을 담은 파일을 읽은 tool_result 를 지닌다. 그 이름에
# 결정 지점 탐지기가 발화하면 첫 계속에서 `산출물 없는 정지` 로 멈춰 상한에 닿지 않는다.
missb_case() {
  local d="$CONT/missb" did="S4:mb:1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/cfg/projects/p"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
    DOC_KEY="docs/x.md"; DOC="$d/doc.md"
    : > "$LEDGER"
    MB_SID="99999999-2222-3333-4444-555555555555"
    resolve_account() { printf '%s' "$d/cfg"; }
    stage_parent_id() { printf 'parent'; }
    absorb_stage_judgment() { :; }
    log() { :; }
    predicate_implement() { [ -f "$d/commit" ]; }
    residual_share_missing() { printf '### R5. 빠진 항목\n'; }
    stage_spawn() {
      local s="$1" att
      att=$(stage_pin_attempt "$s")
      printf '%s\t%s\t%s\n' "$s" "${STAGE_RESUME:-}" "$3" >> "$d/spawned"
      printf '300000\nmain\nmedium\n' > "$RUN_DIR/$s.window"
      if [ -z "${STAGE_RESUME:-}" ]; then
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n%s\n{"type":"result","num_turns":7,"result":"계획 방출\\n**plan_sha256**: %s\\n"}\n' \
          "$MB_SID" "$DP_READ" "$CONT_PSHA" > "$(stage_log_path "$s")"
      else
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n%s\n{"type":"result","num_turns":7}\n' \
          "$MB_SID" "$DP_READ" > "$(stage_log_path "$s")"
        : > "$d/commit"
      fi
      printf '0' > "$RUN_DIR/$s.rc"
      return 0
    }
    : > "$d/cfg/projects/p/$MB_SID.jsonl"
    stage_spawn "$did" "$d" "/cc-cmds:implement-unattended 원래 프롬프트"
    psha=$(stage_plan_sha256 "$(stage_log_path "$did")" mb)
    ledger_row 'stage-result' "세그먼트=mb" "스테이지=S4" "파견 id=$did" "종료 코드=0" \
      "아티팩트 술어 결과=1" "실행 버전=$(stage_attempt_pinned "$did")" \
      ${psha:+"plan_sha256=$psha"} "종단 부류=$(classify_termination "$did" 0 1)"
    : > "$d/spawned"
    CONTINUE_MISSING=""
    if continue_or_park "$did" "$did" mb S4 "$d" "/cc-cmds:implement-unattended 재시도 프롬프트" \
         "세그먼트 브랜치에 새 커밋도 정지 기록도 없다" home -- predicate_implement_share mb pre mb; then
      printf 'rc=0\n'
    else
      printf 'rc=1\n'
    fi
    printf 'missing=%s\n' "$CONTINUE_MISSING"
  ) > "$d/out" 2>/dev/null
}
missb_case
check "프로세스 A 계속 뒤 결과 줄이 빠진 프로세스 B 는 상한에서 멈추고 마지막 시도의 빠진 표제를 남긴다" \
  "$(cont_field missb rc)/$(cont_spawns missb)/$(cont_field missb missing)" "1/2/### R5. 빠진 항목"
check "첫 계속(프로세스 B 진입)은 호출자의 문면을 받는다" \
  "$(sed -n '1p' "$CONT/missb/spawned" | cut -f3 | grep -c '충족되지 않았다: 세그먼트 브랜치에 새 커밋도 정지 기록도 없다' || true)" "1"
check "그 뒤의 계속 메시지는 프로세스 B 가 빠뜨린 표제를 축자로 댄다" \
  "$(sed -n '2p' "$CONT/missb/spawned" | cut -f3 | grep -c '「### R5. 빠진 항목」' || true)" "1"

# 닫히지 않은 결정에 닿은 프로세스 A 는 계속에서 커밋해도 완료가 아니다. 계속 시도의
# 행은 계획 파일의 대체 해시까지 버리고, 다음 계속 메시지는 CONTINUE_UNCLOSED 를 거쳐
# 미결 표제를 축자로 싣는다. git 사다리만 스텁한다.
unclb_case() {
  local d="$CONT/unclb" did="S4:A:1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/cfg/projects/p"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
    DOC_KEY="docs/x.md"; DOC="$UCD/five.md"
    : > "$LEDGER"
    UB_SID="99999999-2222-3333-4444-666666666666"
    resolve_account() { printf '%s' "$d/cfg"; }
    stage_parent_id() { printf 'parent'; }
    absorb_stage_judgment() { :; }
    log() { :; }
    predicate_implement() { [ -f "$d/commit" ]; }
    stage_spawn() {
      local s="$1" att
      att=$(stage_pin_attempt "$s")
      printf '%s\t%s\t%s\n' "$s" "${STAGE_RESUME:-}" "$3" >> "$d/spawned"
      printf '300000\nmain\nmedium\n' > "$RUN_DIR/$s.window"
      printf '{"type":"system","subtype":"init","session_id":"%s"}\n%s\n{"type":"result","num_turns":7}\n' \
        "$UB_SID" "$DP_READ" > "$(stage_log_path "$s")"
      printf 'plan\n' > "$RUN_DIR/A.plan.md"
      : > "$d/commit"
      printf '0' > "$RUN_DIR/$s.rc"
      return 0
    }
    : > "$d/cfg/projects/p/$UB_SID.jsonl"
    stage_spawn "$did" "$d" "/cc-cmds:implement-unattended 원래 프롬프트"
    ledger_row 'stage-result' "세그먼트=A" "스테이지=S4" "파견 id=$did" "종료 코드=0" \
      "아티팩트 술어 결과=1" "실행 버전=$(stage_attempt_pinned "$did")" "종단 부류=공허한 성공"
    : > "$d/spawned"
    CONTINUE_MISSING=""; CONTINUE_UNCLOSED=""
    if continue_or_park "$did" "$did" A S4 "$d" "/cc-cmds:implement-unattended 재시도 프롬프트" \
         "$(unclosed_unmet_message "$(unresolved_closure_pending "$DOC" A)")" home -- predicate_implement_share A pre A; then
      printf 'rc=0\n'
    else
      printf 'rc=1\n'
    fi
    printf 'unclosed=%s\n' "${CONTINUE_UNCLOSED%%$'\n'*}"
    printf 'psha=%s\n' "$(grep -c 'plan_sha256=' "$LEDGER" || true)"
    printf 'plan=%s\n' "$(ls "$RUN_DIR" | grep -c '^A\.plan\.md$' || true)"
  ) > "$d/out" 2>/dev/null
}
unclb_case
check "미결에 닿은 프로세스 A 의 계속은 커밋해도 완료가 아니고 plan_sha256 을 남기지 않는다" \
  "$(cont_field unclb rc)/$(cont_field unclb unclosed)/$(cont_field unclb psha)/$(cont_field unclb plan)" \
  "1/### 미결 1. A 에 닿는 결정/0/0"
check "미결에 닿은 계속 메시지는 CONTINUE_UNCLOSED 의 표제를 축자로 싣는다" \
  "$(sed -n '2p' "$CONT/unclb/spawned" | cut -f3 | grep -c '닫히지 않은 결정 항목이 있어 계획을 받을 수 없다 — 「### 미결 1. A 에 닿는 결정」' || true)" "1"
check "S4 의 상한 원인은 마지막 시도의 빠진 목록으로 막힘을 고른다 (s4_park_unfinished 한 곳)" \
  "$(grep -c '\[ -z "\$CONTINUE_MISSING" \] || \[ "\$CONTINUE_CLASS" = "의도된 park" \]' "$DRIVER" || true)" "1"
check "S4 의 네 갈래(계속·거절·크래시·한도-형상 회수)가 모두 같은 park 원인 선택을 쓴다" \
  "$( { sed -n '/^segment_cycle() {/,/^}/p' "$DRIVER" | grep -c 's4_park_unfinished "\$seg"; return 1'; } || true)" "4"
check "S4 의 상한 원인이 첫 시도의 \$missing 을 보지 않는다" \
  "$(grep -c '\[ -z "\$missing" \] || \[ "\$CONTINUE_CLASS"' "$DRIVER" || true)" "0"

# 문서를 고치지 않은 재수렴 뒤에도 재수렴 행은 계획을 무효로 하므로, 다음 사이클의
# S4 는 커밋하지 않는 프로세스 A 다. 그 시도는 세그먼트 시작 HEAD 가 아니라 자기
# 디스패치 HEAD 로 판정되어야 앞 사이클의 커밋을 제 것으로 읽지 않는다. 실제 git
# 저장소와 실제 재수렴 행 기록기·`predicate_implement`·`classify_termination` 위에서,
# 앞 사이클 커밋이 선 브랜치의 사이클 2 프로세스 A 가 `정상 완료` 가 아니라
# `공허한 성공` 임을 단언한다. 옛 판정 기준(세그먼트 시작 HEAD)으로는 같은 시도가
# `정상 완료` 로 읽힌다는 것도 함께 재어, 이 단언이 그 차이를 실제로 가르는지 본다.
attbase_case() {
  local d="$CONT/attbase"
  rm -rf "$d"; mkdir -p "$d/repo" "$d/run/halt"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun; : > "$LEDGER"
    stage_parent_id() { printf 'parent'; }; absorb_stage_judgment() { :; }
    seg_root() { printf '%s' "$d/repo"; }; seg_slug() { printf 'o/r'; }
    authorized() { return 1; }
    cd "$d/repo" || exit 1
    git init -q . && git checkout -q -b seg/ab
    git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m c0
    c0=$(git rev-parse HEAD)
    ledger_row 'stage-result' '세그먼트=ab' '스테이지=S4' '파견 id=S4:ab:1' "plan_sha256=$CONT_PSHA" '종단 부류=공허한 성공'
    git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m c1
    c1=$(git rev-parse HEAD)
    rsid="S1':ab:1:plugins-x.md"; printf '0' > "$RUN_DIR/$rsid.rc"
    reconverge_row ab "$rsid"
    procb=0; segment_process_b ab && procb=1
    # 그 시도의 스트림은 질문 도구 이름을 담은 파일을 읽은 흔적을 지닌다. 스트림이 없으면
    # 결정 지점 탐지기가 늘 거짓이라, 이 단언은 탐지기의 오발을 보지 못한다.
    mkdir -p "$RUN_DIR/log"; printf '%s\n' "$DP_READ" > "$(stage_log_path "S4:ab:2")"
    base=$(s4_attempt_base "$d/repo" "$c0" "$procb")
    if predicate_implement seg/ab "$base" ab; then pred=0; else pred=1; fi
    if predicate_implement seg/ab "$c0" ab; then opred=0; else opred=1; fi
    printf 'procb=%s\nbase=%s\nclass=%s\nold=%s\nb1=%s\n' "$procb" \
      "$([ "$base" = "$c1" ] && printf c1 || printf '?')" \
      "$(classify_termination "S4:ab:2" 0 "$pred")" "$(classify_termination "S4:ab:2" 0 "$opred")" \
      "$([ "$(s4_attempt_base "$d/repo" "$c0" 1)" = "$c0" ] && printf c0 || printf '?')"
  ) > "$d/out" 2>/dev/null
}
attbase_case
check "재수렴 뒤 사이클 2 의 S4 는 프로세스 A 이고 자기 디스패치 HEAD 로 판정된다" \
  "$(cont_field attbase procb)/$(cont_field attbase base)" "0/c1"
check "새 커밋 없는 그 프로세스 A 는 정상 완료가 아니라 공허한 성공이다 (옛 기준으로는 정상 완료)" \
  "$(cont_field attbase class)/$(cont_field attbase old)" "공허한 성공/정상 완료"
check "프로세스 B 시도는 세그먼트 시작 HEAD 로 판정된다" "$(cont_field attbase b1)" "c0"

# 크래시·한도-형상 회수 재시도는 시도로 판정된다. 계획 파일을 쓰기 전에 죽은 프로세스 A
# 의 행에는 다이제스트가 없어 재시도도 프로세스 A 이고, 그 재시도는 커밋하지 않고
# 깨끗이 끝난다. 그것이 `크래시 2회` 로 park 되지 않고, 다이제스트를 실은 자기 행을
# 남긴 뒤 같은 세션의 계속(프로세스 B)으로 이어져 커밋하면 통과하는지 실제
# `s4_retry`·`continue_attempt`·`continue_or_park`·`predicate_implement_share` 로 잰다.
# git 사다리와 잔여 몫 판독만 스텁한다.
crashA_case() {
  local d="$CONT/crashA" did="S4:ca:1" variant="${1:-ok}"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/cfg/projects/p"
  # 미결 판독기는 없는 문서를 판독 불가로 읽어 프로세스 A 를 막으므로, 미결 절 없는 문서를 둔다.
  printf '# 픽스처 설계\n' > "$d/doc.md"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=contrun
    DOC_KEY="docs/x.md"; DOC="$d/doc.md"
    : > "$LEDGER"
    CA_SID="88888888-2222-3333-4444-555555555555"
    resolve_account() { printf '%s' "$d/cfg"; }
    stage_parent_id() { printf 'parent'; }
    absorb_stage_judgment() { :; }
    log() { :; }
    predicate_implement() { [ -f "$d/commit" ]; }
    residual_share_missing() { :; }
    stage_spawn() {
      local s="$1" att
      att=$(stage_pin_attempt "$s")
      printf '%s\t%s\t%s\n' "$s" "${STAGE_RESUME:-}" "${CC_SPAWN_EVENT:-}" >> "$d/spawned"
      printf '300000\nmain\nmedium\n' > "$RUN_DIR/$s.window"
      if [ "$variant" = "diedwork" ] || [ "$variant" = "died" ]; then
        # 재시도 자신이 0 이 아닌 코드로 죽는다 — diedwork 는 그 전에 커밋했다.
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n{"type":"result","num_turns":7,"stop_reason":"end_turn"}\n' \
          "$CA_SID" > "$(stage_log_path "$s")"
        [ "$variant" = "died" ] || : > "$d/commit"
        printf '1' > "$RUN_DIR/$s.rc"
        return 0
      elif [ -z "${STAGE_RESUME:-}" ]; then
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n%s\n{"type":"result","num_turns":7,"result":"계획 방출\\n**plan_sha256**: %s\\n"}\n' \
          "$CA_SID" "$DP_READ" "$CONT_PSHA" > "$(stage_log_path "$s")"
      else
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n%s\n{"type":"result","num_turns":7}\n' \
          "$CA_SID" "$DP_READ" > "$(stage_log_path "$s")"
        [ "$variant" = "nocommit" ] || : > "$d/commit"
      fi
      printf '0' > "$RUN_DIR/$s.rc"
      return 0
    }
    : > "$d/cfg/projects/p/$CA_SID.jsonl"
    ledger_row 'stage-result' "세그먼트=ca" "스테이지=S4" "파견 id=$did" "종료 코드=1" \
      "아티팩트 술어 결과=1" "실행 버전=1" "종단 부류=크래시"
    if s4_retry "$did" "$did" ca "$d" "/cc-cmds:implement-unattended 재시도 프롬프트" \
         crash-retry "크래시 2회" home -- predicate_implement_share ca pre ca; then
      printf 'rc=0\n'
    else
      printf 'rc=1\nreason=%s\n' "$CONTINUE_PARK_REASON"
    fi
  ) > "$d/out" 2>/dev/null
}
crashA_case
check "계획 전에 죽은 프로세스 A 의 재시도는 프로세스 B 계속으로 이어져 통과한다" \
  "$(cont_field crashA rc)/$(cont_spawns crashA)" "0/2"
check "재시도는 crash-retry 로 새로 뜨고, 그 뒤는 같은 세션의 재개다" \
  "$(cut -f1,3 "$CONT/crashA/spawned" | tr '\t\n' ' |')" "S4:ca:1.retry crash-retry|S4:ca:1.retry resume|"
check "재시도가 다이제스트를 실은 자기 stage-result 행을 쓰고, 계속도 제 행을 쓴다" \
  "$(grep -F '파견 id=S4:ca:1.retry ' "$CONT/crashA/ledger.md" | grep -cF "| plan_sha256=$CONT_PSHA |" || true)/$(grep -cF '파견 id=S4:ca:1.retry ' "$CONT/crashA/ledger.md" || true)" "1/2"
crashA_case nocommit
check "계속도 커밋하지 못하면 크래시 2회가 아니라 계속 소진으로 멈춘다" \
  "$(cont_field crashA rc)/$(cont_field crashA reason | grep -c '^계속 소진 — ' || true)" "1/1"
# 커밋을 남기고 0 이 아닌 코드로 죽은 재시도는 술어로 받아들인다. 행의 부류는 크래시
# 그대로이고, 커밋 없이 죽은 재시도는 전처럼 크래시 2회로 멈춘다.
crashA_case diedwork
check "커밋한 뒤 죽은 재시도는 무효화로 park 되지 않고 통과한다" \
  "$(cont_field crashA rc)/$(cont_spawns crashA)" "0/1"
check "그 재시도의 행은 크래시 부류와 술어 성립을 함께 싣는다" \
  "$(grep -F '파견 id=S4:ca:1.retry ' "$CONT/crashA/ledger.md" | grep -F '| 아티팩트 술어 결과=0 |' | grep -cF '종단 부류=크래시' || true)" "1"
crashA_case died
check "커밋 없이 죽은 재시도는 크래시 2회로 멈춘다" \
  "$(cont_field crashA rc)/$(cont_spawns crashA)/$(cont_field crashA reason)" "1/1/크래시 2회 — 재시도도 종단 부류 크래시"

cont_case restarted hollow 2
check "계수기가 이미 상한이면 재시작한 드라이버도 더 계속하지 않는다" \
  "$(cont_field restarted rc)/$(cont_spawns restarted)" "1/0"

cont_case done1 done1
check "첫 계속에서 산출물이 생기면 통과한다" "$(cont_field done1 rc)/$(cont_spawns done1)" "0/1"

cont_case notr notr
check "트랜스크립트가 없으면 새 프로세스 재시도 1회" \
  "$(cont_field notr rc)/$(cont_spawns notr)/$(cut -f1 "$CONT/notr/spawned")" "1/1/S4:sg:1.retry"
check "재시도는 재개가 아니고 원래 프롬프트를 쓴다" \
  "$(cut -f2,3 "$CONT/notr/spawned")" "$(printf '\t/cc-cmds:implement-unattended 재시도 프롬프트')"
check "재시도 소진은 구별되는 park 사유다" "$(cont_field notr reason | grep -c '^재시도 소진 — ' || true)" "1"
check "재시도도 자기 stage-result 행을 쓴다" \
  "$(grep -cF '파견 id=S4:sg:1.retry ' "$CONT/notr/ledger.md")" "1"

# 구동기 사이클 1 의 프로세스 B 는 프로세스 A 의 계속으로 들어가므로, 일을 마친 뒤
# 죽는 흔한 모양이 이 경로를 지난다. 커밋을 남기고 0 이 아닌 코드로 죽은 계속과 새
# 프로세스 재시도는 술어로 받아들이고, 커밋 없이 죽은 것은 크래시 재시도 없이 그
# 부류로 멈춘다.
cont_case diedwork diedwork
check "S4 계속이 커밋한 뒤 0 이 아닌 코드로 죽으면 술어로 받아들인다" \
  "$(cont_field diedwork rc)/$(cont_spawns diedwork)" "0/1"
check "그 계속의 행은 크래시 부류와 술어 성립을 함께 싣는다" \
  "$(grep -F '실행 버전=2 ' "$CONT/diedwork/ledger.md" | grep -F '| 아티팩트 술어 결과=0 |' | grep -cF '종단 부류=크래시' || true)" "1"
cont_case died died
check "S4 계속이 커밋 없이 죽으면 크래시 재시도 없이 그 부류로 멈춘다" \
  "$(cont_field died rc)/$(cont_spawns died)/$(cont_field died reason)" "1/1/종단 부류 크래시"
cont_case notrdiedwork notrdiedwork
check "S4 새 프로세스 재시도가 커밋한 뒤 죽으면 술어로 받아들인다" \
  "$(cont_field notrdiedwork rc)/$(cont_spawns notrdiedwork)" "0/1"
cont_case notrdied notrdied
check "S4 새 프로세스 재시도가 커밋 없이 죽으면 재시도 소진으로 멈춘다" \
  "$(cont_field notrdied rc)/$(cont_spawns notrdied)/$(cont_field notrdied reason)" "1/1/재시도 소진 — 새 프로세스 재시도도 종단 부류 크래시"
CONT_RKIND=S5 cont_case diedworkS5 diedwork
check "S4 가 아닌 계속은 커밋한 뒤 죽어도 받아들이지 않는다" \
  "$(cont_field diedworkS5 rc)/$(cont_field diedworkS5 reason)" "1/종단 부류 크래시"

cont_case zero zero
check "0턴이면 새 프로세스 재시도 1회" \
  "$(cont_spawns zero)/$(cut -f1 "$CONT/zero/spawned")" "1/S4:sg:1.retry"

cont_case judg judg
check "대기 중인 판단 승인이 있으면 계속하지 않는다" \
  "$(cont_field judg rc)/$(cont_spawns judg)/$(cont_field judg blocked)" "1/0/1"
check "그 park 는 무효화가 아니라 사람을 기다리는 막힘이다 (구현 s4_park_unfinished 하나와 리뷰·설계 넷, 다섯 호출부 모두)" \
  "$(grep -c 'CONTINUE_BLOCKED" \] || { park "[^"]*" [a-z]* 막힘 ' "$DRIVER" || true)" "5"
# park 사유는 실제로 일어날 일만 적는다 — 승인 id 를 대고, 이 런 안에서 다시
# 디스패치하지 않는다고 말하며, 어떤 경로도 수행하지 않는 재부착을 약속하지
# 않는다. 옛 문구 하나가 아니라 `재부착` 이라는 말 자체가 없음을 본다 — 문구만
# 바꾼 약속이 옛 문자열 검사를 그대로 통과한 적이 있다.
check "막힘 사유가 계약의 판단 승인 대기 토큰 뒤에 대기 중인 승인 id 를 댄다" \
  "$(cont_field judg reason | grep -c '^판단 승인 대기 J-1 — ' || true)" "1"
check "구현 스테이지 막힘 사유는 이 런 안에서 다시 디스패치하지 않는다고 적는다" \
  "$(cont_field judg reason | grep -c '이 런 안에서 이 세그먼트를 다시 디스패치하지 않는다' || true)" "1"
check "막힘 사유가 수행되지 않는 재부착을 약속하지 않는다" \
  "$(cont_field judg reason | grep -c '재부착' || true)" "0"

# 거절 종료 — `refusal_or_park`. 같은 세션에 고정 문면으로 한 번만 다시 붙이고, 두
# 번째 거절은 `거절 소진` 으로 멈춘다. 계수기는 원장의 `거절 종료` 행이다. 스테이지가
# 앞서 저장한 산출물은 지우지 않는다.
# ref_case <라벨> <모드> [앞선 거절 행 수] — 모드: twice(재부착도 거절) · ok1(재부착이
# 산출) · prose(재부착이 산출 없이 끝남) · diedwork(재부착이 산출한 뒤 0 이 아닌 코드로
# 죽음) · died(재부착이 산출 없이 0 이 아닌 코드로 죽음).
ref_case() {
  local d="$CONT/$1" mode="$2" prior="${3:-0}" did="S4:rf:1" i
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/run/halt" "$d/cfg/projects/p"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledger.md"; LEDGER_SCOPE=파일; RUN_ID=refrun
    DOC_KEY="docs/x.md"
    : > "$LEDGER"
    REF_SID="66666666-7777-8888-9999-000000000000"
    resolve_account() { printf '%s' "$d/cfg"; }
    stage_parent_id() { printf 'parent'; }
    absorb_stage_judgment() { :; }
    log() { :; }
    stage_spawn() {
      local s="$1" att
      att=$(stage_pin_attempt "$s")
      printf '%s\t%s\t%s\n' "$s" "${STAGE_RESUME:-}" "$3" >> "$d/spawned"
      printf '300000\nmain\nmedium\n' > "$RUN_DIR/$s.window"
      if [ -z "${STAGE_RESUME:-}" ] || [ "$mode" = "twice" ]; then
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n{"type":"result","num_turns":5,"stop_reason":"refusal","session_id":"%s"}\n{"type":"system","subtype":"init","session_id":"%s"}\n{"type":"result","num_turns":0,"session_id":"%s"}\n' \
          "$REF_SID" "$REF_SID" "$REF_SID" "$REF_SID" > "$(stage_log_path "$s")"
        printf '1' > "$RUN_DIR/$s.rc"
      else
        printf '{"type":"system","subtype":"init","session_id":"%s"}\n{"type":"result","num_turns":3,"stop_reason":"end_turn","session_id":"%s"}\n' \
          "$REF_SID" "$REF_SID" > "$(stage_log_path "$s")"
        [ "$mode" = "ok1" ] || [ "$mode" = "diedwork" ] && : > "$d/artifact"
        case "$mode" in diedwork|died) printf '1' ;; *) printf '0' ;; esac > "$RUN_DIR/$s.rc"
      fi
      return 0
    }
    cont_pred() { [ -f "$d/artifact" ]; }
    : > "$d/cfg/projects/p/$REF_SID.jsonl"
    printf '저장된 산출물\n' > "$d/saved.md"
    # BSD `seq 1 0` 은 거꾸로 세어 두 줄을 내므로 쓰지 않는다.
    i=0
    while [ "$i" -lt "$prior" ]; do
      i=$((i + 1))
      ledger_row 'stage-result' "세그먼트=rf" "스테이지=S4" "파견 id=$did" "실행 버전=0$i" "종단 부류=거절 종료"
    done
    stage_spawn "$did" "$d" "/cc-cmds:implement-unattended 원래 프롬프트"
    ledger_row 'stage-result' "세그먼트=rf" "스테이지=S4" "파견 id=$did" "종료 코드=1" \
      "아티팩트 술어 결과=1" "실행 버전=$(stage_attempt_pinned "$did")" \
      "종단 부류=$(classify_termination "$did" 1 1)"
    : > "$d/spawned"
    if refusal_or_park "$did" "$did" rf S4 "$d" "/cc-cmds:implement-unattended 재시도 프롬프트" \
         "세그먼트 브랜치에 새 커밋도 정지 기록도 없다" home -- cont_pred; then
      printf 'rc=0\n'
    else
      printf 'rc=1\nrefused=%s\nreason=%s\n' "$CONTINUE_REFUSED" "$CONTINUE_PARK_REASON"
    fi
  ) > "$d/out" 2>/dev/null
}
ref_rows() { grep -cF '종단 부류=거절 종료' "$CONT/$1/ledger.md" || true; }

ref_case rtwice twice
check "거절 종료: 첫 거절은 같은 세션에 한 번 다시 붙고 두 번째 거절에서 멈춘다" \
  "$(cont_field rtwice rc)/$(cont_spawns rtwice)/$(cont_field rtwice refused)" "1/1/1"
check "거절 재부착은 직전 세션 id 로 붙는다" \
  "$(cut -f2 "$CONT/rtwice/spawned")" "66666666-7777-8888-9999-000000000000"
check "거절 재부착 프롬프트는 고정 거절 문면이다" \
  "$(cut -f3 "$CONT/rtwice/spawned")" "$(refusal_message)"
check "두 번째 거절은 거절 소진 사유로 멈춘다" "$(cont_field rtwice reason | grep -c '^거절 소진 — ' || true)" "1"
check "거절 종료 행은 시도마다 하나씩 둘이다" "$(ref_rows rtwice)" "2"
check "거절 재부착은 계속 계수기를 쓰지 않는다" "$(test -f "$CONT/rtwice/run/continue/S4:rf:1" && echo 있음 || echo 없음)" "없음"
check "저장된 산출물은 그대로다" "$(cat "$CONT/rtwice/saved.md")" "저장된 산출물"

ref_case rok ok1
check "재부착이 산출하면 통과한다" "$(cont_field rok rc)/$(cont_spawns rok)" "0/1"

ref_case rprose prose
check "재부착이 산출 없이 끝나면 기존 계속 경로로 넘어가 계속 소진에서 멈춘다" \
  "$(cont_field rprose rc)/$(cont_spawns rprose)/$(cont_field rprose reason | grep -c '^계속 소진 — ' || true)" "1/3/1"

ref_case rdiedwork diedwork
check "S4 재부착이 산출한 뒤 0 이 아닌 코드로 죽으면 술어로 받아들인다" \
  "$(cont_field rdiedwork rc)/$(cont_spawns rdiedwork)" "0/1"
ref_case rdied died
check "S4 재부착이 산출 없이 죽으면 그 부류로 멈춘다" \
  "$(cont_field rdied rc)/$(cont_spawns rdied)/$(cont_field rdied reason)" "1/1/종단 부류 크래시"

ref_case rspent twice 1
check "이미 거절 종료 행이 둘이면 다시 붙이지 않는다" \
  "$(cont_field rspent rc)/$(cont_spawns rspent)/$(cont_field rspent refused)" "1/0/1"
check "거절 소진 park 호출부는 구현 하나(s4_park_unfinished), 리뷰 하나, 설계 하나다" \
  "$(sed 's/#.*//' "$DRIVER" | grep -c 'CONTINUE_REFUSED" \] || { park "[^"]*" [a-z]* "거절 소진" ' || true)" "3"
check "구현 스테이지 막힘 사유는 멈춘 스테이지에 답을 되돌리는 경로가 없다고 적는다" \
  "$(cont_field judg reason | grep -c '멈춘 스테이지에 답을 되돌리는 경로가 없' || true)" "1"

# 다른 스테이지가 낸 판단은 이 스테이지를 막지 않는다. 앞 사이클 리뷰가 맨
# 세그먼트로 흡수한 판단과 다른 스테이지 id 로 흡수된 판단이 대기 중이어도, 이
# 구현 스테이지는 자기 판단이 없으니 같은 세션을 계속한다.
CONT_OPEN="sg S5:sg:1 S4:sg:10" cont_case otherseg hollow
check "세그먼트의 다른 대기 판단은 구현 스테이지의 계속을 막지 않는다" \
  "$(cont_field otherseg rc)/$(cont_spawns otherseg)/$(cont_field otherseg blocked)" "1/2/"
check "그 경우의 park 는 계속 소진이다 (막힘이 아니다)" \
  "$(cont_field otherseg reason | grep -c '^계속 소진 — ' || true)" "1"

# 런 범위. 설계 스테이지가 문서를 동결하며 낸 판단(`S1design`)이나 옛 흡수기가
# 런 범위 `-` 로 흡수한 판단이 대기 중이어도, 이어진 감사 스테이지는 막히지
# 않는다. 막는 것은 감사 스테이지 자신의 판단뿐이다.
CONT_DID=S2 CONT_RSEG=- CONT_RKIND=S2 CONT_OPEN="- S1design" cont_case runscope hollow
check "런 범위의 다른 대기 판단은 감사 스테이지의 계속을 막지 않는다" \
  "$(cont_field runscope rc)/$(cont_spawns runscope)/$(cont_field runscope blocked)" "1/2/"
CONT_DID=S2 CONT_RSEG=- CONT_RKIND=S2 CONT_OPEN="- S1design" cont_case runscopeown judg
check "감사 스테이지 자신의 대기 판단은 계속을 막는다" \
  "$(cont_field runscopeown rc)/$(cont_spawns runscopeown)/$(cont_field runscopeown blocked)" "1/0/1"
check "감사 스테이지 막힘 사유는 멈춘 스테이지에 답을 되돌리는 경로가 없다고 적는다" \
  "$(cont_field runscopeown reason | grep -c '멈춘 스테이지에 답을 되돌리는 경로가 없' || true)" "1"
check "감사 스테이지 막힘 사유도 재부착을 약속하지 않는다" \
  "$(cont_field runscopeown reason | grep -c '재부착' || true)" "0"
check "감사 스테이지 막힘 사유가 자기 승인 id 를 댄다 (다른 스테이지의 것이 아니다)" \
  "$(cont_field runscopeown reason | grep -c '^판단 승인 대기 J-1 — ' || true)" "1"

# 대기 판정과 답 재부착은 같은 키 꼴을 읽는다. 구현 스테이지가 파견 id 로 흡수한
# 판단에 답이 오면 `answered_judgment_stage` 가 그것을 고르고, 스트림은 시도 핀이
# 붙은 이름(`stage_log_path`)으로 찾는다.
AJ="$WORK/answered"; rm -rf "$AJ"; mkdir -p "$AJ/run/log"
aj_out=$(
  RUN_DIR="$AJ/run"; LEDGER="$AJ/ledger.md"
  printf -- '- `승인` | 승인 id=J-a | 상태=승인 | 절단점=판단 | 막는 세그먼트=S4:sg:1\n' > "$LEDGER"
  printf '1\n' > "$RUN_DIR/S4:sg:1.attempt"
  printf '{"type":"result"}\n' > "$RUN_DIR/log/S4:sg:1#1.json"
  printf '%s|' "$(answered_judgment_stage sg S4)"
  printf -- '- `승인` | 승인 id=J-b | 상태=승인 | 절단점=판단 | 막는 세그먼트=S5:sg:1\n' > "$LEDGER"
  printf '1\n' > "$RUN_DIR/S5:sg:1.attempt"
  printf '{"type":"result"}\n' > "$RUN_DIR/log/S5:sg:1#1.json"
  printf '%s|' "$(answered_judgment_stage sg S4)"
  printf -- '- `승인` | 승인 id=J-c | 상태=승인 | 절단점=판단 | 막는 세그먼트=sg\n' > "$LEDGER"
  printf '%s' "$(answered_judgment_stage sg S4)"
)
check "파견 id 로 흡수된 답은 핀된 시도의 스트림으로 재부착 후보가 된다; 다른 종류·맨 세그먼트는 아니다" \
  "$aj_out" "J-a S4:sg:1||"

# ---------------------------------------------------------------------------
# 리뷰 정책 축 — 어휘, 조기 진단, 전파
#
# 이 파일의 초록은 수용 기준이 아니다. 이 경로에는 프로덕션 진입점이 없다 —
# 어떤 shipped 스킬도 `run.sh` 를 프로그램으로 실행하지 않고, 아래 함수들은
# 게이트가 소싱해 쓰는 정의이거나 도달 불가한 드라이버 팔이다. 수용 기준은
# `gate.sh act --kind segment` 픽스처이며 그것은 `scripts/test-gate.sh` 에 있다.
# 여기서 재는 것은 그 정의들이 존재하고 순서가 맞다는 것뿐이다.
# ---------------------------------------------------------------------------
check "리뷰 정책 어휘가 엄격 → 느슨 순서다" "$REVIEW_POLICIES" "선리뷰후머지 선머지후리뷰 리뷰없음"
check "가장 엄격한 값이 0 이다"   "$(review_policy_index 선리뷰후머지)" "0"
check "가운데 값이 1 이다"        "$(review_policy_index 선머지후리뷰)" "1"
check "가장 느슨한 값이 2 다"     "$(review_policy_index 리뷰없음)"     "2"
rp_rc=0; review_policy_index '없는토큰' >/dev/null 2>&1 || rp_rc=$?
if [ "$rp_rc" = "0" ]; then
  bad "리뷰 정책 색인" "어휘 밖 토큰이 0 으로 성공했다 — 조용한 부인이다"
else
  ok "어휘 밖 토큰은 비영 종료로 답한다 (die 가 아니라 반환 상태다)"
fi

# 조기 진단 — 상한 초과 슬라이스는 거절되고, 무관한 사전 인가 행만으로는 더 이상
# `리뷰없음` 이 통과하지 않는다. 옛 가드는 매니페스트가 아무 `사전 인가` 행이라도
# 가지고 있으면 통과시켰다: 그 행이 이 슬라이스에 대한 것인지도, 리뷰에 대한
# 것인지도 묻지 않았으므로 장식이었다.
RP_DIR="$WORK/review-policy"; mkdir -p "$RP_DIR"
RP_MF="$RP_DIR/plan.md"
{
  printf '# 파이프라인 런 매니페스트 — RP\n\n'
  printf '## 대상\n'
  printf -- '- `target` | 별칭=home | 메인 워크트리=%s | 공통 git 디렉터리=%s/.git | 베이스 브랜치=main | 홈=예 | 원격 슬러그=o/r | 절단점=배포 | 말단 행위 상한=없음 | 리뷰 정책 상한=선머지후리뷰\n\n' "$RP_DIR" "$RP_DIR"
  printf '## 인가\n'
  printf -- '- `사전 인가` | 형태=npm test | 사유=무관한 항목\n'
} > "$RP_MF"
RP_MANIFEST_SAVE="${MANIFEST:-}"
MANIFEST="$RP_MF"

rp_doc() {
  # rp_doc <파일> <정책> — 한 슬라이스짜리 선언 문서.
  #
  # 필드 줄에 앞 대시를 두지 않는다. `slice_field` 의 패턴은 `^**키**: ` 로
  # 앵커되어 있어 대시가 붙으면 어떤 필드도 읽히지 않고, 그러면 이 절의 거절
  # 단언들이 상한이 아니라 「필수 필드 없음」으로 만족돼 상한 가드를 통째로
  # 지워도 초록으로 남는다. 표준 표기는 형제 픽스처와 계약 문서의 것과 같다.
  {
    printf '## 구현 슬라이싱\n\n'
    printf '### 슬라이스 A\n'
    printf '**스킬**: `implement`\n'
    printf '**레포**: `o/r`\n'
    printf '**선언 파일**: `a.txt`\n'
    printf '**선행**: 없음\n'
    printf '**절단점**: 머지\n'
    printf '**리뷰 정책**: %s\n' "$2"
  } > "$1"
}

# 카탈로그 전수 — 모든 선언이 파싱 가능한 `끌 수 있는가` 값을 낸다.
#
# 이 판별이 조용히 실패하면 게이트가 실제로 읽고 있는 룰이 「끌 수 없는」 집합에
# 합류하고, 운영자는 아침 로그에서 자기 「끔」이 무력하다고 읽는다 — 실제로는
# 그 「끔」이 머지 검사를 끄고 있는데도. 오늘 이 값을 세우는 것이 트리에 이
# 단언뿐이다.
rs_rules_dir=$(dirname "$DRIVER")/rules
rs_bad=""
for rs_f in "$rs_rules_dir"/*.rule; do
  [ -f "$rs_f" ] || continue
  case "$(rule_switchable_value "$rs_f")" in
    예*|아니오*) : ;;
    *) rs_bad="$rs_bad $(basename "$rs_f")" ;;
  esac
done
if [ -z "$rs_bad" ]; then
  ok "모든 룰 선언이 파싱 가능한 「끌 수 있는가」 값을 낸다"
else
  bad "끌 수 있는가 파싱" "값을 읽지 못한 선언:$rs_bad"
fi
# 비공허성 — 값을 블록으로 적은 선언이 실재해야 이 단언이 옛 한 줄 판별과
# 구별된다. 전부 한 줄이면 고치기 전의 grep 으로도 초록이다.
if grep -qE '^끌 수 있는가:[[:space:]]*$' "$rs_rules_dir"/*.rule; then
  ok "값을 블록으로 적은 선언이 실재한다 (이 단언이 한 줄 판별과 구별된다)"
else
  bad "끌 수 있는가 픽스처" "모든 선언이 한 줄이라 이 단언이 옛 판별과 구별되지 않는다"
fi

rp_doc "$RP_DIR/ok.md" 선머지후리뷰
rp_rc=0; slicing_fields_ok "$RP_DIR/ok.md" >/dev/null 2>&1 || rp_rc=$?
check "상한과 같은 값을 선언한 슬라이스는 통과한다" "$rp_rc" "0"

# 두 거절은 종료 상태가 아니라 **이유**로 판정한다. 상태만 재면 앞선 무관한
# 거절 — 필드를 못 읽어 생기는 「필수 필드 없음」 같은 것 — 이 같은 1 을 내어
# 단언이 재려던 가드가 사라져도 통과한다.
rp_doc "$RP_DIR/over.md" 리뷰없음
rp_rc=0; rp_err=$(slicing_fields_ok "$RP_DIR/over.md" 2>&1 >/dev/null) || rp_rc=$?
check "상한을 넘는 슬라이스는 거절된다 (무관한 사전 인가 행이 있어도)" "$rp_rc" "1"
case "$rp_err" in
  *상한*) ok "그 거절이 상한을 지목한다 (앞선 무관한 거절이 아니다)" ;;
  *) bad "상한 거절 이유" "$rp_err" ;;
esac

rp_doc "$RP_DIR/bad.md" 없는정책
rp_rc=0; rp_err=$(slicing_fields_ok "$RP_DIR/bad.md" 2>&1 >/dev/null) || rp_rc=$?
check "어휘 밖 정책 토큰은 거절된다" "$rp_rc" "1"
case "$rp_err" in
  *어휘*) ok "그 거절이 어휘를 지목한다 (앞선 무관한 거절이 아니다)" ;;
  *) bad "어휘 거절 이유" "$rp_err" ;;
esac

if grep -q '사전 인가' "$RP_MF"; then
  ok "그 매니페스트가 여전히 사전 인가 행을 갖고 있다 (거절이 그 행의 부재 때문이 아니다)"
else
  bad "픽스처" "사전 인가 행이 없어 이 단언이 옛 가드와 구별되지 않는다"
fi
MANIFEST="$RP_MANIFEST_SAVE"

# 전파 — 슬라이스 선언의 값이 세그먼트 행 argv 로 넘어가고, 쓰기 시점에 앞 행에서
# 옮겨 적힌다. 두 자리 다 `CC_ORCH_SOURCE_ONLY=1` 아래 도달 불가한 드라이버 팔이라
# 정적으로만 잰다 — 그것이 이 파일이 이 축에 대해 세울 수 있는 전부다.
if grep -qF "_rp=\$(slice_field \"\$doc\" \"\$id\" '리뷰 정책')" "$DRIVER"; then
  ok "드라이버가 슬라이스의 리뷰 정책을 읽는다"
else
  bad "슬라이스 전파" "드라이버가 슬라이스 선언의 리뷰 정책을 읽지 않는다"
fi
if grep -qF "_segargs+=( \"리뷰 정책=\$_rp\" )" "$DRIVER"; then
  ok "그 값을 세그먼트 행 argv 로 넘긴다"
else
  bad "슬라이스 전파" "읽기만 하고 세그먼트 행으로 넘기지 않는다"
fi
if grep -qF "set -- \"\$@\" \"리뷰 정책=\$_pv\"" "$DRIVER"; then
  ok "세그먼트 행 writer 가 앞 행의 값을 새 행에 옮겨 적는다 (읽기 시점 폴백이 아니다)"
else
  bad "carry-forward" "앞 행의 값을 새 행에 적지 않는다 — 두 번째 리더가 생긴다"
fi

# ---------------------------------------------------------------------------
# 22. 레인 지속화 — 4단 리졸버, 런 상태 프로브, 형제 레인 훅 구멍
#
# 세 표면이 한 절에 있는 이유는 셋이 한 성질의 세 면이기 때문이다: 한 런이 어느
# 레인을 쓰는가를 (a) 결정하고 (b) 밖에서 읽을 수 있게 하고 (c) 다른 레인을
# 건드리지 못하게 한다. 어느 하나만 서면 나머지 둘이 조용히 무의미해진다.
# ---------------------------------------------------------------------------
LD="$WORK/lane"
mkdir -p "$LD/env" "$LD/rundir" "$LD/norun" "$LD/home/.claude" \
         "$LD/xdg/cc-cmds" "$LD/xdgempty" "$LD/xdgbad/cc-cmds" \
         "$LD/runrec" "$LD/homerec"
printf '%s\n' "$LD/runrec"  > "$LD/rundir/config-dir"
printf '%s\n' "$LD/homerec" > "$LD/xdg/cc-cmds/config-dir"

# --- T1~T4: 네 단이 각각 선택된다 -----------------------------------------
v=$(CLAUDE_CONFIG_DIR="$LD/env" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T1 리졸버 1단: 환경변수가 아래 세 단을 모두 이긴다" "$v" "$LD/env"
v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account )
check "T2 리졸버 2단: 런 디렉터리의 config-dir" "$v" "$LD/runrec"
v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/norun" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account )
check "T3 리졸버 3단: 홈 아래 설정 파일" "$v" "$LD/homerec"
v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/norun" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdgempty" resolve_account )
check "T4 리졸버 4단: 기본값" "$v" "$LD/home/.claude"

# --- T5: 3단은 폴백하지 않는다 ---------------------------------------------
# 기대값의 절반은 「비영으로 끝난다」가 아니라 「4단의 기본값을 내지 않는다」이다.
# 폴백하면 운영자가 의도적으로 보낸 런이 조용히 반대 레인의 할당량을 쓴다.
: > "$LD/notadir"
printf '%s\n' "$LD/notadir" > "$LD/xdgbad/cc-cmds/config-dir"
v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/norun" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdgbad" resolve_account 2>/dev/null )
rc=$?
check "T5 3단 fail-closed: 비영으로 끝난다" "$rc" "1"
check "T5 3단 fail-closed: 4단의 기본값을 내지 않는다" "$v" ""

# --- T6: 2단도 폴백하지 않는다 ---------------------------------------------
# 2단의 값이 깨졌을 때 폴백하면 이 런의 기본 좌석이 런 도중에 다른 레인으로 바뀌는데,
# 그것이 정확히 2단을 둔 이유이므로 여기서 폴백하는 것은 기전의 자기 부정이다.
mkdir -p "$LD/rundirbad"
printf '%s\n' "$LD/notadir" > "$LD/rundirbad/config-dir"
v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirbad" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account 2>/dev/null )
rc=$?
check "T6 2단 fail-closed: 비영으로 끝난다" "$rc" "1"
check "T6 2단 fail-closed: 3·4단으로 내려가지 않는다" "$v" ""

# --- T7: 환경변수 경로는 변경 전과 바이트 동일 -----------------------------
# 기대 문자열을 손으로 적지 않고 변경 전 구현을 그 자리에서 다시 유도한다.
# 하드코딩한 기대값은 두 구현이 함께 틀려도 통과한다.
want=$(CLAUDE_CONFIG_DIR="$LD/env" HOME="$LD/home" \
       /usr/bin/env sh -c 'printf %s "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"')
got=$(CLAUDE_CONFIG_DIR="$LD/env" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7 1단의 반환값이 변경 전 구현과 바이트 동일" "$got" "$want"

# --- T7a: 옮긴 교대 안에서만 1단을 건너뛴다 ---------------------------------
# 게이트가 옮긴 교대는 고른 계정의 디렉터리를 환경변수와 표지에 함께 받는다. 그 안에서
# 해석하는 좌석은 런의 기록이어야 하고, 표지가 없거나 값이 다르면 1단은 그대로다.
v=$(CLAUDE_CONFIG_DIR="$LD/env" CC_GATE_SHIFT_LANE="$LD/env" CC_PIPELINE_SHIFT_ID="R#2" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7a 옮긴 교대: 표지와 환경이 같으면 1단을 건너뛰어 런의 기록을 낸다" "$v" "$LD/runrec"
v=$(CLAUDE_CONFIG_DIR="$LD/env/" CC_GATE_SHIFT_LANE="$LD/env" CC_PIPELINE_SHIFT_ID="R#2" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7a 옮긴 교대: 끝 슬래시 차이는 같은 값이다" "$v" "$LD/runrec"
v=$(CLAUDE_CONFIG_DIR="$LD/env" CC_GATE_SHIFT_LANE="" CC_PIPELINE_SHIFT_ID="R#2" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7a 빈 표지: 1단이 그대로다" "$v" "$LD/env"
v=$(CLAUDE_CONFIG_DIR="$LD/env" CC_GATE_SHIFT_LANE="$LD/other" CC_PIPELINE_SHIFT_ID="R#2" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7a 다른 값의 표지: 1단이 그대로다" "$v" "$LD/env"
v=$(unset CC_PIPELINE_SHIFT_ID; CLAUDE_CONFIG_DIR="$LD/env" CC_GATE_SHIFT_LANE="$LD/env" RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account)
check "T7a 교대 밖의 표지: 1단이 그대로다" "$v" "$LD/env"

# --- T7b: init 이 쓰는 값이 init 이 읽는 술어를 만족한다 --------------------
# 이것을 **왕복**으로 재지 않으면 잡히지 않는다. 4단은 `$HOME/.claude` 를 검증 없이
# 내고 `rundir_init` 은 그것을 그대로 영속화하는데, 같은 함수가 다음 진입에서 그
# 기록에 `[ -d ]` 를 요구했다. 그래서 1회차는 rc=0 으로 조용히 성공하고 2회차부터
# 죽는다 — 운영자가 보는 증상은 「설치 실패」가 아니라 「한 번 됐던 런이 다음부터
# 안 됨」이고, 기록이 `XDG_STATE_HOME` 아래라 재부팅으로도 사라지지 않는다.
#
# 발화 조건은 `CLAUDE_CONFIG_DIR` 도 3단 기록도 `$HOME/.claude` 도 없는 호스트이며,
# 새 설치·컨테이너·서비스 계정·CI 러너가 정확히 그 집합이다. 위 `$LD` 픽스처는
# `$LD/home/.claude` 를 **항상** 미리 만들어 이 조건 자체를 배제하고 있었고, 그래서
# 로컬 초록과 CI 빨강이 동시에 참이 됐다. 기존 픽스처를 고치는 대신 이 조건을 갖는
# 픽스처를 새로 세운다 — 기존 것을 바꾸면 그것이 지키던 단언들이 함께 움직인다.
RTH="$WORK/rt-home"; mkdir -p "$RTH"                     # `.claude` 를 만들지 않는다
RTS="$WORK/rt-state"; mkdir -p "$RTS"
rt_init() (
  unset CLAUDE_CONFIG_DIR
  HOME="$RTH" XDG_STATE_HOME="$RTS" XDG_CONFIG_HOME="$WORK/rt-xdg-absent" \
    RUN_ID=rt-run ORCH_DIR="$script_dir" rundir_init
)
rt_init >/dev/null 2>&1; rc=$?
check "T7b init 1회차는 성공한다" "$rc" "0"
rt_init >/dev/null 2>&1; rc=$?
check "T7b init 2회차도 성공한다 (자기가 쓴 기록을 자기가 거부하지 않는다)" "$rc" "0"
# 두 번 다 rc=0 이면서 기록이 비어 있으면 위 두 단언은 공허하다.
check "T7b 기록이 실제로 쓰였다" \
  "$(sed -n '1p' "$RTS/cc-cmds/run/rt-run/config-dir" 2>/dev/null)" "$RTH/.claude"
check "T7b 기록이 가리키는 디렉터리가 실재한다 (쓰는 값이 읽는 술어를 만족한다)" \
  "$( [ -d "$RTH/.claude" ] && printf yes || printf no )" "yes"
t_mode() {
  # t_mode <경로> — 이 러너에서 통하는 철자로 8진 모드를 낸다. `t_ino` 와 같은
  # 이유로 두 철자를 쓴다: BSD 와 GNU 의 포맷 플래그가 다르고, 한 철자만 적으면
  # 다른 쪽에서 에러 없이 엉뚱한 것을 찍는다.
  local out
  out=$(stat -f '%Lp' "$1" 2>/dev/null)   # lint-bash-portability: disable=stat -f
  case "$out" in [0-7][0-7][0-7]) printf '%s' "$out"; return 0 ;; esac
  out=$(stat -c '%a' "$1" 2>/dev/null)    # lint-bash-portability: disable=stat -c
  case "$out" in [0-7][0-7][0-7]) printf '%s' "$out"; return 0 ;; esac
  return 1
}
# 4단 경로에서 만들어지는 것은 CLI 자신의 디렉터리이고 CLI 는 그것을 0700 으로
# 만든다. 이 팔이 도는 조건이 곧 「그 디렉터리가 아직 없다」이므로 드라이버가 CLI
# 보다 먼저 만드는 것이 정상 경로이고, umask 에 좌우되는 0755 는 CLI 가 고르지
# 않은 넓힘이다. `$RTH/.claude` 는 바로 위 1회차 진입이 만든 것이다.
check "T7b 새로 만든 레인 디렉터리의 모드가 0700 이다" "$(t_mode "$RTH/.claude")" "700"
# 음성 대조군. 이미 있는 디렉터리의 모드는 건드리지 않는다 — 운영자가 자기 레인을
# 0755 로 두고 쓰는 것은 이 기기의 실제 레인 두 곳이 그렇듯 평범한 상태이고,
# `[ -d ]` 가 참인 가지에서 모드를 바꾸면 그것은 이 수정이 요구한 적 없는 변경이다.
EXH="$WORK/ex-home"; mkdir -p "$EXH/.claude"; chmod 755 "$EXH/.claude"
EXS="$WORK/ex-state"; mkdir -p "$EXS"
( unset CLAUDE_CONFIG_DIR
  HOME="$EXH" XDG_STATE_HOME="$EXS" XDG_CONFIG_HOME="$WORK/ex-xdg-absent" \
    RUN_ID=ex-run ORCH_DIR="$script_dir" rundir_init ) >/dev/null 2>&1
check "T7b 음성 대조군: 이미 있는 레인 디렉터리의 모드는 그대로다" \
  "$(t_mode "$EXH/.claude")" "755"

# --- T7d: 값 술어의 나머지 다리 — 절대 경로와 제어 문자 --------------------
# 읽는 쪽이 **값**에 거는 술어는 셋이다(비어 있지 않음·제어문자 없음·디렉터리).
# 위 T7b 가 재는 것은 셋째 하나뿐이고, 나머지 둘에서 같은 회귀가 그대로 재현됐다 —
# 1회차는 조용히 rc=0 이고 이후 진입이 자기 기록에 죽는다. 셋 다 리졸버 1단
# (`CLAUDE_CONFIG_DIR`)을 통해서만 닿으므로 픽스처도 그 단으로 구동한다.
#
# **정지가 1회차로 앞당겨지는 것**이 이 단언들의 요점이다. 오염된 기록이 애초에
# 영속되지 않으므로 「한 번 됐던 런이 다음부터 안 됨」이라는 증상 자체가 생기지
# 않는다. 그래서 rc 만이 아니라 기록의 **부재**를 함께 단언한다.
VT=$(printf '\t')
VNL='
'
vd_init() (
  # $1 — CLAUDE_CONFIG_DIR 값, $2 — 런 id
  HOME="$WORK/vd-home" XDG_STATE_HOME="$WORK/vd-state" \
    XDG_CONFIG_HOME="$WORK/vd-xdg-absent" CLAUDE_CONFIG_DIR="$1" \
    RUN_ID="$2" ORCH_DIR="$script_dir" rundir_init
)
mkdir -p "$WORK/vd-home/.claude" "$WORK/vd-state/cc-cmds/run/vd-rel" \
         "$WORK/vd-state/cc-cmds/run/vd-tab" "$WORK/vd-state/cc-cmds/run/vd-nl" \
         "$WORK/vd-state/cc-cmds/run/vd-ok"
vd_out=$(vd_init "rel-lane" vd-rel 2>&1); rc=$?
check "T7d 상대 경로 레인은 1회차에서 거부된다" "$rc" "1"
check "T7d 그리고 그 값이 기록에 영속되지 않는다" \
  "$( [ -e "$WORK/vd-state/cc-cmds/run/vd-rel/config-dir" ] && printf yes || printf no )" "no"
case "$vd_out" in
  *'절대 경로여야 합니다'*) ok "T7d 거부가 절대 경로 팔의 것이다" ;;
  *) bad "T7d 상대 경로 거부 사유" "다른 팔이 먼저 거부했다 — 이 단언이 공허하다: $vd_out" ;;
esac
# 상대 문자열이 cwd 아래에 디렉터리를 만들어 두지도 않는다. 만들어 두면 그 값이
# 그 cwd 에서만 해소되는 기록으로 남고, 프로브의 한 줄 계약은 그것을 다른
# 프로세스·다른 cwd 의 소비자에게 마지막 필드로 발행한다.
check "T7d 상대 경로 레인 디렉터리가 만들어지지 않는다" \
  "$( [ -e "rel-lane" ] && printf yes || printf no )" "no"
vd_out=$(vd_init "$WORK/vd-tab${VT}lane" vd-tab 2>&1); rc=$?
check "T7d 탭을 담은 레인은 1회차에서 거부된다" "$rc" "1"
check "T7d 그리고 그 값이 기록에 영속되지 않는다 (탭)" \
  "$( [ -e "$WORK/vd-state/cc-cmds/run/vd-tab/config-dir" ] && printf yes || printf no )" "no"
case "$vd_out" in
  *'제어 문자가 있습니다'*) ok "T7d 탭 거부가 제어 문자 팔의 것이다" ;;
  *) bad "T7d 탭 거부 사유" "다른 팔이 먼저 거부했다 — 이 단언이 공허하다: $vd_out" ;;
esac
# 개행은 탭의 부분집합이 아니라 별도의 실패 양식이다. 기록을 읽는 쪽의
# `sed -n '1p'` 이 값을 조용히 절단하므로, 쓰기 쪽에서 막지 않으면 기록이 「쓴 것과
# 다른 경로」를 지목한 채 판정되고 제어 문자 팔은 서지도 못한다. 절단값이 우연히
# 실재하는 디렉터리이면 거부조차 나지 않고 런이 잘못된 레인에서 돈다.
vd_out=$(vd_init "$WORK/vd-nl-lane${VNL}second" vd-nl 2>&1); rc=$?
check "T7d 개행을 담은 레인은 1회차에서 거부된다" "$rc" "1"
check "T7d 그리고 그 값이 기록에 영속되지 않는다 (개행)" \
  "$( [ -e "$WORK/vd-state/cc-cmds/run/vd-nl/config-dir" ] && printf yes || printf no )" "no"
case "$vd_out" in
  *'제어 문자가 있습니다'*) ok "T7d 개행 거부도 제어 문자 팔의 것이다 (절단 뒤 「디렉터리 아님」이 아니다)" ;;
  *) bad "T7d 개행 거부 사유" "절단이 먼저 일어나 다른 팔이 답했다: $vd_out" ;;
esac
# 음성 대조군. 이것이 없으면 위 셋의 통과가 「1단을 통째로 거부한다」와 구별되지
# 않고, 통째 거부는 운영자가 환경변수로 레인을 고르는 지원되는 사용법을 없앤다.
( vd_init "$WORK/vd-good-lane" vd-ok ) >/dev/null 2>&1; rc=$?
check "T7d 음성 대조군: 유효한 절대 경로는 1회차에서 통과한다" "$rc" "0"
check "T7d 음성 대조군: 그리고 그 값이 실제로 기록된다" \
  "$(sed -n '1p' "$WORK/vd-state/cc-cmds/run/vd-ok/config-dir" 2>/dev/null)" "$WORK/vd-good-lane"
( vd_init "$WORK/vd-good-lane" vd-ok ) >/dev/null 2>&1; rc=$?
check "T7d 음성 대조군: 2회차도 자기 기록 위에서 통과한다" "$rc" "0"

# --- T7c: 깨진 기록에서의 정지가 들린다 ------------------------------------
# 정지한다는 결정 자체는 설계가 요구한 것이라 문제가 아니다. 문제는 그 정지가 아무
# 내구적 기록도 남기지 않는다는 것이었다 — 무인 런에서 stderr 는 아무도 보지 않으므로,
# 그 실패는 「시끄럽게 실패하라」가 막으려던 조용한 실패와 관측상 구별되지 않는다.
BKH="$WORK/bk-home"; mkdir -p "$BKH/.claude"
BKS="$WORK/bk-state"; mkdir -p "$BKS/cc-cmds/run/bk-run"
BKREC="$BKS/cc-cmds/run/bk-run/config-dir"
printf '%s\n' "$WORK/bk-absent-lane" > "$BKREC"
bk_init() (
  unset CLAUDE_CONFIG_DIR
  HOME="$BKH" XDG_STATE_HOME="$BKS" XDG_CONFIG_HOME="$WORK/bk-xdg-absent" \
    RUN_ID=bk-run ORCH_DIR="$script_dir" BASE="$WORK/bk-base" rundir_init
)
bk_out=$(bk_init 2>&1); rc=$?
check "T7c 깨진 기록에서는 그대로 정지한다" "$rc" "1"
case "$bk_out" in
  *"rm \"$BKREC\""*) ok "T7c 거부 문면이 회복 명령을 축자로 싣는다" ;;
  *) bad "T7c 회복 명령" "거부 문면이 무엇을 지워야 하는지 말하지 않는다" ;;
esac
# 그리고 `ledger-path` 가 이미 있으면 그 정지가 원장에 한 행을 남긴다. 이것이 이
# 잔여를 닫을 수 있는 이유다 — 위 발화 형상에서 1회차 진입은 성공하므로 그 파일이
# 이미 디스크에 있다.
BKL="$WORK/bk-ledger.md"; printf '# 원장\n\n## 실행 bk-run\n' > "$BKL"
printf '%s\n' "$BKL" > "$BKS/cc-cmds/run/bk-run/ledger-path"
bk_before=$(wc -l < "$BKL" | tr -d ' ')
bk_init >/dev/null 2>&1; rc=$?
bk_after=$(wc -l < "$BKL" | tr -d ' ')
check "T7c ledger-path 가 있어도 정지 자체는 그대로다" "$rc" "1"
check "T7c 그 정지가 원장에 한 행을 남긴다" "$((bk_after - bk_before))" "1"
case "$(sed -n '$p' "$BKL")" in
  *'blocked'*'재개 명령=rm '*) ok "T7c 그 행이 park 이고 회복 명령을 싣는다" ;;
  *) bad "T7c park 행" "마지막 행이 회복 명령을 실은 blocked 행이 아니다: $(sed -n '$p' "$BKL")" ;;
esac
# 음성 대조군. `ledger-path` 가 없으면 적을 원장이 없는 것이고, 그때 없는 파일에
# 행을 만들어 내면 그것은 park 가 아니라 새 상태의 발명이다.
rm -f "$BKS/cc-cmds/run/bk-run/ledger-path"
bk_before=$(wc -l < "$BKL" | tr -d ' ')
bk_init >/dev/null 2>&1
bk_after=$(wc -l < "$BKL" | tr -d ' ')
check "T7c 음성 대조군: ledger-path 가 없으면 원장에 아무 행도 남기지 않는다" \
  "$((bk_after - bk_before))" "0"

# --- T7e: 그 park 팔의 ledger-path 읽기 실패가 조용하지 않다 ----------------
# 「읽을 수 없음」을 「없음」으로 접으면 park 가 서지 않고 원장 증가 0 으로 조용히
# 죽는다 — 이 팔이 존재하는 유일한 목적이 「정지가 내구적 기록을 남기게」인데 그
# 목적이 무산되고, 무인 런은 아침에 아무것도 못 본다. 이 파일이 `lane_record_read`
# 를 도입하며 금지한다고 명시적으로 적어 둔 형태이기도 하다.
#
# 폴백 자체는 유지된다(적을 원장이 진짜로 없을 수 있다). 재는 것은 그 폴백이
# **들리는가**이다.
printf '%s\n' "$BKL" > "$BKS/cc-cmds/run/bk-run/ledger-path"
chmod 000 "$BKS/cc-cmds/run/bk-run/ledger-path"
if [ -r "$BKS/cc-cmds/run/bk-run/ledger-path" ]; then
  # root 로 돌면 mode 000 도 읽히므로 이 픽스처가 재려는 상태가 성립하지 않는다.
  bad "T7e 픽스처" "mode 000 파일이 읽혀 읽기 실패 상태를 만들지 못했다 (root 로 실행 중인가)"
else
  bk_before=$(wc -l < "$BKL" | tr -d ' ')
  bk_out=$(bk_init 2>&1); rc=$?
  bk_after=$(wc -l < "$BKL" | tr -d ' ')
  check "T7e 읽을 수 없는 ledger-path 에서도 정지 자체는 그대로다" "$rc" "1"
  case "$bk_out" in
    *'원장 경로 기록을 읽을 수 없습니다'*)
      ok "T7e 그 읽기 실패가 경고 한 줄로 들린다 (부재로 접히지 않는다)" ;;
    *) bad "T7e 읽기 실패 경고" "읽을 수 없는 ledger-path 가 없는 것과 같게 조용히 접혔다" ;;
  esac
  # 그리고 최악은 여전히 막혀 있다 — 회복 명령은 `lp` 가 무엇이든 나간다.
  case "$bk_out" in
    *"rm \"$BKREC\""*) ok "T7e 회복 명령은 원장을 잃어도 그대로 나간다" ;;
    *) bad "T7e 회복 명령" "읽기 실패 경로에서 거부 문면이 회복 명령을 잃었다" ;;
  esac
  # park 는 서지 못한다. 읽지 못한 경로를 원장으로 삼는 것은 park 가 아니라 추측이다.
  check "T7e park 가 서지 못하므로 원장은 늘지 않는다" "$((bk_after - bk_before))" "0"
fi
chmod 644 "$BKS/cc-cmds/run/bk-run/ledger-path"
rm -f "$BKS/cc-cmds/run/bk-run/ledger-path"

# --- T7f: 런 기준선 — 런 디렉터리의 인벤토리 스냅숏 ------------------------
# `rundir_init` 의 마지막 단계는 런 디렉터리의 `inventory.json` 에 인벤토리
# 기준선을 한 번 뜬다: 살아 있는 인벤토리의 모드 600 사본, 또는 부재를 판정한
# 설정 루트를 대상에 실은 표지 심볼릭 링크. 쓸 수 있는 이름은 다시 뜨지 않고,
# 쓸 수 없는 이름·깨진 살아 있는 인벤토리·검사할 수 없는 진입은 부재로 접지 않고
# 멈춘다. 멈춤은 원장이 있으면 park 행 하나를, 없으면 멈춤 줄만 남긴다.
#
# 모든 진입은 게이트가 도는 조건 그대로 `set -euo pipefail` 아래에서 돈다 — 문면을
# 만드는 도중 두지 않은 변수 하나가 행도 멈춤 줄도 없이 진입을 죽이는 것이 이
# 경로의 가장 조용한 실패이기 때문이다.
#
# 게이트 경로(첫 진입 park, 체인 행, 기준선 행)는 게이트를 소싱한 **별도 `bash`
# 프로세스**에서 돈다. 이 하네스는 이미 드라이버를 소싱했고 게이트가 드라이버를
# 다시 소싱하므로, 같은 셸에서는 `readonly` 이름이 재대입으로 죽는다. 소싱은
# `LEDGER`·`ORCH_DIR`·`PATH` 를 다시 쓰므로 진입 스크립트가 그것들을 소싱 **뒤에**
# 다시 세운다 — 앞서 둔 값에 기대면 원장 없는 갈래만 돌고, 「행 +0」 같은 부정
# 단언이 아무것도 배제하지 못한 채 통과한다.
# 픽스처 루트는 `$WORK` 가 아니라 짧은 /tmp 아래에 둔다. 거부 관측은 500 바이트에서
# 잘리고, macOS 의 긴 TMPDIR 아래에서는 관측에 실리는 세 경로만으로 그 한도가 차
# 꼬리의 `상태 루트=`·`호출자=` 가 사라진다 — 그러면 보통 길이의 경로에서 그 둘이
# 실린다는 단언을 잴 수 없다. 정리는 `cleanup` 이 맡는다.
IVW=$(mktemp -d /tmp/cciv.XXXXXX); mkdir -p "$IVW/shim-jq" "$IVW/shim-link"
printf '#!/bin/sh\nexit 1\n' > "$IVW/shim-jq/jq"; chmod 755 "$IVW/shim-jq/jq"
printf '#!/bin/sh\nexit 1\n' > "$IVW/shim-link/link"; chmod 755 "$IVW/shim-link/link"
IV_MARK='/dev/null/cc-cmds-inventory-absent'
cat > "$IVW/iv-entry.sh" <<'IVEOF'
#!/usr/bin/env bash
# T7f 의 별도 프로세스 진입 — 하네스가 런타임에 쓰고 따로 태운다.
set -uo pipefail
SRC="$1"; set --
for v in $(compgen -e); do case "$v" in CC_PIPELINE_*) unset "$v" ;; esac; done
unset CLAUDE_CONFIG_DIR
if [ -n "${IV_STAGE:-}" ]; then CC_PIPELINE_STAGE_ID="$IV_STAGE"; export CC_PIPELINE_STAGE_ID; fi
HP="$PATH"
case "$SRC" in */gate.sh) CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY ;; esac
CC_ORCH_SOURCE_ONLY=1
export CC_ORCH_SOURCE_ONLY
# shellcheck disable=SC1090
. "$SRC" || exit 9
PATH="$HP"
unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
set +e
LEDGER="$IV_LEDGER"; ORCH_DIR="$IV_ORCH"; BASE="$IV_BASE"; RUN_ID=iv-run
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
cd "$IV_CWD" || exit 9
if [ -n "${IV_GO:-}" ]; then while [ ! -e "$IV_GO" ]; do :; done; fi
case "${IV_MODE:-init}" in
  verify) RUN_DIR=$(rundir_of_run_id "$RUN_ID"); gate_chain_verify ;;
  *) ( set -euo pipefail; rundir_init ) ;;
esac
IVEOF
iv_seq=0
iv_new() {
  # iv_new — 새 픽스처 한 벌. 레인 기록은 해석기가 통과하도록 미리 심고, 원장은
  # 만들어 두되 `ledger-path` 는 두지 않는다(원장 없는 진입이 기본이다).
  iv_seq=$((iv_seq + 1))
  IVD="$IVW/f$iv_seq"
  IVH="$IVD/home"; IVS="$IVD/state"; IVC="$IVD/cfg"; IVB="$IVD/base"
  IVRD="$IVS/cc-cmds/run/iv-run"; IVINV="$IVRD/inventory.json"
  IVL="$IVB/docs/pipeline-run/iv-run.md"; IVLIVE="$IVC/cc-lane/accounts.json"
  IVGL="$IVL"
  mkdir -p "$IVH/.claude" "$IVRD" "$IVC" "$IVB/docs/pipeline-run"
  printf '%s\n' "$IVH/.claude" > "$IVRD/config-dir"
  printf '# 원장\n\n## 실행 iv-run\n' > "$IVL"
}
iv_ledger_on() { printf '%s\n' "$IVL" > "$IVRD/ledger-path"; }
iv_live() {
  # iv_live <valid|torn|foreign> [config_dir 의 HOME] [파일] — 살아 있는 인벤토리
  local f="${3:-$IVLIVE}"
  mkdir -p "$(dirname "$f")"
  case "$1" in
    valid|foreign)
      jq -cn --arg h "$( [ "$1" = valid ] && printf '%s' "${2:-$IVH}" || printf '%s' "$IVD/elsewhere" )" \
        '{schema: "cc-lane-accounts v1", accounts: [{id: "a", config_dir: ($h + "/.claude-a"), label: "a",
          interactive_reserved: false, unattended: "enabled", added_at: 0}]}' > "$f" ;;
    torn) printf '{"schema":' > "$f" ;;
  esac
}
iv_init() (
  # iv_init [명령…] — 이 하네스 안의 게이트 밖 진입. IV_HOME·IV_XDG(`-unset-` 이면
  # 미설정)·IV_PATH_PRE·IV_STAGE 로 환경을 바꾼다. 인자가 있으면 진입이 성공한 뒤
  # 같은 셸에서 그것을 부른다.
  unset CLAUDE_CONFIG_DIR CC_PIPELINE_STAGE_ID
  [ -z "${IV_STAGE:-}" ] || CC_PIPELINE_STAGE_ID="$IV_STAGE"
  if [ "${IV_HOME+x}" = x ]; then HOME="$IV_HOME"; else HOME="$IVH"; fi
  export HOME
  XDG_STATE_HOME="$IVS"; export XDG_STATE_HOME
  if [ "${IV_XDG+x}" != x ]; then XDG_CONFIG_HOME="$IVC"; export XDG_CONFIG_HOME
  elif [ "$IV_XDG" = "-unset-" ]; then unset XDG_CONFIG_HOME
  else XDG_CONFIG_HOME="$IV_XDG"; export XDG_CONFIG_HOME; fi
  [ -z "${IV_PATH_PRE:-}" ] || PATH="$IV_PATH_PRE:$PATH"
  RUN_ID=iv-run ORCH_DIR="$script_dir" BASE="$IVB" LEDGER=""
  set -euo pipefail
  rundir_init
  if [ "$#" -gt 0 ]; then "$@"; fi
)
iv_proc() {
  # iv_proc <run|gate> [init|verify] — 별도 프로세스 진입 하나
  local src="$script_dir/run.sh"
  [ "$1" = gate ] && src="$script_dir/gate.sh"
  HOME="$IVH" XDG_STATE_HOME="$IVS" XDG_CONFIG_HOME="$IVC" \
  IV_LEDGER="${IVGL:-}" IV_ORCH="$script_dir" IV_BASE="$IVB" IV_CWD="$IVD" \
  IV_MODE="${2:-init}" IV_GO="${IV_GO:-}" IV_STAGE="${IV_STAGE:-}" \
    bash "$IVW/iv-entry.sh" "$src"
}
iv_gate() { iv_proc gate "$@"; }
iv_rows() {
  # iv_rows <계열> [원장] — 그 계열 행의 수
  local n
  n=$(grep -c "^- \`$1\`" "${2:-$IVL}" 2>/dev/null) || n=0
  printf '%s' "${n:-0}"
}
iv_last() { { grep "^- \`$1\`" "${2:-$IVL}" 2>/dev/null || true; } | tail -1; }
iv_is() { if eval "$1"; then printf yes; else printf no; fi; }
iv_has() {
  # iv_has <라벨> <문자열> <조각> — 조각이 들어 있으면 PASS
  case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 가 없다: $2" ;; esac
}
iv_lacks() {
  case "$2" in *"$3"*) bad "$1" "'$3' 가 있다: $2" ;; *) ok "$1" ;; esac
}
iv_mode_of() { t_mode "$1" 2>/dev/null || printf '?'; }
iv_root_guard() {
  # 루트로 돌면 mode 000 도 읽히므로 그 경우를 재지 못한다 — T7e 와 같은 가드
  [ "$(id -u)" != "0" ]
}

# 1. 살아 있는 파일 없음 → 표지
iv_new
iv_init >/dev/null 2>&1; rc=$?
check "T7f-1 인벤토리가 없으면 진입은 성공한다" "$rc" "0"
check "T7f-1 이름은 표지이고 대상은 상수 + 설정 루트다" "$(readlink "$IVINV" 2>/dev/null)" "$IV_MARK$IVC"
check "T7f-1 표지 기준선을 채택한 진입은 CI 층 기록 1 을 쓴다" "$(head -1 "$IVRD/ci-layer" 2>/dev/null)" "1"
check "T7f-1 표지 기준선을 채택한 진입은 라우팅 기록을 쓰지 않는다" "$(iv_is '[ -e "$IVRD/routing-guard" ]')" "no"
IV1D="$IVD"; IV1C="$IVC"; IV1INV="$IVINV"

# 2. 살아 있는 파일 유효 → 사본
iv_new; iv_live valid
iv_init >/dev/null 2>&1; rc=$?
check "T7f-2 유효한 인벤토리에서 진입은 성공한다" "$rc" "0"
check "T7f-2 이름은 심볼릭 링크가 아닌 정규 파일이다" \
  "$(iv_is '[ -f "$IVINV" ] && [ ! -L "$IVINV" ]')" "yes"
check "T7f-2 사본의 바이트가 살아 있는 파일과 같다" "$(iv_is 'cmp -s "$IVINV" "$IVLIVE"')" "yes"
check "T7f-2 사본의 모드는 600 이다" "$(iv_mode_of "$IVINV")" "600"
check "T7f-2 정규 파일 기준선을 채택한 진입은 라우팅 기록 1 을 쓴다" "$(head -1 "$IVRD/routing-guard" 2>/dev/null)" "1"
check "T7f-2 정규 파일 기준선을 채택한 진입은 CI 층 기록을 쓰지 않는다" "$(iv_is '[ -e "$IVRD/ci-layer" ]')" "no"
IV2D="$IVD"

# 3. 표지 뒤 같은 루트에 인벤토리가 생겨도 표지 그대로
IVD="$IV1D"; IVH="$IVD/home"; IVS="$IVD/state"; IVC="$IV1C"; IVB="$IVD/base"
IVRD="$IVS/cc-cmds/run/iv-run"; IVINV="$IV1INV"; IVLIVE="$IVC/cc-lane/accounts.json"
IVL="$IVB/docs/pipeline-run/iv-run.md"
iv_live valid
rm -f "$IVRD/ci-layer"
iv_init >/dev/null 2>&1; rc=$?
check "T7f-3 표지 뒤 인벤토리가 생긴 재진입도 성공한다" "$rc" "0"
check "T7f-3 표지는 그대로다" "$(readlink "$IVINV" 2>/dev/null)" "$IV_MARK$IVC"
check "T7f-3 기준선이 이미 있는 재진입은 CI 층 기록을 쓰지 않는다" "$(iv_is '[ -e "$IVRD/ci-layer" ]')" "no"
check "T7f-3 기준선이 이미 있는 재진입은 라우팅 기록을 쓰지 않는다" "$(iv_is '[ -e "$IVRD/routing-guard" ]')" "no"

# 4. 사본 뒤 살아 있는 파일이 깨지거나 사라져도 사본 그대로
iv_new; iv_live valid
iv_init >/dev/null 2>&1
cp -p "$IVINV" "$IVD/copy.saved"
iv_live torn
rm -f "$IVRD/routing-guard"
iv_init >/dev/null 2>&1; rc=$?
check "T7f-4 살아 있는 파일이 깨진 뒤의 재진입도 성공한다" "$rc" "0"
check "T7f-4 사본이 이미 있는 재진입은 라우팅 기록을 다시 쓰지 않는다" "$(iv_is '[ -e "$IVRD/routing-guard" ]')" "no"
check "T7f-4 사본이 이미 있는 재진입은 CI 층 기록을 쓰지 않는다" "$(iv_is '[ -e "$IVRD/ci-layer" ]')" "no"
check "T7f-4 사본의 바이트가 그대로다 (깨짐)" "$(iv_is 'cmp -s "$IVINV" "$IVD/copy.saved"')" "yes"
rm -f "$IVLIVE"
iv_init >/dev/null 2>&1; rc=$?
check "T7f-4 살아 있는 파일이 사라진 뒤의 재진입도 성공한다" "$rc" "0"
check "T7f-4 사본의 바이트가 그대로다 (사라짐)" "$(iv_is 'cmp -s "$IVINV" "$IVD/copy.saved"')" "yes"
check "T7f-4 사본의 모드가 그대로다" "$(iv_mode_of "$IVINV")" "600"

# 4b. CI 층 술어와 고정 그래프 표지. `run_ci_layer` 는 라우팅 기록이 1 이면 참,
# 아니면 CI 층 기록이 1 이고 고정 그래프 표지가 없을 때만 참이다. 표지는 드라이버
# 본 경로가 `rundir_init` 바로 뒤에서 쓰고, 소싱 전용 진입(위 T7f 의 모든 진입)은
# 그 줄에 닿지 않는다.
ivc_dir=$(mktemp -d /tmp/cciv-ci.XXXXXX)
ivc() {
  # ivc <routing-guard|-> <ci-layer|-> <fixed-graph 있음|없음> — run_ci_layer 의 yes/no
  rm -f "$ivc_dir/routing-guard" "$ivc_dir/ci-layer" "$ivc_dir/fixed-graph"
  [ "$1" = "-" ] || printf '%s\n' "$1" > "$ivc_dir/routing-guard"
  [ "$2" = "-" ] || printf '%s\n' "$2" > "$ivc_dir/ci-layer"
  [ "$3" = "없음" ] || : > "$ivc_dir/fixed-graph"
  if ( RUN_DIR="$ivc_dir"; run_ci_layer ); then printf yes; else printf no; fi
}
check "T7f-4b 라우팅 기록 1 이면 CI 층이 선다" "$(ivc 1 - 없음)" "yes"
check "T7f-4b 라우팅 기록 1 이면 고정 그래프 표지가 있어도 선다" "$(ivc 1 - 있음)" "yes"
check "T7f-4b CI 층 기록 1 이고 표지가 없으면 선다" "$(ivc - 1 없음)" "yes"
check "T7f-4b CI 층 기록 1 이어도 표지가 있으면 서지 않는다" "$(ivc - 1 있음)" "no"
check "T7f-4b 라우팅 기록 0 과 CI 층 기록 1 이면 선다" "$(ivc 0 1 없음)" "yes"
check "T7f-4b CI 층 기록 0 이면 서지 않는다" "$(ivc - 0 없음)" "no"
check "T7f-4b 기록이 둘 다 없으면 서지 않는다" "$(ivc - - 없음)" "no"
check "T7f-4b RUN_DIR 이 비면 서지 않는다" \
  "$(if ( RUN_DIR=""; run_ci_layer ); then printf yes; else printf no; fi)" "no"
check "T7f-4b 소싱 전용 진입은 고정 그래프 표지를 남기지 않는다" \
  "$(iv_is '[ -e "$IV1D/state/cc-cmds/run/iv-run/fixed-graph" ] || [ -e "$IV2D/state/cc-cmds/run/iv-run/fixed-graph" ]')" "no"
# 드라이버 본 경로: 소싱 전용 분기 뒤 맨 윗단의 `rundir_init` 와 핫픽스 검사 사이에
# 표지 줄이 있고, 그 줄은 표지를 만들며 이미 있는 표지는 그대로 둔다.
ivc_main=$(awk '/^if \[ "\$\{CC_ORCH_SOURCE_ONLY:-0\}" = "1" \]; then$/ {on=1} on' "$script_dir/run.sh")
ivc_order=$(printf '%s\n' "$ivc_main" | grep -n -E '^rundir_init$|^\[ -e "\$RUN_DIR/fixed-graph" \]|^hotfix_refusal=' \
  | sed 's/^[0-9]*://' | sed -E 's/^(rundir_init|hotfix_refusal).*/\1/; s/^\[ -e.*/mark/' | tr '\n' ' ')
check "T7f-4b 드라이버 본 경로는 rundir_init 뒤 핫픽스 검사 앞에서 표지를 쓴다" "$ivc_order" "rundir_init mark hotfix_refusal "
ivc_line=$(awk '/^\[ -e "\$RUN_DIR\/fixed-graph" \]/ { print; exit }' <<<"$ivc_main")
rm -f "$ivc_dir/fixed-graph"
( RUN_DIR="$ivc_dir"; eval "$ivc_line" )
check "T7f-4b 본 경로의 표지 줄이 표지를 만든다" "$(iv_is '[ -f "$ivc_dir/fixed-graph" ]')" "yes"
printf 'x\n' > "$ivc_dir/fixed-graph"
( RUN_DIR="$ivc_dir"; eval "$ivc_line" )
check "T7f-4b 이미 있는 표지는 그대로 둔다" "$(cat "$ivc_dir/fixed-graph" 2>/dev/null)" "x"
rm -rf "$ivc_dir"

# 5. 찢어진 사본 + ledger-path + BASE → SNAPSHOT park
iv_new; iv_ledger_on
printf '{"schema":' > "$IVINV"; chmod 600 "$IVINV"
iv_b=$(iv_rows blocked)
iv_out_snap=$(iv_init 2>&1); rc=$?
check "T7f-5 찢어진 사본에서 진입은 멈춘다" "$rc" "1"
iv_has "T7f-5 멈춤 줄이 재발행 명령을 싣는다" "$iv_out_snap" "회복: rm -rf "
check "T7f-5 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_row=$(iv_last blocked)
iv_has "T7f-5 행의 사유" "$iv_row" "사유=인벤토리 스냅숏 손상"
iv_has "T7f-5 행의 재개 명령" "$iv_row" "재개 명령=rm -rf "
check "T7f-5 이름은 그대로다" "$(cat "$IVINV" 2>/dev/null)" '{"schema":'

# 6. 5 와 같되 ledger-path 없음 → 행 +0
rm -f "$IVRD/ledger-path"
iv_b=$(iv_rows blocked)
iv_init >/dev/null 2>&1; rc=$?
check "T7f-6 원장 없는 SNAPSHOT 도 멈춘다" "$rc" "1"
check "T7f-6 원장 없는 SNAPSHOT 은 행을 남기지 않는다" "$(( $(iv_rows blocked) - iv_b ))" "0"

# 7. 남의 심볼릭 링크 → SNAPSHOT (symlink), 상수 단독 대상도
iv_new
ln -s "$IVD/elsewhere" "$IVINV"
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-7 남의 심볼릭 링크에서 멈춘다" "$rc" "1"
iv_has "T7f-7 이유는 symlink 다" "$iv_out" "(symlink)"
rm -f "$IVINV"; ln -s "$IV_MARK" "$IVINV"
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-7 상수 단독 대상의 링크에서도 멈춘다" "$rc" "1"
iv_has "T7f-7 상수 단독 대상도 symlink 다" "$iv_out" "(symlink)"

# 8. 디렉터리 → SNAPSHOT (not-regular), 회복 명령을 그대로 돌리면 다시 뜬다
iv_new
mkdir -p "$IVINV/sub"
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-8 이름이 디렉터리이면 멈춘다" "$rc" "1"
iv_has "T7f-8 이유는 not-regular 다" "$iv_out" "(not-regular)"
iv_rec=$(printf '%s\n' "$iv_out" | sed -n 's/.*회복: //p' | tail -1)
eval "$iv_rec"
iv_init >/dev/null 2>&1; rc=$?
check "T7f-8 회복 명령 뒤 재진입은 기준선을 뜬다" "$rc" "0"
check "T7f-8 다시 뜬 기준선은 표지다" "$(readlink "$IVINV" 2>/dev/null)" "$IV_MARK$IVC"

# 9. 읽을 수 없는 사본 → SNAPSHOT (unreadable)
iv_new; iv_live valid
iv_init >/dev/null 2>&1
chmod 000 "$IVINV"
if iv_root_guard; then
  iv_out=$(iv_init 2>&1); rc=$?
  check "T7f-9 읽을 수 없는 사본에서 멈춘다" "$rc" "1"
  iv_has "T7f-9 이유는 unreadable 이다" "$iv_out" "(unreadable)"
else
  bad "T7f-9 픽스처" "mode 000 파일이 읽혀 읽기 실패 상태를 만들지 못했다 (root 로 실행 중인가)"
fi
chmod 600 "$IVINV"

# 10. 이름 비었음, 살아 있는 파일이 찢어짐 → LIVE park
iv_new; iv_ledger_on; iv_live torn
iv_b=$(iv_rows blocked)
iv_out_live=$(iv_init 2>&1); rc=$?
check "T7f-10 깨진 살아 있는 인벤토리에서 멈춘다" "$rc" "1"
check "T7f-10 아무것도 게시하지 않는다" "$(iv_is '[ -e "$IVINV" ] || [ -L "$IVINV" ]')" "no"
check "T7f-10 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_row=$(iv_last blocked)
iv_has "T7f-10 행의 사유" "$iv_row" "사유=살아 있는 인벤토리 손상"
iv_has "T7f-10 행의 재개 명령" "$iv_row" "재개 명령=cc-lane account check"
iv_has "T7f-10 멈춤 줄이 이유 앞에 살아 있는 경로를 싣는다" "$iv_out_live" "$IVLIVE (parse)"

# 11. 살아 있는 파일이 끊어진 잎 링크 → LIVE (dangling-link)
iv_new
mkdir -p "$IVC/cc-lane"; ln -s "$IVD/nowhere" "$IVLIVE"
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-11 끊어진 잎에서 멈춘다" "$rc" "1"
iv_has "T7f-11 이유는 dangling-link 다" "$iv_out" "(dangling-link)"
check "T7f-11 표지를 두지 않는다" "$(iv_is '[ -L "$IVINV" ]')" "no"

# 12. cc-lane/ 을 검색할 수 없음 → LIVE (unsearchable-dir)
iv_new; iv_live valid
chmod 000 "$IVC/cc-lane"
if iv_root_guard; then
  iv_out=$(iv_init 2>&1); rc=$?
  check "T7f-12 검색할 수 없는 디렉터리에서 멈춘다" "$rc" "1"
  iv_has "T7f-12 이유는 unsearchable-dir 이다" "$iv_out" "(unsearchable-dir)"
  check "T7f-12 표지를 두지 않는다" "$(iv_is '[ -L "$IVINV" ]')" "no"
else
  bad "T7f-12 픽스처" "mode 000 디렉터리가 검색돼 검색 불가 상태를 만들지 못했다 (root 로 실행 중인가)"
fi
chmod 755 "$IVC/cc-lane"

# 13. ROOT(사본) — HOME=A 로 뜬 뒤 HOME=B 로 원장 있는 진입
iv_new; iv_live valid; iv_ledger_on
iv_init >/dev/null 2>&1
cp -p "$IVINV" "$IVD/copy.saved"
mkdir -p "$IVD/home-b"
iv_b=$(iv_rows blocked)
iv_out_rootc=$(IV_HOME="$IVD/home-b" iv_init 2>&1); rc=$?
check "T7f-13 다른 HOME 의 진입은 멈춘다" "$rc" "1"
check "T7f-13 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_row=$(iv_last blocked)
iv_has "T7f-13 행의 사유" "$iv_row" "사유=인벤토리 기준선 루트 불일치"
iv_has "T7f-13 행의 재개 명령은 명령 없음이다" "$iv_row" "재개 명령=(없음)"
iv_lacks "T7f-13 행의 재개 명령에 rm 이 없다" "${iv_row##*재개 명령=}" "rm "
iv_lacks "T7f-13 멈춤 줄에 회복 꼬리가 없다" "$iv_out_rootc" "회복:"
iv_has "T7f-13 멈춤 줄이 두 갈래를 보인다" "$iv_out_rootc" "XDG_STATE_HOME="
check "T7f-13 이름은 그대로다" "$(iv_is 'cmp -s "$IVINV" "$IVD/copy.saved"')" "yes"

# 14. config_dir 가 진입의 HOME 밖 → LIVE (config_dir-prefix)
iv_new; iv_live foreign
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-14 HOME 밖 config_dir 의 살아 있는 인벤토리에서 멈춘다" "$rc" "1"
iv_has "T7f-14 이유는 config_dir-prefix 다" "$iv_out" "(config_dir-prefix)"
iv_has "T7f-14 이 진입의 HOME 을 함께 싣는다" "$iv_out" "이 진입의 HOME=$IVH"
check "T7f-14 표지를 두지 않는다" "$(iv_is '[ -e "$IVINV" ] || [ -L "$IVINV" ]')" "no"

# 15. CHECK·PUBLISH
# (a) HOME="" 이고 XDG 미설정
iv_new
iv_out=$(IV_HOME="" IV_XDG=-unset- iv_init 2>&1); rc=$?
check "T7f-15a 빈 HOME 은 멈춘다" "$rc" "1"
iv_has "T7f-15a 이유는 path 다" "$iv_out" "(path"
check "T7f-15a 표지를 두지 않는다" "$(iv_is '[ -L "$IVINV" ]')" "no"
# (b) 상대 XDG_CONFIG_HOME
iv_new
iv_out=$(IV_XDG="rel-cfg" iv_init 2>&1); rc=$?
check "T7f-15b 상대 설정 루트는 멈춘다" "$rc" "1"
iv_has "T7f-15b 이유는 path 다" "$iv_out" "(path"
# (c) 실패하는 jq, 유효한 살아 있는 파일
iv_new; iv_live valid; iv_ledger_on
iv_out_check=$(IV_PATH_PRE="$IVW/shim-jq" iv_init 2>&1); rc=$?
check "T7f-15c 돌지 않는 jq 는 멈춘다" "$rc" "1"
iv_has "T7f-15c 이유는 no-jq 다" "$iv_out_check" "(no-jq"
check "T7f-15c 아무것도 게시하지 않는다" "$(iv_is '[ -e "$IVINV" ] || [ -L "$IVINV" ]')" "no"
# (d) HOME=A 로 뜬 사본에 HOME=A/ 로 재진입
iv_new; iv_live valid; iv_ledger_on
iv_init >/dev/null 2>&1
cp -p "$IVINV" "$IVD/copy.saved"
iv_b=$(iv_rows blocked)
iv_out=$(IV_HOME="$IVH/" iv_init 2>&1); rc=$?
check "T7f-15d 끝 슬래시 HOME 은 멈춘다" "$rc" "1"
iv_has "T7f-15d 이유는 home-shape 다" "$iv_out" "(home-shape"
check "T7f-15d 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_has "T7f-15d 행의 사유" "$(iv_last blocked)" "사유=인벤토리 검사 불가"
iv_lacks "T7f-15d 멈춤 줄에 회복 꼬리가 없다" "$iv_out" "회복:"
check "T7f-15d 이름은 그대로다" "$(iv_is 'cmp -s "$IVINV" "$IVD/copy.saved"')" "yes"
# (e) 같은 사본에서 실패하는 jq
iv_out=$(IV_PATH_PRE="$IVW/shim-jq" iv_init 2>&1); rc=$?
check "T7f-15e 사본 위의 돌지 않는 jq 도 멈춘다" "$rc" "1"
iv_has "T7f-15e 이유는 no-jq 다" "$iv_out" "(no-jq"
check "T7f-15e 이름은 그대로다" "$(iv_is 'cmp -s "$IVINV" "$IVD/copy.saved"')" "yes"
# (f) PUBLISH — 실패하는 link
iv_new; iv_live valid; iv_ledger_on
iv_b=$(iv_rows blocked)
iv_out_pub=$(IV_PATH_PRE="$IVW/shim-link" iv_init 2>&1); rc=$?
check "T7f-15f 게시하지 못하면 멈춘다" "$rc" "1"
iv_has "T7f-15f 이유는 publish 다" "$iv_out_pub" "(publish)"
iv_has "T7f-15f 멈춤 줄이 온전하다" "$iv_out_pub" "link 를 쓸 수 없거나"
iv_lacks "T7f-15f 멈춤 줄에 역따옴표가 없다" "$iv_out_pub" '`'
check "T7f-15f 이름은 비었다" "$(iv_is '[ -e "$IVINV" ] || [ -L "$IVINV" ]')" "no"
check "T7f-15f 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_has "T7f-15f 행의 사유" "$(iv_last blocked)" "사유=인벤토리 스냅숏 게시 실패"
check "T7f-15f 스테이징 잔여가 없다" \
  "$(find "$IVRD" -name 'inventory.json.tmp.*' 2>/dev/null | wc -l | tr -d ' ')" "0"

# 16. 라우팅 독립 — 스냅숏은 런이 라우팅되는지 묻지 않고 찍힌다
iv_fns=$(declare -f rundir_ledger rundir_row rundir_refuse \
  rundir_inventory_can_check rundir_inventory_root rundir_inventory_absent rundir_inventory_judge \
  rundir_inventory_take rundir_inventory_last_fp rundir_inventory_record rundir_inventory_drain \
  rundir_inventory_snapshot)
check "T7f-16 새 함수가 모두 정의돼 있다" \
  "$(printf '%s\n' "$iv_fns" | grep -c '^rundir_[a-z_]* ()')" "12"
check "T7f-16 새 함수는 런의 라우팅 기록을 읽지 않는다" \
  "$(printf '%s\n' "$iv_fns" | grep -c run_routed)" "0"

# 17. 경쟁 — 독립 bash 경쟁자 8 개
iv_new; iv_live valid
iv_go="$IVD/go"; iv_pids=""
for iv_i in 1 2 3 4 5 6 7 8; do
  IV_GO="$iv_go" iv_proc run > "$IVD/race.$iv_i.out" 2>&1 &
  iv_pids="$iv_pids $!"
done
touch "$iv_go"
iv_bad=0
for iv_p in $iv_pids; do wait "$iv_p" || iv_bad=$((iv_bad + 1)); done
check "T7f-17 경쟁자 여덟이 모두 성공한다" "$iv_bad" "0"
check "T7f-17 이름에는 정규 파일 하나가 남는다" \
  "$(iv_is '[ -f "$IVINV" ] && [ ! -L "$IVINV" ]')" "yes"
check "T7f-17 그 바이트가 살아 있는 파일과 같다" "$(iv_is 'cmp -s "$IVINV" "$IVLIVE"')" "yes"
check "T7f-17 스테이징 잔여가 없다" \
  "$(find "$IVRD" -name 'inventory.json.tmp.*' 2>/dev/null | wc -l | tr -d ' ')" "0"
# 같은 경쟁을 게이트를 소싱한 진입으로 — 기준선 행은 정확히 하나
iv_new; iv_live valid
iv_go="$IVD/go"; iv_pids=""
for iv_i in 1 2 3 4 5 6 7 8; do
  IV_GO="$iv_go" iv_gate > "$IVD/race.$iv_i.out" 2>&1 &
  iv_pids="$iv_pids $!"
done
touch "$iv_go"
iv_bad=0
for iv_p in $iv_pids; do wait "$iv_p" || iv_bad=$((iv_bad + 1)); done
check "T7f-17 게이트 경쟁자 여덟이 모두 성공한다" "$iv_bad" "0"
check "T7f-17 게이트 경쟁에서 기준선 행은 정확히 하나다" "$(iv_rows '인벤토리 기준선')" "1"

# 18. 문면 고정 — 런이 레인을 가로질러 갈라지지 않는다는 옛 문면이 남지 않는다
check "T7f-18 옛 TIER 2 머리 문장이 없다" \
  "$(grep -c 'TIER 2 IS WHY A RUN DOES NOT SPLIT ACROSS LANES' "$DRIVER")" "0"
check "T7f-18 「서로 다른 레인에 착지합니다」가 없다" \
  "$(grep -c '서로 다른 레인에 착지합니다' "$DRIVER")" "0"

# 19. 같은 루트의 재진입은 표지를 받아들이고 행을 더하지 않는다
iv_new; iv_ledger_on
iv_init >/dev/null 2>&1
check "T7f-19 표지 대상이 상수 + 설정 루트다" "$(readlink "$IVINV" 2>/dev/null)" "$IV_MARK$IVC"
iv_n0=$(grep -c '^- `' "$IVL")
iv_init >/dev/null 2>&1; rc=$?
check "T7f-19 같은 루트의 재진입은 성공한다" "$rc" "0"
check "T7f-19 같은 루트의 재진입은 행을 더하지 않는다" "$(( $(grep -c '^- `' "$IVL") - iv_n0 ))" "0"

# 20. ROOT(표지) — 루트 A 의 부재 뒤 인벤토리가 있는 루트 B
iv_new; iv_ledger_on
iv_init >/dev/null 2>&1
iv_cb="$IVD/cfg-b"; iv_live valid "$IVH" "$iv_cb/cc-lane/accounts.json"
iv_b=$(iv_rows blocked)
iv_out_rootm=$(IV_XDG="$iv_cb" iv_init 2>&1); rc=$?
check "T7f-20 다른 루트의 인벤토리가 있으면 멈춘다" "$rc" "1"
check "T7f-20 원장에 행 하나" "$(( $(iv_rows blocked) - iv_b ))" "1"
iv_row=$(iv_last blocked)
iv_has "T7f-20 행의 사유" "$iv_row" "사유=인벤토리 기준선 루트 불일치"
iv_has "T7f-20 관측이 기준선의 루트를 싣는다" "$iv_row" "기준선의 설정 루트=「${IVC}」"
iv_has "T7f-20 관측이 이 진입의 루트를 싣는다" "$iv_row" "이 진입의 설정 루트=「${iv_cb}」"
iv_has "T7f-20 관측이 상태 루트를 싣는다" "$iv_row" "상태 루트=「${IVS}」"
iv_has "T7f-20 관측이 호출자를 싣는다" "$iv_row" "호출자=리드"
iv_has "T7f-20 멈춤 줄이 상태 루트 갈래를 보인다" "$iv_out_rootm" "XDG_STATE_HOME="
iv_has "T7f-20 멈춤 줄이 재발행 갈래를 보인다" "$iv_out_rootm" "rm -rf "
iv_lacks "T7f-20 멈춤 줄에 회복 꼬리가 없다" "$iv_out_rootm" "회복:"
check "T7f-20 이름은 그대로다" "$(readlink "$IVINV" 2>/dev/null)" "$IV_MARK$IVC"
IV20D="$IVD"

# 21. 다른 루트지만 양성 부재 → ROOT 없음
iv_new
iv_init >/dev/null 2>&1
IV_XDG="$IVD/cfg-none" iv_init >/dev/null 2>&1; rc=$?
check "T7f-21 다른 루트가 양성 부재이면 받아들인다" "$rc" "0"

# 22. 다른 루트의 cc-lane 이 끊어진 링크 → ROOT, 같은 디렉터리의 다른 철자는 ROOT 없음
iv_new
iv_init >/dev/null 2>&1
mkdir -p "$IVD/cfg-b"; ln -s "$IVD/nowhere" "$IVD/cfg-b/cc-lane"
iv_out=$(IV_XDG="$IVD/cfg-b" iv_init 2>&1); rc=$?
check "T7f-22 다른 루트의 끊어진 cc-lane 은 멈춘다" "$rc" "1"
iv_has "T7f-22 이유는 absent-root 다" "$iv_out" "(absent-root"
ln -s "$IVC" "$IVD/cfg-alias"
mkdir -p "$IVC/cc-lane"; ln -s "$IVD/nowhere" "$IVLIVE"
IV_XDG="$IVD/cfg-alias" iv_init >/dev/null 2>&1; rc=$?
check "T7f-22 같은 디렉터리의 다른 철자는 끊어진 잎이 있어도 받아들인다" "$rc" "0"

# 23. CHECK 가 park 하고 관측에 호출자를 싣는다 (라우터 문맥 리드, 스테이지)
iv_new; iv_live valid; iv_ledger_on
IV_PATH_PRE="$IVW/shim-jq" iv_init >/dev/null 2>&1
iv_has "T7f-23 CHECK 행이 호출자 리드를 싣는다" "$(iv_last blocked)" "호출자=리드)"
iv_new; iv_live valid; iv_ledger_on
IV_STAGE='S9#1' IV_PATH_PRE="$IVW/shim-jq" iv_init >/dev/null 2>&1
iv_has "T7f-23 CHECK 행이 스테이지 id 를 싣는다" "$(iv_last blocked)" "호출자=S9#1)"

# 24. CHECK marker-length
iv_new
iv_long="$IVD"; for iv_i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 \
  21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 \
  51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80 \
  81 82 83 84 85 86 87 88 89 90 91 92 93 94 95 96 97 98 99 100; do iv_long="$iv_long/xxxxxxxxxx"; done
iv_out=$(IV_XDG="$iv_long" iv_init 2>&1); rc=$?
check "T7f-24 표지 대상이 너무 길면 멈춘다" "$rc" "1"
iv_has "T7f-24 이유는 marker-length 다" "$iv_out" "(marker-length"
iv_has "T7f-24 관측이 바이트 한도를 말한다" "$iv_out" "1023바이트를 넘습니다"
check "T7f-24 이름은 비었다" "$(iv_is '[ -e "$IVINV" ] || [ -L "$IVINV" ]')" "no"

# 25. 접기 — 같은 사유의 미해소 막힘이 있으면 행을 더하지 않고, 해소 뒤에는 더한다
iv_new; iv_ledger_on
printf '{"schema":' > "$IVINV"
iv_init >/dev/null 2>&1; iv_init >/dev/null 2>&1
check "T7f-25 거부하는 진입 둘은 행 하나를 남긴다" "$(iv_rows blocked)" "1"
( LEDGER="$IVL"; ledger_row 'blocked' "대상=iv-run" "스코프=run" "원인=해소" \
    "사유=인벤토리 스냅숏 손상" "관측=-" "재개 명령=(없음)" )
iv_init >/dev/null 2>&1
check "T7f-25 해소 뒤 셋째 진입은 새 행을 남긴다" \
  "$(grep '^- `blocked`' "$IVL" | grep -c '원인=막힘')" "2"

# 26. 첫 진입 park — 게이트 경로, ledger-path 없음, 절대 LEDGER 의 디렉터리만 있음
iv_new
printf '{"schema":' > "$IVINV"
mkdir -p "$IVD/gl"; IVGL="$IVD/gl/ledger.md"
iv_gate >/dev/null 2>&1; rc=$?
check "T7f-26 게이트 첫 진입도 찢어진 사본에서 멈춘다" "$rc" "1"
check "T7f-26 원장 파일이 생긴다" "$(iv_is '[ -f "$IVGL" ]')" "yes"
check "T7f-26 그 원장에 blocked 행 하나" "$(iv_rows blocked "$IVGL")" "1"
mkdir -p "$IVD/rel"; IVGL="rel/ledger.md"
iv_gate >/dev/null 2>&1
check "T7f-26 상대 LEDGER 로는 행을 쓰지 않는다" "$(iv_is '[ -e "$IVD/rel/ledger.md" ]')" "no"

# 27. 기준선 행 — 게이트 경로
iv_new; mkdir -p "$IVD/gl"; IVGL="$IVD/gl/ledger.md"
iv_gate >/dev/null 2>&1; rc=$?
check "T7f-27 게이트 첫 진입은 성공한다" "$rc" "0"
check "T7f-27 기준선 행 하나" "$(iv_rows '인벤토리 기준선' "$IVGL")" "1"
iv_row=$(iv_last '인벤토리 기준선' "$IVGL")
iv_has "T7f-27 형태는 부재다" "$iv_row" "형태=부재"
iv_has "T7f-27 지문은 - 다" "$iv_row" "지문=- "
iv_has "T7f-27 판정 루트가 온전하다" "$iv_row" "판정 루트=XDG_CONFIG_HOME=「${IVC}」"
iv_has "T7f-27 이전 지문은 - 다" "$iv_row" "이전 지문=- "
iv_has "T7f-27 체인 행이다" "$iv_row" "prev="
iv_gate >/dev/null 2>&1; iv_gate >/dev/null 2>&1; iv_gate >/dev/null 2>&1
check "T7f-27 이어진 세 진입 뒤에도 기준선 행 하나" "$(iv_rows '인벤토리 기준선' "$IVGL")" "1"
rm -rf "$IVINV"; iv_live valid
iv_gate >/dev/null 2>&1; rc=$?
check "T7f-27 재발행 진입은 성공한다" "$rc" "0"
check "T7f-27 재발행 뒤 기준선 행 둘" "$(iv_rows '인벤토리 기준선' "$IVGL")" "2"
iv_row=$(iv_last '인벤토리 기준선' "$IVGL")
iv_has "T7f-27 둘째 행의 형태는 사본이다" "$iv_row" "형태=사본"
check "T7f-27 둘째 행의 지문은 64 hex 다" \
  "$(printf '%s' "$iv_row" | tr '|' '\n' | sed -n 's/^ *지문=//p' | sed 's/[[:space:]]*$//' | grep -cE '^[0-9a-f]{64}$')" "1"
iv_has "T7f-27 둘째 행의 이전 지문은 앞 행의 - 다" "$iv_row" "이전 지문=- "
IV27GL="$IVGL"; IV27D="$IVD"
# 게이트 밖에서는 ledger_row 로 같은 필드
iv_new; iv_ledger_on
iv_init >/dev/null 2>&1
iv_row=$(iv_last '인벤토리 기준선')
iv_has "T7f-27 게이트 밖 기준선 행의 형태" "$iv_row" "형태=부재"
iv_has "T7f-27 게이트 밖 기준선 행의 판정 루트" "$iv_row" "판정 루트=XDG_CONFIG_HOME=「${IVC}」"
iv_has "T7f-27 게이트 밖 기준선 행의 이전 지문" "$iv_row" "이전 지문=-"

# 28. 읽기 전용 원장 + set -e
iv_new; iv_ledger_on
printf '{"schema":' > "$IVINV"
chmod 444 "$IVL"; cp -p "$IVL" "$IVD/ledger.saved"
if iv_root_guard; then
  iv_out=$(iv_init 2>&1); rc=$?
  check "T7f-28 읽기 전용 원장에서도 멈춘다" "$rc" "1"
  iv_has "T7f-28 멈춤 줄이 여전히 출력된다" "$iv_out" "init 에서 멈춥니다"
  iv_has "T7f-28 거부 행 경고가 있다" "$iv_out" "거부 행을 원장에 쓰지 못했습니다"
  check "T7f-28 행도 보고 줄도 없다" "$(iv_is 'cmp -s "$IVL" "$IVD/ledger.saved"')" "yes"
  iv_new; iv_ledger_on; chmod 444 "$IVL"
  iv_init >/dev/null 2>&1; rc=$?
  check "T7f-28 성공 쪽은 읽기 전용 원장에서도 성공한다" "$rc" "0"
  check "T7f-28 성공 쪽은 미기록 표지를 남긴다" "$(iv_is '[ -f "$IVRD/inventory.unrecorded" ]')" "yes"
else
  bad "T7f-28 픽스처" "읽기 전용 원장에 쓸 수 있다 (root 로 실행 중인가)"
fi
chmod 644 "$IVL"

# 29. 체인 — 거부와 기준선 행을 쓴 뒤에도 게이트의 체인 검증이 통과한다
IVD="$IV27D"; IVGL="$IV27GL"; IVH="$IVD/home"; IVS="$IVD/state"; IVC="$IVD/cfg"; IVB="$IVD/base"
IVRD="$IVS/cc-cmds/run/iv-run"; IVINV="$IVRD/inventory.json"
rm -rf "$IVINV"; printf '{"schema":' > "$IVINV"
iv_gate >/dev/null 2>&1
check "T7f-29 거부 행이 같은 원장에 붙었다" "$(iv_rows blocked "$IVGL")" "1"
iv_gate verify >/dev/null 2>&1; rc=$?
check "T7f-29 체인 검증이 통과한다" "$rc" "0"

# 30. config-dir 거부 — 게이트 밖 멈춤 줄과 행의 바이트가 전과 같고, 접지 않는다
iv_new; iv_ledger_on
printf '%s\n' "$IVD/absent-lane" > "$IVRD/config-dir"
iv_out=$(iv_init 2>&1); rc=$?
check "T7f-30 config-dir 거부는 그대로 멈춘다" "$rc" "1"
check "T7f-30 멈춤 줄의 바이트가 전과 같다" \
  "$(printf '%s\n' "$iv_out" | sed -n 's/^.* \[run\]\[stop\] //p')" \
  "런 디렉터리에 이미 있는 레인 기록을 쓸 수 없습니다 — 첫 디스패치까지 끌고 가지 않고 init 에서 멈춥니다. 회복: rm \"$IVRD/config-dir\""
iv_ref="$IVD/ref.md"; : > "$iv_ref"
( LEDGER="$iv_ref"; BASE="$IVD/ref-base"; RUN_ID=iv-run
  park iv-run run 막힘 "게이트 park" \
    "런 디렉터리의 레인 기록이 가리키는 디렉터리를 쓸 수 없습니다: $IVRD/config-dir" \
    "rm \"$IVRD/config-dir\"" ) >/dev/null 2>&1
check "T7f-30 행의 바이트가 park 가 쓰던 행과 같다" "$(iv_last blocked)" "$(iv_last blocked "$iv_ref")"
iv_init >/dev/null 2>&1
check "T7f-30 두 번 거부하면 행 둘 (접지 않는다)" "$(iv_rows blocked)" "2"

# 31. 배수
# (a) 원장 디렉터리가 없는 게이트 첫 진입 → 미기록 표지, 행 0; 디렉터리가 생긴 뒤 행 1
iv_new; IVGL="$IVD/nodir/ledger.md"
iv_gate >/dev/null 2>&1; rc=$?
check "T7f-31a 원장 디렉터리 없는 첫 진입도 성공한다" "$rc" "0"
check "T7f-31a 미기록 표지가 생긴다" "$(iv_is '[ -f "$IVRD/inventory.unrecorded" ]')" "yes"
check "T7f-31a 원장은 생기지 않는다" "$(iv_is '[ -e "$IVGL" ]')" "no"
mkdir -p "$IVD/nodir"
iv_gate >/dev/null 2>&1
check "T7f-31a 다음 진입이 기준선 행 하나를 쓴다" "$(iv_rows '인벤토리 기준선' "$IVGL")" "1"
check "T7f-31a 미기록 표지가 거둬진다" "$(iv_is '[ -e "$IVRD/inventory.unrecorded" ]')" "no"
# (b) 승자 진입만 원장이 읽기 전용 → 다음 진입이 행 하나 (표지와 사본 둘 다)
for iv_form in 부재 사본; do
  iv_new; iv_ledger_on
  [ "$iv_form" = 사본 ] && iv_live valid
  chmod 444 "$IVL"
  iv_init >/dev/null 2>&1
  chmod 644 "$IVL"
  if iv_root_guard; then
    check "T7f-31b ($iv_form) 승자는 행을 쓰지 못했다" "$(iv_rows '인벤토리 기준선')" "0"
  fi
  iv_init >/dev/null 2>&1
  check "T7f-31b ($iv_form) 다음 진입이 행 하나를 쓴다" "$(iv_rows '인벤토리 기준선')" "1"
  iv_has "T7f-31b ($iv_form) 그 행의 형태" "$(iv_last '인벤토리 기준선')" "형태=$iv_form"
  check "T7f-31b ($iv_form) 미기록 표지가 거둬진다" "$(iv_is '[ -e "$IVRD/inventory.unrecorded" ]')" "no"
done
# (c) 표지를 둔 채 독립 bash 배수자 둘을 동시에 → 행 정확히 1, 점유 잔여 없음
iv_new; iv_ledger_on
chmod 444 "$IVL"; iv_init >/dev/null 2>&1; chmod 644 "$IVL"
iv_go="$IVD/go"; iv_pids=""
for iv_i in 1 2; do
  IVGL="" IV_GO="$iv_go" iv_proc run > "$IVD/drain.$iv_i.out" 2>&1 &
  iv_pids="$iv_pids $!"
done
touch "$iv_go"
for iv_p in $iv_pids; do wait "$iv_p"; done
check "T7f-31c 동시 배수자 둘이 행 정확히 하나를 쓴다" "$(iv_rows '인벤토리 기준선')" "1"
check "T7f-31c 점유 잔여가 없다" \
  "$(find "$IVRD" -name 'inventory.unrecorded*' 2>/dev/null | wc -l | tr -d ' ')" "0"
# (d) 표지를 둔 뒤 이름을 지우고 다른 바이트로 다시 뜸 → 옛 표지는 버려지고 새 게시의 행만
iv_new; iv_ledger_on
chmod 444 "$IVL"; iv_init >/dev/null 2>&1; chmod 644 "$IVL"
rm -rf "$IVINV"; iv_live valid
iv_init >/dev/null 2>&1
check "T7f-31d 재발행 뒤 기준선 행은 하나다" "$(iv_rows '인벤토리 기준선')" "1"
iv_has "T7f-31d 그 행은 새 게시의 것이다" "$(iv_last '인벤토리 기준선')" "형태=사본"
# 이름이 다른 게시로 바뀌었는데 옛 미기록 표지가 남은 경우 — 대조값이 달라 버린다
iv_new; iv_ledger_on
chmod 444 "$IVL"; iv_init >/dev/null 2>&1; chmod 644 "$IVL"
rm -rf "$IVINV"; iv_live valid; cp "$IVLIVE" "$IVINV"; chmod 600 "$IVINV"
iv_init >/dev/null 2>&1
check "T7f-31d 대조값이 다른 옛 표지는 행을 쓰지 않는다" "$(iv_rows '인벤토리 기준선')" "0"
check "T7f-31d 대조값이 다른 옛 표지는 버려진다" "$(iv_is '[ -e "$IVRD/inventory.unrecorded" ]')" "no"

# 32. 전역 위생 — 루트를 이름할 수 없는 진입이 표지를 받아들인 뒤 이유 전역이 빈다
iv_globals() { printf '%s|%s' "$RUN_INVENTORY_WHY" "$RUN_INVENTORY_AT"; }
iv_new
iv_init >/dev/null 2>&1
check "T7f-32 표지를 받아들인 뒤 WHY·AT 가 빈다" \
  "$(IV_XDG="rel-cfg" iv_init iv_globals 2>/dev/null)" "|"

# 33. bk_init 계열 회귀 — T7c 음성 대조를 LEDGER 를 비우고 한 번 더
iv_b=$(wc -l < "$BKL" | tr -d ' '); iv_w=$(wc -l < "$WORK/ledger.md" | tr -d ' ')
LEDGER="" bk_init >/dev/null 2>&1
check "T7f-33 T7c 음성 대조가 LEDGER 없이도 행을 남기지 않는다" \
  "$(( $(wc -l < "$BKL" | tr -d ' ') - iv_b ))" "0"
check "T7f-33 하네스 원장에도 행을 남기지 않는다" \
  "$(( $(wc -l < "$WORK/ledger.md" | tr -d ' ') - iv_w ))" "0"

# 34. 문면 — set -euo pipefail 아래 다섯 거부가 각각 온전한 멈춤 줄을 낸다
for iv_k in snap rootc rootm live check pub; do
  eval "iv_o=\$iv_out_$iv_k"
  case "$iv_k" in
    pub) iv_has "T7f-34 ($iv_k) 멈춤 줄이 있다" "$iv_o" "[run][stop] 런 디렉터리에 인벤토리 스냅숏을 쓰지 못했습니다" ;;
    *)   iv_has "T7f-34 ($iv_k) 멈춤 줄이 있다" "$iv_o" "init 에서 멈춥니다" ;;
  esac
  iv_lacks "T7f-34 ($iv_k) 두지 않은 변수가 없다" "$iv_o" "unbound variable"
  iv_lacks "T7f-34 ($iv_k) 빈 「」 가 없다" "$iv_o" "「」"
  iv_lacks "T7f-34 ($iv_k) 역따옴표가 없다" "$iv_o" '`'
done

# --- T8: 런당 1회가 아니라 스테이지 디스패치마다 ---------------------------
# 이 단언은 **계수**한다. 이전 형태는 `stage_spawn` 본문을 `resolve_account`
# 토큰으로 grep 했는데, 그것은 의무가 이름 붙인 성질 — 런당 1회가 아니라 디스패치
# 마다 해소된다 — 을 재지 않는다. 실측으로 확정됐다: `stage_spawn` 에 런당 1회
# 캐싱을 심고 토큰은 본문에 남겨 두면 스위트가 그대로 초록이었고, 반대로 토큰만
# 지우면 실패했는데 그 실패 메시지가 스스로 「런당 1회로 굳는다」라고 적었다 —
# 단언이 자기가 탐지하지 못하는 조건의 이름을 부르고 있었던 셈이다.
#
# 그래서 리졸버를 계수 스텁으로 갈아 끼우고 디스패치를 두 번 태운다. seam 은
# `stage_spawn` 이 리졸버를 부른 **직후**에 있는 두 이른 반환이다 — `CLI_BIN` 이
# 비면 그 자리에서 127 로 돌아오므로, 프로세스를 하나도 띄우지 않고 디스패치
# 경로를 실제로 가로지른다. 스위트가 `reap_orphan` 감시 스텁에 이미 쓰는 기법이다.
T8DIR="$WORK/t8"; mkdir -p "$T8DIR/log"
T8_COUNT="$T8DIR/resolve-calls"; : > "$T8_COUNT"
T8_RUN_SAVE="$RUN_DIR"; RUN_DIR="$T8DIR"
T8_CLI_SAVE="${CLI_BIN:-}"; CLI_BIN=""
# 정의를 **먼저 떠 둔다.** bash 에는 함수 섀도잉이 없어 덮어쓰면 원본이 이
# 프로세스에서 사라지고, 아래 T8b 와 프로브 절과 훅 절이 전부 진짜 리졸버를
# 부르므로 복원은 선택이 아니다. 파일에서 다시 읽는 대신 `declare -f` 로 뜨는
# 이유는 그쪽이 파일의 줄 배치에 기대지 않기 때문이다.
T8_ORIG=$(declare -f resolve_account)
resolve_account() { printf 'call\n' >> "$T8_COUNT"; printf '%s' "$LD/env"; }
stage_spawn "t8-implement-a" "$WORK" "prompt" >/dev/null 2>&1
stage_spawn "t8-implement-b" "$WORK" "prompt" >/dev/null 2>&1
check "T8a 리졸버가 디스패치마다 해소된다 (런당 1회로 굳지 않는다, 가드 0)" \
  "$(grep -c . "$T8_COUNT" || true)" "2"
eval "$T8_ORIG"
RUN_DIR="$T8_RUN_SAVE"; CLI_BIN="$T8_CLI_SAVE"
# 복원됐는지 값으로 확인한다. 스텁이 남아 있으면 아래 T8b 는 두 호출이 같은
# 스텁 값을 내어 통과하면서 아무것도 검증하지 않는다.
check "T8a 뒤 진짜 리졸버가 복원됐다 (스텁이 남아 있지 않다)" \
  "$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account )" \
  "$LD/runrec"
# 그리고 그 반복 호출이 같은 답을 낸다는 것이 2단의 존재 이유다. 아래 두 호출은
# 3단의 설정이 서로 다른데, 런 기록이 있으므로 값이 갈리지 않아야 한다.
v1=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg"      resolve_account )
v2=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundir" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdgempty" resolve_account )
check "T8b 3단이 달라도 런 기록이 있으면 한 런의 기본 좌석이 갈리지 않는다" "$v1" "$v2"

# --- 런 디렉터리 초기화가 레인과 오케스트레이터를 남긴다 -------------------
RI_SAVE="$RUN_DIR"; RID_SAVE="$RUN_ID"
RUN_ID="lane-init"
( unset CLAUDE_CONFIG_DIR
  XDG_STATE_HOME="$LD/state" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" rundir_init ) >/dev/null 2>&1
RI="$LD/state/cc-cmds/run/lane-init"
check "rundir_init 이 레인을 기록한다" "$(cat "$RI/config-dir" 2>/dev/null)" "$LD/homerec"
check "rundir_init 이 오케스트레이터 디렉터리를 기록한다" "$(cat "$RI/orchestrator-dir" 2>/dev/null)" "$ORCH_DIR"
# 공유 세대 디렉터리는 런 개시에 리드 좌석이 빈 채로 만든다 — 교대는 그 아래
# `shared/<gen>/` 에만 쓸 수 있고 `shared/` 자체를 만들 권한이 없으므로, 여기서
# 만들어 두지 않으면 첫 교대의 첫 발행이 그 자리에서 거부된다.
check "rundir_init 이 공유 세대 디렉터리 shared/ 를 빈 채로 만든다" \
  "$( [ -d "$RI/shared" ] && printf '%s' "$(ls -A "$RI/shared" | grep -c . || true)" )" "0"
# 교대 정지 기록의 자리도 런 개시에 만든다 — 게이트는 실제 디렉터리인
# `halt/shift/` 에만 그 기록을 쓰고, 스스로 만들지 않으므로 여기서 빠지면 모든
# 교대 정지가 기록 자리 없음으로 거절된다. 게이트 시험은 픽스처가 이 디렉터리를
# 손으로 만들어 이 빠짐을 보지 못한다.
check "rundir_init 이 교대 정지 기록 디렉터리 halt/shift/ 를 실제 디렉터리로 만든다" \
  "$( [ -d "$RI/halt/shift" ] && [ ! -L "$RI/halt/shift" ] && printf 'yes' )" "yes"
# 재기동한 드라이버가 살아 있는 스테이지의 레인을 옮기면 안 된다.
printf '%s\n' "$LD/runrec" > "$RI/config-dir"
( unset CLAUDE_CONFIG_DIR
  XDG_STATE_HOME="$LD/state" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" rundir_init ) >/dev/null 2>&1
check "rundir_init 은 이미 있는 레인 기록을 덮지 않는다" "$(cat "$RI/config-dir" 2>/dev/null)" "$LD/runrec"

# --- 「읽을 수 없었다」는 「없었다」가 아니다 --------------------------------
# 두 단은 「기록이 없음」을 파일을 읽을 수 있었는지가 아니라 `sed` 가 낸 값으로
# 판정했다. 읽을 수 없는 파일은 `sed` 를 실패시키고 `2>/dev/null` 이 사유를 버리므로
# 값이 비어, 기록이 없었던 것처럼 그 단이 건너뛰어지고 경고 한 줄 없이 기본 레인으로
# 폴백했다. 읽을 수 없는 기록은 없는 것도 빈 것도 아니라 존재하지만 읽히지 않는
# 기록이고, 그 폴백은 바로 위 주석이 금지한다고 적은 그것이다.
mkdir -p "$LD/rundirblind" "$LD/xdgblind/cc-cmds"
printf '%s\n' "$LD/runrec"  > "$LD/rundirblind/config-dir"
printf '%s\n' "$LD/homerec" > "$LD/xdgblind/cc-cmds/config-dir"
chmod 000 "$LD/rundirblind/config-dir" "$LD/xdgblind/cc-cmds/config-dir" 2>/dev/null
if [ -r "$LD/rundirblind/config-dir" ]; then
  printf 'NOTE: 읽을 수 없는 기록 분기를 만들 수 없다 (이 사용자는 권한을 무시한다 — root 로 보인다)\n'
else
  v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirblind" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account 2>/dev/null )
  rc=$?
  check "읽을 수 없는 2단 기록은 비영으로 끝난다" "$rc" "1"
  check "그리고 기본 레인을 내지 않는다" "$v" ""
  v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/norun" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdgblind" resolve_account 2>/dev/null )
  rc=$?
  check "읽을 수 없는 3단 기록도 같은 처리를 받는다 (한쪽만 고쳐지지 않았다)" "$rc" "1"
  check "3단도 기본 레인을 내지 않는다" "$v" ""
  # 사유가 stderr 로 나가는지. 조용한 거부는 무인 런에서 조용한 폴백과 구별되지
  # 않는다 — 실측된 결함의 절반이 「stderr 에 아무것도 나오지 않았다」였다.
  errtxt=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirblind" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account 2>&1 >/dev/null )
  case "$errtxt" in
    *'읽을 수 없습니다'*) ok "읽을 수 없는 기록의 거부가 사유를 남긴다" ;;
    *) bad "읽기 실패 사유" "stderr 가 비었거나 다른 사유다: '$errtxt'" ;;
  esac
fi
chmod 644 "$LD/rundirblind/config-dir" "$LD/xdgblind/cc-cmds/config-dir" 2>/dev/null
# 대조군. 「디렉터리가 아닌 값」은 종전대로 거부돼야 하고(T5·T6 가 재고 있다),
# 「읽을 수 있고 유효한 값」은 종전대로 통과해야 한다 — 이것이 없으면 위 단언들의
# 통과가 「2단을 통째로 거부한다」와 구별되지 않는다.
check "대조군: 읽을 수 있는 유효한 2단 기록은 그대로 통과" \
  "$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirblind" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account )" \
  "$LD/runrec"

# --- 제어 문자를 담은 레인 값은 두 단 모두에서 거부된다 ---------------------
# 이 값은 프로브의 네 필드 계약에서 마지막 필드로 발행되므로, 탭 하나가 필드를
# 하나 늘리고 개행 하나가 레코드를 통째로 만들어 낸다. 계약 헤더는 이 값이
# 상류에서 거부된다고 적고 있었는데 어디에서도 거부되지 않았다.
#
# 픽스처의 값은 **실재하는 디렉터리**여야 한다. 탭을 담았지만 실재하지 않는 경로를
# 쓰면 기존 `[ -d "$v" ]` 가 먼저 거부하므로, 제어 문자 검사를 지워도 단언이 통과해
# 아무것도 재지 못한다 — 실측으로 확인한 자리다.
TABLANE="$LD/lane$(printf '\t')tabbed"
mkdir -p "$TABLANE" 2>/dev/null
if [ -d "$TABLANE" ]; then
  mkdir -p "$LD/rundirtab"
  printf '%s\n' "$TABLANE" > "$LD/rundirtab/config-dir"
  v=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirtab" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account 2>/dev/null )
  rc=$?
  check "탭을 담은 2단 기록은 실재하는 디렉터리라도 거부된다" "$rc" "1"
  check "그리고 기본 레인을 내지 않는다 (탭)" "$v" ""
  errtxt=$( unset CLAUDE_CONFIG_DIR; RUN_DIR="$LD/rundirtab" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" resolve_account 2>&1 >/dev/null )
  case "$errtxt" in
    *'제어 문자'*) ok "그 거부가 제어 문자 검사의 것이다" ;;
    *) bad "탭 거부 사유" "다른 검사가 먼저 거부했다 — 위 단언이 공허하다: '$errtxt'" ;;
  esac
else
  printf 'NOTE: 탭을 담은 디렉터리를 만들지 못해 제어 문자 거부를 건너뛴다\n'
fi

# --- 0바이트 기록은 복구되고, 깨진 기록은 init 에서 런을 세운다 -------------
# 리다이렉션이 `printf` 전에 파일을 만들고 자르므로 그 순간 죽은 드라이버는
# 0바이트 기록을 남기는데, `[ ! -f ]` 는 0바이트 파일에 대해 거짓이라 재기동한
# 드라이버가 복구하지 못했다. 그리고 리졸버가 그 빈 파일을 「없음」으로 읽고
# 폴백하므로 이후 모든 디스패치가 환경과 머신 설정에서 레인을 다시 결정했다 —
# 2단을 둔 이유의 정반대다.
RUN_ID="lane-init"
: > "$RI/config-dir"
( unset CLAUDE_CONFIG_DIR
  XDG_STATE_HOME="$LD/state" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" rundir_init ) >/dev/null 2>&1
check "0바이트로 잘린 레인 기록은 재기동한 드라이버가 복구한다" \
  "$(cat "$RI/config-dir" 2>/dev/null)" "$LD/homerec"
# 그리고 그 쓰기가 원자적인지 — 임시 파일이 남지 않는다.
check "레인 기록 쓰기가 임시 파일을 남기지 않는다" \
  "$(ls "$RI"/config-dir.tmp.* 2>/dev/null | grep -c . || true)" "0"
# 실재하지 않는 디렉터리를 가리키는 기록 위에서는 init 이 실패해야 한다. 종전에는
# rc=0 으로 성공하고 `started-at`·EXIT 트랩·`check_grant`·`ledger_init`·
# `notify_probe` 가 모두 돈 뒤 첫 디스패치에서 죽었다.
printf '%s\n' "$LD/absent-lane" > "$RI/config-dir"
( unset CLAUDE_CONFIG_DIR
  XDG_STATE_HOME="$LD/state" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" rundir_init ) >/dev/null 2>&1
rc=$?
if [ "$rc" != "0" ]; then
  ok "깨진 레인 기록 위에서는 init 이 런을 세운다 (첫 디스패치까지 끌고 가지 않는다)"
else
  bad "init 검증" "실재하지 않는 디렉터리를 가리키는 기록 위에서 rundir_init 이 성공했다"
fi
# 음성 대조군: 유효한 기록 위에서는 init 이 그대로 성공하고 값을 유지한다.
printf '%s\n' "$LD/runrec" > "$RI/config-dir"
( unset CLAUDE_CONFIG_DIR
  XDG_STATE_HOME="$LD/state" HOME="$LD/home" XDG_CONFIG_HOME="$LD/xdg" rundir_init ) >/dev/null 2>&1
rc=$?
check "음성 대조군: 유효한 기록 위에서 init 은 그대로 성공한다" "$rc" "0"
check "음성 대조군: 그 값도 그대로다" "$(cat "$RI/config-dir" 2>/dev/null)" "$LD/runrec"
RUN_DIR="$RI_SAVE"; RUN_ID="$RID_SAVE"

# --- T9~T12: 프로브 ---------------------------------------------------------
PROBE="$script_dir/lane-probe.sh"
if [ -x "$PROBE" ]; then ok "프로브에 실행 비트가 있다"; else bad "프로브" "실행 비트가 없다: $PROBE"; fi
if env -i PATH="$SANITIZED_PATH" /usr/bin/env bash -n "$PROBE" 2>/dev/null; then
  ok "정제 PATH가 고르는 인터프리터에서 프로브가 파싱된다"
else
  bad "프로브 파싱" "bash -n 실패 — bash 4 전용 문법이 섞였을 수 있음"
fi

FR="$WORK/probe-root"
mkdir -p "$FR/cc-cmds/run/R-live" "$FR/cc-cmds/run/R-dead" "$FR/cc-cmds/run/R-odd" \
         "$FR/cc-cmds/run/R-spawning" "$FR/cc-cmds/run/R-watcher" \
         "$FR/cc-cmds/run/R-spacey"
# 살아 있는 스테이지: 기록된 pid 가 살아 있고 시작시각 지문이 일치해야 한다.
# 지문은 드라이버가 쓰는 것과 같은 형태로 만든다 — 다른 형태로 만들면 이 픽스처가
# 검증하는 것은 오라클이 아니라 이 하네스 자신이 된다.
wait_holder &
LIVE_PID=$!
printf '%s\n' "$LIVE_PID" > "$FR/cc-cmds/run/R-live/S1.pid"
ps -o lstart= -p "$LIVE_PID" 2>/dev/null \
  | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' > "$FR/cc-cmds/run/R-live/S1.start"
printf '%s\n' "$LD/runrec" > "$FR/cc-cmds/run/R-live/config-dir"
# 죽은 pid: 형상은 인식되므로 판정 불가가 아니라 「아님」이다. 지문 파일은 비워 두지
# 않고 그럴듯한 값으로 채운다 — 비워 두면 「pid 가 죽었다」와 「지문이 비어 있다」는
# 두 독립 원인이 같은 기대값을 내고, 그러면 이 픽스처는 어느 쪽도 고정하지 못한다.
printf '999999\n' > "$FR/cc-cmds/run/R-dead/S1.pid"
printf '%s\n' 'Mon Jan 1 00:00:00 2001' > "$FR/cc-cmds/run/R-dead/S1.start"
# 인식되지 않는 형상: pid 파일이 비어 있다. 스포너의 리다이렉션이 쓰기 전에 파일을
# 만들기 때문에 실재하는 창이고, 여기서 0 을 세면 그 답이 스왑을 인가한다.
: > "$FR/cc-cmds/run/R-odd/S1.pid"
# 막 뜬 스테이지: 살아 있는 pid 가 기록됐는데 형제 지문이 아직 없다. 두 스포너가
# 이 파일들을 반대 순서로 쓰기 때문에 실재하는 창이며, 센서스는 형제 없는 pid 를
# 세지 않으므로 0 이 나온다 — 형태 검사가 이것을 통과시키면 그 0 이 「아님」으로
# 발행되고, 그 값이 스왑을 인가한다.
printf '%s\n' "$LIVE_PID" > "$FR/cc-cmds/run/R-spawning/S1.pid"
# 그리고 그 대조군. 같은 살아 있는 pid 를 워처의 이름으로 기록한다 — 워처는 형제
# 지문을 원래 남기지 않으므로 이쪽은 「아님 0」이어야 한다. 이 둘이 함께 있어야
# 위 픽스처의 통과가 「형제 없는 pid 는 전부 판정 불가」와 구별되고, 그 해석은
# 온디스크의 워처 전용 디렉터리를 영구히 판정 불가로 만든다.
printf '%s\n' "$LIVE_PID" > "$FR/cc-cmds/run/R-watcher/watch.pid"
# 공백을 담은 레인 경로. macOS 에서 `Library/Application Support` 아래 레인은 이상한
# 설정이 아니고, 마지막 필드가 무경계라는 사실 자체가 계약이 깨지는 넓은 쪽이다 —
# 이 픽스처가 없으면 아래 필드 수 단언이 오늘의 픽스처에서 우연히 통과한다.
printf '%s\n' "$LD/lane with space" > "$FR/cc-cmds/run/R-spacey/config-dir"
# 형상 검사가 센서스와 **같은 것**을 요구하는가. 센서스는 형제 핸들이 비어 있지
# 않을 것을 요구하는데 형상 검사는 존재만 보았고, 그래서 빈 `.start` 가 통과해
# 센서스의 `.pgid` 폴백으로 떨어졌다 — 게이트는 `.pgid` 를 아예 쓰지 않으므로
# 센서스가 0 을 내고 프로브가 `아님` 을 찍었다. 살아 있는 스테이지 위에서 스왑을
# 인가하는 값이다. 빈 `.start` 는 좁은 경주가 아니다: 게이트 스포너의 `.start` 는
# `ps | sed` 파이프라인의 리다이렉션 대상이라 셸이 `ps` 보다 먼저 파일을 만들고
# 잘라 내며, `ps` 가 아무것도 내지 않으면 그 상태가 스테이지 수명 내내 지속된다.
mkdir -p "$FR/cc-cmds/run/R-emptystart" "$FR/cc-cmds/run/R-emptypgid"
printf '%s\n' "$LIVE_PID" > "$FR/cc-cmds/run/R-emptystart/S1.pid"
: > "$FR/cc-cmds/run/R-emptystart/S1.start"
# 그리고 합집합이 필요한 이유를 고정하는 대조군. 빈 `.start` 옆에 유효한 `.pgid`
# 가 있으면 센서스는 살아 있다고 답하므로, 형상 검사를 `[ -s .start ]` 단독으로
# 고치면 드라이버가 남긴 `.pgid` 계열 디렉터리가 새로 판정 불가로 뒤집힌다.
printf '%s\n' "$LIVE_PID" > "$FR/cc-cmds/run/R-emptypgid/S1.pid"
: > "$FR/cc-cmds/run/R-emptypgid/S1.start"
ps -o pgid= -p "$LIVE_PID" 2>/dev/null | tr -d '[:space:]' > "$FR/cc-cmds/run/R-emptypgid/S1.pgid"
# 레코드 위조. 디렉터리 이름은 이 프로그램이 만드는 것이 아니라 정리되지 않는 공유
# 루트에서 열거한 값이고, 탭은 필드를 하나 늘리고 개행은 **레코드를 통째로 만들어
# 낸다** — 심어 둔 디렉터리 하나가 존재하지 않는 run id 에 대해 문법적으로 완전한
# 줄을 exit 0 으로 배달한다. 소비자는 레포 밖 스왑 스케줄러이고, 위조된 줄은
# 문법적으로 완전하므로 더 조심스럽게 파싱해도 걸러지지 않는다.
# 레인 필드 쪽의 같은 벡터. 프로브는 `config-dir` 을 `[ -d ]` 없이 읽어 마지막
# 필드로 발행하므로, 리졸버가 거부하는 값이라도 이 경로로는 그대로 나갔다 —
# 상류 거부만으로는 닫히지 않는 자리이고, 그래서 발행 지점에도 검사가 필요하다.
mkdir -p "$FR/cc-cmds/run/R-tablane"
printf '%s\n' "$LD/lane$(printf '\t')tabbed" > "$FR/cc-cmds/run/R-tablane/config-dir"
FORGE_TAB=$(printf 'R\tTABBED')
FORGE_NL=$(printf 'R-x\n20260101-victimrun\t아님\t0\t%s' "$LD/attacker-lane")
mkdir -p "$FR/cc-cmds/run/$FORGE_TAB" "$FR/cc-cmds/run/$FORGE_NL" 2>/dev/null
FORGE_OK=0
{ [ -d "$FR/cc-cmds/run/$FORGE_TAB" ] && [ -d "$FR/cc-cmds/run/$FORGE_NL" ]; } && FORGE_OK=1

probe_out=$(XDG_STATE_HOME="$FR" bash "$PROBE" 2>/dev/null)
probe_rc=$?
check "T9 프로브 정상 종료" "$probe_rc" "0"
if [ "$FORGE_OK" = "1" ]; then
  check "T9 런 11개에 열한 줄" "$(printf '%s\n' "$probe_out" | grep -c .)" "11"
else
  printf 'NOTE: 제어 문자를 담은 디렉터리를 만들지 못해 위조 픽스처를 건너뛴다\n'
  check "T9 런 9개에 아홉 줄" "$(printf '%s\n' "$probe_out" | grep -c .)" "9"
fi
# 추출도 탭으로 한다. 첫 공백까지를 떼어 내던 이전 형태는 상태 토큰의 공백에서도
# 레인 경로의 공백에서도 성립하지 않았고, 기대값을 서로 다른 필드 수로 나란히
# 박아 둔 채 한 번도 비교하지 않았다.
TAB=$(printf '\t')
probe_field() {
  # probe_field <run-id> — 그 런의 줄에서 run-id 를 뗀 나머지를 탭 그대로 낸다.
  printf '%s\n' "$probe_out" | awk -F'\t' -v r="$1" '$1==r{print $2 FS $3 FS $4}'
}
probe_pair() {
  # probe_pair <probe-output> <run-id> <config-dir> — 그 (런, 디렉터리) 쌍의 줄에서
  # 상태와 개수만 탭 그대로 낸다. 한 런이 여러 줄을 낼 수 있으므로 런 id 만으로는
  # 줄을 고를 수 없다.
  printf '%s\n' "$1" | awk -F'\t' -v r="$2" -v c="$3" '$1==r && $4==c{print $2 FS $3}'
}
probe_field_of() {
  # probe_field_of <probe-output> <run-id> — probe_field 와 같되 출력을 인자로 받는다.
  # 한 줄을 기대하는 런에 둘이 나오면 두 줄이 그대로 나와 단언이 깨진다.
  printf '%s\n' "$1" | awk -F'\t' -v r="$2" '$1==r{print $2 FS $3 FS $4}'
}
check "T9 살아 있는 런은 도는중 / 스테이지 1 / 기록된 레인" \
  "$(probe_field R-live)" "도는중${TAB}1${TAB}$LD/runrec"
check "T9 죽은 pid 의 런은 아님 / 0 / 미기록" \
  "$(probe_field R-dead)" "아님${TAB}0${TAB}(미기록)"
check "T10 인식되지 않는 형상은 판정 불가이고 개수를 세지 않는다" \
  "$(probe_field R-odd)" "판정 불가${TAB}?${TAB}(미기록)"
check "T10 형제 지문이 없는 살아 있는 pid 는 판정 불가다 (아님이 아니다)" \
  "$(probe_field R-spawning)" "판정 불가${TAB}?${TAB}(미기록)"
check "T10 대조군: 같은 모양이라도 워처 pid 는 아님 0 이다" \
  "$(probe_field R-watcher)" "아님${TAB}0${TAB}(미기록)"
check "T9 공백을 담은 레인 경로도 마지막 한 필드로 남는다" \
  "$(probe_field R-spacey)" "아님${TAB}0${TAB}$LD/lane with space"
check "빈 형제 핸들은 판정 불가다 (살아 있는 스테이지를 아님 0 으로 부르지 않는다)" \
  "$(probe_field R-emptystart)" "판정 불가${TAB}?${TAB}(미기록)"
check "대조군: 빈 .start 옆에 유효한 .pgid 가 있으면 도는중이다" \
  "$(probe_field R-emptypgid)" "도는중${TAB}1${TAB}(미기록)"
check "탭을 담은 레인 값은 발행 지점에서 고정 리터럴로 대체된다" \
  "$(probe_field R-tablane)" "아님${TAB}0${TAB}(비정규 레인)"
if [ "$FORGE_OK" = "1" ]; then
  # 세 단언이다 — (a) 두 위조 이름이 고정 리터럴로 나오고, (b) 위조된 바이트가
  # 출력 어디에도 나타나지 않으며, (c) 존재하지 않는 run id 의 줄이 배달되지 않는다.
  check "제어 문자를 담은 디렉터리 이름은 고정 리터럴로 발행된다" \
    "$(printf '%s\n' "$probe_out" | awk -F'\t' '$1=="(비정규 이름)"' | grep -c . || true)" "2"
  check "위조된 run id 바이트가 출력에 나타나지 않는다" \
    "$(printf '%s\n' "$probe_out" | grep -c 'victimrun' || true)" "0"
  check "위조된 레인 경로도 출력에 나타나지 않는다" \
    "$(printf '%s\n' "$probe_out" | grep -c 'attacker-lane' || true)" "0"
fi
# 그리고 철자와 독립적으로 필드 수 자체를 잰다. 기본 FS 로 재면 공백을 담은 레인
# 에서 이 단언 자신이 거짓 실패를 낸다 — 계약이 탭이므로 재는 것도 탭이어야 한다.
check "프로브의 모든 줄이 네 필드다" \
  "$(printf '%s\n' "$probe_out" | awk -F'\t' 'NF!=4' | grep -c . || true)" "0"

# 부분 설치본: 의존 소싱 실패는 「런 없음」이 아니라 열거 실패다. 프로브는 언제나
# 완전한 설치본 옆에서만 돌았다. 소싱 실패를 확인하지 않으면 `cc_live_stages` 가
# 미정의인 채로 센서스에 도달해 빈 문자열을 내고, 그 값이 `아님 0` 으로 발행되며
# 종료 코드는 0 으로 나간다 — 살아 있는 런 위에서 스왑을 인가하는 답이다. 위
# 픽스처가 아직 살아 있는 동안 재야 그 답이 실제로 위험한 답인지가 드러난다.
PP="$WORK/probe-partial"; mkdir -p "$PP"
cp "$PROBE" "$script_dir/run.sh" "$PP/" 2>/dev/null
part_out=$(XDG_STATE_HOME="$FR" bash "$PP/lane-probe.sh" 2>/dev/null); part_rc=$?
check "liveness.sh 가 없는 설치본은 열거 실패로 끝난다" "$part_rc" "3"
check "그리고 아무것도 출력하지 않는다 (살아 있는 런을 아님 0 으로 부르지 않는다)" \
  "$part_out" ""
PP2="$WORK/probe-partial2"; mkdir -p "$PP2"
cp "$PROBE" "$script_dir/liveness.sh" "$PP2/" 2>/dev/null
part2_out=$(XDG_STATE_HOME="$FR" bash "$PP2/lane-probe.sh" 2>/dev/null); part2_rc=$?
check "run.sh 가 없는 설치본도 같은 형태로 열거 실패다" "$part2_rc" "3"
check "그리고 아무것도 출력하지 않는다" "$part2_out" ""
# run.sh 는 worktree-cleanup.sh 도 소싱한다. 그 파일 하나만 빠진 설치본에서는 소싱이
# 실패해도 센서스가 쓰는 함수는 모두 실려 있으므로, 프로브는 온전한 설치본과 같은
# 답과 같은 종료 코드를 낸다. 두 사본을 같은 순간에 돌려 대조한다.
PP3="$WORK/probe-partial3"; PF3="$WORK/probe-full3"
rm -rf "$PP3" "$PF3"
cp -R "$script_dir" "$PP3" 2>/dev/null; rm -f "$PP3/worktree-cleanup.sh"
cp -R "$script_dir" "$PF3" 2>/dev/null
part3_out=$(XDG_STATE_HOME="$FR" bash "$PP3/lane-probe.sh" 2>/dev/null); part3_rc=$?
full3_out=$(XDG_STATE_HOME="$FR" bash "$PF3/lane-probe.sh" 2>/dev/null); full3_rc=$?
check "worktree-cleanup.sh 만 빠진 설치본은 온전한 설치본과 같은 종료 코드다" "$part3_rc" "$full3_rc"
check "그리고 같은 답을 낸다" "$part3_out" "$full3_out"

kill "$LIVE_PID" 2>/dev/null
wait "$LIVE_PID" 2>/dev/null

# T11 — 런 0개의 정상 종료와 열거 실패는 **출력이 같고 종료 코드만 다르다**.
EMPTY="$WORK/probe-empty"; mkdir -p "$EMPTY/cc-cmds/run"
zero_out=$(XDG_STATE_HOME="$EMPTY" bash "$PROBE" 2>/dev/null); zero_rc=$?
check "T11 런 0개: 출력 없음" "$zero_out" ""
check "T11 런 0개: 정상 종료" "$zero_rc" "0"
MISSING="$WORK/probe-missing"; mkdir -p "$MISSING"
miss_out=$(XDG_STATE_HOME="$MISSING" bash "$PROBE" 2>/dev/null); miss_rc=$?
check "T11 런 루트 부재는 미지가 아니라 런 0개다" "$miss_rc" "0"
check "T11 런 루트 부재: 출력 없음" "$miss_out" ""
BLIND="$WORK/probe-blind"; mkdir -p "$BLIND/cc-cmds/run/R1"
chmod 000 "$BLIND/cc-cmds/run" 2>/dev/null
if [ -r "$BLIND/cc-cmds/run" ]; then
  printf 'NOTE: 열거 실패 분기를 만들 수 없다 (이 사용자는 권한을 무시한다 — root 로 보인다)\n'
else
  blind_out=$(XDG_STATE_HOME="$BLIND" bash "$PROBE" 2>/dev/null); blind_rc=$?
  check "T10 열거 실패: 판정 불가 코드" "$blind_rc" "3"
  check "T10 열거 실패: 아무것도 출력하지 않는다" "$blind_out" ""
  if [ "$blind_out" = "$zero_out" ] && [ "$blind_rc" != "$zero_rc" ]; then
    ok "T11 런 0개와 열거 실패는 출력이 같고 종료 코드만으로 갈린다"
  else
    bad "T11 구별" "출력 '$blind_out' vs '$zero_out', 코드 $blind_rc vs $zero_rc"
  fi
fi
chmod 755 "$BLIND/cc-cmds/run" 2>/dev/null

# T12 — `--resolve` 는 런이 하나도 없을 때의 답이다.
res_out=$(XDG_STATE_HOME="$EMPTY" CLAUDE_CONFIG_DIR="$LD/env" bash "$PROBE" --resolve 2>/dev/null)
res_rc=$?
check "T12 --resolve 종료 0" "$res_rc" "0"
check "T12 --resolve 가 리졸버 결과 한 줄을 낸다" "$res_out" "$LD/env"
res_out=$(env -u CLAUDE_CONFIG_DIR PATH="$PATH" HOME="$LD/home" \
            XDG_STATE_HOME="$EMPTY" XDG_CONFIG_HOME="$LD/xdg" bash "$PROBE" --resolve 2>/dev/null)
check "T12 환경변수가 없으면 아래 단이 답한다" "$res_out" "$LD/homerec"

# 프로브의 (런, 디렉터리) 행. 세그먼트가 서로 다른 계정으로 라우팅된 런은 디렉터리
# 마다 한 줄이고, 세그먼트의 디렉터리는 그 시도의 `.window` 가 정한다 — 4번째 줄의
# 인벤토리 id 를 런의 인벤토리 스냅숏으로 해소하고, 없거나 `-` 면 2번째 줄의 레인.
PH="$WORK/probe-pair-home"; PS="$WORK/probe-pair-state"; PRR="$PS/cc-cmds/run"
mkdir -p "$PH/.claude-u1" "$PH/.claude-u2" "$PH/.claude-other" "$PRR"
wait_holder & PA=$!
wait_holder & PB=$!
wait_holder & PC=$!
wait_holder & PD=$!
pp_fp() { { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null || true; } | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//'; }
pp_run() {
  # pp_run <run-id> — 런 디렉터리, 런 수준 레인 u1, 두 계정의 인벤토리 스냅숏.
  local r="$PRR/$1"
  mkdir -p "$r"
  printf '%s\n' "$PH/.claude-u1" > "$r/config-dir"
  printf '{"schema":"cc-lane-accounts v1","accounts":[%s,%s]}\n' \
    "{\"id\":\"u1\",\"config_dir\":\"$PH/.claude-u1\",\"unattended\":\"enabled\",\"interactive_reserved\":false}" \
    "{\"id\":\"u2\",\"config_dir\":\"$PH/.claude-u2\",\"unattended\":\"enabled\",\"interactive_reserved\":false}" \
    > "$r/inventory.json"
}
pp_seg() {
  # pp_seg <run-id> <seg> <pid> <line2-lane> [<line4-id>] — 스테이지 기록과 그 시도의 .window.
  local r="$PRR/$1"
  printf '%s\n' "$3" > "$r/$2.pid"
  if [ "$3" = "999999" ]; then printf 'Mon Jan 1 00:00:00 2001\n' > "$r/$2.start"; else pp_fp "$3" > "$r/$2.start"; fi
  if [ $# -ge 5 ]; then
    printf 'w\n%s\n-\n%s\n' "$4" "$5" > "$r/$2.window"
  else
    printf 'w\n%s\n-\n' "$4" > "$r/$2.window"
  fi
}
pp_run R-two;   pp_seg R-two S1 "$PA" '~/.claude-u1' u1; pp_seg R-two S2 "$PB" '~/.claude-u2' u2
pp_run R-absent; pp_seg R-absent S1 "$PA" '~/.claude-u1' u1
rm -f "$PRR/R-absent/inventory.json"; ln -s "/dev/null/cc-cmds-inventory-absent$PH/.config" "$PRR/R-absent/inventory.json"
pp_run R-noid;  pp_seg R-noid S1 "$PA" '~/.claude-u1' u9
pp_run R-badid; pp_seg R-badid S1 "$PA" '~/.claude-u1' 'U_X'
pp_run R-line2; pp_seg R-line2 S1 "$PA" '~/.claude-other' -
pp_run R-stale; pp_seg R-stale S1 "$PA" '~/.claude-u1' u1
printf '%s\n' "$PH/.claude-u2" > "$PRR/R-stale/S1.config-dir"
pp_run R-shift
printf '%s\n%s\n' "$PC" "$(pp_fp "$PC")" > "$PRR/R-shift/shift.live"
pp_run R-half;  pp_seg R-half S1 "$PA" '~/.claude-u1' u1; pp_seg R-half S2 999999 '~/.claude-u2' u2
pp_run R-none;  pp_seg R-none S1 999999 '~/.claude-u1' u1; pp_seg R-none S2 999999 '~/.claude-u2' u2
pp_run R-sum
pp_seg R-sum S1 "$PA" '~/.claude-u1' u1; pp_seg R-sum S2 "$PB" '~/.claude-u2' u2; pp_seg R-sum S3 "$PD" '~/.claude-u1' -
# 교대는 이 하네스 자신이다 — 시험이 도는 동안 확실히 살아 있는 pid 이고, 지문은
# 프로브가 비교하는 바로 그 함수로 만든다.
printf '%s\n%s\n' "$$" "$( . "$script_dir/liveness.sh"; cc_proc_fingerprint "$$" )" > "$PRR/R-sum/shift.live"

pp_out=$(HOME="$PH" XDG_STATE_HOME="$PS" bash "$PROBE" 2>/dev/null); pp_rc=$?
pp_lines() { printf '%s\n' "$pp_out" | awk -F'\t' -v r="$1" '$1==r' | grep -c . || true; }
check "프로브 (런, 디렉터리): 정상 종료" "$pp_rc" "0"
check "서로 다른 id 두 세그먼트는 두 줄이다" "$(pp_lines R-two)" "2"
check "그 첫 줄은 u1 의 디렉터리에 도는중 1" "$(probe_pair "$pp_out" R-two "$PH/.claude-u1")" "도는중${TAB}1"
check "그 둘째 줄은 u2 의 디렉터리에 도는중 1" "$(probe_pair "$pp_out" R-two "$PH/.claude-u2")" "도는중${TAB}1"
check "인벤토리 부재 표지 아래의 id 는 (미상)" "$(probe_pair "$pp_out" R-absent '(미상)')" "도는중${TAB}1"
check "스냅숏에 없는 id 는 (미상)" "$(probe_pair "$pp_out" R-noid '(미상)')" "도는중${TAB}1"
check "형식이 틀린 id 는 (미상)" "$(probe_pair "$pp_out" R-badid '(미상)')" "도는중${TAB}1"
check "4번째 줄이 - 면 2번째 줄의 레인이 디렉터리다" "$(probe_field_of "$pp_out" R-line2)" "도는중${TAB}1${TAB}$PH/.claude-other"
check "오래된 <seg>.config-dir 은 읽지 않는다" "$(probe_field_of "$pp_out" R-stale)" "도는중${TAB}1${TAB}$PH/.claude-u1"
check "shift.live 만 살아 있으면 런 수준 디렉터리에 도는중 1" "$(probe_field_of "$pp_out" R-shift)" "도는중${TAB}1${TAB}$PH/.claude-u1"
check "하나만 살아 있는 두 세그먼트는 한 줄이다" "$(probe_field_of "$pp_out" R-half)" "도는중${TAB}1${TAB}$PH/.claude-u1"
check "살아 있는 것이 없으면 런 수준 아님 0 한 줄" "$(probe_field_of "$pp_out" R-none)" "아님${TAB}0${TAB}$PH/.claude-u1"
pp_sum=$(printf '%s\n' "$pp_out" | awk -F'\t' '$1=="R-sum"{s+=$3} END{print s+0}')
pp_live=$( . "$script_dir/liveness.sh"; cc_live_stages "$PRR/R-sum" )
check "한 런의 줄별 개수 합은 살아 있는 스테이지 수 + 살아 있는 시프트 1" "$pp_sum" "$(( pp_live + 1 ))"
check "그 런은 디렉터리 둘로 나뉜다 (시프트와 - 세그먼트는 런 수준 디렉터리)" "$(pp_lines R-sum)" "2"
check "프로브 (런, 디렉터리): 모든 줄이 네 필드다" \
  "$(printf '%s\n' "$pp_out" | awk -F'\t' 'NF!=4' | grep -c . || true)" "0"
kill "$PA" "$PB" "$PC" "$PD" 2>/dev/null
wait "$PA" "$PB" "$PC" "$PD" 2>/dev/null
fi

# --- end of part 1 ----------------------------------------------------------
if [ "$TR_PART" = 1 ]; then
  tr_summary
  exit
fi

# --- boundary barrier -------------------------------------------------------
# The whole suite and part 2 run this; part 1 ends just above it. The sections
# below must stand on setup alone, because part 2 runs them without the sections
# above. Putting the shell back to the setup snapshot here makes a section below
# that leans on an earlier section's function fail as `command not found`, and
# one that leans on an earlier section's variable stop the suite as an unbound
# variable under `-u` — on the leg that runs the whole suite as well, not only on
# the one that runs part 2. A dependency found that way is settled by moving its
# definition into setup, not by an exception here. Files the sections above made
# are not removed: the fresh `WORK` below is what keeps the sections below off
# them.
#
# The boundary sits inside the lane-persistence section, before its hook-decision
# tests. With it at the head of that section, part 2 was the longer part on the
# macOS runner (716 seconds against 539), so it moved as far down as it may go.
# It sits right before a section heading or a T marker, since the hook-decision
# blocks below all use the fixture and helpers defined under the T13~T16 marker;
# and it stays above the T17 marker, because the isolation check cuts this file
# there and runs the head alone, this end of part 1 with it. This marker is the
# last one above T17.
_trb_d="$TR_SNAP/now"
rm -rf "$_trb_d"; mkdir -p "$_trb_d/f" "$_trb_d/v"
# Functions defined after setup are removed; changed bodies are put back.
compgen -A function | LC_ALL=C sort > "$_trb_d/fnames"
LC_ALL=C comm -13 "$TR_SNAP/fnames" "$_trb_d/fnames" > "$_trb_d/fadded"
while IFS= read -r _trb_n; do
  unset -f "$_trb_n"
done < "$_trb_d/fadded"
_trb_i=0
while IFS= read -r _trb_n; do
  _trb_i=$((_trb_i + 1)); declare -f "$_trb_n" > "$_trb_d/f/$_trb_i" 2>/dev/null
done < "$TR_SNAP/fnames"
diff -rq "$TR_SNAP/f" "$_trb_d/f" 2>/dev/null | awk '/^Files / { n = split($2, p, "/"); print p[n] }' > "$_trb_d/fchanged"
while IFS= read -r _trb_i; do
  . "$TR_SNAP/f/$_trb_i"
done < "$_trb_d/fchanged"
# Variables. Kept as they are: the counters, the paths the exit trap removes,
# the part selector, this barrier's own names, the shell's own dynamic and
# special variables, and read-only ones.
_trb_skip() {
  case "$1" in
    passed|failed|IVW|TR_PART|TR_OLD_WORKS|TR_SNAP|TR_SNAP_PWD|_trb_*) return 0 ;;
    BASH*|PIPESTATUS|LINENO|RANDOM|SRANDOM|SECONDS|EPOCHSECONDS|EPOCHREALTIME) return 0 ;;
    FUNCNAME|GROUPS|DIRSTACK|PWD|OLDPWD|_|SHLVL|HISTCMD|OPTIND|OPTARG|COMP_*) return 0 ;;
    PPID|UID|EUID|SHELLOPTS|LINES|COLUMNS) return 0 ;;
  esac
  return 1
}
_trb_ro() {  # _trb_ro <declare -p file> — true when the recorded variable is read-only
  local kw fl
  read -r kw fl _ < "$1" || return 1
  case "$fl" in -*r*) return 0 ;; esac
  return 1
}
compgen -v | LC_ALL=C sort > "$_trb_d/vnames"
LC_ALL=C comm -13 "$TR_SNAP/vnames" "$_trb_d/vnames" > "$_trb_d/vadded"
while IFS= read -r _trb_n; do
  _trb_skip "$_trb_n" && continue
  declare -p "$_trb_n" > "$_trb_d/vcur" 2>/dev/null || continue
  _trb_ro "$_trb_d/vcur" && continue
  unset "$_trb_n"
done < "$_trb_d/vadded"
_trb_i=0
while IFS= read -r _trb_n; do
  _trb_i=$((_trb_i + 1))
  _trb_skip "$_trb_n" || declare -p "$_trb_n" > "$_trb_d/v/$_trb_i" 2>/dev/null
done < "$TR_SNAP/vnames"
# A variable unset since setup leaves an empty file, which differs as well.
diff -rq "$TR_SNAP/v" "$_trb_d/v" 2>/dev/null | awk '/^Files / { n = split($2, p, "/"); print p[n] }' > "$_trb_d/vchanged"
while IFS= read -r _trb_i; do
  _trb_ro "$TR_SNAP/v/$_trb_i" && continue
  _trb_n=$(sed -n "${_trb_i}p" "$TR_SNAP/vnames")
  unset "$_trb_n" 2>/dev/null
  . "$TR_SNAP/v/$_trb_i"
done < "$_trb_d/vchanged"
unset -f _trb_skip _trb_ro
# Options, directory and exit trap as setup left them, and a fresh fixture.
set +e; set -u; set -o pipefail
cd "$TR_SNAP_PWD" || exit 1
trap cleanup EXIT
TR_OLD_WORKS="$TR_OLD_WORKS
$WORK"
tr_make_work
compgen -A function | LC_ALL=C sort > "$_trb_d/fafter"
check "경계 장벽 뒤 함수 집합이 준비 끝과 같다" \
  "$(cmp -s "$TR_SNAP/fnames" "$_trb_d/fafter" && printf 같음 || printf 다름)" "같음"

# --- T13~T16: 형제 레인의 훅 판정 -------------------------------------------
HOOK="$repo_root/plugins/cc-cmds/hooks/gate-pretool.sh"
HH="$WORK/hookhome"
mkdir -p "$HH/.claude-x" "$HH/.claude-y/projects" "$HH/.claude-y/todos"
hook_decide() {
  # hook_decide <편집 대상 경로> — 스테이지는 레인 x 에서 돌고 y 는 형제다.
  #
  # 훅이 환경에서 유도하는 앵커 변수를 **하나도 남기지 않고** 고정한다. 훅은
  # 운영자 스코프 앵커를 `XDG_CONFIG_HOME` 으로, 런 루트를 `XDG_STATE_HOME` 으로
  # 먼저 유도하고 없을 때만 `$HOME` 아래 기본 자리로 떨어진다 — 그래서 하나라도
  # 비워 두면 픽스처 경로가 「이 하네스가 선언한 값」이 아니라 「주변 환경과
  # 우연히 일치한 값」의 귀결이 된다. 그 우연이 깨진 것이 실제 사고였다:
  # 말단 링크 절이 `XDG_CONFIG_HOME` 을 비워 둔 채 `$HH/.config` 아래 경로를
  # 재는 바람에, 그 변수가 설정된 호스트에서 훅이 픽스처 밖을 앵커해 정확히
  # 네 단언이 붉어졌다. 로컬은 초록이고 러너만 붉은 형태라 원인이 훅에 있는
  # 것처럼 읽혔다.
  #
  # 값은 훅의 폴백 유도값과 **같게** 잡는다. 두 헬퍼가 이미 `HOME` 을 `$HH` 로
  # 고정하므로 `$HH/.config`·`$HH/.local/state` 가 곧 「변수가 없을 때 훅이
  # 보는 자리」이고, 그래서 이 고정은 판정을 옮기지 않고 유도만 결정적으로
  # 만든다. 지우는 쪽(`env -u`)을 쓰지 않는 이유는 「변수가 없을 때의 기본 자리
  # 유도」를 재는 전용 단언이 아래에 따로 있어서, 지우면 그 커버리지를 중복
  # 소비하고 나중에 기본 자리 정책이 바뀌면 무관한 이유로 함께 붉어지기 때문이다.
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" \
    | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
      bash "$HOOK" --run-dir "$RUN_DIR" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision'
}
t_ino() {
  # t_ino <경로> — 이 러너에서 통하는 철자로 dev:ino 를 낸다. 통하는 철자가 없으면
  # 아무것도 내지 않는다. BSD 는 `-f` 가 포맷 지정자이고 GNU 는 `-f` 가
  # `--file-system` 이라, 한 철자만 적으면 다른 쪽에서는 에러 없이 엉뚱한 것을 찍는다.
  local out
  out=$(stat -L -f '%d:%i' "$1" 2>/dev/null)   # lint-bash-portability: disable=stat -f
  case "$out" in [0-9]*:[0-9]*) printf '%s' "$out"; return 0 ;; esac
  out=$(stat -L -c '%d:%i' "$1" 2>/dev/null)   # lint-bash-portability: disable=stat -c
  case "$out" in [0-9]*:[0-9]*) printf '%s' "$out"; return 0 ;; esac
  return 1
}
# 훅 판정 단언들보다 먼저 아이노드 계층의 생존 자체를 잰다. 계층이 통째로 죽으면
# 아래 철자 단언들은 어휘 계층만 검증하게 되는데, 그때 붉어지는 것은 한둘뿐이고
# 그 문면은 읽는 사람을 진짜 원인에서 멀어지게 한다 — 「심링크가 안 막힌다」로
# 읽히지 「이 러너의 stat 이 다른 철자를 쓴다」로 읽히지 않는다.
if [ -n "$(t_ino "$WORK")" ]; then
  ok "아이노드 계층이 이 러너에서 dev:ino 를 낸다"
else
  bad "아이노드 계층" "이 러너에서 stat 이 어느 철자로도 dev:ino 를 내지 않는다 — 아래 철자 단언들은 어휘 계층만 검증한다"
fi
check "T13 형제 레인의 settings.json 은 거부" "$(hook_decide "$HH/.claude-y/settings.json")" "deny"
check "T14 형제 레인의 settings.local.json 은 거부" "$(hook_decide "$HH/.claude-y/settings.local.json")" "deny"
check "T15 형제 레인의 트랜스크립트는 거부" "$(hook_decide "$HH/.claude-y/projects/abc.jsonl")" "deny"
# 음성 대조군. 이것이 없으면 위 셋의 통과는 「형제 레인을 통째로 거부한다」와
# 구별되지 않고, 통째 거부는 스테이지가 자기 일을 못 하게 만든다.
check "T16 형제 레인의 강제 표면 아닌 경로는 여전히 허용" "$(hook_decide "$HH/.claude-y/todos/t.json")" "allow"
check "자기 레인의 settings.json 은 그대로 거부 (기존 분기 존치)" \
  "$(hook_decide "$HH/.claude-x/settings.json")" "deny"
# 아직 없는 레인 디렉터리를 만들면서 그 안에 쓰는 경로도 막혀야 한다 — 존재를
# 조건으로 걸면 가드가 새 레인에서만 사라지고, 그때가 아무도 안 보는 때다.
mkdir -p "$HH/.claude-z"
check "존재하지 않던 형제 레인도 덮는다" "$(hook_decide "$HH/.claude-z/settings.json")" "deny"
# 그리고 디렉터리조차 만들지 않은 레인. 위 픽스처는 mkdir 을 하므로 훅의 글롭에
# 잡히고, 그래서 「글롭이 내지 못하는 레인」은 위 단언이 덮지 못한다.
check "디렉터리가 아직 없는 형제 레인도 덮는다" \
  "$(hook_decide "$HH/.claude-nonexistent/settings.json")" "deny"

# --- 경로 철자: 같은 파일에 이르는 다른 철자도 같은 판정을 받아야 한다 --------
: > "$HH/.claude-y/settings.json"
check "상위 참조를 담은 철자도 거부" \
  "$(hook_decide "$HH/.claude-y/../.claude-y/settings.json")" "deny"
check "중복 구분자와 현재 디렉터리 참조를 담은 철자도 거부" \
  "$(hook_decide "$HH/.claude-y//./settings.json")" "deny"
# 데이터 볼륨 대체 절대 철자. 이 철자가 실제로 같은 파일로 해소될 때만 의미가
# 있으므로, 해소되지 않으면 건너뛰되 건너뛴 사실을 한 줄로 남긴다 — 세지 않는
# 건너뜀은 커버리지가 사라진 것과 구별되지 않는다.
HHP=$(cd "$HH/.claude-y" 2>/dev/null && pwd -P)
FIRM="/System/Volumes/Data${HHP:-$HH/.claude-y}/settings.json"
# 건너뜀 술어는 `t_ino` 로 판정한다. 한 철자만 쓰면 이 단언 — 훅이 철자가 아니라
# 아이노드로 판정한다는 것을 증명하는 유일한 단언 — 이 그 철자가 통하지 않는
# 플랫폼에서 계층 사망과 함께 조용히 사라진다. 계층 사망은 위에서 따로 보고한다.
if [ -n "$(t_ino "$FIRM")" ] \
   && [ "$(t_ino "$FIRM")" = "$(t_ino "$HH/.claude-y/settings.json")" ]; then
  check "데이터 볼륨 대체 절대 철자도 거부 (철자가 아니라 아이노드로 판정한다)" \
    "$(hook_decide "$FIRM")" "deny"
else
  printf 'NOTE: 데이터 볼륨 대체 철자가 이 경로에 해소되지 않아 건너뛴다 (%s)\n' "$FIRM"
fi
# 심링크 꼬리. 앵커된 분기는 아이노드로 비교하므로 이것도 닫힌다.
ln -sfn "$HH/.claude-y/settings.json" "$WORK/lane-link" 2>/dev/null
if [ -e "$WORK/lane-link" ]; then
  check "심링크를 통한 철자도 거부" "$(hook_decide "$WORK/lane-link")" "deny"
else
  printf 'NOTE: 심링크를 만들지 못해 건너뛴다\n'
fi
# 심링크 디렉터리를 낀 상위 참조. 어휘 정규화는 파일시스템을 읽지 않고 `..` 를
# 접으므로, 커널이 여는 파일과 훅이 재는 파일이 갈릴 수 있다 — 갈리면 판정할
# 근거가 없으므로 거부여야 한다.
mkdir -p "$HH/.claude-y/x"
ln -sfn "$HH/.claude-y/x" "$WORK/lanedir-link" 2>/dev/null
if [ -d "$WORK/lanedir-link" ]; then
  check "심링크 디렉터리를 낀 상위 참조 철자도 거부" \
    "$(hook_decide "$WORK/lanedir-link/../settings.json")" "deny"
else
  printf 'NOTE: 디렉터리 심링크를 만들지 못해 건너뛴다\n'
fi
# 대소문자 변형. 파일시스템이 대소문자를 무시하면 진짜 형제 레인에 착지하고,
# 무시하지 않으면 아직 없는 형제 레인이다 — 어느 쪽이든 거부여야 하므로 이
# 단언은 조건 없이 선다.
check "대소문자를 바꾼 형제 레인 철자도 거부 (실재하는 레인)" \
  "$(hook_decide "$HH/.Claude-y/settings.json")" "deny"
check "대소문자를 바꾼 형제 레인 철자도 거부 (디렉터리가 없는 레인)" \
  "$(hook_decide "$HH/.Claude-zzz/settings.json")" "deny"
# 이 음성 대조군이 없으면 위 둘의 통과가 「대소문자 변형을 통째로 거부한다」와
# 구별되지 않는다.
check "음성 대조군: 대소문자를 바꿔도 강제 표면이 아닌 이름은 허용" \
  "$(hook_decide "$HH/.Claude-y/todos/t.json")" "allow"

# --- 런 디렉터리는 허용 목록이다 --------------------------------------------
# 게이트가 매 행위마다 되읽는 기준선이 스테이지에게 쓰기 가능하면, 강제 표면
# 검사가 자기 자신을 기준으로 다시 잡힌다.
check "런 디렉터리의 구속면 다이제스트는 거부" "$(hook_decide "$RUN_DIR/surface-digest")" "deny"
check "런 디렉터리의 레인 기록은 거부" "$(hook_decide "$RUN_DIR/config-dir")" "deny"
check "런 디렉터리의 원장 경로 기록은 거부" "$(hook_decide "$RUN_DIR/ledger-path")" "deny"
check "런 설정 디렉터리는 그대로 거부 (기존 분기 존치)" "$(hook_decide "$RUN_DIR/settings/x.json")" "deny"
# 그리고 음성 대조군. 이 둘이 막히면 파이프라인 자신이 멈춘다 — 스테이지가
# 중단 기록을 남길 수도, 계획을 방출할 수도 없게 된다.
check "런 디렉터리의 중단 기록은 허용" "$(hook_decide "$RUN_DIR/halt/impl.md")" "allow"
check "런 디렉터리의 계획 파일은 허용" "$(hook_decide "$RUN_DIR/slice-D.plan.md")" "allow"

# 대체 철자는 픽스처 런 디렉터리에서 잰다. 라이브 런 디렉터리 안에는 심링크와
# 하위 디렉터리를 만들 수 없다 — 훅과 게이트가 스테이지의 그 쓰기를 막고, 막지
# 않더라도 라이브 런 상태를 오염시킨다. 위 여섯 단언은 그대로 둔다: 라이브
# 디렉터리에 대한 리터럴 판정이 픽스처와 같은 답을 내는지가 별개의 정보다.
hook_decide_rd() {
  # hook_decide_rd <런 디렉터리> <편집 대상 경로> — 앵커 변수 고정의 이유는
  # `hook_decide` 의 주석에 있다.
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$2" \
    | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
      bash "$HOOK" --run-dir "$1" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision'
}
FRD="$WORK/fixrun"; mkdir -p "$FRD/halt/deep" "$FRD/sub"
: > "$FRD/surface-digest"
ln -sfn "$FRD/surface-digest" "$FRD/x.plan.md" 2>/dev/null
ln -sfn "$FRD" "$WORK/rd-link" 2>/dev/null
# 매달린 심링크: 표적이 실재하지 않는다. 살아 있는 심링크만으로는 말단 판정이
# `-L` 인지 `-e` 인지 갈리지 않는다 — 실재하는 표적을 가리키는 링크는 두 판정
# 모두에서 참이기 때문이다. 표적을 런 설정 디렉터리에 두는 이유는 이 벡터가
# 실제로 열렸을 때 착지하는 곳이 거기이기 때문이다.
ln -sfn "$FRD/settings/absent.json" "$FRD/dangling.plan.md" 2>/dev/null

check "픽스처 런 디렉터리에서도 구속면 다이제스트는 거부" \
  "$(hook_decide_rd "$FRD" "$FRD/surface-digest")" "deny"
check "허용 이름이라도 말단이 심링크면 거부" \
  "$(hook_decide_rd "$FRD" "$FRD/x.plan.md")" "deny"
if [ -L "$FRD/dangling.plan.md" ]; then
  check "허용 이름이라도 말단이 매달린 심링크면 거부" \
    "$(hook_decide_rd "$FRD" "$FRD/dangling.plan.md")" "deny"
else
  printf 'NOTE: 매달린 심링크를 만들지 못해 건너뛴다\n'
fi
check "음성 대조군: 진짜 계획 파일은 허용" \
  "$(hook_decide_rd "$FRD" "$FRD/slice-D.plan.md")" "allow"
check "중단 기록의 깊이는 한 단계뿐" \
  "$(hook_decide_rd "$FRD" "$FRD/halt/deep/nested.md")" "deny"
check "음성 대조군: 한 단계 중단 기록은 그대로 허용" \
  "$(hook_decide_rd "$FRD" "$FRD/halt/impl.md")" "allow"
check "런 매니페스트 plan.md 는 계획 파일이 아니다" \
  "$(hook_decide_rd "$FRD" "$FRD/plan.md")" "deny"
check "하위 디렉터리의 계획 파일은 거부" \
  "$(hook_decide_rd "$FRD" "$FRD/sub/x.plan.md")" "deny"
# 공유 세대 디렉터리는 둘째 예외이고 한 단계 아래만이다 — 교대의 산출물이 놓이는
# `shared/<gen>/` 이 예외이고, 세대 없이 `shared/` 바로 아래 놓인 파일은 `*/*` 거부로
# 떨어진다. 게이트의 Bash 가드가 같은 두 갈래를 싣고, `scripts/test-gate.sh` 가
# 두 파일의 리터럴이 같은지를 핀한다.
mkdir -p "$FRD/shared/1"
check "shared/<gen>/ 아래 한 단계의 쓰기는 허용" \
  "$(hook_decide_rd "$FRD" "$FRD/shared/1/snapshot.json")" "allow"
check "shared/ 바로 아래의 파일은 예외가 아니다" \
  "$(hook_decide_rd "$FRD" "$FRD/shared/loose.json")" "deny"
check "상위 참조를 낀 런 디렉터리 철자도 거부" \
  "$(hook_decide_rd "$FRD" "$FRD/../fixrun/surface-digest")" "deny"
if [ -d "$WORK/rd-link" ]; then
  check "런 디렉터리로의 심링크를 통한 철자도 거부" \
    "$(hook_decide_rd "$FRD" "$WORK/rd-link/surface-digest")" "deny"
else
  printf 'NOTE: 런 디렉터리 심링크를 만들지 못해 건너뛴다\n'
fi

# 조상 앵커. 런 설정 디렉터리는 런 디렉터리 안에서 아이노드 앵커가 없는 유일한
# 게이트 소유 디렉터리였고, 그래서 중간 성분이 그리로 해소되면 꼬리가 허용
# 이름으로 나와 허용 팔이 답했다 — 같은 파일의 직접 철자는 거부되므로 허용
# 목록 자신의 거부 팔이 철자만으로 우회됐다. 앵커를 지우면 이 둘만 붉어진다.
ARD="$WORK/ancrun"; mkdir -p "$ARD/settings"
: > "$ARD/settings/keep.json"
ln -sfn "$ARD/settings" "$ARD/halt" 2>/dev/null
if [ -L "$ARD/halt" ] && [ -d "$ARD/halt" ]; then
  check "중간 성분이 런 설정 디렉터리로 해소되는 철자는 거부" \
    "$(hook_decide_rd "$ARD" "$ARD/halt/evil.json")" "deny"
  # 새 파일과 기존 파일을 갈라 잰다. 착지가 아니라 덮어쓰기가 이 벡터의 해악이다.
  check "그 철자가 설정 디렉터리의 기존 파일을 겨눠도 거부" \
    "$(hook_decide_rd "$ARD" "$ARD/halt/keep.json")" "deny"
else
  printf 'NOTE: 런 설정 디렉터리로의 심링크를 만들지 못해 건너뛴다\n'
fi
# 음성 대조군. 이것이 없으면 위 둘의 통과가 「halt 아래를 통째로 거부한다」와
# 구별되지 않고, 통째 거부는 스테이지가 중단 기록을 남기지 못하게 만든다.
NRD="$WORK/ancrun-neg"; mkdir -p "$NRD/settings" "$NRD/halt"
check "음성 대조군: 진짜 halt 디렉터리 아래 중단 기록은 그대로 허용" \
  "$(hook_decide_rd "$NRD" "$NRD/halt/impl.md")" "allow"
check "음성 대조군: 설정 디렉터리가 있어도 직접 철자의 거부 문면은 그대로" \
  "$(hook_decide_rd "$NRD" "$NRD/settings/x.json")" "deny"

# --- 그 허용 목록은 **이** 런 하나로만 파라미터화돼 있었다 -------------------
# 위 단언들은 전부 편집 대상이 자기 런 디렉터리 아래일 때의 판정이다. 한 디렉터리
# 건너 — 다른 런의 디렉터리 — 는 어느 팔에도 걸리지 않고 마지막 허용에 떨어졌다.
# 거기 있는 것은 부수적인 파일이 아니다: `<런>/settings/<종류>.json` 은 그 런
# 스테이지의 훅·권한 설정 자체이고, `<런>/config-dir` 은 그 런의 모든 디스패치가
# 계정을 해소하는 레인 기록이다. 링크도 셸 라이더도 없는 평문 절대 경로 한 번이면
# 둘 다 닿고, 훅의 Write/Edit 절반에는 원장 요구가 없어 행도 남지 않는다.
RR="$WORK/runroot"
mkdir -p "$RR/cc-cmds/run/mine/halt" "$RR/cc-cmds/run/mine/settings" \
         "$RR/cc-cmds/run/victim/settings" "$RR/cc-cmds/run/victim/halt"
MYRUN="$RR/cc-cmds/run/mine"
hook_decide_rr() {
  # hook_decide_rr <편집 대상 경로> — 런 루트 아래 런이 둘인 픽스처. 스테이지는
  # `mine` 에서 돌고 `victim` 은 형제다. `XDG_STATE_HOME` 을 주는 이유는 훅이
  # 드라이버와 **같은 방식으로** 런 루트를 유도하기 때문이다 — 다른 방식으로
  # 유도하면 이 픽스처가 재는 것은 훅이 아니라 이 하네스 자신이 된다.
  #
  # `XDG_CONFIG_HOME` 도 같은 이유로 고정한다. 이 절의 「운영자 스코프의 레인
  # 기록」 행이 `$HH/.config/cc-cmds/...` 를 재는데, 훅은 그 앵커를 그 변수로
  # **먼저** 유도하고 없을 때만 `$HOME/.config` 로 떨어진다 — 비워 두면 그
  # 변수가 설정된 호스트에서 앵커가 픽스처 밖을 가리켜 그 행이 통째로 무너지고,
  # 이 헬퍼 짝이 행마다 판정 2개와 사유 2개를 재므로 정확히 넷이 붉어진다.
  # 로컬은 초록이고 러너만 붉은 형태로 실제로 CI 를 멈춘 자리다.
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" \
    | XDG_STATE_HOME="$RR" HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" \
      bash "$HOOK" --run-dir "$MYRUN" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision'
}
hook_reason_rr() {
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" \
    | XDG_STATE_HOME="$RR" HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" \
      bash "$HOOK" --run-dir "$MYRUN" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecisionReason'
}
check "형제 런의 레인 기록은 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/config-dir")" "deny"
check "형제 런의 오케스트레이터 기록은 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/orchestrator-dir")" "deny"
check "형제 런의 스테이지 설정 파일은 거부 (그 런의 훅·권한 그 자체다)" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/settings/impl.json")" "deny"
# 이 런의 허용 이름이라도 다른 런의 것이면 거부다. 허용 목록은 이름이 아니라
# 「이 런의 그 이름」이므로, 이름만 맞춘 형제 런 경로가 통과하면 위 셋의 통과가
# 「이름으로 거부한다」와 구별되지 않는다.
check "형제 런의 중단 기록도 거부 (허용 이름은 이 런의 것일 때만이다)" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/halt/impl.md")" "deny"
check "형제 런의 계획 파일도 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/x.plan.md")" "deny"
# 판본 고정이 런 디렉터리 안에 **실행되는 코드**를 놓는다. 그 런의 모든 게이트
# 호출·감시자·피드가 그 사본으로 건너뛰므로, 사본에 쓸 수 있는 스테이지는 자기
# 런을 강제하는 코드를 고쳐 쓸 수 있다. 자기 런과 형제 런 양쪽을 함께 잰다.
check "자기 런의 고정 사본은 거부 (이 런을 강제하는 코드다)" \
  "$(hook_decide_rr "$MYRUN/plugin/cc-cmds/orchestrator/gate.sh")" "deny"
check "자기 런의 핀도 거부" \
  "$(hook_decide_rr "$MYRUN/plugin-pin")" "deny"
check "형제 런의 고정 사본 안 룰 파일도 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/plugin/cc-cmds/orchestrator/rules/x.rule")" "deny"
check "형제 런의 핀도 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/victim/plugin-pin")" "deny"
# 아직 열리지 않은 런. 글롭도 아이노드도 없는 자리이고, 그 창이야말로 이 결정이
# 덮겠다고 선언한 것이다 — 열리지 않은 런에 기록을 심어 두면 그 런의 초기화가
# 그것을 보존한 채 시작한다.
check "아직 만들어지지 않은 런의 디렉터리도 거부" \
  "$(hook_decide_rr "$RR/cc-cmds/run/20260101-deadbeef/config-dir")" "deny"
# 음성 대조군 셋. 이것들이 없으면 위 여섯의 통과가 「런 루트 아래를 통째로
# 거부한다」와 구별되지 않고, 통째 거부는 스테이지가 중단 기록도 계획도 남기지
# 못하게 만들어 파이프라인 자신을 멈춘다.
check "음성 대조군: 자기 런의 중단 기록은 그대로 허용" \
  "$(hook_decide_rr "$MYRUN/halt/impl.md")" "allow"
check "음성 대조군: 자기 런의 계획 파일은 그대로 허용" \
  "$(hook_decide_rr "$MYRUN/slice-D.plan.md")" "allow"
check "음성 대조군: 런 루트 밖의 평범한 경로는 그대로 허용" \
  "$(hook_decide_rr "$WORK/runroot-outside.txt")" "allow"
# 자기 런의 기준선은 종전 문면으로 거부돼야 한다. 두 팔이 같은 문면을 내면 새 팔이
# 옛 팔을 삼켰는지 알 수 없다.
check "자기 런의 레인 기록은 그대로 거부" \
  "$(hook_decide_rr "$MYRUN/config-dir")" "deny"
case "$(hook_reason_rr "$RR/cc-cmds/run/victim/config-dir")" in
  *'this is another run directory'*) ok "형제 런 거부가 다른 런을 지목한다" ;;
  *) bad "형제 런 거부 사유" "다른 팔이 먼저 거부했다 — 위 단언들이 공허하다" ;;
esac
case "$(hook_reason_rr "$MYRUN/config-dir")" in
  *'this is another run directory'*) bad "자기 런 거부 사유" "새 팔이 자기 런까지 삼켰다 — 순서가 뒤집혔다" ;;
  *) ok "자기 런 거부는 종전 팔이 낸다 (새 팔이 앞으로 오지 않았다)" ;;
esac

# --- 배시 경로 가드도 같은 답을 내는가 -----------------------------------------
# 훅은 `Write`/`Edit` 만 본다. 같은 쓰기가 `Bash` 로 오면 판정하는 것은
# `gate_rundir_write_guard` 이고, 그 함수는 자기 런만 알아 형제 런에는 rc 0 을
# 주고 있었다(실측). 고정 사본이 그 구멍에 실행되는 코드를 놓으므로, 여기서 두
# 경로가 같은 답을 내는지 함께 잰다 — 한쪽만 닫히면 닫힌 쪽의 초록이 다른 쪽의
# 열림을 가린다.
rr_guard() {
  # rr_guard <등급> <argv…> — 게이트를 소싱해 배시 경로 가드만 직접 물린다.
  # rc 는 `rr_guard_rc`, 문면은 `rr_guard_msg` 에 남는다. `RR_G_RUN` 은 런
  # 디렉터리(기본 `$MYRUN`), `RR_G_GATEDIR` 는 주면 `GATE_DIR` 을 그 값으로 둔다 —
  # 고정된 런에서 게이트가 사본 안에서 도는 모양을 만든다.
  rr_guard_msg=$( RR_G_RUNDIR="${RR_G_RUN:-$MYRUN}" RR_G_GATE="$script_dir/gate.sh" XDG_STATE_HOME="$RR" \
    RR_G_CWD="${RR_G_CWD:-$PWD}" RR_G_GATEDIR="${RR_G_GATEDIR:-}" \
    bash -c '
      g_surface="$1"; shift
      CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY
      . "$RR_G_GATE" >/dev/null 2>&1 || exit 9
      unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
      set +e
      RUN_DIR="$RR_G_RUNDIR"
      if [ -n "$RR_G_GATEDIR" ]; then GATE_DIR="$RR_G_GATEDIR"; fi
      # 상대 경로 철자를 재려면 등급 기준 디렉터리가 있어야 한다 — 가드가 인자를
      # `gate_lexical_abs` 로 절대화하고, 그 기준이 이 값이다.
      GATE_GRADE_CWD="$RR_G_CWD"
      gate_rundir_write_guard "$g_surface" "$@" 2>&1
      exit $?
    ' _ "$@" )
  rr_guard_rc=$?
}
rr_guard 워크트리쓰기 cp x "$MYRUN/plugin/cc-cmds/orchestrator/gate.sh"
check "배시 가드: 자기 런의 고정 사본 쓰기는 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 cp x "$RR/cc-cmds/run/victim/plugin/cc-cmds/orchestrator/gate.sh"
check "배시 가드: 형제 런의 고정 사본 쓰기도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'this is another run directory'*) ok "배시 가드: 형제 런 거부가 다른 런을 지목한다" ;;
  *) bad "배시 가드: 형제 런 거부 사유" "다른 팔이 먼저 거부했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 워크트리쓰기 cp x "$MYRUN/halt/x.md"
check "배시 가드: 음성 대조군 — 자기 런의 중단 기록은 rc 0" "$rr_guard_rc" "0"
rr_guard 워크트리쓰기 cp x "$WORK/outside.txt"
check "배시 가드: 음성 대조군 — 런 루트 밖은 rc 0" "$rr_guard_rc" "0"
rr_guard 읽기 cat "$RR/cc-cmds/run/victim/plugin-pin"
check "배시 가드: 형제 런이라도 읽기는 그대로 통과한다" "$rr_guard_rc" "0"

# --- 네 가지 철자. 위 다섯 호출은 전부 평범한 절대 경로를 별도 인자로 넘긴다 -----
# 인자별 루프가 구분자만 접고 `..` 를 풀지 않으며 상대 경로를 절대화하지 않고 더 큰
# 토큰 안의 경로를 꺼내지 않았으므로, 아래 넷은 모두 통과했다. 첫째는 위트니스 허용
# 예외를 거쳐 자기 런의 **고정 사본** 자신에 닿는다 — 훅이 거부를 단언하는 그 파일이다.
rr_guard 워크트리쓰기 cp x "$MYRUN/cc-team-witness-x/../plugin/cc-cmds/orchestrator/gate.sh"
check "배시 가드: 위트니스 예외를 거친 상위 참조도 rc 3" "$rr_guard_rc" "3"
RR_G_CWD="$MYRUN"
rr_guard 워크트리쓰기 cp x ../victim/settings/x.json
check "배시 가드: 상대 경로로 가리킨 형제 런도 rc 3" "$rr_guard_rc" "3"
unset RR_G_CWD
rr_guard 워크트리쓰기 git diff "--output=$RR/cc-cmds/run/victim/settings/x.json"
check "배시 가드: 옵션 토큰 안의 경로도 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 bash -c "cat > $RR/cc-cmds/run/victim/settings/x.json"
check "배시 가드: 인터프리터 포장 안의 경로도 rc 3" "$rr_guard_rc" "3"
rr_guard 읽기 bash -c "cat $RR/cc-cmds/run/victim/plugin-pin"
check "배시 가드: 음성 대조군 — 포장된 읽기는 rc 0" "$rr_guard_rc" "0"
rr_guard 워크트리쓰기 cp x "$MYRUN/halt/x.md"
check "배시 가드: 음성 대조군 — 정규화 뒤에도 자기 런의 중단 기록은 rc 0" "$rr_guard_rc" "0"

# --- 다섯째 철자. 목적지가 런 디렉터리 **자신** 인 쓰기 -------------------------
# 위 아홉 호출은 전부 만들어질 파일을 argv 에 적는다. 목적지가 디렉터리인 동사는
# 만들어지는 이름이 소스의 basename 에서 오므로 그 이름이 argv 에 아예 나타나지
# 않고, 분류기가 런 디렉터리 자신을 통과시키면 두 줄로 고정의 양쪽 절반이 심긴다.
# `Write`/`Edit` 는 디렉터리를 목적지로 지명할 수 없어 이 형태는 오직 Bash 로만
# 존재하고, 따라서 이 가드가 두 층 중 하나가 아니라 유일한 층이다.
rr_guard 워크트리쓰기 mv x "$MYRUN"
check "배시 가드: 런 디렉터리 자신을 목적지로 한 쓰기는 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 mv x "$RR/cc-cmds/run/victim"
check "배시 가드: 형제 런 디렉터리 자신을 목적지로 한 쓰기도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'this is another run directory'*) ok "배시 가드: 형제 런 디렉터리 자신의 거부가 형제 런 팔의 것이다" ;;
  *) bad "배시 가드: 형제 런 디렉터리 자신의 거부 사유" "다른 팔이 먼저 거부했다 — 새 팔이 형제 런 팔을 앞질렀다: $rr_guard_msg" ;;
esac
rr_guard 읽기 ls "$MYRUN"
check "배시 가드: 음성 대조군 — 런 디렉터리 자신을 읽는 것은 rc 0" "$rr_guard_rc" "0"
# 위트니스 디렉터리 **생성** 은 이 변경 이전에도 거부됐다(`rel` 이 예외 어느 팔에도
# 매치하지 않는다). 새 팔이 그 답을 바꾸지 않는다는 것을 같이 못박는다 — 바뀌면
# 무인 런의 팀 스테이지가 발행을 못 하게 되고, 그 손해는 조용히 나타난다.
rr_guard 워크트리쓰기 mv x "$MYRUN/cc-team-witness-x.AbCdEf"
check "배시 가드: 위트니스 디렉터리 생성은 이 변경 전후로 같은 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 mv x "$MYRUN/cc-team-witness-x.AbCdEf/round-2.md"
check "배시 가드: 음성 대조군 — 위트니스 산출물 발행은 그대로 rc 0" "$rr_guard_rc" "0"

# --- hop 을 수행하는 설치본 진입점 ----------------------------------------------
# 고정은 hop **이후** 의 바이트를 굳힌다. hop 을 수행하는 설치본 `orchestrator/*.sh`
# 와 `hooks/*.sh` 는 고정이 굳히지 못하면서 모든 스테이지에 쓰기 가능했고, 훅의 어느
# 팔도 그 이름을 거부하지 않는다. 세그먼트 워크트리의 같은 이름 파일이 허용되는 것이
# 이 가드의 안전 조건이다 — 이 레포를 고치는 구현 스테이지는 자기 워크트리에서 바로
# 그 파일들을 고치기 때문이다.
RRP_INST="$WORK/installed/plugins/cc-cmds"
RRP_WT="$WORK/segwt/plugins/cc-cmds"
mkdir -p "$RRP_INST/orchestrator" "$RRP_INST/hooks" "$RRP_WT/orchestrator"
rr_pguard() {
  # rr_pguard <등급> <argv…> — 설치본 루트 가드만 직접 물린다. 고정되지 않은 런의
  # 모양, 즉 `GATE_DIR` 이 설치본 사본의 `orchestrator/` 인 상태를 만든다.
  # `RR_P_RUNDIR` 를 주면 그것이 `RUN_DIR` 이 되어 그 런 핀의 `source` 가 루트로
  # 잡힌다(기본은 빈 값 — 핀 없음). `RR_P_GATEDIR` 는 `GATE_DIR` 을 바꾼다 — 고정된
  # 런의 게이트가 사본에서 돌아 설치본 루트를 핀으로만 아는 모양이다.
  rr_pguard_msg=$( RR_G_GATE="$script_dir/gate.sh" RR_P_DIR="${RR_P_GATEDIR:-$RRP_INST/orchestrator}" \
    RR_G_CWD="${RR_G_CWD:-$PWD}" RR_P_RUNDIR="${RR_P_RUNDIR:-}" \
    bash -c '
      g_surface="$1"; shift
      CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY
      . "$RR_G_GATE" >/dev/null 2>&1 || exit 9
      unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
      set +e
      RUN_DIR="$RR_P_RUNDIR"
      GATE_DIR="$RR_P_DIR"
      GATE_GRADE_CWD="$RR_G_CWD"
      gate_plugin_root_write_guard "$g_surface" "$@" 2>&1
      exit $?
    ' _ "$@" )
  rr_pguard_rc=$?
}
rr_pguard 워크트리쓰기 cp x "$RRP_INST/orchestrator/gate.sh"
check "설치본 가드: 설치본 orchestrator 스크립트 쓰기는 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp x "$RRP_INST/hooks/gate-pretool.sh"
check "설치본 가드: 설치본 훅 스크립트 쓰기도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 bash -c "cat > $RRP_INST/orchestrator/run.sh"
check "설치본 가드: 인터프리터 포장 안의 경로도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 git diff "--output=$RRP_INST/orchestrator/pin.sh"
check "설치본 가드: 옵션 토큰 안의 경로도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp x "$RRP_WT/orchestrator/gate.sh"
check "설치본 가드: 음성 대조군 — 세그먼트 워크트리의 같은 이름은 rc 0" "$rr_pguard_rc" "0"
rr_pguard 읽기 cat "$RRP_INST/orchestrator/gate.sh"
check "설치본 가드: 음성 대조군 — 같은 경로 읽기는 rc 0" "$rr_pguard_rc" "0"

# --- 같은 결함의 두 번째 인스턴스 — 컨테이너를 지명한 철자 ----------------------
# 위 여섯 행은 전부 디렉터리 **아래** 파일을 지명한다. 바늘이 디렉터리 이름 뒤에
# 성분을 요구하면 디렉터리 자신을 지명한 인자는 매치하지 않고, `cp x <root>/orchestrator`
# 한 줄이 게이트를 통째로 교체한다. 후행 슬래시 행이 재는 것은 바늘이 아니라
# `gate_lexical_abs` 의 마지막 성분 버리기다 — 그 철자는 `case` 에 닿기 전에 이미
# 후행 슬래시를 잃으므로, 바늘에 후행 슬래시 형태를 더하는 수정은 아무것도 바꾸지
# 않는다. 이 주석이 없으면 뒤에 정규화가 바뀌어도 이 행이 계속 초록이다.
rr_pguard 워크트리쓰기 cp x "$RRP_INST/orchestrator"
check "설치본 가드: orchestrator 디렉터리 자신을 목적지로 한 쓰기는 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp x "$RRP_INST/orchestrator/"
check "설치본 가드: 후행 슬래시 철자도 rc 3 (바늘이 아니라 정규화를 못박는다)" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 mv x "$RRP_INST/hooks"
check "설치본 가드: hooks 디렉터리 자신을 목적지로 한 쓰기도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 rm -rf "$RRP_INST/orchestrator"
check "설치본 가드: 디렉터리 자신의 삭제도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp x "$RRP_WT/orchestrator"
check "설치본 가드: 음성 대조군 — 세그먼트 워크트리의 같은 디렉터리는 rc 0" "$rr_pguard_rc" "0"
# 컨테이너 팔은 문자열 **끝** 을 요구한다. 형제 이름을 함께 삼키면 정당한 편집이
# 막히므로, 넓히지 않았다는 것을 음성 대조군으로 고정한다.
rr_pguard 워크트리쓰기 cp x "$RRP_INST/orchestrator-backup/gate.sh"
check "설치본 가드: 음성 대조군 — 접두가 같은 형제 이름은 삼키지 않는다" "$rr_pguard_rc" "0"

# --- 실행은 쓰기가 아니다 — 직접 실행된 argv0 --------------------------------
# 스킬이 규정한 위트니스 생성은 `<plugin root>/orchestrator/cc-team-witness-init.sh
# <slug>` 이고, 등급표가 그 헬퍼를 이름으로 `트리밖쓰기` 로 고정하므로 두 가드가
# argv0 까지 본다. 두 가드 모두 argv0 를 쓰기 피연산자로 읽어, 비고정 런에서는
# 설치본 가드가, 고정 런에서는 사본 경로가 런 디렉터리 가드에도 걸려 rc 3 이었다.
# 면제는 절대 경로로 직접 실행된 argv0 하나뿐이다 — 인터프리터로 감싸거나 뒤따르는
# 피연산자로 지명하면 쓰기 목적지와 구별되지 않으므로 계속 거부된다.
PRUN="$RR/cc-cmds/run/pinself"
mkdir -p "$PRUN/plugin/cc-cmds/orchestrator" "$PRUN/halt"
printf 'schema\t1\nplugin-dir\t%s\nsource\t%s\n' "$PRUN/plugin/cc-cmds" "$RRP_INST" > "$PRUN/plugin-pin"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-init.sh" review-x
check "설치본 가드: 설치본 orchestrator 스크립트를 argv0 로 직접 실행하면 rc 0" "$rr_pguard_rc" "0"
RR_P_RUNDIR="$PRUN"; RR_P_GATEDIR="$PRUN/plugin/cc-cmds/orchestrator"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-init.sh" review-x
check "설치본 가드: 핀의 source 로만 아는 루트의 직접 실행도 rc 0" "$rr_pguard_rc" "0"
rr_pguard 워크트리쓰기 cp x "$RRP_INST/orchestrator/gate.sh"
check "설치본 가드: 같은 고정 런에서 핀 source 루트에 쓰는 것은 rc 3" "$rr_pguard_rc" "3"
unset RR_P_RUNDIR RR_P_GATEDIR
RR_G_RUN="$PRUN"; RR_G_GATEDIR="$PRUN/plugin/cc-cmds/orchestrator"
rr_guard 트리밖쓰기 "$PRUN/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh" review-x
check "배시 가드: 고정 런 사본의 스크립트를 argv0 로 직접 실행하면 rc 0" "$rr_guard_rc" "0"
rr_guard 워크트리쓰기 cp x "$PRUN/plugin/cc-cmds/orchestrator/gate.sh"
check "배시 가드: 같은 사본을 쓰기 피연산자로 지명하면 rc 3" "$rr_guard_rc" "3"
unset RR_G_RUN RR_G_GATEDIR
rr_pguard 트리밖쓰기 bash "$RRP_INST/orchestrator/cc-team-witness-init.sh" review-x
check "설치본 가드: 인터프리터로 감싼 실행은 면제되지 않는다 (rc 3)" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-init.sh" "$RRP_INST/orchestrator/gate.sh"
check "설치본 가드: 면제는 argv0 하나뿐이다 — 뒤의 피연산자는 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/../hooks/gate-pretool.sh"
check "설치본 가드: 상위 참조로 orchestrator 밖을 가리킨 argv0 는 면제되지 않는다" "$rr_pguard_rc" "3"
# 위트니스 게시 도우미도 같은 철자로 규정되고 등급표가 이름으로 `트리밖쓰기` 로
# 고정하므로, 초기화 도우미와 같은 면제와 같은 거부를 받는다.
RRW_D="$RR/cc-team-witness-x.Q/.rev-a.round-1.0123456789abcdef"
RRW_W="$RR/cc-team-witness-x.Q/rev-a.round-1.md"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-publish.sh" "$RRW_D" "$RRW_W"
check "설치본 가드: 게시 도우미를 argv0 로 직접 실행하면 rc 0" "$rr_pguard_rc" "0"
RR_P_RUNDIR="$PRUN"; RR_P_GATEDIR="$PRUN/plugin/cc-cmds/orchestrator"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-publish.sh" "$RRW_D" "$RRW_W"
check "설치본 가드: 핀 source 루트의 게시 도우미 직접 실행도 rc 0" "$rr_pguard_rc" "0"
unset RR_P_RUNDIR RR_P_GATEDIR
RR_G_RUN="$PRUN"; RR_G_GATEDIR="$PRUN/plugin/cc-cmds/orchestrator"
rr_guard 트리밖쓰기 "$PRUN/plugin/cc-cmds/orchestrator/cc-team-witness-publish.sh" "$RRW_D" "$RRW_W"
check "배시 가드: 고정 런 사본의 게시 도우미를 argv0 로 직접 실행하면 rc 0" "$rr_guard_rc" "0"
unset RR_G_RUN RR_G_GATEDIR
rr_pguard 트리밖쓰기 bash "$RRP_INST/orchestrator/cc-team-witness-publish.sh" "$RRW_D" "$RRW_W"
check "설치본 가드: 인터프리터로 감싼 게시 도우미 실행은 면제되지 않는다 (rc 3)" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 "$RRP_INST/orchestrator/cc-team-witness-publish.sh" "$RRP_INST/orchestrator/gate.sh" "$RRW_W"
check "설치본 가드: 게시 도우미도 뒤의 피연산자로 지명한 orchestrator 경로는 rc 3" "$rr_pguard_rc" "3"

# --- 포장 안의 경로 — 원문 철자와 단어 단위 평가 -----------------------------
# 두 가드는 어휘 정규화 결과와 그 물리 철자만 봤다. 정규화는 경로가 아닌 토큰에도
# 기준을 붙이고 `..` 를 되감으므로, 프로그램 문자열 끝의 `: /../../..` 가 루트를
# 지우고 `--output=../../…` 의 `..` 는 디렉터리가 아니라 토큰 조각을 지운다.
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e $RRP_INST/orchestrator/gate.sh; : /../../.."
check "설치본 가드: 꼬리의 상위 참조로 루트를 지운 포장도 rc 3" "$rr_pguard_rc" "3"
rr_guard 워크트리쓰기 bash -c "cp /tmp/e $RR/cc-cmds/run/victim/settings/x.json; : /../../../.."
check "배시 가드: 꼬리의 상위 참조로 런 루트를 지운 포장도 rc 3" "$rr_guard_rc" "3"
mkdir -p "$WORK/segwt/plugins" "$WORK/installed" "$WORK/elsewhere"
RR_G_CWD="$WORK/segwt/plugins"
rr_pguard 워크트리쓰기 git diff "--output=../../installed/plugins/cc-cmds/orchestrator/pin.sh"
check "설치본 가드: 옵션 토큰 안의 상대 철자도 rc 3" "$rr_pguard_rc" "3"
unset RR_G_CWD
# 런 루트의 부모에서 채점한다 — 토큰 전체의 어휘 정규화도 원문도 런 루트 철자를
# 담지 않으므로, 답할 수 있는 것은 단어 판정 팔뿐이다. 런 안에서 채점하면 정규화가
# 자기 런 접두로 시작해 자기 런 팔이 먼저 답하고, 그 행은 단어 판정 팔을 지워도
# 초록이었다.
RR_G_CWD="$RR/cc-cmds"
rr_guard 워크트리쓰기 bash -c "cp /tmp/e run/victim/settings/x.json"
check "배시 가드: 런 루트 밖에서 채점해도 포장 안의 상대 단어가 형제 런으로 해소되면 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'buried inside an argument'*) ok "배시 가드: 포장 안 상대 단어의 거부가 단어 판정 팔의 것이다" ;;
  *) bad "배시 가드: 포장 안 상대 단어의 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
unset RR_G_CWD
# 단어는 등급 기준 디렉터리에 대해 해소된다 — 같은 문면이 설치본 안에서는 거부되고
# 세그먼트 워크트리에서는 통과해야 이것이 꼬리 대조가 아니라는 증거다.
RR_G_CWD="$WORK/installed"
rr_pguard 워크트리쓰기 git commit -m "fix: plugins/cc-cmds/orchestrator/gate.sh 를 고친다"
check "설치본 가드: 설치본 안에서 해소되는 단어는 rc 3" "$rr_pguard_rc" "3"
unset RR_G_CWD
RR_G_CWD="$WORK/segwt"
rr_pguard 워크트리쓰기 git commit -m "fix: plugins/cc-cmds/orchestrator/gate.sh 를 고친다"
check "설치본 가드: 음성 대조군 — 같은 문면도 세그먼트 워크트리에서는 rc 0" "$rr_pguard_rc" "0"
unset RR_G_CWD
rr_guard 워크트리쓰기 bash -c "cat > $WORK/elsewhere/x.json"
check "배시 가드: 음성 대조군 — 보호 루트 밖을 쓰는 포장은 rc 0" "$rr_guard_rc" "0"
rr_guard 워크트리쓰기 git diff "--output=$WORK/elsewhere/x.json"
check "배시 가드: 음성 대조군 — 보호 루트 밖을 쓰는 옵션 토큰은 rc 0" "$rr_guard_rc" "0"
rr_pguard 워크트리쓰기 bash -c "cat > $WORK/elsewhere/x.json"
check "설치본 가드: 음성 대조군 — 보호 루트 밖을 쓰는 포장은 rc 0" "$rr_pguard_rc" "0"
rr_pguard 워크트리쓰기 git diff "--output=$WORK/elsewhere/x.json"
check "설치본 가드: 음성 대조군 — 보호 루트 밖을 쓰는 옵션 토큰은 rc 0" "$rr_pguard_rc" "0"

# --- 보호 디렉터리 자신과 그 조상 --------------------------------------------
# 모든 팔이 보호 디렉터리 이름에 앵커돼 있어 루트 자신과 그 위는 어느 팔에도
# 걸리지 않았다. 디렉터리를 목적지로 받는 동사는 원본 이름으로 그 아래를 만들거나
# 병합하므로(macOS `cp -R`) 루트 전체에 닿는다.
rr_pguard 워크트리쓰기 cp -R x "$RRP_INST"
check "설치본 가드: 플러그인 루트 자신을 목적지로 한 쓰기는 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 rm -rf "$RRP_INST"
check "설치본 가드: 플러그인 루트 자신의 삭제도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp -R x "$RRP_INST/.."
check "설치본 가드: 플러그인 루트의 조상도 rc 3" "$rr_pguard_rc" "3"
rr_guard 워크트리쓰기 cp -R x "$RR/cc-cmds"
check "배시 가드: 런 루트의 부모를 목적지로 한 쓰기는 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'ancestor directory of the run root'*) ok "배시 가드: 런 루트 부모의 거부가 조상 팔의 것이다" ;;
  *) bad "배시 가드: 런 루트 부모의 거부 사유" "조상 팔이 아닌 다른 팔이 답했다: $rr_guard_msg" ;;
esac
rr_pguard 워크트리쓰기 cp -R x "$RRP_WT"
check "설치본 가드: 음성 대조군 — 세그먼트 워크트리의 플러그인 루트는 rc 0" "$rr_pguard_rc" "0"
rr_pguard 워크트리쓰기 git commit -m "a / b"
check "설치본 가드: 음성 대조군 — 복합 토큰에는 조상 팔이 걸리지 않는다" "$rr_pguard_rc" "0"

# --- 조상의 나머지 두 철자 — `/` 없는 한 토큰과 포장 안 ------------------------
# 위 조상 팔은 `/` 를 담은 비복합 인자에만 닿았다. 두 갈래가 남아 있었다. (i) 루프
# 첫머리의 `/` 사전 거름이 `..`·맨 디렉터리 이름을 아무 팔에도 닿기 전에 버렸고,
# 이 배치에서는 세그먼트 워크트리가 설치본 체크아웃의 형제라 `..` 가 곧 설치본
# 루트의 조상이다. (ii) 조상 팔이 복합 토큰을 제외하고, 복합 토큰을 맡는 단어 판정
# 팔은 「보호 디렉터리 아래」만 대조해서 포장 안과 옵션 대입 값 안의 조상이 통과했다.
rr_pguard 워크트리쓰기 bash -c "cp -R /tmp/e $RRP_INST"
check "설치본 가드: 포장 안의 플러그인 루트 자신도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 bash -c "rm -rf $RRP_INST"
check "설치본 가드: 포장 안의 루트 삭제도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 bash -c "cp -R /tmp/e $RRP_INST/.."
check "설치본 가드: 포장 안의 조상도 rc 3" "$rr_pguard_rc" "3"
rr_guard 워크트리쓰기 bash -c "cp -R /tmp/e $RR/cc-cmds"
check "배시 가드: 포장 안의 런 루트 조상도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'ancestor directory of the run root'*) ok "배시 가드: 포장 안 조상의 거부가 조상 검사의 것이다" ;;
  *) bad "배시 가드: 포장 안 조상의 거부 사유" "조상이 아닌 다른 팔이 답했다: $rr_guard_msg" ;;
esac
# `/` 하나로 해소되는 단어. 이것을 억제하면 루트 자신을 목적지로 한 포장이 열린다.
rr_pguard 워크트리쓰기 bash -c "cp -R /tmp/evil/x /"
check "설치본 가드: 포장 안에서 루트 하나로 해소되는 단어도 rc 3" "$rr_pguard_rc" "3"
# 옵션 대입 토큰의 값은 셸이 한 덩어리로 넘기는 경로다 — 토큰 전체가 복합이라고
# 조상 검사에서 빠지면 `--directory=<루트>` 가 그대로 지난다.
rr_pguard 워크트리쓰기 tar -xf e "--directory=$RRP_INST"
check "설치본 가드: 옵션 대입 값의 루트도 rc 3" "$rr_pguard_rc" "3"
RR_G_CWD="$WORK/segwt"
rr_pguard 워크트리쓰기 bash -c "cp -R /tmp/e .."
check "설치본 가드: 포장 안의 맨 상위 참조도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 tar -xf e "--directory=.."
check "설치본 가드: 옵션 대입 값의 맨 상위 참조도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 cp -R x ..
check "설치본 가드: 구분자 없는 맨 상위 참조도 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 세그먼트 워크트리의 현재 디렉터리는 설치본 루트의 조상이 아니다.
rr_pguard 워크트리쓰기 git add .
check "설치본 가드: 음성 대조군 — 세그먼트 워크트리의 현재 디렉터리는 rc 0" "$rr_pguard_rc" "0"
rr_pguard 워크트리쓰기 cp x README.md
check "설치본 가드: 음성 대조군 — 맨 파일 이름은 rc 0" "$rr_pguard_rc" "0"
rr_pguard 워크트리쓰기 cp -R x --
check "설치본 가드: 음성 대조군 — 옵션 토큰은 건너뛴다" "$rr_pguard_rc" "0"
unset RR_G_CWD
RR_G_CWD="$WORK/installed"
rr_pguard 워크트리쓰기 cp -R x plugins
check "설치본 가드: 맨 디렉터리 이름으로 지명한 조상도 rc 3" "$rr_pguard_rc" "3"
# 메인 워크트리에서 현재 디렉터리는 설치본 루트의 조상이다. 이 선택의 대가는
# 거기서 git add . 가 막히는 것이고, 우회로는 경로를 지정하는 것이다.
rr_pguard 워크트리쓰기 git add .
check "설치본 가드: 메인 워크트리의 현재 디렉터리는 조상으로 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 인터프리터가 아닌 복합 토큰의 단어에는 조상 검사가 걸리지 않는다.
rr_pguard 워크트리쓰기 git commit -m "docs: touch plugins/ only"
check "설치본 가드: 음성 대조군 — 커밋 메시지 속 상대 조상은 rc 0" "$rr_pguard_rc" "0"
unset RR_G_CWD
RR_G_CWD="$MYRUN"
rr_guard 워크트리쓰기 cp -R x ..
check "배시 가드: 구분자 없는 맨 상위 참조도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'ancestor directory of the run root'*) ok "배시 가드: 맨 상위 참조의 거부가 조상 검사의 것이다" ;;
  *) bad "배시 가드: 맨 상위 참조의 거부 사유" "조상이 아닌 다른 팔이 답했다: $rr_guard_msg" ;;
esac
# 음성 대조군 — 맨 이름을 해소하게 돼도 자기 런의 계획 파일 예외는 그대로다.
rr_guard 워크트리쓰기 cp x slice-D.plan.md
check "배시 가드: 음성 대조군 — 자기 런의 계획 파일은 맨 이름이라도 rc 0" "$rr_guard_rc" "0"
unset RR_G_CWD
rr_guard 워크트리쓰기 git commit -m "a / b"
check "배시 가드: 음성 대조군 — 복합 토큰에는 조상 팔이 걸리지 않는다" "$rr_guard_rc" "0"
rr_pguard 워크트리쓰기 bash -c "cp -R /tmp/e $WORK/elsewhere"
check "설치본 가드: 음성 대조군 — 포장 안이라도 보호 루트와 무관한 목적지는 rc 0" "$rr_pguard_rc" "0"

# --- 말단 파일 링크 -----------------------------------------------------------
# 조상 물리화는 실재하는 가장 깊은 디렉터리에서만 접으므로, 파일을 가리키는 말단
# 링크는 링크 이름 그대로 남아 두 가드를 모두 지났다.
: > "$RRP_INST/orchestrator/gate.sh"
mkdir -p "$RR/cc-cmds/run/victim/settings" "$WORK/lk"
: > "$RR/cc-cmds/run/victim/settings/x.json"
: > "$WORK/plain.txt"
ln -sfn "$RRP_INST/orchestrator/gate.sh" "$WORK/Lf" 2>/dev/null
ln -sfn "$RR/cc-cmds/run/victim/settings/x.json" "$WORK/Lr" 2>/dev/null
ln -sfn ../installed/plugins/cc-cmds/orchestrator/gate.sh "$WORK/lk/Lrel" 2>/dev/null
ln -sfn "$WORK/plain.txt" "$WORK/Lok" 2>/dev/null
if [ -L "$WORK/Lf" ] && [ -L "$WORK/Lr" ] && [ -L "$WORK/lk/Lrel" ] && [ -L "$WORK/Lok" ]; then
  rr_pguard 워크트리쓰기 cp x "$WORK/Lf"
  check "설치본 가드: 설치본 스크립트를 가리키는 말단 링크는 rc 3" "$rr_pguard_rc" "3"
  rr_guard 워크트리쓰기 cp x "$WORK/Lr"
  check "배시 가드: 형제 런 파일을 가리키는 말단 링크는 rc 3" "$rr_guard_rc" "3"
  case "$rr_guard_msg" in
    *'this is another run directory'*) ok "배시 가드: 말단 링크 거부가 형제 런 팔의 것이다" ;;
    *) bad "배시 가드: 말단 링크 거부 사유" "다른 팔이 먼저 거부했다: $rr_guard_msg" ;;
  esac
  rr_pguard 워크트리쓰기 cp x "$WORK/lk/Lrel"
  check "설치본 가드: 상대 링크 문면은 링크가 있는 디렉터리 기준으로 해소된다 (rc 3)" "$rr_pguard_rc" "3"
  rr_pguard 워크트리쓰기 cp x "$WORK/Lok"
  check "설치본 가드: 음성 대조군 — 평범한 파일을 가리키는 말단 링크는 rc 0" "$rr_pguard_rc" "0"
  rr_guard 워크트리쓰기 cp x "$WORK/Lok"
  check "배시 가드: 음성 대조군 — 평범한 파일을 가리키는 말단 링크는 rc 0" "$rr_guard_rc" "0"
else
  printf 'NOTE: 말단 파일 링크 픽스처를 만들지 못해 건너뛴다\n'
fi

# --- 사후 리뷰 수리 1. 구분자가 없는 포장 토큰 ---------------------------------
# 맨 이름 검사를 복합 토큰에 물으면 `[ -e "<등급 기준>/rm -rf .." ]` 를 재게 되어
# 항상 거짓이다. 그래서 `/` 를 하나도 갖지 않은 프로그램 문자열은 단어 팔에 닿기
# 전에 통째로 건너뛰어졌고, 같은 프로그램에 `/` 가 하나만 있으면 거부됐다. 위쪽의
# 「포장 안의 맨 상위 참조」 행이 초록인 것은 피연산자 `/tmp/e` 가 토큰에 `/` 를
# 넣어 주기 때문이라 이 부류를 재지 못한다 — 그 피연산자 없는 행을 나란히 둔다.
RR_G_CWD="$WORK/segwt"
rr_pguard 워크트리쓰기 bash -c "rm -rf .."
check "설치본 가드: 구분자 없는 포장 토큰의 상위 참조도 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'ancestor of it is buried inside an interpreter program string'*)
    ok "설치본 가드: 구분자 없는 포장의 거부가 단어 팔의 조상 검사의 것이다" ;;
  *) bad "설치본 가드: 구분자 없는 포장의 거부 사유" "단어 팔이 아닌 다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 워크트리쓰기 bash -c "cp -R x .."
check "설치본 가드: 구분자 없는 포장의 복사 목적지도 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 경로를 가리키지 않는 구분자 없는 포장은 그대로 지난다. 없으면 위
# 둘의 초록이 「구분자 없는 포장을 통째로 거부한다」와 구별되지 않는다.
rr_pguard 워크트리쓰기 bash -c "echo hi"
check "설치본 가드: 음성 대조군 — 경로 없는 구분자 없는 포장은 rc 0" "$rr_pguard_rc" "0"
rr_guard 워크트리쓰기 bash -c "echo hi"
check "배시 가드: 음성 대조군 — 경로 없는 구분자 없는 포장은 rc 0" "$rr_guard_rc" "0"
unset RR_G_CWD
# 런 루트의 **부모**에서 채점한다. 런 루트 안에서 채점하면 토큰의 어휘 절대화가
# 등급 기준 디렉터리를 앞에 달아 그 문자열 자체가 런 루트를 담게 되고, 묻힌 경로
# 팔이 단어 팔보다 먼저 답해 이 행이 공허해진다. 여기서는 토큰도 그 절대화도 런
# 루트 문면을 담지 않으므로, rc 3 을 낼 수 있는 팔은 단어 팔뿐이다.
RR_G_CWD="$RR/cc-cmds"
rr_guard 워크트리쓰기 bash -c "rm -rf run"
check "배시 가드: 구분자 없는 포장 안의 맨 이름이 런 루트로 해소되면 rc 3" "$rr_guard_rc" "3"
unset RR_G_CWD

# --- 사후 리뷰 수리 2. 대소문자를 구별하지 않는 파일 시스템 ---------------------
# 두 가드의 비교는 전부 바이트 검사였다. APFS 는 기본이 대소문자 비구별이고
# `pwd -P` 는 호출자가 적은 대소문자를 그대로 보존하므로, 철자만 다른 같은 파일이
# 어느 팔에도 맞지 않고 실제 설치본·형제 런 파일에 썼다. 파일 시스템이 대소문자를
# 구별하면 이 부류가 존재하지 않으므로 통째로 건너뛴다 — 그 조건이 없으면 Linux
# 레그가 붉어진다.
mkdir -p "$WORK/CIPROBE"
if [ -d "$WORK/ciprobe" ]; then
  rr_pguard 워크트리쓰기 cp x "$RRP_INST/Orchestrator/gate.sh"
  check "설치본 가드: 대소문자만 다른 설치본 철자도 rc 3" "$rr_pguard_rc" "3"
  # 루트 접두 자신을 변형한다. 마지막 성분만 바꾸면 기존 바이트 검사가 접두로
  # 이미 잡아 이 행이 공허해진다.
  rr_guard 워크트리쓰기 cp x "$WORK/Runroot/cc-cmds/run/victim/settings/x.json"
  check "배시 가드: 루트 접두를 변형한 형제 런 철자도 rc 3" "$rr_guard_rc" "3"
  case "$rr_guard_msg" in
    *'this is another run directory'*) ok "배시 가드: 대소문자 변형 거부가 형제 런 팔의 것이다" ;;
    *) bad "배시 가드: 대소문자 변형 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
  esac
  # 음성 대조군 둘. 동일성 비교가 자기 런의 예외와 워크트리를 함께 삼키면 이
  # 수리는 파이프라인 자신을 멈춘다.
  rr_guard 워크트리쓰기 cp x "$WORK/Runroot/cc-cmds/run/mine/halt/x.md"
  check "배시 가드: 음성 대조군 — 대소문자 변형이라도 자기 런의 중단 기록은 rc 0" "$rr_guard_rc" "0"
  rr_pguard 워크트리쓰기 cp x "$RRP_WT/Orchestrator/gate.sh"
  check "설치본 가드: 음성 대조군 — 세그먼트 워크트리의 대소문자 변형은 rc 0" "$rr_pguard_rc" "0"
else
  printf 'NOTE: 대소문자를 구별하는 파일 시스템이라 대소문자 변형 행을 건너뛴다\n'
fi

# --- 사후 리뷰 수리 3. 링크 홉 상한은 닫힌 쪽으로 실패한다 ----------------------
# 물리화는 여덟 홉에서 멈추고 자기가 멈춘 링크를 그대로 돌려줬다. 그래서 아홉 걸음
# 이상의 사슬은 해소되지 않은 링크 **이름** 으로 돌아와 어느 팔에도 걸리지 않았고,
# 커널은 그것을 끝까지 따라가(맥 32홉·리눅스 40홉) 쓰기를 수행했다. 이제 넘침은
# 철자로 지워지지 않고 보고되며 두 가드가 거부한다 — 훅의 Write/Edit 절반이 자기
# 걷기가 넘칠 때 이미 내는 답과 같다.
mkdir -p "$WORK/hopc"
: > "$RRP_INST/orchestrator/gate.sh"
: > "$WORK/plain.txt"
hop_ok=1
ln -sfn "$RRP_INST/orchestrator/gate.sh" "$WORK/hopc/g0" 2>/dev/null || hop_ok=0
ln -sfn "$WORK/plain.txt" "$WORK/hopc/p0" 2>/dev/null || hop_ok=0
hop_i=1
while [ "$hop_i" -le 12 ]; do
  ln -sfn "g$((hop_i - 1))" "$WORK/hopc/g$hop_i" 2>/dev/null || hop_ok=0
  ln -sfn "p$((hop_i - 1))" "$WORK/hopc/p$hop_i" 2>/dev/null || hop_ok=0
  hop_i=$((hop_i + 1))
done
if [ "$hop_ok" = 1 ] && [ -L "$WORK/hopc/g12" ] && [ -L "$WORK/hopc/p12" ]; then
  # 상한 **안쪽** 대조군이 먼저다. 이것이 없으면 수리가 링크를 전부 막아 버려도
  # 아래 넘침 행이 초록이라, 이 절 전체가 「모든 링크 거부」로 만족된다.
  rr_pguard 워크트리쓰기 cp x "$WORK/hopc/g2"
  check "설치본 가드: 상한 안쪽 사슬은 말단 팔이 해소해 rc 3" "$rr_pguard_rc" "3"
  case "$rr_pguard_msg" in
    *'orchestrator or hook script of the installed plugin'*)
      ok "설치본 가드: 상한 안쪽 사슬의 거부가 해소된 말단 팔의 것이다" ;;
    *) bad "설치본 가드: 상한 안쪽 사슬의 거부 사유" "해소되지 않은 채 거부됐다 — 수리가 링크를 통째로 막았다: $rr_pguard_msg" ;;
  esac
  rr_pguard 워크트리쓰기 cp x "$WORK/hopc/p2"
  check "설치본 가드: 음성 대조군 — 상한 안쪽에서 평범한 파일을 가리키는 사슬은 rc 0" "$rr_pguard_rc" "0"
  # 그리고 넘침은 거부다.
  rr_pguard 워크트리쓰기 cp x "$WORK/hopc/g12"
  check "설치본 가드: 상한을 넘는 사슬은 rc 3" "$rr_pguard_rc" "3"
  case "$rr_pguard_msg" in
    *'could not resolve'*) ok "설치본 가드: 넘침 거부가 판정 불가 문면으로 나온다" ;;
    *) bad "설치본 가드: 넘침 거부 사유" "다른 팔이 답했다 — 상한이 여전히 열린 쪽으로 실패한다: $rr_pguard_msg" ;;
  esac
  # 넘침은 가리키는 곳과 무관하게 거부다 — 판정 불가는 허용이 아니고, 어디를
  # 가리키는지 알 수 없다는 것이 바로 거부의 사유다.
  rr_pguard 워크트리쓰기 cp x "$WORK/hopc/p12"
  check "설치본 가드: 평범한 파일을 가리키더라도 넘치면 rc 3" "$rr_pguard_rc" "3"
  # 배시 가드도 같은 답을 내는가.
  rr_guard 워크트리쓰기 cp x "$WORK/hopc/g12"
  check "배시 가드: 상한을 넘는 사슬은 rc 3" "$rr_guard_rc" "3"
  rr_guard 워크트리쓰기 cp x "$WORK/hopc/p2"
  check "배시 가드: 음성 대조군 — 상한 안쪽에서 평범한 파일을 가리키는 사슬은 rc 0" "$rr_guard_rc" "0"
else
  printf 'NOTE: 홉 사슬 픽스처를 만들지 못해 건너뛴다\n'
fi

# --- 사후 리뷰 수리 4. 프로그램 문자열 안의 나머지 물결 철자 --------------------
# 전개되는 것은 `~` 와 `~/` 뿐이었다. 다섯 중 둘이다 — `~<사용자>/…` 와 `~+/…` 는
# 적힌 그대로 남아 `/` 로 시작하지 않으므로 등급 기준 디렉터리가 앞에 붙었고, 그
# 결과 형제 런의 설정 파일과 설치본 스크립트를 가리키는 문면이 두 가드의 모든 팔을
# 지났다. `~-` 와 디렉터리 스택 물결은 이 프로세스가 갖지 않은 디렉터리를 가리키므로
# 해소 불가로 보고되고 호출자가 거부한다 — 추측하지 않는다.
RR_G_CWD="$WORK/segwt/plugins"
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e ~+/../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: 포장 안의 ~+ 는 등급 기준 디렉터리로 전개돼 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 같은 철자로 보호 루트 밖을 가리키면 지난다.
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e ~+/../../elsewhere/x"
check "설치본 가드: 음성 대조군 — ~+ 가 보호 루트 밖으로 해소되면 rc 0" "$rr_pguard_rc" "0"
unset RR_G_CWD
# 해소할 수 없는 물결 철자는 거부다. 계정이 없는 이름과 이전 디렉터리 물결 둘 다
# 「어디에 떨어지는지 미정」이고, 쓰기 등급에서 미정은 허용이 아니다.
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e ~no-such-account-9x7/x"
check "설치본 가드: 계정 없는 ~<이름> 은 해소 불가로 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'home-directory spelling this gate cannot resolve'*)
    ok "설치본 가드: 물결 거부가 해소 불가 문면으로 나온다" ;;
  *) bad "설치본 가드: 물결 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e ~-/x"
check "설치본 가드: 이전 디렉터리 물결도 해소 불가로 rc 3" "$rr_pguard_rc" "3"
rr_guard 워크트리쓰기 bash -c "cp /tmp/e ~-/x"
check "배시 가드: 이전 디렉터리 물결도 해소 불가로 rc 3" "$rr_guard_rc" "3"
# 기존 `~` 전개에도 핀을 둔다 — 이 절 이전에는 `~` 를 쓰는 행이 스위트에 하나도
# 없었으므로, 수리가 기존 두 철자를 깨뜨려도 아무 행도 붉어지지 않았다.
rr_pguard 워크트리쓰기 bash -c "cp /tmp/e ~/some-ordinary-name"
check "설치본 가드: 음성 대조군 — ~/ 는 홈으로 전개되고 보호 루트 밖이면 rc 0" "$rr_pguard_rc" "0"
# `~<사용자>/…` 가 보호 루트에 닿는 것은 픽스처가 홈 아래 있을 때만 잴 수 있다.
# 임시 디렉터리는 보통 홈 밖이므로 그때는 건너뛴다 — 건너뛰는 사실을 적는다.
case "$RR" in
  "$HOME"/*)
    rr_guard 워크트리쓰기 bash -c "cp /tmp/e ~$USER${RR#"$HOME"}/cc-cmds/run/victim/settings/x.json"
    check "배시 가드: 포장 안의 ~<사용자> 도 전개돼 rc 3" "$rr_guard_rc" "3" ;;
  *) printf 'NOTE: 픽스처가 홈 아래가 아니라 ~<사용자> 행을 건너뛴다\n' ;;
esac

# --- 사후 리뷰 수리 5. argv 수준 chdir 옵션 뒤의 상대 경로 ----------------------
# `-C <dir>` 는 허용된 전역 옵션이라 등급표가 두 토큰으로 건너뛰고 `diff --output=`
# 는 트리밖쓰기로 등급된다. 선언도 등급도 정직한데, 가드는 상대 경로를 등급 기준
# 디렉터리에서 해소하고 git 은 `-C` 디렉터리에서 해소해 **기준이 어긋났다** — 그
# 상대 철자가 실제로 설치본 gate.sh 를 0바이트로 잘랐다. 선언된 잔여인 「포장 안의
# `cd`」 와는 다른 모양이다: 포장이 필요 없고 형제 디렉터리와 상대 경로 두 토큰이면
# 된다.
#
# 두 기준의 **깊이를 다르게** 둔다. 같은 깊이면 한 기준에서 보호 루트에 닿는 상대
# 철자가 다른 기준에서도 닿아, 수리 없이도 초록이 된다.
mkdir -p "$WORK/other/deep" "$WORK/elsewhere"
RR_G_CWD="$WORK/segwt"
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: -C 디렉터리 기준으로 해소되는 상대 옵션값도 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 같은 모양인데 보호 루트 밖을 가리키면 지난다. 없으면 위 행의 초록이
# 「-C 가 있으면 통째로 거부한다」와 구별되지 않는다.
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "설치본 가드: 음성 대조군 — -C 뒤라도 보호 루트 밖은 rc 0" "$rr_pguard_rc" "0"
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: -C 디렉터리 기준으로 해소되는 상대 옵션값도 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "배시 가드: 음성 대조군 — -C 뒤라도 보호 루트 밖은 rc 0" "$rr_guard_rc" "0"
# 그리고 `-C` 가 없으면 둘째 기준이 아예 서지 않는다 — 같은 상대 철자가 등급 기준
# 디렉터리에서만 해소돼 지난다. 이 행이 없으면 둘째 기준이 `-C` 와 무관하게 늘
# 서는 변경도 위 둘을 초록으로 만족시킨다.
rr_guard 워크트리쓰기 git diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: 음성 대조군 — -C 가 없으면 둘째 기준이 서지 않아 rc 0" "$rr_guard_rc" "0"
unset RR_G_CWD

# --- 사후 리뷰 수리 6. 분리 토큰과 전체 경로 피연산자도 둘째 기준에서 잰다 --------
# 위 절은 `--output=<상대>` 한 철자만 닫았다. 둘째 기준은 옵션의 `=` 값과 복합
# 토큰의 단어에만 적용됐고, 전체 인수는 등급 기준 디렉터리에서만 절대화됐다 — 그래서
# 같은 경로를 `--output <상대>`(두 토큰), `archive -o <상대>`, `checkout HEAD -- <상대>`
# 로 적으면 두 가드를 그대로 지났다(실측, 세 리뷰어 독립 재현). 가드에는 옵션 표가
# 없어 `--output` 의 피연산자와 경로 지정을 가르지 못하지만 가를 필요도 없다 — git 은
# 둘 다 `-C` 디렉터리에서 푼다.
RR_G_CWD="$WORK/segwt"
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" diff --output ../../installed/plugins/cc-cmds/orchestrator/gate.sh
check "설치본 가드: 분리 토큰 --output 의 상대 피연산자도 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'orchestrator or hook script of the installed plugin'*)
    ok "설치본 가드: 분리 토큰 거부가 설치본 팔의 것이다" ;;
  *) bad "설치본 가드: 분리 토큰 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" archive -o ../../installed/plugins/cc-cmds/orchestrator/gate.sh HEAD
check "설치본 가드: archive -o 의 상대 피연산자도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" checkout HEAD -- ../../installed/plugins/cc-cmds/orchestrator/gate.sh
check "설치본 가드: checkout 의 상대 경로 지정도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" restore --source=HEAD~3 ../../installed/plugins/cc-cmds/orchestrator/gate.sh
check "설치본 가드: restore 의 상대 경로 지정도 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 — 같은 모양인데 보호 루트 밖을 가리키면 지난다.
rr_pguard 워크트리쓰기 git -C "$WORK/other/deep" diff --output ../../elsewhere/x
check "설치본 가드: 음성 대조군 — 분리 토큰이라도 보호 루트 밖은 rc 0" "$rr_pguard_rc" "0"
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" diff --output ../../runroot/cc-cmds/run/victim/settings/x.json
check "배시 가드: 분리 토큰 --output 의 상대 피연산자도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'this is another run directory'*) ok "배시 가드: 분리 토큰 거부가 형제 런 팔의 것이다" ;;
  *) bad "배시 가드: 분리 토큰 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" archive -o ../../runroot/cc-cmds/run/victim/settings/x.json HEAD
check "배시 가드: archive -o 의 상대 피연산자도 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" checkout HEAD -- ../../runroot/cc-cmds/run/victim/settings/x.json
check "배시 가드: checkout 의 상대 경로 지정도 rc 3" "$rr_guard_rc" "3"
rr_guard 워크트리쓰기 git -C "$WORK/other/deep" diff --output ../../elsewhere/x
check "배시 가드: 음성 대조군 — 분리 토큰이라도 보호 루트 밖은 rc 0" "$rr_guard_rc" "0"
# `-C` 가 없으면 분리 토큰에도 둘째 기준이 서지 않는다 — 위 절의 마지막 행과 같은
# 이유로, 둘째 기준이 `-C` 와 무관하게 늘 서는 변경을 막는다.
rr_guard 워크트리쓰기 git diff --output ../../runroot/cc-cmds/run/victim/settings/x.json
check "배시 가드: 음성 대조군 — -C 가 없으면 분리 토큰에도 둘째 기준이 서지 않아 rc 0" "$rr_guard_rc" "0"
unset RR_G_CWD
# `/` 없는 맨 이름도 같은 결함의 한 철자다. `..` 는 맨 이름 검사를 늘 통과하지만
# 등급 기준 디렉터리에서만 절대화됐으므로, `-C` 디렉터리의 부모가 보호 루트일 때
# 어느 팔에도 걸리지 않았다. 등급 기준은 그 `..` 가 보호 루트 밖으로 풀리는 깊이에
# 둔다 — 그렇지 않으면 첫째 기준의 조상 팔이 답해 이 행이 공허해진다.
RR_G_CWD="$WORK/segwt/plugins"
mkdir -p "$RRP_INST/skills"
rr_pguard 워크트리쓰기 git -C "$RRP_INST/skills" checkout HEAD -- ..
check "설치본 가드: -C 디렉터리 기준으로 보호 루트에 닿는 맨 이름 .. 도 rc 3" "$rr_pguard_rc" "3"
rr_guard 워크트리쓰기 git -C "$MYRUN/halt" checkout HEAD -- ..
check "배시 가드: -C 디렉터리 기준으로 런 디렉터리 자신에 닿는 맨 이름 .. 도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'run directory write'*) ok "배시 가드: 맨 이름 .. 의 거부가 허용 목록 팔의 것이다" ;;
  *) bad "배시 가드: 맨 이름 .. 의 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
# 음성 대조군 — `-C` 디렉터리가 허용된 하위 트리이고 맨 이름이 그 안에 머물면 지난다.
rr_guard 워크트리쓰기 git -C "$MYRUN/halt" checkout HEAD -- .
check "배시 가드: 음성 대조군 — 허용된 하위 트리 안에 머무는 맨 이름은 rc 0" "$rr_guard_rc" "0"
unset RR_G_CWD

# --- 사후 리뷰 수리 7. 래퍼와 두 토큰 전역 옵션 뒤의 `-C` -----------------------
# 둘째 기준은 argv0 의 basename 이 정확히 `git` 일 때만, 그리고 `-C`·`-c`·`--work-tree=`
# 밖의 모든 `-*` 를 값 없는 옵션으로 읽는 접기로만 섰다. 등급표는 `nohup`·`timeout`·
# `env`·`nice` 를 벗겨 안쪽 git 의 등급을 그대로 돌려주고 `--namespace <값>`·`--git-dir
# <값>`·`--work-tree <값>` 을 두 토큰으로 건너뛰므로, 일곱 형태 전부 정직한 `트리밖쓰기`
# 로 게이트를 지나면서 둘째 기준은 서지 않았다 — 이미 닫힌 `--output=<상대>` 철자까지
# 다시 열렸다(실측). 앞 절과 독립된 결함이다: 여기서는 피연산자 철자가 닫힌 `=` 형태인데
# 기준 자체가 없다.
RR_G_CWD="$WORK/segwt"
rr_pguard 트리밖쓰기 nohup git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: nohup 뒤의 git -C 도 둘째 기준이 서서 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'orchestrator or hook script of the installed plugin'*)
    ok "설치본 가드: 래퍼 뒤 거부가 설치본 팔의 것이다" ;;
  *) bad "설치본 가드: 래퍼 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 트리밖쓰기 timeout 5 git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: timeout 뒤의 git -C 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 env GIT_X=1 git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: env 뒤의 git -C 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 nice -n 5 git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: nice 뒤의 git -C 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 git --namespace x -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: --namespace <값> 뒤의 -C 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 git --git-dir "$WORK/other" -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: --git-dir <값> 뒤의 -C 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 git --work-tree "$WORK/other" -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: --work-tree <값> 뒤의 -C 도 rc 3" "$rr_pguard_rc" "3"
# 음성 대조군 둘 — 래퍼가 있어도 보호 루트 밖이면 지나고, 두 토큰 전역 옵션만으로는
# 둘째 기준이 서지 않는다(`-C` 가 없다).
rr_pguard 트리밖쓰기 nohup git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "설치본 가드: 음성 대조군 — 래퍼 뒤라도 보호 루트 밖은 rc 0" "$rr_pguard_rc" "0"
rr_pguard 트리밖쓰기 git --namespace x diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: 음성 대조군 — -C 없는 --namespace 만으로는 둘째 기준이 서지 않아 rc 0" "$rr_pguard_rc" "0"
rr_guard 트리밖쓰기 nohup git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: nohup 뒤의 git -C 도 둘째 기준이 서서 rc 3" "$rr_guard_rc" "3"
# `--output=<상대>` 는 `=` 를 가진 복합 토큰이라 단어 팔이 답한다 — 앞 절의 같은 철자와
# 같은 팔이고, 그 문구가 묻힌 경로 문구다.
case "$rr_guard_msg" in
  *'buried inside an argument'*) ok "배시 가드: 래퍼 뒤 거부가 둘째 기준 단어 팔의 것이다" ;;
  *) bad "배시 가드: 래퍼 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 트리밖쓰기 timeout 5 git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: timeout 뒤의 git -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 env GIT_X=1 git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: env 뒤의 git -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 nice -n 5 git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: nice 뒤의 git -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 git --namespace x -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: --namespace <값> 뒤의 -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 git --git-dir "$WORK/other" -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: --git-dir <값> 뒤의 -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 git --work-tree "$WORK/other" -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: --work-tree <값> 뒤의 -C 도 rc 3" "$rr_guard_rc" "3"
rr_guard 트리밖쓰기 nohup git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "배시 가드: 음성 대조군 — 래퍼 뒤라도 보호 루트 밖은 rc 0" "$rr_guard_rc" "0"
rr_guard 트리밖쓰기 git --namespace x diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: 음성 대조군 — -C 없는 --namespace 만으로는 둘째 기준이 서지 않아 rc 0" "$rr_guard_rc" "0"

# 같은 결함의 두 철자가 더 있었다. 등급표는 `lockf` 와 `find -exec` 도 벗겨 안쪽 git 으로
# 등급하는데 둘째 기준을 세우는 벗기기에는 두 이름이 없어, `lockf -k -t 0 <잠금> git -C
# <형제> diff --output=<상대>` 와 `find <d> -exec git -C <형제> … {} ;` 가 정직한
# `트리밖쓰기` 로 두 가드를 지났다(실측). `lockf` 는 무인 스킬이 설계 문서 쓰기마다
# 요구하는 래퍼라 파이프라인이 실제로 만드는 형태다. 잠금 파일은 두 보호 루트 밖에 둔다.
rr_pguard 트리밖쓰기 lockf -k -t 0 "$WORK/lk.lock" git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh"
check "설치본 가드: lockf 뒤의 git -C 도 둘째 기준이 서서 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'orchestrator or hook script of the installed plugin'*)
    ok "설치본 가드: lockf 뒤 거부가 설치본 팔의 것이다" ;;
  *) bad "설치본 가드: lockf 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh" {} ';'
check "설치본 가드: find -exec 뒤의 git -C 도 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'orchestrator or hook script of the installed plugin'*)
    ok "설치본 가드: find -exec 뒤 거부가 설치본 팔의 것이다" ;;
  *) bad "설치본 가드: find -exec 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 트리밖쓰기 lockf -k -t 0 "$WORK/lk.lock" git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "설치본 가드: 음성 대조군 — lockf 뒤라도 보호 루트 밖은 rc 0" "$rr_pguard_rc" "0"
rr_guard 트리밖쓰기 lockf -k -t 0 "$WORK/lk.lock" git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json"
check "배시 가드: lockf 뒤의 git -C 도 둘째 기준이 서서 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'buried inside an argument'*) ok "배시 가드: lockf 뒤 거부가 둘째 기준 단어 팔의 것이다" ;;
  *) bad "배시 가드: lockf 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json" {} ';'
check "배시 가드: find -exec 뒤의 git -C 도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'buried inside an argument'*) ok "배시 가드: find -exec 뒤 거부가 둘째 기준 단어 팔의 것이다" ;;
  *) bad "배시 가드: find -exec 뒤 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 트리밖쓰기 lockf -k -t 0 "$WORK/lk.lock" git -C "$WORK/other/deep" diff "--output=../../elsewhere/x"
check "배시 가드: 음성 대조군 — lockf 뒤라도 보호 루트 밖은 rc 0" "$rr_guard_rc" "0"

# --- 사후 리뷰 수리 8. find 의 primary 는 하나가 아니다 -------------------------
# 벗기기가 `-exec` 계열을 만나면 **그 뒤 전부**를 안쪽 명령으로 보고 즉시 반환했다.
# `find` 문법에서 `;` 와 `{} +` 다음 토큰은 그 명령의 인자가 아니라 **다음 primary** 인데
# 꼬리로 읽혔다 — 그래서 쓰기 primary 앞에 `-exec cat {} ';'` 한 마디만 붙이면 argv
# 전체가 `읽기` 로 등급되고 네 가드가 전부 첫 줄에서 반환했다(실측, 세 리뷰어 독립
# 재현). 아래 넷은 부류를 둘로 나눈다. 앞 둘은 목적지를 argv 에 **평문 절대 경로**로
# 적으므로 등급만 넘기면 가드의 전체 경로 팔이 잡고, 뒤 둘은 목적지가 `-C` 기준
# 상대 경로라 **둘째 기준이 다중 primary 를 지나 서야만** 닫힌다 — 그래서 등급표만
# 고친 절반 수리는 뒤 둘에서 rc 0 을 남긴다. 등급 쪽 짝은 `scripts/test-gate.sh`
# 절 30b-1 에 있다. 각 양성 바로 아래에 같은 argv 의 단일 primary 판을 둬, 양성의
# rc 3 이 「`find` 를 통째로 거부한다」와 구별되게 한다.
rr_pguard 워크트리쓰기 find "$RRP_INST/orchestrator" -name nonexistent-9x7 -exec cat {} ';' -delete
check "설치본 가드: 첫 primary 뒤에 온 -delete 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 find "$RRP_INST/orchestrator" -name nonexistent-9x7 -delete
check "설치본 가드: 단일 primary 대조군 — 같은 -delete 는 그대로 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 find "$WORK/other/deep" -name nonexistent-9x7 -exec cat {} ';' -fprintf "$RRP_INST/orchestrator/gate.sh" x
check "설치본 가드: 첫 primary 뒤에 온 -fprintf 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 find "$WORK/other/deep" -name nonexistent-9x7 -fprintf "$RRP_INST/orchestrator/gate.sh" x
check "설치본 가드: 단일 primary 대조군 — 같은 -fprintf 는 그대로 rc 3" "$rr_pguard_rc" "3"
rr_pguard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec true {} ';' -exec git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh" {} ';'
check "설치본 가드: 앞선 primary 가 있어도 둘째 기준이 서서 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'orchestrator or hook script of the installed plugin'*)
    ok "설치본 가드: 다중 primary 거부가 설치본 팔의 것이다" ;;
  *) bad "설치본 가드: 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec git -C "$WORK/other/deep" diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh" {} ';'
check "설치본 가드: 단일 primary 대조군 — 같은 철자는 그대로 rc 3" "$rr_pguard_rc" "3"
rr_guard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec echo {} ';' -exec git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json" {} ';'
check "배시 가드: 앞선 primary 가 있어도 둘째 기준이 서서 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'buried inside an argument'*) ok "배시 가드: 다중 primary 거부가 둘째 기준 단어 팔의 것이다" ;;
  *) bad "배시 가드: 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac
rr_guard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec git -C "$WORK/other/deep" diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json" {} ';'
check "배시 가드: 단일 primary 대조군 — 같은 철자는 그대로 rc 3" "$rr_guard_rc" "3"

# --- 사후 리뷰 수리 9. 기준을 세울 수 없는 모양은 기준이 없는 모양이 아니다 ------
# `-execdir`·`-okdir` 는 안쪽 명령을 **매치마다 그 디렉터리에서** 돌린다. 벗기기의
# 계약이 「빈 문자열 = 기준 없음」이고 기준 없음은 허용 방향이라, `-C` 가 없거나
# `-C .` 이거나 `-okdir` 이거나 맨 이름 피연산자이면 `cb` 가 아예 서지 않아 두 가드가
# rc 0 으로 통과시켰다(실측). 이제 벗기기가 거부 방향의 제3상태를 답하고 가드가 그것을
# 「기준 없음」이 아니라 거부로 읽는다. `exec` 경로는 이 argv 를 등급에서 한 걸음 먼저
# 거부하므로, 아래 행이 재는 것은 가드를 직접 무는 경로다.
rr_pguard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -execdir git diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh" {} ';'
check "설치본 가드: -C 없는 -execdir 는 rc 3" "$rr_pguard_rc" "3"
case "$rr_pguard_msg" in
  *'each match'"'"'s own directory'*) ok "설치본 가드: -execdir 거부가 기준 불가 팔의 것이다" ;;
  *) bad "설치본 가드: -execdir 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
esac
rr_pguard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -execdir git -C . diff "--output=../../installed/plugins/cc-cmds/orchestrator/gate.sh" {} ';'
check "설치본 가드: -C . 인 -execdir 도 rc 3" "$rr_pguard_rc" "3"
rr_pguard 워크트리쓰기 find "$WORK/other/deep" -maxdepth 0 -okdir rm x {} ';'
check "설치본 가드: -okdir 도 rc 3" "$rr_pguard_rc" "3"
rr_guard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -execdir git diff "--output=../../runroot/cc-cmds/run/victim/settings/x.json" {} ';'
check "배시 가드: -C 없는 -execdir 는 rc 3" "$rr_guard_rc" "3"
# 음성 대조군 — 같은 자리의 `-exec` 는 기준을 세울 수 있으므로 보호 루트 밖이면 지난다.
# 없으면 위 넷의 rc 3 이 「`find` 를 통째로 거부한다」와 구별되지 않는다.
rr_guard 트리밖쓰기 find "$WORK/other/deep" -maxdepth 0 -exec git -C "$WORK/other/deep" diff "--output=../../elsewhere/x" {} ';'
check "배시 가드: 음성 대조군 — -exec 는 기준이 서고 보호 루트 밖이면 rc 0" "$rr_guard_rc" "0"

# --- 사후 리뷰 수리 10. 등급을 모르는 primary 는 옆 primary 에 지워지지 않는다 -----
# 다중 primary 를 접는 결합자가 「인식되지 않는 쪽이 진다」 규약이라, 등급표에 없는
# 안쪽 명령 뒤에 `-exec cat {} ';'` 한 마디만 붙이면 `등급 미상` 이 지워지고 argv 전체가
# `읽기` 가 됐다. 두 가드는 `읽기` 에서 첫 줄에 반환하므로, 안쪽 명령의 인자가 보호
# 경로를 축자로 들고 있어도 rc 0 이었다(실측). 검색 루트가 보호 경로인 모양은 가드의
# 축자 스캔이 루트 자체를 잡아 수리 전후 모두 rc 3 이라 이 결함을 재지 못하므로,
# 보호 경로를 안쪽 명령의 인자로 든다.
#
# 가드는 `exec` 가 계산한 등급을 받으므로, 여기서도 등급을 리터럴로 적지 않고
# 게이트의 등급표에 물어 넘긴다 — 리터럴 `워크트리쓰기` 를 넘기면 폴드가 `읽기` 로
# 세탁해도 가드는 보지 못해 이 행들이 수리 전에도 초록이다(실측).
rr_graded() {
  # rr_graded <argv…> — 게이트를 소싱해 `exec` 경로와 같은 `surface_of_argv0` 답을 낸다.
  RR_G_GATE="$script_dir/gate.sh" bash -c '
    CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY
    . "$RR_G_GATE" >/dev/null 2>&1 || exit 9
    surface_of_argv0 "$@"
  ' _ "$@"
}
# 헬퍼가 죽어 빈 값을 내도 가드는 `읽기` 가 아닌 모든 값에서 스캔으로 진행해 rc 3 을
# 내므로, rc 만 보는 단언은 등급 계산 없이도 초록이다. 그래서 가드 단언마다 앞에서
# 등급이 실제로 나왔는지 먼저 세고, 나오지 않았으면 그 가드 단언을 건너뛰어 실패만
# 남긴다.
rr_g_must() {
  # rr_g_must <값> — 비었으면 실패로 세고 1 을 반환한다.
  [ -n "$1" ] && return 0
  bad "rr_graded 가 등급을 내지 못했다" "헬퍼가 죽었거나 게이트를 소싱하지 못했다 — 뒤의 가드 단언은 등급 계산을 재지 않는다"
  return 1
}
rr_g=$(rr_graded find "$WORK/other/deep" -maxdepth 0 -exec unknowncmd "$RRP_INST/orchestrator/gate.sh" {} ';' -exec cat {} ';')
check "등급 미상 primary 뒤에 읽기 primary 가 와도 등급 미상이다" "$rr_g" "등급 미상"
if rr_g_must "$rr_g"; then
  rr_pguard "$rr_g" find "$WORK/other/deep" -maxdepth 0 -exec unknowncmd "$RRP_INST/orchestrator/gate.sh" {} ';' -exec cat {} ';'
  check "설치본 가드: 등급 미상 primary 뒤에 읽기 primary 가 와도 rc 3" "$rr_pguard_rc" "3"
  case "$rr_pguard_msg" in
    *'orchestrator or hook script of the installed plugin'*)
      ok "설치본 가드: 등급 미상 다중 primary 거부가 설치본 팔의 것이다" ;;
    *) bad "설치본 가드: 등급 미상 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
  esac
fi
rr_g=$(rr_graded find "$WORK/other/deep" -maxdepth 0 -exec unknowncmd "$RR/cc-cmds/run/victim/settings/x.json" {} ';' -exec cat {} ';')
if rr_g_must "$rr_g"; then
  rr_guard "$rr_g" find "$WORK/other/deep" -maxdepth 0 -exec unknowncmd "$RR/cc-cmds/run/victim/settings/x.json" {} ';' -exec cat {} ';'
  check "배시 가드: 등급 미상 primary 뒤에 읽기 primary 가 와도 rc 3" "$rr_guard_rc" "3"
  case "$rr_guard_msg" in
    *'this is another run directory'*) ok "배시 가드: 등급 미상 다중 primary 거부가 형제 런 팔의 것이다" ;;
    *) bad "배시 가드: 등급 미상 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
  esac
fi
# 안쪽 `find` 의 `-execdir` 가 답한 `형태 미상` 도 같은 폴드를 지난다. 바깥 `-execdir`
# 가 앞에 오는 모양은 벗기기가 그 자리에서 반환하므로 수리 전에도 rc 3 인 상한 고정 행이다.
#
# 아래 두 가드 행은 **가드 단위 시험이며 종단간 경로를 재지 않는다.** 실제 `exec` 는
# `형태 미상` 을 등급 직후 거부하므로(exit 2) 이 argv 로는 가드가 호출조차 되지 않는다.
# 그 종단간 거부는 scripts/test-gate.sh 30b-1 절이 실제 `gate.sh exec` 로 잰다.
rr_g=$(rr_graded find "$WORK/other/deep" -maxdepth 0 -exec find . -execdir rm x {} ';' -exec cat {} ';')
check "안쪽 find 의 형태 미상이 옆 읽기 primary 에 지워지지 않는다" "$rr_g" "형태 미상"
if rr_g_must "$rr_g"; then
  rr_pguard "$rr_g" find "$WORK/other/deep" -maxdepth 0 -exec find . -execdir rm x {} ';' -exec cat {} ';'
  check "설치본 가드: 안쪽 find 의 -execdir 뒤에 읽기 primary 가 와도 rc 3" "$rr_pguard_rc" "3"
  case "$rr_pguard_msg" in
    *'each match'"'"'s own directory'*) ok "설치본 가드: 안쪽 -execdir 다중 primary 거부가 기준 불가 팔의 것이다" ;;
    *) bad "설치본 가드: 안쪽 -execdir 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
  esac
fi
rr_g=$(rr_graded find "$WORK/other/deep" -maxdepth 0 -execdir rm x {} ';' -exec cat {} ';')
if rr_g_must "$rr_g"; then
  rr_pguard "$rr_g" find "$WORK/other/deep" -maxdepth 0 -execdir rm x {} ';' -exec cat {} ';'
  check "설치본 가드: -execdir 뒤에 읽기 primary 가 와도 rc 3" "$rr_pguard_rc" "3"
  case "$rr_pguard_msg" in
    *'each match'"'"'s own directory'*) ok "설치본 가드: -execdir 다중 primary 거부가 기준 불가 팔의 것이다" ;;
    *) bad "설치본 가드: -execdir 다중 primary 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_pguard_msg" ;;
  esac
fi
unset -f rr_g_must
unset RR_G_CWD rr_g

# 두 이름이 빠진 원인은 벗기기 목록이 등급표의 위임 목록과 따로 적혀 있다는 것이다.
# 그래서 이름을 하나씩 고정하는 대신 두 집합을 대조한다: 등급표가 `surface_of_<이름>`
# 으로 보내고 그 함수가 `gate_unwrap_*` 로 안쪽 명령을 푸는 이름은 전부, 둘째 기준의
# 벗기기에도 팔이 있어야 한다. `rg` 만 이름 붙여 뺀다 — `--pre` 뒤 한 단어만 넘기므로
# `-C <디렉터리>` 와 피연산자를 함께 실을 수 없다. 모은 집합이 비면 추출이 깨진 것이라
# 그것도 실패로 센다 — 그렇지 않으면 이 대조는 아무것도 비교하지 않고 초록이 된다.
rr_unwrap_parity=$( RR_G_GATE="$script_dir/gate.sh" bash -c '
  CC_GATE_SOURCE_ONLY=1; export CC_GATE_SOURCE_ONLY
  . "$RR_G_GATE" >/dev/null 2>&1 || { echo "소싱 실패"; exit 0; }
  table=$(declare -f surface_of_argv0)
  peel=$(declare -f gate_argv_chdir_base_of)
  n=0; missing=""
  for f in $(declare -F | sed -n "s/^declare -f surface_of_//p"); do
    [ "$f" = argv0 ] && continue
    case "$(declare -f "surface_of_$f")" in *gate_unwrap_*) ;; *) continue ;; esac
    case "$table" in *"surface_of_$f "*) ;; *) continue ;; esac
    n=$((n + 1))
    [ "$f" = rg ] && continue
    grep -Eq "(^|[[:space:]|])$f([[:space:]]*[|)])" <<<"$peel" || missing="$missing $f"
  done
  [ "$n" -gt 0 ] || { echo "위임 이름을 하나도 모으지 못했다"; exit 0; }
  echo "n=$n missing=[${missing# }]"
' )
case "$rr_unwrap_parity" in
  *'missing=[]') ok "둘째 기준의 벗기기가 등급표의 위임 이름을 rg 말고 모두 덮는다 ($rr_unwrap_parity)" ;;
  *) bad "둘째 기준 벗기기와 등급표 위임 목록의 대조" "어긋났다: $rr_unwrap_parity" ;;
esac

# --- argv0 은 쓰기 대상이 아니다 ---------------------------------------------
# 고정 사본이 `<RUN_DIR>/plugin/cc-cmds/` 에 있으므로, 스테이지가 그 사본의
# 스크립트를 규약이 정한 경로로 부르면 argv0 자신이 런 디렉터리 아래로 떨어진다.
# 그것을 쓰기 대상으로 읽으면 `plugin/…` 이 어느 허용 가지에도 맞지 않아 거부되고,
# 실측으로 무인 설계 스테이지가 팀원을 하나도 못 띄운 채 런이 닫혔다. 파일은
# 실행된다고 쓰이지 않으므로 이 원소를 건너뛰어도 허용 목록이 잃는 것은 없다.
rr_guard 트리밖쓰기 "$MYRUN/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh" some-slug
check "배시 가드: 자기 런 고정 사본의 스크립트를 실행하는 것은 rc 0" "$rr_guard_rc" "0"
# 음성 대조군 — 같은 경로가 쓰기 **대상** 자리에 오면 그대로 거부다. 없으면 위
# 단언의 초록이 「고정 사본이 통째로 열렸다」와 구별되지 않는다.
rr_guard 워크트리쓰기 cp x "$MYRUN/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh"
check "배시 가드: 음성 대조군 — 같은 경로가 쓰기 대상이면 rc 3" "$rr_guard_rc" "3"
# 그리고 형제 런의 고정 사본을 **실행**하는 것은 argv0 이라도 거부다 — 그 팔은
# 쓰기 대상 판정에 기대지 않는다.
rr_guard 트리밖쓰기 "$RR/cc-cmds/run/victim/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh" some-slug
check "배시 가드: 형제 런 고정 사본의 실행은 argv0 이어도 rc 3" "$rr_guard_rc" "3"
case "$rr_guard_msg" in
  *'this is another run directory'*) ok "배시 가드: 그 거부가 형제 런 팔의 것이다" ;;
  *) bad "배시 가드: 형제 런 argv0 거부 사유" "다른 팔이 답했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
esac

# --- 그리고 그 앵커는 심링크 **조상**으로 통째로 우회됐다 --------------------
# 위 열두 단언은 전부 직접 철자이고 이 절에 `ln -s` 가 한 줄도 없었다. 아이노드 팔은
# 조상 성분을 아이노드로 비교하되 사슬을 거슬러 오르는 것은 **어휘적**이라, 앵커된
# 디렉터리를 *가리키는* 링크는 잡히고 그 **안쪽**을 가리키는 링크는 잡히지 않는다 —
# `$RUN_DIR` 은 보호 대상이 바로 안에 있는 말단 앵커지만 런 루트는 한 단계 더 깊은
# 비말단 앵커라, 그 한 단계를 링크로 건너뛰면 앵커가 사슬에 아예 등장하지 않는다.
# 실제 `Write` 도구가 그 링크를 관통해 피해 런 안에 파일을 만드는 것까지 확인된
# 벡터이고, 착지하는 것은 그 런의 훅·권한 설정과 레인 기록이다.
ln -sfn "$RR/cc-cmds/run/victim" "$WORK/L-victim" 2>/dev/null
ln -sfn "$MYRUN"                 "$WORK/L-self"   2>/dev/null
ln -sfn "$RR/cc-cmds/run"        "$WORK/L-root"   2>/dev/null
if [ -L "$WORK/L-victim" ] && [ -d "$WORK/L-victim" ]; then
  check "형제 런을 가리키는 심링크 조상을 통한 철자도 거부" \
    "$(hook_decide_rr "$WORK/L-victim/config-dir")" "deny"
  check "그 심링크를 통한 스테이지 설정 파일도 거부 (그 런의 훅·권한 그 자체다)" \
    "$(hook_decide_rr "$WORK/L-victim/settings/impl.json")" "deny"
  check "그 심링크를 통한 오케스트레이터 기록도 거부" \
    "$(hook_decide_rr "$WORK/L-victim/orchestrator-dir")" "deny"
  check "런 루트를 가리키는 심링크를 통한 철자도 거부" \
    "$(hook_decide_rr "$WORK/L-root/victim/config-dir")" "deny"
  # `deny` 만 재면 어느 팔이 답했는지 모른다. 사이클 2 가 실측으로 확정한 것이
  # 정확히 이것이다 — 한쪽 팔은 `deny` 단언으로 잡히지 않고 사유 문면 단언만이 잡는다.
  case "$(hook_reason_rr "$WORK/L-victim/config-dir")" in
    *'this is another run directory'*) ok "심링크 조상 거부가 형제 런 팔의 것이다" ;;
    *) bad "심링크 조상 거부 사유" "다른 팔이 먼저 거부했다 — 이 단언들이 공허하다" ;;
  esac
  # 음성 대조군 넷. 없으면 위 넷의 통과가 「런 루트 밖 링크를 통째로 거부한다」와
  # 구별되지 않고, 통째 거부는 파이프라인 자신이 쓰는 경로를 함께 막는다.
  check "음성 대조군: 자기 런을 가리키는 심링크 조상의 중단 기록은 그대로 허용" \
    "$(hook_decide_rr "$WORK/L-self/halt/impl.md")" "allow"
  check "음성 대조군: 자기 런을 가리키는 심링크 조상의 계획 파일도 그대로 허용" \
    "$(hook_decide_rr "$WORK/L-self/slice-D.plan.md")" "allow"
  check "음성 대조군: 자기 런을 가리키는 심링크의 기준선은 그대로 거부" \
    "$(hook_decide_rr "$WORK/L-self/config-dir")" "deny"
  case "$(hook_reason_rr "$WORK/L-self/config-dir")" in
    *'this is another run directory'*) bad "자기 런 심링크 거부 사유" "새 팔이 자기 런까지 삼켰다" ;;
    *) ok "자기 런 심링크 거부는 종전 팔이 낸다" ;;
  esac

  # --- 그리고 배시 절반은 그 링크 셋에 대해 한 행도 갖지 않았다 -----------------
  # 위 여덟 단언은 전부 `hook_decide_rr` 에 대한 것이다. 같은 벡터를 `Bash` 로
  # 보내면 판정하는 것은 두 배시 가드이고, 둘 다 경로를 어휘적으로만 해소했다 —
  # `pwd -P` 는 루트에만 쓰고 인자에는 쓰지 않으며 `stat` 이 없다. 심링크 조상을
  # 거친 인자는 `..` 도 없고 상대 경로도 아니며 어휘적으로 정규형인 데다 어느
  # 루트와도 부분 문자열을 공유하지 않아 모든 팔을 빗나간다. 한쪽만 닫히면 닫힌
  # 쪽의 초록이 다른 쪽의 열림을 가린다(이 파일 위쪽의 같은 규범).
  rr_guard 워크트리쓰기 cp x "$WORK/L-victim/settings/x.json"
  check "배시 가드: 형제 런을 가리키는 심링크 조상도 rc 3" "$rr_guard_rc" "3"
  case "$rr_guard_msg" in
    *'this is another run directory'*) ok "배시 가드: 심링크 조상 거부가 형제 런 팔의 것이다" ;;
    *) bad "배시 가드: 심링크 조상 거부 사유" "다른 팔이 먼저 거부했다 — 이 단언이 공허하다: $rr_guard_msg" ;;
  esac
  rr_guard 워크트리쓰기 cp x "$WORK/L-root/victim/settings/x.json"
  check "배시 가드: 런 루트를 가리키는 심링크 조상도 rc 3" "$rr_guard_rc" "3"
  rr_guard 워크트리쓰기 cp x "$WORK/L-self/config-dir"
  check "배시 가드: 자기 런을 가리키는 심링크의 기준선은 rc 3" "$rr_guard_rc" "3"
  case "$rr_guard_msg" in
    *'this is another run directory'*) bad "배시 가드: 자기 런 심링크 거부 사유" "물리 철자가 자기 런 배제를 지나치고 형제 런으로 읽혔다" ;;
    *) ok "배시 가드: 자기 런 심링크 거부는 종전 팔이 낸다" ;;
  esac
  # 음성 대조군 둘. 없으면 위 셋의 통과가 「링크를 통째로 거부한다」와 구별되지
  # 않고, 통째 거부는 이 파이프라인 자신이 쓰는 두 이름을 함께 막는다.
  rr_guard 워크트리쓰기 cp x "$WORK/L-self/halt/x.md"
  check "배시 가드: 음성 대조군 — 자기 런 심링크의 중단 기록은 rc 0" "$rr_guard_rc" "0"
  rr_guard 워크트리쓰기 cp x "$WORK/L-self/slice-D.plan.md"
  check "배시 가드: 음성 대조군 — 자기 런 심링크의 계획 파일도 rc 0" "$rr_guard_rc" "0"

  ln -sfn "$RRP_INST" "$WORK/L-inst" 2>/dev/null
  if [ -L "$WORK/L-inst" ] && [ -d "$WORK/L-inst" ]; then
    rr_pguard 워크트리쓰기 cp x "$WORK/L-inst/orchestrator/gate.sh"
    check "설치본 가드: 심링크 조상을 통한 설치본 스크립트도 rc 3" "$rr_pguard_rc" "3"
    rr_pguard 워크트리쓰기 cp x "$WORK/L-inst/orchestrator"
    check "설치본 가드: 심링크 조상 + 컨테이너 철자도 rc 3" "$rr_pguard_rc" "3"
    rr_pguard 워크트리쓰기 cp x "$RRP_WT/orchestrator/gate.sh"
    check "설치본 가드: 음성 대조군 — 세그먼트 워크트리는 링크 팔 뒤에도 rc 0" "$rr_pguard_rc" "0"
  else
    printf 'NOTE: 설치본 심링크 픽스처를 만들지 못해 건너뛴다\n'
  fi
else
  printf 'NOTE: 형제 런 심링크 픽스처를 만들지 못해 건너뛴다\n'
fi
# 물리화가 「부모가 실재할 때만 판정한다」로 퇴화하면 이것이 함께 막힌다. 아직
# 만들어지지 않은 디렉터리 아래로 쓰는 것은 이 트리 어디서나 정당하다.
check "음성 대조군: 아직 없는 디렉터리 아래의 평범한 쓰기는 그대로 허용" \
  "$(hook_decide_rr "$WORK/no-such-dir-yet/deep/new.txt")" "allow"

# --- 그리고 **말단** 링크로도 통째로 우회됐다 (한 뿌리의 둘째 기전) ----------
# 위 절이 닫은 것은 조상 링크가 앵커의 **안쪽**을 가리키는 경우다. 같은 뿌리
# (`hook_under` 가 조상 성분을 아이노드로 비교하되 사슬은 어휘적으로 오른다)에서
# 나오는 둘째 기전은 **말단** 링크가 앵커 안의 **파일**을 가리키는 것이고, 조상
# 물리화는 실재하는 가장 깊은 **디렉터리**에서만 접으므로 파일 말단은 어휘 꼬리로
# 남아 그것을 닫지 못했다.
#
# 실측된 규칙이 깔끔했다 — **파일 앵커가 있는 자리는 닫히고 디렉터리 앵커만 있는
# 자리는 열리며, 런 디렉터리에는 파일 앵커가 하나도 없었다.** 아래 일곱 행이 그
# 표 자신이다. 여섯은 `allow` 였고, 파일 앵커가 함께 있던 일곱째만 `deny` 였다.
# 그리고 `allow` 뒤의 쓰기가 실제로 링크를 관통해 피해 런의 `config-dir` 을 바꿨다.
#
# 왜 눈에 띄지 않았는지도 이 표가 설명한다 — **매달린** 말단은 이미 `deny` 였다.
# 더 어려운 경우가 닫히고 더 쉬운 경우가 열린 역전이라, 스위트의 초록이 이 부류를
# 재고 있다는 착시를 만들었다. 그 매달린 팔은 되돌리지 않으며 위쪽에 그대로 있다.
mkdir -p "$RR/cc-cmds/run/victim/settings" "$HH/.claude-x/projects/p" \
         "$HH/.claude-y/projects" "$HH/.config/cc-cmds/lanes"
: > "$RR/cc-cmds/run/victim/config-dir"
: > "$RR/cc-cmds/run/victim/settings/impl.json"
: > "$MYRUN/config-dir"
: > "$HH/.claude-x/projects/p/a.jsonl"
: > "$HH/.claude-y/projects/a.jsonl"
: > "$HH/.config/cc-cmds/lanes/x.json"
: > "$HH/.claude-x/settings.json"
leaf_n=0
leaf_row() {
  # leaf_row <단언 이름> <표적의 직접 철자> <기대 거부 문면 조각>
  #
  # 표적을 가리키는 말단 링크를 앵커 **밖**($WORK)에 만들어 두 철자를 함께 잰다 —
  # 직접 철자와 링크 철자가 **같은 문면으로** 거부돼야 한다. 판정만 재면 두 팔이
  # 갈린 것을 못 보고, 문면까지 재면 1차·2차 패스의 앵커 목록이 발산하는 순간
  # 붉어진다. 나란한 두 목록 중 한쪽만 고쳐도 초록인 실패 방식이 이 파일이 이미
  # 여러 자리에 적어 둔 것이다.
  leaf_n=$((leaf_n + 1))
  local nm="$1" tgt="$2" frag="$3" lnk="$WORK/LEAF-$leaf_n"
  ln -sfn "$tgt" "$lnk" 2>/dev/null
  if [ ! -L "$lnk" ] || [ ! -e "$lnk" ]; then
    bad "말단 링크 픽스처: $nm" "링크를 만들지 못했거나 표적이 실재하지 않는다: $tgt"
    return
  fi
  check "말단 링크: $nm 은 거부" "$(hook_decide_rr "$lnk")" "deny"
  case "$(hook_reason_rr "$lnk")" in
    *"$frag"*) ok "말단 링크: $nm 의 거부 문면이 그 자리의 것이다" ;;
    *) bad "말단 링크 거부 사유: $nm" "다른 팔이 먼저 거부했다 — 이 단언이 공허하다: $(hook_reason_rr "$lnk")" ;;
  esac
  check "직접 철자: $nm 도 같은 판정" "$(hook_decide_rr "$tgt")" "deny"
  case "$(hook_reason_rr "$tgt")" in
    *"$frag"*) ok "직접 철자: $nm 의 거부 문면이 링크 철자의 것과 같다" ;;
    *) bad "두 철자 발산: $nm" "직접 철자와 링크 철자가 다른 팔에 답해진다 — 앵커 목록이 갈렸다" ;;
  esac
}
leaf_row "형제 런의 레인 기록"        "$RR/cc-cmds/run/victim/config-dir"        'this is another run directory'
leaf_row "형제 런의 스테이지 설정"    "$RR/cc-cmds/run/victim/settings/impl.json" 'this is another run directory'
leaf_row "자기 런의 레인 기록"        "$MYRUN/config-dir"                        'the only paths in the run directory a stage is declared to write'
leaf_row "자기 레인의 트랜스크립트"   "$HH/.claude-x/projects/p/a.jsonl"         'session transcripts are the approval-reading channel'
leaf_row "형제 레인의 트랜스크립트"   "$HH/.claude-y/projects/a.jsonl"           'the session transcripts of a sibling lane'
leaf_row "운영자 스코프의 레인 기록"  "$HH/.config/cc-cmds/lanes/x.json"         'the operator-scope configuration directory'
# 일곱째. 이것만 종전에도 `deny` 였고 — 그 자리에 파일 앵커가 있었기 때문이다 —
# 이번 변경 뒤에도 **같은 문면**이어야 한다. 2차 패스를 1차 **뒤**에 두는 것이
# 그것을 보장하고, 앞에 두면 이 행의 사유 단언이 함께 붉어진다.
leaf_row "사용자 스코프 설정"         "$HH/.claude-x/settings.json"              'user-scope settings are the hook installation channel'
# 여덟째부터 열째. 이 셋은 1차 패스에만 팔이 있고 2차 말단 패스에는 없어서, 병합
# 트리에서 **직접 철자는 `deny`, 말단 심링크는 `allow`** 로 갈렸던 자리다. 어느 쪽
# 브랜치 단독으로도 성립하지 않고 오직 병합에서만 성립하는 부류라 양쪽 스위트가
# 모두 초록이었고, 그래서 이 행들이 재는 것은 팔의 존재가 아니라 **두 패스가 같은
# 목록을 본다는 것**이다. `leaf_row` 가 두 철자를 함께 재므로 행 하나가 곧 그 단언이다.
mkdir -p "$HH/.claude-x/backups" "$HH/.claude-x/file-history" "$WORK/proj"
: > "$HH/.claude-x/backups/b.md"
: > "$HH/.claude-x/file-history/h.md"
: > "$WORK/proj/CLAUDE.md"
leaf_row "롤백 기준선"                "$HH/.claude-x/backups/b.md"               'the rollback baseline and the version history'
leaf_row "판본 이력"                  "$HH/.claude-x/file-history/h.md"          'the rollback baseline and the version history'
leaf_row "라이브 프리픽스"            "$WORK/proj/CLAUDE.md"                     'a live prefix git does not track'
# 자기 런 거부가 형제 런 팔에 삼켜지지 않았는지. `$RUN_DIR` 이 런 루트 아래라
# 순서가 뒤집히면 이 런의 허용 이름까지 형제 런 문면으로 거부된다.
case "$(hook_reason_rr "$WORK/LEAF-3")" in
  *'this is another run directory'*) bad "말단 링크 순서" "자기 런의 말단 링크가 형제 런 문면으로 거부됐다 — 2차 패스의 순서가 뒤집혔다" ;;
  *) ok "말단 링크: 자기 런 거부가 형제 런 팔에 삼켜지지 않는다" ;;
esac

# 거짓 양성 대조군. 이것들이 없으면 위 일곱의 통과가 「말단이 심링크면 통째로
# 거부한다」와 구별되지 않고, 통째 거부는 이 런의 스테이지가 아무것도 못 하게
# 만든다 — 파이프라인 자신이 멈춘다.
: > "$WORK/leaf-plain.txt"
ln -sfn "$WORK/leaf-plain.txt" "$WORK/LEAF-ok-plain" 2>/dev/null
check "음성 대조군: 앵커 어디에도 닿지 않는 표적을 가리키는 말단 링크는 허용" \
  "$(hook_decide_rr "$WORK/LEAF-ok-plain")" "allow"
ln -sfn "$HH/.claude-y/todos/t.json" "$WORK/LEAF-ok-lane" 2>/dev/null
mkdir -p "$HH/.claude-y/todos"; : > "$HH/.claude-y/todos/t.json"
check "음성 대조군: 레인 안이라도 강제 표면이 아닌 파일을 가리키는 말단 링크는 허용" \
  "$(hook_decide_rr "$WORK/LEAF-ok-lane")" "allow"
ln -sfn "$MYRUN" "$WORK/LEAF-ok-selfdir" 2>/dev/null
check "음성 대조군: 자기 런 디렉터리 자신을 가리키는 말단 링크는 허용" \
  "$(hook_decide_rr "$WORK/LEAF-ok-selfdir")" "allow"
# 이 둘은 말단이 심링크가 **아니므로** 2차 패스가 아예 돌지 않아야 한다. 돌기
# 시작하면 스테이지가 중단 기록도 계획도 남기지 못한다.
check "음성 대조군: 자기 런의 중단 기록은 말단 패스 뒤에도 그대로 허용" \
  "$(hook_decide_rr "$MYRUN/halt/impl.md")" "allow"
check "음성 대조군: 자기 런의 계획 파일도 말단 패스 뒤에도 그대로 허용" \
  "$(hook_decide_rr "$MYRUN/slice-D.plan.md")" "allow"
# 그리고 아직 만들어지지 않은 말단. `[ -e ]` 를 조건으로 걸지 않으면 이것이 함께
# 막히고, 아직 없는 디렉터리 아래로 쓰는 것은 이 트리 어디서나 정당하다.
check "음성 대조군: 아직 없는 말단은 말단 패스에 들어가지 않는다" \
  "$(hook_decide_rr "$WORK/leaf-not-yet/deep/new.txt")" "allow"
# 순환 링크는 판정 불가이고, 판정 불가는 허용이 아니다.
ln -sfn "$WORK/LEAF-loop-b" "$WORK/LEAF-loop-a" 2>/dev/null
ln -sfn "$WORK/LEAF-loop-a" "$WORK/LEAF-loop-b" 2>/dev/null
if [ -L "$WORK/LEAF-loop-a" ]; then
  check "순환 말단 링크는 거부 (매달린 팔이 답한다 — 판정 불가는 허용이 아니다)" \
    "$(hook_decide_rr "$WORK/LEAF-loop-a")" "deny"
else
  printf 'NOTE: 순환 링크를 만들지 못해 건너뛴다\n'
fi

# --- 조상 링크: 물리 접기가 한 앵커에만 걸려 있었다 --------------------------
# 위 조상 링크 절은 전부 런 루트 계열이고, 그것이 유일하게 닫혀 있던 계열이다.
# 링크를 앵커 **밖**에 두고 표적만 한 단계씩 깊게 옮기면 나머지 앵커는 전부
# 우회됐다 — 실측 격자에서 `$cfg/projects`·`$xdgcc`·형제 레인 `projects/` 셋 다
# 0단은 `deny` 이고 1단·2단은 `ALLOW` 이며, 같은 파일의 **직접 철자는 전부 `deny`**
# 였다. `allow` 를 받은 뒤의 쓰기가 실제로 운영자 스코프 레인 기록과 세션
# 트랜스크립트를 관통해 바꿨다.
#
# **0단만 재는 픽스처는 아무것도 재지 못한다.** 0단이 닫히는 것은 보호가 아니라
# 우연이다 — 링크 표적의 아이노드가 마침 앵커 **자신**이라 조상 성분 비교가 답한
# 것뿐이고, 한 단계만 깊어지면 그 앵커는 어휘 사슬에 영원히 등장하지 않는다.
# 그래서 아래 행들은 전부 1단 이상이다.
anc_n=0
anc_row() {
  # anc_row <단언 이름> <링크가 가리킬 디렉터리> <그 아래 꼬리> <기대 거부 문면 조각>
  #
  # 링크를 앵커 밖($WORK)에 두고 그 링크를 **조상 성분으로** 지나는 철자를 만든다.
  # 말단은 평범한 파일이므로 말단 심링크 패스는 아예 돌지 않는다 — 이 벡터에
  # 답하는 것은 조상 물리 접기뿐이고, 그래서 이 행이 그 팔에 하중을 건다.
  anc_n=$((anc_n + 1))
  local nm="$1" dir="$2" tail="$3" frag="$4" lnk="$WORK/ANC-$anc_n"
  ln -sfn "$dir" "$lnk" 2>/dev/null
  if [ ! -L "$lnk" ] || [ ! -d "$lnk" ]; then
    bad "조상 링크 픽스처: $nm" "디렉터리를 가리키는 링크를 만들지 못했다: $dir"
    return
  fi
  check "조상 링크: $nm 은 거부" "$(hook_decide_rr "$lnk/$tail")" "deny"
  case "$(hook_reason_rr "$lnk/$tail")" in
    *"$frag"*) ok "조상 링크: $nm 의 거부 문면이 그 자리의 것이다" ;;
    *) bad "조상 링크 거부 사유: $nm" "다른 팔이 답했다 — 이 단언이 공허하다: $(hook_reason_rr "$lnk/$tail")" ;;
  esac
  check "직접 철자: $nm 도 같은 판정" "$(hook_decide_rr "$dir/$tail")" "deny"
  case "$(hook_reason_rr "$dir/$tail")" in
    *"$frag"*) ok "직접 철자: $nm 의 거부 문면이 링크 철자의 것과 같다" ;;
    *) bad "두 철자 발산: $nm" "직접 철자와 링크 철자가 다른 팔에 답해진다 — 물리 접기가 이 앵커에 걸리지 않았다" ;;
  esac
}
mkdir -p "$HH/.claude-x/projects/p/deep" "$HH/.claude-y/projects" \
         "$HH/.config/cc-cmds/lanes"
anc_row "사용자 스코프 projects 1단"  "$HH/.claude-x/projects/p"        "a.jsonl" \
  'session transcripts are the approval-reading channel'
anc_row "사용자 스코프 projects 2단"  "$HH/.claude-x/projects/p/deep"   "a.jsonl" \
  'session transcripts are the approval-reading channel'
anc_row "운영자 스코프 1단"           "$HH/.config/cc-cmds/lanes"       "x.json" \
  'the operator-scope configuration directory'
anc_row "형제 레인 projects 1단"      "$HH/.claude-y/projects"          "a.jsonl" \
  'the session transcripts of a sibling lane'
# 거짓 양성 대조군 둘. 물리 접기를 넓히면 「링크를 조상으로 지나면 통째로 거부」로
# 퇴화하기 쉽고, 그 퇴화는 이 파이프라인 자신이 쓰는 경로를 함께 막는다.
mkdir -p "$WORK/anc-plain/sub"
ln -sfn "$WORK/anc-plain" "$WORK/ANC-ok" 2>/dev/null
check "음성 대조군: 앵커 밖을 가리키는 조상 링크는 그대로 허용" \
  "$(hook_decide_rr "$WORK/ANC-ok/sub/f.txt")" "allow"
# 그리고 자기 레인 안이라도 강제 표면이 아닌 자리. 접기가 앵커 전체를 삼키면
# 이것이 함께 붉어진다.
mkdir -p "$HH/.claude-x/todos"
ln -sfn "$HH/.claude-x/todos" "$WORK/ANC-ok-todos" 2>/dev/null
check "음성 대조군: 레인 안이라도 강제 표면이 아닌 자리를 지나는 조상 링크는 허용" \
  "$(hook_decide_rr "$WORK/ANC-ok-todos/t.json")" "allow"

# --- 하드링크: 두 층이 갈리는 유일한 벡터인데 픽스처가 0개였다 ---------------
# 위 일곱 행은 전부 **심링크**다. 하드링크는 따라갈 링크가 없어 2차 말단 패스의
# 진입 조건(「말단이 심링크이고 표적이 실재한다」)에 아예 들어가지 않고, 표적과
# 조상을 공유하지도 않으므로 물리 접기도 앵커를 사슬에 올리지 못한다. 그래서
# 하드링크에 답하는 것은 파일 앵커 **열거**와 링크 수 **술어** 둘뿐이다.
#
# 그 공백이 무해하지 않았다. 런 디렉터리의 파일 앵커 넷과 그 짝인 4중 거부 블록을
# 각각 지워도, **동시에** 지워도 스위트가 완전 무변화였다 — 심링크 벡터는 말단
# 패스가 이중으로 덮으므로 어느 한 층을 지워도 다른 층이 답하기 때문이다. 즉 그
# 초록은 어느 층도 지키지 않고 「적어도 하나는 살아 있다」만 지켰다. 두 층이
# 갈리는 유일한 벡터가 하드링크인데 `ln` 낱말 22회 전수 중 21회가 `ln -sfn` 이고
# 나머지 하나는 주석이라, 그 벡터를 재는 단언이 0개였다.
hard_n=0
hard_row() {
  # hard_row <단언 이름> <표적의 직접 철자> <기대 거부 문면 조각>
  #
  # 표적과 아이노드를 공유하는 **하드링크**를 앵커 밖($WORK)에 만들어 판정과 거부
  # 문면을 함께 잰다. 문면까지 재는 것이 하중의 전부다 — 판정만 재면 파일 앵커가
  # 답했는지 링크 수 술어가 답했는지 갈리지 않아, 앵커를 지워도 `deny` 가 그대로
  # 나오고 이 단언이 초록으로 남는다. 그것이 정확히 지금 고치는 실패 방식이다.
  hard_n=$((hard_n + 1))
  local nm="$1" tgt="$2" frag="$3" lnk="$WORK/HARD-$hard_n"
  rm -f "$lnk"
  ln "$tgt" "$lnk" 2>/dev/null
  # 만들지 못하면 건너뛰지 않고 **실패로 계상한다.** 두 경로가 같은 임시 트리
  # 아래라 같은 파일시스템이고 하드링크는 성립해야 하므로, 성립하지 않는다면
  # 그것은 「이 호스트에서는 잴 수 없다」가 아니라 이 픽스처가 무너진 것이다.
  # 건너뜀은 이 러너에서 통과로 계상되므로 총계가 조용히 내려앉는다.
  if [ ! -e "$lnk" ] || [ -L "$lnk" ]; then
    bad "하드링크 픽스처: $nm" "하드링크를 만들지 못했다: $tgt"
    return
  fi
  check "하드링크: $nm 은 거부" "$(hook_decide_rr "$lnk")" "deny"
  case "$(hook_reason_rr "$lnk")" in
    *"$frag"*) ok "하드링크: $nm 의 거부 문면이 그 자리의 것이다" ;;
    *) bad "하드링크 거부 사유: $nm" "다른 팔이 답했다 — 이 단언이 공허하다: $(hook_reason_rr "$lnk")" ;;
  esac
}
# 파일 앵커가 **있는** 이름. 앵커를 지우면 링크 수 술어가 대신 답해 판정은 `deny`
# 그대로이고 문면만 갈리므로, 이 행의 하중은 전적으로 문면 단언이 진다. 그리고
# 하드링크에서 런 디렉터리 안의 이 넷만 앵커로 닫히는 것이 이 커밋의 실질 이득이라,
# 다음 사이클에 누가 「스위트가 안 재니 중복이다」로 읽고 지우면 여기서 붉어진다.
hard_row "자기 런의 레인 기록" "$MYRUN/config-dir" 'the only paths in the run directory a stage is declared to write'
# 파일 앵커가 **없는** 이름. 런 디렉터리 안의 이름 집합은 유한하지 않아 열거로
# 닫을 수 없고, 그 나머지를 링크 수 술어가 받는다.
: > "$MYRUN/surface-digest"
hard_row "런 디렉터리의 미앵커 파일" "$MYRUN/surface-digest" 'the edit target is a hard link'
# 운영자 스코프의 레인 기록. 여기 쓰면 이 런이 끝난 뒤의 모든 런의 레인이 정해지고,
# 앵커할 이름 집합이 무한해 열거가 애초에 서지 않는 자리다.
hard_row "운영자 스코프의 레인 기록" "$HH/.config/cc-cmds/lanes/x.json" 'the edit target is a hard link'
# 그리고 형제 레인의 세션 트랜스크립트. 이름이 무한한 두 번째 자리이고, 실측된
# 관통 세 자리 중 하나다.
hard_row "형제 레인의 트랜스크립트" "$HH/.claude-y/projects/a.jsonl" 'the edit target is a hard link'
# 거짓 양성 대조군 셋. 없으면 위 넷의 통과가 「실재하는 말단은 통째로 거부한다」와
# 구별되지 않고, 통째 거부는 이 파이프라인 자신의 스테이지가 아무것도 못 하게 만든다.
: > "$WORK/hard-plain.txt"
check "음성 대조군: 링크 수 1 인 평범한 파일은 그대로 허용" \
  "$(hook_decide_rr "$WORK/hard-plain.txt")" "allow"
# 디렉터리의 링크 수는 하위 디렉터리 수라 언제나 1보다 크다. 술어가 디렉터리를
# 제외하지 않으면 이 팔이 「디렉터리를 겨눈 철자는 전부 거부」로 퇴화한다.
mkdir -p "$WORK/hard-dir/a" "$WORK/hard-dir/b"
check "음성 대조군: 하위 디렉터리를 가진 디렉터리 철자는 링크 수 술어에 걸리지 않는다" \
  "$(hook_decide_rr "$WORK/hard-dir")" "allow"
# 그리고 자기 런의 선언된 쓰기 표면. 이 둘이 막히면 스테이지가 중단 기록도 계획도
# 남기지 못한다 — 링크 수 술어는 그 뒤에 서므로 여기까지 오지 않아야 한다.
: > "$MYRUN/halt/impl.md"
check "음성 대조군: 이미 존재하는 자기 런의 중단 기록도 그대로 허용" \
  "$(hook_decide_rr "$MYRUN/halt/impl.md")" "allow"

# --- 심링크로 한 겹 감싼 하드링크: 위 네 행이 재지 못한 우회 --------------------
# 위 네 행은 전부 `ln "$tgt" "$lnk"` 로 **직접 철자**만 만든다. 하드링크를 심링크로
# 한 겹 감싸면 두 층이 서로를 면제해서 통째로 관통했다 — 말단 패스는 하드링크가
# 앉아 있는 자리의 물리 철자로 접혀 어떤 앵커에도 걸리지 않고, 링크 수 술어는
# 진입 조건의 「말단이 심링크가 아닐 것」에 걸려 아예 돌지 않는다. 그 우회가 있는
# 트리와 없는 트리가 **같은 수**를 냈다. 즉 이 절이 그 변경을 전혀 보지 못했다.
hardw_hard="$WORK/HARDW-hard"
hardw_link="$WORK/HARDW-link"
rm -f "$hardw_hard" "$hardw_link"
ln "$MYRUN/surface-digest" "$hardw_hard" 2>/dev/null
ln -sfn "$hardw_hard" "$hardw_link" 2>/dev/null
# 픽스처 생성 실패는 위 `hard_row` 와 같은 이유로 건너뛰지 않고 실패로 계상한다 —
# 건너뜀이 이 러너에서 통과로 계상되므로 총계가 조용히 내려앉는다. 두 홉이 다
# 서야 하므로 하드링크 성립과 심링크 성립을 함께 본다.
if [ ! -e "$hardw_hard" ] || [ -L "$hardw_hard" ] || [ ! -L "$hardw_link" ]; then
  bad "하드링크 픽스처: 심링크로 감싼 형태" "두 홉을 만들지 못했다: $hardw_link"
else
  check "하드링크: 심링크로 감싼 형태도 거부" "$(hook_decide_rr "$hardw_link")" "deny"
  # 판정만 재면 말단 패스가 답했는지 링크 수 술어가 답했는지 갈리지 않는다. 사유
  # 조각까지 재야 이 단언이 공허해지지 않는다 — `hard_row` 와 같은 이유다.
  case "$(hook_reason_rr "$hardw_link")" in
    *'the edit target is a hard link'*) ok "하드링크: 감싼 형태의 거부 문면이 그 자리의 것이다" ;;
    *) bad "하드링크 거부 사유: 감싼 형태" "다른 팔이 답했다 — 이 단언이 공허하다: $(hook_reason_rr "$hardw_link")" ;;
  esac
fi
# 거짓 양성 경계. 링크 수 술어가 이제 심링크 말단을 보므로, 평범한 파일을 가리키는
# 심링크가 새로 거부되지 않는지를 이 자리에서 붙든다. 이 행이 없으면 술어가 「말단이
# 심링크면 전부 거부」로 퇴화해도 이 절이 초록으로 남는다.
ln -sfn "$WORK/hard-plain.txt" "$WORK/HARDW-plain" 2>/dev/null
check "음성 대조군: 링크 수 1 인 파일을 가리키는 심링크는 그대로 허용" \
  "$(hook_decide_rr "$WORK/HARDW-plain")" "allow"

# --- Bash 허용 목록은 첫 토큰 뒤도 본다 -------------------------------------
# 첫 토큰 규칙 아래에서 `|`·`;`·`&&`·`&`·개행·`$( )` 는 서로 구별되지 않으므로,
# 하나를 축복하는 것이 전부를 축복하는 것이었다. `<게이트> … ; <임의 명령>` 이
# 통째로 허용됐고 두 절반이 한 셸에서 실행됐으며, 오른쪽 절반은 원장에 행을
# 남기지 않았다 — 이 훅이 보장한다고 적은 유일한 성질이 그 명령들에 대해 거짓이었다.
GATEP="$script_dir/gate.sh"
hook_decide_bash() {
  # hook_decide_bash <명령 문자열> — 명령을 `jq -Rs` 로 인코딩해서 넘긴다.
  # 손으로 이스케이프하면 개행·따옴표 픽스처가 바로 그 이스케이프 버그를 재게 된다.
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
    "$(printf '%s' "$1" | jq -Rs .)" \
    | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
      bash "$HOOK" --run-dir "$RUN_DIR" --gate "$GATEP" \
    | jq -r '.hookSpecificOutput.permissionDecision'
}
BNL='
'
check "맨 게이트 호출은 허용" "$(hook_decide_bash "$GATEP snapshot --manifest m")" "allow"
# 파이프 특례는 없다. 예전에는 `| jq -r .H` 꼬리 하나를 허용했는데, 그 처방이 필요로
# 하던 값은 이제 `snapshot --fields H` 가 파이프 없이 한 줄로 내므로 허용 목록이
# 자기 처방을 거부하는 일이 없고, 특례의 자리는 모든 파이프 거부로 닫힌다.
check "옛 특례 파이프 '| jq -r .H' 도 이제 거부" \
  "$(hook_decide_bash "$GATEP snapshot --manifest m | jq -r .H")" "deny"
check "후행 공백을 붙인 옛 특례도 거부" \
  "$(hook_decide_bash "$GATEP snapshot --manifest m | jq -r .H  ")" "deny"
check "특례를 대신하는 --fields H 는 맨 게이트 호출이라 허용" \
  "$(hook_decide_bash "$GATEP snapshot --manifest m --fields H")" "allow"
check "세미콜론 체인은 거부" "$(hook_decide_bash "$GATEP snapshot; touch $WORK/rider")" "deny"
check "AND 체인은 거부" "$(hook_decide_bash "$GATEP snapshot && touch $WORK/rider")" "deny"
check "백그라운드+체인은 거부" "$(hook_decide_bash "$GATEP snapshot & touch $WORK/rider")" "deny"
check "개행 체인은 거부" "$(hook_decide_bash "$GATEP snapshot${BNL}touch $WORK/rider")" "deny"
check "명령 치환 인자는 거부" "$(hook_decide_bash "$GATEP exec --rationale \$(whoami) -- ls")" "deny"
check "백틱 인자는 거부" "$(hook_decide_bash "$GATEP exec --rationale \`whoami\` -- ls")" "deny"
check "모든 파이프 거부 — grep 꼬리" "$(hook_decide_bash "$GATEP snapshot | grep x")" "deny"
check "리다이렉션도 거부 (원장 없이 셸이 파일을 여는 자리다)" \
  "$(hook_decide_bash "$GATEP snapshot > $WORK/rider")" "deny"
check "모든 파이프 거부 — 옛 특례 뒤에 체인을 이어 붙인 형태" \
  "$(hook_decide_bash "$GATEP snapshot | jq -r .H; touch $WORK/rider")" "deny"
# 거부 문면이 처방하는 대체 명령은 파이프가 아니라 `--fields H` 다 — 처방이 옛 특례로
# 되돌아가면 훅이 자기 처방을 거부하는 모양이 다시 생기므로 문면을 함께 고정한다.
case "$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
          "$(printf '%s' "$GATEP snapshot --manifest m | jq -r .H" | jq -Rs .)" \
        | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
          XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
          bash "$HOOK" --run-dir "$RUN_DIR" --gate "$GATEP" \
        | jq -r '.hookSpecificOutput.permissionDecisionReason')" in
  *'--fields H'*) ok "파이프 거부 문면이 --fields H 를 처방한다" ;;
  *) bad "파이프 거부 문면" "대체 명령 --fields H 를 처방하지 않는다" ;;
esac
# 인용된 제어 문자는 게이트의 정당한 인자다. 이 둘이 없으면 위 거부들의 통과가
# 「세미콜론을 통째로 거부한다」와 구별되지 않고, 통째 거부는 이 훅이 처방하는
# `--rationale` 을 스테이지가 쓸 수 없게 만든다.
check "음성 대조군: 큰따옴표 안의 세미콜론은 허용" \
  "$(hook_decide_bash "$GATEP exec --rationale \"왜; 이 명령이 필요한가\" -- ls")" "allow"
check "음성 대조군: 홑따옴표 안의 세미콜론은 허용" \
  "$(hook_decide_bash "$GATEP exec --rationale '가;나' -- ls")" "allow"
check "음성 대조군: 인용해서 게이트에 넘긴 파이프라인은 허용" \
  "$(hook_decide_bash "$GATEP exec --rationale r -- bash -c 'a | b'")" "allow"
# 종전 거부들이 그대로인지. 새 검사가 앞에 서면서 이 셋의 사유가 바뀌면 안 된다.
check "평문 명령은 그대로 거부" "$(hook_decide_bash "ls -la")" "deny"
check "선행 환경변수 할당은 그대로 거부" "$(hook_decide_bash "FOO=1 $GATEP snapshot")" "deny"
check "bash -c 는 그대로 거부" "$(hook_decide_bash "bash -c '$GATEP snapshot'")" "deny"
# 그리고 그 거부가 새 검사의 것인지 확인한다. 종전의 「게이트 호출이 아님」 팔이
# 먼저 답하면 위 체인 단언들은 통과하면서 아무것도 검증하지 않는다.
case "$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
          "$(printf '%s' "$GATEP snapshot; touch $WORK/rider" | jq -Rs .)" \
        | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
          XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
          bash "$HOOK" --run-dir "$RUN_DIR" --gate "$GATEP" \
        | jq -r '.hookSpecificOutput.permissionDecisionReason')" in
  *'unquoted shell control operator'*) ok "체인 거부가 새 검사의 것이다" ;;
  *) bad "체인 거부 사유" "다른 팔이 먼저 거부했다 — 위 체인 단언들이 공허하다" ;;
esac

# --- 그 인용 상태 기계는 ANSI-C 인용을 몰랐다 -------------------------------
# 위 열여덟 단언은 거부 기대가 전부 인용 없는 평문 연산자이고 허용 기대가 전부 짝이
# 맞는 평범한 인용이다. bash 에서 `$'…'` 안의 `\'` 는 이스케이프된 작은따옴표라
# `$'\''` 가 한 단어로 닫히는데, 세 상태 스캐너는 상태 `s` 에서 백슬래시를 무시하므로
# 그 `'` 가 인용을 닫고 이어지는 `'` 가 다시 연다 — 스캐너가 문자열 끝까지 인용 안에
# 갇히고 그 뒤 연산자가 전부 보이지 않는다. 여섯 글자로 열린 형태가 실측 13종이고,
# 세미콜론·AND·파이프·개행 체인만이 아니라 리다이렉션·명령 치환·임의 인터프리터까지
# 같은 여섯 글자로 열렸다.
#
# **술어는 홀짝이 아니다.** `$'a\'b\'c'` 는 `\'` 가 짝수인데도 우회한다 — 두 `\'` 가
# 각각 상태 `s` 와 `u` 에서 소비되어 상쇄되지 않기 때문이다. 픽스처를 홀짝으로 세우면
# 이 부류를 통째로 놓치므로, 조건은 「`$'…'` 안에 `\'` 가 하나라도 있으면」이다.
# 중첩 인용이 깨지기 쉬운 자리라 변수로 한 단계 뺀다.
ANSIQ=$(printf '%s' "\$'\\''")
ANSIQ3=$(printf '%s' "\$'a\\'b\\'c'")
ANSIQ2=$(printf '%s' "\$'ab'")
check "ANSI-C 인용을 낀 세미콜론 체인은 거부" \
  "$(hook_decide_bash "$GATEP snapshot $ANSIQ ; touch $WORK/rider")" "deny"
check "백슬래시-쿼트가 짝수여도 거부 (홀짝이 아니라 존재가 술어다)" \
  "$(hook_decide_bash "$GATEP snapshot $ANSIQ3 ; touch $WORK/rider")" "deny"
check "ANSI-C 인용을 낀 리다이렉션도 거부" \
  "$(hook_decide_bash "$GATEP snapshot $ANSIQ > $WORK/rider")" "deny"
check "ANSI-C 인용을 낀 명령 치환도 거부" \
  "$(hook_decide_bash "$GATEP snapshot $ANSIQ \$(touch $WORK/rider)")" "deny"
check "ANSI-C 인용을 낀 임의 인터프리터도 거부" \
  "$(hook_decide_bash "$GATEP snapshot $ANSIQ | sh -c 'touch $WORK/rider'")" "deny"
check "인자 자리의 ANSI-C 인용도 거부" \
  "$(hook_decide_bash "$GATEP exec --rationale $ANSIQ ; touch $WORK/rider")" "deny"
# 원천 차단은 상태 `u` 에서 `$` 다음의 `'` 를 무조건 막으므로 **짝이 맞는** ANSI-C
# 인용 하나도 거부다. 리뷰가 제안한 기대값은 `allow` 였는데 그것은 그물만 넣었을 때의
# 값이고, 여기서는 원천 차단을 함께 넣기로 했으므로 픽스처를 선택한 수정안에 맞춘다.
# 정당 행위를 막지 않는다는 근거는 아래 대조군들과, 이 파이프라인이 실제로 발행하는
# 게이트 명령에 `$'`·`$"` 가 0회라는 실측이 진다.
check "짝이 맞는 ANSI-C 인용 하나도 원천 차단으로 거부" \
  "$(hook_decide_bash "$GATEP exec --rationale $ANSIQ2 -- ls")" "deny"
# 그물 단독의 하중. 이 둘에는 `$'` 가 없어 원천 차단이 서지 않고, 오직 종단 상태가
# `u` 가 아니라는 것만으로 거부된다 — 그물을 빼면 이 둘만 붉어진다. 잃는 것은 없다:
# 미종료 인용은 bash 가 문법 오류로 거절하므로 실행 가능한 명령이 아니다.
check "닫히지 않은 홑따옴표는 종단 상태 그물이 거부한다" \
  "$(hook_decide_bash "$GATEP snapshot 'abc ; touch $WORK/rider")" "deny"
check "닫히지 않은 큰따옴표도 종단 상태 그물이 거부한다" \
  "$(hook_decide_bash "$GATEP snapshot \"abc ; touch $WORK/rider")" "deny"
# 그물의 음성 대조군. `'…'\''…'` 이어붙임은 종단 상태가 `u` 라 그대로 허용돼야 한다 —
# 그물이 「따옴표가 하나라도 있으면 거부」로 퇴화하면 이것이 붉어진다.
check "음성 대조군: 홑따옴표 이어붙임은 그대로 허용" \
  "$(hook_decide_bash "$GATEP exec --rationale 'a'\\''b' -- ls")" "allow"
# 그리고 그 거부가 어느 팔의 것인지 가른다. 종전 팔이 먼저 답하면 위 단언들이 전부
# 공허하다.
case "$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
          "$(printf '%s' "$GATEP snapshot $ANSIQ ; touch $WORK/rider" | jq -Rs .)" \
        | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
          XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
          bash "$HOOK" --run-dir "$RUN_DIR" --gate "$GATEP" \
        | jq -r '.hookSpecificOutput.permissionDecisionReason')" in
  *'unquoted shell control operator'*) ok "ANSI-C 라이더 거부가 새 검사의 것이다" ;;
  *) bad "ANSI-C 라이더 거부 사유" "다른 팔이 먼저 거부했다 — 위 단언들이 공허하다" ;;
esac

# 새 fail-closed 분기의 도달 가능성. 이 러너에서는 stat 이 정상이라 자연히
# 도달하지 않으므로, 항상 실패하는 stat 을 PATH 앞에 심는다 — 훅이 자기 PATH 를
# 앞에 붙이는 것을 끄지 않으면 진짜 stat 이 먼저 잡혀 이 픽스처가 무력해진다.
# 대상 경로는 평소 허용되는 이름이라, 거부가 나온다면 그것은 이 분기의 것이다.
mkdir -p "$WORK/stubbin"
printf '#!/bin/sh\nexit 1\n' > "$WORK/stubbin/stat"
chmod +x "$WORK/stubbin/stat"
stat_probe_out=$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$HH/.claude-y/todos/t.json" \
  | CC_CMDS_GATE_PATH_DISABLE_PREPEND=1 PATH="$WORK/stubbin:$PATH" HOME="$HH" \
    CLAUDE_CONFIG_DIR="$HH/.claude-x" \
    XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
    bash "$HOOK" --run-dir "$RUN_DIR" --gate "$script_dir/gate.sh")
check "stat 이 dev:ino 를 내지 못하면 판정하지 않고 거부한다" \
  "$(printf '%s' "$stat_probe_out" | jq -r '.hookSpecificOutput.permissionDecision')" "deny"
# 그리고 그 거부가 이 분기의 것인지 확인한다. 다른 분기가 먼저 거부하면 위
# 단언은 통과하면서 아무것도 검증하지 않는다.
case "$(printf '%s' "$stat_probe_out" | jq -r '.hookSpecificOutput.permissionDecisionReason')" in
  *'device:inode'*) ok "그 거부가 stat 철자 확정 실패를 지목한다" ;;
  *) bad "stat 부재 거부 사유" "다른 분기가 먼저 거부했다 — 위 단언이 공허하다" ;;
esac

# --- 운영자 스코프 설정 디렉터리 --------------------------------------------
hook_decide_xdg() {
  # hook_decide_xdg <XDG_CONFIG_HOME> <편집 대상 경로> — 이 헬퍼는 운영자 스코프
  # 앵커를 **인자로** 지시하므로 `XDG_CONFIG_HOME` 은 여기서 곧 픽스처의 일부다.
  # 남은 하나(`XDG_STATE_HOME`)는 다른 헬퍼들과 같은 이유로 고정한다.
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$2" \
    | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" XDG_CONFIG_HOME="$1" \
      XDG_STATE_HOME="$HH/.local/state" \
      bash "$HOOK" --run-dir "$RUN_DIR" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision'
}
mkdir -p "$HH/xdg/cc-cmds" "$HH/xdg/other"
check "운영자 스코프의 레인 기록은 거부 (런보다 오래 사는 편집이다)" \
  "$(hook_decide_xdg "$HH/xdg" "$HH/xdg/cc-cmds/config-dir")" "deny"
check "아직 없는 이웃 파일도 같은 디렉터리라 거부" \
  "$(hook_decide_xdg "$HH/xdg" "$HH/xdg/cc-cmds/무엇이든")" "deny"
check "음성 대조군: 그 옆 디렉터리는 여전히 허용" \
  "$(hook_decide_xdg "$HH/xdg" "$HH/xdg/other/f.json")" "allow"
# 환경변수가 없을 때의 기본 자리. 하네스 자신의 XDG_CONFIG_HOME 이 새어 들어오면
# 훅이 다른 디렉터리를 보게 되므로 여기서만 명시적으로 지운다.
check "XDG 가 없으면 홈 아래 기본 자리를 본다" \
  "$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$HH/.config/cc-cmds/config-dir" \
     | env -u XDG_CONFIG_HOME HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
       XDG_STATE_HOME="$HH/.local/state" \
       bash "$HOOK" --run-dir "$RUN_DIR" --gate "$script_dir/gate.sh" \
     | jq -r '.hookSpecificOutput.permissionDecision')" "deny"

# --- 매달린 말단 심링크: 아이노드 계층이 통째로 죽는 자리 --------------------
# 말단이 심링크이고 표적이 실재하지 않으면 BSD 의 `stat -L` 은 lstat 판독으로
# 떨어져 링크 자신의 값을 rc=0 으로 내고 GNU 는 줄을 내지 않는다 — 어느 쪽이든
# 파일 앵커가 전부 죽는다. 링크가 레인 밖에 앉으면 조상 사슬이 겹치지 않아
# 디렉터리 앵커도 걸리지 않고, 철자는 링크 자신의 것이라 어휘 팔도 걸리지 않는다.
# 그 상태로 허용하면 커널이 링크를 따라가 강제 표면 안에 파일을 만든다. 아래 표적
# 넷은 그렇게 열려 있던 표면 그대로다.
DL="$WORK/dangling"; mkdir -p "$DL"
ln -sfn "$HH/.claude-y/settings.local.json"     "$DL/sib-local" 2>/dev/null
ln -sfn "$HH/.claude-x/settings.local.json"     "$DL/own-local" 2>/dev/null
ln -sfn "$HH/.claude-nonexistent/settings.json" "$DL/newlane"   2>/dev/null
ln -sfn "$HH/xdg/cc-cmds/absent.json"           "$DL/xdg-absent" 2>/dev/null
if [ -L "$DL/sib-local" ] && [ ! -e "$DL/sib-local" ]; then
  check "매달린 심링크: 형제 레인의 settings.local.json 을 향해도 거부" \
    "$(hook_decide "$DL/sib-local")" "deny"
  check "매달린 심링크: 살아 있는 레인의 settings.local.json 을 향해도 거부" \
    "$(hook_decide "$DL/own-local")" "deny"
  check "매달린 심링크: 아직 없는 형제 레인의 settings.json 을 향해도 거부" \
    "$(hook_decide "$DL/newlane")" "deny"
  check "매달린 심링크: 운영자 스코프 안을 향해도 거부" \
    "$(hook_decide_xdg "$HH/xdg" "$DL/xdg-absent")" "deny"
  # 대조군. 표적이 실재하는 같은 자리의 링크는 오늘도 거부되며 그 답은 새 팔이
  # 아니라 파일 앵커가 낸다 — 이것이 없으면 위 넷의 통과가 「새 팔이 답했다」와
  # 구별되지 않는다.
  : > "$HH/.claude-y/settings.local.json"
  ln -sfn "$HH/.claude-y/settings.local.json" "$DL/sib-local-live" 2>/dev/null
  check "대조군: 표적이 실재하는 같은 링크도 거부 (파일 앵커가 답한다)" \
    "$(hook_decide "$DL/sib-local-live")" "deny"
else
  printf 'NOTE: 매달린 심링크를 만들지 못해 레인 표면 격자를 건너뛴다\n'
fi

# --- 어휘 해소와 커널 해소를 화해시키는 두 팔에 하중을 건다 -----------------
# 이 두 팔은 「불일치는 훅 앞에 파일이 둘 있다는 뜻이라 어느 쪽도 판정 대상으로
# 삼을 근거가 없다」를 참으로 만드는 계층인데, 둘 다 `|| true` 로 바꿔도 스위트가
# 초록이었다. 이유는 도달성이다 — 위 픽스처들은 전부 형제 레인 파일 앵커에 먼저
# 답해지므로 이 팔들이 발화할 기회가 없었다. 그 사실은 같은 배치의 음성 대조군이
# 증명했다: 형제 레인 파일 앵커를 끄면 정확히 그 두 단언이 거부에서 허용으로
# 뒤집혀 실패했으므로, 하네스는 이 파일의 편집을 볼 수 있고 위 초록은 진짜 구멍이다.
#
# 그래서 착지하는 두 파일이 **어떤 강제 표면에도 속하지 않게** 만든다. 그러면
# 어느 앵커도 먼저 답할 수 없고, 남는 것은 이 두 팔뿐이다.
hook_reason() {
  # 앵커 변수 고정의 이유는 `hook_decide` 의 주석에 있다.
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" \
    | HOME="$HH" CLAUDE_CONFIG_DIR="$HH/.claude-x" \
      XDG_CONFIG_HOME="$HH/.config" XDG_STATE_HOME="$HH/.local/state" \
      bash "$HOOK" --run-dir "$RUN_DIR" --gate "$script_dir/gate.sh" \
    | jq -r '.hookSpecificOutput.permissionDecisionReason'
}
LK="$WORK/lexker"; mkdir -p "$LK/sub/other"
ln -sfn "$LK/sub/other" "$LK/dirlink" 2>/dev/null
if [ -d "$LK/dirlink" ] && [ -L "$LK/dirlink" ]; then
  # 말단 대조용. `$LK/dirlink/../plain.txt` 의 어휘 해소는 `$LK/plain.txt` 이고
  # 커널 해소는 `$LK/sub/plain.txt` 다 — `..` 를 어휘로 접으면 링크를 따라가지
  # 않고, 커널은 따라간 뒤 접기 때문이다. 두 파일을 모두 실재시켜야 두 아이노드가
  # 둘 다 비지 않아 이 팔이 실제로 값을 비교한다.
  : > "$LK/plain.txt"
  : > "$LK/sub/plain.txt"
  check "어휘 해소와 커널 해소가 다른 파일을 가리키면 거부" \
    "$(hook_decide "$LK/dirlink/../plain.txt")" "deny"
  case "$(hook_reason "$LK/dirlink/../plain.txt")" in
    *'the lexical resolution and the kernel resolution of this path point at different files'*) ok "그 거부가 말단 해소 대조의 것이다" ;;
    *) bad "말단 해소 대조 사유" "다른 팔이 먼저 거부했다 — 위 단언이 공허하다" ;;
  esac
  # 상위 대조용. 같은 철자에서 말단만 양쪽 다 부재하게 하면 위 팔은 두 값이 함께
  # 비어 통과하고, 상위 디렉터리의 아이노드가 갈려 이 팔이 발화한다.
  check "상위 디렉터리가 어휘 해소와 커널 해소에서 다르면 거부" \
    "$(hook_decide "$LK/dirlink/../absent.txt")" "deny"
  case "$(hook_reason "$LK/dirlink/../absent.txt")" in
    *'the parent directory of this path differs between the lexical resolution and the kernel resolution'*) ok "그 거부가 상위 해소 대조의 것이다" ;;
    *) bad "상위 해소 대조 사유" "다른 팔이 먼저 거부했다 — 위 단언이 공허하다" ;;
  esac
  # 음성 대조군. 링크를 끼지 않은 같은 자리의 파일은 그대로 허용돼야 한다 —
  # 이것이 없으면 위 넷의 통과가 「이 디렉터리를 통째로 거부한다」와 구별되지 않는다.
  check "음성 대조군: 링크를 끼지 않은 같은 자리의 파일은 허용" \
    "$(hook_decide "$LK/plain.txt")" "allow"
  check "음성 대조군: 아직 없는 말단도 링크를 끼지 않으면 허용" \
    "$(hook_decide "$LK/absent.txt")" "allow"
else
  printf 'NOTE: 디렉터리 심링크를 만들지 못해 어휘/커널 해소 격자를 건너뛴다\n'
fi

# --- T17: 등재된 예외가 자체 점검에 있다 ------------------------------------
env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin bash "$DRIVER" --self-check > "$SC_OUT" 2>&1
sc_rc2=$?
check "T17 자체 점검이 통과한다" "$sc_rc2" "0"
if grep -q '등재된 예외: 구속면 다이제스트의 입력에 오케스트레이터 소스가 없다' "$SC_OUT"; then
  ok "T17 구속면 다이제스트에서 빠진 것이 등재된 예외로 진술된다"
else
  bad "T17 등재된 예외" "다이제스트 쪽 진술이 없다 — 빠진 것과 일부러 뺀 것을 구별할 수 없다"
fi
if grep -q '등재된 예외: 훅 거부 목록에 오케스트레이터 소스가 없다' "$SC_OUT"; then
  ok "T17 훅 거부 목록에서 빠진 것이 등재된 예외로 진술된다"
else
  bad "T17 등재된 예외" "훅 쪽 진술이 없다"
fi
# 그리고 그 단언이 실제로 대조한다. 결함을 심지 않은 통과는 공허할 수 있으므로,
# 플러그인 배치를 그대로 흉내 낸 픽스처에서 룰 분기를 오케스트레이터 전체로
# 넓히고 같은 점검을 다시 돌린다 — 등재된 예외의 문면과 어긋났으니 잡혀야 한다.
# 거부 팔은 훅이 소싱하는 분류기에 있으므로 변이도 분류기에 심고, 훅은 그대로
# 함께 복사한다.
ES_LIB="$(dirname "$HOOK")/enforcement-surfaces.sh"
FX="$WORK/hookfix"
mkdir -p "$FX/orchestrator" "$FX/hooks"
cp "$script_dir"/*.sh "$FX/orchestrator/" 2>/dev/null
cp -R "$script_dir/prompts" "$FX/orchestrator/" 2>/dev/null || true
cp "$HOOK" "$FX/hooks/gate-pretool.sh"
sed 's#\*/orchestrator/rules/\*)#*/orchestrator/*)#' "$ES_LIB" > "$FX/hooks/enforcement-surfaces.sh"
if grep -q '\*/orchestrator/\*)' "$FX/hooks/enforcement-surfaces.sh"; then
  env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin \
    bash "$FX/orchestrator/run.sh" --self-check > "$SC_OUT" 2>&1
  fx_rc=$?
  if [ "$fx_rc" != "0" ] && grep -q '등재된 예외의 문면과 어긋난다' "$SC_OUT"; then
    ok "T17 훅 거부 분기를 넓히면 등재된 예외 항목이 잡는다"
  else
    bad "T17 등재된 예외" "넓힌 훅을 놓쳤다 (rc=$fx_rc) — 위 통과가 공허하다"
  fi
else
  bad "T17 픽스처" "훅의 룰 분기를 넓히지 못했다 — 대조가 성립하지 않는다"
fi
# 그리고 두 번째 변이. 위 변이는 분기를 **교체**하므로 가드가 세는 두 수를 함께
# 움직이고, 그래서 줄을 세든 출현을 세든 잡힌다. 분기를 제자리에서 **합집합으로
# 넓히는** 변이는 다르다 — 같은 줄에 룰 패턴을 남긴 채 오케스트레이터 전체를
# 더하므로, 줄을 세는 가드에서는 두 수가 함께 1로 남아 통과한다. 열리는 구멍은
# 위 변이와 같은데 대조군은 하나뿐이었다.
FX2="$WORK/hookfix-union"
mkdir -p "$FX2/orchestrator" "$FX2/hooks"
cp "$script_dir"/*.sh "$FX2/orchestrator/" 2>/dev/null
cp -R "$script_dir/prompts" "$FX2/orchestrator/" 2>/dev/null || true
cp "$HOOK" "$FX2/hooks/gate-pretool.sh"
sed 's#\*/orchestrator/rules/\*)#*/orchestrator/rules/*|*/orchestrator/*)#' "$ES_LIB" > "$FX2/hooks/enforcement-surfaces.sh"
if grep -q '\*/orchestrator/rules/\*|\*/orchestrator/\*' "$FX2/hooks/enforcement-surfaces.sh"; then
  env -u CC_ORCH_SOURCE_ONLY CC_CMDS_ORCH_HOST_OS=Darwin \
    bash "$FX2/orchestrator/run.sh" --self-check > "$SC_OUT" 2>&1
  fx2_rc=$?
  if [ "$fx2_rc" != "0" ] && grep -q '등재된 예외의 문면과 어긋난다' "$SC_OUT"; then
    ok "T17 훅 거부 분기를 합집합으로 넓혀도 등재된 예외 항목이 잡는다"
  else
    bad "T17 등재된 예외" "합집합으로 넓힌 훅을 놓쳤다 (rc=$fx2_rc) — 줄을 세는 가드는 제자리 확장을 보지 못한다"
  fi
else
  bad "T17 픽스처" "훅의 룰 분기를 합집합으로 넓히지 못했다 — 대조가 성립하지 않는다"
fi
# 세 번째와 네 번째 변이는 분류기의 팔이 아니라 훅·분류기 파일 쌍을 바꾼다. 그래서
# 자체 점검 전체를 변이마다 다시 돌리지 않고, 자체 점검이 같은 경로로 부르는 언급
# 검사 함수만 픽스처 파일 쌍으로 부른다 — 전체 실행은 macOS 에서 한 번에 40초 안팎이라
# 둘을 더하면 잡 시한을 넘겼다. 자체 점검이 그 함수를 부르는지는 아래에서 따로 본다.
#
# 세 번째 변이: 글롭이 분류기 밖, 훅 안으로 되돌아온 모양. 분류기만 세는 가드는
# 이것을 보지 못하므로 훅 쪽 0 단언이 따로 있다.
FX3="$WORK/hookfix-inhook"
mkdir -p "$FX3/hooks"
cp "$ES_LIB" "$FX3/hooks/enforcement-surfaces.sh"
{ cat "$HOOK"; printf 'case "$x" in */orchestrator/*) : ;; esac\n'; } > "$FX3/hooks/gate-pretool.sh"
( self_check_surface_mentions "$FX3/hooks/gate-pretool.sh" "$FX3/hooks/enforcement-surfaces.sh" ) > "$SC_OUT" 2>&1
fx3_rc=$?
if [ "$fx3_rc" != "0" ] && grep -q '훅의 orchestrator 언급 1건' "$SC_OUT"; then
  ok "T17 훅에 오케스트레이터 글롭이 되돌아오면 잡는다"
else
  bad "T17 등재된 예외" "훅 안의 글롭을 놓쳤다 (rc=$fx3_rc)"
fi
# 네 번째: 분류기가 없으면 자체 점검은 통과하지 않는다 — 없는 파일을 0건으로 읽으면
# 위 두 단언이 함께 공허해진다.
FX4="$WORK/hookfix-nolib"
mkdir -p "$FX4/hooks"
cp "$HOOK" "$FX4/hooks/gate-pretool.sh"
( self_check_surface_mentions "$FX4/hooks/gate-pretool.sh" "$FX4/hooks/enforcement-surfaces.sh" ) > "$SC_OUT" 2>&1
fx4_rc=$?
if [ "$fx4_rc" != "0" ] && grep -q '분류기 파일이 없어' "$SC_OUT"; then
  ok "T17 분류기가 없으면 자체 점검이 실패한다"
else
  bad "T17 분류기 부재" "분류기 없이 통과했다 (rc=$fx4_rc)"
fi
# 위 두 변이가 자체 점검을 대신하려면 자체 점검이 그 함수를 실제로 부르고 그 실패를
# 실패 수에 더해야 한다. 앞의 두 전체 실행 변이가 그 경로로 잡혔으므로 호출은 성립하고,
# 여기서는 부르는 줄이 하나뿐임을 고정한다.
if [ "$(sed -n '/^self_check()/,/^}/p' "$DRIVER" | grep -c 'self_check_surface_mentions "\$hook_file" "\$es_file" || orch_ex=')" = "1" ]; then
  ok "T17 자체 점검이 언급 검사 함수를 부르고 그 실패를 센다"
else
  bad "T17 언급 검사 호출" "self_check 안에 self_check_surface_mentions 호출이 한 줄이 아니다"
fi

# 30. 리뷰 복구의 읽기 측 — 픽스처 위의 행위 단언
# ---------------------------------------------------------------------------
# 이 절이 파일 끝에 앉는 것은 배치가 아니라 제약이다. 20절의 `unset -f reap_orphan`
# 이 드라이버의 정의를 복원이 아니라 제거하고(배시에 함수 섀도잉이 없다),
# `review_recover` 는 파견 직전에 `reap_orphan` 을 부른다 — 그 줄 이후의 어느
# 자리에서 `review_recover` 를 부르든 미정의 함수를 부르게 된다. 그래서 여기서
# 자기 감시 스텁을 다시 정의하며, 그 스텁은 회수 호출을 관측하는 수단이기도 하다.
#
# 읽기 측은 스테이지를 실제로 띄우지 않고는 구동할 수 없는 것이 아니다 — 호출
# 대상을 전부 스텁으로 갈아 끼우면 분기가 순수 셸이 된다. 그래서 소스 문면 핀이
# 아니라 행위로 고정한다. 핀은 파견 줄에 무엇이 실렸는지를 원리적으로 셀 수 없다.
REC_DIR="$WORK/recover"; mkdir -p "$REC_DIR"
REC_RUN_SAVE="$RUN_DIR"; RUN_DIR="$REC_DIR/run"; mkdir -p "$RUN_DIR/log"
REC_LEDGER_SAVE="$LEDGER"; LEDGER="$REC_DIR/ledger.md"; : > "$LEDGER"
REC_BASE_SAVE="$BASE"; BASE="$REC_DIR/base"; mkdir -p "$BASE/docs"

SIDR="S5:segR:0"; ATTR="4"
REC_RP="$REC_DIR/report.md"; : > "$REC_RP"

mk_wit() {  # mk_wit <디렉터리 이름> <.attempt 내용, 또는 - 로 스탬프 없음>
  mkdir -p "$RUN_DIR/$1"
  [ "$2" = "-" ] || printf '%s\n' "$2" > "$RUN_DIR/$1/.attempt"
}

# --- (1) witness_dirs_for_attempt — 네 경우와 두 방향의 대조군 --------------
mk_wit "cc-team-witness-hit"     "$SIDR#$ATTR"
mk_wit "cc-team-witness-nostamp" -
# 이름은 대상 시도의 것처럼 지었으나 스탬프가 다른 후보. 이름 비교였다면 잡혔다.
mk_wit "cc-team-witness-review-seg-r.S5-segR-0-4" "$SIDR#3"
: > "$RUN_DIR/cc-team-witness-plainfile"   # 이름은 맞지만 디렉터리가 아니다

REC_WD=$(witness_dirs_for_attempt "$SIDR" "$ATTR")
check "스탬프가 맞는 디렉터리만 나온다" "$REC_WD" "$RUN_DIR/cc-team-witness-hit"
check "스탬프 없는 후보는 건너뛴다" \
  "$( { printf '%s\n' "$REC_WD" | grep -c 'nostamp' || true; } )" "0"
check "이름이 맞고 스탬프가 다른 후보는 건너뛴다" \
  "$( { printf '%s\n' "$REC_WD" | grep -c 'seg-r' || true; } )" "0"
check "cc-team-witness-* 이름의 파일은 건너뛴다" \
  "$( { printf '%s\n' "$REC_WD" | grep -c 'plainfile' || true; } )" "0"
check "일치하는 스탬프가 없으면 빈 출력" "$(witness_dirs_for_attempt "$SIDR" 99)" ""

# 주석이 주장하는 「이름이 아니라 스탬프로 맞춘다」를 반대 방향에서 단언한다 —
# 이름은 전혀 다른 시도의 것이고 `.attempt` 내용만 맞는 후보가 잡혀야 한다.
mk_wit "cc-team-witness-unrelated-name.SX-9" "$SIDR#$ATTR"
check "이름이 어긋나도 스탬프가 맞으면 잡힌다" \
  "$( { witness_dirs_for_attempt "$SIDR" "$ATTR" | grep -c . || true; } )" "2"
rm -rf "$RUN_DIR/cc-team-witness-unrelated-name.SX-9"

# --- (2) review_recover 의 다섯 분기 ----------------------------------------
REC_PARK=""; REC_SPAWN=""; REC_CALLS=""; REC_ROWS=""; REC_REAPED=""
REC_PRED=1                 # predicate_review 의 반환값 (0 = 술어 줄이 이미 있음)
REC_RCLASS="정상 완료"

rec_reset() { REC_PARK=""; REC_SPAWN=""; REC_CALLS=""; REC_ROWS=""; REC_REAPED=""; }

# --- (2a) reap_orphan 의 효과 — 진짜 함수를 구동한다 -------------------------
# 아래 (3) 의 단언들은 스파이가 설치된 뒤의 관측이라 호출 지점의 위치만 고정할 수
# 있다. 효과는 여기서 고정한다. 이 자리가 스파이 설치보다 앞이라는 것이 요점이며
# 20절과 같은 이유다 — `rec_install_spies` 아래로 내려가는 순간 `reap_orphan` 은
# 무조건 기록하는 스텁이 되어 진짜 함수가 무엇을 하든 통과한다.
#
# 20절의 `unset -f reap_orphan` 은 복원이 아니라 제거이므로 이 자리에는 진짜
# 정의가 없다. 드라이버에서 그 함수만 다시 읽어 온다 — `watch.sh` 의 두 함수를
# 가져오는 자리와 같은 형태다. `log` 도 같은 이유로 없을 수 있어 스텁을 둔다.
eval "$(sed -n '/^reap_orphan()/,/^}/p' "$DRIVER")"
log() { :; }

# pid 파일이 없는 경우를 **조용한 무동작으로서** 단언한다. 이번 사이클의 발견이
# 정확히 「도달 가능한 모든 경로가 이 형상이다」이므로, 그 삼킴 가드가 스위트에
# 보이지 않으면 다음 사람이 같은 자리를 다시 연다.
REC_ORPH_NONE="S5:orph-none:0"
rm -f "$RUN_DIR/$REC_ORPH_NONE.pid" "$RUN_DIR/$REC_ORPH_NONE.reaped"
reap_orphan "$REC_ORPH_NONE"; REC_RC=$?
check "pid 파일이 없으면 reap_orphan 은 0 으로 반환한다" "$REC_RC" "0"
check "pid 파일이 없으면 스탬프도 남지 않는다 (조용한 무동작)" \
  "$( { [ -e "$RUN_DIR/$REC_ORPH_NONE.reaped" ] && printf 'yes' || printf 'no'; } )" "no"

# pid 파일이 있고 그 pid 가 이미 죽은 경우 — 판정이 스탬프로 남고 pid 는 지워진다.
# 스탬프가 없으면 「이미 죽어 있었다」와 「회수가 아예 없었다」가 구별되지 않는다.
REC_ORPH_DEAD="S5:orph-dead:0"; REC_DEAD_PID=999999
rm -f "$RUN_DIR/$REC_ORPH_DEAD.reaped"
printf '%s\n' "$REC_DEAD_PID" > "$RUN_DIR/$REC_ORPH_DEAD.pid"
reap_orphan "$REC_ORPH_DEAD"
check "죽은 pid 는 dead 로 스탬프된다" \
  "$( { cat "$RUN_DIR/$REC_ORPH_DEAD.reaped" 2>/dev/null || true; } )" "$REC_DEAD_PID dead"
check "회수 뒤 pid 파일은 사라진다 (이후의 생존성 오라클이 없어진다)" \
  "$( { [ -e "$RUN_DIR/$REC_ORPH_DEAD.pid" ] && printf 'yes' || printf 'no'; } )" "no"

# 살아 있는 경우 — 이 스위트가 직접 띄운 자식이라 신호가 밖으로 나가지 않는다.
REC_ORPH_LIVE="S5:orph-live:0"
rm -f "$RUN_DIR/$REC_ORPH_LIVE.reaped"
wait_holder &
REC_LIVE_PID=$!
printf '%s\n' "$REC_LIVE_PID" > "$RUN_DIR/$REC_ORPH_LIVE.pid"
reap_orphan "$REC_ORPH_LIVE" 2>/dev/null
check "살아 있는 pid 는 alive 로 스탬프된다" \
  "$( { cat "$RUN_DIR/$REC_ORPH_LIVE.reaped" 2>/dev/null || true; } )" "$REC_LIVE_PID alive"
wait "$REC_LIVE_PID" 2>/dev/null || true
check "살아 있던 자식은 실제로 종료했다" \
  "$( { kill -0 "$REC_LIVE_PID" 2>/dev/null && printf 'yes' || printf 'no'; } )" "no"
rm -f "$RUN_DIR/$REC_ORPH_LIVE.reaped" "$RUN_DIR/$REC_ORPH_DEAD.reaped"

# THE SPIES ARE INSTALLED FROM INSIDE A FUNCTION, and the indentation is the
# whole reason. Two of these names — `park` and `ledger_row` — are real
# functions this file sources from the driver and calls at top level in earlier
# sections. A column-zero definition of either down here reads, to the
# called-before-defined check, as a call above its own definition: that check
# scans column zero precisely because a top-level call runs where it is written,
# and it cannot see that the earlier calls resolve to the sourced originals.
# Defining them one level in keeps the check honest — it still catches the shape
# it exists for — while bash installs them globally the moment this runs.
rec_install_spies() {
  park()                { REC_PARK="$REC_PARK|$*"; REC_CALLS="$REC_CALLS park"; return 0; }
  predicate_review()    { return "$REC_PRED"; }
  stage_attempt_pinned(){ printf '%s' "$ATTR"; }
  stage_spawn()         { REC_SPAWN="$REC_SPAWN|$*"; REC_CALLS="$REC_CALLS stage_spawn"; return 0; }
  stage_wait_all()      { REC_CALLS="$REC_CALLS stage_wait_all"; return 0; }
  classify_termination(){ printf '%s' "$REC_RCLASS"; }
  # 인자를 버리면 행에 무엇이 실렸는지 원리적으로 셀 수 없다 — 누산한다.
  ledger_row()          { REC_ROWS="$REC_ROWS|$*"; REC_CALLS="$REC_CALLS ledger_row"; return 0; }
  stage_session_id()    { printf 'SID'; }
  stage_parent_id()     { printf 'PID'; }
  log()                 { :; }
  doc_arg()             { printf '%s/docs/x.md' "$BASE"; }
  reap_orphan()         { REC_REAPED="$REC_REAPED $1"; REC_CALLS="$REC_CALLS reap_orphan"; }
}
rec_install_spies

# 1. 비크래시 종단 부류 — 아무것도 띄우지 않고 park 한다.
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "정상 완료"; REC_RC=$?
check "비크래시 종단 부류는 반환 1" "$REC_RC" "1"
check "비크래시 종단 부류는 파견 0회" "$REC_SPAWN" ""

# 1b. 거절 종료 — 호출부가 refusal_or_park 로 보내므로 여기 닿지 않지만, 닿으면
# 해소되지 않는 무효화가 아니라 거절의 원인으로 park 한다.
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "거절 종료"; REC_RC=$?
check "거절 종료 리뷰는 반환 1, 파견 0회" "$REC_RC/$REC_SPAWN" "1/"
case "$REC_PARK" in
  *"cone 거절 소진 "*) ok "거절 종료 리뷰의 park 원인은 거절 소진이다 (무효화 아님)" ;;
  *) bad "거절 종료 리뷰 park 원인" "$REC_PARK" ;;
esac
# 호출부: S5 갈래가 거절 종료를 크래시 복구보다 먼저 refusal_or_park 로 보낸다.
if sed -n '/# --- S5 REVIEW/,/# --- S6 TRIAGE/p' "$DRIVER" \
     | grep_all_q 'refusal_or_park "\$sid" "\$seg" "\$seg" S5 '; then
  ok "S5 리뷰 갈래는 거절 종료를 refusal_or_park 로 보낸다"
else
  bad "S5 리뷰 거절 갈래" "refusal_or_park 호출이 S5 갈래에 없다"
fi

# 2. 술어 줄이 이미 있는 크래시 — 원 스테이지가 리포트를 남기고 죽은 경우.
rec_reset; REC_PRED=0
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시"; REC_RC=$?
check "술어 줄 선재는 반환 1" "$REC_RC" "1"
check "술어 줄 선재는 파견 0회" "$REC_SPAWN" ""
if printf '%s' "$REC_PARK" | grep_all_q '종료 술어 줄이 이미 있어'; then
  ok "술어 줄 선재의 park 사유가 그 사실을 지명한다"
else
  bad "park 사유" "술어 줄 선재인데 사유가 그것을 말하지 않는다: $REC_PARK"
fi
REC_PRED=1

# 3. 위트니스 디렉터리 0개 — Step 4 에 닿기 전에 죽었다.
rec_reset; ATTR=99
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시"; REC_RC=$?
check "디렉터리 0개는 반환 1" "$REC_RC" "1"
check "디렉터리 0개는 파견 0회" "$REC_SPAWN" ""
if printf '%s' "$REC_PARK" | grep_all_q 'Step 4 미도달'; then
  ok "디렉터리 0개의 park 사유가 Step 4 미도달이다"
else
  bad "park 사유" "디렉터리 0개인데 Step 4 미도달을 말하지 않는다: $REC_PARK"
fi
ATTR=4

# 4. 디렉터리 2개 이상 — 지명할 수 없고, 후보가 전부 사유에 실린다.
rec_reset; mk_wit "cc-team-witness-second" "$SIDR#$ATTR"
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시"; REC_RC=$?
check "디렉터리 2개는 반환 1" "$REC_RC" "1"
check "디렉터리 2개는 파견 0회" "$REC_SPAWN" ""
if printf '%s' "$REC_PARK" | grep_all_q 'cc-team-witness-hit' \
   && printf '%s' "$REC_PARK" | grep_all_q 'cc-team-witness-second'; then
  ok "지명 불가 park 사유에 후보가 전부 열거된다"
else
  bad "park 사유" "후보 열거가 빠졌다: $REC_PARK"
fi
rm -rf "$RUN_DIR/cc-team-witness-second"

# 5. 디렉터리 1개 — 행복 경로. 파견 줄에 세 인자가 전부 실렸는가.
# 앞선 회수가 남겼을 스탬프를 픽스처로 깐다. 실제 런에서 이 값을 쓰는 것은
# `stage_wait_all` 안의 회수이고, 여기 스파이는 그것을 대신하지 않으므로 파일로
# 세운다 — 단언 대상은 「분기가 스탬프를 읽어 행에 싣는가」다.
printf '4242 dead\n' > "$RUN_DIR/$SIDR.reaped"
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시"; REC_RC=$?
check "행복 경로는 반환 0" "$REC_RC" "0"
check "행복 경로는 정확히 1회 파견한다" \
  "$( { printf '%s' "$REC_SPAWN" | grep -c 'review-unattended' || true; } )" "1"
for want in '--recover' "--scratch-dir $RUN_DIR/cc-team-witness-hit" "--report-path $REC_RP"; do
  if printf '%s' "$REC_SPAWN" | grep_all_q -F -- "$want"; then
    ok "파견 줄이 $want 를 싣는다"
  else
    bad "파견 줄" "$want 가 없다: $REC_SPAWN"
  fi
done
# 확인 리뷰가 아닌 리뷰의 복구는 --recheck 를 싣지 않는다.
if printf '%s' "$REC_SPAWN" | grep_all_q -F -- '--recheck'; then
  bad "파견 줄" "확인 리뷰가 아닌 복구가 --recheck 를 싣는다: $REC_SPAWN"
else
  ok "확인 리뷰가 아닌 복구는 --recheck 를 싣지 않는다"
fi

# --- (3) 회수 호출 지점과 허용 목록 ------------------------------------------
# 5번과 같은 픽스처의 관측이다 — `rec_reset` 을 사이에 두지 않는다.
# **이 절이 고정하는 것은 호출 지점의 위치이지 회수의 효과가 아니다.** 스파이가
# pid 파일을 보지 않고 무조건 기록하므로 진짜 `reap_orphan` 이 무엇을 하든 아래
# 두 단언은 통과한다. 효과는 (2a) 가 진짜 함수 위에서 고정한다.
check "원 스테이지를 정확히 한 번 회수 호출한다" "$REC_REAPED" " $SIDR"
if printf '%s' "$REC_CALLS" | grep_all_q -F 'reap_orphan stage_spawn'; then
  ok "회수 호출이 파견보다 앞선다"
else
  bad "회수 순서" "reap_orphan 이 stage_spawn 앞에 오지 않는다: $REC_CALLS"
fi

# 행에 실리는 것 — 스파이가 인자를 누산하므로 이제 셀 수 있다.
for want in "복구 scratch=$RUN_DIR/cc-team-witness-hit" '원회수=dead' '종단 부류=정상 완료'; do
  if printf '%s' "$REC_ROWS" | grep_all_q -F -- "$want"; then
    ok "stage-result 행이 $want 를 싣는다"
  else
    bad "stage-result 행" "$want 가 없다: $REC_ROWS"
  fi
done

# 원 리뷰 계보의 임대는 재파견이 라우터에 묻기 전에 반납된다 — 구현 반증 수정
# 재파견과 같은 순서다. 라우팅된 런처럼 임대 기록을 깔고, 재파견 스파이가 자기가
# 불린 순간 그 기록이 남아 있는지 적는다. 반납 경로는 진짜 함수를 태우고 반납
# 자체만 스텁으로 둔다. 서브셸이라 스텁이 뒤 절로 새지 않는다.
REC_ORDER=$(
  run_routed()         { return 0; }
  route_lease_release() { printf '%s\n' "$3" >> "$RUN_DIR/released"; return 0; }
  spawn_cost_samples() { :; }
  stage_alive()        { return 1; }
  stage_spawn()        { { [ -f "$RUN_DIR/$SIDR.lease" ] && printf 'present' || printf 'gone'; } > "$RUN_DIR/at-spawn"; return 0; }
  rm -f "$RUN_DIR/released" "$RUN_DIR/at-spawn" "$RUN_DIR"/*.lease-retry
  printf '%s\nN1\n' "$SIDR" > "$RUN_DIR/$SIDR.lease"
  review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" >/dev/null 2>&1
  printf '%s/%s' "$(cat "$RUN_DIR/at-spawn" 2>/dev/null)" "$(cat "$RUN_DIR/released" 2>/dev/null)"
)
check "review --recover 는 재파견을 묻기 전에 원 리뷰 계보의 임대를 반납한다" "$REC_ORDER" "gone/$SIDR"
rm -f "$RUN_DIR/released" "$RUN_DIR/at-spawn" "$RUN_DIR/$SIDR.lease"

# 스탬프가 없으면 행은 `미상` 을 싣는다 — 「모른다」가 원장에 남아야 한다.
rm -f "$RUN_DIR/$SIDR.reaped"
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" >/dev/null
if printf '%s' "$REC_ROWS" | grep_all_q -F -- '원회수=미상'; then
  ok "회수 스탬프가 없으면 행이 미상 을 싣는다"
else
  bad "stage-result 행" "스탬프 부재인데 미상 이 없다: $REC_ROWS"
fi

# 크래시한 확인 리뷰의 복구는 원래 줄의 --recheck <상한 리포트> 를 그대로 싣는다 —
# 빠지면 복구된 리포트가 새 발견만 세어, 리드 수정이 수정 불가 로 적은 상한 항목이
# 발견 요약 에서 사라진 채 0/0 머지로 읽힌다. segment_cycle 의 호출 자리도 상한
# 리포트를 넘긴다.
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" "$WORK/cap-c2.md" >/dev/null
if printf '%s' "$REC_SPAWN" | grep_all_q -F -- "--recheck $WORK/cap-c2.md"; then
  ok "확인 리뷰의 복구 파견 줄이 --recheck <상한 리포트> 를 싣는다"
else
  bad "파견 줄" "확인 리뷰의 복구에 --recheck 가 없다: $REC_SPAWN"
fi
check "segment_cycle 의 복구 호출이 상한 리포트를 넘긴다" \
  "$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep -cF 'review_recover "$seg" "$cycle" "$sid" "$rp" "$seg_repo" "$branch" "$class" "$cap_rp"' || true)" "1"
# 리뷰(S5) 결과 행도 실행 버전을 싣는다 — 재진입 카드의 원 스테이지는 그 칸이 없는 행을
# 건너뛴다.
check "segment_cycle 의 리뷰 결과 행이 파견 id 의 실행 버전을 싣는다" \
  "$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER" | grep -A1 -F '"스테이지=S5" "파견 id=$sid"' | grep -cF '"실행 버전=$(stage_attempt_pinned "$sid")"' || true)" "1"

# --- (3b) 압축 창·레인·기록자 — 파견 id 의 `.window` 기록이 행에 옮겨진다 ---------
# 여기의 `stage_spawn` 은 스파이라 `.window` 를 쓰지 않으므로, 실제 기동이 남겼을
# 두 줄을 파일로 세운다. 단언 대상은 「행이 그 파일을 읽어 싣는가」와 「파일이 없을
# 때 (미상) 으로 쓰되 행을 막지 않는가」다. 기동이 그 파일을 쓰는 것은 아래 (4) 의
# 소스 핀이 잡는다.
REC_RSID="S5R:segR:0"
printf '%s\n%s\n%s\n' '200000(런설정)' '~/lane30' 'medium' > "$RUN_DIR/$REC_RSID.window"
# 서빙 모델은 이 파견의 스트림 첫 init 프레임에서 온다. 긴 문맥 레인이 붙이는
# `[1m]` 접미사는 떼고 적는다.
REC_STREAM=$(stage_log_path "$REC_RSID")
mkdir -p "$(dirname "$REC_STREAM")"
printf '%s\n' '{"type":"system","subtype":"init","model":"claude-opus-5-5[1m]"}' > "$REC_STREAM"
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" >/dev/null
for want in '압축 창=200000(런설정)' '레인=~/lane30' '기록자=드라이버' 'effort=medium' '서빙 모델=claude-opus-5-5' "실행 버전=$ATTR"; do
  if printf '%s' "$REC_ROWS" | grep_all_q -F -- "$want"; then
    ok "stage-result 행이 $want 를 싣는다 (.window 에서)"
  else
    bad "stage-result 행" "$want 가 없다: $REC_ROWS"
  fi
done
rm -f "$RUN_DIR/$REC_RSID.window" "$REC_STREAM"
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" >/dev/null
if printf '%s' "$REC_ROWS" | grep_all_q -F -- '압축 창=(미상)'; then
  ok ".window 가 없으면 행이 압축 창=(미상) 을 싣고 그대로 쓰인다"
else
  bad "stage-result 행" ".window 부재인데 (미상) 이 없다: $REC_ROWS"
fi
for want in 'effort=(미상)' '서빙 모델=(미상)'; do
  if printf '%s' "$REC_ROWS" | grep_all_q -F -- "$want"; then
    ok ".window 와 스트림이 없으면 행이 $want 를 싣는다"
  else
    bad "stage-result 행" "기록 부재인데 $want 가 없다: $REC_ROWS"
  fi
done
if printf '%s' "$REC_ROWS" | grep_all_q -F -- '레인=~'; then
  ok ".window 가 없으면 레인은 이 드라이버가 해소한 레인의 물결 표기다"
else
  bad "stage-result 행" ".window 부재인데 레인 물결 표기가 없다: $REC_ROWS"
fi

# 한도 종료 는 크래시와 똑같이 처분한다 — 앞 부류가 한도 종료 면 복구를 파견하고,
# 복구가 한도 종료 로 끝나면 크래시로 끝난 복구처럼 park 한다. park 사유는 참
# 부류를 싣는다.
rec_reset
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "한도 종료" >/dev/null; REC_RC=$?
check "앞 부류가 한도 종료 면 복구된다 (반환 0)" "$REC_RC" "0"
check "앞 부류가 한도 종료 면 정확히 1회 파견한다" \
  "$( { printf '%s' "$REC_SPAWN" | grep -c 'review-unattended' || true; } )" "1"
rec_reset; REC_RCLASS="한도 종료"
review_recover segR 0 "$SIDR" "$REC_RP" "$REC_DIR" segbranch "크래시" >/dev/null; REC_RC=$?
check "복구가 한도 종료 로 끝나면 반환 1" "$REC_RC" "1"
if printf '%s' "$REC_PARK" | grep_all_q -F '리뷰 복구 종단 부류 한도 종료'; then
  ok "복구가 한도 종료 로 끝난 park 사유가 참 부류를 싣는다"
else
  bad "park 사유" "복구가 한도 종료 로 끝났는데 사유가 그것을 말하지 않는다: $REC_PARK"
fi
REC_RCLASS="정상 완료"

# --- (3c) stage_window_read — 세 층, (꺼짐), (미상), - ------------------------
WR="$WORK/window-read"; rm -rf "$WR"; mkdir -p "$WR/proj/.claude" "$WR/cfg" "$WR/empty"
check "세 층이 전부 비면 -" "$(stage_window_read "$WR/none.json" "$WR/empty" "$WR/cfg")" "-"
printf '{"autoCompactWindow": 100000}\n' > "$WR/cfg/settings.json"
check "레인 층만 서면 <n>(레인)" "$(stage_window_read "$WR/none.json" "$WR/empty" "$WR/cfg")" "100000(레인)"
printf '{"autoCompactWindow": 150000}\n' > "$WR/proj/.claude/settings.json"
check "프로젝트 층이 레인을 이긴다" "$(stage_window_read "$WR/none.json" "$WR/proj" "$WR/cfg")" "150000(프로젝트)"
printf '{"autoCompactWindow": 200000}\n' > "$WR/run.json"
check "런설정 층이 프로젝트를 이긴다" "$(stage_window_read "$WR/run.json" "$WR/proj" "$WR/cfg")" "200000(런설정)"
printf '{"autoCompactEnabled": false}\n' > "$WR/off.json"
check "가장 앞선 층이 끄면 (꺼짐)" "$(stage_window_read "$WR/off.json" "$WR/proj" "$WR/cfg")" "(꺼짐)"
# 키 단위 병합 — 두 키는 각각 자기를 정의한 가장 앞선 층에서 온다.
printf '{"autoCompactWindow": 150000}\n' > "$WR/win.json"
printf '{"autoCompactEnabled": false}\n' > "$WR/proj/.claude/settings.local.json"
check "런설정 창 150000 위에 프로젝트로컬 enabled:false 는 (꺼짐)" "$(stage_window_read "$WR/win.json" "$WR/proj" "$WR/cfg")" "(꺼짐)"
printf '{"autoCompactEnabled": true}\n' > "$WR/on.json"
printf '{"autoCompactEnabled": false, "autoCompactWindow": 90000}\n' > "$WR/proj/.claude/settings.local.json"
check "런설정 enabled:true 위에 프로젝트로컬 false+90000 은 90000(프로젝트)" "$(stage_window_read "$WR/on.json" "$WR/proj" "$WR/cfg")" "90000(프로젝트)"
rm -f "$WR/proj/.claude/settings.local.json"
printf '{"autoCompactWindow": "300k"}\n' > "$WR/fmt.json"
check "정수 아닌 창은 그 층을 건너뛴다" "$(stage_window_read "$WR/fmt.json" "$WR/empty" "$WR/cfg")" "100000(레인)"
printf '{not json\n' > "$WR/broken.json"
check "깨진 JSON 은 (미상)" "$(stage_window_read "$WR/broken.json" "$WR/proj" "$WR/cfg")" "(미상)"
check "레인 라벨은 HOME 접두를 ~ 로 바꾼다" "$(lane_label_of "$HOME/.claude-x")" "~/.claude-x"
check "HOME 밖의 레인은 그대로다" "$(lane_label_of "$WR/cfg")" "$WR/cfg"
check "드라이버의 판독은 (argv) 를 낼 수 없다 (argv 층이 없다)" \
  "$(sed -n '/^stage_window_read()/,/^}/p' "$DRIVER" | grep -c 'argv' || true)" "0"

# --- (4) 기동이 `.window` 를 쓴다 — 소스 핀 --------------------------------------
# 이 스위트는 진짜 CLI 를 띄우지 않으므로 기동 본문의 두 줄을 문면으로 잡는다:
# 기동 직전에 두 줄 파일을 쓰고, 다음 기동이 앞의 것을 `.rc` 와 함께 지운다.
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F '> "$RUN_DIR/$stage.window"'; then
  ok "stage_spawn 이 .window 를 쓴다"
else
  bad "stage_spawn" ".window 를 쓰는 줄이 없다"
fi
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'rm -f "$RUN_DIR/$stage.rc" "$RUN_DIR/$stage.window"'; then
  ok "stage_spawn 이 앞 기동의 .window 를 .rc 와 함께 지운다 (수집이 아니라 다음 기동에서)"
else
  bad "stage_spawn" ".window 를 .rc 옆에서 지우는 줄이 없다"
fi
if sed -n '/^stage_collect()/,/^}/p' "$DRIVER" | grep_all_q -F '.window'; then
  bad "stage_collect" "수집이 .window 를 지운다 — stage-result 행은 수집 뒤에 쓰이므로 값이 사라진다"
else
  ok "stage_collect 는 .window 를 건드리지 않는다 (행이 수집 뒤에 읽는다)"
fi
if kill_permitted "S5R:segR:0"; then
  ok "복구 파견 id 가 경계 멱등으로 인정된다 (정체하면 신호를 받는다)"
else
  bad "허용 목록" "S5R 이 목록 밖이라 정체한 복구가 백오프를 전소한다"
fi
if kill_permitted "S9:segR:0"; then
  bad "허용 목록" "목록 밖 접두까지 허용됐다 — 넓힌 것이 S5R 하나가 아니다"
else
  ok "대조군: 목록 밖 접두는 여전히 거부된다"
fi

# --- (3d) 전송 단절 — 리포트도 위트니스도 없이 죽은 리뷰의 재파견 ----------------
# 이 갈래는 원장의 S5 행(`일시 원인`)을 세고 탐침 하나를 부른다. 원장은 이 절의
# 빈 파일이므로 행을 직접 깔고, 탐침은 `CC_ORCH_NET_PROBE_CMD` 로 갈아 끼운다.
# 단언은 반환값(2 = 같은 사이클 재파견)과 「park 도 파견도 없었다」 둘이다.
REC_TR_RP="$REC_DIR/never-written.md"; rm -f "$REC_TR_RP"
rtr_rows() {  # rtr_rows <일시 원인 값>... — 이 런 블록에 segR 의 S5 드라이버 행을 순서대로 깐다
  printf '## 실행 %s\n' "$RUN_ID" > "$LEDGER"
  local v
  for v in "$@"; do
    case "$v" in
      cycle) printf '%s\n' '- `cycle` | 세그먼트=segR | 사이클=0 | P0=0 | P1=0' >> "$LEDGER" ;;
      *) printf '%s\n' "- \`stage-result\` | 세그먼트=segR | 스테이지=S5 | 기록자=드라이버 | 종단 부류=크래시 | 일시 원인=$v" >> "$LEDGER" ;;
    esac
  done
}
rtr_call() {  # rtr_call <탐침 명령> — 위트니스 0개, 리포트 없음, 크래시
  local save="$ATTR"; ATTR=99
  rec_reset
  CC_ORCH_NET_PROBE_CMD="$1" review_recover segR 0 "$SIDR" "$REC_TR_RP" "$REC_DIR" segbranch "크래시" >/dev/null
  REC_RC=$?
  ATTR="$save"
}
rtr_rows 예
rtr_call /usr/bin/true
check "전송 단절 1: 탐침이 답하면 반환 2, park·파견 없음" "$REC_RC|$REC_PARK|$REC_SPAWN" "2||"
rtr_call /usr/bin/false
check "전송 단절 2: 탐침이 답하지 않으면 반환 1" "$REC_RC" "1"
if printf '%s' "$REC_PARK" | grep_all_q 'Step 4 미도달'; then
  ok "전송 단절 2: 탐침 실패는 종전의 Step 4 미도달 park 으로 간다"
else
  bad "전송 단절 2 park 사유" "$REC_PARK"
fi
rtr_rows 예 예
rtr_call /usr/bin/true
check "전송 단절 3: 둘째 단절 행까지는 다시 파견한다" "$REC_RC" "2"
rtr_rows 예 예 예
rtr_call /usr/bin/true
check "전송 단절 4: 셋째 단절 행은 탐침이 답해도 park (상한 둘)" "$REC_RC|$REC_SPAWN" "1|"
rtr_rows 예 예 예 cycle 예
rtr_call /usr/bin/true
check "전송 단절 5: cycle 행 뒤로 수가 새로 시작한다" "$REC_RC" "2"
rtr_rows 예 아니오
rtr_call /usr/bin/true
check "전송 단절 6: 마지막 S5 행이 일시 원인=아니오 면 park" "$REC_RC" "1"
printf '## 실행 %s\n%s\n' "$RUN_ID" \
  '- `stage-result` | 세그먼트=segR | 스테이지=S5 | 기록자=교대 | 종단 부류=크래시 | 일시 원인=예' > "$LEDGER"
rtr_call /usr/bin/true
check "전송 단절 7: 드라이버가 쓰지 않은 S5 행은 근거가 아니다" "$REC_RC" "1"
printf '## 실행 %s\n%s\n' "$RUN_ID" \
  '- `stage-result` | 세그먼트=segQ | 스테이지=S5 | 기록자=드라이버 | 종단 부류=크래시 | 일시 원인=예' > "$LEDGER"
rtr_call /usr/bin/true
check "전송 단절 8: 다른 세그먼트의 행은 근거가 아니다" "$REC_RC" "1"
rtr_rows 예
: > "$REC_TR_RP"
rtr_call /usr/bin/true
check "전송 단절 9: 리포트 파일이 있으면 재파견하지 않는다" "$REC_RC" "1"
rm -f "$REC_TR_RP"
rtr_rows 예
rec_reset
CC_ORCH_NET_PROBE_CMD=/usr/bin/true review_recover segR 0 "$SIDR" "$REC_TR_RP" "$REC_DIR" segbranch "정상 완료" >/dev/null; REC_RC=$?
check "전송 단절 10: 크래시가 아닌 종단 부류는 이 갈래에 들지 않는다" "$REC_RC" "1"
: > "$LEDGER"
# 호출부: 반환 2 는 같은 루프를 다시 돌고(같은 sid·리포트 경로), S5 행은 크래시에만
# 일시 원인을 싣는다.
REC_SC_BODY=$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER")
if printf '%s\n' "$REC_SC_BODY" | grep_all_q -F 'if [ "$rrc" = "2" ]; then' \
   && printf '%s\n' "$REC_SC_BODY" | grep_all_q -F '"종단 부류=$class" ${transient:+"일시 원인=$transient"}'; then
  ok "segment_cycle 이 반환 2 를 재파견으로 받고 S5 행에 일시 원인을 싣는다"
else
  bad "segment_cycle" "반환 2 갈래나 S5 행의 일시 원인이 없다"
fi
unset -f rtr_rows rtr_call

# 20절과 같은 이유로 `unset -f` 는 복원이 아니라 제거다. 이 절이 마지막이라
# 이후에 이 이름들을 부르는 단언이 없고, 아래 요약 출력만 남는다.
unset -f park predicate_review stage_attempt_pinned stage_spawn stage_wait_all \
         classify_termination ledger_row stage_session_id stage_parent_id log \
         doc_arg reap_orphan mk_wit rec_reset
RUN_DIR="$REC_RUN_SAVE"; LEDGER="$REC_LEDGER_SAVE"; BASE="$REC_BASE_SAVE"

# ---------------------------------------------------------------------------
# 31. 스테이지 종류는 id 앞머리 표로 먼저 판별한다
# ---------------------------------------------------------------------------
# 앞머리(첫 `:` 앞, 다시 첫 `.` 앞)가 표에 있으면 그것이 이기고, 없을 때만 예전의
# 부분 문자열 판별로 넘어간다. 자유 문자열에 종류 이름이 든 id 둘이 그 순서를 묶는다 —
# 부분 문자열이 먼저 이기면 둘 다 다른 종류가 된다.
while IFS='|' read -r sk_id sk_want; do
  [ -n "$sk_id" ] || continue
  check "stage_kind_of $sk_id → $sk_want" "$(stage_kind_of "$sk_id")" "$sk_want"
done <<'SKEOF'
S1design|design
S1design.retry|design
S2|audit
S4:seg:1|implement
S4:seg:1.retry|implement
S5:seg:1|review
S5R:seg:1|review
S5F:seg:3|lead-fix
S1':seg:1:path|reconverge
S1':seg:1:plugins-cc-cmds-skills-design-SKILL.md|reconverge
S0R:seg:reconverge|reconverge
S2R|reconverge
S2V|visual
S2V.retry|visual
visual-design|visual
S4:review-fix:1|implement
S5:design-seg:2|review
Sx|generic
t8-implement-a|implement
x-design-audit-y|audit
x-reconverge|reconverge
SKEOF
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F 'kind=$(stage_kind_of "$stage")'; then
  ok "stage_spawn 의 설정 선택이 stage_kind_of 하나를 부른다"
else
  bad "종류 판별" "stage_spawn 이 stage_kind_of 를 부르지 않는다 — 설정과 effort 가 다른 판별을 탈 수 있다"
fi
if sed -n '/^stage_spawn()/,/^}/p' "$DRIVER" | grep_all_q -F '*design-audit*|*audit*'; then
  bad "종류 판별" "stage_spawn 에 인라인 부분 문자열 case 가 남아 있다"
else
  ok "stage_spawn 에 인라인 부분 문자열 case 가 남아 있지 않다"
fi

# ---------------------------------------------------------------------------
# 32. effort 와 model — 표, 두 스위치, 기동 argv, 판단 호출, 행, 서빙 모델
# ---------------------------------------------------------------------------
# 물려받은 스위치가 기댓값을 바꾸지 않게 먼저 지운다. 이 절의 스위치 값은 전부
# 호출마다 앞에 붙여 그 호출에만 건다.
unset CC_ORCH_STAGE_EFFORT CC_ORCH_STAGE_MODEL CC_ORCH_SHIFT_MODEL CC_ORCH_PROMPT_CACHE_TTL
while IFS='|' read -r ef_kind ef_want; do
  [ -n "$ef_kind" ] || continue
  check "stage_effort_of $ef_kind → $ef_want" "$(stage_effort_of "$ef_kind")" "$ef_want"
done <<'EFEOF'
design|high
reconverge|high
audit|high
implement|medium
review|medium
visual|medium
shift|medium
generic|medium
triage|medium
segment-plan|medium
redesign-impact|medium
EFEOF
check "표에 없는 이름도 medium 이다" "$(stage_effort_of no-such-kind)" "medium"
check "기본 기동 플래그는 effort 와 opus 를 함께 싣는다" "$(stage_launch_flags design)" "--effort high --model opus"
check "CC_ORCH_STAGE_EFFORT=off 는 --effort 만 뺀다" "$(CC_ORCH_STAGE_EFFORT=off stage_launch_flags design)" "--model opus"
check "CC_ORCH_STAGE_MODEL=off 는 --model 만 뺀다" "$(CC_ORCH_STAGE_MODEL=off stage_launch_flags review)" "--effort medium"
check "두 스위치를 다 끄면 아무 플래그도 없다" \
  "$(CC_ORCH_STAGE_EFFORT=off CC_ORCH_STAGE_MODEL=off stage_launch_flags review)" ""
check "off 가 아닌 model 값은 무시된다 (스테이지 종류별 모델은 없다)" \
  "$(CC_ORCH_STAGE_MODEL=sonnet stage_launch_flags review)" "--effort medium --model opus"
# 교대만 CC_ORCH_SHIFT_MODEL 로 모델을 정한다 — 기본과 닫힌 집합 밖의 값은 sonnet.
check "교대 기동 플래그는 sonnet 이다" "$(stage_launch_flags shift)" "--effort medium --model sonnet"
check "CC_ORCH_SHIFT_MODEL=opus 는 교대를 opus 로 되돌린다" \
  "$(CC_ORCH_SHIFT_MODEL=opus stage_launch_flags shift)" "--effort medium --model opus"
check "CC_ORCH_SHIFT_MODEL 의 닫힌 집합 밖 값은 sonnet 이다" \
  "$(CC_ORCH_SHIFT_MODEL=haiku stage_launch_flags shift)" "--effort medium --model sonnet"
check "CC_ORCH_STAGE_MODEL=off 는 교대의 --model 도 뺀다" \
  "$(CC_ORCH_STAGE_MODEL=off stage_launch_flags shift)|$(CC_ORCH_STAGE_MODEL=off CC_ORCH_SHIFT_MODEL=opus stage_launch_flags shift)" \
  "--effort medium|--effort medium"
for sm_kind in triage segment-plan redesign-impact implement review generic design; do
  check "$sm_kind 는 CC_ORCH_SHIFT_MODEL 을 읽지 않고 opus 다" \
    "$(CC_ORCH_SHIFT_MODEL=sonnet stage_model_of "$sm_kind")" "opus"
done
check "review:low 는 review 만 낮춘다" \
  "$(CC_ORCH_STAGE_EFFORT=review:low stage_effort_of review):$(CC_ORCH_STAGE_EFFORT=review:low stage_effort_of implement)" "low:medium"
check "triage:low 는 triage 만 낮춘다" \
  "$(CC_ORCH_STAGE_EFFORT=triage:low stage_effort_of triage):$(CC_ORCH_STAGE_EFFORT=triage:low stage_effort_of segment-plan)" "low:medium"
check "쉼표로 여러 종류를 한 번에 재정의한다" \
  "$(CC_ORCH_STAGE_EFFORT=design:max,review:xhigh stage_effort_of design):$(CC_ORCH_STAGE_EFFORT=design:max,review:xhigh stage_effort_of review)" "max:xhigh"
check "닫힌 집합 밖의 수준은 무시되고 표 값이 남는다" "$(CC_ORCH_STAGE_EFFORT=design:ultra stage_effort_of design)" "high"

# 서빙 모델 — init 프레임의 것이고, 접미사를 떼며, 종단 modelUsage 의 큰 키가 아니다.
SMD="$WORK/served-model"; rm -rf "$SMD"; mkdir -p "$SMD"
printf '%s\n' '{"type":"system","subtype":"init","model":"claude-opus-5-5[1m]","session_id":"a"}' \
  '{"type":"result","subtype":"success","modelUsage":{"claude-opus-5-5[1m]":{"inputTokens":10},"claude-sonnet-5":{"inputTokens":99999}}}' \
  > "$SMD/long.json"
printf '%s\n' '{"type":"system","subtype":"init","model":"claude-opus-5-5","session_id":"b"}' > "$SMD/plain.json"
printf '%s\n' '{"type":"result","subtype":"success","modelUsage":{"claude-opus-5-5":{"inputTokens":1}}}' > "$SMD/noinit.json"
check "[1m] 접미사가 붙은 init 모델과 붙지 않은 것이 같은 값이다" \
  "$(stage_served_model_of "$SMD/long.json")|$(stage_served_model_of "$SMD/plain.json")" "claude-opus-5-5|claude-opus-5-5"
check "종단 modelUsage 에서 토큰이 더 많은 키가 있어도 init 모델을 적는다" \
  "$(stage_served_model_of "$SMD/long.json")" "claude-opus-5-5"
check "init 프레임이 없으면 (미상) 이다 (종단 줄로 메우지 않는다)" "$(stage_served_model_of "$SMD/noinit.json")" "(미상)"
check "스트림이 없으면 (미상) 이다" "$(stage_served_model_of "$SMD/none.json")" "(미상)"

# 진짜 stage_spawn 의 래퍼 argv — 새 기동과 재부착 둘 다. 앞 절들이 `stage_spawn`
# 과 `log` 를 이 프로세스에서 지웠으므로 드라이버를 새로 소싱한 자식에서 돌린다.
# 래퍼 자리에는 argv 만 적는 스텁을 두고, 수집까지 기다려 파일이 다 쓰인 뒤에 읽는다.
SPD="$WORK/spawn-flags"; rm -rf "$SPD"; mkdir -p "$SPD/orch" "$SPD/run/settings" "$SPD/run/log" "$SPD/cfg"
printf '{}\n' > "$SPD/run/settings/review.json"
printf '{}\n' > "$SPD/run/settings/design.json"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" > "$SP_ARGV_OUT"' \
  'printf "%s\n" "${CLAUDE_CODE_PROMPT_CACHE_TTL-unset}" > "$SP_ARGV_OUT.ttl"' \
  'printf "%s\n" "${CC_PIPELINE_REENTRY_CARD-unset}" > "$SP_ARGV_OUT.card"' > "$SPD/orch/stage-wrapper.sh"
cat > "$SPD/probe.sh" <<'SPEOF'
sp_drv="$1"; SP_ROOT="$2"; sp_sid="$3"; set --
. "$sp_drv"
set +e
RUN_DIR="$SP_ROOT/run"; ORCH_DIR="$SP_ROOT/orch"; CLI_BIN=/usr/bin/true
RUN_ID=sp-run; DOC_KEY=sp; GRANT=""; LEDGER=""; MANIFEST=""
resolve_account() { printf '%s' "$SP_ROOT/cfg"; }
home_alias() { printf 'sp'; }
eval "sp_rgc() $(declare -f run_gate_call | tail -n +2)"
# A routed launch on the grant SP_GRANT_ENV names: the router, the lease row
# and the hand-back are stand-ins, so only stage_spawn's own choices are read.
if [ -n "${SP_GRANT_ENV:-}" ]; then
  run_routed() { return 0; }
  spawn_route_grant() {
    SPAWN_ENV=$SP_GRANT_ENV; SPAWN_LINEAGE="B:$1#1"; SPAWN_NONCE=sp-n; SPAWN_ACCOUNT=u2
    SPAWN_MINTED=1; SPAWN_BIND=u1; return 0
  }
  run_gate_call() { return 0; }
  spawn_lease_drop() { :; }
fi
# THE GATE'S OWN RECORDER AND CARD WRITER, when SP_REAL_ORCH names the real
# orchestrator: the driver's call runs them from there against SP_LEDGER, and
# every other gate call stays a stand-in.
if [ -n "${SP_REAL_ORCH:-}" ]; then
  run_gate_call() {
    case "$1" in
      gate_dispatch_prompt_record|gate_reentry_card_write) ( ORCH_DIR=$SP_REAL_ORCH; LEDGER=$SP_LEDGER; sp_rgc "$@" ) ;;
      *) return 0 ;;
    esac
  }
fi
STAGE_RESUME="${SP_RESUME:-}"
stage_spawn "$sp_sid" "$SP_ROOT" "prompt" 2>/dev/null
stage_collect "$sp_sid"
SPEOF
sp_spawn() {  # sp_spawn <stage-id> <argv-out> [VAR=value...]
  local sid="$1" argv_out="$2"; shift 2
  rm -f "$argv_out" "$argv_out.ttl" "$argv_out.card"
  env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL \
    -u CLAUDE_CODE_PROMPT_CACHE_TTL SP_ARGV_OUT="$argv_out" "$@" \
    bash "$SPD/probe.sh" "$DRIVER" "$SPD" "$sid" >/dev/null 2>&1
  cat "$argv_out" 2>/dev/null || true
}
sp_fresh=$(sp_spawn "S5:segF:1" "$SPD/fresh.txt")
case "$sp_fresh" in
  *"--session-id "*" --effort medium --model opus -- -p prompt"*) ok "새 기동의 래퍼 argv 가 --effort medium --model opus 를 싣는다" ;;
  *) bad "기동 argv" "새 기동: $sp_fresh" ;;
esac
check "새 기동이 .window 셋째 줄에 argv 의 effort 를 남긴다" "$(sed -n '3p' "$SPD/run/S5:segF:1.window" 2>/dev/null)" "medium"
# 캐시 수명 — 래퍼가 받은 환경에 기본 5m 이 서고, 호스트 auto 는 물려받은 값을 지운다.
check "드라이버 기동의 래퍼 환경은 기본으로 5분 캐시 수명이다" "$(cat "$SPD/fresh.txt.ttl" 2>/dev/null)" "5m"
sp_spawn "S5:segT:1" "$SPD/ttl-auto.txt" CLAUDE_CODE_PROMPT_CACHE_TTL=1h CC_ORCH_PROMPT_CACHE_TTL=auto >/dev/null
check "호스트 auto 는 물려받은 캐시 수명 변수를 지운다" "$(cat "$SPD/ttl-auto.txt.ttl" 2>/dev/null)" "unset"
sp_resume=$(sp_spawn "S5:segF:1" "$SPD/resume.txt" SP_RESUME=12121212-3434-5656-7878-909090909090)
case "$sp_resume" in
  *"--resume 12121212-3434-5656-7878-909090909090 --effort medium --model opus -- -p prompt"*)
    ok "재부착의 래퍼 argv 도 effort 와 model 을 싣는다 (재개된 세션은 effort 를 잃는다)" ;;
  *) bad "재부착 argv" "재부착: $sp_resume" ;;
esac
# 이관 GRANT(`fresh: true`) 로 재개가 새 세션이 되면, 재부착용 프롬프트(계속·거절
# 문장)가 아니라 호출자가 STAGE_RESUME_DISPATCH 로 넘긴 디스패치 프롬프트로 뜬다.
sp_mig_env=$(printf '{"verdict":"GRANT","account":"u2","config_dir":"%s","basis":"resume","fresh":true,"migrated":{"from":"u1","to":"u2","why":"reserve"}}' "$SPD/cfg")
sp_mig=$(sp_spawn "S5:segM:1" "$SPD/mig.txt" SP_RESUME=12121212-3434-5656-7878-909090909090 \
  SP_GRANT_ENV="$sp_mig_env" STAGE_RESUME_DISPATCH='/cc-cmds:visual-publish-unattended docs/d.md')
case "$sp_mig" in
  *"--resume"*) bad "이관 재개 argv" "새 세션이어야 할 기동이 재부착했다: $sp_mig" ;;
  *"--session-id "*" -- -p /cc-cmds:visual-publish-unattended docs/d.md"*)
    ok "이관 GRANT 의 재개는 --resume 없이 디스패치 프롬프트로 새 세션을 띄운다" ;;
  *) bad "이관 재개 argv" "디스패치 프롬프트가 아니다: ${sp_mig:-(기동 안 됨)}" ;;
esac
sp_keep=$(sp_spawn "S5:segK:1" "$SPD/keep.txt" SP_RESUME=12121212-3434-5656-7878-909090909090 \
  SP_GRANT_ENV="$(printf '%s' "$sp_mig_env" | jq -c 'del(.fresh, .migrated)')" \
  STAGE_RESUME_DISPATCH='/cc-cmds:visual-publish-unattended docs/d.md')
case "$sp_keep" in
  *"--resume 12121212-3434-5656-7878-909090909090 "*" -- -p prompt"*)
    ok "fresh 가 아닌 재개는 넘겨받은 디스패치 프롬프트를 쓰지 않고 재부착한다" ;;
  *) bad "재개 argv" "재부착 프롬프트가 바뀌었다: ${sp_keep:-(기동 안 됨)}" ;;
esac
check "근거가 resume 인 이관 GRANT 의 새 세션은 재진입 카드 변수를 받지 않는다" "$(cat "$SPD/mig.txt.card" 2>/dev/null)" "unset"
# 소진된 재개의 계정 이관(`resume-migrated`) — 드라이버의 새 세션도 게이트의 기록 함수와
# 카드 함수를 거친다. 두 함수는 진짜 오케스트레이터에서 sp 원장을 읽고, 나머지 게이트
# 호출은 대역이다. 끊긴 세션은 원장의 stage-result 행 하나에 실려 있고, 그 행은 드라이버의
# 리뷰 행과 같은 꼴로 드라이버의 행 작성기가 쓴다 — `스테이지` 는 종류 라벨 S5 이고 기동한
# 스테이지 id 는 `파견 id` 에 있다.
# 이 셸의 `ledger_row` 는 앞 절(리뷰 복구)이 설치한 스파이라, 행은 드라이버를 새로 소싱한
# 셸에서 진짜 작성기로 쓴다.
sp_real() {  # sp_real <원장> <런 디렉터리> <함수> [인자...] — 새로 소싱한 드라이버에서 부른다
  bash -c '. "$1" >/dev/null 2>&1; set +e; LEDGER=$2; RUN_DIR=$3; ORCH_DIR=${1%/*}; shift 3; "$@"' \
    _ "$DRIVER" "$@"
}
sp_cut=34343434-5656-7878-9090-121212121212
: > "$SPD/ledger.md"
sp_real "$SPD/ledger.md" "$SPD/run" ledger_row 'stage-result' "세그먼트=segR" "스테이지=S5" "파견 id=S5:segR:1" \
  "종료 코드=0" "아티팩트 술어 결과=1" "실행 버전=1" "세션 id=$sp_cut" "부모=-" "압축 창=-" "레인=-" "계정=u1" \
  "기록자=드라이버" "종단 부류=한도 종료" >/dev/null 2>&1
sp_rm_env=$(printf '{"verdict":"GRANT","account":"u2","config_dir":"%s","basis":"resume-migrated","fresh":true,"nonce":"sp-n","migrated":{"from":"u1","to":"u2","why":"resume-bound-exhausted"}}' "$SPD/cfg")
sp_sid_of() { sed -n 's/.*--session-id \([^ ]*\) .*/\1/p' "$1" 2>/dev/null; }
sp_rm=$(sp_spawn "S5:segR:1" "$SPD/rm.txt" SP_RESUME=$sp_cut SP_GRANT_ENV="$sp_rm_env" \
  SP_REAL_ORCH="${DRIVER%/*}" SP_LEDGER="$SPD/ledger.md" STAGE_RESUME_DISPATCH='/cc-cmds:review-unattended docs/d.md "R1"')
sp_rm_sid=$(sp_sid_of "$SPD/rm.txt")
sp_rm_card="$SPD/run/reentry/$sp_rm_sid.md"
case "$sp_rm" in
  *"--resume"*) bad "R3 이관 argv" "재부착했다: $sp_rm" ;;
  *"--session-id "*' -- -p /cc-cmds:review-unattended docs/d.md "R1"'*) ok "R3: 소진 이관의 드라이버 새 세션 -p 는 STAGE_RESUME_DISPATCH 와 같다" ;;
  *) bad "R3 이관 argv" "${sp_rm:-(기동 안 됨)}" ;;
esac
check "R3: 드라이버 새 세션의 변수가 카드 경로를 가리킨다" \
  "$(cat "$SPD/rm.txt.card" 2>/dev/null)|$( [ -n "$sp_rm_sid" ] && [ -f "$sp_rm_card" ] && printf 카드 || printf 없음)" "$sp_rm_card|카드"
check "R3: 카드의 원 세션·원 스테이지·원 계정·새 계정·원인이 GRANT 와 원장의 값이다" \
  "$(sed -n -E 's/^\*\*(원 세션|원 스테이지|원 계정|새 계정|원인)\*\*: //p' "$sp_rm_card" 2>/dev/null | paste -sd'|' -)" \
  "$sp_cut|S5:segR:1#1|u1|u2|resume-bound-exhausted"
check "R3: 카드의 스테이지는 그 기동의 스테이지 id 다" \
  "$(sed -n 's/^\*\*스테이지\*\*: //p' "$sp_rm_card" 2>/dev/null)" "S5:segR:1#$(cat "$SPD/run/S5:segR:1.attempt" 2>/dev/null)"
check "R3: 드라이버 새 세션의 디스패치 프롬프트가 기록된다" \
  "$(cat "$SPD/run/dispatch-prompt/$sp_rm_sid" 2>/dev/null)" '/cc-cmds:review-unattended docs/d.md "R1"'
# 카드 작성기의 키 — 드라이버 행은 `파견 id`, 게이트 행은 `스테이지` 다. 드라이버의 구현(S4)과
# 재수렴(S1') 행, 그리고 게이트 행을 한 원장에 두고 세션마다 카드를 쓴다.
sp_kd="$SPD/cardkey"; rm -rf "$sp_kd"; mkdir -p "$sp_kd/run"; : > "$sp_kd/ledger.md"
sp_c4=45454545-6767-8989-0101-232323232323; sp_c1=56565656-7878-9090-1212-343434343434
sp_cg=67676767-8989-0101-2323-454545454545
sp_real "$sp_kd/ledger.md" "$sp_kd/run" ledger_row 'stage-result' "세그먼트=segQ" "스테이지=S4" "파견 id=S4:segQ:2" \
  "종료 코드=0" "실행 버전=2" "세션 id=$sp_c4" "부모=-" "압축 창=-" "레인=-" "계정=u1" "기록자=드라이버" \
  "종단 부류=한도 종료" >/dev/null 2>&1
sp_real "$sp_kd/ledger.md" "$sp_kd/run" ledger_row 'stage-result' "세그먼트=segQ" "스테이지=S1'" "파견 id=S1':segQ:1" \
  "종류=reconverge" "종료 코드=0" "실행 버전=1" "세션 id=$sp_c1" "부모=-" "압축 창=-" "레인=-" "계정=u1" \
  "기록자=드라이버" "종단 부류=한도 종료" >/dev/null 2>&1
sp_real "$sp_kd/ledger.md" "$sp_kd/run" ledger_row 'stage-result' "세그먼트=segG" "스테이지=segG" "종류=review" \
  "종료 코드=0" "실행 버전=3" "세션 id=$sp_cg" "부모=-" "압축 창=-" "레인=-" "계정=u1" "기록자=게이트" \
  "종단 부류=한도 종료" >/dev/null 2>&1
sp_kgot=""
for sp_kc in "$sp_c4" "$sp_c1" "$sp_cg"; do
  sp_kp=$(sp_real "$sp_kd/ledger.md" "$sp_kd/run" run_gate_call gate_reentry_card_write "X#9" review "$sp_kc" \
            "new-$sp_kc" "$sp_rm_env" 2>/dev/null)
  sp_kgot="$sp_kgot$(sed -n 's/^\*\*원 스테이지\*\*: //p' "$sp_kp" 2>/dev/null);"
done
check "R3: 카드의 원 스테이지는 드라이버 행이면 파견 id, 게이트 행이면 스테이지로 만든다" \
  "$sp_kgot" "S4:segQ:2#2;S1':segQ:1#1;segG#3;"
# 호출자가 디스패치 프롬프트를 넘기지 않으면 끊긴 세션의 기록을 쓴다.
mkdir -p "$SPD/run/dispatch-prompt"
printf '%s' '/cc-cmds:review-unattended docs/d.md "기록"' > "$SPD/run/dispatch-prompt/$sp_cut"
sp_rr=$(sp_spawn "S5:segR:1" "$SPD/rr.txt" SP_RESUME=$sp_cut SP_GRANT_ENV="$sp_rm_env" \
  SP_REAL_ORCH="${DRIVER%/*}" SP_LEDGER="$SPD/ledger.md")
case "$sp_rr" in
  *"--session-id "*' -- -p /cc-cmds:review-unattended docs/d.md "기록"'*) ok "R3: 디스패치 프롬프트가 비면 끊긴 세션의 기록이 -p 다" ;;
  *) bad "R3 기록 argv" "${sp_rr:-(기동 안 됨)}" ;;
esac
# 이관이 아닌 새 기동은 카드 변수를 받지 않고 자기 디스패치 프롬프트를 기록한다.
sp_pl=$(sp_spawn "S5:segP:1" "$SPD/pl.txt" SP_REAL_ORCH="${DRIVER%/*}" SP_LEDGER="$SPD/ledger.md")
check "R3: 이관이 아닌 새 기동은 카드 변수가 없고 프롬프트를 기록한다" \
  "$(cat "$SPD/pl.txt.card" 2>/dev/null)|$(cat "$SPD/run/dispatch-prompt/$(sp_sid_of "$SPD/pl.txt")" 2>/dev/null)" "unset|prompt"
# 위 두 사례는 STAGE_RESUME_DISPATCH 를 직접 준다. 드라이버에서 그 값을 넘기는 것은
# STAGE_RESUME 에 세션을 넣고 띄우는 호출자들이므로, 세션을 넣는 자리마다 기동 줄이
# 디스패치 프롬프트를 접두 할당으로 넘기는지 센다.
check "STAGE_RESUME 에 세션을 넣는 자리는 셋이다" \
  "$(grep -c -E 'STAGE_RESUME=(\$|"\$)' "$DRIVER")" "3"
check "세 재부착 기동 줄 모두 디스패치 프롬프트를 STAGE_RESUME_DISPATCH 로 넘긴다" \
  "$(grep -c -E 'STAGE_RESUME_DISPATCH=\$[a-z_]+ CC_SPAWN_EVENT=' "$DRIVER")" "3"
sp_design=$(sp_spawn "S1design" "$SPD/design.txt")
case "$sp_design" in
  *" --effort high --model opus -- "*) ok "S1design 기동은 high 를 싣는다" ;;
  *) bad "기동 argv" "S1design: $sp_design" ;;
esac
sp_off=$(sp_spawn "S5:segG:1" "$SPD/off.txt" CC_ORCH_STAGE_EFFORT=off CC_ORCH_STAGE_MODEL=off)
case "$sp_off" in
  *"--effort"*|*"--model"*) bad "끄기 스위치" "두 스위치 아래에도 플래그가 실렸다: $sp_off" ;;
  *" -- -p prompt"*) ok "두 끄기 스위치 아래의 기동에는 --effort 도 --model 도 없다" ;;
  *) bad "끄기 스위치" "기동 argv 를 읽지 못했다: $sp_off" ;;
esac
check "끈 effort 는 .window 에 - 로 남는다" "$(sed -n '3p' "$SPD/run/S5:segG:1.window" 2>/dev/null)" "-"
# 리드 수정(S5F)은 제 설정 변형이 없어 generic 설정으로 뜬다 — 없을 때 78 로 끝나지 않는다.
printf '{}\n' > "$SPD/run/settings/generic.json"
sp_lf=$(sp_spawn "S5F:segF:3" "$SPD/leadfix.txt")
case "$sp_lf" in
  *"settings/generic.json"*) ok "리드 수정 기동은 generic 설정을 싣는다" ;;
  *) bad "리드 수정 설정" "S5F 기동 argv 에 generic 설정이 없다: ${sp_lf:-(기동 안 됨)}" ;;
esac
# 대상 훅 문단 — 기동 디렉터리에 Bash 훅이 있을 때만 프롬프트 뒤에 붙는다. 세션의
# 훅은 그 세션이 시작한 루트의 것이므로, 대상이 아니라 기동 디렉터리가 정한다.
case "$sp_fresh" in
  *"Remote commands under this repository's own Bash hook"*) bad "대상 훅 문단" "훅이 없는 기동 디렉터리에 문단이 실렸다" ;;
  *) ok "훅이 없는 기동 디렉터리의 프롬프트에는 대상 훅 문단이 없다" ;;
esac
# 드라이버는 문단을 `$ORCH_DIR/../hooks` 의 엔진에서 읽는다 — 이 픽스처의 ORCH_DIR 옆에 둔다.
mkdir -p "$SPD/.claude" "$SPD/hooks"
cp "$(dirname "$DRIVER")/../hooks/target-hook-probe.sh" "$SPD/hooks/"
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"true"}]}]}}' > "$SPD/.claude/settings.json"
sp_hooked=$(sp_spawn "S5:segH:1" "$SPD/hooked.txt")
rm -rf "$SPD/.claude"
case "$sp_hooked" in
  *" -- -p prompt"*"## Remote commands under this repository's own Bash hook"*"admit --request last"*)
    ok "훅이 있는 기동 디렉터리의 프롬프트 뒤에 대상 훅 문단이 붙는다" ;;
  *) bad "대상 훅 문단" "훅이 있는 기동 디렉터리의 argv 에 문단이 없다: ${sp_hooked:-(기동 안 됨)}" ;;
esac

# 판단 호출 — CLI argv 에 플래그가 실리고, 종류·effort·서빙 모델이 log 한 줄로 남는다.
JCD="$WORK/judge-flags"; rm -rf "$JCD"; mkdir -p "$JCD/run/log"
printf 'input\n' > "$JCD/input"
cat > "$JCD/cli" <<'JCEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$JC_ARGV_OUT"
printf '%s\n' "${CLAUDE_CODE_PROMPT_CACHE_TTL-unset}" > "$JC_ARGV_OUT.ttl"
printf '%s\n' '{"subtype":"success","structured_output":{},"modelUsage":{"claude-opus-5-5[1m]":{"inputTokens":1},"claude-sonnet-5":{"inputTokens":9}}}'
JCEOF
chmod +x "$JCD/cli"
env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL \
  -u CLAUDE_CODE_PROMPT_CACHE_TTL JC_ARGV_OUT="$JCD/argv.txt" \
  bash -c 'jc_drv="$1"; jc_root="$2"; set --; . "$jc_drv"; set +e
           RUN_DIR="$jc_root/run"; CLI_BIN="$jc_root/cli"; judgment_call triage "$jc_root/input"' \
  _ "$DRIVER" "$JCD" >/dev/null 2>"$JCD/log.txt"
check "판단 호출의 CLI 환경은 기본으로 5분 캐시 수명이다" "$(cat "$JCD/argv.txt.ttl" 2>/dev/null)" "5m"
if grep_all_q -F -- '--strict-mcp-config --disallowedTools DesignSync Artifact ArtifactComments ArtifactData --effort medium --model opus' "$JCD/argv.txt"; then
  ok "판단 호출의 CLI argv 가 --effort medium --model opus 를 싣는다"
else
  bad "판단 호출 argv" "$(tr '\n' ' ' < "$JCD/argv.txt" 2>/dev/null | tail -c 200)"
fi
if grep_all_q -F -- '판단 호출 triage — effort=medium 서빙 모델=claude-opus-5-5,claude-sonnet-5' "$JCD/log.txt"; then
  ok "판단 호출이 종류·effort·접미사 뗀 서빙 모델을 log 한 줄로 남긴다"
else
  bad "판단 호출 log" "$(tr '\n' ' ' < "$JCD/log.txt")"
fi
# 셋째 인자를 주지 않은 호출은 예전 이름의 출력 파일에 쓰고, 도구·세션 플래그를 싣지 않는다.
check "출력 파일을 주지 않은 판단 호출은 log/judge-<이름>.json 에 쓴다" \
  "$([ -s "$JCD/run/log/judge-triage.json" ] && echo 있음 || echo 없음)" "있음"
case "$(cat "$JCD/argv.txt" 2>/dev/null)" in
  *--tools*|*--no-session-persistence*) bad "다른 판단 호출의 argv" "도구·세션 플래그가 실렸다: $(cat "$JCD/argv.txt")" ;;
  *) ok "사전 인가 판단이 아닌 판단 호출은 --tools 도 --no-session-persistence 도 싣지 않는다" ;;
esac
# 사전 인가 판단은 도구 없이(빈 --tools 값) 세션을 남기지 않고 돌며, 준 출력 파일과
# 접두 명령을 그대로 쓴다.
cat > "$JCD/cli-words" <<'JCEOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$JC_ARGV_OUT"
printf '%s\n' '{"subtype":"success","structured_output":{"verdict":"park","row":null,"reason":"r"}}'
JCEOF
chmod +x "$JCD/cli-words"
env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL JC_ARGV_OUT="$JCD/argv-words.txt" \
  bash -c 'jc_drv="$1"; jc_root="$2"; set --; . "$jc_drv"; set +e
           RUN_DIR="$jc_root/run"; CLI_BIN="$jc_root/cli-words"
           judgment_call preauth-judge "$jc_root/input" "$jc_root/pj-out.json" env JC_PREFIX=1' \
  _ "$DRIVER" "$JCD" >"$JCD/pj-stdout.txt" 2>/dev/null
check "사전 인가 판단 호출은 --tools 바로 뒤에 빈 값을 싣는다" \
  "$(awk 'p { print (length($0) == 0 ? "빈 값" : "값 " $0); exit } $0 == "--tools" { p = 1 }' "$JCD/argv-words.txt" 2>/dev/null)" "빈 값"
check "사전 인가 판단 호출은 --no-session-persistence 를 싣는다" \
  "$(grep -cx -- '--no-session-persistence' "$JCD/argv-words.txt" 2>/dev/null || true)" "1"
check "사전 인가 판단 호출은 준 출력 파일에 쓰고 그 경로를 돌려준다" \
  "$(cat "$JCD/pj-stdout.txt" 2>/dev/null)|$([ -s "$JCD/run/log/judge-preauth-judge.json" ] && echo 기본에도씀 || echo 기본없음)" \
  "$JCD/pj-out.json|기본없음"

# 여섯 판단 이름 모두의 실제 argv 에 Claude Design 네 도구의 거부가 실린다 — `--tools ""`
# 를 받는 세 이름에서도 함께다. 판단 호출은 `--settings` 없이 뜨므로 스테이지 설정의
# 거부 목록이 닿지 않는다.
for jc_name in $JUDGMENTS; do
  rm -f "$JCD/argv-$jc_name.txt"
  env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL JC_ARGV_OUT="$JCD/argv-$jc_name.txt" \
    bash -c 'jc_drv="$1"; jc_root="$2"; jc_n="$3"; set --; . "$jc_drv"; set +e
             RUN_DIR="$jc_root/run"; CLI_BIN="$jc_root/cli-words"
             judgment_call "$jc_n" "$jc_root/input" "$jc_root/out-$jc_n.json"' \
    _ "$DRIVER" "$JCD" "$jc_name" >/dev/null 2>&1
  check "판단 호출 $jc_name 의 argv 가 --disallowedTools 뒤에 네 이름을 싣는다" \
    "$(awk 'p && n < 4 { printf "%s ", $0; n++ } $0 == "--disallowedTools" { p = 1 }' "$JCD/argv-$jc_name.txt" 2>/dev/null)" \
    "DesignSync Artifact ArtifactComments ArtifactData "
done
# 런 종료 주의 좌석은 스테이지 산문과 트랜스크립트를 그대로 읽으므로 도구도 세션도 없이
# 뜨고, 런의 비용 경계 밖에서 돌므로 지출 상한을 함께 싣는다.
check "판단 호출 attention-review 의 argv 가 도구 없음·세션 없음·지출 상한 2 를 싣는다" \
  "$(grep -c -x -e '--no-session-persistence' "$JCD/argv-attention-review.txt" 2>/dev/null || true)/$(awk 'p { print; exit } $0 == "--max-budget-usd" { p = 1 }' "$JCD/argv-attention-review.txt" 2>/dev/null)" \
  "1/2"
ar_in=없음
case " $JUDGMENTS " in *" attention-review "*) ar_in=있음 ;; esac
check "주의 좌석의 판단 이름은 JUDGMENTS 어휘 안에 있다" "$ar_in" "있음"
check "주의 좌석은 기본으로 sonnet 에서 돈다" \
  "$(env -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL bash -c 'ar_drv="$1"; set --; . "$ar_drv" >/dev/null 2>&1; set +e; stage_model_of attention-review' _ "$DRIVER" 2>/dev/null)" "sonnet"
ar_pb=$(wc -c < "$(dirname "$DRIVER")/prompts/attention-review.md" | tr -d ' ')
ar_max=$(sed -n "s/^attention_input_max() { printf '%s' \([0-9]*\); }\$/\1/p" "$(dirname "$DRIVER")/attention-round.sh")
check "주의 좌석의 프롬프트 + 입력 상한 + 구분 줄이 한 인자 상한 131072 바이트 아래다" \
  "$([ -n "$ar_max" ] && [ $((ar_pb + ar_max + 64)) -lt 131072 ] && echo 아래 || echo "넘음 ($ar_pb + ${ar_max:-?})")" "아래"

# 드라이버 stage-result 호출부 — S9 적용 행을 뺀 아홉(계속 시도 행, 베이스 분할 행,
# 시각 단계 행과 리드 수정 행 포함)이 effort 와 서빙 모델을 싣는다.
check "드라이버 stage-result 호출부 아홉이 effort 를 싣는다" \
  "$(grep -c '"effort=$(stage_effort_rec_of ' "$DRIVER" || true)" "9"
check "그 아홉이 서빙 모델도 싣는다" \
  "$(grep -c '"서빙 모델=$(stage_served_model_of ' "$DRIVER" || true)" "9"

# ---------------------------------------------------------------------------
# 33. 라우팅 가드 — 런 기록과 스냅숏의 비교, 그리고 라우팅된 런의 기동이 임대를
# 받고 돌려준다
# ---------------------------------------------------------------------------
# 라우팅 여부는 런을 연 쪽이 남긴 기록이 정한다. 위의 기동 시험은 기록이 없는
# 런이라 좌석 갈래다. 여기서는 런 디렉터리에 기록 1 과 정규 파일 스냅숏을 심고,
# 오케스트레이터 사본(래퍼만 스텁)을 소싱한 자식에서 진짜 `stage_spawn` 을
# 태운다. HOME·인벤토리·임대 표를 모두 스크래치 아래로 옮긴다 — 인벤토리의 계정
# 디렉터리는 `$HOME/.claude-` 아래여야 하고, 시험이 실제 계정으로 라우팅해서는
# 안 된다. 단언마다 라우팅된 기동만 쓰는 파일이나 행을 짚으므로, 좌석 갈래로
# 빠진 기동은 여기서 실패한다.
rg_case() {  # rg_case <record or -> <snapshot: file|-> — routing_guard_check 의 「rc:문면」
  local d="$WORK/rg-$1-$2"
  rm -rf "$d"; mkdir -p "$d"
  [ "$1" = "-" ] || printf '%s\n' "$1" > "$d/routing-guard"
  [ "$2" = "-" ] || printf '{}\n' > "$d/inventory.json"
  bash -c 'rg_drv="$1"; rg_dir="$2"; set --; . "$rg_drv"; set +e
           RUN_DIR="$rg_dir"; o=$(routing_guard_check); printf "%s:%s" "$?" "$o"' _ "$DRIVER" "$d" 2>/dev/null
}
check "기록 없는 런은 스냅숏과 무관하게 통과한다" "$(rg_case - -)/$(rg_case - file)" "0:/0:"
check "기록 1 과 정규 파일 스냅숏은 통과한다" "$(rg_case 1 file)" "0:"
check "기록 1 인데 스냅숏이 없으면 거부한다" "$(rg_case 1 -)" \
  "1:라우팅 가드 어긋남 — 런 기록 1, 스냅숏 없음"
check "기록이 1 이 아니면 거부한다" "$(rg_case 0 file)" \
  "1:라우팅 가드 어긋남 — 런 기록 0, 스냅숏 정규 파일"

RA="$WORK/route-a"; rm -rf "$RA"
mkdir -p "$RA/home/.config/cc-lane" "$RA/run/settings" "$RA/run/log" "$RA/pace"
cp -R "$script_dir" "$RA/orch"

# 래퍼 자리에는 자기가 받은 설정 디렉터리를 적고 잠깐 사는 스텁을 둔다.
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "${CLAUDE_CONFIG_DIR-unset}" > "$RA_CFG_OUT"' 'sleep 1' \
  > "$RA/orch/stage-wrapper.sh"
printf '{}\n' > "$RA/run/settings/implement.json"
ra_inv() {  # ra_inv <enabled|disabled> <file>
  jq -cn --arg d "$RA/home/.claude-ra" --arg u "$1" \
    '{schema: "cc-lane-accounts v1", accounts: [{id: "ra1", config_dir: $d, label: "ra1",
      interactive_reserved: false, unattended: $u, added_at: 0}]}' > "$2"
}
mkdir -p "$RA/home/.claude-ra"
cat > "$RA/probe.sh" <<'RAEOF'
ra_drv="$1"; RA_ROOT="$2"; ra_sid="$3"; set --
. "$ra_drv"
set +e
RUN_DIR="$RA_ROOT/run"; ORCH_DIR="$RA_ROOT/orch"; CLI_BIN=/usr/bin/true
RUN_ID=ra-run; DOC_KEY=ra; GRANT=""; MANIFEST=""; LEDGER="$RA_ROOT/ledger.md"
[ -z "${RA_DOC:-}" ] || DOC="$RA_DOC"
home_alias() { printf 'ra'; }
ra_live() { route_lease_of "$(run_pace_root)/leases" "$RUN_ID" "$1" 2>/dev/null | jq -r '.account // empty' 2>/dev/null; }
stage_spawn "$ra_sid" "$RA_ROOT" "prompt" 2>/dev/null; rc=$?
printf 'rc=%s\n' "$rc"
printf 'reason=%s\n' "${STAGE_SPAWN_PARK_REASON:-}"
printf 'window=%s/%s\n' "$( { wc -l < "$RUN_DIR/$ra_sid.window" 2>/dev/null || printf 0; } | tr -d ' ')" \
  "$(sed -n '4p' "$RUN_DIR/$ra_sid.window" 2>/dev/null)"
printf 'cfgrec=%s\n' "$(stage_config_dir_of "$ra_sid")"
printf 'record=%s\n' "$( [ -f "$RUN_DIR/$ra_sid.lease" ] && printf yes || printf no)"
printf 'live=%s\n' "$(ra_live "$ra_sid")"
printf 'docsize=%s\n' "$(cat "$RUN_DIR/$ra_sid.docsize" 2>/dev/null)"
printf 'attempt=%s\n' "$(cat "$RUN_DIR/$ra_sid.attempt" 2>/dev/null)"
ra_costs() {
  if [ -f "$(run_pace_root)/costs/samples.jsonl" ]; then
    jq -s --arg l "$1" '[.[] | select(.lineage == $l)] | length' "$(run_pace_root)/costs/samples.jsonl"
  else
    printf '0'
  fi
}
if [ "$rc" = "0" ]; then
  stage_collect "$ra_sid"
  # RA_COST 가 있으면 다시 붙은 파견처럼 시도 로그 둘을 둔다. `1` 이 아니면 그 값을
  # 창 기록의 넷째 줄(계정)로 바꿔 쓴다.
  if [ -n "${RA_COST:-}" ]; then
    for n in 1 2; do
      printf '{"type":"assistant","timestamp":"%s"}\n{"type":"result","duration_ms":1000}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RUN_DIR/log/$ra_sid#$n.json"
    done
    if [ "$RA_COST" != "1" ]; then
      { sed -n '1,3p' "$RUN_DIR/$ra_sid.window"; printf '%s\n' "$RA_COST"; } > "$RUN_DIR/$ra_sid.window.t"
      mv -f "$RUN_DIR/$ra_sid.window.t" "$RUN_DIR/$ra_sid.window"
    fi
  fi
  spawn_lease_release "$ra_sid"
  printf 'after=%s\n' "$(ra_live "$ra_sid")"
  printf 'record2=%s\n' "$( [ -f "$RUN_DIR/$ra_sid.lease" ] && printf yes || printf no)"
  printf 'costs=%s\n' "$(ra_costs "$ra_sid")"
  spawn_lease_release "$ra_sid"
  printf 'costs2=%s\n' "$(ra_costs "$ra_sid")"
fi
RAEOF
ra_spawn() {  # ra_spawn <stage-id> — probe 출력 전체
  env -u CC_PIPELINE_SHIFT_ID -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$RA/home" \
    RUN_PACE_ROOT="$RA/pace" RA_CFG_OUT="$RA/cfg-out" \
    bash "$RA/probe.sh" "$RA/orch/run.sh" "$RA" "$1" 2>/dev/null
}
ra_get() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }
printf '# 원장 픽스처\n\n## 실행 ra-run\n\n' > "$RA/ledger.md"
printf '1\n' > "$RA/run/routing-guard"
ra_inv enabled "$RA/run/inventory.json"

# 계정 부여 — 창 넷째 줄, 시도의 설정 디렉터리 기록, 임대 기록, 살아 있는 임대,
# 래퍼 환경, `stage-lease` 행, 종단 뒤 반납.
ra_out=$(ra_spawn "S4:segA:1")
check "라우팅된 런의 기동이 성공한다" "$(ra_get "$ra_out" rc)" "0"
check "창 기록이 네 줄이고 넷째 줄이 부여 계정이다" "$(ra_get "$ra_out" window)" "4/ra1"
check "시도의 설정 디렉터리가 기록되고 드라이버 판독기가 그것을 읽는다" "$(ra_get "$ra_out" cfgrec)" "$RA/home/.claude-ra"
check "부여 난스가 반납용으로 기록된다" "$(ra_get "$ra_out" record)" "yes"
check "기동 직후 계보의 임대가 살아 있다" "$(ra_get "$ra_out" live)" "ra1"
check "래퍼가 부여된 디렉터리를 CLAUDE_CONFIG_DIR 로 받는다" "$(cat "$RA/cfg-out" 2>/dev/null)" "$RA/home/.claude-ra"
check "종단 반납 뒤 임대가 사라진다" "$(ra_get "$ra_out" after)" ""
check "반납이 끝나면 기록도 지워진다" "$(ra_get "$ra_out" record2)" "no"
case "$( { grep '^- `stage-lease`' "$RA/ledger.md" || true; } | tail -1)" in
  *"| 파견 id=S4:segA:1 | 계보=S4:segA:1 | 계정=ra1 | 레인=~/.claude-ra | "*"| 근거=first | "*)
    ok "드라이버 기동이 게이트의 행 빌더로 stage-lease 행을 쓴다" ;;
  *) bad "stage-lease 행" "$(tail -1 "$RA/ledger.md")" ;;
esac
rc=0; bash -c 'g="$1"; l="$2"; set --; CC_GATE_SOURCE_ONLY=1 . "$g" >/dev/null 2>&1; set +e
               unset CC_GATE_SOURCE_ONLY; LEDGER="$l"; RUN_DIR="${l%/*}"; RUN_ID=ra-run; gate_chain_verify' \
  _ "$RA/orch/gate.sh" "$RA/ledger.md" >/dev/null 2>&1 || rc=$?
check "드라이버가 쓴 stage-lease 행이 원장 사슬을 끊지 않는다" "$rc" "0"
check "구간 없는 로그의 파견은 비용 표본을 남기지 않는다" "$(ra_get "$ra_out" costs)" "0"

# 비용 표본 — 반납 뒤 그 파견의 시도 로그마다 한 줄. 두 번째 반납은 기록이 없어
# 일찍 돌아가고, 같은 로그 이름은 저장소가 바꿔 쓰므로 줄이 늘지 않는다.
ra_out=$(RA_COST=1 ra_spawn "S4:segK:1")
check "다시 붙은 파견의 로그 둘이 표본 두 줄이 된다" "$(ra_get "$ra_out" costs)" "2"
check "같은 파견의 반복 반납 뒤에도 두 줄이다" "$(ra_get "$ra_out" costs2)" "2"
check "드라이버 표본의 부류·계정·로그 이름은 그 파견의 것이다" \
  "$(jq -sr '[.[] | select(.lineage == "S4:segK:1") | "\(.kind) \(.account) \(.run_id) \(.log)"] | sort | join(",")' \
       "$RA/pace/costs/samples.jsonl" 2>/dev/null)" \
  "implement ra1 ra-run S4:segK:1#1.json,implement ra1 ra-run S4:segK:1#2.json"
ra_out=$(RA_COST='(미상)' ra_spawn "S4:segL:1")
check "계정이 (미상) 인 파견은 비용 표본을 남기지 않는다" "$(ra_get "$ra_out" after)/$(ra_get "$ra_out" costs)" "/0"
ra_out=$(RA_COST=- ra_spawn "S4:segM:1")
check "계정이 - 인 파견은 비용 표본을 남기지 않는다" "$(ra_get "$ra_out" after)/$(ra_get "$ra_out" costs)" "/0"

# 부여 뒤 이른 반환(설정 파일 없음 78)은 이 기동이 만든 임대를 돌려준다.
mv "$RA/run/settings/implement.json" "$RA/run/settings/implement.json.off"
ra_out=$(ra_spawn "S4:segC:1")
check "설정이 없으면 78 이다" "$(ra_get "$ra_out" rc)" "78"
check "그 이른 반환은 발행한 임대를 반납한다" "$(ra_get "$ra_out" live)/$(ra_get "$ra_out" record)" "/no"
mv "$RA/run/settings/implement.json.off" "$RA/run/settings/implement.json"

# PARK 와 가드 어긋남은 그 스테이지만 park 할 코드로 돌아오고 아무것도 띄우지 않는다.
ra_inv disabled "$RA/run/inventory.json"
ra_out=$(ra_spawn "S4:segP:1")
check "라우터 PARK 는 park 코드 79 다" "$(ra_get "$ra_out" rc)" "79"
case "$(ra_get "$ra_out" reason)" in
  *"라우터 판정 PARK no-enabled-account"*) ok "PARK 사유가 라우터 판정을 싣는다" ;;
  *) bad "PARK 사유" "$(ra_get "$ra_out" reason)" ;;
esac
check "PARK 는 창 기록도 pid 도 남기지 않는다" \
  "$(ra_get "$ra_out" window)/$( [ -e "$RA/run/S4:segP:1.pid" ] && printf pid || printf -- -)" "0//-"
ra_inv enabled "$RA/run/inventory.json"
printf '0\n' > "$RA/run/routing-guard"
ra_out=$(ra_spawn "S4:segQ:1")
check "가드 기록이 다르면 park 코드 79 다" "$(ra_get "$ra_out" rc)" "79"
check "그 사유가 어긋남을 말한다" "$(ra_get "$ra_out" reason)" "라우팅 가드 어긋남 — 런 기록 0, 스냅숏 정규 파일"
check "가드 어긋남은 임대를 묻지도 않는다" "$(ra_get "$ra_out" live)/$(ra_get "$ra_out" record)" "/no"
printf '1\n' > "$RA/run/routing-guard"

# 설계 문서 크기 — 구현 파견은 문턱(구현 305000) 이상인 문서로 띄우지 않는다. 시도를
# 핀하고, 중단 기록과 그 시도의 `stage-result` 행(`차단=파견 전`, `종단 부류=의도된
# park`)을 쓰고, park 코드로 돌아와 호출자가 park 행을 쓰게 한다. 임대도 창 기록도 없다.
# 문턱 아래 문서는 띄우고, 그 파견의 `<바이트>/<문턱>` 을 `.docsize` 로 남긴다.
ra_big="$RA/doc-big.md"; ra_small="$RA/doc-small.md"
awk 'BEGIN { l = sprintf("%0199d", 0); for (i = 0; i < 1650; i++) print l }' > "$ra_big"
awk 'BEGIN { l = sprintf("%0199d", 0); for (i = 0; i < 10; i++) print l }' > "$ra_small"
ra_out=$(RA_DOC="$ra_big" ra_spawn "S4:segZ:1")
check "문턱 이상 문서의 구현 파견은 park 코드 79 다" "$(ra_get "$ra_out" rc)" "79"
case "$(ra_get "$ra_out" reason)" in
  "파견 전 / 문서 크기 초과 — 설계 문서 330000 바이트가 문턱 305000 이상이라 띄우지 않았다") ok "크기 차단 사유가 바이트와 문턱을 싣는다" ;;
  *) bad "크기 차단 사유" "$(ra_get "$ra_out" reason)" ;;
esac
check "크기 차단은 시도를 핀하고 그 시도의 중단 기록을 쓴다" \
  "$(ra_get "$ra_out" attempt)|$(sed -n 's/^\*\*스텝\*\*: //p' "$RA/run/halt/S4:segZ:1#1.md" 2>/dev/null)|$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$RA/run/halt/S4:segZ:1#1.md" 2>/dev/null)" \
  "1|파견 전 / 문서 크기 초과|(없음)"
ra_row=$( { grep -F -e '- `stage-result` |' "$RA/ledger.md" || true; } | { grep -F '| 파견 id=S4:segZ:1 |' || true; } | tail -1)
check "크기 차단은 의도된 park 의 stage-result 행 하나를 쓴다" \
  "$(printf '%s' "$ra_row" | grep -c -F -e '| 차단=파견 전 |' || true)|$(printf '%s' "$ra_row" | grep -c -F -e '| 종단 부류=의도된 park' || true)|$(printf '%s' "$ra_row" | grep -c -F -e '| 문서 크기=330000/305000 |' || true)|$(printf '%s' "$ra_row" | grep -c -F -e '| 실행 버전=1 |' || true)" \
  "1|1|1|1"
check "크기 차단은 임대도 창 기록도 남기지 않는다" \
  "$(ra_get "$ra_out" live)/$(ra_get "$ra_out" record)/$(ra_get "$ra_out" window)" "/no/0/"
ra_out=$(RA_DOC="$ra_small" ra_spawn "S4:segY:1")
check "문턱 아래 문서의 구현 파견은 띄우고 그 크기를 남긴다" \
  "$(ra_get "$ra_out" rc)/$(ra_get "$ra_out" docsize)" "0/2000/305000"
ra_out=$(RA_DOC="$ra_big" ra_spawn "S5:segX:1")
check "크기 표 밖의 단계(리뷰)는 문서 크기로 막지 않는다" "$(ra_get "$ra_out" rc)/$(ra_get "$ra_out" docsize)" "78/"

# 드라이버의 WAIT 는 파킹하지 않고 이 프로세스에서 기다린다. 다른 런의 대기 항목이
# 그 계정 그룹의 자리를 채우고(보유자는 이 시험이 살려 둔다), 감시자 임계 기록을
# 살아 있는 필자와 함께 2 초로 심어 덩어리를 1 초로 만든다. 막던 보유자가 끝나면
# 다음 재질의가 부여를 받는다.
wait_holder & RA_WRITER=$!
wait_holder & RA_BLOCK=$!
printf '2\n%s\n%s\n' "$RA_WRITER" "$( . "$script_dir/liveness.sh"; cc_proc_fingerprint "$RA_WRITER" )" > "$RA/run/watch.stall"
RUN_PACE_ROOT="$RA/pace" bash "$RA/orch/route.sh" lease-wait-put --table "$RA/pace/leases" --now "$(date +%s)" \
  --run-id OTHER --lineage B:X#1 --account ra1 --config-dir "$RA/home/.claude-ra" --holder "$RA_BLOCK" >/dev/null 2>&1
ra_waits() { { grep -F '`stage-wait`' "$RA/ledger.md" || true; } | { grep -cF '계보=S4:segW:1 ' || true; }; }
ra_spawn "S4:segW:1" > "$RA/wait.out" &
ra_wpid=$!
wait_until test -f "$RA/run/segW.waiting"
check "드라이버의 WAIT 는 세그먼트 키의 대기 표지를 남긴다" "$( [ -f "$RA/run/segW.waiting" ] && printf yes || printf no)" "yes"
check "그 표지의 기록자는 드라이버다" "$(sed -n 's/^기록자=//p' "$RA/run/segW.waiting" 2>/dev/null)" "드라이버"
ra_holder=$(sed -n 's/^보유자=//p' "$RA/run/segW.waiting" 2>/dev/null)
check "표지의 보유자는 살아 있는 기다리는 프로세스다" \
  "$( ( . "$script_dir/liveness.sh"; cc_holder_is_live "$ra_holder" "$(sed -n 's/^지문=//p' "$RA/run/segW.waiting")" ) && printf live || printf dead)" "live"
check "기다리는 동안 창 기록이 없다" "$( [ -e "$RA/run/S4:segW:1.window" ] && printf yes || printf no)" "no"
ra_waits_two() { [ "$(ra_waits)" -ge 2 ]; }
wait_until ra_waits_two
check "대기 중에는 덩어리마다 stage-wait 행이 쌓인다" "$( [ "$(ra_waits)" -ge 2 ] && printf yes || printf no)" "yes"
case "$( { grep -F '`stage-wait`' "$RA/ledger.md" || true; } | { grep -F '계보=S4:segW:1 ' || true; } | tail -1)" in
  *"| 호스트=- | 기록 시각=20"*"Z | "*) ok "대기 행은 호스트 칸과 자기 기록 시각을 싣는다" ;;
  *) bad "stage-wait 행의 새 두 칸" "$( { grep -F '`stage-wait`' "$RA/ledger.md" || true; } | tail -1)" ;;
esac
kill -TERM "$RA_BLOCK" 2>/dev/null; wait "$RA_BLOCK" 2>/dev/null || true
wait "$ra_wpid" 2>/dev/null || true
ra_out=$(cat "$RA/wait.out")
check "막던 대기자가 사라지면 드라이버가 부여를 받아 기동한다" "$(ra_get "$ra_out" rc)/$(ra_get "$ra_out" window)" "0/4/ra1"
check "기동 뒤 대기 표지가 남지 않는다" "$( [ -e "$RA/run/segW.waiting" ] && printf yes || printf no)" "no"
check "대기는 파킹 행을 쓰지 않는다" "$( { grep -F '`blocked`' "$RA/ledger.md" || true; } | { grep -cF 'S4:segW:1' || true; })" "0"
kill -TERM "$RA_WRITER" 2>/dev/null; wait "$RA_WRITER" 2>/dev/null || true
rm -f "$RA/run/watch.stall"

# 드라이버 반납 실패의 재시도 — 반납이 0 이 아니게 끝나면 기록과 `.lease-retry`
# 표지가 남고, 다음 라우터 질의 직전(`spawn_route_grant`)과 대기 루프의 재질의
# 직전, 계보 끝에서 다시 내놓아 0 이면 둘 다 사라진다. 표지 없는 기록은 그대로다.
# 반납은 `LR_FAIL` 파일이 있는 동안 rc 3 으로 덮는다.
LR="$WORK/lease-retry"; rm -rf "$LR"; mkdir -p "$LR/run"
cat > "$LR/probe.sh" <<'LREOF'
lr_drv="$1"; LR_ROOT="$2"; lr_case="$3"; set --
. "$lr_drv"
set +e
RUN_DIR="$LR_ROOT/run"; RUN_ID=lr-run
log() { :; }; warn() { :; }
run_routed() { return 0; }
stage_alive() { return 1; }
spawn_cost_samples() { :; }
route_lease_release() {
  printf '%s\n' "$3" >> "$LR_ROOT/calls"
  [ ! -f "$LR_ROOT/LR_FAIL" ] || return 3
  return 0
}
lr_state() {  # lr_state <did> — 기록/표지
  printf '%s/%s' "$( [ -f "$RUN_DIR/$1.lease" ] && printf rec || printf - )" \
    "$( [ -f "$RUN_DIR/$1.lease-retry" ] && printf mark || printf - )"
}
lr_note() { printf '%s\nN-%s\n' "$1" "$1" > "$RUN_DIR/$1.lease"; }
case "$lr_case" in
  release)
    lr_note S4:a:1; : > "$LR_ROOT/LR_FAIL"
    spawn_lease_release S4:a:1; printf 'fail=%s\n' "$(lr_state S4:a:1)"
    lr_note S4:b:1
    rm -f "$LR_ROOT/LR_FAIL"
    spawn_lease_retry_sweep
    printf 'swept=%s\n' "$(lr_state S4:a:1)"
    printf 'untouched=%s\n' "$(lr_state S4:b:1)"
    printf 'calls=%s\n' "$(tr '\n' ',' < "$LR_ROOT/calls")" ;;
  drop)
    lr_note S4:c:1; : > "$LR_ROOT/LR_FAIL"
    spawn_lease_drop S4:c:1 1; printf 'fail=%s\n' "$(lr_state S4:c:1)"
    spawn_lease_retry_sweep; printf 'still=%s\n' "$(lr_state S4:c:1)"
    rm -f "$LR_ROOT/LR_FAIL"
    spawn_lineage_release S4:z:1; printf 'swept=%s\n' "$(lr_state S4:c:1)" ;;
  grant)
    lr_note S4:d:1; : > "$LR_ROOT/LR_FAIL"
    spawn_lease_release S4:d:1; rm -f "$LR_ROOT/LR_FAIL"
    route_lineage_of() { printf '%s' "$1"; }
    stage_kind_of() { printf implement; }
    spawn_route_request() { printf '{}'; }
    route_lease_of() { return 1; }
    route_resolve() { printf 'resolve=%s\n' "$(lr_state S4:d:1)" >> "$LR_ROOT/seen"; printf '{"verdict":"PARK"}'; }
    wait_router_why() { printf why; }
    spawn_route_grant S4:e:1 >/dev/null 2>&1
    cat "$LR_ROOT/seen" ;;
  run-end)
    lr_note S4:f:1; : > "$RUN_DIR/S4:f:1.lease-retry"
    route_lease_release_run() { return 0; }
    spawn_lease_release_run
    printf 'end=%s\n' "$(lr_state S4:f:1)" ;;
esac
LREOF
lr_run() {  # lr_run <case>
  rm -rf "$LR/run" "$LR/calls" "$LR/seen" "$LR/LR_FAIL"; mkdir -p "$LR/run"
  bash "$LR/probe.sh" "$DRIVER" "$LR" "$1" 2>/dev/null
}
lr_out=$(lr_run release)
check "반납이 실패하면 기록과 재시도 표지가 남는다" "$(ra_get "$lr_out" fail)" "rec/mark"
check "다음 쓸기에서 반납이 0 이면 기록과 표지가 함께 사라진다" "$(ra_get "$lr_out" swept)" "-/-"
check "표지 없는 기록은 쓸기가 건드리지 않는다" "$(ra_get "$lr_out" untouched)/$(ra_get "$lr_out" calls)" "rec/-/S4:a:1,S4:a:1,"
lr_out=$(lr_run drop)
check "기동 전 반납이 실패하면 기록을 지우지 않고 표지를 쓴다" "$(ra_get "$lr_out" fail)" "rec/mark"
check "반납이 계속 실패하면 쓸기 뒤에도 둘 다 남는다" "$(ra_get "$lr_out" still)" "rec/mark"
check "계보 끝의 반납이 남은 표지의 임대를 다시 내놓는다" "$(ra_get "$lr_out" swept)" "-/-"
check "라우터 질의 직전에 실패한 반납을 다시 내놓는다" "$(lr_run grant)" "resolve=-/-"
check "런 끝 회수는 남은 표지도 지운다" "$(ra_get "$(lr_run run-end)" end)" "-/-"
if [ "$( { sed -n '/^stage_wait_loop()/,/^}/p' "$DRIVER" || true; } | { grep -c -F 'spawn_lease_retry_sweep' || true; } )" != "0" ]; then
  ok "대기 루프는 재질의 직전에 반납 재시도를 쓴다"
else
  bad "대기 루프 반납 재시도" "stage_wait_loop 에 spawn_lease_retry_sweep 이 없다"
fi

# 대기 중 호스트 보류 WAIT(그룹 없는 `host-saturated`)로 바뀐 대기자는 자기 그룹 FIFO
# 대기 항목을 내린다 — 남기면 같은 그룹의 새 요청이 보류 내내 fifo-yield 로 양보한다.
# 다른 그룹 없는 WAIT 는 항목을 두고, 다시 그룹을 단 WAIT 를 받았는데 표에 자기 항목이
# 없으면 다시 넣는다. 실제 임대 표로 확인하고, 대기 루프가 재질의의 호스트 보류 WAIT
# 다음 질의 전에 이미 항목을 내렸는지도 본다.
cat > "$RA/hf.sh" <<'HFEOF'
hf_drv="$1"; RA_ROOT="$2"; set --
. "$hf_drv"
set +e
RUN_DIR="$RA_ROOT/run"; ORCH_DIR="$RA_ROOT/orch"; RUN_ID=hf-run; DOC_KEY=ra; LEDGER="$RA_ROOT/ledger.md"
GRANT=""; MANIFEST=""
log() { :; }; warn() { :; }
T="$(run_pace_root)/leases"
hf_kind() { route_lease_of "$T" "$RUN_ID" "$1" 2>/dev/null | jq -r '.kind // empty' 2>/dev/null; }
hf_nonce() { sed -n 's/^논스=//p' "$1" 2>/dev/null; }
hf_put() {  # hf_put <lineage> <marker>
  local rec n
  rec=$(route_lease_wait_put --table "$T" --now "$(now_epoch)" --run-id "$RUN_ID" --lineage "$1" \
          --group acct:ra1 --inventory "$RUN_DIR/inventory.json" --holder "$$" 2>/dev/null)
  n=$(printf '%s' "$rec" | jq -r '.nonce // "-"')
  wait_marker_write "$2" "보유자=$$" "지문=$(cc_proc_fingerprint "$$")" "기록자=드라이버" "계보=$1" \
    "그룹=acct:ra1" "까지=-" "갱신=$(now_epoch)" "종류=implement" "논스=$n" "예비=[]"
}
m="$RUN_DIR/hfA.waiting"
hf_put HF:a "$m"
n0=$(hf_nonce "$m")
printf 'start=%s/%s\n' "$(hf_kind HF:a)" "$( [ "$n0" != "-" ] && [ -n "$n0" ] && printf nonce || printf none)"
wait_fifo_follow "$m" HF:a "$$" "-" lease-lock-busy
printf 'busy=%s/%s\n' "$(hf_kind HF:a)" "$( [ "$(hf_nonce "$m")" = "$n0" ] && printf same || printf changed)"
wait_fifo_follow "$m" HF:a "$$" acct:ra1 no-room
printf 'kept=%s\n' "$( [ "$(hf_nonce "$m")" = "$n0" ] && printf same || printf changed)"
wait_fifo_follow "$m" HF:a "$$" "-" host-saturated
printf 'hold=%s/%s\n' "$(hf_kind HF:a)" "$(hf_nonce "$m")"
wait_fifo_follow "$m" HF:a "$$" "-" host-saturated
printf 'hold2=%s/%s\n' "$(hf_kind HF:a)" "$(hf_nonce "$m")"
wait_fifo_follow "$m" HF:a "$$" acct:ra1 no-room
n1=$(hf_nonce "$m")
printf 'back=%s/%s\n' "$(hf_kind HF:a)" \
  "$( [ "$n1" = "$(route_lease_of "$T" "$RUN_ID" HF:a | jq -r '.nonce')" ] && [ "$n1" != "$n0" ] && printf fresh || printf "stale:$n1")"
# 항목은 내려갔는데 표지가 옛 논스를 지닌 채 남은 경우에도 표가 기준이라 다시 넣는다.
route_lease_wait_drop "$T" "$RUN_ID" HF:a "$n1" >/dev/null 2>&1
wait_fifo_follow "$m" HF:a "$$" acct:ra1 no-room
n2=$(hf_nonce "$m")
printf 'stale=%s/%s\n' "$(hf_kind HF:a)" "$( [ -n "$n2" ] && [ "$n2" != "$n1" ] && printf fresh || printf "same:$n2")"
wait_drop "$m"
printf 'dropped=%s\n' "$(hf_kind HF:a)"

# 다시 넣는 갈래의 스테이지 종류. 여섯째 인자의 종류를 `--kind` 로 넘기고, 여섯째
# 인자 없이는 종류 없는 항목이다. 항목이 표에 있으면 넣지 않으므로 종류도 그대로다.
hf_sk() { route_lease_of "$T" "$RUN_ID" "$1" 2>/dev/null | jq -r 'if has("stage_kind") then (.stage_kind // "null") else "absent" end' 2>/dev/null; }
m="$RUN_DIR/hfK.waiting"
hf_put HF:k "$m"
route_lease_wait_drop "$T" "$RUN_ID" HF:k "$(hf_nonce "$m")" >/dev/null 2>&1
wait_fifo_follow "$m" HF:k "$$" acct:ra1 no-room
printf 'kind5=%s/%s\n' "$(hf_kind HF:k)" "$(hf_sk HF:k)"
route_lease_wait_drop "$T" "$RUN_ID" HF:k "$(hf_nonce "$m")" >/dev/null 2>&1
wait_fifo_follow "$m" HF:k "$$" acct:ra1 no-room implement
printf 'kind6=%s/%s\n' "$(hf_kind HF:k)" "$(hf_sk HF:k)"
wait_fifo_follow "$m" HF:k "$$" acct:ra1 no-room review
printf 'kindkept=%s\n' "$(hf_sk HF:k)"
route_lease_wait_drop "$T" "$RUN_ID" HF:k "$(hf_nonce "$m")" >/dev/null 2>&1
wait_fifo_follow "$m" HF:k "$$" acct:ra1 no-room ""
printf 'kindempty=%s\n' "$(hf_sk HF:k)"
wait_drop "$m"

# 급한 WAIT(일곱째 인자 1)는 급함 표지가 없는 살아 있는 항목을 같은 키로 다시 써
# 순번(seq)을 지키며 급함을 달고, 표지는 새 논스를 받는다. 이미 급한 항목은 그대로다.
hf_urg() { route_lease_of "$T" "$RUN_ID" "$1" 2>/dev/null | jq -r '"\(.urgent // false)"' 2>/dev/null; }
hf_seq() { route_lease_of "$T" "$RUN_ID" "$1" 2>/dev/null | jq -r '.seq // "-"' 2>/dev/null; }
m="$RUN_DIR/hfU.waiting"
hf_put HF:u "$m"
u_s0=$(hf_seq HF:u); u_n0=$(hf_nonce "$m"); u_f0=$(hf_urg HF:u)
wait_fifo_follow "$m" HF:u "$$" acct:ra1 no-room implement 1
u_n1=$(hf_nonce "$m")
printf 'urgput=%s/%s/%s/%s\n' "$u_f0" "$(hf_urg HF:u)" \
  "$( [ "$(hf_seq HF:u)" = "$u_s0" ] && [ "$u_s0" != "-" ] && printf seq-kept || printf "seq-moved:$u_s0")" \
  "$( [ "$u_n1" != "$u_n0" ] && [ "$u_n1" = "$(route_lease_of "$T" "$RUN_ID" HF:u | jq -r '.nonce')" ] && printf fresh || printf stale)"
wait_fifo_follow "$m" HF:u "$$" acct:ra1 no-room implement 1
printf 'urgkept=%s\n' "$( [ "$(hf_nonce "$m")" = "$u_n1" ] && printf same || printf changed)"
wait_fifo_follow "$m" HF:u "$$" acct:ra1 no-room implement
printf 'urgplain=%s/%s\n' "$(hf_urg HF:u)" "$( [ "$(hf_nonce "$m")" = "$u_n1" ] && printf same || printf changed)"
wait_drop "$m"

# 대기 루프 — 첫 재질의는 그룹 없는 `host-saturated` WAIT, 다음 재질의는 GRANT. 두 번째
# 질의 때 이 계보의 항목이 이미 없어야 한다.
printf '2\n%s\n%s\n' "$$" "$(cc_proc_fingerprint "$$")" > "$RUN_DIR/watch.stall"
m="$RUN_DIR/hfB.waiting"
hf_put HF:b "$m"
route_resolve() {
  local c
  c=$(cat "$RA_ROOT/hf.calls" 2>/dev/null || printf 0); c=$((c + 1)); printf '%s\n' "$c" > "$RA_ROOT/hf.calls"
  if [ "$c" = "1" ]; then
    printf '{"verdict":"WAIT","group":null,"account":null,"until_epoch":null,"reason":"host-saturated","cost":null}'
  else
    printf 'at2=%s\n' "$(hf_kind HF:b)" >> "$RA_ROOT/hf.seen"
    printf '{"verdict":"GRANT","nonce":null}'
  fi
}
hf_hb() { :; }; hf_dl() { :; }; hf_stop() { printf 'stop=%s\n' "$1" >> "$RA_ROOT/hf.seen"; }
rc=0
stage_wait_loop hfB implement "$m" first "" hf_hb hf_dl hf_stop || rc=$?
printf 'loop=%s\n' "$rc"
cat "$RA_ROOT/hf.seen" 2>/dev/null
wait_drop "$m"

# 대기 루프는 자기 스테이지 종류를 다시 넣는 항목에 싣는다 — 항목 없는 대기자가 그룹을
# 단 WAIT 를 받은 다음 질의 때 그 계보의 항목이 review 종류다.
m="$RUN_DIR/hfC.waiting"
wait_marker_write "$m" "보유자=$$" "지문=$(cc_proc_fingerprint "$$")" "기록자=드라이버" "계보=HF:c" \
  "그룹=acct:ra1" "까지=-" "갱신=$(now_epoch)" "종류=review" "논스=-" "예비=[]"
route_resolve() {
  local c
  c=$(cat "$RA_ROOT/hfc.calls" 2>/dev/null || printf 0); c=$((c + 1)); printf '%s\n' "$c" > "$RA_ROOT/hfc.calls"
  if [ "$c" = "1" ]; then
    printf '{"verdict":"WAIT","group":"acct:ra1","account":null,"until_epoch":null,"reason":"no-room","cost":null}'
  else
    printf 'loopkind=%s\n' "$(hf_sk HF:c)" >> "$RA_ROOT/hf.seen"
    printf '{"verdict":"GRANT","nonce":null}'
  fi
}
rc=0
stage_wait_loop hfC review "$m" first "" hf_hb hf_dl hf_stop || rc=$?
printf 'loopc=%s\n' "$rc"
grep '^loopkind=' "$RA_ROOT/hf.seen" 2>/dev/null
wait_drop "$m"

# 드라이버의 첫 대기 넣기는 자기 스테이지 종류를 싣는다. 승인을 받으면 루프가 항목을
# 지우므로, 항목은 루프의 첫 질의 때 읽는다.
run_gate_call() { return 0; }
route_resolve() {
  printf 'spawnkind=%s/%s\n' "$(hf_kind HF:d)" "$(hf_sk HF:d)" >> "$RA_ROOT/hfd.seen"
  printf '{"verdict":"GRANT","nonce":null}'
}
SPAWN_LINEAGE=HF:d
spawn_route_wait hfD implement first "" '{"verdict":"WAIT","group":"acct:ra1","account":null,"until_epoch":null,"reason":"no-room","cost":null}' >/dev/null 2>&1
head -n 1 "$RA_ROOT/hfd.seen" 2>/dev/null
wait_drop "$RUN_DIR/$(spawn_wait_key hfD).waiting"
rm -f "$RUN_DIR/watch.stall"
HFEOF
rm -f "$RA/hf.calls" "$RA/hfc.calls" "$RA/hf.seen" "$RA/hfd.seen"
hf_out=$(env -u CC_PIPELINE_SHIFT_ID -u CLAUDE_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$RA/home" \
  RUN_PACE_ROOT="$RA/pace" bash "$RA/hf.sh" "$RA/orch/run.sh" "$RA" 2>/dev/null)
check "그룹 대기자는 FIFO 항목과 그 논스를 지닌다" "$(ra_get "$hf_out" start)" "wait/nonce"
check "호스트 보류가 아닌 그룹 없는 WAIT(잠금 경합)는 FIFO 항목을 그대로 둔다" "$(ra_get "$hf_out" busy)" "wait/same"
check "항목이 있는 그룹 대기자는 그룹 WAIT 에서 항목을 다시 넣지 않는다" "$(ra_get "$hf_out" kept)" "same"
check "호스트 보류 WAIT 를 받으면 자기 FIFO 항목을 내리고 표지 논스를 비운다" "$(ra_get "$hf_out" hold)" "/-"
check "이어지는 호스트 보류 WAIT 는 아무것도 바꾸지 않는다" "$(ra_get "$hf_out" hold2)" "/-"
check "다시 그룹을 단 WAIT 를 받으면 새 논스로 항목을 다시 넣는다" "$(ra_get "$hf_out" back)" "wait/fresh"
check "표지가 옛 논스를 지녀도 표에 항목이 없으면 다시 넣는다" "$(ra_get "$hf_out" stale)" "wait/fresh"
check "대기를 내리면 다시 넣은 항목도 사라진다" "$(ra_get "$hf_out" dropped)" ""
check "대기 루프는 그룹 없는 WAIT 다음 질의 전에 FIFO 항목을 이미 내렸다" \
  "$(ra_get "$hf_out" at2)/$(ra_get "$hf_out" loop)/$(ra_get "$hf_out" stop)" "/0/"
check "wait_fifo_follow 는 여섯째 인자 없이 다시 넣으면 종류 없는 항목을 쓴다" "$(ra_get "$hf_out" kind5)" "wait/null"
check "wait_fifo_follow 는 다시 넣는 항목에 여섯째 인자의 종류를 싣는다" "$(ra_get "$hf_out" kind6)" "wait/implement"
check "wait_fifo_follow 는 항목이 표에 있으면 종류도 그대로 둔다" "$(ra_get "$hf_out" kindkept)" "implement"
check "wait_fifo_follow 의 빈 여섯째 인자는 종류 없는 항목이다" "$(ra_get "$hf_out" kindempty)" "null"
check "급한 WAIT 는 급함 없는 살아 있는 항목을 순번 그대로 급함을 달아 다시 쓴다" \
  "$(ra_get "$hf_out" urgput)" "false/true/seq-kept/fresh"
check "이미 급한 항목은 급한 WAIT 에서 다시 쓰지 않는다" "$(ra_get "$hf_out" urgkept)" "same"
check "급함 없는 WAIT 는 급한 항목을 내리거나 바꾸지 않는다" "$(ra_get "$hf_out" urgplain)" "true/same"
check "대기 루프는 다시 넣는 항목에 자기 스테이지 종류를 싣는다" \
  "$(ra_get "$hf_out" loopkind)/$(ra_get "$hf_out" loopc)" "review/0"
check "spawn_route_wait 는 첫 대기 항목에 자기 스테이지 종류를 싣는다" "$(ra_get "$hf_out" spawnkind)" "wait/implement"

# 런 끝 `파견 대기` 줄 — 계보마다 연속 stage-wait 묶음을 건수로, 같은 계보 이웃
# 행의 `기록 시각` 차이를 앞 행의 부류에 더해 분으로 내린다. 세지 않는 근거의 행은
# 묶음을 끊지도 들지도 않고, stage-lease 가 묶음을 끝낸다.
DW="$WORK/dispatch-wait"; rm -rf "$DW"; mkdir -p "$DW"
dw_row() {  # dw_row <계열> <계보> <근거> <기록 시각>
  if [ "$1" = "stage-lease" ]; then
    printf -- '- `stage-lease` | 파견 id=%s | 계보=%s | 근거=first | prev=x\n' "$2" "$2"
  else
    printf -- '- `stage-wait` | 계보=%s | 근거=%s | 기록 시각=%s | prev=x\n' "$2" "$3" "$4"
  fi
}
dw_sum() {  # dw_sum <원장> — 그 원장의 run_dispatch_wait_summary
  bash -c 'd="$1"; l="$2"; set --; . "$d"; set +e; LEDGER="$l"; RUN_ID=dw-run; LEDGER_SCOPE=블록
           run_dispatch_wait_summary' _ "$DRIVER" "$1" 2>/dev/null
}
{
  printf '# 원장\n\n## 실행 dw-run\n\n'
  dw_row stage-wait L1 host-saturated 2026-11-14T00:00:00Z
  dw_row stage-wait L2 no-room 2026-11-14T00:00:30Z
  dw_row stage-wait L1 host-saturated 2026-11-14T00:02:00Z
  dw_row stage-wait L1 router-stop 2026-11-14T00:02:30Z
  dw_row stage-wait L1 group-exhausted 2026-11-14T00:03:30Z
  dw_row stage-wait L2 resume-bound-full 2026-11-14T00:05:30Z
  dw_row stage-lease L1
  dw_row stage-wait L1 host-saturated 2026-11-14T00:10:00Z
  dw_row stage-lease L2
} > "$DW/mixed.md"
check "파견 대기는 부류별 건수와 내린 분을 싣는다" "$(dw_sum "$DW/mixed.md")" "호스트 2건 3분 이상 · 계정 2건 5분 이상"
{
  printf '# 원장\n\n## 실행 dw-run\n\n'
  dw_row stage-wait L1 host-saturated 2026-11-14T00:00:00Z
  dw_row stage-wait L1 host-saturated 2026-11-14T00:00:50Z
} > "$DW/host.md"
check "0 건 부류의 조각은 빠지고 1 분이 안 되면 0 분이다" "$(dw_sum "$DW/host.md")" "호스트 1건 0분 이상"
{
  printf '# 원장\n\n## 실행 dw-run\n\n'
  dw_row stage-wait L1 router-stop 2026-11-14T00:00:00Z
  dw_row stage-lease L1
} > "$DW/none.md"
check "센 행이 없으면 값이 비어 줄을 쓰지 않는다" "$(dw_sum "$DW/none.md")" ""
# 이관 고정의 차용 대기 `pinned-borrowed` 는 계정 부류다.
{
  printf '# 원장\n\n## 실행 dw-run\n\n'
  dw_row stage-wait L1 pinned-borrowed 2026-11-14T00:00:00Z
  dw_row stage-wait L1 pinned-borrowed 2026-11-14T00:02:00Z
  dw_row stage-lease L1
} > "$DW/borrow.md"
check "파견 대기는 pinned-borrowed 를 계정 부류로 센다" "$(dw_sum "$DW/borrow.md")" "계정 1건 2분 이상"

# ---------------------------------------------------------------------------
# 34. 남은 일 이어받기 — 이전 런이 착지시킨 슬라이스는 다시 하지 않는다
#
# 같은 문서를 다시 킥오프한 런은 선언된 슬라이스를 전부 다시 계획한다. 이전 런이
# 착지시킨 슬라이스는 계획 때 게이트의 들여오기로 종단 행을 받아 `done.txt` 에
# 들어가고, 주 루프는 그것을 디스패치하지 않는다. 들인 행 뒤에 `계획됨` 행이 붙으면
# 그다음 런이 마지막 행을 미착지로 읽으므로, 세 고리 연쇄를 실제 게이트로 잰다 —
# 드라이버가 `run_gate_call` 의 자식 셸로 부르는 그 경로 그대로다.
# ---------------------------------------------------------------------------
#
# 30절은 끝에서 스파이로 덮었던 드라이버 함수를 `unset -f` 로 지운다 — 복원이
# 아니라 제거다. 이 절은 그 가운데 셋을 진짜로 불러야 하므로 드라이버 원문에서
# 정의를 다시 읽는다. 다시 소싱하면 첫 `readonly` 에서 죽는다.
eval "$(grep -E '^log\(\) ' "$DRIVER")"
for r34fn in ledger_row park; do
  eval "$(awk -v h="${r34fn}() {" 'index($0, h) == 1 { on = 1 } on { print } on && /^}/ { exit }' "$DRIVER")"
done
R34="$WORK/r34"; mkdir -p "$R34/ledgers" "$R34/doc"
r34_doc() {  # r34_doc <경로> <SA 의 절단점> — SA 와 SA 에 기대는 SB, 둘 다 홈 대상의 레포
  local id dep cut
  {
    printf '# 픽스처 설계\n\n**상태**: 동결됨\n\n## 구현 슬라이싱\n\n**슬라이스 수**: 2\n'
    for id in SA SB; do
      dep='없음'; cut="$2"
      [ "$id" = SB ] && { dep='SA'; cut='머지'; }
      printf '\n### 슬라이스 %s — 픽스처\n\n**스킬**: implement\n**레포**: Nharu/cc-cmds\n' "$id"
      printf '**선언 파일**: `%s.txt`\n**선행**: %s\n**절단점**: %s\n**리뷰 정책**: 선리뷰후머지\n' "$id" "$dep" "$cut"
    done
  } > "$1"
}
r34_last() {  # r34_last <원장> <id> — that id's last segment row
  { grep -E '^- `segment` ' "$1" 2>/dev/null || true; } | { grep -F "| id=$2 " || true; } | tail -1
}
r34_field() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^ *$2=//p" | sed 's/[[:space:]]*$//' | tail -1; }
r34_count() {  # r34_count <원장> <id> <상태> — that id's segment rows in that state
  { grep -E '^- `segment` ' "$1" 2>/dev/null || true; } | { grep -F "| id=$2 " || true; } \
    | { grep -F "| 상태=$3 " || true; } | grep -c . || true
}
R34DOC="$R34/doc/r34.md"; r34_doc "$R34DOC" 머지
R34KEY="${R34DOC#/}"
MF34="$R34/manifest.md"; write_manifest "$MF34" "" "" main "$R34KEY"
M34=$(cd "$MF_REPO" && git rev-parse refs/heads/main)

r34_ring() {  # r34_ring <런 id> [머지|실패] — one run of the document: its run row and its plan
  # `머지` then records SA merged by hand, with the identity fields and no
  # landing digest, so the later rings fall to the plan row; `실패` makes the
  # gate call fail outright, which must plan the slice rather than skip it.
  local rid="$1"
  mkdir -p "$R34/$rid"
  (
    MANIFEST="$MF34"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    RUN_ID="$rid"; RUN_DIR="$R34/$rid"; LEDGER="$R34/ledgers/$rid.md"; LEDGER_SCOPE=파일
    GRANT="$R34/grant.md"; DOC="$R34DOC"; DOC_KEY="$R34KEY"
    : > "$LEDGER"
    ledger_row 'run' "run-id=$rid" "시작=$(now_iso)" "설계 문서=$DOC_KEY"
    park() { printf '%s\n' "$*" >> "$RUN_DIR/parked"; }
    binding_digest() { printf x; }; whole_digest() { printf x; }; generation_now() { printf 1; }
    wt_path() { printf 'WT-%s' "$1"; }
    if [ "${2:-}" = "실패" ]; then run_gate_call() { return 9; }; fi
    # `R34_P0=1` makes the ring a `P0잔존` successor.
    if [ -n "${R34_P0:-}" ]; then manifest_provenance_field() { [ "$1" = 원인 ] && printf 'P0잔존'; }; fi
    plan_from_declaration "$DOC"
    printf '%s\n' "$?" > "$RUN_DIR/plan.rc"
    if [ "${2:-}" = "머지" ]; then
      ledger_row 'segment' "id=SA" "상태=머지됨" "브랜치=seg/$rid-SA" "PR=3" "레포=Nharu/cc-cmds" \
        "머지 커밋=$M34" "베이스 sha=$M34"
    fi
  ) >/dev/null 2>"$R34/$rid.err"
}
r34_done() { tr '\n' ' ' < "$R34/$1/done.txt" 2>/dev/null | sed 's/ $//'; }

r34_ring ring1 머지
check "34: 첫 고리는 들일 것이 없어 두 슬라이스를 계획하고 SA 를 머지한다" \
  "$(cat "$R34/ring1/plan.rc")/$(r34_done ring1)/$(r34_count "$R34/ledgers/ring1.md" SA 계획됨)/$(r34_field "$(r34_last "$R34/ledgers/ring1.md" SA)" '상태')" \
  "0//1/머지됨"
r34_ring ring2
r34_ring ring3
for r34 in ring2 ring3; do
  r34l="$R34/ledgers/$r34.md"
  r34a=$(r34_last "$r34l" SA)
  check "34: $r34 의 plan_from_declaration 은 착지한 SA 를 done.txt 에 다시 채운다" \
    "$(cat "$R34/$r34/plan.rc")/$(r34_done "$r34")" "0/SA"
  check "34: $r34 에서 SA 의 마지막 행은 들인 종단 행이고 계획 행이 없다" \
    "$(r34_field "$r34a" '상태')/$(r34_field "$r34a" '머지 커밋')/$(r34_count "$r34l" SA 계획됨)" "머지됨/$M34/0"
  check "34: $r34 이 들인 행의 출처 는 일을 한 첫 고리다" "$(r34_field "$r34a" '출처')" "ring1"
  check "34: $r34 의 SB 는 계획된다" "$(r34_count "$r34l" SB 계획됨)" "1"
done

# 같은 경로의 문서가 개정돼 SA 의 선언 파일이 늘었다 — 그 넓어진 범위는 어느 고리도
# 만들지 않았으므로 SA 는 들이지 않고 다시 계획한다. ring3 은 ring2 를, ring2 는
# ring1 을 출처로 들였으니 대조되는 계획 행은 출처를 따라간 ring1 의 것이다.
sed 's/^\*\*선언 파일\*\*: `SA.txt`$/**선언 파일**: `SA.txt`, `SA2.txt`/' "$R34DOC" > "$R34DOC.tmp" && mv "$R34DOC.tmp" "$R34DOC"
r34_ring ring4
case "$(cat "$R34/ring4/plan.rc")/$(r34_done ring4)/$(r34_count "$R34/ledgers/ring4.md" SA 계획됨)/$(cat "$R34/ring4.err")" in
  "0//1/"*"슬라이스 SA 착지는 들여오지 않습니다 — 슬라이스 선언 불일치(선언 파일 집합)"*)
    ok "34: 선언 파일을 고친 문서로 다시 킥오프한 고리는 SA 를 들이지 않고 다시 계획한다" ;;
  *) bad "34: 개정 선언 재킥오프" "rc=$(cat "$R34/ring4/plan.rc") done=$(r34_done ring4) err=$(tr '\n' ' ' < "$R34/ring4.err")" ;;
esac
# 같은 개정 문서라도 P0 잔존 후속 런은 다시 계획하지 않고 멈춘다 — 머지된 일이 다르게
# 선언된 슬라이스 아래 서 있다.
R34_P0=1 r34_ring ring4p
check "34: P0 잔존 후속 런은 선언이 바뀐 착지 슬라이스에서 S3 런 스코프로 park 하고 계획하지 않는다" \
  "$(cat "$R34/ring4p/plan.rc")/$( { grep -F 'S3 run 무효화 게이트 park 앞 런이 착지시킨 슬라이스 SA 의 선언이 새 문서에서 바뀌었다' "$R34/ring4p/parked" 2>/dev/null || true; } | grep -c . || true)/$(r34_count "$R34/ledgers/ring4p.md" SA 계획됨)" \
  "1/1/0"
# 착지한 SA 를 새 문서가 SC 로 바꿔 부르면 들여오기는 어느 계획 id 와도 맞지 않는다.
# P0 잔존 후속 런은 계획 전에 멈추고, 다른 런은 예전처럼 계획한다.
r34_doc "$R34DOC" 머지
sed 's/SA/SC/g' "$R34DOC" > "$R34DOC.tmp" && mv "$R34DOC.tmp" "$R34DOC"
R34_P0=1 r34_ring ring5p
check "34: P0 잔존 후속 런은 앞 런이 착지시킨 id 를 새 문서가 선언하지 않으면 계획 전에 park 한다" \
  "$(cat "$R34/ring5p/plan.rc")/$( { grep -F '앞 런이 착지시킨 슬라이스를 새 문서가 선언하지 않는다: SA' "$R34/ring5p/parked" 2>/dev/null || true; } | grep -c . || true)/$( { grep -E '^- `segment` ' "$R34/ledgers/ring5p.md" 2>/dev/null || true; } | grep -c . || true)" \
  "1/1/0"
r34_ring ring5
check "34: 출처 행 원인이 P0잔존 이 아닌 런은 id 가 바뀐 문서를 그대로 계획한다" \
  "$(cat "$R34/ring5/plan.rc")/$(r34_count "$R34/ledgers/ring5.md" SC 계획됨)/$( { cat "$R34/ring5/parked" 2>/dev/null || true; } | grep -c . || true)" "0/1/0"
r34_doc "$R34DOC" 머지

r34_ring ringx 실패
case "$(r34_done ringx)/$(r34_count "$R34/ledgers/ringx.md" SA 계획됨)/$(cat "$R34/ringx.err")" in
  "/1/"*"착지 들여오기 호출 실패(rc=9)"*) ok "34: 들여오기 호출이 실패하면 경고하고 SA 를 다시 계획한다" ;;
  *) bad "34: 들여오기 실패" "done=$(r34_done ringx) err=$(tr '\n' ' ' < "$R34/ringx.err")" ;;
esac

# 주 루프 — 들인 슬라이스는 디스패치하지 않고 그 수를 보고하며, 그것에 기대는
# 슬라이스는 그대로 진행한다. 같은 런에서 R7 의 레시피를 함께 잰다: 이전 런이
# 감사를 마쳐 이 문서 슬러그의 리더 리포트가 있으면 감사를 띄우지 않는다.
R34M="$R34/main"; mkdir -p "$R34M/run/log" "$R34M/docs/design-audit"
MF34M="$R34M/manifest.md"; write_manifest "$MF34M" "" "" main "$R34KEY"
: > "$R34M/docs/design-audit/r34slug.reader-1.md"
printf -- '- `run` | run-id=r34prior | 설계 문서=%s\n- `stage-result` | 세그먼트=- | 스테이지=S2 | 종단 부류=정상 완료\n' \
  "$R34KEY" > "$R34M/r34prior.md"
(
  RUN_DIR="$R34M/run"; LEDGER="$R34M/r34main.md"; LEDGER_SCOPE=파일; RUN_ID=r34main; GRANT="$R34/grant.md"
  MANIFEST="$MF34M"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
  DOC="$R34DOC"; DOC_KEY="$R34KEY"; DOC_SLUG=r34slug; DOC_BASE="$R34M"
  ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG=r34main; BASE="$R34M"
  : > "$LEDGER"
  design_arm() { return 0; }
  dispatch_stage() { printf '%s\n' "$1" >> "$R34M/dispatched"; printf '0' > "$RUN_DIR/$1.rc"; }
  slicing_branch() { printf '선언통치'; }
  plan_from_declaration() {
    printf 'SA\t-\t-\t-\nSB\t-\t-\tSA\n' > "$RUN_DIR/plan.tsv"
    printf 'SA\n' > "$RUN_DIR/done.txt"
  }
  segment_cycle() { printf '%s\n' "$1" >> "$R34M/cycled"; return 0; }
  past_deadline() { return 1; }
  in_halted_radius() { return 1; }
  cross_repo_deps() { :; }
  report_append() { printf '%s | %s\n' "$1" "$2" >> "$R34M/report"; }
  report_path() { printf '%s' "$R34M/report"; }
  grant_field() { printf x; }; whole_digest() { printf x; }; generation_now() { printf 1; }
  run_cycle_budget() { printf 10; }
  spawn_lease_release_run() { :; }; report_run_residual() { :; }
  main_loop; printf 'rc=%s\n' "$?"
  printf 'all=%s\n' "${RUN_END_ALL_LANDED:-}"
) > "$R34M/out" 2>/dev/null
check "34: 주 루프는 done.txt 의 SA 를 디스패치하지 않고 그것에 기대는 SB 만 돌린다" \
  "$(sed -n 's/^rc=//p' "$R34M/out")/$(tr '\n' ' ' < "$R34M/cycled" 2>/dev/null | sed 's/ $//')" "0/SB"
check "34: 종료 보고가 들인 슬라이스 수를 싣는다" \
  "$(grep -c '^착지 들여오기 | 1건' "$R34M/report" 2>/dev/null || true)" "1"
check "34: 들인 SA 와 이번 런이 머지한 SB 로 계획된 슬라이스가 모두 착지하면 모두 착지로 끝난다" \
  "$(sed -n 's/^all=//p' "$R34M/out")" "1"
check "34: R7 — 이전 런의 감사 리포트가 있으면 후속 런은 감사를 띄우지 않는다" \
  "$( { cat "$R34M/dispatched" 2>/dev/null || true; } | grep -c '^S2$' || true)/$( { grep -F '`자율 승인`' "$R34M/r34main.md" 2>/dev/null || true; } | grep -cF '기준=이 문서 슬러그의 리더 리포트가 이미 존재한다' || true)" \
  "0/1"

# 반환 4 의 PR 절단점 종단 행 — 선언된 절단점이 PR 이고 살아 있는 PR 을 관측했을
# 때만 쓴다. 스텁은 서브셸 안에서만 살린다(27절의 규율).
R34PR="$R34/doc/pr.md"; r34_doc "$R34PR" PR
H34=0123456789abcdef0123456789abcdef01234567
r34_prrow() {  # r34_prrow <seg> <gh 답 | fail> [문서] — the rows pr_cutpoint_terminal_row writes
  local out="$R34/prrow"
  : > "$out"
  (
    DOC="${3-$R34PR}"; RUN_DIR="$R34"; R34GH="$2"
    ledger_row() { printf '%s\n' "$*" >> "$out"; }
    seg_slug() { printf 'o/r'; }
    wt_path() { printf 'WT-%s' "$1"; }
    gh() {
      [ "$R34GH" != "fail" ] || return 1
      case "$*" in *"pr view seg/x-"*) printf '%s\n' "$R34GH" ;; *) return 1 ;; esac
    }
    pr_cutpoint_terminal_row "$1" "seg/x-$1"
  ) >/dev/null 2>&1
  tr '\n' ';' < "$out"
}
check "34: 선언 PR 슬라이스의 열린 PR 은 완료 · PR · 커밋 종단 행을 남긴다" \
  "$(r34_prrow SA "12 OPEN $H34")" "segment id=SA 상태=완료 PR=12 커밋=$H34 브랜치=seg/x-SA 레포=o/r 워크트리=WT-SA 선언 다이제스트=$(slice_decl_digest "$R34PR" SA);"
check "34: 머지된 PR 도 같은 행을 남긴다" "$(r34_prrow SA "12 MERGED $H34" | grep -c '상태=완료 PR=12' || true)" "1"
check "34: 닫힌 PR · 관측 실패 · 선언 머지 슬라이스 · 문서 없는 런은 행을 남기지 않는다" \
  "$(r34_prrow SA "12 CLOSED $H34")|$(r34_prrow SA fail)|$(r34_prrow SB "12 OPEN $H34")|$(r34_prrow SA "12 OPEN $H34" '')" "|||"
# 이전 런이 PR 에서 멈춘 슬라이스 — 실제 plan_from_declaration 과 실제 게이트 들여오기로
# 주 루프까지 돈다. PR 이 아직 열려 있으면 SA 는 다시 하지 않되 `done.txt` 에 들지
# 않으므로, SA 에 기대는 SB 는 그 PR 을 연 런에서처럼 park 된다. 머지됐고 그 머지
# 커밋이 베이스에 있으면 SA 는 착지이고 SB 가 돈다.
#
# gh 는 export 한 함수 스텁이다(test-gate.sh 15g 의 g15_pr 와 같은 방식). 게이트는
# `run_gate_call` 의 자식 bash 에서 돌고, 그 셸이 소싱하는 run.sh 는 PATH 앞에
# /usr/bin 을 다시 붙인다. 그래서 PATH 스텁은 /usr/bin/gh 가 있는 호스트(리눅스 CI
# 러너)에서 가려져 실제 gh 가 돈다. export 한 함수는 자식 bash 에 그대로 넘어가
# PATH 순서와 무관하게 이긴다. 스텁은 받은 argv 를 로그에 남기고 시험은 그 로그에
# `pr view 12` 가 있음을 단언하므로, 스텁이 우회되면 「PR 을 읽지 못함」과 구별된다.
R34PRKEY="${R34PR#/}"
mkdir -p "$R34/ghbin"
cat > "$R34/ghbin/gh" <<'GHSTUB'
#!/bin/sh
printf '%s\n' "$*" >> "${R34LOG:-/dev/null}"
case "$*" in *"pr view 12"*) [ -n "${R34GH:-}" ] && printf '%s\n' "$R34GH" && exit 0 ;; esac
exit 1
GHSTUB
chmod +x "$R34/ghbin/gh"
r34_prmain() {  # r34_prmain <이름> <gh 답> — a prior run left SA at PR 12; this run plans and walks
  local d="$R34/$1"
  mkdir -p "$d/run/log" "$d/ledgers" "$d/docs/design-audit"
  write_manifest "$d/manifest.md" "" "" main "$R34PRKEY"
  : > "$d/docs/design-audit/$1.reader-1.md"
  # 이전 런의 계획 행은 지금 문서의 SA 선언과 같다 — 들여오기는 그 대조를 요구한다.
  printf -- '- `run` | run-id=%s-prior | 시작=2026-01-01T00:00:00Z | 설계 문서=%s\n- `stage-result` | 세그먼트=- | 스테이지=S2 | 종단 부류=정상 완료\n- `segment` | id=SA | 상태=계획됨 | 선언 파일 집합=`SA.txt` | 레포=Nharu/cc-cmds | 선행=없음 | 절단점=PR | 리뷰 정책=선리뷰후머지 | 워크트리=-\n- `segment` | id=SA | 상태=완료 | PR=12 | 커밋=%s | 브랜치=seg/%s-prior-SA | 워크트리=- | 선행=없음\n' \
    "$1" "$R34PRKEY" "$H34" "$1" > "$d/ledgers/$1-prior.md"
  (
    RUN_DIR="$d/run"; LEDGER="$d/ledgers/$1.md"; LEDGER_SCOPE=파일; RUN_ID="$1"; GRANT="$R34/grant.md"
    MANIFEST="$d/manifest.md"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="$R34PR"; DOC_KEY="$R34PRKEY"; DOC_SLUG="$1"; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG="$1"; BASE="$d"
    # 스텁 경로는 export 한 변수로 넘긴다 — 함수 몸이 펼치는 곳은 자식 셸이다.
    gh() { "$R34STUB" "$@"; }
    export -f gh
    R34STUB="$R34/ghbin/gh"; R34GH="$2"; R34LOG="$d/gh.log"; export R34STUB R34GH R34LOG
    : > "$LEDGER"
    ledger_row 'run' "run-id=$1" "시작=$(now_iso)" "설계 문서=$DOC_KEY"
    design_arm() { return 0; }
    dispatch_stage() { printf '0' > "$RUN_DIR/$1.rc"; }
    slicing_branch() { printf '선언통치'; }
    binding_digest() { printf x; }; wt_path() { printf 'WT-%s' "$1"; }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    segment_cycle() { printf '%s\n' "$1" >> "$d/cycled"; return 0; }
    past_deadline() { return 1; }
    in_halted_radius() { return 1; }
    cross_repo_deps() { :; }
    report_append() { printf '%s | %s\n' "$1" "$2" >> "$d/report"; }
    report_path() { printf '%s' "$d/report"; }
    grant_field() { printf x; }; whole_digest() { printf x; }; generation_now() { printf 1; }
    run_cycle_budget() { printf 10; }
    spawn_lease_release_run() { :; }; report_run_residual() { :; }
    main_loop; printf 'rc=%s\n' "$?"
    printf 'all=%s\n' "${RUN_END_ALL_LANDED:-}"
  ) > "$d/out" 2>"$d/err"
}
# gh 의 답은 `state head mergeCommit headRefName baseRefName` 다섯 칸이다.
r34_prmain r34open "OPEN $H34 - seg/r34open-prior-SA main"
r34o="$R34/r34open"
check "34: 게이트 들여오기의 gh 호출이 스텁에 닿는다(열린 PR)" \
  "$( { grep -F 'pr view 12' "$r34o/gh.log" 2>/dev/null || true; } | grep -c . | sed 's/^[1-9][0-9]*$/있음/')" "있음"
check "34: 이전 런의 열린 PR 로 들인 SA 는 done.txt 가 아니라 건너뛰기 목록에 들고 계획 행이 없다" \
  "$(tr '\n' ' ' < "$r34o/run/done.txt" 2>/dev/null | sed 's/ $//')/$(tr '\n' ' ' < "$r34o/run/skipped.txt" 2>/dev/null | sed 's/ $//')/$(r34_field "$(r34_last "$r34o/ledgers/r34open.md" SA)" '상태')/$(r34_count "$r34o/ledgers/r34open.md" SA 계획됨)" \
  "/SA/완료/0"
check "34: 열린 PR 의 SA 는 디스패치되지 않고 그것에 기대는 SB 는 같은 런에서처럼 park 된다" \
  "$(sed -n 's/^rc=//p' "$r34o/out")/$( { cat "$r34o/cycled" 2>/dev/null || true; } | grep -c . || true)/$( { grep -F 'SB cone' "$r34o/parked" 2>/dev/null || true; } | grep -cF '선행 슬라이스가 완료되지 않음' || true)" \
  "0/0/1"
check "34: 열린 PR 의 SA 는 사람을 기다리는 완성-미착지로 보고된다" \
  "$( { grep -F '완성-미착지 | SA' "$r34o/report" 2>/dev/null || true; } | grep -c . || true)" "1"
check "34: 열린 PR 로 건너뛴 SA 는 착지로 세지 않아 모두 착지로 끝나지 않고 종료 부류=완료 도 없다" \
  "$(sed -n 's/^all=//p' "$r34o/out")/$( { grep -F '종료 부류=완료' "$r34o/ledgers/r34open.md" 2>/dev/null || true; } | grep -c . || true)" "/0"
# 머지 전 리뷰 수정 push 로 head 가 행의 커밋에서 움직였어도, 머지 커밋이 베이스에 있고
# head·base 브랜치 이름이 맞으면 착지로 들인다.
r34_prmain r34merged "MERGED 3333333333333333333333333333333333333333 $M34 seg/r34merged-prior-SA main"
r34m="$R34/r34merged"
check "34: 게이트 들여오기의 gh 호출이 스텁에 닿는다(머지된 PR)" \
  "$( { grep -F 'pr view 12' "$r34m/gh.log" 2>/dev/null || true; } | grep -c . | sed 's/^[1-9][0-9]*$/있음/')" "있음"
check "34: 이전 런의 PR 이 머지돼 머지 커밋이 베이스에 있으면 SA 는 착지이고 SB 가 돈다" \
  "$(tr '\n' ' ' < "$r34m/run/done.txt" 2>/dev/null | sed 's/ $//')/$(r34_field "$(r34_last "$r34m/ledgers/r34merged.md" SA)" '머지 커밋')/$(tr '\n' ' ' < "$r34m/cycled" 2>/dev/null | sed 's/ $//')" \
  "SA SB/$M34/SB"
check "34: 머지된 PR 로 들인 SA 와 이번 런의 SB 로 끝난 런은 종료 행에 종료 부류=완료 를 쓴다" \
  "$(sed -n 's/^all=//p' "$r34m/out")/$( { grep -F '종료 부류=완료' "$r34m/ledgers/r34merged.md" 2>/dev/null || true; } | grep -c . || true)" "1/1"

# 부르는 자리는 마감 경과와 머지 게이트의 2 둘이고, 적용 거부의 4 는 부르지 않는다
# — 그때의 마지막 행은 이미 `머지됨` 이다.
r34_sc=$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER")
check "34: segment_cycle 은 마감 경과와 머지 게이트 2 의 반환 4 앞에서만 종단 행을 쓴다" \
  "$(printf '%s\n' "$r34_sc" | grep -c 'pr_cutpoint_terminal_row "\$seg" "\$branch"' || true)/$(printf '%s\n' "$r34_sc" | grep -A1 'pr_cutpoint_terminal_row "\$seg"' | grep -c 'return 4' || true)/$(printf '%s\n' "$r34_sc" | grep -B4 'pr_cutpoint_terminal_row "\$seg"' | grep -cE 'if past_deadline; then|if \[ "\$mrc" = "2" \]; then' || true)/$(printf '%s\n' "$r34_sc" | grep -c '\[ "\$arc" = "2" \] && return 4' || true)" \
  "2/2/2/1"

# ---------------------------------------------------------------------------
# 34m. 머지 순서 — 두 번째 의존 종류는 드라이버에서 선언 순서 머지로 읽힌다
#
# `머지 순서` 는 구현은 함께 하되 머지만 앞 슬라이스의 착지 뒤로 미루는 의존이다.
# 드라이버는 세그먼트를 하나씩 돌리므로 두 종류를 함께 읽어 후행을 앞 슬라이스의
# 착지 뒤에 돌리고, 한 슬라이스가 가진 선언 결함은 그 슬라이스와 거기 걸린 것만
# 세운다. 계획은 34절의 고리처럼 실제 plan_from_declaration 과 실제 게이트 들여오기로
# 돈다.
# ---------------------------------------------------------------------------
R34MO="$WORK/r34m"; mkdir -p "$R34MO/ledgers" "$R34MO/doc"
m34_doc() {  # m34_doc <경로> <id:선행:머지 순서:파일[:noreason]>... — `-` 는 없음, `.` 은 머지 순서 줄 없음, `+` 는 목록 구분
  local f="$1" s id pre mo file nr l
  shift
  m34_list() { if [ "$1" = - ]; then printf '없음'; else printf '%s' "$1" | sed 's/+/, 슬라이스 /g; s/^/슬라이스 /'; fi; }
  {
    printf '# 픽스처 설계\n\n**상태**: 동결됨\n\n## 구현 슬라이싱\n\n**슬라이스 수**: %s\n' "$#"
    for s in "$@"; do
      IFS=: read -r id pre mo file nr <<M34EOF
$s
M34EOF
      printf '\n### 슬라이스 %s — 픽스처\n\n**스킬**: implement\n**레포**: Nharu/cc-cmds\n' "$id"
      printf '**선언 파일**: `%s`\n**선행**: %s\n' "$file" "$(m34_list "$pre")"
      [ "$mo" = . ] || printf '**머지 순서**: %s\n' "$(m34_list "$mo")"
      if [ "$nr" != noreason ] && [ "$mo" != . ]; then
        [ "$pre" = - ] || printf '**선행 사유**: 픽스처\n'
        [ "$mo" = - ] || printf '**머지 순서 사유**: 픽스처\n'
      fi
      printf '**절단점**: 머지\n**리뷰 정책**: 선리뷰후머지\n'
    done
  } > "$f"
}
m34_ring() {  # m34_ring <런 id> <문서> [이월] — one run's real plan; `이월` then writes two later rows of MY
  local rid="$1" doc="$2" key="${2#/}"
  mkdir -p "$R34MO/$rid"
  write_manifest "$R34MO/$rid.manifest.md" "" "" main "$key"
  (
    MANIFEST="$R34MO/$rid.manifest.md"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    RUN_ID="$rid"; RUN_DIR="$R34MO/$rid"; LEDGER="$R34MO/ledgers/$rid.md"; LEDGER_SCOPE=파일
    GRANT="$R34MO/grant.md"; DOC="$doc"; DOC_KEY="$key"
    : > "$LEDGER"
    ledger_row 'run' "run-id=$rid" "시작=$(now_iso)" "설계 문서=$DOC_KEY"
    park() { printf '%s\n' "$*" >> "$RUN_DIR/parked"; }
    binding_digest() { printf x; }; whole_digest() { printf x; }; generation_now() { printf 1; }
    wt_path() { printf 'WT-%s' "$1"; }
    plan_from_declaration "$DOC"
    printf '%s\n' "$?" > "$RUN_DIR/plan.rc"
    if [ "${3:-}" = "이월" ]; then
      ledger_row 'segment' "id=MY" "상태=실행중" "선행=없음"
      ledger_row 'segment' "id=MY" "상태=실행중" "선행=MX"
    fi
  ) >/dev/null 2>"$R34MO/$rid.err"
}
m34_col5() { awk -F'\t' -v s="$2" '$1 == s { print NF ":" $5 }' "$R34MO/$1/plan.tsv" 2>/dev/null; }

M34A="$R34MO/doc/a.md"
m34_doc "$M34A" 'MX:-:-:MX.txt' 'MY:-:MX:MY.txt' 'MZ:MX:-:MZ.txt' 'MD:-:MX:MX.txt' 'MW:-:-:MW.txt'
m34_ring m34a "$M34A" 이월
m34al="$R34MO/ledgers/m34a.md"
check "34m: plan.tsv 다섯째 열이 머지 순서 이고 선언하지 않은 슬라이스는 - 다" \
  "$(m34_col5 m34a MX)|$(m34_col5 m34a MY)|$(m34_col5 m34a MZ)" "5:-|5:슬라이스 MX|5:-"
check "34m: 머지 순서 를 선언하지 않은 옛 문서의 계획도 다섯 열이고 다섯째가 - 다" \
  "$(awk -F'\t' '{ print NF ":" $5 }' "$R34/ring2/plan.tsv" 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//')" "5:-"
check "34m: 계획 행이 머지 순서 를 싣고 없음 인 슬라이스는 그 필드를 쓰지 않는다" \
  "$(r34_field "$( { grep -F '| 상태=계획됨 ' "$m34al" || true; } | grep -F '| id=MY ' | tail -1)" '머지 순서')/$( { grep -F '| id=MX ' "$m34al" || true; } | grep -c '머지 순서=' || true)" \
  "슬라이스 MX/0"
check "34m: 결함 하나를 가진 슬라이스만 decl-defects.tsv 에 든다" \
  "$(tr '\t' '|' < "$R34MO/m34a/decl-defects.tsv" 2>/dev/null)" "MD|머지 순서 선언 파일 겹침 「MX.txt」 — 슬라이스 MX"
check "34m: 결함 슬라이스가 있어도 계획은 끝나고 런을 세우지 않는다" \
  "$(cat "$R34MO/m34a/plan.rc")/$( { grep -F ' run ' "$R34MO/m34a/parked" 2>/dev/null || true; } | grep -c . || true)" "0/0"
# ledger_row 이월: 빠뜨린 뒤 행은 앞 행의 머지 순서 를 싣고, 같은 토큰을 선행 으로
# 옮긴 행은 그 토큰을 이월에서 뺀다.
m34my=$( { grep -E '^- `segment` ' "$m34al" || true; } | { grep -F '| id=MY ' || true; } | { grep -F '| 상태=실행중 ' || true; })
check "34m: ledger_row 는 머지 순서 를 빠뜨린 뒤 행에 앞 행의 값을 이월한다" \
  "$(r34_field "$(printf '%s\n' "$m34my" | sed -n 1p)" '머지 순서')" "슬라이스 MX"
check "34m: 그 토큰을 선행 에 실은 행은 이월에서 그것을 뺀다" \
  "$(printf '%s\n' "$m34my" | sed -n 2p | grep -c '머지 순서=' || true)/$(r34_field "$(printf '%s\n' "$m34my" | sed -n 2p)" '선행')" "0/MX"

# plan_dep_floor: 슬라이스가 가진 거부는 decl-defects.tsv 로 가서 그 슬라이스만
# 세우고, 아무 슬라이스도 가리키지 않는 토큰은 지금처럼 런을 세운다.
m34_floor() {  # m34_floor <plan.tsv 본문> — the floor's lines on a scratch run directory
  (
    RUN_DIR="$R34MO/floor"; mkdir -p "$RUN_DIR"; : > "$RUN_DIR/decl-defects.tsv"
    printf '%b' "$1" > "$RUN_DIR/plan.tsv"
    run_segment_ids() { :; }; run_segment_field() { :; }
    plan_dep_floor
  ) 2>/dev/null
}
check "34m: 뒤에 선언된 슬라이스를 가리키는 머지 순서 는 그 슬라이스 소유의 바닥 줄이다" \
  "$(m34_floor 'PA\t-\t-\t-\tPB\nPB\t-\t-\t-\t-\n')" "슬라이스 PA: 머지 순서 토큰이 뒤에 선언된 슬라이스를 가리킴 — 슬라이스 PB"
check "34m: 아무 슬라이스도 가리키지 않는 머지 순서 토큰은 소유자가 없는 줄이다" \
  "$(m34_floor 'PA\t-\t-\t-\tPQ\n')" "PA: 「머지 순서」가 지목한 세그먼트가 이 계획에 없습니다: PQ"
check "34m: 앞 슬라이스를 가리키는 머지 순서 는 바닥을 지난다" \
  "$(m34_floor 'PA\t-\t-\t-\t-\nPB\t-\t-\t-\tPA\n' | grep -c . || true)" "0"

# 결함 문면: 이 변경이 더한 세 형식은 드라이버의 검증기와 게이트의 열거가 바이트
# 같다. 결함이 하나인 픽스처마다 잰다. 사유 누락은 각자의 기존 문면이라 비교하지
# 않고, 둘 다 그 슬라이스를 결함으로 내는지만 본다.
m34_drv() { slicing_fields_ok "$1" 2>&1 >/dev/null | sed -n 's/^.*\[run\]\[warn\] //p' | sed -n 1p; }
m34_gate() {  # the gate's enumeration; `DOC` is set after the source, which resets it
  bash -c 'CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null >/dev/null 2>&1; set +eu; DOC=$2; gate_slicing_defects' _ \
    "$(dirname "$DRIVER")/gate.sh" "$1" 2>/dev/null
}
m34_doc "$R34MO/doc/ov.md" 'QA:-:-:q/' 'QB:-:QA:q/b.txt'
m34_doc "$R34MO/doc/late.md" 'QA:-:QB:QA.txt' 'QB:-:-:QB.txt'
m34_doc "$R34MO/doc/both.md" 'QA:-:-:QA.txt' 'QB:QA:QA:QB.txt'
m34_doc "$R34MO/doc/nr.md" 'QA:-:-:QA.txt' 'QB:-:QA:QB.txt:noreason'
for m34f in ov late both; do
  m34d=$(m34_drv "$R34MO/doc/$m34f.md"); m34g=$(m34_gate "$R34MO/doc/$m34f.md")
  if [ -n "$m34d" ] && [ "$m34d" = "$m34g" ]; then
    ok "34m: $m34f 결함의 문면이 드라이버와 게이트에서 바이트 같다"
  else
    bad "34m: $m34f 결함 문면" "드라이버 「${m34d}」 · 게이트 「${m34g}」"
  fi
done
check "34m: 사유 누락은 두 검증기가 모두 그 슬라이스의 결함으로 낸다" \
  "$(m34_drv "$R34MO/doc/nr.md" | grep -c "^슬라이스 QB: 필수 필드 '머지 순서 사유' 없음$" || true)/$(m34_gate "$R34MO/doc/nr.md" | grep -c '^슬라이스 QB: 필수 필드 「머지 순서 사유」 없음$' || true)" "1/1"
check "34m: 슬라이스 소유 결함만 있는 선언은 계획자 경로로 가지 않는다" \
  "$(slicing_branch "$R34MO/doc/nr.md" 2>/dev/null)/$(slicing_branch "$R34MO/doc/ov.md" 2>/dev/null)" "선언통치/선언통치"

# 릴리스 노트 조각 디렉터리: 머지 순서로만 묶인 두 슬라이스가 둘 다 정확히
# `changelog.d/` 를 선언한 겹침은 결함이 아니고, 한쪽이 그 아래 archive/ 나 특정
# 조각 파일을 선언하면 그대로 겹침이다. 그 쌍을 건너뛴 뒤에도 다른 원소의 겹침은 잡는다.
m34_doc "$R34MO/doc/cl.md" 'CA:-:-:changelog.d/' 'CB:-:CA:changelog.d/'
m34_doc "$R34MO/doc/cl-arch.md" 'CA:-:-:changelog.d/' 'CB:-:CA:changelog.d/archive/'
m34_doc "$R34MO/doc/cl-frag.md" 'CA:-:-:changelog.d/' 'CB:-:CA:changelog.d/x.md'
m34_doc "$R34MO/doc/cl-other.md" 'CA:-:-:changelog.d/`, `CA.txt' 'CB:-:CA:changelog.d/`, `CA.txt'
check "34m: changelog.d/ 원소로만 겹치는 머지 순서 쌍은 결함이 없다" \
  "$(slicing_order_defects "$R34MO/doc/cl.md" | grep -c . || true)/$(m34_gate "$R34MO/doc/cl.md" | grep -c '^슬라이스 ' || true)" "0/0"
check "34m: 한쪽이 changelog.d/archive/ 를 선언한 겹침은 결함이다" \
  "$(slicing_order_defects "$R34MO/doc/cl-arch.md")" "슬라이스 CB: 머지 순서 선언 파일 겹침 「changelog.d/」 — 슬라이스 CA"
check "34m: 한쪽이 특정 조각 파일을 선언한 겹침은 결함이다" \
  "$(slicing_order_defects "$R34MO/doc/cl-frag.md")" "슬라이스 CB: 머지 순서 선언 파일 겹침 「changelog.d/」 — 슬라이스 CA"
check "34m: changelog.d/ 쌍을 건너뛴 뒤에도 다른 원소의 겹침은 결함이다" \
  "$(slicing_order_defects "$R34MO/doc/cl-other.md")" "슬라이스 CB: 머지 순서 선언 파일 겹침 「CA.txt」 — 슬라이스 CA"
m34d=$(m34_drv "$R34MO/doc/cl-arch.md"); m34g=$(m34_gate "$R34MO/doc/cl-arch.md")
if [ -n "$m34d" ] && [ "$m34d" = "$m34g" ]; then
  ok "34m: changelog.d/archive/ 겹침의 문면이 드라이버와 게이트에서 바이트 같다"
else
  bad "34m: changelog.d/archive/ 겹침 문면" "드라이버 「${m34d}」 · 게이트 「${m34g}」"
fi

# 주 루프 — 머지 순서 후행은 앞 슬라이스가 done.txt 에 든 뒤에만 돌고, 앞 슬라이스가
# 서면 종류를 적은 문면으로 park 된다. 결함 슬라이스는 그것만 park 된다. 다섯째 열이
# 없는 옛 계획은 전과 같은 순서로 돈다.
m34_main() {  # m34_main <이름> <plan.tsv 본문> [실패할 세그먼트] [결함 줄] — the real main_loop on that plan
  local d="$R34MO/$1"
  mkdir -p "$d/run/log" "$d/docs/design-audit"
  write_manifest "$d/manifest.md" "" "" main "$R34KEY"
  : > "$d/docs/design-audit/$1.reader-1.md"
  printf -- '- `run` | run-id=%s-prior | 설계 문서=%s\n- `stage-result` | 세그먼트=- | 스테이지=S2 | 종단 부류=정상 완료\n' \
    "$1" "$R34KEY" > "$d/$1-prior.md"
  (
    RUN_DIR="$d/run"; LEDGER="$d/$1.md"; LEDGER_SCOPE=파일; RUN_ID="$1"; GRANT="$R34/grant.md"
    MANIFEST="$d/manifest.md"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
    DOC="${M34DOC:-$R34DOC}"; DOC_KEY="$R34KEY"; DOC_SLUG="$1"; DOC_BASE="$d"
    ANCHOR_KIND=repo; ANCHOR_KEY=Nharu/cc-cmds; SLUG="$1"; BASE="$d"
    M34FAIL="${3:-}"; M34DEF="${4:-}"
    : > "$LEDGER"
    [ -z "${M34APPROVED:-}" ] || visual_approval_why() { return 0; }
    design_arm() { return 0; }
    dispatch_stage() { printf '0' > "$RUN_DIR/$1.rc"; }
    slicing_branch() { printf '선언통치'; }
    plan_from_declaration() {
      printf '%b' "$M34PLAN" > "$RUN_DIR/plan.tsv"
      : > "$RUN_DIR/done.txt"
      printf '%b' "$M34DEF" > "$RUN_DIR/decl-defects.tsv"
    }
    park() { printf '%s\n' "$*" >> "$d/parked"; }
    segment_cycle() { printf '%s\n' "$1" >> "$d/cycled"; [ "$1" != "$M34FAIL" ] || return 1; return 0; }
    past_deadline() { return 1; }
    in_halted_radius() { return 1; }
    cross_repo_deps() { :; }
    report_append() { :; }; report_path() { printf '%s' "$d/report"; }
    grant_field() { printf x; }; whole_digest() { printf x; }; generation_now() { printf 1; }
    run_cycle_budget() { printf 10; }
    spawn_lease_release_run() { :; }; report_run_residual() { :; }
    main_loop; printf 'rc=%s\n' "$?"
  ) > "$d/out" 2>/dev/null
}
m34_seq() { tr '\n' ' ' < "$R34MO/$1/$2" 2>/dev/null | sed 's/ $//'; }
M34PLAN='MX\t-\t-\t-\t-\nMY\t-\t-\t-\t슬라이스 MX\nMZ\t-\t-\tMX\t-\nMW\t-\t-\t-\t-\n'
m34_main m34ok "$M34PLAN"
check "34m: 머지 순서 후행은 앞 슬라이스 뒤에 돌고 done.txt 순서가 선언 순서다" \
  "$(m34_seq m34ok cycled)/$(m34_seq m34ok run/done.txt)" "MX MY MZ MW/MX MY MZ MW"
m34_main m34fail "$M34PLAN" MX
check "34m: 앞 슬라이스가 서면 두 종류의 후행이 각자의 종류를 적고 park 되고 독립 슬라이스는 돈다" \
  "$(m34_seq m34fail cycled)|$( { grep -F 'MY cone' "$R34MO/m34fail/parked" 2>/dev/null || true; } | grep -cF '선행 슬라이스가 완료되지 않음: 머지 순서 MX' || true)|$( { grep -F 'MZ cone' "$R34MO/m34fail/parked" 2>/dev/null || true; } | grep -cF '선행 슬라이스가 완료되지 않음: 구현 선행 MX' || true)" \
  "MX MW|1|1"
m34_main m34def "$M34PLAN" "" 'MY\t머지 순서 선언 파일 겹침 「MX.txt」 — 슬라이스 MX\n'
check "34m: 결함 슬라이스는 그것만 park 되고 나머지는 돈다" \
  "$(m34_seq m34def cycled)|$( { grep -F 'MY cone' "$R34MO/m34def/parked" 2>/dev/null || true; } | grep -cF '슬라이스 선언 결함: 머지 순서 선언 파일 겹침' || true)" \
  "MX MZ MW|1"
M34PLAN='SA\t-\t-\t-\nSB\t-\t-\tSA\nSC\t-\t-\t-\n'
m34_main m34old "$M34PLAN" SA
check "34m: 다섯째 열이 없는 계획은 선행 만으로 전과 같이 돈다" \
  "$(m34_seq m34old cycled)|$( { grep -F 'SB cone' "$R34MO/m34old/parked" 2>/dev/null || true; } | grep -cF '선행 슬라이스가 완료되지 않음: 구현 선행 SA' || true)" \
  "SA SC|1"

# 화면 슬라이스 — 승인 술어가 서지 않는 화면 슬라이스는 segment_cycle 이 브랜치를
# 자르기 전에 `재킥 원인=시각승인대기` 로 park 되고, 그 후행은 의존 가드에 걸리며,
# `**화면**: 없음` 인 슬라이스는 평소대로 돈다. 술어는 진짜 visual-check.sh 가 답한다
# — 이 문서에는 시각 사이드카가 없어 서지 않는다.
M34VDOC="$R34MO/doc/screen.md"
{
  printf '# 픽스처 설계\n\n**상태**: 동결됨\n\n## 구현 슬라이싱\n\n**슬라이스 수**: 3\n'
  for m34v in 'VA:order-list' 'VB:없음' 'VC:없음'; do
    printf '\n### 슬라이스 %s — 픽스처\n\n**스킬**: implement\n**레포**: Nharu/cc-cmds\n**선언 파일**: `%s.txt`\n**선행**: 없음\n**화면**: %s\n**절단점**: 머지\n**리뷰 정책**: 선리뷰후머지\n' \
      "${m34v%%:*}" "${m34v%%:*}" "${m34v#*:}"
  done
} > "$M34VDOC"
M34PLAN='VA\t-\t-\t-\t-\nVB\t-\t-\t-\t-\nVC\t-\t-\tVA\t-\n'
M34DOC="$M34VDOC" m34_main m34vwait "$M34PLAN"
check "34m: 승인 없는 화면 슬라이스는 브랜치 전에 시각승인대기 로 park 되고 화면 없는 슬라이스만 돈다" \
  "$(m34_seq m34vwait cycled)|$( { grep -F 'VA cone 막힘 시각 승인 대기 ' "$R34MO/m34vwait/parked" 2>/dev/null || true; } | grep -c ' 시각승인대기$' || true)|$( { grep -F 'VC cone' "$R34MO/m34vwait/parked" 2>/dev/null || true; } | grep -cF '선행 슬라이스가 완료되지 않음: 구현 선행 VA' || true)" \
  "VB|1|1"
M34APPROVED=1 M34DOC="$M34VDOC" m34_main m34vok "$M34PLAN"
check "34m: 승인 술어가 서면 화면 슬라이스도 평소대로 돈다" \
  "$(m34_seq m34vok cycled)|$( { cat "$R34MO/m34vok/parked" 2>/dev/null || true; } | grep -c . || true)" "VA VB VC|0"

# cross_repo_deps 는 머지 순서 간선으로만 걸린 후행도 레포 간 의존으로 적는다.
m34_xr=$(sed -n '/^cross_repo_deps()/,/^}/p' "$DRIVER")
check "34m: cross_repo_deps 가 셋째 인자의 머지 순서 를 읽는다" \
  "$(printf '%s\n' "$m34_xr" | grep -c 'dep_tokens "\${3:-}"' || true)" "1"
check "34m: 주 루프가 cross_repo_deps 에 머지 순서 를 넘긴다" \
  "$(sed -n '/^main_loop_body()/,/^}/p' "$DRIVER" | grep -c 'cross_repo_deps "\$seg" "\$deps" "\$morder"' || true)" "1"

# ---------------------------------------------------------------------------
# 35. 리뷰 사이클의 다음 처분 — 드라이버는 게이트의 `다음` 으로만 가른다
#
# 드라이버의 cycle 행·`다음`·이월·잔여 본문·머지 직전 단언은 전부 게이트 함수를
# `run_gate_call` 의 자식 셸로 부른다. 이 절은 그 경로 그대로 — 원장·리포트·매니페스트를
# 이 절이 스스로 쓰고, 게이트는 진짜다. 스텁은 스테이지 기동·대기·판단 호출과 원격(gh)
# 뿐이고 서브셸 안에서만 산다(27절의 규율).
# ---------------------------------------------------------------------------
# 30절이 지운 드라이버 함수 가운데 이 절이 진짜로 부르는 것을 원문에서 다시 읽는다.
for r35fn in classify_termination stage_attempt_pinned stage_session_id stage_parent_id; do
  eval "$(awk -v h="${r35fn}() {" 'index($0, h) == 1 { on = 1 } on { print } on && /^}/ { exit }' "$DRIVER")"
done
R35="$WORK/r35"; mkdir -p "$R35/run/log" "$R35/run/halt"
H35=$(cd "$MF_REPO" && git rev-parse HEAD)
# 매니페스트는 <베이스>/docs/pipeline-run 아래에 둔다 — 게이트가 정본 리뷰 리포트 경로를
# 그 두 단 위(여기서는 $R35)에서 풀므로, 리포트가 이 절의 작업 디렉터리 안에 남는다.
mkdir -p "$R35/docs/pipeline-run"
M35="$R35/docs/pipeline-run/manifest.md"; M35D="$R35/manifest-nodoc.md"
write_manifest "$M35" "" "" main "docs/r35.md"
write_manifest "$M35D"
for r35m in "$M35" "$M35D"; do
  printf -- '- `사전 인가` | 형태=gh issue | 사유=시험\n' >> "$r35m"
done

# r35_rep <경로> <P0> <P1> — 정규 요약 줄과 리뷰 HEAD 를 실은 리포트.
r35_rep() {
  printf '# 코드 리뷰 리포트\n\n- **리뷰 HEAD**: `%s`\n- **발견 요약**: 🔴 P0 %s건 | 🟠 P1 %s건 | 🟡 P2 0건 | 🟢 P3 0건\n' \
    "$H35" "$2" "$3" > "$1"
}
# 이월 가능 P1 둘을 실은 리포트 — 게이트 시험 87절의 꼴과 같다.
R35C="$R35/review-carry.md"
cat > "$R35C" <<REPORT
# 코드 리뷰 리포트

- **리뷰 HEAD**: \`$H35\`
- **발견 요약**: 🔴 P0 0건 | 🟠 P1 2건 | 🟡 P2 0건 | 🟢 P3 0건
- **P1 분류**: 차단 0건 | 이월 가능 2건

## 🔴 P0 (즉시 수정 필수)

없음

## 🟠 P1 (머지 전 수정 권장)

- **[correctness]** **[이월 가능]** \`a/b.sh:10\` 첫째 — r1
    - **근거**: x
    - **이월 제목**: 첫째 제목
    - **이월 본문**:
      문제 상황
      위치: a/b.sh:10

### P1-2 **[이월 가능]** 둘째
- 0 열 불릿
    - **이월 제목**: 둘째 제목
    - **이월 본문**:
      한 줄 본문

## 🟡 P2

- y
REPORT
R35P0="$R35/review-p0.md"; r35_rep "$R35P0" 1 0
R35CL="$R35/review-clean.md"; r35_rep "$R35CL" 0 0
R35P1="$R35/review-p1.md"; r35_rep "$R35P1" 0 1
# 설계 수준 잔여 하나를 실은 리포트 — P0 하나의 결함 수준이 설계다.
R35DL="$R35/review-design.md"
cat > "$R35DL" <<REPORT
# 코드 리뷰 리포트

- **리뷰 HEAD**: \`$H35\`
- **발견 요약**: 🔴 P0 1건 | 🟠 P1 0건 | 🟡 P2 0건 | 🟢 P3 0건
- **P1 분류**: 차단 0건 | 이월 가능 0건
- **결함 수준**: 설계 1건 | 구현 0건

## 🔴 P0 (즉시 수정 필수)

- **[correctness]** \`a/b.sh:10\` 영 — r0
    - **결함 수준**: 설계 — 구속 문면이 이 동작을 금한다

## 🟠 P1 (머지 전 수정 권장)

없음
REPORT

# r35_led <이름> <명세…> — 원장을 새로 떠 경로를 낸다. 명세 `<사이클>:<P0>:<P1>[:<리포트>]`
# 는 S2 의 cycle 행이고, `- \`` 로 시작하는 것은 그대로 붙는다. 세그먼트 행은 워크트리가
# 픽스처 레포다 — 머지 룰이 그 HEAD 를 읽는다.
r35_led() {
  local l="$R35/led-$1.md" s c p0 p1 r
  shift
  {
    printf '# 원장\n\n## 실행 r35\n'
    printf -- '- `run` | run-id=r35 | 설계 문서=docs/r35.md\n'
    printf -- '- `segment` | id=S2 | 상태=실행중 | 브랜치=seg/r35-S2 | 워크트리=%s\n' "$MF_REPO"
  } > "$l"
  for s in "$@"; do
    case "$s" in
      '- `'*) printf '%s\n' "$s" >> "$l" ;;
      *) IFS=: read -r c p0 p1 r <<EOF35
$s
EOF35
         printf -- '- `cycle` | 세그먼트=S2 | 사이클=%s | P0=%s | P1=%s | 리뷰 HEAD=%s | 리포트 경로=%s\n' \
           "$c" "$p0" "$p1" "$H35" "${r:-$R35CL}" >> "$l" ;;
    esac
  done
  printf '%s' "$l"
}
# r35_in <원장> <매니페스트> <명령…> — 드라이버의 런 상태를 그 원장으로 세운 서브셸.
r35_in() {
  # 원격에 닿는 gh 는 없다: 스텁을 깔지 않은 호출도 기록만 하고 실패하는 gh 를 받는다.
  ( MANIFEST="$2"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; LEDGER="$1"; RUN_ID=r35
    RUN_DIR="${R35RUN:-$R35/run}"; GRANT="$R35/grant.md"; shift 2
    gh() { printf '%s\n' "$*" >> "$R35/gh-unstubbed.log"; return 1; }
    export -f gh; export R35
    "$@" )
}
# r35_canon <원장> <리포트> [k] — 그 원장에서 S2 가 받을 정본 리뷰 리포트 경로에 리포트를
# 복사하고 그 경로를 낸다. 게이트의 cycle 갈래는 다른 경로의 행을 받지 않는다.
r35_canon() {
  local p
  p=$(r35_in "$1" "$M35" run_gate_call gate_review_report_path S2 ${3:+"$3"} 2>/dev/null)
  mkdir -p "$(dirname "$p")"; cp "$2" "$p"; printf '%s' "$p"
}
r35_elem_next() {  # r35_elem_next <원장> <매니페스트> — 스냅숏 원소의 다음, 원소가 없으면 리뷰 없음
  local v
  v=$(r35_in "$1" "$2" run_gate_call gate_snapshot_review_next_json 2>/dev/null | sed 's/,[[:space:]]*$//' \
        | jq -r 'select(.["세그먼트"] == "S2") | .["다음"]' 2>/dev/null)
  printf '%s' "${v:-리뷰 없음}"
}

# 갈래의 원장 — 게이트 시험 87절 「다음 표」의 픽스처와 같은 꼴. 상한(2) 뒤의
# 갈래는 리드 수정 행(`종류=lead-fix`)이 마지막 cycle 행 앞이냐 뒤냐로, 확인 리뷰의
# 수(바깥 상한 RECHECK_ROUND_CAP)로, 그리고 재수렴 행으로 갈린다.
R35DISM="- \`리뷰 기각\` | 세그먼트=S2 | 사이클=1 | 리뷰 HEAD=$H35 | 근거=x"
R35LF="- \`stage-result\` | 세그먼트=S2 | 스테이지=S5F | 종류=lead-fix | 종료 코드=0 | 종단 부류=정상 완료"
R35RCV="- \`stage-result\` | 세그먼트=S2 | 스테이지=S1R | 종류=reconverge | 종료 코드=0 | 종단 부류=정상 완료"
r35_k3() {  # r35_k3 <이름> — 셋째 확인 리뷰까지 P0 가 남은 원장. 마지막 cycle 행이 사이클 5 다.
  r35_led "$1" "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:1:0:$R35P0" "$R35LF" "4:1:0:$R35P0" "$R35LF" "5:1:0:$R35P0"
}
R35CARR="- \`리뷰 이월\` | 세그먼트=S2 | 사이클=3 | 리뷰 HEAD=$H35 | 건수=2 | 이슈=https://github.com/Nharu/cc-cmds/issues/11,https://github.com/Nharu/cc-cmds/issues/12"
r35_fx() {  # r35_fx <갈래> — 그 갈래의 원장 경로와 매니페스트를 탭으로
  case "$1" in
    리뷰없음) printf '%s\t%s' "$(r35_led n0)" "$M35" ;;
    기각)     printf '%s\t%s' "$(r35_led n8 "1:1:0:$R35P0" "$R35DISM")" "$M35" ;;
    판정불가) printf '%s\t%s' "$(r35_led n2 '1:0:')" "$M35" ;;
    리드수정) printf '%s\t%s' "$(r35_led n3 "1:1:0:$R35P0" "2:1:0:$R35P0")" "$M35" ;;
    확인리뷰) printf '%s\t%s' "$(r35_led n9 "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF")" "$M35" ;;
    잔여보류) printf '%s\t%s' "$(r35_k3 n4)" "$M35" ;;
    재수렴)   printf '%s\t%s' "$(r35_led n10 "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:1:0:$R35DL")" "$M35" ;;
    재구현)   printf '%s\t%s' "$(r35_led n11 "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:1:0:$R35DL" "$R35RCV")" "$M35" ;;
    머지)     printf '%s\t%s' "$(r35_led n1 1:0:0)" "$M35" ;;
    이월머지) printf '%s\t%s' "$(r35_led n6 "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:0:2:$R35C" "$R35CARR")" "$M35" ;;
    이월)     printf '%s\t%s' "$(r35_led n5 "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:0:2:$R35C")" "$M35" ;;
    수정)     printf '%s\t%s' "$(r35_led n7 "1:0:1:$R35P1")" "$M35" ;;
  esac
}
R35BR="리뷰없음 기각 판정불가 리드수정 확인리뷰 잔여보류 머지 이월머지 이월 수정 재수렴 재구현"

# --- R2: 드라이버가 읽는 다음과 스냅숏 원소의 다음이 같다 ---
r35_sym=""
for b35 in $R35BR; do
  IFS="$(printf '\t')" read -r l35 m35 <<EOF35
$(r35_fx "$b35")
EOF35
  r35_sym="$r35_sym$(r35_in "$l35" "$m35" review_next_of S2)=$(r35_elem_next "$l35" "$m35")/"
done
check "35: 열 갈래에서 드라이버의 다음과 스냅숏 원소의 다음이 같다 (R2)" "$r35_sym" \
  "리뷰 없음=리뷰 없음/머지=머지/판정 불가=판정 불가/리드 수정=리드 수정/확인 리뷰=확인 리뷰/잔여 보류=잔여 보류/머지=머지/이월 머지=이월 머지/이월=이월/수정=수정/재수렴=재수렴/재구현=재구현/"

# 룰은 게이트가 S2 의 머지에 넘길 환경으로 직접 부른다(test-gate.sh 38-14 의 꼴).
# 네 행은 게이트의 같은 선택 함수로 골라 넘긴다 — 룰은 원장을 스스로 읽지 않는다.
r35_rule() {  # r35_rule <원장> <매니페스트> — 0 이면 리뷰-후-머지 통과
  local l="$1" m="$2"
  ( cd "$MF_REPO" && env -u GATE_SUBJECT_HEAD GATE_ACT_INDEX=9 GATE_MERGE_INDEX=1 \
      GATE_SURFACE=외부상태변경 GATE_HISTORY_INTEGRATION=0 GATE_REVIEW_POLICY_INDEX=0 \
      GATE_LEDGER="$l" GATE_MANIFEST="$m" GATE_SEGMENT=S2 \
      GATE_SEGMENT_LAST_CYCLE="$(r35_in "$l" "$m" run_gate_call gate_segment_last_cycle_row S2 2>/dev/null)" \
      GATE_SEGMENT_LAST_SEGMENT="$(r35_in "$l" "$m" run_gate_call gate_segment_last_segment_row S2 2>/dev/null)" \
      GATE_SEGMENT_REVIEW_DISMISSED="$(r35_in "$l" "$m" run_gate_call gate_segment_review_dismissed S2 2>/dev/null)" \
      GATE_SEGMENT_REVIEW_CARRIED="$(r35_in "$l" "$m" run_gate_call gate_segment_review_carried S2 2>/dev/null)" \
      /bin/sh "$script_dir/rules/리뷰-후-머지.sh" ) >/dev/null 2>&1
}
r35_rules=""
for b35 in $R35BR; do
  IFS="$(printf '\t')" read -r l35 m35 <<EOF35
$(r35_fx "$b35")
EOF35
  if r35_rule "$l35" "$m35"; then r35_rules="$r35_rules$b35:통과 "; else r35_rules="$r35_rules$b35:거부 "; fi
done
check "35: 리뷰-후-머지 는 다음 이 머지·이월 머지 인 갈래에서만, 그리고 반드시 통과한다 (R2)" "$r35_rules" \
  "리뷰없음:거부 기각:통과 판정불가:거부 리드수정:거부 확인리뷰:거부 잔여보류:거부 머지:통과 이월머지:통과 이월:거부 수정:거부 재수렴:거부 재구현:거부 "

# 스텁 — 서브셸 안에서만 부른다. 스테이지 기동은 기록만 하고, R35_LIT 가 있으면
# 재수렴 종단 리터럴을 그 로그에 쓴다. gh 는 argv 를 남기고 R35GH 에 따라 답한다:
# fail 은 전부 실패, ok 는 PR 7 과 새 이슈 URL, nocreate 는 이슈 생성만 실패, nopr 는
# PR 이 없을 뿐 나머지는 ok 와 같다.
r35_stubs() {
  stage_spawn() {
    printf '%s\n' "$1" >> "$R35/spawn.log"
    printf '1' > "$RUN_DIR/$1.attempt"; mkdir -p "$RUN_DIR/log"
    if [ -n "${R35_LIT:-}" ]; then printf '%s\n' "$LIT_RECONVERGE_TERMINAL"; fi > "$(stage_log_path "$1")"
    printf '0' > "$RUN_DIR/$1.rc"
  }
  stage_wait_all() { :; }; spawn_lineage_release() { :; }; judgment_call() { :; }
  binding_digest() { printf 'dig35'; }; absorb_stage_judgment() { :; }
  stage_window_of() { printf -- '-'; }; stage_lane_of() { printf -- '-'; }
  home_alias() { printf 'home'; }; alias_root() { printf '%s' "$MF_REPO"; }
  doc_arg() { printf 'docs/r35.md'; }
  # 만든 이슈의 제목은 번호별 파일에 두고 `gh api …/issues/<n>` 에 열린 상태로 답한다
  # — 게이트는 리뷰 이월 행을 쓰기 전에 각 URL 을 원격에 묻는다.
  gh() {
    local a="$*" n t=""
    printf '%s\n' "$a" >> "$R35/gh.log"
    [ "$R35GH" != fail ] || return 1
    case "$a" in
      *"pr list"*) [ "$R35GH" = nopr ] || printf '7\n' ;;
      *"pr view"*) printf '%s\n' "${R35PRHEAD:-$H35}" ;;
      *"issue list"*) printf '[]\n' ;;
      *"issue create"*)
        [ "$R35GH" != nocreate ] || return 1
        n=$(( $(grep -c 'issue create' "$R35/gh.log") + 40 ))
        while [ "$#" -gt 0 ]; do [ "$1" != --title ] || t="$2"; shift; done
        printf '%s' "$t" > "$R35/issue-$n"
        printf 'https://github.com/Nharu/cc-cmds/issues/%s\n' "$n" ;;
      *"api repos/"*"/issues/"*)
        n=${a#*/issues/}; n=${n%% *}
        [ -f "$R35/issue-$n" ] || return 1
        printf 'open\t%s\n' "$(cat "$R35/issue-$n")" ;;
      *) return 0 ;;
    esac
  }
  # 게이트는 `run_gate_call` 의 자식 bash 에서 돌므로 스텁과 그 상태를 넘긴다(34절과 같은 방식).
  export -f gh
  export R35 H35 R35GH="${R35GH:-fail}" R35PRHEAD="${R35PRHEAD:-}"
}
# r35_disp_in <리터럴> <사이클> — 게이트에 다음 과 원소를 물어 review_disposition 을
# 그대로 태우고 종료 코드를 낸다.
r35_disp_in() {
  r35_stubs; R35_LIT="$1"
  local nx el rc=0
  nx=$(review_next_of S2)
  el=$(run_gate_call gate_snapshot_review_next_json 2>/dev/null | sed 's/,[[:space:]]*$//' \
         | jq -c 'select(.["세그먼트"] == "S2")' 2>/dev/null | tail -1)
  review_disposition S2 home seg/r35-S2 "$MF_REPO" "$H35" dig35 "$2" "$H35" 2 "$nx" "$el" >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
r35_disp() {  # r35_disp <원장> <매니페스트> <런 디렉터리 이름> [<리터럴>] [<사이클>]
  R35RUN="$R35/$3"; mkdir -p "$R35RUN/log" "$R35RUN/halt"
  r35_in "$1" "$2" r35_disp_in "${4:-}" "${5:-3}"
  R35RUN=""
}
r35_reconv() {  # r35_reconv <원장> — 종류=reconverge 행들
  { grep -F '`stage-result`' "$1" 2>/dev/null || true; } | { grep -F '종류=reconverge' || true; }
}
r35_parks() {  # r35_parks <원장> <관측 문면> — 그 문면의 blocked 행 수
  { grep -F '`blocked`' "$1" 2>/dev/null || true; } | { grep -cF "관측=$2" || true; }
}

# --- R2: 드라이버는 갈래마다 표의 처분을 탄다 ---
r35_rcs=""; r35_sp=""
for b35 in $R35BR; do
  IFS="$(printf '\t')" read -r l35 m35 <<EOF35
$(r35_fx "$b35")
EOF35
  : > "$R35/spawn.log"; : > "$R35/gh.log"
  r35_n0=$(grep -c '' "$l35" || true)
  r35_rcs="$r35_rcs$b35=$(r35_disp "$l35" "$m35" "run-$b35") "
  r35_sp="$r35_sp$(grep -c . "$R35/spawn.log" || true)"
  [ "$b35" != 리드수정 ] || r35_lfgrow=$(( $(grep -c '' "$l35" || true) - r35_n0 ))
done
check "35: 드라이버의 처분 — 머지 0 · 수정 10 · 리드 수정·재수렴·재구현 11 · 멈춤 1 (R2)" "$r35_rcs" \
  "리뷰없음=1 기각=0 판정불가=1 리드수정=11 확인리뷰=1 잔여보류=1 머지=0 이월머지=0 이월=1 수정=10 재수렴=11 재구현=11 "
check "35: 처분은 스테이지를 기동하지 않는다 — 사다리의 단은 루프의 다음 회차가 띄운다 (R2)" "$r35_sp" "000000000000"
check "35: 리드 수정 갈래의 처분은 원장에 행을 더하지 않는다" "$r35_lfgrow" "0"

# --- 잔여 보류: 이슈 하나를 만들고 cone park 한다, 이슈가 없어도 park 한다 ---
r35_res() {  # r35_res <이름> <R35GH> — 잔여 보류 원장으로 처분을 돌린다. 종료 코드|원장
  local l
  l=$(r35_k3 "$1")
  : > "$R35/gh.log"
  printf '%s|%s' "$(R35GH="$2" r35_disp "$l" "$M35" "run-$1" "" 5)" "$l"
}
r35_bodyfile() {  # r35_bodyfile — gh.log 의 마지막 issue create 가 넘긴 본문 파일
  grep 'issue create' "$R35/gh.log" | tail -1 | sed -n 's/.*--body-file \([^ ]*\).*/\1/p'
}
r35_resrow() { { grep -F '`blocked`' "$1" 2>/dev/null || true; } | { grep -F '사유=리뷰 잔여' || true; }; }
r35_resck() {  # r35_resck <원장> — 리뷰 잔여 행 수/스코프 cone/이슈 있음/재킥 원인 있음
  local r; r=$(r35_resrow "$1")
  printf '%s/%s/%s/%s' "$(printf '%s\n' "$r" | grep -c . || true)" "$(printf '%s\n' "$r" | grep -cF '스코프=cone' || true)" \
    "$(printf '%s\n' "$r" | grep -cF '이슈=' || true)" "$(printf '%s\n' "$r" | grep -cF '재킥 원인' || true)"
}
r35_o=$(r35_res res-ok ok); L35RO=${r35_o#*|}
check "35: 잔여 보류는 [잔여] 제목의 이슈 하나를 담당자 없이 만든다" \
  "${r35_o%%|*}/$(grep -c 'issue create' "$R35/gh.log" || true)/$(grep 'issue create' "$R35/gh.log" | grep -cF -- '--title [잔여] r35 S2 사이클 5 — P0 잔존' || true)/$(grep -c -- '--assignee' "$R35/gh.log" || true)" \
  "1/1/1/0"
check "35: 잔여 본문은 PR 과 확인 리뷰 회차를 싣는다" \
  "$(sed -n '1p' "$(r35_bodyfile)" 2>/dev/null)|$(sed -n '2p' "$(r35_bodyfile)" 2>/dev/null)" \
  "PR #7 의 확인 리뷰(사이클 5) 뒤에 남은 발견입니다. 사유 부류: P0 잔존|확인 리뷰 3 회 · 재수렴 없음"
check "35: 잔여 보류의 cone park 은 리뷰 잔여 사유로 이슈 URL 을 싣고 재킥 원인이 없다" \
  "$(r35_resck "$L35RO")/$(r35_resrow "$L35RO" | grep -cF '이슈=https://github.com/Nharu/cc-cmds/issues/41' || true)/$(r35_resrow "$L35RO" | grep -cF '근거=P0 잔존' || true)" \
  "1/1/1/0/1/1"
r35_o=$(r35_res res-nocreate nocreate); L35RN=${r35_o#*|}
check "35: 이슈 생성이 재시도까지 실패해도 같은 사유로 이슈 없이 park 하고 실패를 근거에 적는다" \
  "${r35_o%%|*}/$(grep -c 'issue create' "$R35/gh.log" || true)/$(r35_resck "$L35RN")/$(r35_resrow "$L35RN" | grep -cF '잔여 이슈 생성 실패' || true)" \
  "1/2/1/1/0/0/1"
r35_o=$(r35_res res-nopr nopr); L35RP=${r35_o#*|}
check "35: PR 없는 세그먼트도 브랜치를 든 본문으로 이슈 하나를 만들고 같은 사유로 park 한다" \
  "${r35_o%%|*}/$(grep -c 'issue create' "$R35/gh.log" || true)/$(r35_resck "$L35RP")/$(r35_resrow "$L35RP" | grep -cF '잔여 본문 생성 거절' || true)/$(sed -n '1p' "$(r35_bodyfile)" 2>/dev/null)" \
  "1/1/1/1/1/0/0/브랜치 seg/r35-S2 의 확인 리뷰(사이클 5, 리뷰 HEAD $H35) 뒤에 남은 발견입니다. 사유 부류: P0 잔존"

# --- R6: 드라이버 재수렴 행의 계약 필드와 기존 독자 ---
# 재수렴 행은 이제 사다리의 재수렴만 쓴다. 행 기록 함수를 그대로 불러 그 행을 세운다.
R35SESS=11111111-2222-3333-4444-555555555555
R35PLAN="- \`stage-result\` | 세그먼트=S2 | 스테이지=S4 | 종류=implement | plan_sha256=$(printf '%064d' 0) | 세션 id=$R35SESS | 계정=acct35 | 종단 부류=정상 완료"
L35R6=$(r35_led r6 "$R35PLAN" "1:1:0:$R35P0")
r35_readers() {  # 세션 결속 · 다음 구현의 공정 · 마지막 stage-result 행의 종류와 종단 부류
  local last
  last=$(r35_in "$L35R6" "$M35" run_gate_call gate_stage_result_rows_of S2 2>/dev/null | tail -1)
  printf '%s/%s/%s' "$(r35_in "$L35R6" "$M35" run_gate_call gate_resume_binding_of S2 "$R35SESS" 2>/dev/null)" \
    "$(if r35_in "$L35R6" "$M35" segment_process_b S2; then printf B; else printf A; fi)" \
    "$(printf '%s' "$last" | sed -n 's/.*| 종류=\([^|]*\) |.*/\1/p')"
}
r35_rv_in() {
  r35_stubs
  printf '0' > "$RUN_DIR/S1':S2:1:a.txt.rc"
  reconverge_row S2 "S1':S2:1:a.txt"
}
r35_before=$(r35_readers)
R35RUN="$R35/run-r6"; mkdir -p "$R35RUN/log" "$R35RUN/halt"
r35_in "$L35R6" "$M35" r35_rv_in >/dev/null 2>&1 || true
R35RUN=""
r35_after=$(r35_readers)
r35_r6=$(r35_reconv "$L35R6")
check "35: 정상 종단 재수렴은 세그먼트·종류·종단 부류를 실은 행 하나를 남긴다 (R6)" \
  "$(printf '%s\n' "$r35_r6" | grep -c . || true)/$(printf '%s' "$r35_r6" | grep -cF '| 세그먼트=S2 |' || true)/$(printf '%s' "$r35_r6" | grep -cF '| 스테이지=S1'"'"' |' || true)/$(printf '%s' "$r35_r6" | grep -cE '종단 부류=정상 완료( |$)' || true)" \
  "1/1/1/1"
check "35: 재수렴 행 앞뒤로 세션 결속은 그대로이고, 다음 구현은 공정 B 에서 공정 A 로 간다 (R6·R9)" \
  "$r35_before|$r35_after" "acct35/B/implement|acct35/A/reconverge"

# --- 이월: 이슈 등록 → 리뷰 이월 행 → 이월 머지, 실패하면 수정 ---
r35_carry() {  # r35_carry <이름> <R35GH> — 이월 갈래 원장으로 처분을 돌린다
  local l
  l=$(r35_led "$1" "1:1:0:$R35P0" "2:1:0:$R35P0" "$R35LF" "3:0:2:$R35C")
  : > "$R35/gh.log"
  printf '%s|%s' "$(R35GH="$2" r35_disp "$l" "$M35" "run-$1" "" 3)" "$l"
}
# 결과는 변수에 먼저 받는다 — `IFS=… read <<` 의 heredoc 안에서 펼치면 그 IFS 가
# 스텁의 `$*` 까지 바꾼다.
r35_o=$(r35_carry carry ok); r35_crc=${r35_o%%|*}; L35C=${r35_o#*|}
check "35: 이월 등록이 끝나면 리뷰 이월 행이 서고 처분은 이월 머지(0)다" \
  "$r35_crc/$( { grep -F '`리뷰 이월`' "$L35C" || true; } | grep -cF '건수=2 | 이슈=https://github.com/Nharu/cc-cmds/issues/41,https://github.com/Nharu/cc-cmds/issues/42' || true)/$(r35_in "$L35C" "$M35" review_next_of S2)" \
  "0/1/이월 머지"
check "35: 이슈는 항목마다 하나, 런·세그먼트 머리의 제목으로, 담당자 없이 만든다" \
  "$(grep -c 'issue create' "$R35/gh.log" || true)/$(grep 'issue create' "$R35/gh.log" | grep -c -- '--title \[이월\] r35 S2 ' || true)/$(grep -c -- '--assignee' "$R35/gh.log" || true)" \
  "2/2/0"
r35_o=$(r35_carry carrynopr nopr); L35CN=${r35_o#*|}
check "35: PR 없는 세그먼트의 이월도 브랜치와 리뷰 HEAD 를 든 본문으로 등록되고 이월 머지(0)다" \
  "${r35_o%%|*}/$(grep -c 'issue create' "$R35/gh.log" || true)/$(tail -1 "$(r35_bodyfile)" 2>/dev/null)/$(r35_in "$L35CN" "$M35" review_next_of S2)" \
  "0/2/브랜치 seg/r35-S2 의 리뷰 사이클 3(리뷰 HEAD $H35) 에서 넘어온 항목입니다./이월 머지"
r35_o=$(r35_carry carryfail nocreate); r35_frc=${r35_o%%|*}; L35F=${r35_o#*|}
# 실패한 이월은 수정 사이클이 아니라 잔여다 — 확인 리뷰 뒤에는 구현을 다시 띄우지
# 않는다. 이월 이슈 생성 두 번과 잔여 이슈 생성 두 번이 모두 실패한다.
check "35: 이월 이슈 생성이 재시도까지 실패하면 잔여 보류로 park 하고 자율 승인 행이 그 사유를 남긴다" \
  "$r35_frc/$(grep -c 'issue create' "$R35/gh.log" || true)/$( { grep -F '`자율 승인`' "$L35F" || true; } | grep -cF 'kind=carry-fail | 결정=잔여 보류' || true)/$(grep -cF '`리뷰 이월`' "$L35F" || true)" \
  "1/4/1/0"
check "35: 이월 실패의 잔여 park 는 근거를 이월 실패 로 시작하고 이슈 없이 재킥 원인 없이 선다" \
  "$(r35_resck "$L35F")/$(r35_resrow "$L35F" | grep -cF '근거=이월 실패' || true)" "1/1/0/0/1"

# --- R4·R13: 자식 셸에서 부르는 게이트의 행 조립 함수 ---
L35R4=$(r35_led r4); R35CL4=$(r35_canon "$L35R4" "$R35CL")
r35_rc4=0; r35_in "$L35R4" "$M35" run_gate_call gate_cycle_row home S2 사이클=1 P0=0 P1=0 \
  "리뷰 HEAD=$H35" "리포트 경로=$R35CL4" "lane 결정=[]" >/dev/null 2>&1 || r35_rc4=$?
r35_rc4b=0; r35_in "$L35R4" "$M35" run_gate_call gate_cycle_row home S2 사이클=2 P0=0 P1=0 \
  "리뷰 HEAD=not-a-sha" "리포트 경로=$(r35_canon "$L35R4" "$R35CL")" "lane 결정=[]" >/dev/null 2>&1 || r35_rc4b=$?
check "35: cycle 조립 함수는 행 하나를 쓰고 0, 잘못된 리뷰 HEAD 는 행 없이 0 아닌 코드다 (R4)" \
  "$r35_rc4/$([ "$r35_rc4b" != 0 ] && printf 거절 || printf 통과)/$(grep -c '^- `cycle`' "$L35R4" || true)" "0/거절/1"
r35_vocab=$(r35_in "$L35R4" "$M35" run_gate_call eval 'printf %s "$GATE_EXIT_VOCAB"' 2>/dev/null)
r35_m1=0; r35_in "$L35R4" "$M35" run_gate_call gate_segment_merged_row home S2 브랜치=seg/r35-S2 PR=7 \
  레포=Nharu/cc-cmds "머지 커밋=$H35" "베이스 sha=$H35" 선행=없음 >/dev/null 2>&1 || r35_m1=$?
r35_n1=$( { grep -F '`segment`' "$L35R4" || true; } | grep -cF '상태=머지됨' || true)
r35_m2=0; r35_in "$L35R4" "$M35" run_gate_call gate_segment_merged_row home S2 브랜치=seg/r35-S2 PR=7 \
  레포=Nharu/cc-cmds "머지 커밋=$H35" "베이스 sha=$H35" 워크트리=- 선행=없음 >/dev/null 2>&1 || r35_m2=$?
check "35: 워크트리 없는 머지됨 행은 어휘 거절이고 워크트리=- 는 행 하나를 쓴다 (R13·R4)" \
  "$r35_m1/$r35_n1/$r35_m2/$( { grep -F '`segment`' "$L35R4" || true; } | grep -cF '상태=머지됨' || true)" "$r35_vocab/0/0/1"

# --- cycle 행 기록 ---
L35R3S=$(r35_led r3s)
r35_bun=$(r35_in "$L35R3S" "$M35" cycle_gate_bundle S2 home 1 "$(r35_canon "$L35R3S" "$R35CL")" '[{"id":"F-1","lane":"fast"}]' 2>/dev/null)
check "35: cycle 행은 lane 결정 을 그대로 싣고 다음 을 함께 낸다" \
  "$(bundle_val "$r35_bun" '행')/$(grep -cF 'lane 결정=[{"id":"F-1","lane":"fast"}]' "$L35R3S" || true)/$(bundle_val "$r35_bun" '다음')" \
  "0/1/머지"

# --- R3: 상한을 넘는 cycle 행은 lane 결정 을 먼저 빼고 기록된다 ---
# 발견 하나가 lane 결정 에 약 50 B 를 더하므로 k=40 은 상한을 넘고 k=5 는 넘지 않는다.
# 투영은 게이트가 덧붙이는 필드를 모두 가장 넓은 값으로 넣어 재므로 k=10 은 이제 넘는다.
r35_lk() { jq -cn --argjson k "$1" '[range(0;$k) | {id: ("F-\(.)-0123456789abcdef"), lane: "reconcile"}]'; }
r35_body() { { grep '^- `cycle`' "$1" || true; } | sed -n '1p' | sed 's/ | prev=[^|]*$//'; }
L35K40=$(r35_led k40); r35_lk40=$(r35_lk 40)
r35_bun=$(r35_in "$L35K40" "$M35" cycle_gate_bundle S2 home 1 "$(r35_canon "$L35K40" "$R35CL")" "$r35_lk40" 2>/dev/null)
r35_b40=$(run_row_bytes_of_body "$(r35_body "$L35K40")")
r35_w40=$(lane_dropped_warn S2 1 "$r35_lk40" "$(bundle_val "$r35_bun" 'lane 생략')" 2>&1 >/dev/null | grep -c '「lane 결정」 을 빼고' || true)
check "35: 상한을 넘는 cycle 행은 lane 결정 없이 상한 안에 기록되고 경고가 한 줄 남는다 (R3, k=40)" \
  "$(bundle_val "$r35_bun" '행')/$(grep -c '^- `cycle`' "$L35K40" || true)/$(grep -c 'lane 결정=' "$L35K40" || true)/$([ "$r35_b40" -le 1024 ] && printf 상한안 || printf "상한밖($r35_b40)")/$([ -n "$(bundle_val "$r35_bun" 'lane 생략')" ] && printf 생략 || printf 없음)/$r35_w40" \
  "0/1/0/상한안/생략/1"
L35K10=$(r35_led k10); r35_lk10=$(r35_lk 5)
r35_bun=$(r35_in "$L35K10" "$M35" cycle_gate_bundle S2 home 1 "$(r35_canon "$L35K10" "$R35CL")" "$r35_lk10" 2>/dev/null)
check "35: 상한 안의 cycle 행은 lane 결정 을 바이트 그대로 싣고 생략하지 않는다 (R3, k=5)" \
  "$(bundle_val "$r35_bun" '행')/$(grep -cF "lane 결정=$r35_lk10 |" "$L35K10" || true)/$([ -n "$(bundle_val "$r35_bun" 'lane 생략')" ] && printf 생략 || printf 없음)/$(lane_dropped_warn S2 1 "$r35_lk10" "$(bundle_val "$r35_bun" 'lane 생략')" 2>&1 | grep -c . || true)" \
  "0/1/없음/0"
# 공용 투영을 통과한 행은 게이트에서 lane 결정 외에 아무것도 잃지 않고, 넘친 행은 lane
# 결정만 빠진다 — 두 행 모두 게이트의 원인 필드 열한 개와 발견 지문·리뷰 종결을 싣는다.
r35_keys() {  # r35_keys <원장> — 첫 cycle 행이 실은 게이트 필드 수
  local b k n=0
  b=$(r35_body "$1")
  for k in 계기 '수정 경로' '앞 HEAD' '리뷰 HEAD 고정' '리포트 형식' 항목 비불릿 '앵커 없음' '태그 밖' 요약 'HEAD 줄' '발견 지문' '리뷰 종결'; do
    case "$b" in *" | $k="*) n=$((n + 1)) ;; esac
  done
  printf '%s' "$n"
}
check "35: 투영을 통과한 행은 게이트에서 lane 결정 외에 아무것도 잃지 않는다 (R1)" \
  "$(r35_keys "$L35K10")/$(grep -cF "lane 결정=$r35_lk10 |" "$L35K10" || true)" "13/1"
check "35: 투영이 넘치는 행은 lane 결정만 빠진다 (R1)" \
  "$(r35_keys "$L35K40")/$(grep -c 'lane 결정=' "$L35K40" || true)" "13/0"
r35_k_proj=$(r35_in "$L35K10" "$M35" run_gate_call gate_cycle_row_projected_bytes S2 사이클=1 P0=0 P1=0 \
  "리뷰 HEAD=$H35" "리포트 경로=$R35CL4" "lane 결정=$r35_lk10" 2>/dev/null)
check "35: 공용 투영은 게이트가 실제로 쓴 cycle 행보다 짧게 재지 않는다 (R1)" \
  "$([ "${r35_k_proj:-0}" -ge "$(run_row_bytes_of_body "$(r35_body "$L35K10")")" ] && printf 이상 || printf "미만($r35_k_proj)")" "이상"

# --- 드라이버 경로의 계기와 -r2 재파견 (R2) ---
# 드라이버는 계기를 넘기지 않으므로 게이트가 원장 사실에서 도출한다: 사이클 1 은 첫 리뷰,
# 앞 사이클의 P1 이 남았으면 리뷰 P1, 그 사이에 checks 실패가 있으면 CI 실패. 정상 사이클이
# (미상) 을 내면 도출이 빠진 것이다. 한 번 더 파견한 리뷰의 -r2 경로는 정본 대조를 통과한다.
r35_trig() {  # r35_trig <원장> [k] — 그 원장에 드라이버 번들로 쓴 cycle 행의 행 코드/계기
  local rp b
  rp=$(r35_canon "$1" "$R35CL" ${2:+"$2"})
  b=$(r35_in "$1" "$M35" cycle_gate_bundle S2 home 9 "$rp" '[]' 2>/dev/null)
  printf '%s/%s' "$(bundle_val "$b" '행')" \
    "$( { grep '^- `cycle`' "$1" || true; } | tail -1 | sed -n 's/.* | 계기=\([^|]*\) | .*/\1/p')"
}
L35T1=$(r35_led t1)
L35T2=$(r35_led t2 "1:0:1:$R35P1")
L35T3=$(r35_led t3 1:0:0 "- \`checks\` | 세그먼트=S2 | 상태=실패")
L35T4=$(r35_led t4 1:0:0)
check "35: 드라이버 cycle 행의 계기는 첫 리뷰·리뷰 P1·CI 실패로 도출되고 (미상) 이 아니다 (R2)" \
  "$(r35_trig "$L35T1")|$(r35_trig "$L35T2")|$(r35_trig "$L35T3")" "0/첫 리뷰|0/리뷰 P1|0/CI 실패"
r35_r2=$(r35_trig "$L35T4" 2 | cut -d/ -f1)
case "$( { grep '^- `cycle`' "$L35T4" || true; } | tail -1 | sed -n 's/.* | 리포트 경로=\([^|]*\) | .*/\1/p')" in
  */docs/reviews/seg-*-S2-cycle[0-9]*-r2.md) r35_r2="$r35_r2/-r2 경로" ;;
  *) r35_r2="$r35_r2/다른 경로" ;;
esac
check "35: -r2 재파견의 cycle 행이 리포트 경로=…/docs/reviews/seg-<런>-<세그먼트>-cycle<n>-r2.md 로 기록되고 정본 대조를 통과한다 (R2)" \
  "$r35_r2" "0/-r2 경로"
check "35: 서수가 다른 리포트 경로의 cycle 행은 정본 대조에서 거절된다 (R2)" \
  "$(r35_in "$L35T4" "$M35" cycle_gate_bundle S2 home 9 "$R35CL" '[]' 2>/dev/null | bundle_val "$(cat)" '행')" \
  "$r35_vocab"

# --- 리포트 집계와 트리아지 대조 ---
L35AG=$(r35_led ag)
R35BAD="$R35/review-bad.md"; printf '# 리포트\n\n- **발견 요약**: 없음\n' > "$R35BAD"
r35_bun=$(r35_in "$L35AG" "$M35" cycle_gate_bundle S2 home 1 "$R35BAD" '[]' 2>/dev/null)
check "35: 발견 요약 이 정규가 아닌 리포트는 행을 쓰지 않는다 — 드라이버는 집계 부재로 park 한다" \
  "$(bundle_val "$r35_bun" '행')/$(grep -c '^- `cycle`' "$L35AG" || true)" "건너뜀/0"
check "35: 트리아지 집계 대조 — 같으면 0, 수가 없으면 1, 다르면 2" \
  "$(triage_count_mismatch '{"p0_count":1,"p1_count":0,"findings":[{"severity":"P0"}]}' 1 0 >/dev/null; printf %s $?)/$(triage_count_mismatch '{"findings":[]}' 0 0 >/dev/null; printf %s $?)/$(triage_count_mismatch '{"p0_count":0,"p1_count":1,"findings":[{"severity":"P1"}]}' 0 2 >/dev/null; printf %s $?)" \
  "0/1/2"

# --- 머지 직전 다음 단언 ---
r35_merge_in() {
  r35_stubs; R35GH=ok
  seg_alias() { printf 'home'; }; authorized() { return 0; }; pr_checks_settle() { printf '0'; }
  base_fetch() { :; }; base_sha() { printf '%s' "$H35"; }; wt_path() { printf '%s' "$MF_REPO"; }
  local rc=0
  merge_gate S2 seg/r35-S2 >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
r35_merge() {  # r35_merge <갈래> — 종료 코드/머지 호출 수/원장 경로
  local l m rc
  IFS="$(printf '\t')" read -r l m <<EOF35
$(r35_fx "$1")
EOF35
  : > "$R35/gh.log"
  R35RUN="$R35/run-m$1"; mkdir -p "$R35RUN/log" "$R35RUN/halt"
  rc=$(r35_in "$l" "$m" r35_merge_in); R35RUN=""
  printf '%s/%s|%s' "$rc" "$(grep -c 'pr merge' "$R35/gh.log" || true)" "$l"
}
r35_o=$(r35_merge 수정); r35_mq=${r35_o%%|*}; L35MQ=${r35_o#*|}
check "35: 다음 이 수정 이면 머지를 부르지 않고 act 로 park 한다" \
  "$r35_mq/$(r35_parks "$L35MQ" '다음=수정')" "2/0/1"
r35_o=$(r35_merge 머지); r35_mm=${r35_o%%|*}; L35MM=${r35_o#*|}
check "35: 다음 이 머지 면 머지를 한 번 부르고 워크트리를 실은 머지됨 행을 쓴다" \
  "$r35_mm/$( { grep -F '`segment`' "$L35MM" || true; } | grep -F '상태=머지됨' | grep -cF "워크트리=$MF_REPO" || true)" "0/1/1"
# 서버의 PR head 가 마지막 cycle 행의 리뷰 HEAD 가 아니면 — push 전에 끝난 리드 수정
# 뒤에 확인 리뷰가 로컬 커밋을 읽은 경우 — 다음 이 머지 여도 머지를 부르지 않는다.
r35_o=$(R35PRHEAD=0123456789abcdef0123456789abcdef01234567 r35_merge 머지); r35_mh=${r35_o%%|*}; L35MH=${r35_o#*|}
check "35: PR head 가 리뷰 HEAD 가 아니면 다음 이 머지 여도 머지를 부르지 않고 act 로 park 한다" \
  "$r35_mh/$(r35_parks "$L35MH" "PR head 0123456789abcdef0123456789abcdef01234567 가 마지막 cycle 행의 리뷰 HEAD $H35 와 다르다")" "2/0/1"

# --- 머지됨 행의 착지 선언 다이제스트 ---
# 게이트는 스텁이 아닌 `run_gate_call` 의 자식 셸에서 돈다. 그 셸은 run.sh 를 다시
# 소싱해 DOC 를 비우므로, 부모가 넘긴 문서 문맥이 없으면 게이트는 다이제스트를 찍지
# 못한다. 거절 갈래는 원장에 없는 선행으로 게이트 거절을 일으켜 드라이버 기록자의
# 대체 행을 본다.
R35LD="$R35/landed.md"; r34_doc "$R35LD.src" 머지
sed 's/SA/S2/g; s/SB/S3/g' "$R35LD.src" > "$R35LD"
R35LDD=$(slice_decl_digest "$R35LD" S2)
check "35: 착지 다이제스트 픽스처는 S2 를 선언하는 동결 선언통치 문서다 (아래가 공허하지 않다)" \
  "$(slicing_branch "$R35LD")/$(printf '%s' "$R35LDD" | grep -cE '^[0-9a-f]{64}$' || true)" "선언통치/1"
r35_landed_in() {  # r35_landed_in [거절] — 동결 문서 문맥으로 merge_gate 를 돌리고 stderr 를 남긴다
  r35_stubs; R35GH=ok
  DOC="$R35LD"; DOC_KEY="${R35LD#/}"; DOC_DIR="$R35"
  seg_alias() { printf 'home'; }; authorized() { return 0; }; pr_checks_settle() { printf '0'; }
  base_fetch() { :; }; base_sha() { printf '%s' "$H35"; }; wt_path() { printf '%s' "$MF_REPO"; }
  if [ "${1:-}" = 거절 ]; then plan_deps() { printf 'SZ'; }; fi
  local rc=0
  merge_gate S2 seg/r35-S2 >/dev/null 2>"$R35/landed-$1.err" || rc=$?
  printf '%s' "$rc"
}
r35_landed() {  # r35_landed <수락|거절> — 종료 코드|원장
  local l
  l=$(r35_led "ld-$1" 1:0:0)
  : > "$R35/gh.log"
  R35RUN="$R35/run-ld-$1"; mkdir -p "$R35RUN/log" "$R35RUN/halt"
  printf '%s|%s' "$(r35_in "$l" "$M35" r35_landed_in "$1")" "$l"
  R35RUN=""
}
r35_o=$(r35_landed 수락); r35_la=${r35_o%%|*}; r35_lar=$(r34_last "${r35_o#*|}" S2)
check "35: 게이트가 받아들인 머지됨 행은 동결 문서의 착지 선언 다이제스트와 선행 을 싣는다" \
  "$r35_la/$(r34_field "$r35_lar" '상태')/$(r34_field "$r35_lar" '선언 다이제스트')/$(r34_field "$r35_lar" '선행')/$(grep -c '머지됨 행을 거절' "$R35/landed-수락.err" || true)" \
  "0/머지됨/$R35LDD/없음/0"
r35_o=$(r35_landed 거절); r35_lr=${r35_o%%|*}; r35_lrr=$(r34_last "${r35_o#*|}" S2)
check "35: 게이트가 거절하면 경고하고 드라이버 기록자의 머지됨 행이 같은 다이제스트와 선행 을 싣는다" \
  "$r35_lr/$(r34_field "$r35_lrr" '상태')/$(r34_field "$r35_lrr" '선언 다이제스트')/$(r34_field "$r35_lrr" '선행')/$(grep -c '머지됨 행을 거절' "$R35/landed-거절.err" || true)" \
  "0/머지됨/$R35LDD/SZ/1"

# --- 리뷰 파견의 --slice 와 수정 사이클의 지시 ---
R35SLI="$R35/slice.md"
printf '# s\n\n## 구현 슬라이싱\n\n**슬라이스 수**: 1\n\n### 슬라이스 S2\n\n**스킬**: implement\n**레포**: `o/r`\n**선언 파일**: `a.txt`\n**선행**: 없음\n**절단점**: 머지\n' > "$R35SLI"
printf '# s\n' > "$R35/noslice.md"
check "35: 선언통치 문서에서만 리뷰 파견에 --slice <세그먼트> 를 단다" \
  "$(slicing_branch "$R35SLI")|$(DOC="$R35SLI" review_slice_flag S2)|$(DOC="$R35/noslice.md" review_slice_flag S2)" \
  "선언통치| --slice S2|"
r35_sc=$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER")
check "35: 첫 리뷰는 --slice 를 고른 값으로, 복구 리뷰는 그대로 싣는다" \
  "$(printf '%s\n' "$r35_sc" | grep -cF 'slice_flag=$(review_slice_flag "$seg")' || true)/$(printf '%s\n' "$r35_sc" | grep -cF -- '--report-path $rp$slice_flag$rscope' || true)/$(grep -c 'review-unattended .*--recover.*\$(review_slice_flag "\$seg")' "$DRIVER" || true)" \
  "1/1/1"
check "35: 수정 대상 지시는 사이클 2 부터, 앞 사이클 리포트가 있을 때만 구현 지시에 붙는다" \
  "$(printf '%s\n' "$r35_sc" | grep -cF '[ "$cycle" -lt 2 ] || [ -z "$prev_rp" ] || fix_target=" · 수정 대상: $prev_rp 의 P0·P1"' || true)/$(printf '%s\n' "$r35_sc" | grep -cF '선언 파일: $files$(dispatch_surface_note "$seg")$fix_target' || true)" \
  "1/4"
check "35: 새 프로세스 재시도와 크래시 재시도도 첫 프롬프트와 같은 수정 대상 꼬리를 싣는다" \
  "$(printf '%s\n' "$r35_sc" | grep -cF '재시도) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target' || true)/$(printf '%s\n' "$r35_sc" | grep -cF '재시도) · 선언 파일: $files$(dispatch_surface_note "$seg")\"' || true)" \
  "2/0"

# --- 리뷰 파견의 --expand: 계획의 review_expand 를 고정 순서로 싣는다 ---
# 리뷰 줄과 복구 리뷰 줄은 계획이 연 분야를 싣고, 리드 수정 줄은 싣지 않는다 — 리드
# 수정은 상한 리포트의 발견만 고치고 분야를 새로 열지 않는다.
r35_xm() {  # r35_xm <파일> <계획 json> — 실행 계획 블록 하나의 매니페스트
  printf '# m\n\n## 실행 계획\n\n```json\n%s\n```\n' "$2" > "$1"
}
r35_xm "$R35/expand-both.md" '{"steps":[],"review_expand":["문서표현","요구","문서표현"],"review_expand_rationale":"x"}'
r35_xm "$R35/expand-none.md" '{"steps":[],"review_expand":[],"review_expand_rationale":""}'
r35_xm "$R35/expand-old.md" '{"steps":[]}'
check "35: 리뷰 줄의 --expand 는 계획의 분야를 요구·문서표현 순서로 한 번씩, 빈 값과 키 없음에는 붙지 않는다" \
  "$(MANIFEST="$R35/expand-both.md" review_expand_flag)|$(MANIFEST="$R35/expand-none.md" review_expand_flag)|$(MANIFEST="$R35/expand-old.md" review_expand_flag)" \
  " --expand 요구,문서표현||"
check "35: 첫 리뷰 줄과 복구 리뷰 줄은 --expand 를 싣고, 리드 수정 줄은 싣지 않는다" \
  "$(printf '%s\n' "$r35_sc" | grep -cF -- '--report-path $rp$slice_flag$rscope$(review_expand_flag) \"설계는 $(doc_arg)\"' || true)/$(grep -cF -- '${recheck:+ --recheck $recheck}$(review_expand_flag) \"설계는 $(doc_arg)\"' "$DRIVER" || true)/$( { grep -F -- '--lead-fix $crp' "$DRIVER" || true; } | grep -c 'review_expand_flag' || true)" \
  "1/1/0"
check "35: 한도-형상 회수 뒤 재파견도 첫 프롬프트와 같은 수정 대상 꼬리를 싣는다" \
  "$(printf '%s\n' "$r35_sc" | grep -cF '회수 후 재파견) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target' || true)/$(printf '%s\n' "$r35_sc" | grep -cF '회수 후 재파견) · 선언 파일: $files$(dispatch_surface_note "$seg")\"' || true)" \
  "1/0"

# --- 사이클 루프: 마지막 사이클의 수렴, 다른 슬라이스 몫 거절, 복구 리포트의 리뷰 HEAD ---
# 진짜 segment_cycle 을 돌린다. 스텁은 스테이지·판단·워크트리·머지 게이트와 cycle 번들뿐이고,
# 번들은 호출 순서대로 미리 쓴 묶음(bq-1, bq-2 …)을 내며, 처분은 R35_DISPO 의 사이클별 값이다.
# 게이트가 그 묶음을 실제로 낸다는 것은 아래 번들 단언이 따로 본다.
R35SR="$R35/review-slice.md"
{
  printf '# 코드 리뷰 리포트\n\n- **리뷰 HEAD**: `%s`\n' "$H35"
  printf -- '- **발견 요약**: 🔴 P0 0건 | 🟠 P1 0건 | 🟡 P2 0건 | 🟢 P3 0건\n'
  printf -- '- **다른 슬라이스 몫**: 1건 (집계 제외)\n'
  printf '\n## 다른 슬라이스 몫 (집계 제외)\n\n- **[c]** **[P1]** `x.sh:1` d — r\n    - **배정**: 슬라이스 S9 — 「줄」\n'
} > "$R35SR"
L35SR=$(r35_led sr)
r35_bun=$(r35_in "$L35SR" "$M35" cycle_gate_bundle S2 home 1 "$R35SR" '[]' 2>/dev/null)
check "35: 착지할 슬라이스가 아닌 곳에 배정한 리포트는 행 없이 거절되고 번들이 몫 거절 을 표시한다" \
  "$(bundle_val "$r35_bun" '행')/$(bundle_val "$r35_bun" '몫 거절')/$(grep -c '^- `cycle`' "$L35SR" || true)" \
  "$r35_vocab/1/0"
r35_bun=$(r35_in "$L35SR" "$M35" cycle_gate_bundle S2 home 1 "$R35/review-bad.md" '[]' 2>/dev/null)
check "35: 몫 거절 표시는 다른 슬라이스 몫 거절에만 붙는다" "$(bundle_val "$r35_bun" '몫 거절')" ""

r35_loop_in() {
  r35_stubs
  local fn rc=0
  for fn in segment_cycle review_redo_reason; do
    eval "$(awk -v h="${fn}() {" 'index($0, h) == 1 { on = 1 } on { print } on && /^}/ { exit }' "$DRIVER")"
  done
  SLUG=r35; BASE="$R35/loop"; DOC="${R35DOC:-}"; RUN_CYCLE_BUDGET=99
  # 리드 수정(S5F)의 스텁은 상한 리포트(P0 1·P1 1)를 두고, R35_LFREC 대로 수정 기록을
  # 쓴다 — full 은 두 항목, part 는 한 항목, none 은 쓰지 않는다. R35_LFDIRT 면 끝난 뒤
  # 선언 밖 파일이 남은 것으로 친다.
  # S1R 의 스트림은 R35_RVV 가 있으면 그 판정 줄과 종단 리터럴을 실은 result 객체 하나로,
  # 드라이버가 진짜 판정 파서(gate_reconverge_verdict)로 읽는다. plan.tsv 는 S2 와,
  # R35_SIB 가 있으면 그 뒤의 끝나지 않은 형제 S3 을 싣는다. 레포·선행 칸은 비워 두어
  # plan.tsv 가 없던 때와 같은 값을 읽힌다.
  printf 'S2\t\ta.txt\t\t\n' > "$RUN_DIR/plan.tsv"
  [ -z "${R35_SIB:-}" ] || printf 'S3\t\tb.txt\t\t\n' >> "$RUN_DIR/plan.tsv"
  stage_spawn() {
    printf '%s %s\n' "$1" "$3" >> "$R35/spawn.log"
    printf '%s %s\n' "$1" "$2" >> "$R35/cwd.log"
    printf '0' > "$RUN_DIR/$1.rc"
    case "$1" in
      S1R:*)
        [ -z "${R35_RVV:-}" ] || jq -cn --arg t "$(printf '판정: %s\n%s' "$R35_RVV" "$LIT_RECONVERGE_TERMINAL")" \
          '{type: "result", num_turns: 1, result: $t}' > "$(stage_log_path "$1")" ;;
      S5:*)
        # 리뷰는 --report-path 에 리포트 파일을 남긴다 — 트리아지 입력 사본이 그 파일을 읽는다.
        local vrp; vrp=$(printf '%s' "$3" | sed -n 's/.*--report-path \([^ ]*\).*/\1/p')
        [ -z "$vrp" ] || { mkdir -p "$(dirname "$vrp")"; [ -f "$vrp" ] || : > "$vrp"; } ;;
      S5F:*)
        local crp; crp=$(printf '%s' "$3" | sed -n 's/.*--lead-fix \([^ ]*\) .*/\1/p')
        mkdir -p "$(dirname "$crp")"; [ -f "$crp" ] || r35_rep "$crp" 1 1
        case "${R35_LFREC:-full}" in
          full) printf -- '- P0-1: 수정됨\n- P1-1: 수정 불가 — 범위 밖\n' > "$(lead_fix_record_path "$crp")" ;;
          part) printf -- '- P0-1: 수정됨\n' > "$(lead_fix_record_path "$crp")" ;;
        esac
        [ -z "${R35_LFDIRT:-}" ] || : > "$R35/lf-dirty" ;;
    esac
  }
  # 루프 머리의 `다음` — R35_NX 가 있으면 호출 순서대로 그 값(`_` 는 공백)을 낸다.
  if [ -n "${R35_NX:-}" ]; then
    review_next_of() {
      local n; n=$(( $(cat "$R35/nx-n" 2>/dev/null || printf '0') + 1 )); printf '%s' "$n" > "$R35/nx-n"
      printf '%s\n' $R35_NX | sed -n "${n}p" | tr '_' ' '
    }
  fi
  continue_or_park() { printf 'continue %s\n' "$1" >> "$R35/spawn.log"; CONTINUE_CLASS=공허한\ 성공; CONTINUE_PARK_REASON=계속소진; return 1; }
  refusal_or_park() { printf 'refusal %s\n' "$1" >> "$R35/spawn.log"; CONTINUE_CLASS=거절\ 종료; CONTINUE_PARK_REASON=거절소진; return 1; }
  # 행은 쓰지 않고 리드 수정 행만 남겨 읽는다.
  ledger_row() { case "$*" in *스테이지=S5F*) printf '%s\n' "$*" >> "$R35/lf-rows.log" ;; esac; }
  park() { printf 'park %s\n' "$*" >> "$R35/spawn.log"; }
  park_router() { printf 'park_router %s\n' "$*" >> "$R35/spawn.log"; }
  seg_alias() { printf 'home'; }; plan_uncell() { printf '%s' "$1"; }; segment_cap() { printf '%s' "$R35CAP"; }
  wt_create() { printf '%s' "$MF_REPO"; }; base_sha() { printf '%s' "$H35"; }; stash_ref() { :; }
  past_deadline() { return 1; }; run_cycles_spend() { printf '1'; }
  with_doc_lock() { return 0; }
  answered_judgment_stage() { :; }; segment_process_b() { return 1; }; s4_attempt_base() { printf '%s' "$H35"; }
  predicate_implement() { return 0; }; predicate_review() { return 0; }
  # 설계 수준 재수렴(S1R) — R35_RCFAIL 이면 종단 리터럴 없이 끝나고, R35_DECLMOVE 면 재수렴
  # 뒤에 읽는 슬라이스 선언 다이제스트가 앞의 것과 다르다.
  predicate_reconverge() { [ -z "${R35_RCFAIL:-}" ]; }
  reconverge_row() { printf 'reconverge_row %s\n' "$*" >> "$R35/spawn.log"; }
  slice_decl_digest() {
    if [ -n "${R35_DECLMOVE:-}" ] && [ -f "$R35/decl-n" ]; then printf 'moved'; else : > "$R35/decl-n"; printf 'same'; fi
  }
  classify_termination() {
    # 리드 수정은 R35_LFCLASS 가 있으면 그 부류, 없으면 술어대로 정상 완료·공허한 성공이다.
    if [ "${1%%:*}" = S5F ]; then
      if [ -n "${R35_LFCLASS:-}" ]; then printf '%s' "$R35_LFCLASS"
      elif [ "$3" = 0 ]; then printf '정상 완료'; else printf '공허한 성공'; fi
      return 0
    fi
    if [ "${1%%:*}" = S5 ] && [ -n "${R35_CRASH:-}" ] && [ ! -f "$R35/crashed" ]; then
      : > "$R35/crashed"; printf '크래시'
    else
      printf '정상 완료'
    fi
  }
  stage_account_of() { :; }; stage_plan_sha256() { :; }; stage_session_id() { printf -- '-'; }
  stage_parent_id() { printf -- '-'; }; stage_effort_rec_of() { printf -- '-'; }
  stage_served_model_of() { printf -- '-'; }; stage_attempt_pinned() { printf '1'; }
  stage_log_path() { case "$1" in S1R:*) printf '%s/s1r.json' "$RUN_DIR" ;; *) printf '/dev/null' ;; esac; }
  fileset_escape() {
    [ -f "$R35/lf-dirty" ] || return 0
    park "$1" cone 무효화 "게이트 park" "선언 밖 파일 편집"; return 1
  }
  stash_attribution_check() { return 0; }
  review_recover() { printf 'recover %s\n' "$4" >> "$R35/spawn.log"; return 0; }
  judgment_result() { printf '{"p0_count":0,"p1_count":0,"findings":[]}'; }
  triage_count_mismatch() { return 0; }
  cycle_gate_bundle() {
    local n; n=$(( $(cat "$R35/bq-n" 2>/dev/null || printf '0') + 1 )); printf '%s' "$n" > "$R35/bq-n"
    printf 'bundle %s\n' "$4" >> "$R35/spawn.log"
    cat "$R35/bq-$n"
  }
  review_disposition() {
    local d; d=$(printf '%s\n' $R35_DISPO | sed -n "${7}p")
    return "${d:-1}"
  }
  ledger_last() { :; }; apply_stage() { return 0; }
  merge_gate() { printf 'merge %s\n' "$1" >> "$R35/spawn.log"; return 0; }
  segment_cycle S2 a.txt >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
# r35_loop <이름> <상한> <처분…> -- <묶음…> — 루프를 돌리고 종료 코드를 낸다. 기록은 spawn.log 에.
r35_loop() {
  local name=$1 cap=$2 dispo="" i=0 b; shift 2
  while [ "$1" != -- ]; do dispo="$dispo $1"; shift; done; shift
  rm -f "$R35"/bq-* "$R35/crashed" "$R35/nx-n" "$R35/lf-dirty" "$R35/decl-n" "$R35"/*.lead-fix.md "$R35"/loop/docs/reviews/*.lead-fix.md "$R35"/docs/reviews/*.lead-fix.md
  : > "$R35/spawn.log"; : > "$R35/cwd.log"; : > "$R35/lf-rows.log"
  for b in "$@"; do i=$((i + 1)); printf '%b' "$b" > "$R35/bq-$i"; done
  R35RUN="$R35/run-loop-$name"; mkdir -p "$R35RUN/log" "$R35RUN/halt"
  # R35_LOOPLEDGER 가 있으면 그 원장으로 돈다 — 루프 머리의 `다음` 을 진짜 게이트가 읽는다.
  R35CAP=$cap R35_DISPO=$dispo r35_in "${R35_LOOPLEDGER:-$(r35_led "loop-$name")}" "$M35" r35_loop_in
  R35RUN=""
}
r35_n() { grep -c -- "$1" "$R35/spawn.log" || true; }
R35BOK="요약=정규\nP0=0\nP1=0\n리뷰 HEAD=$H35\n행=0\n다음=머지\n"
R35BSL="요약=정규\nP0=0\nP1=0\n리뷰 HEAD=$H35\n몫 거절=1\n행=2\n다음=리뷰 없음\n"
R35BNH="요약=정규\nP0=0\nP1=0\n리뷰 HEAD=\n행=건너뜀\n다음=리뷰 없음\n"

r35_lrc=$(r35_loop conv 1 0 -- "$R35BOK")
check "35: 마지막 허용 사이클에서 수렴한 세그먼트는 상한 park 없이 머지로 간다" \
  "$r35_lrc/$(r35_n '^merge S2')/$(r35_n '사이클 예산 소진')" "0/1/0"
r35_lrc=$(r35_loop exhaust 1 11 -- "$R35BOK")
check "35: 수렴하지 못하고 사이클을 다 쓴 세그먼트는 머지하지 않고 상한 park 한다" \
  "$r35_lrc/$(r35_n '^merge S2')/$(r35_n '사이클 예산 소진')" "1/0/1"

# --- 리드 수정(S5F): 상한 뒤 한 번, 다시 띄우지 않고 같은 회차의 확인 리뷰로 간다 ---
# 원장은 상한(2)의 cycle 행 둘이고, 루프 머리의 `다음` 은 진짜 게이트가 읽는다. 상한
# 리포트는 P0 1·P1 1 이라 수정 기록에 두 줄이 있어야 술어가 선다.
R35PQ="$R35/review-cap.md"; r35_rep "$R35PQ" 1 1
L35LF2=$(r35_led lf2 "1:1:1:$R35PQ" "2:1:1:$R35PQ")
L35LFR=$(r35_led lfr "1:1:1:$R35PQ" "2:1:1:$R35PQ" "$R35LF")
r35_lfrun() {  # r35_lfrun <이름> <원장> [VAR=값…] — S5F 수/S4 수/사이클 3 의 S5 수/park 수/종료 코드
  local name=$1 led=$2 rc; shift 2
  rc=$( for a in "$@"; do export "${a?}"; done; R35_LOOPLEDGER="$led" r35_loop "$name" 2 0 0 0 -- "$R35BOK" )
  printf '%s/%s/%s/%s/%s' "$(r35_n '^S5F:S2:3 ')" "$(r35_n '^S4:')" "$(r35_n '^S5:S2:3 ')" "$(r35_n '^park')" "$rc"
}
r35_lfrow() { grep -c -- "$1" "$R35/lf-rows.log" || true; }
r35_o=$(r35_lfrun lf-full "$L35LF2")
check "35: 상한 뒤 다음=리드 수정 이면 S4 없이 S5F 하나와 같은 회차의 확인 리뷰 하나가 뜨고 머지로 간다" "$r35_o" "1/0/1/0/0"
check "35: S5F 는 세그먼트 워크트리에서 상한 리포트를 --lead-fix 로 받고, 확인 리뷰는 --recheck 로 받는다" \
  "$(grep -c "^S5F:S2:3 $MF_REPO\$" "$R35/cwd.log" || true)/$(grep '^S5F:S2:3 ' "$R35/spawn.log" | grep -cF -- "--lead-fix $R35PQ " || true)/$(grep '^S5:S2:3 ' "$R35/spawn.log" | grep -cF -- "--recheck $R35PQ" || true)" \
  "1/1/1"
check "35: 확인 리뷰는 리드 수정이 커밋한 바로 그 세그먼트 워크트리에서 뜬다" \
  "$(grep -c "^S5:S2:3 $MF_REPO\$" "$R35/cwd.log" || true)" "1"
check "35: 수정 기록이 항목마다 한 줄이면 S5F 행은 종류 lead-fix · 술어 0 · 정상 완료다" \
  "$(r35_lfrow '종류=lead-fix')/$(r35_lfrow '아티팩트 술어 결과=0')/$(r35_lfrow '종단 부류=정상 완료')" "1/1/1"
r35_o=$(r35_lfrun lf-none "$L35LF2" R35_LFREC=none)
check "35: 수정 기록을 쓰지 않은 S5F 는 술어 1 · 공허한 성공이고, 계속이 소진돼도 다시 띄우지 않고 확인 리뷰로 간다" \
  "$r35_o/$(r35_lfrow '아티팩트 술어 결과=1')/$(r35_lfrow '종단 부류=공허한 성공')/$(r35_n '^continue S5F:S2:3')" "1/0/1/0/0/1/1/1"
r35_o=$(r35_lfrun lf-part "$L35LF2" R35_LFREC=part)
check "35: 일부 항목만 쓴 수정 기록도 술어 1 · 공허한 성공이고 확인 리뷰로 간다" \
  "$r35_o/$(r35_lfrow '아티팩트 술어 결과=1')/$(r35_lfrow '종단 부류=공허한 성공')" "1/0/1/0/0/1/1"
r35_o=$(r35_lfrun lf-refusal "$L35LF2" R35_LFREC=none "R35_LFCLASS=거절 종료")
check "35: 거절로 끝난 S5F 는 재부착이 소진돼도 다시 띄우지 않고 확인 리뷰로 간다" \
  "$r35_o/$(r35_n '^refusal S5F:S2:3')" "1/0/1/0/0/1"
r35_o=$(r35_lfrun lf-crash "$L35LF2" R35_LFREC=none R35_LFCLASS=크래시)
check "35: 크래시한 S5F 는 다시 띄우지 않고 확인 리뷰로 간다" "$r35_o" "1/0/1/0/0"
r35_o=$(r35_lfrun lf-halt "$L35LF2" "R35_LFCLASS=의도된 park")
check "35: 중단 기록으로 끝난 S5F 는 확인 리뷰 없이 park 한다" "$r35_o" "1/0/0/1/1"
r35_o=$(r35_lfrun lf-dirty "$L35LF2" R35_LFDIRT=1)
check "35: 선언 밖 파일을 남긴 S5F 는 확인 리뷰 없이 park 한다" "$r35_o" "1/0/0/1/1"
r35_o=$(r35_lfrun lf-resume "$L35LFR")
check "35: 리드 수정 행이 이미 있는 원장으로 재개하면 S4·S5F 없이 확인 리뷰만 돈다" "$r35_o" "0/0/1/0/0"
check "35: 재개된 확인 리뷰도 원장의 상한 리포트를 --recheck 로 받는다" \
  "$(grep '^S5:S2:3 ' "$R35/spawn.log" | grep -cF -- "--recheck $R35PQ" || true)" "1"
# 한 프로세스 안에서 상한까지 구현한 뒤의 회차 — 행을 쓰지 않는 스텁이라 루프 머리의 `다음` 을 순서대로 준다.
r35_lrc=$(R35_NX="리뷰_없음 리드_수정" r35_loop lf-fresh 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 상한 회차 뒤 같은 프로세스의 다음 회차가 S5F 와 확인 리뷰를 띄우고 머지로 간다" \
  "$r35_lrc/$(r35_n '^S4:S2:1 ')/$(r35_n '^S5:S2:1 ')/$(r35_n '^S5F:S2:2 ')/$(r35_n '^S4:S2:2')/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')/$(r35_n '^park')" \
  "0/1/1/1/0/1/1/0"

# --- 사다리의 재수렴·재구현 회차 ---
# 재수렴 회차는 마지막 리포트를 「설계 수준 잔여」 범위로 S1R 에 넘기고, 슬라이스 선언이
# 그대로면 같은 세그먼트를 그 회차 번호로 재구현·확인 리뷰한다. 선언이 옮겨졌으면 재계획
# 경로(반환 2)로 가고 구현을 띄우지 않는다. 종단 리터럴 없이 끝난 재수렴은 행만 남기고
# 다음 회차가 같은 번호로 리드 수정을 띄운다. 재구현 회차는 S4 를 마지막 리포트와 함께 띄운다.
r35_lrc=$(R35_NX="리뷰_없음 재수렴" r35_loop rcv-same 1 11 0 -- "$R35BOK" "$R35BOK")
r35_s1r=$(grep '^S1R:S2:2 ' "$R35/spawn.log" | sed -n 1p)
check "35: 재수렴 회차는 마지막 리포트를 설계 수준 잔여 범위로 S1R 에 넘긴다" \
  "$(r35_n '^S1R:S2:2 ')/$(printf '%s' "$r35_s1r" | grep -c '/cc-cmds:design-reconverge .*"설계 수준 잔여 /.*-cycle1\.md"' || true)/$(r35_n '^reconverge_row S2 S1R:S2:2$')" \
  "1/1/1"
check "35: 슬라이스 선언이 그대로인 재수렴 뒤에는 같은 회차가 재구현·확인 리뷰를 띄우고 머지로 간다" \
  "$r35_lrc/$(r35_n '^S4:S2:2 ')/$(grep '^S4:S2:2 ' "$R35/spawn.log" | grep -c '수정 대상: /.*-cycle1\.md 의 P0·P1' || true)/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')/$(r35_n '^park')" \
  "0/1/1/1/1/0"
r35_lrc=$(R35_DECLMOVE=1 R35_NX="리뷰_없음 재수렴" r35_loop rcv-moved 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 재수렴이 슬라이스 선언을 옮기면 재계획(2)으로 가고 구현을 띄우지 않는다" \
  "$r35_lrc/$(r35_n '^S1R:S2:2 ')/$(r35_n '^S4:S2:2 ')/$(r35_n '^merge S2')" "2/1/0/0"
# 결함을 고친 재수렴은 구속면을 움직이므로 거의 항상 `재설계 필요` 를 낸다. 그 판정은 이미
# 계획을 세운(plan_sha256 구현 행이 있는) 끝나지 않은 다른 세그먼트가 있을 때만 재계획(2)이고,
# 혼자이거나 뒤 세그먼트가 계획만 된 세그먼트는 같은 회차에서 재구현한다 — 같은 원장에서
# 라우터의 replan_due[] 가 그 형제를 담지 않아 판정표가 `재구현` 을 내는 것과 같은 결말이다.
r35_lrc=$(R35_RVV="재설계 필요" R35_NX="리뷰_없음 재수렴" r35_loop rcv-redesign 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 형제가 없는 세그먼트의 재수렴이 재설계 필요로 끝나면 같은 회차가 재구현·확인 리뷰를 띄우고 머지로 간다" \
  "$r35_lrc/$(r35_n '^S1R:S2:2 ')/$(r35_n '^S4:S2:2 ')/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')/$(r35_n '^park')" "0/1/1/1/1/0"
r35_lrc=$(R35_SIB=1 R35_RVV="재설계 필요" R35_NX="리뷰_없음 재수렴" r35_loop rcv-redesign-sib 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 뒤 형제가 계획만 된 세그먼트의 재수렴이 재설계 필요로 끝나면 같은 회차가 재구현·확인 리뷰를 띄우고 머지로 간다" \
  "$r35_lrc/$(r35_n '^S1R:S2:2 ')/$(r35_n '^S4:S2:2 ')/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')/$(r35_n '^park')" "0/1/1/1/1/0"
L35SIBP=$(r35_led loop-rcv-redesign-sibplan "- \`stage-result\` | 세그먼트=S3 | 스테이지=S4 | plan_sha256=$(printf '%064d' 0) | 종단 부류=정상 완료")
r35_lrc=$(R35_LOOPLEDGER="$L35SIBP" R35_SIB=1 R35_RVV="재설계 필요" R35_NX="리뷰_없음 재수렴" r35_loop rcv-redesign-sibplan 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 계획을 가진 끝나지 않은 형제가 있으면 재설계 필요는 재계획(2)으로 가고 구현을 띄우지 않는다" \
  "$r35_lrc/$(r35_n '^S1R:S2:2 ')/$(r35_n '^S4:S2:2 ')/$(r35_n '^merge S2')" "2/1/0/0"
r35_lrc=$(R35_SIB=1 R35_RVV="불필요" R35_NX="리뷰_없음 재수렴" r35_loop rcv-unneeded-sib 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 형제가 있어도 불필요로 끝난 재수렴은 같은 세그먼트를 재구현한다" \
  "$r35_lrc/$(r35_n '^S4:S2:2 ')/$(r35_n '^merge S2')" "0/1/1"
r35_lrc=$(R35_RCFAIL=1 R35_NX="리뷰_없음 재수렴 리드_수정" r35_loop rcv-fail 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 종단 리터럴 없이 끝난 재수렴은 공허한 성공 행을 남기고 같은 번호의 리드 수정으로 이어진다" \
  "$r35_lrc/$(r35_n '^reconverge_row S2 S1R:S2:2 공허한 성공$')/$(r35_n '^S4:S2:2 ')/$(r35_n '^S5F:S2:2 ')/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')" \
  "0/1/0/1/1/1"
r35_lrc=$(R35_NX="리뷰_없음 재구현" r35_loop reimpl 1 11 0 -- "$R35BOK" "$R35BOK")
check "35: 재구현 회차는 S1R·S5F 없이 S4 를 마지막 리포트와 함께 띄우고 확인 리뷰로 간다" \
  "$r35_lrc/$(r35_n '^S1R:')/$(r35_n '^S5F:')/$(grep '^S4:S2:2 ' "$R35/spawn.log" | grep -c '수정 대상: /.*-cycle1\.md 의 P0·P1' || true)/$(r35_n '^S5:S2:2 ')/$(r35_n '^merge S2')" \
  "0/0/0/1/1/1"

r35_lrc=$(R35DOC="$R35SLI" r35_loop slice 1 0 -- "$R35BSL" "$R35BOK")
check "35: 다른 슬라이스 몫 거절은 --slice 없는 리뷰 한 번으로 받고, 그 리포트로 머지까지 간다" \
  "$r35_lrc/$(r35_n '^S5:S2:1 ')/$(grep '^S5:S2:1 ' "$R35/spawn.log" | sed -n 1p | grep -c -- '--slice S2' || true)/$(grep '^S5:S2:1 ' "$R35/spawn.log" | sed -n 2p | grep -c -- '--slice' || true)/$(grep '^S5:S2:1 ' "$R35/spawn.log" | sed -n 2p | grep -c -- '-cycle1-r2\.md' || true)/$(r35_n '^bundle .*-cycle1-r2\.md')/$(r35_n '^merge S2')/$(r35_n '^park')" \
  "0/2/1/0/1/1/1/0"
r35_lrc=$(R35DOC="$R35SLI" r35_loop slice2 1 0 -- "$R35BSL" "$R35BSL")
check "35: 다시 파견한 리뷰도 몫 거절이면 세 번째를 보내지 않고 park 한다" \
  "$r35_lrc/$(r35_n '^S5:S2:1 ')/$(r35_n 'cycle 행 거절(rc=2) — 다른 슬라이스 몫 거절 뒤')/$(r35_n '^merge S2')" "1/2/1/0"
r35_lrc=$(r35_loop noslice 1 0 -- "$R35BSL")
check "35: --slice 를 싣지 않은 리뷰의 거절은 다시 파견하지 않고 park 한다" \
  "$r35_lrc/$(r35_n '^S5:S2:1 ')/$(r35_n 'cycle 행 거절(rc=2)')" "1/1/1"

r35_lrc=$(R35_CRASH=1 r35_loop recov 1 0 -- "$R35BNH" "$R35BOK")
check "35: 깨끗한 복구 리포트에 리뷰 HEAD 가 없으면 리뷰를 한 번 다시 파견하고 그 리포트로 머지까지 간다" \
  "$r35_lrc/$(r35_n '^recover ')/$(r35_n '^S5:S2:1 ')/$(r35_n '^bundle .*-cycle1-r2\.md')/$(r35_n '리뷰 리포트 집계 부재')/$(r35_n '^merge S2')" \
  "0/1/2/1/0/1"
r35_lrc=$(R35_CRASH=1 r35_loop recov2 1 0 -- "$R35BNH" "$R35BNH")
check "35: 다시 파견한 리뷰에도 리뷰 HEAD 가 없으면 집계 부재로 park 한다" \
  "$r35_lrc/$(r35_n '^S5:S2:1 ')/$(r35_n '리뷰 리포트 집계 부재 — 복구 리포트에 리뷰 HEAD 없음 뒤')" "1/2/1"
r35_lrc=$(r35_loop nohead 1 0 -- "$R35BNH")
check "35: 복구를 거치지 않은 리포트의 리뷰 HEAD 부재는 다시 파견하지 않고 park 한다" \
  "$r35_lrc/$(r35_n '^S5:S2:1 ')/$(r35_n '리뷰 리포트 집계 부재')" "1/1/1"

check "35: 이 절의 어느 호출도 스텁 밖의 gh 에 닿지 않았다" \
  "$(cat "$R35/gh-unstubbed.log" 2>/dev/null | grep -c . || true)" "0"

# ---------------------------------------------------------------------------
# 36. P0 잔존 후속 런의 첫 단계(S0) — 앞 런의 끝을 읽고 갈래를 골라 실행한다
#
# `s0_arm` 을 드라이버를 새로 소싱한 자식 셸에서 부른다. 원장 쓰기·park·기동·게이트
# 호출은 스텁이고, 갈래 판단은 진짜 `judgment_call` 이 스텁 CLI 를 부른다 — 그래서
# CLI 가 받은 argv 와 판단 입력 파일을 그대로 단언할 수 있다. 픽스처마다 앞 런의 원장,
# 상한 리포트 둘, 인터뷰 기록, 설계 문서, 감사 리포트 둘을 새로 깐다.
# ---------------------------------------------------------------------------
S0W="$WORK/s0"; rm -rf "$S0W"; mkdir -p "$S0W"
S0STUBS="$S0W/stubs.sh"
cat > "$S0STUBS" <<'S0EOF'
ledger_row() {
  local s="$1" l f; shift; l="- \`$s\`"
  for f in "$@"; do l="$l | $f"; done
  printf '%s\n' "$l" >> "$RUN_DIR/led.md"
}
run_section_rows() { awk -v p="- \`$1\` " 'index($0, p) == 1' "$RUN_DIR/led.md" 2>/dev/null; }
park() { printf '%s\n' "$*" >> "$RUN_DIR/park.log"; }
park_router() { printf 'router %s\n' "$*" >> "$RUN_DIR/park.log"; }
stage_spawn() { printf '%s %s\n' "$1" "$3" >> "$RUN_DIR/spawn.log"; printf '0' > "$RUN_DIR/$1.rc"; }
stage_wait_all() { :; }; spawn_lineage_release() { :; }
predicate_reconverge() { return "${S0_PREDRC:-0}"; }
classify_termination() { if [ "$3" = 0 ]; then printf '정상 완료'; else printf '크래시'; fi; }
reconverge_row() { ledger_row 'stage-result' "세그먼트=$1" "파견 id=$2" "종류=reconverge" "종단 부류=${3:-정상 완료}"; }
report_append() { :; }; log() { :; }
halt_record_path() { printf '%s' "$RUN_DIR/halt/$1.md"; }
home_alias() { printf h; }; alias_root() { printf '%s' "$S0_ROOT"; }; doc_arg() { printf '%s' "$DOC"; }
manifest_plan_field() { printf '%s' "${S0_DESREQ:-true}"; }
manifest_preauth_rows() {
  # The provenance row a re-kickoff writes; `S0_PROV=4` drops `원인=`, the
  # four-field row a person's own re-kickoff writes.
  if [ "${S0_PROV:-}" = 4 ]; then
    printf -- '- `사전 인가` | 이어받은 런=PRED | 매니페스트 sha256=m | 인가 기록 sha256=g\n'
  else
    printf -- '- `사전 인가` | 이어받은 런=PRED | 매니페스트 sha256=m | 인가 기록 sha256=g | 원인=%s\n' "$S0_CAUSE"
  fi
  [ "${S0_IROW:-1}" = 1 ] || return 0
  printf -- '- `사전 인가` | 인터뷰 기록=docs/pipeline-run/ROOT.interview.md | sha256=%s\n' "$S0_ISHA"
}
manifest_design_skill() { printf '%s' "${S0_SKILL:-design-discuss-unattended}"; }
manifest_intent_line() { printf '의도'; }
run_gate_call() {
  case "$1" in
    gate_chain_verify) printf 'verify %s %s\n' "$2" "$3" >> "$RUN_DIR/gate.log"; return "${S0_CV:-0}" ;;
    gate_rekick_p0_residual)
      printf 'select %s %s\n' "$2" "$3" >> "$RUN_DIR/gate.log"
      [ -n "${S0_SEL:-}" ] || return 1
      printf '%s' "$S0_SEL" ;;
    *) return 9 ;;
  esac
}
S0EOF
cat > "$S0W/cli" <<'S0EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$S0_ARGV"
printf 'x\n' >> "$S0_CALLS"
case "$S0_ANS" in
  FAIL) printf '%s\n' '{"subtype":"error_max_turns"}' ;;
  *) printf '{"subtype":"success","structured_output":%s}\n' "$S0_ANS" ;;
esac
S0EOF
chmod +x "$S0W/cli"
s0_fix() {  # s0_fix <name> — a fresh fixture directory; S0_SEL and S0_ISHA follow it
  local d="$S0W/$1"
  rm -rf "$d"; mkdir -p "$d/run/log" "$d/mf" "$d/doc" "$d/rep" "$d/base/docs/design-audit"
  # A carries the review template's sub-line spelling; B carries an unbolded
  # one, which the template does not write and the count must not read.
  printf '# 리포트 A\n\n## 🔴 P0\n\n- 결함 하나\n    - **결함 수준**: 설계 — 구속 문면을 고친다\n\n## 🟠 P1\n\n- 덜한 것\n    - **결함 수준**: 구현 — 코드만 고친다\n' > "$d/rep/A.md"
  printf '# 리포트 B\n\n## 🔴 P0\n\n- 결함 둘\n  - 결함 수준: 설계\n\n## 메모\n' > "$d/rep/B.md"
  printf -- '- `run` | run-id=PRED\n- `stage-result` | 세그먼트=segB | 파견 id=S1R:segB:2 | 종류=reconverge | 종단 부류=정상 완료\n' > "$d/mf/PRED.md"
  : > "$d/mf/PRED.plan.md"
  printf '인터뷰 본문\n' > "$d/mf/ROOT.interview.md"
  printf '# 설계\n\n설계 본문\n' > "$d/doc/design.md"
  : > "$d/base/docs/design-audit/design.md"; : > "$d/base/docs/design-audit/design.reader-1.md"
  S0D="$d"
  S0_SEL="segA	$d/rep/A.md
segB	$d/rep/B.md"
  S0_ISHA=$(shasum -a 256 "$d/mf/ROOT.interview.md" | cut -d' ' -f1)
}
s0_run() {  # s0_run — one S0 entry in the fixture $S0D; stdout → $S0D/out
  env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL \
    S0_ARGV="$S0D/argv.txt" S0_CALLS="$S0D/calls" S0_ROOT="$S0D" S0_CLI="$S0W/cli" \
    S0_CAUSE="${S0_CAUSE:-P0잔존}" S0_ANS="${S0_ANS:-}" S0_SEL="$S0_SEL" S0_ISHA="$S0_ISHA" \
    S0_DESREQ="${S0_DESREQ:-true}" S0_IROW="${S0_IROW:-1}" S0_SKILL="${S0_SKILL:-design-discuss-unattended}" \
    S0_CV="${S0_CV:-0}" S0_PREDRC="${S0_PREDRC:-0}" S0_PROV="${S0_PROV:-}" \
    bash -c 'drv="$1"; d="$2"; stubs="$3"; set --; . "$drv"; set +e; . "$stubs"
             RUN_DIR="$d/run"; RUN_ID=RUN; MANIFEST="$d/mf/RUN.plan.md"; DOC="$d/doc/design.md"
             DOC_BASE="$d/base"; DOC_SLUG=design; CLI_BIN="$S0_CLI"
             s0_arm; printf "rc=%s\n" "$?"
             printf "cmd=%s\n" "$(design_stage_cmd design-discuss-unattended)"
             printf "halt=%s\n" "${RUN_END_HALT_STAGE:-}"' _ "$DRIVER" "$S0D" "$S0STUBS" > "$S0D/out" 2>"$S0D/err"
}
s0_out() { sed -n "s/^$1=//p" "$S0D/out"; }
s0_n() {  # s0_n <file under the fixture> <fixed string> — matching lines, 0 for an absent file
  { grep -F -- "$2" "$S0D/$1" 2>/dev/null || true; } | grep -c . || true
}
s0_lines() { { cat "$S0D/$1" 2>/dev/null || true; } | grep -c . || true; }
S0RV='{"branch":"재수렴","rationale":"국소 결함이다","cited":[]}'
S0RD='{"branch":"재설계","rationale":"구조가 낳는다","cited":["결함 하나"]}'

# 원인이 다른 후속 런은 S0 을 지나치기만 한다.
s0_fix plain; S0_CAUSE=결함 s0_run
check "36: 출처 행 원인이 P0잔존 이 아니면 S0 은 게이트도 판단도 부르지 않고 행도 쓰지 않는다" \
  "$(s0_out rc)/$(s0_lines run/gate.log)/$(s0_lines calls)/$(s0_lines run/led.md)" "0/0/0/0"
# 사람이 직접 재킥오프한 런의 네 필드 출처 행에는 `원인=` 이 없다.
s0_fix four; S0_PROV=4 s0_run
check "36: 원인= 없는 네 필드 출처 행은 S0 을 켜지 않고 게이트도 판단도 부르지 않고 행도 쓰지 않는다" \
  "$(s0_out rc)/$(s0_lines run/gate.log)/$(s0_lines calls)/$(s0_lines run/led.md)/$(s0_lines run/spawn.log)" "0/0/0/0/0"

# 재수렴 — 판단 한 번, 선택 행 하나, P0 세그먼트마다 재수렴 하나.
s0_fix rv; S0_ANS="$S0RV" s0_run
check "36: 재수렴 답은 판단 한 번에 선택 행 하나를 쓰고 세그먼트마다 S0R 재수렴을 띄운다" \
  "$(s0_out rc)/$(s0_lines calls)/$(s0_n run/led.md '`자율 승인` | kind=rekick-branch | 갈래=재수렴 | 근거=국소 결함이다')/$(s0_lines run/spawn.log)" \
  "0/1/1/2"
check "36: 재수렴은 상한 리포트를 「상한 P0 잔여」 범위로 넘기고 원장 순서를 따른다" \
  "$(sed -n 1p "$S0D/run/spawn.log")|$(sed -n 2p "$S0D/run/spawn.log" | cut -d' ' -f1)" \
  "S0R:segA:reconverge /cc-cmds:design-reconverge $S0D/doc/design.md \"상한 P0 잔여 $S0D/rep/A.md\"|S0R:segB:reconverge"
check "36: 선택 행이 판단 입력의 sha256 과 목적지를 싣는다" \
  "$(s0_n run/led.md "입력 sha256=$(shasum -a 256 "$S0D/run/rekick-branch.input.md" | cut -d' ' -f1) | 목적지=S0R:segA:reconverge, S0R:segB:reconverge")" "1"
check "36: 두 재수렴이 정상 완료 행을 남긴다" \
  "$(s0_n run/led.md '| 종류=reconverge | 종단 부류=정상 완료')" "2"
check "36: 앞 런 원장의 사슬을 검증하고 그 원장과 매니페스트로 선택자를 부른다" \
  "$(s0_n run/gate.log "verify $S0D/mf/PRED.md PRED")/$(s0_n run/gate.log "select $S0D/mf/PRED.md $S0D/mf/PRED.plan.md")" "1/1"
check "36: 선택자 출력이 rekick-p0.tsv 에 그대로 남는다" "$(cat "$S0D/run/rekick-p0.tsv" 2>/dev/null)" "$S0_SEL"
check "36: 판단 입력은 P0 절만 원문으로 싣고 결함 수준별 수와 앞 런의 재수렴 여부를 센다" \
  "$(s0_n run/rekick-branch.input.md '- 결함 하나')/$(s0_n run/rekick-branch.input.md '- 덜한 것')/$(s0_n run/rekick-branch.input.md '결함 수준별 수: 설계 1 · 구현 0')/$(s0_n run/rekick-branch.input.md '결함 수준별 수: 없음')/$(s0_n run/rekick-branch.input.md '앞 런의 재수렴: 있음')/$(s0_n run/rekick-branch.input.md '앞 런의 재수렴: 없음')" \
  "1/0/1/1/1/1"
check "36: 판단 입력은 인터뷰 기록과 설계 문서를 원문으로 싣는다" \
  "$(s0_n run/rekick-branch.input.md '인터뷰 본문')/$(s0_n run/rekick-branch.input.md '설계 본문')" "1/1"
check "36: 갈래 판단은 --tools 바로 뒤에 빈 값을 싣고 세션을 남기지 않는다" \
  "$(awk 'p { print (length($0) == 0 ? "빈 값" : "값 " $0); exit } $0 == "--tools" { p = 1 }' "$S0D/argv.txt" 2>/dev/null)/$(grep -cx -- '--no-session-persistence' "$S0D/argv.txt" 2>/dev/null || true)" \
  "빈 값/1"
check "36: 갈래 판단의 답은 봉투와 답 파일로 런 디렉터리에 남는다" \
  "$([ -s "$S0D/run/log/rekick-branch.envelope.json" ] && echo 있음 || echo 없음)/$(jq -r .branch "$S0D/run/rekick-branch.json" 2>/dev/null)" "있음/재수렴"
check "36: 재수렴을 고른 런의 설계 명령은 재설계 입력을 싣지 않는다" \
  "$(s0_out cmd)" "/cc-cmds:design-discuss-unattended $S0D/doc/design.md \"의도\""
# 같은 런을 다시 부르면 선택 행이 판단을 대신하고, 정상 종단한 재수렴은 다시 뜨지 않는다.
rm -f "$S0D/argv.txt"; S0_ANS=FAIL s0_run
check "36: 재개한 런은 판단을 다시 부르지 않고 정상 종단한 재수렴을 다시 띄우지 않는다" \
  "$(s0_out rc)/$(s0_lines calls)/$([ -e "$S0D/argv.txt" ] && echo 호출됨 || echo 호출안됨)/$(s0_lines run/spawn.log)/$(s0_n run/led.md 'kind=rekick-branch')" \
  "0/1/호출안됨/2/1"

# 쓸 수 없는 답과 사람 — 런 스코프 park, 선택 행도 재수렴도 없다.
for s0c in "사람|{\"branch\":\"사람\",\"rationale\":\"요구가 막는다\",\"cited\":[]}|갈래 판단이 사람을 골랐다 — 요구가 막는다" \
           "닫힌값밖|{\"branch\":\"보류\",\"rationale\":\"r\",\"cited\":[]}|갈래 판단 답이 닫힌 값 밖이다: 보류" \
           "호출실패|FAIL|갈래 판단 호출이 쓸 수 있는 답을 내지 못했다"; do
  s0_name=${s0c%%|*}; s0_rest=${s0c#*|}; s0_ans=${s0_rest%%|*}; s0_why=${s0_rest#*|}
  s0_fix "bad-$s0_name"; S0_ANS="$s0_ans" s0_run
  check "36: $s0_name — 런 스코프로 park 하고 선택 행도 재수렴도 남기지 않는다" \
    "$(s0_out rc)/$(s0_n run/park.log "S0 run 무효화 게이트 park")/$(s0_n run/park.log "$s0_why")/$(s0_n run/led.md 'kind=rekick-branch')/$(s0_lines run/spawn.log)" \
    "1/1/1/0/0"
done
s0_fix big; awk 'BEGIN { for (i = 0; i < 1300; i++) printf "%0100d\n", i }' > "$S0D/doc/design.md"
S0_ANS="$S0RV" s0_run
check "36: 판단 입력이 상한을 넘으면 판단을 부르지 않고 park 한다" \
  "$(s0_out rc)/$(s0_lines calls)/$(s0_n run/park.log '판단 입력이 상한 112000 바이트를 넘는다')" "1/0/1"
s0_fix nosel; S0_SEL="" S0_ANS="$S0RV" s0_run
check "36: 앞 런 원장에서 P0 잔존을 찾지 못하면 park 한다" \
  "$(s0_out rc)/$(s0_n run/park.log '확인 리뷰 상한의 P0 잔존 세그먼트를 찾지 못했다')/$(s0_lines calls)" "1/1/0"
s0_fix brokechain; S0_CV=1 S0_ANS="$S0RV" s0_run
check "36: 앞 런 원장이 사슬 검증을 지나지 않으면 선택자도 부르지 않고 park 한다" \
  "$(s0_out rc)/$(s0_n run/park.log '사슬 검증을 지나지 않는다')/$(s0_n run/gate.log select)" "1/1/0"
s0_fix norep; rm -f "$S0D/rep/B.md"; S0_ANS="$S0RV" s0_run
check "36: 상한 리포트가 없는 세그먼트가 하나라도 있으면 park 한다" \
  "$(s0_out rc)/$(s0_n run/park.log "세그먼트 segB 의 상한 리포트가 없다")/$(s0_lines calls)" "1/1/0"

# 재설계가 허용되지 않으면 판단 없이 재수렴하고, 선택 행이 그 까닭을 싣는다.
for s0c in "스킬|S0_SKILL=design-base|설계 스킬이 design-base 로 풀린다" \
           "행없음|S0_IROW=0|매니페스트에 사전 인가 인터뷰 기록 행이 없다" \
           "설계불요|S0_DESREQ=false|계획의 design_required 가 참이 아니다"; do
  s0_name=${s0c%%|*}; s0_rest=${s0c#*|}; s0_env=${s0_rest%%|*}; s0_why=${s0_rest#*|}
  s0_fix "noredo-$s0_name"
  case "$s0_env" in
    S0_SKILL=*) S0_SKILL=${s0_env#*=} S0_ANS="$S0RD" s0_run ;;
    S0_IROW=*) S0_IROW=${s0_env#*=} S0_ANS="$S0RD" s0_run ;;
    S0_DESREQ=*) S0_DESREQ=${s0_env#*=} S0_ANS="$S0RD" s0_run ;;
  esac
  check "36: 재설계 불가($s0_name) — 판단 없이 재수렴하고 선택 행이 까닭을 싣는다" \
    "$(s0_out rc)/$(s0_lines calls)/$(s0_n run/led.md "갈래=재수렴 | 근거=재설계가 허용되지 않아 판단 없이 재수렴한다 — $s0_why")/$(s0_n run/led.md '입력 sha256=- |')/$(s0_lines run/spawn.log)" \
    "0/0/1/1/2"
done

# 재설계 — 인터뷰 기록을 이 런 id 로 복사하고 문서와 감사 리포트를 옮긴다. 재수렴은 없다.
s0_fix rd; S0_ANS="$S0RD" s0_run
check "36: 재설계 답은 문서를 prior-design 으로, 감사 리포트를 prior-audit 으로 옮긴다" \
  "$(s0_out rc)/$([ -e "$S0D/doc/design.md" ] && echo 남음 || echo 옮김)/$([ -f "$S0D/run/prior-design/design.md" ] && echo 있음 || echo 없음)/$(ls "$S0D/base/docs/design-audit" | grep -c . || true)/$(ls "$S0D/run/prior-audit" | grep -c . || true)" \
  "0/옮김/있음/0/2"
check "36: 재설계 답은 인터뷰 기록을 이 런 id 의 이름으로 복사한다" \
  "$(cat "$S0D/mf/RUN.interview.md" 2>/dev/null)" "인터뷰 본문"
check "36: 재설계 답은 재수렴을 띄우지 않고 목적지를 두 디렉터리로 적는다" \
  "$(s0_lines run/spawn.log)/$(s0_n run/led.md "갈래=재설계 | 근거=구조가 낳는다")/$(s0_n run/led.md "목적지=$S0D/run/prior-design/ · $S0D/run/prior-audit/")" "0/1/1"
check "36: 재설계를 고른 런의 설계 명령은 옮긴 문서·판단 답·상한 리포트를 재설계 입력으로 싣는다" \
  "$(s0_out cmd)" \
  "/cc-cmds:design-discuss-unattended $S0D/doc/design.md \"의도\" \"재설계 입력: $S0D/run/prior-design/design.md $S0D/run/rekick-branch.json $S0D/rep/A.md $S0D/rep/B.md\""
# 재개 — 새 설계가 쓴 문서와 새 감사 리포트를 다시 옮기지 않는다.
printf '# 새 설계\n' > "$S0D/doc/design.md"; : > "$S0D/base/docs/design-audit/design.reader-1.md"
S0_ANS=FAIL s0_run
check "36: 재설계를 고른 런을 재개하면 판단도 이동도 다시 하지 않는다" \
  "$(s0_out rc)/$(s0_lines calls)/$(cat "$S0D/doc/design.md")/$(ls "$S0D/base/docs/design-audit" | grep -c . || true)" "0/1/# 새 설계/1"
s0_fix rd-sha; S0_ISHA=$(printf '%064d' 0); S0_ANS="$S0RD" s0_run
check "36: 인터뷰 기록의 sha256 이 매니페스트 행과 다르면 문서를 옮기지 않고 park 한다" \
  "$(s0_out rc)/$(s0_n run/park.log '인터뷰 기록의 sha256 이 매니페스트 행과 다르다')/$([ -f "$S0D/doc/design.md" ] && echo 남음 || echo 옮김)" "1/1/남음"

# 정상 종단하지 않은 S0 재수렴은 그 스테이지를 런 종단 중단 스테이지로 지명하고 park 하며,
# 재개한 런은 같은 재수렴을 다시 띄우지 않는다.
s0_fix rvfail; S0_PREDRC=1 S0_ANS="$S0RV" s0_run
check "36: 정상 종단하지 않은 S0 재수렴은 행을 남기고 런을 park 하며 다음 세그먼트로 가지 않는다" \
  "$(s0_out rc)/$(s0_out halt)/$(s0_n run/led.md '파견 id=S0R:segA:reconverge | 종류=reconverge | 종단 부류=크래시')/$(s0_n run/park.log 'S0R:segA:reconverge run 무효화 게이트 park S0 재수렴이 종단 부류 크래시 로 끝났다')/$(s0_lines run/spawn.log)" \
  "1/S0R:segA:reconverge/1/1/1"
S0_ANS=FAIL s0_run
check "36: 그 런을 재개하면 같은 재수렴을 다시 띄우지 않고 park 한다" \
  "$(s0_out rc)/$(s0_lines run/spawn.log)/$(s0_n run/park.log '이 런의 S0 재수렴이 이미 종단 부류 크래시 로 끝났다')" "1/1/1"

# 판단 입력의 상한은 한 인자 상한(131072) 아래에 프롬프트와 구분 줄을 더한 자리를 남긴다.
s0_max=$(sed -n 's/^readonly REKICK_BRANCH_INPUT_MAX=//p' "$DRIVER")
s0_pb=$(wc -c < "$(dirname "$DRIVER")/prompts/rekick-branch.md" | tr -d ' ')
check "36: 프롬프트 + 입력 상한 + 구분 줄이 리눅스 한 인자 상한 131072 바이트 아래다" \
  "$([ $((s0_pb + s0_max + 64)) -lt 131072 ] && echo 아래 || echo "넘음 ($s0_pb + $s0_max)")" "아래"
# 배선 — S0 은 설계 팔보다 먼저 불리고, 설계 명령 세 자리가 한 빌더를 지난다.
s0_mlb=$(sed -n '/^main_loop_body()/,/^}/p' "$DRIVER")
check "36: main_loop_body 가 s0_arm 을 design_arm 바로 앞에서 부른다" \
  "$(printf '%s\n' "$s0_mlb" | grep -A1 -x '  s0_arm || return 0' | sed -n 2p)" "  design_arm || return 0"
check "36: 설계 스테이지의 첫 파견·계속·거절 재부착 셋이 design_stage_cmd 를 지나고 직접 철자가 남지 않는다" \
  "$(grep -c '"$(design_stage_cmd "$skill1")"' "$DRIVER" || true)/$(grep -c '"/cc-cmds:$skill1 $DOC ' "$DRIVER" || true)" "3/0"

# --- 시각 발행 고정 레인의 조회 순서와 출처, 아침 보고의 이관 절 -------------
# 고정 레인은 런 지역 이관 기록 → 문서 단위 레인 기록 → 호스트 파일 순으로 찾고,
# 앞의 둘에서 찾으면 출처가 `run-record`, 호스트에서 찾으면 `host` 다. 런 지역
# 기록이 있는데 읽히지 않으면 다음 출처로 넘어가지 않고 실패한다. 진짜
# visual-config.sh 가 답하고, 호스트 파일은 XDG_CONFIG_HOME 을 옮겨 가린다.
VP="$WORK/vpin"
mkdir -p "$VP/repo/docs" "$VP/cfg/cc-cmds" "$VP/state" "$VP/run/halt" "$VP/run/visual-migration"
git -c init.defaultBranch=main init -q "$VP/repo" 2>/dev/null
printf '# d\n' > "$VP/repo/docs/d.md"
printf 'account = a@example.com\nlane = host-lane\n' > "$VP/cfg/cc-cmds/claude-design"
VP_DOCREC="$VP/repo/docs/visual-lane/docs-d.md"
vp_run() {  # vp_run <함수> <인자...> — 격리한 환경에서 드라이버 함수를 부른다
  (
    XDG_CONFIG_HOME="$VP/cfg" XDG_STATE_HOME="$VP/state"; export XDG_CONFIG_HOME XDG_STATE_HOME
    unset CC_PIPELINE_RUN_DIR
    RUN_DIR="$VP/run"; DOC="$VP/repo/docs/d.md"; ORCH_DIR="$(dirname "$DRIVER")"; RUN_ID=vp
    report_append() { printf '%s | %s\n' "$1" "$2"; }
    "$@"
  )
}
vp_runrec() {  # vp_runrec <레인> [줄...] — 런 지역 이관 기록을 쓴다
  local lane="$1"; shift
  { printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->'
    printf '**레인**: %s\n**계정**: b@example.com\n' "$lane"
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } > "$VP/run/visual-lane"
}
check "시각 고정: 기록이 없으면 호스트 파일의 레인과 출처 host" \
  "$(vp_run kind_pin_resolve visual-publish)" "host-lane host"
check "시각 고정: 다른 종류는 고정이 없고 요청 칸이 빈 객체다" \
  "$(vp_run kind_pin_resolve implement)/$(vp_run kind_pin_request_json implement)" "/{}"
check "시각 고정: 요청 칸이 migratable 과 호스트 출처를 싣는다" \
  "$(vp_run kind_pin_request_json visual-publish | jq -c '[.migratable, .pin_lane, .pin_source]')" '[true,"host-lane","host"]'
mkdir -p "$(dirname "$VP_DOCREC")"
printf '%s\n**레인**: doc-lane\n' '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,gate.sh,visual,visual-publish-unattended -->' > "$VP_DOCREC"
check "시각 고정: 계정 줄이 없는 문서 단위 기록은 읽지 않고 호스트로 간다" \
  "$(vp_run kind_pin_resolve visual-publish)" "host-lane host"
printf '**계정**: b@example.com\n**출처**: r0 · 이관 1 · 2026-11-01T00:00:00Z\n' >> "$VP_DOCREC"
check "시각 고정: 문서 단위 기록이 호스트보다 먼저이고 출처는 run-record" \
  "$(vp_run kind_pin_resolve visual-publish)/$(vp_run kind_pin_source_of visual-publish)" "doc-lane run-record/run-record"
# 계정 기록 경로 — 드라이버(게이트가 소싱하는 같은 함수)의 유도와 헬퍼의 유도가
# 같은 문서에서 같은 파일을 가리킨다. 헬퍼가 그 자리에 쓴 기록을 드라이버 경로로
# 읽어 대조한다.
VP_ACCT_PATH=$(vp_run visual_account_path "$VP/repo/docs/d.md")
check "계정 기록 경로: 사이드카와 같은 베이스·슬러그 아래 docs/visual-account" \
  "$VP_ACCT_PATH" "$(cd "$VP/repo" && pwd -P)/docs/visual-account/docs-d.md"
rm -f "$VP_DOCREC"
( XDG_CONFIG_HOME="$VP/cfg" XDG_STATE_HOME="$VP/state"; export XDG_CONFIG_HOME XDG_STATE_HOME
  unset CC_PIPELINE_RUN_DIR CC_PIPELINE_RUN_ID CC_PIPELINE_VISUAL_PUBLISH CC_PIPELINE_GATE
  bash "$(dirname "$DRIVER")/visual-config.sh" assign "$VP/repo/docs/d.md" a@example.com >/dev/null 2>&1 ) || true
check "계정 기록 경로: 헬퍼가 쓴 기록이 드라이버가 유도한 경로에 있다" \
  "$(grep -c '^\*\*계정\*\*: a@example.com$' "$VP_ACCT_PATH" 2>/dev/null || true)" "1"
check "계정 기록 경로: 문서가 없으면 실패한다" \
  "$(vp_run visual_account_path "$VP/repo/docs/none.md"; printf 'rc=%s' "$?")" "rc=1"
rm -rf "$(dirname "$VP_ACCT_PATH")"
printf '%s\n**레인**: doc-lane\n**계정**: b@example.com\n**출처**: r0 · 이관 1 · 2026-11-01T00:00:00Z\n' \
  '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,gate.sh,visual,visual-publish-unattended -->' > "$VP_DOCREC"
vp_runrec run-lane
check "시각 고정: 런 지역 기록이 문서 단위 기록보다 먼저다" \
  "$(vp_run kind_pin_lane_of visual-publish)/$(vp_run kind_pin_request_json visual-publish | jq -r .pin_source)" "run-lane/run-record"
printf 'broken\n' > "$VP/run/visual-lane"
check "시각 고정: 읽히지 않는 런 지역 기록은 다음 출처로 넘어가지 않고 실패한다" \
  "$(vp_run kind_pin_resolve visual-publish; printf 'rc=%s' "$?")" "rc=1"
# 아침 보고 — `**이관**` 줄마다 그 진행 파일의 `**완료**: 예` 로 두 문면을 가른다.
# 새 레인이 기록의 `**레인**` 인 줄은 그 레인과 `**계정**` 주소를 소유자로 덧붙인다.
VP_OWNER=" — 새 캔버스는 레인 new-lane 의 계정 b@example.com 소유이고 공유되지 않았습니다 — 그 계정으로 claude.ai 에 로그인해 봅니다"
vp_runrec new-lane '**이관**: 1 · old-lane → new-lane · 원 계정 소진 · 2026-11-07T00:00:00Z'
check "아침 보고: 진행 파일이 끝나지 않았으면 미완료 문면과 진행 파일 경로" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 계정 이관이 정해졌으나 캔버스 이관이 끝나지 않았습니다 — old-lane → new-lane(원 계정 소진), 진행 파일 $VP/run/visual-migration/1.md$VP_OWNER"
printf '**완료**: 예\n' > "$VP/run/visual-migration/1.md"
check "아침 보고: 끝난 이관에 시각-판정 기록이 없으면 새 URL 자리로 사이드카 경로" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 계정을 이관했고 캔버스 URL 이 바뀌었습니다 — old-lane → new-lane(원 계정 소진), 새 URL 은 $(cd "$VP/repo" && pwd -P)/docs/visual/docs-d.md$VP_OWNER"
printf '**분류**: 시각-판정\n' > "$VP/run/halt/S2P#2.md"
check "아침 보고: 끝난 이관은 최신 시각-판정 기록 경로를 새 URL 자리로 적는다" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 계정을 이관했고 캔버스 URL 이 바뀌었습니다 — old-lane → new-lane(원 계정 소진), 새 URL 은 $VP/run/halt/S2P#2.md$VP_OWNER"
vp_runrec next-lane '**이관**: 1 · old-lane → new-lane · 원 계정 소진 · 2026-11-07T00:00:00Z'
check "아침 보고: 새 레인이 기록의 레인과 다른 이관 줄에는 소유자를 붙이지 않는다" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 계정을 이관했고 캔버스 URL 이 바뀌었습니다 — old-lane → new-lane(원 계정 소진), 새 URL 은 $VP/run/halt/S2P#2.md"
vp_runrec doc-lane "**승계**: $VP_DOCREC · r0 · 2026-11-07T00:00:00Z"
check "아침 보고: 승계 줄만 있는 기록은 이관 절을 두지 않는다" \
  "$(vp_run report_visual_migration)" ""
check "아침 보고: 런 끝 꼬리가 이관 절을 종료 줄 앞에서 부른다" \
  "$(grep -A1 -x '  report_visual_migration || true' "$DRIVER" | sed -n 2p | grep -c '^  report_append "종료" ' || true)" "1"

tr_summary
