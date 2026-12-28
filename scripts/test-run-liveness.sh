#!/usr/bin/env bash
# test-run-liveness.sh — the functions of `liveness.sh` that read one run for
# the fleet: is it alive and what is it waiting for, until when may it run, and
# may it be closed.
#
# WHAT IS ASSERTED IS THE WORD, AND THEN THE ORDER. Each verdict gets a fixture
# that carries its evidence alone, and each neighbouring pair gets one run that
# carries both. An error in the order is what closes a run that still works.
#
# EVERY CALL IS BRACKETED BY A LISTING OF THE FIXTURE TREE (`pure`), because
# these functions are read by callers that hold locks and must write nothing.
#
# NO REAL CLOCK DECIDES A VERDICT HERE. The time is passed in, the machine's wake
# time comes from `CC_SYSCTL_TEST_VALUES`, and the stall threshold from a
# `watch.stall` whose writer is alive.
#
# Compatibility: bash 3.2.

set -uo pipefail

export CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_DASHBOARD=off
# A stage runs this suite with its own run's variables set; the fixtures must
# not read them.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
LIB="$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
# shellcheck source=run-fixture.sh
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-run-liveness.XXXXXX")
TREE="$WORK/tree"
export XDG_STATE_HOME="$TREE/state"
export FLEET_PACE_ROOT="$TREE/pace"
mkdir -p "$XDG_STATE_HOME" "$FLEET_PACE_ROOT/busy"
trap 'fx_reap; rm -rf "$WORK"' EXIT

# shellcheck source=../plugins/cc-cmds/orchestrator/liveness.sh
. "$LIB"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '    %s\n' "$2"; }
check() {
  # check <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "기대 '$3', 관측 '$2'"; fi
}

tree_list() { find "$TREE" -print | LC_ALL=C sort; find "$TREE" -type f -exec cksum {} + | LC_ALL=C sort; }
PURE_CALLS=0
PURE_DIRTY=""
pure() {
  # pure <command> [<arg>...] — run it, with its stdout in OUT and its status in
  # RC, and note it in PURE_DIRTY when the fixture tree changed under it.
  local before
  before=$(tree_list)
  RC=0
  OUT=$("$@" 2>/dev/null) || RC=$?
  PURE_CALLS=$((PURE_CALLS + 1))
  [ "$before" = "$(tree_list)" ] || PURE_DIRTY="$PURE_DIRTY $1"
}
TAB=$(printf '\t')
verdict() {
  # verdict <name> <want verdict> <want basis> [<now>] — `cc_run_liveness` on the
  # current fixture run.
  pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "${4:-$NOW}"
  check "$1" "${OUT%"$TAB"*}" "$2$TAB$3"
}
close_is() {
  # close_is <name> <want token> [<now>]
  pure cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "${3:-$NOW}"
  check "$1" "$OUT" "$2"
}

# One wake time, then everything else after it.
WAKE=1797000000
export CC_SYSCTL_TEST_VALUES="kern.waketime=$WAKE"
UPD=$((WAKE + 1000))
STALL=100
NOW=$((UPD + 50))
NOW_LATE=$((UPD + 5000))

# One holder stands behind every marker that needs a live process.
wait_holder &
HOLDER=$!
FX_PIDS="${FX_PIDS:-}$HOLDER "
FP=$(cc_proc_fingerprint "$HOLDER")
FP_UTC=$(TZ=UTC0 cc_proc_fingerprint "$HOLDER")

MANIFEST="$TREE/manifest.md"
manifest() {
  # manifest <deadline value> [<path>]
  printf '# 매니페스트\n\n**벽시계 마감**: 1999-01-01T00:00:00Z\n\n## 인가\n**벽시계 마감**: %s\n\n## 대상\n**벽시계 마감**: 1998-01-01T00:00:00Z\n' \
    "$1" > "${2:-$MANIFEST}"
}
manifest 2020-01-01T00:00:00Z

new_run() {
  # new_run <id> — a run with one segment that is not finished, a pinned stall
  # threshold and nothing alive.
  fx_mkrun "$1"
  fx_segment S1 구현중
  printf '%s\n%s\n%s\n' "$STALL" "$HOLDER" "$FP" > "$FX_RUN_DIR/watch.stall"
}
relay() {
  # relay <line>... — a live `relay.live` with these fields.
  { printf '%s\n%s\nrefreshed=%s\nstarted=%s\n' "$HOLDER" "$FP" "$UPD" "$UPD"
    [ "$#" -eq 0 ] || printf '%s\n' "$@"; } > "$FX_RUN_DIR/relay.live"
}
shift_live() { printf '%s\n%s\n' "$HOLDER" "$FP" > "$FX_RUN_DIR/shift.live"; }
waiter() {
  # waiter <key>
  printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:%s#1\n그룹=g\n까지=-\n갱신=%s\n시도=1\n' \
    "$HOLDER" "$FP" "$1" "$UPD" > "$FX_RUN_DIR/$1.waiting"
}
failover() {
  # failover <ISO resume time>
  fx_row '계정 이전' "기록=픽스처" "결과=대기" "재개 시각=$1"
}
busy() { printf '%s\n%s\n%s\n' "$HOLDER" "$FP_UTC" "$1" > "$FLEET_PACE_ROOT/busy/fx"; }
no_busy() { rm -f "$FLEET_PACE_ROOT/busy/fx"; }
halt_record() { mkdir -p "$FX_RUN_DIR/halt"; printf '**분류**: gate-unanswerable\n' > "$FX_RUN_DIR/halt/S1#1.md"; }

# --- 여덟 판별 -------------------------------------------------------------
new_run R-done; fx_done
verdict '비어 있지 않은 done 은 종단' 종단 'done'
close_is 'done 런의 종결 판정은 종단' 종단

fx_mkrun R-derived; fx_segment S1 머지됨
verdict 'done 없이 원장이 끝난 런은 종단' 종단 원장종단
: > "$FX_RUN_DIR/ends-on-done"
verdict 'ends-on-done 런은 원장만으로 종단이 아님' 죽음 없음

new_run R-stage; fx_stage_live S1
verdict '살아 있는 스테이지' 스테이지 stage
close_is '스테이지가 살아 있으면 살아있음' 살아있음
new_run R-watchpid; fx_stage_live watch; fx_stage_live checks
verdict '감시자의 pid 는 스테이지가 아님' 죽음 없음
new_run R-deadstage; fx_stage_dead S1; fx_stage_reused S2
verdict '죽은 pid 와 재사용된 pid 는 스테이지가 아님' 죽음 없음

new_run R-shift; shift_live
verdict '살아 있는 교대' 직접작업 shift.live
new_run R-apply; mkdir -p "$FX_RUN_DIR/apply"; fx_supervisor_live apply/S1
verdict '분리 실행 감독자(적용)' 직접작업 supervised
new_run R-clause; mkdir -p "$FX_RUN_DIR/clause-exec"; fx_supervisor_live 'clause-exec/C1#1'
verdict '분리 실행 감독자(절 실행)' 직접작업 supervised
new_run R-busy; busy R-busy
verdict '고정 그래프 드라이버' 직접작업 busy
pure cc_run_liveness "$FX_RUN_DIR/" "$FX_LEDGER" "$NOW"
check '끝 슬래시가 붙은 런 디렉터리에서도 busy' "${OUT%"$TAB"*}" "직접작업${TAB}busy"
pure cc_fleet_busy_is_live "$FX_RUN_DIR/"
check 'cc_fleet_busy_is_live 도 끝 슬래시를 받음' "$RC" 0
CC__PS_MEMO=1 pure cc_fleet_busy_is_live "$FX_RUN_DIR"
check '프로세스 메모를 켠 셸에서도 busy 를 봄' "$RC" 0
busy R-other
verdict '다른 런의 실행 표지는 증거가 아님' 죽음 없음
printf '%s\n%s\n%s\n' "$HOLDER" 'Mon Jan 1 00:00:00 2001' R-busy > "$FLEET_PACE_ROOT/busy/fx"
verdict '지문이 어긋난 실행 표지는 증거가 아님' 죽음 없음
no_busy

new_run R-wait; waiter S1
verdict '신선한 대기자' 할당량대기 waiting
close_is '할당량대기는 살아있음' 살아있음
pure cc_waiting_fresh_count "$FX_RUN_DIR" "$FX_LEDGER" '' "$NOW"
check '넘긴 now 에서 신선한 대기자 수가 0 이 아님' "$OUT" 1
verdict '갱신이 멈춰도 보유자가 살아 있으면 직접작업' 직접작업 waiting:holder "$NOW_LATE"
pure cc_waiting_fresh_count "$FX_RUN_DIR" "$FX_LEDGER" '' "$NOW_LATE"
check '늦은 now 에서 신선한 대기자 수는 0' "$OUT" 0

new_run R-failover; failover 2099-01-01T00:00:00Z
verdict '재개 시각이 남은 계정 이전' 할당량대기 failover
new_run R-failover-past; failover 2020-01-01T00:00:00Z
verdict '재개 시각이 지난 계정 이전은 증거가 아님' 죽음 없음

new_run R-approval; fx_approval a1 대기; fx_approval a2 대기
verdict '열린 승인' 사람대기 승인:2
close_is '열린 승인이 있으면 승인대기' 승인대기
new_run R-halt; halt_record
verdict '답하지 않은 정지 기록' 사람대기 정지기록:1
close_is '답하지 않은 정지 기록이 있으면 정지기록대기' 정지기록대기

new_run R-dead
verdict '증거가 없으면 죽음' 죽음 없음
close_is '마감이 지난 죽은 런은 닫음' 닫음
pure cc_run_liveness "$FX_RUN_DIR" "$TREE/no-such-ledger" "$NOW"
check '원장을 읽지 못하면 불명' "$OUT" "불명${TAB}원장없음${TAB}-"
pure cc_run_liveness "$FX_RUN_DIR" "" "$NOW"
check '빈 원장 인자는 불명이고 오류가 아님' "$RC:$OUT" "0:불명${TAB}원장없음${TAB}-"
pure cc_run_close_verdict "$FX_RUN_DIR" "" "$MANIFEST" "$NOW"
check '불명은 판독불가이지 닫음이 아님' "$OUT" 판독불가

# --- 두 증거가 함께 있을 때의 순서 ---------------------------------------
new_run R-o1; fx_stage_live S1; fx_approval a1 대기
verdict '스테이지가 사람대기를 이김' 스테이지 stage
new_run R-o2; shift_live; waiter S1
verdict '직접작업이 할당량대기를 이김' 직접작업 shift.live
new_run R-o3; waiter S1; relay 'ci=12'
verdict '할당량대기가 CI대기를 이김' 할당량대기 waiting
new_run R-o4; relay 'ci=12'; fx_approval a1 대기
verdict 'CI대기가 사람대기를 이김' CI대기 relay:ci
new_run R-o5; fx_approval a1 대기; halt_record
verdict '승인이 정지 기록보다 먼저' 사람대기 승인:1
fx_done
verdict '종단이 모두를 이김' 종단 'done'

# Each kind of direct work beside a fresh waiter.
new_run R-o6; mkdir -p "$FX_RUN_DIR/apply"; fx_supervisor_live apply/S1; waiter S1
verdict '분리 실행 감독자가 대기자를 이김' 직접작업 supervised
new_run R-o7; busy R-o7; waiter S1
verdict '고정 그래프 드라이버가 대기자를 이김' 직접작업 busy
no_busy
new_run R-o8; relay 'stages=S1'; waiter S1
verdict 'stages 릴레이가 대기자를 이김' 직접작업 relay:stages
new_run R-o9; relay 'defer=9'; waiter S1
verdict 'defer 릴레이가 대기자를 이김' 직접작업 relay:defer
new_run R-o10; relay; waiter S1
verdict '필드가 없는 릴레이가 대기자를 이김' 직접작업 relay:없음

# The three bases of 할당량대기, in pairs.
new_run R-o11; waiter S1; failover 2099-01-01T00:00:00Z
verdict '대기자가 계정 이전보다 먼저' 할당량대기 waiting
new_run R-o12; waiter S1; relay 'reset=5'
verdict '대기자가 reset 릴레이보다 먼저' 할당량대기 waiting
new_run R-o13; failover 2099-01-01T00:00:00Z; relay 'reset=5'
verdict '계정 이전이 reset 릴레이보다 먼저' 할당량대기 failover

new_run R-o14; fx_stage_live S1; shift_live
verdict '스테이지가 교대를 이김' 스테이지 stage
new_run R-o15; fx_supervisor_live S1; shift_live
verdict '감독자만 있는 스테이지도 교대를 이김' 스테이지 supervisor

new_run R-o16; failover 2099-01-01T00:00:00Z; relay 'resume=7'
verdict '계정 이전이 resume 릴레이보다 먼저' 할당량대기 failover
new_run R-o17; relay 'resume=7' 'ci=12'
verdict 'resume 릴레이가 CI대기를 이김' 할당량대기 relay:resume

# --- 신원을 확인할 수 없는 기록과 기동자 -----------------------------------
# A pid with nothing beside it to check against is alive while a process holds
# it, and is no evidence once that process is gone.
DEAD_PID=$(fx_dead_pid)
new_run R-u1; printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid"
verdict '짝 파일이 없는 스테이지 pid' 스테이지 stage:unpaired
close_is '짝 파일이 없는 스테이지 pid 는 닫음이 아님' 살아있음
: > "$FX_RUN_DIR/S1.start"; : > "$FX_RUN_DIR/S1.pgid"
verdict '짝 파일이 비어 있어도 같음' 스테이지 stage:unpaired
printf 'Mon Jan 1 00:00:00 2001\n' > "$FX_RUN_DIR/S1.start"
verdict '지문이 있고 어긋나면 짝 없는 기록이 아님' 죽음 없음
rm -f "$FX_RUN_DIR/S1.start" "$FX_RUN_DIR/S1.pgid"
printf '%s\n' "$DEAD_PID" > "$FX_RUN_DIR/S1.pid"
verdict '짝 파일이 없고 프로세스도 없는 스테이지 pid' 죽음 없음
for v in 0 -1 x ''; do
  printf '%s\n' "$v" > "$FX_RUN_DIR/S1.pid"
  verdict "pid 가 아닌 값 '$v' 는 증거가 아님" 죽음 없음
done
new_run R-u2
for v in watch checks; do printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/$v.pid"; done
verdict '짝 없는 감시자·검사 폴러의 pid 는 스테이지가 아님' 죽음 없음
new_run R-u3; printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid"; shift_live
verdict '짝 없는 스테이지 pid 가 교대를 이김' 스테이지 stage:unpaired

new_run R-u4; printf '%s\n\n' "$HOLDER" > "$FX_RUN_DIR/shift.live"
verdict '지문 줄이 빈 교대 기록' 직접작업 shift.live:unpaired
close_is '지문 줄이 빈 교대 기록은 닫음이 아님' 살아있음
printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/shift.live"
verdict '지문 줄이 없는 교대 기록' 직접작업 shift.live:unpaired
printf '%s\n' "$DEAD_PID" > "$FX_RUN_DIR/shift.live"
verdict '지문 줄이 없고 프로세스도 없는 교대 기록' 죽음 없음

new_run R-u5; printf '%s\n%s\n%s\n%s\n' "$DEAD_PID" 'Mon Jan 1 00:00:00 2001' "$HOLDER" "$FP" > "$FX_RUN_DIR/shift.live"
verdict '교대가 끝났고 기동자가 살아 있음' 직접작업 shift.launcher
printf '\n\n%s\n%s\n' "$HOLDER" "$FP" > "$FX_RUN_DIR/shift.live"
verdict '교대 pid 를 적기 전의 기동자' 직접작업 shift.launcher
waiter S1
verdict '기동자가 대기자를 이김' 직접작업 shift.launcher
rm -f "$FX_RUN_DIR/S1.waiting"
printf '%s\n%s\n%s\n%s\n' "$DEAD_PID" 'Mon Jan 1 00:00:00 2001' "$HOLDER" 'Mon Jan 1 00:00:00 2001' > "$FX_RUN_DIR/shift.live"
verdict '지문이 어긋난 기동자는 증거가 아님' 죽음 없음

new_run R-u6; printf '%s\n\nci=12\n' "$HOLDER" > "$FX_RUN_DIR/relay.live"
verdict '지문 줄이 빈 릴레이 기록' 직접작업 relay:unpaired
printf '%s\n\nci=12\n' "$DEAD_PID" > "$FX_RUN_DIR/relay.live"
verdict '지문 줄이 비고 프로세스도 없는 릴레이 기록' 죽음 없음

new_run R-u7; waiter S1
waiter S2; printf '보유자=%s\n갱신=%s\n' "$HOLDER" "$UPD" > "$FX_RUN_DIR/S2.waiting"
verdict '지문이 없는 대기 기록의 보유자가 신선한 대기자를 이김' 직접작업 waiting:holder
printf '보유자=%s\n갱신=%s\n' "$DEAD_PID" "$UPD" > "$FX_RUN_DIR/S2.waiting"
verdict '보유자가 사라진 대기 기록은 증거가 아님' 할당량대기 waiting

# --- 교대와 릴레이를 한 번 더 읽음 -----------------------------------------
# The stub stands at the last reading between the two passes and writes the
# record there, the moment a relay hands the run to a shift.
reread() {
  # reread <name> <want> <command that writes the record>
  pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
  check "$1 — 기록이 없는 대조" "${OUT%"$TAB"*}" "죽음${TAB}없음"
  OUT=$(
    eval "orig_$(declare -f cc_failover_waiting_now)"
    cc_failover_waiting_now() { eval "$REREAD_WRITE"; orig_cc_failover_waiting_now "$@"; }
    REREAD_WRITE=$3
    cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
  )
  check "$1" "${OUT%"$TAB"*}" "$2"
}
new_run R-r1; reread '두 읽기 사이에 생긴 교대' "직접작업${TAB}shift.live" shift_live
new_run R-r2; reread '두 읽기 사이에 생긴 ci 릴레이' "CI대기${TAB}relay:ci" "relay 'ci=12'"
new_run R-r3; reread '두 읽기 사이에 생긴 reset 릴레이' "할당량대기${TAB}relay:reset" "relay 'reset=5'"
new_run R-r4; reread '두 읽기 사이에 생긴 기동자' "직접작업${TAB}shift.launcher" \
  'printf "\n\n%s\n%s\n" "$HOLDER" "$FP" > "$FX_RUN_DIR/shift.live"'
new_run R-r5
n=$(
  : > "$WORK/shift-calls"
  eval "orig_$(declare -f cc_shift_is_live)"
  cc_shift_is_live() { printf 'x\n' >> "$WORK/shift-calls"; orig_cc_shift_is_live "$@"; }
  cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW" > /dev/null
  grep -c . "$WORK/shift-calls"
)
check '다시 읽기는 한 번뿐' "$n" 2

# --- 상태 토큰 함수와 서로 부르지 않음 -------------------------------------
# Each of the five is noted when it is called. The part that judges what is
# alive calls none of the others, and each caller asks it once.
callers_of() {
  # callers_of <command>... — the noted names, in call order, on one line.
  : > "$WORK/graph"
  (
    for fn in cc_run_state cc_run_state_into cc_run_liveness cc__run_liveness_judge cc__run_state_front cc__run_alive_judge; do
      eval "orig_$(declare -f "$fn")"
      eval "$fn() { printf '%s\n' $fn >> \"\$WORK/graph\"; orig_$fn \"\$@\"; }"
    done
    "$@" > /dev/null 2>&1
  )
  tr '\n' ' ' < "$WORK/graph"
}
for ev in none shift stage; do
  new_run "R-graph-$ev"
  case "$ev" in shift) shift_live ;; stage) printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid" ;; esac
  check "생존 부분은 상태 토큰 함수도 공통 판별도 부르지 않음 ($ev)" \
    "$(callers_of cc__run_alive_judge "$FX_RUN_DIR" "$FX_LEDGER" "$NOW")" 'cc__run_alive_judge '
  check "공통 판별은 상태 토큰 함수를 부르지 않음 ($ev)" \
    "$(callers_of cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW")" \
    'cc_run_liveness cc__run_liveness_judge cc__run_state_front cc__run_alive_judge '
  check "상태 토큰 함수는 공통 판별을 부르지 않음 ($ev)" \
    "$(callers_of cc_run_state "$FX_RUN_DIR" "$FX_LEDGER" 180 3600 "$NOW")" \
    'cc_run_state cc__run_state_front cc__run_alive_judge '
done

# --- 상태 토큰으로 옮기기 --------------------------------------------------
state_is() {
  # state_is <name> <token> <CC_RUN_STATE_WAIT> <idle seconds>
  local st="" at
  at=$(cc_mtime "$FX_LEDGER")
  cc_run_state_into st "$FX_RUN_DIR" "$FX_LEDGER" 180 3600 "$((at + $4))"
  check "$1" "$st:$CC_RUN_STATE_WAIT" "$2:$3"
}
settling() { fx_mkrun "$1"; fx_segment S1 머지됨; : > "$FX_RUN_DIR/ends-on-done"; }
new_run R-t1; shift_live
state_is '조용한 직접작업 런은 진행중' 진행중 직접작업 100000
# Refreshed so long ago that the relay is not folded into the live count.
new_run R-t2
printf '%s\n%s\nrefreshed=1\nstarted=1\nci=12\n' "$HOLDER" "$FP" > "$FX_RUN_DIR/relay.live"
state_is '조용한 CI대기 런은 진행중' 진행중 CI대기 100000
new_run R-t3; failover 2099-01-01T00:00:00Z
state_is '조용한 할당량대기 런은 진행중' 진행중 할당량대기 100000
new_run R-t4; printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid"
state_is '짝 없는 스테이지 pid 는 도는중' 도는중 '' 100000
settling R-t5; shift_live
state_is '정산 창의 직접작업 런은 정산중' 정산중 직접작업 100000
settling R-t6
state_is '정산 창의 죽은 런은 정지경고' 정지경고 '' 0
new_run R-t7
state_is '죽은 런은 원장이 막 자랐어도 정지경고' 정지경고 '' 0
state_is '죽은 런은 3600초부터 버려짐' 버려짐 '' 3600
new_run R-t8; halt_record
state_is '정지 기록만 남은 런은 시간 갈래 — 진행중' 진행중 '' 0
state_is '정지 기록만 남은 런은 시간 갈래 — 정지경고' 정지경고 '' 180
state_is '정지 기록만 남은 런은 시간 갈래 — 버려짐' 버려짐 '' 3600
new_run R-t9; fx_approval a1 대기; shift_live
state_is '승인대기는 살아 있는 교대보다 앞' 승인대기 '' 0

# 살아 있는 증거가 하나라도 있으면 닫을 수 있는 판별이 나오지 않는다.
for ev in stage waiter shift relay supervised; do
  new_run "R-live-$ev"
  case "$ev" in
    stage) fx_stage_live S1 ;;
    waiter) waiter S1 ;;
    shift) shift_live ;;
    relay) relay ;;
    supervised) mkdir -p "$FX_RUN_DIR/apply"; fx_supervisor_live apply/S1 ;;
  esac
  pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
  case "${OUT%%"$TAB"*}" in
    ''|불명|사람대기|죽음) bad "증거 $ev 가 있으면 살아 있는 판별" "관측 '$OUT'" ;;
    *) ok "증거 $ev 가 있으면 살아 있는 판별" ;;
  esac
done

# --- 감독자만 살아 있는 키 -------------------------------------------------
new_run R-sup; fx_supervisor_live S1
verdict '대기 표지가 없는 감독자는 스테이지' 스테이지 supervisor
waiter S1
verdict '신선한 대기자인 감독자는 할당량대기' 할당량대기 waiting
verdict '신선하지 않은 대기자인 감독자는 스테이지' 스테이지 supervisor "$NOW_LATE"
fx_supervisor_live S2
verdict '신선한 대기자 옆의 다른 감독자는 스테이지' 스테이지 supervisor
new_run R-mix1; fx_stage_live a; fx_supervisor_live b
verdict '스테이지 키가 앞설 때 근거는 stage' 스테이지 stage
new_run R-mix2; fx_supervisor_live a; fx_stage_live b
verdict '감독자 키가 앞설 때도 근거는 stage' 스테이지 stage

# --- 지문이 없는 기록 ------------------------------------------------------
# A pid that lives with nothing to identify it by keeps the run from reading as
# dead, and one that is gone does not.
( : ) & GONE=$!
wait "$GONE" 2>/dev/null
OTHER_FP='Mon Jan 1 00:00:00 2001'
new_run R-unpaired; printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid"
verdict '짝 없는 산 스테이지 pid' 스테이지 stage:unpaired
close_is '짝 없는 산 스테이지 pid 가 있으면 닫지 않음' 살아있음
check '짝 없는 산 pid 는 스테이지 수에 들지 않음' "$(cc_live_stages "$FX_RUN_DIR")" 0
printf '%s\n' "$(cc_proc_pgid "$HOLDER")" > "$FX_RUN_DIR/S1.pgid"
verdict '.pgid 만 있는 산 pid 는 짝 없는 pid 가 아니라 스테이지' 스테이지 stage
check '.pgid 만 있는 산 pid 는 스테이지 수에 듦' "$(cc_live_stages "$FX_RUN_DIR")" 1
printf '1\n' > "$FX_RUN_DIR/S1.pgid"
verdict '.pgid 가 어긋난 산 pid 는 증거가 아님' 죽음 없음
rm -f "$FX_RUN_DIR/S1.pgid"
printf '%s\n' "$GONE" > "$FX_RUN_DIR/S1.pid"
verdict '짝 없는 죽은 스테이지 pid 는 증거가 아님' 죽음 없음
printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/S1.pid"; printf '%s\n' "$OTHER_FP" > "$FX_RUN_DIR/S1.start"
verdict '지문이 어긋난 스테이지 pid 는 짝 없는 pid 가 아님' 죽음 없음
rm -f "$FX_RUN_DIR/S1.pid" "$FX_RUN_DIR/S1.start"
printf '%s\n' "$HOLDER" > "$FX_RUN_DIR/watch.pid"
verdict '짝 없는 감시자 pid 는 스테이지가 아님' 죽음 없음

new_run R-launcher
printf '%s\n%s\n%s\n%s\n' "$GONE" "$OTHER_FP" "$HOLDER" "$FP" > "$FX_RUN_DIR/shift.live"
verdict '교대가 끝나도 기동자가 살아 있으면 직접작업' 직접작업 shift.launcher
printf '%s\n%s\n%s\n%s\n' "$GONE" "$OTHER_FP" "$HOLDER" "$OTHER_FP" > "$FX_RUN_DIR/shift.live"
verdict '교대와 기동자가 모두 끝났으면 증거가 아님' 죽음 없음
printf '%s\n%s\n' "$GONE" "$OTHER_FP" > "$FX_RUN_DIR/shift.live"
verdict '기동자 줄이 없는 끝난 교대는 증거가 아님' 죽음 없음
printf '%s\n\n' "$HOLDER" > "$FX_RUN_DIR/shift.live"
verdict '지문이 없는 산 교대 기록' 직접작업 shift.live:unpaired
printf '%s\n \t\n' "$HOLDER" > "$FX_RUN_DIR/shift.live"
verdict '지문 줄에 공백만 있는 산 교대 기록' 직접작업 shift.live:unpaired
printf '%s\n\n' "$GONE" > "$FX_RUN_DIR/shift.live"
verdict '지문이 없는 죽은 교대 기록은 증거가 아님' 죽음 없음
rm -f "$FX_RUN_DIR/shift.live"
printf '%s\n\nci=12\n' "$HOLDER" > "$FX_RUN_DIR/relay.live"
verdict '지문이 없는 산 릴레이 기록' 직접작업 relay:unpaired
close_is '지문이 없는 산 릴레이 기록이 있으면 닫지 않음' 살아있음
printf '%s\n\nci=12\n' "$GONE" > "$FX_RUN_DIR/relay.live"
verdict '지문이 없는 죽은 릴레이 기록은 증거가 아님' 죽음 없음

# --- 판독 사이에 릴레이가 교대로 넘어간다 -----------------------------------
# A relay that ends writes the shift record and removes its own. The stand-in
# makes both changes after the shift was read and before the relay is.
new_run R-handover; relay 'ci=12'
OUT=$(
  cc_fleet_busy_is_live() { shift_live; rm -f "$FX_RUN_DIR/relay.live"; return 1; }
  cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
)
check '판독 사이에 릴레이가 교대로 바뀐 런도 직접작업' "${OUT%"$TAB"*}" "직접작업${TAB}shift.live"

# --- 드라이버 자신의 실행 표지 ---------------------------------------------
new_run R-direct
MARK="$FLEET_PACE_ROOT/busy/_direct.$$"
rc=0; cc_fleet_busy_write_self _direct R-direct || rc=$?
check '실행 표지는 pid·지문·런 id 세 줄' "$rc:$(cat "$MARK")" "0:$$
$(TZ=UTC0 cc_proc_fingerprint "$$")
R-direct"
check '표지 디렉터리에 임시 파일이 남지 않음' "$(find "$FLEET_PACE_ROOT/busy" -name '.tmp.*')" ''
verdict '산 _direct 표지는 직접작업' 직접작업 busy
{ printf '%s\n' "$GONE"; tail -n +2 "$MARK"; } > "$WORK/mark"; cp "$WORK/mark" "$MARK"
verdict '죽은 _direct 표지는 증거가 아님' 죽음 없음
rm -f "$MARK"
rc=0; cc_fleet_busy_write_self u1 R-direct master-repair 77 || rc=$?
check '더한 인자는 한 줄씩 이어짐' "$rc:$(tail -n +3 "$FLEET_PACE_ROOT/busy/u1.$$")" "0:R-direct
master-repair
77"
rm -f "$FLEET_PACE_ROOT/busy/u1.$$"
: > "$WORK/a-file"
rc=0; FLEET_PACE_ROOT="$WORK/a-file" cc_fleet_busy_write_self _direct R-direct || rc=$?
check '표지를 쓸 수 없으면 1' "$rc" 1

# --- 같은 now 는 같은 줄 ---------------------------------------------------
new_run R-same; waiter S1
fx_age_file "$FX_LEDGER" 100000
pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"; first=$OUT
pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
check '같은 now 로 두 번 부르면 같은 줄' "$OUT" "$first"
mt=$(cc_mtime "$FX_LEDGER")
pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$((mt + 77))"
check '유휴 초는 넘긴 now 에서 원장의 마지막 성장을 뺀 값' "${OUT##*"$TAB"}" 77
pure cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "00$((mt + 77))"
check '앞에 0 이 붙은 now 도 10진으로 읽음' "${OUT##*"$TAB"}" 77

# --- 릴레이가 기다리는 것 --------------------------------------------------
new_run R-relay
kind_is() {
  # kind_is <name> <want> [<ledger>]
  pure cc_relay_wait_kind "$FX_RUN_DIR" "${3-$FX_LEDGER}"
  check "$1" "$RC:$OUT" "0:$2"
}
kind_is '릴레이가 없으면 출력이 없음' ''
relay 'stages=S1' 'ci=12' 'reset=5'; kind_is 'stages 가 먼저' 직접작업
verdict 'stages 릴레이의 근거' 직접작업 relay:stages
relay 'stages=-' 'ci=12' 'reset=5' 'defer=9'; kind_is 'defer 는 직접작업' 직접작업
verdict 'defer 릴레이의 근거' 직접작업 relay:defer
relay 'stages=' 'ci=12' 'reset=5' 'defer=-' 'resume=-'; kind_is 'reset 은 할당량대기' 할당량대기
verdict 'reset 릴레이의 근거' 할당량대기 relay:reset
relay 'stages=-' 'ci=12' 'reset=-' 'defer=-' 'resume=7'; kind_is 'resume 은 할당량대기' 할당량대기
verdict 'resume 릴레이의 근거' 할당량대기 relay:resume
relay 'stages=-' 'ci=12' 'reset=-' 'defer=-' 'resume=-'; kind_is 'ci 만 있으면 CI대기' CI대기
kind_is '원장을 읽지 못하는 ci 릴레이는 직접작업' 직접작업 "$TREE/no-such-ledger"
pure cc_run_liveness "$FX_RUN_DIR" "" "$NOW"
check '원장을 읽지 못하는 ci 릴레이의 판별' "${OUT%"$TAB"*}" "직접작업${TAB}relay:없음"
relay 'stages=-' 'ci=-'; kind_is '모두 - 이면 직접작업' 직접작업
verdict '필드가 없는 릴레이의 근거' 직접작업 relay:없음
printf '%s\n%s\nci=12\n' "$HOLDER" 'Mon Jan 1 00:00:00 2001' > "$FX_RUN_DIR/relay.live"
kind_is '살아 있지 않은 릴레이는 출력이 없음' ''
verdict '살아 있지 않은 릴레이는 증거가 아님' 죽음 없음
pure cc_relay_wait_kind "$FX_RUN_DIR"
check 'cc_relay_wait_kind 의 인자 수가 틀리면 2' "$RC" 2

# --- 유효 마감 -------------------------------------------------------------
# 2026-12-20T00:00:00Z
EPOCH=1797724800
new_run R-deadline
deadline_is() {
  # deadline_is <name> <want rc:output>
  pure cc_run_deadline_epoch "$FX_RUN_DIR" "$MANIFEST"
  check "$1" "$RC:$OUT" "$2"
}
manifest 2026-12-20T00:00:00Z;      deadline_is 'Z 마감' "0:$EPOCH"
manifest 2026-12-20T09:00:00+09:00; deadline_is '+09:00 마감' "0:$EPOCH"
manifest 2026-12-19T19:00:00-05:00; deadline_is '-05:00 마감' "0:$EPOCH"
manifest 2026-12-20T00:00:00;       deadline_is '오프셋이 없는 마감은 1' 1:
manifest 2026-09-31T00:00:00Z;      deadline_is '달력에 없는 날은 1' 1:
manifest 2026-12-20T24:00:00Z;      deadline_is '24시는 1' 1:
manifest 2026-12-20T00:00:00+14:30; deadline_is '14시간을 넘는 오프셋은 1' 1:
manifest 2026-12-20T00:00:00+09:60; deadline_is '60분 오프셋은 1' 1:
manifest 2026-12-20T00:00:00+0900;  deadline_is '콜론이 없는 오프셋은 1' 1:
manifest 없음;                      deadline_is '없음 마감은 1' 1:
manifest '(없음)';                  deadline_is '(없음) 마감은 1' 1:
manifest '';                        deadline_is '빈 마감은 1' 1:
manifest '내일 아침';               deadline_is '시각이 아닌 마감은 1' 1:
manifest '2026-12-20T00:00:00 KST'; deadline_is '모르는 오프셋은 1' 1:
printf '# 매니페스트\n**벽시계 마감**: 2026-12-20T00:00:00Z\n' > "$MANIFEST"
deadline_is '인가 블록 밖의 마감은 읽지 않음' 1:
pure cc_run_deadline_epoch "$FX_RUN_DIR" "$TREE/no-such-manifest"
check '매니페스트를 읽지 못하면 1' "$RC:$OUT" 1:

manifest 2026-12-20T00:00:00Z
L1='schema=cc-run-launch v1'
L2='authorized_at=2026-12-19T00:00:00Z'
L3='launched_at=2026-12-19T01:00:00Z'
L4='shift_s=3600'
L5='class=무인'
launch() { printf '%s\n' "$@" > "$FX_RUN_DIR/launch"; }
launch "$L1" "$L2" "$L3" "$L4" "$L5";            deadline_is '기동 기록의 이동 초를 더함' "0:$((EPOCH + 3600))"
launch "$L1" "$L2" "$L3" 'shift_s=0' 'class=급함'; deadline_is '이동 초 0' "0:$EPOCH"
launch "$L1" "$L2" "$L3" 'shift_s=9999999999' 'class=사람'; deadline_is '이동 초 10자리' "0:$((EPOCH + 9999999999))"
launch "$L1" "$L2" "$L3" "$L4";                  deadline_is '줄이 모자란 기동 기록' 1:
launch "$L1" "$L2" "$L3" "$L4" "$L5" 'x=1';      deadline_is '줄이 남는 기동 기록' 1:
launch "$L1" "$L3" "$L2" "$L4" "$L5";            deadline_is '키 순서가 다른 기동 기록' 1:
launch 'schema=cc-run-launch v2' "$L2" "$L3" "$L4" "$L5"; deadline_is '모르는 schema' 1:
launch "$L1" 'authorized_at=2026-12-19 00:00:00' "$L3" "$L4" "$L5"; deadline_is '시각 꼴이 다른 기동 기록' 1:
launch "$L1" "$L2" 'launched_at=2026-12-19T01:00:00+09:00' "$L4" "$L5"; deadline_is '오프셋이 붙은 기동 시각' 1:
launch "$L1" "$L2" "$L3" 'shift_s=-60' "$L5";    deadline_is '음수 이동 초' 1:
launch "$L1" "$L2" "$L3" 'shift_s=10000000000' "$L5"; deadline_is '이동 초 11자리' 1:
launch "$L1" "$L2" "$L3" 'shift_s=007' "$L5";    deadline_is '0 으로 시작하는 이동 초' 1:
launch "$L1" "$L2" "$L3" 'shift_s=' "$L5";       deadline_is '빈 이동 초' 1:
launch "$L1" "$L2" "$L3" "$L4" 'class=기타';     deadline_is '모르는 class' 1:
printf '%s\n%s\n%s\n%s\n%s' "$L1" "$L2" "$L3" "$L4" "$L5" > "$FX_RUN_DIR/launch"
deadline_is '끝 개행이 없는 기동 기록' 1:
: > "$FX_RUN_DIR/launch";                        deadline_is '빈 기동 기록' 1:
close_is '어긋난 기동 기록은 판독불가' 판독불가 "$((EPOCH + 999999))"
rm -f "$FX_RUN_DIR/launch"; ln -s "$TREE/no-such-launch" "$FX_RUN_DIR/launch"
deadline_is '끊어진 심볼릭 링크인 기동 기록' 1:
rm -f "$FX_RUN_DIR/launch"

# 마감이 없다는 답과 마감을 읽지 못했다는 답을 가른다.
none_is() {
  # none_is <name> <want rc>
  pure cc_run_deadline_none "$MANIFEST"
  check "$1" "$RC:$OUT" "$2:"
}
manifest 없음;                 none_is '없음은 마감 없음' 0
manifest '(없음)';             none_is '(없음)도 마감 없음' 0
manifest '';                   none_is '빈 값도 마감 없음' 0
printf '## 인가\n' > "$MANIFEST"; none_is '줄이 없어도 마감 없음' 0
manifest 2026-12-20T00:00:00Z; none_is '시각이 있으면 1' 1
manifest '내일 아침';          none_is '읽히지 않는 마감은 1' 1
pure cc_run_deadline_none "$TREE/no-such-manifest"
check '읽지 못하는 매니페스트는 마감 없음이 아님' "$RC" 1

# 값을 변수에 받는 꼴은 런 디렉터리가 없는 호출도 받는다.
manifest 2026-12-20T00:00:00Z
into_is() {
  # into_is <name> <want rc:value> <run dir>
  local v=이전값 rc=0
  cc_run_deadline_epoch_into v "$3" "$MANIFEST" || rc=$?
  check "$1" "$rc:$v" "$2"
}
into_is '빈 런 디렉터리는 기동 기록 없음' "0:$EPOCH" ''
into_is '아직 없는 런 디렉터리는 기동 기록 없음' "0:$EPOCH" "$TREE/not-yet"
launch "$L1" "$L2" "$L3" "$L4" "$L5"
into_is '기동 기록이 있으면 이동 초를 더함' "0:$((EPOCH + 3600))" "$FX_RUN_DIR"
rm -f "$FX_RUN_DIR/launch"

# --- 기동 기록 쓰기 --------------------------------------------------------
launch_write() {
  # launch_write <run id> <now> [<VAR=value>...] — `cc_run_launch_write` on a
  # fixture run with that clock and those launcher values, its status in RC and
  # the record in OUT.
  local id="$1" at="$2" a; shift 2
  RC=0
  ( unset CC_RUN_LAUNCH_RUN_ID CC_RUN_LAUNCH_AUTHORIZED_AT CC_RUN_LAUNCH_CLASS
    for a in "$@"; do export "${a?}"; done
    date() { printf '%s\n' "$at"; }
    cc_run_launch_write "$FX_RUN_DIR" "$id" "$MANIFEST" ) || RC=$?
  OUT=$(cat "$FX_RUN_DIR/launch" 2>/dev/null)
}
record() { printf 'schema=cc-run-launch v1\nauthorized_at=%s\nlaunched_at=%s\nshift_s=%s\nclass=%s' "$@"; }
AT=$((EPOCH - 3600))
AT_ISO=2026-12-19T23:00:00Z

new_run R-lw1
launch_write R-lw1 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw1 CC_RUN_LAUNCH_AUTHORIZED_AT=2026-12-19T21:30:00Z CC_RUN_LAUNCH_CLASS=무인
check '기동 기록 다섯 줄' "$RC:$OUT" "0:$(record 2026-12-19T21:30:00Z "$AT_ISO" 5400 무인)"
deadline_is '쓴 기록을 마감 판독이 읽음' "0:$((EPOCH + 5400))"
check '임시 파일이 남지 않음' "$(find "$FX_RUN_DIR" -name '.launch.*')" ''
launch_write R-lw1 "$EPOCH" CC_RUN_LAUNCH_RUN_ID=R-lw1 CC_RUN_LAUNCH_CLASS=사람
check '있는 기록은 덮어쓰지 않음' "$RC:$OUT" "0:$(record 2026-12-19T21:30:00Z "$AT_ISO" 5400 무인)"

new_run R-lw2
launch_write R-lw2 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw1 CC_RUN_LAUNCH_AUTHORIZED_AT=2026-12-19T21:30:00Z CC_RUN_LAUNCH_CLASS=무인
check '다른 런의 변수는 무시함' "$RC:$OUT" "0:$(record "$AT_ISO" "$AT_ISO" 0 사람)"
new_run R-lw3
launch_write R-lw3 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw3 CC_RUN_LAUNCH_CLASS=없음
check 'class 없음은 기록을 쓰지 않음' "$RC:$(ls "$FX_RUN_DIR/launch" 2>/dev/null)" 0:
new_run R-lw4
launch_write R-lw4 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw4 CC_RUN_LAUNCH_AUTHORIZED_AT=2026-12-20T07:30:00+09:00 CC_RUN_LAUNCH_CLASS=무인
check '오프셋이 붙은 인가 시각은 UTC 로 적음' "$OUT" "$(record 2026-12-19T22:30:00Z "$AT_ISO" 1800 무인)"
new_run R-lw5
launch_write R-lw5 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw5 CC_RUN_LAUNCH_AUTHORIZED_AT=2026-12-20T07:30:00.123+0900 CC_RUN_LAUNCH_CLASS=무인
check '소수 초와 콜론 없는 오프셋도 읽음' "$OUT" "$(record 2026-12-19T22:30:00Z "$AT_ISO" 1800 무인)"
new_run R-lw6
launch_write R-lw6 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw6 CC_RUN_LAUNCH_AUTHORIZED_AT=2026-12-20T00:00:00Z CC_RUN_LAUNCH_CLASS=무인
check '기동보다 늦은 인가 시각은 이동 초 0' "$OUT" "$(record 2026-12-20T00:00:00Z "$AT_ISO" 0 무인)"
new_run R-lw7
launch_write R-lw7 "$AT" CC_RUN_LAUNCH_RUN_ID=R-lw7 CC_RUN_LAUNCH_AUTHORIZED_AT=어제 CC_RUN_LAUNCH_CLASS=무인
check '읽히지 않는 인가 시각은 기동 시각' "$OUT" "$(record "$AT_ISO" "$AT_ISO" 0 무인)"
new_run R-lw8
printf -- '- `급한 런` | 출처=사용자\n\n## 대상\n' >> "$MANIFEST"
launch_write R-lw8 "$AT"
check '인가 섹션 밖의 급한 런 행은 급함이 아님' "$OUT" "$(record "$AT_ISO" "$AT_ISO" 0 사람)"
printf '## 인가\n**벽시계 마감**: 2026-12-20T00:00:00Z\n- `급한 런` | 출처=사용자\n' > "$MANIFEST"
new_run R-lw9
launch_write R-lw9 "$AT"
check '인가 섹션의 급한 런 행은 급함' "$OUT" "$(record "$AT_ISO" "$AT_ISO" 0 급함)"
new_run R-lw10
launch_write R-lw10 'now'
check '시계가 정수를 내지 않으면 쓰지 않고 1' "$RC:$OUT" 1:
rc=0; cc_run_launch_write "$TREE/none" R-none "$MANIFEST" || rc=$?
check 'cc_run_launch_write 없는 런 디렉터리는 2' "$rc" 2
new_run R-deadline
manifest 2026-12-20T00:00:00Z

# --- 종결 판정 -------------------------------------------------------------
close_is '마감 시각까지는 마감전' 마감전 "$EPOCH"
close_is '마감을 1초 지나면 닫음' 닫음 "$((EPOCH + 1))"
launch "$L1" "$L2" "$L3" "$L4" "$L5"
close_is '이동 초 안에서는 마감전' 마감전 "$((EPOCH + 3600))"
rm -f "$FX_RUN_DIR/launch"
fx_approval a1 대기
close_is '마감 전이면 승인보다 마감전이 먼저' 마감전 "$EPOCH"
manifest 없음
close_is '마감이 없으면 판독불가' 판독불가 "$((EPOCH + 1))"
pure cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER" "" "$NOW"
check '매니페스트가 없으면 판독불가' "$OUT" 판독불가
manifest 2020-01-01T00:00:00Z

# 두 판독 사이에 답이 온 런은 근거가 가리키는 대기로 남는다.
new_run R-answered
from() { pure cc__close_verdict_from "$1" "$2" "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "$NOW" 0 1; }
from 사람대기 승인:1;     check '재독이 0 이어도 승인 근거는 승인대기' "$OUT" 승인대기
from 사람대기 정지기록:1; check '재독이 0 이어도 정지 기록 근거는 정지기록대기' "$OUT" 정지기록대기
from 죽음 없음;           check '죽음이고 재독이 0 이면 닫음' "$OUT" 닫음
from 모르는판별 x;        check '모르는 판별은 닫음이 아님' "$OUT" 판독불가
fx_approval a1 대기
from 죽음 없음;           check '죽음이어도 재독에 열린 승인이 있으면 승인대기' "$OUT" 승인대기
new_run R-answered2; halt_record
from 죽음 없음;           check '죽음이어도 재독에 정지 기록이 있으면 정지기록대기' "$OUT" 정지기록대기

# --- 빈 done ---------------------------------------------------------------
fx_mkrun R-emptydone; fx_segment S1 머지됨; : > "$FX_RUN_DIR/done"
verdict '빈 done 은 종단이 아님' 죽음 없음
close_is '빈 done 이고 증거가 없으면 닫음' 닫음

# --- 인자 오류 -------------------------------------------------------------
new_run R-args
bad_args() {
  # bad_args <name> <command>...
  local name="$1"; shift
  pure "$@"
  check "$name" "$RC:$OUT" 2:
}
bad_args 'cc_run_liveness 인자 하나' cc_run_liveness "$FX_RUN_DIR"
bad_args 'cc_run_liveness 인자 넷' cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" 1 2
bad_args 'cc_run_liveness 빈 런 디렉터리' cc_run_liveness "" "$FX_LEDGER"
bad_args 'cc_run_liveness 없는 런 디렉터리' cc_run_liveness "$TREE/none" "$FX_LEDGER"
bad_args 'cc_run_liveness 정수가 아닌 now' cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" 12x
bad_args 'cc_run_liveness 빈 now' cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" ""
bad_args 'cc_run_close_verdict 인자 둘' cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER"
bad_args 'cc_run_close_verdict 정수가 아닌 now' cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" -1
bad_args 'cc_run_close_verdict 없는 런 디렉터리' cc_run_close_verdict "$TREE/none" "$FX_LEDGER" "$MANIFEST"
bad_args 'cc_run_deadline_epoch 인자 하나' cc_run_deadline_epoch "$FX_RUN_DIR"
bad_args 'cc_run_deadline_epoch 없는 런 디렉터리' cc_run_deadline_epoch "$TREE/none" "$MANIFEST"
bad_args 'cc_run_deadline_none 인자 없음' cc_run_deadline_none
date() { printf 'now\n'; }
bad_args '시계가 정수를 내지 않으면 cc_run_liveness 는 2' cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER"
bad_args '시계가 정수를 내지 않으면 cc_run_close_verdict 는 2' cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST"
unset -f date

# With no time there is no verdict, whatever the failing `date` printed.
mkdir "$WORK/baddate"
for body in 'exit 1' 'echo soon' 'exit 0' 'echo 1797000000; exit 1'; do
  printf '#!/bin/sh\n%s\n' "$body" > "$WORK/baddate/date"; chmod +x "$WORK/baddate/date"
  for fn in cc_run_liveness cc_run_close_verdict; do
    set -- "$fn" "$FX_RUN_DIR" "$FX_LEDGER"
    [ "$fn" = cc_run_liveness ] || set -- "$@" "$MANIFEST"
    RC=0
    OUT=$(PATH="$WORK/baddate:$PATH"; hash -r; "$@" 2>/dev/null) || RC=$?
    check "$fn: date 가 시각을 내지 못하면 2 — $body" "$RC:$OUT" 2:
  done
done
for v in '' x -1; do
  pure cc__close_verdict_from 죽음 없음 "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "$v" 0 1
  check "now 가 '$v' 이면 판독불가" "$OUT" 판독불가
  pure cc__close_verdict_from 죽음 없음 "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "$NOW" 0 "$v"
  check "마감이 '$v' 이면 판독불가" "$OUT" 판독불가
done

# A caller may run under `set -e`, where a test that fails outside an `if` would
# end it before the verdict.
pure "$BASH" -euo pipefail -c '. "$1"; cc_run_liveness "$2" "$3" "$5"; cc_run_close_verdict "$2" "$3" "$4" "$5"; cc_relay_wait_kind "$2" "$3"' \
  _ "$LIB" "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "$NOW"
check 'set -e 인 셸에서도 끝까지 판정함' "$RC:${OUT##*$'\n'}" 0:닫음

# --- 원장을 열지 않음 ------------------------------------------------------
# Every function of the library that was there before these is replaced by one
# that notes a call carrying the ledger's path and then runs the original. The
# ones left alone are these functions themselves and the chain that reads the
# ledger's growth, which takes the file's time and never its content.
recorded() {
  # recorded <command>... — the noted calls, in $WORK/calls.
  : > "$WORK/calls"
  (
    note() {
      local n="$1" a; shift
      for a in "$@"; do
        if [ "$a" = "$FX_LEDGER" ]; then printf '%s\n' "$n" >> "$WORK/calls"; return 0; fi
      done
      return 0
    }
    for fn in $(declare -F | awk '$3 ~ /^cc_/ { print $3 }'); do
      case "$fn" in
        cc__readable_file|cc_fleet_busy_is_live|cc__relay_wait_kind_into|cc_relay_wait_kind|cc__rl_set) continue ;;
        cc__run_liveness_judge|cc__run_liveness_eval|cc__fleet_now_into|cc_run_liveness) continue ;;
        cc__run_alive_judge) continue ;;
        cc__manifest_deadline_into|cc__launch_shift_into|cc_run_deadline_epoch) continue ;;
        cc__close_verdict_from|cc_run_close_verdict) continue ;;
        cc_run_idle_seconds|cc_run_idle_seconds_into|cc_ledger_growth_at_into|cc_mtime|cc_mtime_into) continue ;;
      esac
      eval "orig_$(declare -f "$fn")"
      eval "$fn() { note $fn \"\$@\"; orig_$fn \"\$@\"; }"
    done
    "$@" > /dev/null 2>&1
  )
}
new_run R-noread; fx_done
for fn in cc_run_liveness cc_run_close_verdict; do
  set -- "$fn" "$FX_RUN_DIR" "$FX_LEDGER"
  [ "$fn" = cc_run_liveness ] || set -- "$@" "$MANIFEST"
  fx_done
  recorded "$@" "$NOW"
  check "$fn: 끝난 런의 원장을 읽는 술어를 부르지 않음" "$(cat "$WORK/calls")" ''
  rm -f "$FX_RUN_DIR/done"
  recorded "$@" "$NOW"
  if [ -s "$WORK/calls" ]; then ok "$fn: done 을 지운 대조에서는 부름"
  else bad "$fn: done 을 지운 대조에서는 부름" '기록된 호출이 없음'; fi
done

# --- 지문 창과 유휴 초 생략 ------------------------------------------------
# `ps` is a function here that notes each call and runs the real one, so the
# count is of the questions asked.
ps_calls() {
  # ps_calls <command>... — how many times `ps` ran under it.
  : > "$WORK/ps-calls"
  ( ps() { printf 'x\n' >> "$WORK/ps-calls"; command ps "$@"; }
    "$@" ) > /dev/null 2>&1
  awk 'END { print NR }' "$WORK/ps-calls"
}
two_verdicts() {
  cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
  cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
}
windowed() { cc_proc_window_begin; "$@"; cc_proc_window_end; }
window_then() { windowed "$@"; "$@"; }
new_run R-win; fx_stage_live S1
check '지문 창 안에서는 같은 pid 를 ps 로 한 번만 물음' "$(ps_calls windowed two_verdicts)" 1
n=$(ps_calls two_verdicts)
if [ "$n" -gt 1 ]; then ok '창 밖에서는 판별마다 다시 물음'; else bad '창 밖에서는 판별마다 다시 물음' "$n"; fi
check '창을 닫으면 답을 잊고 다시 물음' "$(ps_calls window_then two_verdicts)" "$((n + 1))"
printf 'Mon Jan  1 00:00:00 2001\n' > "$FX_RUN_DIR/S1.start"
cc_proc_window_begin
verdict '창 안에서도 지문이 다른 pid 는 스테이지가 아님' 죽음 없음
cc_proc_window_end
new_run R-winbusy; busy R-winbusy
cc_proc_window_begin
cc__proc_fingerprint_into n "$HOLDER"
verdict '창이 기억한 지문이 있어도 표지는 UTC 지문으로 대조함' 직접작업 busy
cc_proc_window_end
no_busy
new_run R-noidle
check '유휴 초를 뺀 호출은 셋째 필드가 - 이고 판별은 같음' \
  "$(CC_RL_NO_IDLE=1 cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW")" "죽음${TAB}없음${TAB}-"

# --- 일반 파일이 아닌 원장 -------------------------------------------------
new_run R-fifo
rm -f "$FX_LEDGER"
mkfifo "$FX_LEDGER"
# The writer blocks on its open until somebody opens the FIFO for reading.
( printf 'x\n' > "$FX_LEDGER" ) 2>/dev/null &
WRITER=$!
FX_PIDS="$FX_PIDS$WRITER "
( cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" "$NOW"
  cc_run_close_verdict "$FX_RUN_DIR" "$FX_LEDGER" "$MANIFEST" "$NOW" ) > "$WORK/fifo.out" 2>/dev/null &
READER=$!
FX_PIDS="$FX_PIDS$READER "
if wait_pid_gone "$READER"; then ok 'FIFO 원장에서도 끝남'
else bad 'FIFO 원장에서도 끝남' '대기 상한 안에 끝나지 않음'; fi
check 'FIFO 원장은 불명이고 판독불가' "$(cat "$WORK/fifo.out")" "불명${TAB}원장없음${TAB}-
판독불가"
if kill -0 "$WRITER" 2>/dev/null; then ok 'FIFO 를 열지 않음'
else bad 'FIFO 를 열지 않음' '쓰기 프로세스가 풀려남'; fi
kill "$WRITER" 2>/dev/null || true
rm -f "$FX_LEDGER"

# --- 쓰지 않음 -------------------------------------------------------------
check "호출 ${PURE_CALLS}건 앞뒤로 픽스처 트리가 같음" "$PURE_DIRTY" ''

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
