#!/usr/bin/env bash
# run-fixture.sh — shared fixture primitives for the run-state test suites.
#
# WHY A SHARED FILE. Four suites need the same three things: a run directory
# under an isolated `XDG_STATE_HOME`, stage pid files in each of the states the
# liveness predicate distinguishes, and ledger rows whose `prev=` chain
# actually verifies. Written per-suite, the third one is where they drift — a
# fixture with a broken chain fails `gate_chain_verify` and the test then fails
# for a reason that has nothing to do with what it was asserting.
#
# This file is sourced, not executed. It defines functions and touches nothing
# until one is called.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `wait -n`.

# THE ONE EXCEPTION TO "TOUCHES NOTHING": the dashboard's automatic start is
# off by default for every suite that sources this file. Nothing here calls the
# gate, but the suites that build runs with these functions are the ones that
# then open them through it, and a run opened with the switch unset leaves a
# real server listening after the suite ends. A default rather than an
# assignment, so a suite that sets the switch before sourcing keeps its value.
: "${CC_CMDS_DASHBOARD:=off}"
export CC_CMDS_DASHBOARD
# The observer daemon's automatic start is off by the same default: the
# statusline and the pane start one when none is running, and a suite that
# renders them must not leave a daemon behind.
: "${CC_CMDS_OBSERVER:=off}"
export CC_CMDS_OBSERVER

# THE SECOND EXCEPTION: the attention spool root is pinned to a path that can
# never be a directory, so the attention tap writes nothing from any suite that
# sources this file. An assignment, not a default: an inherited value left in a
# developer's shell may point at the real account spool, and a wrong value here
# writes into it.
CC_CMDS_ATTENTION_ROOT=/dev/null/cc-cmds-attention
export CC_CMDS_ATTENTION_ROOT

# The stage stubs below are `wait_holder` processes from the shared wait file:
# they live while the suite's shell does, so no fixed lifetime can run out
# under a loaded host before the assertions that read them.
_fx_repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$_fx_repo_root/scripts/wait-fixture.sh"

# --------------------------------------------------------------------------
# Run directory and ledger
# --------------------------------------------------------------------------

fx_mkrun() {
  # fx_mkrun <run-id> — create an isolated run directory and an empty ledger.
  #
  # Sets FX_RUN_ID, FX_RUN_DIR, FX_LEDGER and seeds FX_PREV with the chain
  # anchor. `XDG_STATE_HOME` must already point somewhere disposable; every
  # suite here sets it to a `mktemp -d` and traps its removal.
  FX_RUN_ID="$1"
  FX_RUN_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$FX_RUN_ID"
  mkdir -p "$FX_RUN_DIR"
  FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
  : > "$FX_LEDGER"
  # The chain's first anchor is the block heading, not a row — the same value
  # `gate_chain_verify` seeds itself with.
  FX_PREV=$(printf '%s' "## 실행 $FX_RUN_ID" | shasum -a 256 | cut -d' ' -f1)
  export FX_RUN_ID FX_RUN_DIR FX_LEDGER FX_PREV
}

fx_row() {
  # fx_row <계열> <field=value> ... — append one chained ledger row.
  #
  # The digest is taken over the line as written, which is what the verifier
  # re-walks. Callers never compute `prev=` themselves; that is the whole point
  # of this helper existing.
  local series="$1"; shift
  local line f
  line="- \`$series\`"
  for f in "$@"; do line="$line | $f"; done
  line="$line | prev=$FX_PREV"
  printf '%s\n' "$line" >> "$FX_LEDGER"
  FX_PREV=$(printf '%s' "$line" | shasum -a 256 | cut -d' ' -f1)
}

fx_approval() {
  # fx_approval <id> <상태> — an approval row. Append a second row with the same
  # id to resolve it; the fold reads the last row per id.
  fx_row '승인' "승인 id=$1" "상태=$2" "대상=-" "절단점=경계" \
    "질문 문면=픽스처" "답변 문면=-" "해소 시각=-"
}

fx_segment() {
  # fx_segment <id> <상태> — a segment row. The terminal states are 머지됨, 완료
  # and park; `TERMINAL_SEGMENT_STATES` in liveness.sh is the authority for that
  # enumeration and this comment is not a second copy of it.
  fx_row 'segment' "id=$1" "상태=$2" "워크트리=$FX_RUN_DIR"
}

fx_blocked() {
  # fx_blocked <사유> <원인> — a run-scope block. `원인=해소` on a later row with
  # the same 사유 is what resolves it.
  fx_row 'blocked' "대상=-" "스코프=run" "원인=$2" "사유=$1"
}

fx_cone_blocked() {
  # fx_cone_blocked <앵커|드라이버> <주체> <원인> <사유> [관측] — a cone-scope
  # block in one of the two shapes real ledgers carry.
  #
  # `앵커` is the gate's shape: `대상` names the target repository and the
  # subject sits in `앵커 세그먼트`. `드라이버` has no anchor and puts the subject
  # in `대상` — what the driver's `park()` writes, with the concrete reason in
  # `관측` under a generic `사유`, and also what a `판정 불가` row looks like,
  # with an alias as its subject. Whether the subject has a `segment` row — a
  # review finding id or an alias has none — is the caller's fixture, not this
  # row's.
  #
  # No row resolves a cone block. A later `segment` row for the subject that is
  # not `park` is what hides it, so a test writes that with `fx_segment`.
  local shape="$1" subj="$2" cause="$3" reason="$4" obs="${5:-}"
  if [ "$shape" = "앵커" ]; then
    fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=$cause" "사유=$reason" \
      "근거=픽스처" "앵커 세그먼트=$subj" "의존 세그먼트 수=1" "의존 세그먼트=$subj"
  else
    fx_row 'blocked' "대상=$subj" "스코프=cone" "원인=$cause" "사유=$reason" \
      "관측=${obs:--}"
  fi
}

# --------------------------------------------------------------------------
# Stage pid files — the three states the liveness predicate separates
# --------------------------------------------------------------------------
#
# HOW A REUSED PID IS FAKED. The fingerprint comes from `ps -o lstart=`, so a
# mismatch cannot be produced by manipulating a process — it is produced by
# writing a different string into the `.start` file beside the pid. That is the
# only handle a test has, and it is faithful: what the predicate actually does
# is compare a recorded string against a freshly read one.

fx_stage_live() {
  # fx_stage_live <segment> — a stage that is running, with a matching
  # fingerprint. Records the pid in FX_LAST_PID so the caller can reap it.
  local seg="$1" pid
  wait_holder &
  pid=$!
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  # `LC_ALL`, matching the product's capture. The fixture is read back by a gate
  # SUBPROCESS, so a `LC_TIME` pin here is defeated by an `LC_ALL` this shell
  # inherited and the two sides format the same instant differently.
  LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null \
    | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' > "$FX_RUN_DIR/$seg.start"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

fx_supervisor_live() {
  # fx_supervisor_live <segment> — a supervisor that is running, with a
  # matching fingerprint, and no stage pid: the window after the stage CLI
  # exited and before the supervisor wrote its `stage-result` row. The pid goes
  # to `<seg>.sup` and the fingerprint to `<seg>.sup.start`. The process and
  # its fingerprint come from `fx_stage_live` under a scratch name and are moved
  # into place, so this file keeps one fingerprint capture. FX_LAST_PID and
  # FX_PIDS are set by that call, so the caller can reap the process.
  local seg="$1" tmp="$1.fx-sup"
  fx_stage_live "$tmp"
  mv "$FX_RUN_DIR/$tmp.pid" "$FX_RUN_DIR/$seg.sup"
  mv "$FX_RUN_DIR/$tmp.start" "$FX_RUN_DIR/$seg.sup.start"
}

# EVIDENCE THAT A RUN WITH NO STAGE IS ALIVE. Each helper below takes its
# process and fingerprint from `fx_stage_live` under a scratch name and moves
# them into the record it makes, for the reason `fx_supervisor_live` does, so
# FX_LAST_PID names the process to kill when the evidence has to go away.

fx_shift_live() {
  # fx_shift_live — a routing shift that is running: `shift.live` with its pid
  # and a matching fingerprint.
  local tmp="fx-shift"
  fx_stage_live "$tmp"
  { printf '%s\n' "$FX_LAST_PID"; cat "$FX_RUN_DIR/$tmp.start"; } > "$FX_RUN_DIR/$tmp.rec"
  rm -f "$FX_RUN_DIR/$tmp.pid" "$FX_RUN_DIR/$tmp.start"
  mv "$FX_RUN_DIR/$tmp.rec" "$FX_RUN_DIR/shift.live"
}

fx_relay_live() {
  # fx_relay_live <refreshed-age-sec> [<field=value>]... — a relay whose process
  # is alive, last refreshed that long ago, carrying these wake fields. An age
  # past the relay silence threshold makes a relay that is alive and no longer
  # effective, which is how a quiet run waiting on it is laid down.
  local tmp="fx-relay" now age="$1"
  shift
  fx_stage_live "$tmp"
  now=$(date -u +%s)
  { printf '%s\n' "$FX_LAST_PID"; cat "$FX_RUN_DIR/$tmp.start"
    printf 'refreshed=%s\nstarted=%s\n' "$((now - age))" "$((now - age))"
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } > "$FX_RUN_DIR/$tmp.rec"
  rm -f "$FX_RUN_DIR/$tmp.pid" "$FX_RUN_DIR/$tmp.start"
  mv "$FX_RUN_DIR/$tmp.rec" "$FX_RUN_DIR/relay.live"
}

fx_busy_live() {
  # fx_busy_live — a fleet run marker for this run with a live holder, under
  # FLEET_PACE_ROOT, which the suite must have pointed at a scratch directory.
  # Its fingerprint is taken under UTC, as the marker's writer takes it.
  local tmp="fx-busy"
  : "${FLEET_PACE_ROOT:?fx_busy_live 에는 스크래치 FLEET_PACE_ROOT 가 필요합니다}"
  mkdir -p "$FLEET_PACE_ROOT/busy"
  TZ=UTC0 fx_stage_live "$tmp"
  { printf '%s\n' "$FX_LAST_PID"; cat "$FX_RUN_DIR/$tmp.start"; printf '%s\n' "$FX_RUN_ID"; } \
    > "$FLEET_PACE_ROOT/busy/$FX_RUN_ID"
  rm -f "$FX_RUN_DIR/$tmp.pid" "$FX_RUN_DIR/$tmp.start"
}

fx_waiting_live() {
  # fx_waiting_live <key> <refreshed-age-sec> — an account waiter whose holder is
  # alive. A small age is a fresh waiter; a large one is a holder that stopped
  # refreshing its record.
  local tmp="fx-wait" fp
  fx_stage_live "$tmp"
  fp=$(cat "$FX_RUN_DIR/$tmp.start")
  rm -f "$FX_RUN_DIR/$tmp.pid" "$FX_RUN_DIR/$tmp.start"
  printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:%s#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
    "$FX_LAST_PID" "$fp" "$1" "$(( $(date -u +%s) - $2 ))" > "$FX_RUN_DIR/$1.waiting"
}

fx_stage_dead() {
  # fx_stage_dead <segment> — a pid file whose process has exited.
  #
  # The pid is taken from a process this shell reaped, so it is guaranteed to
  # have existed and guaranteed not to be running. That is stricter than
  # inventing a large number, which could collide with something real.
  local seg="$1" pid
  true &
  pid=$!
  wait "$pid" 2>/dev/null || true
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  printf '%s' "픽스처 — 죽은 스테이지" > "$FX_RUN_DIR/$seg.start"
}

fx_stage_reused() {
  # fx_stage_reused <segment> — a LIVE pid whose recorded fingerprint does not
  # match. This is the case `kill -0` alone gets wrong, and the one that made a
  # run unable to terminate: condition 7 has no resolving verb.
  local seg="$1" pid
  wait_holder &
  pid=$!
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  printf '%s' "Mon Jan  1 00:00:00 2001" > "$FX_RUN_DIR/$seg.start"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

# HOW THE DRIVER'S SHAPE DIFFERS. The driver writes a `<stage>.pgid` on top of
# the `<name>.start` both spawns leave, and job control makes that group equal
# to the pid. So the difference is not "no start time" but "one more handle,
# and it is derived from the pid". The two fixtures below omit the start time
# on purpose: that is the shape of a run directory a driver laid down before it
# recorded fingerprints, which is what the `.pgid` compare is a fallback for.
# Neither reproduces production's relationship — one inherits this suite's group
# and the other pins 1, both INDEPENDENT of the pid — so for that shape see
# `fx_stage_driver_reused_leader`.

fx_stage_driver_live() {
  # fx_stage_driver_live <segment> — a running stage in the DRIVER's shape: a
  # `.pgid` holding the pid's real process group, and no `.start`.
  #
  # The group is read back from the process rather than assumed, for the same
  # reason the driver reads it back: a background job's group is the caller's
  # unless job control gave it its own, so a written-in assumption would make
  # this fixture pass against a predicate that compares nothing.
  local seg="$1" pid
  wait_holder &
  pid=$!
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' > "$FX_RUN_DIR/$seg.pgid"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

fx_stage_driver_reused() {
  # fx_stage_driver_reused <segment> — a LIVE pid in the driver's shape whose
  # recorded process group does not match. Group 1 is init's, and nothing this
  # fixture starts can be in it, so the mismatch is guaranteed rather than
  # merely likely.
  local seg="$1" pid
  wait_holder &
  pid=$!
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  printf '%s\n' "1" > "$FX_RUN_DIR/$seg.pgid"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

fx_stage_unverifiable() {
  # fx_stage_unverifiable <segment> — a LIVE pid whose sibling carries no
  # identity: a zero-byte `.start`, and no `.pgid` at all.
  #
  # Reachable, not contrived. The gate creates the file by redirection before
  # `ps` writes into it, so a stage observed inside that window has the sibling
  # the glob filter demands and nothing to compare against.
  local seg="$1" pid
  wait_holder &
  pid=$!
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  : > "$FX_RUN_DIR/$seg.start"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

fx_stage_driver_reused_leader() {
  # fx_stage_driver_reused_leader <segment> — the shape the driver actually
  # writes, for a REUSED pid: a live pid that leads its own process group, so
  # the recorded group matches on a pure string compare, beside a start-time
  # fingerprint that does not.
  #
  # Job control is scoped to the single spawn because that is what makes
  # `pgid == pid`, and `pgid == pid` is the whole point: the other driver-shaped
  # fixtures keep the group INDEPENDENT of the pid — one inherits this suite's
  # group, the other pins 1 — and independent data proves only that a comparison
  # happens. Production's value is derived from the pid, so only this shape can
  # show the comparison losing its discriminating power.
  #
  # It must be restored immediately: a section-wide setting would give every
  # later fixture its own group and take it out of the driver's group reclaim,
  # and the suite itself normally runs AS a driver-spawned stage. The child's
  # group is fixed at fork, so restoring does not move it. `FX_PIDS` still
  # carries the pid — a group of its own is exactly what a group kill misses.
  local seg="$1" pid
  set -m
  wait_holder &
  pid=$!
  set +m
  printf '%s' "$pid" > "$FX_RUN_DIR/$seg.pid"
  ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' > "$FX_RUN_DIR/$seg.pgid"
  printf '%s' "Mon Jan  1 00:00:00 2001" > "$FX_RUN_DIR/$seg.start"
  FX_LAST_PID="$pid"
  FX_PIDS="${FX_PIDS:-}$pid "
  export FX_LAST_PID FX_PIDS
}

fx_reap() {
  # fx_reap — kill every process a fixture started. Call from the suite's trap;
  # a holder left behind lingers until it next sees the suite's shell gone.
  local pid
  for pid in ${FX_PIDS:-}; do
    kill "$pid" 2>/dev/null || true
  done
  FX_PIDS=""
}

# --------------------------------------------------------------------------
# Clocks, handles and the session index — what a status line reads
# --------------------------------------------------------------------------

fx_age_file() {
  # fx_age_file <path> <seconds-ago> — move a file's mtime into the past.
  #
  # `perl`, and not `touch -t`, because computing the stamp `touch` wants means
  # formatting an epoch — and that is the one operation where the two date
  # implementations take incompatible flags. `utime` takes the number directly.
  perl -e 'my ($f, $s) = @ARGV; my $t = time() - $s; utime $t, $t, $f or die "utime: $!";' \
    "$1" "$2"
}

fx_ledger_path() {
  # fx_ledger_path — the pointer the gate leaves so a reader outside the driver
  # can find the ledger. Its location is derived from the manifest, which
  # nothing but the gate knows, so without this file the status line can reach
  # the run directory and still not read a single row.
  printf '%s\n' "$FX_LEDGER" > "$FX_RUN_DIR/ledger-path"
}

fx_session_index() {
  # fx_session_index <session-id> <run-id>... — the forward index, in the
  # gate's own shape: one run id per line, appended, deduped. It is a LIST
  # because one session holds several runs across a night, and the tie-break the
  # status line applies only means anything over a list.
  local sid="$1"; shift
  local dir="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session"
  mkdir -p "$dir"
  local rid
  for rid in "$@"; do
    grep -qxF "$rid" "$dir/$sid" 2>/dev/null || printf '%s\n' "$rid" >> "$dir/$sid"
  done
}

fx_heartbeat() {
  # fx_heartbeat <heartbeat-age-sec> <growth-age-sec> — the watcher's heartbeat,
  # in slice B's field order.
  #
  # THE TWO AGES ARE INDEPENDENT ON PURPOSE. The file's own mtime says whether
  # the WATCHER is alive; the `마지막성장` field says when the LEDGER last moved.
  # A healthy watcher beating every minute over a ledger that has not grown in
  # an hour is the exact shape the stall mark exists to catch, and a fixture
  # that tied the two together could not produce it.
  local hb_age="$1" grew_age="$2" grew
  grew=$(( $(date -u +%s) - grew_age ))
  printf '%s 원장 %s초 전 갱신 · 스테이지 0개 · 대기 승인 0건 · 비종단 세그먼트 1개 · 원장크기=1 · 마지막성장=%s\n' \
    "픽스처" "$grew_age" "$grew" > "$FX_RUN_DIR/watch.heartbeat"
  [ "$hb_age" -eq 0 ] || fx_age_file "$FX_RUN_DIR/watch.heartbeat" "$hb_age"
}

fx_watch_pid() {
  # fx_watch_pid <live|dead> — the watcher's own pid handle. Without it "has not
  # come up yet" and "died" are the same observation.
  local kind="$1" pid
  if [ "$kind" = "live" ]; then
    wait_holder &
    pid=$!
    FX_PIDS="${FX_PIDS:-}$pid "
    export FX_PIDS
  else
    true &
    pid=$!
    wait "$pid" 2>/dev/null || true
  fi
  printf '%s\n' "$pid" > "$FX_RUN_DIR/watch.pid"
}

fx_done() {
  # fx_done — the `done` file, with the ISO stamp the propose-done path writes.
  # It is a SHORTCUT for the terminal predicate, not its definition: measured
  # 2026-09-07, 99 of 202 observed run directories had one.
  printf '%s\n' "종단 — 픽스처" > "$FX_RUN_DIR/done"
}

fx_stage_meta() {
  # fx_stage_meta <segment> <kind> <attempt> — the kind and attempt records the
  # gate leaves beside a stage it launched, under the names it writes them:
  # `<seg>.kind` and `<seg>.attempt`. The driver writes neither, so a fixture of
  # a driver stage leaves this out. An empty <kind> writes an empty `.kind`,
  # which is a shape the gate can leave too.
  printf '%s\n' "$2" > "$FX_RUN_DIR/$1.kind"
  printf '%s\n' "$3" > "$FX_RUN_DIR/$1.attempt"
}

fx_manifest_target() {
  # fx_manifest_target [<alias> <절단점>]... — the run manifest beside the
  # ledger, `<rid>.plan.md`, carrying one `target` row per pair in the shape
  # the kickoff writes and the gate reads with `target_field`, plus the run's
  # highest cutpoint, which is the last pair's. With no pair it still writes the
  # file, with no `target` row in it.
  local f last=""
  f="$(dirname "$FX_LEDGER")/$FX_RUN_ID.plan.md"
  {
    printf '# 파이프라인 런 매니페스트 — %s\n\n## 대상\n' "$FX_RUN_ID"
    while [ "$#" -ge 2 ]; do
      printf -- '- `target` | 별칭=%s | 베이스 브랜치=master | 홈=예 | 절단점=%s | 말단 행위 상한=없음\n' "$1" "$2"
      last="$2"; shift 2
    done
    printf '\n## 인가\n'
    [ -z "$last" ] || printf '**런 최대 절단점**: %s\n' "$last"
  } > "$f"
}

# --------------------------------------------------------------------------
# Isolation guards — enforcement, not convention
# --------------------------------------------------------------------------
#
# THESE TWO ARE AN EXCEPTION TO THIS FILE'S HABIT, DELIBERATELY. Everything
# above swallows failure (`2>/dev/null || true`) so that the assertion, not the
# fixture, reports what went wrong. These exit instead, because the suites that
# call them drive code that DELETES directories and isolation is not a failure
# that can be swallowed.
#
# Every suite exports `XDG_STATE_HOME` under a `mktemp -d`, but that is a habit
# and not a mechanism, and the `${XDG_STATE_HOME:-$HOME/.local/state}` fallback
# is spelled identically in `statusline.sh`, `gate.sh` and `run.sh`. A real
# `~/.local/state/cc-cmds/run/R1` on this host is what the habit breaking once
# looks like; under a reaper, the same slip removes a run directory a person was
# using.

fx_path_under() {
  # fx_path_under <path> <ancestor> — 0 when <path> IS <ancestor> or sits below
  # it. Both operands are compared as plain strings; resolving them is the
  # caller's job, because only the caller knows which of them must exist.
  case "$1" in
    "$2") return 0 ;;
    "$2"/*) return 0 ;;
    *) return 1 ;;
  esac
}

fx_require_isolated_state() {
  # fx_require_isolated_state — refuse to continue unless `XDG_STATE_HOME` is
  # set, is neither the real user state directory nor anything under it, and
  # sits under the scratch `TMPDIR`. Call it once ahead of any path that can
  # delete.
  local sh_p tmp_p home_p
  if [ -z "${XDG_STATE_HOME:-}" ]; then
    printf 'fx_require_isolated_state: XDG_STATE_HOME 이 설정되지 않았습니다\n' >&2
    exit 1
  fi
  mkdir -p "$XDG_STATE_HOME" 2>/dev/null || true
  sh_p=$(cd "$XDG_STATE_HOME" 2>/dev/null && pwd -P) || sh_p=""
  if [ -z "$sh_p" ]; then
    printf 'fx_require_isolated_state: XDG_STATE_HOME 을 해소할 수 없습니다 — %s\n' \
      "$XDG_STATE_HOME" >&2
    exit 1
  fi
  # The real one is resolved the same way so that a symlinked `$HOME` cannot make
  # the two spellings look unrelated.
  home_p=$(cd "$HOME/.local/state" 2>/dev/null && pwd -P) || home_p=""
  if [ -n "$home_p" ] && fx_path_under "$sh_p" "$home_p"; then
    printf 'fx_require_isolated_state: XDG_STATE_HOME 이 실사용자 상태 디렉터리 아래입니다 — %s\n' \
      "$sh_p" >&2
    exit 1
  fi
  tmp_p=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tmp_p=""
  if [ -z "$tmp_p" ] || ! fx_path_under "$sh_p" "$tmp_p"; then
    printf 'fx_require_isolated_state: XDG_STATE_HOME 이 스크래치 TMPDIR 아래가 아닙니다 — %s (TMPDIR=%s)\n' \
      "$sh_p" "${TMPDIR:-/tmp}" >&2
    exit 1
  fi
  return 0
}

fx_assert_scratch_path() {
  # fx_assert_scratch_path <path> — refuse a path outside the calling suite's own
  # scratch root. This catches what the environment-level check cannot see: a
  # correct `XDG_STATE_HOME` paired with a wrong path variable.
  #
  # `FX_SCRATCH_ROOT` is the contract — the suite sets it to its own `$WORK`,
  # because this file has no way to know it. AN UNSET ROOT IS A REFUSAL AND NOT A
  # PASS: treating it as a pass would erase the only thing this function does.
  #
  # The path itself need not exist — it is asserted before a directory is created
  # and again after it is deleted — so it is the PARENT that gets resolved.
  local p_dir p root
  if [ -z "${FX_SCRATCH_ROOT:-}" ]; then
    printf 'fx_assert_scratch_path: FX_SCRATCH_ROOT 이 설정되지 않았습니다 — 스위트가 자기 스크래치 루트를 선언해야 합니다\n' >&2
    exit 1
  fi
  if [ -z "${1:-}" ]; then
    printf 'fx_assert_scratch_path: 경로 인자가 없습니다\n' >&2
    exit 1
  fi
  root=$(cd "$FX_SCRATCH_ROOT" 2>/dev/null && pwd -P) || root=""
  if [ -z "$root" ]; then
    printf 'fx_assert_scratch_path: FX_SCRATCH_ROOT 을 해소할 수 없습니다 — %s\n' \
      "$FX_SCRATCH_ROOT" >&2
    exit 1
  fi
  p_dir=$(cd "$(dirname "$1")" 2>/dev/null && pwd -P) || p_dir=""
  if [ -z "$p_dir" ]; then
    printf 'fx_assert_scratch_path: 경로의 상위 디렉터리를 해소할 수 없습니다 — %s\n' "$1" >&2
    exit 1
  fi
  p="$p_dir/$(basename "$1")"
  if ! fx_path_under "$p" "$root"; then
    printf 'fx_assert_scratch_path: 스크래치 루트 밖의 경로입니다 — %s (루트 %s)\n' \
      "$p" "$root" >&2
    exit 1
  fi
  return 0
}

fx_statusline_stdin() {
  # fx_statusline_stdin <session-id> [cwd] — the one-line JSON the harness feeds
  # a status line command, carrying the five fields it documents.
  local sid="$1" cwd="${2:-$PWD}"
  printf '{"session_id":"%s","transcript_path":"/dev/null","cwd":"%s","workspace":{"current_dir":"%s","project_dir":"%s"},"model":{"id":"fixture","display_name":"fixture"}}' \
    "$sid" "$cwd" "$cwd" "$cwd"
}
