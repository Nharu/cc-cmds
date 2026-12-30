#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The second file of the pipeline driver's suite: the sections test-run.sh ran
# after its T13~T16 section, from the path spellings of the hook decision through
# T17 and the review-recovery read side (section 30) to the end.
#
# Usage: bash plugins/cc-cmds/orchestrator/test-run-tail.sh
#
# It was split off because test-run.sh was the longest single suite file, and a
# file's wall clock is what the test lanes wait on. The cut is after T13~T16, not
# at the boundary barrier above it: test-run.sh keeps its `--part 1|2` switch and
# the barrier as they were, and T13~T16 is what its part 2 asserts. The sections
# here stand on setup alone, the hook-decision helpers and fixture included, so
# this file takes the same head and setup in the same order and runs them without
# a new barrier. Setup's assertions stay in test-run.sh. The isolation check runs
# test-run.sh whole and this file cut just before its T17 marker. test-run.sh
# (whole, or its two parts) and this file together run every assertion of the
# former single suite exactly once.

set -uo pipefail

# THE WHOLE PIPELINE ENVIRONMENT IS CLEARED BEFORE ANYTHING ELSE RUNS. This suite
# can run inside a pipeline stage, which exports its `CC_PIPELINE_*` names, and
# its sections call the real pre-tool hook, gate and driver paths: an inherited
# `CC_PIPELINE_MANIFEST` reaches them, and they open the real manifest's ledger
# and append fixture rows to the run that is executing this suite. Every name
# with the prefix is cleared, not just that one and not a list of them, because which name a gate path reads next — or exports next — is not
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

# This file takes no arguments; `--part` belongs to test-run.sh.
case "$#" in
  0) ;;
  *) printf 'usage: bash %s\n' "$0" >&2; exit 2 ;;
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
# The closing summary, at the end of the file.
tr_summary() {
  printf '\ntest-run: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = "0" ]
}

# Every wait in this file ends on its event, under the shared ceiling of the
# wait fixture: `wait_until` for a condition, `wait_holder &` for a process that
# must stay alive until the test itself kills it.
. "$repo_root/scripts/wait-fixture.sh"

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
printf 'awk(harness): %s\n' "$(awk --version 2>&1 | awk 'NR<=1' || printf unknown)"

# The fixture the sections below start from, built the way test-run.sh's setup
# builds it. `TR_OLD_WORKS` stays empty here; the exit trap reads it all the
# same, as in test-run.sh.
#
# The manifest fixture repository lives in it as well: `write_manifest` names
# that repository in its target row.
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
  HH="$WORK/hookhome"
  mkdir -p "$HH/.claude-x" "$HH/.claude-y/projects" "$HH/.claude-y/todos"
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
    printf -- '- `종료 절` | id=C1 | 문면=네 슬라이스가 전부 머지됐다\n'
  } > "$out"
}

# The hook-decision helpers. They are setup, not part of the T13~T16 section
# that uses them first, because the sections of test-run-tail.sh use them too
# and stand on setup alone.
HOOK="$repo_root/plugins/cc-cmds/hooks/gate-pretool.sh"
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
# 플랫폼에서 계층 사망과 함께 조용히 사라진다. 계층 사망은 test-run.sh 의 T13~T16
# 절이 따로 보고한다.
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
# 런이 새 버전으로 옮겨 가면 실행되는 코드는 세대 사본이고, 어느 사본을 실행할지와
# 이동이 끝났는지는 그 옆의 기록이 정한다. 하나라도 스테이지가 쓸 수 있으면 스테이지가
# 자기 런을 강제하는 코드를 고르거나 끊긴 설정을 이동의 흔적으로 꾸밀 수 있다.
rr_moved=""
for rr_f in plugin.g2/cc-cmds/orchestrator/gate.sh plugin.g2/landing-failed plugin-generation \
            settings-generation settings-journal repin.live repin.failures repin.asked repin.state; do
  rr_d=$(hook_decide_rr "$MYRUN/$rr_f")
  [ "$rr_d" = deny ] || rr_moved="$rr_moved$rr_f=$rr_d "
done
check "자기 런의 세대 사본과 이동 기록은 모두 거부" "$rr_moved" ""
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
rr_moved=""
for rr_f in plugin.g2/cc-cmds/orchestrator/gate.sh plugin.g2/landing-failed plugin-generation \
            settings-generation settings-journal repin.live repin.failures repin.asked repin.state; do
  rr_guard 워크트리쓰기 cp x "$MYRUN/$rr_f"
  [ "$rr_guard_rc" = 3 ] || rr_moved="$rr_moved$rr_f=$rr_guard_rc "
done
check "배시 가드: 자기 런의 세대 사본과 이동 기록 쓰기도 모두 rc 3" "$rr_moved" ""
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
# 옮겨 간 런의 게이트는 2세대 사본에서 돌지만, 이동 전에 뜬 스테이지는 첫 사본의 경로를
# 그대로 부른다. 그 실행은 두 가드가 모두 통과시키고, 그 경로에 쓰는 것은 계속 막는다.
mkdir -p "$PRUN/plugin.g2/cc-cmds/orchestrator"
RR_G_GATEDIR="$PRUN/plugin.g2/cc-cmds/orchestrator"
RR_P_RUNDIR="$PRUN"; RR_P_GATEDIR="$RR_G_GATEDIR"
rr_guard 트리밖쓰기 "$PRUN/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh" review-x
rr_pguard 트리밖쓰기 "$PRUN/plugin/cc-cmds/orchestrator/cc-team-witness-init.sh" review-x
check "두 가드: 2세대에서 도는 게이트도 1세대 사본의 직접 실행을 통과시킨다" "$rr_guard_rc|$rr_pguard_rc" "0|0"
rr_guard 워크트리쓰기 cp x "$PRUN/plugin/cc-cmds/orchestrator/gate.sh"
check "배시 가드: 2세대에서 도는 게이트도 1세대 사본 쓰기는 rc 3" "$rr_guard_rc" "3"
rr_pguard 트리밖쓰기 "$PRUN/plugin.g2/cc-cmds/hooks/x.sh" review-x
check "설치본 가드: 세대 사본에서 orchestrator 밖의 실행은 면제되지 않는다 (rc 3)" "$rr_pguard_rc" "3"
unset RR_G_RUN RR_G_GATEDIR RR_P_RUNDIR RR_P_GATEDIR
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

# ---------------------------------------------------------------------------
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
unset CC_ORCH_STAGE_EFFORT CC_ORCH_STAGE_MODEL CC_ORCH_SHIFT_MODEL CC_ORCH_PROMPT_CACHE_TTL \
  CC_ORCH_CACHE_KEEPALIVE CC_PIPELINE_CACHE_KEEPALIVE CLAUDE_CODE_STOP_HOOK_BLOCK_CAP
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
printf '{}\n' > "$SPD/run/settings/implement.json"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" > "$SP_ARGV_OUT"' \
  'printf "%s/%s\n" "${CC_PIPELINE_CACHE_KEEPALIVE-unset}" "${CLAUDE_CODE_STOP_HOOK_BLOCK_CAP-unset}" > "$SP_ARGV_OUT.ka"' \
  'printf "%s\n" "${CLAUDE_CODE_PROMPT_CACHE_TTL-unset}" > "$SP_ARGV_OUT.ttl"' \
  'printf "%s\n" "${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS-unset}" > "$SP_ARGV_OUT.bgw"' \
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
  rm -f "$argv_out" "$argv_out.ttl" "$argv_out.card" "$argv_out.ka" "$argv_out.bgw"
  env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL \
    -u CC_ORCH_CACHE_KEEPALIVE -u CC_PIPELINE_CACHE_KEEPALIVE -u CLAUDE_CODE_STOP_HOOK_BLOCK_CAP \
    -u CLAUDE_CODE_PROMPT_CACHE_TTL -u CC_ORCH_BG_WAIT_CEILING_MS -u CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS \
    SP_ARGV_OUT="$argv_out" "$@" \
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
# 캐시 유지 표지와 CLI 상한 — 구현과 리드 수정 기동에만 함께 서고, 다른 종류의 기동은
# 물려받은 값을 지운다.
sp_spawn "S4:segW:1" "$SPD/ka-impl.txt" >/dev/null
check "구현 기동의 래퍼 환경에는 캐시 유지 표지와 상한 31 이 선다" "$(cat "$SPD/ka-impl.txt.ka" 2>/dev/null)" "1/31"
sp_spawn "S4:segW:2" "$SPD/ka-off.txt" CC_ORCH_CACHE_KEEPALIVE=off \
  CC_PIPELINE_CACHE_KEEPALIVE=1 CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=31 >/dev/null
check "스위치 off 면 구현 기동에도 표지와 상한이 없다" "$(cat "$SPD/ka-off.txt.ka" 2>/dev/null)" "unset/unset"
sp_spawn "S5:segW:1" "$SPD/ka-rev.txt" CC_PIPELINE_CACHE_KEEPALIVE=1 CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=31 >/dev/null
check "리뷰 기동은 물려받은 표지와 상한을 지운다" "$(cat "$SPD/ka-rev.txt.ka" 2>/dev/null)" "unset/unset"
sp_resume=$(sp_spawn "S5:segF:1" "$SPD/resume.txt" SP_RESUME=12121212-3434-5656-7878-909090909090)
case "$sp_resume" in
  *"--resume 12121212-3434-5656-7878-909090909090 --effort medium --model opus -- -p prompt"*)
    ok "재부착의 래퍼 argv 도 effort 와 model 을 싣는다 (재개된 세션은 effort 를 잃는다)" ;;
  *) bad "재부착 argv" "재부착: $sp_resume" ;;
esac
# 백그라운드 대기 상한 — 드라이버 기동이 게이트 기동과 같은 값을 넘긴다. 기댓값은 gate.sh 의
# 할당 식을 뽑아 펼친 것이라, 어느 한쪽의 기본값이나 재정의 변수만 바뀌어도 실패한다.
sp_bgw_all=$(grep -vE '^[[:space:]]*#' "${DRIVER%/*}/gate.sh" \
  | grep -oE 'CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS="[^"]*"' || true)
sp_bgw_expr=$(printf '%s\n' "$sp_bgw_all" | sort -u)
check "게이트의 기동 두 곳이 대기 상한을 한 가지 식으로 넘긴다" \
  "$(printf '%s\n' "$sp_bgw_all" | grep -c .)|$(printf '%s\n' "$sp_bgw_expr" | grep -c .)" "2|1"
sp_bgw_gate() {  # sp_bgw_gate [VAR=value...] — 게이트의 식이 그 환경에서 내는 값
  env -u CC_ORCH_BG_WAIT_CEILING_MS -u CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS "$@" \
    bash -c "$sp_bgw_expr"'; printf "%s" "$CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS"' 2>/dev/null || true
}
check "게이트의 대기 상한 기본값은 4시간이다" "$(sp_bgw_gate)" "14400000"
check "드라이버 새 기동의 대기 상한이 게이트와 같다" "$(cat "$SPD/fresh.txt.bgw" 2>/dev/null)" "$(sp_bgw_gate)"
check "드라이버 재부착의 대기 상한이 게이트와 같다" "$(cat "$SPD/resume.txt.bgw" 2>/dev/null)" "$(sp_bgw_gate)"
sp_spawn "S5:segB:1" "$SPD/bgw-set.txt" CC_ORCH_BG_WAIT_CEILING_MS=7200000 >/dev/null
check "재정의한 대기 상한이 두 기동 경로에서 같은 값이다" \
  "$(cat "$SPD/bgw-set.txt.bgw" 2>/dev/null)|$(sp_bgw_gate CC_ORCH_BG_WAIT_CEILING_MS=7200000)" "7200000|7200000"
sp_spawn "S5:segB:2" "$SPD/bgw-inh.txt" CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=600000 >/dev/null
check "드라이버 기동은 물려받은 대기 상한을 덮는다" "$(cat "$SPD/bgw-inh.txt.bgw" 2>/dev/null)" "14400000"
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
check "리드 수정 기동의 래퍼 환경에도 캐시 유지 표지와 상한 31 이 선다" "$(cat "$SPD/leadfix.txt.ka" 2>/dev/null)" "1/31"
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
printf '%s/%s\n' "${CC_PIPELINE_CACHE_KEEPALIVE-unset}" "${CLAUDE_CODE_STOP_HOOK_BLOCK_CAP-unset}" > "$JC_ARGV_OUT.ka"
printf '%s\n' '{"subtype":"success","structured_output":{},"modelUsage":{"claude-opus-5-5[1m]":{"inputTokens":1},"claude-sonnet-5":{"inputTokens":9}}}'
JCEOF
chmod +x "$JCD/cli"
env -u CC_ORCH_STAGE_EFFORT -u CC_ORCH_STAGE_MODEL -u CC_ORCH_SHIFT_MODEL -u CC_ORCH_PROMPT_CACHE_TTL \
  -u CLAUDE_CODE_PROMPT_CACHE_TTL -u CC_ORCH_CACHE_KEEPALIVE JC_ARGV_OUT="$JCD/argv.txt" \
  CC_PIPELINE_CACHE_KEEPALIVE=1 CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=31 \
  bash -c 'jc_drv="$1"; jc_root="$2"; set --; . "$jc_drv"; set +e
           RUN_DIR="$jc_root/run"; CLI_BIN="$jc_root/cli"; judgment_call triage "$jc_root/input"' \
  _ "$DRIVER" "$JCD" >/dev/null 2>"$JCD/log.txt"
check "판단 호출의 CLI 환경은 기본으로 5분 캐시 수명이다" "$(cat "$JCD/argv.txt.ttl" 2>/dev/null)" "5m"
check "판단 호출은 물려받은 캐시 유지 표지와 상한 없이 뜬다" "$(cat "$JCD/argv.txt.ka" 2>/dev/null)" "unset/unset"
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

# 부르는 자리는 마감 경과(머지 루프의 5)와 머지하지 않은 2·4 둘이고, 적용 거부의 4 는
# 부르지 않는다 — 그때의 마지막 행은 이미 `머지됨` 이다. 판정을 얻지 못해 머지하지 않은
# 4 에서도 PR 에서 끝나기로 선언한 슬라이스는 이미 인도됐다.
r34_sc=$(sed -n '/^segment_cycle()/,/^}/p' "$DRIVER")
check "34: segment_cycle 은 마감 경과와 머지하지 않은 2·4 의 반환 4 앞에서만 종단 행을 쓴다" \
  "$(printf '%s\n' "$r34_sc" | grep -c 'pr_cutpoint_terminal_row "\$seg" "\$branch"' || true)/$(printf '%s\n' "$r34_sc" | grep -A1 'pr_cutpoint_terminal_row "\$seg"' | grep -c 'return 4' || true)/$(printf '%s\n' "$r34_sc" | grep -B4 'pr_cutpoint_terminal_row "\$seg"' | grep -cE 'if \[ "\$mrc" = "5" \]; then|if \[ "\$mrc" = "2" \] \|\| \[ "\$mrc" = "4" \]; then' || true)/$(printf '%s\n' "$r34_sc" | grep -c '\[ "\$arc" = "2" \] && return 4' || true)" \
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
# r35_remote <경로> — 대상의 원격 슬러그 URL 이 가리킬 레포. 머지 가드는 그 URL 로 베이스
# 끝을 읽으므로, 네트워크가 아니라 픽스처가 답하게 돌린다.
r35_remote() {
  ( cd "$MF_REPO" || exit 1
    git config --get-regexp '^url\..*\.insteadof$' 2>/dev/null | while read -r r35k _; do
      git config --unset-all "$r35k"
    done
    git config "url.$1.insteadOf" "https://github.com/Nharu/cc-cmds.git" ) >/dev/null 2>&1
}
r35_remote "$MF_REPO"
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
  seg_alias() { printf 'home'; }; authorized() { return 0; }; pr_checks_settle() { PR_CHECKS_RC=0; printf '0'; }
  base_fetch() { :; }; base_sha() { printf '%s' "$H35"; }; wt_path() { printf '%s' "$MF_REPO"; }
  # 머지 가드가 서는 머지 차례는 이 경우의 런 디렉터리 안에 둔다.
  XDG_STATE_HOME="$RUN_DIR/state"; export XDG_STATE_HOME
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
# 머지 직전 가드 — 체크를 기다리는 사이 베이스가 앞서 나갔으면 3, 베이스 끝을 읽지 못하고
# 예산도 없으면 4 다. 둘 다 머지를 부르지 않고 park 도 하지 않는다.
R35UP="$R35/up"
( git clone -q "$MF_REPO" "$R35UP" && cd "$R35UP" \
  && git config user.email t@example.invalid && git config user.name T && git config commit.gpgsign false \
  && echo up > up.txt && git add up.txt && git commit -qm up \
  && cd "$MF_REPO" && git fetch -q "$R35UP" main ) >/dev/null 2>&1
r35_fresh_v() { sed -n 's/^- `머지 신선도` .*| 판정=\([^ ]*\) .*| 결과=\([^ ]*\) .*/\1:\2/p' "$1" | tail -1; }
r35_remote "$R35UP"
r35_o=$(r35_merge 머지); r35_ms=${r35_o%%|*}; L35MS=${r35_o#*|}
check "35: 머지 직전에 베이스가 앞서 있으면 머지를 부르지 않고 park 없이 3 이다" \
  "$r35_ms/$(r35_fresh_v "$L35MS")/$(grep -c '^- `blocked`' "$L35MS" || true)" "3/0/낡음:거절/0"
r35_remote "$R35/no-such-repo"
r35_o=$(CC_ORCH_CHECKS_WAIT_SEC=0 r35_merge 머지); r35_mu=${r35_o%%|*}; L35MU=${r35_o#*|}
check "35: 베이스 끝을 읽지 못하고 예산이 없으면 머지도 park 도 없이 4 다" \
  "$r35_mu/$(r35_fresh_v "$L35MU")/$(grep -c '^- `blocked`' "$L35MU" || true)" "4/0/미상:거절/0"
r35_remote "$MF_REPO"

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
  seg_alias() { printf 'home'; }; authorized() { return 0; }; pr_checks_settle() { PR_CHECKS_RC=0; printf '0'; }
  base_fetch() { :; }; base_sha() { printf '%s' "$H35"; }; wt_path() { printf '%s' "$MF_REPO"; }
  XDG_STATE_HOME="$RUN_DIR/state"; export XDG_STATE_HOME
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
  apply_stage() { return 0; }
  # 머지 직전의 차례와 신선도 루프는 37절이 잰다. 여기서는 R35_FL 과 R35_MG 가 준 종료 코드를
  # 부른 차례대로 내고, 없으면 0 이다.
  r35_seq() {
    local n c; n=$(( $(cat "$R35/seq-$1" 2>/dev/null || printf '0') + 1 )); printf '%s' "$n" > "$R35/seq-$1"
    c=$(printf '%s\n' $2 | sed -n "${n}p"); return "${c:-0}"
  }
  driver_merge_fresh_loop() { printf 'fresh %s\n' "$1" >> "$R35/spawn.log"; r35_seq fl "${R35_FL:-}"; }
  driver_merge_turn_release() { printf 'release %s %s\n' "$1" "$3" >> "$R35/spawn.log"; }
  merge_gate() { printf 'merge %s\n' "$1" >> "$R35/spawn.log"; r35_seq mg "${R35_MG:-}"; }
  run_deadline_end() { printf 'deadline_end\n' >> "$R35/spawn.log"; }
  pr_cutpoint_terminal_row() { printf 'terminal %s\n' "$1" >> "$R35/spawn.log"; }
  segment_cycle S2 a.txt >/dev/null 2>&1 || rc=$?
  printf '%s' "$rc"
}
# r35_loop <이름> <상한> <처분…> -- <묶음…> — 루프를 돌리고 종료 코드를 낸다. 기록은 spawn.log 에.
r35_loop() {
  local name=$1 cap=$2 dispo="" i=0 b; shift 2
  while [ "$1" != -- ]; do dispo="$dispo $1"; shift; done; shift
  rm -f "$R35"/bq-* "$R35"/seq-* "$R35/crashed" "$R35/nx-n" "$R35/lf-dirty" "$R35/decl-n" "$R35"/*.lead-fix.md "$R35"/loop/docs/reviews/*.lead-fix.md "$R35"/docs/reviews/*.lead-fix.md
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

# --- 머지 루프의 종료 코드 — 가드의 거절은 돌아가고, 판정 미상은 park 가 없다 ---
r35_mloop() {  # r35_mloop <이름> <루프 코드> <머지 게이트 코드> — 종료 코드/루프/머지/놓음/park/종단 행
  local rc
  rc=$(R35_FL="$2" R35_MG="$3" r35_loop "$1" 1 0 -- "$R35BOK")
  printf '%s/%s/%s/%s/%s/%s' "$rc" "$(r35_n '^fresh S2')" "$(r35_n '^merge S2')" \
    "$(r35_n '^release S2')" "$(r35_n '^park')" "$(r35_n '^terminal S2')"
}
check "35: 머지 가드의 거절(3)은 park 하지 않고 신선도 루프로 돌아가 다시 머지한다" \
  "$(r35_mloop mg3 '0 0' '3 0')/$(r35_n '^release S2 머지 뒤$')" "0/2/2/1/0/0/1"
check "35: 신선도 루프의 4 는 머지와 park 없이 PR 절단점 종단 행을 부르고 4 로 끝나며 차례를 놓는다" \
  "$(r35_mloop fl4 4 '')/$(r35_n '^release S2 머지하지 않음$')" "4/1/0/1/0/1/1"
check "35: 머지 게이트의 4 도 park 없이 PR 절단점 종단 행을 부르고 4 로 끝난다" \
  "$(r35_mloop mg4 0 4)" "4/1/1/1/0/1"
check "35: 신선도 루프의 2 는 머지 게이트를 부르지 않고 PR 절단점 종단 행을 부르고 4 로 끝난다" \
  "$(r35_mloop fl2 2 '')" "4/1/0/1/0/1"
check "35: 신선도 루프의 5 는 마감 park 와 종단 행을 쓰고 4 로 끝난다" \
  "$(r35_mloop fl5 5 '')/$(r35_n '벽시계 마감 경과')/$(r35_n '^deadline_end')" "4/1/0/1/1/1/1/1"
check "35: 신선도 루프의 1 은 그 세그먼트만 1 로 끝낸다" \
  "$(r35_mloop fl1 1 '')" "1/1/0/1/0/0"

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
# 이동 대기 — 문서 계정 기록에 `**이동**: 대기` 가 있는 동안 요청 칸은 migratable 을
# 싣지 않아, 라우터가 이동이 고정한 레인을 다른 계정의 레인으로 옮기지 않는다.
mkdir -p "$(dirname "$VP_ACCT_PATH")"
printf '%s\n' '<!-- cc-visual-account v1; writer=visual-config.sh|gate; reader=visual-config.sh,gate.sh,visual,visual-publish-unattended; owner-doc=docs/d.md -->' \
  '**계정**: b@example.com' '**출처**: 이동 · 2026-11-07T00:00:00Z' '**이동**: 대기 · 이전 a@example.com' > "$VP_ACCT_PATH"
check "시각 고정: 이동 대기 중에는 요청 칸이 migratable 을 싣지 않는다" \
  "$(vp_run kind_pin_request_json visual-publish)" '{"pin_lane":"doc-lane","pin_source":"run-record"}'
check "시각 고정: 이동 대기 판독은 대상 계정과 옛 주소를 낸다" \
  "$(vp_run visual_move_wait)" "b@example.com a@example.com"
# 이동 대기 중 읽는 순서 — 런 지역 기록의 계정이 이동 대상과 다르고 문서 단위
# 기록의 계정이 대상과 같으면(대소문자 무시) 문서 단위 기록의 레인이 먼저다.
vp_runacct() {  # vp_runacct <레인> <계정> — 계정을 고른 런 지역 이관 기록
  printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
    "**레인**: $1" "**계정**: $2" > "$VP/run/visual-lane"
}
printf '%s\n**레인**: doc-lane\n**계정**: B@Example.com\n**출처**: 이동 · 2026-11-07T00:00:00Z\n' \
  '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,gate.sh,visual,visual-publish-unattended -->' > "$VP_DOCREC"
vp_runacct run-lane a@example.com
check "시각 고정: 이동 대기 중 런 지역 기록이 다른 계정이면 이동이 고정한 문서 단위 레인이 먼저다" \
  "$(vp_run kind_pin_resolve visual-publish)" "doc-lane run-record"
vp_runacct run-lane b@example.com
check "시각 고정: 이동 대기 중이어도 런 지역 기록이 이동 대상 계정이면 런 지역 레인" \
  "$(vp_run kind_pin_resolve visual-publish)" "run-lane run-record"
printf '%s\n**레인**: doc-lane\n**계정**: c@example.com\n' \
  '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,gate.sh,visual,visual-publish-unattended -->' > "$VP_DOCREC"
vp_runacct run-lane a@example.com
check "시각 고정: 문서 단위 기록이 이동 대상 계정이 아니면 런 지역 레인" \
  "$(vp_run kind_pin_resolve visual-publish)" "run-lane run-record"
printf '%s\n**레인**: doc-lane\n**계정**: b@example.com\n**출처**: r0 · 이관 1 · 2026-11-01T00:00:00Z\n' \
  '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,gate.sh,visual,visual-publish-unattended -->' > "$VP_DOCREC"
rm -rf "$(dirname "$VP_ACCT_PATH")"
check "시각 고정: 계정 기록이 없으면 이동 대기가 아니다" \
  "$(vp_run visual_move_wait; printf 'rc=%s' "$?")" "rc=1"
# 원인 `이동` — 레인 `-` 이면 레인 문구 없이 계정 로컬 부분만 적고, 이관 줄은
# `- → -` 대신 `이동 → <로컬 부분>` 이다. 이동 줄에 덮인 앞 라우터 이관 줄은
# 끝나지 않은 이관이 아니라 「이동으로 대체됨」 이다.
vp_runrec - '**이관**: 1 · - → - · 이동 · 2026-11-07T00:00:00Z'
check "아침 보고: 레인 - 의 이동은 계정 로컬 부분만 소유자로 적는다" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 계정을 이관했고 캔버스 URL 이 바뀌었습니다 — 이동 → b(이동), 새 URL 은 $VP/run/halt/S2P#2.md — 새 캔버스는 계정 b 소유이고 공유되지 않았습니다 — 그 계정으로 claude.ai 에 로그인해 봅니다"
vp_runrec new-lane '**이관**: 3 · old-lane → new-lane · reserve · 2026-11-07T00:00:00Z' \
  '**이관**: 4 · new-lane → new-lane · 이동 · 2026-11-07T00:00:01Z'
check "아침 보고: 이동 줄에 덮인 앞 라우터 이관 줄은 이동으로 대체됨 이다" \
  "$(vp_run report_visual_migration)" \
  "시각 발행 이관 | 이동으로 대체됨 — old-lane → new-lane(reserve) 의 캔버스 이관은 뒤이은 계정 이동이 대신했습니다
시각 발행 이관 | 계정 이관이 정해졌으나 캔버스 이관이 끝나지 않았습니다 — new-lane → new-lane(이동), 진행 파일 $VP/run/visual-migration/4.md$VP_OWNER"
check "아침 보고: 런 끝 꼬리가 이관 절을 종료 줄 앞에서 부른다" \
  "$(grep -A1 -x '  report_visual_migration || true' "$DRIVER" | sed -n 2p | grep -c '^  report_append "종료" ' || true)" "1"

# ---------------------------------------------------------------------------
# 37. 머지 직전의 차례와 신선도 루프 — 낡은 베이스는 합쳐 push 하고, 충돌과 한도는 그 세그먼트만 park 한다
#
# 드라이버의 루프와 도우미, 머지 차례 함수, git 은 진짜다. 게이트 쪽은 재합류 셈만 원문에서
# 읽어 쓰고, 베이스 판정 행은 plan 파일의 줄(`<판정> <신선도>`)을 부른 차례대로 하나씩 낸다 —
# 마지막 줄은 남는다. 신선도 `실제` 는 git 으로 잰 값이고, 판정 `거절` 은 행 없는 거절이다.
# ---------------------------------------------------------------------------
eval "$(awk 'index($0, "gate_merge_turn_tally() {") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$script_dir/gate.sh")"
R37="$WORK/r37"; mkdir -p "$R37"
r37_wf() {  # r37_wf <파일> <이름> <on 의 내용> — 지금 디렉터리에 워크플로 파일 하나
  mkdir -p .github/workflows; printf 'name: %s\non:%b\njobs: {}\n' "$2" "$3" > ".github/workflows/$1.yml"
}
# r37_repo <이름> [충돌] [함수] — 베어 원격과 세그먼트 워크트리, 그 뒤 앞서 나간 베이스 T. 함수는
# 두 커밋의 워크플로 파일을 쓴다. 인자는 세그먼트가 갈라지기 전이면 `앞`, 앞서 나간 베이스면 `뒤` 다.
r37_repo() {
  local d="$R37/$1" c=${2:-} w=${3:-:}
  mkdir -p "$d/run"; : > "$d/ledger.md"; : > "$d/parks"
  ( git init -q --bare "$d/origin.git" && git init -q "$d/wt" && cd "$d/wt" \
    && git config user.email t@example.invalid && git config user.name T && git config commit.gpgsign false \
    && echo one > a.txt && "$w" 앞 && git add -A && git commit -qm one && git branch -M main \
    && git remote add origin "$d/origin.git" && git push -q origin main \
    && git checkout -q -b seg && echo s > s.txt && { [ -z "$c" ] || echo mine > u.txt; } \
    && git add -A && git commit -qm seg && git push -q origin seg && git rev-parse HEAD > "$d/rv" \
    && git checkout -q main && echo up > u.txt && "$w" 뒤 && git add -A && git commit -qm up && git push -q origin main \
    && git rev-parse HEAD > "$d/t" && git checkout -q seg ) >/dev/null 2>&1
}
r37_in() {  # r37_in <이름> <명령…> — 그 픽스처의 런 상태와 스텁을 세운 서브셸
  local d37="$R37/$1"; shift
  (
    R37D=$d37; XDG_STATE_HOME="$R37D/state"; export XDG_STATE_HOME
    RUN_ID=r37; RUN_DIR="$R37D/run"; LEDGER="$R37D/ledger.md"; SLUG=r37
    DRIVER_MERGE_PID=""; DRIVER_MERGE_FP=""; CHECKS_TRIES_SPENT=0; GATE_MERGE_REJOIN_MAX=3
    CC_ORCH_CHECKS_POLL_SEC=0; CC_ORCH_CHECKS_WAIT_SEC=2
    GRANT="$R37D/grant.md"; printf '## 인가 r37\n**권한 절단점**: %s\n' "${R37CUT:-머지}" > "$GRANT"
    R37RD=$(merge_turn_repo_dir o/r "$R37D/wt")
    log() { :; }; warn() { printf '%s\n' "$*" >> "$R37D/warns"; }; sleep() { :; }
    park() { printf '%s\n' "$*" >> "$R37D/parks"; }
    # 마감은 R37DL 번째 물음 뒤에 지난다. 기본값은 루프가 끝나지 않는 결함을 끊는 상한이다.
    past_deadline() {
      local n; n=$(( $(cat "$R37D/dl" 2>/dev/null || printf 0) + 1 )); printf '%s' "$n" > "$R37D/dl"
      [ "$n" -gt "${R37DL:-60}" ]
    }
    alias_slug() { printf 'o/r'; }; seg_slug() { printf 'o/r'; }
    alias_root() { printf '%s' "$R37D/wt"; }; seg_root() { printf '%s' "$R37D/wt"; }
    base_branch() { printf 'main'; }; target_has_origin() { return 0; }
    base_sha() { cat "$R37D/t"; }; review_head_of() { cat "$R37D/rv"; }
    gh() {
      case "$*" in
        # 원격에 세그먼트 브랜치가 없으면 PR 도 없다.
        *"pr list"*) ! git --git-dir="$R37D/origin.git" show-ref -q --verify refs/heads/seg || printf '77\n' ;;
        *"pr view"*) git --git-dir="$R37D/origin.git" rev-parse seg ;;
        *"pr checks"*) r37_checks ;;
        # runs 파일은 새 HEAD 에 실행이 있는 워크플로다. 없으면 조회 실패다.
        *"run list --commit $(git --git-dir="$R37D/origin.git" rev-parse seg) "*) cat "$R37D/runs" 2>/dev/null ;;
        *) return 1 ;;
      esac
    }
    # 검사 목록은 checks 파일의 줄을 부른 차례대로 낸다 — 워크플로를 쉼표로 잇거나 `없음`·`실패`.
    r37_checks() {
      local n l
      n=$(( $(cat "$R37D/checked" 2>/dev/null || printf 0) + 1 )); printf '%s' "$n" > "$R37D/checked"
      l=$(sed -n "${n}p" "$R37D/checks" 2>/dev/null); [ -n "$l" ] || l=$(tail -1 "$R37D/checks" 2>/dev/null)
      case "${l:-c}" in
        없음) printf "no checks reported on the 'seg' branch\n" >&2; return 1 ;;
        실패) printf 'HTTP 502\n' >&2; return 1 ;;
      esac
      printf '%s\n' "${l:-c}" | tr ',' '\n'
    }
    gate_metrics_timed() { shift; "$@"; }
    gate_patch_same() { return "${R37PATCH:-0}"; }
    gate_merge_turn_repo_name() { printf 'o/r'; }
    gate_merge_turn_record() {
      printf -- '- `머지 차례` | 세그먼트=%s | 레포=%s | 행위=%s | 사유=%s\n' "$1" "$2" "$3" "$4" >> "$LEDGER"
    }
    gate_base_last_row() { cat "$R37D/row" 2>/dev/null; }
    gate_base_check_row() {
      local n l f
      n=$(( $(cat "$R37D/laps" 2>/dev/null || printf 0) + 1 )); printf '%s' "$n" > "$R37D/laps"
      l=$(sed -n "${n}p" "$R37D/plan"); [ -n "$l" ] || l=$(tail -1 "$R37D/plan")
      f=${l#* }
      if [ "$f" = 실제 ]; then
        if git -C "$R37D/wt" merge-base --is-ancestor "$(cat "$R37D/t")" HEAD; then f=포함; else f=낡음; fi
      fi
      [ "${l%% *}" != 거절 ] || return 3
      printf -- '- `베이스 판정` | 세그먼트=%s | 베이스=%s | 판정=%s | 충돌 파일=u.txt | 신선도=%s | x=y\n' \
        "$1" "$(cat "$R37D/t")" "${l%% *}" "$f" > "$R37D/row"
      [ "${l%% *}" != 충돌 ] || return 0
      merge_turn_join "$R37RD" "$RUN_ID" "$RUN_DIR" "$1" gate_merge_turn_record
      merge_turn_try "$R37RD" "$RUN_ID" "$1" gate_merge_turn_record >/dev/null || true
    }
    # 진짜 run_gate_call 처럼 자식에서 돌고, 드라이버의 신원은 그 자식에게만 넘긴다.
    run_gate_call() {
      (
        if [ -n "$DRIVER_MERGE_PID" ]; then
          export MERGE_TURN_DRIVER_PID=$DRIVER_MERGE_PID MERGE_TURN_DRIVER_FP=$DRIVER_MERGE_FP
        fi
        "$@"
      )
    }
    "$@"
  )
}
r37_loop_in() {  # 루프 한 번 — 종료 코드/쓴 예산/이 세그먼트의 차례 상태
  local rc=0 st
  driver_merge_fresh_loop S "$R37D/wt" home seg "$R37RD" >/dev/null 2>&1 || rc=$?
  st=$(merge_turn_state "$R37RD" "$RUN_ID" S)
  printf '%s/%s/%s' "$rc" "$CHECKS_TRIES_SPENT" "${st%%$'\t'*}"
}
r37_loop() {  # r37_loop <이름> <plan 줄…>
  local d="$R37/$1" n=$1; shift
  printf '%s\n' "$@" > "$d/plan"; rm -f "$d/laps" "$d/dl"
  r37_in "$n" r37_loop_in
}
r37_acts() {  # r37_acts <이름> — 원장의 머지 차례 행위를 차례대로
  sed -n 's/.* | 행위=\([^ ]*\) | .*/\1/p' "$R37/$1/ledger.md" | tr '\n' ',' | sed 's/,$//'
}
r37_n() { grep -c -F -- "$3" "$R37/$1/$2" || true; }   # r37_n <이름> <파일> <문면>
r37_has() {  # r37_has <이름> — 원격 세그먼트 브랜치가 베이스 T 를 담는가
  if git --git-dir="$R37/$1/origin.git" merge-base --is-ancestor "$(cat "$R37/$1/t")" seg 2>/dev/null; then printf 합침; else printf 안합침; fi
}

r37_repo fresh
r37_o=$(r37_loop fresh '이동 실제')
check "37: 낡은 HEAD 는 베이스를 합쳐 push 하고, 새 신선도가 포함 이면 차례를 쥔 채 0 이다" \
  "$r37_o|$(r37_acts fresh)|$(r37_n fresh ledger.md '사유=대기 중 낡음')|$(r37_n fresh parks '')|$(r37_has fresh)" \
  "0/0/쥠|줄섬,잡음,재합류|1|0|합침"
r37_rev() { merge_head_is_reviewed S "$(cd "$R37D/wt" && git rev-parse HEAD)" "$(cat "$R37D/rv")"; printf '%s' "$?"; }
check "37: 재합류한 HEAD 는 리뷰한 패치가 그대로일 때만 리뷰한 HEAD 로 읽힌다" \
  "$(R37PATCH=0 r37_in fresh r37_rev)/$(R37PATCH=1 r37_in fresh r37_rev)" "0/1"
r37_next() {  # 앞 세그먼트가 차례를 쥔 동안과 놓은 뒤에 다음 세그먼트가 읽는 상태
  local a b
  printf '이동 포함\n' > "$R37D/plan"; driver_merge_identity
  run_gate_call gate_base_check_row Q; a=$(merge_turn_state "$R37RD" "$RUN_ID" Q)
  driver_merge_turn_release S "$R37RD" '머지 뒤' 2>/dev/null
  run_gate_call gate_base_check_row Q; b=$(merge_turn_state "$R37RD" "$RUN_ID" Q)
  printf '%s/%s/%s' "${a%%$'\t'*}" "${b%%$'\t'*}" "$(r37_n fresh ledger.md '행위=놓음 | 사유=머지 뒤')"
}
check "37: 머지 뒤 차례를 놓으면 다음 세그먼트가 잡는다" "$(r37_in fresh r37_next)" "기다림/쥠/1"

r37_repo conflict
check "37: 충돌 판정은 그 세그먼트만 park 하고 차례에 서지 않는다" \
  "$(r37_loop conflict '충돌 낡음')|$(r37_n conflict parks 'S cone 무효화 게이트 park 베이스와 충돌 — 충돌 파일 u.txt')|$(r37_acts conflict)" \
  "1/0/줄 밖|1|"

r37_repo mconf 충돌
check "37: 재합류 병합이 충돌하면 병합을 거두고 차례를 놓고 그 세그먼트만 park 한다" \
  "$(r37_loop mconf '이동 실제')|$(r37_n mconf parks 'S cone 무효화 게이트 park 베이스 재합류 충돌')|$(r37_acts mconf)|$(cd "$R37/mconf/wt" && git status --porcelain | grep -c '' || true)|$( [ "$(cd "$R37/mconf/wt" && git rev-parse HEAD)" = "$(cat "$R37/mconf/rv")" ] && printf 그대로)" \
  "1/0/줄 밖|1|줄섬,잡음,놓음|0|그대로"

r37_repo cap
check "37: 줄 밖 머지로 재합류가 한도에 닿으면 차례를 놓고 재합류 한도 로 park 한다" \
  "$(r37_loop cap '이동 낡음')|$(r37_acts cap)|$(r37_n cap ledger.md '행위=재합류 | 사유=줄 밖 머지')|$(r37_n cap parks 'S act 막힘 재합류 한도')" \
  "2/0/줄 밖|줄섬,잡음,재합류,재합류,재합류,재합류,놓음|3|1"

r37_repo unknown
check "37: 신선도 미상 이 이어지면 예산만큼 다시 보고 park 없이 4 이며 차례를 놓는다" \
  "$(r37_loop unknown '이동 미상')|$(cat "$R37/unknown/laps")|$(r37_n unknown parks '')" "4/2/줄 밖|3|0"

r37_repo refuse
check "37: HEAD 가 리뷰한 그대로인데 판정 행이 없으면 읽기 실패다 — park 없이 4" \
  "$(r37_loop refuse '거절 -')|$(r37_n refuse parks '')" "4/2/줄 밖|0"
( cd "$R37/refuse/wt" && echo more > more.txt && git add -A && git commit -qm more ) >/dev/null 2>&1
check "37: HEAD 가 리뷰한 변경을 벗어났으면 리뷰 HEAD 대조 로 park 한다" \
  "$(R37PATCH=1 r37_loop refuse '거절 -')|$(r37_n refuse parks 'S act 막힘 머지 직전 리뷰 HEAD 대조')" "2/0/줄 밖|1"

# 머지를 인가하지 않은 런은 베이스가 낡아도 줄에 서지도, 합치지도, push 하지도 않는다.
r37_cut() {  # r37_cut <이름> <절단점> — 루프의 결과와 그 뒤 원격 세그먼트 브랜치·워크트리 HEAD
  local o r rv
  o=$(R37CUT="$2" r37_loop "$1" '이동 실제'); rv=$(cat "$R37/$1/rv")
  r=$(git --git-dir="$R37/$1/origin.git" rev-parse -q --verify refs/heads/seg || printf 없음)
  [ "$r" != "$rv" ] || r=그대로
  printf '%s|%s|%s|%s|%s' "$o" "$(r37_n "$1" parks 'S act 막힘 인가 한도')" "$(r37_acts "$1")" "$r" \
    "$( [ "$(cd "$R37/$1/wt" && git rev-parse HEAD)" = "$rv" ] && printf 그대로)"
}
r37_repo cutc; git --git-dir="$R37/cutc/origin.git" update-ref -d refs/heads/seg
check "37: 절단점이 커밋 이면 낡은 베이스에서도 원격에 브랜치를 만들지 않고 인가 한도 로 park 한다" \
  "$(r37_cut cutc 커밋)" "2/0/줄 밖|1||없음|그대로"
r37_repo cutp
check "37: 절단점이 PR 이면 줄에 서지 않고 PR 의 HEAD 를 그대로 둔 채 인가 한도 로 park 한다" \
  "$(r37_cut cutp PR)" "2/0/줄 밖|1||그대로|그대로"

# push 는 처음 한 번 거절된다. 합친 커밋은 워크트리에 남아 다음 바퀴에 신선하다고 읽히므로,
# 다시 합치지 않고 push 만 다시 해야 한다.
r37_repo push
mkdir -p "$R37/push/hooks"; : > "$R37/push/block"
printf '#!/bin/sh\n[ -e "%s" ] || exit 0\nrm -f "%s"\nexit 1\n' "$R37/push/block" "$R37/push/block" > "$R37/push/hooks/pre-receive"
chmod +x "$R37/push/hooks/pre-receive"
git --git-dir="$R37/push/origin.git" config core.hooksPath "$R37/push/hooks"
check "37: 실패한 push 는 재합류를 더하지 않고 예산 안에서 다시 민다" \
  "$(r37_loop push '이동 실제')|$(r37_acts push)|$(r37_has push)|$(r37_n push parks '')" \
  "0/1/쥠|줄섬,잡음,재합류|합침|0"

# 앞 HEAD 에 검사가 있던 워크플로가 새 HEAD 에 모두 나타나야 등록이 끝난 것이다.
r37_repo reg; printf 'W1,W2\nW1\nW1,W2\n' > "$R37/reg/checks"
check "37: push 한 HEAD 에 앞 HEAD 의 워크플로가 모두 나타날 때까지 기다린다" \
  "$(r37_loop reg '이동 실제')|$(cat "$R37/reg/checked")|$(r37_has reg)" "0/0/쥠|3|합침"
r37_repo short; printf 'W1,W2\nW1\n' > "$R37/short/checks"; printf 'W1\nW2\n' > "$R37/short/runs"
check "37: 새 HEAD 에 실행이 있는데 검사가 끝내 나타나지 않은 워크플로는 이름을 경고하고 차례를 놓고 park 없이 4 다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop short '이동 실제')|$(r37_acts short)|$(r37_n short ledger.md '사유=검사 등록 대기 상한')|$(r37_n short warns '(없는 워크플로: W2)')|$(r37_n short parks '')" \
  "4/0/줄 밖|줄섬,잡음,재합류,놓음|1|1|0"
# 새 HEAD 에 실행이 없는 워크플로는 push 한 트리의 정의가 push 로 시작되지 않는다고 말할 때만 넘긴다.
r37_wf_gone() { [ "$1" = 뒤 ] || { r37_wf w1 W1 ' [push, pull_request]'; r37_wf w2 W2 '\n  pull_request:\n    types: [opened, labeled]'; }; }
r37_wf_late() { [ "$1" = 뒤 ] || { r37_wf w1 W1 ' push'; r37_wf w2 W2 ' pull_request'; }; }
r37_wf_ren() { r37_wf w1 W1 ' push'; if [ "$1" = 뒤 ]; then r37_wf w2 W3 ' push'; else r37_wf w2 W2 ' push'; fi; }
r37_wf_drop() { r37_wf w1 W1 ' push'; if [ "$1" = 뒤 ]; then rm .github/workflows/w2.yml; else r37_wf w2 W2 ' push'; fi; }
r37_none() {  # r37_none <이름> <경고에 실릴 이름> — 상한에서 머지로 가지 않고 끝난 결과
  printf '%s|%s|%s' "$(MERGE_TURN_REGISTER_SECS=0 r37_loop "$1" '이동 실제')" \
    "$(r37_n "$1" warns "(없는 워크플로: $2)")" "$(r37_n "$1" parks '')"
}
r37_repo late '' r37_wf_late; printf 'W1,W2\nW1\n' > "$R37/late/checks"; printf 'W1\n' > "$R37/late/runs"
check "37: 실행이 아직 만들어지지 않은 워크플로가 push 로 시작되는 것이면 상한 뒤 이름을 경고하고 park 없이 4 다" \
  "$(r37_none late W2)" "4/0/줄 밖|1|0"
r37_repo nofile '' r37_wf_drop; printf 'W1,X\nW1\n' > "$R37/nofile/checks"; printf 'W1\n' > "$R37/nofile/runs"
check "37: 어느 트리에도 파일이 없는 워크플로는 시작 조건을 알 수 없어 넘기지 않고 4 다" \
  "$(r37_none nofile X)" "4/0/줄 밖|1|0"
r37_repo renheld '' r37_wf_ren; printf 'W1,W2\nW1\n' > "$R37/renheld/checks"; printf 'W1\nW3\n' > "$R37/renheld/runs"
check "37: 베이스가 이름을 바꾼 워크플로의 실행에 아직 검사가 없으면 두 이름을 경고하고 4 다" \
  "$(r37_none renheld 'W2, W3')" "4/0/줄 밖|1|0"
r37_repo renlate '' r37_wf_ren; printf 'W1,W2\nW1\n' > "$R37/renlate/checks"; printf 'W1\n' > "$R37/renlate/runs"
check "37: 베이스가 이름을 바꾼 워크플로의 실행이 아직 없으면 넘기지 않고 4 다" \
  "$(r37_none renlate W2)" "4/0/줄 밖|1|0"
r37_repo rendone '' r37_wf_ren; printf 'W1,W2\nW1,W3\n' > "$R37/rendone/checks"; printf 'W1\nW3\n' > "$R37/rendone/runs"
check "37: 베이스가 이름을 바꾼 워크플로의 검사가 새 이름으로 있으면 0 으로 머지에 간다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop rendone '이동 실제')|$(r37_n rendone warns '돌지 않은 워크플로가 있습니다 (W2)')" "0/0/쥠|1"
r37_repo drop '' r37_wf_drop; printf 'W1,W2\nW1\n' > "$R37/drop/checks"; printf 'W1\n' > "$R37/drop/runs"
check "37: 베이스가 지운 워크플로는 이름을 경고하고 0 으로 머지에 간다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop drop '이동 실제')|$(r37_n drop warns '돌지 않은 워크플로가 있습니다 (W2)')" "0/0/쥠|1"
r37_bad=""
r37_on() {  # r37_on <기대> <on 의 내용> — 시작 조건 판독 한 사례. 실패는 모아서 한 줄로 낸다.
  local got; got=$(printf 'name: x\n%b\njobs: {}\n' "$2" | driver_workflow_on_push seg/a-1)
  [ "$got" = "$1" ] || r37_bad="$r37_bad [$2 → ${got:-빈 값}]"
}
r37_on 가능 'on: push'
r37_on 가능 'on: [workflow_dispatch, pull_request]'
r37_on 가능 'on:\n  - workflow_dispatch\n  - push'
r37_on 가능 'on:\n- pull_request'
r37_on 가능 'on:\n  pull_request:\n  workflow_dispatch:'
r37_on 가능 'on:\n  pull_request:\n    branches: [main]'
r37_on 가능 'on:\n  pull_request:\n    types: [opened, synchronize]'
r37_on 가능 'on:\n  pull_request_target:\n    types:\n      - opened\n      - "synchronize"'
r37_on 가능 'on:\n  pull_request:\n    types: [opened,\n      synchronize]'
r37_on 가능 'on:\n  pull_request:\n    types: [labeled]\n  push:\n    branches: [main, seg/a-1]'
r37_on 가능 "on:\n  push:\n    branches:\n      - main\n      - 'seg/**'"
r37_on 가능 'on:\n  push:\n    branches-ignore: [main]'
r37_on 가능 'on:\n  push:\n    paths: [a.txt]'
r37_on 가능 'on: {pull_request: {types: [opened]}}'
r37_on 가능 'on:\n  pull_request: &a\n    types: [opened]'
r37_on 가능 'on:\n  pull_request_target:\n    types: [labeled]'
r37_on 가능 'on: deployment_status'
r37_on 가능 'on:\n  workflow_dispatch:\n  deployment:'
r37_on 가능 'x: 1'
r37_on 안함 'on: workflow_dispatch'
r37_on 안함 'on: [workflow_dispatch, schedule]'
r37_on 안함 '"on":\n  pull_request:\n    types: [opened, labeled] # synchronize'
r37_on 안함 'on:\n  pull_request:\n    types:\n    - opened\n    branches: [main]'
r37_on 안함 'on:\n  push:\n    branches: [main]\n    tags: ["v*"]\n  pull_request:\n    types: [labeled]'
r37_on 안함 'on:\n  push:\n    tags:\n      - "v*"\n  schedule:\n    - cron: "0 0 * * *"'
check "37: 시작 조건 판독은 push 로 시작되지 않음이 확인되는 모양만 안함 이고 나머지는 가능 이다" "$r37_bad" ""

r37_repo gone '' r37_wf_gone; printf 'W1,W2\nW1\n' > "$R37/gone/checks"; printf 'W1\n' > "$R37/gone/runs"
check "37: PR 을 열거나 라벨을 붙일 때만 도는 워크플로는 상한 뒤 이름을 경고하고, 차례를 쥔 채 0 으로 머지에 간다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop gone '이동 실제')|$(r37_acts gone)|$(r37_n gone warns '돌지 않은 워크플로가 있습니다 (W2)')|$(r37_has gone)|$(r37_n gone parks '')" \
  "0/0/쥠|줄섬,잡음,재합류|1|합침|0"
r37_repo norun; printf 'W1,W2\nW1\n' > "$R37/norun/checks"
check "37: 새 HEAD 의 실행 목록을 읽지 못하면 빠진 워크플로를 넘기지 않고 4 다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop norun '이동 실제')|$(r37_n norun warns '(없는 워크플로: W2)')" "4/0/줄 밖|1"
r37_repo svc '' r37_wf_gone; printf -- '-,W2\n-\n' > "$R37/svc/checks"; : > "$R37/svc/runs"
check "37: 새 HEAD 에 워크플로 밖의 검사만 있고 실행이 하나도 없으면 빠진 워크플로를 넘기지 않고 4 다" \
  "$(r37_none svc W2)" "4/0/줄 밖|1|0"
r37_repo bare; printf 'W1\n없음\n' > "$R37/bare/checks"; : > "$R37/bare/runs"
check "37: 새 HEAD 에 검사가 하나도 없으면 실행이 없어도 빠진 워크플로를 넘기지 않고 4 다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop bare '이동 실제')|$(r37_n bare warns '(없는 워크플로: W1)')" "4/0/줄 밖|1"
r37_repo nochk; printf '없음\n없음\nW1\n' > "$R37/nochk/checks"
check "37: 앞 HEAD 에 검사가 없었으면 새 HEAD 의 검사 하나로 등록이 끝난다" \
  "$(r37_loop nochk '이동 실제')|$(cat "$R37/nochk/checked")" "0/0/쥠|3"
r37_repo ext; printf -- '-,W1\nW1\n' > "$R37/ext/checks"
check "37: 워크플로 밖의 검사는 늦게 붙을 수 있어 기다리지 않는다" \
  "$(MERGE_TURN_REGISTER_SECS=0 r37_loop ext '이동 실제')|$(cat "$R37/ext/checked")" "0/0/쥠|2"
r37_repo unread; printf '실패\n' > "$R37/unread/checks"
check "37: push 전 검사 목록을 읽지 못하면 push 하지 않고 예산만큼 다시 본 뒤 park 없이 4 다" \
  "$(r37_loop unread '이동 실제')|$(r37_has unread)|$(r37_n unread parks '')" "4/2/줄 밖|안합침|0"

# 다른 세그먼트가 차례를 쥔 동안의 기다림은 마감까지만 이어지고 예산을 쓰지 않는다.
r37_repo wait
printf '이동 포함\n' > "$R37/wait/plan"
r37_hold() { driver_merge_identity; run_gate_call gate_base_check_row Q; }
r37_in wait r37_hold
check "37: 차례를 기다리는 동안 마감이 지나면 줄에서 나와 5 이고, 예산을 쓰지 않고 park 하지 않는다" \
  "$(R37DL=3 r37_loop wait '이동 포함')|$(cat "$R37/wait/laps")|$(r37_n wait parks '')|$(r37_n wait ledger.md '세그먼트=S | 레포=o/r | 행위=잡음')" \
  "5/0/줄 밖|3|0|0"

tr_summary
