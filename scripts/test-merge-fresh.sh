#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The merge freshness verdict.
#
# `plugins/cc-cmds/orchestrator/merge-fresh.sh` tested on its own, on throwaway
# repositories whose base gained a known set of commits. Nothing here reaches
# the network, the real state root or a real run.
#
# Usage: bash scripts/test-merge-fresh.sh

set -uo pipefail

CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-merge-fresh.XXXXXX")
XDG_STATE_HOME="$WORK/state"
FLEET_PACE_ROOT="$WORK/pace"
ORCH_HOST_OS=Linux
export XDG_STATE_HOME FLEET_PACE_ROOT ORCH_HOST_OS
mkdir -p "$XDG_STATE_HOME" "$FLEET_PACE_ROOT"

MF_PIDS=""
mf_cleanup() {
  local p
  for p in $MF_PIDS; do kill "$p" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap mf_cleanup EXIT

# shellcheck source=/dev/null
. "$script_dir/wait-fixture.sh"
# shellcheck source=/dev/null
. "$ORCH/liveness.sh"
# shellcheck source=/dev/null
. "$ORCH/merge-fresh.sh"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
ng() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '  %s\n' "$2"; }
expect_eq() {
  # expect_eq <name> <want> <got>
  if [ "$2" = "$3" ]; then ok "$1"; else ng "$1" "want=[$2] got=[$3]"; fi
}

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The driver and the gate both reach this file, and the gate runs under `set -e`.
expect_eq '엄격한 셸에서 두 번 실어도 죽지 않는다' 산다 \
  "$(bash -c 'set -euo pipefail; . "$1/liveness.sh"; . "$1/merge-fresh.sh"; . "$1/merge-fresh.sh"; printf 산다' _ "$ORCH" 2>&1)"

# ---------------------------------------------------------------------------
# The verdict
# ---------------------------------------------------------------------------

R="$WORK/repo"
mkdir -p "$R"
g() { (cd "$R" && git "$@"); }
put() {
  # put <path> <content> — write a file in the fixture repository.
  mkdir -p "$(dirname "$R/$1")"
  printf '%s\n' "$2" > "$R/$1"
}
g init -q -b master
put src/a.sh 'a'
put CHANGELOG.md '# log'
put plugins/cc-cmds/.claude-plugin/plugin.json '{"version":"1.0.0"}'
g add -A; g commit -q -m init
BASE0=$(g rev-parse HEAD)

g checkout -q -b seg
put src/seg.sh 'seg'
g add -A; g commit -q -m 'feat: seg'
HEAD_SEG=$(g rev-parse HEAD)
g checkout -q master

verdict() { merge_fresh_verdict "$R" "$1" "$2" "$3" | cut -f1; }

expect_eq '베이스 끝이 HEAD 의 조상이면 포함' 포함 "$(verdict Nharu/cc-cmds "$BASE0" "$HEAD_SEG")"

put CHANGELOG.md '# log 2'
put plugins/cc-cmds/.claude-plugin/plugin.json '{"version":"1.1.0"}'
g add -A; g commit -q -m 'chore(release): v1.1.0'
put changelog.d/archive/v1.1.0/one.md 'archived'
g add -A; g commit -q -m 'chore(release): archive fragments'
g commit -q --allow-empty -m 'chore: empty'
REL_TIP=$(g rev-parse HEAD)
expect_eq '빠진 커밋이 릴리스 경로만 바꿨으면 릴리스만 (changelog.d 아래 보관 경로와 빈 커밋 포함)' \
  릴리스만 "$(verdict Nharu/cc-cmds "$REL_TIP" "$HEAD_SEG")"
expect_eq '슬러그의 대소문자는 목록을 가르지 않는다' \
  릴리스만 "$(verdict nharu/CC-CMDS "$REL_TIP" "$HEAD_SEG")"
expect_eq '릴리스 경로 목록이 없는 레포는 같은 커밋이어도 낡음' \
  낡음 "$(verdict other/repo "$REL_TIP" "$HEAD_SEG")"

put src/a.sh 'a2'
put CHANGELOG.md '# log 3'
g add -A; g commit -q -m 'chore(release): v1.2.0'
STALE_TIP=$(g rev-parse HEAD)
expect_eq '릴리스 제목의 커밋이 다른 경로를 바꿨으면 낡음' \
  낡음 "$(verdict Nharu/cc-cmds "$STALE_TIP" "$HEAD_SEG")"
expect_eq '낡음의 사유가 바꾼 경로를 적는다' \
  'src/a.sh' "$(merge_fresh_verdict "$R" Nharu/cc-cmds "$STALE_TIP" "$HEAD_SEG" | cut -f2 | grep -o 'src/a.sh')"

# A file moved from outside the list into it is a change outside the list: the
# old path is one of the changed paths, since renames are not tracked.
g reset -q --hard "$REL_TIP"
mkdir -p "$R/changelog.d"
g mv src/a.sh changelog.d/a.sh
g commit -q -m 'chore(release): v1.2.1'
expect_eq '목록 밖에서 목록 안으로 옮긴 커밋은 낡음' \
  낡음 "$(verdict Nharu/cc-cmds "$(g rev-parse HEAD)" "$HEAD_SEG")"

g reset -q --hard "$REL_TIP"
put 'src/a|b.sh' 'pipe'
g add -A; g commit -q -m 'feat: pipe'
expect_eq '사유는 원장 행을 가르는 문자를 싣지 않는다' 0 \
  "$(merge_fresh_verdict "$R" Nharu/cc-cmds "$(g rev-parse HEAD)" "$HEAD_SEG" | grep -c '|')"

# A merge commit titled as a release that brought a non-release path in.
g reset -q --hard "$REL_TIP"
g checkout -q -b side "$REL_TIP"
put src/side.sh 'side'
g add -A; g commit -q -m 'feat: side'
g checkout -q master
g merge -q --no-ff -m 'chore(release): v1.3.0' side
MERGE_TIP=$(g rev-parse HEAD)
expect_eq '첫째 부모와 비교한 머지 커밋이 다른 경로를 들였으면 낡음' \
  낡음 "$(verdict Nharu/cc-cmds "$MERGE_TIP" "$HEAD_SEG")"

# A head whose history shares nothing with the base: the base's root commit is
# compared against the empty tree.
g checkout -q --orphan lone
g rm -rq --cached . >/dev/null 2>&1
put only/x 'x'
g add only/x; g commit -q -m lone
LONE=$(g rev-parse HEAD)
g checkout -q -f master
expect_eq '공통 조상이 없으면 루트 커밋을 빈 트리와 비교해 낡음' \
  낡음 "$(verdict Nharu/cc-cmds "$REL_TIP" "$LONE")"

# A root commit inside the list is inside the list: the commit id is not read
# as a path.
R2="$WORK/repo2"
mkdir -p "$R2"
(cd "$R2" && git init -q -b master && printf 'x\n' > CHANGELOG.md && git add -A && git commit -q -m init)
R2_BASE=$(cd "$R2" && git rev-parse HEAD)
(cd "$R2" && git checkout -q --orphan seg && printf 'y\n' > s && git add s && git commit -q -m seg)
R2_HEAD=$(cd "$R2" && git rev-parse HEAD)
expect_eq '뿌리 커밋이 릴리스 경로만 담았으면 릴리스만' \
  릴리스만 "$(merge_fresh_verdict "$R2" Nharu/cc-cmds "$R2_BASE" "$R2_HEAD" | cut -f1)"

MISSING=0123456789abcdef0123456789abcdef01234567
expect_eq '객체가 없는 베이스 끝은 미상' 미상 "$(verdict Nharu/cc-cmds "$MISSING" "$HEAD_SEG")"
expect_eq '미상의 사유가 fetch 를 말한다' fetch \
  "$(merge_fresh_verdict "$R" Nharu/cc-cmds "$MISSING" "$HEAD_SEG" | cut -f2 | grep -o fetch)"
expect_eq '객체가 없는 HEAD 는 미상' 미상 "$(verdict Nharu/cc-cmds "$REL_TIP" "$MISSING")"
expect_eq '40자 sha 가 아닌 값은 미상' 미상 "$(verdict Nharu/cc-cmds master "$HEAD_SEG")"
expect_eq '읽을 수 없는 디렉터리는 미상' 미상 "$(merge_fresh_verdict "$WORK/nowhere" Nharu/cc-cmds "$REL_TIP" "$HEAD_SEG" | cut -f1)"
rc=0; merge_fresh_verdict "$R" Nharu/cc-cmds "$MISSING" "$HEAD_SEG" >/dev/null || rc=$?
expect_eq '판정은 미상이어도 종료 코드 0' 0 "$rc"

printf '\n결과: %s 통과, %s 실패\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
