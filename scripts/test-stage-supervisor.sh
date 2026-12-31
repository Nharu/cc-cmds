#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The detached stage supervisor — survival, ordering and the launch token.
#
# WHY THIS SUITE EXISTS SEPARATELY. The gate suite drives verbs against fixture
# ledgers and never needs a process to outlive anything. What this file asserts
# is exactly that: a dispatched stage surviving the death of the process tree
# that dispatched it. That needs a stub CLI that runs for seconds, real pids,
# and an enemy that kills the way the harness does — none of which belongs in a
# fixture suite.
#
# THE ENEMY WALKS `ppid`. The harness reaps a tracked background job by
# collecting its descendants through the parent-pid relation and signalling
# them — not by process group, not by SIGHUP. Measured: a `setsid` grandchild
# with its own session and its own group died because its parent was alive when
# the walk ran, and a double-forked grandchild reparented to init survived. The
# short `treekill` below reproduces that discrimination without a nested
# session.
#
# THE CONTROL IS NOT OPTIONAL. A "survived" assertion passes vacuously the
# moment the enemy silently finds nothing — measured during the design work,
# both arms once reported survival because the walk had matched no descendant.
# So the same enemy is also pointed at a child that keeps its lineage, and that
# child must die.
#
# This file holds sections (1) to (12). Sections (13) and (14) — the routed wait
# and the one dispatch per key — are in `scripts/test-stage-supervisor-part2.sh`,
# which carries its own copy of the fixture below.
#
# Usage: bash scripts/test-stage-supervisor.sh

set -uo pipefail

CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The gate's run-open branch starts the dashboard server; nothing here stops it.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
CC_CMDS_SESSION_NOTIFY=0
export CC_CMDS_SESSION_NOTIFY
# THIS SUITE IS OFTEN RUN FROM INSIDE A PIPELINE STAGE, and the gate reads the
# seat markers from the environment: an inherited stage id would make every
# fixture call below a stage's call. Cleared by prefix, so a name the gate
# starts exporting later goes too.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
# The compaction-window kill switch would turn the `(argv)` assertions below
# into a property of the caller's shell rather than of the gate, and the effort
# and model switches would do the same to every launch argv.
unset CC_ORCH_STAGE_AUTOCOMPACT CC_ORCH_STAGE_EFFORT CC_ORCH_STAGE_MODEL

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
GATE="$repo_root/plugins/cc-cmds/orchestrator/gate.sh"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-stage-supervisor.XXXXXX")
export XDG_STATE_HOME="$WORK/state"
# A run opened where an account inventory exists is routed, so the config root
# the inventory is read under is moved off the host's: every run below is
# unrouted until (12) plants an inventory of its own.
export XDG_CONFIG_HOME="$WORK/config"
KILL_LIST=""
cleanup() {
  local p f
  for p in $KILL_LIST; do kill -TERM "$p" 2>/dev/null || true; done
  # The supervisors and stubs this suite detached are not its children, so they
  # are found through the run directory rather than through the shell's jobs.
  for f in "$XDG_STATE_HOME"/cc-cmds/run/*/*.sup "$XDG_STATE_HOME"/cc-cmds/run/*/*.pid; do
    [ -f "$f" ] || continue
    kill -TERM "$(tr -d '[:space:]' < "$f")" 2>/dev/null || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

passed=0; failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null && printf 'alive' || printf 'dead'; }

# ---------------------------------------------------------------------------
# Fixture — a repository outside this checkout, one target, one run at a time.
# ---------------------------------------------------------------------------
REPO="$WORK/repo"; mkdir -p "$REPO"
( cd "$REPO" && git init -q . && git config user.email t@example.invalid && git config user.name T \
  && mkdir -p docs/pipeline-run docs/pipeline-grant && echo one > a.txt && git add -A \
  && git commit -qm one && git branch -M main ) >/dev/null 2>&1
WT=$(cd "$REPO" && git rev-parse --show-toplevel)
CG=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir)
row="- \`target\` | 별칭=repo | 메인 워크트리=$WT | 공통 git 디렉터리=$CG | 베이스 브랜치=main | 홈=예 | 원격 슬러그=t/t | 절단점=배포 | 말단 행위 상한=없음"
TD=$(printf '%s\n' "$row" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
PLAN='{ "steps": [] }'; PD0=$(printf '%s\n' "$PLAN" | shasum -a 256 | cut -d' ' -f1)

# mk_run <run-id> <document key> — one manifest, one grant, one empty ledger and
# one run directory, all keyed by the run id, and the globals every helper below
# reads (`RUN`, `MANIFEST`, `LEDGER`, `RD`) pointed at them. The document key is
# the manifest's `설계 문서` value: `(없음)`, a repo-relative path, or an absolute
# path with the leading `/` removed — the three shapes the shared contract
# defines. The header's `owner-doc=` must equal the body's value or the
# manifest is refused, so one argument fills both. The grant's frozen digest is
# the real one when the document exists, because the gate reads that field for
# presence and the recorder copies it into the `문서 해시` row.
mk_run() {
  local run="$1" key="$2" dl="${3:-2030-01-01T00:00:00Z}" docfile="" dsha='(해당 없음)'
  RUN="$run"
  MANIFEST="$WT/plan-$RUN.md"
  LEDGER="$WT/docs/pipeline-run/$RUN.md"
  RD="$XDG_STATE_HOME/cc-cmds/run/$RUN"
  case "$key" in
    '(없음)') : ;;
    *) if [ -f "$WT/$key" ]; then docfile="$WT/$key"; elif [ -f "/$key" ]; then docfile="/$key"; fi ;;
  esac
  [ -z "$docfile" ] || dsha=$(shasum -a 256 "$docfile" | cut -d' ' -f1)
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$RUN"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$RUN"
    printf '     anchor-kind=repo; anchor-key=t/t;\n'
    printf '     owner-doc=%s; origin-worktree=%s;\n' "$key" "$WT"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2026-01-01T00:00:00Z\n**런 id**: %s\n' "$RUN"
    printf '**앵커 종류**: repo\n**앵커 키**: t/t\n**사용자 확인 문면**: 테스트 픽스처\n\n'
    printf '## 의도\n```text\n테스트\n```\n\n'
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$TD" "$row"
    printf '## 요소\n**설계 문서**: %s\n' "$key"
    [ -z "$docfile" ] || printf '**설계 문서 전체 sha256**: %s\n' "$dsha"
    printf '**적용 주체**: (해당 없음)\n\n'
    printf '## 실행 계획\n**계획 다이제스트**: %s\n**승인 문면**: 테스트\n```json\n%s\n```\n\n' "$PD0" "$PLAN"
    printf '## 인가\n**런 최대 절단점**: 배포\n**종료 지점**: 픽스처가 끝나면\n'
    printf '**벽시계 마감**: %s\n**시각 정합 마커**: 없음\n' "$dl"
    printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
  } > "$MANIFEST"
  cat > "$WT/docs/pipeline-grant/$RUN.md" <<GRANTEOF
# 파이프라인 인가 기록 — $RUN
<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=$key; origin-worktree=$WT; NOT a design doc; mechanism-local, never staged by a skill -->

## 인가 $RUN
**인가 일시**: 2026-01-01T00:00:00Z
**종료 지점**: 픽스처가 끝나면
**권한 절단점**: 배포
**말단 행위 상한**: 없음
**직렬 웨이브 고지**: 해당 없음
**시각 정합 마커**: 없음
**사용자 확인 문면**: 테스트 픽스처
**설계 문서 전체 sha256**: $dsha
**보고서**: $WT/docs/pipeline-run/$RUN.md
GRANTEOF
  : > "$LEDGER"
  # The snapshot that opens the run is kept whole: nothing writes the ledger
  # between it and the first `seg` of the run, so that act takes its digest from
  # here (`SEG_H`) rather than from a second snapshot of the same state.
  SEG_H=$(HH)
  if [ ! -d "$RD" ]; then
    printf 'fixture: 런 디렉터리가 만들어지지 않았습니다 — %s\n' "$RD" >&2
    exit 1
  fi
}

# The stub CLI. Runs for CC_STUB_SLEEP seconds and reports a normal result; a
# TERM ends it at once with 143 and no result line — the shape of a stage
# stopped from outside. The `sleep` runs in the background so the trap is taken
# immediately rather than after the sleep. With CC_STUB_HOLD set it runs instead
# until that file appears, so a case that must see the stage still running
# releases it itself rather than racing a number of seconds; the hold also ends
# when the suite's work directory or its shell is gone.
STUB="$WORK/claude-stub"
cat > "$STUB" <<'STUBEOF'
#!/usr/bin/env bash
if [ -n "${CC_STUB_HOLD:-}" ]; then
  h=$CC_STUB_HOLD
  ( while [ ! -e "$h" ] && [ -d "${h%/*}" ] \
      && { [ -z "${WAIT_FIXTURE_OWNER:-}" ] || kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; }; do
      sleep 0.1
    done ) &
else
  sleep "${CC_STUB_SLEEP:-3}" &
fi
sp=$!
trap 'kill "$sp" 2>/dev/null; exit 143' TERM
wait "$sp"
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-session"}'
exit 0
STUBEOF
chmod +x "$STUB"
export CC_CLAUDE_BIN="$STUB"

HH() { ( cd "$WT" && bash "$GATE" snapshot --manifest "$MANIFEST" 2>/dev/null | jq -r .H ); }
g()  { ( cd "$WT" && bash "$GATE" "$@" 2>&1 ); }
# seg <segment> — the segment row. The first one after `mk_run` takes the digest
# the run's opening snapshot left in `SEG_H` and clears it; every other one
# takes a fresh snapshot.
seg() {
  local h=${SEG_H:-}
  SEG_H=""
  [ -n "$h" ] || h=$(HH)
  g act --manifest "$MANIFEST" --kind segment --target repo --segment "$1" --cutpoint 커밋 \
    --surface 읽기 --snapshot-digest "$h" --rationale "픽스처 세그먼트" \
    -- 워크트리="$WT" 상태=실행중 선행=없음 >/dev/null
}
# hh_rv <segment> — sets RV_H, RV_TRIG and RV_P: the snapshot digest, the
# trigger and the prompt a review dispatch of the segment carries. A review
# dispatch is refused unless it carries the segment's canonical report path and
# a trigger the ledger stands behind, and both are the gate's to say, so the
# fixture asks it rather than copying them. One child bash sources the gate once
# against this fixture's run. The snapshot verb runs first, through `gate_main`
# in a subshell of that child — it hops into the run's pinned copy exactly as
# `HH` does — because the snapshot's prelude may write the ledger the two gate
# functions then read. Each function runs in its own command substitution, so
# neither sees what the other left in the shell.
hh_rv() {
  local out rest
  out=$( cd "$WT" && GFX_M="$MANIFEST" GFX_L="$LEDGER" GFX_R="$RUN" GFX_D="$RD" bash -c '
      CC_GATE_SOURCE_ONLY=1 . "$0" </dev/null; set +e
      h=$( ( gate_main snapshot --manifest "$GFX_M" ) </dev/null 2>/dev/null | jq -r .H )
      MANIFEST=$GFX_M; LEDGER=$GFX_L; RUN_ID=$GFX_R; RUN_DIR=$GFX_D
      f=$("$1" "$2"); p=$(gate_review_report_path "$2")
      printf "h=%s\nt=%s\np=%s\n" "$h" "${f%%
*}" "$p"' "$GATE" gate_cycle_trigger_facts "$1" 2>/dev/null )
  RV_H=${out%%$'\n'*}; RV_H=${RV_H#h=}
  rest=${out#*$'\n'}
  RV_TRIG=${rest%%$'\n'p=*}; RV_TRIG=${RV_TRIG#t=}
  RV_P="/cc-cmds:review-unattended x --report-path ${out##*$'\n'p=}"
}
dispatch() {
  hh_rv "$1"
  g act --manifest "$MANIFEST" --kind skill --target repo --segment "$1" --cutpoint 커밋 \
    --surface 워크트리쓰기 --snapshot-digest "$RV_H" --rationale "픽스처 파견" \
    --trigger "$RV_TRIG" -- review -p "$RV_P"
}
# sup_settled <segment> — true when the segment's supervisor record is gone, or
# names a pid that no longer exists. An empty record is the gate's write still
# in progress, so it is read again on the next poll rather than taken as over.
sup_settled() {
  local p
  [ -e "$RD/$1.sup" ] || return 0
  p=$( { cat "$RD/$1.sup" 2>/dev/null || true; } | tr -d '[:space:]')
  [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null
}
# stage_over <segment> — until the segment's supervisor record is gone, or the
# supervisor it names has died. The supervisor removes the record only after the
# attempt's row is written, so a `wait` called after this reads the row on its
# first look instead of on its next poll, which comes five seconds apart when no
# observer wakes the run. A supervisor that dies without writing its row leaves
# the record behind; this then ends at once and the assertions after it fail
# without paying the shared ceiling.
stage_over() {
  wait_until sup_settled "$1" || true
}
rows_of() { { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -cF "세그먼트=$1 " || true; }; }
wait_file() {  # wait_file <path> — until the file exists, or the shared ceiling
  wait_until [ -e "$1" ]
}
sup_gone() { [ "$(alive "${1:-}")" = "dead" ]; }  # sup_gone <pid> — empty or gone

# THE ENEMY. Every descendant of <root> found by walking `ppid` transitively,
# then TERM to all of them — the shape of the harness's reap, measured.
treekill() {
  local all="$1" changed=1 p
  while [ "$changed" = 1 ]; do
    changed=0
    for p in $(ps -o pid=,ppid= -A | awk -v s=" $all " 'index(s, " " $2 " ") && !index(s, " " $1 " ") { print $1 }'); do
      all="$all $p"; changed=1
    done
  done
  for p in $all; do kill -TERM "$p" 2>/dev/null || true; done
}

mk_run SUP1 '(없음)'

# ---------------------------------------------------------------------------
# (1)–(3), (5), (8) — one dispatch, issued from a launcher the enemy then kills.
# ---------------------------------------------------------------------------
seg A
LAUNCH="$WORK/launcher.sh"
cat > "$LAUNCH" <<'LEOF'
#!/usr/bin/env bash
# launcher.sh <worktree> <gate> <manifest> <segment> <digest> <out> <trigger> <prompt>
cd "$1" || exit 1
t0=$(date +%s)
bash "$2" act --manifest "$3" --kind skill --target repo --segment "$4" --cutpoint 커밋 \
  --surface 워크트리쓰기 --snapshot-digest "$5" --rationale "픽스처 파견" \
  --trigger "$7" -- review -p "$8" > "$6" 2>&1
rc=$?
t1=$(date +%s)
printf '%s %s\n' "$rc" "$((t1 - t0))" > "$6.done"
# Lives until the enemy below kills it, or the suite's shell is gone.
while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done
LEOF
# The stub holds until this suite releases it, so a dispatch that returned
# while the hold stands cannot have waited for the stage to end, however long
# the dispatch act itself took on the runner.
A_HOLD="$WORK/hold-A"
hh_rv A
CC_STUB_HOLD="$A_HOLD" bash "$LAUNCH" "$WT" "$GATE" "$MANIFEST" A "$RV_H" "$WORK/launch-A.out" "$RV_TRIG" "$RV_P" &
LA=$!; KILL_LIST="$KILL_LIST $LA"
if ! wait_file "$WORK/launch-A.out.done"; then
  bad "(1) 파견 반환" "기다림 상한 안에 파견 act 가 돌아오지 않았다: $(cat "$WORK/launch-A.out" 2>/dev/null)"
fi
a_rc=""; a_el=""
read -r a_rc a_el < "$WORK/launch-A.out.done" 2>/dev/null || true
check "(1) 파견 act 가 성공으로 반환한다" "${a_rc:-none}" "0"
a_rows=$(rows_of A)
if [ -n "$a_rc" ] && [ ! -e "$A_HOLD" ] && [ "$a_rows" = "0" ]; then
  ok "(1) 파견이 스테이지 종단 전에 반환한다 (스텁이 풀림을 기다리는 중, ${a_el}초)"
else
  bad "(1) 파견이 스테이지 종단 전에 반환한다" "반환 ${a_rc:-없음} · stage-result 행 ${a_rows} — 파견이 스테이지를 막고 있다"
fi

SUP_A=$( { cat "$RD/A.sup" 2>/dev/null || true; } | tr -d '[:space:]')
check "(2) 반환 직후 감독자가 살아 있다" "$(alive "$SUP_A")" "alive"
check "(2) 감독자의 부모는 init 이다 (혈통이 끊겼다)" \
  "$(ps -o ppid= -p "${SUP_A:-0}" 2>/dev/null | tr -d '[:space:]')" "1"
for f in pid start kind window; do
  check "(2) 반환 직후 A.$f 가 있다" "$( [ -f "$RD/A.$f" ] && printf 'yes' || printf 'no')" "yes"
done
# The window record is the recorder's fallback: two lines, the effective window
# and the lane, written before the CLI is launched.
check "(2) A.window 의 첫 줄이 argv 출처의 창이다" \
  "$(sed -n '1p' "$RD/A.window" 2>/dev/null)" "300000(argv)"
check "(2) A.window 는 두 줄이다 (가드 0)" "$(wc -l < "$RD/A.window" 2>/dev/null | tr -d '[:space:]')" "2"
# The row's lane is read from this record, never re-resolved by the process
# that writes the row. The supervisor inherits the launch's environment, so a
# re-resolving recorder would print the same lane by coincidence; replacing the
# recorded lane with one no environment resolves to is what tells them apart.
# Line 1 is kept as written; the swap is a rename so the recorder never reads a
# half-written file.
A_WIN=$(sed -n '1p' "$RD/A.window" 2>/dev/null)
printf '%s\n%s\n' "$A_WIN" '~/lane-recorded' > "$RD/A.window.tmp" && mv -f "$RD/A.window.tmp" "$RD/A.window"
PID_A=$( { cat "$RD/A.pid" 2>/dev/null || true; } | tr -d '[:space:]')

# (3) THE ENEMY, pointed at the process that issued the dispatch.
treekill "$LA"
wait "$LA" 2>/dev/null || true
sleep 1
check "(3) 적이 파견 셸을 실제로 죽였다" "$(alive "$LA")" "dead"
check "(3) 트리 워크 적 뒤에도 감독자가 살아 있다" "$(alive "$SUP_A")" "alive"
check "(3) 트리 워크 적 뒤에도 CLI 가 살아 있다" "$(alive "$PID_A")" "alive"

# (4) THE CONTROL — a child that keeps its lineage dies to the same enemy.
CTRL="$WORK/control.sh"
cat > "$CTRL" <<'CEOF'
#!/usr/bin/env bash
# The child and the control itself live until the enemy kills them, or the
# suite's shell is gone.
while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done &
printf '%s\n' "$!" > "$1"
while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done
CEOF
bash "$CTRL" "$WORK/control.pid" &
LC=$!; KILL_LIST="$KILL_LIST $LC"
wait_file "$WORK/control.pid" || true
CPID=$( { cat "$WORK/control.pid" 2>/dev/null || true; } | tr -d '[:space:]')
KILL_LIST="$KILL_LIST $CPID"
check "(4) 대조군 자식이 적 앞에서 살아 있었다" "$(alive "$CPID")" "alive"
treekill "$LC"
wait "$LC" 2>/dev/null || true
wait_until sup_gone "$CPID" || true
check "(4) 대조군 — 혈통을 남긴 자식은 같은 적에 죽는다" "$(alive "$CPID")" "dead"

# (8) RECORD FIRST, REMOVE AFTER. Sampled until the row lands: once `A.pid` has
# been seen, its absence must never coincide with the row's absence. The row is
# re-read after the pid is seen gone, because the append can land between the
# two reads of one sample. The stage ends once its hold is released here.
seen_pid=0; order_bad=""
a_order_sample() {  # true once the row lands or the order is seen broken
  local r
  r=$(rows_of A)
  if [ -f "$RD/A.pid" ]; then
    seen_pid=1
  elif [ "$seen_pid" = "1" ] && [ "$r" = "0" ]; then
    r=$(rows_of A)
    if [ "$r" = "0" ]; then order_bad="A.pid 가 사라졌는데 stage-result 행이 없다"; return 0; fi
  fi
  [ "$r" != "0" ]
}
a_order_sample || true
: > "$A_HOLD"
wait_until a_order_sample || true
check "(8) 기록-후-삭제 — pid 기록이 행보다 먼저 사라지지 않는다" "${order_bad:-ok}" "ok"
check "(8) 그 관측이 실제로 pid 기록을 본 뒤의 것이다" "$seen_pid" "1"

# (5) + (3) — the re-attachment verb, after the dispatcher is gone.
stage_over A
g wait --manifest "$MANIFEST" --segment A --interval 1 --timeout 60 >/dev/null; wait_rc=$?
check "(3) 적 뒤에도 wait 이 스테이지 rc 0 으로 끝난다" "$wait_rc" "0"
check "(3) stage-result 행이 정확히 하나" "$(rows_of A)" "1"
# The row names its writer and carries the window the launch actually got. This
# is the only suite in which the supervisor writes that row across a process
# boundary, so the field must be read off the real row rather than an in-process
# recorder call.
row_a=$( { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F '세그먼트=A ' || true; } | sed -n '1p')
case "$row_a" in
  *"기록자=게이트 "*|*"기록자=게이트") ok "(3) 감독자가 쓴 행은 기록자=게이트 다" ;;
  *) bad "(3) 감독자가 쓴 행은 기록자=게이트 다" "$row_a" ;;
esac
case "$row_a" in
  *"압축 창=300000(argv) "*) ok "(3) 감독자가 쓴 행은 기동에 실린 창을 적는다" ;;
  *) bad "(3) 감독자가 쓴 행은 기동에 실린 창을 적는다" "$row_a" ;;
esac
case "$row_a" in
  *"레인=~/lane-recorded "*) ok "(3) 감독자가 쓴 행의 레인은 A.window 2행이다" ;;
  *) bad "(3) 감독자가 쓴 행의 레인은 A.window 2행이다" "$row_a" ;;
esac
left=""
for f in pid start kind sup sup.start launch launch.taken window; do
  [ -e "$RD/A.$f" ] && left="$left A.$f"
done
check "(3) 종단 뒤 세그먼트별 파일이 남지 않는다" "$left" ""

# ---------------------------------------------------------------------------
# (6) The launch token is one-shot.
# ---------------------------------------------------------------------------
seg B
printf 'stale-nonce\n\n' > "$RD/B.launch.taken"
CC_STUB_HOLD="$WORK/hold-B" dispatch B >/dev/null; rc_b=$?
check "(6) 옛 .launch.taken 이 있어도 재파견이 통과한다 (가드 0)" "$rc_b" "0"
: > "$WORK/hold-B"
stage_over B
g wait --manifest "$MANIFEST" --segment B --interval 1 --timeout 60 >/dev/null; rc_bw=$?
check "(6) 그 파견의 스테이지가 실제로 끝까지 돈다" "$rc_bw" "0"
check "(6) 그 파견이 행을 남긴다" "$(rows_of B)" "1"

seg C
printf '1\n' > "$RD/C.attempt"
printf 'the-real-nonce\n\n' > "$RD/C.launch"
g supervise-stage --manifest "$MANIFEST" --target repo --segment C --nonce not-the-nonce \
  -- review -p x >/dev/null; rc_c=$?
check "(6) 난스가 다른 supervise-stage 직접 호출은 exit 3 (가드 0, 세 줄 토큰)" "$rc_c" "3"
check "(6) 그 거부는 행을 쓰지 않는다" "$(rows_of C)" "0"
check "(6) 그 거부는 아무것도 띄우지 않는다" "$( [ -e "$RD/C.pid" ] && printf 'yes' || printf 'no')" "no"
g supervise-stage --manifest "$MANIFEST" --target repo --segment C --nonce the-real-nonce \
  -- review -p x >/dev/null; rc_c2=$?
check "(6) 이미 소비된 토큰은 올바른 난스로도 다시 가져갈 수 없다" "$rc_c2" "3"
g supervise-stage --manifest "$MANIFEST" --target repo --segment C2 --nonce any \
  -- review -p x >/dev/null; rc_c3=$?
check "(6) 토큰이 없으면 exit 3" "$rc_c3" "3"
check "(6) 토큰 없는 호출도 행을 쓰지 않는다" "$(rows_of C2)" "0"

# ---------------------------------------------------------------------------
# (7) A TERM that reaches the supervisor is forwarded, and the outcome is still
# recorded — an intended stop leaves a row.
# ---------------------------------------------------------------------------
seg D
# The stub holds until the TERM below, so it is certainly running at the checks.
CC_STUB_HOLD="$WORK/hold-D" dispatch D >/dev/null
wait_file "$RD/D.pid" || true
SUP_D=$( { cat "$RD/D.sup" 2>/dev/null || true; } | tr -d '[:space:]')
PID_D=$( { cat "$RD/D.pid" 2>/dev/null || true; } | tr -d '[:space:]')
check "(7) TERM 전에 D 의 CLI 가 살아 있다" "$(alive "$PID_D")" "alive"
# (5) THE HEARTBEAT, measured on a stage that is certainly still running. A
# `wait` bounded by a two-second timeout must print at least one liveness line
# and then end with 13 — which ends the wait, not the stage.
hb_out=$(g wait --manifest "$MANIFEST" --segment D --interval 1 --timeout 2); hb_rc=$?
case "$hb_out" in
  *"살아 있음"*) ok "(5) wait 이 하트비트를 한 줄 이상 찍는다" ;;
  *) bad "(5) wait 하트비트" "$hb_out" ;;
esac
check "(5) 살아 있는 스테이지에서 timeout 은 13" "$hb_rc" "13"
check "(5) timeout 은 기다림만 끝내고 스테이지는 끝내지 않는다" "$(alive "$PID_D")" "alive"
kill -TERM "${SUP_D:-0}" 2>/dev/null || true
stage_over D
g wait --manifest "$MANIFEST" --segment D --interval 1 --timeout 60 >/dev/null; rc_d=$?
check "(7) 감독자에 보낸 TERM 이 CLI 에 전달된다 (CLI 가 사라졌다)" "$(alive "$PID_D")" "dead"
check "(7) 중단된 스테이지도 stage-result 행을 남긴다" "$(rows_of D)" "1"
check "(7) wait 은 CLI 의 TERM 종료 코드를 돌려준다" "$rc_d" "143"
check "(7) 중단 뒤에도 세그먼트별 파일이 남지 않는다" \
  "$( { ls "$RD"/D.pid "$RD"/D.sup "$RD"/D.kind 2>/dev/null || true; } | grep -c . || true)" "0"

# ---------------------------------------------------------------------------
# (9) A STAGE THAT IS ALREADY GONE WHEN THE SUPERVISOR RECORDS IT.
#
# Every stub above lives for a second or more, so the supervisor always captured
# the fingerprint of a running process and this shape was never driven — which
# is why a supervisor that died on that capture shipped green. It is also the
# most common real failure: a wrong argument, a failed auth or a missing plugin
# directory makes the wrapper exit before it execs, and a missing CLI makes it
# exit 127. Measured on a Linux runner — the capture raised `ps`'s non-zero
# status through `pipefail`, `errexit` ended the supervisor between `.pid` and
# `.kind`, and the attempt left no row, no cleanup, and a record the settlement
# candidate predicate skips forever while the lost-dispatch alarm keeps firing.
# ---------------------------------------------------------------------------

# (9a) THE CAPTURE ITSELF, under the shell options the supervisor inherits. A
# pid that is gone is an answer — the empty string — not a failure of the
# caller. The pid is one no system assigns, so the probe needs no live process.
fp_probe=$(
  . "$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
  set -euo pipefail
  fp=$(cc_proc_fingerprint 2147483646)
  printf 'survived:[%s]' "$fp"
)
check "(9) 사라진 pid 의 지문 캡처가 errexit 아래에서 호출자를 죽이지 않는다" \
  "$fp_probe" "survived:[]"

# The record is removed at termination, so "`.kind` exists" is a sampled
# invariant rather than an end-state one: from before the dispatch until the row
# lands, `.pid` must never be present without `.kind` beside it. The sampler
# also reports whether it saw the record at all — an invariant nothing observed
# is the vacuous pass this suite exists to refuse.
# The record of a stage that exits at once lives for a few milliseconds, so the
# sampler reads every 10 ms rather than at the shared wait's pace. It ends when
# the row lands, when its caller, past the stage's end, writes <outfile>.stop,
# or when the suite's shell is gone.
sample_kind() {  # sample_kind <segment> <outfile>
  local s="$1" out="$2" seen=0 broke=""
  while [ ! -e "$out.stop" ] && kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do
    if [ -f "$RD/$s.pid" ]; then
      seen=1
      if [ ! -f "$RD/$s.kind" ]; then broke=".pid 는 있는데 .kind 가 없다"; break; fi
    fi
    [ "$(rows_of "$s")" != "0" ] && break
    sleep 0.01
  done
  printf '%s|%s\n' "$seen" "${broke:-ok}" > "$out"
}

assert_immediate() {  # assert_immediate <segment> <expected-rc> <label>
  local s="$1" want="$2" label="$3" rc left f seen broke
  sample_kind "$s" "$WORK/sample-$s" &
  local sampler=$!
  KILL_LIST="$KILL_LIST $sampler"
  dispatch "$s" >/dev/null
  stage_over "$s"
  g wait --manifest "$MANIFEST" --segment "$s" --interval 1 --timeout 60 >/dev/null; rc=$?
  : > "$WORK/sample-$s.stop"
  wait "$sampler" 2>/dev/null || true
  check "(9) $label — wait 이 스테이지 rc 를 통과시킨다" "$rc" "$want"
  check "(9) $label — stage-result 행이 정확히 하나" "$(rows_of "$s")" "1"
  left=""
  for f in pid start kind sup sup.start launch launch.taken window; do
    [ -e "$RD/$s.$f" ] && left="$left $s.$f"
  done
  check "(9) $label — 잔여 파일이 없다" "$left" ""
  seen=""; broke=""
  IFS='|' read -r seen broke < "$WORK/sample-$s" 2>/dev/null || true
  check "(9) $label — .pid 가 있는 동안 .kind 도 있다" "${broke:-관측 없음}" "ok"
  check "(9) $label — 그 관측이 실제로 파견 기록을 봤다" "${seen:-0}" "1"
}

# (9b) The CLI reports a normal result and exits at once.
seg E
CC_STUB_SLEEP=0
export CC_STUB_SLEEP
assert_immediate E 0 "즉시 정상 종료"
unset CC_STUB_SLEEP

# (9c) The wrapper's own refusal — exit 2 with no result envelope at all, the
# shape a bad argument or a missing plugin directory produces.
STUB_REFUSE="$WORK/claude-stub-refuse"
cat > "$STUB_REFUSE" <<'STUBEOF'
#!/usr/bin/env bash
exit 2
STUBEOF
chmod +x "$STUB_REFUSE"
seg F
export CC_CLAUDE_BIN="$STUB_REFUSE"
assert_immediate F 2 "즉시 거부 종료"
export CC_CLAUDE_BIN="$STUB"

# (9d) A STAGE THAT DIED OF THE USAGE LIMIT BY ITSELF. One successful turn, then
# a refused turn whose stream ends on a 429 envelope and a `rejected` frame with
# a numeric reset time, and exit 1. The supervisor hands the recorder the pinned
# attempt's own stream, so the row is `한도 종료` and not `크래시`. Two pairs
# around it: prose on the envelope is never read, and a last frame that is not
# `rejected` stays `크래시` with one shape warning in that attempt's supervisor
# log and none in the ledger.
STUB_LIMIT="$WORK/claude-stub-limit"
cat > "$STUB_LIMIT" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' \
  '{"type":"system","subtype":"init","session_id":"stub-limit"}' \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1790390000}}' \
  '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-limit","result":"done"}' \
  '{"type":"system","subtype":"init","session_id":"stub-limit"}' \
  "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"${CC_STUB_LAST_STATUS:-rejected}\",\"resetsAt\":1790390000}}" \
  "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"api_error_status\":429,\"total_cost_usd\":0,\"session_id\":\"stub-limit\",\"result\":\"${CC_STUB_PROSE:-You have hit your session limit}\"}"
exit 1
STUBEOF
chmod +x "$STUB_LIMIT"
limit_rows() {  # limit_rows <segment> <class> — rows of that segment with that class, written by the gate
  { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F "세그먼트=$1 " || true; } \
    | { grep -F "종단 부류=$2 " || true; } | { grep -cF '기록자=게이트' || true; }
}
limit_suplog() { cat "$RD"/log/"$1"#*.sup.log 2>/dev/null || true; }
export CC_CLAUDE_BIN="$STUB_LIMIT"
seg G
dispatch G >/dev/null
stage_over G
g wait --manifest "$MANIFEST" --segment G --interval 1 --timeout 60 >/dev/null; rc_g=$?
check "(9d) 한도로 스스로 끝난 스테이지는 한도 종료 · 기록자=게이트 행이 정확히 하나" "$(limit_rows G '한도 종료')" "1"
check "(9d) 그 세그먼트의 stage-result 행은 하나뿐이다" "$(rows_of G)" "1"
check "(9d) 감독자 로그가 한도 종료 rc=1 을 찍는다" \
  "$(limit_suplog G | { grep -cF ' 한도 종료 rc=1' || true; })" "1"
check "(9d) wait 은 스테이지의 종료 코드 1 을 돌려준다" "$rc_g" "1"
seg H
CC_STUB_PROSE='Usage cap reached. Try again tomorrow.' dispatch H >/dev/null
stage_over H
g wait --manifest "$MANIFEST" --segment H --interval 1 --timeout 60 >/dev/null
check "(9d) 봉투 산문을 바꿔도 같은 부류다" "$(limit_rows H '한도 종료')" "1"
seg I
CC_STUB_LAST_STATUS=allowed dispatch I >/dev/null
stage_over I
g wait --manifest "$MANIFEST" --segment I --interval 1 --timeout 60 >/dev/null
check "(9d) 마지막 프레임이 allowed 면 크래시다" "$(limit_rows I '크래시')" "1"
check "(9d) 그 시도의 감독자 로그에 형상 경고가 정확히 한 줄" \
  "$(limit_suplog I | { grep -c '한도 형상 불완전 (' || true; })" "1"
check "(9d) 형상 경고는 원장에 없다" "$( { grep -c '한도 형상 불완전 (' "$LEDGER" || true; } )" "0"
export CC_CLAUDE_BIN="$STUB"

# ---------------------------------------------------------------------------
# (10) A RUN THAT DECLARES A DESIGN DOCUMENT, in each shape the key can take.
#
# Every manifest above says `(없음)`, so the recorder's document-hash branch
# had never run in any process context. It is reached only when the run names
# a document, and what it did there depended on the caller: inside the old
# blocking dispatch the recorder sat on the left of `|| rc=$?`, where bash
# ignores errexit for the whole function body; the detached supervisor calls
# it plainly under `set -euo pipefail`, so a bare assignment whose substitution
# failed under `pipefail` ended the supervisor before the `stage-result` row,
# the `cost` row and the cleanup. An absolute-path key — the contract's normal
# shape for a document outside the repository — made that deterministic at
# every termination, and a re-dispatch died at the same line.
#
# Only this suite drives the recorder across a process boundary; the gate suite
# calls it in-process, where the failure never surfaces. One run per shape,
# because the run id keys the ledger, the grant and the run directory.
# ---------------------------------------------------------------------------
assert_doc_run() {  # assert_doc_run <run-id> <document key> <want 문서 해시 rows> <label>
  local run="$1" key="$2" want_hash="$3" label="$4" rc klass left f
  mk_run "$run" "$key"
  seg G
  CC_STUB_SLEEP=0 dispatch G >/dev/null
  stage_over G
  g wait --manifest "$MANIFEST" --segment G --interval 1 --timeout 60 >/dev/null; rc=$?
  check "(10) $label — wait 이 스테이지 rc 0 으로 끝난다" "$rc" "0"
  check "(10) $label — stage-result 행이 정확히 하나" "$(rows_of G)" "1"
  klass=$( { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F '세그먼트=G ' || true; } \
           | sed -n 's/.*종단 부류=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | sed -n '1p')
  if [ -n "$klass" ] && [ "$klass" != "외부 종료" ]; then
    ok "(10) $label — 그 행은 감독자가 썼다 (종단 부류=$klass)"
  else
    bad "(10) $label — 그 행은 감독자가 썼다" "종단 부류='${klass:-없음}' — 정산이 쓴 행이거나 행이 없다"
  fi
  check "(10) $label — cost 행이 정확히 하나" \
    "$( { grep -cF '`cost`' "$LEDGER" || true; } )" "1"
  check "(10) $label — 문서 해시 행 수" \
    "$( { grep -cF '`문서 해시`' "$LEDGER" || true; } )" "$want_hash"
  check "(10) $label — 감독자 로그에 종단 줄이 있다" \
    "$( grep -q '스테이지 종단' "$RD/log/G#1.sup.log" 2>/dev/null && printf 'yes' || printf 'no')" "yes"
  left=""
  for f in pid start kind sup sup.start launch launch.taken window; do
    [ -e "$RD/G.$f" ] && left="$left G.$f"
  done
  check "(10) $label — 종단 뒤 세그먼트별 파일이 남지 않는다" "$left" ""
}

# (10a) Repo-relative key, document present.
printf '# design\n' > "$WT/docs/design.md"
assert_doc_run SUP2 'docs/design.md' 1 "저장소 상대 키"

# (10b) Absolute-path key, document present outside the repository — the
# shape that fired deterministically.
mkdir -p "$WORK/outside"
printf '# design\n' > "$WORK/outside/design.md"
assert_doc_run SUP3 "${WORK#/}/outside/design.md" 1 "절대 경로 키"

# (10c) Declared, but the file is not there — a document moved or removed
# during the run.
assert_doc_run SUP4 'docs/gone.md' 0 "선언됐으나 없는 문서"

# ---------------------------------------------------------------------------
# (11) THE WRAPPER OWNS THE COMPACTION WINDOW ONLY WHEN IT OWNS THE PROMPT.
#
# The gate hands the window to the wrapper as an option before `--`, and the
# wrapper puts it on the CLI argv itself. A caller that also puts `--autocompact`
# after `--` would let the CLI's last-wins rule replace the gate's value without
# a trace, so under `--instructions` the wrapper refuses it like the other
# reserved flags. Without `--instructions` the argv is the caller's own — the
# old driver path — and the flag must pass through untouched. Both arms are
# driven against a stub that records its argv, which no stub above does.
# ---------------------------------------------------------------------------
WRAP="$repo_root/plugins/cc-cmds/orchestrator/stage-wrapper.sh"
STUB_ARGV="$WORK/claude-stub-argv"
cat > "$STUB_ARGV" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CC_STUB_ARGV_OUT"
exit 0
STUBEOF
chmod +x "$STUB_ARGV"
printf '{}\n' > "$WORK/wrap-settings.json"
printf 'policy\n' > "$WORK/wrap-instructions.md"
mkdir -p "$WORK/wrap-plugin"

: > "$WORK/wrap-argv.out"
wrap_err=$(CC_CLAUDE_BIN="$STUB_ARGV" CC_STUB_ARGV_OUT="$WORK/wrap-argv.out" \
  bash "$WRAP" --settings "$WORK/wrap-settings.json" --plugin-dir "$WORK/wrap-plugin" \
    --session-id x --instructions "$WORK/wrap-instructions.md" \
    -- --autocompact 300000 -p x 2>&1 >/dev/null); wrap_rc=$?
check "(11) --instructions 아래에서 -- 뒤의 --autocompact 는 exit 2" "$wrap_rc" "2"
case "$wrap_err" in
  *"reserved flag after --: --autocompact"*) ok "(11) 그 거부는 예약 플래그 문면을 낸다" ;;
  *) bad "(11) 그 거부는 예약 플래그 문면을 낸다" "$wrap_err" ;;
esac
check "(11) 거부된 기동은 CLI 에 닿지 않는다" \
  "$(wc -c < "$WORK/wrap-argv.out" | tr -d '[:space:]')" "0"

: > "$WORK/wrap-argv.out"
CC_CLAUDE_BIN="$STUB_ARGV" CC_STUB_ARGV_OUT="$WORK/wrap-argv.out" \
  bash "$WRAP" --settings "$WORK/wrap-settings.json" --plugin-dir "$WORK/wrap-plugin" \
    --session-id x -- --autocompact 300000 -p x >/dev/null 2>&1; wrap_rc2=$?
check "(11) --instructions 없이는 같은 argv 가 exit 0" "$wrap_rc2" "0"
check "(11) 그 기동의 CLI argv 에 호출자의 --autocompact 가 남는다" \
  "$( { grep -cx -- '--autocompact' "$WORK/wrap-argv.out" || true; } )" "1"

# The gate's own form — the option before `--` — lands on the CLI argv once,
# directly after `--strict-mcp-config`, under `--instructions` too.
: > "$WORK/wrap-argv.out"
CC_CLAUDE_BIN="$STUB_ARGV" CC_STUB_ARGV_OUT="$WORK/wrap-argv.out" \
  bash "$WRAP" --settings "$WORK/wrap-settings.json" --plugin-dir "$WORK/wrap-plugin" \
    --session-id x --instructions "$WORK/wrap-instructions.md" --autocompact 300000 \
    -- -p x >/dev/null 2>&1; wrap_rc3=$?
check "(11) -- 앞의 --autocompact 옵션은 --instructions 아래에서도 exit 0" "$wrap_rc3" "0"
check "(11) 그 옵션은 CLI argv 에 --strict-mcp-config 바로 뒤에 한 번 실린다" \
  "$(tr '\n' ' ' < "$WORK/wrap-argv.out" | { grep -o -- '--strict-mcp-config --autocompact 300000 ' || true; } | { grep -c . || true; })" "1"

# The effort and model options land right after the window, in that order, and
# do not displace it.
: > "$WORK/wrap-argv.out"
CC_CLAUDE_BIN="$STUB_ARGV" CC_STUB_ARGV_OUT="$WORK/wrap-argv.out" \
  bash "$WRAP" --settings "$WORK/wrap-settings.json" --plugin-dir "$WORK/wrap-plugin" \
    --session-id x --instructions "$WORK/wrap-instructions.md" --autocompact 300000 \
    --effort high --model opus -- -p x >/dev/null 2>&1; wrap_rc4=$?
check "(11) --effort·--model 옵션도 --instructions 아래에서 exit 0" "$wrap_rc4" "0"
check "(11) 그 둘은 --autocompact 바로 뒤에 순서대로 한 번 실린다" \
  "$(tr '\n' ' ' < "$WORK/wrap-argv.out" | { grep -o -- '--strict-mcp-config --autocompact 300000 --effort high --model opus ' || true; } | { grep -c . || true; })" "1"

# The members file rides beside the other options: the subagent append names
# it and the main append keeps the lead file, with the window and the effort in
# their places.
printf 'members\n' > "$WORK/wrap-members.md"
: > "$WORK/wrap-argv.out"
CC_CLAUDE_BIN="$STUB_ARGV" CC_STUB_ARGV_OUT="$WORK/wrap-argv.out" \
  bash "$WRAP" --settings "$WORK/wrap-settings.json" --plugin-dir "$WORK/wrap-plugin" \
    --session-id x --instructions "$WORK/wrap-instructions.md" --member-instructions "$WORK/wrap-members.md" \
    --autocompact 300000 --effort high --model opus -- -p x >/dev/null 2>&1; wrap_rc5=$?
check "(11) --member-instructions 도 다른 옵션과 함께 exit 0" "$wrap_rc5" "0"
check "(11) 두 append 가 리드 파일과 팀원 파일로 갈린다" \
  "$(tr '\n' ' ' < "$WORK/wrap-argv.out" | { grep -o -- "--effort high --model opus --append-system-prompt-file $WORK/wrap-instructions.md --append-subagent-system-prompt-file $WORK/wrap-members.md " || true; } | { grep -c . || true; })" "1"

# ---------------------------------------------------------------------------
# (12) ROUTING ON — the same dispatch, in a run opened where an inventory exists.
#
# Everything above runs unrouted: no inventory was there when those runs opened,
# so they hold no routing record. This section plants an inventory before it
# opens a run, so that run's record says `1` and every dispatch below is routed.
# HOME, the inventory root and the lease table are all moved under the scratch
# directory: an inventory's account directories must sit under `$HOME/.claude-`,
# and a real one must not be routed to by a test. Each assertion names a file
# or row only a routed launch writes, so a run that silently stayed unrouted
# fails here instead of passing on the unrouted path.
# ---------------------------------------------------------------------------

# The unrouted refusal first: a token carrying routing lines was written by a
# dispatch half that disagrees with this run's record.
seg C3
printf '1\n' > "$RD/C3.attempt"
printf 'n0\n\n\nB:C3#1\n-\n-\n/x\n' > "$RD/C3.launch"
g supervise-stage --manifest "$MANIFEST" --target repo --segment C3 --nonce n0 \
  -- review -p x >/dev/null; rc_c3r=$?
check "(12) 라우팅되지 않은 런의 감독자는 라우팅 줄을 실은 토큰을 exit 3 으로 거부한다" "$rc_c3r" "3"
check "(12) 그 거부는 행을 쓰지 않고 아무것도 띄우지 않는다" \
  "$(rows_of C3)/$( [ -e "$RD/C3.pid" ] && printf 'yes' || printf 'no')" "0/no"
seg C4
printf '1\n' > "$RD/C4.attempt"
printf 'n4\n\n\nwait\nB:C4#1\nfirst\n-\n' > "$RD/C4.launch"
g supervise-stage --manifest "$MANIFEST" --target repo --segment C4 --nonce n4 \
  -- review -p x >/dev/null; rc_c4r=$?
check "(12) 라우팅되지 않은 런의 감독자는 대기 토큰도 exit 3 으로 거부한다" "$rc_c4r" "3"
check "(12) 그 거부도 행을 쓰지 않고 아무것도 띄우지 않는다" \
  "$(rows_of C4)/$( [ -e "$RD/C4.pid" ] && printf 'yes' || printf 'no')" "0/no"

ORCH="$repo_root/plugins/cc-cmds/orchestrator"
R12_HOME_SAVE="$HOME"
export HOME="$WORK/home12"
unset XDG_CONFIG_HOME CLAUDE_CONFIG_DIR
export RUN_PACE_ROOT="$WORK/pace12"
R12_CFG="$HOME/.claude-r12"
mkdir -p "$R12_CFG" "$HOME/.config/cc-lane" "$RUN_PACE_ROOT"
r12_inv() {  # r12_inv <enabled|disabled> <file>
  jq -cn --arg d "$R12_CFG" --arg u "$1" \
    '{schema: "cc-lane-accounts v1", accounts: [{id: "r12a", config_dir: $d, label: "r12a",
      interactive_reserved: false, unattended: $u, added_at: 0}]}' > "$2"
  chmod 600 "$2"
}
r12_inv enabled "$HOME/.config/cc-lane/accounts.json"

# A stub that also records the directory it was launched under. CC_STUB_HOLD
# works as in the first stub.
STUB_CFG="$WORK/claude-stub-cfg"
cat > "$STUB_CFG" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "${CLAUDE_CONFIG_DIR-unset}" > "${CC_STUB_CFG_OUT:-/dev/null}"
if [ -n "${CC_STUB_HOLD:-}" ]; then
  h=$CC_STUB_HOLD
  ( while [ ! -e "$h" ] && [ -d "${h%/*}" ] \
      && { [ -z "${WAIT_FIXTURE_OWNER:-}" ] || kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; }; do
      sleep 0.1
    done ) &
else
  sleep "${CC_STUB_SLEEP:-3}" &
fi
sp=$!
trap 'kill "$sp" 2>/dev/null; exit 143' TERM
wait "$sp"
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-session"}'
exit 0
STUBEOF
chmod +x "$STUB_CFG"

# A stub whose stream carries what a cost sample is made of: timestamps around
# the run and a result line with `duration_ms`. The stubs above write neither,
# so their attempts leave no sample. CC_STUB_HOLD works as in the first stub.
STUB_COST="$WORK/claude-stub-cost"
cat > "$STUB_COST" <<'STUBEOF'
#!/usr/bin/env bash
printf '{"type":"system","subtype":"init","claude_code_version":"9.9.9","timestamp":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [ -n "${CC_STUB_HOLD:-}" ]; then
  h=$CC_STUB_HOLD
  while [ ! -e "$h" ] && [ -d "${h%/*}" ] \
    && { [ -z "${WAIT_FIXTURE_OWNER:-}" ] || kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; }; do
    sleep 0.1
  done
else
  sleep "${CC_STUB_SLEEP:-1}"
fi
printf '{"type":"assistant","timestamp":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"duration_ms":1000,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-session"}'
exit 0
STUBEOF
chmod +x "$STUB_COST"
costs_n() {  # lines in the shared cost-sample store, 0 when there is none
  if [ -f "$RUN_PACE_ROOT/costs/samples.jsonl" ]; then
    wc -l < "$RUN_PACE_ROOT/costs/samples.jsonl" | tr -d '[:space:]'
  else
    printf '0'
  fi
}
costs_of() {  # costs_of <lineage> — that lineage's sample lines
  [ -f "$RUN_PACE_ROOT/costs/samples.jsonl" ] || { printf '0'; return 0; }
  jq -s --arg l "$1" '[.[] | select(.lineage == $l)] | length' "$RUN_PACE_ROOT/costs/samples.jsonl"
}
sup_done() {  # sup_done <segment> — until the supervisor's last line is in its log
  # `wait` returns once the segment records are gone, and the sample and the
  # recorder's warning are written after that.
  wait_until grep -qF "스테이지 종단 — $1#1 " "$RD/log/$1#1.sup.log" 2>/dev/null || true
}

mk_run SUPR '(없음)'
check "(12) 인벤토리가 있을 때 연 런은 라우팅 기록 1 을 남긴다" "$(cat "$RD/routing-guard" 2>/dev/null)" "1"
check "(12) 런의 인벤토리 스냅숏이 픽스처 인벤토리다" \
  "$(jq -r '.accounts[0].id' "$RD/inventory.json" 2>/dev/null)" "r12a"

r12_lease() {  # r12_lease <lineage> — the live lease's account, or nothing
  ( . "$ORCH/liveness.sh"; . "$ORCH/route.sh"
    route_lease_of "$RUN_PACE_ROOT/leases" SUPR "$1" 2>/dev/null ) | { jq -r '.account // empty' 2>/dev/null || true; }
}

# A GRANT on an account: the token carries seven lines, the supervisor writes a
# four-line window and hands the grant's directory to the wrapper, the lease is
# live while the stage runs and gone once its row is down, and the row's
# account is the token's.
seg E
# The stub holds until it is released below, so the checks of a running stage
# do not race its end.
CC_CLAUDE_BIN="$STUB_CFG" CC_STUB_CFG_OUT="$WORK/r12-cfg-E" CC_STUB_HOLD="$WORK/hold-E" dispatch E >/dev/null; rc_e=$?
check "(12) 계정 부여 파견이 성공으로 반환한다" "$rc_e" "0"
wait_file "$RD/E.pid" || true
check "(12) 토큰이 일곱 줄이다" "$(wc -l < "$RD/E.launch.taken" 2>/dev/null | tr -d '[:space:]')" "7"
check "(12) 토큰 넷째·여섯째·일곱째 줄이 계보·계정·디렉터리다" \
  "$(sed -n '4p' "$RD/E.launch.taken" 2>/dev/null)|$(sed -n '6p' "$RD/E.launch.taken" 2>/dev/null)|$(sed -n '7p' "$RD/E.launch.taken" 2>/dev/null)" \
  "B:E#1|r12a|$R12_CFG"
check "(12) 토큰 다섯째 줄은 임대 난스다 (- 가 아니다)" \
  "$( [ -n "$(sed -n '5p' "$RD/E.launch.taken" 2>/dev/null)" ] && [ "$(sed -n '5p' "$RD/E.launch.taken")" != "-" ] && printf yes || printf no)" "yes"
check "(12) 감독자가 발사 전에 네 줄 창 기록을 쓰고 넷째 줄이 계정이다" \
  "$(wc -l < "$RD/E.window" 2>/dev/null | tr -d '[:space:]')/$(sed -n '4p' "$RD/E.window" 2>/dev/null)" "4/r12a"
check "(12) 스테이지가 도는 동안 계보의 임대가 살아 있다" "$(r12_lease 'B:E#1')" "r12a"
: > "$WORK/hold-E"
stage_over E
g wait --manifest "$MANIFEST" --segment E --interval 1 --timeout 60 >/dev/null; rc_ew=$?
check "(12) 그 스테이지가 끝까지 돈다" "$rc_ew" "0"
check "(12) 래퍼가 부여된 디렉터리 아래에서 CLI 를 띄웠다" "$(cat "$WORK/r12-cfg-E" 2>/dev/null)" "$R12_CFG"
row_e=$( { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F '세그먼트=E ' || true; } | tail -1)
case "$row_e" in
  *"| 계정=r12a |"*|*"| 계정=r12a") ok "(12) 종단 행의 계정= 이 토큰 여섯째 줄이다" ;;
  *) bad "(12) 종단 행의 계정= 이 토큰 여섯째 줄이다" "$row_e" ;;
esac
lease_e=$( { grep -F '`stage-lease`' "$LEDGER" || true; } | tail -1)
case "$lease_e" in
  *"| 파견 id=B:E#1 | 계보=B:E#1 | 계정=r12a | 레인=~/.claude-r12 | "*"| 근거=first | "*) ok "(12) 파견 반쪽이 계보를 파견 id 로 한 stage-lease 행을 쓴다" ;;
  *) bad "(12) stage-lease 행" "$lease_e" ;;
esac
check "(12) 행이 쓰인 뒤 임대가 반납된다" "$(r12_lease 'B:E#1')" ""
case "$row_e" in
  *"| 실행 버전=1 |"*) ok "(12) 계보·파견 id 의 시도 번호와 종단 행의 실행 버전이 같다" ;;
  *) bad "(12) 종단 행의 실행 버전" "$row_e" ;;
esac
sup_done E
check "(12) 타임스탬프 없는 스트림의 시도는 비용 표본을 남기지 않는다" "$(costs_n)" "0"

# THE COST SAMPLE. A routed attempt on an account leaves one line in the shared
# store once its records are gone, keyed by the lineage the token carried.
seg K
CC_CLAUDE_BIN="$STUB_COST" CC_STUB_HOLD="$WORK/hold-K" dispatch K >/dev/null
: > "$WORK/hold-K"
stage_over K
g wait --manifest "$MANIFEST" --segment K --interval 1 --timeout 60 >/dev/null
sup_done K
check "(12) 라우팅된 시도는 비용 표본 한 줄을 남긴다" "$(costs_n)/$(costs_of 'B:K#1')" "1/1"
check "(12) 그 표본의 부류·계정·런은 그 시도의 것이다" \
  "$(jq -sr '[.[] | select(.lineage == "B:K#1")][0] | "\(.kind) \(.account) \(.run_id)"' "$RUN_PACE_ROOT/costs/samples.jsonl" 2>/dev/null)" \
  "review r12a SUPR"

# The sample does not wait on the recorder: a recorder that returns non-zero
# keeps the lease to the run's end, and the attempt still used the account. A
# gate whose recorder returns 1 after doing its work stands in for it; the
# supervisor's warning line is what shows that recorder ran. The run is pinned,
# and every gate call of a pinned run hops into the run's own copy, so the
# stand-in replaces that copy's `gate.sh` for this one dispatch — a gate outside
# the run directory would be hopped past. Swapped and restored by `mv`, so a
# process still reading the file keeps the bytes it opened. A copy whose load
# set matches its record reads the set and not its own `gate.sh`, so the set's
# `id` is moved aside for as long as the file is swapped; only the `id`, so a
# process already running from the set still finds its function files.
PINNED_GATE="$RD/plugin/cc-cmds/orchestrator/gate.sh"
PINNED_SET_ID="$RD/plugin/cc-cmds/orchestrator/load-set.d/id"
PINNED_SET_ID_WAS=$(cat "$PINNED_SET_ID" 2>/dev/null || true)
set_aside() {  # set_aside — the pinned copy reads its sources; nothing to do on a copy with no set
  if [ -f "$PINNED_SET_ID" ]; then mv "$PINNED_SET_ID" "$WORK/pinned-set-id"; fi
}
set_back() {  # set_back — the pinned copy reads its set again
  if [ -f "$WORK/pinned-set-id" ]; then mv "$WORK/pinned-set-id" "$PINNED_SET_ID"; fi
}
check "(12) 런이 고정 사본을 들고 있다" "$( [ -f "$PINNED_GATE" ] && printf yes || printf no)" "yes"
cp -p "$PINNED_GATE" "$WORK/pinned-gate.sh"
awk '/^gate_record_stage_outcome\(\) \{/ { inrec = 1 } inrec && /^}$/ { print "  return 1"; inrec = 0 } { print }' \
  "$WORK/pinned-gate.sh" > "$WORK/recfail-gate.sh"
check "(12) 사본의 기록기는 1 을 돌려준다" \
  "$(awk '/^gate_record_stage_outcome\(\) \{/ { f = 1 } f && /^}$/ { print prev; exit } { prev = $0 }' "$WORK/recfail-gate.sh")" "  return 1"
seg L
set_aside
mv "$WORK/recfail-gate.sh" "$PINNED_GATE"
check "(12) 바꿔 끼운 동안 사본에 적재 세트의 id 가 없다" "$( [ -e "$PINNED_SET_ID" ] && printf yes || printf no)" "no"
CC_CLAUDE_BIN="$STUB_COST" CC_STUB_HOLD="$WORK/hold-L" dispatch L >/dev/null
: > "$WORK/hold-L"
stage_over L
g wait --manifest "$MANIFEST" --segment L --interval 1 --timeout 60 >/dev/null
sup_done L
cp -p "$WORK/pinned-gate.sh" "$WORK/pinned-gate.back"
mv "$WORK/pinned-gate.back" "$PINNED_GATE"
set_back
check "(12) 고정 사본이 원래 바이트로 돌아왔다" \
  "$(cmp -s "$PINNED_GATE" "$WORK/pinned-gate.sh" && printf yes || printf no)" "yes"
check "(12) 적재 세트의 id 가 원래 값으로 돌아왔다" "$(cat "$PINNED_SET_ID" 2>/dev/null || true)" "$PINNED_SET_ID_WAS"
if grep -qF 'the stage result recorder ended non-zero (L#1 rc=1)' "$RD/log/L#1.sup.log" 2>/dev/null; then
  ok "(12) 그 시도의 감독자가 기록기 실패를 적는다"
else
  bad "(12) 그 시도의 감독자가 기록기 실패를 적는다" "감독자 로그: $(tail -5 "$RD/log/L#1.sup.log" 2>/dev/null | tr '\n' ' ')"
fi
check "(12) 기록기가 실패해도 비용 표본 한 줄을 남긴다" "$(costs_n)/$(costs_of 'B:L#1')" "2/1"

# An account the ledger would not take as one leaves no sample: a seat grant's
# `-` and an unknown account's `(미상)`.
cost_seat() {  # cost_seat <segment> <account> — a hand-written routed token, run to its end
  seg "$1"
  printf '1\n' > "$RD/$1.attempt"
  printf 'n%s\n\n\nB:%s#1\n-\n%s\n%s\n' "$1" "$1" "$2" "$R12_CFG" > "$RD/$1.launch"
  # The supervisor runs in this shell's foreground, so the stub is released
  # before it is launched.
  : > "$WORK/hold-$1"
  CC_CLAUDE_BIN="$STUB_COST" CC_STUB_HOLD="$WORK/hold-$1" g supervise-stage --manifest "$MANIFEST" --target repo --segment "$1" --nonce "n$1" \
    -- review -p x >/dev/null
}
cost_seat M -
check "(12) 계정 - 인 시도도 종단 행을 쓴다" "$(rows_of M)" "1"
check "(12) 계정 - 인 시도는 비용 표본을 남기지 않는다" "$(costs_n)" "2"
cost_seat N '(미상)'
check "(12) 계정 (미상) 인 시도도 종단 행을 쓴다" "$(rows_of N)" "1"
check "(12) 계정 (미상) 인 시도는 비용 표본을 남기지 않는다" "$(costs_n)" "2"

# THE ANSWER CARD. A dispatch that carried a halt answer leaves its card under
# the attempt's name before the token; the supervisor names it to the stage in
# CC_PIPELINE_HALT_ANSWER and the attempt's row carries the answer's line. An
# attempt with no card gets no variable and no field.
STUB_HA="$WORK/claude-stub-ha"
cat > "$STUB_HA" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s|%s\n' "${CC_PIPELINE_HALT_ANSWER-unset}" "${CLAUDE_CONFIG_DIR-unset}" > "${CC_STUB_HA_OUT:-/dev/null}"
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-session"}'
exit 0
STUBEOF
chmod +x "$STUB_HA"
ha_seat() {  # ha_seat <segment> <card line or ""> — a hand-written routed token, run to its end
  seg "$1"
  printf '1\n' > "$RD/$1.attempt"
  if [ -n "$2" ]; then
    mkdir -p "$RD/halt-answer" && chmod 700 "$RD/halt-answer"
    printf '<!-- cc-halt-answer v1; stage=%s#1 -->\n**중단 답 줄**: %s\n<!-- /cc-halt-answer v1 -->\n' "$1" "$2" \
      > "$RD/halt-answer/$1#1.md"
  fi
  printf 'n%s\n\n\nB:%s#1\n-\n-\n%s\n' "$1" "$1" "$R12_CFG" > "$RD/$1.launch"
  CC_CLAUDE_BIN="$STUB_HA" CC_STUB_HA_OUT="$WORK/ha-$1" g supervise-stage --manifest "$MANIFEST" --target repo \
    --segment "$1" --nonce "n$1" -- review -p x >/dev/null
}
# The run's pinned copy is taken from whatever tree the pin resolves to, which
# need not be this checkout, so for these two dispatches the copy's gate and
# driver are this checkout's — swapped and restored by `mv`, with the set's `id`
# aside, as above.
cp -p "$PINNED_GATE" "$WORK/ha-pinned-gate.sh"
cp -p "$RD/plugin/cc-cmds/orchestrator/run.sh" "$WORK/ha-pinned-run.sh"
set_aside
cp -p "$GATE" "$WORK/ha-gate.sh" && mv "$WORK/ha-gate.sh" "$PINNED_GATE"
cp -p "$ORCH/run.sh" "$WORK/ha-run.sh" && mv "$WORK/ha-run.sh" "$RD/plugin/cc-cmds/orchestrator/run.sh"
check "(12) 답 카드 시험 동안 사본에 적재 세트의 id 가 없다" "$( [ -e "$PINNED_SET_ID" ] && printf yes || printf no)" "no"
ha_seat HA 7
check "(12) 카드를 받은 시도의 스테이지 환경이 카드 경로와 부여된 디렉터리를 싣는다" \
  "$(cat "$WORK/ha-HA" 2>/dev/null)" "$RD/halt-answer/HA#1.md|$R12_CFG"
case "$( { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F '세그먼트=HA ' || true; } | tail -1)" in
  *"| 답 운반=7 |"*|*"| 답 운반=7") ok "(12) 그 시도의 종단 행이 답 운반=7 을 싣는다" ;;
  *) bad "(12) 답 운반 종단 행" "$(grep -F '세그먼트=HA ' "$LEDGER" | tail -1)" ;;
esac
ha_seat HB ""
check "(12) 카드 없는 시도의 환경에는 변수가 없다" "$(cut -d'|' -f1 "$WORK/ha-HB" 2>/dev/null)" "unset"
check "(12) 카드 없는 시도의 종단 행에는 답 운반이 없다" \
  "$( { grep -F '세그먼트=HB ' "$LEDGER" || true; } | { grep -F '`stage-result`' || true; } | { grep -c '답 운반=' || true; })" "0"

# A STOP THAT WAITS FOR A PERSON. An attempt that ends `의도된 park` on its own
# record offering options carries that record's run-directory-relative path in
# `답 대기 기록`; a record with no option, and a refutation stop whose route the
# design document carries, leave the field off.
STUB_HOLD="$WORK/claude-stub-hold"
cat > "$STUB_HOLD" <<'STUBEOF'
#!/usr/bin/env bash
mkdir -p "$(dirname "$CC_STUB_HOLD_REC")"
{
  printf '<!-- cc-pipeline-halt v1; writer=review-unattended; reader=orchestrator; stage=%s; run=x -->\n' "${CC_STUB_HOLD_REC##*/}"
  printf '**중단 시각**: 2026-11-18T00:00:00Z\n**스킬**: review-unattended\n**스텝**: %s\n' "$CC_STUB_HOLD_STEP"
  printf '**분류**: gate-unanswerable\n**질문 문면**: 픽스처의 질문\n'
  if [ -n "$CC_STUB_HOLD_OPTS" ]; then
    printf '**선택지**:\n- `가` — 하나를 고른다\n- `나` — 다른 하나를 고른다\n'
  else
    printf '**선택지**: (없음)\n'
  fi
  printf '**하네스 오류**: (없음)\n**재호출 명령**: (없음)\n**후속**: 보류 큐\n<!-- /cc-pipeline-halt v1 -->\n'
} > "$CC_STUB_HOLD_REC"
if [ -n "${CC_STUB_HOLD_KILLED:-}" ]; then
  # Killed in its last turn: the session's first frame, and no result line.
  printf '%s\n' "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"$CC_STUB_HOLD_KILLED\"}"
  exit 143
fi
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.01,"num_turns":1,"session_id":"stub-session"}'
exit 0
STUBEOF
chmod +x "$STUB_HOLD"
hold_seat() {  # hold_seat <segment> <스텝> <선택지 있음: 1 | ""> [<죽은 시도의 첫 프레임 세션 id>] — a hand-written routed token, run to its end
  seg "$1"
  printf '1\n' > "$RD/$1.attempt"
  printf 'n%s\n\n\nB:%s#1\n-\n-\n%s\n' "$1" "$1" "$R12_CFG" > "$RD/$1.launch"
  CC_CLAUDE_BIN="$STUB_HOLD" CC_STUB_HOLD_REC="$RD/halt/$1#1.md" CC_STUB_HOLD_STEP="$2" CC_STUB_HOLD_OPTS="$3" \
    CC_STUB_HOLD_KILLED="${4:-}" g supervise-stage --manifest "$MANIFEST" --target repo --segment "$1" --nonce "n$1" -- review -p x >/dev/null
}
hold_row() {  # hold_row <segment> — that segment's last stage-result row
  { grep -F '`stage-result`' "$LEDGER" || true; } | { grep -F "세그먼트=$1 " || true; } | tail -1
}
hold_seat HC 'Step 2 — 픽스처의 정지' 1
case "$(hold_row HC)" in
  *"| 종단 부류=의도된 park |"*"| 답 대기 기록=halt/HC#1.md"*) ok "(12) 선택지를 담은 정지로 끝난 시도의 종단 행이 답 대기 기록을 싣는다" ;;
  *) bad "(12) 답 대기 기록 종단 행" "$(hold_row HC)" ;;
esac
hold_seat HD 'Step 2 — 픽스처의 정지' ""
check "(12) 선택지 없는 정지로 끝난 시도의 종단 행에는 답 대기 기록이 없다" \
  "$(hold_row HD | grep -c '종단 부류=의도된 park' || true)/$(hold_row HD | grep -c '답 대기 기록=' || true)" "1/0"
hold_seat HE 'Step 3 구현 결함 반증 — 픽스처' 1
check "(12) 반증 정지로 끝난 시도의 종단 행에는 답 대기 기록이 없다" \
  "$(hold_row HE | grep -c '종단 부류=의도된 park' || true)/$(hold_row HE | grep -c '답 대기 기록=' || true)" "1/0"
# A STOP KILLED IN ITS LAST TURN. The attempt wrote a complete record offering
# options, then died with no result line and a nonzero exit code. The complete
# record decides the class whatever the exit code, so the row reads `의도된
# park` and names the record in `답 대기 기록`; the session its stream's first
# frame names goes on the row, so an answer to that record has a session to
# re-attach. A first frame whose id is not a session id's shape stays `미상`.
hold_seat HF 'Step 2 — 픽스처의 정지' 1 0f1e2d3c-4b5a-4968-8776-a5b4c3d2e1f0
case "$(hold_row HF)" in
  *"| 세션 id=0f1e2d3c-4b5a-4968-8776-a5b4c3d2e1f0 |"*"| 종단 부류=의도된 park |"*"| 답 대기 기록=halt/HF#1.md"*) ok "(12) 결과 줄 없이 죽은 시도의 종단 행이 의도된 park 로 스트림 첫 프레임의 세션 id 와 답 대기 기록을 싣는다" ;;
  *) bad "(12) 결과 줄 없이 죽은 시도의 세션 id·부류" "$(hold_row HF)" ;;
esac
hold_seat HG 'Step 2 — 픽스처의 정지' 1 'stub-session --settings /x'
check "(12) 첫 프레임의 세션 id 가 모양에 맞지 않으면 종단 행은 세션 id=미상 이다" \
  "$(hold_row HG | grep -c '종단 부류=의도된 park' || true)/$(hold_row HG | grep -c '| 세션 id=미상 |' || true)" "1/1"
mv "$WORK/ha-pinned-gate.sh" "$PINNED_GATE"
mv "$WORK/ha-pinned-run.sh" "$RD/plugin/cc-cmds/orchestrator/run.sh"
set_back
check "(12) 답 카드 시험 뒤 고정 사본이 원래 바이트로 돌아왔다" \
  "$(cmp -s "$PINNED_GATE" "$WORK/pinned-gate.sh" && printf yes || printf no)" "yes"
check "(12) 답 카드 시험 뒤 적재 세트의 id 가 원래 값으로 돌아왔다" "$(cat "$PINNED_SET_ID" 2>/dev/null || true)" "$PINNED_SET_ID_WAS"

# The routing record is compared with the baseline before anything else: a
# record that is neither absent nor `1` beside a regular baseline is a pair no
# entry writes, and the dispatch stops with the routing exit code and an
# act-scope row, before the pin. The record is replaced rather than removed —
# with no record the run is simply unrouted, which is a launch, not a stop.
rm -f "$RD/routing-guard"; printf '0\n' > "$RD/routing-guard"
seg F
dispatch F >/dev/null; rc_f=$?
check "(12) 라우팅 기록이 스냅숏과 어긋나면 exit 16 이다" "$rc_f" "16"
row_f=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '세그먼트=F ' || true; } | tail -1)
case "$row_f" in
  *"스코프=act"*"사유=라우터 판정"*"라우팅 가드 어긋남 — 런 기록 0, 스냅숏 정규 파일"*) ok "(12) 그 정지가 가드 어긋남을 실은 blocked 행을 남긴다" ;;
  *) bad "(12) 가드 어긋남 행" "$row_f" ;;
esac
check "(12) 가드 어긋남은 시도 핀도 토큰도 남기지 않는다" \
  "$( [ -e "$RD/F.attempt" ] && printf pin || printf -- -)$( [ -e "$RD/F.launch" ] && printf tok || printf -- -)" "--"
printf '1\n' > "$RD/routing-guard"

# A PARK — no enabled account — is the same stop with the router's reason.
rm -f "$RD/inventory.json"
r12_inv disabled "$RD/inventory.json"
seg G
dispatch G >/dev/null; rc_g=$?
check "(12) 라우터 PARK 는 exit 16 이다" "$rc_g" "16"
row_g=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '세그먼트=G ' || true; } | tail -1)
case "$row_g" in
  *"사유=라우터 판정"*"PARK no-enabled-account"*) ok "(12) PARK 정지가 라우터의 사유를 실은 blocked 행을 남긴다" ;;
  *) bad "(12) PARK 행" "$row_g" ;;
esac
check "(12) PARK 는 시도 핀도 토큰도 남기지 않는다" \
  "$( [ -e "$RD/G.attempt" ] && printf pin || printf -- -)$( [ -e "$RD/G.launch" ] && printf tok || printf -- -)" "--"
rm -f "$RD/inventory.json"
r12_inv enabled "$RD/inventory.json"

# The supervisor holds the lease itself before it launches anything, and a
# lease it cannot hold is no launch.
seg H
printf '1\n' > "$RD/H.attempt"
printf 'nh\n\n\nB:H#1\nno-such-nonce\nr12a\n%s\n' "$R12_CFG" > "$RD/H.launch"
g supervise-stage --manifest "$MANIFEST" --target repo --segment H --nonce nh \
  -- review -p x >/dev/null; rc_h=$?
check "(12) 잡을 수 없는 임대 난스의 토큰은 exit 3 이다" "$rc_h" "3"
check "(12) 그 거부는 행을 쓰지 않고 아무것도 띄우지 않는다" \
  "$(rows_of H)/$( [ -e "$RD/H.pid" ] && printf 'yes' || printf 'no')" "0/no"
seg H2
printf '1\n' > "$RD/H2.attempt"
printf 'nh2\n\n\n' > "$RD/H2.launch"
g supervise-stage --manifest "$MANIFEST" --target repo --segment H2 --nonce nh2 \
  -- review -p x >/dev/null; rc_h2=$?
check "(12) 라우팅된 런의 감독자는 라우팅 줄이 없는 토큰을 exit 3 으로 거부한다" "$rc_h2" "3"
check "(12) 그 거부도 행을 쓰지 않는다" "$(rows_of H2)" "0"

# No inventory on the host when the run opens: the run holds no routing record,
# so it is unrouted — the token has its three lines, no router is asked and no
# `stage-lease` row is written. A fresh run, because the inventory baseline and
# the record are taken once when a run opens.
rm -f "$HOME/.config/cc-lane/accounts.json"
mk_run SUPN '(없음)'
check "(12) 인벤토리 없이 연 런의 기준은 부재 표지다" "$( [ -L "$RD/inventory.json" ] && printf absent || printf other)" "absent"
check "(12) 인벤토리 없이 연 런에는 라우팅 기록이 없다" "$( [ -e "$RD/routing-guard" ] && printf yes || printf no)" "no"
seg I
CC_CLAUDE_BIN="$STUB_COST" CC_STUB_HOLD="$WORK/hold-I" dispatch I >/dev/null; rc_i=$?
check "(12) 인벤토리 없이 연 런의 파견이 성공으로 반환한다" "$rc_i" "0"
wait_file "$RD/I.pid" || true
check "(12) 그 토큰은 라우팅 줄 없는 세 줄이다" "$(wc -l < "$RD/I.launch.taken" 2>/dev/null | tr -d '[:space:]')" "3"
: > "$WORK/hold-I"
stage_over I
g wait --manifest "$MANIFEST" --segment I --interval 1 --timeout 60 >/dev/null; rc_iw=$?
check "(12) 라우팅 없이 뜬 스테이지가 끝까지 돈다" "$rc_iw" "0"
check "(12) 라우팅되지 않은 파견은 임대 표에 아무것도 남기지 않는다" \
  "$(find "$RUN_PACE_ROOT/leases" -type f -path '*SUPN*' 2>/dev/null | wc -l | tr -d '[:space:]')" "0"
check "(12) 라우팅되지 않은 파견은 stage-lease 행을 쓰지 않는다" \
  "$( { grep -cF '`stage-lease`' "$LEDGER" || true; } )" "0"
sup_done I
check "(12) 라우팅되지 않은 시도는 비용 표본을 남기지 않는다" "$(costs_n)" "2"

export HOME="$R12_HOME_SAVE" XDG_CONFIG_HOME="$WORK/config"; unset RUN_PACE_ROOT

printf '\ntest-stage-supervisor: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = "0" ]
