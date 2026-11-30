#!/usr/bin/env bash
# Self-test for scripts/measure-gate-load.sh.
#
#   1. two GATE_SH shims, one heavy to load and one heavy in its children, give
#      the two directions, and the external-command count is the exact number
#      the shim's execution path runs — its load-phase and EXIT-trap commands
#      left out;
#   2. one round on the repository's own gate.sh: the exec passes on the
#      stage's digest path, the keys are there, and neither the fixture's
#      pristine ledger nor the real state is touched;
#   3. the load path reaps its load processes, at the end and on SIGTERM;
#   4. --max-load-secs above 300 is refused;
#   5. the idle judgement — accepted, unavailable, disturbed — through the
#      load1 injection seam;
#   6. the --pr-section table carries both condition rows, load1, the bigger-side
#      sentence and the limitation sentence, and no absolute path;
#   7. a round whose external CPU passes the child CPU, or whose interval union
#      passes the whole exec, drops the time comparison from the bigger-side
#      judgement and marks the time ratio cells.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
MEASURE="$script_dir/measure-gate-load.sh"
. "$script_dir/wait-fixture.sh"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
field() { sed -n "s/^$2=//p" "$1" | sed -n 1p; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-load-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# A shim gate: `snapshot` prints a digest, the source-only seam leaves after the
# "load" part, and `exec` runs the "children" part and writes the pass row the
# measurer looks for. LOAD_LOOP sets how much the load part costs; the
# children part runs CHILD_AWK awk loops of that size plus two `cat`s, so its
# execution path runs exactly three external commands. Like the real gate, the
# shim also runs an external command at its top level (the load phase) and one
# in an EXIT trap the exec path sets: neither belongs to the execution path's
# count, which stays three only when both are left out.
make_shim() {
  # make_shim <path> <load loop iterations> <awk loop iterations>
  cat > "$1" <<SHIM
#!/usr/bin/env bash
i=0
while [ "\$i" -lt $2 ]; do i=\$((i + 1)); done
cat /dev/null
if [ "\${CC_GATE_SOURCE_ONLY:-0}" = "1" ]; then return 0 2>/dev/null || exit 0; fi
trap 'cat /dev/null' EXIT
verb="\$1"; shift
case "\$verb" in
  snapshot) printf '%s\n' 0000000000000000000000000000000000000000000000000000000000000000; exit 0 ;;
  exec) ;;
  *) exit 2 ;;
esac
rationale=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    --rationale) rationale="\$2"; shift 2 ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
awk 'BEGIN { for (i = 0; i < $3; i++) s += i }'
cat /dev/null
cat /dev/null
printf -- '- \`자율 승인\` | 결정=exec | 근거=%s | prev=x\n' "\$rationale" >> "\$CC_PIPELINE_LEDGER"
exit 0
SHIM
}
make_shim "$WORK/shim-load.sh" 400000 10
make_shim "$WORK/shim-child.sh" 10 20000000
# The tests that are not about the split use a shim that costs next to nothing.
make_shim "$WORK/shim-fast.sh" 10 10

# 1. direction
GATE_SH="$WORK/shim-load.sh" bash "$MEASURE" --condition any --rounds 2 --rows 5 > "$WORK/1a.out" 2> "$WORK/1a.err"
check "적재가 무거운 shim — 종료 0" "$?" 0
check "적재가 무거운 shim — CPU 로 적재 몫이 크다" "$(field "$WORK/1a.out" any_bigger_cpu)" load
check "적재가 무거운 shim — 외부 명령 개수는 정확히 3" "$(field "$WORK/1a.out" ext_count)" 3
GATE_SH="$WORK/shim-child.sh" bash "$MEASURE" --condition any --rounds 2 --rows 5 > "$WORK/1b.out" 2> "$WORK/1b.err"
check "자식이 무거운 shim — 종료 0" "$?" 0
check "자식이 무거운 shim — CPU 로 자식 몫이 크다" "$(field "$WORK/1b.out" any_bigger_cpu)" child
check "자식이 무거운 shim — 외부 명령 개수는 정확히 3" "$(field "$WORK/1b.out" ext_count)" 3

# 2. the repository's own gate.sh, one round
bash "$MEASURE" --condition any --rounds 1 --rows 20 > "$WORK/2.out" 2> "$WORK/2.err"
rc=$?
check "저장소 gate.sh 1라운드 — 종료 0" "$rc" 0
[ "$rc" = 0 ] || sed -n '1,20p' "$WORK/2.err" >&2
check "저장소 gate.sh — exec_rc=0" "$(field "$WORK/2.out" exec_rc)" 0
check "저장소 gate.sh — 통과 행이 남았다" "$(field "$WORK/2.out" exec_pass_row)" 1
check "저장소 gate.sh — 실제 상태 미접촉" "$(field "$WORK/2.out" real_state_untouched)" 1
check "저장소 gate.sh — 픽스처 원장 원본 불변" "$(field "$WORK/2.out" fixture_ledger_pristine_intact)" 1
check "저장소 gate.sh — 적재 훅 기록 한 번" "$(field "$WORK/2.out" hook_records_load)" 1
check "저장소 gate.sh — exec 훅 기록 한 번" "$(field "$WORK/2.out" hook_records_exec)" 1
check "저장소 gate.sh — 감싸기 실행의 exit 표지 한 번씩" "$(field "$WORK/2.out" wrap_marks_once)" 1
check "저장소 gate.sh — 호출자는 스테이지 다이제스트 경로" "$(field "$WORK/2.out" caller)" stage
missing=""
for k in ext_count ext_cpu_ms child_cpu_ms ext_within_child_rounds ext_wall_over_exec_rounds \
         any_wall_valid caller abs_path_calls idle_state loaded_load1_ramp_end \
         loaded_load1_min loaded_load1_max burners_left bash_path bash_version target_lines \
         target_commit rows rounds any_ratio_load_wall any_ratio_child_cpu; do
  grep -q "^$k=" "$WORK/2.out" || missing="$missing $k"
done
check "저장소 gate.sh — 필수 키가 모두 있다" "${missing:-없음}" 없음
case "$(field "$WORK/2.out" ext_count)" in
  ''|*[!0-9]*) bad "저장소 gate.sh — 외부 명령 개수는 정수" "$(field "$WORK/2.out" ext_count)" ;;
  0) bad "저장소 gate.sh — 외부 명령 개수는 0 보다 크다" 0 ;;
  *) ok "저장소 gate.sh — 외부 명령 개수는 양의 정수" ;;
esac
check "저장소 gate.sh — 합성 원장 행 수" "$(field "$WORK/2.out" rows)" 20

# 3. load processes are reaped — at the end, and on SIGTERM
MEASURE_GATE_LOAD_BURNERS=2 MEASURE_GATE_LOAD_LOAD1_SEQ=150 GATE_SH="$WORK/shim-fast.sh" \
  bash "$MEASURE" --condition loaded --rounds 1 --rows 5 --max-load-secs 20 > "$WORK/3a.out" 2> "$WORK/3a.err"
rc=$?
check "고부하 — 종료 0" "$rc" 0
[ "$rc" = 0 ] || sed -n '1,20p' "$WORK/3a.err" >&2
check "고부하 — 끝에 남은 부하 0" "$(field "$WORK/3a.out" burners_left)" 0
check "고부하 — 램프 끝 load1 기록" "$(field "$WORK/3a.out" loaded_load1_ramp_end)" 150
MEASURE_GATE_LOAD_BURNERS=2 MEASURE_GATE_LOAD_LOAD1_SEQ=150 GATE_SH="$WORK/shim-fast.sh" \
  bash "$MEASURE" --condition loaded --rounds 60 --rows 5 --max-load-secs 60 > "$WORK/3b.out" 2> "$WORK/3b.err" &
mpid=$!
pids=""
# The load processes appear after the fixture is built; the wait ends as soon
# as they are there, or as soon as the measurer is gone without them.
burners_up() {
  pids=$(pgrep -P "$mpid" -f 'measure-gate-load.py burn' | tr '\n' ' ')
  [ -n "$pids" ] || ! kill -0 "$mpid" 2>/dev/null
}
wait_until burners_up || true
if [ -z "$pids" ]; then
  bad "SIGTERM — 부하가 떠 있는 것을 보았다" "부하 프로세스를 찾지 못함"
  kill "$mpid" 2>/dev/null
  wait "$mpid" 2>/dev/null
  sed -n '1,20p' "$WORK/3b.err" >&2
else
  ok "SIGTERM — 부하가 떠 있는 것을 보았다"
  kill -TERM "$mpid"
  wait "$mpid" 2>/dev/null
  left=0
  for p in $pids; do
    if kill -0 "$p" 2>/dev/null; then left=$((left + 1)); kill "$p" 2>/dev/null; fi
  done
  check "SIGTERM 뒤 남은 부하 0" "$left" 0
fi

# 4. the load window is capped
GATE_SH="$WORK/shim-fast.sh" bash "$MEASURE" --condition loaded --max-load-secs 301 > /dev/null 2> "$WORK/4.err"
check "--max-load-secs 301 — 종료 2" "$?" 2

# 5. the idle judgement through the injection seam
idle_state() {
  # idle_state <load1 sequence> <idle wait>
  MEASURE_GATE_LOAD_POLL_SECS=1 MEASURE_GATE_LOAD_LOAD1_SEQ="$1" GATE_SH="$WORK/shim-fast.sh" \
    bash "$MEASURE" --condition idle --rounds 1 --rows 5 --idle-wait "$2" > "$WORK/5.out" 2> "$WORK/5.err"
  field "$WORK/5.out" idle_state
}
check "한가 — 처음부터 끝까지 낮으면 accepted" "$(idle_state 0.5 0)" accepted
check "한가 — 기다려도 낮아지지 않으면 unavailable" "$(idle_state 999 1)" unavailable
check "한가 — 측정 중 높아지면 disturbed" "$(idle_state 0.5,0.5,999 0)" disturbed
check "한가 — 기다린 뒤 낮아지면 accepted" "$(idle_state 999,999,0.5 3)" accepted

# 6. the pull-request table
MEASURE_GATE_LOAD_BURNERS=1 MEASURE_GATE_LOAD_LOAD1_SEQ=0.5,0.5,0.5,0.5,150 GATE_SH="$WORK/shim-fast.sh" \
  bash "$MEASURE" --condition both --rounds 1 --rows 5 --max-load-secs 10 --pr-section > "$WORK/6.out" 2> "$WORK/6.err"
check "--pr-section — 종료 0" "$?" 0
check "--pr-section — 한가 행" "$(grep -c '^| 한가 | 0\.5 |' "$WORK/6.out")" 1
check "--pr-section — 고부하 행" "$(grep -c '^| 고부하 | 150\.0 |' "$WORK/6.out")" 1
check "--pr-section — 큰 쪽 문장" "$(grep -c '적재 몫이 더 크다\|이 더 크다' "$WORK/6.out" | awk '{ print ($1 >= 2) }')" 1
check "--pr-section — 합성 부하 한계 문장" "$(grep -c '합성 CPU 부하' "$WORK/6.out")" 1
check "--pr-section — 절대 경로 없음" "$(grep -cE '(^|[ `(])/(Users|home|tmp|private|var)/' "$WORK/6.out")" 0
check "--pr-section — 키 줄은 표준 출력에 섞이지 않는다" "$(grep -c '^exec_rc=' "$WORK/6.out")" 0
MEASURE_GATE_LOAD_POLL_SECS=1 MEASURE_GATE_LOAD_LOAD1_SEQ=999 GATE_SH="$WORK/shim-fast.sh" \
  bash "$MEASURE" --condition idle --rounds 1 --rows 5 --idle-wait 0 --pr-section > "$WORK/6b.out" 2> "$WORK/6b.err"
check "--pr-section — 한가 불가 행" "$(grep -c '한가 조건을 얻지 못함' "$WORK/6b.out")" 1
check "--pr-section — 사람이 돌릴 명령" "$(grep -c 'measure-gate-load.sh --condition idle --idle-wait 1800 --pr-section' "$WORK/6b.out")" 1

# 7. the time comparison is dropped when an external figure leaves what it is a
#    part of: here one round's external CPU is above its child CPU and another's
#    interval union is above the whole exec.
PYH="$script_dir/measure-gate-load.py"
r7() {
  # r7 <cond> <E_child> <X> <U> — one round line; load 100 ms, exec 1000 ms.
  printf 'round cond=%s load1=1.0 B_w=10 B_c=10 L_w=100 L_c=100 L_self=90 L_child=10 E_w=1000 E_c=1000 E_self=200 E_child=%s X=%s U=%s N=5 XL=0 UL=0 NL=0\n' "$@"
}
{ r7 any 810 50 300; r7 any 810 50 300; } > "$WORK/7ok.rounds"
{ r7 any 810 900 300; r7 any 810 50 1200; } > "$WORK/7bad.rounds"
printf 'conditions=any\ncaller=stage\nstage_segment=S1\n' > "$WORK/7.meta"
/usr/bin/python3 -I "$PYH" report "$WORK/7ok.rounds" any > "$WORK/7ok.out"
/usr/bin/python3 -I "$PYH" report "$WORK/7bad.rounds" any > "$WORK/7bad.out"
check "시간 비교 — 범위 안이면 시간 판정이 선다" "$(field "$WORK/7ok.out" any_bigger_wall)" child
check "시간 비교 — 범위 안이면 wall_valid=1" "$(field "$WORK/7ok.out" any_wall_valid)" 1
check "시간 비교 — 벗어난 라운드가 있으면 시간 판정을 버린다" "$(field "$WORK/7bad.out" any_bigger_wall)" invalid
check "시간 비교 — 벗어난 라운드가 있으면 wall_valid=0" "$(field "$WORK/7bad.out" any_wall_valid)" 0
/usr/bin/python3 -I "$PYH" prtable "$WORK/7bad.rounds" "$WORK/7.meta" > "$WORK/7bad.table"
check "시간 비교 — 표의 시간 비율 칸이 무효로 적힌다" "$(grep -c '^| 그대로 .*시간 무효' "$WORK/7bad.table")" 1
check "시간 비교 — 큰 쪽 문장이 CPU 로만 판정한다" "$(grep -c 'CPU 로만 판정 — .* 2/2 라 시간 비교는 버렸다' "$WORK/7bad.table")" 2
check "시간 비교 — CPU·시간 모두 문장이 없다" "$(grep -c 'CPU·시간 모두' "$WORK/7bad.table")" 0
check "--pr-section — 호출자 정체가 표 머리에 있다" "$(grep -c '호출자 스테이지' "$WORK/7bad.table")" 1

printf 'test-measure-gate-load: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ] || exit 1
