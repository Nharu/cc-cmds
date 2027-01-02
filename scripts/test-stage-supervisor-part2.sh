#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The detached stage supervisor, second file — the routed wait and the one
# dispatch per key.
#
# This file holds sections (13) and (14) of the supervisor suite; sections (1)
# to (12) are in `scripts/test-stage-supervisor.sh`. The two files run apart, so
# each carries its own fixture: the head and preparation below are the first
# file's, cut to what (13) and (14) use. Both sections run on a routed run whose
# HOME, inventory root and lease table sit under this file's scratch directory,
# set up the way the first file's (12) sets them up.
#
# Usage: bash scripts/test-stage-supervisor-part2.sh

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
# The compaction-window kill switch, and the effort and model switches, would
# make every launch argv below a property of the caller's shell rather than of
# the gate.
unset CC_ORCH_STAGE_AUTOCOMPACT CC_ORCH_STAGE_EFFORT CC_ORCH_STAGE_MODEL

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
GATE="$repo_root/plugins/cc-cmds/orchestrator/gate.sh"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-stage-supervisor.XXXXXX")
export XDG_STATE_HOME="$WORK/state"
# A run opened where an account inventory exists is routed, so the config root
# the inventory is read under is moved off the host's. The routing setup below
# then moves HOME too and plants an inventory of its own there.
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
wait_file() {  # wait_file <path> — until the file exists, or the shared ceiling
  wait_until [ -e "$1" ]
}
sup_gone() { [ "$(alive "${1:-}")" = "dead" ]; }  # sup_gone <pid> — empty or gone

# ---------------------------------------------------------------------------
# Routing setup — the same as the first file's (12). HOME, the inventory root
# and the lease table are all moved under the scratch directory: an inventory's
# account directories must sit under `$HOME/.claude-`, and a real one must not
# be routed to by a test. (13) plants the inventory before its first run opens.
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# (13) WAIT — the dispatch half returns at once and a supervisor waits.
#
# The router is the real one. Usage is absent, so the account's group is held to
# one stage at a time, and a wait entry of another run whose holder this suite
# keeps alive fills that place: the dispatch is answered WAIT with no release
# time. The watcher's threshold record is planted with a live writer so a chunk
# is one second. Ending the blocker's holder frees the place.
# ---------------------------------------------------------------------------
r12_inv enabled "$HOME/.config/cc-lane/accounts.json"
w13_stall() {  # w13_stall — a live threshold record of 2 seconds in this run
  local fp
  fp=$( . "$ORCH/liveness.sh"; cc_proc_fingerprint "$W13_WRITER" )
  printf '2\n%s\n%s\n' "$W13_WRITER" "$fp" > "$RD/watch.stall"
}
w13_block() {  # w13_block <holder pid> — another run's wait entry on the account
  bash "$ORCH/route.sh" lease-wait-put --table "$RUN_PACE_ROOT/leases" --now "$(date +%s)" \
    --run-id OTHER --lineage B:X#1 --account r12a --config-dir "$R12_CFG" --holder "$1" >/dev/null
}
waits_of() { { grep -F '`stage-wait`' "$LEDGER" || true; } | { grep -cF "계보=$1 " || true; }; }
wait_holder >/dev/null 2>&1 & W13_WRITER=$!; KILL_LIST="$KILL_LIST $W13_WRITER"
wait_holder >/dev/null 2>&1 & W13_BLOCK=$!; KILL_LIST="$KILL_LIST $W13_BLOCK"
w13_waits_two() { [ "$(waits_of "$1")" -ge 2 ]; }  # w13_waits_two <lineage>
# The two expected durations the deadlines below are built on are read-only
# constants of the driver, so one sourcing serves every deadline of the section.
W13_EXP=$(CC_ORCH_SOURCE_ONLY=1; . "$ORCH/run.sh"; printf '%s %s' "$EXPECTED_DURATION_REVIEW_S" "$EXPECTED_DURATION_DESIGN_S")
W13_EXP_REVIEW=${W13_EXP%% *}; W13_EXP_DESIGN=${W13_EXP##* }

mk_run SUPW '(없음)'
w13_stall
w13_block "$W13_BLOCK"
seg W
CC_CLAUDE_BIN="$STUB_CFG" CC_STUB_CFG_OUT="$WORK/r13-cfg-W" CC_STUB_HOLD="$WORK/hold-W" dispatch W >/dev/null; rc_w=$?
check "(13) WAIT 파견은 정지가 아니라 0 으로 반환한다" "$rc_w" "0"
check "(13) 반환 시점에 첫 stage-wait 행이 이미 있다" "$(waits_of 'B:W#1')" "1"
check "(13) 반환 시점에 대기 표지가 있고 기록자는 게이트다" "$(sed -n 's/^기록자=//p' "$RD/W.waiting" 2>/dev/null)" "게이트"
check "(13) 표지의 보유자가 감독자다" \
  "$(sed -n 's/^보유자=//p' "$RD/W.waiting" 2>/dev/null)" "$( { cat "$RD/W.sup" 2>/dev/null || true; } | tr -d '[:space:]')"
check "(13) 대기 토큰의 넷째 줄은 wait 다" "$(sed -n '4p' "$RD/W.launch" "$RD/W.launch.taken" 2>/dev/null)" "wait"
check "(13) 시도 핀이 파견 시점에 쓰였다" "$( { cat "$RD/W.attempt" 2>/dev/null || true; } | tr -d '[:space:]')" "1"
wait_until w13_waits_two 'B:W#1' || true
check "(13) 감독자가 다음 덩어리에서 심장박동 행을 하나 더 쓴다" "$(waits_of 'B:W#1')" "2"
check "(13) 대기 중에는 스테이지가 뜨지 않았다" "$( [ -e "$RD/W.pid" ] && printf yes || printf no)" "no"
kill -TERM "$W13_BLOCK" 2>/dev/null; wait "$W13_BLOCK" 2>/dev/null || true
wait_file "$RD/W.pid" || true
check "(13) 막던 대기자가 사라지면 감독자가 부여를 받아 스폰한다" "$( [ -e "$RD/W.pid" ] && printf yes || printf no)" "yes"
# The marker goes only after `.pid`, `.kind` and `.start` all exist.
wait_until test ! -e "$RD/W.waiting" || true
check "(13) 부여 뒤 대기 표지가 지워진다" "$( [ -e "$RD/W.waiting" ] && printf yes || printf no)" "no"
: > "$WORK/hold-W"
stage_over W
g wait --manifest "$MANIFEST" --segment W --interval 1 --timeout 60 >/dev/null; rc_ww=$?
check "(13) 대기 뒤 뜬 스테이지가 끝까지 돈다" "$rc_ww" "0"
check "(13) 심장박동 행은 둘뿐이다 (부여 뒤에는 쓰지 않는다)" "$(waits_of 'B:W#1')" "2"
check "(13) 래퍼가 부여된 디렉터리 아래에서 CLI 를 띄웠다" "$(cat "$WORK/r13-cfg-W" 2>/dev/null)" "$R12_CFG"
lease_w=$( { grep -F '`stage-lease`' "$LEDGER" || true; } | tail -1)
case "$lease_w" in
  *"| 계보=B:W#1 | 계정=r12a | "*) ok "(13) 부여 뒤 감독자가 stage-lease 행을 쓴다" ;;
  *) bad "(13) 대기 뒤 stage-lease 행" "$lease_w" ;;
esac
check "(13) 대기 항목이 표에 남지 않는다" \
  "$(find "$RUN_PACE_ROOT/leases" -type f -name 'SUPW*' 2>/dev/null | wc -l | tr -d '[:space:]')" "0"

# WAIT, then the deadline: a run whose deadline leaves a few seconds beyond the
# review class's expected duration. The first answer is WAIT with no release
# time, which the router never parks; the supervisor's own turn parks it once a
# release now could no longer finish in time.
wait_holder >/dev/null 2>&1 & W13_BLOCK=$!; KILL_LIST="$KILL_LIST $W13_BLOCK"
W13_DL=$(( $(date +%s) + W13_EXP_REVIEW + 4 ))
mk_run SUPD '(없음)' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
w13_stall
w13_block "$W13_BLOCK"
seg D
dispatch D >/dev/null; rc_d=$?
check "(13) 마감 전의 WAIT 파견도 0 으로 반환한다" "$rc_d" "0"
SUP_D=$( { cat "$RD/D.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until sup_gone "$SUP_D" || true
check "(13) 마감에 걸린 감독자는 스스로 끝난다" "$(alive "$SUP_D")" "dead"
row_d=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '사유=마감 초과 — D ' || true; } )
check "(13) 마감 파킹은 cone 행 하나다" "$(printf '%s' "$row_d" | { grep -c . || true; })" "1"
case "$row_d" in
  *"스코프=cone"*"앵커 세그먼트=D "*"근거=계보=B:D#1 "*"재개 명령="*"gate.sh act --kind skill --target repo --segment D "*) ok "(13) 그 행이 앵커·계보와 표지의 재파견 줄을 싣는다" ;;
  *) bad "(13) 마감 cone 행" "$row_d" ;;
esac
check "(13) 마감 파킹은 스테이지를 띄우지 않는다" "$( [ -e "$RD/D.pid" ] && printf yes || printf no)" "no"
check "(13) 마감 파킹 뒤 대기 표지가 없다" "$( [ -e "$RD/D.waiting" ] && printf yes || printf no)" "no"
g wait --manifest "$MANIFEST" --segment D --interval 1 --timeout 5 >/dev/null; rc_dw=$?
check "(13) 마감 파킹된 시도의 wait 은 16 이다" "$rc_dw" "16"
kill -TERM "$W13_BLOCK" 2>/dev/null || true

# THE SAME DEADLINE, WITH AN ANSWER CARD. The attempt carried a person's halt
# answer, so a park at the deadline would leave that answer with no session and
# no record that the next run should take it up: the supervisor writes the
# `이월` row naming the card's line instead of the ordinary deadline row. The
# card is planted under the attempt's name before the dispatch claims it; the
# run's pinned gate is replaced by this checkout's with a copy and an `mv`, and
# the copy's load set loses its `id`, because a copy whose set matches its record
# reads the set and not that `gate.sh`.
wait_holder >/dev/null 2>&1 & W13_BLOCK=$!; KILL_LIST="$KILL_LIST $W13_BLOCK"
W13_DL=$(( $(date +%s) + W13_EXP_REVIEW + 4 ))
mk_run SUPDH '(없음)' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
DH_SET_ID="$RD/plugin/cc-cmds/orchestrator/load-set.d/id"
if [ -f "$DH_SET_ID" ]; then mv "$DH_SET_ID" "$WORK/dh-set-id"; fi
cp -p "$GATE" "$WORK/dh-gate.sh" && mv "$WORK/dh-gate.sh" "$RD/plugin/cc-cmds/orchestrator/gate.sh"
check "(13) 바꿔 끼운 사본에 적재 세트의 id 가 없다" "$( [ -e "$DH_SET_ID" ] && printf yes || printf no)" "no"
w13_stall
w13_block "$W13_BLOCK"
seg DH
mkdir -p "$RD/halt-answer" && chmod 700 "$RD/halt-answer"
printf '<!-- cc-halt-answer v1; stage=DH#1 -->\n**중단 답 줄**: 7\n<!-- /cc-halt-answer v1 -->\n' > "$RD/halt-answer/DH#1.md"
dispatch DH >/dev/null; rc_dh=$?
check "(13) 카드를 실은 마감 전 WAIT 파견도 0 으로 반환한다" "$rc_dh" "0"
SUP_DH=$( { cat "$RD/DH.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until sup_gone "$SUP_DH" || true
check "(13) 카드를 실은 감독자도 마감에 걸려 스스로 끝난다" "$(alive "$SUP_DH")" "dead"
row_dh=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '| 사유=중단 답 이월 — ' || true; } )
check "(13) 카드를 실은 마감 파킹은 이월 행 하나다" "$(printf '%s' "$row_dh" | { grep -c . || true; })" "1"
case "$row_dh" in
  *"| 사유=중단 답 이월 — 마감 안에 자리 없음 | 중단 답 줄=7 | "*"스테이지=DH | "*"근거=계보=B:DH#1 | 관측="*"ready_at="*" | 재개 명령=다음 런이 이 답을 이어받는다 — 다시 묻지 않는다"*)
    ok "(13) 그 이월 행이 카드의 답 줄·계보·라우터 사유와 다음 런의 재개 문면을 싣는다" ;;
  *) bad "(13) 카드 마감 이월 행" "$row_dh" ;;
esac
check "(13) 카드를 실은 마감 파킹은 일반 마감 행을 쓰지 않는다" \
  "$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -cF '사유=마감 초과 — DH ' || true; } )" "0"
check "(13) 카드를 실은 마감 파킹도 스테이지를 띄우지 않는다" "$( [ -e "$RD/DH.pid" ] && printf yes || printf no)" "no"
kill -TERM "$W13_BLOCK" 2>/dev/null || true

# WAIT ON A RESET PASS, then the deadline. Usage written at the supervisor's start
# leaves the account's weekly window without room until its reset, which is past
# the deadline — today that is a deadline park. The group holds a weekly reset
# pass that would let the stage in, so the router answers WAIT with no release
# time and no account instead. Nobody presses the pass, so the supervisor's own
# turn must still park once a release now could no longer finish in time.
W13_USAGE="$XDG_STATE_HOME/cc-lane/usage.json"
mkdir -p "$XDG_STATE_HOME/cc-lane"
W13_NOW=$(date +%s)
jq -cn --argjson now "$W13_NOW" --arg d "$R12_CFG" \
  '{schema: "cc-lane-usage v1", written_at_epoch: $now, publish_interval_s: 60,
    accounts: [{id: "r12a", config_dir: $d, org_hash: "abcdefabcdefabcd", login: "ok", status: null,
      exhausted_until_epoch: null,
      windows: {five_hour: {utilization: 0.1, resets_at_epoch: ($now + 3600), observed_at_epoch: $now, source: "tracker"},
                seven_day: {utilization: 0.99, resets_at_epoch: ($now + 432000), observed_at_epoch: $now, source: "tracker"}},
      reset_passes: {held: [{id: "rp-13", kind: "seven_day", expires_at_epoch: ($now + 864000)}],
                     reserve: {five_hour: 0, seven_day: 0.99}}}]}' > "$W13_USAGE"
# The margin covers opening the run: once a release now could not finish in time
# the router itself parks the dispatch, and this case is about the waiting loop.
# A slow CI runner has taken more than 20 seconds from here to the dispatch, so
# the margin is 60 and the wait for the supervisor's own park below is longer too.
W13_DL=$(( W13_NOW + W13_EXP_REVIEW + 60 ))
mk_run SUPRV '(없음)' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
w13_stall
seg RV
dispatch RV >/dev/null; rc_rv=$?
if [ "$rc_rv" = "0" ]; then
  ok "(13) 리셋권 예비 공급 WAIT 파견도 0 으로 반환한다"
else
  bad "(13) 리셋권 예비 공급 WAIT 파견도 0 으로 반환한다" \
    "rc=$rc_rv — $( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '세그먼트=RV ' || true; } | tail -1)"
fi
wait_rv=$( { grep -F '`stage-wait`' "$LEDGER" || true; } | { grep -F '계보=B:RV#1 ' || true; } | head -1)
case "$wait_rv" in
  *"| 그룹=org:abcdefabcdefabcd | 계정=- | 까지=- | 비용=0."*"| 근거=no-room"*) ok "(13) 첫 대기 행은 마감 없이 비용을 단 no-room 이다" ;;
  *) bad "(13) 예비 공급 대기 행" "${wait_rv:-행 없음}" ;;
esac
SUP_RV=$( { cat "$RD/RV.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until sup_gone "$SUP_RV" || true
check "(13) 리셋권이 눌리지 않으면 감독자가 마감에 스스로 끝난다" "$(alive "$SUP_RV")" "dead"
row_rv=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '사유=마감 초과 — RV ' || true; } )
check "(13) 예비 공급 대기의 마감 파킹은 cone 행 하나다" "$(printf '%s' "$row_rv" | { grep -c . || true; })" "1"
check "(13) 예비 공급 대기의 마감 파킹은 스테이지를 띄우지 않는다" "$( [ -e "$RD/RV.pid" ] && printf yes || printf no)" "no"
rm -f "$W13_USAGE"

# THE PASS IS PRESSED WHILE THE STAGE WAITS. The same account and pass as RV, but
# the deadline D leaves 90 seconds past `now + 예상 소요` — about 90 chunks of one
# second (the threshold record of 2 seconds above) — while the window's own reset
# R is days away, so `R + 예상 소요 > D` still sends the first answer to the reserve
# branch. Pressing is shown the way the usage file shows it: the pass leaves
# `held` while the windows still read from before the reset. Only the memory the
# wait carries in its marker (`예비`) tells the router the pass was pressed rather
# than gone; without it this is the deadline park of RV. Each variant ends its own
# supervisor by publishing the reset and letting the stage run to the end.
w13r_usage() {  # w13r_usage <held json> <seven_day utilization> <observed epoch>
  jq -cn --argjson now "$(date +%s)" --argjson obs "$3" --argjson u "$2" --argjson held "$1" --arg d "$R12_CFG" \
    '{schema: "cc-lane-usage v1", written_at_epoch: $now, publish_interval_s: 60,
      accounts: [{id: "r12a", config_dir: $d, org_hash: "abcdefabcdefabcd", login: "ok", status: null,
        exhausted_until_epoch: null,
        windows: {five_hour: {utilization: 0.1, resets_at_epoch: ($obs + 3600), observed_at_epoch: $obs, source: "tracker"},
                  seven_day: {utilization: $u, resets_at_epoch: ($obs + 432000), observed_at_epoch: $obs, source: "tracker"}},
        reset_passes: {held: $held, reserve: {five_hour: 0, seven_day: 0.99}}}]}' > "$W13_USAGE.tmp" \
    && mv -f "$W13_USAGE.tmp" "$W13_USAGE"
}
seen_of() {  # seen_of <key> — the marker's `예비` as `<type>:<rp-13's pressed_at_epoch type>`
  local v
  v=$(sed -n 's/^예비=//p' "$RD/$1.waiting" 2>/dev/null | tail -1)
  printf '%s' "$v" | jq -r '(type) + ":" + ([.[]? | select(.id == "rp-13") | .pressed_at_epoch | type] | join(","))' 2>/dev/null \
    || printf 'unreadable'
}
blocked_n() { { grep -cF '`blocked`' "$LEDGER" || true; }; }
w13r_open() {  # w13r_open <run-id> <key> — usage with the pass held, a run with D, the key dispatched
  W13R_OBS=$(date +%s)
  W13R_PASS=$(jq -cn --argjson x "$(( W13R_OBS + 864000 ))" '[{id: "rp-13", kind: "seven_day", expires_at_epoch: $x}]')
  w13r_usage "$W13R_PASS" 0.99 "$W13R_OBS"
  W13_DL=$(( W13R_OBS + W13_EXP_REVIEW + 90 ))
  mk_run "$1" '(없음)' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
  w13_stall
  seg "$2"
  CC_CLAUDE_BIN="$STUB_CFG" CC_STUB_HOLD="$WORK/hold-$2" dispatch "$2" >/dev/null
}
w13r_rows_ge() { [ "$(waits_of "$1")" -ge "$2" ]; }  # w13r_rows_ge <lineage> <count>
w13r_rows_past() {  # w13r_rows_past <lineage> <count> — wait until the lineage has more rows than <count> plus two
  wait_until w13r_rows_ge "$1" $(( $2 + 3 ))
}
w13r_release() {  # w13r_release <key> — publish the reset, then the stage runs to its end
  w13r_usage '[]' 0.05 "$(date +%s)"
  wait_file "$RD/$1.pid" || true
  check "(13) 리셋이 반영되면 감독자가 부여를 받아 스폰한다 — $1" "$( [ -e "$RD/$1.pid" ] && printf yes || printf no)" "yes"
  : > "$WORK/hold-$1"
  stage_over "$1"
  g wait --manifest "$MANIFEST" --segment "$1" --interval 1 --timeout 60 >/dev/null; rc_rw=$?
  check "(13) 그 스테이지가 끝까지 돈다 — $1" "$rc_rw" "0"
  case "$( { grep -F '`stage-lease`' "$LEDGER" || true; } | tail -1)" in
    *"| 계보=B:$1#1 | 계정=r12a | "*) ok "(13) 부여 뒤 감독자가 stage-lease 행을 쓴다 — $1" ;;
    *) bad "(13) 리셋 반영 뒤 stage-lease 행 — $1" "$( { grep -F '`stage-lease`' "$LEDGER" || true; } | tail -1)" ;;
  esac
}

# (a)(b)(c): pressed after the first chunk.
w13r_open SUPRA RA; rc_ra=$?
check "(13) 리셋권 대기 변형의 파견이 0 으로 반환한다" "$rc_ra" "0"
check "(13) 게이트가 심은 첫 표지의 예비에 그 리셋권이 눌리지 않은 채 있다" "$(seen_of RA)" "array:null"
SUP_RA=$( { cat "$RD/RA.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until w13_waits_two 'B:RA#1' || true
w13r_usage '[]' 0.99 "$W13R_OBS"
ra0=$(waits_of 'B:RA#1')
if w13r_rows_past 'B:RA#1' "$ra0"; then
  ok "(13) 리셋권이 눌린 뒤에도 여러 조각 동안 대기가 이어진다"
else
  bad "(13) 리셋권이 눌린 뒤에도 여러 조각 동안 대기가 이어진다" \
    "행 $(waits_of 'B:RA#1') / blocked: $( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1)"
fi
check "(13) 눌린 뒤의 감독자가 살아 있다" "$(alive "$SUP_RA")" "alive"
check "(13) 눌린 뒤에 blocked 행이 없다" "$(blocked_n)" "0"
check "(13) 표지의 예비에 그 리셋권이 눌림 표시로 있다" "$(seen_of RA)" "array:number"
w13r_release RA
check "(13) 눌림 대기는 끝까지 blocked 행을 쓰지 않는다" "$(blocked_n)" "0"

# (d): the marker's `예비` broken to plain text. The loop sends `[]` and goes on;
# the next WAIT writes the memory back as an array. The break lands just after a
# heartbeat row, so it does not race the refresh that follows that row.
w13r_open SUPRD RDK; rc_rd=$?
check "(13) 예비 손상 변형의 파견이 0 으로 반환한다" "$rc_rd" "0"
SUP_RD=$( { cat "$RD/RDK.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until w13_waits_two 'B:RDK#1' || true
sleep 0.3
awk 'index($0, "예비=") == 1 { print "예비=깨진 값"; next } { print }' "$RD/RDK.waiting" > "$RD/RDK.waiting.n" \
  && mv -f "$RD/RDK.waiting.n" "$RD/RDK.waiting"
check "(13) 표지의 예비가 평문으로 깨졌다" "$(seen_of RDK)" "unreadable"
rd0=$(waits_of 'B:RDK#1')
if w13r_rows_past 'B:RDK#1' "$rd0"; then
  ok "(13) 예비가 깨져도 대기 루프가 멈추지 않는다"
else
  bad "(13) 예비가 깨져도 대기 루프가 멈추지 않는다" \
    "행 $(waits_of 'B:RDK#1') / blocked: $( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1)"
fi
check "(13) 예비 손상 뒤의 감독자가 살아 있다" "$(alive "$SUP_RD")" "alive"
check "(13) 예비 손상 뒤에 blocked 행이 없다" "$(blocked_n)" "0"
check "(13) 다음 WAIT 가 예비를 배열로 다시 쓴다" "$(seen_of RDK)" "array:null"
w13r_release RDK

# (e): pressed inside the first chunk, before the loop's first re-query — the
# only memory the router can read then is the one the gate planted.
w13r_open SUPRE RE; rc_re=$?
w13r_usage '[]' 0.99 "$W13R_OBS"
check "(13) 첫 조각 변형의 파견이 0 으로 반환한다" "$rc_re" "0"
SUP_RE=$( { cat "$RD/RE.sup" 2>/dev/null || true; } | tr -d '[:space:]')
if w13r_rows_past 'B:RE#1' 1; then
  ok "(13) 첫 조각 안에 눌려도 대기가 이어진다"
else
  bad "(13) 첫 조각 안에 눌려도 대기가 이어진다" \
    "행 $(waits_of 'B:RE#1') / blocked: $( { grep -F '`blocked`' "$LEDGER" || true; } | tail -1)"
fi
check "(13) 첫 조각에 눌린 감독자가 살아 있다" "$(alive "$SUP_RE")" "alive"
check "(13) 첫 조각에 눌린 뒤에 blocked 행이 없다" "$(blocked_n)" "0"
check "(13) 첫 조각에 눌린 표지의 예비도 눌림 표시다" "$(seen_of RE)" "array:number"
w13r_release RE

# (g): the driver's seed. `spawn_route_wait` is called from a shell that sourced
# run.sh the way the gate does, with the WAIT envelope the router gives the
# driver's own request; its first marker must carry that envelope's
# `reserve_seen`. The waiter is then ended and its marker and FIFO entry dropped.
W13R_OBS=$(date +%s)
w13r_usage "$(jq -cn --argjson x "$(( W13R_OBS + 864000 ))" '[{id: "rp-13", kind: "seven_day", expires_at_epoch: $x}]')" 0.99 "$W13R_OBS"
W13_DL=$(( W13R_OBS + W13_EXP_REVIEW + 90 ))
mk_run SUPRG '(없음)' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
w13_stall
seg G
rm -f "$WORK/r13g-env"
# Sourcing resets the driver's run globals to empty, so this suite's values are
# kept aside first and put back after.
(
  w13g_mf=$MANIFEST; w13g_led=$LEDGER
  CC_ORCH_SOURCE_ONLY=1
  . "$ORCH/run.sh"
  set +eu
  MANIFEST=$w13g_mf; RUN_ID=$RUN; RUN_DIR=$RD; LEDGER=$w13g_led; GRANT="$WT/docs/pipeline-grant/$RUN.md"
  SPAWN_LINEAGE=$(route_lineage_of 'S5:G:1')
  env=$(route_resolve "$(spawn_route_request "$SPAWN_LINEAGE" first review '')")
  printf '%s' "$env" > "$WORK/r13g-env"
  spawn_route_wait 'S5:G:1' review first '' "$env"
) > "$WORK/r13g.log" 2>&1 &
W13G=$!; KILL_LIST="$KILL_LIST $W13G"
wait_file "$RD/G.waiting" || true
g_env_seen=$(jq -c '.reserve_seen' "$WORK/r13g-env" 2>/dev/null || true)
check "(13) 드라이버가 받은 봉투는 예비 공급 WAIT 이고 리셋권을 본 기억을 싣는다" \
  "$(jq -r '"\(.verdict):\(.reserve != null):\([.reserve_seen[]? | .id] | join(","))"' "$WORK/r13g-env" 2>/dev/null \
     || printf '봉투 없음 — %s' "$(tail -3 "$WORK/r13g.log" 2>/dev/null)")" "WAIT:true:rp-13"
check "(13) 드라이버가 심은 첫 표지의 예비는 그 봉투의 reserve_seen 과 같다" \
  "$(sed -n 's/^예비=//p' "$RD/G.waiting" 2>/dev/null | tail -1)" "${g_env_seen:-봉투 없음 — $(tail -3 "$WORK/r13g.log" 2>/dev/null)}"
check "(13) 드라이버 표지의 기록자는 드라이버다" "$(sed -n 's/^기록자=//p' "$RD/G.waiting" 2>/dev/null)" "드라이버"
kill -TERM "$W13G" 2>/dev/null; wait "$W13G" 2>/dev/null || true
( CC_ORCH_SOURCE_ONLY=1; . "$ORCH/run.sh"; set +eu; RUN_ID=$RUN; RUN_DIR=$RD; wait_drop "$RD/G.waiting" )
check "(13) 끝낸 드라이버 대기자의 표지가 남지 않는다" "$( [ -e "$RD/G.waiting" ] && printf yes || printf no)" "no"
rm -f "$W13_USAGE"

# THE SAME DEADLINE ON A RUN-SCOPE DESIGN STEP. Its key is the plan's step id,
# but `act` takes the step only as `--segment -` with `design` as the first
# stage argument; the step id in `--segment` is refused there as a segment with
# no `segment` row. So the resume command the park records must carry `-`, and
# the line is run back through `plan` beside a control that puts the step id in
# its place — the control is what shows the assertion tells the two apart.
wait_holder >/dev/null 2>&1 & W13_BLOCK=$!; KILL_LIST="$KILL_LIST $W13_BLOCK"
W13_PLAN_SAVE=$PLAN; W13_PD0_SAVE=$PD0
PLAN='{ "design_required": true, "steps": [ { "id": "DS1", "skill": "design", "summary": "설계", "depends_on": [] } ] }'
PD0=$(printf '%s\n' "$PLAN" | shasum -a 256 | cut -d' ' -f1)
W13_DL=$(( $(date +%s) + W13_EXP_DESIGN + 4 ))
mk_run SUPDS 'docs/design-ds.md' "$(jq -rn --argjson e "$W13_DL" '$e | todate')"
PLAN=$W13_PLAN_SAVE; PD0=$W13_PD0_SAVE
w13_stall
w13_block "$W13_BLOCK"
# One snapshot gives both the design document the prompt names and the digest
# the dispatch carries.
ds_snap=$( cd "$WT" && bash "$GATE" snapshot --manifest "$MANIFEST" 2>/dev/null )
ds_prompt="/cc-cmds:design-discuss-unattended $(printf '%s' "$ds_snap" | jq -r .design_doc) \"테스트\""
g act --manifest "$MANIFEST" --kind skill --target repo --segment - --cutpoint 커밋 \
  --surface 워크트리쓰기 --snapshot-digest "$(printf '%s' "$ds_snap" | jq -r .H)" --rationale "픽스처 설계 파견" \
  -- design -p "$ds_prompt" >/dev/null; rc_ds=$?
check "(13) 설계 스텝의 WAIT 파견도 0 으로 반환한다" "$rc_ds" "0"
SUP_DS=$( { cat "$RD/DS1.sup" 2>/dev/null || true; } | tr -d '[:space:]')
wait_until sup_gone "$SUP_DS" || true
check "(13) 마감에 걸린 설계 스텝의 감독자는 스스로 끝난다" "$(alive "$SUP_DS")" "dead"
row_ds=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '사유=마감 초과 — DS1 ' || true; } )
if [ "$(printf '%s' "$row_ds" | { grep -c . || true; })" = "1" ]; then
  ok "(13) 설계 스텝의 마감 파킹은 cone 행 하나다"
else
  bad "(13) 설계 스텝의 마감 파킹은 cone 행 하나다" \
    "blocked 행: $( { grep -F '`blocked`' "$LEDGER" || true; } | tail -3) / 감독자 로그: $(tail -5 "$RD"/log/DS1#*.sup.log 2>/dev/null)"
fi
case "$row_ds" in
  *"스코프=cone"*"앵커 세그먼트=DS1 "*"근거=계보=B:DS1#1 "*) ok "(13) 그 행의 앵커와 계보는 스텝 id 다" ;;
  *) bad "(13) 설계 스텝 마감 cone 행" "$row_ds" ;;
esac
case "$row_ds" in
  *"| 세그먼트=- |"*) ok "(13) 그 행의 세그먼트는 - 다" ;;
  *) bad "(13) 설계 스텝 마감 행의 세그먼트" "$row_ds" ;;
esac
ds_redo=$(printf '%s' "$row_ds" | sed -n 's/.*gate\.sh act \(--kind skill [^|]*\) -- <같은 스테이지 인자>.*/\1/p')
case "$ds_redo" in
  *"--segment - "*) ok "(13) 설계 스텝의 재개 명령은 --segment - 로 다시 파견한다" ;;
  *) bad "(13) 설계 스텝의 재개 명령" "${ds_redo:-$row_ds}" ;;
esac
# The recorded line itself, its placeholders filled the way a router fills them.
# `plan` writes no row, so the control below carries the same digest.
ds_h=$(HH)
ds_redo=${ds_redo//<절단점>/커밋}
ds_redo=${ds_redo//<새 H>/$ds_h}
ds_argv=()
read -r -a ds_argv <<< "$ds_redo"
ds_msg=$(g plan --manifest "$MANIFEST" ${ds_argv[@]+"${ds_argv[@]}"} --surface 워크트리쓰기 -- design -p "$ds_prompt"); rc_dp=$?
if [ -n "$ds_redo" ] && [ "$rc_dp" != "3" ]; then
  ok "(13) 기록된 재개 명령은 게이트에서 exit 3 으로 거부되지 않는다 (rc=$rc_dp)"
else
  bad "(13) 기록된 재개 명령은 게이트에서 exit 3 으로 거부되지 않는다" "rc=$rc_dp — $ds_msg"
fi
ds_ctl=$(g plan --manifest "$MANIFEST" --kind skill --target repo --segment DS1 --cutpoint 커밋 \
  --snapshot-digest "$ds_h" --surface 워크트리쓰기 -- design -p "$ds_prompt"); rc_dc=$?
check "(13) 대조: 스텝 id 를 --segment 에 넣은 같은 명령은 exit 3 이다" "$rc_dc" "3"
case "$ds_ctl" in
  *"segment 행이 없습니다"*) ok "(13) 대조의 거부는 segment 행 없음 갈래다" ;;
  *) bad "(13) 대조의 거부 문면" "$ds_ctl" ;;
esac
kill -TERM "$W13_BLOCK" 2>/dev/null || true

# A RUN THAT ENDS WHILE A STAGE WAITS. The dispatch passed the run-end refusal
# before its wait began, so the waiter is the only one left to read the end. The
# end lands first and the blocker goes right after it: a waiter that does not
# read the end takes the very next grant and spawns, which is what `Q.pid` and a
# `stage-lease` row of the lineage would show. The positive half is the
# W case above — the same release with the run still open spawns.
wait_holder >/dev/null 2>&1 & W13_BLOCK=$!; KILL_LIST="$KILL_LIST $W13_BLOCK"
mk_run SUPE '(없음)'
w13_stall
w13_block "$W13_BLOCK"
seg Q
CC_CLAUDE_BIN="$STUB_CFG" CC_STUB_SLEEP=1 dispatch Q >/dev/null; rc_q=$?
check "(13) 런이 끝나기 전의 WAIT 파견은 0 으로 반환한다" "$rc_q" "0"
SUP_Q=$( { cat "$RD/Q.sup" 2>/dev/null || true; } | tr -d '[:space:]')
check "(13) 런 종료 전에는 감독자가 대기 중이다" "$(alive "$SUP_Q")" "alive"
printf '%s 종단 — 경계 B4 · 근거 픽스처\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RD/done"
kill -TERM "$W13_BLOCK" 2>/dev/null; wait "$W13_BLOCK" 2>/dev/null || true
wait_until sup_gone "$SUP_Q" || true
check "(13) 대기 중에 런이 끝나면 감독자가 스스로 끝난다" "$(alive "$SUP_Q")" "dead"
check "(13) 끝난 런 위에서는 차단자가 풀려도 스테이지가 뜨지 않는다" \
  "$( [ -e "$RD/Q.pid" ] && printf yes || printf no)" "no"
check "(13) 끝난 런 위의 대기자는 stage-lease 행을 쓰지 않는다" \
  "$( { grep -F '`stage-lease`' "$LEDGER" || true; } | { grep -cF '계보=B:Q#1 ' || true; } )" "0"
row_q=$( { grep -F '`blocked`' "$LEDGER" || true; } | { grep -F '세그먼트=Q ' || true; } )
check "(13) 그 정지는 blocked 행 하나다" "$(printf '%s' "$row_q" | { grep -c . || true; })" "1"
case "$row_q" in
  *"스코프=act"*"런이 이미 종료됐다 — Q "*) ok "(13) 그 행이 런 종료를 정지 사유로 싣는다" ;;
  *) bad "(13) 런 종료 정지 행" "${row_q:-행 없음} / 감독자 로그: $(tail -5 "$RD"/log/Q#*.sup.log 2>/dev/null)" ;;
esac
check "(13) 런 종료 정지 뒤 대기 표지가 없다" "$( [ -e "$RD/Q.waiting" ] && printf yes || printf no)" "no"
check "(13) 런 종료 정지 뒤 대기 항목이 표에 남지 않는다" \
  "$(find "$RUN_PACE_ROOT/leases" -type f -name 'SUPE*' 2>/dev/null | wc -l | tr -d '[:space:]')" "0"
g wait --manifest "$MANIFEST" --segment Q --interval 1 --timeout 5 >/dev/null; rc_qw=$?
check "(13) 런 종료로 정지한 시도의 wait 은 16 이다" "$rc_qw" "16"

# ---------------------------------------------------------------------------
# (14) One dispatch per key on a routed run.
#
# The same blocker makes the router answer WAIT. A key whose first dispatch is
# waiting is refused with 17 before any row about the second act, and so is a
# key whose dispatch lock a live act holds. A lock whose holder is dead is
# cleared, and of two acts that meet the same dead lock only one passes it.
# ---------------------------------------------------------------------------
wait_holder >/dev/null 2>&1 & W14_BLOCK=$!; KILL_LIST="$KILL_LIST $W14_BLOCK"
mk_run SUPK '(없음)'
w13_stall
w13_block "$W14_BLOCK"
auto_rows() {  # auto_rows <key> — the key's dispatch authorization rows
  { grep -F '`자율 승인`' "$LEDGER" || true; } | { grep -F '| kind=skill | 결정=act |' || true; } \
    | { grep -cF "세그먼트=$1 " || true; }
}
w14_fp() { ( . "$ORCH/liveness.sh"; cc_proc_fingerprint "$1" ); }
sups_live() {  # sups_live <key> — 1 when the key's supervisor record names a live process
  local p
  p=$( { cat "$RD/$1.sup" 2>/dev/null || true; } | tr -d '[:space:]')
  [ "$(alive "$p")" = "alive" ] && printf 1 || printf 0
}
seg K
dispatch K >/dev/null; rc_k1=$?
dispatch K >/dev/null; rc_k2=$?
check "(14) 대기 중인 키의 둘째 파견은 17 이다" "$rc_k1/$rc_k2" "0/17"
check "(14) 자율 승인 행은 첫째 파견의 하나뿐이다" "$(auto_rows K)" "1"
# K's supervisor keeps writing heartbeat rows meanwhile, so those are left out.
no_wait_rows() { { grep -vF '`stage-wait`' "$LEDGER" || true; } | shasum -a 256; }
k_sha=$(no_wait_rows)
hh_rv K
g plan --manifest "$MANIFEST" --kind skill --target repo --segment K --cutpoint 커밋 \
  --surface 워크트리쓰기 --snapshot-digest "$RV_H" --rationale "픽스처 예상" \
  --trigger "$RV_TRIG" -- review -p "$RV_P" >/dev/null; rc_kp=$?
check "(14) plan 도 그 키의 파견을 17 로 예상한다" "$rc_kp" "17"
check "(14) 그 plan 은 원장에 쓰지 않는다" "$(no_wait_rows)" "$k_sha"
check "(14) 스냅숏의 waiting_stages 에 그 키 하나가 있다" \
  "$( ( cd "$WT" && bash "$GATE" snapshot --manifest "$MANIFEST" --fields waiting_stages 2>/dev/null ) | jq -rs '[.[] | if type == "object" then .waiting_stages else . end | arrays | .[].segment] | join(",")')" "K"

wait_holder >/dev/null 2>&1 & W14_HOLD=$!; KILL_LIST="$KILL_LIST $W14_HOLD"
seg L
printf '%s\n%s\n' "$W14_HOLD" "$(w14_fp "$W14_HOLD")" > "$RD/L.dispatching"
dispatch L >/dev/null; rc_l=$?
check "(14) 살아 있는 행위가 쥔 잠금 아래의 파견은 17 이다" "$rc_l" "17"
check "(14) 그 거부는 자율 승인 행을 쓰지 않는다" "$(auto_rows L)" "0"
check "(14) 거부된 행위는 남의 잠금을 지우지 않는다" "$(sed -n '1p' "$RD/L.dispatching" 2>/dev/null)" "$W14_HOLD"
kill -TERM "$W14_HOLD" 2>/dev/null; wait "$W14_HOLD" 2>/dev/null || true

seg M
printf '999999\nMon Jan 1 00:00:00 2001\n' > "$RD/M.dispatching"
dispatch M >/dev/null; rc_m=$?
check "(14) 보유자가 죽은 잠금은 치워지고 파견이 진행한다" "$rc_m" "0"
check "(14) 행위가 끝나면 잠금이 남지 않는다" "$( [ -e "$RD/M.dispatching" ] && printf yes || printf no)" "no"

seg N
printf '999999\nMon Jan 1 00:00:00 2001\n' > "$RD/N.dispatching"
dispatch N >/dev/null & w14_a=$!
dispatch N >/dev/null & w14_b=$!
wait "$w14_a"; rc_na=$?
wait "$w14_b"; rc_nb=$?
# The loser is refused either at the lock (17) or, when the winner's row landed
# before its digest comparison, as stale (4); both leave the key one dispatch.
case "$(printf '%s\n%s\n' "$rc_na" "$rc_nb" | sort -n | tr '\n' ' ')" in
  "0 4 "|"0 17 ") ok "(14) 죽은 잠금을 함께 본 두 행위는 하나만 지난다" ;;
  *) bad "(14) 동시 파견" "rc $rc_na / $rc_nb" ;;
esac
check "(14) 그 키의 자율 승인 행은 하나다" "$(auto_rows N)" "1"
check "(14) 감독자는 하나다" "$(sups_live N)" "1"

# Freeing the place grants none of the three waiters here, so each `wait` below
# would run to its timeout. Ending the run is the event a waiting supervisor
# ends on by itself (the run-end case of (13)), written before the blocker goes.
w14_sups=""
for k in K M N; do w14_sups="$w14_sups $( { cat "$RD/$k.sup" 2>/dev/null || true; } | tr -d '[:space:]')"; done
printf '%s 종단 — 경계 B4 · 근거 픽스처\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RD/done"
kill -TERM "$W14_BLOCK" 2>/dev/null; wait "$W14_BLOCK" 2>/dev/null || true
for p in $w14_sups; do wait_until sup_gone "$p" || true; done
for k in K M N; do
  g wait --manifest "$MANIFEST" --segment "$k" --interval 1 --timeout 60 >/dev/null
done
kill -TERM "$W13_WRITER" 2>/dev/null || true

export HOME="$R12_HOME_SAVE" XDG_CONFIG_HOME="$WORK/config"; unset RUN_PACE_ROOT

printf '\ntest-stage-supervisor-part2: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = "0" ]
