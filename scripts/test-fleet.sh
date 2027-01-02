#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test the pacing actor: `fleet.sh sensor`, `fleet.sh dispatch <id>` and
# `fleet.sh agent install|uninstall|status`.
#
# Everything the actor touches on a real host is stubbed on PATH, by env, or by
# the three directory seams HOME / XDG_CONFIG_HOME / XDG_STATE_HOME: `launchctl`
# and `plutil` are scripts under $WORK/bin, the lane probe is a script that
# prints a file and exits with a chosen code, the cc-lane inventory and usage
# file are written under the seams, the seat homes are `$WORK/home/.claude-<id>`,
# and `gate.sh` / `watch.sh` / `run.sh` are stubs beside a COPY of fleet.sh —
# the actor resolves its siblings from its own directory, so the copy is what
# lets the dispatch path run end to end without a driver. The router
# (`route.sh`) and the liveness predicates (`liveness.sh`) are copied for real:
# the fleet's eligibility and window judgement are the router's functions, and
# a stub would test the stub. `FLEET_NOW_EPOCH` fixes the clock so every usage
# row and every backlog timestamp is written relative to one instant.
#
# What is asserted, and why each is its own check:
#   sourcing                  — without route.sh nothing starts and the exit is
#                               non-zero
#   heartbeat before ladder   — a failing tick still leaves a fresh heartbeat
#   atomic publish, tick_seq  — no temp file survives, and the sequence climbs
#   record fields, exhaustive — state.json, seats[] and verdict-history carry
#                               exactly the documented keys
#   two token sets, unmixed   — a verdict never appears where a reason goes
#   seats and labels          — every inventory account is a seat; eligibility
#                               and its first reason, one per cause
#   allocation fields         — carried for a confirmed usage row, eligible or
#                               not; null for a mismatch and when the file is bad
#   capacity                  — one allowance per eligible group
#   burn scan                 — per home, eligible sum vs scanned sample, a
#                               truncated home, a v1 cache ignored
#   census join               — trailing `/`, placeholder rows, short rows
#   host block                — the stubbed `sysctl` reading, saturation with
#                               hysteresis, a stale previous state, unread and
#                               off, the host reasons `host` and `brake-host`
#   dispatch: id and eligibility, the sensor's brake and burn that refuse
#             nothing, lane occupancy and a failed probe that refuse nothing,
#             the window over its ceiling with its six-column refusal row, the
#             window input stage by stage, run markers, three heads started from
#             three lanes at once, lane mismatch, parks, launch shape, the claim
#             race
#   admission: no number of live runs refuses one, the two reasons a launch
#             waits for (critical memory pressure, no usable account), each
#             reading that cannot be taken, the runs a census and the admissions
#             count together, the order of the queue, the switch, the
#             dispatcher's mark, the answers and exit codes of `admit`, a slow
#             census that holds nobody up, the log's rotation
#   queue: a person's record from dispatch to done, its failures, a launcher
#             that died, an old copy, a host that cannot detach, and the
#             launcher outliving the job's process group
#   agent: label set from the inventory, refused installs (violation, empty
#          set, orphan, half-installed, running), uninstall over the universe,
#          status with eligibility, orphans and live markers
#   master: the reading per (repository, base) — 진행 중 opens nothing, a
#           settled 빨강 opens one event whose id is the digest of its first
#           commit and signatures, 판정 불가 keeps the previous reading, a
#           settled 초록 resolves; logs read once per failure set; the skip;
#           one repair record per event; the repair state recomputed from the
#           record; the switch; a sticky render failure; the fix-PR hold and
#           its 7200 s; master.lock live, stale and dead
#   what a check starts: the watched pairs against a reader that starts
#           processes for each record, no program more for more records, run
#           directories or check runs, one read of the remote and how its end is
#           learned, the credential read once a round, and an observer child that
#           starts one `sleep` between two checks and ends with its job
#   repair admission: its own seat, the repair-seat, window,
#           memory-pressure and switch refusals, an unrecognized record parked, the
#           observer child's launch while the lane's run goes on, one run under
#           a claim race, and the reading kept fresh
#   launch directory: a backlog and a repair run dispatched in `/` pass the real
#           driver's manifest check, which refuses `/` itself
#   failed start: a run that started no shift gets its `done`, its exit code in
#           the record and a reason of its own; a run with an end of its own, a
#           ledger row, exit 0 or a signal keeps the reason every end has
#   source greps              — one detach call, no notifier, one watcher line,
#                               one run.sh / repair-run / master-watch launch,
#                               no write credential, none of the removed seat names
#
# Usage: bash scripts/test-fleet.sh

set -uo pipefail

# One block sources the real gate for the account-failover probe, so this suite
# is a gate-family suite: the pipeline's variables must not reach it, and the
# gate's notification channel and dashboard server stay off.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
# The stubs below source the same file from their own shells.
TEST_WAIT_FIXTURE="$repo_root/scripts/wait-fixture.sh"
export TEST_WAIT_FIXTURE

# Without a directory the suite stops here: `cd ""` stays where it is, and the
# trap below would then remove the directory the suite was started from.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-fleet-test.XXXXXX") || exit 1
# Spelled as fleet.sh spells its own directory: a TMPDIR that ends in `/` leaves
# a double one, and no process would then be found by this path.
WORK=$(cd "$WORK" && pwd)
BG_PIDS=""
# An observer child whose launcher ended pauses for up to a whole period more, so
# this suite's own are ended by the path they were started from.
trap 'for p in $BG_PIDS; do kill "$p" 2>/dev/null; done; pkill -f "$WORK/[a-z]*/fleet.sh master-watch" 2>/dev/null; rm -rf "$WORK"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
count_lines() { local n; n=$(grep -c '' "$1" 2>/dev/null || true); printf '%s' "${n:-0}"; }

# ---------------------------------------------------------------------------
# The fixture: a copy of fleet.sh with the real router and liveness beside it,
# stub siblings, stub tools, and seats under one fixture HOME.
# ---------------------------------------------------------------------------
FX="$WORK/orch"; mkdir -p "$FX" "$WORK/bin" "$WORK/xdg" "$WORK/cfg" "$WORK/agents"
cp "$ORCH/fleet.sh" "$ORCH/fleet-agent.plist.in" "$ORCH/route.sh" "$ORCH/liveness.sh" \
   "$ORCH/fleet-census.sh" "$ORCH/detach.sh" "$FX/"
mkdir -p "$WORK/.claude-plugin"; cp "$ORCH/../.claude-plugin/plugin.json" "$WORK/.claude-plugin/"
FLEET="$FX/fleet.sh"
# The census the admission judgment reads: the header line and the rows of
# $TEST_CENSUS, so no scenario counts this host's real runs. TEST_CENSUS_RC
# makes it fail, and with TEST_CENSUS_HOLD set it sleeps until that file exists.
cat > "$WORK/bin/census.sh" <<'EOF'
#!/usr/bin/env bash
now=""
while [ $# -gt 0 ]; do case "$1" in --now) now="$2"; shift ;; esac; shift; done
printf 'census %s\n' "$now" >> "$TEST_LOG_DIR/census.log"
if [ -n "${TEST_CENSUS_HOLD:-}" ]; then
  while [ ! -e "$TEST_CENSUS_HOLD" ] && kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 0.1; done
fi
[ "${TEST_CENSUS_RC:-0}" = 0 ] || exit "$TEST_CENSUS_RC"
printf 'cc-fleet-census v1\t%s\n' "$now"
[ ! -r "${TEST_CENSUS:-/nonexistent}" ] || cat "$TEST_CENSUS"
EOF

# With TEST_GATE_RM_WT set the snapshot removes that worktree, so the launcher
# that called it can no longer move there.
cat > "$FX/gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'gate %s CLAUDE_CONFIG_DIR=%s\n' "$*" "${CLAUDE_CONFIG_DIR:-}" >> "$TEST_LOG_DIR/gate.log"
printf 'gate %s|%s|%s\n' "${CC_RUN_LAUNCH_RUN_ID:-}" "${CC_RUN_LAUNCH_AUTHORIZED_AT:-}" "${CC_RUN_LAUNCH_CLASS:-}" >> "$TEST_LOG_DIR/launch.log"
printf 'gate %s %s\n' "${CC_RUN_LAUNCH_RUN_ID:-}" "$(pwd -P)" >> "$TEST_LOG_DIR/cwd.log"
[ -z "${TEST_GATE_RM_WT:-}" ] || rm -rf "$TEST_GATE_RM_WT"
exit 0
EOF
cat > "$FX/watch.sh" <<'EOF'
#!/usr/bin/env bash
printf 'watch %s\n' "$*" >> "$TEST_LOG_DIR/watch.log"
exit 0
EOF
cat > "$FX/checks.sh" <<'EOF'
#!/usr/bin/env bash
printf 'checks %s\n' "$*" >> "$TEST_LOG_DIR/checks.log"
exit 0
EOF
cat > "$FX/run.sh" <<'EOF'
#!/usr/bin/env bash
printf 'run %s CLAUDE_CONFIG_DIR=%s\n' "$*" "${CLAUDE_CONFIG_DIR:-}" >> "$TEST_LOG_DIR/run.log"
printf 'run %s|%s|%s\n' "${CC_RUN_LAUNCH_RUN_ID:-}" "${CC_RUN_LAUNCH_AUTHORIZED_AT:-}" "${CC_RUN_LAUNCH_CLASS:-}" >> "$TEST_LOG_DIR/launch.log"
printf 'run %s|%s|%s\n' "${CC_OBSERVER_PID:-}" "${CLAUDE_CODE_SESSION_ID:-}" "${TMUX_PANE:-}" >> "$TEST_LOG_DIR/session.log"
printf 'run %s %s\n' "${CC_RUN_LAUNCH_RUN_ID:-}" "$(pwd -P)" >> "$TEST_LOG_DIR/cwd.log"
# The run markers as they stand while the driver is going, one line per marker:
# its name, whether its first two lines name a live process, then lines 3 to 5.
# The dispatch job drops its own marker and ends while this loop runs, so a
# marker is read once, and one that is gone by the time its holder reads as dead
# is not a marker of the running driver. A dead one still on disk is `no`.
for f in "$FLEET_PACE_ROOT/busy"/*; do
  [ -f "$f" ] || continue
  body=$(cat "$f" 2>/dev/null) || [ -e "$f" ] || continue
  { IFS= read -r m1; IFS= read -r m2; } <<MARK
$body
MARK
  live=no
  if ( . "$(dirname "$0")/liveness.sh"; TZ=UTC0 cc_holder_is_live "$m1" "$m2" ); then live=yes; fi
  [ "$live" = yes ] || [ -e "$f" ] || continue
  printf '%s %s %s\n' "${f##*/}" "$live" "$(printf '%s\n' "$body" | tail -n +3 | tr '\n' ' ')" >> "$TEST_LOG_DIR/marks.log"
done
# Whether the run directory carried `host-started` when the driver was called.
rid=$(sed -n 's/.*run-id=\([^;]*\);.*/\1/p' "${2:-/nonexistent}" 2>/dev/null | sed -n '1p')
if [ -n "$rid" ]; then
  if [ -e "$XDG_STATE_HOME/cc-cmds/run/$rid/host-started" ]; then hs=yes; else hs=no; fi
  printf 'host-started %s %s\n' "$rid" "$hs" >> "$TEST_LOG_DIR/hs.log"
fi
# A slow driver keeps the dispatch job — and its run marker — alive. A repair
# run (its manifest is an `rr-` one) sleeps TEST_REPAIR_RUN_SLEEP instead, so it
# can outlive the lane's own run. With TEST_RUN_HOLD set a lane run lasts until
# the test creates that file (or the test shell is gone), so a test that samples
# while the run goes on ends the run when it has seen what it waits for.
case "$*" in
  */rr-*) [ -z "${TEST_REPAIR_RUN_SLEEP:-}" ] || sleep "$TEST_REPAIR_RUN_SLEEP" ;;
  *)      [ -z "${TEST_RUN_SLEEP:-}" ] || sleep "$TEST_RUN_SLEEP"
          if [ -n "${TEST_RUN_HOLD:-}" ]; then
            while [ ! -e "$TEST_RUN_HOLD" ] && kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 0.1; done
          fi ;;
esac
# With TEST_RUN_STEAL set the stub rewrites the dispatched record under the
# driver's feet, so the dispatcher's `done` flip finds no line to flip.
if [ -n "${TEST_RUN_STEAL:-}" ]; then
  sed 's/"dispatched"/"stolen"/' "$FLEET_PACE_ROOT/backlog.jsonl" > "$FLEET_PACE_ROOT/backlog.jsonl.new"
  mv -f "$FLEET_PACE_ROOT/backlog.jsonl.new" "$FLEET_PACE_ROOT/backlog.jsonl"
fi
# With TEST_RUN_REAL set to the caller of the real driver, the manifest goes
# through the real kickoff checks from the directory this stub was started in.
[ -z "${TEST_RUN_REAL:-}" ] || "$TEST_RUN_REAL" "${2:-}"
# TEST_RUN_DONE is the line the run leaves as its own `done`, and TEST_RUN_RC the
# exit code.
[ -z "${TEST_RUN_DONE:-}" ] || printf '%s\n' "$TEST_RUN_DONE" > "$XDG_STATE_HOME/cc-cmds/run/$rid/done"
exit "${TEST_RUN_RC:-0}"
EOF
# The caller of the real driver: `--preflight` of one manifest, from the current
# directory and in an environment of its own. Its standard error and exit code go
# to the logs real.log and real-rc.log.
cat > "$WORK/bin/real-preflight" <<EOF
#!/usr/bin/env bash
mkdir -p "$WORK/real-home" "$WORK/real-state"
rc=0
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$WORK/real-home" XDG_STATE_HOME="$WORK/real-state" \\
  CC_CMDS_ORCH_HOST_OS=Darwin /usr/bin/env bash "$ORCH/run.sh" --manifest "\$1" --preflight \\
  >/dev/null 2>>"\$TEST_LOG_DIR/real.log" || rc=\$?
printf '%s\\n' "\$rc" >> "\$TEST_LOG_DIR/real-rc.log"
EOF
# The signature extractor is copied for real, so a reading's signatures are the
# ones the gate's match act would compute. The fixture repository is not
# cc-cmds, so the generic adapter names each failed step: `<check>|<step>`.
cp "$ORCH/ci-signature.sh" "$FX/"
# The repair renderer stub: the manifest the real one renders, cut to what the
# fleet reads — the run id, the origin worktree, the target row, the `수리 사건`
# row and the `(해당 없음)` design digest — and the key=value lines it prints.
# With TEST_REPAIR_FAIL set it fails with that line.
cat > "$FX/repair.sh" <<'EOF'
#!/usr/bin/env bash
printf 'repair %s\n' "$*" >> "$TEST_LOG_DIR/repair.log"
if [ -n "${TEST_REPAIR_FAIL:-}" ]; then printf 'repair: %s\n' "$TEST_REPAIR_FAIL" >&2; exit 1; fi
s=""; b=""; e=""; w=""
while [ $# -gt 0 ]; do
  case "$1" in --slug) s="$2"; shift ;; --base) b="$2"; shift ;; --event) e="$2"; shift ;; --worktree) w="$2"; shift ;; esac
  shift
done
mkdir -p "$TEST_REPAIR_DIR"
m="$TEST_REPAIR_DIR/rr-$e.plan.md"
at=$(jq -rn --argjson e "$TEST_NOW" '$e | todate'); dl=$(jq -rn --argjson e "$TEST_NOW" '$e + 21600 | todate')
{
  printf '<!-- cc-run-manifest v1; run-id=rr-%s; owner-doc=docs/master-repair-%s.md; origin-worktree=%s; -->\n\n' "$e" "$e" "$w"
  printf '**설계 문서 전체 sha256**: (해당 없음)\n\n'
  printf -- '- `target` | 별칭=repo | 메인 워크트리=%s | 베이스 브랜치=%s | 원격 슬러그=%s\n' "$w" "$b" "$s"
  printf -- '- `수리 사건` | %s | %s | %s | fp\n' "$s" "$b" "$e"
} > "$m"
printf 'manifest=%s\ngrant=%s/g.md\nrun_id=rr-%s\nrendered_at=%s\ndeadline=%s\ndoc_sha256=(해당 없음)\n' "$m" "$TEST_REPAIR_DIR" "$e" "$at" "$dl"
EOF
# The remote, from files under $TEST_GH: the tip, `runs.<sha>` (the check runs
# as the reader's --jq prints them), `meta.<sha>` (one commit's author, subject,
# first parent and files, as the reader's --jq prints them; the tip answers a
# commit without one, and `meta.<sha>.down` fails it), `steps.<job>`,
# `log.<job>`, `pulls` and `compare.<sha>`. Every call is logged; a path no
# file answers fails, and so does every call while `$TEST_GH/down` exists.
cat > "$WORK/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_GH/calls"
[ ! -e "$TEST_GH/down" ] || exit 1
[ "${1:-}" = api ] || exit 1
shift
p=""; skip=""
for a in "$@"; do
  if [ -n "$skip" ]; then skip=""; continue; fi
  case "$a" in --jq) skip=1 ;; -*) ;; *) [ -n "$p" ] || p="$a" ;; esac
done
case "$p" in
  repos/*/commits/*/check-runs*) h=${p%/check-runs*}; f="$TEST_GH/runs.${h##*/}" ;;
  repos/*/commits/*)
    h=${p##*/}
    if [ -e "$TEST_GH/meta.$h.down" ]; then exit 1
    elif [ -e "$TEST_GH/meta.$h" ]; then f="$TEST_GH/meta.$h"
    else f="$TEST_GH/tip"; fi ;;
  repos/*/actions/jobs/*/logs) j=${p%/logs}; f="$TEST_GH/log.${j##*/}" ;;
  repos/*/actions/jobs/*) f="$TEST_GH/steps.${p##*/}" ;;
  repos/*/pulls*) f="$TEST_GH/pulls" ;;
  repos/*/compare/*) f="$TEST_GH/compare.${p##*...}" ;;
  *) exit 1 ;;
esac
[ -r "$f" ] || exit 1
cat "$f"
EOF
# The lane probe stub: prints $TEST_PROBE_OUT, sleeps $TEST_PROBE_SLEEP first,
# exits with $TEST_PROBE_RC.
cat > "$WORK/bin/lane-probe.sh" <<'EOF'
#!/usr/bin/env bash
[ -n "${TEST_PROBE_SLEEP:-}" ] && sleep "$TEST_PROBE_SLEEP"
[ -r "${TEST_PROBE_OUT:-/nonexistent}" ] && cat "$TEST_PROBE_OUT"
exit "${TEST_PROBE_RC:-0}"
EOF
cat > "$WORK/bin/plutil" <<'EOF'
#!/usr/bin/env bash
case "$1" in -lint) exit 0 ;; esac
exit 1
EOF
# launchctl stub: loaded labels live in $TEST_LAUNCHD_STATE, running ones in
# $TEST_LAUNCHD_RUNNING; every call is logged.
cat > "$WORK/bin/launchctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_LAUNCHD_LOG"
state="$TEST_LAUNCHD_STATE"; running="$TEST_LAUNCHD_RUNNING"
touch "$state" "$running"
case "$1" in
  print)
    label=${2##*/}
    grep -qxF "$label" "$state" || exit 113
    if grep -qxF "$label" "$running"; then printf 'state = running\n'; else printf 'state = waiting\n'; fi
    exit 0 ;;
  bootstrap)
    label=$(sed -n '/<key>Label<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$3")
    grep -qxF "$label" "$state" || printf '%s\n' "$label" >> "$state"
    exit 0 ;;
  bootout)
    label=${2##*/}
    grep -vxF "$label" "$state" > "$state.new" || true; mv "$state.new" "$state"
    exit 0 ;;
esac
exit 1
EOF
# sysctl stub: the host load the sensor reads. It prints $TEST_SYSCTL_OUT
# (default an unsaturated 18-core host) and exits $TEST_SYSCTL_RC, logging its
# arguments, so no scenario's verdict turns on the real host's load. The memory
# pressure level is a call of its own: $TEST_PRESSURE (default 1, normal) and
# $TEST_PRESSURE_RC.
cat > "$WORK/bin/sysctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_LOG_DIR/sysctl.log"
case "$*" in
  *kern.memorystatus_vm_pressure_level*)
    printf '%s\n' "${TEST_PRESSURE-1}"
    exit "${TEST_PRESSURE_RC:-0}" ;;
esac
printf '%s\n' "${TEST_SYSCTL_OUT-$(printf '{ 1.00 1.00 1.00 }\n18')}"
exit "${TEST_SYSCTL_RC:-0}"
EOF
chmod +x "$FX"/*.sh "$WORK/bin"/*

# The seats. `cc` is the interactive seat: disabled for unattended work and
# reserved, exactly as the inventory rule requires of a reserved account.
HOMEX="$WORK/home"
for i in cc u1 u2 u3; do mkdir -p "$HOMEX/.claude-$i/projects"; done
H_CC="$HOMEX/.claude-cc"; H1="$HOMEX/.claude-u1"; H2="$HOMEX/.claude-u2"; H3="$HOMEX/.claude-u3"
printf '{"oauthAccount":{"profileFetchedAt":"2026-09-19T00:00:00Z"}}\n' > "$H1/.claude.json"
INV="$WORK/cfg/cc-lane/accounts.json"
USAGE="$WORK/xdg/cc-lane/usage.json"
BORROW="$WORK/xdg/cc-lane/borrow.json"

NOW=$(date -u +%s)
iso() { jq -rn --argjson e "$1" '$e | todate'; }

export TEST_LOG_DIR="$WORK/logs"; mkdir -p "$TEST_LOG_DIR"
export TEST_LAUNCHD_LOG="$WORK/launchctl.log" TEST_LAUNCHD_STATE="$WORK/launchd.state" TEST_LAUNCHD_RUNNING="$WORK/launchd.running"
export TEST_PROBE_OUT="$WORK/probe.out" TEST_PROBE_RC=0 TEST_PROBE_SLEEP=""
: > "$WORK/probe.out"
export TEST_CENSUS="$WORK/census.rows"; : > "$TEST_CENSUS"
export TEST_GH="$WORK/gh" TEST_REPAIR_DIR="$WORK/repair" TEST_NOW="$NOW"
mkdir -p "$TEST_GH"

inv_write() {
  # inv_write [<jq-filter>] — cc (reserved), u1, u2 enabled; the filter edits it.
  mkdir -p "$(dirname "$INV")"
  jq -n --arg h "$HOMEX" '
    def a($id; $u; $r): {id: $id, config_dir: ($h + "/.claude-" + $id), unattended: $u, interactive_reserved: $r};
    {schema: "cc-lane-accounts v1",
     accounts: [a("cc"; "disabled"; true), a("u1"; "enabled"; false), a("u2"; "enabled"; false)]}'"${1:+ | $1}" > "$INV"
}
acct_add_u3() { printf '.accounts += [{id: "u3", config_dir: ($h + "/.claude-u3"), unattended: "enabled", interactive_reserved: false}]'; }
usage_write() {
  # usage_write [<jq-filter>] — a fresh tracker row per account, each its own
  # org: 5h at 10% resetting in 2h, 7d at 50% resetting in 24h.
  mkdir -p "$(dirname "$USAGE")"
  jq -n --argjson now "$NOW" --arg h "$HOMEX" '
    def win($u; $r): {utilization: $u, resets_at_epoch: ($now + $r), observed_at_epoch: ($now - 10), source: "tracker"};
    def acct($id): {id: $id, config_dir: ($h + "/.claude-" + $id), org_hash: ("org-" + $id), login: "ok", status: "ok",
                    windows: {five_hour: win(0.10; 7200), seven_day: win(0.50; 86400)}};
    {schema: "cc-lane-usage v1", written_at_epoch: ($now - 10), publish_interval_s: 60,
     accounts: [acct("cc"), acct("u1"), acct("u2")]}'"${1:+ | $1}" > "$USAGE"
}
usage_u3() { printf '.accounts += [.accounts[1] | .id = "u3" | .config_dir = ($h + "/.claude-u3") | .org_hash = "org-u3"]'; }
usage_gone() { rm -f "$USAGE"; }

fresh_pace() {
  # A new pace root per scenario: burn.cache, markers and the streak file must
  # not leak. The inventory and usage file go back to their defaults.
  PACE="$WORK/pace-$1"; rm -rf "$PACE"; mkdir -p "$PACE"
  inv_write; usage_write; rm -f "$BORROW"
  : > "$TEST_PROBE_OUT"; : > "$TEST_CENSUS"
}
watch_gone() {
  # watch_gone <launcher pid> — rc 0 when that ended launcher's observer child is
  # gone. The child looks at its launcher once a period, so its pause is cut
  # here; a round it is in the middle of runs to its end.
  local d="$PACE/master/watch.$1" c
  [ -d "$d" ] || return 0
  c=$(sed -n '1p' "$d/owner" 2>/dev/null || true)
  [ -z "$c" ] || pkill -P "$c" -x sleep 2>/dev/null || true
  return 1
}
fleet_settle() {
  # fleet_settle <dispatch stderr file> — wait until every launcher that
  # dispatch detached has ended, and print each one's log to standard error. A
  # launcher's observer child may have started a repair run of its own, whose
  # launch line is in that child's log; it is followed the same way.
  local line pid log sub
  { grep '실행기 pid ' "$1" || true; } > "$1.launch"
  while IFS= read -r line; do
    pid=${line##*실행기 pid }; pid=${pid%% *}
    log=${line##*로그 }
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    wait_until _wait_fixture_gone "$pid" || true
    if [ -r "$log" ]; then cat "$log" >&2; : > "$log"; fi
    wait_until watch_gone "$pid" || true
    sub="$PACE/master/repair-run.$pid.log"
    if [ -s "$sub" ]; then cat "$sub" >&2; fleet_settle "$sub"; fi
  done < "$1.launch"
  rm -f "$1.launch"
}
fleet() {
  # fleet <args...> — `fleet_bare`, except that a dispatch returns only after the
  # runs it detached have ended, with their logs on its standard error, so a
  # scenario reads the settled files. FLEET_NO_SETTLE=1 returns at once. The
  # exit code is the dispatch job's own.
  if [ "${1:-}" != dispatch ] || [ -n "${FLEET_NO_SETTLE:-}" ]; then fleet_bare "$@"; return $?; fi
  local err rc=0
  err=$(mktemp "$WORK/dispatch.XXXXXX")
  fleet_bare "$@" 2>"$err" || rc=$?
  cat "$err" >&2
  fleet_settle "$err"; rm -f "$err"
  return "$rc"
}
fleet_bare() {
  # fleet_bare <args...> — the actor under the fixture's environment. The remote
  # is always the stub; FLEET_NOW_PIN set and empty runs on the real clock.
  FLEET_PACE_ROOT="$PACE" FLEET_CENSUS="$WORK/bin/census.sh" FLEET_PLUTIL="$WORK/bin/plutil" FLEET_LAUNCHCTL="$WORK/bin/launchctl" \
  FLEET_LAUNCH_AGENTS_DIR="$WORK/agents" FLEET_LANE_PROBE="$WORK/bin/lane-probe.sh" FLEET_NOW_EPOCH="${FLEET_NOW_PIN-$NOW}" \
  FLEET_GH="$WORK/bin/gh" FLEET_SYSCTL="$WORK/bin/sysctl" \
  HOME="$HOMEX" XDG_CONFIG_HOME="$WORK/cfg" XDG_STATE_HOME="$WORK/xdg" \
  "${FLEET_BASH[@]}" "${FLEET_UNDER_TEST:-$FLEET}" "$@"
}
# What runs the actor; a scenario puts it in a process group of its own.
FLEET_BASH=(bash)
burn_heavy() {
  # burn_heavy [<home>] [<output-tokens>] — one transcript under <home> ten
  # minutes ago. The default 5M output tokens: 25 Mwt x 0.104 / 4 = 0.65 %p/h,
  # above one seat's 100/168 = 0.595 cap.
  local h="${1:-$H1}" n="${2:-5000000}" t; t=$(iso $(( NOW - 600 )))
  mkdir -p "$h/projects/p"
  printf '{"timestamp":"%s","message":{"usage":{"input_tokens":0,"output_tokens":%s}}}\n' "$t" "$n" > "$h/projects/p/s.jsonl"
}
burn_none() { rm -rf "$H_CC/projects/p" "$H1/projects/p" "$H2/projects/p" "$H3/projects/p"; }
state_field() { jq -r "$1" "$PACE/state.json"; }
seat() { jq -r --arg i "$1" ".seats[] | select(.id == \$i) | $2" "$PACE/state.json"; }
fp_of() { { TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null || true; } | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//'; }

# ===========================================================================
# SOURCING
# ===========================================================================
fresh_pace src
NR="$WORK/orch-noroute"; mkdir -p "$NR"
cp "$FX/fleet.sh" "$FX/fleet-agent.plist.in" "$FX/liveness.sh" "$FX/fleet-census.sh" "$FX/detach.sh" "$FX/gate.sh" "$FX/watch.sh" "$FX/run.sh" "$NR/"
printf '%s\n' "$(jq -cn --arg m "$WORK/none.md" '{schema:"cc-pace-backlog v1",id:"n1",status:"pending",manifest_path:$m}')" > "$PACE/backlog.jsonl"
rm -f "$TEST_LOG_DIR"/*.log
FLEET_UNDER_TEST="$NR/fleet.sh" fleet dispatch u1 >/dev/null 2>"$WORK/noroute.err"; rc=$?
[ "$rc" != "0" ] && ok "route.sh 가 없는 설치본의 dispatch 는 0 이 아닌 코드로 끝난다" || bad "route.sh 가 없는 설치본" "rc=$rc"
check "그리고 아무것도 띄우지 않는다" "$(count_lines "$TEST_LOG_DIR/run.log")" "0"
check "레코드는 그대로다" "$(jq -r .status "$PACE/backlog.jsonl")" "pending"

# ===========================================================================
# SENSOR
# ===========================================================================

# --- heartbeat before the ladder --------------------------------------------
fresh_pace hb
usage_gone; burn_none
mkdir -p "$PACE/verdict-history.jsonl"   # the history append fails; the tick fails after publishing
fleet sensor >/dev/null 2>&1; rc=$?
[ "$rc" != "0" ] && ok "실패하는 틱은 0이 아닌 코드로 끝난다" || bad "실패하는 틱은 0이 아닌 코드로 끝난다" "rc=$rc"
check "실패하는 틱에서도 하트비트는 먼저 쓰인다" "$(sed -n '1p' "$PACE/sensor.heartbeat" 2>/dev/null)" "$(iso "$NOW")"

# --- atomic publish and tick_seq --------------------------------------------
fresh_pace seq; usage_gone
fleet sensor >/dev/null 2>&1
check "첫 틱은 tick_seq 1 을 발행한다" "$(state_field .tick_seq)" "1"
fleet sensor >/dev/null 2>&1
check "둘째 틱은 tick_seq 2 로 단조 증가한다" "$(state_field .tick_seq)" "2"
check "발행 뒤 임시 파일이 남지 않는다" "$(find "$PACE" -name '.tmp.*' | wc -l | tr -d ' ')" "0"
check "state.json 은 스키마를 축자로 싣는다" "$(state_field .schema)" "cc-pace-state v1"
check "computed_at 은 고정한 시계와 같다" "$(state_field .computed_at)" "$(iso "$NOW")"

# --- record fields, exhaustive ------------------------------------------------
want_state='schema,tick_seq,computed_at,computed_at_epoch,tick_ms,tick_overrun,slept,tracker,burn_4h,burn_truncated,burn_per_stage_4h,live_4h_avg,fleet_capacity,candidates_empty,seats,reseat_candidates,lanes,lane_census,verdict,verdict_reason,host'
check "state.json 의 키 집합은 정확히 문서화된 21개다" "$(jq -r 'keys_unsorted | join(",")' "$PACE/state.json")" "$want_state"
check "host 블록의 키 집합은 정확히 열이다" "$(jq -r '.host | keys_unsorted | join(",")' "$PACE/state.json")" \
  "state,load1,load5,ncpu,ratio_permille,saturated,since_epoch,enter_permille,leave_permille,sampled_at_epoch"
check "seats[] 의 키 집합은 정확히 아홉이다" "$(jq -r '.seats[0] | keys_unsorted | join(",")' "$PACE/state.json")" "id,home,org,eligible,reason,allow,session_pct,ttr,burn_4h"
check "인벤토리의 모든 계정이 좌석이다 (예약 계정 포함, 인벤토리 순서)" "$(jq -r '[.seats[].id] | join(",")' "$PACE/state.json")" "cc,u1,u2"
check "좌석 home 은 인벤토리 config_dir 글자 그대로다" "$(seat u1 .home)" "$H1"
want_hist='schema,tick_seq,observed_at,verdict,prev_verdict,reason,seat_allowance,burn_4h,candidates_empty'
check "verdict-history 레코드의 키 집합은 정확히 아홉이다" "$(sed -n '1p' "$PACE/verdict-history.jsonl" | jq -r 'keys_unsorted | join(",")')" "$want_hist"
check "첫 레코드의 prev_verdict 는 null 이다" "$(sed -n '1p' "$PACE/verdict-history.jsonl" | jq -r '.prev_verdict')" "null"
check "판정이 같으면 둘째 틱은 레코드를 더하지 않는다" "$(count_lines "$PACE/verdict-history.jsonl")" "1"

# --- two token sets, never mixed ----------------------------------------------
tokens_ok() {
  jq -e '(.verdict | IN("가속","유지","제동")) and (.verdict_reason | IN("brake","host","brake-host","idle","lanes-below-target","default","tracker-skip","truncated"))' "$1" >/dev/null 2>&1
}
tokens_ok "$PACE/state.json" && ok "판정과 사유가 각자의 토큰 집합에서 온다" || bad "판정과 사유가 각자의 토큰 집합에서 온다" "$(jq -c '{verdict,verdict_reason}' "$PACE/state.json")"
printf '{"verdict":"idle","verdict_reason":"가속"}\n' > "$WORK/cross.json"
tokens_ok "$WORK/cross.json" && bad "교차 픽스처는 토큰 검사에 걸린다" "passed" || ok "교차 픽스처는 토큰 검사에 걸린다"
check "센서스가 없고 소모 기록이 없으면 유휴 판정은 가속(idle)이다" "$(state_field '.verdict + " " + .verdict_reason')" "가속 idle"
check "usage.json 부재는 tracker=unavailable 로 발행된다" "$(state_field .tracker)" "unavailable"
check "usage.json 부재면 할당 필드는 null 이다" "$(seat u1 '[.allow, .session_pct, .ttr] | map(tostring) | join(",")')" "null,null,null"

# --- schema mismatch is absence ----------------------------------------------
fresh_pace schema
printf '{"schema":"cc-pace-state v2","tick_seq":99,"verdict":"제동","computed_at_epoch":%s}\n' "$NOW" > "$PACE/state.json"
fleet sensor >/dev/null 2>&1
check "다른 스키마의 state.json 은 부재로 읽혀 tick_seq 가 1 부터 간다" "$(state_field .tick_seq)" "1"

# --- the tracker key from the file-level judgement --------------------------
fresh_pace trk
fleet sensor >/dev/null 2>&1
check "신선한 usage.json 은 tracker=ok" "$(state_field .tracker)" "ok"
usage_write '.written_at_epoch = ($now - 181)'
fleet sensor >/dev/null 2>&1
check "3 x 발행 간격을 넘긴 usage.json 은 unavailable" "$(state_field .tracker)" "unavailable"
check "tracker 가 ok 가 아니면 사다리 사유는 tracker-skip 이거나 가속이다" \
  "$(state_field '.verdict_reason | IN("tracker-skip","idle","lanes-below-target")')" "true"
usage_write '.publish_interval_s = 301'
fleet sensor >/dev/null 2>&1
check "발행 간격이 300 을 넘으면 parse-error" "$(state_field .tracker)" "parse-error"
printf '{not json\n' > "$USAGE"
fleet sensor >/dev/null 2>&1
check "파싱되지 않는 usage.json 은 parse-error" "$(state_field .tracker)" "parse-error"
usage_write '.schema = "cc-lane-usage v9"'
fleet sensor >/dev/null 2>&1
check "다른 스키마의 usage.json 은 parse-error" "$(state_field .tracker)" "parse-error"
usage_write '.written_at_epoch = ($now + 120)'
fleet sensor >/dev/null 2>&1
check "60초 넘게 미래인 발행 시각은 unavailable (낡음과 같은 쪽)" "$(state_field .tracker)" "unavailable"

# --- degraded publish: the probe past the budget ------------------------------
fresh_pace overrun
TEST_PROBE_SLEEP=7 fleet sensor >/dev/null 2>&1
check "예산을 넘긴 센서스는 tick_overrun=true 로 발행된다" "$(state_field .tick_overrun)" "true"
check "예산을 넘긴 틱은 lanes=unavailable 이고 나머지는 발행된다" "$(state_field '.lanes + " " + .schema')" "unavailable cc-pace-state v1"

# --- truncated: one record per streak -----------------------------------------
fresh_pace streak
TEST_PROBE_RC=3 fleet sensor >/dev/null 2>&1
TEST_PROBE_RC=3 fleet sensor >/dev/null 2>&1
check "열거 실패 두 틱까지는 truncated 레코드가 없다" "$(grep -c '"reason":"truncated"' "$PACE/verdict-history.jsonl" || true)" "0"
TEST_PROBE_RC=3 fleet sensor >/dev/null 2>&1
TEST_PROBE_RC=3 fleet sensor >/dev/null 2>&1
check "세 틱 연속 열거 실패는 truncated 레코드를 정확히 하나 남긴다" "$(grep -c '"reason":"truncated"' "$PACE/verdict-history.jsonl" || true)" "1"
check "probe exit 3 은 tick_overrun 이 아니다" "$(state_field .tick_overrun)" "false"
check "lanes-streak 파일은 시작 틱과 기록 여부를 든다" "$(cat "$PACE/lanes-streak")" "1 1"
TEST_PROBE_RC=0 fleet sensor >/dev/null 2>&1
[ ! -e "$PACE/lanes-streak" ] && ok "센서스가 돌아오면 streak 파일이 지워진다" || bad "센서스가 돌아오면 streak 파일이 지워진다" "still there"

# --- seats: eligibility and its first reason ---------------------------------
fresh_pace seats
mkdir -p "$HOMEX/.claude-gone"; rmdir "$HOMEX/.claude-gone"
inv_write '.accounts += [
  {id: "dr", config_dir: ($h + "/.claude-dr"), unattended: "draining", interactive_reserved: false},
  {id: "nod", config_dir: ($h + "/.claude-gone"), unattended: "enabled", interactive_reserved: false},
  {id: "grp", config_dir: ($h + "/.claude-grp"), unattended: "enabled", interactive_reserved: false},
  {id: "mis", config_dir: ($h + "/.claude-mis"), unattended: "enabled", interactive_reserved: false},
  {id: "lg", config_dir: ($h + "/.claude-lg"), unattended: "enabled", interactive_reserved: false},
  {id: "ex", config_dir: ($h + "/.claude-ex"), unattended: "enabled", interactive_reserved: false},
  {id: "bor", config_dir: ($h + "/.claude-bor"), unattended: "enabled", interactive_reserved: false},
  {id: "Up", config_dir: ($h + "/.claude-up"), unattended: "enabled", interactive_reserved: false}]'
for i in dr grp mis lg ex bor up; do mkdir -p "$HOMEX/.claude-$i"; done
usage_write '.accounts += [
  (.accounts[1] | .id = "grp" | .config_dir = ($h + "/.claude-grp") | .org_hash = "org-cc"),
  (.accounts[1] | .id = "mis" | .config_dir = ($h + "/.claude-elsewhere") | .org_hash = "org-mis"),
  (.accounts[1] | .id = "lg" | .config_dir = ($h + "/.claude-lg") | .org_hash = "org-lg" | .login = "expired"),
  (.accounts[1] | .id = "ex" | .config_dir = ($h + "/.claude-ex") | .org_hash = "org-ex" | .windows.seven_day.utilization = 1.0),
  (.accounts[1] | .id = "bor" | .config_dir = ($h + "/.claude-bor") | .org_hash = "org-bor")]'
mkdir -p "$(dirname "$BORROW")"
jq -n --arg h "$HOMEX" '{schema: "cc-lane-borrow v1", state: "borrowed", lane_config_dir: ($h + "/.claude-lane"),
                          donor: {id: "bor", config_dir: ($h + "/.claude-bor")}}' > "$BORROW"
fleet sensor >/dev/null 2>&1
check "적격 계정은 eligible=true, reason=null" "$(seat u1 '"\(.eligible) \(.reason)"')" "true null"
check "대화형 예약 계정은 not-labelled" "$(seat cc .reason)" "not-labelled"
check "id 형식이 틀린 계정은 not-labelled" "$(seat Up .reason)" "not-labelled"
check "draining 계정은 not-enabled" "$(seat dr .reason)" "not-enabled"
check "config_dir 이 없는 계정은 no-config-dir" "$(seat nod .reason)" "no-config-dir"
check "예약 계정과 같은 조직이면 group-reserved" "$(seat grp .reason)" "group-reserved"
check "사용량 행의 config_dir 이 다르면 mismatch" "$(seat mis .reason)" "mismatch"
check "로그인이 ok 가 아니면 login" "$(seat lg .reason)" "login"
check "차용 기증 계정은 borrowed" "$(seat bor .reason)" "borrowed"
check "창이 소진된 계정은 exhausted" "$(seat ex .reason)" "exhausted"
check "할당 필드는 부적격이어도 확인된 행이면 싣는다 (예약 계정)" "$(seat cc '.allow | . * 1000 | floor')" "595"
check "mismatch 좌석의 할당 필드는 null 이다" "$(seat mis '[.allow, .session_pct] | map(tostring) | join(",")')" "null,null"
check "login 좌석의 할당 필드는 null 이다" "$(seat lg '.allow | tostring')" "null"
check "조직은 usage.json 의 org_hash 다" "$(seat u1 .org)" "org-u1"
check "session_pct 는 5h 의 bp/100 이다" "$(seat u1 .session_pct)" "10"
check "좌석 허용치는 min(rem/ttr, 100/168) 이다" "$(seat u1 '.allow | . * 1000 | floor')" "595"
check "ttr 은 7d 리셋까지의 시간이다" "$(seat u1 .ttr)" "24"
rm -f "$BORROW"

# --- capacity: one allowance per eligible group -------------------------------
fresh_pace cap
fleet sensor >/dev/null 2>&1
check "조직이 다른 적격 계정 둘은 허용치 둘을 더한다" "$(state_field '.fleet_capacity | . * 1000 | floor')" "1190"
usage_write '.accounts[2].org_hash = "org-u1"'
fleet sensor >/dev/null 2>&1
check "같은 조직의 두 계정은 용량에 한 번만 더해진다" "$(state_field '.fleet_capacity | . * 1000 | floor')" "595"
usage_write '.accounts[2].windows.seven_day.resets_at_epoch = ($now - 5)'
fleet sensor >/dev/null 2>&1
check "주간 리셋이 지난 계정은 100/168 이고 ttr 은 null" "$(seat u2 '"\(.allow * 1000 | floor) \(.ttr)"')" "595 null"
usage_write '.written_at_epoch = ($now - 400)'
fleet sensor >/dev/null 2>&1
check "usage.json 이 낡으면 용량은 null 이다" "$(state_field .fleet_capacity)" "null"

# --- the ladder: brake on the eligible burn ----------------------------------
#   u1's week is 99% used with 24h left: allow = 1/24 = 0.0417 %p/h. One
#   transcript of 1M output tokens: 5 Mwt x 0.104 / 4 = 0.13 %p/h. A
#   candidate needs an allowance of at least the per-stage burn (0.13), which a
#   fresh account's 100/168 clears.
fresh_pace ladder
inv_write '.accounts[2].unattended = "draining"'
LADDER_USAGE='.accounts[1].windows.seven_day.utilization = 0.99'
usage_write "$LADDER_USAGE"
burn_heavy "$H1" 1000000
fleet sensor >/dev/null 2>&1
check "용량 < 소진이고 후보가 없으면 제동(brake)" "$(state_field '.verdict + " " + .verdict_reason')" "제동 brake"
check "후보 목록은 비어 있다" "$(state_field .candidates_empty)" "true"
check "seat_allowance 는 홈을 키로 하는 객체다" "$(sed -n '1p' "$PACE/verdict-history.jsonl" | jq -r --arg h "$H1" '.seat_allowance[$h] | . * 1000 | floor')" "41"
usage_write "$(usage_u3) | $LADDER_USAGE"
rm -f "$PACE/burn.cache"
fleet sensor >/dev/null 2>&1
check "인벤토리 밖 사용량 행은 재배치 후보다 — 후보가 있으면 유지" "$(state_field '.verdict + " " + (.candidates_empty | tostring)')" "유지 false"
burn_none
usage_write
rm -f "$PACE/burn.cache"
fleet sensor >/dev/null 2>&1
check "소진이 사라지면 판정이 바뀌고 이력이 는다" "$(count_lines "$PACE/verdict-history.jsonl")" "3"
check "둘째 레코드의 prev_verdict 는 직전 판정이다" "$(sed -n '2p' "$PACE/verdict-history.jsonl" | jq -r '.prev_verdict')" "제동"
check "seat-bindings 는 좌석당 한 레코드로 시작한다" "$(jq -r .home "$PACE/seat-bindings.jsonl" | sort -u | count_lines /dev/stdin)" "3"
check "seat-bindings 레코드는 정확히 아홉 필드다" "$(sed -n '1p' "$PACE/seat-bindings.jsonl" | jq -r 'keys_unsorted | join(",")')" "observed_at,prev_observed_at,login_at,home,org_prev,org,label,via_cc_swap,slept"
check "seat-bindings 의 label 은 인벤토리 id, org 는 org_hash 다" "$(jq -r --arg h "$H1" 'select(.home == $h) | "\(.label) \(.org) \(.login_at)"' "$PACE/seat-bindings.jsonl" | sed -n '1p')" "u1 org-u1 2026-09-19T00:00:00Z"
[ -s "$PACE/night-summary.md" ] && ok "야간 요약이 쓰인다" || bad "야간 요약이 쓰인다" "absent"
check "닫기 기록이 없으면 야간 요약이 그렇다고 적는다" "$(grep '자동 종결' "$PACE/night-summary.md" || true)" "- 자동 종결: 기록 없음"
# only 닫음 rows of the last 24h count: one exactly 24h old does, one a second
# older does not, and neither do the other results
{
  printf '# cc-fleet-close-log v1\n'
  printf '%s\tT\tRa\t닫음\t-\t-\n' "$(( NOW - 86401 ))"
  printf '%s\tT\tRb\t닫음\t-\t-\n' "$(( NOW - 86400 ))"
  printf '%s\tT\tRc\t닫지않음\t원장없음\t-\n' "$(( NOW - 3600 ))"
  printf '%s\tT\tRd\t실패\tdone없음\t닫음\n' "$(( NOW - 3600 ))"
  printf '%s\tT\tRe\t닫음\t-\t-\n' "$(( NOW - 3600 ))"
} > "$PACE/close-log.tsv"
rm -f "$PACE/night-summary.md"
fleet sensor >/dev/null 2>&1
check "야간 요약은 지난 24시간의 닫음만 센다" "$(grep '자동 종결' "$PACE/night-summary.md" || true)" "- 자동 종결: 지난 24시간 닫음 2건"
rm -f "$PACE/close-log.tsv"

# --- the host block: saturation with hysteresis --------------------------------
#   18 cores throughout: load1 36.00 is ratio 2000 (enter), 28.80 is 1600 and
#   32.40 is 1800 (inside the band), 26.98 is 1498 (below leave).
SAT=$(printf '{ 36.00 30.00 20.00 }\n18')
host_load() { printf '{ %s 1.00 1.00 }\n18' "$1"; }
fresh_pace host; burn_none
TEST_SYSCTL_OUT="$SAT" fleet sensor >/dev/null 2>&1
check "호스트: 센서는 sysctl 을 한 번, 두 이름으로 읽는다" "$(cat "$TEST_LOG_DIR/sysctl.log" 2>/dev/null | tail -1)" "-n vm.loadavg hw.ncpu"
check "호스트: 진입 문턱의 표본은 포화이고 판정은 제동(host)이다" "$(state_field '.verdict + " " + .verdict_reason')" "제동 host"
check "호스트: 블록은 판독값과 문턱을 싣는다" \
  "$(state_field '.host | "\(.state) \(.load1) \(.load5) \(.ncpu) \(.ratio_permille) \(.saturated) \(.enter_permille) \(.leave_permille)"')" \
  "ok 36 30 18 2000 true 2000 1500"
check "호스트: since_epoch 와 sampled_at_epoch 는 그 틱의 시각이다" "$(state_field '"\(.host.since_epoch) \(.host.sampled_at_epoch)"')" "$NOW $NOW"
check "호스트: 판정 이력의 사유는 합성 뒤 사유다" "$(tail -1 "$PACE/verdict-history.jsonl" | jq -r '.verdict + " " + .reason')" "제동 host"
TEST_SYSCTL_OUT="$(host_load 28.80)" FLEET_NOW_PIN=$(( NOW + 60 )) fleet sensor >/dev/null 2>&1
check "호스트: 포화 뒤 띠 안의 표본은 포화를 잇는다" "$(state_field '"\(.host.ratio_permille) \(.host.saturated) \(.verdict)"')" "1600 true 제동"
check "호스트: 포화가 이어지면 since_epoch 는 움직이지 않는다" "$(state_field .host.since_epoch)" "$NOW"
TEST_SYSCTL_OUT="$(host_load 26.98)" FLEET_NOW_PIN=$(( NOW + 120 )) fleet sensor >/dev/null 2>&1
check "호스트: 해제 문턱 아래면 풀리고 판정이 돌아온다" "$(state_field '"\(.host.ratio_permille) \(.host.saturated) \(.verdict) \(.verdict_reason)"')" "1498 false 가속 idle"
check "호스트: 풀린 틱에서 since_epoch 가 그 틱으로 바뀐다" "$(state_field .host.since_epoch)" "$(( NOW + 120 ))"
check "호스트: 판정이 바뀐 두 번만 이력에 남는다" "$(count_lines "$PACE/verdict-history.jsonl")" "2"
TEST_SYSCTL_OUT="$(host_load 32.40)" FLEET_NOW_PIN=$(( NOW + 180 )) fleet sensor >/dev/null 2>&1
check "호스트: 비포화 뒤 띠 안의 표본은 비포화를 잇는다" "$(state_field '"\(.host.ratio_permille) \(.host.saturated) \(.verdict)"')" "1800 false 가속"
check "호스트: 비포화가 이어지면 since_epoch 는 움직이지 않는다" "$(state_field .host.since_epoch)" "$(( NOW + 120 ))"

fresh_pace host-stale; burn_none
TEST_SYSCTL_OUT="$SAT" fleet sensor >/dev/null 2>&1
TEST_SYSCTL_OUT="$(host_load 28.80)" FLEET_NOW_PIN=$(( NOW + 200 )) fleet sensor >/dev/null 2>&1
check "호스트: 180초보다 낡은 직전 상태는 잇지 않고 비포화에서 출발한다" "$(state_field '"\(.host.saturated) \(.verdict != "제동") \(.host.since_epoch)"')" "false true $(( NOW + 200 ))"

fresh_pace host-unread; burn_none
TEST_SYSCTL_OUT="$SAT" fleet sensor >/dev/null 2>&1
TEST_SYSCTL_OUT="$SAT" TEST_SYSCTL_RC=1 FLEET_NOW_PIN=$(( NOW + 60 )) fleet sensor >/dev/null 2>&1
check "호스트: sysctl 실패는 unread, 값 칸 null, 제동 없음" \
  "$(state_field '.host | "\(.state) \(.load1) \(.load5) \(.ncpu) \(.ratio_permille) \(.saturated)"') $(state_field .verdict)" \
  "unread null null null null false 가속"
check "호스트: 포화에서 unread 로 거짓이 된 틱에 since_epoch 가 바뀐다" "$(state_field '"\(.host.since_epoch) \(.host.enter_permille) \(.host.leave_permille)"')" "$(( NOW + 60 )) 2000 1500"
TEST_SYSCTL_OUT='garbage' FLEET_NOW_PIN=$(( NOW + 120 )) fleet sensor >/dev/null 2>&1
check "호스트: 형식이 다른 출력은 unread" "$(state_field '"\(.host.state) \(.host.saturated)"')" "unread false"
TEST_SYSCTL_OUT="$(printf '{ 36.00 30.00 20.00 }\n0')" FLEET_NOW_PIN=$(( NOW + 180 )) fleet sensor >/dev/null 2>&1
check "호스트: 코어 0 은 unread" "$(state_field '"\(.host.state) \(.host.ncpu) \(.verdict)"')" "unread null 가속"

fresh_pace host-off; burn_none
: > "$PACE/host-brake.off"
TEST_SYSCTL_OUT="$SAT" fleet sensor >/dev/null 2>&1
check "호스트: host-brake.off 가 있으면 off, 값 칸 null, 제동 없음" \
  "$(state_field '.host | "\(.state) \(.load1) \(.ratio_permille) \(.saturated)"') $(state_field .verdict)" "off null null false 가속"

fresh_pace host-both
inv_write '.accounts[2].unattended = "draining"'
usage_write "$LADDER_USAGE"
burn_heavy "$H1" 1000000
TEST_SYSCTL_OUT="$SAT" fleet sensor >/dev/null 2>&1
check "호스트: 토큰 제동과 겹치면 사유는 brake-host" "$(state_field '.verdict + " " + .verdict_reason')" "제동 brake-host"
tokens_ok "$PACE/state.json" && ok "호스트 사유도 사유 토큰 집합에서 온다" || bad "호스트 사유도 사유 토큰 집합에서 온다" "$(jq -c '{verdict,verdict_reason}' "$PACE/state.json")"
burn_none

# --- burn scan: per home ------------------------------------------------------
fresh_pace burn
inv_write '.accounts[2].unattended = "draining"'
burn_heavy "$H1"; burn_heavy "$H2"; burn_heavy "$H_CC"
fleet sensor >/dev/null 2>&1
check "최상위 burn_4h 는 적격 홈의 합이다 (draining 은 빠진다)" "$(state_field '.burn_4h * 100 | round')" "65"
check "단계당 소모는 스캔한 모든 홈의 표본이다 (enabled + draining)" "$(state_field '.burn_per_stage_4h * 100 | round')" "130"
check "좌석의 burn_4h 는 그 홈의 값이다" "$(seat u2 '.burn_4h * 100 | round')" "65"
check "예약 계정의 홈은 스캔하지 않는다 (null)" "$(seat cc '.burn_4h | tostring')" "null"
check "burn.cache 는 v2 이고 홈마다 값을 든다" "$(jq -r '"\(.schema) \(.homes | keys | length)"' "$PACE/burn.cache")" "cc-pace-burn v2 2"
burn_none
printf '{"schema":"cc-pace-burn v1","computed_at_epoch":%s,"burn_4h":99,"live_4h_avg":1,"last_usage_epoch":%s,"truncated":false}\n' "$NOW" "$NOW" > "$PACE/burn.cache"
fleet sensor >/dev/null 2>&1
check "v1 burn.cache 는 새 의미로 읽히지 않는다 (다시 스캔)" "$(state_field '.burn_4h')" "0"
i=0; mkdir -p "$H2/projects/many"
while [ "$i" -le 1000 ]; do : > "$H2/projects/many/f$i.jsonl"; i=$(( i + 1 )); done
inv_write
rm -f "$PACE/burn.cache"
fleet sensor >/dev/null 2>&1
check "파일 상한을 넘긴 홈은 그 홈만 잘린다 — 좌석 burn_4h 는 null" "$(seat u2 '.burn_4h | tostring')" "null"
check "잘리지 않은 홈의 좌석 값은 남는다" "$(seat u1 '.burn_4h | tostring')" "0"
check "잘린 홈이 있으면 burn_truncated" "$(state_field .burn_truncated)" "true"
rm -rf "$H2/projects/many"

# --- census join ---------------------------------------------------------------
fresh_pace census
TAB=$(printf '\t')
printf 'R1\t도는중\t1\t%s/\nR2\t아님\t0\t%s\nR3\t도는중\t1\t(미상)\nR4\t판정 불가\t?\n(비정규 이름)\t판정 불가\t?\t(미기록)\nR6\t도는중\t1\t%s\n' \
  "$H1" "$H2" "$H_CC" > "$TEST_PROBE_OUT"
fleet sensor >/dev/null 2>&1
check "끝 / 하나는 떼고 인벤토리 config_dir 과 맞춘다" "$(state_field '.lane_census[] | select(.run_id == "R1") | .lane')" "u1"
check "자리표시 레인은 unknown 이다" "$(state_field '.lane_census[] | select(.run_id == "R3") | .lane')" "unknown"
check "네 필드가 아닌 행은 버리지 않고 unknown/판정 불가 한 건이다" "$(state_field '[.lane_census[] | select(.run_id == null)] | map("\(.lane) \(.status)") | join(",")')" "unknown 판정 불가"
check "(비정규 이름) 행은 버린다" "$(state_field '.lane_census | length')" "5"
check "예약 계정 홈의 런은 그 계정에 귀속된다" "$(state_field '.lane_census[] | select(.run_id == "R6") | .lane')" "cc"
: > "$TEST_PROBE_OUT"

# ===========================================================================
# DISPATCH
# ===========================================================================
WT="$WORK/wt"; mkdir -p "$WT/docs"
( cd "$WT" && git init -q && git config user.email t@t && git config user.name t \
  && printf 'design\n' > docs/x.md && git add . && git commit -qm init ) >/dev/null 2>&1
BASE=$(cd "$WT" && git rev-parse HEAD)
# The report stub lands in the main worktree, named by the absolute git common
# dir — on this host that resolves the /var → /private/var symlink.
WT_MAIN=$(dirname "$(cd "$WT" && git rev-parse --path-format=absolute --git-common-dir)")
DOC_SHA=$(shasum -a 256 "$WT/docs/x.md" | cut -d' ' -f1)
MANIFEST="$WORK/R1.plan.md"
printf '<!-- cc-run-manifest v1; run-id=R1; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n' "$WT" "$DOC_SHA" > "$MANIFEST"
RUNDIR="$WORK/xdg/cc-cmds/run/R1"

backlog_record() {
  # backlog_record <id> [<jq-overrides>] — one pending record, timestamps
  # relative to NOW: authorized 2h ago, enqueued 1h ago, deadline in 24h.
  jq -cn --arg id "$1" --arg m "$MANIFEST" --arg sha "$DOC_SHA" --arg base "$BASE" \
     --arg enq "$(iso $(( NOW - 3600 )))" --arg auth "$(iso $(( NOW - 7200 )))" --arg dl "$(iso $(( NOW + 86400 )))" \
     '{schema: "cc-pace-backlog v1", id: $id, status: "pending", enqueued_at: $enq, authorized_at: $auth,
       deadline: $dl, manifest_path: $m, doc_sha256: $sha, base_commit: $base}'"${2:+ | $2}"
}
set_backlog() { printf '%s\n' "$@" > "$PACE/backlog.jsonl"; }
write_state() {
  # write_state <verdict> <capacity|null> <burn|null> <candidates_empty> [<reason> [<host-json>]]
  #   — a reason or a host block is written only when given.
  jq -cn --argjson now "$NOW" --arg v "$1" --argjson cap "$2" --argjson b "$3" --argjson ce "$4" \
     --arg r "${5:-}" --argjson h "${6:-null}" '
    {schema: "cc-pace-state v1", tick_seq: 7, computed_at: ($now | todate), computed_at_epoch: $now,
     verdict: $v, fleet_capacity: $cap, burn_4h: $b, candidates_empty: $ce, seats: []}
    + (if $r == "" then {} else {verdict_reason: $r} end)
    + (if $h == null then {} else {host: $h} end)' > "$PACE/state.json"
}
backlog_status() { jq -r --arg id "$1" 'select(.id == $id) | .status' "$PACE/backlog.jsonl"; }
backlog_field() { jq -r --arg id "$1" "select(.id == \$id) | $2" "$PACE/backlog.jsonl"; }
clear_logs() { rm -f "$TEST_LOG_DIR"/*.log; }
d_fresh() {
  # d_fresh <name> — a dispatch scenario: fresh pace, an admitting state, one
  # pending head, no run directory left from the last scenario.
  fresh_pace "$1"; write_state 가속 null null true; set_backlog "$(backlog_record "$2")"; clear_logs
  rm -rf "$RUNDIR"
}
run_manifest() {
  # run_manifest <run id> — a fixed-graph run's manifest; prints its path.
  printf '<!-- cc-run-manifest v1; run-id=%s; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n' "$1" "$WT" "$DOC_SHA" > "$WORK/$1.plan.md"
  rm -rf "$WORK/xdg/cc-cmds/run/$1"
  printf '%s' "$WORK/$1.plan.md"
}
mark() { mkdir -p "$PACE/busy"; printf '%s\n%s\n%s\n' "$2" "$(fp_of "$2")" "$3" > "$PACE/busy/$1.$2"; }
seats_set() {
  # seats_set [<run id>…] — the census reads exactly these runs as working, from
  # the next judgment on.
  local r
  : > "$TEST_CENSUS"
  for r in "$@"; do printf '%s\t스테이지\t-\t-\t-\t-\t-\t-\t-\n' "$r" >> "$TEST_CENSUS"; done
  rm -f "$PACE/census.tsv"
}
v2_of() { jq -r --arg id "$1" "select(.schema == \"cc-pace-backlog v2\" and .id == \$id) | $2" "$PACE/backlog.jsonl"; }
fn_body() { awk -v fn="$2" '$0 ~ "^" fn "\\(\\) *\\{" { on = 1 } on { print } on && /^}/ { exit }' "$1"; }

# --- id format and eligibility -------------------------------------------------
d_fresh d-id i1
fleet dispatch X.Y >/dev/null 2>&1; rc=$?
check "id 형식이 아닌 레인은 usage 오류(2)" "$rc" "2"
fleet dispatch xx >/dev/null 2>"$WORK/xx.err"; rc=$?
check "인벤토리에 없는 형식 맞는 id 는 not-labelled 로 0" "$rc" "0"
check "부적격은 로그 한 줄이다" "$(grep -c '부적격 — not-labelled' "$WORK/xx.err" || true)" "1"
fleet dispatch cc >/dev/null 2>"$WORK/cc.err"
check "대화형 예약 계정은 not-labelled" "$(grep -c '부적격 — not-labelled' "$WORK/cc.err" || true)" "1"
check "부적격은 거부 행을 남기지 않는다" "$(count_lines "$PACE/refusals.tsv")" "0"
check "부적격은 레코드를 건드리지 않는다" "$(backlog_status i1)" "pending"
inv_write '.accounts[1].unattended = "draining"'
fleet dispatch u1 >/dev/null 2>"$WORK/dr.err"
check "draining 계정은 not-enabled" "$(grep -c '부적격 — not-enabled' "$WORK/dr.err" || true)" "1"
rm -f "$INV"
fleet dispatch u1 >/dev/null 2>"$WORK/noinv.err"; rc=$?
check "인벤토리 부재는 inventory-broken 이고 0 으로 끝난다" "$rc $(grep -c '부적격 — inventory-broken' "$WORK/noinv.err" || true)" "0 1"
inv_write '.accounts[1].config_dir += "/"'
fleet dispatch u1 >/dev/null 2>"$WORK/badinv.err"
check "깨진 인벤토리(끝 /)도 inventory-broken" "$(grep -c '부적격 — inventory-broken' "$WORK/badinv.err" || true)" "1"
check "어느 경우도 아무것도 띄우지 않는다" "$(count_lines "$TEST_LOG_DIR/run.log")" "0"

# --- the sensor's brake refuses nothing and is logged ----------------------------
sensor_got() {
  # sensor_got <record id> — dispatch u1; the record's status, the refusal rows
  # and the reading the log names.
  fleet dispatch u1 >/dev/null 2>"$WORK/sensor.err"
  printf '%s/%s/%s' "$(backlog_status "$1")" "$(count_lines "$PACE/refusals.tsv")" \
    "$(sed -n 's/.* 센서 판독으로 막지 않는다 — //p' "$WORK/sensor.err")"
}
d_fresh d-brake b1; write_state 제동 null null true
check "제동 판정은 기동을 막지 않고 로그에 남는다" "$(sensor_got b1)" "done/0/제동 - ratio=- ncpu=-"
HOST_SAT='{"state":"ok","load1":36,"load5":30,"ncpu":18,"ratio_permille":2000,"saturated":true,"since_epoch":0,"enter_permille":2000,"leave_permille":1500,"sampled_at_epoch":0}'
HOST_OK='{"state":"ok","load1":1,"load5":1,"ncpu":18,"ratio_permille":55,"saturated":false,"since_epoch":0,"enter_permille":2000,"leave_permille":1500,"sampled_at_epoch":0}'
d_fresh dh-host h1; write_state 제동 null null true host "$HOST_SAT"
check "사유 host 의 제동도 막지 않고 호스트 판독값이 로그에 남는다" "$(sensor_got h1)" "done/0/제동 host ratio=2000 ncpu=18"
d_fresh dh-both h2; write_state 제동 null null true brake-host "$HOST_SAT"
check "사유 brake-host 의 제동도 막지 않는다" "$(sensor_got h2)" "done/0/제동 brake-host ratio=2000 ncpu=18"
d_fresh dh-brake h3; write_state 제동 null null true brake "$HOST_OK"
check "사유 brake 의 제동도 막지 않는다" "$(sensor_got h3)" "done/0/제동 brake ratio=55 ncpu=18"
d_fresh dh-released h4; write_state 가속 null null true idle "$HOST_OK"
check "제동이 아닌 상태면 판독을 로그에 남기지 않는다" "$(sensor_got h4)" "done/0/"

# --- the lane probe: an enabled lane is held by no run on it -----------------------
d_fresh d-lane l1
printf 'R0\t도는중\t1\t%s\n' "$H1" > "$TEST_PROBE_OUT"
fleet dispatch u1 >/dev/null 2>&1
check "자기 레인에 도는 런이 있어도 기동한다" "$(backlog_status l1)/$(count_lines "$PACE/refusals.tsv")" "done/0"
d_fresh d-lane2 l2
printf 'R0\t판정 불가\t?\t/nowhere\n' > "$TEST_PROBE_OUT"
fleet dispatch u1 >/dev/null 2>&1
check "귀속 불가(unknown) 행도 기동을 막지 않는다" "$(backlog_status l2)/$(count_lines "$PACE/refusals.tsv")" "done/0"
d_fresh d-lane3 l3
mkdir -p "$PACE/busy"
printf '999997\nMon Jan 1 00:00:00 2001\nRDEAD\n' > "$PACE/busy/u2.999997"
TEST_PROBE_RC=3 fleet dispatch u1 >/dev/null 2>&1
check "프로브 열거 실패도 기동을 막지 않고, 죽은 표지는 지우지 않은 채 둔다" \
  "$(backlog_status l3)/$(count_lines "$PACE/refusals.tsv")/$(ls "$PACE/busy" | tr '\n' ' ')" "done/0/u2.999997 "

# --- run markers: no count of them refuses a launch ---------------------------------
d_fresh d-mark m1
wait_holder >/dev/null 2>&1 & MP=$!; BG_PIDS="$BG_PIDS $MP"
mkdir -p "$PACE/busy"
printf '%s\n%s\n%s\n' "$MP" "$(fp_of "$MP")" "RX" > "$PACE/busy/u1.$MP"
printf '999999\nMon Jan 1 00:00:00 2001\nRDEAD\n' > "$PACE/busy/u2.999999"
fleet dispatch u1 >/dev/null 2>&1
check "같은 레인의 살아 있는 표지는 기동을 막지 않는다" "$(backlog_status m1)" "done"
[ ! -e "$PACE/busy/u2.999999" ] && ok "죽은 표지는 잠금 안에서 지워진다" || bad "죽은 표지는 잠금 안에서 지워진다" "still there"
check "실행기의 표지는 런이 끝나면 지워지고 남의 산 표지는 남는다" "$(ls "$PACE/busy" | tr '\n' ' ')" "u1.$MP "
d_fresh d-keep c1
mkdir -p "$PACE/busy"
printf '999998\nMon Jan 1 00:00:00 2001\nRB\n' > "$PACE/busy/u2.999998"
printf 'RB\t도는중\t1\t%s\n' "$H2" > "$TEST_PROBE_OUT"
fleet dispatch u1 >/dev/null 2>&1
check "pid 가 죽어도 프로브가 그 런을 도는중으로 보이면 표지는 산다" \
  "$(backlog_status c1)/$(ls "$PACE/busy" | tr '\n' ' ')" "done/u2.999998 "

# A driver no launcher started marks itself in the lane `_direct` and holds no
# account's lane.
d_fresh d-direct dr1
mkdir -p "$PACE/busy"
printf '%s\n%s\n%s\n' "$MP" "$(fp_of "$MP")" "RD" > "$PACE/busy/_direct.$MP"
check "직접 띄운 드라이버의 표지는 상태 출력에서 센서 목표와 함께 세어지고 이름으로 보인다" \
  "$(fleet agent status 2>/dev/null | grep -c -e '^살아 있는 실행 표지: 1 / 센서 목표 2$' -e "^실행 표지: _direct.$MP (런 RD)$" || true)" "2"
fleet dispatch u1 >/dev/null 2>&1
check "직접 띄운 드라이버의 표지 하나는 어느 계정 레인도 점유하지 않는다" "$(backlog_status dr1)" "done"
check "파견은 직접 띄운 드라이버의 표지를 지우지 않는다" "$(ls "$PACE/busy" | tr '\n' ' ')" "_direct.$MP "
kill "$MP" 2>/dev/null; wait "$MP" 2>/dev/null

# --- clause window: the input, stage by stage ------------------------------------
w_case() {
  # w_case <name> <usage-filter|-> <expected-detail>
  d_fresh "d-w-$1" "w$1"
  if [ "$2" = "-" ]; then usage_gone; else usage_write "$2"; fi
  fleet dispatch u1 >/dev/null 2>&1
  check "창 상한: $1 → window/$3" "$(cut -f3,6 "$PACE/refusals.tsv")" "$(printf 'window\t%s' "$3")"
}
w_unread() {
  # w_unread <name> <usage-filter|-> <reading the log names> — a window that
  # cannot be read launches.
  d_fresh "d-w-$1" "w$1"
  if [ "$2" = "-" ]; then usage_gone; else usage_write "$2"; fi
  fleet dispatch u1 >/dev/null 2>"$WORK/w-unread.err"
  check "창 상한: $1 → 막지 않고 $3 을 로그에 남긴다" \
    "$(backlog_status "w$1")/$(count_lines "$PACE/refusals.tsv")/$(grep -cF "5시간 창을 읽지 못했다 ($3)" "$WORK/w-unread.err" || true)" "done/0/1"
}
w_unread absent - unknown-absent
w_unread file-stale '.written_at_epoch = ($now - 181)' unknown-stale
w_unread file-future '.written_at_epoch = ($now + 61)' unknown-stale
w_unread interval-zero '.publish_interval_s = 0' unknown-corrupt
w_unread interval-big '.publish_interval_s = 301' unknown-corrupt
w_unread interval-frac '.publish_interval_s = 60.5' unknown-corrupt
w_unread schema '.schema = "cc-lane-usage v2"' unknown-corrupt
w_unread no-row '.accounts |= map(select(.id != "u1"))' unknown-absent
w_unread no-window '.accounts[1].windows |= del(.five_hour)' unknown-absent
w_unread obs-stale '.accounts[1].windows.five_hour.observed_at_epoch = ($now - 1801)' unknown-stale
w_unread obs-future '.accounts[1].windows.five_hour.observed_at_epoch = ($now + 61)' unknown-stale
w_unread no-ttl '.accounts[1].windows.five_hour.source = "elsewhere"' unknown-stale
w_unread oauth-obs-stale '.accounts[1].windows.five_hour.source = "oauth-usage" | .accounts[1].windows.five_hour.observed_at_epoch = ($now - 1801)' unknown-stale
w_unread negative '.accounts[1].windows.five_hour.utilization = -0.01' unknown-corrupt
w_case group-newest '.accounts[2].org_hash = "org-u1" | .accounts[2].windows.five_hour.utilization = 0.90 | .accounts[2].windows.five_hour.observed_at_epoch = ($now - 5)' over
w_case over '.accounts[1].windows.five_hour.utilization = 0.80' over
check "거부는 레코드를 pending 으로 두고 절을 적는다" "$(backlog_field wover '.status + "/" + .last_refusal_clause')" "pending/window"
check "거부 행은 여섯 열이다" "$(awk -F'\t' '{print NF}' "$PACE/refusals.tsv")" "6"
check "거부 행: 레인·절·판정·id·세부" "$(cut -f2-6 "$PACE/refusals.tsv")" "$(printf 'u1\twindow\t가속\twover\tover')"
fleet dispatch u2 >/dev/null 2>&1
check "창 상한: 한 레인의 거부는 다른 레인의 기동을 막지 않는다" "$(backlog_status wover)/$(backlog_field wover .dispatched_lane)" "done/u2"
d_fresh d-w-reset wr
usage_write '.accounts[1].windows.five_hour.utilization = 0.95 | .accounts[1].windows.five_hour.resets_at_epoch = ($now - 1)'
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: 리셋이 지난 창은 통과한다" "$(backlog_status wr)" "done"
d_fresh d-w-under wu
usage_write '.accounts[1].windows.five_hour.utilization = 0.7999'
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: 80% 바로 아래는 통과한다" "$(backlog_status wu)" "done"
# 사용량 주소 출처(`oauth-usage`)의 창은 같은 TTL 규칙으로 읽힌다. 기본 행은 옛 발행기의
# `tracker` 창이라 위의 통과 사례들이 그 출처가 그대로 읽히는 경우다.
OAU='.accounts |= map(.windows |= map_values(.source = "oauth-usage"))'
d_fresh d-w-oauth wo
usage_write "$OAU | .accounts[1].windows.five_hour.observed_at_epoch = (\$now - 1800)"
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: TTL 안의 oauth-usage 창은 통과한다" "$(backlog_status wo)" "done"
d_fresh d-w-oauth-over woo
usage_write "$OAU | .accounts[1].windows.five_hour.utilization = 0.80"
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: oauth-usage 창도 80% 에서 window/over" "$(cut -f3,6 "$PACE/refusals.tsv")" "$(printf 'window\tover')"
d_fresh d-w-oauth-reset wor
usage_write "$OAU | .accounts[1].windows.five_hour.utilization = 0.95 | .accounts[1].windows.five_hour.resets_at_epoch = (\$now - 1)"
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: 리셋이 지난 oauth-usage 창은 통과한다" "$(backlog_status wor)" "done"
d_fresh d-w-tracker wt
usage_write '.accounts[1].windows.five_hour.observed_at_epoch = ($now - 1800)'
fleet dispatch u1 >/dev/null 2>&1
check "창 상한: TTL 안의 tracker 창은 그대로 통과한다" "$(backlog_status wt)" "done"
check "창 상한은 state.json 이 없어도 usage.json 으로 판정한다" "$(count_lines "$PACE/refusals.tsv")" "0"

# --- a capacity below the burn refuses nothing -----------------------------------
d_fresh d-burn u1r; write_state 유지 0.5 0.7 true
check "용량 < 소진이고 후보가 없어도 막지 않고 값만 로그에 남는다" "$(sensor_got u1r)" "done/0/용량 0.5 < 소진 0.7"
d_fresh d-burn2 u2r; write_state 유지 0.5 0.7 false
check "후보가 있으면 그 값도 남기지 않는다" "$(sensor_got u2r)" "done/0/"
check "여기까지의 거부는 모두 창 상한 하나다" \
  "$(cat "$WORK"/pace-d*/refusals.tsv 2>/dev/null | cut -f3 | sort -u | tr '\n' ' ')" "window "

# --- lane mismatch: a run already recorded on another account ---------------------
d_fresh d-lm lm1
mkdir -p "$RUNDIR"; printf '%s\n' "$H2" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "다른 레이블 레인의 홈에 기록된 런은 lane/lane-mismatch" "$(cut -f3,6 "$PACE/refusals.tsv")" "$(printf 'lane\tlane-mismatch')"
check "그 레코드는 pending 으로 남는다 (그 레인을 기다린다)" "$(backlog_status lm1)" "pending"
check "기록은 다시 쓰지 않는다" "$(cat "$RUNDIR/config-dir")" "$H2"
printf '%s/\n' "$H1" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "자기 홈(끝 / 하나 차이)이면 기동한다" "$(backlog_status lm1)" "done"
d_fresh d-lm2 lm2
mkdir -p "$RUNDIR"; printf '%s\n' "$H_CC" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "레이블 집합 밖 홈에 기록된 런은 park lane-record" "$(backlog_field lm2 '.status + " " + .park_reason')" "parked lane-record"
d_fresh d-lm3 lm3; inv_write '.accounts[2].unattended = "draining"'
mkdir -p "$RUNDIR"; printf '%s\n' "$H2" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "레이블 집합을 떠난(draining) 계정의 홈에 기록된 런은 park lane-record" "$(backlog_field lm3 '.status + " " + .park_reason')" "parked lane-record"
check "그 런은 거부 행을 남기지 않는다" "$(count_lines "$PACE/refusals.tsv")" "0"
d_fresh d-lm4 lm4; usage_write '.accounts[2].windows.five_hour.utilization = 0.95'
mkdir -p "$RUNDIR"; printf '%s\n' "$H2" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "5시간 창을 넘은 레이블 계정의 홈이면 파킹하지 않고 lane/lane-mismatch" "$(cut -f3,6 "$PACE/refusals.tsv")" "$(printf 'lane\tlane-mismatch')"
check "그 레코드는 pending 으로 남는다" "$(backlog_status lm4)" "pending"
rm -rf "$RUNDIR"

# --- absent state is 유지 and admits; the launch shape ----------------------------
d_fresh d-absent a1; rm -f "$PACE/state.json"
fleet dispatch u1 >/dev/null 2>&1
check "state.json 부재는 유지로 읽혀 기동한다" "$(backlog_status a1)" "done"
check "기동은 좌석 홈으로 gate.sh snapshot 을 한 번 부른다" "$(count_lines "$TEST_LOG_DIR/gate.log")" "1"
check "snapshot 은 매니페스트를 받고 인벤토리 config_dir 을 CLAUDE_CONFIG_DIR 로 받는다" "$(sed -n '1p' "$TEST_LOG_DIR/gate.log")" "gate snapshot --manifest $MANIFEST CLAUDE_CONFIG_DIR=$H1"
# The watcher and the poller are started in the background; wait for their lines.
watch_logged() { [ -s "$TEST_LOG_DIR/watch.log" ]; }
checks_logged() { [ -s "$TEST_LOG_DIR/watch.log" ] && [ -s "$TEST_LOG_DIR/checks.log" ]; }
wait_until watch_logged
check "워처는 정확히 한 번 기동된다" "$(count_lines "$TEST_LOG_DIR/watch.log")" "1"
check "워처 인자는 autopilot 의 기동 줄과 같은 임계를 싣는다 (--silence 300 포함)" "$(sed -n '1p' "$TEST_LOG_DIR/watch.log")" "watch --run-dir $RUNDIR --ledger $WT_MAIN/docs/pipeline-run/R1.md --stall 1200 --interval 60 --after-stage 120 --run-open 300 --silence 300"
check "run.sh 는 앞단에서 그 계정의 홈으로 돈다" "$(sed -n '1p' "$TEST_LOG_DIR/run.log")" "run --manifest $MANIFEST CLAUDE_CONFIG_DIR=$H1"
check "집은 레인(인벤토리 id)이 레코드에 적힌다" "$(backlog_field a1 .dispatched_lane)" "u1"
check "기동 값: 백로그 런의 snapshot 과 run.sh 는 런 id·레코드의 인가 시각·무인 을 받는다" \
  "$(cat "$TEST_LOG_DIR/launch.log")" "$(printf 'gate R1|%s|무인\nrun R1|%s|무인' "$(iso $(( NOW - 7200 )))" "$(iso $(( NOW - 7200 )))")"
# The dispatch job drops its own marker only after the executor's appeared, so the
# stub may see both; each one must be live and name the run.
check "런이 도는 동안의 표지는 모두 산 pid·지문·런 id 세 줄이다" \
  "$(sed 's/^u1\.[0-9][0-9]* /u1.<pid> /' "$TEST_LOG_DIR/marks.log" | sort -u)" "u1.<pid> yes R1 "
[ -s "$WT_MAIN/docs/pipeline-run/R1.md" ] && ok "보고서 스텁이 없으면 만든다" || bad "보고서 스텁이 없으면 만든다" "absent"
check "기동이 끝나면 실행 표지가 남지 않는다" "$(ls "$PACE/busy" 2>/dev/null | count_lines /dev/stdin)" "0"

# --- a linked worktree as the origin: the ledger is the main worktree's ---------
# run.sh writes the run ledger under the parent of the git common dir, so a run
# started from a linked worktree records into the main worktree's docs/. The
# stub, the watcher and the poller must name that same file.
LWT="$WORK/wt-linked"
( cd "$WT" && git worktree add -q "$LWT" -b linked ) >/dev/null 2>&1
LMAN="$WORK/R2.plan.md"
printf '<!-- cc-run-manifest v1; run-id=R2; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n' "$LWT" "$DOC_SHA" > "$LMAN"
d_fresh d-linked lk1
set_backlog "$(backlog_record lk1 ".manifest_path = \"$LMAN\"")"
rm -f "$TEST_LOG_DIR/checks.log"
fleet dispatch u1 >/dev/null 2>&1
wait_until checks_logged
check "연결 워크트리 매니페스트도 기동한다" "$(backlog_status lk1)" "done"
[ -s "$WT_MAIN/docs/pipeline-run/R2.md" ] && ok "연결 워크트리 런의 스텁은 메인 워크트리에 생긴다" || bad "연결 워크트리 런의 스텁은 메인 워크트리에 생긴다" "absent"
[ ! -e "$LWT/docs/pipeline-run/R2.md" ] && ok "연결 워크트리 아래에는 스텁이 생기지 않는다" || bad "연결 워크트리 아래에는 스텁이 생기지 않는다" "present"
check "감시자의 --ledger 는 메인 워크트리의 원장이다" \
  "$(sed -n '1p' "$TEST_LOG_DIR/watch.log" | sed -n 's/.*--ledger \([^ ]*\) .*/\1/p')" "$WT_MAIN/docs/pipeline-run/R2.md"
check "폴러의 --ledger 는 메인 워크트리의 원장이다" \
  "$(sed -n '1p' "$TEST_LOG_DIR/checks.log" | sed -n 's/.*--ledger \([^ ]*\) .*/\1/p')" "$WT_MAIN/docs/pipeline-run/R2.md"
rm -rf "$WORK/xdg/cc-cmds/run/R2"

# --- two lanes, one head: the claim is locked and the flip is a CAS -----------
d_fresh d-race r1
for l in u1 u2; do
  TEST_PROBE_SLEEP=1 fleet dispatch "$l" >/dev/null 2>"$WORK/race-$l.err" &
  eval "race_$l=\$!"
done
wait "$race_u1" "$race_u2" 2>/dev/null
won=$(backlog_field r1 .dispatched_lane); lost=u1; [ "$won" != u1 ] || lost=u2
check "같은 pending 을 두 레인이 동시에 집어도 run.sh 는 한 번만 돈다" "$(count_lines "$TEST_LOG_DIR/run.log")" "1"
check "기동한 쪽은 레코드에 적힌 레인이다" "$(sed -n '1p' "$TEST_LOG_DIR/run.log")" "run --manifest $MANIFEST CLAUDE_CONFIG_DIR=$HOMEX/.claude-$won"
check "레코드는 하나이고 done 이다" "$(backlog_status r1 | tr '\n' ' ')" "done "
check "집은 시각이 레코드에 적힌다" "$(backlog_field r1 .dispatched_at)" "$(iso "$NOW")"
# The lane that lost finds the queue empty before eligibility or under the lock.
check "다른 레인은 pending 이 없다고 끝난다" "$(grep -cE 'pending 레코드가 없다|할 일이 없다' "$WORK/race-$lost.err" || true)" "1"
[ -d "$PACE/backlog.lock" ] && bad "잠금은 파견 뒤 풀려 있다" "backlog.lock 이 남아 있다" || ok "잠금은 파견 뒤 풀려 있다"

# --- Three heads, three lanes at once: all three start ------------------------------
d_fresh d-ceil q1
inv_write "$(acct_add_u3)"; usage_write "$(usage_u3)"
set_backlog "$(backlog_record q1 ".enqueued_at = \"$(iso $(( NOW - 3700 )))\" | .manifest_path = \"$(run_manifest Q1)\"")" \
            "$(backlog_record q2 ".enqueued_at = \"$(iso $(( NOW - 3650 )))\" | .manifest_path = \"$(run_manifest Q2)\"")" \
            "$(backlog_record q3 ".manifest_path = \"$(run_manifest Q3)\"")"
for l in u1 u2 u3; do
  fleet dispatch "$l" >/dev/null 2>"$WORK/ceil-$l.err" &
  eval "ceil_$l=\$!"
done
wait "$ceil_u1" "$ceil_u2" "$ceil_u3" 2>/dev/null
check "동시 파견: 세 레인이 동시에 파견하면 셋 다 기동한다" "$(count_lines "$TEST_LOG_DIR/run.log")" "3"
check "동시 파견: 세 레코드가 모두 done 이고 거부 행이 없다" \
  "$(backlog_status q1) $(backlog_status q2) $(backlog_status q3) $(count_lines "$PACE/refusals.tsv")" "done done done 0"
check "동시 파견: 끝난 뒤 실행 표지가 남지 않는다" "$(ls "$PACE/busy" 2>/dev/null | count_lines /dev/stdin)" "0"

# A stale lock is a dead holder's: it is broken, not waited on.
d_fresh d-stale-lock k1
mkdir -p "$PACE/backlog.lock"; touch -t 202001010000 "$PACE/backlog.lock"
fleet dispatch u1 >/dev/null 2>"$WORK/stale-lock.err"
check "묵은 backlog.lock 은 깨고 기동한다" "$(backlog_status k1)" "done"
check "깬 사실을 로그에 남긴다" "$(grep -c '죽은 소유자' "$WORK/stale-lock.err" || true)" "1"
d_fresh d-steal t1
TEST_RUN_STEAL=1 fleet dispatch u1 >/dev/null 2>"$WORK/steal.err"
check "원본 줄이 사라진 done 재작성은 덮어쓰지 않는다" "$(backlog_status t1)" "stolen"
check "실패한 교환은 로그에 남는다" "$(grep -c 'done 재작성이 실패했다' "$WORK/steal.err" || true)" "1"

# --- parks ---------------------------------------------------------------------
d_fresh d-park p0
set_backlog "$(backlog_record p-manifest '.manifest_path = "/nonexistent/x.md"')"
fleet dispatch u1 >/dev/null 2>&1
check "매니페스트 부재 → park manifest-missing" "$(backlog_field p-manifest '.status + " " + .park_reason')" "parked manifest-missing"
NORUN="$WORK/norun.plan.md"
printf '<!-- cc-run-manifest v1; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n' "$WT" "$DOC_SHA" > "$NORUN"
set_backlog "$(backlog_record p-norun ".manifest_path = \"$NORUN\"")"
fleet dispatch u1 >/dev/null 2>&1
check "run-id 가 없는 매니페스트 → park manifest-missing" "$(backlog_field p-norun '.status + " " + .park_reason')" "parked manifest-missing"
set_backlog "$(backlog_record p-clock ".authorized_at = \"$(iso $(( NOW - 60 )))\"")"
fleet dispatch u1 >/dev/null 2>&1
check "인가가 인큐보다 늦으면 → park clock-incoherent" "$(backlog_field p-clock .park_reason)" "clock-incoherent"
set_backlog "$(backlog_record p-deadline ".deadline = \"$(iso $(( NOW - 7201 )))\"")"
fleet dispatch u1 >/dev/null 2>&1
check "인가 때 이미 마감이 지났으면 → park deadline-passed" "$(backlog_field p-deadline .park_reason)" "deadline-passed"
set_backlog "$(backlog_record p-doc '.doc_sha256 = "0000"')"
fleet dispatch u1 >/dev/null 2>&1
check "설계 문서 해시가 다르면 → park doc-changed" "$(backlog_field p-doc .park_reason)" "doc-changed"
set_backlog "$(backlog_record p-base '.base_commit = "ffffffffffffffffffffffffffffffffffffffff"')"
fleet dispatch u1 >/dev/null 2>&1
check "베이스가 HEAD 의 조상이 아니면 → park base-moved" "$(backlog_field p-base .park_reason)" "base-moved"
check "park 는 refusals.tsv 에 남지 않는다" "$(count_lines "$PACE/refusals.tsv")" "0"

# --- oversize record is skipped, never parked; oldest pending goes first ------
d_fresh d-size s0
PAD=$(head -c 5000 /dev/zero | tr '\0' 'x')
set_backlog "$(backlog_record big ".enqueued_at = \"$(iso $(( NOW - 9000 )))\" | .authorized_at = \"$(iso $(( NOW - 9500 )))\" | .pad = \"$PAD\"")" \
            "$(backlog_record newer)" \
            "$(backlog_record older ".enqueued_at = \"$(iso $(( NOW - 8000 )))\" | .authorized_at = \"$(iso $(( NOW - 8500 )))\"")"
fleet dispatch u1 >/dev/null 2>&1
check "4 KiB 를 넘는 레코드는 건너뛴다 — parked 로 두지 않는다" "$(backlog_status big)" "pending"
check "가장 오래된 pending 이 먼저 간다" "$(backlog_status older)" "done"
check "나머지 pending 은 그대로다" "$(backlog_status newer)" "pending"
check "재작성은 다른 줄을 축자로 보존한다" "$(count_lines "$PACE/backlog.jsonl")" "3"

# --- the stale-state and foreign-schema readings ----------------------------------
d_fresh d-stale s1
jq -cn --argjson now "$NOW" '{schema: "cc-pace-state v1", tick_seq: 1, computed_at_epoch: ($now - 181), verdict: "제동", seats: []}' > "$PACE/state.json"
fleet dispatch u1 >/dev/null 2>&1
check "181초 낡은 제동 상태는 부재로 읽혀 기동한다" "$(backlog_status s1)" "done"
d_fresh d-foreign f1
jq -cn --argjson now "$NOW" '{schema: "cc-pace-state v2", tick_seq: 1, computed_at_epoch: $now, verdict: "제동", seats: []}' > "$PACE/state.json"
fleet dispatch u1 >/dev/null 2>&1
check "다른 스키마의 제동 상태는 부재로 읽혀 기동한다" "$(backlog_status f1)" "done"

# --- boot-time re-entry: the branch at the top of the dispatch tick ----------------
# Seven fixture runs under the fixture state home, each recorded by a seat on the
# interactive lane, and a fake pinned gate beside its own watcher and poller
# stubs. The kernel's boot time is the test value. The fake gate logs every call
# into one file, in order: a snapshot settles a run that carries `needs-settle`
# (it writes the dead shift's `무기록`), and a `router-shift` leaves `상한` on the
# first call and `중단` on the second. The source-only seam answers the `대기`
# state the way the real gate does for a hand-back.
T2O="$WORK/t2orch"; mkdir -p "$T2O"
cat > "$T2O/gate.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${CC_GATE_SOURCE_ONLY:-0}" = "1" ]; then
  gate_relay_reentry_allowed() {
    [ "$(awk '/^- `handoff` /{w=(index($0," | 사유=대기 | ")>0)?"w":"x"} /^- `교대 기동` /{w="x"} END{printf "%s",w}' "$LEDGER" 2>/dev/null)" = w ]
  }
  return 0 2>/dev/null || exit 0
fi
verb=$1; shift
man=""; kind=""; first=""
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) man=$2; shift 2 ;;
    --kind) kind=$2; shift 2 ;;
    --) shift; first=${1:-}; break ;;
    *) shift ;;
  esac
done
rid=$(sed -n 's/.*run-id=\([^;]*\);.*/\1/p' "$man" | sed -n '1p')
rd="$XDG_STATE_HOME/cc-cmds/run/$rid"
led=$(cat "$rd/ledger-path")
if [ "$kind" = "router-shift" ]; then
  # The watcher's line must already be there; waiting for it keeps a watcher
  # launched before this call from losing the race to it in the log, and a
  # watcher launched after this call still lands after this line.
  . "$TEST_WAIT_FIXTURE"
  watch_line() { grep -q "^watch $rid\$" "$TEST_LOG_DIR/t2.log" 2>/dev/null; }
  wait_until watch_line || true
fi
printf '%s %s %s CLAUDE_CONFIG_DIR=%s REENTRY=%s\n' "${kind:-$verb}" "$rid" "${first:--}" "${CLAUDE_CONFIG_DIR:-}" "${CC_PIPELINE_REENTRY:-}" >> "$TEST_LOG_DIR/t2.log"
case "$verb:$kind" in
  snapshot:)
    if [ -e "$rd/needs-settle" ]; then
      rm -f "$rd/needs-settle"
      printf -- '- `handoff` | 교대=1 | 사유=무기록 | 버린 선택지=- | 막힌 지점=- | 다음 후보=- | 대상=infra | 기록 시각=%s | 종료 코드=- | 행위 수=0\n' "$(date -u +%FT%TZ)" >> "$led"
    fi
    printf '{"H":"h-%s"}\n' "$rid" ;;
  act:router-shift)
    # A run carrying `handback` comes back as a relay that met a return
    # condition at once: no shift, no row.
    [ ! -e "$rd/handback" ] || exit 0
    # `t2.caps` holds how many calls leave `상한` before the `중단`, one when absent.
    n=$(cat "$rd/t2.calls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$rd/t2.calls"
    if [ "$n" -le "$(cat "$rd/t2.caps" 2>/dev/null || echo 1)" ]; then r=상한; else r=중단; fi
    printf -- '- `교대 기동` | 서수=%s\n- `handoff` | 교대=%s | 사유=%s | 대상=infra\n' "$n" "$n" "$r" >> "$led" ;;
esac
exit 0
EOF
cat > "$T2O/watch.sh" <<'EOF'
#!/usr/bin/env bash
printf 'watch %s\n' "$(basename "$2")" >> "$TEST_LOG_DIR/t2.log"
exit 0
EOF
cat > "$T2O/checks.sh" <<'EOF'
#!/usr/bin/env bash
printf 'checks %s\n' "$(basename "$2")" >> "$TEST_LOG_DIR/t2-checks.log"
exit 0
EOF
chmod +x "$T2O"/*.sh
T2BOOT=$(( NOW - 600 ))
t2_run() {
  # t2_run <run-id> <ledger rows…> — a run the seat opened on the interactive lane.
  local rid="$1" rd="$WORK/xdg/cc-cmds/run/$1" led="$WORK/t2led/$1.md" man="$WORK/t2man/$1.plan.md"; shift
  rm -rf "$rd"; mkdir -p "$rd" "$WORK/t2led" "$WORK/t2man"
  printf '<!-- cc-run-manifest v1; run-id=%s; owner-doc=docs/x.md; origin-worktree=%s; -->\n' "$rid" "$WT" > "$man"
  printf '# 파이프라인 런 %s\n\n' "$rid" > "$led"
  for row in "$@"; do printf '%s\n' "$row" >> "$led"; done
  printf '1\n' > "$rd/ends-on-done"
  printf '%s\n' "$H_CC" > "$rd/config-dir"
  printf '%s\n' "$led" > "$rd/ledger-path"
  printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$man" "$T2O/gate.sh" > "$rd/seat-call"
  # The seat's last call was before the boot: the boot cut this run.
  touch -t 202001010000 "$rd/seat-call"
}
T2_LAUNCH='- `교대 기동` | 서수=1'
T2_SETTLED="- \`stage-result\` | 세그먼트=A | 스테이지=A | 종단 부류=외부 종료 | 관측=파견 기록이 프로세스보다 오래 살았고 종단 result 줄이 없다 — 정산 시각 $(iso $(( NOW - 300 )))"
T2_OLD="- \`stage-result\` | 세그먼트=A | 스테이지=A | 종단 부류=외부 종료 | 관측=파견 기록이 프로세스보다 오래 살았고 종단 result 줄이 없다 — 정산 시각 $(iso $(( NOW - 3600 )))"
d_fresh d-t2 t2h
t2_run T2A "$T2_LAUNCH"; : > "$WORK/xdg/cc-cmds/run/T2A/needs-settle"
t2_run T2B '- `handoff` | 교대=1 | 사유=중단 | 대상=infra' "$T2_SETTLED"
t2_run T2C "$T2_LAUNCH"; : > "$WORK/xdg/cc-cmds/run/T2C/needs-settle"; : > "$WORK/xdg/cc-cmds/run/T2C/done"
t2_run T2D "$T2_SETTLED" '- `handoff` | 교대=1 | 사유=승인 | 대상=infra'
t2_run T2E "$T2_SETTLED"
wait_holder >/dev/null 2>&1 & t2_relay=$!; BG_PIDS="$BG_PIDS $t2_relay"
printf '%s\n%s\n' "$t2_relay" "$(bash -c '. "$1" && cc_proc_fingerprint "$2"' _ "$ORCH/liveness.sh" "$t2_relay")" > "$WORK/xdg/cc-cmds/run/T2E/relay.live"
t2_run T2F "$T2_SETTLED"
mkdir -p "$PACE/reentry"; printf '%s\n' "$T2BOOT" > "$PACE/reentry/T2F.boot"
t2_run T2G '- `handoff` | 교대=1 | 사유=중단 | 대상=infra' "$T2_OLD"
# Runs this boot did not cut, each in a state every other condition admits —
# dead relay and shift, latest handoff `대기`, no boot marker. T2H's seat called
# after the boot (a run born this boot); T2J's seat-call is from before it, but
# a relay of this boot handed the turn back and left `relay.live`.
T2_WAIT='- `handoff` | 교대=1 | 사유=대기 | 대상=infra'
( exit 0 ) & t2_dead=$!; wait "$t2_dead" 2>/dev/null || true
t2_run T2H "$T2_LAUNCH" "$T2_WAIT"; touch "$WORK/xdg/cc-cmds/run/T2H/seat-call"
t2_run T2J "$T2_LAUNCH" "$T2_WAIT"
printf '%s\nx\nhandback=%s\n' "$t2_dead" "$NOW" > "$WORK/xdg/cc-cmds/run/T2J/relay.live"
# A run the boot cut whose relay keeps coming back at once with no shift — the
# poller of a CI wait is dead and stays dead.
t2_run T2I "$T2_LAUNCH" "$T2_WAIT"; : > "$WORK/xdg/cc-cmds/run/T2I/handback"
# A run the boot cut on another label's account (u2): this label leaves it.
t2_run T2K "$T2_LAUNCH"; : > "$WORK/xdg/cc-cmds/run/T2K/needs-settle"
printf '%s\n' "$H2" > "$WORK/xdg/cc-cmds/run/T2K/config-dir"
# A run whose every call launches a shift and comes back on its cap, past the
# twelve calls the chain allows a call that launched nothing.
t2_run T2L "$T2_LAUNCH"; : > "$WORK/xdg/cc-cmds/run/T2L/needs-settle"
printf '14\n' > "$WORK/xdg/cc-cmds/run/T2L/t2.caps"
rm -f "$TEST_LOG_DIR/t2.log" "$TEST_LOG_DIR/t2-checks.log"
FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_SYSCTL_TEST_VALUES="kern.boottime=$T2BOOT" ORCH_HOST_OS=Darwin fleet dispatch u1 >/dev/null 2>"$WORK/t2-1.err"; rc=$?
t2n() { grep -c "^$1 $2 " "$TEST_LOG_DIR/t2.log" 2>/dev/null || true; }
t2line() { grep -n "^$1 $2\( \|\$\)" "$TEST_LOG_DIR/t2.log" 2>/dev/null | sed -n '1p' | cut -d: -f1; }
check "재진입: 틱은 0 으로 끝난다" "$rc" "0"
check "재진입: 두 대상 런에 재진입 행 호출이 한 번씩" "$(t2n reentry T2A):$(t2n reentry T2B)" "1:1"
check "재진입: 재진입 행의 사유는 정산 뒤 원장에서 읽은 중단이다" \
  "$(grep '^reentry T2A ' "$TEST_LOG_DIR/t2.log" | cut -d' ' -f3)" "사유=중단"
check "재진입: 대상 런의 router-shift 는 두 번이고 둘째는 상한이다" \
  "$(grep '^router-shift T2A ' "$TEST_LOG_DIR/t2.log" | cut -d' ' -f3 | tr '\n' ' ')" "중단 상한 "
check "재진입: 정산 행이 이미 있는 런도 교대를 부른다" "$(t2n router-shift T2B)" "2"
t2_c2() {
  local r w s
  r=$(t2line reentry "$1"); w=$(t2line watch "$1"); s=$(t2line router-shift "$1")
  [ -n "$r" ] && [ -n "$w" ] && [ -n "$s" ] && [ "$r" -lt "$w" ] && [ "$w" -lt "$s" ] && printf 'ok' || printf '%s<%s<%s' "$r" "$w" "$s"
}
check "재진입 C2: 재진입 행 호출이 감시자와 router-shift 보다 같은 틱 안에서 먼저 (T2A)" "$(t2_c2 T2A)" "ok"
check "재진입 C2: 재진입 행 호출이 감시자와 router-shift 보다 같은 틱 안에서 먼저 (T2B)" "$(t2_c2 T2B)" "ok"
check "재진입: 감시자 기동은 대상 런마다 한 번" "$(grep -c '^watch T2A$' "$TEST_LOG_DIR/t2.log" || true):$(grep -c '^watch T2B$' "$TEST_LOG_DIR/t2.log" || true)" "1:1"
check "재진입: 폴러도 대상 런마다 한 번" "$(grep -c '^checks T2A$' "$TEST_LOG_DIR/t2-checks.log" || true)" "1"
check "재진입: router-shift 의 CLAUDE_CONFIG_DIR 는 런의 config-dir 이다" \
  "$(grep '^router-shift T2A ' "$TEST_LOG_DIR/t2.log" | sed -n '1p' | sed -n 's/.* CLAUDE_CONFIG_DIR=\([^ ]*\) .*/\1/p')" "$H_CC"
check "재진입: router-shift 의 CC_PIPELINE_REENTRY 는 <run-id>@<부팅 값> 이다" \
  "$(grep '^router-shift T2A ' "$TEST_LOG_DIR/t2.log" | sed -n '1p' | sed -n 's/.* REENTRY=\(.*\)$/\1/p')" "T2A@$T2BOOT"
check "재진입: done·승인·살아 있는 relay·처리한 부팅 값의 런에는 호출이 없다" \
  "$(grep -c -E '^[a-z-]+ T2[CDEF] ' "$TEST_LOG_DIR/t2.log" || true)" "0"
check "재진입: 정산할 것 없는 중단 런은 스냅숏 하나뿐이다" \
  "$(grep -E '^[a-z-]+ T2G ' "$TEST_LOG_DIR/t2.log" | cut -d' ' -f1 | tr '\n' ' ')" "snapshot "
check "재진입: 이번 부팅에 좌석이 부른 런과 이번 부팅에 hand-back 한 런에는 스냅숏도 호출도 감시자도 없다" \
  "$(grep -c -E '^[a-z-]+ T2[HJ]( |$)' "$TEST_LOG_DIR/t2.log" || true):$(grep -c -E '^checks T2[HJ]$' "$TEST_LOG_DIR/t2-checks.log" || true)" "0:0"
check "재진입: 이번 부팅이 끊지 않은 런에는 부팅 표지를 남기지 않는다" \
  "$( { [ -e "$PACE/reentry/T2H.boot" ] || [ -e "$PACE/reentry/T2J.boot" ]; } && printf marked || printf none)" "none"
check "재진입: 곧바로 돌아오는 대기는 두 번째에서 사슬을 멈춘다" \
  "$(grep '^router-shift T2I ' "$TEST_LOG_DIR/t2.log" | cut -d' ' -f3 | tr '\n' ' ')" "대기 대기 "
check "재진입: 첫 번째 곧바로 돌아온 대기 뒤 죽은 폴러만 다시 띄운다" \
  "$(grep -c '^watch T2I$' "$TEST_LOG_DIR/t2.log" || true):$(grep -c '^checks T2I$' "$TEST_LOG_DIR/t2-checks.log" || true)" "1:2"
check "재진입: 다른 레이블 계정의 런에는 스냅숏도 호출도 감시자도 부팅 표지도 없다" \
  "$(grep -c -E '^[a-z-]+ T2K( |$)' "$TEST_LOG_DIR/t2.log" || true):$( [ -e "$PACE/reentry/T2K.boot" ] && printf marked || printf none)" "0:none"
check "재진입: 교대를 띄운 상한 호출은 세지 않아 사슬이 열두 번에서 멈추지 않는다" \
  "$(t2n router-shift T2L):$(grep '^router-shift T2L ' "$TEST_LOG_DIR/t2.log" | tail -1 | cut -d' ' -f3)" "15:상한"
check "재진입: 재진입을 돌린 틱은 백로그를 집지 않는다" "$(backlog_status t2h)" "pending"
check "재진입: 런마다의 점유는 풀려 있다" "$(ls -d "$PACE"/reentry/*.lock 2>/dev/null | count_lines /dev/stdin)" "0"
t2_before=$(count_lines "$TEST_LOG_DIR/t2.log")
FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_SYSCTL_TEST_VALUES="kern.boottime=$T2BOOT" ORCH_HOST_OS=Darwin fleet dispatch u1 >/dev/null 2>"$WORK/t2-2.err"
check "재진입: 같은 부팅의 두 번째 틱에서는 호출 0" "$(( $(count_lines "$TEST_LOG_DIR/t2.log") - t2_before ))" "0"
check "재진입: 두 번째 틱은 백로그로 간다" "$(backlog_status t2h)" "done"
kill "$t2_relay" 2>/dev/null || true
rm -rf "$WORK"/xdg/cc-cmds/run/T2?

# --- seat-limit recall: a run the boot did not cut, its seat lane at its limit -----
# Each fixture run carries the boot marker of this boot, so the boot branch passes
# it over and only the seat-limit trigger can take it. The fake pinned gate answers
# the functions the tick sources from it: `gate_failover_inputs` fails while
# `fo-no-inputs` exists, `run_failover_allowed` holds while `fo-allowed` exists,
# the judgment's `증거` is `fo-ev` and its status is 2 while `fo-rc2` exists, and
# the relay re-entry predicate is the real one's `대기` reading. `fo-flip` makes
# that predicate true on its first call and false after; `fo-late` has the
# judgment write a wait whose resume time is ahead, as another label's chain would
# between the tick's reading and the lock. A `router-shift` does what `t3.mode`
# says: `stop` launches and leaves `중단`, `wait-future` writes a failover wait
# whose resume time is ahead and launches nothing, `handback` writes nothing.
T3O="$WORK/t3orch"; mkdir -p "$T3O"
cat > "$T3O/gate.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${CC_GATE_SOURCE_ONLY:-0}" = "1" ]; then
  gate_failover_inputs() { [ ! -e "$1/fo-no-inputs" ] || return 1; RUN_DIR="$1"; LEDGER=$(sed -n '1p' "$1/ledger-path"); [ -f "$LEDGER" ]; }
  run_failover_allowed() { [ -e "$RUN_DIR/fo-allowed" ]; }
  gate_relay_reentry_allowed() {
    if [ -e "$RUN_DIR/fo-flip" ]; then
      [ ! -e "$RUN_DIR/fo-flip.used" ] || return 1
      : > "$RUN_DIR/fo-flip.used"; return 0
    fi
    [ "$(awk '/^- `handoff` /{w=(index($0," | 사유=대기 | ")>0)?"w":"x"} /^- `교대 기동` /{w="x"} END{printf "%s",w}' "$LEDGER" 2>/dev/null)" = w ]
  }
  gate_failover_field() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print $2; exit }'; }
  gate_failover_judge() {
    if [ -e "$RUN_DIR/fo-late" ]; then
      rm -f "$RUN_DIR/fo-late"
      printf -- '- `계정 이전` | 서수=2 | 좌석 레인=cc | 증거=사용량 | 결과=대기 | 레인=- | 계정=- | 재개 시각=%s | 후보=acct-a:소진 | 기록 시각=%s\n' \
        "$(date -u -r $(( $(date -u +%s) + 3600 )) +%FT%TZ 2>/dev/null || date -u -d "@$(( $(date -u +%s) + 3600 ))" +%FT%TZ)" \
        "$(date -u +%FT%TZ)" >> "$LEDGER"
    fi
    printf '증거\t%s\n' "$(cat "$RUN_DIR/fo-ev" 2>/dev/null || printf -- '-')"
    [ ! -e "$RUN_DIR/fo-rc2" ] || return 2
  }
  return 0 2>/dev/null || exit 0
fi
verb=$1; shift
man=""; kind=""; first=""
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) man=$2; shift 2 ;;
    --kind) kind=$2; shift 2 ;;
    --) shift; first=${1:-}; break ;;
    *) shift ;;
  esac
done
rid=$(sed -n 's/.*run-id=\([^;]*\);.*/\1/p' "$man" | sed -n '1p')
rd="$XDG_STATE_HOME/cc-cmds/run/$rid"
led=$(cat "$rd/ledger-path")
printf '%s %s %s CLAUDE_CONFIG_DIR=%s REENTRY=%s\n' "${kind:-$verb}" "$rid" "${first:--}" "${CLAUDE_CONFIG_DIR:-}" "${CC_PIPELINE_REENTRY:-}" >> "$TEST_LOG_DIR/t3.log"
now=$(date -u +%s)
case "$verb:$kind" in
  snapshot:) printf '{"H":"h-%s"}\n' "$rid" ;;
  act:router-shift)
    case "$(cat "$rd/t3.mode" 2>/dev/null)" in
      stop)
        n=$(cat "$rd/t3.calls" 2>/dev/null || echo 1); n=$((n + 1)); echo "$n" > "$rd/t3.calls"
        printf -- '- `교대 기동` | 서수=%s\n- `handoff` | 교대=%s | 사유=중단 | 대상=infra | 기록 시각=%s\n' \
          "$n" "$n" "$(date -u -r "$now" +%FT%TZ 2>/dev/null || date -u -d "@$now" +%FT%TZ)" >> "$led" ;;
      wait-future)
        printf -- '- `계정 이전` | 서수=2 | 좌석 레인=cc | 증거=사용량 | 결과=대기 | 레인=- | 계정=- | 재개 시각=%s | 후보=acct-a:소진 | 기록 시각=%s\n' \
          "$(date -u -r $((now + 3600)) +%FT%TZ 2>/dev/null || date -u -d "@$((now + 3600))" +%FT%TZ)" \
          "$(date -u -r "$now" +%FT%TZ 2>/dev/null || date -u -d "@$now" +%FT%TZ)" >> "$led" ;;
    esac ;;
esac
exit 0
EOF
cp "$T2O/watch.sh" "$T2O/checks.sh" "$T3O/"
chmod +x "$T3O"/*.sh
T3BOOT=$(( NOW - 7200 ))
T3_HO_AT=$(iso $(( NOW - 1800 )))
T3_WAIT="- \`handoff\` | 교대=1 | 사유=대기 | 대상=infra | 기록 시각=$T3_HO_AT"
T3_CAP="- \`handoff\` | 교대=1 | 사유=상한 | 대상=infra | 기록 시각=$T3_HO_AT"
T3_STOP="- \`handoff\` | 교대=1 | 사유=중단 | 대상=infra | 기록 시각=$T3_HO_AT"
t3_fo_wait() {  # t3_fo_wait <resume epoch> — a `계정 이전` wait row.
  printf -- '- `계정 이전` | 서수=2 | 좌석 레인=cc | 증거=사용량 | 결과=대기 | 레인=- | 계정=- | 재개 시각=%s | 후보=acct-a:소진 | 기록 시각=%s' \
    "$(iso "$1")" "$(iso $(( NOW - 1700 )))"
}
t3_run() {
  # t3_run <run-id> <ledger rows…> — a failover run of the interactive lane that
  # this boot did not cut, its seat lane at its limit, nothing driving it.
  local rd="$WORK/xdg/cc-cmds/run/$1"
  t2_run "$@"
  printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$WORK/t2man/$1.plan.md" "$T3O/gate.sh" > "$rd/seat-call"
  touch -t 202001010000 "$rd/seat-call"
  mkdir -p "$PACE/reentry"; printf '%s\n' "$T3BOOT" > "$PACE/reentry/$1.boot"
  printf '1\n' > "$rd/routing-guard"
  printf -- '- `계정 이전 허용` | 계정=acct-a\n' >> "$WORK/t2man/$1.plan.md"
  : > "$rd/fo-allowed"; printf '사용량\n' > "$rd/fo-ev"; printf 'stop\n' > "$rd/t3.mode"
}
d_fresh d-t3 t3h
t3_run F1 "$T2_LAUNCH" "$T3_WAIT"
t3_run F2 "$T2_LAUNCH" "$T3_CAP"
t3_run F3 "$T2_LAUNCH" "$T3_WAIT" "$(t3_fo_wait $(( NOW + 3600 )))"
t3_run F4 "$T2_LAUNCH" "$T3_WAIT" "$(t3_fo_wait $(( NOW - 60 )))"; printf -- '-\n' > "$WORK/xdg/cc-cmds/run/F4/fo-ev"
printf 'wait-future\n' > "$WORK/xdg/cc-cmds/run/F4/t3.mode"
t3_run F5 "$T2_LAUNCH" "$T3_WAIT"; printf 'handback\n' > "$WORK/xdg/cc-cmds/run/F5/t3.mode"
t3_run F6 "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/F6/fo-rc2"
t3_run F7 "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/F7/fo-flip"
t3_run F8 "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/F8/fo-late"
# Runs whose watcher or poller is still alive, each otherwise the F1 state: the
# chain starts only what is not alive. FD's `watch.pid` and FE's `checks.pid`
# name a live process that does not run that script, which is not that loop.
T3L="$WORK/t3live"; mkdir -p "$T3L"
printf '#!/usr/bin/env bash\nwhile :; do sleep 1; done\n' > "$T3L/watch.sh"
cp "$T3L/watch.sh" "$T3L/checks.sh"
bash "$T3L/watch.sh" & t3_watch=$!; BG_PIDS="$BG_PIDS $t3_watch"
bash "$T3L/checks.sh" & t3_poll=$!; BG_PIDS="$BG_PIDS $t3_poll"
wait_holder >/dev/null 2>&1 & t3_other=$!; BG_PIDS="$BG_PIDS $t3_other"
t3_run FA "$T2_LAUNCH" "$T3_WAIT"
printf '%s' "$t3_watch" > "$WORK/xdg/cc-cmds/run/FA/watch.pid"; printf '%s\n' "$t3_poll" > "$WORK/xdg/cc-cmds/run/FA/checks.pid"
t3_run FB "$T2_LAUNCH" "$T3_WAIT"; printf '%s' "$t3_watch" > "$WORK/xdg/cc-cmds/run/FB/watch.pid"
t3_run FC "$T2_LAUNCH" "$T3_WAIT"; printf '%s\n' "$t3_poll" > "$WORK/xdg/cc-cmds/run/FC/checks.pid"
t3_run FD "$T2_LAUNCH" "$T3_WAIT"; printf '%s' "$t3_poll" > "$WORK/xdg/cc-cmds/run/FD/watch.pid"
t3_run FE "$T2_LAUNCH" "$T3_WAIT"
printf '%s' "$t3_watch" > "$WORK/xdg/cc-cmds/run/FE/watch.pid"; printf '%s\n' "$t3_other" > "$WORK/xdg/cc-cmds/run/FE/checks.pid"
# One run per predicate, each the F1 state with that one predicate failing.
t3_run P1 "$T2_LAUNCH" "$T3_WAIT"
printf '<!-- cc-run-manifest v1; run-id=P1; owner-doc=docs/x.md; origin-worktree=%s; -->\n' "$WT" > "$WORK/t2man/P1.plan.md"
t3_run P2 "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/P2/done"
t3_run P3 "$T2_LAUNCH" "$T3_WAIT"
wait_holder >/dev/null 2>&1 & t3_relay=$!; BG_PIDS="$BG_PIDS $t3_relay"
printf '%s\n%s\n' "$t3_relay" "$(bash -c '. "$1" && cc_proc_fingerprint "$2"' _ "$ORCH/liveness.sh" "$t3_relay")" > "$WORK/xdg/cc-cmds/run/P3/relay.live"
touch -t 202001010000 "$WORK/xdg/cc-cmds/run/P3/relay.live"
t3_run P4 "$T2_LAUNCH" "$T3_STOP"
t3_run P5 "$T2_LAUNCH" "$T3_WAIT"; printf -- '-\n' > "$WORK/xdg/cc-cmds/run/P5/fo-ev"
t3_run P6 "$T2_LAUNCH" "$T3_WAIT"; touch "$WORK/xdg/cc-cmds/run/P6/seat-call"
t3_run P7 "$T2_LAUNCH" "$T3_WAIT"; printf '%s/-\n' "$T3_HO_AT" > "$PACE/reentry/P7.gap"
t3_run P8 "$T2_LAUNCH" "$T3_WAIT"; printf '0\n' > "$WORK/xdg/cc-cmds/run/P8/routing-guard"
t3_run P9 "$T2_LAUNCH" "$T3_WAIT"; rm -f "$WORK/xdg/cc-cmds/run/P9/fo-allowed"
t3_run PA "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/PA/fo-no-inputs"
t3_run PB "$T2_LAUNCH" "$T3_WAIT"; printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$WORK/t2man/PB.plan.md" "$T3O/missing.sh" > "$WORK/xdg/cc-cmds/run/PB/seat-call"; touch -t 202001010000 "$WORK/xdg/cc-cmds/run/PB/seat-call"
t3_run PC "$T2_LAUNCH" "$T3_WAIT"; : > "$WORK/xdg/cc-cmds/run/PC/fo-rc2"; printf -- '-\n' > "$WORK/xdg/cc-cmds/run/PC/fo-ev"
rm -f "$TEST_LOG_DIR/t3.log" "$TEST_LOG_DIR/t2.log" "$TEST_LOG_DIR/t2-checks.log"
FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_SYSCTL_TEST_VALUES="kern.boottime=$T3BOOT" ORCH_HOST_OS=Darwin fleet dispatch u1 >/dev/null 2>"$WORK/t3-1.err"; rc=$?
t3n() { grep -c "^$1 $2 " "$TEST_LOG_DIR/t3.log" 2>/dev/null || true; }
check "좌석 한도: 틱은 0 으로 끝난다" "$rc" "0"
check "좌석 한도: 대기 후보는 전용 행 한 번과 router-shift 한 번, 사유는 대기" \
  "$(t3n seat-limit-recall F1):$(t3n router-shift F1):$(grep '^seat-limit-recall F1 ' "$TEST_LOG_DIR/t3.log" | cut -d' ' -f3):$(grep '^router-shift F1 ' "$TEST_LOG_DIR/t3.log" | cut -d' ' -f3)" \
  "1:1:사유=대기:대기"
check "좌석 한도: 상한 뒤 기동 없는 런은 사유 상한으로 부른다" \
  "$(grep '^seat-limit-recall F2 ' "$TEST_LOG_DIR/t3.log" | cut -d' ' -f3):$(grep '^router-shift F2 ' "$TEST_LOG_DIR/t3.log" | cut -d' ' -f3)" "사유=상한:상한"
check "좌석 한도: 어느 런에도 재진입 행은 쓰지 않는다" "$(grep -c '^reentry ' "$TEST_LOG_DIR/t3.log" || true)" "0"
check "좌석 한도: router-shift 는 좌석 레인의 CLAUDE_CONFIG_DIR 로 낸다" \
  "$(grep '^router-shift F1 ' "$TEST_LOG_DIR/t3.log" | sed -n 's/.*CLAUDE_CONFIG_DIR=\([^ ]*\) .*/\1/p')" "$H_CC"
check "좌석 한도: 다룬 공백의 열쇠를 .gap 표지에 남긴다" "$(cat "$PACE/reentry/F1.gap" 2>/dev/null)" "$T3_HO_AT/-"
check "좌석 한도: 재개 시각 전의 계정 이전 대기는 후보가 아니다" "$(grep -c -E '^[a-z-]+ F3 ' "$TEST_LOG_DIR/t3.log" || true)" "0"
check "좌석 한도: 재개 시각이 지난 대기는 증거 없이도 한 번 부르고, 미래 대기에서 사슬이 끝난다" \
  "$(t3n seat-limit-recall F4):$(t3n router-shift F4)" "1:1"
check "좌석 한도: 곧바로 돌아오는 대기는 두 번째에서 사슬을 멈춘다" "$(t3n router-shift F5)" "2"
check "좌석 한도: 판정이 rc 2 여도 증거 줄이 있으면 후보가 되어 부른다" \
  "$(t3n seat-limit-recall F6):$(t3n router-shift F6)" "1:1"
check "좌석 한도: 정산 뒤 낼 사유가 없으면 행도 호출도 .gap 표지도 없다" \
  "$(t3n seat-limit-recall F7):$(t3n router-shift F7):$( [ -e "$PACE/reentry/F7.gap" ] && printf marked || printf none)" "0:0:none"
check "좌석 한도: 잠금 사이에 쓰인 미래 대기는 잠금 뒤 재확인이 막는다" \
  "$(t3n seat-limit-recall F8):$(t3n router-shift F8):$( [ -e "$PACE/reentry/F8.gap" ] && printf marked || printf none)" "0:0:none"
t3w() { printf '%s:%s' "$(grep -c "^watch $1\$" "$TEST_LOG_DIR/t2.log" 2>/dev/null || true)" "$(grep -c "^checks $1\$" "$TEST_LOG_DIR/t2-checks.log" 2>/dev/null || true)"; }
check "좌석 한도: 워처도 폴러도 살아 있지 않은 런에는 둘 다 한 번씩 띄운다" "$(t3w F1)" "1:1"
check "좌석 한도: 워처와 폴러가 살아 있는 런에는 아무것도 더 띄우지 않고 부른다" "$(t3w FA):$(t3n router-shift FA)" "0:0:1"
check "좌석 한도: 워처만 살아 있는 런에는 폴러만 띄운다" "$(t3w FB)" "0:1"
check "좌석 한도: 폴러만 살아 있는 런에는 워처만 띄운다" "$(t3w FC)" "1:0"
check "좌석 한도: watch.pid 가 워처가 아닌 프로세스를 가리키면 워처로 보지 않는다" "$(t3w FD)" "1:1"
check "좌석 한도: checks.pid 가 폴러가 아닌 프로세스를 가리키면 폴러로 보지 않는다" "$(t3w FE)" "0:1"
check "좌석 한도: 워처가 살아 있어도 이 잡의 master 관찰 자식은 띄운다" \
  "$( [ -e "$WORK/xdg/cc-cmds/run/FA/master-watch.log" ] && printf 있음 || printf 없음):$( [ -e "$WORK/xdg/cc-cmds/run/FB/master-watch.log" ] && printf 있음 || printf 없음)" "있음:있음"
unset -f t3w
check "좌석 한도: 부팅 표지는 읽지도 옮기지도 않는다" \
  "$(cat "$PACE/reentry/F1.boot" 2>/dev/null)" "$T3BOOT"
for p in P1 P2 P3 P4 P5 P6 P7 P8 P9 PA PB PC; do
  check "좌석 한도: 술어 하나가 빠진 런($p)에는 스냅숏도 행도 호출도 없다" "$(grep -c -E "^[a-z-]+ $p " "$TEST_LOG_DIR/t3.log" || true)" "0"
done
check "좌석 한도: 계기를 돌린 틱은 백로그를 집지 않는다" "$(backlog_status t3h)" "pending"
check "좌석 한도: 런마다의 점유는 풀려 있다" "$(ls -d "$PACE"/reentry/*.lock 2>/dev/null | count_lines /dev/stdin)" "0"
t3_before=$(count_lines "$TEST_LOG_DIR/t3.log")
FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_SYSCTL_TEST_VALUES="kern.boottime=$T3BOOT" ORCH_HOST_OS=Darwin fleet dispatch u1 >/dev/null 2>"$WORK/t3-2.err"
check "좌석 한도: 두 번째 틱은 아무 런도 다시 부르지 않는다 (새 대기는 재개 전, 새 handoff 없는 공백은 이미 다룸)" \
  "$(( $(count_lines "$TEST_LOG_DIR/t3.log") - t3_before ))" "0"
check "좌석 한도: 두 번째 틱은 백로그로 간다" "$(backlog_status t3h)" "done"
# The trigger left the `.boot` marker of the old boot alone, so the next boot's
# re-entry still takes a run it cuts.
T3BOOT2=$(( T3BOOT + 60 ))
FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_SYSCTL_TEST_VALUES="kern.boottime=$T3BOOT2" ORCH_HOST_OS=Darwin fleet dispatch u1 >/dev/null 2>"$WORK/t3-3.err"
check "좌석 한도: 그 뒤의 부팅 재진입은 막히지 않는다" \
  "$(grep -c '^reentry F5 사유=대기 ' "$TEST_LOG_DIR/t3.log" || true):$(cat "$PACE/reentry/F5.boot" 2>/dev/null)" "1:$T3BOOT2"
kill "$t3_relay" "$t3_watch" "$t3_poll" "$t3_other" 2>/dev/null || true
rm -rf "$WORK"/xdg/cc-cmds/run/F? "$WORK"/xdg/cc-cmds/run/P? "$T3L"

# The real gate, not the fake: the functions the tick lifts from `fleet.sh` run
# against the gate this tree ships, so the two cannot drift apart unseen.
fo_fn() { awk -v n="$1" '$0 == n "() {" {p=1} p {print} p && /^}$/ {exit}' "$ORCH/fleet.sh"; }
t3r_run() {
  # t3r_run <run-id> <guard line or -> <row or -> — a run pinned to the real gate.
  local rd="$WORK/xdg/cc-cmds/run/$1"
  t2_run "$1" "$T2_LAUNCH" "$T3_WAIT"
  printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$WORK/t2man/$1.plan.md" "$ORCH/gate.sh" > "$rd/seat-call"
  [ "$2" = "-" ] || printf '%s\n' "$2" > "$rd/routing-guard"
  [ "$3" = "-" ] || printf '%s\n' "$3" >> "$WORK/t2man/$1.plan.md"
}
t3r_probe() {
  local out rc=0
  out=$(bash -c "$(fo_fn fleet_failover_gate_probe)"'
    fleet_failover_gate_probe "$1"' _ "$WORK/xdg/cc-cmds/run/$1") || rc=$?
  printf '%s:%s' "$rc" "$out"
}
T3R_ROW='- `계정 이전 허용` | 계정=acct-a'
t3r_run RA 1 "$T3R_ROW"
check "실제 게이트: 프로브는 대기 판독과 증거 줄을 돌려준다" "$(t3r_probe RA)" "0:1$(printf '\t')-"
t3r_run RB 1 -
check "실제 게이트: 이전 허용 행이 없는 런은 프로브 rc 3 이다" "$(t3r_probe RB)" "3:"
printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$WORK/missing.plan.md" "$ORCH/gate.sh" > "$WORK/xdg/cc-cmds/run/RB/seat-call"
check "실제 게이트: 입력을 못 얻은 런은 프로브 rc 2 다" "$(t3r_probe RB)" "2:"
# `fleet_failover_allowed` reads the same answer off the files as the gate's own
# predicate, for every shape of the guard record.
t3r_same() {
  local rd="$WORK/xdg/cc-cmds/run/$1" a=no b=no
  bash -c "$(fo_fn fleet_failover_allowed)"'
    fleet_failover_allowed "$1"' _ "$rd" 2>/dev/null && a=yes
  bash -c 'CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null >/dev/null 2>&1; gate_failover_inputs "$2" && run_failover_allowed' _ "$ORCH/gate.sh" "$rd" >/dev/null 2>&1 && b=yes
  printf '%s:%s' "$a" "$b"
}
t3r_run RC 1 "$T3R_ROW"
check "실제 게이트: 가드 1 과 행이 있으면 둘 다 이전 허용 런이다" "$(t3r_same RC)" "yes:yes"
t3r_run RD 0 "$T3R_ROW"
check "실제 게이트: 가드 0 이면 둘 다 아니다" "$(t3r_same RD)" "no:no"
t3r_run RE - "$T3R_ROW"
check "실제 게이트: 가드 기록이 없으면 둘 다 아니다" "$(t3r_same RE)" "no:no"
t3r_run RF ' 1 ' "$T3R_ROW"
check "실제 게이트: 가드 앞뒤 공백은 둘 다 같게 읽는다" "$(t3r_same RF)" "yes:yes"
t3r_run RG 1 -
check "실제 게이트: 행이 없으면 둘 다 아니다" "$(t3r_same RG)" "no:no"
rm -rf "$WORK"/xdg/cc-cmds/run/R?

# --- the backlog run carries `host-started` before the driver -------------------
d_fresh d-hs hs1
fleet dispatch u1 >/dev/null 2>&1
check "예약 런: 가짜 run.sh 가 불릴 때 host-started 가 이미 있다" "$(cat "$TEST_LOG_DIR/hs.log" 2>/dev/null)" "host-started R1 yes"
rm -rf "$RUNDIR"

# --- follow-up judgments: the scan (1d), the session and the start (2c) ---------
# A copy of the fixture beside the follow-up helper, its own fake gate and a fake
# re-kickoff helper. The fake gate logs every call with the re-entry marker it
# carried; its `router-shift` calls the fake CLI as a launched shift, which
# appends the launch row, and the run then ends with `done`. A call that carries
# no marker is one the real gate would raise a banner on.
SO="$WORK/sorch"; mkdir -p "$SO"
cp "$FX"/*.sh "$FX/fleet-agent.plist.in" "$SO/"
cp "$ORCH/successor.sh" "$ORCH/pin.sh" "$SO/"
cat > "$SO/rekick.sh" <<'EOF'
#!/usr/bin/env bash
printf 'rekick %s\n' "$*" >> "$TEST_LOG_DIR/rekick.log"
printf 'cc-rekick v1\n판정\t금지\n금지선\tL5\t시험 픽스처\n'
EOF
cat > "$SO/claude" <<'EOF'
#!/usr/bin/env bash
printf 'cli %s\n' "$*" >> "$TEST_LOG_DIR/cli.log"
printf -- '- `교대 기동` | 서수=1\n- `handoff` | 교대=1 | 사유=중단 | 대상=infra\n' >> "$TEST_S_LEDGER"
EOF
cat > "$SO/gate.sh" <<'EOF'
#!/usr/bin/env bash
verb=$1; shift
man=""; kind=""; first=""
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) man=$2; shift 2 ;;
    --kind) kind=$2; shift 2 ;;
    --) shift; first=${1:-}; break ;;
    *) shift ;;
  esac
done
rid=$(sed -n 's/.*run-id=\([^;]*\);.*/\1/p' "$man" | sed -n '1p')
rd="$XDG_STATE_HOME/cc-cmds/run/$rid"
led="$TEST_S_BASE/docs/pipeline-run/$rid.md"
files=""
for f in host-started ends-on-done seat-call; do [ -e "$rd/$f" ] && files="${files}1" || files="${files}0"; done
printf '%s %s %s REENTRY=%s CFG=%s FILES=%s\n' "${kind:-$verb}" "$rid" "${first:--}" "${CC_PIPELINE_REENTRY:-}" "${CLAUDE_CONFIG_DIR:-}" "$files" >> "$TEST_LOG_DIR/s.log"
printf '%s|%s|%s\n' "${CC_RUN_LAUNCH_RUN_ID:-}" "${CC_RUN_LAUNCH_AUTHORIZED_AT:-}" "${CC_RUN_LAUNCH_CLASS:-}" >> "$TEST_LOG_DIR/s-launch.log"
case "$verb:$kind" in
  snapshot:)
    mkdir -p "$rd"
    [ -e "$rd/config-dir" ] || printf '%s\n' "$CLAUDE_CONFIG_DIR" > "$rd/config-dir"
    [ -e "$rd/ledger-path" ] || printf '%s\n' "$led" > "$rd/ledger-path"
    # A manifest the gate refuses.
    [ "${TEST_S_SNAPFAIL:-}" != "$rid" ] || exit 3
    # A run that opens with its own copy, and with TEST_S_GEN=2 one the opening
    # call already moved to a second copy.
    if [ "${TEST_S_PIN:-}" = "$rid" ]; then
      for d in plugin ${TEST_S_GEN:+"plugin.g$TEST_S_GEN"}; do
        mkdir -p "$rd/$d/cc-cmds/orchestrator"
        cp "$(dirname "$0")"/*.sh "$rd/$d/cc-cmds/orchestrator/"
      done
      printf 'plugin-dir\t%s\n' "$rd/plugin/cc-cmds" > "$rd/plugin-pin"
      [ -z "${TEST_S_GEN:-}" ] || printf 'generation\t%s\nplugin-dir\t%s\n' "$TEST_S_GEN" "$rd/plugin.g$TEST_S_GEN/cc-cmds" > "$rd/plugin-generation"
    fi
    printf '{"H":"h-%s"}\n' "$rid" ;;
  act:router-shift)
    # A first shift the gate refuses: no launch row, no end, and in the ledger
    # the one row TEST_S_ROW names.
    if [ "${TEST_S_REFUSE:-}" = "$rid" ]; then
      [ -z "${TEST_S_ROW:-}" ] || printf '%s\n' "$TEST_S_ROW" >> "$led"
      exit 3
    fi
    TEST_S_LEDGER="$led" "$TEST_CLI" -p "/cc-cmds:autopilot-router-shift $man"
    date -u +%FT%TZ > "$rd/done" ;;
esac
exit 0
EOF
# The watcher of a run the host starts: it also logs the re-entry marker it
# inherited, which must be none.
cat > "$SO/watch.sh" <<'EOF'
#!/usr/bin/env bash
printf 'watch %s\n' "$*" >> "$TEST_LOG_DIR/watch.log"
printf 'watch REENTRY=%s\n' "${CC_PIPELINE_REENTRY:-}" >> "$TEST_LOG_DIR/watch-env.log"
EOF
chmod +x "$SO"/*.sh "$SO/claude"
export TEST_CLI="$SO/claude" TEST_S_BASE="$WT_MAIN"
SPR="$WT_MAIN/docs/pipeline-run"; mkdir -p "$SPR"
s_manifest() {
  # s_manifest <run-id> — a manifest with a home target and the consent row.
  printf '<!-- cc-run-manifest v1; run-id=%s; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n\n- `target` | 별칭=infra | 메인 워크트리=%s | 홈=예 | 절단점=머지\n- `재킥오프` | 동의=예\n' \
    "$1" "$WT" "$DOC_SHA" "$WT" > "$SPR/$1.plan.md"
}
s_opened() {
  # s_opened <source> <follow-up> <home> — a source the host judged `열었음`,
  # its follow-up's manifest written and not started.
  local rd="$WORK/xdg/cc-cmds/run/$1"
  mkdir -p "$rd" "$PACE/successor/$1"
  printf '%s\n' "$3" > "$rd/config-dir"
  s_manifest "$2"
  jq -n --arg s "$1" --arg f "$2" --arg b "$WT_MAIN" --arg t "$(iso $(( NOW - 600 )))" '
    {schema: "cc-successor v1", "원천": $s, "원장": ($b + "/docs/pipeline-run/" + $s + ".md"),
     "매니페스트": ($b + "/docs/pipeline-run/" + $s + ".plan.md"), "베이스": $b,
     "상태": "열었음", "대기 종류": null, "다시 볼 시각": null, "담당": "호스트", "세션": "host-1",
     "사유": null, "근거": "x", "질문": null, "후속": $f, "기동": "대기", "시도": 0,
     "처음 시각": $t, "갱신 시각": $t}' > "$PACE/successor/$1/record.json"
}
s_ended() {
  # s_ended <run-id> <home> — a run that ended with the consent row, no record.
  local rd="$WORK/xdg/cc-cmds/run/$1"
  mkdir -p "$rd" "$PACE/successor"; s_manifest "$1"
  # The helper's application time, before this run ended: a run that ended
  # before it is never a candidate.
  [ -e "$PACE/successor/applied-at" ] || iso $(( NOW - 3600 )) > "$PACE/successor/applied-at"
  printf '# 파이프라인 런 %s\n' "$1" > "$SPR/$1.md"
  printf '%s\n' "$SPR/$1.md" > "$rd/ledger-path"
  printf '%s\n' "$2" > "$rd/config-dir"
  : > "$rd/host-started"
  date -u +%FT%TZ > "$rd/done"
}
# Each of these ticks scans: the mark of the scan before it is taken away, since a
# scan that finds a recent one is passed over.
sfleet() {
  rm -f "$PACE/successor/last-scan"
  FLEET_UNDER_TEST="$SO/fleet.sh" FLEET_REENTRY_PAUSE_TEST_SECONDS=0 CC_CMDS_ATTENTION_ROOT="$WORK/attn" fleet dispatch "$@"
}
mkdir -p "$WORK/attn/status"
s_rec() { jq -r --arg k "$2" '.[$k] // ""' "$PACE/successor/$1/record.json" 2>/dev/null; }

# (R2) THE HOST STARTS THE FOLLOW-UP IT OPENED, through the shift chain.
d_fresh d-succ sb1
s_opened SA1 SN1 "$H1"
sfleet u1 >/dev/null 2>"$WORK/succ-1.err"; rc=$?
check "후속 기동: 틱은 0 으로 끝난다" "$rc" "0"
check "후속 기동: 가짜 CLI 가 교대로 한 번 이상 불린다" "$( [ "$(count_lines "$TEST_LOG_DIR/cli.log")" -ge 1 ] && printf yes || printf no)" "yes"
check "후속 기동: 첫 교대의 사유는 상한이다" "$(grep '^router-shift SN1 ' "$TEST_LOG_DIR/s.log" | sed -n '1p' | cut -d' ' -f3)" "상한"
check "후속 기동: 교대 호출은 재진입 표지를 단다" \
  "$(grep '^router-shift SN1 ' "$TEST_LOG_DIR/s.log" | sed -n '1p' | sed -n 's/.* REENTRY=\([^ ]*\) .*/\1/p')" "SN1@successor"
check "후속 기동: 표지 없는 게이트 호출(배너 호출)은 0회다" "$(grep -c '^[a-z-]* SN1 .* REENTRY= ' "$TEST_LOG_DIR/s.log" || true)" "0"
check "후속 기동: 교대 호출 때 host-started·ends-on-done·seat-call 이 있다" \
  "$(grep '^router-shift SN1 ' "$TEST_LOG_DIR/s.log" | sed -n '1p' | sed -n 's/.* FILES=\(.*\)$/\1/p')" "111"
check "후속 기동: seat-call 은 게이트가 쓰는 다섯 키다" \
  "$(cut -d= -f1 "$WORK/xdg/cc-cmds/run/SN1/seat-call" | tr '\n' ' ')" "manifest target gate cutpoint surface "
check "후속 기동: 원천 기록의 기동은 예다" "$(s_rec SA1 기동)" "예"
check "후속 기동: 스냅샷만 기동 값 셋을 받고 교대 호출은 받지 않는다" \
  "$(LC_ALL=C sort -u "$TEST_LOG_DIR/s-launch.log")" "$(printf 'SN1|%s|사람\n||' "$(iso "$NOW")")"
check "후속 기동: 기동한 런의 v2 기록은 후속·사람 이고 done 이다" \
  "$(v2_of SN1 '[.origin, .class, .mode, .source, .status, .dispatched_lane] | join("/")')" "후속/사람/router/SA1/done/u1"
check "후속 기동: 입장 판정의 허락 행을 남긴다" \
  "$(awk -F'\t' '$3 == "SN1" { print $2 "/" $4 "/" $5 }' "$PACE/admission.tsv")" "허락/사람/후속"
check "후속 기동: 이 틱은 백로그를 시작하지 않는다" "$(backlog_status sb1)" "pending"
check "후속 기동: 감시자를 띄운다" "$(grep -c "^watch .*/SN1 " "$TEST_LOG_DIR/watch.log" || true)" "1"
check "후속 기동: 원천에 기동 시각과 후속 id 한 줄을 남긴다" \
  "$(count_lines "$PACE/successor/SA1/start.launches"):$(cut -f2 "$PACE/successor/SA1/start.launches")" "1:SN1"
# The next tick's scan takes the follow-up that ended as a candidate of its own.
sfleet u1 >/dev/null 2>"$WORK/succ-2.err"
check "후속 기동: 끝난 후속은 다음 틱의 scan 이 판정해 기록이 한 건 생긴다" "$(s_rec SN1 원천)" "SN1"
check "후속 기동: 다음 틱은 같은 후속을 다시 기동하지 않는다" "$(grep -c '^router-shift SN1 ' "$TEST_LOG_DIR/s.log" || true)" "1"

# A follow-up whose run a seat already started: only the record moves.
d_fresh d-succ2 sb2
s_opened SA2 SN2 "$H1"
mkdir -p "$WORK/xdg/cc-cmds/run/SN2"
printf 'manifest=%s\ntarget=infra\ngate=%s\ncutpoint=머지\nsurface=워크트리쓰기\n' "$SPR/SN2.plan.md" "$SO/gate.sh" > "$WORK/xdg/cc-cmds/run/SN2/seat-call"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 좌석이 이미 기동한 후속은 기동 표시만 하고 호출하지 않는다" \
  "$(s_rec SA2 기동):$(cat "$TEST_LOG_DIR/s.log" 2>/dev/null | grep -c ' SN2 ' || true)" "예:0"

# `seat-call` names the copy the run runs now.
d_fresh d-succ-pin1 sb2p
s_opened SA2P SN2P "$H1"
TEST_S_PIN=SN2P sfleet u1 >/dev/null 2>&1
check "후속 기동: 사본이 하나인 런의 seat-call 은 그 사본의 게이트를 적는다" \
  "$(sed -n 's/^gate=//p' "$WORK/xdg/cc-cmds/run/SN2P/seat-call" 2>/dev/null)" \
  "$WORK/xdg/cc-cmds/run/SN2P/plugin/cc-cmds/orchestrator/gate.sh"
d_fresh d-succ-pin2 sb2g
s_opened SA2G SN2G "$H1"
TEST_S_PIN=SN2G TEST_S_GEN=2 sfleet u1 >/dev/null 2>&1
check "후속 기동: 여는 호출이 새 사본으로 옮긴 런의 seat-call 은 새 사본의 게이트를 적는다" \
  "$(sed -n 's/^gate=//p' "$WORK/xdg/cc-cmds/run/SN2G/seat-call" 2>/dev/null)" \
  "$WORK/xdg/cc-cmds/run/SN2G/plugin.g2/cc-cmds/orchestrator/gate.sh"
check "후속 기동: 새 사본의 게이트로 교대를 부른다" "$(grep -c '^router-shift SN2G ' "$TEST_LOG_DIR/s.log" || true)" "1"

# The switch turns the scan, the session and the start off.
d_fresh d-succ3 sb3
s_opened SA3 SN3 "$H1"
s_ended SE3 "$H1"
: > "$PACE/successor.off"
sfleet u1 >/dev/null 2>&1
check "스위치: successor.off 면 기동도 판정도 없다" \
  "$(s_rec SA3 기동):$( [ -e "$PACE/successor/SE3/record.json" ] && printf rec || printf none)" "대기:none"
check "스위치: scan 은 로그 한 줄을 남긴다" "$(grep -c 'successor.off 가 있어 호스트 자동 판정을 하지 않는다' "$PACE/successor-scan.log" || true)" "1"
check "스위치: 스위치만 켠 틱은 백로그로 간다" "$(backlog_status sb3)" "done"
rm -f "$PACE/successor.off"

# (1d) runs before eligibility, and on every run whichever account it ran on.
d_fresh d-succ4 sb4
s_ended SE4 "$H_CC"
s_ended SF4 "$H2"
fleet_cc() {
  rm -f "$PACE/successor/last-scan"
  FLEET_UNDER_TEST="$SO/fleet.sh" CC_CMDS_ATTENTION_ROOT="$WORK/attn" fleet dispatch cc
}
fleet_cc >/dev/null 2>"$WORK/succ-4.err"
check "scan: 부적격 레이블의 틱도 scan 을 돌린다" \
  "$(grep -c '부적격' "$WORK/succ-4.err" || true):$(s_rec SE4 원천)" "1:SE4"
check "scan: 다른 레이블 계정의 런도 판정한다" "$(s_rec SF4 원천)" "SF4"
check "scan: 훑은 시각을 남긴다" "$( [ -s "$PACE/successor/last-scan" ] && printf yes || printf no)" "yes"
check "scan: 모델 없는 판정은 재킥오프 보조를 원천 베이스에서 부른다" "$(grep -c "^rekick judge --prev SE4 --base $WT_MAIN" "$TEST_LOG_DIR/rekick.log" || true)" "1"

# (2c) THE SESSION: capped at two launches, never beside a live seat, and a tick
# that started nothing goes on to the backlog.
s_session() {
  # s_session <source> <home> [seat session] — a `세션 판단` record whose run
  # has no seat (`host-started`), or a live seat when one is named.
  local rd="$WORK/xdg/cc-cmds/run/$1"
  mkdir -p "$rd" "$PACE/successor/$1"
  printf '%s\n' "$2" > "$rd/config-dir"
  if [ -n "${3:-}" ]; then
    printf '%s\n' "$3" > "$rd/session-lineage"
    printf '{"last_activity_ms": %s}\n' "$(( $(date -u +%s) * 1000 ))" > "$WORK/attn/status/$3.json"
  else
    : > "$rd/host-started"
  fi
  jq -n --arg s "$1" --arg b "$WT_MAIN" --arg t "$(iso $(( NOW - 600 )))" '
    {schema: "cc-successor v1", "원천": $s, "원장": ($b + "/docs/pipeline-run/" + $s + ".md"),
     "매니페스트": ($b + "/docs/pipeline-run/" + $s + ".plan.md"), "베이스": $b,
     "상태": "대기 중", "대기 종류": "세션 판단", "다시 볼 시각": null, "담당": "호스트", "세션": "host-1",
     "사유": null, "근거": null, "질문": null, "후속": null, "기동": null, "시도": 0,
     "처음 시각": $t, "갱신 시각": $t}' > "$PACE/successor/$1/record.json"
}
# A judgment session that gives the claim back with the record unsettled.
cat > "$SO/claude-release" <<EOF
#!/usr/bin/env bash
src=\${2##* }
printf 'sess %s\n' "\$src" >> "\$TEST_LOG_DIR/sess.log"
bash "$SO/successor.sh" release --source "\$src" >/dev/null 2>&1
EOF
chmod +x "$SO/claude-release"
sfleet_s() { CC_CLAUDE_BIN="$SO/claude-release" sfleet "$@"; }
d_fresh d-succ5 sb5
s_session SB5 "$H1"
sfleet_s u1 >/dev/null 2>&1
check "판정 세션: 첫 틱은 세션을 띄우고 백로그를 시작하지 않는다" "$(grep -c '^sess SB5$' "$TEST_LOG_DIR/sess.log" 2>/dev/null || true):$(backlog_status sb5)" "1:pending"
sfleet_s u1 >/dev/null 2>&1
check "판정 세션: 반납한 자식이면 다음 틱이 한 번 더 띄운다" "$(grep -c '^sess SB5$' "$TEST_LOG_DIR/sess.log" || true)" "2"
sfleet_s u1 >/dev/null 2>&1
check "판정 세션: 두 번 띄운 기록에는 셋째 세션이 없다" "$(grep -c '^sess SB5$' "$TEST_LOG_DIR/sess.log" || true)" "2"
check "판정 세션: 띄울 것이 없는 틱은 백로그로 간다" "$(backlog_status sb5)" "done"

# Both sessions of an ended run were cut with their ticks: the scan settles the
# record instead of leaving it waiting for a third.
d_fresh d-succ5b sb5b
s_ended SC5 "$H1"
s_session SC5 "$H1"
printf 'a\tx\nb\tx\n' > "$PACE/successor/SC5/session.launches"
sfleet_s u1 >/dev/null 2>&1
check "판정 세션: 두 번 띄우고도 정해지지 않은 기록은 다음 scan 이 판정 누락으로 닫는다" \
  "$(s_rec SC5 상태):$(s_rec SC5 사유):$(grep -c '^sess SC5$' "$TEST_LOG_DIR/sess.log" 2>/dev/null || true)" "판정 누락:판정 세션 실패:"

d_fresh d-succ6 sb6
s_session SB6 "$H1" seat-sb6
sfleet_s u1 >/dev/null 2>&1
check "판정 세션: 좌석이 살아 있는 런에는 세션을 띄우지 않고 백로그로 간다" \
  "$(grep -c '^sess SB6$' "$TEST_LOG_DIR/sess.log" 2>/dev/null || echo 0):$(backlog_status sb6)" "0:done"

# (2c) THE START: a start that started nothing goes on to the backlog.
d_fresh d-succ7 sb7
s_opened SA7 SN7 "$H1"
rm -f "$SPR/SN7.plan.md"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 기동하지 못한 틱은 기동 대기를 두고 백로그로 간다" "$(s_rec SA7 기동):$(backlog_status sb7)" "대기:done"

# A follow-up whose manifest the gate refuses goes back to the queue once with
# nothing left behind, is parked at the second failure, and holds no follow-up
# behind it back.
d_fresh d-succ7b sb7b
s_opened SA7b SN7b "$H1"
s_opened SB7b SF7b "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7b" "$SPR/SN7b.md"
TEST_S_SNAPFAIL=SN7b sfleet u1 >/dev/null 2>&1
check "후속 기동: 스냅샷이 거절된 후속은 교대도 흔적도 없이 대기열로 돌아간다" \
  "$(v2_of SN7b '.status + "/" + (.launch_attempts | tostring)'):$(grep -c '^router-shift SN7b ' "$TEST_LOG_DIR/s.log" || true):$(cd "$WORK/xdg/cc-cmds/run/SN7b" && ls | tr '\n' ' '):$( [ -e "$SPR/SN7b.md" ] && printf ledger || printf none):$(count_lines "$PACE/successor/SA7b/start.launches")" \
  "pending/1:0:config-dir :none:1"
printf '# 있던 원장\n' > "$SPR/SN7b.md"
TEST_S_SNAPFAIL=SN7b sfleet u1 >/dev/null 2>&1
check "후속 기동: 앞선 기록이 대기열에 있어도 뒤의 후속은 바로 기동한다" \
  "$(v2_of SF7b .status):$(s_rec SB7b 기동):$(awk -F'\t' '$3 == "SF7b" { print $2 "/" $12 }' "$PACE/admission.tsv")" "done:예:허락/자리남음"
TEST_S_SNAPFAIL=SN7b sfleet u1 >/dev/null 2>&1
check "후속 기동: 두 번째 실패는 보류 launch-failed 다" "$(v2_of SN7b '.status + " " + .park_reason')" "parked launch-failed"
check "후속 기동: 스냅샷이 거절돼도 전부터 있던 원장은 지우지 않는다" "$(cat "$SPR/SN7b.md" 2>/dev/null)" "# 있던 원장"
TEST_S_SNAPFAIL=SN7b sfleet u1 >/dev/null 2>&1
check "후속 기동: 그 뒤의 후속은 한 번만 기동돼 있다" \
  "$(v2_of SF7b .status):$(s_rec SB7b 기동):$(grep -c '^router-shift SF7b ' "$TEST_LOG_DIR/s.log" || true)" "done:예:1"

# A first shift that was refused leaves `기동=예` and no launch row: the next
# tick starts it again, and two starts are all there are.
d_fresh d-succ7c sb7c
s_opened SA7c SN7c "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7c" "$SPR/SN7c.md"
s_got=""
for s_i in 1 2 3; do
  TEST_S_REFUSE=SN7c sfleet u1 >/dev/null 2>&1
  s_got="$s_got$(s_rec SA7c 기동):$(grep -c '^router-shift SN7c ' "$TEST_LOG_DIR/s.log" || true):$(count_lines "$PACE/successor/SA7c/start.launches") "
done
check "후속 기동: 첫 교대가 거절된 후속은 한 번 더 기동하고 셋째는 없다" "$s_got" "예:1:1 예:2:2 예:2:2 "
check "후속 기동: 더 기동하지 않는 틱은 백로그로 간다" "$(backlog_status sb7c)" "done"
d_fresh d-succ7d sb7d
s_opened SA7d SN7d "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7d" "$SPR/SN7d.md"
TEST_S_REFUSE=SN7d sfleet u1 >/dev/null 2>&1
sfleet u1 >/dev/null 2>&1
check "후속 기동: 다시 기동한 후속은 교대가 뜨고, 그 뒤로는 기동하지 않는다" \
  "$(grep -c '^- `교대 기동` ' "$SPR/SN7d.md" || true):$(sfleet u1 >/dev/null 2>&1; count_lines "$PACE/successor/SA7d/start.launches")" "1:2"

# The two starts are each follow-up's own: one opened after another that was
# refused twice still starts.
d_fresh d-succ7e sb7e
s_opened SA7e SN7e "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7e" "$SPR/SN7e.md"
printf 'x\tSN7old\ny\tSN7old\n' > "$PACE/successor/SA7e/start.launches"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 앞 후속이 두 번 거절됐어도 새로 연 후속은 기동한다" \
  "$(s_rec SA7e 기동):$(grep -c '^router-shift SN7e ' "$TEST_LOG_DIR/s.log" || true)" "예:1"

# A first shift that stopped on an account-failover wait is a start that stood:
# its record is done, and the restart waits for the row's time.
d_fresh d-succ7f sb7f
s_opened SA7f SN7f "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7f" "$SPR/SN7f.md"
s_wait_row() { printf -- '- `계정 이전` | 서수=1 | 좌석 레인=cc | 증거=사용량 | 결과=대기 | 레인=- | 계정=- | 재개 시각=%s | 후보=acct-a:소진 | 기록 시각=%s\n' "$(iso "$1")" "$(iso $(( NOW - 600 )))"; }
TEST_S_REFUSE=SN7f TEST_S_ROW=$(s_wait_row $(( $(date -u +%s) + 3600 ))) sfleet u1 >/dev/null 2>&1
check "후속 기동: 첫 교대가 계정 이전 대기로 멈춘 기록은 done 이고 원장이 남는다" \
  "$(v2_of SN7f .status):$( [ -e "$SPR/SN7f.md" ] && printf ledger || printf none)" "done:ledger"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 계정 이전 대기의 재개 시각 전에는 다시 기동하지 않는다" \
  "$(grep -c '^router-shift SN7f ' "$TEST_LOG_DIR/s.log" || true):$(count_lines "$PACE/successor/SA7f/start.launches")" "1:1"
s_wait_row $(( $(date -u +%s) - 60 )) >> "$SPR/SN7f.md"
printf '후속\tother\n세션\tperson-1\n' > "$PACE/successor/SA7f/commit.1"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 재개 시각이 지나도 새 개설 표지가 있으면 다시 기동하지 않는다" \
  "$(grep -c '^router-shift SN7f ' "$TEST_LOG_DIR/s.log" || true):$(count_lines "$PACE/successor/SA7f/start.launches")" "1:1"
rm -f "$PACE/successor/SA7f/commit.1"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 재개 시각이 지나고 새 표지가 없으면 다시 기동한다" \
  "$(grep -c '^router-shift SN7f ' "$TEST_LOG_DIR/s.log" || true):$(count_lines "$PACE/successor/SA7f/start.launches")" "2:2"

# A follow-up whose worktree was deleted is not started, and the path is not
# made again.
d_fresh d-succ7g sb7g
s_opened SA7g SN7g "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SN7g"
printf '<!-- cc-run-manifest v1; run-id=SN7g; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n- `target` | 별칭=infra | 메인 워크트리=%s | 홈=예 | 절단점=머지\n' \
  "$WORK/gone-wt" "$WT" > "$SPR/SN7g.plan.md"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 워크트리가 지워진 후속은 기동하지 않고 그 경로를 만들지 않는다" \
  "$(s_rec SA7g 기동):$( [ -e "$WORK/gone-wt" ] && printf made || printf none):$(backlog_status sb7g)" "대기:none:done"

# A follow-up a person's newer commit marker replaced is not started, even while
# the record still names it; one the newest marker names is.
d_fresh d-succ8 sb8
s_opened SA8 SN8 "$H1"
s_opened SB8 SF8 "$H1"
printf '후속\tSN8\n세션\thost-1\n' > "$PACE/successor/SA8/commit.1"
printf '후속\tSN8b\n세션\tperson-1\n' > "$PACE/successor/SA8/commit.2"
printf '후속\tSF8\n세션\thost-1\n' > "$PACE/successor/SB8/commit.1"
sfleet u1 >/dev/null 2>&1
check "후속 기동: 더 새 개설 표지로 대체된 후속은 건너뛰고 표지가 가리키는 후속을 기동한다" \
  "$(s_rec SA8 기동):$(grep -c ' SN8 ' "$TEST_LOG_DIR/s.log" || true):$(s_rec SB8 기동)" "대기:0:예"

# The switch made while a judgment session runs: the session finishes, and the
# same tick starts no follow-up. Without the switch that tick starts it.
cat > "$SO/claude-off" <<EOF
#!/usr/bin/env bash
[ -z "\${TEST_S_OFF:-}" ] || : > "\$TEST_S_OFF"
exec "$SO/claude-release" "\$@"
EOF
chmod +x "$SO/claude-off"
for s_off in "" on; do
  d_fresh "d-succ9$s_off" sb9
  s_session SB9 "$H1"
  s_opened SA9 SN9 "$H1"
  rm -rf "$WORK/xdg/cc-cmds/run/SN9"
  TEST_S_OFF="${s_off:+$PACE/successor.off}" CC_CLAUDE_BIN="$SO/claude-off" sfleet u1 >/dev/null 2>&1
  # A tick that starts nothing makes no s.log, and grep prints no count for a
  # missing file.
  touch "$TEST_LOG_DIR/sess.log" "$TEST_LOG_DIR/s.log"
  s_got="$(grep -c '^sess SB9$' "$TEST_LOG_DIR/sess.log" || true):$(s_rec SA9 기동):$(grep -c ' SN9 ' "$TEST_LOG_DIR/s.log" || true):$(backlog_status sb9)"
  if [ -z "$s_off" ]; then
    check "판정 세션: 스위치가 없으면 같은 틱이 기동 대기인 후속을 기동한다" "$(printf '%s' "$s_got" | cut -d: -f1,2)" "1:예"
  else
    check "스위치: 판정 세션이 도는 중에 켜지면 세션만 끝나고 기동하지 않는다" "$s_got" "1:대기:0:pending"
  fi
done
rm -f "$PACE/successor.off"

# A follow-up the admission refuses stands in the queue. The switch passes it
# over there, and a person's newer marker parks it; neither starts a run or
# leaves a run directory.
d_fresh d-succ10 sba
s_opened SAa SNa "$H1"
rm -rf "$WORK/xdg/cc-cmds/run/SNa" "$SPR/SNa.md"
TEST_PRESSURE=4 sfleet u1 >/dev/null 2>&1
check "후속 대기열: 메모리 압력이 위급하면 v2 기록으로 서고 기동 표시는 하지 않는다" \
  "$(v2_of SNa '.status + "/" + .origin'):$(s_rec SAa 기동):$(backlog_status sba)" "pending/후속:대기:pending"
: > "$PACE/successor.off"
sfleet u1 >/dev/null 2>"$WORK/succ-10.err"
check "후속 대기열: successor.off 면 그 기록을 넘기고 다음 머리를 본다" \
  "$(v2_of SNa .status):$(grep -c '후속 SNa 는 넘긴다' "$WORK/succ-10.err" || true):$(backlog_status sba)" "pending:1:done"
rm -f "$PACE/successor.off"
printf '후속\tother\n세션\tperson-1\n' > "$PACE/successor/SAa/commit.1"
sfleet u1 >/dev/null 2>&1
check "후속 대기열: 더 새 개설 표지로 대체된 후속은 보류 successor-replaced 다" \
  "$(v2_of SNa '.status + " " + .park_reason'):$(s_rec SAa 기동):$( [ -e "$WORK/xdg/cc-cmds/run/SNa" ] && printf dir || printf none)" \
  "parked successor-replaced:대기:none"
rm -rf "$WORK"/xdg/cc-cmds/run/S[ABCEFN]* "$SPR"

# ===========================================================================
# ADMISSION — `fleet.sh admit`, what makes a launch wait, the runs counted
# ===========================================================================
mkdir -p "$SPR"
NOW_ADM=$NOW
measured() { write_state "${1:-유지}" "${2:-1}" "${3:-0.5}" true ${4:+"$4"}; }
a_fresh() {
  # a_fresh <name> — every signal measured and normal, an empty queue, no live
  # run, and a dispatcher that ran a moment ago.
  NOW=$NOW_ADM
  fresh_pace "$1"; measured; : > "$PACE/backlog.jsonl"; clear_logs
  d_mark
}
d_mark() { printf '%s\t%s\n' "${1:-$NOW}" "${2:-v2}" > "$PACE/dispatch.mark"; }
ask() {
  # ask <run id> [<class> [<origin> [<args>…]]] — one request; a manifest a
  # dispatcher can start is written for it first.
  local id="$1" class="${2:-사람}" origin="${3:-즉시}"
  shift; [ "$#" -eq 0 ] || shift; [ "$#" -eq 0 ] || shift
  [ -e "$SPR/$id.plan.md" ] || s_manifest "$id"
  if [ "$origin" = 직접 ]; then
    fleet admit --origin 직접 --class "$class" --run-id "$id" --home "$H1" 2>>"$WORK/ask.err"
  else
    fleet admit --origin "$origin" --class "$class" --run-id "$id" --manifest "$SPR/$id.plan.md" --home "$H1" \
      --base-commit "$BASE" --doc-sha256 "$DOC_SHA" --deadline 없음 "$@" 2>>"$WORK/ask.err"
  fi
}
a_row() { awk -F'\t' -v r="$1" '$3 == r { l = $2 "/S" $6 "/C" $7 "/" $12 } END { print l }' "$PACE/admission.tsv"; }
a_put() {
  # a_put <seconds ago> <run id> — an admission row of that age.
  [ -s "$PACE/admission.tsv" ] || printf 'cc-fleet-admission v1\n' > "$PACE/admission.tsv"
  printf '%s\t허락\t%s\t사람\t즉시\t0\t2\t0\t55\t정상\t켜짐\t자리남음\n' "$(iso $(( NOW - $1 )))" "$2" >> "$PACE/admission.tsv"
}
a_got() {
  # a_got <ask args…> — the answer's first word and what the row says, without
  # the count of live runs.
  local ans
  ans=$(ask "$@")
  printf '%s:%s' "${ans%%$'\t'*}" "$(a_row "$1" | cut -d/ -f1,3,4)"
}
GO="허락:허락/C-/자리남음"
NOACC="대기:대기/C-/계정없음"
FOLLOW=(사람 후속 --source S0 --successor-base "$WT")
W5_FULL='.accounts |= map(.windows.five_hour.utilization = 0.95)'
T=$(printf '\t')

# --- no number of live runs refuses one -------------------------------------------
a_fresh a-many; seats_set W1 W2 W3 W4 W5 W6 W7 W8 W9
check "입장: 아홉 런이 일하고 있어도 허락이고 상한 열은 - 다" "$(ask A1):$(a_row A1)" "허락:허락/S9/C-/자리남음"
a_all=""
for i in 2 3 4 5; do a_all="$a_all$(ask "A$i") "; done
check "입장: 이어지는 요청도 모두 허락하고 도는 런으로 센다" "$a_all:$(a_row A5)" "허락 허락 허락 허락 :허락/S13/C-/자리남음"

# --- the answers of a launch that waits ---------------------------------------------
a_fresh a-wait; ask A1 >/dev/null
check "입장: 메모리 압력이 위급하면 대기이고 앞선 수와 기록 id 를 답한다" \
  "$(TEST_PRESSURE=4 ask A3):$(a_row A3)" "대기${T}0${T}A3:대기/S1/C-/메모리위급"
check "입장: 대기는 v2 pending 기록 하나로 남는다" \
  "$(v2_of A3 '[.status, .class, .origin, .mode, .home, .lane, .deadline, .seat_session, (.launch_attempts | tostring)] | join("|")')" \
  "pending|사람|즉시|router|$H1|-|없음|-|0"
a_rows=$(count_lines "$PACE/admission.tsv")
check "입장: 같은 런 id 의 재질문은 같은 답을 주고 기록도 판정 행도 더하지 않는다" \
  "$(ask A3)|$(ask A1)|$(count_lines "$PACE/backlog.jsonl")|$(count_lines "$PACE/admission.tsv")" "대기${T}0${T}A3|허락|1|$a_rows"
check "입장: 판정 행은 열두 필드이고 머리줄이 있다" \
  "$(sed -n '1p' "$PACE/admission.tsv"):$(awk -F'\t' 'NR > 1 { print NF }' "$PACE/admission.tsv" | sort -u)" "cc-fleet-admission v1:12"

# --- readings that are recorded and hold nothing back ----------------------------------
a_sig() { awk -F'\t' -v r="$1" '$3 == r { l = $9 "/" $10 } END { print l }' "$PACE/admission.tsv"; }
a_fresh a-press; measured 제동 1 0.5 brake
check "신호: 제동 사유 brake 는 압력으로 기록되고 막지 않는다" "$(a_got P2):$(a_sig P2)" "$GO:55/압력"
a_fresh a-press2; measured 유지 0.5 0.7
check "신호: 용량이 소진보다 작아도 막지 않는다" "$(a_got P3):$(a_sig P3)" "$GO:55/압력"
a_fresh a-press3
check "신호: 호스트 부하가 높아도 막지 않는다" "$(TEST_SYSCTL_OUT='{ 90.00 90.00 90.00 }
18' a_got P4):$(a_sig P4)" "$GO:5000/정상"
a_fresh a-press4
check "신호: 위급 아래의 메모리 압력은 막지 않는다" "$(TEST_PRESSURE=2 a_got P4b)" "$GO"

# --- readings that cannot be taken hold nothing back -------------------------------------
a_fresh a-unk; rm -f "$PACE/state.json"
check "판독 불가: 할당량을 재지 못해도 허락한다" "$(a_got P5):$(a_sig P5)" "$GO:55/-"
a_fresh a-unk2
check "판독 불가: 호스트 부하를 재지 못해도 허락한다" "$(TEST_SYSCTL_RC=1 a_got P6):$(a_sig P6)" "$GO:-/정상"
a_fresh a-unk3
check "판독 불가: 인구 조사가 없어도 허락한다" "$(TEST_CENSUS_RC=1 a_got P7)" "$GO"
a_fresh a-unk4
check "판독 불가: 메모리 압력 명령이 실패하면 찍힌 값과 상관없이 허락한다" "$(TEST_PRESSURE=4 TEST_PRESSURE_RC=1 a_got P8)" "$GO"
check "판독 불가: 메모리 압력이 숫자가 아니어도 허락한다" "$(TEST_PRESSURE='4 critical' a_got P9)" "$GO"
a_fresh a-unk5; usage_gone
check "판독 불가: 사용량 파일이 없어도 사람과 무인 모두 허락한다" "$(a_got PA) $(a_got PB "${FOLLOW[@]}")" "$GO $GO"

# --- no usable account -------------------------------------------------------------------
a_fresh a-acct; usage_write "$W5_FULL"
check "계정: 읽은 사용량으로 모든 계정이 막히면 사람도 무인도 기다린다" \
  "$(a_got C1) $(a_got C2 "${FOLLOW[@]}")" "$NOACC $NOACC"
a_fresh a-acct2; usage_write "$W5_FULL | .written_at_epoch = (\$now - 181)"
check "계정: 같은 내용이라도 낡은 사용량 파일이면 허락한다" "$(a_got C3) $(a_got C4 "${FOLLOW[@]}")" "$GO $GO"
a_fresh a-acct3; usage_write "$W5_FULL | .accounts[2].windows.five_hour.utilization = 0.10"
check "계정: 하나라도 쓸 수 있으면 허락한다" "$(a_got C5) $(a_got C6 "${FOLLOW[@]}")" "$GO $GO"
a_fresh a-acct4; usage_write "$W5_FULL | .accounts[2].windows |= del(.five_hour)"
check "계정: 창을 읽지 못한 계정은 쓸 수 있는 것으로 센다" "$(a_got C7) $(a_got C8 "${FOLLOW[@]}")" "$GO $GO"
a_fresh a-acct5; inv_write '.accounts[1:] |= map(.unattended = "disabled")'
check "계정: 레인 등록과 예약 때문에만 막히면 사람은 허락하고 무인은 기다린다" \
  "$(a_got C9) $(a_got CA "${FOLLOW[@]}")" "$GO $NOACC"
a_fresh a-acct6; usage_write "$W5_FULL | .accounts[0].windows.five_hour.utilization = 0.10"
check "계정: 남은 것이 예약 계정뿐이면 사람은 허락하고 무인은 기다린다" \
  "$(a_got CB) $(a_got CC "${FOLLOW[@]}")" "$GO $NOACC"
a_fresh a-acct7
usage_write "$W5_FULL | .accounts[0].windows.five_hour.utilization = 0.10 | .accounts[0].windows.seven_day.utilization = 1"
check "계정: 그 예약 계정의 주간 할당량까지 다 썼으면 사람도 기다린다" "$(a_got CD)" "$NOACC"
a_fresh a-acct8; usage_write "$W5_FULL"; inv_write '.accounts = []'
check "계정: 계정 목록이 비면 허락한다" "$(a_got CE) $(a_got CF "${FOLLOW[@]}")" "$GO $GO"
rm -f "$INV"
check "계정: 계정 목록이 없어도 허락한다" "$(a_got CG) $(a_got CH "${FOLLOW[@]}")" "$GO $GO"

# --- the state file of an earlier version is left alone --------------------------------------
a_fresh a-legacy
printf '{"schema":"cc-admission-state v1","cap":2,"period_start":1,"period_pressure":true,"period_binding":true}\n' > "$PACE/admission.json"
cp "$PACE/admission.json" "$WORK/admission.json.was"
ask L0 >/dev/null; TEST_PRESSURE=4 ask L9 >/dev/null
check "옛 상태 파일: 판정은 admission.json 을 바이트 그대로 둔다" \
  "$(cmp -s "$PACE/admission.json" "$WORK/admission.json.was" && printf 같다 || printf 다르다)" "같다"
a_fresh a-legacy2; ask L0 >/dev/null
check "옛 상태 파일: 없으면 만들지 않는다" "$( [ -e "$PACE/admission.json" ] && printf 있다 || printf 없다)" "없다"

# --- the runs counted: the census and the admissions together ---------------------------------
a_fresh a-seats
seats_set W1
printf '%s\t%s\t-\t-\t-\t-\t-\t-\t-\n' W2 직접작업 W3 할당량대기 W4 CI대기 W5 죽음 >> "$TEST_CENSUS"
a_put 10 W1; a_put 10 W4; a_put 10 W5; a_put 900 W6; a_put 901 W7
ask B1 >/dev/null
check "도는 런: 일하거나 할당량을 기다리는 런과, 조사에 없거나 죽음으로 읽힌 900초 안의 허락의 합집합이다" "$(a_row B1)" "허락/S5/C-/자리남음"
# A census older than the hold counts every admission after it, except the
# asking run's own.
a_fresh a-self
printf 'cc-fleet-census v1\t%s\n' "$(( NOW - 2000 ))" > "$PACE/census.tsv"
a_put 1000 Y1; a_put 1000 Y2; a_put 2001 Y3
TEST_CENSUS_RC=1 ask Y1 >/dev/null
check "도는 런: 묵은 조사 뒤의 허락은 모두 세되 묻는 런 자신의 허락은 세지 않는다" "$(a_row Y1)" "허락/S1/C-/자리남음"

# --- the switch ----------------------------------------------------------------------
a_fresh a-off; usage_write "$W5_FULL"; : > "$PACE/admission.off"
check "스위치: admission.off 면 압력이 위급하고 모든 계정이 막혀도 허락하고 판정 행을 남긴다" \
  "$(TEST_PRESSURE=4 ask F1):$(a_row F1):$(awk -F'\t' '$3 == "F1" { print $11 }' "$PACE/admission.tsv")" "허락:허락/S0/C-/스위치:꺼짐"
check "스위치: 후속도, 계정만 막힌 때도 같다" \
  "$(TEST_PRESSURE=4 a_got F2 "${FOLLOW[@]}") $(a_got F3 "${FOLLOW[@]}")" "허락:허락/C-/스위치 허락:허락/C-/스위치"

# --- the dispatcher's mark -------------------------------------------------------------
a_fresh a-mark
rm -f "$PACE/dispatch.mark"
check "디스패처: 기다릴 까닭이 없으면 표시가 없어도 사유는 자리남음 이다" "$(ask D0):$(a_row D0)" "허락:허락/S0/C-/자리남음"
usage_write "$W5_FULL"
check "디스패처: 계정이 없을 때도 표시가 없으면 즉시는 허락한다" "$(a_got D0b)" "허락:허락/C-/디스패처없음"
usage_write
export TEST_PRESSURE=4
check "디스패처: 표시가 없으면 즉시는 디스패처없음 으로 허락한다" "$(ask D1):$(a_row D1)" "허락${T}디스패처없음:허락/S2/C-/디스패처없음"
d_mark $(( NOW - 901 ))
check "디스패처: 900초보다 낡은 표시도 없는 것과 같다" "$(ask D2)" "허락${T}디스패처없음"
d_mark "$NOW" -
check "디스패처: v2 를 띄우지 못하는 사본의 표시도 없는 것과 같다" "$(ask D3)" "허락${T}디스패처없음"
check "디스패처: 재킥도 같다" "$(ask D4 사람 재킥 --source S0 --successor-base "$WT")" "허락${T}디스패처없음"
check "디스패처: 후속은 표시가 없어도 기다린다" "$(ask D5 사람 후속 --source S0 --successor-base "$WT")" "대기${T}0${T}D5"
check "디스패처: 직접은 기다리라는 답만 받고 기록을 남기지 않는다" "$(ask D6 사람 직접):$(v2_of D6 .status)" "대기${T}1${T}-:"
d_mark $(( NOW - 900 ))
check "디스패처: 900초 된 표시는 아직 새것이라 대기열에 선다" "$(ask D7)" "대기${T}1${T}D7"
rm -f "$PACE/dispatch.mark"
check "디스패처: 선 뒤에 디스패처가 사라지면 재질문이 기록을 거두고 허락한다" "$(ask D7):$(v2_of D7 .status)" "허락${T}디스패처없음:done"
unset TEST_PRESSURE

# --- arguments and exit codes ------------------------------------------------------------
a_fresh a-args
rc_of() { "$@" >/dev/null 2>&1; printf '%s' "$?"; }
check "인자: 등급·출처·홈·재킥의 원천이 틀리면 2 다" \
  "$(rc_of ask E1 무인) $(rc_of ask E1 사람 아무 ) $(rc_of ask E1 사람 재킥) $(rc_of ask E1 사람 후속 --source a --successor-base b --seat-session c) $(rc_of ask E1 사람 즉시 --deadline 내일) $(rc_of fleet admit --origin 직접 --class 사람 --run-id E1 --home rel) $(rc_of fleet admit --origin)" \
  "2 2 2 2 2 2 2"
check "인자: 거절된 요청은 아무것도 쓰지 않는다" "$( [ -e "$PACE/admission.tsv" ] && printf 있다 || printf 없다)" "없다"
TEST_PRESSURE=4 ask E2 >/dev/null
jq -c '.status = "parked" | .park_reason = "wait-expired"' "$PACE/backlog.jsonl" > "$PACE/b.new" && mv "$PACE/b.new" "$PACE/backlog.jsonl"
check "종료 코드: 보류된 기록의 런은 2 다" "$(rc_of ask E2)" "2"
a_fresh a-wfail; mkdir "$PACE/admission.tsv"
check "종료 코드: 판정을 기록하지 못하면 1 이고 허락하지 않는다" "$(ask E3; printf '%s' "$?")" "1"
a_fresh a-lock; mkdir "$PACE/backlog.lock"
printf '%s\n' "$$" > "$PACE/backlog.lock/pid"
check "종료 코드: 대기열 락을 잡지 못하면 3 이다" "$(rc_of ask E4)" "3"
rm -rf "$PACE/backlog.lock"

# --- the log moves aside once --------------------------------------------------------------
a_fresh a-rot; a_put 10 G1
awk 'BEGIN { p = sprintf("%220s", ""); for (i = 0; i < 40000; i++) print "x\tx\tx\tx\tx\tx\tx\tx\tx\tx\tx\tx" p }' >> "$PACE/admission.tsv"
ask G2 >/dev/null
check "판정 기록: 커진 파일은 .1 로 옮기고 새 파일은 머리줄부터 시작한다" \
  "$( [ -s "$PACE/admission.tsv.1" ] && printf 있다 || printf 없다):$(count_lines "$PACE/admission.tsv"):$(sed -n '1p' "$PACE/admission.tsv")" \
  "있다:2:cc-fleet-admission v1"
check "판정 기록: 옮긴 파일의 허락도 도는 런으로 센다" "$(ask G3 >/dev/null; a_row G3)" "허락/S2/C-/자리남음"

# --- a slow census holds nobody up -----------------------------------------------------------
a_fresh a-slow
printf 'cc-fleet-census v1\t%s\n' "$(( NOW - 400 ))" > "$PACE/census.tsv"
s_manifest H1
TEST_CENSUS_HOLD="$WORK/census.release" ask H1 > "$WORK/slow-1.out" & SLOWP=$!; BG_PIDS="$BG_PIDS $SLOWP"
census_begun() { [ -s "$TEST_LOG_DIR/census.log" ]; }
wait_until census_begun
slow_2=$(ask H2)
check "느린 조사: 다른 프로세스가 조사하는 동안 둘째 요청은 기다리지 않고 묵은 캐시로 판정을 받는다" \
  "$slow_2:$(a_row H2):$(count_lines "$WORK/slow-1.out"):$(count_lines "$TEST_LOG_DIR/census.log")" "허락:허락/S0/C-/자리남음:0:1"
: > "$WORK/census.release"; wait "$SLOWP"
check "느린 조사: 조사하던 요청은 새 캐시로 판정한다" "$(cat "$WORK/slow-1.out"):$(a_row H1)" "허락:허락/S1/C-/자리남음"

# ===========================================================================
# QUEUE — a person's record from the queue to its end
# ===========================================================================
q_shifts() { { grep '^router-shift ' "$TEST_LOG_DIR/s.log" 2>/dev/null || true; } | cut -d' ' -f2 | tr '\n' ' '; }
q_rec() {
  # q_rec <run id> [<jq>] — a pending v2 record a seat queued, written as it
  # stands in the file.
  s_manifest "$1"
  jq -nc --arg id "$1" --arg at "$(iso $(( NOW - 60 )))" --arg b "$BASE" --arg d "$DOC_SHA" --arg m "$SPR/$1.plan.md" --arg h "$H1" '
    {schema: "cc-pace-backlog v2", id: $id, enqueued_at: $at, authorized_at: $at, deadline: "없음", base_commit: $b,
     doc_sha256: $d, manifest_path: $m, mode: "router", class: "사람", origin: "즉시", home: $h, lane: "-", source: "-",
     successor_base: "-", seat_session: "-", launch_attempts: 0, status: "pending", park_reason: null}'"${2:+ | $2}" >> "$PACE/backlog.jsonl"
}

# --- the order: class, then the time it was queued ------------------------------------------------
a_fresh a-order; export TEST_PRESSURE=4
set_backlog "$(backlog_record v1first)"
q_ans="$(ask O1)"
NOW=$(( NOW_ADM + 10 )); q_ans="$q_ans|$(ask O2)"
NOW=$(( NOW_ADM + 20 )); q_ans="$q_ans|$(ask O3 급함 즉시 --seat-session seat-o3)"; measured
check "대기열: 급함은 사람보다 앞, 같은 등급은 온 차례이고 무인은 뒤다" "$q_ans" "대기${T}0${T}O1|대기${T}1${T}O2|대기${T}0${T}O3"
unset TEST_PRESSURE
sfleet u1 >/dev/null 2>"$WORK/q-1.err"
sfleet cc >/dev/null 2>"$WORK/q-2.err"
check "대기열: 틱마다 머리 하나를 기동하고, 부적격 레인의 틱도 사람의 기록은 기동한다" "$(q_shifts)" "O3 O1 "
check "대기열: 기동한 기록은 done 이고 남은 것은 pending 이다" "$(v2_of O3 .status) $(v2_of O1 .status) $(v2_of O2 .status) $(backlog_status v1first)" "done done pending pending"
TEST_PRESSURE=4 sfleet u1 >/dev/null 2>&1
check "대기열: 메모리 압력이 위급하면 다음 머리는 admission/메모리위급 으로 남고 틱은 거기서 끝난다" \
  "$(v2_of O2 '.status + "/" + .last_refusal_clause'):$(cut -f3,5,6 "$PACE/refusals.tsv"):$(backlog_status v1first)" \
  "pending/admission:$(printf 'admission\tO2\t메모리위급'):pending"
check "대기열: 스냅샷이 인가 시각과 등급을 받는다" "$(sed -n '1p' "$TEST_LOG_DIR/s-launch.log")" "O3|$(iso $(( NOW_ADM + 20 )))|급함"
check "대기열: 게이트 호출은 모두 @admitted 표지를 단다" \
  "$(sed -n 's/^[a-z-]* O3 .* REENTRY=\([^ ]*\) .*/\1/p' "$TEST_LOG_DIR/s.log" | sort -u)" "O3@admitted"
check "대기열: 좌석 세션이 있으면 런 디렉터리에 적고, 없으면 적지 않는다" \
  "$(cat "$WORK/xdg/cc-cmds/run/O3/seat-session" 2>/dev/null):$( [ -e "$WORK/xdg/cc-cmds/run/O1/seat-session" ] && printf 있다 || printf 없다)" "seat-o3:없다"
check "대기열: 실행기가 띄운 감시자는 재진입 표지를 물려받지 않는다" "$(sort -u "$TEST_LOG_DIR/watch-env.log")" "watch REENTRY="
check "대기열: 끝난 기록의 재진입 잠금이 남지 않는다" "$(ls "$PACE/reentry" 2>/dev/null | count_lines /dev/stdin)" "0"
sfleet u1 >/dev/null 2>&1
check "대기열: 압력이 내려간 다음 틱이 기다리던 머리를 기동한다" "$(v2_of O2 .status):$(q_shifts)" "done:O3 O1 O2 "

# --- a head no account serves holds back only runs of its kind ---------------------------------------
a_fresh a-kind; usage_write "$W5_FULL | .accounts[0].windows.five_hour.utilization = 0.10"
s_opened RSM M1 "$H1"
q_rec M1 ".enqueued_at = \"$(iso $(( NOW - 120 )))\" | .authorized_at = .enqueued_at | .origin = \"후속\" | .source = \"RSM\" | .successor_base = \"$WT_MAIN\""
q_rec M2
sfleet cc >/dev/null 2>&1
check "대기열: 무인이 쓸 계정이 없는 후속은 남고, 뒤에 선 사람의 기록은 같은 틱에 기동한다" \
  "$(v2_of M1 '.status + "/" + (.last_refusal_clause // "-")') $(v2_of M2 .status):$(a_row M1 | cut -d/ -f1,4):$(q_shifts)" \
  "pending/admission done:대기/계정없음:M2 "
check "대기열: 넘긴 기록의 재진입 잠금도 남지 않는다" "$(ls "$PACE/reentry" 2>/dev/null | count_lines /dev/stdin)" "0"

# --- an unattended record waits for the same two reasons ----------------------------------------------
d_fresh a-v1 av1
TEST_PRESSURE=4 fleet dispatch u1 >/dev/null 2>&1
check "무인 기록: 메모리 압력이 위급하면 admission/메모리위급 으로 남는다" \
  "$(backlog_status av1):$(cut -f3,6 "$PACE/refusals.tsv")" "pending:$(printf 'admission\t메모리위급')"
: > "$PACE/admission.off"
TEST_PRESSURE=4 fleet dispatch u1 >/dev/null 2>&1
check "무인 기록: admission.off 면 그때도 기동한다" "$(backlog_status av1):$(a_row R1 | cut -d/ -f1,3,4)" "done:허락/C-/스위치"

# --- failures ----------------------------------------------------------------------------------------
a_fresh a-fail; q_rec J1
TEST_S_REFUSE=J1 sfleet u1 >/dev/null 2>&1
check "대기열: 교대가 뜨지 않은 첫 실패는 pending 으로 돌아가고 기동 흔적을 지운다" \
  "$(v2_of J1 '.status + "/" + (.launch_attempts | tostring)'):$(cd "$WORK/xdg/cc-cmds/run/J1" && ls | grep -c -e host-started -e ends-on-done -e seat-call -e ledger-path || true)" "pending/1:0"
TEST_S_REFUSE=J1 sfleet u1 >/dev/null 2>&1
check "대기열: 두 번째 실패는 보류 launch-failed 다" "$(v2_of J1 '.status + " " + .park_reason')" "parked launch-failed"
a_fresh a-park
q_rec K1 ".enqueued_at = \"$(iso $(( NOW - 259201 )))\" | .authorized_at = .enqueued_at"
sfleet u1 >/dev/null 2>&1
check "대기열: 72시간을 넘긴 기록은 보류 wait-expired 다" "$(v2_of K1 '.status + " " + .park_reason')" "parked wait-expired"
q_rec K2 ".authorized_at = \"$(iso $(( NOW - 7200 )))\" | .deadline = \"$(iso $(( NOW - 7201 )))\""
sfleet u1 >/dev/null 2>&1
check "대기열: 인가 때 이미 지난 마감은 보류 deadline-passed 다" "$(v2_of K2 '.status + " " + .park_reason')" "parked deadline-passed"
q_rec K3 ".authorized_at = \"$(iso $(( NOW - 7200 )))\" | .deadline = \"$(iso $(( NOW - 3600 )))\""
sfleet u1 >/dev/null 2>&1
check "대기열: 기다리는 동안 지난 마감은 보류하지 않고 기동한다" "$(v2_of K3 .status)" "done"

# --- a re-kickoff in the queue ------------------------------------------------------------------------------
# rk_rec <run id> <source id> — a queued re-kickoff of that source.
rk_rec() { q_rec "$1" ".origin = \"재킥\" | .source = \"$2\" | .successor_base = \"$WT_MAIN\""; }
# rk_got <run id> <source id> — the queue record, the shifts launched, the
# source record's state and start flag, the start lines of the source.
rk_got() {
  printf '%s:%s:%s/%s:%s' "$(v2_of "$1" '.status + "/" + (.park_reason // "-")')" "$(q_shifts | tr -d ' ')" \
    "$(s_rec "$2" 상태)" "$(s_rec "$2" 기동)" "$(count_lines "$PACE/successor/$2/start.launches")"
}
a_fresh a-rk1; s_opened RS1 RK1 "$H1"; rk_rec RK1 RS1
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천 기록이 이 런을 가리키면 기동하고 원천에 표시한다" "$(rk_got RK1 RS1)" "done/-:RK1:열었음/예:1"
a_fresh a-rk2; rk_rec RK2 RS2
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천에 기록도 개설 표지도 없으면 기동한다" "$(rk_got RK2 RS2)" "done/-:RK2:/:0"
# The source the re-kickoff closed: the same tick's scan judges it first.
a_fresh a-rk3; s_ended RS3 "$H1"; rk_rec RK3 RS3
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 닫힌 원천에 scan 이 후속 없는 기록을 만들어도 기동한다" "$(rk_got RK3 RS3)" "done/-:RK3:열지 않음/:0"
a_fresh a-rk4; s_opened RS4 RK4 "$H1"; rk_rec RK4 RS4
printf '후속\tother\n세션\tperson-1\n' > "$PACE/successor/RS4/commit.1"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 더 새 개설 표지로 대체되면 보류 successor-replaced 다" "$(rk_got RK4 RS4)" "parked/successor-replaced::열었음/대기:0"
a_fresh a-rk5; rk_rec RK5 RS5; mkdir -p "$PACE/successor/RS5"
printf '후속\tother\n세션\tperson-1\n' > "$PACE/successor/RS5/commit.1"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 기록이 없어도 다른 런의 개설 표지가 있으면 보류한다" "$(rk_got RK5 RS5)" "parked/successor-replaced::/:0"
a_fresh a-rk6; s_opened RS6 other6 "$H1"; rk_rec RK6 RS6
: > "$PACE/successor.off"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천 기록이 다른 런을 가리키면 보류한다" "$(rk_got RK6 RS6)" "parked/successor-replaced::열었음/대기:0"
rm -f "$PACE/successor.off"
a_fresh a-rk7; rk_rec RK7 RS7; mkdir -p "$PACE/successor/RS7"
printf '{"schema":"cc-successor' > "$PACE/successor/RS7/record.json"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천 기록을 읽지 못하면 기동하지 않고 보류한다" "$(rk_got RK7 RS7)" "parked/successor-replaced::/:0"
a_fresh a-rk8; rk_rec RK8 RS8; mkdir -p "$PACE/successor/RS8"
printf '행위자\t호스트\n세션\tjudge-1\npid\t%s\n' "$$" > "$PACE/successor/RS8/claim.1"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 다른 주체가 원천을 쥐고 있으면 기록을 pending 으로 두고 넘긴다" "$(rk_got RK8 RS8)" "pending/-::/:0"
rm -f "$PACE/successor/RS8/claim.1"
sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천이 풀리면 다음 틱이 기동한다" "$(rk_got RK8 RS8)" "done/-:RK8:/:0"
a_fresh a-rk9; rk_rec RK9 RS9
TEST_S_REFUSE=RK9 sfleet u1 >/dev/null 2>&1
rk9=$(v2_of RK9 '.status + "/" + (.launch_attempts | tostring)')
TEST_S_REFUSE=RK9 sfleet u1 >/dev/null 2>&1
check "재킥 대기열: 원천에 표시하지 않은 재킥도 두 번 기동에 실패하면 보류 launch-failed 다" \
  "$rk9 $(v2_of RK9 '.status + "/" + .park_reason') $(count_lines "$PACE/successor/RS9/start.launches")" "pending/1 parked/launch-failed 0"

# --- a launcher that died ----------------------------------------------------------------------------------
a_fresh a-reclaim
q_rec L1 ".status = \"dispatched\" | .dispatched_lane = \"u1\" | .dispatched_at = \"$(iso $(( NOW - 901 )))\""
q_rec L2 ".status = \"dispatched\" | .dispatched_lane = \"u1\" | .dispatched_at = \"$(iso $(( NOW - 900 )))\""
q_rec L3 ".status = \"dispatched\" | .dispatched_lane = \"u1\" | .dispatched_at = \"$(iso $(( NOW - 901 )))\""
mkdir -p "$WORK/xdg/cc-cmds/run/L3"; printf '%s\n' "$SPR/L3.md" > "$WORK/xdg/cc-cmds/run/L3/ledger-path"
printf -- '- `교대 기동` | 서수=1\n' > "$SPR/L3.md"
TEST_PRESSURE=4 sfleet u1 >/dev/null 2>&1
check "되돌림: 900초를 넘긴 dispatched 는 실패 하나를 더해 pending 이 되고, 900초는 그대로이며, 교대가 떴던 것은 done 이다" \
  "$(v2_of L1 '.status + "/" + (.launch_attempts | tostring)') $(v2_of L2 .status) $(v2_of L3 .status)" "pending/1 dispatched done"
# The record put back is the only one, so nothing was pending when the tick
# read the accounts.
a_fresh a-reclaim2; usage_write "$W5_FULL"
q_rec L4 ".status = \"dispatched\" | .dispatched_lane = \"u1\" | .dispatched_at = \"$(iso $(( NOW - 901 )))\""
sfleet u1 >/dev/null 2>&1
check "되돌림: 모든 계정이 막혔으면 되돌린 기록은 같은 틱에 기동하지 않고 계정없음 으로 기다린다" \
  "$(v2_of L4 '.status + "/" + (.launch_attempts | tostring) + "/" + (.last_refusal_clause // "-")'):$(a_row L4):$(q_shifts)" \
  "pending/1/admission:대기/S0/C-/계정없음:"

# --- an old copy, and a host that cannot detach ----------------------------------------------------------------
a_fresh a-old; q_rec N1
printf '{"version":"3.0.0"}\n' > "$WORK/old-plugin.json"
FLEET_PLUGIN_JSON="$WORK/old-plugin.json" sfleet u1 >/dev/null 2>&1
check "옛 사본: 마감을 기동부터 세지 못하는 사본은 기동하지 않고 표시도 - 로 남긴다" \
  "$(v2_of N1 .status):$(a_row N1):$(cut -f2 "$PACE/dispatch.mark")" "pending:대기/S0/C-/옛사본:-"
NB="$WORK/bin-nodetach"; mkdir -p "$NB"
( IFS=:; for d in $PATH; do case "$d" in /*) ln -s "$d"/* "$NB/" 2>/dev/null ;; esac; done )
rm -f "$NB"/perl* "$NB"/python*
a_fresh a-attached; q_rec N2
PATH="$NB" sfleet u1 >/dev/null 2>"$WORK/attached.err"
check "전경 기동: 떼어 낼 도구가 없으면 그 작업의 전경에서 돌리고 판정 행에 남긴다" \
  "$(v2_of N2 .status):$(a_row N2 | sed 's|.*/||'):$(q_shifts)" "done:전경기동:N2 "

# --- the launcher outlives the job's process group -----------------------------------------------------------------
a_fresh a-group; set_backlog "$(backlog_record z1 ".manifest_path = \"$(run_manifest Z1)\"")"
cat > "$WORK/group.sh" <<'EOF'
#!/usr/bin/env bash
# Runs its arguments as the leader of a new process group and prints its pid.
exec perl -e 'setpgrp(0, 0); open(F, ">", shift) or die; print F "$$\n"; close F; exec @ARGV or die' "$@"
EOF
FLEET_BASH=("$WORK/group.sh" "$WORK/group.pid" bash)
chmod +x "$WORK/group.sh"
TEST_RUN_HOLD="$WORK/group.release" FLEET_NO_SETTLE=1 fleet dispatch u1 >/dev/null 2>"$WORK/group.err"
FLEET_BASH=(bash)
z_begun() { [ -s "$TEST_LOG_DIR/run.log" ]; }
wait_until z_begun
# What launchd does when a job ends: everything left in its group is ended.
kill -TERM -- "-$(cat "$WORK/group.pid")" 2>/dev/null
z_mark=$(ls "$PACE/busy" 2>/dev/null); z_pid=${z_mark##*.}
check "떼어 내기: 작업의 프로세스 그룹을 정리해도 실행기와 그 표지가 남는다" \
  "$(kill -0 "$z_pid" 2>/dev/null && printf 산다):$(sed -n '1p' "$PACE/busy/$z_mark" 2>/dev/null):$(sed -n '3p' "$PACE/busy/$z_mark" 2>/dev/null):$(backlog_status z1)" "산다:$z_pid:Z1:dispatched"
: > "$WORK/group.release"
fleet_settle "$WORK/group.err" 2>/dev/null
check "떼어 내기: 그 실행기가 런을 끝까지 돌리고 표지를 지운다" "$(backlog_status z1):$(ls "$PACE/busy" | tr '\n' ' ')" "done:"

# --- a tick with nothing to do ends before the accounts ------------------------------------------------------------
# The ticks run on the lane that is never eligible: one that went on past the
# look says so in its log, and starts nothing.
idle_got() {
  # idle_got <name> — `<the early end>/<the eligibility line>` of one tick.
  fleet_cc >/dev/null 2>"$WORK/$1.err"
  printf '%s/%s' "$(grep -c '할 일이 없다' "$WORK/$1.err" || true)" "$(grep -c '부적격' "$WORK/$1.err" || true)"
}
holder_line() { printf '%s %s\n' "$1" "$( . "$FX/liveness.sh"; cc_proc_fingerprint "$1" )"; }
a_fresh a-idle
check "이른 종료: 대기열이 비면 적격 판정 전에 끝난다" "$(idle_got idle-empty)" "1/0"
check "이른 종료: 그 틱도 파견 표시와 후속 스캔은 남긴다" \
  "$( [ -s "$PACE/dispatch.mark" ] && printf yes || printf no):$( [ -s "$PACE/successor/last-scan" ] && printf yes || printf no)" "yes:yes"
a_fresh a-idle-done; q_rec I1 '.status = "done"'; q_rec I2 '.status = "parked" | .park_reason = "launch-failed"'
check "이른 종료: 끝난 기록과 보류된 기록만 있으면 끝난다" "$(idle_got idle-done)" "1/0"
a_fresh a-idle-person; q_rec I3
# A person's record is started on any lane, so that tick never says the lane is
# not eligible; its launcher is followed to the end by fleet_settle.
check "이른 종료: 기다리는 사람 기록이 있으면 이어 가서 그 기록을 띄운다" "$(idle_got idle-person):$(backlog_status I3)" "0/0:done"
a_fresh a-idle-repair
set_backlog "$(backlog_record mr-i '.kind = "master-repair" | .event_id = "abcdef012345" | .slug = "o/n" | .base = "master"')"
check "이른 종료: 기다리는 수리 기록이 있으면 이어 간다" "$(idle_got idle-repair)" "0/1"
a_fresh a-idle-dead
q_rec I4 ".status = \"dispatched\" | .dispatched_lane = \"u1\" | .dispatched_at = \"$(iso "$NOW")\""
check "이른 종료: 방금 넘긴 기록이라도 쥔 실행기가 없으면 이어 간다" "$(idle_got idle-dead)" "0/1"
mkdir -p "$PACE/reentry/I4.lock"; holder_line "$$" > "$PACE/reentry/I4.lock/owner"
check "이른 종료: 살아 있는 실행기가 쥔 기록만 있으면 끝난다" "$(idle_got idle-live)" "1/0"
printf '%s\n' "$$ Thu Jan 1 00:00:00 1970" > "$PACE/reentry/I4.lock/owner"
check "이른 종료: 같은 pid 라도 지문이 다르면 죽은 실행기로 읽는다" "$(idle_got idle-reused)" "0/1"
rm -f "$PACE/reentry/I4.lock/owner"
check "이른 종료: 소유자를 아직 쓰지 않은 락은 잡는 중으로 읽는다" "$(idle_got idle-taking)" "1/0"
a_fresh a-idle-succ; s_opened SI1 SNI "$H2"
check "이른 종료: 다른 레이블 계정의 후속이 기동을 기다려도 이어 간다" "$(idle_got idle-succ)" "0/1"
: > "$PACE/successor.off"
check "이른 종료: successor.off 면 그 후속은 할 일이 아니다" "$(idle_got idle-off)" "1/0"
# A follow-up a seat started, its record never marked. The source's account has a
# label of its own by the lending enrolment, so no other label may start it.
s_seated() {
  # s_seated <source> <follow-up> — that record; the follow-up still runs.
  s_opened "$1" "$2" "$H_CC"
  mkdir -p "$WORK/xdg/cc-cmds/run/$2"
  printf 'manifest=%s\n' "$SPR/$2.plan.md" > "$WORK/xdg/cc-cmds/run/$2/seat-call"
}
a_fresh a-idle-seat; inv_write '.accounts[0].interactive_lending = "auto"'
s_seated SI3 SIN3
sfleet u1 >/dev/null 2>"$WORK/idle-seat-1.err"
check "이른 종료: 좌석이 기동해 아직 도는 후속의 표시는 다른 레이블이 고치지 않는다" \
  "$(s_rec SI3 기동):$(grep -c '할 일이 없다' "$WORK/idle-seat-1.err" || true)" "대기:0"
: > "$WORK/xdg/cc-cmds/run/SIN3/done"
# The switch alone would leave nothing to do, so a repair record waits beside it
# and the tick goes on past the first look, on the lane that is never eligible.
inv_write; : > "$PACE/successor.off"
set_backlog "$(backlog_record mr-s '.kind = "master-repair" | .event_id = "abcdef012345" | .slug = "o/n" | .base = "master"')"
check "이른 종료: successor.off 면 끝난 후속의 표시도 고치지 않는다" "$(idle_got idle-seat-off):$(s_rec SI3 기동)" "0/1:대기"
rm -f "$PACE/successor.off"; : > "$PACE/backlog.jsonl"
inv_write '.accounts[0].interactive_lending = "auto"'
# The source's base may be gone by then; the mark needs nothing of it.
jq --arg b "$WORK/gone-base" '.["베이스"] = $b' "$PACE/successor/SI3/record.json" > "$WORK/si3.json" \
  && mv "$WORK/si3.json" "$PACE/successor/SI3/record.json"
sfleet u1 >/dev/null 2>"$WORK/idle-seat-2.err"
check "이른 종료: 좌석이 기동해 끝난 후속은 다른 레이블의 한 틱이 기동으로 표시하고 그 틱이 일찍 끝난다" \
  "$(s_rec SI3 기동):$(grep -c '할 일이 없다' "$WORK/idle-seat-2.err" || true):$(q_shifts):$(ls "$PACE/reentry" | count_lines /dev/stdin)" "예:1::0"
inv_write
a_fresh a-idle-sess; s_session SI2 "$H2"
check "이른 종료: 세션 판단을 기다리는 기록만 있어도 이어 간다" "$(idle_got idle-sess)" "0/1"
printf 'a\tx\nb\tx\n' > "$PACE/successor/SI2/session.launches"
check "이른 종료: 두 번 띄운 판정 세션은 할 일이 아니다" "$(idle_got idle-sess2)" "1/0"

# The records of ended follow-ups stay for good, so what a tick spends on them
# does not grow with their number, and a broken one hides none after it.
# `jq` reads a record, and `dirname` runs each time `successor.sh` is loaded.
JQN="$WORK/bin-jqn"; mkdir -p "$JQN"
for s_i in jq dirname; do
  cat > "$JQN/$s_i" <<EOF
#!/usr/bin/env bash
printf '%s\n' $s_i >> "$WORK/procs.log"
exec "$(command -v "$s_i")" "\$@"
EOF
  chmod +x "$JQN/$s_i"
done
idle_procs() {
  # idle_procs <name> — `<jq 수>/<dirname 수>` of one tick.
  : > "$WORK/procs.log"; PATH="$JQN:$PATH" fleet_cc >/dev/null 2>"$WORK/$1.err"
  printf '%s/%s' "$(grep -c '^jq$' "$WORK/procs.log" || true)" "$(grep -c '^dirname$' "$WORK/procs.log" || true)"
}
s_done() {
  # s_done <source> <follow-up> — a record whose follow-up was started and ended.
  s_opened "$1" "$2" "$H2"
  jq '.["기동"] = "예"' "$PACE/successor/$1/record.json" > "$WORK/rec.tmp" && cp "$WORK/rec.tmp" "$PACE/successor/$1/record.json"
  mkdir -p "$WORK/xdg/cc-cmds/run/$2"; : > "$WORK/xdg/cc-cmds/run/$2/done"
}
a_fresh a-idle-many; s_done SM0 SMN0
# The first tick of a fresh store also makes what later ones find there.
idle_procs idle-first >/dev/null
n_one=$(idle_procs idle-one)
for s_i in 1 2 3 4 5 6 7 8; do s_done "SM$s_i" "SMN$s_i"; done
n_many=$(idle_procs idle-many)
case "$n_one" in 0/*|*/0) s_i=uncounted ;; *) s_i=counted ;; esac
check "이른 종료: 끝난 후속의 기록이 늘어도 틱이 띄우는 프로세스 수는 같다" \
  "$n_many:$s_i:$(grep -c '할 일이 없다' "$WORK/idle-many.err" || true)" "$n_one:counted:1"
rm -rf "$WORK"/xdg/cc-cmds/run/SMN*
check "이른 종료: 끝난 후속의 런 디렉터리가 회수된 뒤에도 그 수는 같다" \
  "$(idle_procs idle-reaped):$(grep -c '할 일이 없다' "$WORK/idle-reaped.err" || true)" "$n_one:1"
rm -f "$PACE/successor/SM0/ended"
check "이른 종료: 끝난 것을 본 적 없이 디렉터리만 없는 후속은 끝난 것으로 치지 않는다" "$(idle_got idle-gone)" "0/1"
printf 'SMN0\n' > "$PACE/successor/SM0/ended"
cat > "$JQN/jq" <<EOF
#!/usr/bin/env bash
[ "\$1" != "-rR" ] || exit 5
exec "$(command -v jq)" "\$@"
EOF
PATH="$JQN:$PATH" fleet_cc >/dev/null 2>"$WORK/idle-unread.err"
check "이른 종료: 기록을 읽지 못한 틱은 할 일이 없다고 하지 않는다" \
  "$(grep -c '할 일이 없다' "$WORK/idle-unread.err" || true)/$(grep -c '부적격' "$WORK/idle-unread.err" || true)" "0/1"
mkdir -p "$PACE/successor/SA0"; printf '{"schema":"cc-succ' > "$PACE/successor/SA0/record.json"
s_opened SZ1 SZN1 "$H2"
check "이른 종료: 깨진 기록이 앞에 있어도 뒤의 후속을 읽어 이어 간다" "$(idle_got idle-broken)" "0/1"
rm -rf "$WORK"/xdg/cc-cmds/run/S[IMZ]*

# --- throughput ------------------------------------------------------------------------------------------------------
t_run() {
  # t_run <run id> <done stamp> <end class>
  local rd="$WORK/xdg/cc-cmds/run/$1"
  mkdir -p "$rd"; printf '%s\n' "$2" > "$rd/done"; printf '%s\n' "$SPR/$1.md" > "$rd/ledger-path"
  printf -- '- `자율 승인` | 스코프=run | 결정=종료 | 재킥 원인=- | 종료 부류=%s\n' "$3" > "$SPR/$1.md"
}
t_run T1 2020-01-01T00:00:00Z 완료; t_run T2 2020-01-01T01:00:00Z 중단; t_run T3 2020-01-01T02:00:00Z 완료
check "처리량: 구간 안에서 완료로 끝난 런만 세고 시간당 수를 낸다" \
  "$(fleet throughput --since 1577836800 --until 1577844000)" "1${T}2.00${T}0.5000"
check "처리량: 구간이 뒤집히면 2 다" "$(rc_of fleet throughput --since 2 --until 1)" "2"
NOW=$NOW_ADM
rm -rf "$WORK"/xdg/cc-cmds/run/[A-Z][0-9] "$SPR"

# --- usage ----------------------------------------------------------------------
fresh_pace d-usage
fleet dispatch >/dev/null 2>&1; rc=$?
check "레인 없는 dispatch 는 usage 오류(2)" "$rc" "2"
fleet >/dev/null 2>&1; rc=$?
check "부속 명령 없이 부르면 usage 오류(2)" "$rc" "2"

# ===========================================================================
# AGENT
# ===========================================================================
agent_reset() { : > "$TEST_LAUNCHD_STATE"; : > "$TEST_LAUNCHD_RUNNING"; : > "$TEST_LAUNCHD_LOG"; rm -rf "$WORK/agents"; mkdir -p "$WORK/agents"; }
L=com.nharu.cc-cmds.fleet
fresh_pace agent; agent_reset
fleet agent install >/dev/null 2>&1; rc=$?
check "install 은 성공한다" "$rc" "0"
check "레이블은 센서 + 닫기 작업 + 레이블 집합 계정마다 하나다 (예약 계정 제외)" "$(sort "$TEST_LAUNCHD_STATE" | tr '\n' ' ')" "$L.close $L.dispatch.u1 $L.dispatch.u2 $L.sensor "
check "네 plist 가 렌더된다" "$(ls "$WORK/agents" | wc -l | tr -d ' ')" "4"
SENSOR_PLIST="$WORK/agents/$L.sensor.plist"
CLOSE_PLIST="$WORK/agents/$L.close.plist"
check "닫기 plist 의 StartInterval 은 닫기 선언값이다" "$(sed -n '/<key>StartInterval<\/key>/{n;s/.*<integer>\(.*\)<\/integer>.*/\1/p;}' "$CLOSE_PLIST")" "3600"
check "닫기 plist 는 close 부속 명령을 부른다" "$(grep -c '<string>close</string>' "$CLOSE_PLIST" || true)" "1"
check "닫기 plist 에는 레인 줄이 없다" "$(grep -c -e '@LANE@' -e 'CLAUDE_CONFIG_DIR' "$CLOSE_PLIST" || true)" "0"
DISP_PLIST="$WORK/agents/$L.dispatch.u1.plist"
check "센서 plist 의 StartInterval 은 fleet.sh 의 선언값이다" "$(sed -n '/<key>StartInterval<\/key>/{n;s/.*<integer>\(.*\)<\/integer>.*/\1/p;}' "$SENSOR_PLIST")" "55"
check "파견 plist 의 StartInterval 은 파견 선언값이다" "$(sed -n '/<key>StartInterval<\/key>/{n;s/.*<integer>\(.*\)<\/integer>.*/\1/p;}' "$DISP_PLIST")" "120"
check "센서 plist 에는 레인 줄이 없다" "$(grep -c -e '@LANE@' -e 'CLAUDE_CONFIG_DIR' "$SENSOR_PLIST" || true)" "0"
check "파견 plist 는 인벤토리 config_dir 을 CLAUDE_CONFIG_DIR 로 싣는다" "$(grep -c "<string>$H1</string>" "$DISP_PLIST" || true)" "1"
check "파견 plist 의 레인 인자는 인벤토리 id 다" "$(grep -c '<string>u1</string>' "$DISP_PLIST" || true)" "1"
check "렌더된 plist 에 자리표시자가 남지 않는다" "$(cat "$WORK/agents"/*.plist | grep -c '@[A-Z_]*@' || true)" "0"
check "부재 키 셋은 렌더본에도 없다" "$(cat "$WORK/agents"/*.plist | grep -c -e '<key>KeepAlive</key>' -e '<key>AbandonProcessGroup</key>' -e '<key>ProcessType</key>' || true)" "0"
n_before=$(count_lines "$TEST_LAUNCHD_LOG")
fleet agent install >/dev/null 2>&1; rc=$?
check "install 은 멱등이다 (재실행 성공)" "$rc" "0"
check "재설치는 레이블마다 bootout 뒤 bootstrap 한다" "$(sed -n "$(( n_before + 1 )),\$p" "$TEST_LAUNCHD_LOG" | grep -c -e '^bootout' -e '^bootstrap' || true)" "8"
# an installation made before the closing job existed: neither its plist nor
# its registration is there, and install adds both
rm -f "$CLOSE_PLIST"
grep -vxF "$L.close" "$TEST_LAUNCHD_STATE" > "$WORK/state.tmp"; cp "$WORK/state.tmp" "$TEST_LAUNCHD_STATE"
fleet agent install >/dev/null 2>&1; rc=$?
check "닫기 레이블만 없는 기존 설치는 재설치로 채워진다" "$rc:$( [ -e "$CLOSE_PLIST" ] && printf plist):$(grep -cxF "$L.close" "$TEST_LAUNCHD_STATE" || true)" "0:plist:1"
# one half of the closing job's label is half-installed, either way round
rm -f "$CLOSE_PLIST"
fleet agent install >/dev/null 2>"$WORK/half.err"; rc=$?
check "닫기 레이블이 등록만 있으면 반설치로 거부한다" "$rc:$(grep -c '반쯤 설치된 상태다 (닫기 레이블 plist 없음, 등록 있음).*uninstall' "$WORK/half.err" || true)" "1:1"
fleet agent uninstall >/dev/null 2>&1
fleet agent install >/dev/null 2>&1
grep -vxF "$L.close" "$TEST_LAUNCHD_STATE" > "$WORK/state.tmp"; cp "$WORK/state.tmp" "$TEST_LAUNCHD_STATE"
fleet agent install >/dev/null 2>"$WORK/half.err"; rc=$?
check "닫기 레이블이 plist 만 있으면 반설치로 거부한다" "$rc:$(grep -c '반쯤 설치된 상태다 (닫기 레이블 plist 있음, 등록 없음).*uninstall' "$WORK/half.err" || true)" "1:1"
fleet agent uninstall >/dev/null 2>&1
fleet agent install >/dev/null 2>&1
# half-installed: one of the other plists missing while every label is registered
rm -f "$DISP_PLIST"
fleet agent install >/dev/null 2>"$WORK/half.err"; rc=$?
check "반설치(plist 2/3, 등록 3/3)는 거부한다" "$rc" "1"
grep -q '반쯤 설치된' "$WORK/half.err" && ok "반설치 거부 문면은 uninstall 을 처방한다" || bad "반설치 거부 문면은 uninstall 을 처방한다" "$(cat "$WORK/half.err")"
# running dispatch label refuses install and uninstall
fleet agent uninstall >/dev/null 2>&1
fleet agent install >/dev/null 2>&1
printf '%s.dispatch.u1\n' "$L" > "$TEST_LAUNCHD_RUNNING"
fleet agent install >/dev/null 2>&1; rc=$?
check "도는 중인 파견 레이블은 install 을 거부한다" "$rc" "1"
fleet agent uninstall >/dev/null 2>&1; rc=$?
check "도는 중인 파견 레이블은 uninstall 을 거부한다" "$rc" "1"
check "status 는 running 을 표시한다" "$(fleet agent status 2>/dev/null | grep -c 'dispatch.u1: 등록됨 (running)' || true)" "1"
: > "$TEST_LAUNCHD_RUNNING"

# status: eligibility as the sensor published it, orphans, live markers
usage_write '.accounts[2].login = "expired"'
fleet sensor >/dev/null 2>&1
wait_holder >/dev/null 2>&1 & SP=$!; BG_PIDS="$BG_PIDS $SP"
mkdir -p "$PACE/busy"; printf '%s\n%s\n%s\n' "$SP" "$(fp_of "$SP")" "RS" > "$PACE/busy/u1.$SP"
fleet agent status > "$WORK/status.out" 2>/dev/null
check "status 는 적격 레인을 적격으로 찍는다" "$(grep -c "^$L.dispatch.u1: 등록됨 — 적격$" "$WORK/status.out" || true)" "1"
check "status 는 부적격 레인의 사유를 그대로 찍는다" "$(grep -c "^$L.dispatch.u2: 등록됨 — 부적격: login$" "$WORK/status.out" || true)" "1"
check "status 는 살아 있는 실행 표지를 찍는다" "$(grep -c "^실행 표지: u1.$SP (런 RS)$" "$WORK/status.out" || true)" "1"
check "status 는 센서 목표 대비 표지 수를 찍는다" "$(grep -c '^살아 있는 실행 표지: 1 / 센서 목표 2$' "$WORK/status.out" || true)" "1"
kill "$SP" 2>/dev/null; wait "$SP" 2>/dev/null; rm -rf "$PACE/busy"
usage_write '.accounts[1].login = "expired" | .accounts[2].login = "expired"'
fleet sensor >/dev/null 2>&1
check "적격 레인이 0 이면 status 가 경고한다" "$(fleet agent status 2>/dev/null | grep -c '^경고: 적격 레인이 없다' || true)" "1"
usage_write

# orphans: an account that left the label set keeps its plist until uninstall
inv_write '.accounts[2].unattended = "disabled"'
check "status 는 레이블 집합 밖 plist 를 고아로 찍는다" "$(fleet agent status 2>/dev/null | grep -c "^$L.dispatch.u2: 등록됨 — 고아" || true)" "1"
fleet agent install >/dev/null 2>"$WORK/orphan.err"; rc=$?
check "고아가 있으면 install 을 거부한다" "$rc" "1"
check "고아 거부 문면은 그 id 와 uninstall 을 말한다" "$(grep -c 'u2 .*uninstall' "$WORK/orphan.err" || true)" "1"
: > "$TEST_LAUNCHD_LOG"
fleet agent uninstall >/dev/null 2>&1; rc=$?
check "uninstall 은 성공한다" "$rc" "0"
check "uninstall 은 레이블 우주(센서 + 닫기 + 집합 + 디스크의 plist)마다 bootout 한다" "$(grep -c '^bootout' "$TEST_LAUNCHD_LOG" || true)" "4"
check "uninstall 뒤 등록이 없다" "$(count_lines "$TEST_LAUNCHD_STATE")" "0"
check "uninstall 뒤 plist 가 없다 (고아 포함)" "$(ls "$WORK/agents" 2>/dev/null | wc -l | tr -d ' ')" "0"
check "status 는 미등록과 하트비트 있음을 말한다" "$(fleet agent status 2>/dev/null | grep -c '미등록' || true)" "3"
inv_write
# a plist file name that is not an id is never handed to launchctl
touch "$WORK/agents/$L.dispatch.Bad_Name.plist"
: > "$TEST_LAUNCHD_LOG"
fleet agent uninstall >/dev/null 2>&1
check "형식이 틀린 plist 이름은 launchctl 에 넘기지 않는다" "$(grep -c 'Bad_Name' "$TEST_LAUNCHD_LOG" || true)" "0"
rm -f "$WORK/agents/$L.dispatch.Bad_Name.plist"
# files present but nothing registered is also half-installed
fleet agent install >/dev/null 2>&1
: > "$TEST_LAUNCHD_STATE"
fleet agent install >/dev/null 2>&1; rc=$?
check "plist 3/3 에 등록 0/3 도 반설치로 거부한다" "$rc" "1"

# refused installs leave no plist behind
refused_install() {
  # refused_install <name> <inventory-filter|-> — install on a clean slate with
  # that inventory must exit 1 and render nothing.
  agent_reset
  if [ "$2" = "-" ]; then rm -f "$INV"; else inv_write "$2"; fi
  fleet agent install >/dev/null 2>"$WORK/refused-$1.err"; rc=$?
  check "install 거부: $1 → 1" "$rc" "1"
  check "install 거부: $1 → plist 0 개" "$(ls "$WORK/agents" | wc -l | tr -d ' ')" "0"
}
refused_install id-format '.accounts += [{id: "U_X", config_dir: ($h + "/.claude-u1x"), unattended: "enabled", interactive_reserved: false}]'
check "형식 위반 거부 문면은 그 id 를 적는다" "$(grep -c 'U_X: id 형식' "$WORK/refused-id-format.err" || true)" "1"
refused_install forbidden-char '.accounts[1].config_dir = ($h + "/.claude-u1&x")'
check "금지 문자 거부 문면은 그 id 를 적는다" "$(grep -c 'u1: config_dir 금지 문자' "$WORK/refused-forbidden-char.err" || true)" "1"
refused_install empty-set '.accounts |= map(.unattended = "disabled")'
refused_install no-inventory -
refused_install broken-inventory '.accounts[1].config_dir += "/"'
inv_write

# ===========================================================================
# LENDING
# ===========================================================================
# cc 가 대여에 등록되면(interactive_lending auto · 예약 · 무인 꺼짐) 그 레인이 라벨을
# 얻고, 열린 대여 결정과 라우터의 대여 검사를 모두 통과할 때만 무인 런을 띄운다.
# 픽스처의 cc 는 5시간 10%·7일 50% 이고, 결정은 열림·상한 9000·리셋은 사용량 행과 같다.
LEND_INV='.accounts[0].interactive_lending = "auto"'
LEND_DEC='{state: "open", mode: "auto", evaluated_at_epoch: ($now - 30), net_armed: true, donor_ready: true, resets_at_epoch: ($now + 86400), ceiling_bp: 9000}'
lend_use() { usage_write ".accounts[0].lending = $LEND_DEC${1:+ | $1}"; }
borrow_none() { mkdir -p "$(dirname "$BORROW")"; jq -n '{schema: "cc-lane-borrow v1", state: "none"}' > "$BORROW"; }
l_fresh() {
  # l_fresh <name> <head-id> [<usage-filter>] — d_fresh 에 대여 등록 인벤토리, 열린 결정, 차용 없음.
  d_fresh "$1" "$2"; inv_write "$LEND_INV"; lend_use "${3:-}"; borrow_none
}

# --- labels: install and the end of enrolment -----------------------------------
fresh_pace l-agent; agent_reset
fleet agent install >/dev/null 2>&1
u_plists_before=$(cd "$WORK/agents" && cat "$L.dispatch.u1.plist" "$L.dispatch.u2.plist" "$L.sensor.plist" | cksum)
u_status() { fleet sensor >/dev/null 2>&1; fleet agent status 2>/dev/null | grep -E "^$L\\.dispatch\\.u[12]:|^살아 있는 실행 표지:|^경고:"; }
u_status_before=$(u_status)
fleet agent uninstall >/dev/null 2>&1; agent_reset
inv_write "$LEND_INV"; lend_use; borrow_none
fleet agent install >/dev/null 2>&1; rc=$?
check "대여 등록: u 레인의 상태 출력 줄은 등록 전과 같다" "$(u_status)" "$u_status_before"
check "대여 등록: 그 비교는 공허하지 않다 (u 레인 두 줄과 상한 줄)" "$(printf '%s\n' "$u_status_before" | count_lines /dev/stdin)" "3"
check "대여 등록: install 은 성공한다" "$rc" "0"
check "대여 등록: 레이블 집합에 cc 가 든다" "$(sort "$TEST_LAUNCHD_STATE" | tr '\n' ' ')" "$L.close $L.dispatch.cc $L.dispatch.u1 $L.dispatch.u2 $L.sensor "
check "대여 등록: cc plist 는 cc 홈을 CLAUDE_CONFIG_DIR 로 싣는다" "$(grep -c "<string>$H_CC</string>" "$WORK/agents/$L.dispatch.cc.plist" || true)" "1"
check "대여 등록: u 레인과 센서의 plist 바이트는 그대로다" \
  "$(cd "$WORK/agents" && cat "$L.dispatch.u1.plist" "$L.dispatch.u2.plist" "$L.sensor.plist" | cksum)" "$u_plists_before"
inv_write
check "등록 해제: cc 는 고아로 찍힌다" "$(fleet agent status 2>/dev/null | grep -c "^$L.dispatch.cc: 등록됨 — 고아" || true)" "1"
check "등록 해제: u 레인은 고아가 아니다" "$(fleet agent status 2>/dev/null | grep -c "^$L.dispatch.u[12]: 등록됨 — 고아" || true)" "0"
: > "$TEST_LAUNCHD_LOG"
fleet agent uninstall >/dev/null 2>&1
check "등록 해제: uninstall 은 cc 를 제거 대상으로 bootout 한다" "$(grep -c "^bootout .*$L.dispatch.cc$" "$TEST_LAUNCHD_LOG" || true)" "1"
fleet agent install >/dev/null 2>&1
check "등록 해제 뒤 install 은 u 레인과 센서와 닫기 작업만 깐다" "$(sort "$TEST_LAUNCHD_STATE" | tr '\n' ' ')" "$L.close $L.dispatch.u1 $L.dispatch.u2 $L.sensor "
fleet agent uninstall >/dev/null 2>&1; agent_reset

# --- sensor: eligibility, the lending reasons, allocation -------------------------
fresh_pace l-sensor; inv_write "$LEND_INV"; lend_use; borrow_none
fleet sensor >/dev/null 2>&1
check "센서: 열린 대여의 cc 는 적격이다" "$(seat cc '"\(.eligible) \(.reason)"')" "true null"
check "센서: 대여 행은 좌석 목록의 맨 뒤다" "$(state_field '[.seats[].id] | join(",")')" "u1,u2,cc"
check "센서: 게시 좌석의 칸 집합은 그대로다" "$(state_field '.seats[-1] | keys_unsorted | join(",")')" "id,home,org,eligible,reason,allow,session_pct,ttr,burn_4h"
lend_use '.accounts[0].lending.ceiling_bp = 5500'
fleet sensor >/dev/null 2>&1
check "센서: 대여 행의 남은 양은 ceiling_bp − ueff7 이다 ((5500−5000)/100/24)" "$(seat cc '.allow | . * 1000 | floor')" "208"
check "센서: 다른 행의 남은 양은 그대로다" "$(seat u1 '.allow | . * 1000 | floor')" "595"
lend_use '.accounts[0].lending.state = "closed"'
fleet sensor >/dev/null 2>&1
check "센서: 닫힌 결정은 lending-closed" "$(seat cc .reason)" "lending-closed"
lend_use '.accounts[0].lending.ceiling_bp = 5300'
fleet sensor >/dev/null 2>&1
check "센서: 7일 상한을 넘는 입장은 lend-ceiling" "$(seat cc .reason)" "lend-ceiling"
lend_use '.accounts[0].windows.five_hour.utilization = 0.40'
fleet sensor >/dev/null 2>&1
check "센서: 5시간 5000 을 넘는 입장은 lend-cap" "$(seat cc .reason)" "lend-cap"
rm -f "$BORROW"; lend_use
fleet sensor >/dev/null 2>&1
check "센서: 차용 기록이 none 이 아니면 lending-closed" "$(seat cc .reason)" "lending-closed"
inv_write '.accounts[0].interactive_lending = "off"'; borrow_none
fleet sensor >/dev/null 2>&1
check "센서: 대여 off 의 cc 는 오늘처럼 not-labelled 이고 맨 앞이다" "$(seat cc .reason) $(state_field '.seats[0].id')" "not-labelled cc"

# --- the ladder: a run on the lending lane is not an active lane --------------------
fresh_pace l-ladder; inv_write "$LEND_INV"; lend_use; borrow_none
burn_heavy "$H1" 1000
printf 'R1\t도는중\t1\t%s\nR6\t도는중\t1\t%s\n' "$H1" "$H_CC" > "$TEST_PROBE_OUT"
fleet sensor >/dev/null 2>&1
check "사다리: cc 런 하나와 u 런 하나면 활성 레인은 하나라 목표 아래다" "$(state_field '.verdict + " " + .verdict_reason')" "가속 lanes-below-target"
printf 'R1\t도는중\t1\t%s\nR2\t도는중\t1\t%s\n' "$H1" "$H2" > "$TEST_PROBE_OUT"
fleet sensor >/dev/null 2>&1
check "사다리: u 런 둘이면 목표에 닿는다 (대조)" "$(state_field '.verdict_reason')" "default"
: > "$TEST_PROBE_OUT"; burn_none

# --- the ladder: a lending row adds nothing to the capacity -------------------------
#   The brake fixture of the u-only ladder above, with cc enrolled and open: cc's
#   home is reserved, so its burn is never scanned, and its 100/168 must not be
#   counted against the u burn either.
fresh_pace l-brake; inv_write "$LEND_INV | .accounts[2].unattended = \"draining\""
usage_write ".accounts[0].lending = $LEND_DEC | $LADDER_USAGE"; borrow_none
burn_heavy "$H1" 1000000
fleet sensor >/dev/null 2>&1
check "용량: 대여 행이 적격이어도 (공허 방지)" "$(seat cc '"\(.eligible) \(.allow * 1000 | floor)"')" "true 595"
check "용량: 열린 대여 행의 허용치는 fleet 용량에 더해지지 않는다" "$(state_field '.fleet_capacity | . * 1000 | floor')" "41"
check "용량: u 소진이 u 용량을 넘으면 대여가 열려 있어도 제동이다" "$(state_field '.verdict + " " + .verdict_reason')" "제동 brake"
burn_none

# --- dispatch: the lending lane starts, and carries its pin --------------------------
l_fresh d-l-open lo1
fleet dispatch cc >/dev/null 2>"$WORK/l-open.err"
check "대여 디스패치: 열린 cc 레인은 기동한다" "$(backlog_status lo1)" "done"
check "대여 디스패치: run.sh 는 cc 홈으로 돈다" "$(sed -n '1p' "$TEST_LOG_DIR/run.log")" "run --manifest $MANIFEST CLAUDE_CONFIG_DIR=$H_CC"
check "대여 디스패치: 런 디렉터리에 fleet-lane=cc 가 쓰인다" "$(cat "$RUNDIR/fleet-lane" 2>/dev/null)" "cc"
check "대여 디스패치: 집은 레인은 cc 다" "$(backlog_field lo1 .dispatched_lane)" "cc"
l_fresh d-l-u lu1
fleet dispatch u1 >/dev/null 2>&1
check "대여 등록 인벤토리의 u 레인도 기동한다" "$(backlog_status lu1)" "done"
[ ! -e "$RUNDIR/fleet-lane" ] && ok "u 레인 디스패치에는 fleet-lane 이 없다" || bad "u 레인 디스패치에는 fleet-lane 이 없다" "$(cat "$RUNDIR/fleet-lane")"
l_fresh d-l-pinfail lp1
mkdir -p "$RUNDIR"; chmod 555 "$RUNDIR"
fleet dispatch cc >/dev/null 2>"$WORK/l-pinfail.err"
chmod 755 "$RUNDIR"
check "고정 기록을 못 쓰면 기동하지 않는다" "$(count_lines "$TEST_LOG_DIR/run.log")" "0"
check "고정 기록을 못 쓰면 레코드는 pending 으로 돌아간다" "$(backlog_status lp1)" "pending"
check "고정 기록 실패는 로그에 남는다" "$(grep -c '대여 좌석 고정 기록을 쓰지 못했다' "$WORK/l-pinfail.err" || true)" "1"
[ ! -e "$RUNDIR/done" ] && ok "고정 기록을 못 써 되돌린 런에는 done 이 생기지 않는다" || bad "고정 기록을 못 써 되돌린 런에는 done 이 생기지 않는다" "$(cat "$RUNDIR/done")"

# --- dispatch: the lending reasons, before the lock -----------------------------------
l_case() {
  # l_case <name> <usage-filter> <reason> — 잠금 전 적격에서 그 사유로 끝나고 아무것도 띄우지 않는다.
  l_fresh "d-l-$1" "l$1" "$2"
  fleet dispatch cc >/dev/null 2>"$WORK/l-$1.err"
  check "대여 부적격: $1 → $3" "$(grep -c "부적격 — $3 " "$WORK/l-$1.err" || true)/$(count_lines "$TEST_LOG_DIR/run.log")/$(backlog_status "l$1")" "1/0/pending"
}
l_case closed '.accounts[0].lending.state = "closed"' lending-closed
l_case stale '.accounts[0].lending.evaluated_at_epoch = ($now - 181)' lending-closed
l_case ceiling '.accounts[0].lending.ceiling_bp = 5300' lend-ceiling
l_case cap '.accounts[0].windows.five_hour.utilization = 0.40' lend-cap
l_fresh d-l-broken lb1; inv_write "$LEND_INV | .accounts[1].config_dir += \"/\""
fleet dispatch cc >/dev/null 2>"$WORK/l-broken.err"
check "무효 인벤토리의 대여 레인은 lending-unrouted" "$(grep -c '부적격 — lending-unrouted' "$WORK/l-broken.err" || true)" "1"
fleet dispatch u2 >/dev/null 2>"$WORK/l-broken-u.err"
check "무효 인벤토리의 u 레인은 오늘처럼 inventory-broken" "$(grep -c '부적격 — inventory-broken' "$WORK/l-broken-u.err" || true)" "1"

# --- (i) the real lease table, for the lending lane only --------------------------------
l_fresh d-l-table lt1
printf 'not a table\n' > "$PACE/leases"
fleet dispatch cc >/dev/null 2>"$WORK/l-table.err"
check "(i) 임대 표를 읽을 수 없으면 lending-unrouted 이고 띄우지 않는다" \
  "$(grep -c '부적격 — lending-unrouted' "$WORK/l-table.err" || true)/$(count_lines "$TEST_LOG_DIR/run.log")" "1/0"
fleet dispatch u1 >/dev/null 2>&1
check "(i) u 레인은 임대 표를 읽지 않는다 — 같은 표에서 기동한다" "$(backlog_status lt1)" "done"
l_fresh d-l-lease ll1
wait_holder >/dev/null 2>&1 & LHP=$!; BG_PIDS="$BG_PIDS $LHP"
LHFP=$( . "$FX/liveness.sh"; TZ=UTC0 cc_proc_fingerprint "$LHP" )
mkdir -p "$PACE/leases"
jq -cn --argjson pid "$LHP" --arg fp "$LHFP" --arg h "$H_CC" --argjson now "$NOW" \
  '{schema: "cc-cmds-lease v1", kind: "grant", run_id: "rl", lineage: "s1", nonce: "n-rl", seq: 1, account: "cc",
    config_dir: $h, holders: [{pid: $pid, fp: $fp}], granted_at_epoch: $now,
    reservation_bp: {five_hour: 100, seven_day: 4000}, admitted_as: "known", basis: "first", observed: "tracker@1"}' \
  > "$PACE/leases/rl+s1.lease"
fleet dispatch cc >/dev/null 2>"$WORK/l-lease.err"
check "(i) 실제 표의 살아 있는 cc 임대가 7일 상한을 채우면 lend-ceiling" "$(grep -c '부적격 — lend-ceiling' "$WORK/l-lease.err" || true)" "1"
kill "$LHP" 2>/dev/null; wait "$LHP" 2>/dev/null
fleet dispatch cc >/dev/null 2>&1
check "(i) 그 보유자가 죽으면 같은 표에서 기동한다" "$(backlog_status ll1)" "done"

# --- (ii) the driver's reservation, counted at step 8 -----------------------------------
l_fresh d-l-driver ld1 '.accounts[0].windows.five_hour.utilization = 0.25'
fleet dispatch cc >/dev/null 2>"$WORK/l-driver.err"
check "(ii) 빈 표 + 드라이버 예약이면 5시간 5000 을 넘어 lend-cap" \
  "$(grep -c '부적격 — lend-cap (드라이버 예약을 센' "$WORK/l-driver.err" || true)/$(count_lines "$TEST_LOG_DIR/run.log")/$(backlog_status ld1)" "1/0/pending"
check "(ii) 드라이버 예약 거부는 거부 행을 남기지 않는다" "$(count_lines "$PACE/refusals.tsv")" "0"
l_fresh d-l-driver2 ld2 '.accounts[0].windows.five_hour.utilization = 0.19'
fleet dispatch cc >/dev/null 2>&1
check "(ii) 드라이버 예약을 세고도 5000 아래면 기동한다" "$(backlog_status ld2)" "done"

# --- the lending lane waits for the memory pressure, and holds one run --------------------
l_fresh d-l-ceil lc1
TEST_PRESSURE=4 fleet dispatch cc >/dev/null 2>&1
check "대여 레인: 메모리 압력이 위급하면 기다린다" \
  "$(backlog_status lc1)/$(cut -f3,6 "$PACE/refusals.tsv")/$(a_row R1)/$(awk -F'\t' '$3 == "R1" { print $5 }' "$PACE/admission.tsv")" \
  "pending/$(printf 'admission\t메모리위급')/대기/S0/C-/메모리위급/대여"
rm -f "$PACE/admission.tsv"
seats_set RA RB
fleet dispatch cc >/dev/null 2>&1
check "대여 레인: 압력이 내려가면 도는 런이 있어도 기동한다" "$(backlog_status lc1)" "done"
check "대여 레인: 그 기동은 면제허락 행으로 남는다" \
  "$(awk -F'\t' '$3 == "R1" { print $2 "/" $4 "/" $5 "/" $12 }' "$PACE/admission.tsv")" "면제허락/무인/대여/대여면제"
seats_set
l_fresh d-l-probe lc4
TEST_PROBE_RC=3 fleet dispatch cc >/dev/null 2>&1
check "대여 레인: 프로브 열거 실패는 닫힌다 (lane/probe-failed)" \
  "$(backlog_status lc4)/$(cut -f3,6 "$PACE/refusals.tsv")" "pending/$(printf 'lane\tprobe-failed')"
l_fresh d-l-unread lc5; usage_gone
fleet dispatch cc >/dev/null 2>&1
check "대여 레인: 사용량을 읽지 못하면 아무것도 띄우지 않는다" "$(backlog_status lc5)/$(count_lines "$TEST_LOG_DIR/run.log")" "pending/0"
l_fresh d-l-occ lc3
printf 'RC\t도는중\t1\t%s\n' "$H_CC" > "$TEST_PROBE_OUT"
fleet dispatch cc >/dev/null 2>&1
check "cc 레인에 도는 런이 있으면 같은 레인 둘째 런은 lane/occupied 로 거부한다" "$(cut -f3,6 "$PACE/refusals.tsv")" "$(printf 'lane\toccupied')"
: > "$TEST_PROBE_OUT"

# --- E4: status splits the lending lane's markers ------------------------------------------
wait_holder >/dev/null 2>&1 & MP1=$!; wait_holder >/dev/null 2>&1 & MP2=$!; BG_PIDS="$BG_PIDS $MP1 $MP2"
mark u1 "$MP1" RA; mark cc "$MP2" RC
fleet agent status > "$WORK/l-status.out" 2>/dev/null
check "E4: 센서 목표 줄은 대여 레인을 뺀 수다" "$(grep -c '^살아 있는 실행 표지: 1 / 센서 목표 2$' "$WORK/l-status.out" || true)" "1"
check "E4: cc 레인 줄이 따로 찍힌다" "$(grep -c '^cc 레인 살아 있는 실행 표지: 1 / 점유 상한 1$' "$WORK/l-status.out" || true)" "1"
check "E4: 실행 표지 줄은 cc 표지도 찍는다" "$(grep -c "^실행 표지: cc.$MP2 (런 RC)$" "$WORK/l-status.out" || true)" "1"
check "E4: 등록이 없으면 레인 줄이 없다" "$(grep -c '레인 살아 있는 실행 표지' "$WORK/status.out" || true)" "0"
kill "$MP1" "$MP2" 2>/dev/null; wait "$MP1" "$MP2" 2>/dev/null; rm -rf "$PACE/busy"

# --- the backlog head: a cc-seat record, and a lending pin ------------------------------
d_fresh d-l-rec0 lr0
mkdir -p "$RUNDIR"; printf '%s\n' "$H_CC" > "$RUNDIR/config-dir"
fleet dispatch u1 >/dev/null 2>&1
check "등록 전: cc 좌석 기록 머리는 park lane-record" "$(backlog_field lr0 '.status + " " + .park_reason')" "parked lane-record"
for l in cc u1; do
  l_fresh "d-l-rec-$l" "lr-$l"
  mkdir -p "$RUNDIR"; printf '%s\n' "$H_CC" > "$RUNDIR/config-dir"
  fleet dispatch "$l" >/dev/null 2>&1
  check "등록 후: fleet-lane 없는 cc 좌석 기록 머리는 $l 레인에서 park lane-record" "$(backlog_field "lr-$l" '.status + " " + .park_reason')" "parked lane-record"
done
l_fresh d-l-pin-u lpu
mkdir -p "$RUNDIR"; printf '%s\n' "$H_CC" > "$RUNDIR/config-dir"; printf 'cc\n' > "$RUNDIR/fleet-lane"
fleet dispatch u1 >/dev/null 2>&1
check "fleet-lane=cc 머리는 u 레인에서 lane/lane-mismatch" "$(cut -f3,6 "$PACE/refusals.tsv")/$(backlog_status lpu)" "$(printf 'lane\tlane-mismatch')/pending"
fleet dispatch cc >/dev/null 2>&1
check "fleet-lane=cc 머리는 cc 레인이 받는다" "$(backlog_status lpu)" "done"
l_fresh d-l-new ln1
fleet dispatch cc >/dev/null 2>&1
check "기록 없는 새 머리는 cc 레인이 받고 fleet-lane 을 남긴다" "$(backlog_status ln1)/$(cat "$RUNDIR/fleet-lane" 2>/dev/null)" "done/cc"
rm -rf "$RUNDIR"

# --- (iii) the pin is written on the dispatch path only -------------------------------------
check "(iii) fleet-lane 을 쓰는 자리는 하나다" "$(grep -c 'fleet_write_atomic "\$run_dir/fleet-lane"' "$ORCH/fleet.sh" || true)" "1"
check "(iii) 그 자리는 공유 실행 함수 fleet_run_record 안이다" "$(fn_body "$ORCH/fleet.sh" fleet_run_record | grep -c 'fleet_write_atomic "\$run_dir/fleet-lane"' || true)" "1"
check "(iii) 그 함수를 부르는 자리는 실행기 하나다" \
  "$(grep -c '^ *fleet_run_record ' "$ORCH/fleet.sh" || true)/$(fn_body "$ORCH/fleet.sh" fleet_launch_fixed | grep -c '^ *fleet_run_record ' || true)" "1/1"
check "(iii) fleet_start_watch 는 fleet-lane 을 쓰지 않는다" "$(fn_body "$ORCH/fleet.sh" fleet_start_watch | grep -c 'fleet-lane' || true)" "0"
check "(iii) 부팅 재진입 경로는 fleet-lane 을 쓰지 않는다" \
  "$(for f in $(grep -oE '^fleet_reentry_[a-z_]+' "$ORCH/fleet.sh" | sort -u); do fn_body "$ORCH/fleet.sh" "$f"; done | grep -c 'fleet-lane' || true)" "0"

# ===========================================================================
# MASTER — the base-branch reading and the repair record it enqueues
# ===========================================================================
SLUG=o/n
TIP1=$(printf '%040d' 1); TIP2=$(printf '%040d' 2)
PRA=$(printf '%040d' 7); PRB=$(printf '%040d' 8); PRC=$(printf '%040d' 9)
MMAN="$WORK/M1.plan.md"
m_manifest() {
  # m_manifest <file> <run id> — a run manifest whose target row names o/n master.
  printf '<!-- cc-run-manifest v1; run-id=%s; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n\n- `target` | 별칭=repo | 메인 워크트리=%s | 공통 git 디렉터리=%s/.git | 베이스 브랜치=master | 홈=예 | 원격 슬러그=%s\n' \
    "$2" "$WT" "$DOC_SHA" "$WT" "$WT" "$SLUG" > "$1"
}
m_manifest "$MMAN" M1
MFILE_REL="master/o__n__master.json"
mf() { jq -r "$1" "$PACE/$MFILE_REL" 2>/dev/null; }
eid_of() { printf '%s\n%s\n' "$1" "$2" | shasum -a 256 | cut -c1-12; }
E1=$(eid_of "$TIP1" 'build|Run tests')
gh_tip() { printf '%s\n' "$1" > "$TEST_GH/tip"; }
gh_red() {
  # gh_red <sha> <job> — one failed Actions job on that commit, its failed
  # step `Run tests`, and a log.
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "1$2" 'build (1)' completed failure github-actions "https://github.com/$SLUG/actions/runs/5/job/$2" > "$TEST_GH/runs.$1"
  printf 'Run tests\n' > "$TEST_GH/steps.$2"
  printf 'log of %s\n' "$2" > "$TEST_GH/log.$2"
}
gh_green() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' 21 'build (1)' completed success github-actions '' > "$TEST_GH/runs.$1"; }
gh_running() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' 31 'build (1)' in_progress '' github-actions '' > "$TEST_GH/runs.$1"; }
gh_calls() { grep -c -- "$1" "$TEST_GH/calls" 2>/dev/null || true; }
m_fresh() {
  # m_fresh <name> — an admitting scenario whose one pending record's manifest
  # names o/n master, a clean remote at TIP1, and no repair manifests or runs. An
  # M1 or M2 directory of an earlier case would tie that run to its account.
  d_fresh "$1" m1; set_backlog "$(backlog_record m1 ".manifest_path = \"$MMAN\"")"
  rm -rf "$TEST_GH" "$TEST_REPAIR_DIR" "$WORK/xdg/cc-cmds/run"/rr-* "$WORK/xdg/cc-cmds/run"/M[12]; mkdir -p "$TEST_GH"; : > "$TEST_GH/pulls"
  : > "$WORK/master.err"
  gh_tip "$TIP1"
}
m_round() {
  # One master stage, through a lane that is not eligible: the stage runs at
  # the top of every dispatch tick, before eligibility. The reading is aged
  # first so the round does not skip the pair.
  [ ! -e "$PACE/$MFILE_REL" ] || touch -t 202001010000 "$PACE/$MFILE_REL"
  fleet dispatch cc >/dev/null 2>>"$WORK/master.err"
}
repair_recs() { jq -r 'select(.kind == "master-repair") | .id' "$PACE/backlog.jsonl" | count_lines /dev/stdin; }
rec_set() {
  # rec_set <jq> — rewrite the E1 repair record in place.
  jq -c --arg id "mr-$E1" "if .id == \$id then $1 else . end" "$PACE/backlog.jsonl" > "$PACE/backlog.new" \
    && mv "$PACE/backlog.new" "$PACE/backlog.jsonl"
}
# m_round dates the reading file back to 2020-01-01 00:00 before its round, so a
# file newer than one minute past that was written again by the round.
rewritten() { touch -t 202001010001 "$WORK/old-mark"; [ "$1" -nt "$WORK/old-mark" ] && printf yes || printf no; }

# --- a settled reading opens an event; 진행 중 opens nothing ---------------------
m_fresh m-open
gh_running "$TIP1"; m_round
check "진행 중 판독은 새 tip 을 싣고 사건을 열지 않는다" \
  "$(mf '.schema + "/" + .state + "/" + .tip + "/" + (.events | length | tostring)')" "cc-master-state v1/진행 중/$TIP1/0"
gh_red "$TIP1" 101; m_round
check "빨강 판독은 서명과 정밀도를 싣는다 (범용 어댑터: 단계)" "$(mf '.state + "/" + .precision + "/" + (.signatures | join(","))')" "빨강/단계/build|Run tests"
check "사건 하나가 열린다 — id 는 첫 커밋 줄과 정렬된 서명 줄의 sha256 앞 12자" \
  "$(mf '[.events[] | .id + "/" + .first_commit + "/" + (.checks | join(","))] | join(" ")')" "$E1/$TIP1/build (1)"
check "관측 시각은 라운드 시각이다" "$(mf '.observed_at + "/" + (.observed_at_epoch | tostring)')" "$(iso "$NOW")/$NOW"
check "수리 런이 렌더되어 사건은 띄움이고 run_id 는 렌더한 런이다" "$(mf '.events[0].repair | .state + "/" + .run_id')" "띄움/rr-$E1"
check "수리 레코드 하나가 pending 으로 적재된다" \
  "$(backlog_field "mr-$E1" '.kind + "/" + .status + "/" + .event_id + "/" + .slug + "/" + .base + "/" + .doc_sha256 + "/" + .lane')" \
  "master-repair/pending/$E1/o/n/master/(해당 없음)/"
check "레코드의 적재·인가 시각은 렌더 시각이고 기준 커밋은 워크트리 HEAD 다" \
  "$(backlog_field "mr-$E1" '[.enqueued_at == .authorized_at, .enqueued_at, .base_commit] | map(tostring) | join("/")')" "true/$(iso "$NOW")/$BASE"
check "렌더러는 사건 id·첫 커밋·워크트리를 받는다" "$(grep -c -- "--event $E1 .*--first-commit $TIP1 --worktree $WT" "$TEST_LOG_DIR/repair.log" || true)" "1"
check "실패 job 의 로그는 한 번 읽힌다" "$(gh_calls '/logs')" "1"
m_round
check "같은 tip 의 같은 실패 묶음은 로그를 다시 읽지 않는다" "$(gh_calls '/logs')" "1"
check "열린 사건의 서명은 사건을 다시 열지 않는다" "$(mf '.events | length')" "1"
check "사건마다 레코드는 하나다 — 렌더도 다시 하지 않는다" "$(repair_recs)/$(count_lines "$TEST_LOG_DIR/repair.log")" "1/1"
calls=$(count_lines "$TEST_GH/calls")
fleet dispatch cc >/dev/null 2>&1
check "주기 절반보다 젊은 판독의 쌍은 그 라운드에 읽지 않는다" "$(count_lines "$TEST_GH/calls")" "$calls"
touch "$TEST_GH/down"; m_round; rm -f "$TEST_GH/down"
check "판정 불가는 앞 판독의 tip·서명·사건을 그대로 둔다" \
  "$(mf '.state + "/" + .tip + "/" + (.signatures | join(",")) + "/" + (.events | length | tostring) + "/" + (.events[0].resolved_at | tostring)')" \
  "판정 불가/$TIP1/build|Run tests/1/null"
gh_tip "$TIP2"; gh_running "$TIP2"; m_round
check "진행 중은 새 tip 을 싣되 사건을 해소하지 않는다" "$(mf '.state + "/" + .tip + "/" + (.events[0].resolved_at | tostring)')" "진행 중/$TIP2/null"
gh_green "$TIP2"; m_round
check "결론 난 초록은 사건을 해소한다" \
  "$(mf '.state + "/" + .events[0].resolved_commit + "/" + .events[0].repair.state + "/" + (.events[0].resolved_at != null | tostring)')" "초록/$TIP2/해소/true"

# --- a bot release commit at the tip is read with its first parent ---------------
PAR=$(printf '%040d' 3)
EP=$(eid_of "$PAR" 'build|Run tests')
gh_bot() {
  # gh_bot <sha> <parent> <author> <subject> <file…> — that commit's metadata
  # as the reader's --jq prints it.
  local h="$1" p="$2" a="$3" s="$4"; shift 4
  { printf '%s\n%s\n%s\n' "$a" "$s" "$p"; printf '%s\n' "$@"; } > "$TEST_GH/meta.$h"
}
BOT='github-actions[bot]'; REL='chore(release): v1.2.0'
REL_FILES="CHANGELOG.md plugins/cc-cmds/.claude-plugin/plugin.json changelog.d/archive/1.2.0/a.md changelog.d/a.md"
m_fresh m-bot
# shellcheck disable=SC2086
gh_bot "$TIP1" "$PAR" "$BOT" "$REL" $REL_FILES
: > "$TEST_GH/runs.$TIP1"; gh_red "$PAR" 101; m_round
check "검사가 없는 봇 릴리스 tip 은 첫째 부모의 빨강 게이트와 합쳐 빨강이고, tip 은 그대로 tip 이다" \
  "$(mf '.state + "/" + .tip + "/" + (.signatures | join(","))')" "빨강/$TIP1/build|Run tests"
check "그 사건의 첫 커밋과 id 는 첫째 부모로 정해진다" \
  "$(mf '[.events[] | .id + "/" + .first_commit] | join(" ")')" "$EP/$PAR"
check "렌더러도 첫째 부모를 첫 커밋으로 받는다" "$(grep -c -- "--event $EP .*--first-commit $PAR " "$TEST_LOG_DIR/repair.log" || true)" "1"

m_fresh m-bot-green
# shellcheck disable=SC2086
gh_bot "$TIP1" "$PAR" "$BOT" "$REL" $REL_FILES
gh_green "$TIP1"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' 22 'gate (1)' completed success github-actions '' > "$TEST_GH/runs.$PAR"
m_round
check "봇 릴리스 tip 과 첫째 부모가 모두 초록이면 초록이다" \
  "$(mf '.state + "/" + (.events | length | tostring)')/$(gh_calls "commits/$PAR/check-runs")" "초록/0/1"

for variant in author subject files; do
  m_fresh "m-bot-$variant"
  case "$variant" in
    author)  gh_bot "$TIP1" "$PAR" 'someone' "$REL" CHANGELOG.md ;;
    subject) gh_bot "$TIP1" "$PAR" "$BOT" 'chore(ci): v1.2.0' CHANGELOG.md ;;
    files)   gh_bot "$TIP1" "$PAR" "$BOT" "$REL" CHANGELOG.md scripts/x.sh ;;
  esac
  gh_green "$TIP1"; gh_red "$PAR" 101; m_round
  check "봇 릴리스 조건 하나가 어긋나면 ($variant) tip 의 검사만 읽는다" \
    "$(mf '.state + "/" + (.events | length | tostring)')/$(gh_calls "commits/$PAR/check-runs")" "초록/0/0"
done

m_fresh m-bot-meta-down
touch "$TEST_GH/meta.$TIP1.down"; gh_green "$TIP1"; m_round
check "tip 커밋을 읽지 못하면 판정 불가다" "$(mf '.state')/$(gh_calls "commits/$TIP1/check-runs")" "판정 불가/0"

m_fresh m-bot-parent-down
# shellcheck disable=SC2086
gh_bot "$TIP1" "$PAR" "$BOT" "$REL" $REL_FILES
gh_green "$TIP1"; m_round
check "첫째 부모의 검사를 읽지 못하면 판정 불가다" "$(mf '.state')" "판정 불가"

# --- the same failure back on the same first commit opens its event again --------
m_fresh m-reopen; gh_red "$TIP1" 101; m_round
gh_green "$TIP1"; m_round
check "같은 tip 의 결론 난 초록도 사건을 해소한다" "$(mf '.events[0].repair.state')" "해소"
gh_red "$TIP1" 101; m_round
check "같은 tip 에서 빨강·초록·빨강이면 해소된 사건이 다시 열린다 — 사건 하나, 해소 칸은 비고 수리 상태는 레코드를 따른다" \
  "$(mf '[(.events | length), (.events[0] | .id, .resolved_at, .resolved_commit, .repair.state)] | map(tostring) | join("/")')/$(repair_recs)" \
  "1/$E1/null/null/띄움/1"

# --- the repair state follows the record, every round ---------------------------
m_fresh m-rec; gh_red "$TIP1" 101; m_round
rec_set ".deadline = \"$(iso $(( NOW - 60 )))\""; m_round
check "마감이 지난 pending 레코드 → 띄울 수 없음" "$(mf '.events[0].repair | .state + "/" + .reason')" "띄울 수 없음/마감 지난 레코드"
rec_set '.status = "parked" | .park_reason = "doc-changed"'; m_round
check "park 된 레코드 → 띄울 수 없음, 사유는 park 토큰" "$(mf '.events[0].repair | .state + "/" + .reason')" "띄울 수 없음/park doc-changed"
rec_set '.status = "dispatched" | .dispatched_lane = "u1"'; m_round
check "런 디렉터리도 산 표지도 없는 dispatched 는 pending 으로 되돌아가고 띄움이다" \
  "$(backlog_status "mr-$E1")/$(backlog_field "mr-$E1" '.dispatched_lane | tostring')/$(mf '.events[0].repair.state')" "pending/null/띄움"
rec_set '.status = "done"'; mkdir -p "$WORK/xdg/cc-cmds/run/rr-$E1"; touch -t 202001010000 "$WORK/xdg/cc-cmds/run/rr-$E1/done"; m_round
check "해소 없이 끝난 수리 런 → 띄울 수 없음, 끝 행의 원인 토큰과 함께" "$(mf '.events[0].repair | .state + "/" + .reason')" "띄울 수 없음/수리 런이 해소 없이 끝남 (-)"
check "어느 라운드도 같은 사건의 레코드를 다시 적재하지 않는다" "$(repair_recs)" "1"

# --- the switch, and a render failure that stays -----------------------------------
m_fresh m-switch; : > "$PACE/master-repair.off"; gh_red "$TIP1" 101; m_round
check "빈 master-repair.off 는 모든 저장소의 수리 런을 막는다" "$(mf '.events[0].repair | .state + "/" + .reason')/$(repair_recs)" "띄울 수 없음/끄는 스위치/0"
printf 'other/repo\n' > "$PACE/master-repair.off"; m_round
check "다른 슬러그만 적힌 스위치는 이 저장소를 막지 않는다" "$(mf '.events[0].repair.state')/$(repair_recs)" "띄움/1"
printf 'O/N\n' > "$PACE/master-repair.off"; m_round
check "스위치의 slug 는 대소문자를 가리지 않고, 꺼진 저장소의 대기 레코드 사건은 띄울 수 없음이다" \
  "$(mf '.events[0].repair | .state + "/" + .reason')/$(backlog_status "mr-$E1")" "띄울 수 없음/끄는 스위치/pending"
printf '# 전부 끔\nother/repo\n' > "$PACE/master-repair.off"; m_round
check "owner/name 모양이 아닌 줄이 있는 스위치는 모든 저장소를 막는다" "$(mf '.events[0].repair | .state + "/" + .reason')" "띄울 수 없음/끄는 스위치"
check "agent status 는 그 스위치를 모든 저장소 꺼짐으로 보이고 모양이 아닌 줄을 적는다" \
  "$(fleet agent status 2>/dev/null | grep -cF '수리 런: 스위치 모든 저장소 꺼짐 — owner/name 모양이 아닌 줄: # 전부 끔 · ' || true)" "1"
printf '  \n\t\n' > "$PACE/master-repair.off"
check "공백뿐인 스위치는 agent status 에서도 모든 저장소 꺼짐이다" \
  "$(fleet agent status 2>/dev/null | grep -cF '수리 런: 스위치 모든 저장소 꺼짐 · ' || true)" "1"
printf 'other/repo\n' > "$PACE/master-repair.off"; m_round
check "스위치에서 그 저장소가 빠지면 대기 레코드 사건은 다시 띄움이다" "$(mf '.events[0].repair.state')" "띄움"
check "agent status 는 slug 만 적힌 스위치의 저장소를 꺼짐으로 적는다" \
  "$(fleet agent status 2>/dev/null | grep -cF '수리 런: 스위치 꺼짐: other/repo · ' || true)" "1"
m_fresh m-render; gh_red "$TIP1" 101
TEST_REPAIR_FAIL='템플릿을 읽지 못했다' m_round
check "렌더 실패 → 띄울 수 없음, 사유는 렌더러의 마지막 줄" "$(mf '.events[0].repair | .state + "/" + .reason')" "띄울 수 없음/렌더 실패 — repair: 템플릿을 읽지 못했다"
m_round
check "렌더 실패는 다음 라운드에 다시 렌더하지 않는다" "$(count_lines "$TEST_LOG_DIR/repair.log")/$(repair_recs)/$(mf '.events[0].repair.state')" "1/0/띄울 수 없음"

# --- a person's fix PR holds the repair run, 7200 seconds once per event ----------
m_fresh m-pr; gh_red "$TIP1" 101
printf '8\tbehind-branch\t%s\n7\tfix-branch\t%s\n' "$PRB" "$PRA" > "$TEST_GH/pulls"
printf 'behind\n' > "$TEST_GH/compare.$PRB"; gh_green "$PRB"
printf 'ahead\n' > "$TEST_GH/compare.$PRA"; gh_green "$PRA"
m_round
check "사건의 체크가 돌고 그 서명이 없는 베이스 포함 PR 은 수리 런을 보류한다" \
  "$(mf '.events[0] | .repair.state + "/" + (.repair.pr | tostring) + "/" + .hold_started_at')/$(repair_recs)" "보류/7/$(iso "$NOW")/0"
NOW_SAVE=$NOW
NOW=$(( NOW_SAVE + 3600 )); m_round
check "보류 시작 시각은 한 번만 적힌다" "$(mf '.events[0] | .hold_started_at + "/" + .repair.state')" "$(iso "$NOW_SAVE")/보류"
NOW=$(( NOW_SAVE + 7300 )); m_round; NOW=$NOW_SAVE
check "보류 7200초가 지나면 PR 이 있어도 수리 런을 적재한다" "$(mf '.events[0].repair | .state + "/" + (.pr | tostring)')/$(repair_recs)" "띄움/null/1"
m_fresh m-pr-red; gh_red "$TIP1" 101
printf '9\tstill-red\t%s\n' "$PRC" > "$TEST_GH/pulls"; printf 'ahead\n' > "$TEST_GH/compare.$PRC"; gh_red "$PRC" 102
m_round
check "사건의 서명으로 실패하는 PR 은 보류하지 않는다" "$(mf '.events[0].repair.state')/$(repair_recs)" "띄움/1"

# --- master.lock: a live holder skips the round, a dead or stale one is broken ------
m_fresh m-lock; gh_red "$TIP1" 101
wait_holder >/dev/null 2>&1 & LKP=$!; BG_PIDS="$BG_PIDS $LKP"
mkdir -p "$PACE/master.lock"; printf '%s\n' "$LKP" > "$PACE/master.lock/pid"
m_round
[ -e "$PACE/$MFILE_REL" ] && bad "산 보유자의 젊은 master.lock 이면 그 라운드는 아무것도 읽지 않는다" "판독이 쓰였다" \
  || ok "산 보유자의 젊은 master.lock 이면 그 라운드는 아무것도 읽지 않는다"
touch -t 202001010000 "$PACE/master.lock"; m_round
check "보유자가 살아 있어도 묵은 master.lock 은 깨고 읽는다" "$(mf .state)" "빨강"
kill "$LKP" 2>/dev/null; wait "$LKP" 2>/dev/null
mkdir -p "$PACE/master.lock"; printf '%s\n' "$LKP" > "$PACE/master.lock/pid"; : > "$WORK/master.err"
m_round
check "죽은 pid 의 master.lock 은 그 라운드에 깨지고 판독이 다시 쓰인다" \
  "$(grep -c 'master.lock 을 깬다' "$WORK/master.err" || true)/$(rewritten "$PACE/$MFILE_REL")" "1/yes"
[ -d "$PACE/master.lock" ] && bad "라운드가 끝나면 master.lock 이 남지 않는다" "남아 있다" || ok "라운드가 끝나면 master.lock 이 남지 않는다"

# --- what a check starts, function by function -------------------------------------
# `tools` holds a stand-in for every program the check may call: it writes its
# name to $TOOL_LOG and becomes the real one.
TOOLS="$WORK/tools"; TOOL_LOG="$WORK/tool.log"; mkdir -p "$TOOLS"
for t in awk basename cat cut date dirname git grep head jq mkdir mkfifo mktemp mv pgrep ps rm sed shasum sleep sort stat tail tr uniq wc; do
  real=$(type -P "$t") || continue
  printf '#!/bin/bash\necho %s >> "%s"\nexec %s "$@"\n' "$t" "$TOOL_LOG" "$real" > "$TOOLS/$t"
done
chmod +x "$TOOLS"/*
fx_call() {
  # fx_call <state home> <function> <args...> — one function of the actor in a
  # shell of its own. The script runs its arguments when sourced: this call finds
  # no live process with that fingerprint and returns, which leaves the functions.
  (
    export XDG_STATE_HOME="$1" FLEET_PACE_ROOT="$PACE" FLEET_NOW_EPOCH="$NOW" HOME="$HOMEX" XDG_CONFIG_HOME="$WORK/cfg"
    export FLEET_GH="${FX_GH:-$WORK/bin/gh}"
    shift
    # shellcheck disable=SC1090
    . "${FX_FLEET:-$FLEET}" master-watch - "$$" none
    fleet_master_watch_exit
    trap - EXIT TERM INT
    set +e
    PATH="${FX_PATH:-$TOOLS}:$PATH"; hash -r
    : > "$TOOL_LOG"
    "$@"
  )
}
tool_calls() { if [ $# -gt 0 ]; then grep -cx -- "$1" "$TOOL_LOG" || true; else count_lines "$TOOL_LOG"; fi; }

# The reader of the watched pairs as it was when it started processes for each
# record and each run directory: the answer to compare with.
pairs_each() {
  local f="$PACE_ROOT/backlog.jsonl" mans="" m rd mt rid now
  now=$(fleet_master_real_now)
  if [ -r "$f" ]; then
    while IFS= read -r m; do
      [ -n "$m" ] && [ -r "$m" ] || continue
      rid=$(fleet_manifest_field "$m" run-id)
      [ -z "$rid" ] || [ ! -e "$XDG_STATE_HOME/cc-cmds/run/$rid/done" ] || continue
      mans=$(printf '%s\n%s' "$mans" "$m")
    done <<EOF
$(jq -rR --arg v1 "$FLEET_BACKLOG_SCHEMA" --arg v2 "$FLEET_BACKLOG_SCHEMA_V2" 'fromjson? // {} | select((.schema == $v1 or .schema == $v2) and (.status == "pending" or .status == "dispatched")) | .manifest_path // empty' "$f" 2>/dev/null)
EOF
  fi
  for rd in "$XDG_STATE_HOME/cc-cmds/run"/*; do
    [ -d "$rd" ] && [ ! -e "$rd/done" ] || continue
    mt=$(fleet_mtime "$rd")
    # lint-test-clock: disable=elapsed-compare 판정이 아니라 비교할 답을 만드는 읽기이고, 픽스처의 시각은 경계에서 멀다
    [ -n "$mt" ] && [ $(( now - mt )) -le "$FLEET_LANE_HORIZON_SECONDS" ] || continue
    m=$(sed -n 's/^manifest=//p' "$rd/seat-call" 2>/dev/null | sed -n '1p' || true)
    [ -n "$m" ] && [ -r "$m" ] || continue
    mans=$(printf '%s\n%s' "$mans" "$m")
  done
  printf '%s\n' "$mans" | { grep -v '^$' || true; } | while IFS= read -r m; do
    LC_ALL=C awk -F' [|] ' '
      index($0, "- `target` ") == 1 {
        s = ""; b = ""; w = ""
        for (i = 2; i <= NF; i++) {
          v = $i
          if (sub(/^원격 슬러그=/, "", v)) s = v
          else if (sub(/^베이스 브랜치=/, "", v)) b = v
          else if (sub(/^메인 워크트리=/, "", v)) w = v
        }
        if (s != "" && b != "") printf "%s\t%s\t%s\n", s, b, w
      }' "$m" 2>/dev/null || true
  done | while IFS="$(printf '\t')" read -r s b w; do
    [[ "$s" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || continue
    git check-ref-format --branch "$b" >/dev/null 2>&1 || continue
    printf '%s\t%s\t%s\n' "$s" "$b" "$w"
  done | awk -F'\t' '!seen[$1 FS $2]++'
}
P_DIR="$WORK/pairs"; P_STATE="$P_DIR/state"; P_RUN="$P_STATE/cc-cmds/run"
p_target() { printf -- '- `target` | 별칭=r | 메인 워크트리=%s | 베이스 브랜치=%s | 홈=예 | 원격 슬러그=%s\n' "$3" "$2" "$1"; }
p_man() {
  # p_man <name> <run id> <slug> <base> <worktree> — a manifest; `more` rows are appended by the caller.
  { printf '<!-- cc-run-manifest v1; run-id=%s; owner-doc=docs/x.md; -->\n\n' "$2"; p_target "$3" "$4" "$5"; } > "$P_DIR/$1.md"
}
p_run() { mkdir -p "$P_RUN/$1"; [ -z "${2:-}" ] || printf 'at=1\nmanifest=%s\nmanifest=/nonexistent\n' "$P_DIR/$2.md" > "$P_RUN/$1/seat-call"; }
p_rec() { jq -cn --arg i "$1" --arg s "$2" --arg m "$P_DIR/$3.md" --arg v "${4:-cc-pace-backlog v1}" '{schema: $v, id: $i, status: $s, manifest_path: $m}'; }
fresh_pace pairs; mkdir -p "$P_RUN"
p_man a A o/n master /wt/a; p_man a2 A2 o/n master /wt/second; p_target o/n dev '' >> "$P_DIR/a2.md"
p_man slug S 'no slug/x' master /wt/s; p_target only-one master /wt/s >> "$P_DIR/slug.md"; p_target o/after main /wt/after >> "$P_DIR/slug.md"
p_man branch B o/b 'a..b' /wt/b; p_target o/b 'has space' /wt/b >> "$P_DIR/branch.md"
p_man rundir D o/d main '/wt/with space'; p_man old O o/old main /wt/old; p_man ended E o/ended main /wt/e
p_man backlog H o/h main /wt/h; p_man settled T o/t main /wt/t; p_man v2 V o/v main /wt/v
printf 'no header\n' > "$P_DIR/none.md"
# The run id is the last one of the first line that has one, and ends at `;`.
printf '<!-- x; run-id=nope run-id=E ; -->\n<!-- y; run-id=A; -->\n' > "$P_DIR/twice.md"; p_target o/twice main /wt/x >> "$P_DIR/twice.md"
p_run A a; p_run A2 a2; p_run D rundir; p_run D2 rundir; p_run O old; p_run F; p_run S slug; p_run B branch
p_run E ended; : > "$P_RUN/E/done"
printf 'manifest=%s' "$P_DIR/v2.md" > "$P_RUN/F/seat-call"
mkdir -p "$P_RUN/G"; : > "$P_RUN/file"
touch -t 202001010000 "$P_RUN/O"
set_backlog "$(p_rec 1 pending backlog)" "$(p_rec 2 dispatched ended)" "$(p_rec 3 done settled)" "$(p_rec 4 pending a2)" \
  "$(p_rec 5 pending nonexistent)" 'not json' "$(p_rec 6 dispatched twice)" "$(p_rec 7 pending backlog)" "$(p_rec 8 pending none)" \
  "$(p_rec 9 pending settled 'other schema')"
fx_call "$P_STATE" fleet_master_pairs > "$P_DIR/new.out" 2> "$P_DIR/new.err"
( export PACE_ROOT="$PACE"; fx_call "$P_STATE" pairs_each ) > "$P_DIR/each.out"
check "보는 짝의 집합과 순서와 워크트리는 기록마다 읽던 때와 같다" "$(cat "$P_DIR/new.out")" "$(cat "$P_DIR/each.out")"
check "백로그의 짝이 먼저, 그다음 런 디렉터리의 짝이고 끝난 런의 기록·묵은 런·틀린 슬러그·틀린 브랜치는 빠진다" \
  "$(cut -f1,2 "$P_DIR/new.out" | tr '\t\n' ' ,')" "o/h main,o/n master,o/n dev,o/d main,o/v main,o/after main,"
check "같은 짝은 처음 본 워크트리를 쓴다" "$(awk -F'\t' '$1 == "o/n" && $2 == "master" { print $3 }' "$P_DIR/new.out")" "/wt/second"
check "짝을 읽는 동안 오류 줄이 없다" "$(cat "$P_DIR/new.err")" ""

# The numbers of records, of run directories and of check runs add no process.
p_cost() {
  # p_cost <records and run directories> — the programs one reading of the pairs starts.
  local i recs=()
  rm -rf "$P_RUN"; mkdir -p "$P_RUN"
  for ((i = 1; i <= $1; i++)); do
    p_man "n$i" "N$i" o/n master "/wt/$i"; p_run "N$i" "n$i"; recs+=("$(p_rec "$i" dispatched "n$i")")
  done
  set_backlog "${recs[@]}"
  fx_call "$P_STATE" fleet_master_pairs > "$P_DIR/cost.out"
  tool_calls
}
one=$(p_cost 1); many=$(p_cost 20)
check "기록과 런이 20개여도 짝을 읽는 데 부르는 프로그램 수는 1개일 때와 같다" "$many" "$one"
check "그때도 짝은 하나다" "$(cat "$P_DIR/cost.out")" "$(printf 'o/n\tmaster\t/wt/1')"
[ "$one" -gt 0 ] && ok "짝 읽기의 프로그램 수를 센 장치가 살아 있다" || bad "짝 읽기의 프로그램 수를 센 장치가 살아 있다" "$one"

m_fresh m-cost
obs_cost() {
  # obs_cost <check runs> <conclusion> <app> — sets OBS_N to the programs one
  # observation starts and OBS to what it answers.
  local i
  for ((i = 1; i <= $1; i++)); do printf '%s\tcheck %s\tcompleted\t%s\t%s\t\n' "$i" "$i" "$2" "$3"; done > "$TEST_GH/runs.$TIP1"
  rm -rf "$WORK/obs"; mkdir -p "$WORK/obs"
  OBS=$(fx_call "$WORK/xdg" fleet_master_observe_sha o/n "$TIP1" 9999999999 "$WORK/obs")
  OBS_N=$(tool_calls)
}
for v in 'success github-actions 초록' 'failure other-app 판정_불가'; do
  read -r c a st <<< "$v"
  obs_cost 1 "$c" "$a"; one=$OBS_N; obs_cost 40 "$c" "$a"
  check "체크가 40개여도 관측 한 번의 프로그램 수는 1개일 때와 같다 (${st/_/ })" \
    "$OBS_N/$(printf '%s' "$OBS" | jq -r '.state + "/" + (.names | length | tostring)')" "$one/${st/_/ }/40"
done
# An empty field of a check run does not move the ones after it.
{ printf '5\tone\tcompleted\t\tother-app\t\n'; printf '\n6\ttwo\tcompleted\tfailure\t\thttps://example.invalid/job/7\n'; } > "$TEST_GH/runs.$TIP1"
OBS=$(fx_call "$WORK/xdg" fleet_master_observe_sha o/n "$TIP1" 9999999999 "$WORK/obs")
check "결론 칸이 빈 체크는 실패가 아니고 앱 칸이 빈 실패는 판정 불가다" "$(printf '%s' "$OBS" | jq -r '.state + "/" + (.names | join(","))')" "판정 불가/one,two"
printf '101\tbuild (1)\tcompleted\tfailure\tgithub-actions\thttps://github.com/job/x/job/101\n102\t\tcompleted\tsuccess\t\t\n' > "$TEST_GH/runs.$TIP1"
printf 'Run tests\n' > "$TEST_GH/steps.101"; printf 'log\n' > "$TEST_GH/log.101"
OBS=$(fx_call "$WORK/xdg" fleet_master_observe_sha o/n "$TIP1" 9999999999 "$WORK/obs")
check "실패한 체크의 이름과 실행 id 는 그 행의 것이다" \
  "$(printf '%s' "$OBS" | jq -r '[.state, (.checks | join(",")), (.failed_runs | join(",")), (.signatures | join(","))] | join("/")')" "빨강/build (1)/101/build|Run tests"

# --- one read of the remote: how its end is learned --------------------------------
G_DIR="$WORK/ghread"; mkdir -p "$G_DIR/nofifo"
cat > "$G_DIR/gh" <<'EOF'
#!/bin/bash
# gh stub: `api <what>` — what the read does, by its second argument.
if { : >&8; } 2>/dev/null; then echo "fd 8" >> "$G_LOG"; fi
echo "token ${GH_TOKEN:-없음}" >> "$G_LOG"
case "$2" in
  now)  echo body ;;
  rc7)  echo part; exit 7 ;;
  slow) /bin/sleep 3; echo late ;;
  die)  kill -KILL "$PPID"; /bin/sleep 1 ;;
  hang) echo "$$" > "$G_LOG.pid"; exec /bin/sleep 60 ;;
esac
EOF
printf '#!/bin/bash\nexit 1\n' > "$G_DIR/nofifo/mkfifo"
for t in "$TOOLS"/*; do [ "${t##*/}" = mkfifo ] || cp "$t" "$G_DIR/nofifo/"; done
chmod +x "$G_DIR/gh" "$G_DIR/nofifo"/*
export G_LOG="$G_DIR/log"
# The actor with a one-second limit on a read, for the read that never ends.
sed 's/^readonly FLEET_MASTER_GH_SECONDS=20 /readonly FLEET_MASTER_GH_SECONDS=1 /' "$FLEET" > "$FX/fleet-short.sh"
check "상한을 줄인 사본은 그 한 줄만 다르다" "$(diff "$FLEET" "$FX/fleet-short.sh" | grep -c '^>' || true)" "1"
g_read() {
  # g_read <what> — `<rc>/<output>/<descriptor 8 still open>`.
  # shellcheck disable=SC2034
  FLEET_MASTER_CRED="GH_TOKEN=t0"
  local rc=0 open=닫힘
  fleet_master_gh "$G_DIR/out" api "$1" || rc=$?
  if { : >&8; } 2>/dev/null; then open=열림; fi
  case "$(export -p)" in *FLEET_MASTER_CRED*) open="$open,내보냄" ;; esac
  printf '%s/%s/%s' "$rc" "$(cat "$G_DIR/out")" "$open"
}
g_call() { : > "$G_LOG"; G_OUT=$(FX_GH="$G_DIR/gh" fx_call "$WORK/xdg" g_read "$1" 2>/dev/null); }
for via in pipe nofifo; do
  if [ "$via" = pipe ]; then FX_PATH=""; how="파이프"; want=0; else FX_PATH="$G_DIR/nofifo"; how="파이프를 못 만들면 sleep"; want=1; fi
  g_call now;  check "읽기의 끝($how): 출력과 종료 코드 0" "$G_OUT" "0/body/닫힘"
  g_call rc7;  check "읽기의 끝($how): 실패한 gh 의 종료 코드와 출력을 그대로 돌려준다" "$G_OUT" "7/part/닫힘"
  g_call slow; check "읽기의 끝($how): 3초 걸린 읽기" "$G_OUT/$([ "$(tool_calls sleep)" -gt 0 ] && echo 1 || echo 0)" "0/late/닫힘/$want"
  FX_FLEET="$FX/fleet-short.sh"; g_call hang; FX_FLEET=""
  check "읽기의 끝($how): 상한을 넘기면 124 이고 gh 는 남지 않는다" \
    "$G_OUT/$(kill -0 "$(cat "$G_LOG.pid" 2>/dev/null)" 2>/dev/null && echo 남음 || echo 없음)" "124//닫힘/없음"
done
FX_PATH=""
# A read waited for up to the limit answers 124.
g_call die
check "알리지 못하고 죽은 읽기는 상한을 기다리지 않는다" "${G_OUT%%/*}" "137"
g_call now
check "gh 는 기다리는 쪽의 서술자를 물려받지 않고, 자격은 gh 에만 간다" "$(cat "$G_LOG")" "token t0"
check "읽기가 끝나면 임시 디렉터리에 파이프가 남지 않는다" "$(ls "$G_DIR" | grep -c '\.done$' || true)" "0"

# The read credential is taken once a round, whatever the number of reads.
m_fresh m-cred; gh_red "$TIP1" 101
printf 'cred_readonly_env() { echo read >> "$TEST_LOG_DIR/cred.log"; printf "GH_TOKEN=fixture\\n"; }\n' > "$FX/credentials.sh"
: > "$TEST_LOG_DIR/cred.log"; m_round
check "읽기 자격은 점검 한 번에 한 번 읽는다" "$(count_lines "$TEST_LOG_DIR/cred.log")/$([ "$(gh_calls api)" -gt 2 ] && echo 여러읽기)" "1/여러읽기"
rm -f "$FX/credentials.sh"

# --- the observer child between two checks --------------------------------------------
fresh_pace watch-idle; set_backlog; mkdir -p "$WORK/idle/cc-cmds/run"
idle_quiet() {
  # The stage is over once its lock is gone, the pause has begun and nothing has
  # been called for a second.
  local n; [ ! -e "$PACE/master.lock" ] && [ "$(tool_calls sleep)" -gt 0 ] || return 1
  n=$(tool_calls); /bin/sleep 1; [ "$(tool_calls)" = "$n" ] && [ ! -e "$PACE/master.lock" ]
}
idle_watch() {
  # idle_watch [<period>] — an observer child with nothing to read, in $IDLE_W.
  wait_holder >/dev/null 2>&1 & IDLE_JOB=$!; BG_PIDS="$BG_PIDS $IDLE_JOB"
  : > "$TOOL_LOG"
  # `fp_of` reads the start time in UTC, so the child must too.
  TZ=UTC0 PATH="$TOOLS:$PATH" XDG_STATE_HOME="$WORK/idle" FLEET_PACE_ROOT="$PACE" HOME="$HOMEX" XDG_CONFIG_HOME="$WORK/cfg" \
    FLEET_MASTER_INTERVAL_TEST_SECONDS="${1:-}" bash "$FLEET" master-watch - "$IDLE_JOB" "$(fp_of "$IDLE_JOB")" >/dev/null 2>&1 &
  IDLE_W=$!; BG_PIDS="$BG_PIDS $IDLE_W"
}
idle_watch
wait_until idle_quiet; n=$(tool_calls); /bin/sleep 3
check "두 점검 사이의 관측 자식은 sleep 하나로 쉬고 3초 동안 다른 프로그램을 부르지 않는다" "$(tool_calls sleep)/$(tool_calls)" "1/$n"
check "그동안 관측 자식은 살아 있다" "$(kill -0 "$IDLE_W" 2>/dev/null && echo 예 || echo 아니오)" "예"
kill -TERM "$IDLE_W"; wait "$IDLE_W" 2>/dev/null
kill "$IDLE_JOB" 2>/dev/null; wait "$IDLE_JOB" 2>/dev/null
# The job may end right after the child looked at it, so one more pause may begin.
idle_slept() { [ "$(tool_calls sleep)" -ge 2 ]; }
idle_watch 1; wait_until idle_slept
kill "$IDLE_JOB" 2>/dev/null; wait "$IDLE_JOB" 2>/dev/null; n=$(tool_calls sleep)
wait_pid_gone "$IDLE_W" && ok "잡이 끝나면 관측 자식도 끝난다" || bad "잡이 끝나면 관측 자식도 끝난다" "살아 있다"
[ "$(tool_calls sleep)" -le $(( n + 1 )) ] && ok "잡이 끝난 뒤 관측 자식이 새로 쉬는 것은 많아야 한 번이다" \
  || bad "잡이 끝난 뒤 관측 자식이 새로 쉬는 것은 많아야 한 번이다" "$n → $(tool_calls sleep)"
check "끝난 관측 자식은 자리를 남기지 않는다" "$(ls -d "$PACE/master"/watch.* 2>/dev/null | count_lines /dev/stdin)" "0"

# What a signal has to remove takes longer than one second of the wait for a read
# here, so that second runs out while the round is ending. /bin/bash, which on
# macOS is the 3.2 that cuts a trap short then, runs the child.
S_DIR="$WORK/slow-rm"; mkdir -p "$S_DIR"
printf '#!/bin/bash\ncase "$*" in "-rf "*/watch.*|"-rf "*/master.lock) /bin/sleep 2 ;; esac\nexec "%s" "$@"\n' "$(type -P rm)" > "$S_DIR/rm"
printf '#!/bin/bash\necho "$$" > "$G_LOG.pid"\necho "$*" >> "$G_LOG"\nexec /bin/sleep 60\n' > "$S_DIR/gh-hang"
chmod +x "$S_DIR/rm" "$S_DIR/gh-hang"
s_watch() {
  # s_watch <state home> — an observer child under the slow `rm`, in $IDLE_W.
  wait_holder >/dev/null 2>&1 & IDLE_JOB=$!; BG_PIDS="$BG_PIDS $IDLE_JOB"
  : > "$TOOL_LOG"; : > "$G_LOG"
  TZ=UTC0 PATH="$S_DIR:$TOOLS:$PATH" XDG_STATE_HOME="$1" FLEET_PACE_ROOT="$PACE" HOME="$HOMEX" XDG_CONFIG_HOME="$WORK/cfg" \
    FLEET_GH="$S_DIR/gh-hang" /bin/bash "$FLEET" master-watch - "$IDLE_JOB" "$(fp_of "$IDLE_JOB")" >/dev/null 2>&1 &
  IDLE_W=$!; BG_PIDS="$BG_PIDS $IDLE_W"
}
s_term() {
  # s_term — TERM to that child; sets S_RC to its exit code, `-` when it stays.
  kill -TERM "$IDLE_W"
  if wait_until _wait_fixture_gone "$IDLE_W"; then S_RC=0; wait "$IDLE_W" 2>/dev/null || S_RC=$?
  else S_RC=-; kill -KILL "$IDLE_W" 2>/dev/null; fi
  kill "$IDLE_JOB" 2>/dev/null; wait "$IDLE_JOB" 2>/dev/null
}
fresh_pace watch-term; set_backlog
s_watch "$WORK/idle"; wait_until idle_quiet; s_term
check "쉬는 중에 TERM 을 받은 관측 자식은 자리를 치우고 끝난다" \
  "$S_RC/$(ls -d "$PACE/master"/watch.* 2>/dev/null | count_lines /dev/stdin)" "143/0"
# The signal goes to the round alone: the read it waits for does not end first.
m_fresh watch-term-read
s_watch "$WORK/xdg"; wait_until [ -s "$G_LOG" ]
S_ROUND=$(pgrep -P "$IDLE_W"); /bin/sleep 0.3; kill -TERM "$S_ROUND"
wait_until _wait_fixture_gone "$S_ROUND" && S_END=끝남 || S_END=남음
check "원격 읽기를 기다리다 TERM 을 받은 점검은 더 읽지도 쓰지도 않고 끝난다" \
  "$S_END/$(count_lines "$G_LOG")/$([ -e "$PACE/$MFILE_REL" ] && echo 쓰임 || echo 없음)/$([ -e "$PACE/master.lock" ] && echo 잠김 || echo 풀림)" "끝남/1/없음/풀림"
kill "$(cat "$G_LOG.pid")" 2>/dev/null; s_term

# ===========================================================================
# REPAIR ADMISSION — the repair run's own seat
# ===========================================================================
r_fresh() {
  # r_fresh <name> [only] — one rendered pending repair record for E1; with
  # `only` the ordinary record is dropped so an ordinary tick has no head.
  m_fresh "$1"; gh_red "$TIP1" 101; m_round; clear_logs
  if [ "${2:-}" = only ]; then
    jq -c 'select(.kind == "master-repair")' "$PACE/backlog.jsonl" > "$PACE/backlog.new" && mv "$PACE/backlog.new" "$PACE/backlog.jsonl"
  fi
}
r_fresh r-ceil
seats_set X1 X2
fleet dispatch u1 >/dev/null 2>&1
check "다른 런이 도는 함대에서도 수리 레코드는 자기 자리로 기동한다" "$(backlog_field "mr-$E1" '.status + "/" + .dispatched_lane')" "done/u1"
check "기동한 것은 수리 매니페스트의 런 하나다" \
  "$(grep -c "run --manifest $TEST_REPAIR_DIR/rr-$E1.plan.md" "$TEST_LOG_DIR/run.log" || true)/$(count_lines "$TEST_LOG_DIR/run.log")" "1/1"
check "그 틱은 보통 머리를 기동하지 않는다" "$(backlog_status m1)" "pending"
check "기동 값: 수리 런은 기동 기록이 없는 런으로 넘겨진다" \
  "$(grep '^run ' "$TEST_LOG_DIR/launch.log")" "run rr-$E1||없음"
check "기동 값: 수리 런을 준비하는 게이트 호출도 기동 기록이 없는 런으로 넘겨받는다" \
  "$(grep '^gate ' "$TEST_LOG_DIR/launch.log" | LC_ALL=C sort -u)" "gate rr-$E1||없음"
check "수리 런의 표지는 넷째·다섯째 줄에 종류와 실행기 자신의 pid 를 싣는다" \
  "$(grep " rr-$E1 " "$TEST_LOG_DIR/marks.log" | awk '{ split($1, a, "."); print a[1], $2, $3, $4, ($5 == a[2]) ? "자기" : "남" }' | tail -1)" \
  "u1 yes rr-$E1 master-repair 자기"
check "수리 런도 면제허락 행으로 자리를 남긴다" \
  "$(awk -F'\t' -v r="rr-$E1" '$3 == r { print $2 "/" $5 "/" $12 }' "$PACE/admission.tsv")" "면제허락/복구/복구자리"
check "끝나면 수리 표지가 남지 않는다" "$(ls "$PACE/busy" | tr '\n' ' ')" ""

r_fresh r-seat only
wait_holder >/dev/null 2>&1 & RP3=$!; BG_PIDS="$BG_PIDS $RP3"
mark u2 "$RP3" rr-other; printf 'master-repair\n1\n' >> "$PACE/busy/u2.$RP3"
fleet dispatch u1 >/dev/null 2>"$WORK/r-seat.err"
check "산 수리 표지가 자리 수만큼이면 거부 행 repair-seat, 판정 칸은 -" "$(cut -f2-4,6 "$PACE/refusals.tsv")" "$(printf 'u1\trepair-seat\t-\t-')"
check "거부된 수리 레코드는 pending 으로 남고 거부 절을 싣는다" \
  "$(backlog_field "mr-$E1" '.status + "/" + .last_refusal_clause + "/" + .last_refusal_verdict')" "pending/repair-seat/-"
check "보통 머리는 수리 레코드를 집지 않는다" "$(grep -c 'pending 레코드가 없다' "$WORK/r-seat.err" || true)/$(count_lines "$TEST_LOG_DIR/run.log")" "1/0"
kill "$RP3" 2>/dev/null; wait "$RP3" 2>/dev/null
fleet dispatch u1 >/dev/null 2>&1
check "수리 자리가 비면 다음 틱에 기동한다" "$(backlog_status "mr-$E1")" "done"

repair_append() {
  # repair_append <event id> — render with the stub and append the record the
  # master stage would, under backlog.lock (the lanes may be rewriting it).
  local out m at dl rec n=0
  out=$(bash "$FX/repair.sh" render --slug "$SLUG" --base master --event "$1" --worktree "$WT")
  m=$(printf '%s\n' "$out" | sed -n 's/^manifest=//p'); at=$(printf '%s\n' "$out" | sed -n 's/^rendered_at=//p')
  dl=$(printf '%s\n' "$out" | sed -n 's/^deadline=//p')
  rec=$(jq -cn --arg e "$1" --arg m "$m" --arg at "$at" --arg dl "$dl" --arg bc "$BASE" '
    {schema: "cc-pace-backlog v1", id: ("mr-" + $e), kind: "master-repair", event_id: $e, slug: "o/n", base: "master",
     status: "pending", enqueued_at: $at, authorized_at: $at, deadline: $dl, base_commit: $bc,
     doc_sha256: "(해당 없음)", manifest_path: $m, lane: ""}')
  wait_until backlog_lock_take || return 1
  printf '%s\n' "$rec" >> "$PACE/backlog.jsonl"; rm -rf "$PACE/backlog.lock"
}
backlog_lock_take() { mkdir "$PACE/backlog.lock" 2>/dev/null; }
EA=aaaaaaaaaaa1; EB=bbbbbbbbbbb2; EX=ccccccccccc3
run_started() { [ "$(count_lines "$TEST_LOG_DIR/run.log")" != 0 ]; }
rec_there() { [ -n "$(backlog_field "mr-$E1" .status 2>/dev/null)" ]; }
fx_procs() { pgrep -f "$FX/fleet.sh (master-watch|master-once|repair-run|launch-exec)" | count_lines /dev/stdin; }
fx_quiet() { [ "$(fx_procs)" = 0 ]; }
r_dispatched() { [ "$(backlog_status "mr-$1")" = dispatched ] || [ "$(backlog_status "mr-$1")" = done ]; }

# Two runs are alive; two repair records: the first takes the repair
# seat, the second is refused while the first runs.
m_fresh r-two; set_backlog; seats_set X1 X2
repair_append "$EA"; repair_append "$EB"
TEST_REPAIR_RUN_SLEEP=4 fleet dispatch u1 >/dev/null 2>"$WORK/r-two-u1.err" &
r2_u1=$!; BG_PIDS="$BG_PIDS $r2_u1"
wait_until r_dispatched "$EA"
FLEET_NO_SETTLE=1 fleet dispatch u2 >/dev/null 2>"$WORK/r-two-u2.err"
check "다른 런이 도는 함대에서 첫 수리 레코드는 dispatched" "$(backlog_field "mr-$EA" '.status + "/" + .dispatched_lane')" "dispatched/u1"
check "같은 때 둘째 수리 레코드는 repair-seat 거부 행을 남기고 pending 이다" \
  "$(awk -F'\t' -v id="mr-$EB" '$3 == "repair-seat" && $5 == id { n++ } END { print (n > 0) ? "있다" : "없다" }' "$PACE/refusals.tsv")/$(backlog_status "mr-$EB")" "있다/pending"
wait "$r2_u1"
check "첫 수리 런은 끝나 done 이고 둘째는 그동안 뜨지 않았다" \
  "$(backlog_status "mr-$EA")/$(grep -c "rr-$EB" "$TEST_LOG_DIR/run.log" || true)" "done/0"

r_fresh r-window only; usage_write '.accounts[1].windows.five_hour.utilization = 0.80'
fleet dispatch u1 >/dev/null 2>&1
check "5시간 창이 닫힌 계정에서는 수리 레코드도 거부된다 (window)" "$(cut -f3,4,6 "$PACE/refusals.tsv")/$(backlog_status "mr-$E1")" "$(printf 'window\t-\tover')/pending"
r_fresh r-unread only; usage_gone
fleet dispatch u1 >/dev/null 2>&1
check "5시간 창을 읽지 못해도 수리 레코드는 기동한다" "$(backlog_status "mr-$E1")/$(count_lines "$PACE/refusals.tsv")" "done/0"
r_fresh r-critical only
TEST_PRESSURE=4 fleet dispatch u1 >/dev/null 2>&1
check "메모리 압력이 위급하면 수리 레코드도 기다린다 (admission)" \
  "$(cut -f3,4,6 "$PACE/refusals.tsv")/$(backlog_status "mr-$E1")" "$(printf 'admission\t-\t메모리위급')/pending"
: > "$PACE/admission.off"
TEST_PRESSURE=4 fleet dispatch u1 >/dev/null 2>&1
check "admission.off 면 그때도 수리 레코드는 기동한다" "$(backlog_status "mr-$E1")" "done"
# No repair record is pending when the tick reads the pressure, and one is added
# while the tick waits for backlog.lock, which this scenario holds. The ordinary
# record keeps the tick from ending as one with nothing to do.
m_fresh r-late; set_backlog "$(backlog_record x0)"; repair_append "$EA"
mv "$PACE/backlog.jsonl" "$WORK/r-late.jsonl"; set_backlog "$(backlog_record x0)"
pressure_read() { grep -q vm_pressure_level "$TEST_LOG_DIR/sysctl.log" 2>/dev/null; }
mkdir "$PACE/backlog.lock"
TEST_PRESSURE=4 fleet dispatch u1 >/dev/null 2>&1 & RL=$!; BG_PIDS="$BG_PIDS $RL"
wait_until pressure_read
mv "$WORK/r-late.jsonl" "$PACE/backlog.jsonl"; rm -rf "$PACE/backlog.lock"
wait "$RL"
check "락을 기다리는 사이 더해진 수리 레코드도 메모리 압력이 위급하면 기다린다" \
  "$(grep "mr-$EA" "$PACE/refusals.tsv" 2>/dev/null | cut -f3,4,6)/$(backlog_status "mr-$EA")" "$(printf 'admission\t-\t메모리위급')/pending"
r_fresh r-switch only; printf 'o/n\n' > "$PACE/master-repair.off"
fleet dispatch u1 >/dev/null 2>&1
check "스위치가 끈 저장소의 수리 레코드는 거부된다 (switch)" "$(cut -f3,6 "$PACE/refusals.tsv")/$(backlog_status "mr-$E1")" "$(printf 'switch\t-')/pending"
# The oldest pending repair record is switched off; a younger one of another
# repository is still claimed by the same tick.
m_fresh r-switch-two; set_backlog
repair_append "$EA"; repair_append "$EB"
jq -c --arg id "mr-$EB" 'if .id == $id then .slug = "p/q" else . end' "$PACE/backlog.jsonl" > "$PACE/backlog.new" \
  && mv "$PACE/backlog.new" "$PACE/backlog.jsonl"
printf 'o/n\n' > "$PACE/master-repair.off"
fleet dispatch u1 >/dev/null 2>&1
check "스위치가 끈 가장 오래된 수리 레코드는 다른 저장소의 수리 레코드를 막지 않는다" \
  "$(backlog_status "mr-$EA")/$(backlog_field "mr-$EB" '.status + "/" + .dispatched_lane')" "pending/done/u1"
check "건너뛴 머리 레코드의 switch 거부 행은 남는다" \
  "$(awk -F'\t' -v id="mr-$EA" '$3 == "switch" && $5 == id { n++ } END { print n + 0 }' "$PACE/refusals.tsv")" "1"
# A switched-off repair record with no id cannot be passed over by id; the
# claim still ends, with one refusal row.
m_fresh r-switch-noid; set_backlog
repair_append "$EA"
jq -c 'del(.id)' "$PACE/backlog.jsonl" > "$PACE/backlog.new" && mv "$PACE/backlog.new" "$PACE/backlog.jsonl"
printf 'o/n\n' > "$PACE/master-repair.off"
fleet dispatch u1 >/dev/null 2>&1
check "id 가 없는 스위치 레코드에서도 수리 입장은 끝나고 거부 행은 하나다" \
  "$(awk -F'\t' '$3 == "switch" { n++ } END { print n + 0 }' "$PACE/refusals.tsv")/$(jq -r 'select(.event_id == "'"$EA"'") | .status' "$PACE/backlog.jsonl")" "1/pending"
d_fresh r-unrec x0
set_backlog "$(backlog_record mr-x '.kind = "master-repair" | .event_id = "abcdef012345" | .slug = "o/n" | .base = "master"')"
fleet dispatch u1 >/dev/null 2>&1
check "수리 사건 행이 없는 매니페스트의 수리 레코드는 park repair-unrecognized" \
  "$(backlog_field mr-x '.status + " " + .park_reason')/$(count_lines "$TEST_LOG_DIR/run.log")" "parked repair-unrecognized/0"

# --- a dispatch started in `/`: the run passes the real driver's manifest check ----
# launchd starts the dispatch job in `/`, and the driver refuses a current
# directory outside the repositories the manifest declares. The stub driver hands
# the manifest to the real one's kickoff checks from wherever it was started.
WT_P=$(cd "$WT" && pwd -P)
k_manifest() {
  # k_manifest <file> <run id> [<event id>] — a manifest the real driver's kickoff
  # checks accept, for the remoteless $WT; with an event id, a repair run's.
  local trow tdig
  trow="- \`target\` | 별칭=home | 메인 워크트리=$WT | 공통 git 디렉터리=$WT_MAIN/.git | 베이스 브랜치=$(cd "$WT" && git symbolic-ref --short HEAD) | 홈=예 | 원격 슬러그=$SLUG | 절단점=커밋 | 말단 행위 상한=없음"
  tdig=$(printf '%s\n' "$trow" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$2"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$2"
    printf '     anchor-kind=repo; anchor-key=%s;\n' "$SLUG"
    printf '     owner-doc=(없음); origin-worktree=%s; -->\n\n' "$WT"
    printf '**설계 문서 전체 sha256**: (해당 없음)\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2026-08-25T00:00:00Z\n**런 id**: %s\n' "$2"
    printf '**앵커 종류**: repo\n**앵커 키**: %s\n**사용자 확인 문면**: 돌려라\n\n' "$SLUG"
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$tdig" "$trow"
    printf '## 요소\n**설계 문서**: (없음)\n**적용 주체**: (해당 없음)\n\n'
    printf '## 실행 계획\n**승인 문면**: 진행\n```json\n{ "steps": ["audit", "implement"] }\n```\n\n'
    printf '## 인가\n**런 최대 절단점**: 커밋\n**종료 지점**: 커밋\n'
    printf '**벽시계 마감**: 2026-08-26T09:00:00Z\n**시각 정합 마커**: 없음\n'
    printf '**사다리 가용 단 수**: 2\n**미선언 상황 처분**: park\n'
    printf -- '- `종료 절` | id=C1 | 문면=커밋됐다 | 근거 처분=런 안 사실\n'
    [ -z "${3:-}" ] || printf -- '- `수리 사건` | %s | master | %s | %064d\n' "$SLUG" "$3" 0
  } > "$1"
}
k_real() { printf '%s/%s' "$(grep -c '매니페스트 검사 통과' "$TEST_LOG_DIR/real.log" 2>/dev/null || true)" "$(tr '\n' ' ' < "$TEST_LOG_DIR/real-rc.log" 2>/dev/null)"; }
k_cwds() { sed -n "s/^$1 $2 //p" "$TEST_LOG_DIR/cwd.log" 2>/dev/null | sort -u; }
k_from_root() {
  # k_from_root <manifest> — the real checks called in `/` with nothing between:
  # how many lines stop on the current directory, and the exit code.
  rm -f "$TEST_LOG_DIR/real.log" "$TEST_LOG_DIR/real-rc.log"
  ( cd / && "$WORK/bin/real-preflight" "$1" )
  printf '%s/%s' "$(grep -c '현재 디렉터리가 매니페스트에 선언된 어느 대상의 레포도 아닙니다: / ' "$TEST_LOG_DIR/real.log" || true)" "$(cat "$TEST_LOG_DIR/real-rc.log")"
}
K_RID=20260825-deadbeef; K_MAN="$WORK/$K_RID.plan.md"; k_manifest "$K_MAN" "$K_RID"
k_backlog() { backlog_record "$1" ".manifest_path = \"$K_MAN\" | .doc_sha256 = \"(해당 없음)\""; }
d_fresh k-root k1; set_backlog "$(k_backlog k1)"; rm -rf "$WORK/xdg/cc-cmds/run/$K_RID"
( cd / && TEST_RUN_REAL="$WORK/bin/real-preflight" fleet dispatch u1 ) >/dev/null 2>"$WORK/k-root.err"
check "/ 에서 디스패치한 무인 백로그 런은 실제 run.sh 의 매니페스트 검사를 통과하고 종료 코드 0 이다" "$(k_real)" "1/0 "
check "/ 에서 디스패치한 무인 백로그 런의 스냅샷은 origin-worktree 에서 돈다" "$(k_cwds gate "$K_RID")" "$WT_P"
check "같은 백로그 매니페스트로 실제 run.sh 를 / 에서 바로 부르면 현재 디렉터리에서 멈춘다" "$(k_from_root "$K_MAN")" "1/1"
r_fresh k-root-repair only; k_manifest "$TEST_REPAIR_DIR/rr-$E1.plan.md" "rr-$E1" "$E1"
( cd / && TEST_RUN_REAL="$WORK/bin/real-preflight" fleet dispatch u1 ) >/dev/null 2>"$WORK/k-root-repair.err"
check "/ 에서 디스패치한 수리 런은 실제 run.sh 의 매니페스트 검사를 통과하고 종료 코드 0 이다" "$(k_real)" "1/0 "
check "/ 에서 디스패치한 수리 런의 스냅샷은 origin-worktree 에서 돈다" "$(k_cwds gate "rr-$E1")" "$WT_P"
check "같은 수리 매니페스트로 실제 run.sh 를 / 에서 바로 부르면 현재 디렉터리에서 멈춘다" \
  "$(k_from_root "$TEST_REPAIR_DIR/rr-$E1.plan.md")" "1/1"

# --- a run that never started a shift ----------------------------------------------
K_RD="$WORK/xdg/cc-cmds/run/rr-$E1"; K_LEDGER="$WT_MAIN/docs/pipeline-run/rr-$E1.md"
k_reason() {
  # k_reason — the next round's repair state and reason. `done` is dated back, so
  # the round comes after the end. An ordinary pending record names the pair: an
  # ended run alone leaves it unwatched.
  [ ! -e "$K_RD/done" ] || touch -t 202001010000 "$K_RD/done"
  backlog_record m1 ".manifest_path = \"$MMAN\"" >> "$PACE/backlog.jsonl"
  m_round; mf '.events[0].repair | .state + "/" + .reason'
}
r_fresh k-never only; rm -f "$K_LEDGER"
TEST_RUN_RC=1 fleet dispatch u1 >/dev/null 2>"$WORK/k-never.err"
check "시작하지 못한 수리 런: 레코드는 done 이고 종료 코드를 숫자로 싣는다" \
  "$(backlog_field "mr-$E1" '.status + "/" + (.start_failed_rc | type) + "/" + (.start_failed_rc | tostring)')" "done/number/1"
check "시작하지 못한 수리 런: done 한 줄의 첫 낱말은 시각이다" "$(cat "$K_RD/done" 2>/dev/null)" "$(iso "$NOW") 종단 — 교대를 시작하지 못함 (rc=1)"
check "시작하지 못한 수리 런: 종료 줄 바로 뒤에 까닭이 로그로 남는다" \
  "$(grep -A 1 "mr-$E1 종료 rc=1" "$WORK/k-never.err" | grep -c "run u1: mr-$E1 는 교대를 시작하지 못했다 (rc=1)" || true)" "1"
check "시작하지 못한 수리 런: 원장에 종료 행을 쓰지 않는다" "$(grep -c '결정=종료' "$K_LEDGER" || true)" "0"
check "시작하지 못한 수리 런 → 띄울 수 없음, 사유는 시작하지 못함과 종료 코드" "$(k_reason)" "띄울 수 없음/수리 런이 교대를 시작하지 못함 (rc=1)"
check "시작하지 못한 수리 런의 사건에는 레코드가 하나뿐이다" "$(repair_recs)" "1"

k_keep() {
  # k_keep <name> <expected done> — a repair run that is not a failed start: no
  # exit code in the record, `done` as the run left it, the reason as for any end.
  TEST_RUN_RC="$K_RC" TEST_RUN_DONE="$2" fleet dispatch u1 >/dev/null 2>&1
  check "$1: 시작 실패로 적지 않고 done 도 건드리지 않는다" \
    "$(backlog_field "mr-$E1" '.status + "/" + (.start_failed_rc | tostring)')/$(cat "$K_RD/done" 2>/dev/null)" "done/null/$2"
  check "$1: 사유 문면은 그대로다" "$(k_reason)" "띄울 수 없음/수리 런이 해소 없이 끝남 (-)"
}
r_fresh k-own-done only; rm -f "$K_LEDGER"
K_RC=1 k_keep "종료 코드 1 에 자기 done 이 있는 수리 런" "2026-08-25T01:00:00Z 종단 — 시험"
r_fresh k-segment only; printf -- '- `segment` | S1 | 계획됨\n' > "$K_LEDGER"
K_RC=1 k_keep "원장에 segment 행이 있는 수리 런" ""
r_fresh k-end-row only; printf -- '- `자율 승인` | 교대=1 | 결정=종료 | 근거=시험\n' > "$K_LEDGER"
K_RC=1 k_keep "원장에 종료 행이 있는 수리 런" ""
r_fresh k-zero only; rm -f "$K_LEDGER"
K_RC=0 k_keep "종료 코드 0 인 수리 런" ""
r_fresh k-signal only; rm -f "$K_LEDGER"
K_RC=143 k_keep "신호로 끝난 수리 런" ""
rm -f "$K_LEDGER"

# A worktree that goes away after the record was claimed: the snapshot removes it.
K_GONE="$WORK/wt-gone"
( cd "$WT" && git worktree add -q "$K_GONE" -b gone ) >/dev/null 2>&1
printf '<!-- cc-run-manifest v1; run-id=KG; owner-doc=docs/x.md; origin-worktree=%s; -->\n\n**설계 문서 전체 sha256**: %s\n' "$K_GONE" "$DOC_SHA" > "$WORK/KG.plan.md"
d_fresh k-gone kg1; set_backlog "$(backlog_record kg1 ".manifest_path = \"$WORK/KG.plan.md\"")"; rm -rf "$WORK/xdg/cc-cmds/run/KG"
TEST_GATE_RM_WT="$K_GONE" fleet dispatch u1 >/dev/null 2>&1
check "origin-worktree 로 옮기지 못하면 run.sh 를 부르지 않고 시작하지 못한 것으로 적는다" \
  "$(count_lines "$TEST_LOG_DIR/gate.log")/$(count_lines "$TEST_LOG_DIR/run.log")/$(backlog_field kg1 '.status + "/" + (.start_failed_rc | tostring)')/$(cat "$WORK/xdg/cc-cmds/run/KG/done" 2>/dev/null)" \
  "1/0/done/1/$(iso "$NOW") 종단 — 교대를 시작하지 못함 (rc=1)"
( cd "$WT" && git worktree prune ) >/dev/null 2>&1
mkdir -p "$WORK/k-empty"
fx_call "$WORK/xdg" fleet_run_never_started 1 "$WORK/k-empty" "$WORK/k-empty/none.md"; rc=$?
check "원장이 없는 런도 시작하지 못한 것으로 가린다" "$rc" "0"

# --- the observer child: a repair run while every lane's own run is going ---------
# Both lanes hold a run; a repair record appended meanwhile is taken by one of
# their observer children, and the repair run outlives both lane runs and the
# launchers that held them.
m_fresh r-both; gh_green "$TIP1"; m_manifest "$WORK/M2.plan.md" M2
set_backlog "$(backlog_record m1 ".manifest_path = \"$MMAN\"")" "$(backlog_record m2 ".manifest_path = \"$WORK/M2.plan.md\"")"
for l in u1 u2; do
  TEST_RUN_SLEEP=3 TEST_REPAIR_RUN_SLEEP=8 FLEET_MASTER_INTERVAL_TEST_SECONDS=2 fleet dispatch "$l" >/dev/null 2>"$WORK/r-both-$l.err" &
  eval "rb_$l=\$!"; eval "BG_PIDS=\"\$BG_PIDS \$rb_$l\""
done
runs_two() { [ "$(count_lines "$TEST_LOG_DIR/run.log")" -ge 2 ]; }
wait_until runs_two
check "런이 도는 동안에는 그 프로세스들이 보인다" "$(fx_quiet && echo 아니오 || echo 예)" "예"
repair_append "$EX"
wait_until r_dispatched "$EX"
check "두 레인이 모두 런을 쥔 동안 덧붙인 수리 레코드는 몇 회차 안에 dispatched 다" "$(r_dispatched "$EX" && echo 예 || echo 아니오)" "예"
wait "$rb_u1" "$rb_u2"
wait_until fx_quiet
check "두 레인의 런과 수리 런이 한 번씩 끝까지 돈다" \
  "$(backlog_status m1)/$(backlog_status m2)/$(backlog_status "mr-$EX")/$(grep -c "run --manifest $TEST_REPAIR_DIR/rr-$EX.plan.md" "$TEST_LOG_DIR/run.log" || true)" "done/done/done/1"
check "런이 끝나면 master-watch·repair-run·실행기 프로세스가 남지 않는다" "$(fx_procs)" "0"
check "런이 끝나면 실행 표지와 관측 자식의 자리가 남지 않는다" "$(ls "$PACE/busy" 2>/dev/null | count_lines /dev/stdin)/$(ls -d "$PACE/master"/watch.* 2>/dev/null | count_lines /dev/stdin)" "0/0"

# The base breaking while one lane runs: the observer child's own reading
# enqueues the record, and an idle lane's tick races the child for it.
m_fresh r-race; gh_green "$TIP1"
TEST_RUN_SLEEP=5 FLEET_MASTER_INTERVAL_TEST_SECONDS=2 fleet dispatch u1 >/dev/null 2>"$WORK/r-race.err" &
rr_u1=$!; BG_PIDS="$BG_PIDS $rr_u1"
wait_until run_started
gh_red "$TIP1" 101
wait_until rec_there
TEST_RUN_SLEEP=5 fleet dispatch u2 >/dev/null 2>"$WORK/r-race-u2.err" &
rr_u2=$!; BG_PIDS="$BG_PIDS $rr_u2"
wait "$rr_u1" "$rr_u2"
wait_until fx_quiet
check "쉬는 레인의 틱과 관측 자식이 함께 집어도 수리 런은 한 번 돈다" \
  "$(grep -c "run --manifest $TEST_REPAIR_DIR/rr-$E1.plan.md" "$TEST_LOG_DIR/run.log" || true)/$(backlog_status "mr-$E1")" "1/done"
check "경합 뒤에도 프로세스가 남지 않는다" "$(fx_procs)" "0"

# --- the observer child keeps the reading fresh; one stage at a time ---------------
# The real clock, so each round's observed_at is its own.
NOW=$(date -u +%s); export TEST_NOW="$NOW"
m_fresh r5; m_manifest "$WORK/M2.plan.md" M2
set_backlog "$(backlog_record m1 ".manifest_path = \"$MMAN\"")" "$(backlog_record m2 ".manifest_path = \"$WORK/M2.plan.md\"")"
gh_red "$TIP1" 101
for l in u1 u2; do
  FLEET_NOW_PIN='' TEST_RUN_HOLD="$WORK/r5.release" FLEET_MASTER_INTERVAL_TEST_SECONDS=2 fleet dispatch "$l" >/dev/null 2>"$WORK/r5-$l.err" &
  eval "r5_$l=\$!"; eval "BG_PIDS=\"\$BG_PIDS \$r5_$l\""
done
# The runs last until the reading has been seen at its third distinct
# observed_at, so a host where one round takes longer than the 2-second
# interval still shows the reading moving. Every sample also records the most
# holders master.lock ever named.
seen=""; holders=0; n_seen=0
r5_sample() {
  local o h
  o=$(mf .observed_at); [ -z "$o" ] || seen=$(printf '%s\n%s' "$seen" "$o")
  if [ -d "$PACE/master.lock" ]; then
    h=$(count_lines "$PACE/master.lock/pid"); [ "$h" -le "$holders" ] || holders=$h
  fi
  n_seen=$(printf '%s\n' "$seen" | grep -v '^$' | sort -u | count_lines /dev/stdin)
  [ "$n_seen" -ge 3 ]
}
wait_until r5_sample
: > "$WORK/r5.release"
wait "$r5_u1" "$r5_u2"
wait_until fx_quiet
[ "$n_seen" -ge 3 ] && ok "관측 자식이 도는 동안 observed_at 이 두 번 이상 바뀐다 ($n_seen 가지)" \
  || bad "관측 자식이 도는 동안 observed_at 이 두 번 이상 바뀐다" "값 $n_seen 가지"
[ "$holders" -le 1 ] && ok "master.lock 의 보유자는 언제나 하나 이하다" || bad "master.lock 의 보유자는 언제나 하나 이하다" "$holders"
check "런이 끝나면 master-watch 프로세스가 남지 않는다" "$(fx_procs)" "0"
[ -d "$PACE/master.lock" ] && bad "런이 끝나면 master.lock 이 남지 않는다" "남아 있다" || ok "런이 끝나면 master.lock 이 남지 않는다"

# --- one round for the resident observer ---------------------------------------------
m_fresh r-once; gh_green "$TIP1"; repair_append "$EX"
fleet master-once X.Y >/dev/null 2>&1; rc=$?
check "master-once: 레인 id 형식이 아니면 usage 오류(2)" "$rc" "2"
mkdir -p "$PACE/log"; head -c 1048577 /dev/zero > "$PACE/log/master-once.log"
fleet master-once - >"$WORK/once.out" 2>&1; rc=$?
check "master-once: 단계를 떼어 놓고 아무것도 찍지 않은 채 0 으로 끝난다" "$rc:$(count_lines "$WORK/once.out")" "0:0"
reading_there() { [ -n "$(mf .state)" ]; }
wait_until reading_there; wait_until fx_quiet
check "master-once: 떼어 놓은 프로세스가 베이스를 한 번 읽는다" "$(mf '.state + "/" + .tip')" "초록/$TIP1"
check "master-once: 레인이 없으면 수리 기록을 집지 않는다" "$(backlog_status "mr-$EX")" "pending"
check "master-once: 1MB 를 넘긴 로그는 비우고 쓴다" \
  "$( [ "$(wc -c < "$PACE/log/master-once.log")" -lt 1048577 ] && printf yes || printf no)" "yes"
rm -f "$PACE/$MFILE_REL"
FLEET_MASTER_INTERVAL_TEST_SECONDS=2 CC_OBSERVER_PID=$$ CLAUDE_CODE_SESSION_ID=s-observer TMUX_PANE=%9 fleet master-once u1 >/dev/null 2>&1
once_done() { [ "$(backlog_status "mr-$EX")" = done ]; }
wait_until once_done; wait_until fx_quiet
check "master-once: 자리가 비었으면 기다리던 수리 런을 그 레인으로 한 번 띄운다" \
  "$(backlog_field "mr-$EX" '.status + "/" + .dispatched_lane'):$(grep -c "rr-$EX" "$TEST_LOG_DIR/run.log" || true):$(mf .state)" "done/u1:1:초록"
check "master-once: 보통 기록은 집지 않고 표지와 락을 남기지 않는다" \
  "$(backlog_status m1):$(ls "$PACE/busy" 2>/dev/null | count_lines /dev/stdin):$( [ -d "$PACE/master.lock" ] && printf 남음 || printf 없음)" "pending:0:없음"
check "master-once: 띄운 수리 런은 관측 데몬의 pid 와 세션과 칸을 물려받지 않는다" "$(cat "$TEST_LOG_DIR/session.log")" "run ||"
# The round is told to end at the moment the lock directory was made: the stub
# makes it, then signals the round and itself.
MKB="$WORK/bin-mkdir"; mkdir -p "$MKB"
cat > "$MKB/mkdir" <<EOF
#!/usr/bin/env bash
$(command -v mkdir) "\$@" || exit \$?
case "\$*" in */master.lock) : > "$WORK/lock.made"; kill -TERM "\$PPID" "\$\$" ;; esac
exit 0
EOF
chmod +x "$MKB/mkdir"
m_fresh r-once-cut; gh_green "$TIP1"
PATH="$MKB:$PATH" fleet master-once - run >/dev/null 2>&1
check "master-once: 락을 잡는 순간 끝내라는 신호를 받으면 읽지 않고 락도 남기지 않는다" \
  "$( [ -e "$WORK/lock.made" ] && printf 만듦 || printf 못만듦):$(mf .state):$( [ -d "$PACE/master.lock" ] && printf 남음 || printf 없음)" "만듦::없음"
m_fresh r-once-nodetach; gh_green "$TIP1"
PATH="$NB" fleet master-once u1 >/dev/null 2>&1; rc=$?
check "master-once: 떼어 낼 도구가 없으면 단계를 돌리지 않고 1 로 끝난다" "$rc:$(mf .state)" "1:"

# --- the observer child hands its run over -------------------------------------------
# A copy of the fixture with an observer that logs what it was asked and answers
# with the first line of a file, so an answer can change between two rounds.
AO="$WORK/aorch"; mkdir -p "$AO"
cp "$FX"/*.sh "$FX/fleet-agent.plist.in" "$AO/"
cat > "$AO/observer.py" <<'EOF'
import os, sys
d = os.environ["TEST_LOG_DIR"]
with open(os.path.join(d, "adopt.log"), "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
with open(os.path.join(d, "adopt.rc")) as f:
    sys.exit(int(f.readline()))
EOF
wait_holder >/dev/null 2>&1 & AJ=$!; BG_PIDS="$BG_PIDS $AJ"
AJ_FP=$( . "$FX/liveness.sh"; cc_proc_fingerprint "$AJ" )
ao_watch() { FLEET_UNDER_TEST="$AO/fleet.sh" fleet_bare master-watch u1 "$AJ" "$AJ_FP" "$WORK/xdg/cc-cmds/run/AO1"; }
ao_asked() { [ "$(count_lines "$TEST_LOG_DIR/adopt.log")" -ge "$1" ]; }
ao_owner() { sed -n '1p' "$PACE/master/watch.$AJ/owner" 2>/dev/null; }
ao_sleep() { [ -n "$(ao_owner)" ] && AO_SLEEP=$(pgrep -P "$(ao_owner)" -x sleep) && [ -n "$AO_SLEEP" ]; }
m_fresh r-adopt; gh_green "$TIP1"; echo 0 > "$TEST_LOG_DIR/adopt.rc"
ao_watch >/dev/null 2>"$WORK/adopt.err"; rc=$?
check "관측 자식: 관측 데몬이 런을 맡으면 단계를 돌리지 않고 0 으로 끝난다" \
  "$rc:$(grep -c '관측 데몬이 이 런을 맡았다' "$WORK/adopt.err" || true):$(count_lines "$TEST_GH/calls"):$( [ -d "$PACE/master/watch.$AJ" ] && printf 남음 || printf 없음)" "0:1:0:없음"
check "관측 자식: 런 디렉터리와 레인을 master 작업으로 맡긴다" "$(cat "$TEST_LOG_DIR/adopt.log")" \
  "adopt --run-dir $WORK/xdg/cc-cmds/run/AO1 --job master -- u1"
m_fresh r-refuse; gh_green "$TIP1"; echo 2 > "$TEST_LOG_DIR/adopt.rc"
FLEET_MASTER_INTERVAL_TEST_SECONDS=1 ao_watch >/dev/null 2>"$WORK/refuse.err" & AW=$!; BG_PIDS="$BG_PIDS $AW"
wait_until ao_asked 2
check "관측 자식: 거절되면 스스로 베이스를 읽고 다음 바퀴에 다시 맡긴다" "$(mf .state)" "초록"
echo 0 > "$TEST_LOG_DIR/adopt.rc"
wait "$AW"; rc=$?
check "관측 자식: 나중 바퀴에 맡겨져도 끝난다" "$rc:$(grep -c '관측 데몬이 이 런을 맡았다' "$WORK/refuse.err" || true)" "0:1"
m_fresh r-term; gh_green "$TIP1"; echo 2 > "$TEST_LOG_DIR/adopt.rc"
ao_watch >/dev/null 2>&1 & AW=$!; BG_PIDS="$BG_PIDS $AW"
wait_until ao_sleep
kill -TERM "$(ao_owner)"
wait "$AW"; rc=$?
check "관측 자식: 쉬는 중에 종료 신호를 받으면 바로 끝나고 sleep 과 자리를 남기지 않는다" \
  "$rc:$(kill -0 "$AO_SLEEP" 2>/dev/null && printf 산다 || printf 끝남):$( [ -d "$PACE/master/watch.$AJ" ] && printf 남음 || printf 없음)" "143:끝남:없음"
kill "$AJ" 2>/dev/null; wait "$AJ" 2>/dev/null

# ===========================================================================
# SOURCE GREPS
# ===========================================================================
check "분리 실행 헬퍼를 부르는 자리는 fleet_launch_spawn 과 fleet_master_once 둘이다" \
  "$(grep -c '^ *cc_detach_exec ' "$ORCH/fleet.sh" || true)/$(fn_body "$ORCH/fleet.sh" fleet_launch_spawn | grep -c '^ *cc_detach_exec ' || true)/$(fn_body "$ORCH/fleet.sh" fleet_master_once | grep -c '^ *cc_detach_exec ' || true)" "2/1/1"
check "fleet.sh 는 알림기를 부르지 않는다" "$(grep -c -i -e 'notify' -e 'terminal-notifier' "$ORCH/fleet.sh" || true)" "0"
check "fleet.sh 는 nohup 을 쓰지 않는다" "$(grep -c 'nohup' "$ORCH/fleet.sh" || true)" "0"
check "워처 기동 줄은 정확히 하나다" "$(grep -c 'watch\.sh" --run-dir' "$ORCH/fleet.sh" || true)" "1"
check "run.sh 는 앞단(&) 없이 불린다" "$(grep -c 'run\.sh" --manifest "\$manifest".*&$' "$ORCH/fleet.sh" || true)" "0"
check "run.sh 를 부르는 줄은 공유 실행 함수 안의 하나다" \
  "$(grep -c 'bash "\$FLEET_DIR/run\.sh"' "$ORCH/fleet.sh" || true)/$(fn_body "$ORCH/fleet.sh" fleet_run_record | grep -c 'bash "\$FLEET_DIR/run\.sh"' || true)" "1/1"
check "repair-run 배경 기동 줄은 하나이고 수리 기동 함수 안에 있다" \
  "$(grep -c 'fleet\.sh" repair-run .*&$' "$ORCH/fleet.sh" || true)/$(fn_body "$ORCH/fleet.sh" fleet_master_repair_launch | grep -c 'fleet\.sh" repair-run .*&$' || true)" "1/1"
check "master-watch 배경 기동 줄은 하나이고 fleet_start_watch 안에 있다" \
  "$(grep -c 'fleet\.sh" master-watch .*&$' "$ORCH/fleet.sh" || true)/$(fn_body "$ORCH/fleet.sh" fleet_start_watch | grep -c 'fleet\.sh" master-watch .*&$' || true)" "1/1"
check "master 읽기 래퍼는 쓰기 자격 함수를 부르지 않는다" "$(grep -c 'cred_gate_env' "$ORCH/fleet.sh" || true)" "0"
for gone in cci HamedElfayome 978307200 FLEET_SEAT_HOMES TRACKER_PLIST; do
  check "fleet.sh 에 $gone 이 없다" "$(grep -c "$gone" "$ORCH/fleet.sh" || true)" "0"
done

printf '\ntest-fleet: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
