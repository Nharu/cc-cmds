#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The merge freshness verdict and the per-repository merge turn.
#
# Two pieces of `plugins/cc-cmds/orchestrator/merge-fresh.sh`, tested on their
# own: the verdict on throwaway repositories whose base gained a known set of
# commits, and the turn on a temporary state root whose runs are stood in for by
# processes this suite starts and kills. Nothing here reaches the network, the
# real state root or a real run.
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
REL_TIP=$(g rev-parse HEAD)
expect_eq '빠진 커밋이 릴리스 경로만 바꿨으면 릴리스만 (changelog.d 아래 보관 경로 포함)' \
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

# A merge commit titled as a release that brought a non-release path in.
g reset -q --hard "$REL_TIP"
g checkout -q -b side "$REL_TIP"
put src/side.sh 'side'
g add -A; g commit -q -m 'feat: side'
g checkout -q master
g merge -q --no-ff -m 'chore(release): v1.3.0' side
MERGE_TIP=$(g rev-parse HEAD)
expect_eq '첫 부모와 비교한 머지 커밋이 다른 경로를 들였으면 낡음' \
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

ROWS="$WORK/rows"
: > "$ROWS"
mf_rec() {
  # The recorder the gate and the driver pass: one line per `머지 차례` row.
  printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >> "$ROWS"
}

mkrun() {
  # mkrun <run-id> — a run directory with nothing alive in it.
  mkdir -p "$WORK/runs/$1"
  printf '%s' "$WORK/runs/$1"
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
  merge_turn_try "$1" "$2" "$WORK/runs/$2" "$3" mf_rec > "$WORK/try.out" || rc=$?
  printf '%s' "$rc"
}
try_out() { cat "$WORK/try.out"; }

RD=$(merge_turn_repo_dir Nharu/cc-cmds "")
expect_eq '레포 디렉터리 이름은 소문자 슬러그에 __' "$XDG_STATE_HOME/cc-cmds/merge-turn/nharu__cc-cmds" "$RD"
LOCAL_RD=$(merge_turn_repo_dir "" "$R")
case "$LOCAL_RD" in
  "$XDG_STATE_HOME/cc-cmds/merge-turn/local-"????????????????) ok '슬러그 없는 대상은 git 공통 디렉터리 해시' ;;
  *) ng '슬러그 없는 대상은 git 공통 디렉터리 해시' "$LOCAL_RD" ;;
esac

# --- Join, take, wait, release ---
join_live "$RD" run-a s1
join_live "$RD" run-b s1
expect_eq '줄 선 두 항목이 줄섬 행을 남긴다' 2 "$(grep -c '|줄섬|' "$ROWS")"
expect_eq '맨 앞이 빈 차례를 잡는다' 0 "$(try_rc "$RD" run-a s1)"
expect_eq '잡음 행' 1 "$(grep -c '^s1|nharu__cc-cmds|잡음|' "$ROWS")"
expect_eq '뒤의 항목은 기다린다' 1 "$(try_rc "$RD" run-b s1)"
expect_eq '기다림 줄이 앞의 수와 쥔 항목을 적는다' "$(printf '기다림\t1\trun-a.s1')" "$(try_out)"
expect_eq '쥔 항목의 상태는 쥠' 쥠 "$(state_of "$RD" run-a s1)"
expect_eq '기다리는 항목의 상태' 기다림 "$(state_of "$RD" run-b s1)"
expect_eq '줄에 없는 항목은 줄 밖' 줄밖 "$(state_of "$RD" run-z s1 | tr -d ' ')"
expect_eq '줄에 없는 항목의 시도' 1 "$(try_rc "$RD" run-z s1)"
expect_eq '줄 밖 줄' "$(printf '줄 밖\t0\t')" "$(try_out)"
expect_eq '쥔 항목의 다시 시도는 그대로 쥔다' 0 "$(try_rc "$RD" run-a s1)"
expect_eq '같은 런의 쥔 세그먼트' s1 "$(merge_turn_holds_any "$RD" run-a)"
merge_turn_release "$RD" run-a s1 머지됨 mf_rec
expect_eq '놓음 행이 사유를 적는다' 1 "$(grep -c '^s1|nharu__cc-cmds|놓음|머지됨|' "$ROWS")"
expect_eq '놓은 뒤 다음 항목이 잡을 수 있다' '잡을 수 있음' "$(state_of "$RD" run-b s1)"
expect_eq '놓은 뒤 다음 항목이 잡는다' 0 "$(try_rc "$RD" run-b s1)"

# A rejoin takes a new sequence number and stands at the back.
join_live "$RD" run-a s1
seq_a=$(merge_turn__field "$RD/q/run-a.s1" seq)
seq_b=$(merge_turn__field "$RD/q/run-b.s1" seq)
if [ "$seq_a" -gt "$seq_b" ]; then ok '다시 선 항목은 새 순번으로 뒤에 선다'; else ng '다시 선 항목은 새 순번으로 뒤에 선다' "a=$seq_a b=$seq_b"; fi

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
merge_turn_release "$RD" run-c '*' 머지됨 mf_rec
merge_turn_release "$RD" run-a '*' 머지됨 mf_rec

# --- done: non-empty reclaims at once, empty falls to the no-life rule ---
join_live "$RD" run-d s1
join_live "$RD" run-e s1
expect_eq 'd 가 잡는다' 0 "$(try_rc "$RD" run-d s1)"
printf 'done\n' > "$WORK/runs/run-d/done"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '비지 않은 done 의 항목은 곧바로 회수' 0 "$([ -f "$RD/q/run-d.s1" ] && echo 1 || echo 0)"
expect_eq '끝난 런 회수 행이 상대를 적는다' 1 "$(grep -c '^s9|nharu__cc-cmds|회수|끝난 런|run-d.s1|' "$ROWS")"
expect_eq '회수 뒤 쥔 사람이 없다' '' "$(sed -n '1p' "$RD/holder" 2>/dev/null)"
: > "$WORK/runs/run-e/done"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 done 은 끝이 아니다 — 살아 있으면 남는다' 1 "$([ -f "$RD/q/run-e.s1" ] && echo 1 || echo 0)"
kill -9 "$(pid_of run-e s1)" 2>/dev/null; sleep 0.3
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 done 이고 생존 증거가 없으면 첫 발견 시각만 적힌다' 1 "$([ -f "$RD/q/run-e.s1" ] && echo 1 || echo 0)"
if [ -n "$(merge_turn__field "$RD/q/run-e.s1" dead)" ]; then ok '첫 발견 시각이 적힌다'; else ng '첫 발견 시각이 적힌다'; fi
merge_turn__set "$RD/q/run-e.s1" dead "$(( $(date -u +%s) - 601 ))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '600초가 지나면 죽은 런으로 회수' 0 "$([ -f "$RD/q/run-e.s1" ] && echo 1 || echo 0)"
expect_eq '죽은 런 회수 행' 1 "$(grep -c '|회수|죽은 런|run-e.s1|' "$ROWS")"

# --- Evidence of life in between clears the first-seen time ---
join_live "$RD" run-f s1
merge_turn__set "$RD/q/run-f.s1" dead "$(( $(date -u +%s) - 100 ))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '사이에 생존 증거가 있으면 첫 발견 시각을 지운다' '' "$(merge_turn__field "$RD/q/run-f.s1" dead)"

# --- An account waiter and a failover wait keep a run with no driver ---
mkrun run-w >/dev/null
mf_live wp wfp
printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:W1#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
  "$wp" "$(LC_ALL=C ps -o lstart= -p "$wp" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" \
  "$(( $(date -u +%s) - 5 ))" > "$WORK/runs/run-w/W1.waiting"
printf '%s\n' "$WORK/runs/run-w/ledger.md" > "$WORK/runs/run-w/ledger-path"
: > "$WORK/runs/run-w/ledger.md"
MERGE_TURN_DRIVER_PID='' MERGE_TURN_DRIVER_FP='' merge_turn_join "$RD" run-w "$WORK/runs/run-w" W1 mf_rec
merge_turn_sweep "$RD" mf_rec s9
if [ "$(cc_waiting_fresh_count "$WORK/runs/run-w" "$WORK/runs/run-w/ledger.md")" -gt 0 ]; then
  expect_eq '신선한 계정 대기자가 있는 런은 살아 있다' '' "$(merge_turn__field "$RD/q/run-w.W1" dead)"
else
  ng '신선한 계정 대기자 픽스처가 신선하지 않다'
fi
mkrun run-v >/dev/null
printf '%s\n' "$WORK/runs/run-v/ledger.md" > "$WORK/runs/run-v/ledger-path"
printf -- '- `계정 이전` | 세그먼트=S1 | 결과=대기 | 재개 시각=%s |\n' \
  "$(date -u -r "$(( $(date -u +%s) + 3600 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date -u +%s) + 3600 ))" +%Y-%m-%dT%H:%M:%SZ)" \
  > "$WORK/runs/run-v/ledger.md"
MERGE_TURN_DRIVER_PID='' MERGE_TURN_DRIVER_FP='' merge_turn_join "$RD" run-v "$WORK/runs/run-v" S1 mf_rec
merge_turn_sweep "$RD" mf_rec s9
if cc_failover_waiting_now "$WORK/runs/run-v/ledger.md"; then
  expect_eq '재개 시각이 앞인 계정 이전 대기의 런은 살아 있다' '' "$(merge_turn__field "$RD/q/run-v.S1" dead)"
else
  ng '계정 이전 대기 픽스처가 대기로 읽히지 않는다'
fi
for k in run-f.s1 run-w.W1 run-v.S1; do
  merge_turn_release "$RD" "${k%%.*}" "${k#*.}" 정리 ""
done

# --- Two hours expire a held turn; the idle front goes to the back ---
join_live "$RD" run-g s1
join_live "$RD" run-h s1
expect_eq 'g 가 잡는다' 0 "$(try_rc "$RD" run-g s1)"
printf 'run-g.s1\t%s\n' "$(( $(date -u +%s) - 7201 ))" > "$RD/holder"
seq_before=$(merge_turn__field "$RD/q/run-g.s1" seq)
merge_turn_sweep "$RD" mf_rec s9
expect_eq '2시간 상한 만료 행' 1 "$(grep -c '|만료|2시간 상한|run-g.s1|' "$ROWS")"
seq_after=$(merge_turn__field "$RD/q/run-g.s1" seq)
if [ "$seq_after" -gt "$seq_before" ]; then ok '만료된 항목은 새 순번으로 줄 뒤에 남는다'; else ng '만료된 항목은 새 순번으로 줄 뒤에 남는다' "$seq_before → $seq_after"; fi
expect_eq '만료 뒤 맨 앞은 h' '잡을 수 있음' "$(state_of "$RD" run-h s1)"
merge_turn__set "$RD/q/run-h.s1" ready "$(( $(date -u +%s) - 601 ))"
merge_turn_sweep "$RD" mf_rec s9
expect_eq '빈 차례를 600초 잡지 않은 맨 앞은 뒤로' 1 "$(grep -c '|만료|맨 앞에서 잡지 않음|run-h.s1|' "$ROWS")"
expect_eq '뒤로 간 뒤 맨 앞은 g' '잡을 수 있음' "$(state_of "$RD" run-g s1)"
merge_turn_release "$RD" run-g '*' 정리 ""
merge_turn_release "$RD" run-h '*' 정리 ""

# --- The critical section: an ownerless lock waits, and is reclaimed when old ---
mkdir "$RD/lock"
rc=0
TRY_OUT=$(MERGE_TURN_LOCK_WAIT_SECONDS=1 merge_turn_try "$RD" run-i "$WORK/runs/run-i" s1 mf_rec) || rc=$?
expect_eq '주인 줄이 없는 새 잠금은 기다리다 차례 없음' "$(printf '차례 없음\t0\t')" "$TRY_OUT"
# `touch -t` reads local time.
touch -t "$(date -r "$(( $(date -u +%s) - 601 ))" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$(( $(date -u +%s) - 601 ))" +%Y%m%d%H%M.%S)" "$RD/lock"
join_live "$RD" run-i s1
expect_eq '600초 넘은 주인 없는 잠금은 거둬 잡는다' 0 "$(try_rc "$RD" run-i s1)"
mkdir "$RD/lock"
printf '%s %s\n' 999999 'Thu Jan 1 00:00:00 1970' > "$RD/lock/owner"
expect_eq '죽은 주인의 잠금은 곧바로 거둔다' 0 "$(try_rc "$RD" run-i s1)"
merge_turn_release "$RD" run-i '*' 정리 ""

# --- Concurrent tries: exactly one holder ---
for x in 1 2 3 4; do join_live "$RD" "run-p$x" s1; done
conc_pids=""
for x in 1 2 3 4; do
  ( merge_turn_try "$RD" "run-p$x" "$WORK/runs/run-p$x" s1 "" >/dev/null 2>&1; echo $? > "$WORK/conc.$x" ) &
  conc_pids="$conc_pids $!"
done
# The driver stand-ins are background children too; wait for the tries alone.
for x in $conc_pids; do wait "$x"; done
held=0
for x in 1 2 3 4; do [ "$(cat "$WORK/conc.$x")" = 0 ] && held=$((held + 1)); done
expect_eq '동시에 시도해도 한 항목만 잡는다' 1 "$held"
expect_eq '잡은 항목은 맨 앞' run-p1.s1 "$(cut -f1 "$RD/holder")"
for x in 1 2 3 4; do merge_turn_release "$RD" "run-p$x" '*' 정리 ""; done

# ---------------------------------------------------------------------------
# A driver killed while it holds the turn is reclaimed, and a recycled pid does
# not keep it alive.
# ---------------------------------------------------------------------------
r1_case() {
  # r1_case <label> <mode> — mode `kill` kills the holder's driver; mode
  # `reuse` keeps the recorded fingerprint of a killed process beside a live
  # process's pid.
  local label=$1 mode=$2 p f other ofp
  : > "$ROWS"
  join_live "$RD" run-x s1
  join_live "$RD" run-y s1
  [ "$(try_rc "$RD" run-x s1)" = 0 ] || { ng "$label: x 가 잡지 못했다"; return; }
  p=$(pid_of run-x s1)
  f=$(merge_turn__field "$RD/q/run-x.s1" driver_fp)
  kill -9 "$p" 2>/dev/null; sleep 0.3
  if [ "$mode" = reuse ]; then
    mf_live other ofp
    merge_turn__set "$RD/q/run-x.s1" driver_pid "$other"
    merge_turn__set "$RD/q/run-x.s1" driver_fp "$f"
  fi
  expect_eq "$label: 둘째 런의 첫 시도는 실패" 1 "$(try_rc "$RD" run-y s1)"
  if [ -n "$(merge_turn__field "$RD/q/run-x.s1" dead)" ]; then ok "$label: 첫 런에 첫 발견 시각"; else ng "$label: 첫 런에 첫 발견 시각"; fi
  merge_turn__set "$RD/q/run-x.s1" dead "$(( $(date -u +%s) - 601 ))"
  expect_eq "$label: 600초 뒤 둘째 런이 잡는다" 0 "$(try_rc "$RD" run-y s1)"
  expect_eq "$label: 회수 행이 첫 런을 적는다" 1 "$(grep -c '|회수|죽은 런|run-x.s1|' "$ROWS")"
  merge_turn_release "$RD" run-y '*' 정리 ""
}
r1_case '강제 종료' kill
r1_case 'pid 재사용' reuse

printf '\n결과: %s 통과, %s 실패\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
