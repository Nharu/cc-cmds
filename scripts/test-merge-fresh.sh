#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The merge freshness verdict and the per-repository merge turn.
#
# Two pieces of `plugins/cc-cmds/orchestrator/merge-fresh.sh`, tested on their
# own: the verdict on throwaway repositories whose base gained a known set of
# commits, and the turn on a temporary state root whose runs are stood in for by
# processes this suite starts and kills. Times are made by editing the stored
# value, never by waiting. Nothing here reaches the network, the real state root
# or a real run.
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

# ---------------------------------------------------------------------------
# The merge turn
# ---------------------------------------------------------------------------

# A process standing in for a run's driver: its pid and start fingerprint go
# into the entry, and killing it is the run dying.
mf_live() {
  # mf_live <var-pid> <var-fp> — the locals carry a prefix of their own, so
  # `printf -v` reaches the caller's variables even when they are named p and f.
  local _mf_p _mf_f
  wait_holder >/dev/null 2>&1 &
  _mf_p=$!
  MF_PIDS="$MF_PIDS$_mf_p "
  _mf_f=$(TZ=UTC0 cc_proc_fingerprint "$_mf_p")
  printf -v "$1" '%s' "$_mf_p"
  printf -v "$2" '%s' "$_mf_f"
}
mf_kill() {
  # mf_kill <pid> — kill it and wait until it is gone.
  kill -9 "$1" 2>/dev/null
  wait "$1" 2>/dev/null
}

ROWS="$WORK/rows"
: > "$ROWS"
mf_rec() {
  # The recorder the gate and the driver pass: one line per `머지 차례` row.
  printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >> "$ROWS"
}
rows() { grep -c -- "$1" "$ROWS" || true; }

NOWS=$(date -u +%s)
FMT='cc-merge-turn v1'

mkrun() {
  # mkrun <run-id> — a run directory with nothing alive in it and a ledger that
  # can be read, which is what reads as dead. Prints the path.
  mkdir -p "$WORK/runs/$1"
  : >> "$WORK/runs/$1/ledger.md"
  printf '%s\n' "$WORK/runs/$1/ledger.md" > "$WORK/runs/$1/ledger-path"
  printf '%s' "$WORK/runs/$1"
}
field() { sed -n "s/^$3=//p" "$1/q/$2" 2>/dev/null; }
there() { if [ -e "$1/q/$2" ]; then printf 있음; else printf 없음; fi; }
hold_of() { sed -n '2s/	.*//p' "$1/holder" 2>/dev/null; }

join_dead() {
  # join_dead <rd> <run-id> <seg> — join with no driver recorded.
  MERGE_TURN_DRIVER_PID='' MERGE_TURN_DRIVER_FP='' \
    merge_turn_join "$1" "$2" "$(mkrun "$2")" "$3" mf_rec
}
join_live() {
  # join_live <rd> <run-id> <seg> — join with a live driver stand-in.
  local p f
  mf_live p f
  MERGE_TURN_DRIVER_PID=$p MERGE_TURN_DRIVER_FP=$f \
    merge_turn_join "$1" "$2" "$(mkrun "$2")" "$3" mf_rec
  eval "PID_${2//-/_}_$3=$p"
}
pid_of() { eval "printf '%s' \"\${PID_${1//-/_}_$2:-}\""; }
state_of() { merge_turn_state "$1" "$2" "$3" | cut -f1; }
try_rc() {
  # try_rc <rd> <run-id> <seg> — the exit code of `merge_turn_try`; its line is
  # kept in a file, because the caller reads the code through a substitution.
  local rc=0
  merge_turn_try "$1" "$2" "$3" mf_rec > "$WORK/try.out" || rc=$?
  printf '%s' "$rc"
}
try_out() { cat "$WORK/try.out"; }
clear_rd() { rm -rf "$RD"; : > "$ROWS"; }

RD=$(merge_turn_repo_dir Nharu/cc-cmds "")
expect_eq '레포 디렉터리 이름은 소문자 슬러그에 __' "$XDG_STATE_HOME/cc-cmds/merge-turn/nharu__cc-cmds" "$RD"
LOCAL_RD=$(merge_turn_repo_dir "" "$R")
case "$LOCAL_RD" in
  "$XDG_STATE_HOME/cc-cmds/merge-turn/local-"????????????????) ok '슬러그 없는 대상은 git 공용 디렉터리 해시' ;;
  *) ng '슬러그 없는 대상은 git 공용 디렉터리 해시' "$LOCAL_RD" ;;
esac
g worktree add -q "$WORK/repo-wt" "$BASE0" >/dev/null 2>&1
expect_eq '같은 레포의 워크트리는 같은 디렉터리' "$LOCAL_RD" "$(merge_turn_repo_dir "" "$WORK/repo-wt")"
expect_eq '아직 없는 레포의 상태는 줄 밖' "$(printf '줄 밖\t0\t')" "$(merge_turn_state "$RD" run-a s1)"

# --- Join, take, wait, release ---
join_live "$RD" run-a s1
join_live "$RD" run-b s1
expect_eq '항목의 첫 줄은 형식 표지' "$FMT" "$(sed -n 1p "$RD/q/run-a.s1")"
expect_eq '줄 선 두 항목이 줄섬 행을 남긴다' 2 "$(rows '|줄섬|')"
expect_eq '맨 앞에 잡을 수 있게 된 시각이 적힌다' 1 "$([ -n "$(field "$RD" run-a.s1 ready)" ] && echo 1)"
expect_eq '맨 앞이 아닌 항목에는 없다' '' "$(field "$RD" run-b.s1 ready)"
expect_eq '맨 앞이 빈 차례를 잡는다' 0 "$(try_rc "$RD" run-a s1)"
expect_eq 'holder 의 첫 줄은 형식 표지' "$FMT" "$(sed -n 1p "$RD/holder")"
expect_eq '잡으면 잡을 수 있게 된 시각이 지워진다' '' "$(field "$RD" run-a.s1 ready)"
expect_eq '항목을 고친 뒤에도 첫 줄은 형식 표지' "$FMT" "$(sed -n 1p "$RD/q/run-a.s1")"
expect_eq '잡음 행' 1 "$(rows '^s1|nharu__cc-cmds|잡음|')"
expect_eq '뒤의 항목은 기다린다' 1 "$(try_rc "$RD" run-b s1)"
expect_eq '기다림 줄이 앞의 수와 쥔 항목을 적는다' "$(printf '기다림\t1\trun-a.s1')" "$(try_out)"
expect_eq '쥔 항목의 상태는 쥠' 쥠 "$(state_of "$RD" run-a s1)"
expect_eq '기다리는 항목의 상태와 앞에 선 수' "$(printf '기다림\t1\t')" "$(merge_turn_state "$RD" run-b s1)"
expect_eq '줄에 없는 항목의 시도' 1 "$(try_rc "$RD" run-z s1)"
expect_eq '줄 밖 줄' "$(printf '줄 밖\t0\t')" "$(try_out)"
expect_eq '쥔 항목의 다시 시도는 그대로 쥔다' 0 "$(try_rc "$RD" run-a s1)"
expect_eq '이 런이 쥔 세그먼트' s1 "$(merge_turn_held_segment "$RD" run-a)"
rc=0; merge_turn_held_segment "$RD" run-b >/dev/null || rc=$?
expect_eq '쥐지 않은 런에는 쥔 세그먼트가 없다' 1 "$rc"
merge_turn_release "$RD" run-a s1 머지됨 mf_rec
expect_eq '놓음 행이 사유를 적는다' 1 "$(rows '^s1|nharu__cc-cmds|놓음|머지됨|')"
expect_eq '놓은 뒤 다음 항목이 잡을 수 있다' '잡을 수 있음' "$(state_of "$RD" run-b s1)"
expect_eq '놓은 뒤 다음 항목이 잡는다' 0 "$(try_rc "$RD" run-b s1)"
expect_eq '임계 구역을 놓았다' 없음 "$([ -e "$RD/lock" ] && echo 있음 || echo 없음)"

# A rejoin takes a new sequence number and stands at the back; joining again
# while in line changes nothing.
join_live "$RD" run-a s1
seq_a=$(field "$RD" run-a.s1 seq)
if [ "$seq_a" -gt "$(field "$RD" run-b.s1 seq)" ]; then ok '다시 선 항목은 새 순번으로 뒤에 선다'; else ng '다시 선 항목은 새 순번으로 뒤에 선다'; fi
join_dead "$RD" run-a s1
expect_eq '이미 줄에 선 항목의 순번은 그대로' "$seq_a" "$(field "$RD" run-a.s1 seq)"

# --- Urgent first, but a held turn is never taken ---
join_live "$RD" run-c s1
URGENT_DIRS=""
run_urgent_source() { case " $URGENT_DIRS " in *" $1 "*) printf 'urgent' ;; esac; }
URGENT_DIRS="$WORK/runs/run-c"
expect_eq '급한 런도 쥔 차례를 빼앗지 못한다' 1 "$(try_rc "$RD" run-c s1)"
merge_turn_release "$RD" run-b s1 머지됨 mf_rec
expect_eq '급한 런이 순번이 앞선 항목보다 먼저' 1 "$(try_rc "$RD" run-a s1)"
expect_eq '급한 런이 잡는다' 0 "$(try_rc "$RD" run-c s1)"
URGENT_DIRS="$WORK/runs/run-a"
expect_eq '쥔 뒤 다른 런이 급해져도 차례는 그대로' 1 "$(try_rc "$RD" run-a s1)"
URGENT_DIRS=""

# --- `*` leaves every entry of one run and no other ---
join_live "$RD" run-c s2
merge_turn_release "$RD" run-c '*' 이월 mf_rec
expect_eq '* 는 그 런의 항목을 모두 놓는다' '없음없음' "$(there "$RD" run-c.s1)$(there "$RD" run-c.s2)"
expect_eq '* 는 다른 런의 항목을 두고 간다' 있음 "$(there "$RD" run-a.s1)"
clear_rd

# --- A finished run is reclaimed at once; an empty done is not an end ---
join_live "$RD" run-d s1
join_live "$RD" run-e s1
expect_eq 'd 가 잡는다' 0 "$(try_rc "$RD" run-d s1)"
printf 'done\n' > "$WORK/runs/run-d/done"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '비지 않은 done 의 항목은 곧바로 회수' 없음 "$(there "$RD" run-d.s1)"
expect_eq '끝난 런 회수 행이 상대를 적는다' 1 "$(rows '^s9|nharu__cc-cmds|회수|끝난 런|run-d.s1|')"
expect_eq '회수가 뒤의 런을 풀어 준다' '잡을 수 있음' "$(state_of "$RD" run-e s1)"
: > "$WORK/runs/run-e/done"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 done 은 끝이 아니다 — 살아 있으면 남는다' 있음 "$(there "$RD" run-e.s1)"
mf_kill "$(pid_of run-e s1)"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 done 이고 생존 증거가 없으면 처음 본 시각만 적힌다' '있음1' \
  "$(there "$RD" run-e.s1)$([ -n "$(field "$RD" run-e.s1 dead)" ] && echo 1)"
merge_turn__set "$RD/q/run-e.s1" dead "$((NOWS - 500))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '600초 전에는 회수하지 않는다' 있음 "$(there "$RD" run-e.s1)"
merge_turn__set "$RD/q/run-e.s1" dead "$((NOWS - 601))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '600초가 지나면 죽은 런으로 회수' 없음 "$(there "$RD" run-e.s1)"
expect_eq '죽은 런 회수 행' 1 "$(rows '|회수|죽은 런|run-e.s1|')"

# --- A run directory that is gone gives no answer: the same 600 seconds ---
join_dead "$RD" run-gone s1
rm -rf "$WORK/runs/run-gone"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '런 디렉터리가 없으면 처음 본 시각이 적힌다' 1 "$([ -n "$(field "$RD" run-gone.s1 dead)" ] && echo 1)"
merge_turn__set "$RD/q/run-gone.s1" dead "$((NOWS - 601))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '런 디렉터리가 없는 항목도 600초 뒤 회수' 없음 "$(there "$RD" run-gone.s1)"

# --- Evidence of life in between clears the first-seen time ---
join_live "$RD" run-f s1
merge_turn__set "$RD/q/run-f.s1" dead "$((NOWS - 601))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '근거가 돌아오면 처음 본 시각을 지우고 남긴다' '있음' "$(there "$RD" run-f.s1)$(field "$RD" run-f.s1 dead)"
clear_rd

# --- Runs that wait, and a run whose ledger cannot be read, are not dead ---
mf_live wp wfp
waits_kept() {
  # waits_kept <label> <run-id> <want verdict> — the entry of a run whose
  # verdict is that one stays after a first-seen time 601 seconds old.
  local led=""
  IFS= read -r led < "$WORK/runs/$2/ledger-path"
  expect_eq "$1 픽스처의 판별" "$3" "$(cc_run_liveness "$WORK/runs/$2" "$led" | cut -f1)"
  MERGE_TURN_DRIVER_PID='' MERGE_TURN_DRIVER_FP='' merge_turn_join "$RD" "$2" "$WORK/runs/$2" s1 mf_rec
  merge_turn__set "$RD/q/$2.s1" dead "$((NOWS - 601))"
  merge_turn_sweep "$RD" mf_rec s9
  expect_eq "$1 런은 600초 뒤에도 남는다" 있음 "$(there "$RD" "$2.s1")"
}
mkrun run-w >/dev/null
printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:s1#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
  "$wp" "$(cc_proc_fingerprint "$wp")" "$(date -u +%s)" > "$WORK/runs/run-w/s1.waiting"
waits_kept '신선한 계정 대기자' run-w 할당량대기
mkrun run-v >/dev/null
printf -- '- `계정 이전` | 세그먼트=s1 | 결과=대기 | 재개 시각=2099-01-01T00:00:00Z |\n' > "$WORK/runs/run-v/ledger.md"
waits_kept '계정 이전 대기' run-v 할당량대기
mkrun run-h >/dev/null
mkdir -p "$WORK/runs/run-h/halt"
printf '**분류**: gate-unanswerable\n' > "$WORK/runs/run-h/halt/s1#1.md"
waits_kept '사람대기' run-h 사람대기
mkrun run-u >/dev/null
printf '%s\n' "$WORK/runs/run-u/no-such-ledger.md" > "$WORK/runs/run-u/ledger-path"
waits_kept '불명' run-u 불명
clear_rd

# --- Two hours expire a held turn; the idle front goes to the back ---
join_live "$RD" run-g s1
join_live "$RD" run-h2 s1
expect_eq 'g 가 잡는다' 0 "$(try_rc "$RD" run-g s1)"
printf '%s\nrun-g.s1\t%s\n' "$FMT" "$((NOWS - 7100))" > "$RD/holder"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '7200초 전에는 쥔 차례를 거두지 않는다' run-g.s1 "$(hold_of "$RD")"
printf '%s\nrun-g.s1\t%s\n' "$FMT" "$((NOWS - 7201))" > "$RD/holder"
seq_before=$(field "$RD" run-g.s1 seq)
merge_turn_sweep "$RD" mf_rec s9
expect_eq '2시간 상한 만료 행' 1 "$(rows '|만료|2시간 상한|run-g.s1|')"
seq_after=$(field "$RD" run-g.s1 seq)
if [ "${seq_after:-0}" -gt "$seq_before" ]; then ok '만료된 항목은 새 순번으로 줄 뒤에 남는다'; else ng '만료된 항목은 새 순번으로 줄 뒤에 남는다' "$seq_before → $seq_after"; fi
expect_eq '만료 뒤 맨 앞은 h2' '잡을 수 있음' "$(state_of "$RD" run-h2 s1)"
merge_turn__set "$RD/q/run-h2.s1" ready "$((NOWS - 601))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 차례를 600초 잡지 않은 맨 앞은 뒤로' 1 "$(rows '|만료|맨 앞에서 잡지 않음|run-h2.s1|')"
expect_eq '뒤로 간 뒤 맨 앞은 g' '잡을 수 있음' "$(state_of "$RD" run-g s1)"
expect_eq '뒤로 간 항목의 잡을 수 있게 된 시각은 지워진다' '' "$(field "$RD" run-h2.s1 ready)"
clear_rd

# --- An expiry outranks urgency ---
join_live "$RD" run-r s1
join_live "$RD" run-s s1
URGENT_DIRS="$WORK/runs/run-r"
expect_eq '급한 r 이 잡는다' 0 "$(try_rc "$RD" run-r s1)"
printf '%s\nrun-r.s1\t%s\n' "$FMT" "$(( $(date -u +%s) - 7201 ))" > "$RD/holder"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '2시간 상한에 걸린 급한 런은 급하지 않은 대기자 뒤로 간다' '잡을 수 있음 기다림' \
  "$(state_of "$RD" run-s s1) $(state_of "$RD" run-r s1)"
join_live "$RD" run-t s1
expect_eq '만료 뒤에 온 항목은 만료된 항목 뒤에 선다' "$(printf '기다림\t1\t 기다림\t2\t')" \
  "$(merge_turn_state "$RD" run-r s1) $(merge_turn_state "$RD" run-t s1)"
join_live "$RD" run-r s1
expect_eq '줄에 선 채 다시 서도 만료 표시는 남는다' 1 "$(field "$RD" run-r.s1 expired)"
expect_eq '급하지 않은 대기자가 잡는다' 0 "$(try_rc "$RD" run-s s1)"
merge_turn_release "$RD" run-s s1 머지됨 mf_rec
expect_eq '만료된 급한 런이 제 차례에 잡고 표시가 지워진다' '0 ' "$(try_rc "$RD" run-r s1) $(field "$RD" run-r.s1 expired)"
merge_turn_release "$RD" run-r s1 머지됨 mf_rec
join_live "$RD" run-r s1
expect_eq '놓고 다시 서면 급함이 돌아온다' '잡을 수 있음' "$(state_of "$RD" run-r s1)"
merge_turn__set "$RD/q/run-r.s1" ready "$(( $(date -u +%s) - 601 ))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 차례를 600초 잡지 않은 급한 맨 앞도 뒤로 간다' '잡을 수 있음 기다림' \
  "$(state_of "$RD" run-t s1) $(state_of "$RD" run-r s1)"
URGENT_DIRS=""
clear_rd

# --- Going to the back is no evidence of life ---
join_dead "$RD" run-q s1
merge_turn__set "$RD/q/run-q.s1" dead "$((NOWS - 300))"
merge_turn__set "$RD/q/run-q.s1" ready "$((NOWS - 601))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '줄 뒤로 가도 처음 본 시각은 남는다' "$((NOWS - 300))" "$(field "$RD" run-q.s1 dead)"
clear_rd

# --- The critical section ---
join_live "$RD" run-i s1
mkdir "$RD/lock"
rc=0
OUT=$(MERGE_TURN_LOCK_WAIT_SECONDS=1 merge_turn_try "$RD" run-i s1 mf_rec) || rc=$?
expect_eq '소유자 줄이 없는 새 잠금은 기다리다 차례 없음' "$(printf '1 차례 없음\t0\t')" "$rc $OUT"
rc=0; MERGE_TURN_LOCK_WAIT_SECONDS=1 merge_turn_release "$RD" run-i s1 정리 mf_rec || rc=$?
expect_eq '잠금을 얻지 못한 놓기는 항목을 그대로 둔다' '1 있음' "$rc $(there "$RD" run-i.s1)"
# `touch -t` reads local time.
touch -t "$(date -r "$((NOWS - 601))" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$((NOWS - 601))" +%Y%m%d%H%M.%S)" "$RD/lock"
expect_eq '600초 넘은 소유자 줄 없는 잠금은 거둬 잡는다' 0 "$(try_rc "$RD" run-i s1)"
mkdir "$RD/lock"
printf '%s %s\n' 999999 'Thu Jan 1 00:00:00 1970' > "$RD/lock/owner"
expect_eq '죽은 소유자의 잠금은 곧바로 거둔다' 0 "$(try_rc "$RD" run-i s1)"
mf_live lp lfp
mkdir "$RD/lock"
printf '%s %s\n' "$lp" "$lfp" > "$RD/lock/owner"
rc=0; OUT=$(MERGE_TURN_LOCK_WAIT_SECONDS=1 merge_turn_try "$RD" run-i s1 mf_rec) || rc=$?
expect_eq '살아 있는 소유자의 잠금은 빼앗지 않는다' "1 $lp $lfp" "$rc $(cat "$RD/lock/owner")"
rc=0; merge_turn__lock_reclaim "$RD/lock" '1 다른 소유자' || rc=$?
expect_eq '판정한 소유자가 아닌 잠금은 되돌려 놓는다' "1 $lp $lfp" "$rc $(cat "$RD/lock/owner")"
rm -rf "$RD/lock"
clear_rd

# --- Concurrent tries: exactly one holder ---
for x in 1 2 3 4; do join_live "$RD" "run-p$x" s1; done
conc_pids=""
for x in 1 2 3 4; do
  ( MERGE_TURN_LOCK_WAIT_SECONDS=60 merge_turn_try "$RD" "run-p$x" s1 "" >/dev/null 2>&1; echo $? > "$WORK/conc.$x" ) &
  conc_pids="$conc_pids $!"
done
# The driver stand-ins are background children too; wait for the tries alone.
for x in $conc_pids; do wait "$x"; done
held=0
for x in 1 2 3 4; do [ "$(cat "$WORK/conc.$x")" = 0 ] && held=$((held + 1)); done
expect_eq '동시에 시도해도 한 항목만 잡는다' 1 "$held"
expect_eq '잡은 항목은 맨 앞' run-p1.s1 "$(hold_of "$RD")"
clear_rd

# --- Writer and reader in different time zones ---
mf_live tp tfp
( TZ=Asia/Seoul; export TZ
  MERGE_TURN_DRIVER_PID=$tp MERGE_TURN_DRIVER_FP=$tfp merge_turn_join "$RD" run-tz "$(mkrun run-tz)" s1 mf_rec )
( TZ=America/New_York; export TZ; merge_turn_sweep "$RD" mf_rec s9 )
expect_eq '시간대가 다른 읽는 쪽도 드라이버를 산 것으로 읽는다' '있음' "$(there "$RD" run-tz.s1)$(field "$RD" run-tz.s1 dead)"
mkdir "$RD/lock"
printf '%s %s\n' "$tp" "$tfp" > "$RD/lock/owner"
rc=0; ( TZ=America/New_York; export TZ; MERGE_TURN_LOCK_WAIT_SECONDS=1 merge_turn_sweep "$RD" ) || rc=$?
expect_eq '시간대가 달라도 산 소유자의 잠금은 그대로' '1 있음' "$rc $([ -d "$RD/lock" ] && echo 있음)"
rm -rf "$RD/lock"
clear_rd

# --- Temporary names, broken items and other formats ---
join_live "$RD" run-k s1
printf 'half' > "$RD/q/.tmp.run-l.s1.1"
printf 'half' > "$RD/.tmp.holder.1"
expect_eq '임시 이름만 남은 파일은 읽지 않는다' '잡을 수 있음' "$(state_of "$RD" run-k s1)"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '걷기가 남은 임시 파일을 치운다' 0 "$(find "$RD" -name '.tmp.*' | wc -l | tr -d ' ')"
join_live "$RD" run-m s1
printf '%s\nrun_id=run-k\nseg=s1\n' "$FMT" > "$RD/q/run-k.s1"
printf 'x\n' > "$RD/seq"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '표지는 맞고 나머지를 읽을 수 없는 항목은 걷는다' 없음 "$(there "$RD" run-k.s1)"
expect_eq '읽을 수 없는 항목의 회수 행' 1 "$(rows '|회수|읽을 수 없는 항목|run-k.s1|-')"
expect_eq '읽을 수 없는 seq 는 남은 항목의 가장 큰 순번으로' "$(field "$RD" run-m.s1 seq)" "$(cat "$RD/seq")"
printf '%s\nrun-m.s1\n' "$FMT" > "$RD/holder"
expect_eq '읽을 수 없는 holder 는 빈 차례로 보고 잡는다' "0 run-m.s1" "$(try_rc "$RD" run-m s1) $(hold_of "$RD")"
printf '%s\nrun-none.s1\t%s\n' "$FMT" "$NOWS" > "$RD/holder"
expect_eq '항목이 없는 holder 는 빈 차례로 보고 잡는다' "0 run-m.s1" "$(try_rc "$RD" run-m s1) $(hold_of "$RD")"

printf 'cc-merge-turn v2\nrun=other\n' > "$RD/q/other.s1"
before=$(cat "$RD/q/other.s1")
merge_turn_sweep "$RD" mf_rec s9
expect_eq '모르는 형식의 항목은 걷지도 고치지도 않는다' "$before" "$(cat "$RD/q/other.s1" 2>/dev/null)"
expect_eq '모르는 형식이 있는 레포의 시도는 2' 2 "$(try_rc "$RD" run-m s1)"
expect_eq '형식 모름 줄이 그 항목을 적는다' "$(printf '형식 모름\t0\tother.s1')" "$(try_out)"
rc=0; join_dead "$RD" run-n s1 || rc=$?
expect_eq '모르는 형식이 있는 레포에는 줄 서지 못한다' '2 없음' "$rc $(there "$RD" run-n.s1)"
expect_eq '모르는 형식이 있는 레포의 상태' '형식 모름' "$(state_of "$RD" run-m s1)"
merge_turn_release "$RD" run-m s1 정리 mf_rec
expect_eq '제 항목은 놓을 수 있다' 없음 "$(there "$RD" run-m.s1)"
rm -f "$RD/q/other.s1"
printf 'cc-merge-turn v2\nother\n' > "$RD/holder"
join_live "$RD" run-m s1; merge_turn_sweep "$RD" mf_rec s9
expect_eq '모르는 형식의 holder 도 그대로 둔다' 'cc-merge-turn v2' "$(sed -n 1p "$RD/holder")"
clear_rd

# The gate runs under `set -e`: no call may end the shell that made it.
expect_eq '엄격한 셸에서 차례 한 바퀴' '끝 0' "$(
  bash -c 'set -euo pipefail
    . "$1/liveness.sh"; . "$1/merge-fresh.sh"
    rd=$(merge_turn_repo_dir Nharu/strict ""); d=$2
    merge_turn_state "$rd" r s >/dev/null
    merge_turn_join "$rd" r "$d" s; merge_turn_join "$rd" r2 "$d" s
    merge_turn_try "$rd" r s; merge_turn_state "$rd" r2 s >/dev/null
    merge_turn_sweep "$rd"; merge_turn_release "$rd" r s 끝; merge_turn_release "$rd" r2 "*" 끝
    printf "끝 %s" "$(find "$rd/q" -type f | wc -l | tr -d " ")"' _ "$ORCH" "$(mkrun run-strict)" 2>&1)"

# ---------------------------------------------------------------------------
# A driver killed while it holds the turn is reclaimed, and a recycled pid does
# not keep it alive.
# ---------------------------------------------------------------------------
r1_case() {
  # r1_case <label> <mode> — mode `kill` kills the holder's driver; mode
  # `reuse` keeps the recorded fingerprint of a killed process beside a live
  # process's pid.
  local label=$1 mode=$2 f other ofp
  clear_rd
  join_live "$RD" run-x s1
  join_live "$RD" run-y s1
  [ "$(try_rc "$RD" run-x s1)" = 0 ] || { ng "$label: x 가 잡지 못했다"; return; }
  mf_kill "$(pid_of run-x s1)"
  if [ "$mode" = reuse ]; then
    # Start times have whole seconds: the stand-in must not share the dead one's.
    f='Thu Jan 1 00:00:00 1970'
    mf_live other ofp
    merge_turn__set "$RD/q/run-x.s1" driver_pid "$other"
    merge_turn__set "$RD/q/run-x.s1" driver_fp "$f"
  fi
  expect_eq "$label: 둘째 런의 첫 시도는 실패" 1 "$(try_rc "$RD" run-y s1)"
  expect_eq "$label: 첫 런에 처음 본 시각" 1 "$([ -n "$(field "$RD" run-x.s1 dead)" ] && echo 1)"
  merge_turn__set "$RD/q/run-x.s1" dead "$((NOWS - 601))"
  expect_eq "$label: 601초 앞당기면 둘째 런이 잡는다" 0 "$(try_rc "$RD" run-y s1)"
  expect_eq "$label: 회수 행이 첫 런을 적는다" 1 "$(rows '|회수|죽은 런|run-x.s1|')"
}
r1_case '강제 종료' kill
r1_case 'pid 재사용' reuse

printf '\n결과: %s 통과, %s 실패\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
