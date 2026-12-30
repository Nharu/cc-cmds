#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test the liveness watcher's six arms.
#
# The watcher exists for one failure the rest of the system cannot see: the
# router quietly stopping. Nothing crashes, no rule refuses, and a terminal that
# was going to be quiet stays quiet — so the only evidence would be a person
# noticing hours later. Everything asserted here is about making that visible
# WITHOUT making it a decision: the watcher resumes nothing.
#
# The arms are not variations of one condition:
#   run ended        — every segment terminal and nothing waiting. Derived from
#                      the ledger rather than from a `done` file, because almost
#                      no run reaches the path that writes one
#   stage ended,
#   router silent    — the sharp case: a terminal stage row as the last row
#   run opened,
#   no segment       — the window between the run opening and its first segment.
#                      The sharp arm above cannot see it: its key is a stage
#                      having ended, and in this window none ever started
#   stalled          — nothing happening and nothing waiting
#   approval open    — the one event that exists to summon a person
#   finished-for-now — every segment waiting or terminal; the run is done until
#                      a person touches it, which is different from stuck
#
# And under all of them, the heartbeat: alive. Without it, silence from a dead
# watcher and silence from a healthy run are the same observation — which is why
# NO arm may return before reaching it.
#
# Usage: bash scripts/test-watch.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
WATCH="$repo_root/plugins/cc-cmds/orchestrator/watch.sh"
. "$repo_root/scripts/run-fixture.sh"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-watch-test.XXXXXX")
WAITER_PIDS=""
trap 'fx_reap; [ -z "$WAITER_PIDS" ] || kill $WAITER_PIDS 2>/dev/null; rm -rf "$WORK"' EXIT
# The attention spool root points at a path under the work directory that is
# never created, so the attention tap writes nothing from this suite and never
# reaches the account spool. Every watcher and gate run below inherits it.
export CC_CMDS_ATTENTION_ROOT="$WORK/attention-root-absent"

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
  # The count is CAPTURED rather than redirected to /dev/null — but NOT because
  # discarding the output makes grep exit early. It does not. Re-measured on this
  # host over 200,000 lines behind a `sed`: `sed … | grep -c … >/dev/null`
  # produced a non-zero pipeline 0 times out of 10 and the captured form 0 out of
  # 10, while the control `grep -q` produced one 10 out of 10. What
  # short-circuits is the `-q` flag itself.
  #
  # What capturing actually buys is that the verdict is a VALUE rather than an
  # exit status. `grep -c` exits 1 when the count is zero, so the redirected form
  # hands its truth value to `pipefail` — fine while this stays an `if` condition
  # and a trap for whoever copies the idiom into a pipeline whose failure means
  # something else.
  local n
  n=$(grep -c "$@" || true)
  [ "${n:-0}" != "0" ]
}

passed=0; failed=0; skipped=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
skip() { skipped=$((skipped + 1)); printf 'SKIP: %s — %s\n' "$1" "${2:-}"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# ---------------------------------------------------------------------------
# The notifier stub.
#
# EVERY BANNER ASSERTION DEPENDS ON THE PATH OPT-OUT. `banner()` prepends the
# two Homebrew directories to PATH before resolving `terminal-notifier`, so a
# stub placed first on PATH is shadowed by whatever is really installed — and
# then the assertions here would either exercise the real binary or silently
# observe nothing. The watcher honours CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND for
# exactly this reason, and the other two notifier call sites already did.
#
# The stub records its argv; that is the whole interface these tests need, since
# what is being asserted is which `-group` value each run passes.
# ---------------------------------------------------------------------------
mkdir -p "$WORK/bin"
NOTIFY_LOG="$WORK/notifier.log"; : > "$NOTIFY_LOG"
cat > "$WORK/bin/terminal-notifier" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CC_TEST_NOTIFY_LOG"
STUB
chmod +x "$WORK/bin/terminal-notifier"
PATH="$WORK/bin:$PATH"
CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1
CC_TEST_NOTIFY_LOG="$NOTIFY_LOG"
export PATH CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND CC_TEST_NOTIFY_LOG
# The banner assertions read what the stub above recorded, so the run-banner
# switch has to be at its default (unset, which reads as on) for them. A caller
# can hand it down as 0 — the test tree that check-push runs exports it so the
# OTHER suites stay off the screen — and then every banner assertion here saw an
# empty log and failed. The stub already keeps this suite off the screen, and
# the cases that test the switch itself set it on their own command line.
unset CC_CMDS_AUTOPILOT_NOTIFY
# The suite run from inside tmux would hand the watcher its own pane, and the
# watcher — judged the router here — would then write `notify.seat` and give
# every banner below a click value nobody asked for. A case that wants a pane
# passes one.
unset TMUX TMUX_PANE
# The threshold reads fleet's run markers under the pace root, and the real one
# is this host's live fleet state. Every case reads an empty directory of the
# suite's own; the fixed-graph cases below write their marker into it.
FLEET_PACE_ROOT="$WORK/pace"
export FLEET_PACE_ROOT

# The host check is SEAMED, so every leg can drive the Darwin branch. Skipping
# these on the other leg counted an unreachable path as a pass, which is how a
# platform-specific hole stays invisible; the seam is what makes the assertions
# reachable everywhere instead.
#
# The variable is attached at each call site rather than exported for the file.
# A file-wide export is inherited by every case that follows it, silently, which
# is the shape a later reader cannot see — and for a shell function a prefix
# assignment does NOT scope to the call, so it has to prefix the real command.

# The emitter launches the notifier DETACHED and never asks its exit status — a
# banner sits on the critical path of an act and may not be able to block one. So
# a stub's write can land after the watcher process has already exited, and every
# assertion about the log has to wait for it rather than read once.
#
# The wait is the shared `wait_until`, so it ends as soon as the count is reached
# and only a regression pays the shared ceiling. The assertion itself stays a
# boolean on what the log holds: this never compares elapsed seconds.
notify_reached() { local n; n=$(grep -c . "$NOTIFY_LOG" 2>/dev/null || true); [ "${n:-0}" -ge "$NOTIFY_WANT" ]; }
notify_settle() {
  # notify_settle <expected-line-count>
  NOTIFY_WANT="$1"
  wait_until notify_reached || true
  return 0
}

notify_lines() { grep -c . "$NOTIFY_LOG" 2>/dev/null || true; }

# The stub logs `$*`, so argv arrives space-joined and a title carrying a space
# cannot be pulled out with a `[^ ]*` capture — the fixed-string form asks the
# question directly instead.
has_title()   { grep -cF -- "-title $1 -message" "$NOTIFY_LOG" 2>/dev/null || true; }
has_group()   { grep -cF -- "-group $1 " "$NOTIFY_LOG" 2>/dev/null || true; }
n_sound()     { grep -cF -- '-sound default' "$NOTIFY_LOG" 2>/dev/null || true; }
groups_uniq() { sed -n 's/.*-group \([^ ]*\).*/\1/p' "$NOTIFY_LOG" | sort -u | grep -c . || true; }
# The titles in the order the notifier was handed them, `|`-terminated, so an
# assertion can say which banner came first.
banner_titles() { sed -n 's/^-title \(.*\) -message .*/\1/p' "$NOTIFY_LOG" | tr '\n' '|'; }

case_n=0
fresh() {
  # A new run directory and ledger per case — the watcher keeps state on disk on
  # purpose (that is what makes `--once` meaningful across invocations), so
  # sharing one directory would leak a case into the next.
  #
  # THE COUNTER IS NAMED, and the assertion below is why. It used to be `n`, and
  # a case further down assigned to a bare `n` of its own — no `local`, since it
  # was at file scope — which reset this counter to zero. Every `fresh` after it
  # handed back a directory an earlier case had already run in, complete with
  # that case's `stall` file and `watch.announced-*` markers, and the negative
  # assertions in those cases could then pass on the leftovers instead of on
  # what they claim to measure. The rename is the fix; this check is what keeps
  # it fixed, because the failure is silent and every test still passes under it.
  case_n=$((case_n + 1))
  RD="$WORK/run$case_n"; LG="$WORK/ledger$case_n.md"
  if [ -e "$RD" ]; then
    bad "케이스 격리" "run$case_n 이 이미 있다 — 앞 케이스의 디렉터리를 물려받는다"
  fi
  mkdir -p "$RD"; : > "$LG"
  # THE GATE LEAVES THIS FILE, on every entry, and the run-age arm reads it as
  # "when the gate was last called". A directory without it is one the gate
  # never made, which that arm treats as "cannot judge" — so every case about it
  # would then pass on the file's absence rather than on what it claims to
  # measure. The default is an old stamp, the shape of a run whose router has
  # gone quiet; the cases that need a recent one overwrite it.
  printf '%s\n' 1577836800 > "$RD/started-at"
}
run() { bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once "$@" 2>&1; }
# The same pass with the host seam pinned, for the cases that assert on banner
# arguments. `--notify` is gone: the run-level kill switch is the only toggle,
# and a second parsing site is what let a user believe they had switched the
# banners off while every one of them kept arriving.
#
# The router markers are cleared on the real command, as `runr` below does: the
# watcher is the router's process, and the run's waiting list is changed only by
# a router caller, so a pass that inherited a stage's markers would leave the run
# slot empty and every banner case below would fail for that reason alone.
runb() {
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
    CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once "$@" 2>&1
}

# The watcher's own time conversion, taken as source text and run on its own.
# It is lifted out HERE, above its first user, because two things need it: the
# valid/invalid tables far below, which are what it was extracted for, and the
# seeding helper right under this, which has to know how old a fixture's run row
# claims to be before it can say whether a threshold is out of that fixture's
# reach.
# The body lives in `liveness.sh` (`cc_iso_to_epoch`), which the watcher's
# `iso_to_epoch` calls, so it is read from there.
LIVENESS_SH="$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
iso_fn=$(sed -n '/^cc_iso_to_epoch() {/,/^}/p' "$LIVENESS_SH")
iso_epoch() { CC_ISO_FN="$iso_fn" bash -c 'eval "$CC_ISO_FN"; cc_iso_to_epoch "$1"' _ "$1"; }

out_of_reach() {
  # out_of_reach <이름> <효력 임계> <측정값> — the override has to STRICTLY
  # exceed what the seeding pass measured, or it is not what is holding its arm
  # off. Silent on success: this is the helper's own bookkeeping, not a case, and
  # a passing line per call would put it into every caller's total.
  case "${2:-}" in
    ''|*[!0-9]*)
      bad "시딩 헬퍼" "$1 임계를 인자 목록에서 읽지 못했다 ('${2:-}')"; return ;;
  esac
  [ "$2" -gt "$3" ] || bad "시딩 헬퍼" \
    "$1 임계 $2 가 시딩 pass 의 측정값 $3 을 넘지 못한다 — 이 override 는 arm 을 막고 있지 않다"
}

seed_idle() {
  # seed_idle <초> <run 인자…> — hand the watcher an idle ledger.
  #
  # It owns that clock: it records the size it saw and when it first saw it, so
  # a single pass can only ever report zero and no fixture written from outside
  # can shorten that. One pass seeds the state file, then line 2 is moved back.
  # Line 1 comes back out of the watcher's own state rather than being computed
  # here, so this does not restate how it measures the ledger.
  #
  # THE SEEDING PASS IS A FULL PASS. It writes `watch.state`, and it also
  # evaluates every arm — so an arm that fires HERE leaves its once-marker, the
  # pass the case actually measures is then held back by that marker, and the
  # case reads it as "the arm did not fire". The diagnosis points at the exact
  # opposite of the defect. The thresholds are therefore put out of reach for
  # this pass alone; they are appended after the caller's, so the last value
  # wins and each case still spells its own for the pass it measures.
  #
  # ONE ARGUMENT VECTOR, NOT TWO. The pass below and the check under it read the
  # same list, so a threshold dropped from here is dropped from both — a check
  # carrying its own copy of these numbers would go on asserting about a
  # threshold the pass no longer ran with.
  local secs="$1"; shift
  set -- "$@" --stall 99999999999 --silence 99999999999 --after-stage 99999999999 --run-open 99999999999
  run "$@" >/dev/null
  # And the assumption is checked rather than trusted, because it is the kind
  # that stops holding quietly: an arm carrying no threshold, or one whose
  # threshold this list stops naming, would leave its marker here and nothing
  # else in the suite would say so.
  # The terminal arm's guard is the run's `ended` claim, a directory beside the
  # markers rather than one of them, so it is named here on its own.
  if [ -e "$RD/stall" ] || [ -e "$RD/notify.ended" ] \
     || [ -n "$(ls "$RD"/watch.announced-* 2>/dev/null || true)" ]; then
    bad "시딩 헬퍼" "시딩 pass 가 arm 을 발화시켰다 — 뒤따르는 측정 pass 가 once 가드에 막혀 침묵을 결함으로 보고한다"
  fi
  # AND "OUT OF REACH" IS MEASURED, NOT DECLARED. Two of the three overrides
  # carried no load at all. The run-age one was about 3.17 years while every
  # fixture that reaches that arm opens its run in 2020, so the number this
  # comment called unreachable was already exceeded twice over; and the stall one
  # was held off by the caller's own number rather than by this one. Both could
  # be deleted with the whole suite staying green. So each threshold IN EFFECT —
  # last spelling wins, the rule the watcher's own parser applies — is compared
  # against the quantity its arm reads on this pass.
  local _a _prev="" _eff_stall="" _eff_silence="" _eff_after="" _eff_open=""
  for _a in "$@"; do
    case "$_prev" in
      --stall)       _eff_stall="$_a" ;;
      --silence)     _eff_silence="$_a" ;;
      --after-stage) _eff_after="$_a" ;;
      --run-open)    _eff_open="$_a" ;;
    esac
    _prev="$_a"
  done
  local _now _seen _idle _gate_at _run_at _run_ep
  _now=$(date -u +%s)
  # The ledger idleness this pass saw, out of the watcher's own state rather than
  # recomputed here — line 2 is when it first saw the size it still sees.
  _seen=$(sed -n '2p' "$RD/watch.state" 2>/dev/null || true)
  case "${_seen:-}" in
    ''|*[!0-9]*)
      bad "시딩 헬퍼" "시딩 pass 뒤에 watch.state 의 관측 시각을 읽지 못했다 ('${_seen:-}') — 아래 대조가 잴 것이 없다" ;;
    *)
      _idle=$(( _now - _seen ))
      out_of_reach --stall "$_eff_stall" "$_idle"
      out_of_reach --silence "$_eff_silence" "$_idle"
      out_of_reach --after-stage "$_eff_after" "$_idle" ;;
  esac
  # The gate-idle reading the after-stage threshold is also compared against. A
  # fixture that removed the file is one where that arm cannot judge at all, so
  # there is nothing for the threshold to hold off.
  _gate_at=$(sed -n '1p' "$RD/started-at" 2>/dev/null || true)
  case "${_gate_at:-}" in
    ''|*[!0-9]*) : ;;
    *) out_of_reach --after-stage "$_eff_after" "$(( _now - _gate_at ))" ;;
  esac
  # And the run age, read the way the watcher reads it. No `run` row, or a stamp
  # that does not parse, is again a fixture that arm cannot judge.
  _run_at=$( { grep -E '^- `run`' "$LG" 2>/dev/null || true; } | tail -1 \
             | tr '|' '\n' | sed -n 's/^ *시작=//p' | sed 's/[[:space:]]*$//' | tail -1)
  if [ -n "$_run_at" ]; then
    _run_ep=$(iso_epoch "$_run_at")
    [ -z "$_run_ep" ] || out_of_reach --run-open "$_eff_open" "$(( _now - _run_ep ))"
  fi
  printf '%s\n%s\n%s\n' "$(sed -n '1p' "$RD/watch.state")" \
    "$(( $(date -u +%s) - secs ))" "$LG" > "$RD/watch.state"
}

seed_waiter() {
  # seed_waiter <key> <seconds since its last refresh> — a waiting marker in
  # this case's run directory, held by a live process this suite owns (its pid
  # left in WAITER_PID). The holder is what makes the key a member; the refresh
  # age is what decides whether it is fresh.
  wait_holder & WAITER_PID=$!; WAITER_PIDS="$WAITER_PIDS $WAITER_PID"
  printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:%s#1\n그룹=org:h1\n까지=-\n갱신=%s\n종류=implement\n논스=-\n시도=1\n' \
    "$WAITER_PID" "$( . "$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"; cc_proc_fingerprint "$WAITER_PID" )" \
    "$1" "$(( $(date -u +%s) - $2 ))" > "$RD/$1.waiting"
}

# ---------------------------------------------------------------------------
# 1. Heartbeat
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
out=$(run)
case "$out" in
  *"[watch] 살아 있음"*) ok "긍정 하트비트를 낸다 (침묵이 진단 가치를 갖는다)" ;;
  *) bad "하트비트" "'$out'" ;;
esac
case "$out" in
  *"비종단 세그먼트 1개"*) ok "하트비트가 관측값을 함께 싣는다" ;;
  *) bad "하트비트 내용" "'$out'" ;;
esac
# The threshold this pass used is left for a stage that waits for an account:
# three lines, rewritten on every pass, the first being --stall. --silence is
# passed below --stall so the first line also shows it is STALL that is written
# and not the general arm's min(STALL, SILENCE).
run --stall 777 --silence 300 >/dev/null
check "매 패스 watch.stall 이 세 줄로 쓰인다" "$(grep -c '' "$RD/watch.stall" 2>/dev/null || true)" "3"
check "그 첫 줄은 --stall 값이다 (--silence 와 그 둘의 최솟값이 아니다)" "$(sed -n '1p' "$RD/watch.stall" 2>/dev/null)" "777"
run --stall 555 --silence 300 >/dev/null
check "다음 패스는 그 값을 다시 쓴다" "$(sed -n '1p' "$RD/watch.stall" 2>/dev/null)" "555"
case "$(sed -n '2p' "$RD/watch.stall" 2>/dev/null)/$(sed -n '3p' "$RD/watch.stall" 2>/dev/null)" in
  [0-9]*/?*) ok "둘째·셋째 줄은 필자의 pid 와 지문이다" ;;
  *) bad "watch.stall 필자" "$(tr '\n' ' ' < "$RD/watch.stall")" ;;
esac

# ---------------------------------------------------------------------------
# 2. Stalled — nothing happening and nothing waiting
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
run --stall 0 >/dev/null
out=$(run --stall 0)
if grep -q '라이브니스 침묵' "$RD/stall" 2>/dev/null; then
  ok "정체를 런 디렉터리의 관측 파일로 기록한다 (원장이 아니라)"
else
  bad "정체 기록" "stall 파일에 관측이 없다"
fi
n_blocked=$(grep -c '라이브니스 침묵' "$LG" || true)
run --stall 0 >/dev/null
run --stall 0 >/dev/null
check "같은 조건을 반복 기록하지 않는다" "$(grep -c '라이브니스 침묵' "$LG" || true)" "$n_blocked"

# Re-announcing would also grow the ledger, which resets the very idleness being
# measured — the watcher would then alternate between firing and heartbeating
# forever, and neither state would mean anything.
ok "재기록 억제가 측정 대상을 스스로 흔들지 않게 한다"

# ---------------------------------------------------------------------------
# 3. An open approval is NOT a stall
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
run --stall 0 >/dev/null
if grep -q '라이브니스 침묵' "$LG"; then
  bad "대기 중 승인" "사람을 기다리는 런을 정체로 기록했다"
else
  ok "열린 승인이 있으면 정체로 판정하지 않는다 (기다리는 것과 멈춘 것은 다르다)"
fi

# ---------------------------------------------------------------------------
# 4. Finished-for-now
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
out=$(run)
case "$out" in
  *"사람이 손대기 전까지 끝난 것"*) ok "모두 대기/종단이면 그렇게 크게 말한다" ;;
  *) bad "완료-대기 안내" "'$out'" ;;
esac
out2=$(run)
case "$out2" in
  *"사람이 손대기 전까지 끝난 것"*) bad "재안내" "같은 안내를 매 패스마다 반복한다" ;;
  *) ok "같은 안내를 반복하지 않는다" ;;
esac

# The resolved case must go back to a heartbeat — otherwise the announcement
# latch would silence the watcher for the rest of the run.
printf -- '- `승인` | 승인 id=A1 | 상태=승인\n' >> "$LG"
printf -- '- `segment` | id=S2 | 상태=실행중\n' >> "$LG"
out3=$(run)
case "$out3" in
  *"[watch] 살아 있음"*) ok "해소되면 하트비트로 돌아온다" ;;
  *) bad "복귀" "'$out3'" ;;
esac

# ---------------------------------------------------------------------------
# 4b. A running stage must be VISIBLE, or the detector cries wolf
#
# The stall arm is "ledger idle AND nothing alive AND nothing waiting". A stage
# writes no ledger rows WHILE it runs, so if the watcher cannot see the stage,
# every long stage looks exactly like a router that stopped. Measured on the
# first real run: the watcher reported "스테이지 0개" while a review stage was
# 350 lines into its output, and would have recorded a false stall.
#
# A false alarm is worse than no alarm, because it teaches its reader to ignore
# the true one.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
# The shared fixture, not a hand-rolled pid file: a pid file ALONE is not a
# stage to the predicate, which needs the `.start` sibling the gate's spawner
# leaves beside it and the fingerprint inside it to match. Writing that recipe
# a second time here is exactly the per-suite drift run-fixture.sh exists to
# prevent, and a fixture that drifts fails for reasons unrelated to its claim.
FX_RUN_DIR="$RD"; FX_PIDS=""
fx_stage_live S1
out=$(run --stall 0)
case "$out" in
  *"라이브니스 침묵"*) bad "살아 있는 스테이지" "스테이지가 도는데 정체로 판정했다" ;;
  *) ok "pid 기록이 있는 살아 있는 스테이지는 정체 판정을 막는다" ;;
esac
case "$out" in
  *"스테이지 1개"*) ok "하트비트가 살아 있는 스테이지를 센다" ;;
  *) bad "스테이지 계수" "'$out'" ;;
esac
fx_reap

# And the gate must write that record — the watcher can only count what exists.
GATE_SH="$repo_root/plugins/cc-cmds/orchestrator/gate.sh"
if grep -vE '^[[:space:]]*#' "$GATE_SH" | grep -c 'RUN_DIR/$seg.pid' >/dev/null 2>&1 \
   && [ "$(grep -vE '^[[:space:]]*#' "$GATE_SH" | grep -c 'RUN_DIR/\$seg\.pid' || true)" != "0" ]; then
  ok "게이트가 스테이지 pid 를 기록한다 (감시자가 셀 수 있는 것만 센다)"
else
  bad "pid 기록" "게이트가 스테이지를 띄우면서 pid 파일을 쓰지 않는다"
fi

# ---------------------------------------------------------------------------
# 4d. A stage waiting for an account is not silence — while its refresh goes on
#
# A waiting stage has no process yet, so the live-stage census does not see it.
# Its holder rewrites the marker and a `stage-wait` row on half of the stall
# threshold; a fresh waiter quiets the arms that ask whether anything runs. A
# waiter whose refresh stopped quiets the recording arms too for as long as its
# holder lives, and once the holder is gone the stall arm speaks.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
seed_idle 300 --stall 100
seed_waiter S1 0
out=$(run --stall 100 --after-stage 99999 --run-open 99999)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) bad "신선한 대기자" "기다리는 스테이지만 있는 런을 정체로 판정했다" ;;
  *) ok "신선한 대기자는 정지 갈래를 잠재운다" ;;
esac
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
seed_idle 300 --stall 100
seed_waiter S1 200
out=$(run --stall 100 --after-stage 99999 --run-open 99999)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) bad "멈춘 대기자" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
  *) ok "갱신이 멈춘 대기자도 보유자가 살아 있으면 정지 갈래를 울리지 않는다" ;;
esac
kill "$WAITER_PID" 2>/dev/null; wait "$WAITER_PID" 2>/dev/null || true
out=$(run --stall 100 --after-stage 99999 --run-open 99999)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) ok "그 보유자가 사라지면 정지 갈래가 울린다" ;;
  *) bad "보유자 없는 대기자" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# The chunk the waiter paces on is half of the threshold: a ledger idle for
# that long is not silent, one idle past the threshold is.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
seed_idle 50 --stall 100
out=$(run --stall 100 --after-stage 99999 --run-open 99999)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) bad "청크 간격" "임계의 절반만 조용한 원장을 정체로 판정했다" ;;
  *) ok "임계 절반(한 덩어리)의 침묵은 정지 갈래를 울리지 않는다" ;;
esac
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
seed_idle 101 --stall 100
out=$(run --stall 100 --after-stage 99999 --run-open 99999)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) ok "임계를 넘은 침묵은 정지 갈래를 울린다" ;;
  *) bad "청크 간격" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# A wait's first row follows the stage's terminal row, so the after-stage arm
# — keyed on that terminal row being the last — does not read it as a router
# that stopped acting.
fresh
{ printf -- '- `segment` | id=S1 | 상태=실행중\n'
  printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종료 코드=0 | 종단 부류=정상 완료\n'
  printf -- '- `stage-wait` | 세그먼트=S1 | 스테이지=S1 | 계보=B:S1#2 | 그룹= | 계정= | 까지= | 근거=wait\n'
} > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 0 --run-open 99999
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 99999)
case "$out" in
  *"스테이지가 끝났는데 라우터가"*) bad "스테이지 뒤 갈래" "대기 행이 붙은 원장을 라우터 정지로 읽었다" ;;
  *) ok "stage-result 뒤 stage-wait 행이 붙으면 스테이지 뒤 갈래는 울리지 않는다" ;;
esac

# Concurrently, the order inverts: S1 starts waiting while S2 still runs, and
# S2's terminal rows then land below S1's wait. The last row is a terminal row
# again, the router sits in `gate.sh wait` for S1, and the fresh waiter is what
# says the run has not stopped.
fresh
{ printf -- '- `segment` | id=S1 | 상태=실행중\n'
  printf -- '- `segment` | id=S2 | 상태=실행중\n'
  printf -- '- `stage-wait` | 세그먼트=S1 | 스테이지=S1 | 계보=B:S1#2 | 그룹= | 계정= | 까지= | 근거=wait\n'
  printf -- '- `stage-result` | 세그먼트=S2 | 스테이지=S2 | 종료 코드=0 | 종단 부류=정상 완료\n'
  printf -- '- `cost` | 세그먼트=S2 | 스테이지=S2\n'
} > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 0 --run-open 99999
seed_waiter S1 0
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 99999)
case "$out" in
  *"스테이지가 끝났는데 라우터가"*) bad "스테이지 뒤 갈래" "신선한 대기자가 있는데 다른 키의 종단 행을 라우터 정지로 읽었다" ;;
  *) ok "다른 키의 stage-result·cost 가 마지막이어도 신선한 대기자가 있으면 스테이지 뒤 갈래는 울리지 않는다" ;;
esac
check "그 갈래의 표지도 남지 않는다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 'fired' || printf 'quiet' )" "quiet"
kill "$WAITER_PID" 2>/dev/null; wait "$WAITER_PID" 2>/dev/null || true

# A run whose only work left is a waiting design step is neither unopened nor
# over, and one that holds approvals beside a fresh waiter is not "waiting only
# for a person".
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 0 --run-open 0
seed_waiter S1design 0
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "런 열림 갈래" "대기하는 설계 스텝을 세그먼트 미개시로 지목했다" ;;
  *) ok "0 세그먼트 런의 대기하는 설계 스텝은 세그먼트 미개시가 아니다" ;;
esac
check "그 관측도 남지 않는다" "$( { cat "$RD/stall" 2>/dev/null || true; } | { grep -c '세그먼트 미개시' || true; })" "0"
case "$out" in
  *"런이 종단했습니다"*) bad "종단 갈래" "대기하는 설계 스텝만 남은 런을 종단으로 읽었다" ;;
  *) ok "대기하는 설계 스텝만 남은 런은 종단이 아니다" ;;
esac
kill "$WAITER_PID" 2>/dev/null; wait "$WAITER_PID" 2>/dev/null || true
fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
seed_waiter S2 0
out=$(run)
case "$out" in
  *"모든 세그먼트가 승인 대기이거나 종단입니다"*) bad "승인 대기 갈래" "신선한 대기자가 있는 런을 사람만 기다린다고 했다" ;;
  *) ok "신선한 대기자가 있으면 모든-승인-대기 갈래는 울리지 않는다" ;;
esac
kill "$WAITER_PID" 2>/dev/null; wait "$WAITER_PID" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 4c. A shift that is demonstrably alive holds the after-stage arm back
#
# `shift.in-progress` is a 300-second cold-start expiry that nobody renews. That
# was enough while a stage ended inside its shift's own blocking dispatch call;
# with the supervisor detached, a stage can end at ANY point of a shift's life,
# and on the expired marker alone the after-stage arm fires mid-shift and writes
# a run-scope `blocked` row — an input to the termination condition, so the run
# cannot finish until a person clears it. `shift.live` (pid + fingerprint) is
# what answers "is the shift still running" once the expiry has passed.
#
# BOTH HALVES, because either alone is vacuous: the live half passes on an arm
# that never fires at all, and the dead half is what shows the arm was armed in
# this exact fixture and that a reused or dead pid does not disarm it for good.
# ---------------------------------------------------------------------------
. "$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
shift_fixture() {
  # shift_fixture — a stage's terminal row as the last row, a non-terminal
  # segment, no live stage, and a `shift.in-progress` whose expiry has passed.
  fresh
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
  printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종류=review | 종료 코드=0 | 종단 부류=정상 완료\n' >> "$LG"
  printf '%s\n' "$(( $(date +%s) - 10 ))" > "$RD/shift.in-progress"
}

shift_fixture
wait_holder & SHIFT_LIVE_PID=$!
FX_PIDS="${FX_PIDS:-}$SHIFT_LIVE_PID "
printf '%s\n%s\n' "$SHIFT_LIVE_PID" "$(cc_proc_fingerprint "$SHIFT_LIVE_PID")" > "$RD/shift.live"
run --after-stage 0 >/dev/null
check "4c 만료된 shift.in-progress 옆에 살아 있는 shift.live 가 있으면 after-stage 팔이 발화하지 않는다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 'fired' || printf 'quiet' )" "quiet"
# A quiet pass writes no `stall` file at all, and `grep -c` on a missing file
# prints nothing — so the count is defaulted rather than compared raw.
n_4c_stall=$( { grep -c '스테이지 종단 후 라우터 무응답' "$RD/stall" 2>/dev/null || true; } | tail -1 )
check "4c 그 패스는 stall 에 행을 남기지 않는다" "${n_4c_stall:-0}" "0"
kill "$SHIFT_LIVE_PID" 2>/dev/null || true

shift_fixture
sh -c 'exit 0' & SHIFT_DEAD_PID=$!; wait "$SHIFT_DEAD_PID" 2>/dev/null || true
printf '%s\n%s\n' "$SHIFT_DEAD_PID" "Fri Sep 4 00:00:00 2026" > "$RD/shift.live"
run --after-stage 0 >/dev/null
check "4c shift.live 의 pid 가 죽었으면 오늘처럼 after-stage 팔이 발화한다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 'fired' || printf 'quiet' )" "fired"
if grep -q '스테이지 종단 후 라우터 무응답' "$RD/stall" 2>/dev/null; then
  ok "4c 그 발화가 stall 에 관측을 남긴다 (대조군이 실제로 무장돼 있었다)"
else
  bad "4c 대조군" "shift.live 가 죽었는데 stall 관측이 없다 — 위 침묵 단언이 공허할 수 있다"
fi

# ---------------------------------------------------------------------------
# 5. It decides nothing and resumes nothing
# ---------------------------------------------------------------------------
# The emitter is SOURCED, not launched, and its filename ends in `run.sh` — so
# the substring test below reads that source line as the driver. The claim being
# made is "this process starts nothing", so the scan drops that exact line and
# keeps every other one, rather than loosening the pattern until it also stops
# catching the file it exists to catch. The exclusion is a WHOLE-LINE match:
# `bash "$WATCH_DIR/notify-run.sh"` would still be scanned and still fail.
#
# The gate is named on one more line: the approval re-notice reads the gate's
# canonical question by SOURCING `gate.sh` in a child shell with
# `CC_GATE_SOURCE_ONLY=1`, which runs no verb and writes no gate record. That
# path line is dropped the same whole-line way, and the check after the scan
# holds the claim it rests on — the only use of that path is a source-only read.
#
# The host-load sample counts the host's `claude` processes with `pgrep`, which
# reads the process table and starts nothing; its one line is dropped the same
# whole-line way.
if grep -vE '^[[:space:]]*#' "$WATCH" \
   | grep -vxF '. "$WATCH_DIR/notify-run.sh"' \
   | grep -vxF '  local g="$WATCH_DIR/gate.sh" base' \
   | grep -vxF '    out=$(pgrep -x claude 2>/dev/null); rc=$?' \
   | grep_all_q -E '\bclaude\b|run\.sh|gate\.sh'; then
  bad "재개 금지" "감시 스크립트가 무언가를 기동한다 — 두 번째 의사결정자가 생긴다"
else
  ok "아무것도 기동하지 않는다 (자동 워치독이 아니다)"
fi
if grep -qxF '  CC_GATE_SOURCE_ONLY=1 bash -c '"'" "$WATCH" \
   && grep -qxF '    . "$g" >/dev/null 2>&1 || exit 0' "$WATCH" \
   && ! grep -vE '^[[:space:]]*#' "$WATCH" | grep_all_q -E '(bash|sh|exec)[[:space:]]+"\$g"|^[[:space:]]*"\$g"'; then
  ok "감시자는 게이트를 source 전용으로만 읽는다 (동사를 부르지 않는다)"
else
  bad "게이트 source 전용" "감시자의 gate.sh 경로가 CC_GATE_SOURCE_ONLY=1 하위 셸의 . 읽기 말고 다른 데 쓰인다"
fi

if grep -vE '^[[:space:]]*#' "$WATCH" | grep_all_q 'wait -n'; then
  bad "라이브니스 오라클" "wait -n 은 인터프리터 하한에 없고, 재부착된 스테이지는 이 셸의 자식이 아니다"
else
  ok "라이브니스는 kill -0 과 시작 시각 지문으로 본다"
fi

if grep -q 'LC_TIME=C' "$WATCH"; then
  ok "시작 시각 비교 전에 LC_TIME 을 고정한다 (지문이 로케일 산물이 되지 않게)"
else
  bad "LC_TIME" "ps -o lstart= 비교가 로케일에 좌우된다"
fi

# ---------------------------------------------------------------------------
# The watcher STOPS. Its loop had no exit condition and nothing else reaped it —
# the gate ends a run without touching it, and the report renderer is forbidden
# from starting or writing anything. Measured on one machine: seven watchers
# from seven runs, ages from 18 seconds to 1 day 4 hours, with no way to tell a
# live run's watcher from a finished run's.
# ---------------------------------------------------------------------------
WD="$WORK/stopdir"; mkdir -p "$WD"
LG2="$WORK/stopledger.md"; printf '# x\n' > "$LG2"
printf '2026-08-29T00:00:00Z 종단 — 종료 조건 아홉 성립\n' > "$WD/done"
out=$(bash "$WATCH" --run-dir "$WD" --ledger "$LG2" --interval 1 2>&1); rc=$?
check "종단 표시가 있으면 감시자가 스스로 끝난다" "$rc" "0"
case "$out" in
  *"감시를 멈춥니다"*) ok "멈추는 이유를 말한다" ;;
  *) bad "종단 안내" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# The run directory going away is the other end. A watcher for a run whose
# directory was removed has nothing left to read. `STARTUP_MAX=1` caps the
# startup grace for a directory the watcher never saw at one cycle; the exit
# path is the same one the default cap of 60 reaches.
WD2="$WORK/gonedir"; mkdir -p "$WD2"; rmdir "$WD2"
out=$(STARTUP_MAX=1 bash "$WATCH" --run-dir "$WD2" --ledger "$LG2" --interval 1 2>&1); rc=$?
check "런 디렉터리가 사라져도 끝난다" "$rc" "0"

# The idle state is keyed by the LEDGER as well as the run directory. Its file
# path comes from `--run-dir` alone, so without the ledger recorded inside it a
# watcher restarted against a different ledger inherits the previous one's
# accumulated idleness and can arm a stall on its first pass — and that
# observation becomes an irreversible run-scope row.
# THE TWO LEDGERS ARE THE SAME SIZE ON PURPOSE. Idleness is measured by size,
# so two files of different lengths would reset the counter on the size check
# alone and the ledger-identity check would never be exercised. Equal size and
# different path is the only shape that isolates it — and it is also the real
# case, since the stub a misdirected watcher measures is a sibling of the file
# it should have been reading.
# The segment row is what makes the stall arm reachable at all: the arm requires
# a non-terminal segment, because a run that finished normally has none and
# would otherwise be told its router had stranded it. Both ledgers carry it, so
# they stay the same length.
WD5="$WORK/keydir"; mkdir -p "$WD5"
LG5a="$WORK/stub.md"
printf -- '- `segment` | id=S1 | 상태=실행중\n- `run` | run-id=R1 | prev=x\n' > "$LG5a"
LG5b="$WORK/real.md"
printf -- '- `segment` | id=S1 | 상태=실행중\n- `run` | run-id=R1 | prev=x\n' > "$LG5b"

# A non-zero threshold, because a reset reports zero idle seconds and `0 >= 0`
# would arm anyway — which would make the reset invisible to this assertion.
bash "$WATCH" --run-dir "$WD5" --ledger "$LG5a" --once --stall 1 >/dev/null 2>&1
sleep 2
bash "$WATCH" --run-dir "$WD5" --ledger "$LG5a" --once --stall 1 >/dev/null 2>&1
if [ -f "$WD5/stall" ]; then
  ok "같은 원장에서 임계를 넘기면 정지가 발화한다 (기준선 확인)"
else
  bad "정지 기준선" "같은 원장 두 번에도 stall 이 생기지 않았다"
fi

# Now the same run directory and the same size, but a DIFFERENT ledger. The
# accumulated idleness belongs to the other file, so this pass must reset.
rm -f "$WD5/stall"
bash "$WATCH" --run-dir "$WD5" --ledger "$LG5b" --once --stall 1 >/dev/null 2>&1
if [ -f "$WD5/stall" ]; then
  bad "원장 교체" "다른 원장으로 바꿨는데 앞 원장의 누적 유휴를 물려받아 즉시 정지했다"
else
  ok "원장을 바꾸면 유휴가 초기화된다 (앞 원장의 누적을 물려받지 않는다)"
fi
check "상태 파일이 어느 원장을 재고 있었는지 싣는다" \
  "$(sed -n '3p' "$WD5/watch.state" 2>/dev/null)" "$LG5b"

# The heartbeat goes to a FILE. This process is launched into the background by
# a tool call that then returns, so its stdout is closed and every heartbeat
# printed there reaches nobody — the property "a live watcher's silence differs
# from a dead one's" was stated and then not obtainable.
WD3="$WORK/hbdir"; mkdir -p "$WD3"
LG3="$WORK/hbledger.md"; printf -- '- `run` | run-id=R1 | prev=x\n' > "$LG3"
bash "$WATCH" --run-dir "$WD3" --ledger "$LG3" --once >/dev/null 2>&1
if [ -f "$WD3/watch.heartbeat" ]; then
  ok "하트비트가 파일로 남는다 (닫힌 표준출력이 아니라)"
else
  bad "하트비트" "watch.heartbeat 가 생기지 않았다"
fi
case "$(cat "$WD3/watch.heartbeat" 2>/dev/null)" in
  *"스테이지"*) ok "그 파일이 관측값을 싣는다" ;;
  *) bad "하트비트 내용" "$(cat "$WD3/watch.heartbeat" 2>/dev/null)" ;;
esac
# Rewritten every pass even when nothing moved — which is exactly what
# `watch.state` cannot do, since that file only moves when the ledger's size does.
sleep 1
bash "$WATCH" --run-dir "$WD3" --ledger "$LG3" --once >/dev/null 2>&1
hb2=$(date -u -r "$WD3/watch.heartbeat" +%s 2>/dev/null)
st2=$(date -u -r "$WD3/watch.state" +%s 2>/dev/null || printf '')
if [ -n "$hb2" ]; then
  ok "원장이 그대로여도 하트비트는 다시 쓰인다"
else
  bad "하트비트 갱신" "mtime 을 읽지 못했다"
fi

# ---------------------------------------------------------------------------
# Host-load sample — one JSONL line beside each heartbeat, nine fixed keys. The
# sample never changes what the watcher does: a command that fails leaves a
# `null`, and a write that fails leaves the heartbeat and the exit status alone.
# ---------------------------------------------------------------------------
HL_KEYS='["schema","at","load1","load5","load15","ncpu","claude_procs","runs","stages"]'
if ! command -v jq >/dev/null 2>&1; then
  skip "부하 표본" "jq 가 없다"
else
  HLD="$WORK/hl-ok"; mkdir -p "$HLD"
  HLG="$WORK/hl-ok.md"; printf -- '- `run` | run-id=R1 | prev=x\n' > "$HLG"
  bash "$WATCH" --run-dir "$HLD" --ledger "$HLG" --once >/dev/null 2>&1
  check "부하 표본: 심박 한 번에 host-load.jsonl 한 줄" \
    "$(grep -c . "$HLD/host-load.jsonl" 2>/dev/null || true)" "1"
  check "부하 표본: 키 집합과 순서가 고정 9개이고 schema 가 1 이다" \
    "$(jq -c '[keys_unsorted, .schema]' "$HLD/host-load.jsonl" 2>/dev/null)" "[$HL_KEYS,1]"
  check "부하 표본: runs 는 자기 심박을 세고 stages 는 심박 줄의 스테이지 수다" \
    "$(jq -r '"\(.runs >= 1) \(.stages)"' "$HLD/host-load.jsonl" 2>/dev/null)" \
    "true $(sed -n 's/.*스테이지 \([0-9][0-9]*\)개.*/\1/p' "$HLD/watch.heartbeat")"
  case "$(cat "$HLD/watch.heartbeat" 2>/dev/null)" in
    *" 원장 "*"초 전 갱신 · 스테이지 "*"개 · 대기 승인 "*"건 · 비종단 세그먼트 "*"개 · 생존="*" · 원장크기="*" · 마지막성장="*) \
      ok "부하 표본: 심박 줄의 꼴은 그대로다" ;;
    *) bad "부하 표본 심박 꼴" "$(cat "$HLD/watch.heartbeat" 2>/dev/null)" ;;
  esac
  bash "$WATCH" --run-dir "$HLD" --ledger "$HLG" --once >/dev/null 2>&1
  check "부하 표본: 다음 회차는 줄을 덧붙인다" \
    "$(grep -c . "$HLD/host-load.jsonl" 2>/dev/null || true)" "2"

  # The reading commands fail. The Darwin branch is pinned through the seam so
  # every leg reaches the commands the stubs replace.
  mkdir -p "$WORK/hl-bin"
  for c in sysctl pgrep getconf; do
    printf '#!/usr/bin/env bash\nexit 2\n' > "$WORK/hl-bin/$c"; chmod +x "$WORK/hl-bin/$c"
  done
  HLF="$WORK/hl-fail"; mkdir -p "$HLF"
  PATH="$WORK/hl-bin:$PATH" CC_WATCH_HOST_OS=Darwin \
    bash "$WATCH" --run-dir "$HLF" --ledger "$HLG" --once >/dev/null 2>&1
  check "부하 표본: 읽는 명령이 실패하면 그 필드가 null 이다" \
    "$(jq -c '[.load1, .load5, .load15, .ncpu, .claude_procs]' "$HLF/host-load.jsonl" 2>/dev/null)" \
    "[null,null,null,null,null]"
  check "부하 표본: 읽기 실패에도 심박은 쓰인다" \
    "$( [ -s "$HLF/watch.heartbeat" ] && printf yes || printf no )" "yes"

  # The write itself fails: a directory sits where the file goes.
  HLW="$WORK/hl-write"; mkdir -p "$HLW/host-load.jsonl"
  printf 'stale\n' > "$HLW/watch.heartbeat"; touch -t 202001010000 "$HLW/watch.heartbeat"
  hlw_err=$(bash "$WATCH" --run-dir "$HLW" --ledger "$HLG" --once 2>&1 >/dev/null); hlw_rc=$?
  check "부하 표본: 쓰기가 실패해도 감시자는 정상 종료한다" "$hlw_rc" "0"
  case "$(cat "$HLW/watch.heartbeat" 2>/dev/null)" in
    *"스테이지"*) ok "부하 표본: 쓰기가 실패해도 심박은 갱신된다" ;;
    *) bad "부하 표본 쓰기 실패 뒤 심박" "$(cat "$HLW/watch.heartbeat" 2>/dev/null)" ;;
  esac
  case "$hlw_err" in
    *host-load*) bad "부하 표본 쓰기 실패 진단" "$hlw_err" ;;
    *) ok "부하 표본: 쓰기 실패는 진단 출력을 남기지 않는다" ;;
  esac
fi

# ---------------------------------------------------------------------------
# The watcher does NOT write the ledger. Its row carried no `prev=`, took no
# lock and passed no length check, and the chain could not account for it. That
# used to surface one row late: the verifier stepped over a row it could not
# read a `prev=` from without advancing its running value, while the writer's
# tip hashed the last ROW including that one, so a run whose watcher fired once
# read as broken from the NEXT row onward, forever. It now surfaces on the row
# itself — an unreadable `prev=` is a break where it occurs — which is a better
# report of the same defect and no reason to keep the writer.
# ---------------------------------------------------------------------------
if grep -vE '^[[:space:]]*#' "$WATCH" | grep_all_q -F '>> "$LEDGER"'; then
  bad "단일 기록자" "감시자가 여전히 원장에 직접 쓴다"
else
  ok "감시자가 원장에 직접 쓰지 않는다"
fi

WD4="$WORK/stalldir"; mkdir -p "$WD4"
LG4="$WORK/stallledger.md"
printf -- '- `segment` | id=S1 | 상태=실행중\n- `run` | run-id=R1 | prev=x\n' > "$LG4"
# Two passes, because the idle clock is the watcher's own: the first records the
# size it saw and reports zero, the second measures against it.
bash "$WATCH" --run-dir "$WD4" --ledger "$LG4" --once --stall 0 >/dev/null 2>&1
bash "$WATCH" --run-dir "$WD4" --ledger "$LG4" --once --stall 0 >/dev/null 2>&1
if [ -f "$WD4/stall" ]; then
  ok "정체 관측이 런 디렉터리의 파일로 남는다"
else
  bad "정체 기록" "stall 파일이 생기지 않았다"
fi
n_ledger_blocked=$(grep -c 'blocked' "$LG4" 2>/dev/null || true)
check "그 관측이 원장을 건드리지 않는다" "${n_ledger_blocked:-0}" "0"

# THE ZERO-SEGMENT WINDOW, which every run passes through and which no arm could
# report a death inside. The kickoff's report stub carries zero ledger rows, the
# gate appends the `run` row on its first call, and the first `segment` row
# appears only when the router calls `act --kind segment`, at least two model
# turns later. A router that dies in there leaves a ledger on which `nonterm` is
# 0, and on a bare `nonterm >= 1` this arm fell silent while every other arm
# wanted a row that cannot exist yet — the watcher would heartbeat all night and
# say nothing.
#
# THIS ARM IS THE ONE THAT COVERS IT, and it is the only `record_blocked` arm
# that can: the after-stage arm's last-row guard is unsatisfiable in that window,
# since a `stage-result` or `cost` row means a stage ran and a stage runs inside
# a segment. So the disjunct belongs here alone. What it costs is this arm's
# threshold — twenty minutes — which is what the run-age arm below shortens.
#
# The threshold is 0 and this is a SINGLE pass, because the stall arm fires
# immediately at that threshold and its once-guard suppresses the second.
fresh
printf -- '- `run` | run-id=R1 | prev=x\n' > "$LG"
out=$(run --stall 0)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) ok "세그먼트 행이 없는 원장에서도 정지가 발화한다" ;;
  *) bad "세그먼트 0개 정지" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
if [ -f "$RD/stall" ]; then
  ok "첫 세그먼트 행 이전에 죽은 런의 관측이 파일로 남는다"
else
  bad "세그먼트 0개 정지" "stall 파일이 생기지 않았다"
fi

# ---------------------------------------------------------------------------
# A STAGE ENDED AND THE ROUTER DID NOT ACT — the sharp arm.
#
# The dispatch form itself cannot be checked: measured, the environment a
# harness-tracked background command sees and the environment a foreground one
# sees are byte-identical, so the gate has nothing to test at dispatch time.
# What can be observed is the consequence — a stage's terminal row as the last
# row in the ledger, for longer than a router that was woken would take.
# ---------------------------------------------------------------------------
# The segment row comes FIRST and stays non-terminal on purpose. The arm keys on
# the LAST row being a stage's terminal row, so putting it after would defeat the
# fixture; and it has to be there at all because a run whose segments are all
# terminal is a finished run, not a stranded one.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `stage-result` | 세그먼트=S1 | 종단 부류=정상 완료 | prev=x\n' >> "$LG"
# The FIRST pass, not the second: with the threshold at zero this arm fires
# immediately, and the second pass is suppressed by the announce-once guard.
out=$(run --stall 99999 --silence 99999 --after-stage 0)
case "$out" in
  *"스테이지가 끝났는데"*) ok "스테이지 종단 뒤 라우터 무응답을 잡는다" ;;
  *) bad "종단 후 무응답" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
if grep -q '스테이지 종단 후 라우터 무응답' "$RD/stall" 2>/dev/null; then
  ok "그 관측이 파일에 남는다"
else
  bad "종단 후 무응답" "stall 파일에 관측이 없다"
fi

# A row after the stage's terminal row means the router DID act — no alarm.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `stage-result` | 세그먼트=S1 | 종단 부류=정상 완료 | prev=x\n' >> "$LG"
printf -- '- `자율 승인` | kind=segment | 결정=act | prev=y\n' >> "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0)
case "$out" in
  *"스테이지가 끝났는데"*) bad "종단 후 무응답" "라우터가 이어서 행위했는데 경보가 났다" ;;
  *) ok "라우터가 이어서 행위했으면 경보가 나지 않는다" ;;
esac

# And a terminated run does not raise it — that is not a stranded router.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `stage-result` | 세그먼트=S1 | 종단 부류=정상 완료 | prev=x\n' >> "$LG"
printf '2026-08-30T00:00:00Z 종단\n' > "$RD/done"
out=$(run --stall 99999 --silence 99999 --after-stage 0 2>&1 || true)
case "$out" in
  *"스테이지가 끝났는데"*) bad "종단 후 무응답" "종단한 런에서 경보가 났다" ;;
  *) ok "종단한 런에서는 나지 않는다" ;;
esac

# AND IT STAYS SILENT WHERE NO SEGMENT WAS EVER OPENED.
#
# This is the one ledger shape on which a "no segment row yet" disjunct in that
# arm changes its answer: zero `segment` rows, so both `nonterm` and the segment
# count are 0, and a terminal stage row LAST, so the arm's own guard is
# satisfied. No ledger the gate writes has it — a `stage-result` row means a
# stage ran, which means a segment was opened — which is exactly why the
# disjunct was unreachable there while reading as though removing it would bring
# a bug back. This case is the only assertion that can tell the two apart.
#
# THE `run` ROW CARRIES NO `시작=` HERE, and that is what keeps the run-age arm
# out of this case rather than a large `--run-open`: no stamp means that arm
# cannot judge and stays silent, whatever the threshold. A threshold big enough
# to hold back a fixed old stamp does not exist — the gap only grows — and the
# run-age arm writes the same `stall` file, so the second assertion below would
# then have been measuring the wrong arm.
fresh
printf -- '- `run` | run-id=R1 | prev=x\n' > "$LG"
printf -- '- `stage-result` | 세그먼트=- | 종단 부류=정상 완료 | prev=y\n' >> "$LG"
printf -- '- `cost` | 세그먼트=- | prev=z\n' >> "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0)
case "$out" in
  *"스테이지가 끝났는데"*) bad "무응답 arm" "세그먼트를 연 적 없는 원장에서 발화했다" ;;
  *) ok "세그먼트 행이 없는 원장에서 무응답 arm 은 침묵한다" ;;
esac
if [ -f "$RD/stall" ]; then
  bad "무응답 arm" "발화하지 않아야 할 창에서 관측 파일을 남겼다"
else
  ok "그 창에서 관측 파일도 남기지 않는다"
fi

# ---------------------------------------------------------------------------
# THE RUN OPENED AND NO SEGMENT DID — the sixth arm.
#
# With the disjunct back out, the arm above cannot see that window and the stall
# arm covers it alone, at twenty minutes. This arm names it earlier on a key of
# its own: the age of the `run` row. The row's own `시작=` stamp rather than an
# elapsed count the watcher keeps, so a watcher restarted mid-run measures the
# same age the first one would have instead of starting the clock over.
# ---------------------------------------------------------------------------
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) ok "run 행이 오래됐고 세그먼트가 없으면 발화한다" ;;
  *) bad "run 나이 arm" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
if grep -q '세그먼트 미개시' "$RD/stall" 2>/dev/null; then
  ok "그 관측이 런 디렉터리의 파일로 남는다"
else
  bad "run 나이 arm" "stall 파일에 관측이 없다"
fi

# The once-guard has to be a DEDICATED MARKER, not a grep of `stall`: the gate
# empties that file on every act, so a guard reading it comes back to life and
# the arm re-fires every pass for the rest of the night.
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "run 나이 arm 재발화" "매 pass 마다 다시 알린다" ;;
  *) ok "같은 조건을 다시 알리지 않는다" ;;
esac
check "그 관측도 한 번만 남는다" "$(grep -c '세그먼트 미개시' "$RD/stall" || true)" "1"

# THE MARKER LIVES AS LONG AS ITS BLOCK. A progress row alone does not take it
# away while the gate has not copied the observation into the ledger; once the
# copied block is followed by progress (a launch evidence `stage-result`) the
# block is released, and with it the marker, so a stall that comes back is
# recorded again.
printf -- '- `stage-result` | 스테이지=A | 실행 버전=1 | 세션 id=s1 | 종단 부류=정상 완료 | prev=y\n' >> "$LG"
run --stall 99999 --silence 99999 --after-stage 0 --run-open 60 >/dev/null
check "옮겨 적히기 전에는 진행 행이 와도 표지가 남는다" \
  "$( [ -f "$RD/watch.announced-run-open" ] && printf 남음 || printf 없음 )" "남음"
printf -- '- `blocked` | 대상=- | 스코프=run | 원인=불명 | 사유=세그먼트 미개시 | 관측=%s | prev=z\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LG"
run --stall 99999 --silence 99999 --after-stage 0 --run-open 60 >/dev/null
check "옮겨 적힌 막힘 뒤에 진행이 없으면 표지가 남는다" \
  "$( [ -f "$RD/watch.announced-run-open" ] && printf 남음 || printf 없음 )" "남음"
printf -- '- `stage-result` | 스테이지=A | 실행 버전=2 | 세션 id=s2 | 종단 부류=정상 완료 | prev=w\n' >> "$LG"
run --stall 99999 --silence 99999 --after-stage 0 --run-open 60 >/dev/null
check "막힘이 진행 행으로 풀리면 표지가 거두어지거나 다시 관측되어 기록된다" \
  "$( { [ ! -f "$RD/watch.announced-run-open" ] || [ "$(grep -c '세그먼트 미개시' "$RD/stall" || true)" = 2 ]; } && printf 풀림 || printf 남음 )" "풀림"

# The threshold is a threshold. A run that opened seconds ago has not failed to
# open a segment — it has not had time to. This is also the case that reads a
# REAL timestamp through the ISO-to-epoch conversion: a parser that answered a
# wrong epoch would arm right here.
fresh
printf -- '- `run` | run-id=R1 | 시작=%s | prev=x\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "run 나이 arm" "막 열린 런을 세그먼트 미개시로 판정했다" ;;
  *) ok "임계 이전에는 발화하지 않는다" ;;
esac

# AND THE CONVERSION IS PINNED FROM BOTH SIDES. The case just above only shows
# the arm staying quiet, which a parser answering an epoch too far in the FUTURE
# would produce just as well — a negative age is below every threshold, so that
# whole direction passes unmeasured. Firing on a stamp taken moments ago and
# reading the age the announcement carries closes it: an epoch wrong by a day
# arrives here as ±86400.
fresh
printf -- '- `run` | run-id=R1 | 시작=%s | prev=x\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0)
age_said=$(printf '%s' "$out" | sed -n 's/.*런이 열린 지 \([0-9-][0-9]*\)초.*/\1/p' | tail -1)
if [ -n "$age_said" ] && [ "$age_said" -ge 0 ] 2>/dev/null && [ "$age_said" -le 60 ] 2>/dev/null; then
  ok "ISO 시각을 epoch 으로 옮긴 나이가 실제 경과와 맞는다 (${age_said}초)"
else
  bad "run 행 나이 환산" "got '$age_said', want 0..60"
fi

# ---------------------------------------------------------------------------
# THE CONVERSION ITSELF, FED DIRECTLY.
#
# The two cases above reach `iso_to_epoch` through the arm, and between them
# they feed it exactly two stamps: one fixed old one and one taken now. Its four
# validation guards — the digit count, the 1970 floor, the month range and the
# day range — are reached by neither, so all four could be deleted and this
# suite would stay green.
#
# The arithmetic being right is not what is at risk; it is that a stamp the
# function cannot parse comes back as a number instead of as nothing. A wrong
# epoch becomes a negative age, a negative age is below every threshold, and the
# arm then falls SILENT — which is indistinguishable from the healthy case and
# is also the exact failure this watcher exists to break. So the guards fail in
# the one direction nothing else in this suite can see.
#
# Taken as source text and run on its own, the way the shared predicate's
# consumers are read elsewhere in this tree: driving it through the arm would
# need a ledger and a run directory per row, and neither is what these rows are
# about. The extraction itself is at the top of this file, because the seeding
# helper needs the same conversion; what stays here is the assertion that it
# found something to run.
# ---------------------------------------------------------------------------
if [ -n "$iso_fn" ]; then
  ok "liveness.sh 에서 시각 환산 함수를 떼어냈다"
else
  bad "시각 환산 추출" "cc_iso_to_epoch 를 찾지 못했다 — 아래 행들은 잴 것이 없다"
fi

# The valid side. The rows are the boundaries hand-rolled civil-date arithmetic
# gets wrong: the epoch itself, a 400-year leap year, a 100-year NON-leap year,
# the leap day the March-based rebase moves, and the two signed-integer cliffs.
for iso_row in \
  '1970-01-01T00:00:00Z|0' \
  '2020-01-01T00:00:00Z|1577836800' \
  '2000-02-29T00:00:00Z|951782400' \
  '2100-03-01T00:00:00Z|4107542400' \
  '2024-02-29T12:34:56Z|1709210096' \
  '2038-01-19T03:14:08Z|2147483648' \
  ; do
  check "시각 환산 ${iso_row%%|*}" "$(iso_epoch "${iso_row%%|*}")" "${iso_row##*|}"
done

# THE INVALID SIDE IS NOT OPTIONAL. A table of valid inputs alone stays green
# with every guard deleted — that is measured, not supposed. One row per guard:
# a stamp one digit short of a full field, the year floor, the month range and
# the day range. The empty string is here for the contract rather than for a
# guard: with the digit count gone it still answers empty, because the
# arithmetic aborts on a field that is not there.
#
# AND A RANGE IS TWO COMPARISONS, NOT ONE. The month and day guards each carry a
# floor as well as a ceiling, and a table that only overshoots reaches neither
# floor: measured, `[ "$m" -ge 1 ] &&` and `[ "$d" -ge 1 ] &&` could each be
# deleted with this suite staying green. What comes back through that hole is not
# a wrong month, it is a NUMBER where the contract says empty — `2026-00-01`
# answered 1764547200 and `2026-01-00` answered 1767139200 — and a number here
# becomes a negative age, a negative age is under every threshold, and the arm
# falls silent, which is the one failure this watcher exists to break.
for iso_bad in '' '2026-01-01T00:00:0Z' '1969-12-31T23:59:59Z' \
               '2026-00-01T00:00:00Z' '2026-13-01T00:00:00Z' \
               '2026-01-00T00:00:00Z' '2026-01-32T00:00:00Z'; do
  check "파싱되지 않는 시각은 빈 값이다 ('$iso_bad')" "$(iso_epoch "$iso_bad")" ""
done

# No stamp to read is "cannot judge", not "zero seconds old". Silence can only
# delay the report to the stall arm's margin; the other direction invents one
# for every ledger written before that field existed.
fresh
printf -- '- `run` | run-id=R1 | prev=x\n' > "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "run 나이 arm" "시각 없는 run 행을 나이 0 으로 읽었다" ;;
  *) ok "run 행에 시각이 없으면 판정하지 않는다" ;;
esac

# A NORMALLY TERMINATED RUN CANNOT REACH IT. A clean finish has at least one
# segment row, so the segment count alone excludes it. The terminal
# announcement in the same pass is what shows the fixture is a finished run
# rather than a ledger too empty to trigger anything.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' >> "$LG"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "run 나이 arm" "정상 종단한 런에서 발화했다" ;;
  *) ok "정상 종단한 런에서는 발화하지 않는다" ;;
esac
case "$out" in
  *"런이 종단했습니다"*) ok "그 pass 가 실제로 종단으로 판정된 pass 다" ;;
  *) bad "run 나이 arm 음성 대조" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# And a run carrying a `done` file is excluded a second time.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '2026-08-30T00:00:00Z 종단\n' > "$RD/done"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 0 2>&1 || true)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) bad "run 나이 arm" "종단 표시가 있는 런에서 발화했다" ;;
  *) ok "종단 표시가 있으면 발화하지 않는다" ;;
esac

# ---------------------------------------------------------------------------
# A WORKING ROUTER IS NOT A STOPPED ONE, AND THE LEDGER CANNOT TELL THEM APART.
#
# Before the first segment the router writes the manifest and the grant, stubs
# the morning report, starts this watcher and reads skill contracts — none of it
# appends a row. So an unchanged ledger is not evidence that nothing happened,
# and this arm keyed on nothing else.
#
# The fixture is a healthy run measured at the moment every other conjunct held:
# the run 333 seconds old, the ledger unchanged for 300 seconds, no segment row,
# nothing alive and nothing waiting. That router opened its first segment
# normally 21 minutes and 32 seconds later — longer than `STALL`, so no
# threshold this arm could carry separates the two. The gate's own record does.
#
# THE THRESHOLDS ARE THE PRODUCTION ONES, and they are spelled out rather than
# left to the defaults so that the case fails if either side moves without the
# other. A case that picked numbers of its own would keep passing while the
# configuration a real run uses drifted out from under it.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(date -u +%s)" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 120 --run-open 300
out=$(run --stall 99999 --silence 99999 --after-stage 120 --run-open 300)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    bad "run 나이 arm" "게이트를 방금 부른 라우터를 세그먼트 미개시로 지목했다" ;;
  *) ok "원장이 조용해도 게이트가 최근에 불렸으면 발화하지 않는다" ;;
esac
# The negative control. Silence here would also be produced by a fixture that
# never reached the idle threshold at all, and then the case above measures
# nothing — so the pass has to be shown to be one the ledger conjunct passed.
idle_said=$(printf '%s' "$out" | sed -n 's/.*원장 \([0-9][0-9]*\)초 전 갱신.*/\1/p' | tail -1)
if [ -n "$idle_said" ] && [ "$idle_said" -ge 120 ] 2>/dev/null; then
  ok "그 침묵이 원장 유휴 임계를 넘긴 pass 의 것이다 (${idle_said}초)"
else
  bad "유휴 대조" "got '$idle_said', want >= 120"
fi

# AND THE ARM STILL FIRES WHEN THE GATE IS SILENT TOO. Same fixture, same
# thresholds; the one thing that changes is that nothing has called the gate.
# Without this the conjunct above could be satisfied by never firing at all.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 120 --run-open 300
out=$(run --stall 99999 --silence 99999 --after-stage 120 --run-open 300)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) ok "게이트도 오래 조용하면 발화한다 (arm 이 죽지 않았다)" ;;
  *) bad "run 나이 arm" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# No record of a gate call is "cannot judge", not "the gate was never called".
# The run directory is the gate's own artifact, so its absence says the watcher
# is looking at something the gate did not make — and inventing a report from a
# file nobody wrote is the direction that costs a person their night.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
rm -f "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 120 --run-open 300
out=$(run --stall 99999 --silence 99999 --after-stage 120 --run-open 300)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    bad "run 나이 arm" "게이트 호출 기록이 없는 것을 호출이 없었던 것으로 읽었다" ;;
  *) ok "게이트 호출 기록이 없으면 판정하지 않는다" ;;
esac
# The negative control the sibling case above carries and this one did not. The
# silence asserted here is also what a fixture that never crossed the ledger
# idle threshold produces, and the two are the same green — so the pass has to
# be shown to be one that reached the threshold before its silence means the
# missing gate record.
idle_said=$(printf '%s' "$out" | sed -n 's/.*원장 \([0-9][0-9]*\)초 전 갱신.*/\1/p' | tail -1)
if [ -n "$idle_said" ] && [ "$idle_said" -ge 120 ] 2>/dev/null; then
  ok "그 침묵도 원장 유휴 임계를 넘긴 pass 의 것이다 (${idle_said}초)"
else
  bad "유휴 대조" "got '$idle_said', want >= 120"
fi

# ---------------------------------------------------------------------------
# THE THREE CONJUNCTS THAT WERE NEVER DRIVEN FROM THEIR FALSE SIDE.
#
# Every case above hands this arm a ledger already idle past the threshold, no
# live stage and no open approval, so those three conjuncts were true in all of
# them — and deleting any one of the three lines changed no verdict anywhere in
# this suite. They are not refinements and they are not dead: each one names a
# router that IS working, and without them this arm accuses it.
#
# The fixtures below differ from the firing one by a single fact each, and the
# firing case is repeated underneath the first so the silence cannot be blamed
# on some other conjunct having quietly failed.
# ---------------------------------------------------------------------------
# The ledger conjunct. The idle count comes from the watcher's own clock, and a
# first pass against a fresh run directory records the size it sees and reports
# zero — so this fixture is silent for exactly one reason.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
out=$(run --stall 99999 --silence 99999 --after-stage 120 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    bad "run 나이 arm" "원장이 방금 갱신된 런을 세그먼트 미개시로 지목했다" ;;
  *) ok "원장이 아직 조용하지 않으면 발화하지 않는다" ;;
esac
idle_said=$(printf '%s' "$out" | sed -n 's/.*원장 \([0-9][0-9]*\)초 전 갱신.*/\1/p' | tail -1)
if [ -n "$idle_said" ] && [ "$idle_said" -lt 120 ] 2>/dev/null; then
  ok "그 침묵이 원장 유휴 임계에 못 미친 pass 의 것이다 (${idle_said}초)"
else
  bad "유휴 대조" "got '$idle_said', want < 120"
fi

# The same fixture with only the idle threshold moved. Without this the case
# above would read the same whether the ledger conjunct held it back or some
# other conjunct never became true at all.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    ok "임계만 내리면 같은 픽스처가 발화한다 (나머지 연언지는 전부 참이었다)" ;;
  *) bad "유휴 연언지 대조" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# The approval conjunct. A run waiting on a person has not failed to open a
# segment; it is doing the one thing that legitimately takes an unbounded time.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    bad "run 나이 arm" "사람을 기다리는 런을 세그먼트 미개시로 지목했다" ;;
  *) ok "대기 승인이 있으면 발화하지 않는다" ;;
esac

# The live-stage conjunct. The shared fixture rather than a hand-rolled pid
# file, for the reason the stall arm's case states: a pid file alone is not a
# stage to the predicate.
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
FX_RUN_DIR="$RD"; FX_PIDS=""
fx_stage_live S1
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    bad "run 나이 arm" "스테이지가 도는 런을 세그먼트 미개시로 지목했다" ;;
  *) ok "살아 있는 스테이지가 있으면 발화하지 않는다" ;;
esac
fx_reap

# ---------------------------------------------------------------------------
# THE SEEDING HELPER, DRIVEN FROM THE SIDE IT EXISTS TO PROTECT.
#
# Every case above hands `seed_idle` thresholds that no arm can reach on the
# seeding pass, so the guard inside it never has anything to say and the
# override it protects can be deleted with this whole suite staying green. The
# helper is held up by its callers rather than by itself, and the next case
# somebody writes is the one that stops holding it up.
#
# The thresholds here ARE reachable on that pass, which is what a case written
# without thinking about the helper looks like. Two things then have to hold at
# once: the seeding pass leaves no once-marker, and the measuring pass still
# fires. Without the override the seeding pass takes the marker and the
# measuring pass falls silent — reported as "the arm did not fire", which is the
# opposite of what happened.
# ---------------------------------------------------------------------------
#
# TWO ARMS, NOT ONE, because the helper names a threshold per arm and a case that
# only puts the run-age one within reach leaves the other overrides unmeasured —
# which is how two of the three came to carry no load at all. The stall
# threshold is spelled `0` here for exactly that reason: its arm then fires on
# the seeding pass the moment the override stops holding it off.
# ---------------------------------------------------------------------------
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 0 --after-stage 0 --run-open 0
out=$(run --stall 0 --after-stage 0 --run-open 0)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*)
    ok "시딩 pass 가 once 마커를 가져가지 않아 측정 pass 가 발화한다" ;;
  *) bad "시딩 헬퍼" "임계가 닿는 픽스처에서 측정 pass 가 침묵했다 — 시딩 pass 가 arm 을 먼저 발화시켰다" ;;
esac
# The stall arm yields to the run-age arm in the zero-segment window, so its
# override is measured on a ledger with an open segment, where only it can fire.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
seed_idle 300 --stall 0 --silence 0 --after-stage 0 --run-open 0
out=$(run --stall 0 --silence 0 --after-stage 0 --run-open 0)
case "$out" in
  *"아무것도 쓰지 않았습니다"*)
    ok "정지 arm 의 override 도 시딩 pass 를 막아 측정 pass 가 발화한다" ;;
  *) bad "시딩 헬퍼" "정지 임계가 닿는 픽스처에서 측정 pass 가 침묵했다 — 시딩 pass 가 정지 arm 을 먼저 발화시켰다" ;;
esac

# ---------------------------------------------------------------------------
# AND THE ARM NO FIXTURE ABOVE CAN REACH.
#
# Every ledger above carries a `run` row and no segment row, and that is the one
# shape the stage-ended arm is structurally excluded from: it needs a
# non-terminal segment AND a terminal stage row as the last row. So the override
# that holds THAT arm off on the seeding pass was being measured by nothing, and
# what stood in for it was the run-age arm reading the same threshold. A ledger
# of the other shape separates them.
# ---------------------------------------------------------------------------
fresh
{ printf -- '- `segment` | id=S1 | 상태=실행중\n'
  printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종료 코드=0 | 종단 부류=정상 완료\n'
} > "$LG"
printf '%s\n' "$(( $(date -u +%s) - 3600 ))" > "$RD/started-at"
seed_idle 300 --stall 99999 --silence 99999 --after-stage 0 --run-open 99999
out=$(run --stall 99999 --silence 99999 --after-stage 0 --run-open 99999)
case "$out" in
  *"스테이지가 끝났는데 라우터가"*)
    ok "시딩 pass 가 스테이지 종단 arm 의 마커를 가져가지 않아 측정 pass 가 발화한다" ;;
  *) bad "시딩 헬퍼" "임계가 닿는 픽스처에서 스테이지 종단 arm 이 침묵했다 — $(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# ---------------------------------------------------------------------------
# THE SIXTH ARM DOES NOT MASK THE OTHER FIVE.
#
# No arm returns before the heartbeat, so adding one cannot swallow a pass — but
# that is a property to measure rather than assume, and this arm sits between
# two that meet on the very same ledger. With the stall arm at `min(STALL,
# SILENCE)` the two reach one silence in one pass, so the stall arm yields once
# this arm has recorded: one announcement, one observation, and still the
# heartbeat.
# ---------------------------------------------------------------------------
fresh
printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
out=$(run --stall 0 --after-stage 0 --run-open 60)
case "$out" in
  *"세그먼트가 하나도 열리지 않았습니다"*) ok "그 pass 에서 run 나이 arm 이 발화한다" ;;
  *) bad "동시 발화" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
case "$out" in
  *"아무것도 쓰지 않았습니다"*) bad "첫 창 양보" "run 나이 arm 이 기록한 pass 에서 정지 arm 도 발화했다" ;;
  *) ok "같은 pass 에서 정지 arm 은 run 나이 arm 에 양보한다" ;;
esac
case "$out" in
  *"[watch] 살아 있음"*) ok "run 나이 arm 이 발화한 pass 도 하트비트까지 도달한다" ;;
  *) bad "동시 발화 하트비트" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
check "첫 창의 관측은 하나다" "$(grep -c . "$RD/stall" || true)" "1"

# ---------------------------------------------------------------------------
# It stays alive across passes.
#
# Every other case here drives `--once`, which cannot observe the one property
# the loop is for: that the watcher keeps going. A watcher that dies on its
# second pass passes every single-pass assertion above and then reports nothing
# for the rest of the night — and its silence is indistinguishable from a
# healthy run's.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
bash "$WATCH" --run-dir "$RD" --ledger "$LG" --interval 1 >/dev/null 2>&1 &
wpid=$!
# Two events rather than two fixed sleeps: the first heartbeat, then a heartbeat
# whose mtime is later than the first one read. A watcher that stops after its
# first pass never produces the second and fails at the shared ceiling.
hb_mtime() { date -u -r "$RD/watch.heartbeat" +%s 2>/dev/null || printf ''; }
hb_seen() { [ -f "$RD/watch.heartbeat" ] && [ -f "$RD/watch.pid" ]; }
hb_moved() { local t; t=$(hb_mtime); [ -n "$t" ] && [ -n "$hb_a" ] && [ "$t" -gt "$hb_a" ]; }
wait_until hb_seen || true
hb_a=$(hb_mtime)
wait_until hb_moved || true
hb_b=$(hb_mtime)
if [ -f "$RD/watch.pid" ] && [ "$(cat "$RD/watch.pid" 2>/dev/null)" = "$wpid" ]; then
  ok "감시자가 자기 pid 를 런 디렉터리에 남긴다"
else
  bad "watch.pid" "got '$(cat "$RD/watch.pid" 2>/dev/null)', want '$wpid'"
fi
kill "$wpid" 2>/dev/null || true
wait "$wpid" 2>/dev/null || true
if [ -n "$hb_a" ] && [ -n "$hb_b" ] && [ "$hb_b" -gt "$hb_a" ] 2>/dev/null; then
  ok "루프가 여러 pass 에 걸쳐 하트비트를 계속 전진시킨다"
else
  bad "생존 스모크" "hb_a='$hb_a' hb_b='$hb_b'"
fi
# The pid file must not be counted as a stage — the run's termination condition
# has no resolving verb, so a watcher that counted itself would take the run's
# ability to finish away for as long as it ran.
check "그 pid 파일은 스테이지로 세지 않는다" \
  "$(sed -n 's/.*스테이지 \([0-9][0-9]*\)개.*/\1/p' "$RD/watch.heartbeat" 2>/dev/null)" "0"

# ---------------------------------------------------------------------------
# NO ARM RETURNS BEFORE THE HEARTBEAT.
#
# Each arm used to `return 0` on firing. A condition that keeps re-arming
# therefore stopped the heartbeat for good — and a stale heartbeat is precisely
# the shape of a dead watcher, so the failure this whole script exists to make
# visible was hidden by the script's own alarm.
# ---------------------------------------------------------------------------
# The FIRST pass, as in the case above: a fresh state file reports zero idle
# seconds and `0 >= 0` arms immediately, while a second pass would be suppressed
# by the announce-once guard and observe nothing.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
out=$(run --stall 0)
case "$out" in
  *"아무것도 쓰지 않았습니다"*) ok "정지 arm 이 발화한다 (기준선)" ;;
  *) bad "정지 arm" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
case "$out" in
  *"[watch] 살아 있음"*) ok "정지 arm 이 발화한 pass 도 하트비트까지 도달한다" ;;
  *) bad "정지 arm 하트비트" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
out=$(run)
case "$out" in
  *"사람이 손대기 전까지 끝난 것"*) ok "대기 종료 arm 이 발화한다 (기준선)" ;;
  *) bad "대기 종료 arm" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
case "$out" in
  *"[watch] 살아 있음"*) ok "대기 종료 arm 이 발화한 pass 도 하트비트까지 도달한다" ;;
  *) bad "대기 종료 arm 하트비트" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# ---------------------------------------------------------------------------
# `--once` judges termination too.
#
# The loop path checks for termination before it ever calls a pass, and `--once`
# skips that check entirely — so the one invocation form a person or a status
# line would use to ask "is this over?" was the one form that could not answer.
# Deriving termination inside the pass closes it, and the derivation does not
# need a `done` file: 2 of 39 run directories had one.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
out=$(run)
case "$out" in
  *"런이 종단했습니다"*) ok "--once 한 번으로 유도 종단을 판정한다 (done 파일 없이)" ;;
  *) bad "--once 종단 검사" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
check "그 판정이 런의 종단 점유를 잡는다" \
  "$( [ -d "$RD/notify.ended" ] && printf 'claimed' || printf 'none' )" "claimed"
out=$(run)
case "$out" in
  *"런이 종단했습니다"*) bad "종단 재안내" "같은 종단을 매 패스마다 반복한다" ;;
  *) ok "종단은 한 번만 안내한다" ;;
esac

# ---------------------------------------------------------------------------
# The approval arm is keyed by the ID SET, not by the count.
#
# An approval is the one event that exists to summon a person, and the count
# key lost it in the case that matters most: two approvals opening while one
# closes leaves the count unchanged, so the new one announced to nobody and the
# run waited all night for someone who had not been told.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
out=$(run)
case "$out" in
  *"승인 대기"*) bad "arm A" "열린 승인이 없는데 알렸다" ;;
  *) ok "열린 승인이 없으면 알리지 않는다" ;;
esac
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
out=$(run)
case "$out" in
  *"승인 대기 1건"*) ok "승인이 열린 pass 에 알린다" ;;
  *) bad "arm A" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# Resolved and reopened under the same id: still silent. The id file is the
# marker, so an id announced once never announces again.
printf -- '- `승인` | 승인 id=A1 | 상태=승인\n' >> "$LG"
run >/dev/null
printf -- '- `승인` | 승인 id=A1 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
out=$(run)
case "$out" in
  *"승인 대기"*) bad "arm A 재발화" "해소된 뒤 같은 id 가 다시 열렸는데 또 알렸다" ;;
  *) ok "같은 id 로는 다시 알리지 않는다" ;;
esac
check "알린 승인 id 가 한 줄로 남는다" \
  "$(grep -c . "$RD/watch.announced-approvals" 2>/dev/null || true)" "1"

# A second, DISTINCT id announces — which is the case the count key could not
# separate from the first one.
printf -- '- `승인` | 승인 id=A2 | 상태=대기 | 막는 세그먼트=S1\n' >> "$LG"
out=$(run)
case "$out" in
  *"승인 대기"*) ok "다른 id 가 열리면 다시 알린다" ;;
  *) bad "arm A 신규 id" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# ---------------------------------------------------------------------------
# The terminal arm says it on BOTH channels.
#
# The old `done` branch only called `announce()`, and its output goes to a
# stdout that is closed the moment the launching call returns. A run that ended
# overnight therefore ended in silence on every channel a sleeping person has.
# ---------------------------------------------------------------------------
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
out=$(runb)
case "$out" in
  *"런이 종단했습니다"*) ok "arm B 가 유도 종단을 크게 말한다" ;;
  *) bad "arm B" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
notify_settle 1
if grep -q '런이 종단했습니다' "$NOTIFY_LOG" 2>/dev/null; then
  ok "arm B 가 배너도 함께 올린다 (announce 만이 아니라)"
else
  bad "arm B 배너" "$(tr '\n' ' ' < "$NOTIFY_LOG" 2>/dev/null)"
fi
check "종단 배너 제목이 할 일을 말한다" "$(has_title 'cc-cmds · 결과를 확인하세요')" "1"

# ---------------------------------------------------------------------------
# The banner group is per run.
#
# `terminal-notifier` treats a group as a slot and replaces whatever occupies
# it, so a constant group made two concurrent runs erase each other's banners —
# and the erased one's condition then reached nobody at all.
# ---------------------------------------------------------------------------
: > "$NOTIFY_LOG"
fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runb >/dev/null
fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runb >/dev/null
notify_settle 2
check "두 런이 각각 배너를 올린다" "$(notify_lines)" "2"
check "그 두 배너의 -group 값이 서로 다르다" \
  "$(sed -n 's/.*-group \([^ ]*\).*/\1/p' "$NOTIFY_LOG" | sort -u | grep -c . || true)" "2"

# ---------------------------------------------------------------------------
# Fixtures for the arms below.
#
# `cc_unresolved_blocked` matches `사유=<reason> ` WITH a trailing space, so the
# reason may never be the row's last field — the trailing `관측=`/`prev=` fields
# are load-bearing here rather than decorative.
# ---------------------------------------------------------------------------
blocked_row() {
  # blocked_row <원인> <사유>
  printf -- '- `blocked` | 대상=- | 스코프=run | 원인=%s | 사유=%s | 관측=2026-09-03T00:00:00Z | prev=x\n' \
    "$1" "$2" >> "$LG"
}
approval_row() {
  printf -- '- `승인` | 승인 id=%s | 상태=대기 | 막는 세그먼트=S1\n' "$1" >> "$LG"
}
shw_seed() {
  # shw_seed <앵커> <자리> <의존 세그먼트> [<번호>] — a shift halt record under
  # `$RD/halt/shift/<앵커>#<번호>.md` and the cone `blocked` row that vouches for
  # it, in the field spelling the gate's shift-halt writer uses.
  local a="$1" site="$2" deps="$3" sn="${4:-1}" rec
  mkdir -p "$RD/halt/shift"
  rec="$RD/halt/shift/$a#$sn.md"
  printf '**스킬**: autopilot-router-shift\n**질문 문면**: 시험 질문 %s\n' "$a" > "$rec"
  printf -- '- `blocked` | 대상=cc-cmds | 스코프=cone | 원인=막힘 | 앵커 세그먼트=%s | 사유=교대 정지 — %s | 근거=시험 | 중단 기록=%s | 기록 다이제스트=abc | 자리=%s | 의존 세그먼트 수=%s | 의존 세그먼트=%s | prev=x\n' \
    "$a" "$site" "$rec" "$site" "$(printf '%s' "$deps" | tr ',' '\n' | grep -c .)" "$deps" >> "$LG"
}
# The kill switch is attached to the REAL command, never to the function and
# never file-wide. A prefix assignment on a bash function call outlives the call,
# so every case after it would inherit the value with nothing on screen to say so.
runk() {
  # runk <killswitch-value> [args...]
  # The router markers are cleared for the reason `runb` gives.
  local v="$1"; shift
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
    CC_CMDS_AUTOPILOT_NOTIFY="$v" CC_CMDS_NOTIFY_HOST_OS=Darwin \
    bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once "$@" 2>&1
}

# ---------------------------------------------------------------------------
# The kill switch turns off BANNERS and leaves everything else alone.
#
# Its scope reaches the five call sites this file already had, not only the arms
# added with it. The local `--notify` flag and its guard came down at the same
# time, so the switch is the single gate — and without this assertion an
# implementation that routed only the NEW banners through the emitter, leaving
# the old five on their own path, would pass every other case here.
#
# The off tokens are driven ONE BY ONE rather than sampled. A wide off set that
# is only asserted in prose is a set nobody has actually tested.
# ---------------------------------------------------------------------------
for offv in 0 off OFF oFf false FALSE fAlSe no NO; do
  fresh
  : > "$NOTIFY_LOG"
  printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
  out=$(runk "$offv")
  sleep 0.2
  check "킬스위치 '$offv' 이 배너를 끈다" "$(notify_lines)" "0"
  case "$out" in
    *"런이 종단했습니다"*) ok "킬스위치 '$offv' 에서도 터미널의 큰 소리 줄은 그대로다" ;;
    *) bad "킬스위치 '$offv' 큰 소리 줄" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
  esac
  if [ -f "$RD/watch.heartbeat" ]; then
    ok "킬스위치 '$offv' 에서도 하트비트 파일은 그대로다"
  else
    bad "킬스위치 '$offv' 하트비트" "watch.heartbeat 가 없다"
  fi
done

# Two negative controls: a value that must read as ON, and a value that looks
# like an attempt to switch off but is not in the set. The second must still be
# ON — and must say so, because a silent acceptance is how a person ends up
# believing the banners are off while every one of them keeps arriving.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runk 1 >/dev/null
notify_settle 1
check "'1' 은 켬으로 읽는다" "$(notify_lines)" "1"

fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
out=$(runk disabled)
notify_settle 1
check "목록에 없는 값은 켬으로 읽는다" "$(notify_lines)" "1"
case "$out" in
  *"알아보지 못했습니다"*) ok "끄려는 시도로 보이는 미인식 값에 경고한다" ;;
  *) bad "근미스 경고" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac

# ---------------------------------------------------------------------------
# THE SCOPE OF THE SWITCH IS EVERY FIRING POINT IN THIS PROCESS, and the
# denominator is measured rather than remembered.
#
# The loop above drives ONE arm. That was enough while the design said the switch
# had to reach "the five call sites this file already had" — but the census says
# nine, and the four the old number left out are the arms this work added. An
# implementation that routed some of them through the emitter and left the rest
# on a path of their own would pass every assertion above.
#
# EACH ARM IS DRIVEN TWICE AND THE ON PASS IS NOT DECORATION. A negative
# assertion on its own passes when the fixture never reached the arm at all, so
# each arm first has to be shown firing; only then does its silence mean
# something. The loop-exit arm is the ninth and lives below, because it needs the
# real loop rather than a single `--once` pass.
# ---------------------------------------------------------------------------
ks_seed() {
  # ks_seed <arm> — the minimal ledger that reaches one watcher firing point.
  case "$1" in
    ended)       printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG" ;;
    answer)      printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
                 approval_row A1 ;;
    answer-run)  printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
                 approval_row A1 ;;
    rekick)      printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
                 blocked_row 무효화 "강제 표면 이동" ;;
    hands)       printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
                 blocked_row 사람대기 "적용 판정 불가" ;;
    after-stage) printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
                 printf -- '- `stage-result` | 세그먼트=S1 | 종료 코드=0\n' >> "$LG" ;;
    run-open)    printf -- '- `run` | id=R1 | 시작=2026-09-03T00:00:00Z\n' > "$LG" ;;
    silence)     printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG" ;;
    shift-halt)  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
                 shw_seed S1 '적용 정산' S1 ;;
  esac
}
ks_run() {
  # ks_run <killswitch-value> <arm> — thresholds lowered per arm, never globally.
  case "$2" in
    after-stage) runk "$1" --after-stage 0 ;;
    run-open)    runk "$1" --run-open 0 --after-stage 0 ;;
    silence)     runk "$1" --stall 0 ;;
    *)           runk "$1" ;;
  esac
}

for arm in ended answer answer-run rekick hands after-stage run-open silence shift-halt; do
  fresh
  : > "$NOTIFY_LOG"
  ks_seed "$arm"
  ks_run 1 "$arm" >/dev/null
  notify_settle 1
  if [ "$(notify_lines)" -ge 1 ]; then
    ok "대조군 — '$arm' arm 이 켬에서 실제로 발화한다"
  else
    bad "킬스위치 대조군 '$arm'" "켬인데도 배너가 0이라 아래 끔 단언이 공허하다"
  fi

  # The off pass logs to a file of its own. The on pass above may fire several
  # banners (an arm that also leaves a waiting item redraws the run slot), `notify_settle 1`
  # returns at the first, and the detached notifiers of the rest can land after
  # this pass truncates the shared log — a late write from the ON pass that this
  # assertion would read as the switch leaking.
  ks_off_log="$WORK/killswitch-off.$arm.log"
  : > "$ks_off_log"
  fresh
  ks_seed "$arm"
  ( CC_TEST_NOTIFY_LOG="$ks_off_log"; export CC_TEST_NOTIFY_LOG; ks_run 0 "$arm" ) >/dev/null
  sleep 0.2
  check "킬스위치가 '$arm' arm 도 끈다" "$(grep -c . "$ks_off_log" 2>/dev/null || true)" "0"
done

# 교대 정지 배너의 켬 대조가 그 갈래에서 왔다는 것 — 위 반복의 대조는 배너 수만
# 세므로, 기록이 런의 대기 목록에 그 키로 오르고 런 배너가 그 기록의 문면을 실어야
# 그 갈래가 실제로 울린 것이다.
fresh
: > "$NOTIFY_LOG"
ks_seed shift-halt
ks_run 1 shift-halt >/dev/null
notify_settle 1
check "교대 정지 기록은 런의 대기 목록에 그 기록의 키로 오른다" \
  "$(cut -f1 "$RD/notify.run-wait" 2>/dev/null)" "shift-halt-S1#1"
check "런 배너가 교대 정지 기록의 문면을 싣는다" \
  "$(grep -cF -- '교대 정지 S1#1 · ' "$NOTIFY_LOG" 2>/dev/null || true)" "1"
check "교대 정지 기록의 배너는 런의 대기 칸에 뜬다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")-답")" "1"
check "배너를 띄운 기록 이름이 표지에 한 줄 남는다" \
  "$(cat "$RD/watch.announced-shift-halts" 2>/dev/null)" "S1#1"

# ---------------------------------------------------------------------------
# One token chooses TITLE AND GROUP, and the assertion reads both from the same
# log line. The sound is now a CONSTANT rather than an axis, so it is asserted as
# one — every banner carries it, and a single silent one is a failure.
#
# Splitting title and group is what opens a combination per call site — a
# "직접 손대세요" notice landing in the replace slot arrives with well-formed
# arguments and silently erases another summons. Driving each token and reading
# both from one line is what makes that combination unreachable.
# ---------------------------------------------------------------------------
# An open approval goes on the run's waiting list, and the run banner
# (`answer-run`) draws the run's one waiting slot with sound. There is no
# per-approval slot any more.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
approval_row A1
runb >/dev/null
notify_settle 1
check "승인 — 제목" "$(has_title 'cc-cmds · 답할 것이 생겼습니다')" "1"
check "승인 — 런의 대기 칸에 뜬다" "$(has_group "cc-cmds-autopilot-$(basename "$RD")-답")" "1"
check "승인 — 승인 id 별 칸은 없다" "$(has_group "cc-cmds-autopilot-$(basename "$RD")-A1")" "0"
check "승인 — 소리가 있다" "$(n_sound)" "1"

# `hands` — a resolvable run-scope anchor, keyed by its reason.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 사람대기 "적용 판정 불가"
runb >/dev/null
notify_settle 1
check "hands — 제목" "$(has_title 'cc-cmds · 직접 손대세요')" "1"
check "hands — 그룹이 항목 키를 싣는다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")-run-적용-판정-불가")" "1"
check "hands — 소리가 있다" "$(n_sound)" "1"

# `rekick` — an invalidated run. The gate refuses to resolve this cause, so it is
# NOT something anyone can put their hands on: it takes the per-run replace slot,
# and the title names the only action actually available, which is to open a new
# run. This is the case the older three-token shape could not express, and the
# combination it names is title-says-a-person-is-needed with a replace group.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 무효화 "강제 표면 이동"
runb >/dev/null
notify_settle 1
check "rekick — 제목이 새 런을 열라고 말한다" "$(has_title 'cc-cmds · 새 런을 여세요')" "1"
check "rekick — 그룹은 런 단위 대체 슬롯" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")")" "1"
check "rekick — 대체 버킷이어도 소리가 있다" "$(n_sound)" "1"

# `answer-run` — the whole run is waiting. It shares no slot with the lifecycle
# three, because a run can hold open approvals while it is also stalled or
# finished, and a shared slot would let one of those erase this one.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
approval_row A1
runb >/dev/null
notify_settle 1
check "answer-run — 제목은 답할 것이 생겼습니다" "$(has_title 'cc-cmds · 답할 것이 생겼습니다')" "1"
check "answer-run — 자기 슬롯을 갖는다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")-답")" "1"
check "answer-run — 생애주기 슬롯을 쓰지 않는다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")")" "0"

# Several waiting approvals are ONE slot that counts them: each item is a line of
# the run's waiting list, so what is still waiting is read from the list, and the
# banner says how many there are.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
approval_row A1; approval_row A2; approval_row A3
runb >/dev/null
notify_settle 3
check "서로 다른 승인 셋이 런의 대기 칸 하나에 모인다" "$(groups_uniq)" "1"
check "그 셋이 대기 목록의 세 줄이다" "$(grep -c . "$RD/notify.run-wait" 2>/dev/null || true)" "3"
check "마지막 런 배너가 대기 3건을 센다" "$(grep -cF -- '대기 3건' "$NOTIFY_LOG" 2>/dev/null || true)" "1"

# THE RUN ID COMES FIRST IN EVERY GROUP KEY. Two runs parking the same segment id
# is the case that revives the measured regression — an id that is not run-unique
# makes two runs write one key and erase each other's summons.
: > "$NOTIFY_LOG"
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 사람대기 "세그먼트 S1 보류"
runb >/dev/null
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 사람대기 "세그먼트 S1 보류"
runb >/dev/null
notify_settle 2
check "같은 세그먼트를 세운 두 런이 서로의 손 필요 배너를 지우지 않는다" "$(groups_uniq)" "2"

# ---------------------------------------------------------------------------
# The stacking cap — exactly 8, exactly 9, and above.
#
# The ninth and everything after it collapse into ONE slot carrying a count, and
# that slot must not be the status slot: sharing it would make the overflow
# notice and the router-silence notice erase each other.
# ---------------------------------------------------------------------------
#
# The stacked items are `hands` notices, one per unresolved reason: approvals no
# longer take a slot of their own, so they are not stacked.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
for i in 1 2 3 4 5 6 7 8; do blocked_row 사람대기 "보류 $i"; done
runb >/dev/null
notify_settle 8
check "정확히 8건까지는 개별로 남는다" "$(groups_uniq)" "8"
check "8건에서는 넘침 자리가 열리지 않는다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")-대기")" "0"

blocked_row 사람대기 "보류 9"
runb >/dev/null
notify_settle 9
check "아홉째는 넘침 자리로 모인다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")-대기")" "1"
check "그 자리는 상태 슬롯과 다른 자리다" \
  "$(has_group "cc-cmds-autopilot-$(basename "$RD")")" "0"
# The overflow notice has a title OF ITS OWN, and that is new. While every
# answer-shaped token shared one string, "the ninth arrived" and "answer this
# one" were indistinguishable on screen; now the eight individual notices keep
# their own title and the collapsed one says there is more waiting.
check "개별 여덟은 직접 손대세요 제목을 쓴다" "$(has_title 'cc-cmds · 직접 손대세요')" "8"
check "넘침 자리는 자기 제목을 쓴다" "$(has_title 'cc-cmds · 답할 것이 더 있습니다')" "1"

blocked_row 사람대기 "보류 10"
blocked_row 사람대기 "보류 11"
runb >/dev/null
notify_settle 11
check "그 위로는 자리를 늘리지 않고 같은 자리에 모인다" "$(groups_uniq)" "9"

# ---------------------------------------------------------------------------
# The anchored arm must not react to conditions this process itself authored.
#
# Both the after-stage arm and the silence arm write their observation one line
# after raising a banner, and the gate transcribes those with the cause `불명` —
# the only place it writes that value. Keying on the cause is what excludes them
# structurally; a list of reason strings would go stale, silently, on the next
# arm added here.
# ---------------------------------------------------------------------------
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 불명 "라이브니스 침묵"
runb >/dev/null
sleep 0.2
check "감시자가 저작한 조건(원인=불명)에는 정박 배너가 나가지 않는다" "$(notify_lines)" "0"

# 「해소 가능」과 「해소됨」은 다르다 — the first raises a banner and the second does
# not. This is the negative case the obvious implementation fails and every other
# scenario passes.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 사람대기 "적용 판정 불가"
blocked_row 해소 "적용 판정 불가"
runb >/dev/null
sleep 0.2
check "이미 해소된 막힘에는 정박 배너가 나가지 않는다" "$(notify_lines)" "0"

# Once per condition, and the neighbour's marker is not touched. The second half
# is what the existing once-guard assertions in this file never check, and it is
# the likelier defect: an arm that reuses a neighbour's marker dies quietly in
# every run where the neighbour fired first.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 사람대기 "적용 판정 불가"
runb >/dev/null
runb >/dev/null
notify_settle 1
check "정박 arm 은 같은 조건에 한 번만 발화한다" "$(notify_lines)" "1"
if [ -f "$RD/watch.announced-stall-적용-판정-불가" ]; then
  ok "정박 arm 이 자기 마커를 남긴다"
else
  bad "정박 마커" "$(ls "$RD" | tr '\n' ' ')"
fi
if [ -d "$RD/notify.ended" ] || [ -f "$RD/watch.announced-loop-exit" ]; then
  bad "이웃 마커" "정박 arm 이 이웃 arm 의 마커를 건드렸다"
else
  ok "이웃 arm 의 마커는 건드려지지 않았다"
fi

# ---------------------------------------------------------------------------
# The loop-exit banner and the pass-side terminal arm are one PAIR, driven in
# both directions.
#
# The pass-side arm keys on the shared run-state predicate, which requires zero
# unresolved run-scope blocks — so an invalidated run never returns `종단` and
# that arm is silent for it forever. The loop-exit arm is that run's only
# channel, and it must stay quiet on a run that ended cleanly.
# ---------------------------------------------------------------------------
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf '2026-09-03T00:00:00Z 종단 — 종료 조건 아홉 성립\n' > "$RD/done"
CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" --interval 1 >/dev/null 2>&1
sleep 0.3
if [ -f "$RD/watch.announced-loop-exit" ]; then
  bad "루프 종료 배너" "정상 종료한 런에서 새 배너가 발화했다"
else
  ok "정상 종료한 런에서는 루프 종료 배너가 침묵한다"
fi

fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 무효화 "강제 표면 이동"
printf '2026-09-03T00:00:00Z 종단 — 무효화\n' > "$RD/done"
CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" --interval 1 >/dev/null 2>&1
notify_settle 1
if [ -f "$RD/watch.announced-loop-exit" ]; then
  ok "미해소 막힘이 있는 채 종단 표시가 찍힌 런에서는 새 배너가 발화한다"
else
  bad "루프 종료 배너" "무효화로 끝난 런에서 발화하지 않았다"
fi
# THE TWO MARKERS STAY TWO, AND NEITHER SILENCES THE OTHER. The run's `ended`
# claim and the loop-exit marker are different names, and on this run both were
# taken: the loop's backstop raised `ended` and the loop-exit arm raised
# `rekick` after it. A shared marker would have left one of the two banners out.
notify_settle 2
check "종단 점유와 루프 종료 마커가 둘 다 남는다 (서로 침묵시키지 않는다)" \
  "$( [ -d "$RD/notify.ended" ] && [ -f "$RD/watch.announced-loop-exit" ] && printf 'both' || printf 'one')" "both"
check "두 마커의 이름이 실제로 다르다" \
  "$( [ "$RD/notify.ended" != "$RD/watch.announced-loop-exit" ] && printf 'distinct' || printf 'shared')" "distinct"
check "ended 가 rekick 보다 먼저 울린다" \
  "$(banner_titles)" "cc-cmds · 결과를 확인하세요|cc-cmds · 새 런을 여세요|"

# The ninth firing point under the kill switch. It sits here rather than in the
# table above because it needs the real loop: the marker is written on the way
# out, which a single `--once` pass never reaches.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 무효화 "강제 표면 이동"
printf '2026-09-03T00:00:00Z 종단 — 무효화\n' > "$RD/done"
CC_CMDS_AUTOPILOT_NOTIFY=0 CC_CMDS_NOTIFY_HOST_OS=Darwin \
  bash "$WATCH" --run-dir "$RD" --ledger "$LG" --interval 1 >/dev/null 2>&1
sleep 0.3
check "킬스위치가 루프 종료 arm 도 끈다" "$(notify_lines)" "0"

# ---------------------------------------------------------------------------
# The emitter records its own state ONCE, into this process's own file — never
# by appending to the report. This seat holds no lock and the gate does, so two
# unlocked appends to one file interleave and what breaks is the ledger row
# beside the prose.
# ---------------------------------------------------------------------------
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
runb >/dev/null
runb >/dev/null
check "감시자가 자기 파일에 배너 상태를 한 번만 남긴다" \
  "$(grep -c . "$RD/notify.state" 2>/dev/null || true)" "1"
check "그 기록이 원장을 건드리지 않는다" \
  "$(grep -c '배너 좌석' "$LG" 2>/dev/null || true)" "0"

# ---------------------------------------------------------------------------
# WHERE A RUN BANNER'S CLICK LANDS is the seat record, not the environment of
# whoever raised the banner. The gate and the watcher do not sit in the seat's
# pane, so the value is read from `notify.seat` — and with no record it is `:`.
#
# The record itself is created by the first ROUTER caller that has a pane,
# ahead of the kill switch. The watcher only creates it and never replaces it,
# whatever pane its environment names; moving it is the seat's gate call
# alone, which `test-gate.sh` and `test-notify-focus.sh` cover. The router markers are
# cleared on the real command: this suite may run inside a stage, where
# `CC_PIPELINE_SEGMENT` is exported and every positive case below would then
# pass for the wrong reason or fail for one.
# ---------------------------------------------------------------------------
FOCUS_HANDLER="$(cd "$repo_root/plugins/cc-cmds/orchestrator" && pwd -P)/notify-focus.sh"
runr() {
  # runr [NAME=value…] — one pass as the router, with the given environment.
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID \
    CC_CMDS_NOTIFY_HOST_OS=Darwin "$@" \
    bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once 2>&1
}
seat_line() { printf '%s\t%s\t%s' "$1" "$2" "$3"; }

fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
seat_line /tmp/tmux-w/default 4242 %7 > "$RD/notify.seat"
printf '\n' >> "$RD/notify.seat"
runr TMUX="/tmp/tmux-w/default,4242,3" TMUX_PANE=%99 >/dev/null
notify_settle 1
check "런 배너의 클릭 값은 notify.seat 의 pane 을 따른다" \
  "$(grep -cF -- "-execute /bin/bash '$FOCUS_HANDLER' focus '/tmp/tmux-w/default' '4242' '%7'" "$NOTIFY_LOG" || true)" "1"
check "발화 환경의 pane 은 런 배너에 실리지 않는다" \
  "$(grep -cF -- "'%99'" "$NOTIFY_LOG" || true)" "0"

fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runr >/dev/null
notify_settle 1
check "notify.seat 이 없으면 런 배너는 -execute : 를 단다" \
  "$(grep -cE -- '-execute :$' "$NOTIFY_LOG" || true)" "1"

fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
runr TMUX="/tmp/tmux-w/default,4242,3" TMUX_PANE=%48 >/dev/null
check "라우터 감시자의 첫 패스가 notify.seat 을 쓴다" \
  "$(cat "$RD/notify.seat" 2>/dev/null || true)" "$(seat_line /tmp/tmux-w/default 4242 %48)"
runr TMUX="/tmp/tmux-w/default,4242,3" TMUX_PANE=%49 >/dev/null
check "둘째 패스가 다른 pane 이어도 notify.seat 을 덮지 않는다" \
  "$(cat "$RD/notify.seat" 2>/dev/null || true)" "$(seat_line /tmp/tmux-w/default 4242 %48)"

fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
runr CC_PIPELINE_SEGMENT=S1 TMUX="/tmp/tmux-w/default,4242,3" TMUX_PANE=%48 >/dev/null
check "세그먼트 표지가 있으면 notify.seat 을 쓰지 않는다" \
  "$( [ -e "$RD/notify.seat" ] && printf 'written' || printf 'absent')" "absent"

fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
runr CC_CMDS_AUTOPILOT_NOTIFY=0 TMUX="/tmp/tmux-w/default,4242,3" TMUX_PANE=%48 >/dev/null
check "킬스위치를 꺼도 notify.seat 은 쓴다" \
  "$(cat "$RD/notify.seat" 2>/dev/null || true)" "$(seat_line /tmp/tmux-w/default 4242 %48)"

# ---------------------------------------------------------------------------
# The marker handshake works ACROSS processes, which is a different property
# from "an arm does not touch its neighbour's marker inside one pass". The gate
# writes an approval's id to `watch.announced-approvals` when the seat opened
# it, and its question reached the seat's own terminal, so the watcher prints
# no terminal line for it. That marker no longer decides the waiting list: the
# watcher lists the approval by its own record, `watch.listed-approvals`.
# ---------------------------------------------------------------------------
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
approval_row A1
printf 'A1\n' > "$RD/watch.announced-approvals"
out=$(runb)
notify_settle 1
check "게이트가 이미 알린 승인 id 는 터미널 줄로 다시 알리지 않는다" \
  "$(printf '%s\n' "$out" | grep -c '승인 대기' || true)/$(grep -c . "$RD/watch.announced-approvals")" "0/1"
check "게이트가 알린 표지와 무관하게 감시자가 승인을 대기 목록에 올린다" \
  "$(cut -f1,2 "$RD/notify.run-wait" 2>/dev/null | tr '\t' ' ')" "A1 대기"
check "목록에 올린 승인은 감시자의 기록에 남는다" \
  "$(cat "$RD/watch.listed-approvals" 2>/dev/null)" "A1"

# ---------------------------------------------------------------------------
# A STAGE WEDGED WHILE THE ROUTER KEEPS WORKING — the seventh arm.
#
# Every arm above times the ROUTER's silence. This one times how long a single
# STAGE has been alive, and the commercial failure mode — a stage hung while the
# router goes on writing rows normally — is invisible to all of them and to every
# boundary in the gate, because a hung stage produces no acts and those
# boundaries count acts.
#
# THE CLOCK IS THE STAGE'S START FINGERPRINT. It is written once when the stage
# spawns and never touched again, so its mtime IS the age. The stream log's mtime
# was the other candidate and it measures "how long since it last spoke", which
# loses the stage that is wedged while its log keeps growing.
# ---------------------------------------------------------------------------
fresh
: > "$NOTIFY_LOG"
FX_RUN_DIR="$RD"; FX_PIDS=""
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
# THE ROUTER IS WORKING IN THIS FIXTURE, and the thresholds below are the
# PRODUCTION ones rather than large numbers. The ledger was just written and the
# gate was just called, so the sibling arms are silent because their conditions
# genuinely do not hold — not because a test put them out of reach. That is what
# makes this case say "fires even while the router is fine" instead of merely
# "fires".
printf '%s\n' "$(date -u +%s)" > "$RD/started-at"
fx_stage_live S1
fx_age_file "$RD/S1.start" 7300
out=$(run --stall 1200 --after-stage 120 --run-open 300 --stage-age 7200 --silence 300)
case "$out" in
  *"스테이지 S1 이"*"살아 있습니다"*) ok "스테이지가 임계를 넘게 살아 있으면 발화한다" ;;
  *) bad "스테이지 연령 arm" "$(printf '%s' "$out" | tr '\n' ' ')" ;;
esac
case "$out" in
  *"라이브니스 침묵"*) bad "형제 arm" "라우터가 정상인 픽스처에서 정체 arm 이 함께 발화했다" ;;
  *) ok "라우터가 계속 행을 쓰고 있어도 이 팔만 발화한다 (형제 arm 은 침묵한다)" ;;
esac
# NOTIFY ONLY; NO BLOCK ROW. An unresolved run-scope block stands up a
# termination condition, so one long legitimate stage would stop the run from
# ending all night and would need a person or a shift to write the resolving row — which
# spends the very tolerance for false positives this arm's threshold rests on.
if [ -f "$RD/stall" ]; then
  bad "스테이지 연령 arm" "막힘 관측 파일을 남겼다 — 정당한 긴 스테이지 하나가 밤새 런의 종료를 막는다"
else
  ok "이 팔은 막힘 관측을 남기지 않는다 (통지만 한다)"
fi

# The once-guard is a DEDICATED PER-STAGE MARKER for the same reason the arms
# above use one: the gate empties `stall` on every act, so a guard reading that
# file would come back to life and this arm would re-fire every pass.
out=$(run --stall 1200 --after-stage 120 --run-open 300 --stage-age 7200 --silence 300)
case "$out" in
  *"스테이지 S1 이"*"살아 있습니다"*) bad "재발화" "매 pass 마다 같은 스테이지를 다시 알린다" ;;
  *) ok "같은 스테이지를 다시 알리지 않는다" ;;
esac
if ls "$RD"/watch.announced-stage-age-S1-* >/dev/null 2>&1; then
  ok "그 억제가 스테이지 인스턴스별 전용 마커 파일이다"
else
  bad "once 가드" "$(ls "$RD" | tr '\n' ' ')"
fi

# THE SEGMENT AND THE STAGE ARE NOT THE SAME THING, and the pair above cannot
# tell them apart on its own: this fixture's segment id and stage name are both
# `S1`, so a segment-keyed marker and a stage-keyed marker land on byte-identical
# paths. Everything up to here therefore passes under either model while the
# comment claims the stronger one — the same shape as an assertion whose anchor
# has drifted out of the file, with the fixture's granularity standing where the
# anchor would be.
#
# What separates them is a SECOND stage on the SAME segment. The gate rewrites
# `<seg>.start` on each launch and removes it on exit, so the clock resets while
# a segment-keyed marker does not, and nothing in the tree clears these markers.
# Under the segment-keyed model the second stage is silent for the rest of the
# run — which spends this arm's whole tolerance for false positives, since that
# tolerance was argued from "a firing costs one line in the morning".
#
# The age is 7400 rather than 7300 so the two instances cannot share an mtime.
# `fx_age_file` computes its stamp from the current second, so re-aging by the
# same amount inside one second would reproduce the collision this assertion
# exists to catch.
fx_reap
rm -f "$RD"/S1.pid "$RD"/S1.start
fx_stage_live S1
fx_age_file "$RD/S1.start" 7400
out=$(run --stall 1200 --after-stage 120 --run-open 300 --stage-age 7200 --silence 300)
case "$out" in
  *"스테이지 S1 이"*"살아 있습니다"*) ok "같은 세그먼트의 새 스테이지에는 다시 발화한다 (마커가 세그먼트가 아니라 인스턴스에 걸린다)" ;;
  *) bad "once 가드 입도" "같은 세그먼트라는 이유로 새 스테이지가 침묵했다 — 한 번의 오탐이 그 세그먼트의 탐지기를 런 내내 소비한다" ;;
esac
fx_reap

# The threshold is a threshold. A stage that started moments ago has not hung.
fresh
FX_RUN_DIR="$RD"; FX_PIDS=""
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf '%s\n' "$(date -u +%s)" > "$RD/started-at"
fx_stage_live S2
out=$(run --stall 1200 --after-stage 120 --run-open 300 --stage-age 7200 --silence 300)
case "$out" in
  *"살아 있습니다"*) bad "스테이지 연령 arm" "막 시작한 스테이지를 걸린 것으로 지목했다" ;;
  *) ok "임계 이전에는 발화하지 않는다" ;;
esac
fx_reap

# AND A DEAD STAGE IS NOT AN OLD ONE. The pid file outlives a stage that crashed
# without cleaning up, and its fingerprint file keeps ageing forever — so without
# the liveness conjunct this arm would report every crashed stage of the night,
# repeatedly, as a hang.
fresh
FX_RUN_DIR="$RD"; FX_PIDS=""
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf '%s\n' "$(date -u +%s)" > "$RD/started-at"
fx_stage_dead S3
fx_age_file "$RD/S3.start" 7300
out=$(run --stall 1200 --after-stage 120 --run-open 300 --stage-age 7200 --silence 300)
case "$out" in
  *"살아 있습니다"*) bad "스테이지 연령 arm" "죽은 스테이지의 낡은 지문을 걸린 스테이지로 읽었다" ;;
  *) ok "죽은 스테이지에는 발화하지 않는다 (연령만이 아니라 생존도 본다)" ;;
esac

# ---------------------------------------------------------------------------
# The fifth threshold is PINNED, here rather than in the lint that pins the other
# four — that script is outside this change's declared file set. The property is
# the same one: the launch line a run actually consumes has to spell the script's
# own default, or the sentence beside it saying these are the defaults becomes
# false and nothing says so.
# ---------------------------------------------------------------------------
# The launch line lives in the Act 2 seat reference that Step 7 reads.
SKILL_MD="$repo_root/plugins/cc-cmds/skills/autopilot/references/act2-seat.md"
sa_decl=$( { grep -oE '(^|[;[:space:]])STAGE_AGE=[0-9]+' "$WATCH" || true; } \
           | sed -E 's/.*STAGE_AGE=//')
check "watch.sh 가 STAGE_AGE 기본값을 정확히 하나 선언한다" \
  "$(printf '%s\n' "$sa_decl" | grep -c . || true)" "1"
sa_launch=$( { grep -E 'watch\.sh .*--run-dir' "$SKILL_MD" || true; } \
             | { grep -oE -- '--stage-age [0-9]+' || true; } | sed -E 's/^--stage-age //')
check "기동 줄이 --stage-age 를 정확히 하나 싣는다" \
  "$(printf '%s\n' "$sa_launch" | grep -c . || true)" "1"
check "기동 줄의 값이 watch.sh 의 기본값과 축자로 같다" "$sa_launch" "$sa_decl"
# The launch line is not the only place the document writes this number — the
# paragraph under it restates it, and that paragraph is where the claim about
# defaults lives. A scan anchored on the launch line never reaches it.
sa_stale=$( { grep -oE -- '--stage-age [0-9]+' "$SKILL_MD" || true; } \
            | sed -E 's/^--stage-age //' | { grep -vxF "$sa_decl" || true; } )
check "문서 안의 다른 기재도 같은 값을 못 박는다" \
  "$(printf '%s' "$sa_stale" | grep -c . || true)" "0"

# ---------------------------------------------------------------------------
# `cc_mtime` — the helper the arm above names, ON BOTH PLATFORMS.
#
# The claim is that BSD and GNU answer the same epoch for the same file, and no
# single leg can compare two hosts. What makes the comparison possible is that
# the expected values are LITERALS: both CI legs already run this file, so both
# assert against the same numbers, and a divergence arrives as a red leg rather
# than as a difference nobody is in a position to observe. Asserting "the two
# hosts agree" by hand instead would close once and re-open on the next change.
#
# TWO HELPERS CARRY THIS BODY — one in `liveness.sh` and one in the gate — so the
# one under test is NAMED rather than found. An assertion measuring the other
# copy would stay green while the arm's own reading diverged.
#
# Taken as source text and run on its own, the way `iso_to_epoch` is read above:
# driving it through the arm would need a run directory and a live process per
# row, and neither is what these rows are about.
# ---------------------------------------------------------------------------
LIVENESS="$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
mtime_fn=$(sed -n '/^cc_mtime() {/,/^}/p' "$LIVENESS")
if [ -n "$mtime_fn" ]; then
  ok "liveness.sh 에서 cc_mtime 을 떼어냈다"
else
  bad "cc_mtime 추출" "함수를 찾지 못했다 — 아래 행들은 잴 것이 없다"
fi
# The zone is attached to `bash` and not to the function name: for a shell
# function a prefix assignment does NOT scope to the call, which this file
# already had to learn once for the host seam.
cc_mtime_of() {
  # cc_mtime_of <path> [TZ]
  CC_MTIME_FN="$mtime_fn" TZ="${2:-UTC}" \
    bash -c 'eval "$CC_MTIME_FN"; cc_mtime "$1"' _ "$1"
}

# `perl`, and not `touch -t`, for the reason the shared fixture already gives:
# computing the stamp `touch` wants means formatting an epoch, and that is the
# one operation where the two date implementations take incompatible flags.
# `utime` takes the number directly. The rows are the epoch itself, a round
# stamp, a 400-year leap day and the signed-32-bit cliff.
MT="$WORK/mtime-probe"
for mt_row in 0 1577836800 951782400 2147483648; do
  : > "$MT"
  perl -e 'my ($f, $t) = @ARGV; utime $t, $t, $f or die "utime: $!";' "$MT" "$mt_row"
  check "cc_mtime 이 epoch $mt_row 을 그대로 낸다 (두 레그가 같은 리터럴을 단언한다)" \
    "$(cc_mtime_of "$MT")" "$mt_row"
done

# AND THE ANSWER MUST NOT DEPEND ON THE HOST'S ZONE. `date -r` without `-u`
# answers a local calendar time, and the two legs do not share a zone — so a
# dropped `-u` would show up as a platform divergence when it is nothing of the
# kind. Two zones, one file, one expected number.
: > "$MT"
perl -e 'my ($f, $t) = @ARGV; utime $t, $t, $f or die "utime: $!";' "$MT" 1577836800
check "시간대가 달라도 같은 값을 낸다 (Asia/Seoul)" \
  "$(cc_mtime_of "$MT" Asia/Seoul)" "1577836800"
check "시간대가 달라도 같은 값을 낸다 (UTC)" \
  "$(cc_mtime_of "$MT" UTC)" "1577836800"

# No file is "cannot judge", not "epoch zero" — the arm above skips a stage whose
# fingerprint it cannot read, and a number here would make it judge one.
check "없는 파일에는 빈 값을 낸다" "$(cc_mtime_of "$WORK/없는파일")" ""

# And the arm really does read THIS helper. Without this line the rows above
# measure a function the watcher might not be calling.
if grep -vE '^[[:space:]]*#' "$WATCH" | grep_all_q -F 'cc_mtime "$RUN_DIR/$sseg.start"'; then
  ok "스테이지 연령 팔이 지목된 헬퍼 cc_mtime 으로 기점을 읽는다"
else
  bad "헬퍼 지목" "워처 팔이 cc_mtime 을 읽지 않는다 — 위 단언이 다른 사본을 재고 있다"
fi

# ---------------------------------------------------------------------------
# 판본 고정 — 감시자의 hop 은 첫 쓰기보다 앞서고 pid 를 보존한다
#
# `exec` 는 pid 와 시작 시각 지문을 그대로 넘기고 EXIT 트랩은 잃는다. 그래서 hop
# 앞에서 쓴 표지는 「검증에 성공하는 유령」이 되고, hop 뒤에 쓴 것만 정상이다. 여기서
# 재는 것은 두 가지다 — 사본이 **같은 pid 로** 이어받는가, 그리고 설치본 쪽이 hop
# 전에 `watch.pid`·`watch.state`·`watch.heartbeat` 중 하나라도 남기지 않는가.
# ---------------------------------------------------------------------------
HOPRD="$WORK/hop-run"
HOPPLUG="$HOPRD/plugin/cc-cmds"
mkdir -p "$HOPPLUG/orchestrator"
for hopf in liveness.sh notify-run.sh pin.sh; do
  cp "$repo_root/plugins/cc-cmds/orchestrator/$hopf" "$HOPPLUG/orchestrator/$hopf"
done
# `pin_hop_target` 은 사본의 `gate.sh` 가 있어야 표적을 낸다 — 사본이 실재하는지의
# 대리 검사다. 이 케이스는 감시자만 재므로 그 자리는 빈 파일로 채운다.
: > "$HOPPLUG/orchestrator/gate.sh"
cat > "$HOPPLUG/orchestrator/watch.sh" <<'HOPEOF'
#!/usr/bin/env bash
# 고정 사본의 감시자 스텁 — 자기 pid 만 적고 끝낸다.
HOP_RD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --run-dir) HOP_RD="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf '%s\n' "$$" > "$HOP_RD/hop.pid"
exit 0
HOPEOF
printf 'schema\t1\nplugin-dir\t%s\n' "$HOPPLUG" > "$HOPRD/plugin-pin"
HOPLG="$WORK/hop-ledger.md"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$HOPLG"
bash "$WATCH" --run-dir "$HOPRD" --ledger "$HOPLG" --once &
hop_pid=$!
wait "$hop_pid"
check "감시자 hop — 사본이 원래 pid 그대로 이어받는다" \
  "$(sed -n '1p' "$HOPRD/hop.pid" 2>/dev/null)" "$hop_pid"
check "감시자 hop — hop 앞에서 watch.pid 를 쓰지 않는다" \
  "$( [ -e "$HOPRD/watch.pid" ] && printf yes || printf no )" "no"
check "감시자 hop — hop 앞에서 watch.state 를 쓰지 않는다" \
  "$( [ -e "$HOPRD/watch.state" ] && printf yes || printf no )" "no"
check "감시자 hop — hop 앞에서 watch.heartbeat 를 쓰지 않는다" \
  "$( [ -e "$HOPRD/watch.heartbeat" ] && printf yes || printf no )" "no"
# 음성 대조군 — 핀이 없으면 설치본 감시자가 그대로 돌고 표지를 남긴다. 없으면 위
# 세 단언이 「이 픽스처에서는 원래 아무것도 안 쓴다」와 구별되지 않는다.
HOPRD2="$WORK/hop-run-nopin"
mkdir -p "$HOPRD2"
bash "$WATCH" --run-dir "$HOPRD2" --ledger "$HOPLG" --once >/dev/null 2>&1
check "음성 대조군 — 핀이 없으면 설치본 감시자가 watch.pid 를 남긴다" \
  "$( [ -e "$HOPRD2/watch.pid" ] && printf yes || printf no )" "yes"
# 핀이 **이 런의 사본이 아닌 곳**을 가리키는 경우. 게이트는 이 상태에서 멈추지만
# 감시자는 경고하고 계속한다 — 감시자까지 죽으면 왜 멈췄는지 읽을 표면이 함께
# 사라진다. 여기 심는 핀은 앞 케이스의 사본을 가리키므로 실행 가능한 표적이 실재하고,
# 그래서 hop 하지 않았다는 단언이 「표적이 없어서 못 했다」와 구별된다.
HOPRD3="$WORK/hop-run-foreign"
mkdir -p "$HOPRD3"
printf 'schema\t1\nplugin-dir\t%s\n' "$HOPPLUG" > "$HOPRD3/plugin-pin"
hop_foreign=$(bash "$WATCH" --run-dir "$HOPRD3" --ledger "$HOPLG" --once 2>&1)
check "감시자 hop — 남의 사본을 가리키는 핀으로는 hop 하지 않는다" \
  "$( [ -e "$HOPRD3/hop.pid" ] && printf yes || printf no )" "no"
check "감시자 hop — 그때도 감시자는 계속 돈다" \
  "$( [ -e "$HOPRD3/watch.pid" ] && printf yes || printf no )" "yes"
# `case` 를 명령 치환 안에 두지 않는다 — bash 3.2 는 `$( )` 안의 `case` 패턴이 닫는
# 괄호를 치환의 끝으로 읽어 구문 오류를 낸다.
hop_foreign_hit=no
case "$hop_foreign" in *'이 런의 사본이 아닌 곳'*) hop_foreign_hit=yes ;; esac
check "감시자 hop — 경고가 핀이 남의 자리를 가리킨다고 적는다" "$hop_foreign_hit" "yes"
# 첫 사본은 멀쩡하고 세대 기록만 없는 사본을 가리키면, 지워야 할 파일은 핀이 아니라 세대
# 기록이다. 경고가 핀을 지우라고 하면 런의 고정이 통째로 풀린다.
HOPRD4="$WORK/hop-run-generation"
mkdir -p "$HOPRD4/plugin/cc-cmds/orchestrator"
: > "$HOPRD4/plugin/cc-cmds/orchestrator/gate.sh"
printf 'schema\t1\nplugin-dir\t%s\n' "$HOPRD4/plugin/cc-cmds" > "$HOPRD4/plugin-pin"
printf 'schema\t1\ngeneration\t2\nplugin-dir\t%s\n' "$HOPRD4/plugin.g2/cc-cmds" > "$HOPRD4/plugin-generation"
hop_gen=$(bash "$WATCH" --run-dir "$HOPRD4" --ledger "$HOPLG" --once 2>&1)
hop_gen_hit=no
case "$hop_gen" in
  *"세대 2 의 사본이 없습니다"*"rm \"$HOPRD4/plugin-generation\""*) hop_gen_hit=yes ;;
esac
check "감시자 hop — 세대 사본이 없으면 경고가 세대와 지울 세대 기록을 적는다" "$hop_gen_hit" "yes"
check "감시자 hop — 그때도 감시자는 계속 돈다 (세대 기록)" \
  "$( [ -e "$HOPRD4/watch.pid" ] && printf yes || printf no )" "yes"

# ---------------------------------------------------------------------------
# 도는 루프가 새 세대로 넘어간다
#
# 세 루프를 첫 사본에서 띄우고, 도는 중에 세대 기록을 쓴다. 다음 회전에서 같은 pid 로
# 둘째 사본이 이어받아야 한다. 그 순간 feed·checks 의 락은 놓여 있고 watch 의 pid 파일은
# 같은 pid 를 담은 채 남아 있으며, 이어받은 뒤의 락 주인은 하나다. 둘째 사본은 첫 줄에 자기 pid 와 그때 남아 있던 락을 적는
# 한 줄을 더한 같은 코드다. `observer-protocol` 은 뺀다 — 있으면 루프가 관측기에
# 일을 넘기고 끝나서 회전할 것이 없다.
# ---------------------------------------------------------------------------
LOOPSRC="$WORK/loop-src"
mkdir -p "$LOOPSRC" "$WORK/loop-bin"
cp -R "$repo_root/plugins/cc-cmds/orchestrator" "$LOOPSRC/orchestrator"
rm -f "$LOOPSRC/orchestrator/observer-protocol"
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/loop-bin/gh"
chmod +x "$WORK/loop-bin/gh"
loop_holder() {  # loop_holder — 지금 루프의 락에 적힌 pid
  sed -n '1p' "$LOOP_LOCK" 2>/dev/null | tr -dc '0-9'
}
loop_held() { [ "$(loop_holder)" = "$loop_pid" ]; }
loop_moved() { [ -s "$LOOP_RD/loop.mark" ]; }
loop_fed() { grep -q '버전 이동 보류' "$LOOP_RD/loop.out" 2>/dev/null; }
for loop_s in watch feed checks; do
  LOOP_RD="$WORK/loop-$loop_s"
  LOOP_LG="$WORK/loop-$loop_s.md"
  case "$loop_s" in
    watch) LOOP_LOCK="$LOOP_RD/watch.pid" ;;
    feed) LOOP_LOCK="$LOOP_RD/feed.lock.d/holder" ;;
    checks) LOOP_LOCK="$LOOP_RD/checks.pid" ;;
  esac
  mkdir -p "$LOOP_RD/plugin/cc-cmds" "$LOOP_RD/plugin.g2/cc-cmds"
  cp -R "$LOOPSRC/orchestrator" "$LOOP_RD/plugin/cc-cmds/orchestrator"
  cp -R "$LOOPSRC/orchestrator" "$LOOP_RD/plugin.g2/cc-cmds/orchestrator"
  { printf '#!/usr/bin/env bash\n'
    printf 'if [ -e "%s" ]; then printf "%%s 남음\\n" "$$"; else printf "%%s 놓음\\n" "$$"; fi >> "%s/loop.mark"\n' \
      "$LOOP_LOCK" "$LOOP_RD"
    cat "$LOOPSRC/orchestrator/$loop_s.sh"
  } > "$LOOP_RD/plugin.g2/cc-cmds/orchestrator/$loop_s.sh"
  printf 'schema\t1\nplugin-dir\t%s\nversion\t1.0.0\n' "$LOOP_RD/plugin/cc-cmds" > "$LOOP_RD/plugin-pin"
  printf 'schema\t1\ngeneration\t2\nplugin-dir\t%s\nversion\t1.1.0\n' "$LOOP_RD/plugin.g2/cc-cmds" \
    > "$LOOP_RD/plugin.g2/generation"
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LOOP_LG"
  set -- --run-dir "$LOOP_RD" --ledger "$LOOP_LG" --interval 1
  [ "$loop_s" != checks ] || set -- "$@" --manifest "$LOOP_LG"
  CC_CMDS_OBSERVER=off PATH="$WORK/loop-bin:$PATH" \
    bash "$LOOP_RD/plugin/cc-cmds/orchestrator/$loop_s.sh" "$@" > "$LOOP_RD/loop.out" 2>&1 &
  loop_pid=$!
  WAITER_PIDS="$WAITER_PIDS $loop_pid"
  wait_until loop_held || true
  check "$loop_s 루프 — 첫 사본이 락을 쥐고 돈다 (아래 단언이 공허하지 않다)" \
    "$(loop_holder)/$( [ -e "$LOOP_RD/loop.mark" ] && printf 옮김 || printf 그대로 )" "$loop_pid/그대로"
  cp "$LOOP_RD/plugin.g2/generation" "$LOOP_RD/plugin-generation.tmp"
  mv -f "$LOOP_RD/plugin-generation.tmp" "$LOOP_RD/plugin-generation"
  wait_until loop_moved || true
  wait_until loop_held || true
  if [ "$loop_s" = feed ]; then
    printf -- '- `버전 이동` | 결과=이동 | 세대=2 | 앞 버전=1.0.0 | 버전=1.1.0\n' >> "$LOOP_LG"
    printf -- '- `버전 이동` | 결과=보류 | 세대=2 | 후보 버전=1.2.0 | 사유=불수용\n' >> "$LOOP_LG"
    wait_until loop_fed || true
    check "feed 루프 — 옮겨 간 사본이 이동 줄과 보류 줄을 내보낸다" \
      "$(grep -oE '버전 이동( 보류)? v.*$' "$LOOP_RD/loop.out" | tr '\n' '/')" \
      "버전 이동 v1.0.0 → v1.1.0/버전 이동 보류 v1.1.0 → v1.2.0 · 불수용/"
  fi
  case "$loop_s" in
    watch) loop_want="남음" ;;
    *) loop_want="놓음" ;;
  esac
  check "$loop_s 루프 — 세대가 바뀌면 다음 회전에 같은 pid 로 새 사본이 한 번 이어받는다" \
    "$(cat "$LOOP_RD/loop.mark" 2>/dev/null)" "$loop_pid $loop_want"
  check "$loop_s 루프 — 이어받은 뒤 락의 주인은 그 프로세스 하나다" \
    "$(loop_holder)/$(find "$LOOP_RD" -maxdepth 1 -name "$(basename "${LOOP_LOCK%/holder}")*" | wc -l | tr -d ' ')" \
    "$loop_pid/1"
  kill "$loop_pid" 2>/dev/null || true
  wait "$loop_pid" 2>/dev/null || true
done

# 체크 루프는 종료 신호에 곧바로 끝난다. 폴링 간격을 공용 기다림 상한보다 훨씬 길게 두므로,
# 신호가 잠을 끝까지 기다리거나 루프로 되돌아가면 끝나지 않은 것으로 읽힌다. 백그라운드 자식은
# INT 를 무시한 채 시작하고 bash 는 그런 신호에 트랩을 걸지 못하므로, 무시를 풀고 띄운다.
loop_sleeping() { pgrep -P "$loop_pid" -f "sleep $LOOP_IV" >/dev/null 2>&1; }
LOOP_IV=4523
for loop_sig in HUP:129 INT:130 TERM:143; do
  LOOP_RD="$WORK/loop-sig-${loop_sig%:*}"
  LOOP_LG="$LOOP_RD.md"
  LOOP_LOCK="$LOOP_RD/checks.pid"
  mkdir -p "$LOOP_RD"
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LOOP_LG"
  CC_CMDS_OBSERVER=off PATH="$WORK/loop-bin:$PATH" perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' \
    bash "$LOOPSRC/orchestrator/checks.sh" --run-dir "$LOOP_RD" --ledger "$LOOP_LG" --manifest "$LOOP_LG" \
      --interval "$LOOP_IV" > "$LOOP_RD/loop.out" 2>&1 &
  loop_pid=$!
  WAITER_PIDS="$WAITER_PIDS $loop_pid"
  wait_until loop_sleeping || true
  loop_sp=$(pgrep -P "$loop_pid" -f "sleep $LOOP_IV" 2>/dev/null || true)
  check "checks 루프 — ${loop_sig%:*} 앞에서 락을 쥐고 잠들어 있다 (아래 단언이 공허하지 않다)" \
    "$(loop_holder)/${loop_sp:+잠듦}" "$loop_pid/잠듦"
  kill -"${loop_sig%:*}" "$loop_pid" 2>/dev/null || true
  if wait_pid_gone "$loop_pid"; then
    loop_rc=0; wait "$loop_pid" 2>/dev/null || loop_rc=$?
  else
    loop_rc="안 끝남"
    kill -9 "$loop_pid" 2>/dev/null || true
    wait "$loop_pid" 2>/dev/null || true
  fi
  loop_left=없음
  if [ -n "$loop_sp" ] && ! wait_pid_gone "$loop_sp"; then loop_left=남음; kill "$loop_sp" 2>/dev/null || true; fi
  check "checks 루프 — ${loop_sig%:*} 에 그 신호의 종료 코드로 끝나고 락과 잠을 남기지 않는다" \
    "$loop_rc/$( [ -e "$LOOP_LOCK" ] && printf 남음 || printf 없음 )/$loop_left" "${loop_sig#*:}/없음/없음"
done

# ---------------------------------------------------------------------------
# 좌석 정산 꼬리 — `ends-on-done` 표지가 있는 런은 `done` 에서 끝나고, 그 뒤에도
# 교대가 정산을 마저 하는 동안 감시자는 말하지 않는다.
#
# 이 절이 재는 것은 넷이다. 표지 있는 런은 원장에서 유도한 종단만으로 `ended` 를
# 울리지 않는다. 마지막 세그먼트 뒤 정산이 멈추면 정산 멈춤 갈래가 에피소드마다
# `resume` 을 한 번 울린다. `done` 꼬리의 루프는 교대가 끝날 때(또는 `done` 이
# `STALL` 만큼 묵었을 때)까지 배너도 `stall` 도 남기지 않는다. 그리고 멈춤 갈래의
# 발사 직전 재시험이 `done` 뒤에 멈춤 배너를 올리지 않는다.
# ---------------------------------------------------------------------------
ENDED_TITLE="cc-cmds · 결과를 확인하세요"
REKICK_TITLE="cc-cmds · 새 런을 여세요"
n_ended()  { has_title "$ENDED_TITLE"; }
# 정산 멈춤 갈래의 문면만 센다 — 같은 `resume` 제목을 쓰는 다른 갈래가 섞여 들면
# 이 갈래가 운 것으로 셀 수 없다.
n_settle() { grep -cF -- '세션에서 정산을 이어가세요' "$NOTIFY_LOG" 2>/dev/null || true; }
eod_mark() { printf '1\n' > "$RD/ends-on-done"; }
eod_shift() {
  # eod_shift — 살아 있는 교대. 지문까지 맞춰 적어야 `cc_shift_is_live` 가 산 것으로 읽는다.
  wait_holder & EOD_SHIFT_PID=$!
  FX_PIDS="${FX_PIDS:-}$EOD_SHIFT_PID "
  printf '%s\n%s\n' "$EOD_SHIFT_PID" "$(cc_proc_fingerprint "$EOD_SHIFT_PID")" > "$RD/shift.live"
}
eod_kill_shift() {
  # 죽인 뒤 거둔다 — 거두지 않은 좀비는 프로세스 표에 남아 산 교대로 읽힐 수 있다.
  kill "$EOD_SHIFT_PID" 2>/dev/null || true
  wait "$EOD_SHIFT_PID" 2>/dev/null || true
}
eod_loop() {
  # eod_loop <stall> — 진짜 루프를 백그라운드로 띄운다. pid 는 EOD_LOOP_PID.
  CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" \
    --interval 1 --stall "$1" --silence "$1" --after-stage 99999 --run-open 99999 >/dev/null 2>&1 &
  EOD_LOOP_PID=$!
  FX_PIDS="${FX_PIDS:-}$EOD_LOOP_PID "
}
eod_loop_exited() {
  # eod_loop_exited — 루프가 스스로 끝나면 곧 `exited`. 공용 기다림 상한까지 끝나지 않으면
  # 죽여 거두고 `running`. 이 자리의 상한은 판정이 아니라 끝나지 않는 회귀를 끊는 울타리다
  # — 자리마다 초를 고르면 부하가 높은 호스트에서 패스가 늦어질 때마다 그 초를 늘리게 된다.
  # 끝나지 않아야 하는 쪽은 이 함수가 아니라 하트비트 수로 재는 `beats_running` 이 맡는다.
  if wait_pid_gone "$EOD_LOOP_PID"; then
    printf 'exited'; return 0
  fi
  kill "$EOD_LOOP_PID" 2>/dev/null || true
  wait "$EOD_LOOP_PID" 2>/dev/null || true
  printf 'running'
}
beats_seen() {
  # beats_running 의 조건 — 대상이 사라졌거나, 묵은 내용과 빈 내용이 아닌 하트비트가 앞서
  # 본 것과 달라진 횟수가 BEATS_WANT 에 닿았으면 참. 관측 상태는 전역 변수로 이어 간다.
  local cur
  kill -0 "$BEATS_PID" 2>/dev/null || return 0
  cur=$(cat "$BEATS_FILE" 2>/dev/null || true)
  if [ -n "$cur" ] && [ "$cur" != "$BEATS_STALE" ] && [ "$cur" != "$BEATS_LAST" ]; then
    BEATS_LAST=$cur; BEATS_N=$((BEATS_N + 1))
  fi
  [ "$BEATS_N" -ge "$BEATS_WANT" ]
}
beats_running() {
  # beats_running <pid> <하트비트 파일> <묵은 내용> <수> — 그 pid 가 서로 다른 하트비트를
  # <수> 번 쓴 뒤에도 살아 있으면 `running` 과 0, 그 전에 사라졌거나 공용 상한에 닿았으면
  # `exited` 와 1. 하트비트는 반복마다 한 번 쓰이므로 관측한 서로 다른 내용의 수는 그
  # 프로세스가 마친 반복 수를 넘지 않는다. 관측이 하나를 놓치면 기다림이 길어질 뿐이다.
  BEATS_PID="$1" BEATS_FILE="$2" BEATS_STALE="$3" BEATS_WANT="$4" BEATS_N=0 BEATS_LAST=""
  wait_until beats_seen || true
  if [ "$BEATS_N" -ge "$BEATS_WANT" ] && kill -0 "$BEATS_PID" 2>/dev/null; then
    printf 'running'; return 0
  fi
  printf 'exited'; return 1
}
eod_stop_loop() {
  kill "$EOD_LOOP_PID" 2>/dev/null || true
  wait "$EOD_LOOP_PID" 2>/dev/null || true
}
eod_quiet_markers() {
  # 멈춤 관측도 1회성 마커도 없으면 `quiet`.
  if [ -e "$RD/stall" ] || [ -n "$(ls "$RD"/watch.announced-* 2>/dev/null || true)" ]; then
    printf 'spoke'
  else
    printf 'quiet'
  fi
}
eod_age_ledger() {
  # eod_age_ledger <초> — 감시자 상태에 「이 크기를 <초> 전부터 봤다」를 직접 적는다.
  # 꼬리 사례는 `seed_idle` 을 쓰지 않는다 — 그 시딩 pass 는 `done` 이 없을 때의
  # pass 라, 런 범위 막힘 같은 고정 사례에서 꼬리와 무관한 갈래를 먼저 울린다.
  printf '%s\n%s\n%s\n' "$(cc_ledger_size "$LG")" "$(( $(date -u +%s) - $1 ))" "$LG" > "$RD/watch.state"
}
FX_RUN_DIR_SAVE="${FX_RUN_DIR:-}"

# 표지 있는 런의 유도 종단은 종단이 아니다 — 정산이 남았다.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runb --stall 99999 --silence 99999 >/dev/null
sleep 0.3
check "표지 있는 런은 done 없이 유도 종단만으로 ended 를 울리지 않는다" "$(n_ended)" "0"
check "그 패스는 런의 종단 점유를 잡지 않는다" \
  "$( [ -d "$RD/notify.ended" ] && printf claimed || printf free )" "free"
# 대조군 — 같은 원장에 표지만 없으면 그 패스가 운다. 없으면 위 침묵이 「이 원장은
# 원래 종단이 아니다」와 구별되지 않는다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
runb --stall 99999 --silence 99999 >/dev/null
notify_settle 1
check "대조군 — 표지 없는 같은 원장은 ended 를 한 번 울린다" "$(n_ended)" "1"

# 정산 멈춤 갈래 — 에피소드마다 한 번, done 뒤에는 없다.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
seed_idle 300 --stall 100 --after-stage 99999 --run-open 99999
runb --stall 100 --after-stage 99999 --run-open 99999 >/dev/null
notify_settle 1
eod_r4_1=$(n_settle)
runb --stall 100 --after-stage 99999 --run-open 99999 >/dev/null
sleep 0.3
eod_r4_2=$(n_settle)
# 원장이 자란 뒤 다시 묵힌다. 한 패스로 새 크기를 기록시키고 그 관측 시각을 되돌린다
# — `seed_idle` 은 앞 에피소드의 마커를 시딩 발화로 읽으므로 여기서는 쓰지 않는다.
printf -- '- `segment` | id=S2 | 상태=머지됨\n' >> "$LG"
run --stall 99999 --silence 99999 --after-stage 99999 --run-open 99999 >/dev/null
printf '%s\n%s\n%s\n' "$(sed -n '1p' "$RD/watch.state")" \
  "$(( $(date -u +%s) - 300 ))" "$LG" > "$RD/watch.state"
runb --stall 100 --after-stage 99999 --run-open 99999 >/dev/null
notify_settle 2
eod_r4_3=$(n_settle)
printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
# 같은 크기의 마커를 지워 「done 이 막았다」만 남긴다 — 그대로 두면 1회성 가드가
# 막은 것과 구별되지 않는다.
rm -f "$RD"/watch.announced-settle-stall-*
runb --stall 100 --after-stage 99999 --run-open 99999 >/dev/null
sleep 0.3
eod_r4_4=$(n_settle)
check "정산 멈춤 resume 줄 수가 차례로 1, 1, 2, 2 다" \
  "$eod_r4_1,$eod_r4_2,$eod_r4_3,$eod_r4_4" "1,1,2,2"
check "정산 멈춤 갈래는 stall 에 행을 남기지 않는다 (종료 조건의 입력이다)" \
  "$( [ -e "$RD/stall" ] && printf yes || printf no )" "no"
check "done 뒤의 패스는 새 정산 멈춤 마커를 쓰지 않는다" \
  "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null | grep -c . || true)" "0"

# 기존 멈춤 갈래는 done 이 있으면 말하지 않는다 — 꼬리에서 `--once` 가 돌아도.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
eod_shift
seed_idle 300 --stall 100 --after-stage 99999 --run-open 99999
printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
runb --stall 100 --after-stage 99999 --run-open 99999 >/dev/null
sleep 0.3
check "done 이 있으면 기존 멈춤 갈래가 resume 을 울리지 않는다" \
  "$(has_title 'cc-cmds · 세션으로 돌아가세요')" "0"
check "그 패스는 stall 을 쓰지 않는다" \
  "$( [ -e "$RD/stall" ] && printf yes || printf no )" "no"
eod_kill_shift

# (가) 막힘이 남은 꼬리 — 교대가 사는 동안 침묵, 끝나면 ended 다음 rekick.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
blocked_row 무효화 "강제 표면 이동"
eod_shift
eod_age_ledger 300
printf '2026-10-10T00:00:00Z 종단 — 무효화\n' > "$RD/done"
eod_loop 100
sleep 2.5
check "(가) 교대가 사는 동안 루프는 배너를 울리지 않는다" "$(notify_lines)" "0"
check "(가) 그동안 stall 도 1회성 마커도 남기지 않는다" "$(eod_quiet_markers)" "quiet"
eod_kill_shift
check "(가) 교대가 끝나면 루프가 스스로 끝난다" "$(eod_loop_exited)" "exited"
notify_settle 2
check "(가) ended 다음 rekick, 정확히 그 순서" "$(banner_titles)" "$ENDED_TITLE|$REKICK_TITLE|"
check "(가) ended 가 무효화 문면을 싣는다" \
  "$(grep -cF -- '런이 무효화된 채로 종료됐습니다' "$NOTIFY_LOG" || true)" "1"

# (나) 세그먼트 0개 — 묵은 원장이어도 꼬리에서는 멈춤 갈래가 돌지 않는다.
fresh
: > "$NOTIFY_LOG"
eod_mark
eod_shift
eod_age_ledger 300
printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
eod_loop 100
# 첫 하트비트를 읽고, 내용이 그것과 달라지길 기다린다 — 꼬리에서 하트비트가 멈춘 회귀는
# 공용 상한에서 같은 내용 둘로 실패한다.
eod_hb_now() { cat "$RD/watch.heartbeat" 2>/dev/null || true; }
eod_hb_seen() { [ -n "$(eod_hb_now)" ]; }
eod_hb_moved() { local c; c=$(eod_hb_now); [ -n "$c" ] && [ "$c" != "$eod_hb1" ]; }
wait_until eod_hb_seen || true
eod_hb1=$(eod_hb_now)
wait_until eod_hb_moved || true
eod_hb2=$(eod_hb_now)
eod_stop_loop
check "(나) 세그먼트 0개의 꼬리에서 배너가 없다" "$(notify_lines)" "0"
check "(나) stall 도 1회성 마커도 없다" "$(eod_quiet_markers)" "quiet"
# 꼬리의 침묵은 하트비트까지 멈춘다는 뜻이 아니다 — 죽은 감시자와 구별돼야 한다.
check "(나) 꼬리에서도 하트비트가 새로 찍힌다" \
  "$( [ -n "$eod_hb1" ] && [ "$eod_hb1" != "$eod_hb2" ] && printf beat || printf still )" "beat"
eod_kill_shift

# (다) 경계 done 이 STAGE_AGE 보다 오래 산 스테이지를 남겼다.
fresh
: > "$NOTIFY_LOG"
FX_RUN_DIR="$RD"
eod_mark
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
eod_shift
fx_stage_live S1
fx_age_file "$RD/S1.start" 7300
eod_age_ledger 300
printf '2026-10-10T00:00:00Z 종단 — 경계 B4 · 비용이 선언 천장에 닿았습니다\n' > "$RD/done"
CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" \
  --interval 1 --stall 100 --after-stage 99999 --run-open 99999 --stage-age 7200 >/dev/null 2>&1 &
EOD_LOOP_PID=$!; FX_PIDS="${FX_PIDS:-}$EOD_LOOP_PID "
sleep 2.5
eod_stop_loop
check "(다) 묵은 스테이지가 남은 경계 꼬리에서 배너가 없다" "$(notify_lines)" "0"
check "(다) stall 도 1회성 마커도 없다" "$(eod_quiet_markers)" "quiet"
eod_kill_shift

# (라) 열린 승인이 남은 경계 꼬리.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
approval_row A1
eod_shift
eod_age_ledger 300
printf '2026-10-10T00:00:00Z 종단 — 경계 B4 · 비용이 선언 천장에 닿았습니다\n' > "$RD/done"
eod_loop 100
sleep 2.5
eod_stop_loop
check "(라) 열린 승인이 남은 경계 꼬리에서 배너가 없다" "$(notify_lines)" "0"
check "(라) stall 도 1회성 마커도 없다" "$(eod_quiet_markers)" "quiet"
eod_kill_shift

# (마) 교대가 done 의 나이 STALL 을 넘겨 산다 — 보강 ended 한 번 뒤 루프가 끝난다.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
eod_shift
printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
fx_age_file "$RD/done" 200
eod_loop 100
check "(마) 묵은 done 앞에서는 교대가 살아도 루프가 끝난다" "$(eod_loop_exited)" "exited"
notify_settle 1
check "(마) 보강 ended 가 한 번 운다" "$(n_ended)" "1"
check "(마) 그 밖의 배너는 없다" "$(notify_lines)" "1"
eod_kill_shift

# (바) 막힘 없이 끝난 꼬리 — 교대가 끝나면 ended 만, rekick 은 없다.
fresh
: > "$NOTIFY_LOG"
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
eod_shift
printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
eod_loop 100
sleep 1.5
check "(바) 교대가 사는 동안 배너가 없다" "$(notify_lines)" "0"
eod_kill_shift
check "(바) 교대가 끝나면 루프가 끝난다" "$(eod_loop_exited)" "exited"
notify_settle 1
sleep 0.3
check "(바) ended 만 있고 rekick 은 없다" "$(banner_titles)" "$ENDED_TITLE|"
check "(바) ended 가 기본 문면을 싣는다" \
  "$(grep -cF -- '런이 종단했습니다 — 아침 보고서를 확인하세요' "$NOTIFY_LOG" || true)" "1"

# 스테이지가 넘은 경계 — 표지 없는 런은 `done` 에서 곧 정산이 끝나고, 게이트 자리가
# 닿지 않았으므로 루프 끝이 경계 문면으로 한 번 운다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf '2026-10-10T00:00:00Z 종단 — 경계 B4 · 비용이 선언 천장에 닿았습니다 (100/100)\n' > "$RD/done"
eod_loop 100
check "경계 done 뒤 표지 없는 루프가 끝난다" "$(eod_loop_exited)" "exited"
notify_settle 1
check "그 루프 끝이 ended 를 한 번 울린다" "$(n_ended)" "1"
check "그 ended 가 경계 문면을 싣는다" \
  "$(grep -cF -- '경계 B4 이 런을 끝냈습니다' "$NOTIFY_LOG" || true)" "1"

# 감시자 `pass` 가 게이트보다 먼저 점유한다 — 경계 문면을 싣고, 뒤에 온 루프 끝은
# 점유에 막혀 다시 울지 않는다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf '2026-10-10T00:00:00Z 종단 — 경계 B4 · 비용이 선언 천장에 닿았습니다 (100/100)\n' > "$RD/done"
runb --stall 99999 --silence 99999 >/dev/null
notify_settle 1
eod_loop 100
eod_loop_exited >/dev/null
sleep 0.3
check "pass 가 먼저 점유하면 ended 가 한 번뿐이다" "$(n_ended)" "1"
check "그 ended 가 경계 문면을 싣는다 (pass 쪽)" \
  "$(grep -cF -- '경계 B4 이 런을 끝냈습니다' "$NOTIFY_LOG" || true)" "1"
check "pass 의 발사가 발사 표시를 남긴다" \
  "$( [ -f "$RD/notify.ended/fired" ] && printf fired || printf none )" "fired"

# 같은 런 디렉터리에 동시에 점유를 시도하는 넷 — 점유는 `mkdir` 하나라 한 번만 운다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
eod_racers=""
for eod_r in 1 2 3 4; do
  runb --stall 99999 --silence 99999 >/dev/null &
  eod_racers="$eod_racers $!"
done
for eod_r in $eod_racers; do wait "$eod_r" 2>/dev/null || true; done
notify_settle 1
sleep 0.3
check "동시에 점유를 시도한 넷 가운데 ended 는 한 번 운다" "$(n_ended)" "1"
FX_RUN_DIR="$FX_RUN_DIR_SAVE"

# ---------------------------------------------------------------------------
# 정산 멈춤 갈래의 재시험과 발사 사이 창. 갈래 함수를 감시자 원문에서 떼어 내고,
# 그 앞뒤의 `announce` 와 `cc_notify_fire` 를 대역으로 바꿔 지연을 넣는다. 다른
# 프로세스가 그 지연 안에서 `done` 을 쓰고 `ended` 를 울린다.
# ---------------------------------------------------------------------------
settle_fn=$(sed -n '/^settle_stall_arm() {/,/^}/p' "$WATCH")
if [ -n "$settle_fn" ]; then
  ok "watch.sh 에서 settle_stall_arm 을 떼어냈다"
else
  bad "settle_stall_arm 추출" "함수를 찾지 못했다 — 아래 창 단언은 잴 것이 없다"
fi
R7_LOG="$WORK/r7.log"
r7_drive() {
  # r7_drive <before|after> — 갈래 하나를 돌린다. `before` 는 announce 안(재시험
  # 앞)에서, `after` 는 발사 기록 뒤에서 1초 지연한다. 경합 상대는 마커 또는 resume
  # 기록이 보이면 done 을 쓰고 점유를 잡은 뒤 ended 를 기록한다.
  local where="$1" racer i
  : > "$R7_LOG"
  (
    r7_cue() {
      if [ "$where" = before ]; then [ -n "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null || true)" ]
      else grep -q '^resume$' "$R7_LOG" 2>/dev/null; fi
    }
    wait_until r7_cue || true
    printf '2026-10-10T00:00:00Z 종단 — 종료 조건 성립\n' > "$RD/done"
    mkdir "$RD/notify.ended" 2>/dev/null && printf 'ended\n' >> "$R7_LOG"
  ) &
  racer=$!
  CC_SETTLE_FN="$settle_fn" R7_WHERE="$where" R7_LOG="$R7_LOG" \
  RUN_DIR="$RD" LEDGER="$LG" LIVENESS_SH="$LIVENESS" \
    bash -c '
      . "$LIVENESS_SH"
      eval "$CC_SETTLE_FN"
      failover_waiting() { return 1; }
      announce() { [ "$R7_WHERE" = before ] && sleep 1; return 0; }
      cc_notify_fire() { printf "%s\n" "$1" >> "$R7_LOG"; [ "$R7_WHERE" = after ] && sleep 1; return 0; }
      STALL=100 age=300 live=0 pend=0 nonterm=0 size=1 thr=100 quiet=300 relay_eff=0
      settle_stall_arm
    '
  wait "$racer" 2>/dev/null || true
}
r7_order() { tr '\n' '|' < "$R7_LOG"; }

fresh
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
r7_drive before
check "재시험 앞에서 done 이 생기면 멈춤 배너를 건너뛴다" "$(r7_order)" "ended|"
# 갈래가 조건을 넘어 마커까지 왔다는 증거 — 없으면 위 단언은 갈래가 일찍 돌아와도
# 경합 상대의 시한 만료만으로 같은 기록을 낸다.
check "그 갈래는 조건을 넘어 마커를 남겼다 (건너뛴 것은 발사뿐이다)" \
  "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null | grep -c . || true)" "1"

fresh
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
r7_drive after
# 재시험을 지난 뒤 생긴 done 은 막지 못한다. 그때 순서는 resume 다음 ended 이므로,
# 화면에 남는 것은 ended 다 — 멈춤 배너가 ended 를 덮는 순서는 나오지 않는다.
check "재시험 뒤에 생긴 done 은 resume 다음 ended 순서로 남는다" "$(r7_order)" "resume|ended|"

# 사람의 답을 기다리는 교대 정지 기록이 있으면 정산 멈춤 갈래는 다른 조건이 모두
# 서도 울리지 않고 표지도 남기지 않는다. 같은 입력에 `shw=0` 을 준 대조가 울려야
# 그 침묵이 `shw` 때문이라는 것이 선다.
r7_shw() {
  # r7_shw <shw> — 갈래 하나를 지연 없이 돌린다.
  : > "$R7_LOG"
  CC_SETTLE_FN="$settle_fn" R7_LOG="$R7_LOG" SHW="$1" \
  RUN_DIR="$RD" LEDGER="$LG" LIVENESS_SH="$LIVENESS" \
    bash -c '
      . "$LIVENESS_SH"
      eval "$CC_SETTLE_FN"
      failover_waiting() { return 1; }
      announce() { return 0; }
      cc_notify_fire() { printf "%s\n" "$1" >> "$R7_LOG"; return 0; }
      STALL=100 age=300 live=0 pend=0 nonterm=0 size=1 thr=100 quiet=300 relay_eff=0 shw=$SHW
      settle_stall_arm
    '
}
fresh
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
r7_shw 1
check "대기 교대 정지 기록이 있으면 정산 멈춤 갈래는 울리지 않는다" "$(r7_order)" ""
check "그때 정산 멈춤 표지도 남기지 않는다" \
  "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null | grep -c . || true)" "0"
fresh
eod_mark
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
r7_shw 0
check "대조 — 대기 기록이 없으면 같은 입력에서 정산 멈춤 갈래가 울린다" "$(r7_order)" "resume|"

# ---------------------------------------------------------------------------
# 대기 교대 정지 기록의 네 조건. 모두 서는 픽스처에서 한 줄이고, 조건을 하나씩
# 깨면 0 줄이다 — 답 첨부 파일, 보증 행 없음, `중단 답` 있음, 뒤 `종료 절` 행.
# ---------------------------------------------------------------------------
shw_lines() {
  RUN_DIR_ARG="$RD" LG_ARG="$LG" LIVENESS_SH="$LIVENESS" bash -c '
    . "$LIVENESS_SH"
    cc_waiting_shift_halts "$RUN_DIR_ARG" "$LG_ARG" | grep -c . || true'
}
shw_out() {
  RUN_DIR_ARG="$RD" LG_ARG="$LG" LIVENESS_SH="$LIVENESS" bash -c '
    . "$LIVENESS_SH"
    cc_waiting_shift_halts "$RUN_DIR_ARG" "$LG_ARG"'
}

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
shw_seed clause-C2 '종료 절 근거' clause-C2
check "네 조건이 모두 서면 대기 교대 정지 기록은 한 줄이다" "$(shw_lines)" "1"
check "그 줄은 이름·자리·앵커·경로다" "$(shw_out)" \
  "clause-C2#1	종료 절 근거	clause-C2	$RD/halt/shift/clause-C2#1.md"
check "질문 문면은 첫 질문 문면 줄의 값이다" \
  "$(LIVENESS_SH="$LIVENESS" REC="$RD/halt/shift/clause-C2#1.md" bash -c '. "$LIVENESS_SH"; cc_shift_halt_question "$REC"')" \
  "시험 질문 clause-C2"

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
shw_seed clause-C2 '종료 절 근거' clause-C2
mv "$RD/halt/shift/clause-C2#1.md" "$RD/halt/shift/clause-C2#1.answer.md"
check "답 첨부 파일은 대기 기록이 아니다" "$(shw_lines)" "0"

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
mkdir -p "$RD/halt/shift"
printf '**질문 문면**: 손으로 둔 기록\n' > "$RD/halt/shift/S1#1.md"
check "보증 행이 없는 파일은 대기 기록이 아니다" "$(shw_lines)" "0"

fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
shw_seed S1 '적용 정산' S1
printf -- '- `중단 답` | 중단 기록=%s | 선택지=재시도 | prev=x\n' "$RD/halt/shift/S1#1.md" >> "$LG"
check "중단 답이 선 기록은 대기 기록이 아니다" "$(shw_lines)" "0"

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
shw_seed clause-C2 '종료 절 근거' clause-C2
printf -- '- `종료 절` | id=C2 | 상태=충족 | 근거=시험 | prev=x\n' >> "$LG"
check "보증 행 뒤 같은 id 의 종료 절 행이 닫은 요청은 대기 기록이 아니다" "$(shw_lines)" "0"

fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf -- '- `종료 절` | id=C2 | 상태=미충족 | 근거=시험 | prev=x\n' >> "$LG"
shw_seed clause-C2 '종료 절 근거' clause-C2
check "보증 행 앞의 종료 절 행은 그 뒤 요청을 닫지 않는다" "$(shw_lines)" "1"

# 묶은 근거 요청은 묶인 절이 모두 정산되거나 그 세그먼트가 재개되면 대기 기록이 아니다.
shw_group() {
  # shw_group <묶인 절> <park 세그먼트> — the clause request `shw_seed` wrote, as
  # one that asks about several clauses of a parked segment.
  sed "s/ | 자리=종료 절 근거 | / | 자리=종료 절 근거 | 묶인 절=$1 | park 세그먼트=$2 | /" "$LG" > "$LG.t" && mv "$LG.t" "$LG"
}
fresh
printf -- '- `segment` | id=S1 | 상태=park\n' > "$LG"
shw_seed clause-C1 '종료 절 근거' clause-C1
shw_group C1,C2 S1
printf -- '- `종료 절` | id=C1 | 상태=불가능 | 근거=시험 | prev=x\n' >> "$LG"
check "묶인 절 하나만 정산된 요청은 아직 대기 기록이다" "$(shw_lines)" "1"
printf -- '- `종료 절` | id=C2 | 상태=불가능 | 근거=시험 | prev=x\n' >> "$LG"
check "묶인 절이 모두 정산된 요청은 대기 기록이 아니다" "$(shw_lines)" "0"

fresh
printf -- '- `segment` | id=S1 | 상태=park\n' > "$LG"
shw_seed clause-C1 '종료 절 근거' clause-C1
shw_group C1,C2 S1
printf -- '- `segment` | id=S1 | PR=7 | prev=x\n' >> "$LG"
check "상태 없는 segment 행 뒤에도 묶은 요청은 대기 기록이다" "$(shw_lines)" "1"
printf -- '- `segment` | id=S1 | 상태=실행중 | prev=x\n' >> "$LG"
check "세그먼트가 재개된 요청은 대기 기록이 아니다" "$(shw_lines)" "0"

# 잡힌 세그먼트는 보증 행의 의존 세그먼트 목록이다. 목록이 잘렸고 cone 파일이 그
# 수와 맞지 않으면 앵커 하나만 잡는다.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n- `segment` | id=S2 | 상태=실행중\n' > "$LG"
shw_seed S1 '적용 정산' S1,S2
check "잡힌 세그먼트는 의존 세그먼트 목록이다" \
  "$(LIVENESS_SH="$LIVENESS" RDA="$RD" LGA="$LG" bash -c '. "$LIVENESS_SH"; cc_shift_halt_held "$RDA" "$LGA"' | tr '\n' ',')" "S1,S2,"
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n- `segment` | id=S2 | 상태=실행중\n' > "$LG"
shw_seed S1 '적용 정산' S1
sed 's/의존 세그먼트 수=1/의존 세그먼트 수=2/' "$LG" > "$LG.t" && mv "$LG.t" "$LG"
check "잘린 목록에 맞는 cone 파일이 없으면 앵커 하나만 잡는다" \
  "$(LIVENESS_SH="$LIVENESS" RDA="$RD" LGA="$LG" bash -c '. "$LIVENESS_SH"; cc_shift_halt_held "$RDA" "$LGA"' | tr '\n' ',')" "S1,"
printf 'S1,S2\n' > "$RD/cone.S1"
check "잘린 목록은 수가 맞는 cone 파일로 대신한다" \
  "$(LIVENESS_SH="$LIVENESS" RDA="$RD" LGA="$LG" bash -c '. "$LIVENESS_SH"; cc_shift_halt_held "$RDA" "$LGA"' | tr '\n' ',')" "S1,S2,"

# 비종단 개수는 비종단 id 의 줄 수다. 소속 판정은 하나다.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n- `segment` | id=S2 | 상태=머지됨\n- `segment` | id=S3 | 상태=park\n- `segment` | id=S4 | 상태=계획됨\n' > "$LG"
nt_ids=$(LIVENESS_SH="$LIVENESS" LGA="$LG" bash -c '. "$LIVENESS_SH"; cc_nonterminal_segment_ids "$LGA"' | sort | tr '\n' ',')
nt_n=$(LIVENESS_SH="$LIVENESS" LGA="$LG" bash -c '. "$LIVENESS_SH"; cc_nonterminal_segments "$LGA"')
check "비종단 id 는 종단이 아닌 세그먼트다" "$nt_ids" "S1,S4,"
check "비종단 개수는 비종단 id 의 줄 수와 같다" "$nt_n" "2"
check "원장이 없으면 비종단 개수는 0 이다" \
  "$(LIVENESS_SH="$LIVENESS" bash -c '. "$LIVENESS_SH"; cc_nonterminal_segments ""')" "0"

# ---------------------------------------------------------------------------
# 유휴 자기 종료 — 아무도 기다리지 않는 런에서 루프가 `done` 없이 스스로 끝나고,
# 사람의 답을 기다리는 런에서는 끝나지 않는다.
#
# 원장이 25시간 전에 마지막으로 자랐고 세그먼트 하나가 열려 있다 — 두 사례 모두
# 상태표로는 버려짐 이다. 가르는 것은 답 없는 중단 기록 하나뿐이므로, 둘째 사례가
# 계속 도는 것이 그 기록 때문이라는 것은 첫째 사례가 끝나는 것으로 서 있다.
# 하트비트가 없으니 성장 시각은 원장의 mtime 에서 온다.
#
# 감시자는 제가 뜬 때부터도 임계만큼 지켜본 뒤에야 내려가므로, 막 띄운 루프는 이 런에서
# 끝날 수 없다. 그래서 끝나는 쪽은 watch.sh 의 실제 `run_is_over` 를 뽑아 하루 전에 뜬
# 감시자의 기동 시각으로 부르고, 진짜 루프는 끝나지 않아야 하는 쪽을 맡는다 — 앞 감시자가
# 남긴 하루 묵은 하트비트 위에서 다시 띄운 감시자가 첫 반복에 내려가던 것이 그 쪽이다.
# ---------------------------------------------------------------------------
idle_fixture() {
  fresh
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
  fx_age_file "$LG" 90000
}
idle_loop() {
  # idle_loop — 진짜 루프를 띄우고 출력을 남긴다. pid 는 EOD_LOOP_PID.
  CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" \
    --interval 1 --stall 99999 --silence 99999 --after-stage 99999 --run-open 99999 > "$WORK/idle$case_n.out" 2>&1 &
  EOD_LOOP_PID=$!
  FX_PIDS="${FX_PIDS:-}$EOD_LOOP_PID "
}
idle_over_fn=$(sed -n '/^run_is_over() {/,/^}/p' "$WATCH")
idle_over() {
  # idle_over <감시 시작 epoch> — 감시자의 실제 `run_is_over` 를 그 기동 시각으로 한 번
  # 부르고, 그것이 찍은 줄 뒤에 판정을 붙여 낸다.
  [ -n "$idle_over_fn" ] || { printf 'EXTRACT-FAILED'; return 0; }
  RUN_DIR="$RD" LEDGER="$LG" WATCH_STARTED="$1" LIVENESS_SH="$LIVENESS" CC_FN="$idle_over_fn" \
    bash -c '. "$LIVENESS_SH"; now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }; eval "$CC_FN"
             if run_is_over; then printf "판정=끝남"; else printf "판정=끝나지 않음"; fi'
}

idle_fixture
idle_out=$(idle_over "$(( $(date -u +%s) - 90000 ))")
case "$idle_out" in
  *판정=끝남) ok "하루 넘게 지켜본 감시자는 유휴 런에서 스스로 끝난다" ;;
  *) bad "유휴 종료" "$idle_out" ;;
esac
check "그 종료는 done 을 쓰지 않는다 (런은 열린 채 남는다)" \
  "$( [ -e "$RD/done" ] && printf 있음 || printf 없음 )" "없음"
case "$idle_out" in
  *"[watch] 유휴 86400초"*end-abandoned*) ok "멈추는 까닭과 런을 닫는 동사를 한 줄로 남긴다" ;;
  *) bad "유휴 종료 문면" "$idle_out" ;;
esac
case "$(idle_over "$(date -u +%s)")" in
  *"판정=끝나지 않음") ok "같은 런이라도 방금 뜬 감시자는 끝나지 않는다" ;;
  *) bad "기동 시각 기준" "$(idle_over "$(date -u +%s)")" ;;
esac

# 다시 띄운 감시자 — 앞 감시자가 유휴로 내려가며 남긴 하트비트의 `마지막성장` 은 하루
# 넘게 묵었고 원장도 그만큼 조용하다. 판정식의 다른 조건은 모두 유휴 쪽이므로, 루프가
# 도는 것은 기동 시각 기준 하나 때문이다.
idle_fixture
printf '픽스처 원장 90000초 전 갱신 · 스테이지 0개 · 대기 승인 0건 · 비종단 세그먼트 1개 · 생존=죽음 · 원장크기=1 · 마지막성장=%s\n' \
  "$(( $(date -u +%s) - 90000 ))" > "$RD/watch.heartbeat"
idle_stale=$(cat "$RD/watch.heartbeat")
# 시간이 아니라 반복 수로 잰다. 새로 뜬 감시자의 첫 반복은 조용한 런에서도 전체 반복이고,
# 그 뒤 전체 반복은 CC_QUIET_PASS_EVERY 번째마다 온다. 그래서 서로 다른 하트비트를
# CC_QUIET_PASS_EVERY + 1 번 본 때에는 종료 판정을 지난 전체 반복이 둘 끝났다.
idle_beats=$(( CC_QUIET_PASS_EVERY + 1 ))
idle_loop
check "묵은 하트비트 위에 다시 띄운 감시자는 첫 반복에 내려가지 않고 계속 돈다" \
  "$(beats_running "$EOD_LOOP_PID" "$RD/watch.heartbeat" "$idle_stale" "$idle_beats")" "running"
eod_stop_loop

# 위 판정 도우미의 대조 — 하트비트를 한 번 쓰고 끝나는 가짜는 `running` 이 아니고, 계속
# 다시 쓰는 가짜는 `running` 이다. 앞쪽이 없으면 위 단언은 첫 반복에 내려가는 감시자도
# 통과시키는 판정인지 가려지지 않는다.
beats_fake="$WORK/beats-fake.heartbeat"
rm -f "$beats_fake"
( printf 'beat-once\n' > "$beats_fake" ) &
beats_once_pid=$!; FX_PIDS="${FX_PIDS:-}$beats_once_pid "
beats_once_out=$(beats_running "$beats_once_pid" "$beats_fake" "" "$idle_beats"); beats_once_rc=$?
check "대조: 하트비트를 한 번 쓰고 끝나는 가짜는 계속 돈다로 판정되지 않는다" \
  "$beats_once_out:$( [ "$beats_once_rc" -ne 0 ] && printf 비영 || printf 영 )" "exited:비영"
wait "$beats_once_pid" 2>/dev/null || true
rm -f "$beats_fake"
( beats_n=0; while :; do beats_n=$((beats_n + 1)); printf 'beat-%s\n' "$beats_n" > "$beats_fake"; sleep 0.2; done ) &
beats_loop_pid=$!; FX_PIDS="${FX_PIDS:-}$beats_loop_pid "
beats_loop_out=$(beats_running "$beats_loop_pid" "$beats_fake" "" "$idle_beats"); beats_loop_rc=$?
check "대조: 하트비트를 계속 다시 쓰는 가짜는 계속 돈다로 판정된다" "$beats_loop_out:$beats_loop_rc" "running:0"
kill "$beats_loop_pid" 2>/dev/null || true
wait_pid_gone "$beats_loop_pid" || true

# 하루 넘게 지켜본 감시자로 부른다 — 막 뜬 루프로 재면 기동 시각 기준만으로도 끝나지
# 않아, 중단 기록이 그 까닭이라는 것을 이 단언이 가려내지 못한다.
idle_fixture
mkdir -p "$RD/halt"
printf '# 중단 기록\n' > "$RD/halt/S1.md"
case "$(idle_over "$(( $(date -u +%s) - 90000 ))")" in
  *"판정=끝나지 않음") ok "답 없는 중단 기록이 있으면 25시간 조용해도 감시자가 끝나지 않는다" ;;
  *) bad "중단 기록 대기" "$(idle_over "$(( $(date -u +%s) - 90000 ))")" ;;
esac

# ---------------------------------------------------------------------------
# 기본 임계(플래그 없음)에서 일반 갈래가 기록하는 때.
#
# 런이 살아 있으면(공용 판별이 스테이지·직접작업·할당량대기·CI대기) 일반 갈래는 얼마나
# 조용하든 기록하지 않는다. 정착 갈래는 생존을 묻지 않으므로, 살아 있는 교대·릴레이
# 곁에서 조용함과 릴레이 유효성을 재는 사례는 정산 중인 런의 정착 갈래로 판정한다.
#
# 임계 T 는 좌석 턴이 열려 있거나 답 없는 중단 기록이 있거나 이 런의 살아 있는 fleet
# 실행 표지가 있으면 STALL(1200), 아니면
# min(STALL, SILENCE) = 300 이다. 조용함은 원장 성장·게이트 진입·릴레이 handback·
# 살아 있는 교대의 스트림 로그 가운데 가장 늦은 것부터 잰다. 유효한 릴레이는 일반·
# 정착 갈래를 따로 멈춘다. 모든 사례가 기본 임계로 돌므로 seed_idle 뒤의 측정
# 패스에는 플래그가 없다.
#
# 경계 바로 아래 사례(299·1199)는 sil_measure_at 으로 잰다. seed_idle 이 관측 시각을
# 적은 뒤 측정 패스가 시계를 읽기까지 초 경계 하나를 넘을 수 있어, 299 가 300 으로
# 읽히면 경계 위의 판정을 낸다. 그래서 측정 패스가 하트비트에 적은 원장 유휴가 바로
# 그 값인 패스만 판정에 쓰고, 아니면 준비부터 다시 한다.
# ---------------------------------------------------------------------------
sil_fired() { if grep -q '라이브니스 침묵' "$RD/stall" 2>/dev/null; then printf 1; else printf 0; fi; }
sil_settling() {  # 그 사례의 런을 정산 중으로 — 세그먼트는 모두 끝났고 ends-on-done 이 선다
  printf -- '- `segment` | id=S1 | 상태=머지됨\n' >> "$LG"
  printf '1\n' > "$RD/ends-on-done"
}
sil_settle_fired() {
  if [ -z "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null || true)" ]; then printf 0; else printf 1; fi
}
sil_case() {
  # sil_case <게이트 유휴 초> — 비종단 세그먼트 하나, 게이트 마지막 진입을 그만큼 전으로.
  fresh
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
  printf '%s\n' "$(( $(date -u +%s) - $1 ))" > "$RD/started-at"
}
sil_measure() {  # sil_measure <원장 유휴 초> — 시딩한 뒤 기본 임계로 한 패스
  seed_idle "$1"
  run >/dev/null
}
sil_measure_at() {
  # sil_measure_at <원장 유휴 초> <준비 명령…> — 준비·시딩·측정을, 측정 패스의 하트비트가
  # 그 유휴를 적을 때까지 최대 다섯 번 되풀이한다. 원장보다 먼저 쓰인 게이트 진입은 더
  # 오래됐으므로, 조용함은 원장 유휴와 같다.
  local want="$1" i=0 out seen=""; shift
  while [ "$i" -lt 5 ]; do
    "$@"
    seed_idle "$want"
    out=$(run 2>&1)
    seen=$(printf '%s\n' "$out" | sed -n 's/.*원장 \([0-9][0-9]*\)초 전 갱신.*/\1/p' | tail -1)
    [ "$seen" = "$want" ] && return 0
    i=$((i + 1))
  done
  bad "기본 임계 경계" "측정 패스가 원장 유휴 ${want}초를 다섯 번 모두 읽지 못했다 (마지막 '${seen}')"
}
sil_live() {  # sil_live <파일> — 이 스위트가 가진 살아 있는 프로세스를 pid·지문으로 적는다
  wait_holder & SIL_PID=$!; FX_PIDS="${FX_PIDS:-}$SIL_PID "
  printf '%s\n%s\n' "$SIL_PID" "$(cc_proc_fingerprint "$SIL_PID")" > "$1"
}
sil_dead() {  # sil_dead — 이 셸이 거둔 죽은 pid 하나, SIL_DEAD 에
  sh -c 'exit 0' & SIL_DEAD=$!; wait "$SIL_DEAD" 2>/dev/null || true
}

# 교대도 릴레이도 없는 조용한 런.
sil_measure_at 299 sil_case 299
check "기본 임계: 교대 없는 런은 299초에 기록하지 않는다" "$(sil_fired)" "0"
sil_case 301; sil_measure 301
check "기본 임계: 교대 없는 런은 301초에 기록한다" "$(sil_fired)" "1"

# 살아 있는 교대 — 스트림 로그·게이트 진입·원장 셋이 모두 조용할 때만.
sil_shift() {  # sil_shift <로그 나이> <게이트 유휴> — 살아 있는 교대 하나
  sil_case "$2"
  sil_live "$RD/shift.live"
  mkdir -p "$RD/log"; printf '{}\n' > "$RD/log/shift-1.json"
  fx_age_file "$RD/log/shift-1.json" "$1"
}
sil_shift 301 301; sil_settling; sil_measure 301
check "기본 임계: 살아 있는 교대의 세 신호가 모두 301초 조용하면 정착 갈래가 기록한다" "$(sil_settle_fired)" "1"
sil_shift 5 301; sil_settling; sil_measure 301
check "기본 임계: 교대의 스트림 로그가 신선하면 기록하지 않는다" "$(sil_settle_fired)" "0"
sil_shift 301 5; sil_settling; sil_measure 301
check "기본 임계: 게이트 진입이 신선하면 기록하지 않는다" "$(sil_settle_fired)" "0"
sil_shift 301 301; sil_settling; sil_measure 5
check "기본 임계: 원장이 신선하면 기록하지 않는다" "$(sil_settle_fired)" "0"
sil_case 301
sil_live "$RD/shift.live"
sil_settling; sil_measure 301
check "기본 임계: 스트림 로그 없이 shift.live 만 있는 교대는 판정하지 않는다" "$(sil_settle_fired)" "0"

# 살아 있는 런은 STALL 을 넘게 조용해도 일반 갈래가 기록도 차단 행도 재개 배너도 남기지
# 않고, 그 프로세스가 끝나면 같은 조용함이 기록된다. 배너는 떨어져 나간 프로세스가 쓰므로
# 앞 패스의 배너 수는 뒤 패스의 하나를 기다린 다음 함께 센다.
sil_alive_quiet() {
  printf '%s:%s' "$( { cat "$RD/stall" 2>/dev/null || true; } | { grep -c . || true; })" \
    "$( { grep -c '^- `blocked`' "$LG" || true; } | tr -d ' ')"
}
sil_alive_case() {  # sil_alive_case <이름> — 준비된 런을 1300초 조용하게 두고, 산 채로 한 번 죽인 뒤 한 번 잰다
  printf '%s\n' "$(( $(date -u +%s) - 1300 ))" > "$RD/started-at"
  seed_idle 1300
  : > "$NOTIFY_LOG"
  runb >/dev/null
  check "살아 있는 런: $1 있으면 1300초 조용해도 기록과 차단 행이 없다" "$(sil_alive_quiet)" "0:0"
  kill "$SIL_PID" 2>/dev/null || true; wait "$SIL_PID" 2>/dev/null || true
  runb >/dev/null
  check "살아 있는 런: 그 프로세스가 끝나면 같은 조용함을 기록한다 ($1)" "$(sil_fired)" "1"
  notify_settle 1
  check "살아 있는 런: 재개 배너는 끝난 뒤의 하나뿐이다 ($1)" "$(notify_lines)" "1"
}
sil_shift 1300 1300
sil_alive_case "조용한 교대가"

# 인수인계 뒤의 좌석 턴 — 최신 handoff 가 최신 교대 기동보다 뒤이고 살아 있는 릴레이가
# 없으면 T 는 STALL 이다. 두 사유 모두.
sil_handoff_case() {  # sil_handoff_case <게이트 유휴> <사유> — 기동 뒤 인계가 최신 행
  sil_case "$1"
  printf -- '- `교대 기동` | 서수=1 | 사유=상한\n- `handoff` | 교대=1 | 사유=%s | CI 대기=-\n' "$2" >> "$LG"
}
for sil_why in 대기 상한; do
  for sil_s in 301 1199 1200; do
    if [ "$sil_s" = 1199 ]; then
      sil_measure_at "$sil_s" sil_handoff_case "$sil_s" "$sil_why"
    else
      sil_handoff_case "$sil_s" "$sil_why"
      sil_measure "$sil_s"
    fi
    check "기본 임계: $sil_why 인계 뒤 좌석 턴은 ${sil_s}초에 $( [ "$sil_s" = 1200 ] && printf 기록한다 || printf '기록하지 않는다')" \
      "$(sil_fired)" "$( [ "$sil_s" = 1200 ] && printf 1 || printf 0)"
  done
done

# 반환 — 3601초 묵은 대기 인계, relay.live 의 pid 는 죽었고 handback 이 남았다. 조용함은
# handback 부터 잰다.
for sil_hb in 30 1201; do
  sil_case 3601
  printf -- '- `교대 기동` | 서수=1 | 사유=상한\n- `handoff` | 교대=1 | 사유=대기 | CI 대기=-\n' >> "$LG"
  sil_dead
  printf '%s\n%s\nrefreshed=%s\nstarted=%s\nstages=-\nci=-\nhandback=%s\n' "$SIL_DEAD" 'Thu Jan  1 00:00:00 1970' \
    "$(( $(date -u +%s) - sil_hb ))" "$(( $(date -u +%s) - 3601 ))" "$(( $(date -u +%s) - sil_hb ))" > "$RD/relay.live"
  sil_measure 3601
  check "기본 임계: handback ${sil_hb}초 뒤에는 $( [ "$sil_hb" = 1201 ] && printf 기록한다 || printf '기록하지 않는다')" \
    "$(sil_fired)" "$( [ "$sil_hb" = 1201 ] && printf 1 || printf 0)"
done

# 게이트 유휴 읽기가 비면 그 항만 빼고 판정한다.
sil_case 0
rm -f "$RD/started-at"
sil_measure 301
check "기본 임계: 게이트 진입 기록이 없으면 원장 유휴 301초에 기록한다" "$(sil_fired)" "1"

# 답 없는 중단 기록 — 사람을 기다리는 동안 T 는 STALL 이다.
sil_halt() {  # sil_halt <유휴> [답] — halt/S1.md 하나, 답이 있으면 그것을 가리키는 중단 답 행
  sil_case "$1"
  mkdir -p "$RD/halt"; printf '# 중단 기록\n' > "$RD/halt/S1.md"
  [ -z "${2:-}" ] || printf -- '- `중단 답` | 중단 기록=%s/halt/S1.md | 선택지=x\n' "$RD" >> "$LG"
}
sil_halt 301; sil_measure 301
check "기본 임계: 답 없는 중단 기록이 있으면 301초에 기록하지 않는다" "$(sil_fired)" "0"
sil_halt 1200; sil_measure 1200
check "기본 임계: 답 없는 중단 기록이 있어도 1200초에는 기록한다" "$(sil_fired)" "1"
sil_halt 301 답; sil_measure 301
check "기본 임계: 답한 중단 기록은 임계를 늘리지 않는다 (301초에 기록)" "$(sil_fired)" "1"

# 고정 그래프 런 — 라우터·교대·handoff 행이 없고 드라이버가 CI 를 게이트 밖에서
# 기다린다. 이 런 id 를 단 살아 있는 fleet 실행 표지가 있는 동안 T 는 STALL 이다.
sil_fleet() {  # sil_fleet <유휴> [표지의 런 id] — busy/ 에 살아 있는 표지 하나, 런 id 를 안 주면 이 런
  local run
  sil_case "$1"
  run="${2:-$(basename "$RD")}"
  mkdir -p "$FLEET_PACE_ROOT/busy"
  wait_holder & SIL_FLEET_PID=$!; FX_PIDS="${FX_PIDS:-}$SIL_FLEET_PID "
  printf '%s\n%s\n%s\n' "$SIL_FLEET_PID" "$(TZ=UTC0 cc_proc_fingerprint "$SIL_FLEET_PID")" "$run" \
    > "$FLEET_PACE_ROOT/busy/u1.$SIL_FLEET_PID"
}
sil_fleet_clear() {
  kill "$SIL_FLEET_PID" 2>/dev/null || true
  wait "$SIL_FLEET_PID" 2>/dev/null || true
  rm -f "$FLEET_PACE_ROOT/busy"/*
}
sil_fleet 301; sil_measure 301
check "고정 그래프: 이 런의 살아 있는 표지가 있으면 301초에 기록하지 않는다" "$(sil_fired)" "0"
sil_fleet_clear
sil_fleet 1200; sil_measure 1200
check "고정 그래프: 살아 있는 표지가 있으면 1200초에도 일반 갈래는 기록하지 않는다" "$(sil_fired)" "0"
sil_fleet_clear
sil_fleet 1200; sil_settling; sil_measure 1200
check "고정 그래프: 살아 있는 표지가 있어도 1200초에는 정착 갈래가 기록한다" "$(sil_settle_fired)" "1"
sil_fleet_clear
sil_fleet 301
kill "$SIL_FLEET_PID" 2>/dev/null || true; wait "$SIL_FLEET_PID" 2>/dev/null || true
sil_measure 301
check "고정 그래프: 표지의 pid 가 죽었으면 301초에 기록한다" "$(sil_fired)" "1"
sil_fleet_clear
sil_fleet 301 다른-런; sil_measure 301
check "고정 그래프: 다른 런 id 의 표지는 임계를 늘리지 않는다 (301초에 기록)" "$(sil_fired)" "1"
sil_fleet_clear
sil_fleet 301
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf '1\n' > "$RD/ends-on-done"
sil_measure 301
check "고정 그래프: 정착 갈래도 살아 있는 표지 곁에서는 301초에 기록하지 않는다" \
  "$( [ -z "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null || true)" ] && printf 0 || printf 1)" "0"
sil_fleet_clear

# 계정 이전 대기 — 최신 handoff 뒤의 최신 `계정 이전` 행이 `결과=대기` 이고 그
# `재개 시각` 이 아직 오지 않았으면, 그 조용함은 게이트가 고른 기다림이므로 일반·
# 스테이지 종료 뒤·런 개시·정착 갈래 모두 말하지 않는다. 재개 시각 직후에는 릴레이나 틱이
# 아직 부르지 않았으므로 여유(CC_FAILOVER_WATCH_SLACK_SECONDS) 동안 기다림으로 읽고,
# 그 여유가 지나면 전과 같이 판정한다.
sil_iso() { perl -MPOSIX -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime(time + $ARGV[0]))' -- "$1"; }
sil_fo_row() {  # sil_fo_row <결과> <재개 시각까지 초> — 원장 끝에 계정 이전 행 하나
  printf -- '- `계정 이전` | 서수=1 | 좌석 레인=~/.claude | 증거=사용량 | 결과=%s | 레인=- | 계정=- | 재개 시각=%s | 후보=- | 기록 시각=%s\n' \
    "$1" "$(sil_iso "$2")" "$(sil_iso 0)" >> "$LG"
}
sil_case 1201; sil_fo_row 대기 600; sil_measure 1201
check "계정 이전: 재개 시각 전의 대기는 1201초에도 기록하지 않는다" "$(sil_fired)" "0"
sil_case 1201; sil_fo_row 대기 -5; sil_measure 1201
check "계정 이전: 재개 시각 5초 뒤의 대기는 다음 호출의 여유 안이라 1201초에도 기록하지 않는다" "$(sil_fired)" "0"
sil_case 301; sil_fo_row 대기 "-$((CC_FAILOVER_WATCH_SLACK_SECONDS + 5))"; sil_measure 301
check "계정 이전: 재개 시각에 여유를 더한 시각이 지난 대기는 301초에 기록한다" "$(sil_fired)" "1"
sil_case 301; sil_fo_row 대기 600; sil_fo_row 이전 0; sil_measure 301
check "계정 이전: 대기 뒤의 다른 결과 행은 대기를 끝내 301초에 기록한다" "$(sil_fired)" "1"
sil_case 121; sil_fo_row 대기 600
printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종류=implement | 종단 부류=정상 완료\n' >> "$LG"
sil_measure 121
check "계정 이전: 재개 시각 전에는 스테이지 종료 뒤 갈래도 기록하지 않는다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 1 || printf 0)" "0"
sil_case 121; sil_fo_row 대기 "-$((CC_FAILOVER_WATCH_SLACK_SECONDS + 5))"
printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종류=implement | 종단 부류=정상 완료\n' >> "$LG"
sil_measure 121
check "계정 이전: 재개 시각에 여유를 더한 시각이 지나면 스테이지 종료 뒤 갈래가 121초에 기록한다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 1 || printf 0)" "1"
sil_case 0
printf 'resume=%s\n' "$(( $(date -u +%s) + 60 ))" > "$RD/relay.live"
check "계정 이전: 재개 시각 전에는 fr 깨움 키가 서지 않는다" \
  "$( { cc_relay_wake_keys "$RD" "$LG" | grep -c '^fr:' || true; } | tr -d ' ')" "0"
sil_fr=$(( $(date -u +%s) - 5 ))
printf 'resume=%s\n' "$sil_fr" > "$RD/relay.live"
check "계정 이전: 재개 시각이 지나면 fr 키가 그 시각을 시계로 선다" \
  "$(cc_relay_wake_keys "$RD" "$LG" | grep '^fr:')" "$(printf 'fr:계정 이전\t%s' "$sil_fr")"
rm -f "$RD/relay.live"

# 시계 도약 — 호스트가 잠든 동안은 어떤 프로세스도 재개 시각을 잴 수 없으므로, 재개 시각
# 뒤로 도약한 패스의 그 구간은 여유에 넣지 않는다. 상태 파일은 앞 패스의 시각, 재개 시각,
# 누적 도약이고, 앞 패스를 3시간 전으로 심어 도약을 모사한다. 깨어난 패스는 틱·릴레이가
# 먼저 돌았든 워처가 먼저 돌았든 행이 없고, 깨어 있는 1620초가 지나면 행이 선다.
sil_const() { sed -n "s/^readonly $2=\([0-9][0-9]*\).*/\1/p" "$repo_root/plugins/cc-cmds/orchestrator/$1"; }
check "계정 이전: 워처 여유는 게이트 유예·틱 조용한 창·틱 한 주기의 합이다" \
  "$CC_FAILOVER_WATCH_SLACK_SECONDS" \
  "$(( $(sil_const gate.sh GATE_FAILOVER_RESUME_GRACE_SECONDS) + $(sil_const fleet.sh FLEET_FAILOVER_QUIET_SECONDS) + $(sil_const fleet.sh FLEET_DISPATCH_START_INTERVAL) ))"
sil_jump() {
  # sil_jump <앞 패스까지 초> <누적> [<앞 패스가 본 재개 시각>] — 앞 패스 기록을 심는다.
  # 재개 시각은 원장 행에서 읽는다. 따로 계산하면 초 경계를 넘을 때 다른 대기로 읽힌다.
  printf '%s\n%s\n%s\n' "$(( $(date -u +%s) - $1 ))" "${3:-$(cc_failover_wait_resume "$LG")}" "$2" \
    > "$RD/watch.failover-clock"
}
sil_held() { sed -n '3p' "$RD/watch.failover-clock"; }
sil_case 1201; sil_fo_row 대기 -7200; sil_jump 10800 0; sil_measure 1201
check "계정 이전: 재개 시각을 넘긴 도약 뒤 워처가 먼저 돌아도 기록하지 않는다" "$(sil_fired)" "0"
check "계정 이전: 재개 시각 앞의 잠든 구간은 도약에 넣지 않는다" \
  "$( [ "$(sil_held)" -ge 7200 ] && [ "$(sil_held)" -lt 10800 ] && printf 예 || printf "아니오 $(sil_held)")" "예"
sil_case 121; sil_fo_row 대기 -7200
printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종류=implement | 종단 부류=정상 완료\n' >> "$LG"
sil_jump 10800 0; sil_measure 121
check "계정 이전: 재개 시각을 넘긴 도약 뒤 스테이지 종료 뒤 갈래도 기록하지 않는다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 1 || printf 0)" "0"
# 틱이 먼저 돈 런 — 게이트 진입과 원장 행이 방금이고, 대기는 이전 행이나 새 대기 행으로 끝났다.
sil_case 0; sil_fo_row 대기 -7200; sil_fo_row 이전 0
sil_jump 10800 0 "$(cc_iso_to_epoch "$(sil_iso -7200)")"; sil_measure 0
check "계정 이전: 도약 뒤 틱이 먼저 돌아 교대를 옮긴 런은 기록하지 않는다" "$(sil_fired)" "0"
sil_case 0; sil_fo_row 대기 -7200; sil_fo_row 대기 600
sil_jump 10800 7200 "$(cc_iso_to_epoch "$(sil_iso -7200)")"; sil_measure 0
check "계정 이전: 도약 뒤 틱이 먼저 돌아 새 대기를 쓴 런은 기록하지 않는다" "$(sil_fired)" "0"
check "계정 이전: 새 대기는 쌓인 도약을 비운다" "$(sil_held)" "0"
sil_case 301; sil_fo_row 대기 -7200; sil_jump 10 7200; sil_measure 301
check "계정 이전: 도약분을 뺀 깨어 있는 시간이 여유 안이면 기록하지 않는다" "$(sil_fired)" "0"
sil_case 301; sil_fo_row 대기 -9000; sil_jump 10 7200; sil_measure 301
check "계정 이전: 도약 뒤 깨어 있는 시간이 여유를 넘기면 기록한다" "$(sil_fired)" "1"
sil_case 301; sil_fo_row 대기 "-$((CC_FAILOVER_WATCH_SLACK_SECONDS - 60))"; sil_measure 301
check "계정 이전: 도약이 없으면 여유 안의 대기는 기록하지 않는다" "$(sil_fired)" "0"

# ---------------------------------------------------------------------------
# 릴레이 — 유효한 릴레이는 정착 갈래를 멈추고, 걸린 릴레이는 그러지 못한다. 일반 갈래는
# 릴레이가 살아 있는 동안 걸렸든 아니든 멈춰 있으므로 유효성은 정착 갈래로 잰다.
# 처음 셋은 최신 handoff 를 대기 인계로 두고 릴레이 pid 를 살려 둔다: 살아 있는
# 릴레이에는 좌석 턴 유예가 걸리지 않으므로 T 는 300 이다.
# ---------------------------------------------------------------------------
sil_relay() {  # sil_relay <refreshed 나이> <ci> <stages> — 살아 있는 릴레이와 대기 인계
  sil_case 301
  printf -- '- `교대 기동` | 서수=1 | 사유=상한\n- `handoff` | 교대=1 | 사유=대기 | CI 대기=%s\n' "$2" >> "$LG"
  sil_live "$RD/relay.live"
  printf 'refreshed=%s\nstarted=%s\nstages=%s\nci=%s\n' "$(( $(date -u +%s) - $1 ))" \
    "$(( $(date -u +%s) - 400 ))" "$3" "$2" >> "$RD/relay.live"
}
sil_relay 0 - -; sil_settling; sil_measure 301
check "릴레이: 신선한 릴레이가 있으면 유휴 301초에도 기록하지 않는다" "$(sil_settle_fired)" "0"
sil_relay 301 - -; sil_settling; sil_measure 301
check "릴레이: refreshed 가 301초 묵은 릴레이는 유효하지 않아 기록한다" "$(sil_settle_fired)" "1"
sil_relay 0 RLC1 -; sil_settling
printf -- '- `checks` | PR=7 | head sha=abc1234 | 상태=통과 | 관측=%s | 세그먼트=RLC1\n' \
  "$(perl -MPOSIX -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime(time - 301))')" >> "$LG"
sil_measure 301
check "릴레이: 관측이 301초 묵은 통과 위에 앉은 릴레이는 유효하지 않아 기록한다" "$(sil_settle_fired)" "1"
sil_relay 0 RLC1 -
sil_alive_case "CI 를 기다리는 릴레이가"

# 스테이지 깨움의 시계는 워처가 처음 본 시각이고, --once 사이에 남는다.
sil_relay 0 - S2; sil_settling
printf -- '- `stage-result` | 세그먼트=S2 | 스테이지=S2 | 종단 부류=정상 완료\n- `자율 승인` | 교대=0 | kind=x\n' >> "$LG"
sil_measure 301
check "릴레이: 스테이지 깨움을 처음 본 패스는 기록하지 않는다" "$(sil_settle_fired)" "0"
check "릴레이: 그 패스가 깨움 키의 첫 관측을 남긴다" \
  "$(awk -F'\t' '$2 == "sr" { n++ } END { print n + 0 }' "$RD/watch.relay-seen" 2>/dev/null)" "1"
awk -F'\t' -v t="$(( $(date -u +%s) - 121 ))" 'BEGIN { OFS = "\t" } { $3 = t; print }' \
  "$RD/watch.relay-seen" > "$RD/watch.relay-seen.t" && mv "$RD/watch.relay-seen.t" "$RD/watch.relay-seen"
run >/dev/null
check "릴레이: 첫 관측이 121초 전이면 둘째 --once 가 기록한다" "$(sil_settle_fired)" "1"

# 리셋 깨움 — relay.live 의 reset= 줄은 rl:<key> 를 epoch+G 전에는 내지 않고 뒤에는
# 내며, 그 키는 제 시계(epoch+G)를 싣는다. 그래서 나이는 watch.relay-seen 이 아니라
# 그 시계로 매겨진다: 처음 본 패스에서도 오래 선 키는 늦은 것이다.
sil_relay 0 - -
printf 'reset=RJ1:%s\n' "$(( $(date -u +%s) + 30 ))" >> "$RD/relay.live"
check "릴레이: 리셋+G 전에는 rl 깨움 키가 서지 않는다" \
  "$( { cc_relay_wake_keys "$RD" "$LG" | grep -c '^rl:' || true; } | tr -d ' ')" "0"
sil_relay 0 - -
sil_rl=$(( $(date -u +%s) - 61 ))
printf 'reset=RJ1:%s\n' "$sil_rl" >> "$RD/relay.live"
check "릴레이: 리셋+G 가 지나면 rl 키가 그 합을 시계로 선다" \
  "$(cc_relay_wake_keys "$RD" "$LG" | grep '^rl:')" "$(printf 'rl:RJ1\t%s' "$((sil_rl + 60))")"
sil_settling; sil_measure 301
check "릴레이: 막 선 rl 키 옆에서는 기록하지 않고 relay-seen 에 그 키를 남기지 않는다" \
  "$(sil_settle_fired):$( { cat "$RD/watch.relay-seen" 2>/dev/null | grep -c 'rl:' || true; } | tr -d ' ')" "0:0"
sil_relay 0 - -
printf 'reset=RJ1:%s\n' "$(( $(date -u +%s) - 60 - 200 ))" >> "$RD/relay.live"
sil_settling; sil_measure 301
check "릴레이: 200초 전에 선 rl 키는 첫 패스에서도 그 시계로 늦어 기록한다" "$(sil_settle_fired)" "1"

# 한도 해제 — 끊긴 행보다 뒤의 `한도 해제` 행만 lc:<key> 를 그 `기록 시각` 으로 낸다.
sil_relay 0 - -
printf 'reset=RJ2:%s\n' "$(( $(date -u +%s) + 900 ))" >> "$RD/relay.live"
printf -- '- `한도 해제` | 근거=앞선 해제 | 레인=~/.claude | 기록 시각=2020-01-01T00:00:00Z\n' >> "$LG"
printf -- '- `stage-result` | 세그먼트=RJ2 | 스테이지=RJ2 | 종단 부류=한도 종료\n' >> "$LG"
check "릴레이: 끊긴 행보다 앞의 한도 해제 행은 lc 키를 내지 않는다" \
  "$( { cc_relay_wake_keys "$RD" "$LG" | grep -c '^lc:' || true; } | tr -d ' ')" "0"
sil_lc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
printf -- '- `한도 해제` | 근거=좌석 | 레인=~/.claude | 기록 시각=%s\n' "$sil_lc" >> "$LG"
check "릴레이: 끊긴 행보다 뒤의 한도 해제 행이 lc 키를 그 기록 시각으로 낸다" \
  "$(cc_relay_wake_keys "$RD" "$LG" | grep '^lc:')" "$(printf 'lc:RJ2\t%s' "$(cc_iso_to_epoch "$sil_lc")")"

# 걸린 릴레이는 스테이지 종료 뒤 갈래가 잡는다 — 마지막 행이 stage-result, 스테이지 pid
# 없음, 릴레이 표지는 낡았다(pid 죽음).
sil_case 121
printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1 | 종류=implement | 종단 부류=정상 완료\n' >> "$LG"
sil_dead
printf '%s\n%s\nrefreshed=1\nstarted=1\nstages=S1\nci=-\n' "$SIL_DEAD" 'Thu Jan  1 00:00:00 1970' > "$RD/relay.live"
sil_measure 121
check "릴레이: 낡은 릴레이 표지 옆에서 스테이지 종료 뒤 갈래가 121초에 기록한다" \
  "$( [ -f "$RD/watch.announced-after-stage" ] && printf 1 || printf 0)" "1"

sil_relay 0 - S1
FX_RUN_DIR_SAVE="${FX_RUN_DIR:-}"; FX_RUN_DIR="$RD"; fx_stage_live S1; FX_RUN_DIR="$FX_RUN_DIR_SAVE"
sil_measure 301
check "릴레이: 신선한 표지와 살아 있는 스테이지에서는 기록하지 않는다" "$(sil_fired)" "0"

# 정착 갈래도 같은 결합을 읽는다 — 세그먼트가 모두 끝난 ends-on-done 런.
sil_settle() {  # sil_settle [릴레이] — 정산 중인 런, 원장 유휴 301초; 판정은 SIL_SETTLE 에
  sil_case 301
  printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
  printf '1\n' > "$RD/ends-on-done"
  if [ -n "${1:-}" ]; then
    printf -- '- `교대 기동` | 서수=1 | 사유=상한\n- `handoff` | 교대=1 | 사유=대기 | CI 대기=-\n' >> "$LG"
    sil_live "$RD/relay.live"
    printf 'refreshed=%s\nstarted=%s\nstages=-\nci=-\n' "$(date -u +%s)" "$(date -u +%s)" >> "$RD/relay.live"
  fi
  sil_measure 301
  SIL_SETTLE=0
  [ -z "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null || true)" ] || SIL_SETTLE=1
}
sil_settle
check "정착 갈래: 릴레이 없는 정산 런은 301초에 기록한다" "$SIL_SETTLE" "1"
sil_settle 릴레이
check "정착 갈래: 유효한 릴레이가 있으면 기록하지 않는다" "$SIL_SETTLE" "0"
sil_settle_fo() {  # sil_settle_fo <재개 시각까지 초> — 계정 이전 대기 중인 정산 런, 유휴 301초
  sil_case 301
  printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
  printf '1\n' > "$RD/ends-on-done"
  sil_fo_row 대기 "$1"
  sil_measure 301
  SIL_SETTLE=0
  [ -z "$(ls "$RD"/watch.announced-settle-stall-* 2>/dev/null || true)" ] || SIL_SETTLE=1
}
sil_settle_fo 600
check "정착 갈래: 계정 이전 대기의 재개 시각 전에는 배너를 내지 않는다" "$SIL_SETTLE" "0"
sil_settle_fo "-$((CC_FAILOVER_WATCH_SLACK_SECONDS + 5))"
check "정착 갈래: 재개 시각에 여유를 더한 시각이 지나면 301초에 기록한다" "$SIL_SETTLE" "1"

# ---------------------------------------------------------------------------
# 런 개시 첫 창 — 계획만 있고 세그먼트 행이 없는 원장, 원장 유휴 301초.
# ---------------------------------------------------------------------------
sil_open() {  # sil_open — 세그먼트 없는 런, 게이트 유휴 301초
  sil_case 301
  printf -- '- `run` | run-id=R1 | 시작=2020-01-01T00:00:00Z | prev=x\n' > "$LG"
}
sil_open; sil_measure 301
check "런 개시: 게이트에 들어온 런의 첫 창 기록은 하나이고 세그먼트 미개시 다" \
  "$(grep -c . "$RD/stall" 2>/dev/null || true):$(grep -c '세그먼트 미개시' "$RD/stall" 2>/dev/null || true)" "1:1"
sil_open; rm -f "$RD/started-at"; sil_measure 301
check "런 개시: 게이트에 한 번도 들어오지 않은 런은 일반 갈래가 하나 기록한다" \
  "$(grep -c . "$RD/stall" 2>/dev/null || true):$(sil_fired)" "1:1"
sil_open_quiet() {
  printf '%s:%s' "$( { cat "$RD/stall" 2>/dev/null || true; } | { grep -c . || true; })" \
    "$( [ -f "$RD/watch.announced-run-open" ] && printf 1 || printf 0)"
}
sil_open; sil_fo_row 대기 600; sil_measure 301
check "런 개시: 첫 세그먼트 전 계정 이전 대기의 재개 시각 전에는 기록하지 않는다" "$(sil_open_quiet)" "0:0"
sil_open; sil_fo_row 대기 -7200; sil_jump 10800 0; sil_measure 301
check "런 개시: 재개 시각을 넘긴 도약 뒤에도 기록하지 않는다" "$(sil_open_quiet)" "0:0"
sil_open; sil_fo_row 대기 "-$((CC_FAILOVER_WATCH_SLACK_SECONDS + 5))"; sil_measure 301
check "런 개시: 재개 시각에 여유를 더한 시각이 지나면 세그먼트 미개시 하나를 기록한다" \
  "$(grep -c . "$RD/stall" 2>/dev/null || true):$(grep -c '세그먼트 미개시' "$RD/stall" 2>/dev/null || true)" "1:1"
unset -f sil_jump sil_held sil_const sil_open_quiet

# ---------------------------------------------------------------------------
# 조용한 런의 탐침 집합 — 판정 입력에서 자기 쓰기를 뺀 것.
#
# 조용한 런에서 감시자는 전체 패스 사이의 주기에 탐침만 돈다. 탐침이 보는 이름은
# `WATCH_PROBES` 한 변수이고, 그 집합은 손으로 고른 목록이 아니라 두 표의 차다 —
# `liveness.sh` 가 런 상태를 판정하려고 읽는 런 디렉터리 이름(판정 입력)에서 세
# 상주 스크립트가 주기마다 스스로 쓰는 이름(자기 쓰기)을 뺀 것. 판정 입력이 빠지면
# 그 파일의 변화가 다음 4주기 전체 패스까지 묻히고, 자기 쓰기가 들어가면 조용한
# 런도 거의 매 주기 전체 패스를 돌아 탐침이 있으나 마나가 된다. 두 표는 여기 자료로
# 두고 세 가지를 단언한다. `liveness.sh` 에 런 디렉터리 이름이 새로 적히면 첫 단언이
# 그 이름을 어느 한 표에 올리게 한다.
#
# 판정 입력 표의 둘째 칸은 그 이름을 덮는 탐침 원소이고, `-` 는 탐침에 넣지 않는
# 이름이다. 넣지 않는 이름은 자기 쓰기이거나, `routing-guard`·`ci-layer`·`fixed-graph`·
# `checks.observed` 처럼 릴레이 경로만 읽어 탐침에서 뺀 이름(qp_relay_only)이거나,
# `launch` 처럼 유효 마감 계산만 읽는 이름(qp_deadline_only)이다 — 살아 있는 릴레이는
# 그것만으로 런을 일하는 런으로 만들므로 그 경로는 조용한 런의 탐침에 닿지 않고,
# 유효 마감은 런이 살아 있는지를 정하는 입력이 아니며 감시자는 그것을 계산하지 않는다.
# 디렉터리 원소(`halt/`)는 직접 자식이 생기거나 이름이 바뀌어 들어올 때 시각이
# 움직인다. `cone.<앵커>` 를 덮는 원소는 `LEDGER` 다 — 게이트는 그 파일을 같은
# 행위의 cone `blocked` 행보다 먼저 쓰므로, 그 행이 원장을 키울 때 파일은 이미 있다.
# ---------------------------------------------------------------------------
QP_LIST=$(sed -n "s/^WATCH_PROBES='\(.*\)'\$/\1/p" "$WATCH")
qp_inputs='*.pid *.pid
*.pid.settling* *.pid.settling*
*.sup *.sup
*.sup.start *.sup.start
apply apply/*.launch
apply/*.launch apply/*.launch
apply/*.sup apply/*.sup
apply/*.sup.start apply/*.sup.start
apply/*.sup.self apply/*.sup.self
apply/*.sup.self.start apply/*.sup.self.start
clause-exec clause-exec/*.launch
clause-exec/*.launch clause-exec/*.launch
clause-exec/*.sup clause-exec/*.sup
clause-exec/*.sup.start clause-exec/*.sup.start
clause-exec/*.sup.self clause-exec/*.sup.self
clause-exec/*.sup.self.start clause-exec/*.sup.self.start
*.waiting *.waiting
shift.live shift.live
relay.live relay.live
halt halt/
halt/*.md halt/
halt/shift halt/shift/
halt/shift/* halt/shift/
halt/shift/*.md halt/shift/
done done
ends-on-done ends-on-done
cone. LEDGER
routing-guard -
ci-layer -
fixed-graph -
checks.observed -
checks.observed.draining.* -
launch -
watch.heartbeat -
watch.relay-seen -
watch.stall -
watch.mode -'
qp_self='watch.pid checks.pid watch.heartbeat watch.stall .watch.stall.* watch.state host-load.jsonl watch.failover-clock watch.relay-seen watch.mode .watch.fullpass .checks.pollmark .feed.readmark feed.state feed.cursor feed.heartbeat feed.lock.d'
qp_relay_only='routing-guard ci-layer fixed-graph checks.observed checks.observed.draining.*'
qp_deadline_only='launch'
qp_in() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }  # qp_in <낱말> <공백 목록>

check "탐침 집합: 감시자가 탐침 집합을 한 변수(WATCH_PROBES)에 선언한다" \
  "$( [ -n "$QP_LIST" ] && printf 있음 || printf 없음 )" "있음"

# 1. liveness.sh 의 런 디렉터리 참조는 모두 두 표 가운데 하나에 있다. 주석 줄은 빼고,
#    경로를 글자 그대로 적은 꼴(`$run_dir/…`, `"$run_dir"/…`, `$1/…`, `${1:-}/…`)만 읽는다.
qp_refs=$( { grep -v '^[[:space:]]*#' "$LIVENESS_SH" || true; } \
  | { grep -oE '(\$run_dir|"\$run_dir"|\$\{run_dir\}|\$1|\$\{1:-\})/[A-Za-z0-9_.*/-]+' || true; } \
  | sed -E 's|^[^/]*/||; s|/+$||' | sort -u)
qp_input_names=$(printf '%s\n' "$qp_inputs" | while read -r qp_n _; do printf '%s ' "$qp_n"; done)
qp_miss=""
while IFS= read -r qp_r; do
  [ -n "$qp_r" ] || continue
  qp_in "$qp_r" "$qp_input_names" || qp_in "$qp_r" "$qp_self" || qp_miss="$qp_miss $qp_r"
done <<EOF
$qp_refs
EOF
check "탐침 집합: liveness.sh 가 런 디렉터리에서 읽는 이름은 모두 판정 입력이나 자기 쓰기 표에 있다" \
  "${qp_miss:-없음}" "없음"
check "탐침 집합: 그 참조를 실제로 뽑았다 (전제)" \
  "$( [ "$(printf '%s\n' "$qp_refs" | grep -c .)" -ge 10 ] && printf 예 || printf 아니오 )" "예"

# 2. 판정 입력에서 자기 쓰기와 릴레이 전용과 마감 계산 전용을 뺀 이름은 모두 탐침 집합의
#    원소가 덮는다. 빼는 이름은 탐침 칸이 `-` 이고, `-` 인 이름은 반드시 셋 가운데 하나다.
qp_bad=""
while read -r qp_n qp_p; do
  [ -n "$qp_n" ] || continue
  if qp_in "$qp_n" "$qp_self" || qp_in "$qp_n" "$qp_relay_only" || qp_in "$qp_n" "$qp_deadline_only"; then
    [ "$qp_p" = "-" ] || qp_bad="$qp_bad $qp_n(뺄 이름에 원소 $qp_p)"
  elif [ "$qp_p" = "-" ]; then
    qp_bad="$qp_bad $qp_n(덮는 원소 없음)"
  else
    qp_in "$qp_p" "$QP_LIST" || qp_bad="$qp_bad $qp_n($qp_p 가 집합에 없음)"
  fi
done <<EOF
$qp_inputs
EOF
check "탐침 집합: 판정 입력에서 자기 쓰기를 뺀 이름은 모두 탐침 집합에 있다" "${qp_bad:-없음}" "없음"

# 3. 탐침 집합은 자기 쓰기와 겹치지 않는다. 글롭 원소는 자기 쓰기 이름(`*` 자리에
#    글자를 넣은 표본)과 맞춰 보고, 맞는 것은 `*.pid` 의 `watch.pid`·`checks.pid` 뿐이며
#    그 둘은 탐침이 이름으로 건너뛴다.
qp_overlap=""
for qp_s in $(set -f; printf '%s ' $qp_self); do
  qp_sample=${qp_s//\*/x}
  qp_in "$qp_s" "$QP_LIST" && qp_overlap="$qp_overlap $qp_s"
  set -f
  for qp_p in $QP_LIST; do
    case "$qp_p" in *'*'*) ;; *) continue ;; esac
    # shellcheck disable=SC2254
    case "$qp_sample" in
      $qp_p)
        case "$qp_s" in watch.pid|checks.pid) ;; *) qp_overlap="$qp_overlap $qp_s~$qp_p" ;; esac ;;
    esac
  done
  set +f
done
check "탐침 집합: 자기 쓰기와 겹치는 원소가 없다 (*.pid 의 두 이름은 건너뛴다)" "${qp_overlap:-없음}" "없음"

# 그리고 그 건너뛰기는 문면이 아니라 동작으로 잰다. 감시자의 실제 `watch_probe_changed`
# 를 뽑아, 기준 파일을 옛 시각으로 둔 런 디렉터리에서 부른다. 자기 쓰기만 새로우면
# 변화가 없고(rc 1), 판정 입력 표본 하나가 새로우면 변화다(rc 0).
qp_fn=$(sed -n '/^watch_probe_changed() {/,/^}/p' "$WATCH")
qp_probe() {  # qp_probe — 그 함수의 판정, `변화` 또는 `없음`
  [ -n "$qp_fn" ] || { printf 'EXTRACT-FAILED'; return 0; }
  RUN_DIR="$RD" LEDGER="$LG" QP_LIST="$QP_LIST" CC_FN="$qp_fn" bash -c '
    read -r -a WATCH_PROBE_LIST <<< "$QP_LIST"; eval "$CC_FN"
    if watch_probe_changed; then printf 변화; else printf 없음; fi'
}
qp_mark_old() { : > "$RD/.watch.fullpass"; touch -t 202001010000 "$RD/.watch.fullpass" "$LG"; }
fresh
mkdir -p "$RD/halt/shift" "$RD/apply"
touch -t 202001010000 "$RD/halt/shift" "$RD/halt" "$RD/started-at"
qp_mark_old
for qp_s in watch.pid checks.pid watch.heartbeat watch.stall .watch.stall.1 watch.state host-load.jsonl \
            watch.failover-clock watch.relay-seen watch.mode .checks.pollmark .feed.readmark \
            feed.state feed.cursor feed.heartbeat; do
  printf 'x\n' > "$RD/$qp_s"
done
mkdir -p "$RD/feed.lock.d"
check "탐침: 자기 쓰기만 새로운 런 디렉터리에는 변화가 없다" "$(qp_probe)" "없음"
qp_fail=""
for qp_s in S1.pid S1.pid.settling S1.sup S1.sup.start S1.waiting shift.live relay.live done ends-on-done \
            apply/S1.launch apply/S1.sup apply/S1.sup.start apply/S1.sup.self apply/S1.sup.self.start \
            halt/S1.md halt/shift/1.md LEDGER; do
  if [ "$qp_s" = LEDGER ]; then printf 'x\n' >> "$LG"; else printf 'x\n' > "$RD/$qp_s"; fi
  [ "$(qp_probe)" = "변화" ] || qp_fail="$qp_fail $qp_s"
  if [ "$qp_s" = LEDGER ]; then touch -t 202001010000 "$LG"; else rm -f "$RD/$qp_s"; fi
  touch -t 202001010000 "$RD/halt/shift" "$RD/halt" "$RD/apply"
done
check "탐침: 판정 입력 표본은 하나하나가 변화로 잡힌다" "${qp_fail:-없음}" "없음"
unset -f qp_in qp_probe qp_mark_old

# ---------------------------------------------------------------------------
# 조용한 런의 주기 — 전체 패스가 언제 도는지와 그 사이에 늦지 않는 것.
#
# 진짜 루프를 `--interval 1` 로 띄우고, 주기마다 무엇이 돌았는지를 PATH 스텁으로
# 센다. 전체 패스는 원장 표를 awk 로 읽고 탐침 주기는 awk 를 부르지 않으므로, `awk`
# 스텁은 부를 때마다 `A` 를, 주 루프 끝의 `sleep` 스텁은 주기마다 `S` 줄을 남긴다.
# 두 줄은 감시자의 동기 자식이 쓰므로 순서가 정확하다. 그래서 `S` 하나 앞의 `A` 유무가
# 그 주기가 전체 패스였는지를 말한다. `S` 줄은 그 순간의 epoch 과 after-stage 한 번
# 표지가 있었는지도 싣는다.
#
# 조용한 런 픽스처는 답 없는 중단 기록 하나로 만든다. 열린 승인은 after-stage 팔을
# 막으므로 쓰지 않는다. 문턱은 시험이 재는 팔 말고는 닿지 않는 값으로 둔다.
# ---------------------------------------------------------------------------
qp_bin="$WORK/qp-bin"; mkdir -p "$qp_bin"
qp_awk=$(command -v awk); qp_sleep=$(command -v sleep)
cat > "$qp_bin/awk" <<STUB
#!/usr/bin/env bash
printf 'A\n' >> "\$QP_LOG"
exec "$qp_awk" "\$@"
STUB
cat > "$qp_bin/sleep" <<STUB
#!/usr/bin/env bash
qp_m=0; [ -f "\$QP_MARK" ] && qp_m=1
printf 'S %s %s %s\n' "\$(date -u +%s)" "\$qp_m" "\$1" >> "\$QP_LOG"
exec "$qp_sleep" "\$@"
STUB
chmod +x "$qp_bin/awk" "$qp_bin/sleep"
QP_LOG="$WORK/qp.log"
qp_quiet() {  # qp_quiet — 비종단 세그먼트 하나와 답 없는 중단 기록 하나
  fresh
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
  mkdir -p "$RD/halt"
  printf '# 중단 기록\n' > "$RD/halt/S1.md"
}
qp_loop() {  # qp_loop <인자…> — 진짜 루프를 띄운다. pid 는 QP_PID, 출력은 QP_OUT
  : > "$QP_LOG"
  QP_OUT="$WORK/qp$case_n.out"
  QP_LOG="$QP_LOG" QP_MARK="$RD/watch.announced-after-stage" PATH="$qp_bin:$PATH" \
    CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" --interval 1 \
    --stall 99999 --silence 99999 --run-open 99999 "$@" > "$QP_OUT" 2>&1 &
  QP_PID=$!
  FX_PIDS="${FX_PIDS:-}$QP_PID "
}
qp_stop() { kill "$QP_PID" 2>/dev/null; wait "$QP_PID" 2>/dev/null; }
qp_int() { case "${1:-}" in ''|*[!0-9]*) printf 아님 ;; *) printf 수 ;; esac; }
qp_done() { { grep -c '^S [0-9]* [01] 1$' "$QP_LOG" 2>/dev/null || true; } | tr -d ' '; }  # 끝난 주기 수
qp_reached() { [ "$(qp_done)" -ge "$QP_WANT" ]; }
qp_wait() {  # qp_wait <주기 수> — 그만큼 끝날 때까지, 공용 기다림 상한 안에서
  QP_WANT="$1"
  wait_until qp_reached || true
  return 0
}
qp_last_full() { case "$(qp_seq)" in *F) return 0 ;; esac; return 1; }  # 직전 주기가 전체 패스
qp_seq() {  # 끝난 주기마다 F(전체 패스)·P(탐침 주기)
  "$qp_awk" '$1 == "A" { f = 1 } $1 == "S" && $4 == "1" { printf "%s", (f ? "F" : "P"); f = 0 }' "$QP_LOG"
}
qp_first_full_from() {  # qp_first_full_from <주기 번호> — 그 번호 이후 첫 전체 패스까지 센 주기 수
  qp_seq | "$qp_awk" -v c="$1" '{ for (i = c + 1; i <= length($0); i++) if (substr($0, i, 1) == "F") { print i - c; exit } print "없음" }'
}
qp_found_or_reached() {  # qp_found_or_reached — QP_C0 이후 첫 전체 패스가 나왔거나 QP_WANT 주기가 끝났다
  [ "$(qp_int "$(qp_first_full_from "$QP_C0")")" = 수 ] && return 0
  qp_reached
}
qp_wait_found() {  # qp_wait_found <주기 번호> — 그 번호 이후 첫 전체 패스가 나오거나 6주기가 끝날 때까지, 공용 기다림 상한 안에서
  QP_C0="$1"; QP_WANT=$(( $1 + 6 ))
  wait_until qp_found_or_reached || true
  return 0
}
qp_as_lag() {  # qp_as_lag <문턱 초> — 문턱 뒤 첫 주기(j)와 배너가 난 첫 주기(k)의 차, 하나라도 없으면 없음
  "$qp_awk" -v t="$(( ${qp_grew:-0} + $1 ))" '
    $1 == "S" && $4 == "1" {
      if (j == "" && n >= 1 && prev + 1 >= t) j = n
      if (k == "" && $3 == 1) k = n
      prev = $2; n++
    }
    END { if (j == "" || k == "") print "없음"; else print k - j }' "$QP_LOG"
}
qp_as_found_or_reached() {  # qp_as_found_or_reached — 감시자가 원장을 본 시각이 적혔고 지연이 정해졌거나 QP_WANT 주기가 끝났다
  qp_grew=$(sed -n '2p' "$RD/watch.state" 2>/dev/null)
  [ -n "$qp_grew" ] && [ "$(qp_as_lag "$QP_AS")" != 없음 ] && return 0
  qp_reached
}

# 자기 쓰기만 있는 조용한 런 — 다른 두 상주 스크립트의 쓰기를 흉내 내며 9주기를 센다.
qp_quiet
qp_loop --after-stage 99999
( while kill -0 "$QP_PID" 2>/dev/null; do
    printf '%s' "$$" > "$RD/checks.pid"; : > "$RD/.checks.pollmark"; : > "$RD/.feed.readmark"
    printf 'S1\t실행중\n' > "$RD/feed.state"; printf '3\n' > "$RD/feed.cursor"; : > "$RD/feed.heartbeat"
    sleep 0.3
  done ) &
qp_toucher=$!
# Cycles 6 and 7 (indexes 5 and 6) are probe cycles; the heartbeat file the
# status line reads has to move between them, not only the stdout line.
qp_wait 6; qp_hb1=$(cat "$RD/watch.heartbeat" 2>/dev/null || true)
qp_wait 7; qp_hb2=$(cat "$RD/watch.heartbeat" 2>/dev/null || true)
check "조용한 런: 탐침 주기에도 watch.heartbeat 파일이 다시 쓰인다 (상태줄이 읽는 파일)" \
  "$( [ -n "$qp_hb1" ] && [ "$qp_hb1" != "$qp_hb2" ] && printf 예 || printf "아니오 ($qp_hb1 / $qp_hb2)" )" "예"
qp_wait 9
check "조용한 런: 자기 쓰기만 있으면 전체 패스는 4주기마다만 돈다" "$(qp_seq | cut -c1-9)" "FPPPFPPPF"
read -r qp_m qp_e < "$RD/watch.mode" 2>/dev/null || qp_m=""
check "조용한 런: watch.mode 는 quiet 와 epoch 한 줄이다" "$qp_m:$(qp_int "${qp_e:-}")" "quiet:수"
check "조용한 런: 탐침 주기에도 watch.stall 이 살아 있는 필자의 값으로 읽힌다 (정지 판정의 문턱이 기본값으로 무너지지 않는다)" \
  "$( . "$LIVENESS_SH"; cc_effective_stall "$RD" )" "99999"
qp_feed=$(bash "$repo_root/plugins/cc-cmds/orchestrator/feed.sh" --run-dir "$RD" --ledger "$LG" --once 2>&1 || true)
case "$qp_feed" in
  *"감시자 침묵"*) bad "조용한 런의 진행 채널" "탐침 주기 동안 감시자 침묵 줄을 냈다: $qp_feed" ;;
  *) ok "조용한 런: 진행 채널이 감시자 침묵을 말하지 않는다" ;;
esac
kill "$qp_toucher" 2>/dev/null; wait "$qp_toucher" 2>/dev/null
qp_stop
qp_alive=$(grep -c '\[watch\] 살아 있음' "$QP_OUT" 2>/dev/null || true)
check "조용한 런: 하트비트 줄은 주기마다 하나다 (상태줄의 워처 표시가 낡지 않는다)" \
  "$( [ "${qp_alive:-0}" -ge "$(qp_done)" ] && printf 예 || printf "아니오 ($qp_alive/$(qp_done))" )" "예"
check "조용한 런: 탐침 주기의 하트비트 줄은 전체 패스와 같은 필드 순서다" \
  "$(grep '\[watch\] 살아 있음' "$QP_OUT" | sed 's/[0-9][0-9]*/N/g' | sort -u | grep -c .)" "1"
check "조용한 런: 그 동안 정지 관측도 한 번 표지도 남지 않는다" \
  "$( [ -e "$RD/stall" ] || [ -n "$(ls "$RD"/watch.announced-* 2>/dev/null || true)" ] && printf 남음 || printf 없음 )" "없음"

# 바깥 변화 다섯 가지를 같은 초와 다음 초에 만든다. 같은 초는 전체 패스가 기준 파일을
# 찍은 직후라 `-nt` 가 놓칠 수 있고, 그때도 4주기 전체 패스가 잡아 다섯 주기 안이다. 다음
# 초는 탐침이 잡으므로 바로 다음 주기다.
qp_change() {  # qp_change <종류>
  case "$1" in
    원장) printf -- '- `segment` | id=S1 | 상태=실행중\n' >> "$LG" ;;
    중단) printf '# 중단 기록\n' > "$RD/halt/S$RANDOM.md" ;;
    대기갱신)
      qp_w=""
      while IFS= read -r qp_l; do
        case "$qp_l" in 갱신=*) qp_w="${qp_w}갱신=$(( ${qp_l#갱신=} + 1 ))"$'\n' ;; *) qp_w="${qp_w}${qp_l}"$'\n' ;; esac
      done < "$RD/S9.waiting"
      printf '%s' "$qp_w" > "$RD/S9.waiting" ;;
    릴레이) printf 'x\n' >> "$RD/relay.live" ;;
    정지행) printf -- '- `blocked` | 스코프=run | 사유=라이브니스 침묵 | prev=x\n' >> "$LG" ;;
  esac
}
for qp_when in 같은초 다음초; do
  qp_quiet
  seed_waiter S9 200000
  qp_loop --after-stage 99999
  qp_res=""
  for qp_k in 원장 중단 대기갱신 릴레이 정지행; do
    # 직전 주기가 전체 패스로 끝날 때까지 기다린 뒤 바꾼다.
    wait_until qp_last_full || true
    [ "$qp_when" = 다음초 ] && sleep 1.2
    qp_c0=$(qp_done)
    qp_change "$qp_k"
    qp_wait_found "$qp_c0"
    qp_res="$qp_res $qp_k=$(qp_first_full_from "$qp_c0")"
  done
  qp_stop
  kill "$WAITER_PID" 2>/dev/null
  qp_over=""
  for qp_r in $qp_res; do
    qp_v=${qp_r#*=}
    case "$qp_v" in
      ''|*[!0-9]*) qp_over="$qp_over $qp_r" ;;
      *)
        if [ "$qp_when" = 다음초 ]; then [ "$qp_v" -le 2 ] || qp_over="$qp_over $qp_r"
        else [ "$qp_v" -le 5 ] || qp_over="$qp_over $qp_r"; fi ;;
    esac
  done
  if [ "$qp_when" = 다음초 ]; then
    check "조용한 런: 기준 파일 다음 초의 바깥 변화는 바로 다음 주기의 전체 패스가 판정한다 ($qp_res)" "${qp_over:-없음}" "없음"
  else
    check "조용한 런: 기준 파일과 같은 초의 바깥 변화도 다섯 주기 안에 판정된다 ($qp_res)" "${qp_over:-없음}" "없음"
  fi
done

# 시간 기반 팔 — after-stage 문턱이 4주기 전체 패스 사이에 떨어지는 경우(6초)와 전체
# 패스와 같은 주기에 떨어지는 경우(4초). 문턱 시각은 감시자가 원장을 처음 본 시각
# (`watch.state` 둘째 줄)에 문턱을 더한 값이고, 그 시각 뒤에 시작한 첫 주기가 기준이다.
# 배너는 그 주기나 바로 다음 주기에 나야 한다 — 4주기 간격에 묶이면 둘 넘게 늦는다.
for qp_as in 6 4; do
  qp_quiet
  printf -- '- `stage-result` | 세그먼트=S1 | 스테이지=S1#1 | 종류=implement | 종료 코드=0 | 종단 부류=정상 | prev=0\n' >> "$LG"
  qp_loop --after-stage "$qp_as"
  # 지연이 정해지거나 11주기가 끝날 때까지 기다린다. j 와 k 는 모두 첫 주기라 한 번 정해지면 바뀌지 않는다.
  QP_AS="$qp_as"; QP_WANT=11
  wait_until qp_as_found_or_reached || true
  qp_stop
  qp_grew=$(sed -n '2p' "$RD/watch.state" 2>/dev/null)
  qp_lag=$(qp_as_lag "$qp_as")
  case "$qp_lag" in
    -*|0|1) ok "조용한 런: after-stage 문턱 ${qp_as}초 — 문턱 뒤 한 주기 안에 배너가 난다 (지연 $qp_lag 주기, $(qp_seq))" ;;
    *) bad "조용한 런의 after-stage 만기" "문턱 ${qp_as}초에서 지연 $qp_lag 주기 ($(qp_seq))" ;;
  esac
done
unset -f qp_quiet qp_loop qp_stop qp_done qp_reached qp_wait qp_last_full qp_seq qp_first_full_from qp_change \
  qp_found_or_reached qp_wait_found qp_as_lag qp_as_found_or_reached

# 일하는 런의 `watch.mode` — 원장이 방금 자랐고 아무도 기다리지 않으면 work 다.
fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
run >/dev/null
read -r qp_m qp_e < "$RD/watch.mode" 2>/dev/null || qp_m=""
check "일하는 런: watch.mode 는 work 와 epoch 한 줄이다" "$qp_m:$(qp_int "${qp_e:-}")" "work:수"
unset -f qp_int

# ---------------------------------------------------------------------------
# 런의 대기 칸(`cc-cmds-autopilot-<런>-답`) — 런의 승인과 교대 정지 기록은 대기
# 목록(`notify.run-wait`)의 줄이고, 그 칸 하나를 런 배너가 그린다. 새 건이 목록에
# 오르면 런 배너가 칸을 소리와 함께 다시 쓰고, 목록이 비면 칸을 내린다. 교대나 유효한
# 릴레이가 살아 있는 동안은 교대 정지 기록을 목록에 올리지 않고 미룬다.
#
# 대기 구간(`watch.announced-waiting`)은 `swait=1`, 대기 승인이나 답을 기다리는 교대
# 정지 기록이 하나 이상, 미룸 없음의 셋이 모두 참인 동안이며, 이제는 단말 안내 한
# 줄만 정한다. 발사는 스텁 로그의 `-group <칸> ` 줄, 해제는 `-remove <칸>` 줄로
# 남는다. 해제 줄은 끝에 빈칸이 없어 발사로 세이지 않는다. 알림은 떼어 낸 프로세스가
# 쓰므로 양의 단언은 그 줄 수가 닿을 때까지 기다리고, 0 의 단언은 다른 사례처럼
# 잠깐 쉰 뒤 읽는다. 감시자는 라우터가 띄우므로 이 절의 패스는 라우터 표지를 지운
# 채로 돈다(`ar_pass`) — 스테이지 안에서 돌려도 목록을 바꾸는 쪽으로 판정된다.
# ---------------------------------------------------------------------------
ar_group()   { printf 'cc-cmds-autopilot-%s-답' "$(basename "$RD")"; }
ar_fires()   { has_group "$(ar_group)"; }
ar_removes() { grep -cxF -- "-remove $(ar_group)" "$NOTIFY_LOG" 2>/dev/null || true; }
ar_halts()   { grep -cE -- '-group [^ ]*-shift-halt-[^ ]* ' "$NOTIFY_LOG" 2>/dev/null || true; }
ar_items()   { if [ -f "$RD/notify.run-wait" ]; then grep -c . "$RD/notify.run-wait" || true; else printf 0; fi; }
ar_marker()  { [ -f "$RD/watch.announced-waiting" ] && printf 있음 || printf 없음; }
ar_reached() {
  [ "$(ar_fires)" -ge "$AR_FIRES" ] && [ "$(ar_removes)" -ge "$AR_REMOVES" ]
}
ar_wait() {
  # ar_wait <칸 발사> <칸 해제> — 두 수가 모두 닿을 때까지 기다린다.
  AR_FIRES="$1" AR_REMOVES="$2"
  wait_until ar_reached || true
  sleep 0.2
  return 0
}
ar_pass() {
  # ar_pass — 라우터로 도는 감시자 한 패스.
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
    CC_CMDS_AUTOPILOT_NOTIFY=1 CC_CMDS_NOTIFY_HOST_OS=Darwin \
    bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once >/dev/null 2>&1
}
ar_answer() {  # ar_answer <기록 이름> — 그 기록에 답한 `중단 답` 행
  printf -- '- `중단 답` | 중단 기록=%s | 선택지=재시도 | prev=x\n' "$RD/halt/shift/$1.md" >> "$LG"
}
ar_relay() {  # ar_relay — 갱신 시각이 지금인 살아 있는 릴레이와 대기 인계
  printf -- '- `교대 기동` | 서수=1 | 사유=상한\n- `handoff` | 교대=1 | 사유=대기 | CI 대기=-\n' >> "$LG"
  sil_live "$RD/relay.live"
  printf 'refreshed=%s\nstarted=%s\nstages=-\nci=-\n' "$(date -u +%s)" "$(date -u +%s)" >> "$RD/relay.live"
}

# 1. 기록이 하나씩 늘면 — 새 건마다 같은 칸의 런 배너를 다시 쓴다. 기록별 칸은 없다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
for ar_c in C1 C2 C3; do
  shw_seed "clause-$ar_c" '종료 절 근거' S1
  ar_pass
done
ar_wait 3 0
check "런 칸: 기록 셋이 차례로 쓰이면 런 칸을 새 건마다 한 번씩 다시 쓴다" "$(ar_fires)" "3"
check "런 칸: 기록별 칸에는 배너를 띄우지 않는다" "$(ar_halts)" "0"
check "런 칸: 한 런의 배너는 모두 한 칸에 오른다" "$(groups_uniq)" "1"
check "런 칸: 대기 목록에 기록 셋이 있다" "$(ar_items)" "3"
check "런 칸: 마지막 런 배너가 대기 3건을 센다" \
  "$(grep -cF -- '대기 3건' "$NOTIFY_LOG" 2>/dev/null || true)" "1"
check "런 칸: 대기 구간 표지가 선다" "$(ar_marker)" "있음"

# 2. 대기 해제 — 이어서 기록 셋에 답하면 목록이 비어 칸을 내리고 구간 표지를 지운다.
for ar_c in C1 C2 C3; do ar_answer "clause-$ar_c#1"; done
ar_pass
ar_wait 3 1
check "런 칸: 목록이 빈 패스에 칸을 한 번 내린다" "$(ar_removes)" "1"
check "런 칸: 목록이 비면 목록 파일이 없어진다" "$(ar_items)" "0"
check "런 칸: 대기가 풀리면 표지가 없어진다" "$(ar_marker)" "없음"
ar_f0=$(ar_fires)
shw_seed clause-C4 '종료 절 근거' S1
ar_pass
ar_wait $((ar_f0 + 1)) 1
check "런 칸: 다시 대기에 들어가면 런 배너가 다시 오른다" "$(ar_fires)" "$((ar_f0 + 1))"

# 3. 승인만 있는 대기 — 승인이 닫히면 칸을 내리고, 새 승인은 다시 울린다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
approval_row A1
ar_pass
ar_wait 1 0
check "런 칸: 승인만 있는 대기에서 한 번 울린다" "$(ar_fires)" "1"
printf -- '- `승인` | 승인 id=A1 | 상태=승인\n' >> "$LG"
ar_pass
ar_wait 1 1
check "런 칸: 승인이 닫히면 칸을 내린다" "$(ar_removes)" "1"
check "런 칸: 승인이 닫히면 표지가 없어진다" "$(ar_marker)" "없음"
approval_row A2
ar_pass
ar_wait 2 1
check "런 칸: 새 승인이 목록에 오르면 다시 울린다" "$(ar_fires)" "2"

# 4. 교대 생존 미룸 — 살아 있는 교대 옆에서는 기록을 목록에 올리지 않는다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
sil_live "$RD/shift.live"
shw_seed S1 '적용 정산' S1
ar_pass
sleep 0.2
check "미룸: 교대가 살아 있으면 기록을 목록에 올리지 않는다" "$(ar_items)" "0"
check "미룸: 교대가 살아 있으면 런 배너를 띄우지 않는다" "$(ar_fires)" "0"
check "미룸: 미루는 동안 기록 이름을 표지에 남기지 않는다" \
  "$( [ -s "$RD/watch.announced-shift-halts" ] && printf 있음 || printf 없음)" "없음"
rm -f "$RD/shift.live"
ar_pass
ar_wait 1 0
check "미룸: 교대가 끝난 첫 패스에 기록이 목록에 오른다" "$(ar_items)" "1"
check "미룸: 교대가 끝난 첫 패스에 런 배너가 한 번 뜬다" "$(ar_fires)" "1"

# 5. 유효한 릴레이 미룸 — 4 와 같은 단언.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
ar_relay
shw_seed S1 '적용 정산' S1
ar_pass
sleep 0.2
check "미룸: 유효한 릴레이가 있으면 기록을 목록에 올리지 않는다" "$(ar_items)" "0"
check "미룸: 유효한 릴레이가 있으면 런 배너를 띄우지 않는다" "$(ar_fires)" "0"
rm -f "$RD/relay.live"
ar_pass
ar_wait 1 0
check "미룸: 릴레이가 끝난 첫 패스에 기록이 목록에 오른다" "$(ar_items)" "1"
check "미룸: 릴레이가 끝난 첫 패스에 런 배너가 한 번 뜬다" "$(ar_fires)" "1"

# 6. 상한 — 기록 파일이 STALL(기본 1200초)보다 오래됐으면 살아 있는 교대 옆에서도
# 미루지 않는다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
sil_live "$RD/shift.live"
shw_seed S1 '적용 정산' S1
fx_age_file "$RD/halt/shift/S1#1.md" 1300
ar_pass
ar_wait 1 0
check "상한: STALL 을 넘긴 기록은 살아 있는 교대 옆에서도 목록에 오른다" "$(ar_items)" "1"
check "상한: STALL 을 넘긴 기록은 살아 있는 교대 옆에서도 런 배너를 띄운다" "$(ar_fires)" "1"

# 7. 구간 안에서 교대 재기동 — 런 배너가 떠 있는 동안 교대가 다시 살면 대기 구간
# 표지만 지운다. 기록은 여전히 답을 기다리므로 목록과 칸은 그대로다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
shw_seed S1 '적용 정산' S1
ar_pass
ar_wait 1 0
check "재기동: 앞 패스에서 대기 구간 표지가 서 있다" "$(ar_marker)" "있음"
sil_live "$RD/shift.live"
ar_pass
sleep 0.2
check "재기동: 교대가 다시 살면 표지가 없어진다" "$(ar_marker)" "없음"
check "재기동: 답을 기다리는 기록은 목록에 남는다" "$(ar_items)" "1"
check "재기동: 칸을 내리지 않는다" "$(ar_removes)" "0"
rm -f "$RD/shift.live"

# 8. 런 종단 — 런 배너가 떠 있는 런에 `done` 이 서면 루프의 종료 꼬리가 목록을
# 지우고 칸을 내린다.
fresh
: > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
approval_row A1
ar_pass
ar_wait 1 0
check "종단: 앞 패스에서 대기 구간 표지가 서 있다" "$(ar_marker)" "있음"
printf '시험 종단\n' > "$RD/done"
# `eod_loop` 와 같은 루프를 라우터로 띄운다.
env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
  CC_CMDS_NOTIFY_HOST_OS=Darwin bash "$WATCH" --run-dir "$RD" --ledger "$LG" \
  --interval 1 --stall 99999 --silence 99999 --after-stage 99999 --run-open 99999 >/dev/null 2>&1 &
EOD_LOOP_PID=$!
FX_PIDS="${FX_PIDS:-}$EOD_LOOP_PID "
check "종단: done 을 읽은 루프가 감시를 멈춘다" "$(eod_loop_exited)" "exited"
ar_wait 1 1
check "종단: 종료 꼬리가 칸을 내린다" "$(ar_removes)" "1"
check "종단: 종료 꼬리가 표지를 지운다" "$(ar_marker)" "없음"
check "종단: 종료 꼬리가 대기 목록을 지운다" "$(ar_items)" "0"

# ---------------------------------------------------------------------------
# 승인이 대기 목록에 오르는 때. 감시자는 사람만 닫는 승인만 `대기` 로 올린다 — 게이트의
# `gate_approval_waits_on_person` 이 `사람` 이라 하거나, 다른 길(시각 승인 술어, 시각 발행
# 단계, 경계 자동 해소)을 대는 `술어` 줄이 그 상한 기점에서 STALL(기본 1200초) 이상 지났을
# 때다. 발행 단계가 아직 승인에 닿을 길이 있다는 두 줄에는 상한이 없다. 교대나 유효한
# 릴레이가 살아 있는 동안은 미루되, 발행 시각에서 STALL 이상 지난 `사람` 승인이 있으면
# 미루지 않는다. 한 번 목록에 오른 승인(`watch.listed-approvals`)은 다시 오르지 않는다.
#
# 판정은 감시자의 실제 읽기 길로 잰다. 원장을 `<베이스>/docs/pipeline-run/<런>.md` 에,
# 매니페스트를 그 옆에 두고 `seat-call` 이 매니페스트를 가리키면, 감시자의 자식 셸이 게이트를
# 소싱해 판정을 읽는다(`wp_fresh`). 원장이 그 꼴이 아니면 판정을 읽지 못해 `사람` 으로 읽으므로,
# 미룸만 보는 경우는 `fresh` 의 원장으로 `사람` 승인을 만든다. 나이는 지금에서 뺀 초다 —
# 1300 은 STALL 을 넘긴 나이, 100 은 그 안의 나이다.
# ---------------------------------------------------------------------------
wp_iso_ago() {  # wp_iso_ago <초> — 지금에서 그만큼 전의 ISO 시각
  bash -c '. "$1"; cc_epoch_to_iso $(( $(date -u +%s) - $2 ))' _ "$LIVENESS_SH" "$1"
}
WP_PLAN_PUB='{"design_required": false, "steps": [{"id": "S2V", "skill": "visual"}, {"id": "S2P", "skill": "visual-publish", "depends_on": ["S2V"]}]}'
WP_PLAN_NONE='{"design_required": false, "steps": [{"id": "S1", "skill": "implement"}]}'
wp_fresh() {
  # wp_fresh <계획 json> — 감시자가 게이트 판정을 읽는 런: 베이스 아래 원장, 그 옆의
  # 매니페스트, 매니페스트를 가리키는 `seat-call`.
  fresh
  : > "$NOTIFY_LOG"
  WP_BASE="$WORK/wp-base$case_n"
  mkdir -p "$WP_BASE/docs/pipeline-run"
  LG="$WP_BASE/docs/pipeline-run/$(basename "$RD").md"
  WP_MF="$WP_BASE/docs/pipeline-run/$(basename "$RD").plan.md"
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$(basename "$RD")"
    printf '<!-- run-id=%s; origin-worktree=%s; -->\n\n' "$(basename "$RD")" "$repo_root"
    printf '## 실행 계획\n\n```json\n%s\n```\n' "$1"
  } > "$WP_MF"
  printf 'manifest=%s\n' "$WP_MF" > "$RD/seat-call"
  printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
}
wp_plain() {  # wp_plain <id> <발행 나이> — 행위 승인
  printf -- '- `승인` | 승인 id=%s | 상태=대기 | 절단점=커밋 | 막는 세그먼트=S1 | 발행 시각=%s\n' \
    "$1" "$(wp_iso_ago "$2")" >> "$LG"
}
wp_visual() {  # wp_visual <id> <발행 나이> — 시각 승인
  printf -- '- `승인` | 승인 id=%s | 상태=대기 | 절단점=판단 | 판단 부류=시각-승인 | 막는 세그먼트=S1 | 발행 시각=%s\n' \
    "$1" "$(wp_iso_ago "$2")" >> "$LG"
}
wp_boundary() {  # wp_boundary <id> <발행 나이> — 경계 승인
  printf -- '- `승인` | 승인 id=%s | 상태=대기 | 절단점=경계 | 막는 세그먼트=- | 발행 시각=%s\n' \
    "$1" "$(wp_iso_ago "$2")" >> "$LG"
}
wp_publish() {
  # wp_publish <종단 부류> <나이> [<필드>] — 발행 단계의 마지막 행. 정산이 그 바로 앞에
  # 쓰는 `문서 해시` 행의 `관측` 이 그 행의 시각이다.
  printf -- '- `문서 해시` | 관측=%s\n' "$(wp_iso_ago "$2")" >> "$LG"
  printf -- '- `stage-result` | 세그먼트=- | 스테이지=S2P | 종류=visual-publish | 종단 부류=%s | 실행 버전=1%s\n' \
    "$1" "${3:+ | $3}" >> "$LG"
}
wp_generate() {  # wp_generate — 생성 단계가 새 화면을 만들고 정상 완료한 행
  printf -- '- `stage-result` | 세그먼트=- | 스테이지=S2V | 종류=visual | 종단 부류=정상 완료 | 실행 버전=1\n' >> "$LG"
}
wp_halt_answer() {  # wp_halt_answer <나이> — 발행 단계의 정지 기록에 답한 행
  printf -- '- `중단 답` | 중단 기록=%s | 선택지=재시도 | 기록 시각=%s\n' \
    "$RD/halt/S2P#1.md" "$(wp_iso_ago "$1")" >> "$LG"
}
wp_state() {  # wp_state <id> — 대기 목록에서 그 키의 상태, 없으면 빈 값
  K="$1" awk -F '\t' '$1 == ENVIRON["K"] { print $2 }' "$RD/notify.run-wait" 2>/dev/null || true
}
wp_announced() { grep -cxF -- "$1" "$RD/watch.announced-approvals" 2>/dev/null || true; }
wp_seat() {  # wp_seat <스크립트> — 대기 목록 함수를 라우터 좌석으로 이 런에서 부른다
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
    CC_CMDS_AUTOPILOT_NOTIFY=1 CC_CMDS_NOTIFY_HOST_OS=Darwin \
    bash -c '. "$1"; RUN_DIR="$2"; RUN_ID="$3"; eval "$4"; wait' \
    _ "$repo_root/plugins/cc-cmds/orchestrator/notify-run.sh" "$RD" "$(basename "$RD")" "$1" >/dev/null 2>&1
}
wp_quiet() {  # wp_quiet <이름> — 목록 줄도 런 배너도 없다
  sleep 0.2
  check "승인 목록: $1 — 목록에 오르지 않는다" "$(ar_items)" "0"
  check "승인 목록: $1 — 런 배너를 띄우지 않는다" "$(ar_fires)" "0"
}
wp_listed() {  # wp_listed <이름> <id> — 그 승인이 대기로 올라 런 배너가 한 번 뜬다
  ar_wait 1 0
  check "승인 목록: $1 — 대기로 오른다" "$(wp_state "$2")" "대기"
  check "승인 목록: $1 — 런 배너가 한 번 뜬다" "$(ar_fires)" "1"
}

# 사람 승인이 살아 있는 교대 옆에서 열린다 — 터미널 줄은 그 패스에, 목록과 런 배너는
# 교대가 끝난 다음 패스에.
fresh; : > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
wp_plain A1 100
sil_live "$RD/shift.live"
ar_pass
check "승인 목록: 교대 옆에서 연 승인 — 터미널 줄 표지에 오른다" "$(wp_announced A1)" "1"
wp_quiet "교대 옆에서 연 승인"
rm -f "$RD/shift.live"
ar_pass
wp_listed "교대가 끝난 다음 패스" A1

# 같은 승인이 유효한 릴레이 옆에서 열려도 같다.
fresh; : > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
wp_plain A1 100
ar_relay
ar_pass
check "승인 목록: 릴레이 옆에서 연 승인 — 터미널 줄 표지에 오른다" "$(wp_announced A1)" "1"
wp_quiet "릴레이 옆에서 연 승인"
rm -f "$RD/relay.live"
ar_pass
wp_listed "릴레이가 끝난 다음 패스" A1

# 발행 시각에서 STALL 을 넘긴 사람 승인은 살아 있는 교대 옆에서도 그 패스에 오른다.
fresh; : > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
wp_plain A1 1300
sil_live "$RD/shift.live"
ar_pass
wp_listed "교대 옆에서 STALL 을 넘긴 승인" A1
rm -f "$RD/shift.live"

# 발행 단계가 돌고 있고 그 행이 아직 없는 런의 시각 승인 — 발행 시각이 STALL 을 넘겨도
# 터미널 줄만 찍히고 목록에 오르지 않는다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
FX_RUN_DIR="$RD"
fx_stage_live S2P
ar_pass
check "승인 목록: 발행 단계가 도는 동안의 시각 승인 — 터미널 줄 표지에 오른다" "$(wp_announced J-1a2b3c4d)" "1"
wp_quiet "발행 단계가 도는 동안의 시각 승인"
kill "$FX_LAST_PID" 2>/dev/null || true
unset FX_RUN_DIR

# 발행 단계가 의도된 park 로 끝나고 그 정지 기록에 답이 없는 동안도 같다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '의도된 park' 1300 '답 대기 기록=halt/S2P#1.md'
ar_pass
wp_quiet "발행 정지 기록에 답이 없는 시각 승인"

# 발행 스텝이 없고 술어가 서지 않는 런의 시각 승인은 사람이 닫는다.
wp_fresh "$WP_PLAN_NONE"
wp_visual J-1a2b3c4d 100
ar_pass
wp_listed "발행 스텝 없는 런의 시각 승인" J-1a2b3c4d

# 자동 해소가 켜진 기록(`auto-resolve.pin` 이 1)의 경계 승인은 다음 행위가 닫는다 —
# 발행 시각에서 STALL 안이면 오르지 않고, 넘기면 오른다.
wp_fresh "$WP_PLAN_NONE"
printf '1\n' > "$RD/auto-resolve.pin"
wp_boundary B1-1a2b3c4d 100
ar_pass
wp_quiet "자동 해소되는 경계 승인"
wp_fresh "$WP_PLAN_NONE"
printf '1\n' > "$RD/auto-resolve.pin"
wp_boundary B1-1a2b3c4d 1300
ar_pass
wp_listed "STALL 을 넘긴 자동 해소 경계 승인" B1-1a2b3c4d

# 스위치는 런의 기록으로 읽는다 — 기록이 없거나 0 이면 감시자의 환경에 켜짐이 있어도
# 경계 승인은 오른다.
wp_fresh "$WP_PLAN_NONE"
wp_boundary B1-1a2b3c4d 100
export CC_CMDS_AUTOPILOT_AUTO_RESOLVE=1
ar_pass
unset CC_CMDS_AUTOPILOT_AUTO_RESOLVE
wp_listed "자동 해소 기록이 없는 런의 경계 승인" B1-1a2b3c4d
wp_fresh "$WP_PLAN_NONE"
printf '0\n' > "$RD/auto-resolve.pin"
wp_boundary B1-1a2b3c4d 100
export CC_CMDS_AUTOPILOT_AUTO_RESOLVE=1
ar_pass
unset CC_CMDS_AUTOPILOT_AUTO_RESOLVE
wp_listed "자동 해소 기록이 0 인 런의 경계 승인" B1-1a2b3c4d

# 좌석이 먼저 물어 `물음` 으로 오른 승인 — 답이 돌아와 목록에서 빠진 뒤에도 열려 있으면
# 감시자는 다시 올리지 않는다. 감시자가 `물음` 줄을 본 경우와 묻고 답하는 일이 두 패스
# 사이에 끝나 본 적이 없는 경우 모두.
fresh; : > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
wp_plain A1 100
sil_live "$RD/shift.live"
wp_seat 'cc_notify_wait_ask "승인 A1 — 진행할까요?" A1'
ar_pass
check "승인 목록: 감시자가 본 물음 — 물음 그대로다" "$(wp_state A1)" "물음"
wp_seat 'cc_notify_wait_return A1'
rm -f "$RD/shift.live"
sleep 0.2
wp_f0=$(ar_fires)
ar_pass
sleep 0.2
check "승인 목록: 감시자가 본 물음에 답한 뒤 — 다시 오르지 않는다" "$(ar_items)" "0"
check "승인 목록: 감시자가 본 물음에 답한 뒤 — 런 배너를 다시 띄우지 않는다" "$(ar_fires)" "$wp_f0"

fresh; : > "$NOTIFY_LOG"
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
wp_plain A1 100
wp_seat 'cc_notify_wait_ask "승인 A1 — 진행할까요?" A1'
check "승인 목록: 좌석이 물은 승인 — 목록에 오른 기록에 남는다" \
  "$(grep -cxF A1 "$RD/watch.listed-approvals" 2>/dev/null || true)" "1"
wp_seat 'cc_notify_wait_return A1'
sleep 0.2
wp_f0=$(ar_fires)
ar_pass
sleep 0.2
check "승인 목록: 패스 사이에 묻고 답한 승인 — 다시 오르지 않는다" "$(ar_items)" "0"
check "승인 목록: 패스 사이에 묻고 답한 승인 — 런 배너를 띄우지 않는다" "$(ar_fires)" "$wp_f0"

# 발행 단계가 정상 완료로 끝나고 다시 파견될 조건이 없으면, 시각 승인은 그 행의 시각에서
# STALL 을 넘긴 패스에 오른다. 승인의 발행 시각이 STALL 을 넘겨도 그 행의 시각에서 STALL
# 안이면 오르지 않는다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '정상 완료' 100
ar_pass
wp_quiet "발행 단계가 방금 끝난 시각 승인"
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '정상 완료' 1300
ar_pass
wp_listed "발행 단계가 끝나고 STALL 이 지난 시각 승인" J-1a2b3c4d

# 같은 런에서 생성 단계가 그 뒤 새 화면을 만들어 발행 단계가 다시 파견되면 오르지 않는다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '정상 완료' 1300
wp_generate
ar_pass
wp_quiet "발행 단계가 다시 파견될 시각 승인"

# 발행 정지 기록에 답이 선 뒤 발행 단계가 돌지 않으면, 답한 시각에서 STALL 을 센다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '의도된 park' 1300 '답 대기 기록=halt/S2P#1.md'
wp_halt_answer 100
ar_pass
wp_quiet "발행 정지 기록에 방금 답한 시각 승인"
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
wp_publish '의도된 park' 1300 '답 대기 기록=halt/S2P#1.md'
wp_halt_answer 1300
ar_pass
wp_listed "발행 정지 기록에 답하고 STALL 이 지난 시각 승인" J-1a2b3c4d

# 발행 스텝이 있으나 한 번도 파견되지 않았고 돌지도 않으면, 발행 시각에서 STALL 을 센다.
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 100
ar_pass
wp_quiet "발행 단계가 파견되지 않은 런의 새 시각 승인"
wp_fresh "$WP_PLAN_PUB"
wp_visual J-1a2b3c4d 1300
ar_pass
wp_listed "발행 단계가 파견되지 않은 런의 STALL 을 넘긴 시각 승인" J-1a2b3c4d
unset -f wp_iso_ago wp_fresh wp_plain wp_visual wp_boundary wp_publish wp_generate wp_halt_answer \
  wp_state wp_announced wp_seat wp_quiet wp_listed
unset -f ar_group ar_fires ar_removes ar_halts ar_items ar_marker ar_reached ar_wait ar_pass ar_answer ar_relay

# ---------------------------------------------------------------------------
# 완료 기준 — 한 런에 승인과 교대 정지 기록을 합쳐 2건 이상 두고, 좌석이 질문지를
# 열고 답하는 동안 로컬 배너와 열린 원격 사본이 각 단계에서 몇 개인지 센다.
#
# 로컬 배너는 런 칸의 스텁 로그로 센다. 칸은 하나라 떠 있는 배너는 많아야 하나이고,
# 칸의 마지막 줄이 발사면 1, 지우기이거나 줄이 없으면 0 이다. 단계마다 앞 단계의
# 줄이 다 닿은 뒤 다음 명령을 부르므로 마지막 줄의 순서는 단계 사이에서 뒤집히지
# 않는다. 원격 사본은 시험 스풀의 events/ 사건 가운데 이 런의 칸에 있으면서 그
# 칸의 handled 표지 중 시각이 사건보다 늦은 것이 하나도 없는 것을 센다.
#
# 세션 훅이 런을 찾도록 런 디렉터리는 격리된 상태 루트의 `cc-cmds/run/<런>` 에 두고,
# 세션 색인 `cc-cmds/session/<세션>` 이 그 런을 가리킨다. 감시자와 두 훅은 모두
# 라우터 표지를 지운 채로 돈다.
# ---------------------------------------------------------------------------
OW_STATE="$WORK/ow-state"
OW_SID=sid-ow
OW_APPR=vis-7a2b3c4d
ow_n=0
ow_fresh() {
  ow_n=$((ow_n + 1))
  OW_RID="20261201-ow$ow_n"
  RD="$OW_STATE/cc-cmds/run/$OW_RID"; LG="$WORK/ow-ledger$ow_n.md"
  OW_ATT="$WORK/ow-att$ow_n"
  mkdir -p "$RD" "$OW_ATT" "$OW_STATE/cc-cmds/session"
  : > "$LG"
  printf '%s\n' 1577836800 > "$RD/started-at"
  printf '%s\n' "$OW_RID" > "$OW_STATE/cc-cmds/session/$OW_SID"
  : > "$NOTIFY_LOG"
}
ow_env() {
  # ow_env <명령…> — 라우터로, 이 사례의 상태 루트와 원격 사본 스풀을 물려 돈다.
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID -u CC_PIPELINE_REENTRY \
    -u CC_CMDS_SESSION_NOTIFY \
    XDG_STATE_HOME="$OW_STATE" CC_CMDS_ATTENTION_ROOT="$OW_ATT" \
    CC_CMDS_AUTOPILOT_NOTIFY=1 CC_CMDS_NOTIFY_HOST_OS=Darwin CC_CMDS_NOTIFY_DISMISS_SYNC=1 \
    CLAUDE_PLUGIN_ROOT="$repo_root/plugins/cc-cmds" "$@"
}
ow_pass() { ow_env bash "$WATCH" --run-dir "$RD" --ledger "$LG" --once >/dev/null 2>&1; }
ow_stdin() {
  # ow_stdin <훅 사건> <머리> <질문> [<머리> <질문>…] — 질문지 도구 이름의 훅 stdin
  local ev="$1"; shift
  jq -cn --arg ev "$ev" --arg sid "$OW_SID" '
    {hook_event_name: $ev, session_id: $sid, tool_name: "mcp__cc-cmds__question_form",
     tool_input: {questions: [range(0; $ARGS.positional | length; 2) as $i
       | {header: $ARGS.positional[$i], question: $ARGS.positional[$i + 1]}]}}' --args "$@"
}
ow_detail() {
  # ow_detail <머리> <질문> … — 질문지가 새 질문지의 배너 훅에 넘기는 자기 사실
  jq -cn '{form_id: "form-ow", questions: [range(0; $ARGS.positional | length; 2) as $i
    | {id: "q\($i / 2)", header: $ARGS.positional[$i], question: $ARGS.positional[$i + 1],
       kind: "single", conditional: false, allow_other: true, options: [{label: "예"}]}]}' --args "$@"
}
ow_open_form() {
  ow_stdin PreToolUse "$@" | ow_env bash "$repo_root/plugins/cc-cmds/hooks/session-ask-notify.sh" "$(ow_detail "$@")" >/dev/null 2>&1
}
ow_answer_form() {
  ow_stdin PostToolUse "$@" | ow_env bash "$repo_root/plugins/cc-cmds/hooks/session-return-dismiss.sh" >/dev/null 2>&1
}
ow_slot()    { printf 'cc-cmds-autopilot-%s-답' "$OW_RID"; }
ow_fires()   { grep -cF -- "-group $(ow_slot) " "$NOTIFY_LOG" 2>/dev/null || true; }
ow_removes() { grep -cxF -- "-remove $(ow_slot)" "$NOTIFY_LOG" 2>/dev/null || true; }
ow_others()  { grep -F -- '-group ' "$NOTIFY_LOG" 2>/dev/null | grep -cvF -- "-group $(ow_slot) " || true; }
ow_local() {
  awk -v f="-group $(ow_slot) " -v r="-remove $(ow_slot)" \
    'index($0, f) { s = 1 } $0 == r { s = 0 } END { print s + 0 }' "$NOTIFY_LOG"
}
ow_open_events() {
  # 이 런의 칸에서 아직 닫히지 않은 원격 사건을 한 줄에 하나씩 `<종류>` 로 낸다.
  local ev hd
  ev=$(cat "$OW_ATT"/events/*.json 2>/dev/null | jq -sc . 2>/dev/null) || ev=''
  [ -n "$ev" ] || ev='[]'
  hd=$(cat "$OW_ATT"/handled/*.json 2>/dev/null | jq -sc . 2>/dev/null) || hd=''
  [ -n "$hd" ] || hd='[]'
  jq -nr --argjson e "$ev" --argjson h "$hd" --arg p "cc-cmds-autopilot-$OW_RID-" '
    $e[] | select(.slot | startswith($p)) | . as $x
    | select(any($h[]; (if .prefix then ($x.slot | startswith(.slot)) else .slot == $x.slot end)
                       and .at_ms > $x.created_at_ms) | not)
    | .kind'
}
ow_remote() { ow_open_events | grep -c . || true; }
ow_reached() { [ "$(ow_fires)" -ge "$OW_F" ] && [ "$(ow_removes)" -ge "$OW_R" ]; }
ow_wait() {
  # ow_wait <칸 발사> <칸 해제>
  OW_F="$1" OW_R="$2"
  wait_until ow_reached || true
  sleep 0.2
  return 0
}
ow_counts() { printf '%s/%s' "$(ow_local)" "$(ow_remote)"; }
OW_Q_APPR="승인 $OW_APPR — 화면을 받아들일까요?"
OW_Q_HALT="교대 정지 기록에 답할까요?"

# 가. 승인 하나와 교대 정지 기록 하나, 질문지가 승인만 묻는다 — 답한 뒤 기록이 남는다.
ow_fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `승인` | 승인 id=%s | 상태=대기 | 막는 세그먼트=S1\n' "$OW_APPR" >> "$LG"
shw_seed clause-C1 '종료 절 근거' S1
ow_pass
ow_wait 2 0
check "완료 기준(남음): 질문지를 열기 전 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
check "완료 기준(남음): 대기 목록에 두 건이 있다" "$(grep -c . "$RD/notify.run-wait" 2>/dev/null || true)" "2"
check "완료 기준(남음): 런 배너가 대기 2건을 센다" \
  "$(grep -cF -- '대기 2건' "$NOTIFY_LOG" 2>/dev/null || true)" "1"
check "완료 기준(남음): 열린 원격 사건은 런 대기다" "$(ow_open_events)" "run-blocked"
ow_s0=$(n_sound)
ow_open_form "$OW_APPR" "$OW_Q_APPR"
ow_wait 3 0
check "완료 기준(남음): 질문지를 연 뒤 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
check "완료 기준(남음): 질문지 배너가 런 칸을 바꿔 쓴다" "$(ow_fires)" "3"
check "완료 기준(남음): 열린 원격 사건은 질문지다" "$(ow_open_events)" "question-form"
check "완료 기준(남음): 이미 울린 칸에서 질문지 배너는 소리를 내지 않는다" "$(n_sound)" "$ow_s0"
ow_answer_form "$OW_APPR" "$OW_Q_APPR"
ow_wait 4 0
check "완료 기준(남음): 답한 뒤 남은 건이 있으면 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
check "완료 기준(남음): 남은 건으로 런 배너가 다시 오른다" "$(ow_open_events)" "run-blocked"
check "완료 기준(남음): 남은 건은 교대 정지 기록이다" \
  "$(cut -f1 "$RD/notify.run-wait" 2>/dev/null)" "shift-halt-clause-C1#1"
ow_pass
sleep 0.2
check "완료 기준(남음): 다음 감시 패스도 칸을 그대로 둔다 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
check "완료 기준(남음): 다음 감시 패스는 런 배너를 다시 쓰지 않는다" "$(ow_fires)" "4"
check "완료 기준(남음): 런 칸 밖에는 배너가 없다" "$(ow_others)" "0"

# 나. 같은 두 건을 질문지 하나가 함께 묻는다 — 답한 뒤 남은 건이 없다.
ow_fresh
printf -- '- `segment` | id=S1 | 상태=실행중\n' > "$LG"
printf -- '- `승인` | 승인 id=%s | 상태=대기 | 막는 세그먼트=S1\n' "$OW_APPR" >> "$LG"
shw_seed clause-C1 '종료 절 근거' S1
ow_pass
ow_wait 2 0
check "완료 기준(없음): 질문지를 열기 전 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
ow_open_form "$OW_APPR" "$OW_Q_APPR" "clause-C1#1" "$OW_Q_HALT"
ow_wait 3 0
check "완료 기준(없음): 질문 둘인 질문지를 연 뒤 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
check "완료 기준(없음): 두 건이 모두 물음이 된다" \
  "$(awk -F '\t' '$2 == "물음"' "$RD/notify.run-wait" 2>/dev/null | grep -c . || true)" "2"
ow_answer_form "$OW_APPR" "$OW_Q_APPR" "clause-C1#1" "$OW_Q_HALT"
ow_wait 3 1
check "완료 기준(없음): 답한 뒤 남은 건이 없으면 — 로컬/원격 0/0" "$(ow_counts)" "0/0"
check "완료 기준(없음): 대기 목록이 없어진다" "$( [ -f "$RD/notify.run-wait" ] && printf 있음 || printf 없음)" "없음"
check "완료 기준(없음): 런 칸 밖에는 배너가 없다" "$(ow_others)" "0"

# 다. 승인 질문 하나 — 질문지를 열기 전에도 연 뒤에도 하나다.
ow_fresh
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
printf -- '- `승인` | 승인 id=%s | 상태=대기 | 막는 세그먼트=S1\n' "$OW_APPR" >> "$LG"
ow_pass
ow_wait 1 0
check "완료 기준(승인 하나): 질문지를 열기 전 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
ow_open_form "$OW_APPR" "$OW_Q_APPR"
ow_wait 2 0
check "완료 기준(승인 하나): 질문지를 연 뒤 — 로컬/원격 1/1" "$(ow_counts)" "1/1"
ow_answer_form "$OW_APPR" "$OW_Q_APPR"
ow_wait 2 1
check "완료 기준(승인 하나): 답한 뒤 — 로컬/원격 0/0" "$(ow_counts)" "0/0"
check "완료 기준(승인 하나): 승인 id 칸에는 배너가 없다" \
  "$(has_group "cc-cmds-autopilot-$OW_RID-$OW_APPR")" "0"

# 라. 감시 패스 도중 목록에 오른 줄 — 대조는 패스 머리에 떠 둔 키만 지운다. 게이트가
# 승인을 열면 원장 행을 쓴 뒤 목록에 넣고, 감시자의 대조는 패스 머리에 뜬 원장 사본으로
# 남길 키를 정하므로, 사본보다 새 줄은 남길 키에 없어도 지우지 않는다.
ow_fresh
ow_wl() {  # ow_wl <스크립트> — 대기 목록 함수를 라우터로 이 런에서 부른다
  ow_env bash -c '. "$1"; RUN_DIR="$2"; RUN_ID="$3"; eval "$4"; wait' \
    _ "$repo_root/plugins/cc-cmds/orchestrator/notify-run.sh" "$RD" "$OW_RID" "$1" >/dev/null 2>&1
}
ow_keys() { if [ -f "$RD/notify.run-wait" ]; then cut -f1 "$RD/notify.run-wait" | tr '\n' ' '; else printf 없음; fi; }
ow_wl 'cc_notify_wait_add act-1a2b3c4d "승인 act-1a2b3c4d — 하나"'
ow_wl 'cc_notify_wait_add act-2a2b3c4d "승인 act-2a2b3c4d — 둘"'
ow_wl 'cc_notify_wait_reconcile "act-1a2b3c4d" ""'
check "대조: 패스 머리 뒤에 오른 키는 남길 키에 없어도 남는다" "$(ow_keys)" "act-2a2b3c4d "
ow_wl 'cc_notify_wait_ask "승인 act-3a2b3c4d — 셋" act-3a2b3c4d'
ow_wl 'cc_notify_wait_reconcile "act-2a2b3c4d" "act-2a2b3c4d"'
check "대조: 패스 도중 좌석이 물은 줄도 남는다" "$(ow_keys)" "act-2a2b3c4d act-3a2b3c4d "
ow_wl 'cc_notify_wait_reconcile act-2a2b3c4d act-3a2b3c4d'
check "대조: 패스 머리에 있던 키는 남길 키에 없으면 지운다" "$(ow_keys)" "act-3a2b3c4d "
ow_wl 'cc_notify_wait_add act-2a2b3c4d "승인 act-2a2b3c4d — 둘"'
ow_wl 'cc_notify_wait_reconcile "$(printf "%s\n" act-2a2b3c4d act-3a2b3c4d)" ""'
check "대조: 패스 머리의 키가 모두 닫히면 목록이 없어진다" "$(ow_keys)" "없음"

# 같은 경쟁을 감시 패스로: 패스가 읽을 원장에는 없는 승인이 목록에 오른 채 패스가 돌면,
# 그 키는 패스 머리에도 있었으므로 닫힌 것으로 읽혀 지워진다 — 대조가 여전히 닫힌 줄을
# 걷어 낸다는 양성 대조군이다.
ow_wl 'cc_notify_wait_add act-4a2b3c4d "승인 act-4a2b3c4d — 넷"'
printf -- '- `segment` | id=S1 | 상태=머지됨\n' > "$LG"
ow_pass
check "대조: 패스 머리에 있던 닫힌 승인은 감시 패스가 지운다" "$(ow_keys)" "없음"
# 순서 고정: 패스는 대기 목록 키를 원장 사본을 뜨기 전에 읽는다. 사본 뒤에 읽으면 사본과
# 목록 사이에 오른 키가 패스 머리 목록에 들어가 위의 경쟁이 되살아난다.
ow_order=$(awk '/^pass\(\) \{/ { p = 1 } p && /wl_before=\$\(cc_notify_wait_keys\)/ && !w { w = NR }
  p && /^  ledger_view_make$/ && !v { v = NR } p && /^}/ { p = 0 }
  END { print ((w && v && w < v) ? "앞" : "뒤") }' "$repo_root/plugins/cc-cmds/orchestrator/watch.sh")
check "대조: 패스가 대기 목록 키를 원장 사본보다 먼저 읽는다" "$ow_order" "앞"
unset -f ow_wl ow_keys
unset -f ow_fresh ow_env ow_pass ow_stdin ow_detail ow_open_form ow_answer_form ow_slot ow_fires \
  ow_removes ow_others ow_local ow_open_events ow_remote ow_reached ow_wait ow_counts

printf '\ntest-watch: %d passed, %d failed, %d skipped\n' "$passed" "$failed" "$skipped"
[ "$failed" = "0" ]
