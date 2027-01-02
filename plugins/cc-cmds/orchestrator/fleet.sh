#!/usr/bin/env bash
#
# fleet.sh — the host-resident pacing actor: one sensor tick, one dispatch tick
# per lane, the host-wide admission of every launch, and the launchd
# registration that keeps the ticks alive.
#
# WHY ONE PROGRAM HOLDS ALL THREE. The sensor computes the pacing verdict and
# publishes it; the dispatcher reads that verdict and starts backlog work; the
# agent subcommand registers both with launchd so that neither depends on a run
# or a terminal being open. Split across three owners, each reads the absence of
# the other two as a normal state — a watcher that does not know the lifetime
# reads silence as idle, a dispatcher that does not know the sensor reads a stale
# verdict as current — and every one of those misreadings stops dispatch
# QUIETLY, which is indistinguishable from having no pacing at all.
#
# THE SENSOR IS THE SINGLE WRITER OF `state.json`, AND LAUNCHD IS WHAT ENFORCES
# IT. Two instances of one launchd label never overlap, so `state.json` has no
# lock directory: a lock would be a second mechanism guarding nothing. What the
# sensor does carry is a monotonic `tick_seq`, and it discards its own result
# rather than publish over a newer one. That comparison is not atomic with the
# rename that follows it; the residue is stated where the guard lives.
#
# THE BACKLOG HAS SEVERAL WRITERS, AND THAT IS WHY IT HAS A LOCK. One dispatch
# label per account in the label set shares one `backlog.jsonl`, and the labels
# are bootstrapped in one loop with the same `StartInterval`, so their timers
# fire together. Without a lock two lanes read the same `pending` head, both
# pass admission (the other lane's run directory does not exist yet), the first
# flips the record and the second's flip finds no line to flip — and a rewrite
# that returns 0 on "no such line" lets the second lane start the same manifest
# on a second seat. The
# claim, from head selection to the `dispatched` flip, runs under
# `backlog.lock` (a `mkdir`, the one atomic primitive bash 3.2 has), and the
# rewrite is a compare-and-swap that fails when the line it was asked to replace
# is gone. A seat's `admit` judges under the same lock, so a launch and its
# record are never written half beside another's. The lock is held for
# the admission block only — never while a run starts or runs — so a lane that
# cannot take it within the wait simply ends this tick with nothing started; a
# lock older than the stale ceiling is a dead holder's and is broken.
#
# EVERY LAUNCH ON THE HOST PASSES ONE ADMISSION. A seat, a direct `run.sh`, the
# dispatcher, a repair and a follow-up all ask the same judgment, and no number
# of live runs refuses one. Two readings make a launch wait: the kernel's memory
# pressure at its critical level, and a usage file that shows every account
# unusable for that kind of run. A reading that cannot be taken refuses nothing.
# The runs alive now, the host load and the quota signal are measured and
# recorded beside the verdict. A refused launch waits in `backlog.jsonl` as a
# `v2` record, and the dispatch ticks start it once the reason is gone. While
# `admission.off` exists the row is still written, and every launch is admitted.
#
# THE TICK'S OWN CEILING IS DEGRADATION, NOT ABORT. A tick that reaches its
# budget drops ONLY the lane census and still publishes, marked `tick_overrun`
# with `lanes: "unavailable"`. Aborting would leave `state.json` older than three
# periods and every reader would fall to `유지` — pacing quietly disabled, the
# same endpoint this design closes elsewhere. And a run of unavailable censuses
# is counted: after `FLEET_TRUNCATED_STREAK` consecutive ticks the sensor leaves
# one `reason=truncated` record in `verdict-history.jsonl` so that a ceiling
# firing every tick cannot pin the lane rung dead without anyone seeing it.
#
# THE HEARTBEAT IS WRITTEN BEFORE THE LADDER, on a degraded or failing tick as
# well. Otherwise "alive but failing" collapses into "dead", and the two have
# different remedies. Its readers are `fleet.sh agent status` and the gate's
# snapshot, which name three distinct absences from file evidence alone and
# never call `launchctl` on the hot path.
#
# THE SENSOR CAN AT MOST DECLINE TO START NEW WORK. It kills nothing but itself,
# it never reads or writes the backlog, and it raises no banner: it writes files,
# and whoever reports in the morning reads them. The dispatcher reads the
# verdict, the fleet capacity and the burn from `state.json` for its log and
# recomputes none of them — the seat/allowance join the sensor made in one tick is not torn at
# dispatch time. What it does NOT take from `state.json` is the 5h window of its
# own account: that is judged on the spot from cc-lane's `usage.json`, because a
# stale `state.json` reads as no verdict, and a window figure carried through
# that path would come back as a pass exactly when it is oldest.
#
# THE DISPATCH TICK DOES NOT WAIT FOR THE RUN IT STARTS. A tick that holds its
# lane for a whole run cannot start the next record beside it, so the tick
# claims a record, starts the launch executor (`fleet.sh launch-exec <id>`)
# through `cc_detach_exec` and ends. The executor runs in a session of its own,
# because launchd tears down a job's process group when its main process exits.
# It prepares the run, holds the run's marker and runs `run.sh` or the shift
# chain in ITS foreground, so there is still exactly one process whose life is
# the run's, and `run.sh` itself never detaches. The detach helper is called in
# two places: `fleet_launch_spawn`, for the executor, and `fleet_master_once`,
# for the master round the resident observer asks for. The sensor and the claim
# stay inside launchd's single-instance guarantee. No tick raises a
# notification.
#
# A RUNNING EXECUTOR ALSO WATCHES THE BASE BRANCH, AND MAY START REPAIR RUNS.
# Beside the watcher and the CI poller, `fleet_start_watch` starts a master
# observer child (`fleet.sh master-watch`) that runs the master stage every
# FLEET_MASTER_INTERVAL_SECONDS while the executor lives, so a host whose every
# lane holds a run still keeps its base-branch readings fresh. When a `pending`
# repair record is there and fewer than FLEET_REPAIR_SEATS repairs run, that
# child starts `fleet.sh repair-run`, which claims the record under
# `backlog.lock` and hands it to an executor of its own: a repair run does not
# end with the run beside it.
#
# THE CHILD FIRST HANDS ITS RUN TO THE RESIDENT OBSERVER (`observer.py`, job
# `master`) and ends when that one took it. The observer then calls
# `fleet.sh master-once` once a period for the whole host, whichever of its runs
# it goes through. While the observer is off, absent, too old for the job or
# refuses, the child does the rounds itself and offers its run again each period.
#
# THE PACING SENSOR CAN NEVER STOP DISPATCH BY BEING ABSENT. `state.json` that
# is missing, stale, or of an unknown schema is read as no verdict at all, which
# is `유지`, and its brake is recorded rather than enforced: no verdict of its
# refuses a launch. On a lane enrolled for lending two clauses fail CLOSED for a
# `v1` record, and neither is read from the sensor: lane occupancy, measured
# live by `lane-probe.sh`, and the 5h window, whose input — cc-lane's
# `usage.json` — blocks there when it is absent, stale or unreadable. On every
# other lane occupancy is not asked, and the window refuses only on a reading
# over the ceiling. A `v2` record names its own account and passes neither.
#
# ABANDONED RUNS ARE CLOSED BY A JOB OF ITS OWN. The label
# `<prefix>.close` runs `fleet.sh close` every FLEET_CLOSE_START_INTERVAL
# seconds, and that is `fleet-close.sh`: it lists every open run of the host,
# which takes tens of seconds, so it is no part of the sensor's tick. It closes
# a run only through the gate copy the run is pinned to.
#
# Subcommands:
#   fleet.sh sensor                     # one tick: publish state, heartbeat, history
#   fleet.sh dispatch <id>              # one dispatch tick of account <id>
#   fleet.sh admit --origin <origin> --class <class> --run-id <id> …
#                                       # judge one launch: prints the verdict, and
#                                       # queues the launch when it has to wait
#   fleet.sh launch-exec <record id>    # the detached launch executor (internal)
#   fleet.sh throughput --since <epoch> --until <epoch>
#                                       # runs admitted and finished in a period
#   fleet.sh master-watch <id> <job pid> <job fingerprint> [<run dir>]
#                                       # the master observer child of an executor
#   fleet.sh master-once <id>           # one master round in a detached process,
#                                       # for the resident observer
#   fleet.sh repair-run <id> <job pid>  # claim one repair record and launch it
#   fleet.sh close                      # one cycle of the closing job (fleet-close.sh)
#   fleet.sh agent install|uninstall|status
#
# Files (all under PACE_ROOT = ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace):
#   state.json             the last published tick (schema `cc-pace-state v1`);
#                          its `host` block is the tick's host load reading —
#                          `state` ok/unread/off, load1, load5, ncpu,
#                          ratio_permille (load1 x 1000 / ncpu, floored),
#                          `saturated` with hysteresis (enter at
#                          FLEET_HOST_ENTER_PERMILLE, leave below
#                          FLEET_HOST_LEAVE_PERMILLE), since_epoch,
#                          enter_permille, leave_permille, sampled_at_epoch
#   host-brake.off         present: the host block is published `off` and the
#                          host load brakes nothing
#   verdict-history.jsonl  one record per verdict change (`cc-pace-verdict v1`)
#   seat-bindings.jsonl    one record per observed re-binding of a seat
#   backlog.jsonl          deferred launches. `cc-pace-backlog v1`: the kickoff
#                          seat, and the master stage, which appends
#                          `kind: master-repair` records only.
#                          `cc-pace-backlog v2`: a launch the admission made
#                          wait, or a follow-up run the host launched. The
#                          dispatcher and the executor rewrite status; never
#                          this sensor
#   backlog.lock/          the claim lock (mkdir), held for an `admit`, from head
#                          selection to the `dispatched` flip and around every
#                          later status rewrite; contains the holder's pid
#   admission.tsv          one row per judgment, permits and refusals alike; a
#                          recent permit counts as a live run until the census
#                          sees its run. The limit column is always `-`.
#                          `admission.tsv.1` is the previous file
#   admission.off          present: every launch is admitted, and its row says the
#                          switch is `꺼짐`
#   census.tsv             the cached output of `fleet-census.sh`
#   census.lock/           held by the one process refreshing that cache
#   dispatch.mark          the epoch of the last dispatch tick, and `v2` when its
#                          copy starts v2 records, else `-`; when it is old or
#                          `-`, a seat starts its run itself and is told so
#   log/launch-<run id>.out|.err
#                          what a launch executor printed
#   log/master-once.log    what the detached master rounds printed; emptied before
#                          a round when it is over FLEET_MASTER_ONCE_LOG_MAX_BYTES
#   sensor.heartbeat       one UTC timestamp line, rewritten every tick
#   burn.cache             the per-home 4h burn scan, reused for FLEET_BURN_CACHE_TTL_SECONDS
#   refusals.tsv           dispatcher-written refusal log the night summary counts:
#                          iso, lane, clause, verdict, id, detail (six columns);
#                          the clauses are `admission`, `lane`, `window`, and a
#                          repair record's `switch` and `repair-seat`
#   night-summary.md       rewritten once a day from the files above
#   lanes-streak           start tick of the current unavailable-census streak
#   busy/<id>.<pid>        one run marker per launcher of an unattended or repair
#                          run, and the claiming job's until the launcher's is
#                          there: pid, its start fingerprint, run id; a repair
#                          run's marker adds `master-repair` and a pid, the
#                          claiming job's and then the launcher's own.
#                          A driver no launcher started writes its own as
#                          `busy/_direct.<pid>`, with the same three lines
#   master/<o>__<n>__<b>.json
#                          one base-branch reading per watched (repository,
#                          base branch) pair (`cc-master-state v1`), the three
#                          pieces percent-encoded as the gate reads them;
#                          `<same>.settled` holds the epoch of its last settled
#                          observation
#   master/watch.<pid>/    the observer child's claim on the job <pid>
#   master.lock/           the master stage's lock (mkdir), holding its pid
#   master-repair.off      the repair switch: present and empty turns repair
#                          runs off for every repository, one `owner/name` a
#                          line (any case) turns them off for those, and any
#                          line of another shape turns them off everywhere
#   successor/<id>/        the follow-up judgment records; `successor.sh` is
#                          their only writer, and the dispatch tick reads them
#   successor.off          present: the tick neither scans for nor judges nor
#                          starts follow-up runs, nor marks one a seat started
#                          as started
#   successor-scan.log     the follow-up helper's log lines from the tick
#   close.off              present, even empty: the closing job does nothing;
#                          remove it to switch the job on again
#   close-armed-at         the epoch of the closing job's first cycle; a run whose
#                          deadline passed before it is never closed by the job
#   close-log.tsv          one row per result of the closing job, whose only writer
#                          is `fleet-close.sh`; the night summary counts it
#   close.lock/            the closing job's lock (mkdir), holding its pid
#
# Files this program writes in a run directory it starts:
#   host-started           the run was started here, so its follow-up judgment
#                          never waits on a seat
#   seat-session           the session id of the seat that asked for a run it did
#                          not start itself, so a banner can say where to answer
#
# Inputs read from cc-lane (never written here):
#   accounts.json          ${XDG_CONFIG_HOME:-$HOME/.config}/cc-lane/accounts.json —
#                          the seats, the label set and every config dir
#   usage.json             ${XDG_STATE_HOME:-$HOME/.local/state}/cc-lane/usage.json —
#                          the per-account 5h and 7d windows
#
# Env overrides (fixtures):
#   FLEET_PACE_ROOT        pace directory
#   FLEET_LANE_PROBE       lane-probe.sh path
#   FLEET_CENSUS           fleet-census.sh path
#   FLEET_PLUGIN_JSON      the plugin.json a launch copy's version is read from
#   FLEET_LAUNCHCTL / FLEET_PLUTIL   command paths (default: found on PATH)
#   FLEET_SYSCTL           the `sysctl` the sensor reads the host load with, and
#                          the admission the memory pressure too (default: found
#                          on PATH, else /usr/sbin/sysctl)
#   FLEET_LAUNCH_AGENTS_DIR          ~/Library/LaunchAgents
#   FLEET_NOW_EPOCH        fixed "now" in epoch seconds
#   FLEET_CC_SWAP_MARK     file whose first line is the epoch of the last cc-swap
#   FLEET_GH               the `gh` the master stage's read wrapper calls
#   FLEET_MASTER_INTERVAL_TEST_SECONDS
#                          a shorter observer period (never a longer one); the
#                          skip window shrinks to half of it
#
# Exit codes:
#   0  the subcommand completed (a refused dispatch is a completed dispatch)
#   1  refused: half-installed agent, running dispatch label, missing tool
#   2  usage error
#   3  `admit` could not take the backlog lock; nothing was judged or written
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no mapfile.

set -euo pipefail

FLEET_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
[ -n "$FLEET_DIR" ] || exit 1

# ---------------------------------------------------------------------------
# THRESHOLDS. Every number pacing depends on is declared here, once, as a single
# `readonly <NAME>=<digits>` line — `scripts/lint-pace-threshold-pins.sh`
# extracts them by that exact shape and refuses a restatement elsewhere that
# disagrees, so none of these may be split across lines or declared twice.
# ---------------------------------------------------------------------------
readonly FLEET_START_INTERVAL=55                # launchd StartInterval of the sensor label
readonly FLEET_DISPATCH_START_INTERVAL=120      # launchd StartInterval of each dispatch label
readonly FLEET_CLOSE_START_INTERVAL=3600        # launchd StartInterval of the closing job's label
readonly FLEET_TICK_BUDGET_SECONDS=5            # the tick's own ceiling
readonly FLEET_STATE_STALE_SECONDS=180          # 3 x (55 + 5): state.json / heartbeat staleness
readonly FLEET_BURN_WINDOW_SECONDS=14400        # 4h burn window
readonly FLEET_BURN_CACHE_TTL_SECONDS=300       # burn.cache TTL; 3 x TTL and it is absent
readonly FLEET_USAGE_INTERVAL_MAX_SECONDS=300   # usage.json publish_interval_s above this is unreadable
readonly FLEET_USAGE_SKEW_SECONDS=60            # how far into the future a usage.json age may point
readonly FLEET_LANE_HORIZON_SECONDS=172800      # lane census mtime horizon, 48h
readonly FLEET_TRUNCATED_STREAK=3               # consecutive unavailable censuses -> truncated record
readonly FLEET_BACKLOG_RECORD_MAX=4096          # a longer backlog record is skipped, never parked
readonly FLEET_BACKLOG_LOCK_WAIT_SECONDS=10     # a lane waits this long for backlog.lock, then ends its tick
readonly FLEET_BACKLOG_LOCK_STALE_SECONDS=60    # a backlog.lock older than this is a dead holder's and is broken
readonly FLEET_SESSION_WINDOW_PCT_MAX=80        # 5h session window ceiling, admission and reseat alike
readonly FLEET_IDLE_SECONDS=1200                # fleet idle for 20 min -> 가속 rung
readonly FLEET_TARGET_CONCURRENCY=2             # live runs the sensor's lane rung aims for; it refuses no launch
readonly FLEET_TARGET_CONCURRENCY_DEGRADED=1    # the lane rung's target while usage.json is unusable this tick
readonly FLEET_LANE_OCCUPANCY_MAX=1             # K: a lending lane admits a launch below this occupancy
readonly FLEET_SCAN_FILES_MAX=1000              # transcript scan caps, per home; over either -> that home is truncated
readonly FLEET_SCAN_BYTES_MAX=2147483648
readonly FLEET_REENTRY_CALLS_MAX=12             # router-shift calls that launched no shift, at most, in one boot-time re-entry chain
readonly FLEET_REENTRY_QUICK_SECONDS=60         # a `대기` call back sooner than this with no launch is a quick return
readonly FLEET_FAILOVER_QUIET_SECONDS=600       # a seat-limit candidate saw no gate call drive it for this long
readonly FLEET_MASTER_INTERVAL_SECONDS=120      # the observer child runs the master stage this often
readonly FLEET_MASTER_WATCH_TICK_SECONDS=120    # the observer child looks at its process, and offers its run to the resident observer, this often
readonly FLEET_MASTER_ONCE_LOG_MAX_BYTES=1048576  # log/master-once.log is emptied above this
readonly FLEET_MASTER_BUDGET_SECONDS=60         # one master stage, every pair together, at most this long
readonly FLEET_MASTER_SKIP_SECONDS=60           # a pair whose reading is younger than this is skipped (half the interval)
readonly FLEET_MASTER_LOCK_STALE_SECONDS=120    # a master.lock this old, or with a dead pid, is broken (twice the budget)
readonly FLEET_MASTER_FIX_PR_HOLD_SECONDS=7200  # a person's fix PR holds an event's repair run this long, once per event
readonly FLEET_MASTER_LOG_MAX_BYTES=8388608     # one job log is cut here (the gate's match act holds the same)
readonly FLEET_MASTER_GH_SECONDS=20             # one `gh api` read is abandoned after this long
readonly FLEET_MASTER_SETTLED_MAX_SECONDS=3600  # no settled reading for this long -> the reading stops being rewritten
readonly FLEET_REPAIR_SEATS=1                   # repair runs alive at once
readonly FLEET_REPAIR_WAIT_MAX_SECONDS=22200    # a job waits on its repair run at most this long (the run's deadline + 600)
readonly FLEET_HOST_ENTER_PERMILLE=2000         # load1 per core x 1000 at or above this -> the host is saturated
readonly FLEET_HOST_LEAVE_PERMILLE=1500         # a saturated host is released only below this
readonly FLEET_MEMORY_CRITICAL_LEVEL=4          # kern.memorystatus_vm_pressure_level at which new launches wait
readonly FLEET_ADMIT_HOLD_SECONDS=900           # an admitted run the census does not show alive is counted this long
readonly FLEET_ADMIT_CENSUS_REFRESH_SECONDS=120 # a cached census older than this is taken again
readonly FLEET_ADMIT_CENSUS_WINDOW_SECONDS=86400  # a cached census older than this is not read, and admissions are counted this far back
readonly FLEET_BACKLOG_WAIT_MAX_SECONDS=259200  # a record waits at most this long, then parks as wait-expired
readonly FLEET_ADMIT_LOG_MAX_BYTES=8388608      # admission.tsv is moved to admission.tsv.1 above this
readonly FLEET_LAUNCH_MARKER_WAIT_SECONDS=10    # the dispatcher waits this long for the detached runner's marker
readonly FLEET_DISPATCH_MARK_FRESH_SECONDS=900  # a dispatch.mark older than this means no dispatch job is running
# The burn calibration is a literal by decision, and it is not an integer, so the
# threshold lint does not own it: 0.104 %p of weekly quota per million weighted
# tokens over a 4h window.
readonly FLEET_BURN_PP_PER_MWT=0.104
# The first plugin version whose gate counts a run's deadline from its launch.
# A run that waited in the backlog starts only from a copy at least this new.
# Not an integer either, so the threshold lint does not collect it.
readonly FLEET_LAUNCH_MIN_VERSION=3.101.0

readonly FLEET_STATE_SCHEMA='cc-pace-state v1'
readonly FLEET_VERDICT_SCHEMA='cc-pace-verdict v1'
readonly FLEET_BACKLOG_SCHEMA='cc-pace-backlog v1'
# v2 is the record admission writes. An older copy of this file picks its head
# by v1 alone, so it leaves a v2 record where it is.
readonly FLEET_BACKLOG_SCHEMA_V2='cc-pace-backlog v2'
readonly FLEET_MASTER_SCHEMA='cc-master-state v1'
readonly FLEET_REPAIR_KIND='master-repair'
# v2 is the per-home shape. The cache is adopted by schema alone, so the bump is
# what keeps a v1 cache — one figure for every seat home together — from being
# read with the new meaning in the minutes after an upgrade.
readonly FLEET_BURN_SCHEMA='cc-pace-burn v2'
readonly FLEET_LABEL_PREFIX='com.nharu.cc-cmds.fleet'
# A label id: it becomes a plist file name on a case-insensitive volume, so
# upper case is refused rather than folded, and `sensor` is the sensor's label.
# `\A`/`\z` anchor the whole string: jq's `^`/`$` also match at a newline.
readonly FLEET_ID_RE='\A[a-z0-9][a-z0-9-]*\z'

PACE_ROOT="${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}"
USAGE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/cc-lane/usage.json"
LANE_PROBE="${FLEET_LANE_PROBE:-$FLEET_DIR/lane-probe.sh}"
LAUNCH_AGENTS_DIR="${FLEET_LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
# `launchctl` and `plutil` are macOS-only and are looked up rather than spelled,
# so a fixture can shadow them on PATH or name a stub outright.
LAUNCHCTL="${FLEET_LAUNCHCTL:-$(command -v launchctl 2>/dev/null || true)}"
PLUTIL="${FLEET_PLUTIL:-$(command -v plutil 2>/dev/null || true)}"
# `sysctl` lives in /usr/sbin, which a launchd job's PATH may lack (run.sh puts
# /usr/sbin in front of PATH for the same command), so that path is the
# fallback when PATH has none.
SYSCTL="${FLEET_SYSCTL:-$(command -v sysctl 2>/dev/null || printf '/usr/sbin/sysctl')}"

# ---------------------------------------------------------------------------
# Small helpers. Everything time-shaped goes through jq: `date -d`, `date -j`
# and `date -r <seconds>` all diverge between BSD and GNU, and jq is required
# here anyway.
# ---------------------------------------------------------------------------
fleet_log() { printf '%s [fleet] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
fleet_die() { fleet_log "$*"; exit 1; }
fleet_usage() { printf 'fleet.sh: %s\n' "$*" >&2; exit 2; }

fleet_now() { printf '%s' "${FLEET_NOW_EPOCH:-$(date -u +%s)}"; }
fleet_now_ms() { jq -n 'now * 1000 | floor'; }
fleet_iso() {
  # fleet_iso <epoch> — UTC ISO 8601 without fractions.
  jq -rn --argjson e "$1" '$e | todate'
}
readonly FLEET_JQ_ISO='
  def fl_iso_epoch:
    capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?(?<z>Z|[+-][0-9]{2}:?[0-9]{2})$") as $c
    | (($c.d + "Z") | fromdateiso8601) as $u
    | if $c.z == "Z" then $u
      else ($c.z[0:1]) as $sg
        | ($c.z[1:] | gsub(":"; "")) as $hm
        | (($hm[0:2] | tonumber) * 3600 + ($hm[2:4] | tonumber) * 60) as $off
        | if $sg == "-" then $u + $off else $u - $off end
      end;'
fleet_iso_epoch() {
  # fleet_iso_epoch <iso> — epoch seconds, or empty when the string is not an
  # ISO 8601 timestamp with a zone (`Z` or `+HH:MM`). Fractions are dropped.
  jq -rn --arg s "$1" "$FLEET_JQ_ISO"' $s | fl_iso_epoch' 2>/dev/null || true
}
fleet_mtime() {
  # Epoch mtime, or empty. `date -u -r <file>` is the one spelling both
  # platforms share (the gate's `gate_mtime` makes the same choice).
  [ -e "$1" ] || return 0
  date -u -r "$1" +%s 2>/dev/null || true
}
fleet_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else sha256sum "$1" | cut -d' ' -f1; fi
}
fleet_write_atomic() {
  # fleet_write_atomic <dst> — stdin to a temp file in the same directory, then
  # `mv`. Readers see the old file or the new one and never a partial write.
  local dst="$1" dir tmp
  dir=$(dirname "$dst")
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.tmp.XXXXXX") || return 1
  if ! cat > "$tmp"; then rm -f "$tmp"; return 1; fi
  mv -f "$tmp" "$dst"
}
# ---------------------------------------------------------------------------
# The router and the liveness predicates, sourced from this file's own
# directory as a consumer. Seats, eligibility and the window judgement are the
# router's pure functions; the run markers use the liveness fingerprint. A copy
# of this file without either sibling starts nothing and exits non-zero — the
# alternative is a dispatcher that guesses at eligibility.
# ---------------------------------------------------------------------------
# shellcheck disable=SC1091
[ -r "$FLEET_DIR/route.sh" ] || fleet_die "route.sh 가 없다: $FLEET_DIR/route.sh — 아무것도 띄우지 않는다"
. "$FLEET_DIR/route.sh" || fleet_die "route.sh 를 소싱하지 못했다 — 아무것도 띄우지 않는다"
[ -r "$FLEET_DIR/liveness.sh" ] || fleet_die "liveness.sh 가 없다: $FLEET_DIR/liveness.sh — 아무것도 띄우지 않는다"
. "$FLEET_DIR/liveness.sh" || fleet_die "liveness.sh 를 소싱하지 못했다 — 아무것도 띄우지 않는다"
# The census lists the host's runs and finds a run's ledger; the detach helper
# starts the runner of a backlog launch outside this job's process group.
# shellcheck disable=SC1091
[ -r "$FLEET_DIR/fleet-census.sh" ] || fleet_die "fleet-census.sh 가 없다: $FLEET_DIR/fleet-census.sh — 아무것도 띄우지 않는다"
. "$FLEET_DIR/fleet-census.sh" || fleet_die "fleet-census.sh 를 소싱하지 못했다 — 아무것도 띄우지 않는다"
# shellcheck disable=SC1091
[ -r "$FLEET_DIR/detach.sh" ] || fleet_die "detach.sh 가 없다: $FLEET_DIR/detach.sh — 아무것도 띄우지 않는다"
. "$FLEET_DIR/detach.sh" || fleet_die "detach.sh 를 소싱하지 못했다 — 아무것도 띄우지 않는다"
command -v route_inventory_check >/dev/null && command -v route_usage_read >/dev/null \
  && command -v route__jq_lib >/dev/null && command -v cc_proc_fingerprint >/dev/null \
  && command -v census_main >/dev/null && command -v census_ledger_into >/dev/null \
  && command -v cc_detach_exec >/dev/null \
  || fleet_die "route.sh·liveness.sh·fleet-census.sh·detach.sh 의 정의가 없다 — 아무것도 띄우지 않는다"

fleet_version_at_least() {
  # fleet_version_at_least <version> <floor> — rc 0 when <version> is three
  # integers and not below <floor>. Anything that is not three integers is
  # below every floor.
  local v="$1" f="$2" re='^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$'
  local a1 a2 a3
  [[ "$v" =~ $re ]] || return 1
  a1=${BASH_REMATCH[1]} a2=${BASH_REMATCH[2]} a3=${BASH_REMATCH[3]}
  [[ "$f" =~ $re ]] || return 1
  if [ "$a1" -ne "${BASH_REMATCH[1]}" ]; then [ "$a1" -gt "${BASH_REMATCH[1]}" ]; return; fi
  if [ "$a2" -ne "${BASH_REMATCH[2]}" ]; then [ "$a2" -gt "${BASH_REMATCH[2]}" ]; return; fi
  [ "$a3" -ge "${BASH_REMATCH[3]}" ]
}

fleet_inventory_path() {
  # The cc-lane inventory path, by the driver's rule: a non-empty
  # XDG_CONFIG_HOME, else $HOME/.config, then `cc-lane/accounts.json`. A root
  # that is not absolute is broken (rc 1) — judged on the value as given, so a
  # relative XDG_CONFIG_HOME does not quietly fall back to $HOME. Restated here
  # because this file does not source the driver, and two rules would let the
  # fleet and the driver read two inventories.
  local root
  if [ -n "${XDG_CONFIG_HOME:-}" ]; then root="$XDG_CONFIG_HOME"
  elif [ -n "${HOME:-}" ]; then root="$HOME/.config"
  else return 1; fi
  case "$root" in /*) ;; *) return 1 ;; esac
  printf '%s/cc-lane/accounts.json' "$root"
}
fleet_inventory_json() {
  # `{state, accounts}` — state `valid` only when the router's inventory check
  # passes; `absent` and `corrupt` carry no accounts. The check's own stderr
  # reason is kept: it names what is broken.
  local f rc=0
  if ! f=$(fleet_inventory_path); then printf '{"state":"corrupt","accounts":[]}'; return 0; fi
  route_inventory_check "$f" || rc=$?
  case "$rc" in
    0) jq -c '{state: "valid", accounts: .accounts}' "$f" 2>/dev/null || printf '{"state":"corrupt","accounts":[]}' ;;
    2) printf '{"state":"absent","accounts":[]}' ;;
    *) printf '{"state":"corrupt","accounts":[]}' ;;
  esac
}
fleet_dirs_json() {
  # fleet_dirs_json <inventory-json> — the ids whose config_dir is a directory
  # now. Measured by the shell because jq cannot stat.
  local inv="$1" id dir
  printf '%s' "$inv" | jq -r '.accounts[] | [.id, .config_dir] | @tsv' | while IFS=$'\t' read -r id dir; do
    if [ -d "$dir" ]; then printf '%s\n' "$id"; fi
  done | jq -R -s -c 'split("\n") | map(select(. != ""))'
}
fleet_label_ids() {
  # fleet_label_ids <inventory-json> <dirs-json> — the install-time label set,
  # one id per line in inventory order: unattended enabled and not interactive
  # reserved, or enrolled for interactive-seat lending (the lending lane, for as
  # long as the enrolment stands), and a well-formed id, a config dir that
  # renders safely and exists.
  printf '%s' "$1" | jq -r --argjson dirs "$2" --arg re "$FLEET_ID_RE" '
    .accounts[] | select(((.unattended == "enabled" and .interactive_reserved == false)
        or (.interactive_lending == "auto" and .interactive_reserved == true and .unattended == "disabled"))
      and (.id | test($re)) and .id != "sensor" and ((.config_dir | test("[|&\\\\<>]")) | not)
      and (.id as $i | any($dirs[]; . == $i))) | .id'
}
fleet_label_violations() {
  # fleet_label_violations <inventory-json> — the accounts that WOULD be
  # labelled but cannot be: a malformed id, or a config dir carrying a character
  # the plist render would read as syntax. One `id: why` line each.
  printf '%s' "$1" | jq -r --arg re "$FLEET_ID_RE" '
    .accounts[] | select((.unattended == "enabled" and .interactive_reserved == false)
        or (.interactive_lending == "auto" and .interactive_reserved == true and .unattended == "disabled"))
    | if ((.id | test($re)) | not) or .id == "sensor" then "\(.id): id 형식"
      elif (.config_dir | test("[|&\\\\<>]")) then "\(.id): config_dir 금지 문자"
      else empty end'
}
fleet_lend_ids() {
  # fleet_lend_ids <inventory-json> — the ids enrolled for interactive-seat
  # lending, as a JSON array in inventory order, by the router's own row
  # predicate. An absent or broken inventory carries no accounts and so none.
  printf '%s' "$1" | jq -c "$(route__jq_lib)"'
    [(.accounts // [])[] | select(type == "object" and rt_enrolled) | .id]'
}
fleet_lend_lane_raw() {
  # fleet_lend_lane_raw <lane> — rc 0 when the inventory FILE, read as it is
  # whatever the router's check says of it, enrols <lane> for lending. It tells
  # a lending lane under a broken inventory from any other lane, which cannot
  # be told from `fleet_inventory_json` once it has dropped every account. A
  # file that does not parse enrols nobody.
  local f
  f=$(fleet_inventory_path) || return 1
  [ -r "$f" ] || return 1
  jq -e --arg i "$1" "$(route__jq_lib)"'
    any((.accounts? // [])[]?; type == "object" and .id == $i and rt_enrolled)' "$f" >/dev/null 2>&1
}
fleet_lend_home() {
  # fleet_lend_home <inventory-json> <dir> — rc 0 when <dir>, one trailing `/`
  # aside, is the config dir of a row enrolled for lending.
  printf '%s' "$1" | jq -e --arg d "$2" "$(route__jq_lib)"'
    any((.accounts // [])[]; type == "object" and rt_enrolled
        and ((.config_dir | tostring | if endswith("/") then .[0:-1] else . end) == $d))' >/dev/null 2>&1
}
fleet_state_read() {
  # fleet_state_read [<max-age>] — the published state, printed only when it
  # parses, carries the schema by EQUALITY, and (when a max age is given) its
  # `computed_at_epoch` is not older than that. Anything else is absence.
  local f="$PACE_ROOT/state.json" max="${1:-}" s age
  [ -r "$f" ] || return 0
  s=$(jq -c --arg schema "$FLEET_STATE_SCHEMA" 'select(.schema == $schema)' "$f" 2>/dev/null) || return 0
  [ -n "$s" ] || return 0
  if [ -n "$max" ]; then
    age=$(printf '%s' "$s" | jq --argjson now "$(fleet_now)" '$now - (.computed_at_epoch // 0)')
    [ "$age" -le "$max" ] 2>/dev/null || return 0
  fi
  printf '%s' "$s"
}

FLEET_HOST_READING=null
fleet_host_ratio_into() {
  # fleet_host_ratio_into <var> — load1 x 1000 / ncpu, floored, read from
  # `sysctl` now. Empty and rc 1 when `sysctl` is missing, fails, prints another
  # shape, or reports no core. The reading behind the ratio is left in
  # FLEET_HOST_READING as `{l1, l5, n, ratio}`, or `null`. It does not look at
  # `host-brake.off`: that switch belongs to the sensor's block.
  local __hr_out="" __hr_v=""
  FLEET_HOST_READING=null
  printf -v "$1" '%s' ""
  [ -n "$SYSCTL" ] || return 1
  __hr_out=$("$SYSCTL" -n vm.loadavg hw.ncpu 2>/dev/null) || return 1
  # load1 is printed to two decimals, so load1 x 1000 is an integer once the
  # float noise is rounded away; the floor is then the exact quotient.
  __hr_out=$(jq -nc --arg out "$__hr_out" '
    def num_re: "[0-9]+(\\.[0-9]+)?";
    [$out | split("\n")[] | select(test("\\S"))] as $ln
    | if ($ln | length) == 2 and ($ln[1] | test("^\\s*[0-9]+\\s*$")) then
        ([$ln[0] | capture("^\\s*\\{\\s*(?<a>" + num_re + ")\\s+(?<b>" + num_re + ")\\s+" + num_re + "\\s*\\}\\s*$")] | .[0]) as $m
        | ($ln[1] | gsub("\\s"; "") | tonumber) as $n
        | if $m != null and $n > 0
          then (($m.a | tonumber) + 0) as $l1
               | {l1: $l1, l5: (($m.b | tonumber) + 0), n: $n, ratio: ((($l1 * 1000) | round) / $n | floor)}
          else null end
      else null end' 2>/dev/null) || return 1
  [ -n "$__hr_out" ] && [ "$__hr_out" != null ] || return 1
  __hr_v=$(printf '%s' "$__hr_out" | jq -r '.ratio') || return 1
  FLEET_HOST_READING="$__hr_out"
  printf -v "$1" '%s' "$__hr_v"
}

fleet_host_block() {
  # fleet_host_block <now> — the tick's `host` block, one compact JSON object.
  # `off` when `host-brake.off` is in the pace root; `unread` when `sysctl` is
  # missing, fails, prints another shape, or reports no core. Both are not
  # saturated and carry null load figures. The hysteresis reads the previous
  # host block only from a state no older than FLEET_STATE_STALE_SECONDS whose
  # block was `ok`; anything else starts from not saturated. `since_epoch`
  # moves to <now> only on a tick whose `saturated` differs from the previous
  # block's (no usable previous block counts as a change).
  local now="$1" s=ok prev ratio=""
  FLEET_HOST_READING=null
  if [ -e "$PACE_ROOT/host-brake.off" ]; then
    s=off
  else
    fleet_host_ratio_into ratio || s=unread
  fi
  prev=$(fleet_state_read "$FLEET_STATE_STALE_SECONDS" || true)
  [ -n "$prev" ] || prev=null
  jq -nc --arg s "$s" --argjson r "$FLEET_HOST_READING" --argjson now "$now" --argjson prev "$prev" \
     --argjson enter "$FLEET_HOST_ENTER_PERMILLE" --argjson leave "$FLEET_HOST_LEAVE_PERMILLE" '
    ($prev | if type == "object" and (.host | type) == "object" then .host else null end) as $ph
    | ($ph != null and $ph.state == "ok" and $ph.saturated == true) as $was
    | (if $s == "ok" then $r.ratio else null end) as $ratio
    | (if $s != "ok" then false
       elif $was then $ratio >= $leave
       else $ratio >= $enter end) as $sat
    | {state: $s,
       load1: (if $s == "ok" then $r.l1 else null end),
       load5: (if $s == "ok" then $r.l5 else null end),
       ncpu: (if $s == "ok" then $r.n else null end),
       ratio_permille: $ratio,
       saturated: $sat,
       since_epoch: (if $ph == null or (($ph.saturated == true) != $sat) then $now
                     else ($ph.since_epoch // $now) end),
       enter_permille: $enter, leave_permille: $leave,
       sampled_at_epoch: $now}'
}

# ===========================================================================
# SENSOR
# ===========================================================================

# The fleet's own jq definitions, appended to the router's library so that the
# window judgement and the seat view call the router's functions rather than
# restating them. Every piece of arithmetic is in here: bash `$(( ))` dies on a
# fractional epoch.
fleet__jq_defs() {
  cat <<'JQ'
# The file-level part of the window judgement, shared by every account: absent;
# unreadable (parse, schema, a publish interval outside [1, imax]); stale (an
# age outside [-skew, factor x interval]). The router's own freshness trusts
# whatever interval the file declares and has no future bound, so both are
# closed here, in front of it.
def fl_file($c; $imax; $skew):
  ($c.usage // {}) as $u
  | if $u.state == "absent" then "unknown-absent"
    elif $u.state != "valid" then "unknown-corrupt"
    elif ($u.publish_interval_s | rt_isint | not) or $u.publish_interval_s < 1 or $u.publish_interval_s > $imax then "unknown-corrupt"
    elif ($u.written_at_epoch | type) != "number" then "unknown-stale"
    elif ($c.now - $u.written_at_epoch) < (0 - $skew)
         or ($c.now - $u.written_at_epoch) > ($c.config.file_stale_factor * $u.publish_interval_s) then "unknown-stale"
    else "ok" end;
def fl_tracker($f): if $f == "ok" then "ok" elif $f == "unknown-corrupt" then "parse-error" else "unavailable" end;

# The router's candidate rows for one group and window (`rt_cands` with the
# file verdict as freshness and no stage-log frames), each kept with the id of
# the account it came from — the capacity needs to know whose row was chosen.
def fl_cands($c; $orgs; $g; $w):
  [rt_uaccts($c)[] | select(rt_group_of($orgs; .id) == $g) | .id as $id | (.windows[$w]? // null)
   | select((type == "object") and ((.utilization | type) == "number") and ((.observed_at_epoch | type) == "number"))
   | {id: $id, u: .utilization, resets_at: .resets_at_epoch, observed: .observed_at_epoch, source: .source}];

def fl_null($r): {result: $r, bp: null, ueff: null, rep: null, reset: false, resets_at: null};

# The window judgement for one account and one window: {result, bp, ueff} and
# the chosen row's account (`rep`). The order is the contract — a stale window
# blocks before its reset is looked at, so a reset that passed does not let an
# old reading through.
def fl_win($c; $file; $id; $w; $skew; $pct):
  if $file != "ok" then fl_null($file)
  else rt_orgs($c) as $orgs
    | ([rt_uaccts($c)[] | select(.id == $id)] | .[0]) as $ua
    | ([($c.inventory.accounts // [])[] | select(.id == $id)] | .[0]) as $a
    | if $ua != null and $a != null and (($ua.config_dir | type) == "string") and $ua.config_dir != $a.config_dir then fl_null("mismatch")
      elif $ua != null and (($ua.login | type) == "string") and $ua.login != "ok" then fl_null("login")
      else fl_cands($c; $orgs; rt_group_of($orgs; $id); $w) as $cs
        | if ($cs | length) == 0 then fl_null("unknown-absent")
          else ($cs | max_by([.observed, .u])) as $x
            | ($c.config.ttl_s[($x.source // "") | tostring]) as $ttl
            | ($c.now - $x.observed) as $age
            | if (($ttl | type) != "number") or $age < (0 - $skew) or $age > $ttl then fl_null("unknown-stale")
              elif $x.u < 0 then fl_null("unknown-corrupt")
              else ($x | rt_wstate($c)) as $ws
                | ($x.u | rt_bp) as $bp
                | ($ws.state == "reset_elapsed") as $reset
                | {result: (if $reset then "pass" elif $bp >= $pct * 100 then "over" else "pass" end),
                   bp: $bp, ueff: rt_ueff($ws), rep: $x.id, reset: $reset, resets_at: $x.resets_at}
              end
          end
      end
  end;

# The dispatch eligibility of one inventory account, as the first reason in a
# fixed order, or null. Label membership is structural — a well-formed id, not
# interactive reserved, a config dir that renders — so an account that left
# `enabled` after install reads `not-enabled`, not `not-labelled`. The router
# part is `rt_new_ok` spelled out reason by reason.
#
# A row enrolled for lending is reserved and disabled for unattended work by
# definition, so neither of those reads `not-labelled`, `not-enabled` or
# `group-reserved` on it. What closes it is the router's lending admission,
# named by its cause: the 7-day ceiling, the 5h cap, or anything else that
# keeps lending shut.
def fl_lend_reason($why):
  if $why == "ceiling" then "lend-ceiling"
  elif $why == "five-hour-cap" then "lend-cap"
  else "lending-closed" end;
def fl_reason($p; $a; $dirs; $re):
  rt_av($p; $a.id) as $av
  | ($a | rt_enrolled) as $lend
  | if (($a.id | test($re)) | not) or $a.id == "sensor" or (($lend | not) and $a.interactive_reserved != false)
       or ($a.config_dir | test("[|&\\\\<>]")) then "not-labelled"
    elif ($lend | not) and $a.unattended != "enabled" then "not-enabled"
    elif (any($dirs[]; . == $a.id) | not) then "no-config-dir"
    elif $av == null then "inventory-broken"
    elif ($lend | not) and $av.group_reserved then "group-reserved"
    elif $av.mismatch then "mismatch"
    elif $av.login_bad then "login"
    elif ($lend | not) and ($av.borrowed // null) != null then "borrowed"
    elif $av.class == "X" then "exhausted"
    elif (rt_new_ok($av) | not) then (if $lend then fl_lend_reason($av.lend.why) else "exhausted" end)
    else null end;

# The allocation fields say what this account's usage is, not whether the fleet
# may launch on it: they are carried whenever the usage row is confirmed to be
# this account's, eligible or not, and null otherwise — a reader that gets null
# reads "unknown" and closes. `session_pct` is the reset-adjusted basis point
# over 100, never a second rounding of it. `$ceil` is the published lending
# ceiling of a row enrolled for lending and null on every other row: what such
# a row has left this week is what remains under the ceiling, the same figure
# the router ranks its lending tier by.
def fl_alloc($c; $file; $w5; $w7; $why; $ceil):
  if $file == "ok" and ($w5.result | IN("pass", "over")) and ((($why // "") | IN("mismatch", "login", "inventory-broken")) | not)
  then
    (if ($w7.result | IN("pass", "over")) then
       (if $ceil != null then [($ceil - $w7.ueff) / 100, 0] else [100 - ($w7.ueff / 100), 0] end | max) as $rem
       | if $w7.reset then {allow: (100 / 168), ttr: null}
         elif (($w7.resets_at | type) == "number") and ($w7.resets_at > $c.now) then
           (($w7.resets_at - $c.now) / 3600) as $ttr | {allow: ([$rem / $ttr, 100 / 168] | min), ttr: $ttr}
         else {allow: null, ttr: null} end
     else {allow: null, ttr: null} end) as $a7
    | {allow: $a7.allow, session_pct: ($w5.ueff / 100), ttr: $a7.ttr,
       horizon_h: ([$a7.ttr, (if (($w5.resets_at | type) == "number") and ($w5.reset | not)
                              then ($w5.resets_at - $c.now) / 3600 else null end)] | map(select(. != null)) | min)}
  else {allow: null, session_pct: null, ttr: null, horizon_h: null} end;

# One seat row per inventory account, with the internal fields the ladder needs
# (`w5`, `group`, `horizon_h`, `lend`) dropped before publishing. A lending row
# with no numeric ceiling in its decision has nothing to lend, so its ceiling
# reads as zero rather than as the whole week.
def fl_seat_row($c; $p; $file; $a; $dirs; $re; $skew; $pct):
  fl_win($c; $file; $a.id; "five_hour"; $skew; $pct) as $w5
  | fl_win($c; $file; $a.id; "seven_day"; $skew; $pct) as $w7
  | ($a | rt_enrolled) as $lend
  | (if $c.inventory.state == "valid" then fl_reason($p; $a; $dirs; $re) else "inventory-broken" end) as $why
  | (if $lend then ((rt_av($p; $a.id).lend.dec.ceiling_bp? // null) | if type == "number" then . else 0 end)
     else null end) as $ceil
  | fl_alloc($c; $file; $w5; $w7; $why; $ceil) as $al
  | {id: $a.id, home: $a.config_dir,
     org: ([rt_uaccts($c)[] | select(.id == $a.id)] | .[0].org_hash // null),
     eligible: ($why == null), reason: $why,
     allow: $al.allow, session_pct: $al.session_pct, ttr: $al.ttr, horizon_h: $al.horizon_h,
     w5: $w5, group: rt_group_of(rt_orgs($c); $a.id), lend: $lend};
JQ
}
fleet__lib() { route__jq_lib; fleet__jq_defs; }

fleet_context() {
  # fleet_context <now> <inventory-json> [<lease-table-json>] — the router
  # context this file builds for itself: the inventory, the usage file in the
  # router's normal form, the borrow record, a lease table, the router's own
  # config (cap = the 5h ceiling in basis points) and an integer now.
  # `route_gather_context` is not used: it leans on the driver's globals. The
  # lease table is empty unless the caller passes the router's reading of the
  # real one — only a lending lane's dispatch does, since lending admission
  # counts the reservations of live leases and every other judgement here keeps
  # the empty table it always had.
  local now="$1" inv="$2" leases="${3:-}" usage borrow bpath cfg
  [ -n "$leases" ] || leases='{"state":"valid","items":[],"corrupt":[]}'
  usage=$(route_usage_read "$USAGE_FILE" "$now" 2>/dev/null) || usage='{"state":"corrupt"}'
  [ -n "$usage" ] || usage='{"state":"corrupt"}'
  if bpath=$(route__borrow_path); then
    borrow=$(route_borrow_read "$bpath") || borrow='{"state":"corrupt"}'
  else
    borrow='{"state":"corrupt"}'
  fi
  cfg=$(route__config_json "$(( FLEET_SESSION_WINDOW_PCT_MAX * 100 ))")
  jq -cn --argjson now "$now" --argjson inv "$inv" --argjson usage "$usage" --argjson borrow "$borrow" --argjson cfg "$cfg" \
     --argjson leases "$leases" '
    {now: $now, request: {}, inventory: $inv, usage: $usage, frames: [],
     leases: $leases, borrow: $borrow, config: $cfg, seat: {config_dir: null}}'
}
fleet_jq() {
  # fleet_jq <ctx> <dirs> <program> [jq args...] — run <program> against the
  # router library plus the fleet definitions, with the context and the pins
  # bound by name.
  local ctx="$1" dirs="$2" prog="$3"; shift 3
  jq -cn --argjson c "$ctx" --argjson dirs "$dirs" --arg re "$FLEET_ID_RE" --arg lschema "$ROUTE_LEASE_SCHEMA" \
     --argjson imax "$FLEET_USAGE_INTERVAL_MAX_SECONDS" --argjson skew "$FLEET_USAGE_SKEW_SECONDS" \
     --argjson pct "$FLEET_SESSION_WINDOW_PCT_MAX" "$@" "$(fleet__lib)
$prog"
}
fleet_cap_eval() {
  # fleet_cap_eval <ctx> <dirs> <id> — the 5h window judgement for one account:
  # {result, bp, ueff}. result is pass, over, unknown-absent, unknown-stale,
  # unknown-corrupt, or the account-level mismatch / login.
  fleet_jq "$1" "$2" 'fl_file($c; $imax; $skew) as $f | fl_win($c; $f; $id; "five_hour"; $skew; $pct) | {result, bp, ueff}' --arg id "$3"
}
fleet_reason_of() {
  # fleet_reason_of <ctx> <dirs> <id> — the first eligibility reason of <id>,
  # or empty when it is eligible. An id not in the inventory is `not-labelled`;
  # an inventory that is absent or broken is `inventory-broken`.
  fleet_jq "$1" "$2" '
    if $c.inventory.state != "valid" then "inventory-broken"
    else ([$c.inventory.accounts[] | select(.id == $id)] | .[0]) as $a
      | if $a == null then "not-labelled"
        else ($c | rt_prep($lschema)) as $p | fl_reason($p; $a; $dirs; $re) end
    end | . // ""' --arg id "$3" | jq -r '.'
}
fleet_lend_leases() {
  # fleet_lend_leases — the router's reading of the real lease table, the same
  # call `route_gather_context` makes. rc 1 when it cannot be read or reads as
  # corrupt: lending admission counts what live leases reserve, and a table it
  # cannot count is not an empty one.
  local t
  t=$(route__table_read "$PACE_ROOT/leases" "$(boot_epoch 2>/dev/null || true)" 2>/dev/null) || return 1
  printf '%s' "$t" | jq -e '.state == "absent" or .state == "valid"' >/dev/null 2>&1 || return 1
  printf '%s' "$t"
}
fleet_lend_driver_ctx() {
  # fleet_lend_driver_ctx <ctx> <dirs> <lane> — <ctx> with one more live grant
  # on <lane>: the reservation of the run's driver and shift sessions, which
  # spend on the lane's account outside every stage lease. It is added to the
  # table as the router has finished reading it, so liveness is not recomputed
  # over it, and it never passes the lease-file check it would fail. Its size
  # is one stage's default reservation from the router's own config.
  fleet_jq "$1" "$2" '
    $c | .leases.items = ((.leases.items // []) + [{kind: "grant", account: $id, live: true,
      run_id: "fleet-driver", lineage: "fleet-driver", reservation_bp: rt_res($c; rt_group_of(rt_orgs($c); $id))}])' \
    --arg id "$3"
}

fleet_scan_homes_json() {
  # fleet_scan_homes_json <inventory-json> — the homes the burn scan reads:
  # every account that may still be running unattended work (enabled or
  # draining) and is not reserved for interactive use, in inventory order.
  printf '%s' "$1" | jq -c '[.accounts[] | select((.unattended == "enabled" or .unattended == "draining")
                              and .interactive_reserved == false) | .config_dir]'
}

fleet_burn_scan() {
  # fleet_burn_scan <home> — the 4h burn from transcript `usage` lines under ONE
  # home, as JSON: {burn_4h, live_4h_avg, last_usage_epoch, truncated, files,
  # bytes}.
  #
  # `burn_4h` is %p of weekly quota per hour averaged over the window: weighted
  # tokens (0.1 cache_read + 2.0 write_1h + 1.25 write_5m + 5.0 output + 1.0
  # input, in millions) x FLEET_BURN_PP_PER_MWT / 4. `live_4h_avg` is the mean
  # concurrency over the same window — the sum of every session's active span
  # inside the window divided by the window — so the per-stage figure divides
  # two quantities from one window. The scan caps apply to this home alone; over
  # either it stops and marks the home `truncated`, and a truncated burn can
  # never produce 가속 because an undercounted burn is the input of a false one.
  local h="$1" now since mins f n=0 bytes=0 trunc=false sz list
  now=$(fleet_now); since=$(( now - FLEET_BURN_WINDOW_SECONDS ))
  mins=$(( FLEET_BURN_WINDOW_SECONDS / 60 ))
  list=$(mktemp) || return 1
  if [ -d "$h/projects" ]; then
    find "$h/projects" -type f -name '*.jsonl' -mmin "-$mins" 2>/dev/null > "$list" || true
  fi
  local files=()
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ "$n" -ge "$FLEET_SCAN_FILES_MAX" ]; then trunc=true; break; fi
    sz=$(wc -c < "$f" | tr -d '[:space:]')
    if [ $(( bytes + sz )) -gt "$FLEET_SCAN_BYTES_MAX" ]; then trunc=true; break; fi
    bytes=$(( bytes + sz )); n=$(( n + 1 ))
    files[${#files[@]}]="$f"
  done < "$list"
  rm -f "$list"
  {
    if [ "${#files[@]}" -gt 0 ]; then
      LC_ALL=C grep -H '"usage"' -- "${files[@]}" 2>/dev/null || true
    fi
  } | jq -R -c '
      (index(":{")) as $i | select($i != null)
      | {f: .[0:$i], l: (.[$i+1:] | try fromjson catch null)}
      | select(.l != null)
      | (.l.message.usage // .l.usage) as $u | select($u != null)
      | (.l.timestamp // "" | sub("[.][0-9]+"; "") | try fromdateiso8601 catch null) as $t
      | select($t != null)
      | {f, t: $t,
         w: ((($u.input_tokens // 0) * 1.0)
             + (($u.output_tokens // 0) * 5.0)
             + (($u.cache_read_input_tokens // 0) * 0.1)
             + (if $u.cache_creation then
                  (($u.cache_creation.ephemeral_1h_input_tokens // 0) * 2.0)
                  + (($u.cache_creation.ephemeral_5m_input_tokens // 0) * 1.25)
                else (($u.cache_creation_input_tokens // 0) * 1.25) end))}' 2>/dev/null \
  | jq -s --argjson now "$now" --argjson since "$since" --argjson win "$FLEET_BURN_WINDOW_SECONDS" \
          --argjson pp "$FLEET_BURN_PP_PER_MWT" --argjson trunc "$trunc" --argjson files "$n" --argjson bytes "$bytes" '
      map(select(.t >= $since and .t <= $now)) as $rows
      | ($rows | map(.w) | add // 0) as $mwt_raw
      | ($rows | group_by(.f) | map((map(.t) | max) - (map(.t) | min)) | add // 0) as $span
      | {burn_4h: (($mwt_raw / 1000000) * $pp / ($win / 3600)),
         live_4h_avg: ($span / $win),
         last_usage_epoch: ($rows | map(.t) | max),
         truncated: $trunc, files: $files, bytes: $bytes}'
}

fleet_burn_scan_all() {
  # fleet_burn_scan_all <homes-json> — {schema, computed_at_epoch, homes:
  # {<home>: <scan>}} over every home given.
  local homes="$1" h one acc='{}'
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    one=$(fleet_burn_scan "$h") || return 1
    [ -n "$one" ] || return 1
    acc=$(jq -cn --argjson a "$acc" --arg h "$h" --argjson v "$one" '$a + {($h): $v}') || return 1
  done <<EOF
$(printf '%s' "$homes" | jq -r '.[]')
EOF
  jq -cn --arg schema "$FLEET_BURN_SCHEMA" --argjson now "$(fleet_now)" --argjson homes "$acc" \
    '{schema: $schema, computed_at_epoch: $now, homes: $homes}'
}

fleet_burn_cached() {
  # fleet_burn_cached <homes-json> — burn.cache within its TTL is reused when it
  # covers every home asked for; past the TTL (or missing a home) it is
  # recomputed and rewritten; when recomputation fails a cache younger than
  # 3 x TTL is still used; older than that it is absent. Age is by mtime, as
  # the gate measures.
  local homes="$1" f="$PACE_ROOT/burn.cache" mt age now cached fresh covers=false
  now=$(fleet_now)
  mt=$(fleet_mtime "$f"); age=$(( now - ${mt:-0} ))
  cached=$(jq -c --arg schema "$FLEET_BURN_SCHEMA" 'select(.schema == $schema and (.homes | type) == "object")' "$f" 2>/dev/null || true)
  if [ -n "$cached" ]; then
    covers=$(jq -n --argjson c "$cached" --argjson h "$homes" 'all($h[]; . as $x | $c.homes | has($x))' 2>/dev/null || printf 'false')
  fi
  if [ -n "$cached" ] && [ "$covers" = "true" ] && [ -n "$mt" ] && [ "$age" -le "$FLEET_BURN_CACHE_TTL_SECONDS" ]; then
    printf '%s' "$cached"; return 0
  fi
  if fresh=$(fleet_burn_scan_all "$homes") && [ -n "$fresh" ]; then
    printf '%s\n' "$fresh" | fleet_write_atomic "$f"
    printf '%s' "$fresh"; return 0
  fi
  if [ -n "$cached" ] && [ -n "$mt" ] && [ "$age" -le $(( FLEET_BURN_CACHE_TTL_SECONDS * 3 )) ]; then
    printf '%s' "$cached"; return 0
  fi
  printf 'null'
}

fleet_census_parse() {
  # fleet_census_parse <inventory-json> — stdin: lane-probe lines. Output: JSON
  # array of {run_id, status, live, config_dir, lane}, where lane is the
  # inventory id the row's config dir belongs to. Split on TAB and never on
  # whitespace — the status token holds a space and the last field is a path.
  #
  # The join is against the WHOLE inventory, one trailing `/` stripped on both
  # sides: a run a person started under an interactive-reserved home belongs to
  # that account and closes no lane. A home outside the inventory, and the
  # probe's three placeholder strings, are `unknown` and charged to every lane.
  # A row that is not exactly four fields is NOT dropped — a dropped row reads
  # as an empty lane — but becomes one `unknown`/`판정 불가`. `(비정규 이름)`
  # rows are dropped: that is a run directory whose name breaks the format, not
  # a run this fleet started.
  jq -R -c '
    select(. != "") | split("\t") | select(.[0] != "(비정규 이름)")
    | if length == 4 then {run_id: .[0], status: .[1], live: .[2], config_dir: .[3]}
      else {run_id: null, status: "판정 불가", live: "?", config_dir: null} end' 2>/dev/null \
  | jq -s -c --argjson inv "$1" '
    def strip1: if type == "string" and endswith("/") then .[0:-1] else . end;
    ($inv.accounts // []) as $acc
    | map(. as $r | ($r.config_dir | strip1) as $d
          | .lane = (([$acc[] | select((.config_dir | strip1) == $d) | .id] | .[0]) // "unknown"))'
}

fleet_lane_census() {
  # fleet_lane_census <budget-ms> <inventory-json> — prints `ok\t<array>` or
  # `unavailable\t[]`. The probe runs with the 48h horizon and is killed at the
  # budget: past it the census is dropped, never the tick. Exit 3 from the
  # probe is an enumeration failure and is unavailable too — its empty output
  # is indistinguishable from zero runs, and zero runs would open every lane.
  # The third field says WHY a census is unavailable — `budget` (nothing left
  # before the probe started), `timeout` (killed at the budget) or `exit`
  # (the probe refused, exit 3) — because only the first two are the tick's
  # own overrun; the third is the probe's verdict about the run root.
  local budget_ms="$1" inv="$2" out pid rc=0 start now_ms census
  if [ "$budget_ms" -le 0 ]; then printf 'unavailable\t[]\tbudget'; return 0; fi
  out=$(mktemp) || { printf 'unavailable\t[]\texit'; return 0; }
  LANE_PROBE_HORIZON_SECONDS="$FLEET_LANE_HORIZON_SECONDS" bash "$LANE_PROBE" > "$out" 2>/dev/null &
  pid=$!
  start=$(fleet_now_ms)
  while kill -0 "$pid" 2>/dev/null; do
    now_ms=$(fleet_now_ms)
    if [ $(( now_ms - start )) -ge "$budget_ms" ]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      rm -f "$out"
      printf 'unavailable\t[]\ttimeout'; return 0
    fi
    sleep 0.1
  done
  wait "$pid" || rc=$?
  if [ "$rc" != "0" ]; then rm -f "$out"; printf 'unavailable\t[]\texit'; return 0; fi
  census=$(fleet_census_parse "$inv" < "$out" || true)
  rm -f "$out"
  [ -n "$census" ] || census='[]'
  printf 'ok\t%s\t-' "$census"
}

fleet_seat_bindings_poll() {
  # fleet_seat_bindings_poll <seats-json> <slept> — append one record to
  # seat-bindings.jsonl for every seat whose org differs from the last record
  # for that home. The org is the one the sensor published for the seat (the
  # usage file's `org_hash`) and the label is the seat's inventory id, so the
  # fleet keeps one org source. `login_at` is the seat's own profile fetch time.
  # The fields are exactly these nine; no email, no accountUuid, no credential,
  # and the observation time is this tick's clock, never a file mtime.
  local seats="$1" slept="$2" f="$PACE_ROOT/seat-bindings.jsonl" now iso
  local home org login prev prev_org prev_at label swap_mark swap_at via
  now=$(fleet_now); iso=$(fleet_iso "$now")
  swap_mark="${FLEET_CC_SWAP_MARK:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/cc-swap.last}"
  swap_at=$(sed -n '1p' "$swap_mark" 2>/dev/null | tr -d '[:space:]' || true)
  case "$swap_at" in ''|*[!0-9]*) swap_at="" ;; esac
  printf '%s' "$seats" | jq -c '.[]' | while IFS= read -r seat; do
    home=$(printf '%s' "$seat" | jq -r '.home')
    org=$(printf '%s' "$seat" | jq -r '.org // ""')
    label=$(printf '%s' "$seat" | jq -r '.id // ""')
    prev=$(jq -c --arg h "$home" 'select(.home == $h)' "$f" 2>/dev/null | tail -n 1 || true)
    prev_org=$(printf '%s' "$prev" | jq -r '.org // ""' 2>/dev/null || true)
    prev_at=$(printf '%s' "$prev" | jq -r '.observed_at // ""' 2>/dev/null || true)
    [ -n "$prev" ] && [ "$org" = "$prev_org" ] && continue
    login=$(jq -r '.oauthAccount.profileFetchedAt // .profileFetchedAt // empty' "$home/.claude.json" 2>/dev/null || true)
    via=false
    if [ -n "$swap_at" ] && [ -n "$prev_at" ]; then
      [ "$swap_at" -ge "$(fleet_iso_epoch "$prev_at")" ] 2>/dev/null && via=true
    fi
    jq -cn --arg observed_at "$iso" --arg prev_observed_at "$prev_at" --arg login_at "$login" \
       --arg home "$home" --arg org_prev "$prev_org" --arg org "$org" --arg label "$label" \
       --argjson via_cc_swap "$via" --argjson slept "$slept" '
      def nz: if . == "" then null else . end;
      {observed_at: $observed_at, prev_observed_at: ($prev_observed_at | nz), login_at: ($login_at | nz),
       home: $home, org_prev: ($org_prev | nz), org: ($org | nz), label: ($label | nz),
       via_cc_swap: $via_cc_swap, slept: $slept}' >> "$f"
  done
}

# The verdict ladder, evaluated in jq over the tick's inputs so that every rung
# reads the same snapshot of them. Top rung that holds is the verdict.
#   1. usage.json unusable   -> skip rung 2 only (a pass rule, not a verdict);
#                               published as `tracker` != ok, token tracker-skip
#   2. capacity < burn_4h    -> 제동 if the reseat candidate list is empty,
#                               else 유지 WITHOUT evaluating rungs 3 and 4
#   3. fleet idle 20 min     -> 가속
#   4. active lanes < target -> 가속 (degraded target while usage.json unusable)
#   5. otherwise             -> 유지
# Then the host: a `host` block with `saturated` true makes the verdict 제동
# whatever the rungs gave — reason `brake-host` when rung 2's brake condition
# holds too, else `host`. Any other host block leaves the verdict as it was.
# A truncated burn scan blocks rungs 3 and 4 from producing 가속. `allow` is
# min(rem/ttr, 100/168) per account; the cap is what keeps the fleet capacity
# bounded by groups x 100/168 when a reset is hours away.
#
# Seats are joined to usage rows by inventory id, never by org — an org join
# hands one row to two accounts of one org and counts it twice. The capacity
# adds ONE allowance per eligible group (the router budgets a group as one),
# the allowance of the account whose row the window judgement chose for that
# group. The burn has two scopes on purpose: `burn_4h` is the eligible homes'
# sum, the same accounts the capacity covers; `burn_per_stage_4h` and
# `live_4h_avg` come from every scanned home, one sample, so the driver's
# per-stage need does not move with eligibility. Reseat candidates keep their
# meaning — usage rows of accounts that hold no seat — and with every inventory
# account a seat they are usually none.
readonly FLEET_LADDER_JQ='
  fl_file($c; $imax; $skew) as $file
  | fl_tracker($file) as $tracker
  | ($tracker == "ok") as $tok
  | ($c | rt_prep($lschema)) as $p
  | [($c.inventory.accounts // [])[] | fl_seat_row($c; $p; $file; .; $dirs; $re; $skew; $pct)] as $rows
  # A lending row goes last, the order the router ranks its lending tier in;
  # with no row enrolled the order is the inventory order as before. Its lane is
  # not an active lane either: the lending lane runs beside the ceiling, and a
  # run on it must not hold the unattended lanes off 가속.
  | ([$rows[] | select(.lend | not)] + [$rows[] | select(.lend)]) as $rows
  | (if $burn == null then {} else ($burn.homes // {}) end) as $bh
  | [$scan[] | . as $h | ($bh[$h] // null) | select(. != null)] as $scanned
  | (if $burn == null then null
     else ([$rows[] | select(.eligible) | .home | . as $h | ($bh[$h].burn_4h // empty)] | add // 0) end) as $b4
  | (if $burn == null then null else ([$scanned[] | .live_4h_avg] | add // 0) end) as $live
  | (if $burn == null then null else (([$scanned[] | .burn_4h] | add // 0) / ([$live, 1] | max)) end) as $bps
  | (if $burn == null then false else any($scanned[]; .truncated == true) end) as $trunc
  | (if $burn == null then null else ([$scanned[] | .last_usage_epoch | select(. != null)] | max) end) as $last
  | ($rows | map(. as $r | $r + {burn_4h: (if any($scan[]; . == $r.home) and ($bh[$r.home] != null) and ($bh[$r.home].truncated != true)
                                         then $bh[$r.home].burn_4h else null end)})) as $rows
  # A lending row stays out of the capacity as it stays out of the burn: its
  # home is reserved, so the burn scan never reads it, and an allowance with no
  # burn beside it would only push the brake back.
  | ($rows | map(select(.eligible and (.lend | not))) | group_by(.group)
     | map(.[0].w5.rep as $rep
           | (([$rows[] | select(.id == $rep) | .allow] | .[0]) // ([.[] | .allow | select(. != null)] | .[0])))
     | map(select(. != null))) as $contrib
  | (if $tok and ($contrib | length) > 0 then ($contrib | add) else null end) as $cap
  | ($rows | map({id, home, org, eligible, reason, allow, session_pct, ttr, burn_4h})) as $seats
  | (if $tok and $bps != null
     then ([rt_uaccts($c)[] | . as $u | select(all($rows[]; .id != $u.id))
            | fl_alloc($c; $file; fl_win($c; $file; $u.id; "five_hour"; $skew; $pct);
                       fl_win($c; $file; $u.id; "seven_day"; $skew; $pct); null; null) as $al
            | select($al.allow != null and $al.allow >= $bps and ($al.session_pct // 100) < $pct)
            | {org: ($u.org_hash // null), allow: $al.allow, horizon_h: ($al.horizon_h // 0)}]
           | sort_by(-.horizon_h)
           | map({home: (($rows | map(select(.allow == null or .allow < $bps)) | .[0].home) // null),
                  org, allow, horizon_h}))
     else [] end) as $cands
  | ($cands | length == 0) as $cempty
  | ($census | map(select(.status == "도는중" or .status == "판정 불가"))) as $occ
  | ([$rows[] | select(.eligible and (.lend | not)) | .id]
     | map(. as $l | select(any($occ[]; .lane == $l or .lane == "unknown")))
     | length) as $active
  | (if $tok then $target else $target_degraded end) as $tgt
  | (if $burn == null then false
     elif $last == null then true
     else ($now - $last) >= $idle_s end) as $idle
  | ($lanes == "ok" and $active < $tgt) as $below
  | (if ($cap != null and $b4 != null and $cap < $b4)
     then (if $cempty then {verdict: "제동", reason: "brake"} else {verdict: "유지", reason: "default"} end)
     elif $idle and ($trunc | not) then {verdict: "가속", reason: "idle"}
     elif $below and ($trunc | not) then {verdict: "가속", reason: "lanes-below-target"}
     elif $trunc and ($idle or $below) then {verdict: "유지", reason: "truncated"}
     elif ($tok | not) then {verdict: "유지", reason: "tracker-skip"}
     else {verdict: "유지", reason: "default"} end) as $v
  # A saturated host turns any verdict into 제동, 가속 included; the reason says
  # whether the token brake would have held as well.
  | (if ($host | type) == "object" and $host.saturated == true
     then {verdict: "제동",
           reason: (if $cap != null and $b4 != null and $cap < $b4 and $cempty then "brake-host" else "host" end)}
     else $v end) as $v
  | {schema: $schema, tick_seq: $tick_seq, computed_at: $computed_at, computed_at_epoch: $now,
     tick_ms: $tick_ms, tick_overrun: $overrun, slept: $slept, tracker: $tracker,
     burn_4h: $b4, burn_truncated: $trunc, burn_per_stage_4h: $bps, live_4h_avg: $live,
     fleet_capacity: $cap, candidates_empty: $cempty, seats: $seats, reseat_candidates: $cands,
     lanes: $lanes, lane_census: $census, verdict: $v.verdict, verdict_reason: $v.reason, host: $host}'

fleet_sensor() {
  local start_ms now iso prev_state prev_seq tick_seq slept=false hb_prev hb_age
  local tracker inv dirs ctx scan burn lanes census census_why elapsed budget_ms overrun=false tick_ms state
  local inplace_seq prev_verdict streak_f streak_start streak_written record host
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다 — 센서는 jq 없이 아무것도 계산하지 않습니다"
  mkdir -p "$PACE_ROOT"
  start_ms=$(fleet_now_ms)
  now=$(fleet_now); iso=$(fleet_iso "$now")

  # SLEPT: the bracket since the previous heartbeat spans a host sleep when it
  # is wider than the staleness threshold — launchd misses fires during sleep,
  # so a gap that wide was not scheduled, it was slept through.
  hb_prev=$(fleet_iso_epoch "$(sed -n '1p' "$PACE_ROOT/sensor.heartbeat" 2>/dev/null || true)")
  if [ -n "$hb_prev" ]; then
    hb_age=$(( now - hb_prev ))
    [ "$hb_age" -gt "$FLEET_STATE_STALE_SECONDS" ] && slept=true
  fi

  # HEARTBEAT FIRST. Everything below may degrade or fail; this line must not.
  printf '%s\n' "$iso" | fleet_write_atomic "$PACE_ROOT/sensor.heartbeat"

  prev_state=$(fleet_state_read || true)
  prev_seq=$(printf '%s' "${prev_state:-null}" | jq -r '.tick_seq // 0')
  case "$prev_seq" in ''|*[!0-9]*) prev_seq=0 ;; esac
  tick_seq=$(( prev_seq + 1 ))
  prev_verdict=$(printf '%s' "${prev_state:-null}" | jq -r '.verdict // empty')

  # SEATS FROM THE INVENTORY. An absent or broken inventory publishes a state
  # with no seats; it does not stop the tick.
  inv=$(fleet_inventory_json)
  dirs=$(fleet_dirs_json "$inv")
  ctx=$(fleet_context "$now" "$inv")
  scan=$(fleet_scan_homes_json "$inv")
  burn=$(fleet_burn_cached "$scan")
  [ -n "$burn" ] || burn=null
  host=$(fleet_host_block "$now" || true)
  [ -n "$host" ] || host=null

  # LANE CENSUS LAST, inside what is left of the budget. The credential-shaped
  # inputs above are always published; only this one is droppable.
  elapsed=$(( $(fleet_now_ms) - start_ms ))
  budget_ms=$(( FLEET_TICK_BUDGET_SECONDS * 1000 - elapsed ))
  IFS=$'\t' read -r lanes census census_why <<EOF
$(fleet_lane_census "$budget_ms" "$inv")
EOF
  [ -n "${census:-}" ] || census='[]'
  case "${census_why:-}" in budget|timeout) overrun=true ;; esac
  tick_ms=$(( $(fleet_now_ms) - start_ms ))
  [ "$tick_ms" -ge $(( FLEET_TICK_BUDGET_SECONDS * 1000 )) ] && overrun=true

  state=$(fleet_jq "$ctx" "$dirs" "$FLEET_LADDER_JQ" --argjson now "$now" --arg computed_at "$iso" \
      --argjson burn "$burn" --argjson scan "$scan" --argjson host "$host" \
      --arg lanes "$lanes" --argjson census "$census" --argjson target "$FLEET_TARGET_CONCURRENCY" \
      --argjson target_degraded "$FLEET_TARGET_CONCURRENCY_DEGRADED" --argjson idle_s "$FLEET_IDLE_SECONDS" \
      --argjson tick_seq "$tick_seq" \
      --argjson tick_ms "$tick_ms" --argjson overrun "$overrun" --argjson slept "$slept" \
      --arg schema "$FLEET_STATE_SCHEMA")
  tracker=$(printf '%s' "$state" | jq -r '.tracker')

  # TICK_SEQ GUARD. Re-read the in-place file just before publishing and give
  # way to anything newer. NOT ATOMIC with the `mv` below: a competing tick can
  # publish between this read and the rename. launchd never runs two instances
  # of one label, so the window is not reachable in operation; it is stated
  # here because the guard is a comparison and not a lock.
  inplace_seq=$(fleet_state_read | jq -r '.tick_seq // 0' 2>/dev/null || printf '0')
  case "$inplace_seq" in ''|*[!0-9]*) inplace_seq=0 ;; esac
  if [ "$tick_seq" -le "$inplace_seq" ]; then
    fleet_log "tick_seq $tick_seq 은 제자리 값 $inplace_seq 보다 크지 않아 발행하지 않는다"
    return 0
  fi
  printf '%s\n' "$state" | fleet_write_atomic "$PACE_ROOT/state.json"
  fleet_seat_bindings_poll "$(printf '%s' "$state" | jq -c '.seats')" "$slept"

  # VERDICT HISTORY: one record per change (the first tick has no previous
  # verdict and is a change), plus one `truncated` record per streak of
  # unavailable censuses — written once, at the streak's Nth tick.
  record=$(printf '%s' "$state" | jq -c --arg schema "$FLEET_VERDICT_SCHEMA" --arg prev "$prev_verdict" '
    {schema: $schema, tick_seq, observed_at: .computed_at, verdict, prev_verdict: (if $prev == "" then null else $prev end),
     reason: .verdict_reason, seat_allowance: (.seats | map({key: .home, value: .allow}) | from_entries),
     burn_4h, candidates_empty}')
  if [ "$(printf '%s' "$state" | jq -r .verdict)" != "$prev_verdict" ]; then
    printf '%s\n' "$record" >> "$PACE_ROOT/verdict-history.jsonl"
  fi
  streak_f="$PACE_ROOT/lanes-streak"
  if [ "$lanes" = "ok" ]; then
    rm -f "$streak_f"
  else
    streak_start=$(sed -n '1p' "$streak_f" 2>/dev/null | cut -d' ' -f1 || true)
    streak_written=$(sed -n '1p' "$streak_f" 2>/dev/null | cut -d' ' -f2 || true)
    case "$streak_start" in ''|*[!0-9]*) streak_start="$tick_seq"; streak_written=0 ;; esac
    if [ "${streak_written:-0}" != "1" ] && [ $(( tick_seq - streak_start + 1 )) -ge "$FLEET_TRUNCATED_STREAK" ]; then
      printf '%s\n' "$record" | jq -c '.reason = "truncated"' >> "$PACE_ROOT/verdict-history.jsonl"
      streak_written=1
    fi
    printf '%s %s\n' "$streak_start" "${streak_written:-0}" | fleet_write_atomic "$streak_f"
  fi

  fleet_night_summary "$now"
  fleet_log "tick $tick_seq 발행 — 판정 $(printf '%s' "$state" | jq -r '"\(.verdict) (\(.verdict_reason))"') tracker=$tracker lanes=$lanes ${tick_ms}ms"
}

fleet_night_summary() {
  # Rewritten once per (UTC) day: the tick_seq growth, the degraded-census
  # intervals, the runs the closing job closed and the refusal counts by clause
  # over the last 24h. The refusal log is the dispatcher's and the closing log
  # is the closing job's; the sensor reads them here and nowhere touches the
  # backlog.
  local now="$1" today f="$PACE_ROOT/night-summary.md" have since
  today=$(fleet_iso "$now" | cut -c1-10)
  have=$(sed -n '1p' "$f" 2>/dev/null | sed -n 's/.*date=\([0-9-]*\).*/\1/p' || true)
  [ "$have" = "$today" ] && return 0
  since=$(( now - 86400 ))
  {
    printf '<!-- cc-pace-night-summary v1; date=%s -->\n' "$today"
    printf '# 야간 페이싱 요약 %s\n\n' "$today"
    if [ -r "$PACE_ROOT/verdict-history.jsonl" ]; then
      jq -r -s --argjson since "$since" --argjson now "$now" '
        map(select((.observed_at | sub("[.][0-9]+"; "") | try fromdateiso8601 catch 0) >= $since)) as $h
        | "- 판정 레코드: \($h | length)건 (tick \(($h | map(.tick_seq) | min) // "-") → \(($h | map(.tick_seq) | max) // "-"))",
          "- 판정별: " + ($h | group_by(.verdict) | map("\(.[0].verdict)=\(length)") | join(", ")),
          "- 사유별: " + ($h | group_by(.reason) | map("\(.[0].reason)=\(length)") | join(", ")),
          "- 레인 센서스 열화 구간(truncated): \($h | map(select(.reason == "truncated")) | length)건"' \
        "$PACE_ROOT/verdict-history.jsonl" 2>/dev/null || printf -- '- 판정 이력을 읽지 못했다\n'
    else
      printf -- '- 판정 이력 없음\n'
    fi
    if [ -r "$PACE_ROOT/close-log.tsv" ]; then
      printf -- '- 자동 종결: 지난 24시간 닫음 %s건\n' "$(awk -F '\t' -v since="$since" \
        '$1 ~ /^[0-9]+$/ && $1 >= since && $4 == "닫음" { n++ } END { print n + 0 }' "$PACE_ROOT/close-log.tsv")"
    else
      printf -- '- 자동 종결: 기록 없음\n'
    fi
    if [ -r "$PACE_ROOT/refusals.tsv" ]; then
      printf -- '- 거부 절별: %s\n' "$(cut -f3 "$PACE_ROOT/refusals.tsv" | sort | uniq -c | awk '{printf "%s%s=%s", (NR>1?", ":""), $2, $1}')"
    else
      printf -- '- 거부 기록 없음\n'
    fi
  } | fleet_write_atomic "$f"
}

# ===========================================================================
# DISPATCH
# ===========================================================================

fleet_backlog_rewrite() {
  # fleet_backlog_rewrite <original-line> <new-line> — replace exactly that
  # line, byte for byte, in a whole-file rewrite published by rename. Every
  # other line, including records this reader skips, is copied verbatim.
  #
  # A COMPARE-AND-SWAP, NOT A BLIND REWRITE. When the original line is not in
  # the file this returns 3 and writes nothing: the record was already flipped
  # by the other lane (or rewritten by hand), and a caller that reads 0 here
  # would go on to start work on a premise that no longer holds. The exact-line
  # test is `grep -x -F`, the same comparison the loop below makes.
  local f="$PACE_ROOT/backlog.jsonl" orig="$1" new="$2" line
  [ -r "$f" ] || return 1
  grep -qxF -- "$orig" "$f" || return 3
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "$orig" ]; then printf '%s\n' "$new"; else printf '%s\n' "$line"; fi
  done < "$f" | fleet_write_atomic "$f"
}

FLEET_BACKLOG_LOCKED=""
fleet_backlog_lock() {
  # Take `backlog.lock` or return 1 after FLEET_BACKLOG_LOCK_WAIT_SECONDS. A
  # lock directory older than FLEET_BACKLOG_LOCK_STALE_SECONDS is broken: the
  # lock is only ever held across the admission block, so a holder that old is
  # a job launchd tore down mid-claim. The stale age is measured against the
  # real clock, not `fleet_now` — a fixture that pins "now" must still see a
  # live holder as live.
  local d="$PACE_ROOT/backlog.lock" waited=0 mt age
  mkdir -p "$PACE_ROOT"
  while ! mkdir "$d" 2>/dev/null; do
    mt=$(fleet_mtime "$d")
    age=$(( $(date -u +%s) - ${mt:-0} ))
    if [ -n "$mt" ] && [ "$age" -gt "$FLEET_BACKLOG_LOCK_STALE_SECONDS" ]; then
      fleet_log "backlog.lock 이 ${age}초 묵었다 — 죽은 소유자의 것으로 보고 깬다"
      rm -rf "$d"
      continue
    fi
    [ "$waited" -lt "$FLEET_BACKLOG_LOCK_WAIT_SECONDS" ] || return 1
    sleep 1; waited=$(( waited + 1 ))
  done
  printf '%s\n' "$$" > "$d/pid" 2>/dev/null || true
  FLEET_BACKLOG_LOCKED=1
}
fleet_backlog_unlock() {
  # Only the holder releases. An EXIT trap calls this too, and a process that
  # already released must not remove the lock the other lane has since taken.
  [ -n "$FLEET_BACKLOG_LOCKED" ] || return 0
  FLEET_BACKLOG_LOCKED=""
  rm -rf "$PACE_ROOT/backlog.lock"
}
fleet_backlog_rewrite_locked() {
  # fleet_backlog_rewrite under the lock, for the rewrites made after the claim
  # was released (the `done` flip). Returns the rewrite's own status; a lock
  # that cannot be taken is 1, and the caller logs rather than retries.
  local rc=0
  fleet_backlog_lock || return 1
  fleet_backlog_rewrite "$1" "$2" || rc=$?
  fleet_backlog_unlock
  return "$rc"
}

fleet_backlog_jq() {
  # fleet_backlog_jq <filter> [jq arg…] — <filter> over the whole backlog, read
  # as raw lines. `fl_records` is the list of the records this file handles, in
  # file order: `line` verbatim, `r` the parsed record, `rank` (0 `급함`, 1
  # `사람`, 2 unattended, which is every v1 record), `at` the epoch of
  # `enqueued_at` (0 when it does not parse, so that record comes first and is
  # parked) and `i` its place. Records over FLEET_BACKLOG_RECORD_MAX bytes or of
  # another schema are SKIPPED — not parked, not modified — because refusing an
  # oversize record is the enqueuer's job, in front of a person, and a
  # dispatcher that parked it would do so with nobody watching.
  local filter="$1" f="$PACE_ROOT/backlog.jsonl"
  shift
  [ -r "$f" ] || f=/dev/null
  jq -nrR --arg v1 "$FLEET_BACKLOG_SCHEMA" --arg v2 "$FLEET_BACKLOG_SCHEMA_V2" --arg kind "$FLEET_REPAIR_KIND" \
     --argjson max "$FLEET_BACKLOG_RECORD_MAX" "$@" "$FLEET_JQ_ISO"'
    def fl_records:
      [inputs | . as $line | select((utf8bytelength) <= $max) | (fromjson? // null)
       | select(type == "object" and (.schema == $v1 or .schema == $v2))
       | {line: $line, r: .,
          rank: (if .schema == $v1 then 2 elif .class == "급함" then 0 else 1 end),
          at: ([(.enqueued_at | tostring | fl_iso_epoch)?] | .[0] // 0)}]
      | to_entries | map(.value + {i: .key});
    def fl_open: .r.status == "pending" and ((.r.park_reason // "") == "");
    '"$filter" "$f" 2>/dev/null
}

fleet_backlog_head() {
  # The first pending record that is not parked, as `<line>` verbatim: by rank
  # (`급함`, `사람`, unattended), then by `enqueued_at`. Waiting never raises a
  # record's rank.
  #
  # A REPAIR RECORD IS NEVER THIS HEAD. With a first argument `repair` the
  # head is the oldest pending `kind: master-repair` record instead; without
  # one, those records are skipped, so a repair run is admitted only through
  # the repair admission and never by an ordinary tick. A second argument
  # lists record ids, one a line, that are passed over: the repair admission
  # names the records it refused for their repository alone, and the dispatcher
  # the follow-ups it could not claim this tick.
  fleet_backlog_jq '
    [fl_records[] | select(fl_open and ((.r.kind == $kind) == ($want == "repair")) and ($want != "repair" or .r.schema == $v1))
     | select(((.r.id // "?") | tostring) as $id | ($skip | split("\n")) | any(. == $id) | not)]
    | sort_by([.rank, .at, .i]) | .[0].line // empty' \
    --arg want "${1:-}" --arg skip "${2:-}" || true
}

fleet_backlog_v2_of() {
  # fleet_backlog_v2_of <run id> [<status>…] — the v2 record of that run whose
  # status is the first of the given ones that any record has, verbatim; the
  # default order is pending, dispatched, parked.
  local id="$1" st line
  shift
  [ "$#" -gt 0 ] || set -- pending dispatched parked
  for st in "$@"; do
    line=$(fleet_backlog_jq '[fl_records[] | select(.r.schema == $v2 and .r.id == $id and .r.status == $st)] | .[-1].line // empty' \
      --arg id "$id" --arg st "$st" || true)
    [ -z "$line" ] || { printf '%s' "$line"; return 0; }
  done
}

fleet_backlog_ahead() {
  # fleet_backlog_ahead <급함|사람> <epoch> <run id> — how many open records go
  # before that run: a higher rank, or the same rank enqueued earlier. When the
  # run has an open record of its own its place is that record's; otherwise it
  # stands behind every record enqueued up to <epoch>.
  local n
  n=$(fleet_backlog_jq '
    [fl_records[] | select(fl_open)] as $all
    | ([$all[] | select(.r.schema == $v2 and .r.id == $id)] | .[0]) as $own
    | (if $own != null then [$own.rank, $own.at, $own.i]
       else [(if $class == "급함" then 0 else 1 end), $at, ($all | length) + 1e9] end) as $me
    | [$all[] | select(.r.id != $id and [.rank, .at, .i] < $me)] | length' \
    --arg class "$1" --argjson at "$2" --arg id "$3" || true)
  printf '%s' "${n:-0}"
}

fleet_backlog_append() {
  # fleet_backlog_append <line> — one record at the end, under the claim lock
  # the caller holds. A file whose last line has no newline gets one first, so
  # two records never share a line.
  local f="$PACE_ROOT/backlog.jsonl"
  [ "$(printf '%s' "$1" | LC_ALL=C wc -c | tr -d ' ')" -le "$FLEET_BACKLOG_RECORD_MAX" ] || return 1
  if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then printf '\n' >> "$f" || return 1; fi
  printf '%s\n' "$1" >> "$f"
}

fleet_manifest_field() {
  # fleet_manifest_field <manifest> <key> — `key=value` from the header comment.
  sed -n "s/.*[[:space:];]$2=\([^;]*\);*.*/\1/p" "$1" | sed -n '1p' | sed 's/[[:space:]]*$//'
}

fleet_dispatch_park_reason() {
  # fleet_dispatch_park_reason <record-json> — one of the six record-level
  # park tokens, or nothing when the record is dispatchable. `lane-record`
  # needs the run directory and is judged by the caller after this one;
  # `launch-failed` and `successor-replaced` come out of a launch and are
  # written where it failed. The order is the order in which the evidence is
  # cheapest to read; every failure to resolve parks, because a launch whose
  # premises cannot be re-verified is not a launch.
  #
  # `deadline-passed` counts the time from the authorization: the run's own
  # clock starts at its launch, so the wait does not use up its deadline, and a
  # record whose deadline is `없음` has none to pass. What ends a long wait is
  # `wait-expired`.
  local rec="$1" now manifest enq auth dl e_enq e_auth e_dl base wt doc doc_sha
  now=$(fleet_now)
  manifest=$(printf '%s' "$rec" | jq -r '.manifest_path // empty')
  [ -n "$manifest" ] && [ -r "$manifest" ] || { printf 'manifest-missing'; return 0; }
  enq=$(printf '%s' "$rec" | jq -r '.enqueued_at // empty')
  auth=$(printf '%s' "$rec" | jq -r '.authorized_at // empty')
  dl=$(printf '%s' "$rec" | jq -r '.deadline // empty')
  e_enq=$(fleet_iso_epoch "$enq"); e_auth=$(fleet_iso_epoch "$auth"); e_dl=$(fleet_iso_epoch "$dl")
  if [ -z "$e_enq" ] || [ -z "$e_auth" ] || [ "$e_auth" -gt "$e_enq" ] || [ "$e_enq" -gt "$now" ]; then
    printf 'clock-incoherent'; return 0
  fi
  if [ "$dl" != "없음" ]; then
    if [ -z "$e_dl" ] || [ $(( e_dl + now - e_auth )) -lt "$now" ]; then printf 'deadline-passed'; return 0; fi
  fi
  if [ $(( now - e_enq )) -gt "$FLEET_BACKLOG_WAIT_MAX_SECONDS" ]; then printf 'wait-expired'; return 0; fi
  wt=$(fleet_manifest_field "$manifest" origin-worktree)
  doc=$(fleet_manifest_field "$manifest" owner-doc)
  doc_sha=$(printf '%s' "$rec" | jq -r '.doc_sha256 // empty')
  if [ -n "$wt" ] && [ -n "$doc" ] && [ -r "$wt/$doc" ]; then
    [ "$(fleet_sha256 "$wt/$doc")" = "$doc_sha" ] || { printf 'doc-changed'; return 0; }
  else
    [ "$(sed -n 's/^\*\*설계 문서 전체 sha256\*\*: *//p' "$manifest" | sed -n '1p')" = "$doc_sha" ] \
      || { printf 'doc-changed'; return 0; }
  fi
  base=$(printf '%s' "$rec" | jq -r '.base_commit // empty')
  if [ -z "$wt" ] || [ -z "$base" ] || ! (cd "$wt" 2>/dev/null && git merge-base --is-ancestor "$base" HEAD 2>/dev/null); then
    printf 'base-moved'; return 0
  fi
}

# ===========================================================================
# ADMISSION — one judgement for every new run of this host
#
# Every launch passes the same judgement under `backlog.lock`. Two readings make
# it wait: the memory pressure level at FLEET_MEMORY_CRITICAL_LEVEL, and a usage
# file that shows every account unusable for that kind of run. Everything else
# admits, a reading that cannot be taken included: a launch held back on a
# missing reading waits for something nobody is going to report.
#
# WHAT IS MEASURED BESIDE THEM DECIDES NOTHING. The runs alive are counted from
# a cached census of the host's runs and from the admissions the census has not
# shown yet, and go into the row with the census's age, the host ratio and the
# quota signal. The census takes tens of seconds and is therefore taken outside
# the lock, by one process at a time; every other caller uses the cache it finds.
#
# THE FA_* VARIABLES ARE ONE JUDGEMENT. The signals and the account context are
# read outside the lock, the rest under it, and `fleet_admit_row` writes them.
# ===========================================================================
CENSUS_BIN="${FLEET_CENSUS:-$FLEET_DIR/fleet-census.sh}"
PLUGIN_JSON="${FLEET_PLUGIN_JSON:-$FLEET_DIR/../.claude-plugin/plugin.json}"

fleet_launch_copy_ok() {
  # rc 0 when this copy of the plugin counts a run's deadline from its launch,
  # which a run that waited needs.
  local v
  v=$(jq -r '.version // empty' "$PLUGIN_JSON" 2>/dev/null) || return 1
  fleet_version_at_least "$v" "$FLEET_LAUNCH_MIN_VERSION"
}

fleet_dispatch_mark_write() {
  # `<epoch><TAB><v2|->`: a dispatch job ran now, and whether its copy starts
  # v2 records.
  local cap="-"
  if fleet_launch_copy_ok; then cap=v2; fi
  printf '%s\t%s\n' "$(fleet_now)" "$cap" | fleet_write_atomic "$PACE_ROOT/dispatch.mark" \
    || fleet_log "dispatch: dispatch.mark 를 쓰지 못했다"
}
fleet_dispatch_mark_fresh() {
  # fleet_dispatch_mark_fresh <now> — rc 0 when a dispatch job able to start a
  # v2 record ran within FLEET_DISPATCH_MARK_FRESH_SECONDS.
  local l="" re=$'^([0-9]{1,15})\tv2$'
  [ -r "$PACE_ROOT/dispatch.mark" ] || return 1
  IFS= read -r l < "$PACE_ROOT/dispatch.mark" || :
  [[ "$l" =~ $re ]] || return 1
  [ "$((10#${BASH_REMATCH[1]}))" -ge $(( $1 - FLEET_DISPATCH_MARK_FRESH_SECONDS )) ]
}

fleet_census_epoch_into() {
  # fleet_census_epoch_into <var> — when the cached census was taken, or empty.
  local __ce_l="" __ce_re=$'^cc-fleet-census v1\t([0-9]{1,15})$'
  printf -v "$1" '%s' ""
  [ -r "$PACE_ROOT/census.tsv" ] || return 0
  IFS= read -r __ce_l < "$PACE_ROOT/census.tsv" || :
  if [[ "$__ce_l" =~ $__ce_re ]]; then printf -v "$1" '%s' "$((10#${BASH_REMATCH[1]}))"; fi
}
fleet_census_due() {
  # rc 0 when the cache is absent, unreadable, dated ahead of now, or older
  # than FLEET_ADMIT_CENSUS_REFRESH_SECONDS.
  local at age
  fleet_census_epoch_into at
  [ -n "$at" ] || return 0
  age=$(( $(fleet_now) - at ))
  [ "$age" -lt 0 ] || [ "$age" -gt "$FLEET_ADMIT_CENSUS_REFRESH_SECONDS" ]
}
fleet_census_refresh() {
  # Take the census again when it is due and nobody else is taking it. NEVER
  # CALLED UNDER `backlog.lock`. `census.lock` is taken over only from a dead
  # holder, and a census that fails leaves the cache as it was.
  local lk="$PACE_ROOT/census.lock" tmp
  mkdir -p "$PACE_ROOT" 2>/dev/null || return 0
  fleet_census_due || return 0
  fleet_reentry_lock "$lk" || return 0
  if fleet_census_due && tmp=$(mktemp "$PACE_ROOT/.census.XXXXXX"); then
    if bash "$CENSUS_BIN" --now "$(fleet_now)" > "$tmp" 2>/dev/null; then
      mv -f "$tmp" "$PACE_ROOT/census.tsv" || rm -f "$tmp"
    else
      rm -f "$tmp"
      fleet_log "admit: 인구 조사가 실패했다 — 캐시를 그대로 둔다"
    fi
  fi
  fleet_reentry_unlock "$lk"
}

FA_NOW="" FA_HOST="" FA_QUOTA="" FA_MEM="" FA_AGE="" FA_SEATS=0 FA_SWITCH="켜짐"
FA_CTX="" FA_DIRS="[]"
FA_VERDICT="" FA_REASON=""
fleet_admit_signals() {
  # The host ratio, the memory pressure level and the quota signal, read outside
  # the lock. Empty is unmeasurable. `host-brake.off` is not looked at: it
  # switches the sensor's brake, not admission. CI is no signal here.
  local s
  FA_HOST=""; FA_QUOTA=""; FA_MEM=""
  fleet_host_ratio_into FA_HOST || FA_HOST=""
  if [ -n "$SYSCTL" ]; then
    FA_MEM=$("$SYSCTL" -n kern.memorystatus_vm_pressure_level 2>/dev/null) || FA_MEM=""
    [[ "$FA_MEM" =~ ^[0-9]+$ ]] || FA_MEM=""
  fi
  s=$(fleet_state_read "$FLEET_STATE_STALE_SECONDS" || true)
  [ -n "$s" ] || return 0
  FA_QUOTA=$(printf '%s' "$s" | jq -r '
    if .verdict_reason == "brake" then "압력"
    elif (.fleet_capacity | type) != "number" or (.burn_4h | type) != "number" then empty
    elif .fleet_capacity < .burn_4h then "압력" else "정상" end' 2>/dev/null || true)
}

fleet_admit_context() {
  # fleet_admit_context [<inventory-json> <dirs-json>] — the accounts and their
  # usage for `fleet_admit_accounts_blocked`, in FA_CTX and FA_DIRS, read
  # outside the lock. The lease table is the empty one: what is asked is whether
  # an account can be used at all, not what live runs reserve on it. An empty
  # FA_CTX is unmeasurable.
  local inv="${1:-}"
  FA_CTX=""; FA_DIRS="${2:-}"
  [ -n "$inv" ] || inv=$(fleet_inventory_json 2>/dev/null) || return 0
  [ -n "$FA_DIRS" ] || FA_DIRS=$(fleet_dirs_json "$inv") || return 0
  FA_CTX=$(fleet_context "$(fleet_now)" "$inv") || FA_CTX=""
}
fleet_admit_accounts_blocked() {
  # fleet_admit_accounts_blocked <사람|무인> — rc 0 when the usage file, read
  # now, shows every inventory account unusable for that kind of run. A usage
  # file that is absent, stale or unreadable, an inventory that is not valid or
  # names nobody, and a judgement that fails all read as not blocked, and an
  # account whose window is unknown counts as usable.
  #
  # A PERSON'S RUN is bound to no label, so being reserved or not enrolled says
  # nothing about it: only an exhausted account, a full 5h window or a bad login
  # counts. `fl_reason` names the first reason alone, and exhaustion can stand
  # behind a reservation, so the router's class is asked beside it. AN
  # UNATTENDED RUN can use only an account the dispatcher may start on.
  local r
  [ -n "$FA_CTX" ] || return 1
  r=$(fleet_jq "$FA_CTX" "$FA_DIRS" '
    fl_file($c; $imax; $skew) as $f
    | if $f != "ok" or $c.inventory.state != "valid" or (($c.inventory.accounts // []) | length) == 0 then false
      else ($c | rt_prep($lschema)) as $p
        | all($c.inventory.accounts[]; . as $a
            | (fl_win($c; $f; $a.id; "five_hour"; $skew; $pct) | .result) as $w5
            | fl_reason($p; $a; $dirs; $re) as $why
            | ($w5 == "over" or $w5 == "login")
              or (if $kind == "사람" then
                    $why == "exhausted" or $why == "login"
                    or (rt_av($p; $a.id) | . != null and (.mismatch | not) and .class == "X")
                  else $why != null and $why != "inventory-broken" and $why != "lending-closed" end))
      end' --arg kind "$1" 2>/dev/null) || return 1
  [ "$r" = true ]
}

fleet_admit_logs_awk() {
  # fleet_admit_logs_awk <program> [awk arg…] — over the admission rows, the
  # moved file first. The header line has one field and no program below reads it.
  local prog="$1" f files
  shift
  files=()
  for f in "$PACE_ROOT/admission.tsv.1" "$PACE_ROOT/admission.tsv"; do
    [ ! -r "$f" ] || files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 0
  LC_ALL=C awk -F'\t' "$@" "$prog" "${files[@]}" 2>/dev/null
}

fleet_admit_recent() {
  # fleet_admit_recent <run id> — rc 0 when that run was admitted within
  # FLEET_ADMIT_HOLD_SECONDS of FA_NOW.
  local since hit
  cc_epoch_to_iso_into since "$(( FA_NOW - FLEET_ADMIT_HOLD_SECONDS ))"
  hit=$(fleet_admit_logs_awk 'NF == 12 && $3 == id && ($2 == "허락" || $2 == "면제허락") && $1 >= since { print 1; exit }' \
    -v id="$1" -v since="$since" || true)
  [ -n "$hit" ]
}

fleet_admit_measure() {
  # fleet_admit_measure <run id> — the runs alive beside that run, the census's
  # age and the switch, for its admission row. Under the lock.
  #
  # The runs alive are the union of two sets of run ids: the census rows that
  # read as working or waiting on quota, and the admissions later than the
  # census or, within the hold, of a run the census does not list or reads as
  # `죽음` or `불명`.
  local at census_iso hold_iso census=/dev/null
  FA_NOW=$(fleet_now)
  fleet_census_epoch_into at
  FA_AGE=""
  if [ -n "$at" ]; then
    FA_AGE=$(( FA_NOW - at ))
    if [ "$FA_AGE" -le "$FLEET_ADMIT_CENSUS_WINDOW_SECONDS" ]; then census="$PACE_ROOT/census.tsv"; else at=""; fi
  fi
  cc_epoch_to_iso_into census_iso "${at:-$(( FA_NOW - FLEET_ADMIT_CENSUS_WINDOW_SECONDS ))}"
  cc_epoch_to_iso_into hold_iso "$(( FA_NOW - FLEET_ADMIT_HOLD_SECONDS ))"
  FA_SEATS=$( {
      LC_ALL=C awk -F'\t' 'NF == 9 { print "c\t" $1 "\t" $2 }' "$census" 2>/dev/null || true
      fleet_admit_logs_awk 'NF == 12 && ($2 == "허락" || $2 == "면제허락") { print "a\t" $3 "\t" $1 }' || true
    } | LC_ALL=C awk -F'\t' -v me="$1" -v census="$census_iso" -v hold="$hold_iso" '
      $1 == "c" { st[$2] = $3; if ($3 == "스테이지" || $3 == "직접작업" || $3 == "할당량대기") seat[$2] = 1; next }
      $2 != me && ($3 > census || ($3 >= hold && (!($2 in st) || st[$2] == "죽음" || st[$2] == "불명"))) { seat[$2] = 1 }
      END { n = 0; for (k in seat) n++; print n }')
  FA_SWITCH="켜짐"
  if [ -e "$PACE_ROOT/admission.off" ]; then FA_SWITCH="꺼짐"; fi
}

fleet_admit_kind_into() {
  # fleet_admit_kind_into <var> <origin a request or its record names> — which
  # accounts the run can use: `무인` for a follow-up the host starts, `사람` for
  # a run a person started.
  case "$2" in
    후속) printf -v "$1" '%s' 무인 ;;
    *) printf -v "$1" '%s' 사람 ;;
  esac
}

fleet_admit_critical() {
  # rc 0 when the memory pressure of the last reading holds launches back.
  [ "$FA_MEM" = "$FLEET_MEMORY_CRITICAL_LEVEL" ]
}

fleet_admit_decide() {
  # fleet_admit_decide <origin> <사람|무인> — FA_VERDICT and FA_REASON from the
  # last readings. Only a run a seat starts passes on a missing dispatcher: no
  # dispatch job would ever start its record.
  if [ "$FA_SWITCH" = "꺼짐" ]; then FA_VERDICT="허락" FA_REASON="스위치"; return 0; fi
  if fleet_admit_critical; then FA_VERDICT="대기" FA_REASON="메모리위급"
  elif fleet_admit_accounts_blocked "$2"; then FA_VERDICT="대기" FA_REASON="계정없음"
  else FA_VERDICT="허락" FA_REASON="자리남음"; return 0; fi
  case "$1" in
    즉시|재킥)
      if ! fleet_dispatch_mark_fresh "$FA_NOW"; then FA_VERDICT="허락" FA_REASON="디스패처없음"; fi ;;
  esac
}

fleet_admit_row() {
  # fleet_admit_row <verdict> <run id> <class> <origin> <reason> — one line of
  # `admission.tsv`. The seventh field is the limit, and there is none. Under
  # the lock.
  local f="$PACE_ROOT/admission.tsv" iso size=0
  cc_epoch_to_iso_into iso "$FA_NOW"
  [ ! -e "$f" ] || size=$(LC_ALL=C wc -c < "$f" | tr -d ' ')
  if [ "$size" -gt "$FLEET_ADMIT_LOG_MAX_BYTES" ]; then mv -f "$f" "$f.1"; fi
  [ -s "$f" ] || printf 'cc-fleet-admission v1\n' >> "$f" || return 1
  printf '%s\t%s\t%s\t%s\t%s\t%s\t-\t%s\t%s\t%s\t%s\t%s\n' "$iso" "$1" "$2" "$3" "$4" "$FA_SEATS" \
    "${FA_AGE:--}" "${FA_HOST:--}" "${FA_QUOTA:--}" "$FA_SWITCH" "$5" >> "$f"
}

FQ_ORIGIN="" FQ_CLASS="" FQ_ID="" FQ_MANIFEST="" FQ_HOME="" FQ_AUTH="" FQ_DEADLINE="" FQ_BASE="" FQ_DOC=""
FQ_SOURCE="" FQ_SBASE="" FQ_SEAT=""
fleet_admit_record() {
  # The request in FQ_* as a pending v2 record, one line.
  local iso
  cc_epoch_to_iso_into iso "$FA_NOW"
  jq -nc --arg schema "$FLEET_BACKLOG_SCHEMA_V2" --arg id "$FQ_ID" --arg enq "$iso" --arg auth "${FQ_AUTH:-$iso}" \
     --arg dl "$FQ_DEADLINE" --arg base "$FQ_BASE" --arg doc "$FQ_DOC" --arg man "$FQ_MANIFEST" --arg class "$FQ_CLASS" \
     --arg origin "$FQ_ORIGIN" --arg home "$FQ_HOME" --arg src "${FQ_SOURCE:--}" --arg sb "${FQ_SBASE:--}" --arg seat "${FQ_SEAT:--}" '
    {schema: $schema, id: $id, enqueued_at: $enq, authorized_at: $auth, deadline: $dl, base_commit: $base,
     doc_sha256: $doc, manifest_path: $man, mode: "router", class: $class, origin: $origin, home: $home, lane: "-",
     source: $src, successor_base: $sb, seat_session: $seat, launch_attempts: 0, status: "pending", park_reason: null}'
}

FA_ANSWER=""
fleet_admit_locked() {
  # The judgement on the request in FQ_*, under the lock; the answer line is
  # left in FA_ANSWER. rc 1 when it could not be recorded, 2 when the run's
  # record is parked.
  local own st new ahead kind
  FA_ANSWER=""
  fleet_admit_measure "$FQ_ID"
  own=$(fleet_backlog_v2_of "$FQ_ID")
  st=""
  [ -z "$own" ] || st=$(printf '%s' "$own" | jq -r '.status')
  if [ "$st" = pending ]; then
    # A person's run left in a queue nobody serves is taken out of it and
    # started by the seat; the record is closed so no dispatcher starts it too.
    case "$FQ_ORIGIN" in
      즉시|재킥)
        if ! fleet_dispatch_mark_fresh "$FA_NOW"; then
          new=$(printf '%s' "$own" | jq -c '.status = "done"') || return 1
          fleet_backlog_rewrite "$own" "$new" || return 1
          fleet_admit_row "허락" "$FQ_ID" "$FQ_CLASS" "$FQ_ORIGIN" "디스패처없음" || return 1
          FA_ANSWER=$'허락\t디스패처없음'
          return 0
        fi ;;
    esac
    FA_ANSWER=$(printf '대기\t%s\t%s' "$(fleet_backlog_ahead "$FQ_CLASS" "$FA_NOW" "$FQ_ID")" "$FQ_ID")
    return 0
  fi
  if fleet_admit_recent "$FQ_ID"; then FA_ANSWER="허락"; return 0; fi
  if [ "$FQ_ORIGIN" != "직접" ]; then
    if [ "$st" = dispatched ]; then FA_ANSWER="허락"; return 0; fi
    if [ "$st" = parked ]; then
      fleet_log "admit: $FQ_ID 의 대기열 기록은 보류됐다 ($(printf '%s' "$own" | jq -r '.park_reason // "-"')) — 새 킥오프나 재킥오프를 연다"
      return 2
    fi
  fi
  fleet_admit_kind_into kind "$FQ_ORIGIN"
  fleet_admit_decide "$FQ_ORIGIN" "$kind"
  if [ "$FA_VERDICT" = "대기" ]; then
    ahead=$(fleet_backlog_ahead "$FQ_CLASS" "$FA_NOW" "$FQ_ID")
    FA_ANSWER=$(printf '대기\t%s\t-' "$ahead")
    if [ "$FQ_ORIGIN" != "직접" ]; then
      new=$(fleet_admit_record) || return 1
      fleet_backlog_append "$new" || return 1
      FA_ANSWER=$(printf '대기\t%s\t%s' "$ahead" "$FQ_ID")
    fi
  else
    FA_ANSWER="허락"
    [ "$FA_REASON" != "디스패처없음" ] || FA_ANSWER=$'허락\t디스패처없음'
  fi
  fleet_admit_row "$FA_VERDICT" "$FQ_ID" "$FQ_CLASS" "$FQ_ORIGIN" "$FA_REASON"
}

fleet_admit() {
  # fleet.sh admit — the judgement a launcher outside this file asks for. The
  # answer goes to stdout as one line; see the header for the exit codes.
  local rc=0 k
  while [ "$#" -gt 0 ]; do
    k="$1"
    [ "$#" -ge 2 ] || fleet_usage "admit: $k 에 값이 없다"
    case "$2" in *$'\n'*|*$'\t'*) fleet_usage "admit: $k 의 값에 탭이나 개행이 있다" ;; esac
    case "$k" in
      --origin) FQ_ORIGIN="$2" ;;
      --class) FQ_CLASS="$2" ;;
      --run-id) FQ_ID="$2" ;;
      --manifest) FQ_MANIFEST="$2" ;;
      --home) FQ_HOME="$2" ;;
      --authorized-at) FQ_AUTH="$2" ;;
      --deadline) FQ_DEADLINE="$2" ;;
      --base-commit) FQ_BASE="$2" ;;
      --doc-sha256) FQ_DOC="$2" ;;
      --source) FQ_SOURCE="$2" ;;
      --successor-base) FQ_SBASE="$2" ;;
      --seat-session) FQ_SEAT="$2" ;;
      *) fleet_usage "admit: 모르는 인자 $k" ;;
    esac
    shift 2
  done
  case "$FQ_CLASS" in 급함|사람) ;; *) fleet_usage "admit: --class 는 급함 이나 사람 이다" ;; esac
  [[ "$FQ_ID" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fleet_usage "admit: --run-id 가 런 id 꼴이 아니다"
  case "$FQ_HOME" in /*) ;; *) fleet_usage "admit: --home 은 절대 경로다" ;; esac
  case "$FQ_ORIGIN" in
    재킥|후속)
      [ -n "$FQ_SOURCE" ] && [ -n "$FQ_SBASE" ] || fleet_usage "admit: $FQ_ORIGIN 에는 --source 와 --successor-base 가 있어야 한다" ;;
    즉시|직접)
      [ -z "$FQ_SOURCE$FQ_SBASE" ] || fleet_usage "admit: $FQ_ORIGIN 은 --source 와 --successor-base 를 받지 않는다" ;;
    *) fleet_usage "admit: --origin 은 즉시·재킥·후속·직접 가운데 하나다" ;;
  esac
  case "$FQ_ORIGIN" in
    후속|직접) [ -z "$FQ_SEAT" ] || fleet_usage "admit: $FQ_ORIGIN 은 --seat-session 을 받지 않는다" ;;
  esac
  if [ "$FQ_ORIGIN" != "직접" ]; then
    case "$FQ_MANIFEST" in /*) ;; *) fleet_usage "admit: --manifest 는 절대 경로다" ;; esac
    [ -n "$FQ_BASE" ] && [ -n "$FQ_DOC" ] || fleet_usage "admit: --base-commit 과 --doc-sha256 이 있어야 한다"
    [ "$FQ_DEADLINE" = "없음" ] || [ -n "$(fleet_iso_epoch "$FQ_DEADLINE")" ] \
      || fleet_usage "admit: --deadline 은 시간대가 붙은 ISO 8601 시각이나 없음 이다"
    [ -z "$FQ_AUTH" ] || [ -n "$(fleet_iso_epoch "$FQ_AUTH")" ] \
      || fleet_usage "admit: --authorized-at 이 시간대가 붙은 ISO 8601 시각이 아니다"
  fi
  command -v jq >/dev/null 2>&1 || fleet_die "admit: jq 가 없다"
  mkdir -p "$PACE_ROOT" 2>/dev/null || fleet_die "admit: $PACE_ROOT 를 만들지 못했다"
  fleet_census_refresh
  fleet_admit_signals
  fleet_admit_context
  trap 'fleet_backlog_unlock' EXIT
  fleet_backlog_lock || { fleet_log "admit: 대기열 락을 잡지 못했다"; exit 3; }
  fleet_admit_locked || rc=$?
  fleet_backlog_unlock
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 2 ] || fleet_log "admit: 판정을 기록하지 못했다"
    exit "$rc"
  fi
  printf '%s\n' "$FA_ANSWER"
}

fleet_throughput() {
  # fleet.sh throughput --since <epoch> --until <epoch> — how many runs whose
  # earliest run-scope ending row says `종료 부류=완료` ended in [since, until),
  # the hours between the two, and the runs per hour. The ending row carries no
  # time, so a run ended at the stamp that opens its `done`, or at that file's
  # mtime when the stamp does not parse; a run with no `done`, at its ledger's
  # mtime.
  local since="" until="" k rd id ledger l e n=0
  while [ "$#" -gt 0 ]; do
    k="$1"
    [ "$#" -ge 2 ] || fleet_usage "throughput: $k 에 값이 없다"
    case "$2" in ''|*[!0-9]*) fleet_usage "throughput: $k 는 epoch 초다" ;; esac
    case "$k" in
      --since) since=$((10#$2)) ;;
      --until) until=$((10#$2)) ;;
      *) fleet_usage "throughput: 모르는 인자 $k" ;;
    esac
    shift 2
  done
  [ -n "$since" ] && [ -n "$until" ] && [ "$until" -gt "$since" ] \
    || fleet_usage "throughput: --since 와 그보다 늦은 --until 이 있어야 한다"
  census_list_entries "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run"
  for rd in ${CENSUS_ENTRIES[@]+"${CENSUS_ENTRIES[@]}"}; do
    [ -d "$rd" ] || continue
    id=${rd##*/}
    census_ledger_into ledger "$rd" "$id"
    [ -n "$ledger" ] || continue
    e=""
    if [ -s "$rd/done" ]; then
      l=""
      IFS= read -r l < "$rd/done" || :
      cc_iso_to_epoch_into e "${l%% *}" || e=""
      [ -n "$e" ] || e=$(fleet_mtime "$rd/done")
    else
      e=$(fleet_mtime "$ledger")
    fi
    [ -n "$e" ] && [ "$e" -ge "$since" ] && [ "$e" -lt "$until" ] || continue
    if LC_ALL=C awk '
      (index($0, "- `자율 승인` | ") == 1 && index($0, " | 결정=종료 | ") > 0) ||
      (index($0, "- `blocked` | ") == 1 && index($0, " | 스코프=run | ") > 0) {
        blk = (index($0, "- `blocked` | ") == 1); cause = ""; kind = ""; hit = 0
        n = split($0, f, / \| /)
        for (i = 2; i <= n; i++) {
          s = f[i]; sub(/[ \t]+$/, "", s)
          if (!hit && index(s, "재킥 원인=") == 1) { cause = substr(s, length("재킥 원인=") + 1); hit = 1 }
          if (kind == "" && index(s, "종료 부류=") == 1) kind = substr(s, length("종료 부류=") + 1)
        }
        if (!hit || (blk && (cause == "대상미선언" || cause == "슬라이싱"))) next
        ok = (kind == "완료"); exit
      }
      END { exit !ok }' "$ledger" 2>/dev/null; then
      n=$(( n + 1 ))
    fi
  done
  LC_ALL=C awk -v n="$n" -v s="$(( until - since ))" 'BEGIN { printf "%d\t%.2f\t%.4f\n", n, s / 3600, n * 3600 / s }'
}

# ---------------------------------------------------------------------------
# RUN MARKERS. One file per process that holds an unattended run:
# `busy/<id>.<pid>` holding that pid, its start fingerprint, and the run id. The
# dispatch job writes its own under the claim lock before it is released, the
# launcher writes its own when it starts, and the job removes its own once the
# launcher's is there — so from the claim to the end of the run some marker
# names a live process. It is the liveness reading's evidence that the run's
# driver is alive; the admission counts the runs alive from the census and its
# own rows, not from these. One marker per PROCESS, not per lane. A driver that no
# launcher started writes the same three lines as `busy/_direct.<pid>`
# (`run_direct_mark` in `run.sh`). A person's run started from the queue has no
# marker: its shift and its stages are the evidence.
# ---------------------------------------------------------------------------
FLEET_BUSY_MARK=""
fleet_busy_drop() {
  # The EXIT trap's half: remove this process's own marker and nothing else.
  if [ -n "$FLEET_BUSY_MARK" ]; then rm -f "$FLEET_BUSY_MARK"; fi
  FLEET_BUSY_MARK=""
}
fleet_busy_live() {
  # fleet_busy_live <marker> <census-json> — rc 0 when the marker counts: its
  # pid is alive AND still the process that wrote it, OR the probe shows its run
  # id running or undecidable.
  local f="$1" census="$2" pid fp run
  pid=$(sed -n '1p' "$f" 2>/dev/null | tr -d '[:space:]')
  fp=$(sed -n '2p' "$f" 2>/dev/null || true)
  run=$(sed -n '3p' "$f" 2>/dev/null | tr -d '[:space:]')
  if [ -n "$pid" ] && [ -n "$fp" ] && kill -0 "$pid" 2>/dev/null; then
    [ "$(TZ=UTC0 cc_proc_fingerprint "$pid")" = "$fp" ] && return 0
  fi
  [ -n "$run" ] || return 1
  printf '%s' "$census" | jq -e --arg r "$run" \
    'any(.[]; .run_id == $r and (.status == "도는중" or .status == "판정 불가"))' >/dev/null 2>&1
}
fleet_busy_is_repair() {
  # fleet_busy_is_repair <marker> — rc 0 for a repair run's marker: its fourth
  # line is FLEET_REPAIR_KIND. Readers of the first three lines never see it.
  [ "$(sed -n '4p' "$1" 2>/dev/null)" = "$FLEET_REPAIR_KIND" ]
}
fleet_busy_sweep() {
  # fleet_busy_sweep <census-json> — remove the dead markers: a dead or reused
  # pid, and no live row for its run. Called under the claim lock.
  local f
  for f in "$PACE_ROOT/busy"/*; do
    [ -f "$f" ] || continue
    fleet_busy_live "$f" "$1" || rm -f "$f"
  done
}
fleet_busy_repair_live() {
  # fleet_busy_repair_live [<job pid>] — the live repair markers, one path a
  # line; with a pid, only those whose fifth line names that process. Judged on
  # the pid and its fingerprint alone: the marker's owner is the launcher that
  # runs the repair, so it is alive exactly as long as the run.
  local f pid fp
  for f in "$PACE_ROOT/busy"/*; do
    [ -f "$f" ] && fleet_busy_is_repair "$f" || continue
    [ -z "${1:-}" ] || [ "$(sed -n '5p' "$f")" = "$1" ] || continue
    pid=$(sed -n '1p' "$f" 2>/dev/null | tr -d '[:space:]' || true); fp=$(sed -n '2p' "$f" 2>/dev/null || true)
    if [ -n "$pid" ] && [ -n "$fp" ] && kill -0 "$pid" 2>/dev/null \
       && [ "$(TZ=UTC0 cc_proc_fingerprint "$pid")" = "$fp" ]; then
      printf '%s\n' "$f"
    fi
  done
}
fleet_busy_write() {
  # fleet_busy_write <lane> <run-id> [<job pid>] — this process's marker, by
  # temp file and rename so a reader never sees a partial one. With a job pid
  # it is a repair run's marker: `master-repair` on line four and on line five
  # that pid — the claiming job's until the launcher takes over, then the
  # launcher's own. The format is the shared writer's, which the driver uses for
  # its own `_direct` marker too.
  if [ -n "${3:-}" ]; then
    FLEET_PACE_ROOT="$PACE_ROOT" cc_fleet_busy_write_self "$1" "$2" "$FLEET_REPAIR_KIND" "$3" || return 1
  else
    FLEET_PACE_ROOT="$PACE_ROOT" cc_fleet_busy_write_self "$1" "$2" || return 1
  fi
  FLEET_BUSY_MARK="$PACE_ROOT/busy/$1.$$"
}

fleet_label_homes_json() {
  # fleet_label_homes_json <inventory-json> <dirs-json> — [{id, home}] of the
  # label set exactly as fleet_label_ids draws it, whatever the router thinks
  # of each account this tick; home has one trailing `/` stripped for
  # comparison. A wider set would hold a head for an account whose own lane
  # ends before the lock (not-enabled, no-config-dir) and so never takes it.
  local ids
  ids=$(fleet_label_ids "$1" "$2" | jq -R -s -c 'split("\n") | map(select(. != ""))')
  printf '%s' "$1" | jq -c --argjson ids "$ids" '
    [.accounts[] | select(.id as $i | any($ids[]; . == $i))
     | {id, home: (.config_dir | if endswith("/") then .[0:-1] else . end)}]'
}

fleet_start_watch() {
  # fleet_start_watch <config home> <plugin dir> <manifest> <run dir> <ledger> —
  # one snapshot so the run directory exists, then the watcher, then the CI
  # poller, both in the background. The backlog dispatch passes the label's
  # account home and this checkout; a boot-time re-entry passes the run's own
  # `config-dir` and the directory of the run's pinned gate, because the run
  # it re-enters was opened there and not here. ONE FUNCTION, SO ONE WATCHER
  # LAUNCH LINE in this file, which `lint-watch-threshold-pins.sh` holds to one.
  # The optional sixth argument is the re-entry marker for the snapshot, which
  # is a gate call of the re-entry like any other; the watcher and the poller
  # do not carry it. A seventh argument `poller` starts the poller alone: a
  # re-entry whose relay came back because the poller died restarts that one
  # and not a second watcher beside the first. A seventh argument `no-poller`
  # starts everything but the poller: a re-entry whose poller is alive and whose
  # watcher is not restarts the watcher and not a second poller. A seventh
  # argument `master` starts the master observer child alone: a re-entry whose
  # watcher is alive still owes its own process an observer.
  #
  # THE OBSERVER CHILD is `fleet.sh master-watch`, from this copy of the file
  # and not the run's pinned gate directory, on the lane this process starts
  # runs for (FLEET_LANE, `-` for none). It is started once per process — its
  # own claim directory refuses a second — and ends when the resident observer
  # took the run it is given here, or at its first look after this process, the
  # launcher or the re-entering tick, is gone. The process's fingerprint is
  # taken as `cc_holder_is_live` takes it, with no TZ of its own: the child
  # inherits this environment, so both sides read one clock zone.
  local home="$1" pdir="$2" manifest="$3" run_dir="$4" ledger="$5" mark="${6:-}" only="${7:-}"
  if [ "$only" != "poller" ] && [ "$only" != "master" ]; then
    # The three launch values are `fleet_run_record`'s own and empty for every
    # other caller: this snapshot is the call that makes an unattended run's
    # directory, and the gate writes the run's launch record from them.
    CC_RUN_LAUNCH_RUN_ID="${FLEET_LAUNCH_RUN_ID:-}" CC_RUN_LAUNCH_AUTHORIZED_AT="${FLEET_LAUNCH_AT:-}" CC_RUN_LAUNCH_CLASS="${FLEET_LAUNCH_CLASS:-}" \
    CLAUDE_CONFIG_DIR="$home" CC_PIPELINE_REENTRY="$mark" bash "$pdir/gate.sh" snapshot --manifest "$manifest" >/dev/null || true
    mkdir -p "$run_dir"
    bash "$pdir/watch.sh" --run-dir "$run_dir" --ledger "$ledger" --stall 1200 --interval 60 --after-stage 120 --run-open 300 --silence 300 > "$run_dir/watch.log" 2>&1 < /dev/null &
  fi
  if { [ "$only" = "" ] || [ "$only" = "no-poller" ] || [ "$only" = "master" ]; } && [ -n "${FLEET_LANE:-}" ]; then
    bash "$FLEET_DIR/fleet.sh" master-watch "$FLEET_LANE" "$$" "$(cc_proc_fingerprint "$$")" "$run_dir" > "$run_dir/master-watch.log" 2>&1 < /dev/null &
  fi
  # THE POLLER BELONGS ON THIS PATH, NOT ONLY ON THE SUPERVISED ONE. The CI
  # merge refusal it feeds is the only thing standing between a red check and a
  # merged branch, and this timer-driven path is the one with no session and no
  # terminal — the path where nobody would notice the refusal never fired. It
  # writes nothing to the ledger itself; the gate transcribes `checks.observed`
  # on its next act. A run with no poller leaves no `checks` row, and no row
  # reads as "nothing recorded", which the gate passes — so the absence is
  # byte-identical to a green night. Interval is pinned to 60 for the same
  # reason the watcher's is: they are one threshold, not two.
  [ "$only" != "no-poller" ] && [ "$only" != "master" ] || return 0
  bash "$pdir/checks.sh" --run-dir "$run_dir" --ledger "$ledger" --manifest "$manifest" --interval 60 > "$run_dir/checks.log" 2>&1 < /dev/null &
  return 0
}

# ===========================================================================
# BOOT-TIME RE-ENTRY — a run the reboot cut, called again from a dispatch tick
#
# A reboot kills the seat's gate, the shift and the watcher together, and
# nothing that survives it re-issues the seat's `router-shift`: the run waits on
# a person until morning. The dispatch labels run at login and every tick, so
# the first tick after a boot looks for such runs and issues that one call for
# each, as the seat would have. IT DECIDES NOTHING: the reason it issues is read
# off the ledger the gate has just settled, and the shift it starts does the
# routing. One call per run per boot value, and only on the run's own lane — the
# `config-dir` the run recorded — since the session it resumes lives there.
# ===========================================================================

fleet_reentry_dir() { printf '%s/reentry' "$PACE_ROOT"; }

fleet_reentry_lock() {
  # fleet_reentry_lock <lock dir> — take the per-run claim for as long as this
  # re-entry lives: `mkdir`, then an owner line `<pid> <fingerprint>`. TAKEN
  # OVER ONLY FROM A DEAD OWNER, never by age: the claim is held across a call
  # that runs for hours, so an age rule would let the next label's tick steal a
  # live claim. A pid from before the boot is dead by this test, since its
  # recorded start time cannot match the process that holds the pid now.
  local lk="$1" pid fp
  if mkdir "$lk" 2>/dev/null; then
    printf '%s %s\n' "$$" "$(cc_proc_fingerprint "$$")" > "$lk/owner"
    return 0
  fi
  pid=$(sed -n '1s/ .*//p' "$lk/owner" 2>/dev/null || true)
  fp=$(sed -n '1s/^[^ ]* //p' "$lk/owner" 2>/dev/null || true)
  if [ -n "$pid" ] && cc_holder_is_live "$pid" "$fp"; then return 1; fi
  # An owner line not written yet is a claim being taken this instant.
  [ -f "$lk/owner" ] || return 1
  mv "$lk" "$lk.stale.$$" 2>/dev/null || return 1
  rm -rf "$lk.stale.$$"
  mkdir "$lk" 2>/dev/null || return 1
  printf '%s %s\n' "$$" "$(cc_proc_fingerprint "$$")" > "$lk/owner"
}

fleet_reentry_unlock() { rm -rf "$1"; }

fleet_reentry_latest_handoff() {
  # fleet_reentry_latest_handoff <ledger> — the `사유` of the latest `handoff`
  # row, or empty.
  LC_ALL=C awk -F'|' '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `handoff` / {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, "사유=") == 1) r = substr(f, length("사유=") + 1) }
    }
    END { printf "%s", r }
  ' "$1" 2>/dev/null || true
}

fleet_reentry_launches() {
  # fleet_reentry_launches <ledger> — how many `교대 기동` rows the ledger holds.
  grep -c '^- `교대 기동` ' "$1" 2>/dev/null || true
}

fleet_reentry_poller_live() {
  # fleet_reentry_poller_live <run dir> — a bare pid in `checks.pid` that exists
  # and runs `checks.sh` (`fleet_reentry_script_live`). Stricter than the
  # gate's own test (`gate_relay_poller_live`, existence alone): a re-entry that
  # reads a pid the system handed to another process as a live poller starts
  # none, and a run with no poller reads as a green night. While the resident
  # observer holds the run's checks job, `checks.pid` holds the observer's pid,
  # so a process running `observer.py` is the live poller too.
  fleet_reentry_script_live "$1/checks.pid" '(checks\.sh|observer\.py)'
}

fleet_reentry_watcher_live() {
  # fleet_reentry_watcher_live <run dir> — a bare pid in `watch.pid` that exists
  # and runs `watch.sh` (`fleet_reentry_script_live`). The watcher rewrites
  # that file with its own pid on every pass and never removes it, so a
  # finished watcher leaves its pid behind. The pid file of any job the
  # resident observer holds names the observer, so a process running
  # `observer.py` is read as the live watcher too.
  fleet_reentry_script_live "$1/watch.pid" '(watch\.sh|observer\.py)'
}

fleet_reentry_script_live() {
  # fleet_reentry_script_live <pid file> <script name as an ERE> — the pid file holds a
  # bare pid that exists and whose command runs that script: the name as a
  # whole word after `/` or at the start, so `test-watch.sh` is not `watch.sh`.
  # The command test keeps a pid the system handed to another process from
  # reading as the live loop, which would leave the run without it.
  local p
  p=$( { cat "$1" 2>/dev/null || true; } | tr -d '[:space:]')
  case "$p" in ''|*[!0-9]*) return 1 ;; esac
  cc_pid_exists "$p" || return 1
  ps -p "$p" -o command= 2>/dev/null | grep -qE "(^|/)$2( |\$)"
}

fleet_reentry_driven_since() {
  # fleet_reentry_driven_since <run dir> <boot epoch> — succeeds when the seat,
  # a relay or a shift wrote this run's `seat-call`, `relay.live` or
  # `shift.live` at or after the boot. Those three are rewritten on every seat
  # launch, every relay poll and hand-back, and every shift launch, so a run
  # with any of them from this boot was being driven after the boot and the
  # boot did not cut it: it sits in the gap between two seat calls — after a
  # relay hand-back, a shift's return, a limit-shaped `무기록` — which is the
  # seat's to fill. A run born this boot is the plainest case.
  local f mt
  for f in seat-call relay.live shift.live; do
    mt=$(fleet_mtime "$1/$f")
    [ -n "$mt" ] && [ "$mt" -ge "$2" ] && return 0
  done
  return 1
}

fleet_reentry_candidate() {
  # fleet_reentry_candidate <run dir> <boot epoch> — succeeds for a run this
  # boot cut: it ends on `done` and has not, the seat recorded how it calls,
  # neither a shift nor a relay holds it, nothing drove it since the boot, this
  # boot value was not handled for it yet, and it is not waiting on a person's
  # answer to an approval. THE BOOT MUST HAVE CUT IT: without the evidence that
  # its last drive predates the boot, an unhandled boot value alone admits a
  # run this boot started, and the re-entry would then trigger on "every
  # process is dead" on an awake host — the trigger the design turned down as a
  # second decider.
  local rd="$1" boot="$2" ledger
  [ -f "$rd/ends-on-done" ] && [ ! -e "$rd/done" ] || return 1
  [ -s "$rd/config-dir" ] && [ -s "$rd/ledger-path" ] && [ -s "$rd/seat-call" ] || return 1
  if cc_shift_is_live "$rd" || cc_relay_is_live "$rd"; then return 1; fi
  if fleet_reentry_driven_since "$rd" "$boot"; then return 1; fi
  [ "$(sed -n '1p' "$(fleet_reentry_dir)/$(basename "$rd").boot" 2>/dev/null)" != "$boot" ] || return 1
  ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)
  [ -f "$ledger" ] || return 1
  [ "$(fleet_reentry_latest_handoff "$ledger")" != "승인" ]
}

fleet_failover_key() {
  # fleet_failover_key <ledger> — the gap the seat-limit trigger handles: the
  # latest `handoff` row's `기록 시각`, `/`, and the `재개 시각` of the latest
  # `결과=대기` `계정 이전` row after it (`-` with none). A `계정 이전` row's own
  # time is left out: the rows the trigger's chain writes must not move the key,
  # or a seat-lane limit that stands through the whole wait would have the same
  # gap handled again every quiet period.
  LC_ALL=C awk -F'|' '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function fld(k,   i, f) {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, k "=") == 1) return substr(f, length(k) + 2) }
      return ""
    }
    /^- `handoff` / { h = fld("기록 시각"); r = "" }
    /^- `계정 이전` / && index($0, " | 결과=대기 | ") > 0 { r = fld("재개 시각") }
    END { printf "%s/%s", (h == "" ? "-" : h), (r == "" ? "-" : r) }
  ' "$1" 2>/dev/null || true
}

fleet_failover_handoff_cap() {
  # fleet_failover_handoff_cap <ledger> — succeeds when the latest `handoff` is
  # `상한` and no `교대 기동` row follows it: the gap a seat fills with `상한`.
  [ "$(LC_ALL=C awk '
    /^- `handoff` / { w = (index($0, " | 사유=상한 | ") > 0) ? "c" : "x" }
    /^- `교대 기동` / { w = "x" }
    END { printf "%s", w }
  ' "$1" 2>/dev/null || true)" = "c" ]
}

fleet_failover_allowed() {
  # fleet_failover_allowed <run dir> — the run is a failover run, read off its
  # files because this script does not source `run.sh`: the first line of
  # `routing-guard` is `1`, as `run_routed` reads it, and the manifest
  # `seat-call` names carries a `계정 이전 허용` row.
  local rd="$1" rec man
  rec=$( { head -1 "$rd/routing-guard" 2>/dev/null || true; } | tr -d '[:space:]')
  [ "$rec" = "1" ] || return 1
  man=$(sed -n 's/^manifest=//p' "$rd/seat-call" 2>/dev/null | tail -1)
  [ -n "$man" ] && [ -f "$man" ] || return 1
  LC_ALL=C grep -q -E '^- `계정 이전 허용` \| ' "$man" 2>/dev/null
}

fleet_failover_gate_probe() {
  # fleet_failover_gate_probe <run dir> — asks the run's own pinned gate, sourced
  # with `CC_GATE_SOURCE_ONLY=1`, the things the gate judges for this trigger, so
  # the tick and the gate never judge them twice over. Prints `<w>\t<evidence>`:
  # `w` is `1` when `gate_relay_reentry_allowed` holds and `0` otherwise, and the
  # evidence is the judgment's `증거` line (`-` with none). rc 3 when the run is
  # not a failover run or its gate has no `gate_failover_inputs`, rc 2 when the
  # gate could not be asked or its inputs could not be had; neither is a
  # candidate.
  local rd="$1" gate
  gate=$(sed -n 's/^gate=//p' "$rd/seat-call" 2>/dev/null | tail -1)
  [ -n "$gate" ] && [ -f "$gate" ] || return 2
  bash -c '
    CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null >/dev/null 2>&1 || exit 2
    command -v gate_failover_inputs >/dev/null 2>&1 || exit 3
    gate_failover_inputs "$2" || exit 2
    run_failover_allowed 2>/dev/null || exit 3
    if gate_relay_reentry_allowed 2>/dev/null; then w=1; else w=0; fi
    j=$(gate_failover_judge 2>/dev/null) || :
    e=$(gate_failover_field "$j" "증거") || :
    printf "%s\t%s" "$w" "${e:--}"
  ' _ "$gate" "$rd" 2>/dev/null
}

fleet_failover_candidate() {
  # fleet_failover_candidate <run dir> <now> — succeeds, printing the reason the
  # chain issues (`대기` or `상한`), for a run the seat-limit trigger re-calls:
  # a run whose seat lane is at its usage limit, with no seat turn to call its
  # next shift. All seven hold:
  #
  #   1  the manifest carries a `계정 이전 허용` row and the run is routed
  #   2  `ends-on-done` and no `done`; `config-dir`, `ledger-path`, `seat-call`
  #   3  no live shift and no live relay
  #   4  (a) the pinned gate's `gate_relay_reentry_allowed` holds — reason
  #      `대기` — or (b) the latest `handoff` is `상한` with no launch after
  #      it — reason `상한`
  #   5  with a `결과=대기` `계정 이전` row as the latest after the latest
  #      `handoff`, its resume time has passed; without one, the judgment shows
  #      the seat lane's limit
  #   6  no gate call drove the run in the last FLEET_FAILOVER_QUIET_SECONDS
  #      (the three markers `fleet_reentry_driven_since` reads)
  #   7  the `.gap` marker does not hold this gap's key already
  #
  # The cheap file tests run first; 4(a) and 5's evidence ask the gate. A
  # judgment that could not judge (rc 2) still prints its evidence line, and
  # the probe reads that line rather than dying on the status: the launcher
  # takes such a run on the seat lane's path.
  local rd="$1" now="$2" ledger at probe w ev
  [ -f "$rd/ends-on-done" ] && [ ! -e "$rd/done" ] || return 1
  [ -s "$rd/config-dir" ] && [ -s "$rd/ledger-path" ] && [ -s "$rd/seat-call" ] || return 1
  fleet_failover_allowed "$rd" || return 1
  if cc_shift_is_live "$rd" || cc_relay_is_live "$rd"; then return 1; fi
  if fleet_reentry_driven_since "$rd" $((now - FLEET_FAILOVER_QUIET_SECONDS)); then return 1; fi
  ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)
  [ -f "$ledger" ] || return 1
  [ "$(sed -n '1p' "$(fleet_reentry_dir)/$(basename "$rd").gap" 2>/dev/null)" != "$(fleet_failover_key "$ledger")" ] || return 1
  at=$(cc_failover_wait_resume "$ledger")
  if [ -n "$at" ] && [ "$now" -lt "$at" ]; then return 1; fi
  probe=$(fleet_failover_gate_probe "$rd") || return 1
  w=${probe%%"$(printf '\t')"*}
  ev=${probe#*"$(printf '\t')"}
  if [ -z "$at" ] && { [ -z "$ev" ] || [ "$ev" = "-" ]; }; then return 1; fi
  if [ "$w" = "1" ]; then printf '대기'; return 0; fi
  if fleet_failover_handoff_cap "$ledger"; then printf '상한'; return 0; fi
  return 1
}

fleet_reentry_settled_since() {
  # fleet_reentry_settled_since <ledger> <boot epoch> — succeeds when some gate
  # call of this boot settled something the boot cut: a `stage-result` row
  # ending `외부 종료` whose settlement time is after the boot, or the dead-shift
  # `무기록` (exit code `-`) recorded after it. Not only this re-entry's own
  # snapshot: any gate call after the boot settles first, and an earlier
  # re-entry may have died between its settlement and its launch. Read only
  # for a candidate, which nothing drove since the boot, so a row settled after
  # the boot is of a dispatch from before it and not a plain cut of this boot.
  local ts e
  for ts in $(LC_ALL=C awk -F'|' '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      /^- `stage-result` / && index($0, "종단 부류=외부 종료") > 0 {
        if (match($0, /정산 시각 [0-9TZ:-]+/)) print substr($0, RSTART + length("정산 시각 "), RLENGTH - length("정산 시각 "))
      }
      /^- `handoff` / && index($0, " | 사유=무기록 | ") > 0 && index($0, " | 종료 코드=- ") > 0 {
        for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, "기록 시각=") == 1) print substr(f, length("기록 시각=") + 1) }
      }' "$1" 2>/dev/null); do
    e=$(fleet_iso_epoch "$ts")
    [ -n "$e" ] && [ "$e" -gt "$2" ] && return 0
  done
  return 1
}

fleet_reentry_reason_wait() {
  # fleet_reentry_reason_wait <run dir> <ledger> — succeeds in the states the
  # run's own pinned gate takes `대기` in (`gate_relay_reentry_allowed`), asked
  # of that gate.
  #
  # THE GATE'S OWN INPUTS FIRST. `gate_relay_reentry_allowed` reads whether the
  # run is a failover run, and that needs the manifest; with `RUN_DIR` and
  # `LEDGER` alone it would judge a failover run by the horizon. When the
  # inputs can be had they are set the way the seat-limit probe sets them
  # (`gate_failover_inputs`); when they cannot, the ledger the caller read is
  # used and `MANIFEST` stays empty, and the run is judged as one that is not
  # a failover run — a pinned gate without `gate_failover_inputs` has no
  # failover judgment to give.
  bash -c 'CC_GATE_SOURCE_ONLY=1 . "$1" </dev/null
    if ! { command -v gate_failover_inputs >/dev/null 2>&1 && gate_failover_inputs "$2"; }; then
      RUN_DIR="$2"; LEDGER="$3"; MANIFEST=""
    fi
    gate_relay_reentry_allowed' \
    _ "$R_GATE" "$1" "$2" >/dev/null 2>&1
}

fleet_reentry_reason() {
  # fleet_reentry_reason <run dir> <ledger> <boot epoch> — the reason
  # the re-entry issues, read off the settled ledger, or empty for none.
  # `대기` in the states the gate takes it in — the latest handoff `대기` with
  # no launch after it, or a limit-shaped `무기록` whose shift's stream yields a
  # reset within the horizon, and in a failover run the deadline-or-room, moved
  # shift and failover-wait readings of that `무기록` — asked of the run's own
  # pinned gate so the two never disagree. Otherwise `중단`, but only when this boot's
  # settlement added a row: a run a person left at `중단` is not restarted on
  # every boot.
  local rd="$1" ledger="$2" boot="$3"
  if fleet_reentry_reason_wait "$rd" "$ledger"; then
    printf '대기'
  elif fleet_reentry_settled_since "$ledger" "$boot"; then
    printf '중단'
  fi
}

fleet_reentry_snap() {
  # fleet_reentry_snap — a fresh digest from the run's gate, empty on failure.
  ( cd "$R_WT" 2>/dev/null || cd /
    CLAUDE_CONFIG_DIR="$R_HOME" CC_PIPELINE_REENTRY="$R_MARK" \
      bash "$R_GATE" snapshot --manifest "$R_MAN" 2>/dev/null | jq -r '.H // empty' 2>/dev/null ) || true
}

fleet_reentry_act() {
  # fleet_reentry_act <act args...> — one act on the run's gate with a digest
  # taken just before it; exit 4 (the ledger moved under the digest) takes a
  # new one and issues the same call again, three times at most, as the router
  # does. Returns the gate's status.
  local h rc=4 n=0
  while [ "$rc" = "4" ] && [ "$n" -lt 4 ]; do
    n=$((n + 1)); rc=0
    h=$(fleet_reentry_snap)
    ( cd "$R_WT" 2>/dev/null || cd /
      CLAUDE_CONFIG_DIR="$R_HOME" CC_PIPELINE_REENTRY="$R_MARK" \
        bash "$R_GATE" act --manifest "$R_MAN" "$@" --snapshot-digest "$h" ) < /dev/null || rc=$?
  done
  return "$rc"
}

fleet_reentry_run() {
  # fleet_reentry_run <lane> <run dir> <boot epoch> — re-enter one run.
  # Succeeds when it issued the call. IN THIS ORDER, IN ONE TICK: settle, the
  # `재진입` row, the watcher and poller, the call. The row is the base time of
  # a reboot-class delay, so it goes before the call; the watcher goes before
  # the call because the call runs in the foreground for hours, and a relay
  # waiting on CI hands back at once when no poller is alive.
  #
  # fleet_reentry_run <lane> <run dir> <boot epoch> 좌석한도 — the seat-limit
  # trigger (`fleet_failover_candidate`), the same chain with these differences:
  # the `.gap` marker holds the gap's key in place of the `.boot` marker, and
  # is written after the reason is fixed and before the row, never on an early
  # return; the row is `좌석 한도 재호출`, not `재진입`; the reason is `대기` or
  # `상한` only; and a failover wait whose resume time is ahead, read again once
  # the lock is held, returns without a call.
  local lane="$1" rd="$2" boot="$3" trig="${4:-부팅}" id lk mk gk key at reason rc ledger pdir latest hb
  local R_HOME R_GATE R_MAN R_WT R_MARK R_TGT R_CP R_SF
  id=$(basename "$rd")
  mkdir -p "$(fleet_reentry_dir)"
  lk="$(fleet_reentry_dir)/$id.lock"; mk="$(fleet_reentry_dir)/$id.boot"; gk="$(fleet_reentry_dir)/$id.gap"
  fleet_reentry_lock "$lk" || return 1
  if [ "$trig" = "부팅" ] && [ "$(sed -n '1p' "$mk" 2>/dev/null)" = "$boot" ]; then fleet_reentry_unlock "$lk"; return 1; fi
  if [ "$trig" != "부팅" ] && [ -f "$gk" ] \
     && [ "$(sed -n '1p' "$gk" 2>/dev/null)" = "$(fleet_failover_key "$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)")" ]; then
    fleet_reentry_unlock "$lk"; return 1
  fi
  R_HOME=$(sed -n '1p' "$rd/config-dir" 2>/dev/null); R_HOME=${R_HOME%/}
  R_MAN=$(sed -n 's/^manifest=//p' "$rd/seat-call" | tail -1)
  R_TGT=$(sed -n 's/^target=//p' "$rd/seat-call" | tail -1)
  R_GATE=$(sed -n 's/^gate=//p' "$rd/seat-call" | tail -1)
  R_CP=$(sed -n 's/^cutpoint=//p' "$rd/seat-call" | tail -1)
  R_SF=$(sed -n 's/^surface=//p' "$rd/seat-call" | tail -1)
  R_MARK="$id@$boot"
  ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)
  if [ -z "$R_HOME" ] || [ -z "$R_MAN" ] || [ -z "$R_TGT" ] || [ ! -f "$R_GATE" ] || [ -z "$R_CP" ] || [ -z "$R_SF" ]; then
    [ "$trig" != "부팅" ] || printf '%s\n' "$boot" > "$mk"
    fleet_reentry_unlock "$lk"
    fleet_log "재진입 $lane: $id 의 seat-call 이 온전하지 않다 — 이 부팅에는 다시 부르지 않는다"
    return 1
  fi
  R_WT=$(fleet_manifest_field "$R_MAN" origin-worktree)
  pdir=$(dirname "$R_GATE")

  # SETTLE FIRST: every verb but `plan` settles lost dispatches and dead shifts
  # in its preamble, so one snapshot leaves the boot's cuts in the ledger.
  fleet_reentry_snap >/dev/null
  if [ "$trig" = "부팅" ]; then
    reason=$(fleet_reentry_reason "$rd" "$ledger" "$boot")
    if [ -z "$reason" ]; then
      printf '%s\n' "$boot" > "$mk"
      fleet_reentry_unlock "$lk"
      fleet_log "재진입 $lane: $id — 이 부팅이 끊은 것이 없다, 사람을 기다린다"
      return 1
    fi
    fleet_reentry_act --kind reentry --target "$R_TGT" --cutpoint "$R_CP" --surface 읽기 \
      -- "사유=$reason" "레이블=$lane" > /dev/null 2>&1 \
      || fleet_log "재진입 $lane: $id 의 재진입 행을 쓰지 못했다 — 호출은 그대로 낸다"
  else
    # THE WAIT IS READ AGAIN UNDER THE LOCK. Another label's chain may have
    # written a `결과=대기` row between this tick's candidate reading and the
    # lock; that row's key differs from the marker, so the comparison above lets
    # it through, and without this reading a call would go out before its resume
    # time and the marker would move to the new key.
    at=$(cc_failover_wait_resume "$ledger")
    if [ -n "$at" ] && [ "$(fleet_now)" -lt "$at" ]; then
      fleet_reentry_unlock "$lk"
      fleet_log "좌석 한도 $lane: $id — 계정 이전 대기의 재개 시각 전이다, 다시 부르지 않는다"
      return 1
    fi
    # THE REASON IS READ AGAIN ON THE SETTLED LEDGER, as the seat would issue
    # it: `대기` in the gate's waiting states, `상한` after a cap handoff
    # with no launch. Nothing else is this trigger's to issue, so an empty
    # reason returns before the marker and the row.
    reason=""
    if fleet_reentry_reason_wait "$rd" "$ledger"; then reason=대기
    elif fleet_failover_handoff_cap "$ledger"; then reason=상한
    fi
    if [ -z "$reason" ]; then
      fleet_reentry_unlock "$lk"
      fleet_log "좌석 한도 $lane: $id — 정산 뒤 낼 사유가 없다, 이 공백은 다루지 않는다"
      return 1
    fi
    key=$(fleet_failover_key "$ledger")
    printf '%s\n' "$key" > "$gk"
    fleet_reentry_act --kind seat-limit-recall --target "$R_TGT" --cutpoint "$R_CP" --surface 읽기 \
      -- "사유=$reason" "레이블=$lane" "열쇠=$key" > /dev/null 2>&1 \
      || fleet_log "좌석 한도 $lane: $id 의 좌석 한도 재호출 행을 쓰지 못했다 — 호출은 그대로 낸다"
  fi
  fleet_reentry_watchers "$pdir" "$rd" "$ledger"
  fleet_log "재진입 $lane: $id — 계기 $trig · 사유 $reason 로 교대를 부른다 (레인 $R_HOME)"
  rc=0
  fleet_shift_chain "$lane" "$rd" "$ledger" "$pdir" "$reason" || rc=$?
  hb=$(fleet_reentry_latest_handoff "$ledger")
  [ "$trig" != "부팅" ] || printf '%s\n' "$boot" > "$mk"
  fleet_reentry_unlock "$lk"
  fleet_log "재진입 $lane: $id 종료 — 계기 $trig · 마지막 rc=$rc, 최신 handoff ${hb:--}"
  return 0
}

fleet_reentry_watchers() {
  # fleet_reentry_watchers <plugin dir> <run dir> <ledger> — the watcher, the
  # poller and the master observer child of a run this process is about to call
  # shifts for, on the caller's R_HOME, R_MAN, R_WT and R_MARK.
  #
  # ONLY WHAT IS NOT ALIVE IS STARTED. Neither `watch.sh` nor `checks.sh`
  # refuses a second copy of itself, and the seat-limit trigger comes back at
  # every resume time and every grace of a failover wait, so starting both on
  # every call would stack one watcher and one poller per call until they idle
  # out. Liveness is the pid file's pid running that script, so a pid the
  # system reused after a boot reads as dead and both still start. The master
  # observer child is this process's, not the run's, so it is started whatever
  # the run's watcher and poller are — its own claim refuses a second.
  local pdir="$1" rd="$2" ledger="$3"
  if ! fleet_reentry_watcher_live "$rd"; then
    if fleet_reentry_poller_live "$rd"; then
      ( cd "$R_WT" 2>/dev/null || cd /; fleet_start_watch "$R_HOME" "$pdir" "$R_MAN" "$rd" "$ledger" "$R_MARK" no-poller )
    else
      ( cd "$R_WT" 2>/dev/null || cd /; fleet_start_watch "$R_HOME" "$pdir" "$R_MAN" "$rd" "$ledger" "$R_MARK" )
    fi
  else
    ( cd "$R_WT" 2>/dev/null || cd /; fleet_start_watch "$R_HOME" "$pdir" "$R_MAN" "$rd" "$ledger" "$R_MARK" master )
    if ! fleet_reentry_poller_live "$rd"; then
      ( cd "$R_WT" 2>/dev/null || cd /; fleet_start_watch "$R_HOME" "$pdir" "$R_MAN" "$rd" "$ledger" "$R_MARK" poller )
    fi
  fi
}

fleet_shift_chain() {
  # fleet_shift_chain <lane> <run dir> <ledger> <plugin dir> <first reason> —
  # the run's `router-shift` calls, issued as the seat would, until the chain
  # ends. The caller sets R_HOME, R_GATE, R_MAN, R_WT, R_MARK, R_TGT, R_CP and
  # R_SF (`fleet_reentry_act` reads them) and has started the watcher and the
  # poller. Returns the last call's status. A boot-time re-entry, a seat-limit
  # recall and a run the launcher starts from the queue all go through here.
  #
  # THE CALL, IN THE FOREGROUND: the label template does not abandon its
  # process group, so a re-entry's background call would die with the job, and
  # the launcher holds the run's lock for as long as the chain runs. Issued again
  # as the seat would: `대기` on a hand-back or a limit-shaped `무기록`, `상한`
  # when the shift came back on its cap. Anything else ends the chain and
  # leaves the run to the ledger and the watcher.
  #
  # BOUNDED, BECAUSE A HAND-BACK WRITES NO ROW. The ledger stays in the `대기`
  # state across a hand-back, so the re-issue test stays true whatever came
  # back, and each call still appends its act rows. A relay that holds hands
  # back after its hold; one that comes back sooner with no shift launched met
  # a return condition that will stand on the next call too — the poller of a
  # CI wait is dead, or the gate keeps failing. The first quick return restarts
  # a dead poller and waits one quick period before the next call; a second in
  # a row ends the chain. FLEET_REENTRY_CALLS_MAX caps the calls that launched
  # no shift, above the calls a reset at the far end of the horizon needs. A
  # call that launched one worked, so it is not counted: a `상한` chain runs as
  # long as the night does, and ends on the floor's approval, a quick return
  # or `done`.
  local lane="$1" rd="$2" ledger="$3" pdir="$4" reason="$5" id rc=0 latest
  local calls=0 quick=0 t0 launches after pause
  id=$(basename "$rd")
  pause=$FLEET_REENTRY_QUICK_SECONDS
  case "${FLEET_REENTRY_PAUSE_TEST_SECONDS:-}" in
    ''|*[!0-9]*) : ;;
    *) [ "$FLEET_REENTRY_PAUSE_TEST_SECONDS" -lt "$pause" ] && pause=$FLEET_REENTRY_PAUSE_TEST_SECONDS ;;
  esac
  while :; do
    rc=0
    t0=$(date -u +%s); launches=$(fleet_reentry_launches "$ledger")
    fleet_reentry_act --kind router-shift --target "$R_TGT" --cutpoint "$R_CP" --surface "$R_SF" \
      -- "$reason" -p "/cc-cmds:autopilot-router-shift $R_MAN" || rc=$?
    after=$(fleet_reentry_launches "$ledger")
    [ "$after" != "$launches" ] || calls=$((calls + 1))
    # 3: another launcher holds the run, or a rule refused. 4: still stale
    # after three fresh digests. 5: an approval for a person.
    case "$rc" in 3|4|5) break ;; esac
    [ ! -e "$rd/done" ] || break
    # A FAILOVER WAIT WITH ITS RESUME TIME AHEAD ENDS THE CHAIN, on either
    # trigger. The tick resumes it once that time has passed; issuing `대기`
    # again here on every call would only stack rows.
    if cc_failover_waiting_now "$ledger"; then
      fleet_log "재진입 $lane: $id — 계정 이전 대기의 재개 시각 전이라 사슬을 멈춘다"
      break
    fi
    if [ "$calls" -ge "$FLEET_REENTRY_CALLS_MAX" ]; then
      fleet_log "재진입 $lane: $id — 교대를 띄우지 않은 호출이 ${calls}번에 이르러 사슬을 멈춘다"
      break
    fi
    if fleet_reentry_reason_wait "$rd" "$ledger"; then
      if [ $(( $(date -u +%s) - t0 )) -lt "$FLEET_REENTRY_QUICK_SECONDS" ] \
        && [ "$after" = "$launches" ]; then
        quick=$((quick + 1))
        if [ "$quick" -ge 2 ]; then
          fleet_log "재진입 $lane: $id — 교대 없이 곧바로 돌아온 대기가 두 번 이어져 사슬을 멈춘다"
          break
        fi
        if ! fleet_reentry_poller_live "$rd"; then
          ( cd "$R_WT" 2>/dev/null || cd /; fleet_start_watch "$R_HOME" "$pdir" "$R_MAN" "$rd" "$ledger" "$R_MARK" poller )
        fi
        sleep "$pause"
      else
        quick=0
      fi
      reason=대기; continue
    fi
    quick=0
    latest=$(fleet_reentry_latest_handoff "$ledger")
    if [ "$rc" = "0" ] && [ "$latest" = "상한" ]; then reason=상한; continue; fi
    break
  done
  return "$rc"
}

fleet_reentry_tick() {
  # fleet_reentry_tick <lane> — re-enter every run this boot cut on this
  # label's account. Succeeds when at least one call was issued, and the tick
  # then dispatches no backlog head. No boot reading — a host whose kernel
  # gives none — is no re-entry.
  #
  # A RUN ON ANOTHER LABEL'S ACCOUNT IS THAT LABEL'S. The chain holds the tick
  # for hours, so a label that took it would dispatch nothing on its own idle
  # account all that time, while the run's own label is held off its backlog
  # by the run's lane occupancy anyway. A run whose account no label holds —
  # the interactive lane — has no label of its own, and any label takes it.
  #
  # A RUN THIS BOOT DID NOT CUT is offered to the seat-limit trigger instead
  # (`fleet_failover_candidate`), under the same label rule: its seat lane is
  # at its usage limit and no seat turn calls its next shift.
  local lane="$1" boot rd ran=1 inv home homes rh trig now
  boot=$(boot_epoch 2>/dev/null || true)
  case "$boot" in ''|0|*[!0-9]*) return 1 ;; esac
  inv=$(fleet_inventory_json)
  home=$(printf '%s' "$inv" | jq -r --arg i "$lane" '.accounts[] | select(.id == $i) | .config_dir')
  home=${home%/}
  homes=$(fleet_label_homes_json "$inv" "$(fleet_dirs_json "$inv")")
  for rd in "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run"/*; do
    [ -d "$rd" ] || continue
    if fleet_reentry_candidate "$rd" "$boot"; then
      trig=부팅
    else
      now=$(fleet_now)
      fleet_failover_candidate "$rd" "$now" >/dev/null || continue
      trig=좌석한도
    fi
    rh=$(sed -n '1p' "$rd/config-dir" 2>/dev/null); rh=${rh%/}
    if [ "$rh" != "$home" ] \
      && printf '%s' "$homes" | jq -e --arg d "$rh" 'any(.[]; .home == $d)' >/dev/null 2>&1; then
      continue
    fi
    if fleet_reentry_run "$lane" "$rd" "$boot" "$trig"; then ran=0; fi
  done
  return "$ran"
}

# ===========================================================================
# FOLLOW-UP JUDGMENTS — the host's half of `successor.sh`
#
# A run that ended with a `재킥오프` consent row is judged for a follow-up run
# by the seat that ended it, or here when there is no seat. `successor.sh` is
# the only writer of the judgment records; this file reads them and calls it.
# Three places in the dispatch tick:
#
#   (1d) `successor.sh scan` every tick, before eligibility. It calls no model:
#        it records what the re-kickoff rules settle and leaves `세션 판단` for
#        a headless session. Every run is scanned, whichever account it ran on.
#   (1e) a follow-up a seat started and that already ended is marked as started,
#        on any label and before eligibility. It calls no model and starts
#        nothing.
#   (2c) on an eligible label with no repair record to take, before the
#        backlog lock of (3): one headless judgment session, then one
#        follow-up run the host opened, or one whose start left no `교대 기동`
#        row, through the admission every new run passes. Refused, it becomes a
#        queue record. A tick that did any of these starts no backlog head.
#
# For a session and a start, a record is a label's under the boot-time re-entry
# rule: the source run's `config-dir` names that label's account, or no label's.
# `successor.off` under the pace root turns all three places off.
# ===========================================================================

fleet_successor_off() { [ -e "$PACE_ROOT/successor.off" ]; }

fleet_successor_cmd() {
  # fleet_successor_cmd <cwd> <args…> — `successor.sh` from that directory,
  # with no pipeline variable (the helper refuses to judge from inside a run)
  # and no session id: the host is no session, and a claim it takes is alive
  # by its pid.
  local cwd="$1" v
  shift
  ( cd "$cwd" 2>/dev/null || exit 4
    unset CLAUDE_CODE_SESSION_ID
    for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
    bash "$FLEET_DIR/successor.sh" "$@" ) < /dev/null
}

fleet_successor_scan() {
  # fleet_successor_scan <lane> — (1d). The helper reads the switch itself and
  # logs one line when it is there. Run from the home directory, never `/`; the
  # helper moves to each source's base for the calls that need it. No account is
  # passed: a scan calls no model, and two labels on one run meet at its claim.
  fleet_successor_cmd "${HOME:-/tmp}" scan >> "$PACE_ROOT/successor-scan.log" 2>&1 \
    || fleet_log "dispatch $1: successor.sh scan 이 실패했다 (rc=$?)"
}

fleet_successor_mine() {
  # fleet_successor_mine <source id> <home> <homes json> — rc 0 when the source
  # run's account is this label's or no label's.
  local rh
  rh=$(sed -n '1p' "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$1/config-dir" 2>/dev/null || true)
  rh=${rh%/}
  [ "$rh" = "$2" ] && return 0
  ! printf '%s' "$3" | jq -e --arg d "$rh" 'any(.[]; .home == $d)' >/dev/null 2>&1
}

fleet_successor_opener_gone() {
  # fleet_successor_opener_gone <session id> — rc 0 when the session that
  # opened a follow-up has no live status snapshot, by the helper's own rule.
  # A spool that cannot be read is not "gone": that seat may still start it.
  local rc=0
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" && sc_session_live "$1" ) >/dev/null 2>&1 || rc=$?
  [ "$rc" = "1" ]
}

fleet_successor_session_due() {
  # fleet_successor_session_due <source id> <attempts> — rc 0 when a headless
  # session may run on a `세션 판단` record now: its attempts are below the
  # helper's cap of two, nobody holds a live claim on it (a seat, a person, or
  # another label's session is judging it), and its run has no seat — the host
  # moves such a wait only when no seat is there, so a session beside a live or
  # unknown seat could only give the claim back. Read by the helper's own rules.
  # The helper's launch file caps it too: a session whose child gave the claim
  # back with the record unsettled counts no attempt, and without this a source
  # would start one session every tick.
  local n=0
  case "$2" in ''|*[!0-9]*) ;; *) [ "$2" -lt 2 ] || return 1 ;; esac
  [ ! -f "$PACE_ROOT/successor/$1/session.launches" ] \
    || n=$(awk 'END { print NR }' "$PACE_ROOT/successor/$1/session.launches" 2>/dev/null || echo 0)
  [ "${n:-0}" -lt 2 ] || return 1
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" || exit 2
    sc_claim_held "$SC_ROOT/$1" && exit 1
    [ "$(sc_seat_state "$SC_RUN_ROOT/$1")" = "없음" ] ) >/dev/null 2>&1
}

fleet_successor_current() {
  # fleet_successor_current <source id> <follow-up id> — rc 0 when no larger
  # commit marker replaced the follow-up the record names, by the helper's own
  # rule. A person's re-kickoff makes the next marker before the record names
  # the new follow-up, and from that marker on the old one is not started.
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" && sc_current_successor "$SC_ROOT/$1" "$2" ) >/dev/null 2>&1
}

fleet_successor_unopened() {
  # fleet_successor_unopened <source id> — rc 0 when nobody opened a follow-up
  # through the source's record: no commit marker, and no follow-up named. A
  # re-kickoff that takes over a source which had not ended leaves neither. The
  # record itself may be there: that re-kickoff closes the source, and the host
  # scan then judges it like any ended run. A record that cannot be read, or of
  # another schema, does not show that nobody opened one.
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" || exit 1
    sc_schema_ok "$1" && [ "$(sc_max_n "$SC_ROOT/$1" commit)" = 0 ] \
      && [ -z "$(sc_rec_get "$1" 후속)" ] ) >/dev/null 2>&1
}

fleet_successor_launches() {
  # fleet_successor_launches <source id> <follow-up id> — how many times the
  # host started that follow-up of the source, by the helper's own count.
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" && sc_start_count "$1" "$2" ) 2>/dev/null || true
}

fleet_successor_stands() {
  # fleet_successor_stands <base> <follow-up id> — rc 0 when a follow-up
  # recorded as started is not to be started again now: its ledger shows a
  # launched shift, or its first shift stopped on an account-failover wait whose
  # resume time is ahead — a start before that time would be spent on the same
  # wait. A helper that cannot be read is taken as such a follow-up too.
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" || exit 0
    sc_successor_started "$1" "$2" || cc_failover_waiting_now "$(sc_followup_ledger "$1" "$2")" ) >/dev/null 2>&1
}

fleet_successor_startable() {
  # fleet_successor_startable <source id> <follow-up id> <기동> <base> — rc 0
  # when the host may still start that follow-up: no newer commit marker
  # replaced it, fewer than two starts of it are recorded, and it waits for its
  # start or was recorded as started with no `교대 기동` row to show for it (the
  # first shift was refused, or a reboot fell between the record and the shift),
  # has not ended and is in no account-failover wait. A FOLLOW-UP WITH AN OPEN
  # QUEUE RECORD IS THE QUEUE'S: waiting, started or parked there, it is not
  # started from here beside it.
  fleet_successor_startable_core "$@" && [ -z "$(fleet_backlog_v2_of "$2")" ]
}

fleet_successor_startable_core() {
  # The same without the queue's records: what the source's record and the
  # follow-up's own files say. One recorded as started that ended is told first
  # and without a process: its record stays for good, and every tick meets it
  # again. One still waiting is not asked whether it ended: a run a seat started
  # and that ended has its record moved to `예` by fleet_successor_settle.
  local n
  case "$3" in
    대기) ;;
    예) ! fleet_successor_ended "$1" "$2" || return 1 ;;
    *) return 1 ;;
  esac
  fleet_successor_current "$1" "$2" || return 1
  n=$(fleet_successor_launches "$1" "$2")
  [ "${n:-0}" -lt 2 ] || return 1
  [ "$3" = "대기" ] || ! fleet_successor_stands "$4" "$2"
}

fleet_successor_ended() {
  # fleet_successor_ended <source id> <follow-up id> — rc 0 when that follow-up
  # ended: its run directory has `done`, or the directory was reclaimed after
  # this host saw `done` there. The directory goes some weeks after the run and
  # the source's record stays, so what was seen is kept beside the record, in
  # `ended`. A directory that is merely missing proves no end. No process is
  # started.
  local rd="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$2" mark="$PACE_ROOT/successor/$1/ended" was=""
  { IFS= read -r was < "$mark"; } 2>/dev/null || true
  if [ -e "$rd/done" ]; then
    [ "$was" = "$2" ] || { printf '%s\n' "$2" > "$mark"; } 2>/dev/null || true
    return 0
  fi
  [ ! -d "$rd" ] && [ "$was" = "$2" ]
}

fleet_successor_held() {
  # fleet_successor_held <source id> — rc 0 when somebody holds a live claim on
  # it, by the helper's own rule.
  ( SUCCESSOR_SOURCE_ONLY=1 . "$FLEET_DIR/successor.sh" && sc_claim_held "$SC_ROOT/$1" ) >/dev/null 2>&1
}

fleet_successor_rows() {
  # fleet_successor_rows <session|start|any> — the source id and the fields
  # fleet_successor_due judges, one line a record that waits for a headless
  # session (`대기 중`, `세션 판단`), names a follow-up it opened (`열었음`), or
  # either. ONE `jq` READS EVERY RECORD: a host keeps one per ended run for
  # good, and a process each would make a tick dearer with every run. The shell
  # reads the files and hands each over as one line, so a record that cannot be
  # parsed is passed over alone. Fails when `jq` itself fails: the records were
  # not read then, which is not the same as no record waiting.
  # The separator is not white space: `read` folds a run of tabs into one, and
  # an empty field would shift every field after it.
  local f src body
  for f in "$PACE_ROOT/successor"/*/record.json; do
    [ -f "$f" ] || continue
    src=${f%/record.json}; src=${src##*/}
    body=""
    { IFS= read -r -d '' body < "$f"; } 2>/dev/null || true
    printf '%s\t%s\n' "$src" "${body//$'\n'/ }"
  done | jq -rR --arg want "$1" '
    (index("\t") as $i | .[:$i] as $src
    | .[$i + 1:] | fromjson | objects
    | (.["상태"] // "") as $st
    | select(($want != "start" and $st == "대기 중" and .["대기 종류"] == "세션 판단")
             or ($want != "session" and $st == "열었음"))
    | [$src, $st, .["처음 시각"] // "", .["기동"] // "", .["담당"] // "", .["세션"] // "",
       (.["시도"] // 0 | tostring), .["후속"] // "", .["베이스"] // ""] | join("\u001f"))?' 2>/dev/null
}

fleet_successor_due() {
  # fleet_successor_due <session|start|any> — `<처음 시각>\t<source id>`, one a
  # line, of the records of any account that wait for a headless session (`세션
  # 판단`, due by fleet_successor_session_due), or for their follow-up to start
  # (`열었음`, fleet_successor_startable, opened by the host or by a session that
  # is gone, and claimed by nobody), or for either. Fails when the records could
  # not be read.
  local rows src st first up who sess tries succ base
  rows=$(fleet_successor_rows "$1") || return 1
  while IFS=$'\037' read -r src st first up who sess tries succ base; do
    case "$st" in
      "대기 중")
        fleet_successor_session_due "$src" "$tries" || continue ;;
      "열었음")
        fleet_successor_startable "$src" "$succ" "$up" "$base" || continue
        [ "$who" = "호스트" ] || fleet_successor_opener_gone "$sess" || continue
        ! fleet_successor_held "$src" || continue ;;
      *) continue ;;
    esac
    printf '%s\t%s\n' "$first" "$src"
  done <<EOF
$rows
EOF
}

fleet_successor_pick() {
  # fleet_successor_pick <session|start> <home> <homes json> — the source ids of
  # fleet_successor_due that are this label's, one a line and the earliest
  # `처음 시각` first.
  local src
  { fleet_successor_due "$1" || true; } | sort | cut -f2 | while IFS= read -r src; do
    fleet_successor_mine "$src" "$2" "$3" || continue
    printf '%s\n' "$src"
  done
}

fleet_successor_target_row() {
  # fleet_successor_target_row <manifest> — the alias and the cut point of the
  # manifest's home target (`홈=예`), else of its first target, tab-separated.
  awk '
    /^- `target` \|/ {
      a = ""; c = ""; h = 0
      n = split($0, p, / \| /)
      for (i = 2; i <= n; i++) {
        if (p[i] ~ /^별칭=/) a = substr(p[i], 8)
        if (p[i] ~ /^절단점=/) c = substr(p[i], 11)
        if (p[i] == "홈=예") h = 1
      }
      if (first == "") first = a "\t" c
      if (h && home == "") home = a "\t" c
    }
    END { if (home != "") print home; else if (first != "") print first }' "$1" 2>/dev/null
}

fleet_successor_start() {
  # fleet_successor_start <lane> <home> <source id> — judge the follow-up run the
  # source's record names and start it, or put it in the queue. IT PASSES THE
  # SAME ADMISSION AS EVERY NEW RUN. Refused, it becomes a pending v2 record of
  # origin `후속`, and the queue starts it from then on. Admitted, under the
  # backlog lock and in this order:
  #
  #   1. `successor.sh started`. Nothing starts when it fails (a seat or a
  #      person holds the claim, the record no longer names this follow-up as
  #      waiting, a newer commit marker replaced it, or the environment failed);
  #   2. one line in the source's `start.launches`;
  #   3. a `dispatched` v2 record and the admission row;
  #
  # and then the launcher, which starts the run the way a seat does, through the
  # `router-shift` chain and not `run.sh`: a manifest with an adoption row is
  # refused by the driver unless it is a routing run, and one start path is kept
  # for both kinds. Once the run directory has its `seat-call`, a reboot is the
  # boot-time re-entry's to resume.
  #
  # A RECORD ALREADY AT `기동=예` WITH NO `교대 기동` ROW is started again
  # without step 1: what `started` refuses on — a live claim, a newer commit
  # marker — is read again here instead. The follow-up's lines in
  # `start.launches` stop that at two.
  #
  # A MANIFEST WHOSE `origin-worktree` IS GONE starts nothing: the run has no
  # worktree to work in, and its ledger stub would remake that path.
  #
  # A RUN DIRECTORY THAT ALREADY HAS `seat-call` AND NO `host-started`, while
  # the record still waits, is a run a seat already started, and only step 1
  # remains.
  #
  # ONE STARTER AT A TIME PER FOLLOW-UP. A source whose account is no label's
  # is picked by every label, so the whole start runs under the follow-up run's
  # re-entry lock — the one a boot re-entry of that run takes — which the
  # launcher takes over and holds to the end of the chain. The record is read
  # again under it: a starter that comes second finds the follow-up started (or
  # replaced by a person's re-kickoff) and writes nothing.
  # Succeeds when the launcher was started, the follow-up was queued or the
  # record was moved to `기동=예`; 1 when nothing was done.
  local lane="$1" home="$2" src="$3" rec succ lk rc=0
  rec="$PACE_ROOT/successor/$src/record.json"
  succ=$(jq -r '.["후속"] // empty' "$rec" 2>/dev/null || true)
  if [ -z "$succ" ]; then
    fleet_log "후속 $lane: $src 의 기록에 후속이 없다 — 기동하지 않는다"
    return 1
  fi
  mkdir -p "$(fleet_reentry_dir)"
  lk="$(fleet_reentry_dir)/$succ.lock"
  if ! fleet_reentry_lock "$lk"; then
    fleet_log "후속 $lane: $succ 는 다른 기동이나 재진입이 쥐고 있다 — 기동하지 않는다"
    return 1
  fi
  FLEET_LAUNCH_PASSED=""
  fleet_successor_start_locked "$lane" "$home" "$src" "$succ" "$lk" || rc=$?
  # A lock passed to a launcher is no longer this process's to release.
  [ -n "$FLEET_LAUNCH_PASSED" ] || fleet_reentry_unlock "$lk"
  return "$rc"
}

fleet_successor_settle() {
  # fleet_successor_settle <lane> — (1e). Mark as started every follow-up a seat
  # started and that ended while its record still waits: the run directory has
  # `seat-call` and `done` and no `host-started`. Until then the record reads as
  # a start to make on every label, and once the run directory is reclaimed
  # nothing shows that it ran. IT ASKS NEITHER WHOSE ACCOUNT THE SOURCE RAN ON
  # NOR WHETHER THIS LABEL IS ELIGIBLE: no model is called and no run started,
  # and the label that owns the source may never be eligible. A follow-up with an
  # open queue record is the queue's. The mark is made under the follow-up run's
  # re-entry lock, as every start is, and `successor.sh started` reads the
  # record again under the claim. It runs from the home directory: the mark needs
  # nothing of the source's base, which may be gone. rc 0 when a record was moved.
  local lane="$1" rows src st first up who sess tries succ base rd lk rc did=1
  ! fleet_successor_off || return 1
  rows=$(fleet_successor_rows start) || return 1
  while IFS=$'\037' read -r src st first up who sess tries succ base; do
    [ "$up" = "대기" ] && [ -n "$succ" ] || continue
    rd="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$succ"
    [ -e "$rd/done" ] && [ -f "$rd/seat-call" ] && [ ! -e "$rd/host-started" ] || continue
    fleet_successor_current "$src" "$succ" || continue
    [ -z "$(fleet_backlog_v2_of "$succ")" ] || continue
    mkdir -p "$(fleet_reentry_dir)"
    lk="$(fleet_reentry_dir)/$succ.lock"
    fleet_reentry_lock "$lk" || continue
    rc=0
    fleet_successor_cmd "${HOME:-/tmp}" started --source "$src" --successor "$succ" --actor 호스트 >/dev/null 2>&1 || rc=$?
    fleet_reentry_unlock "$lk"
    fleet_log "후속 $lane: $src 의 후속 $succ 는 좌석이 기동해 이미 끝났다 — 기동 표시만 한다 (rc=$rc)"
    [ "$rc" != 0 ] || did=0
  done <<EOF
$rows
EOF
  return "$did"
}

fleet_successor_undo() {
  # fleet_successor_undo — drop what a start that launched no shift made
  # (S_FRESH, S_LP and S_STUB of fleet_launch_router), whatever the record's
  # origin. A stub that took a row since is a ledger somebody writes to, and
  # stays.
  [ "$S_FRESH" != 1 ] || rm -f "$S_RD/host-started" "$S_RD/ends-on-done" "$S_RD/seat-call" "$S_RD/seat-session"
  [ -z "$S_LP" ] || rm -f "$S_LP"
  if [ -n "$S_STUB" ] && ! grep -q '^- `' "$S_STUB" 2>/dev/null; then rm -f "$S_STUB"; fi
}

fleet_successor_start_locked() {
  # fleet_successor_start_locked <lane> <home> <source id> <follow-up id>
  # <lock dir> — the body of fleet_successor_start, run under that lock.
  local lane="$1" home="$2" src="$3" succ="$4" lk="$5" rec base man rd wt up own ahead kind line new rc=0
  rec="$PACE_ROOT/successor/$src/record.json"
  base=$(jq -r '.["베이스"] // empty' "$rec" 2>/dev/null || true)
  if [ -z "$base" ]; then
    fleet_log "후속 $lane: $src 의 기록에 베이스가 없다 — 기동하지 않는다"
    return 1
  fi
  up=$(jq -r '.["기동"] // empty' "$rec" 2>/dev/null || true)
  if [ "$(jq -r '[.["상태"] // "", .["후속"] // ""] | join("/")' "$rec" 2>/dev/null || true)" != "열었음/$succ" ] \
    || ! fleet_successor_startable "$src" "$succ" "$up" "$base"; then
    fleet_log "후속 $lane: $src 의 기록이 더는 기동할 후속 $succ 를 가리키지 않는다 — 기동하지 않는다"
    return 1
  fi
  man="$base/docs/pipeline-run/$succ.plan.md"
  if [ ! -r "$man" ]; then
    fleet_log "후속 $lane: $src 의 후속 $succ 매니페스트가 없다 — 기동하지 않는다"
    return 1
  fi
  rd="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$succ"
  if [ "$up" = "대기" ] && [ -f "$rd/seat-call" ] && [ ! -e "$rd/host-started" ]; then
    fleet_successor_cmd "$base" started --source "$src" --successor "$succ" --actor 호스트 >/dev/null 2>&1 || rc=$?
    fleet_log "후속 $lane: $src 의 후속 $succ 는 좌석이 이미 기동했다 — 기동 표시만 한다 (rc=$rc)"
    if [ "$rc" = "0" ]; then return 0; fi
    return 1
  fi
  wt=$(fleet_manifest_field "$man" origin-worktree)
  if [ -n "$wt" ] && [ ! -d "$wt" ]; then
    fleet_log "후속 $lane: $succ 매니페스트의 origin-worktree 가 없다 — 기동하지 않는다"
    return 1
  fi
  FQ_ORIGIN=후속; FQ_ID="$succ"; FQ_MANIFEST="$man"; FQ_HOME="${home%/}"; FQ_SOURCE="$src"; FQ_SBASE="$base"; FQ_SEAT=""
  cc__launch_class_into FQ_CLASS "$man"
  # The moment the kickoff wrote the manifest, and with it the deadline: only
  # the wait after it moves the run's deadline.
  FQ_AUTH=$(sed -n 's/^- \([^ ]*\) | 단계=매니페스트 기록.*/\1/p' "$base/docs/pipeline-run/$succ.kickoff.md" 2>/dev/null | tail -1 || true)
  [ -z "$FQ_AUTH" ] || [ -n "$(fleet_iso_epoch "$FQ_AUTH")" ] || FQ_AUTH=""
  cc__manifest_deadline_into FQ_DEADLINE "$man"
  case "$FQ_DEADLINE" in ''|'(없음)') FQ_DEADLINE=없음 ;; esac
  FQ_DOC=$(sed -n 's/^\*\*설계 문서 전체 sha256\*\*: *//p' "$man" | sed -n '1p')
  FQ_BASE=$( { cd "${wt:-$base}" 2>/dev/null && git rev-parse HEAD 2>/dev/null; } || true)
  fleet_admit_signals
  fleet_admit_context
  if ! fleet_backlog_lock; then
    fleet_log "후속 $lane: backlog.lock 을 잡지 못했다 — $succ 를 기동하지 않는다"
    return 1
  fi
  own=$(fleet_backlog_v2_of "$succ")
  if [ -n "$own" ] && [ "$(printf '%s' "$own" | jq -r '.status')" != pending ]; then
    fleet_backlog_unlock
    fleet_log "후속 $lane: $succ 의 대기열 기록이 이미 있다 — 기동하지 않는다"
    return 1
  fi
  fleet_admit_measure "$succ"
  fleet_admit_kind_into kind 후속
  fleet_admit_decide 후속 "$kind"
  if [ "$FA_VERDICT" = "대기" ]; then
    ahead=$(fleet_backlog_ahead "$FQ_CLASS" "$FA_NOW" "$succ")
    if [ -z "$own" ]; then
      { new=$(fleet_admit_record) && fleet_backlog_append "$new"; } || rc=1
    fi
    [ "$rc" != 0 ] || fleet_admit_row 대기 "$succ" "$FQ_CLASS" 후속 "$FA_REASON" || fleet_log "후속 $lane: $succ 의 판정 행을 쓰지 못했다"
    fleet_backlog_unlock
    if [ "$rc" != 0 ]; then fleet_log "후속 $lane: $succ 의 대기열 기록을 쓰지 못했다 — 기동하지 않는다"; return 1; fi
    fleet_log "후속 $lane: $succ 를 대기열에 세웠다 — 사유 $FA_REASON, 앞선 기록 $ahead"
    return 0
  fi
  if fleet_successor_off; then
    fleet_backlog_unlock
    fleet_log "후속 $lane: 기동 준비 중에 successor.off 가 생겼다 — $succ 를 기동하지 않는다"
    return 1
  fi
  if [ "$up" = "대기" ]; then
    fleet_successor_cmd "$base" started --source "$src" --successor "$succ" --actor 호스트 >/dev/null 2>&1 || rc=$?
    if [ "$rc" != "0" ]; then
      fleet_backlog_unlock
      fleet_log "후속 $lane: $src 의 기동 표시가 거부됐다 (rc=$rc) — $succ 를 기동하지 않는다"
      return 1
    fi
  elif fleet_successor_held "$src" || ! fleet_successor_startable_core "$src" "$succ" "$up" "$base"; then
    fleet_backlog_unlock
    fleet_log "후속 $lane: 기동 준비 중에 $src 가 선점되거나 후속이 바뀌었다 — $succ 를 기동하지 않는다"
    return 1
  fi
  # Without this line nothing would stop the restarts at two.
  if ! printf '%s\t%s\n' "$(fleet_iso "$(fleet_now)")" "$succ" >> "$PACE_ROOT/successor/$src/start.launches"; then
    fleet_backlog_unlock
    fleet_log "후속 $lane: $src 의 start.launches 를 쓰지 못했다 — $succ 를 기동하지 않는다"
    return 1
  fi
  line="$own"
  [ -n "$line" ] || line=$(fleet_admit_record) || rc=1
  new=$(printf '%s' "$line" | jq -c --arg l "$lane" --arg at "$(fleet_iso "$(fleet_now)")" \
          '.status = "dispatched" | .dispatched_lane = $l | .dispatched_at = $at') || rc=1
  if [ "$rc" = 0 ]; then
    if [ -n "$own" ]; then fleet_backlog_rewrite "$own" "$new" || rc=1
    else fleet_backlog_append "$new" || rc=1; fi
  fi
  if [ "$rc" != 0 ]; then
    fleet_backlog_unlock
    fleet_log "후속 $lane: $succ 의 기동 기록을 쓰지 못했다 — 기동하지 않는다"
    return 1
  fi
  fleet_admit_row 허락 "$succ" "$FQ_CLASS" 후속 "$FA_REASON" \
    || fleet_log "후속 $lane: $succ 의 허락 행을 쓰지 못했다 — 인구 조사가 이 런을 볼 때까지 도는 런으로 세어지지 않는다"
  fleet_backlog_unlock
  fleet_log "후속 $lane: $src 의 후속 $succ 기동 — 실행기를 띄운다 (레인 $home)"
  fleet_launch_spawn "$succ" "$succ" v2 "$lk" "$FQ_CLASS" 후속
  return 0
}

fleet_successor_work() {
  # fleet_successor_work <lane> <home> — (2c). rc 0 when it ran a session,
  # started a run or put one in the queue, so the tick starts no backlog head. A
  # session that was not started and a start that did none of these are not
  # work: a failure that repeats every tick must not hold this label's backlog
  # back.
  # The switch is read before each of the two, and once more right before the
  # start is recorded: a session may run for an hour, and one that is running
  # when the switch appears is the last thing to finish.
  local lane="$1" home="${2%/}" inv homes src did=1 rc
  fleet_successor_off && return 1
  inv=$(fleet_inventory_json)
  homes=$(fleet_label_homes_json "$inv" "$(fleet_dirs_json "$inv")")
  src=$(fleet_successor_pick session "$home" "$homes" | sed -n '1p')
  if [ -n "$src" ]; then
    fleet_busy_write "$lane" "$src" || fleet_log "후속 $lane: 실행 표지를 쓰지 못했다"
    fleet_log "후속 $lane: $src 의 판정 세션을 돌린다"
    rc=0
    fleet_successor_cmd "${HOME:-/tmp}" session --source "$src" >> "$PACE_ROOT/successor-scan.log" 2>&1 || rc=$?
    fleet_busy_drop
    if [ "$rc" = 0 ]; then did=0
    else fleet_log "후속 $lane: $src 의 판정 세션을 띄우지 않았거나 실패했다 (rc=$rc)"
    fi
  fi
  # A follow-up that could not be prepared must not stand before the next one:
  # the first start that goes through ends the loop.
  for src in $(fleet_successor_off || fleet_successor_pick start "$home" "$homes"); do
    ! fleet_successor_off || break
    rc=0
    fleet_successor_start "$lane" "$home" "$src" || rc=$?
    if [ "$rc" = 0 ]; then did=0; break; fi
  done
  return "$did"
}

# ===========================================================================
# MASTER — the base-branch reading, its events, and the repair runs
#
# THE READING IS THE GATE'S INPUT, NOT A VERDICT OF THIS FILE. For every
# (repository, base branch) pair a queued or live run names, the master stage
# reads the base tip's check runs and, for each failed Actions job, its failed
# steps and its log, and turns them into signatures with `ci-signature.sh` —
# the calls the gate's own CI match act makes, in the same order, so the two
# compare like for like. It writes one `cc-master-state v1` file per pair; the
# gate reads it and decides what a waiting segment does.
#
# ONLY A SETTLED OBSERVATION MOVES EVENTS. `초록` and `빨강` are settled. A check
# still running is `진행 중`, which may carry the new tip; anything this stage
# could not read is `판정 불가`, which keeps the previous tip, signatures and
# events. An event opens on a settled `빨강` whose signatures no open event
# holds, and resolves on a settled reading that holds none of its signatures.
#
# THE REMOTE IS READ, NEVER WRITTEN. `fleet_master_gh` passes `gh api` GETs
# only, with the read-scoped token when the credential store has one and the
# active login otherwise; the pipeline's write credential is never asked for.
#
# EACH EVENT'S REPAIR STATE IS RECOMPUTED EVERY ROUND from its backlog record
# and the record's run directory, so the file never carries a state that
# stopped being true. Only the stage starts nothing: it renders and enqueues a
# record, and the dispatch path claims it.
# ===========================================================================

fleet_master_dir() { printf '%s/master' "$PACE_ROOT"; }
fleet_master_enc() {
  # The gate's encoding of one path piece: `%`, `/` and `_` are escaped, so a
  # `__` in the file name can only be the separator.
  printf '%s' "$1" | sed -e 's/%/%25/g' -e 's#/#%2F#g' -e 's/_/%5F/g'
}
fleet_master_file() {
  # fleet_master_file <owner/name> <base branch> — the pair's reading.
  printf '%s/%s__%s__%s.json' "$(fleet_master_dir)" "$(fleet_master_enc "${1%%/*}")" \
    "$(fleet_master_enc "${1#*/}")" "$(fleet_master_enc "$2")"
}
fleet_master_real_now() { date -u +%s; }
fleet_master_in_budget() { [ "$(fleet_master_real_now)" -lt "$1" ]; }
fleet_master_interval() {
  # The observer child's period. FLEET_MASTER_INTERVAL_TEST_SECONDS may only
  # shorten it, for a fixture.
  local t="${FLEET_MASTER_INTERVAL_TEST_SECONDS:-}"
  case "$t" in ''|*[!0-9]*|0) printf '%s' "$FLEET_MASTER_INTERVAL_SECONDS"; return 0 ;; esac
  if [ "$t" -lt "$FLEET_MASTER_INTERVAL_SECONDS" ]; then printf '%s' "$t"; else printf '%s' "$FLEET_MASTER_INTERVAL_SECONDS"; fi
}
fleet_master_skip() {
  # Half the period: a pair read that recently is not read again this round.
  local i; i=$(fleet_master_interval)
  if [ "$i" -lt "$FLEET_MASTER_INTERVAL_SECONDS" ]; then printf '%s' $(( i / 2 )); else printf '%s' "$FLEET_MASTER_SKIP_SECONDS"; fi
}

fleet_master_kill_tree() {
  # The process and everything under it: the read runs a subshell deep.
  local c
  for c in $(pgrep -P "$1" 2>/dev/null || true); do fleet_master_kill_tree "$c"; done
  kill "$1" 2>/dev/null || true
}

fleet_master_cred_read() {
  # The read-only credential as `cred_readonly_env` prints it, into
  # FLEET_MASTER_CRED. The variable is never exported: the subshell that runs
  # `gh` alone exports what is in it.
  unset FLEET_MASTER_CRED
  FLEET_MASTER_CRED=""
  [ -r "$FLEET_DIR/credentials.sh" ] || return 0
  FLEET_MASTER_CRED=$( ( . "$FLEET_DIR/credentials.sh" && cred_readonly_env ) 2>/dev/null ) || FLEET_MASTER_CRED=""
}

# A trap that runs inside `read -t` is cut short when the time runs out, and its
# `exit` is lost. So from fleet_master_sig_hold to fleet_master_sig_free, around
# such a read, a signal is only kept, and fleet_master_sig_free ends the shell
# for it. Both belong to a shell whose trap for TERM and INT is `exit 143`. In
# bash 3.2 a signal in the very instant the time runs out can still be lost, rarely.
FLEET_MASTER_KEPT=""
fleet_master_sig_hold() {
  FLEET_MASTER_KEPT=""
  trap 'FLEET_MASTER_KEPT=1' TERM INT
}
fleet_master_sig_free() {
  trap 'exit 143' TERM INT
  [ -z "$FLEET_MASTER_KEPT" ] || exit 143
}

# The subshell level of a round's own shell, which has that trap. A command
# substitution inside the round has none, and a signal ends it at once.
FLEET_MASTER_ROUND_SHELL=""

fleet_master_gh() {
  # fleet_master_gh <out file> api <args…> — one GET into the file, abandoned
  # after FLEET_MASTER_GH_SECONDS (rc 124). Anything but `gh api`, an argument
  # that carries a request body, or a method other than GET is refused before
  # it runs (rc 2). `FLEET_GH` names the program, for a fixture. The credential
  # is the one fleet_master_stage read for its round; a call outside a round
  # reads it for itself.
  #
  # THE END OF THE READ IS TOLD, NOT POLLED: the subshell writes one line to a
  # pipe without a name, on descriptor 8, when `gh` is done, and this side waits
  # for that line one second at a time, looking at each turn whether the
  # subshell is gone without having written. Without the pipe it looks every
  # 0.2 seconds.
  local out="$1" a prev="" pid t=0 lim piped="" rc=0 told="" gh="${FLEET_GH:-gh}"
  shift
  if [ "${1:-}" != api ]; then fleet_log "master: 읽기 래퍼는 gh api 만 부른다 — ${1:-}"; return 2; fi
  for a in "$@"; do
    case "$prev" in
      -X|--method) if [ "$a" != GET ]; then fleet_log "master: GET 이 아닌 메서드를 거부한다 — $a"; return 2; fi ;;
    esac
    case "$a" in
      -f|-F|--field|--raw-field|--input|-f?*|-F?*|--field=*|--raw-field=*|--input=*)
        fleet_log "master: 본문을 싣는 인자를 거부한다 — $a"; return 2 ;;
      -X?*|--method=*)
        if [ "$a" != -XGET ] && [ "$a" != --method=GET ]; then fleet_log "master: GET 이 아닌 메서드를 거부한다 — $a"; return 2; fi ;;
    esac
    prev="$a"
  done
  [ -n "${FLEET_MASTER_CRED+x}" ] || fleet_master_cred_read
  if mkfifo "$out.done" 2>/dev/null; then
    if { exec 8<>"$out.done"; } 2>/dev/null; then piped=1; fi
    rm -f "$out.done"
  fi
  (
    unset GH_REPO GH_HOST
    while IFS= read -r a; do
      case "$a" in GH_TOKEN=?*|GITHUB_TOKEN=*|GH_CONFIG_DIR=?*) export "${a?}" ;; esac
    done <<EOF
$FLEET_MASTER_CRED
EOF
    rc=0
    "$gh" "$@" 8>&- || rc=$?
    [ -z "$piped" ] || printf '\n' >&8 || true
    exit "$rc"
  ) > "$out" 2>/dev/null &
  pid=$!
  lim=$FLEET_MASTER_GH_SECONDS
  [ -n "$piped" ] || lim=$(( lim * 5 ))
  while cc_pid_exists "$pid"; do
    if [ "$t" -ge "$lim" ]; then
      fleet_master_kill_tree "$pid"
      wait "$pid" 2>/dev/null || true
      [ -z "$piped" ] || exec 8>&-
      return 124
    fi
    if [ -z "$piped" ]; then sleep 0.2
    elif [ "$FLEET_MASTER_ROUND_SHELL" = "$BASH_SUBSHELL" ]; then
      fleet_master_sig_hold
      if read -r -t 1 -u 8 _; then told=1; fi
      fleet_master_sig_free
    elif read -r -t 1 -u 8 _; then told=1; fi
    [ -z "$told" ] || break
    t=$(( t + 1 ))
  done
  wait "$pid" || rc=$?
  [ -z "$piped" ] || exec 8>&-
  return "$rc"
}

fleet_master_obs_json() {
  # fleet_master_obs_json <state> <precision> <signatures> <failed check
  # names> <failed run ids> <every check name> — the lists one item a line.
  jq -cn --arg st "$1" --arg p "$2" --arg s "$3" --arg c "$4" --arg f "$5" --arg n "${6:-}" '
    def lines($x): $x | split("\n") | map(select(. != "")) | unique;
    {state: $st, precision: (if $p == "" then "-" else $p end), signatures: lines($s),
     checks: lines($c), failed_runs: lines($f), names: lines($n)}'
}

fleet_master_observe_sha() {
  # fleet_master_observe_sha <slug> <sha> <deadline epoch> <tmp dir> [<previous
  # reading>] — one observation of a commit's checks, as fleet_master_obs_json.
  # `진행 중` when no check run exists yet or one is not completed; `초록` when
  # every completed run passed; `빨강` when every failed run is an Actions job
  # whose signatures came out; `판정 불가` otherwise (a read failed, a failure
  # is not an Actions job, an extraction was empty, the budget ran out).
  #
  # THE LOGS ARE READ ONCE PER FAILURE SET. When the previous reading was a
  # settled `빨강` of the same tip over the same failed runs, its signatures
  # are this one's: a rerun is a new run id and is read afresh.
  #
  # A sixth argument names one more commit whose check runs join this one's
  # into a single set judged by the same rules (the first parent of a bot
  # release commit, fleet_master_bot_parent); a failed read of either is
  # `판정 불가`.
  local slug="$1" h="$2" dl="$3" d="$4" prev="${5:-null}" extra="${6:-}" line cid="" name="" app="" durl job s outp p
  local sigs="" prec="" fc="" fr="" names="" incomplete="" rows="" st=""
  local q='.check_runs[] | [(.id | tostring), .name, (.status // ""), (.conclusion // ""), (.app.slug // ""), (.details_url // "")] | join("\t")'
  fleet_master_in_budget "$dl" || { fleet_master_obs_json '판정 불가' '' '' '' ''; return 0; }
  if ! fleet_master_gh "$d/runs" api --paginate "repos/$slug/commits/$h/check-runs?per_page=100" --jq "$q"; then
    fleet_master_obs_json '판정 불가' '' '' '' ''; return 0
  fi
  if [ -n "$extra" ]; then
    if ! fleet_master_gh "$d/runs.extra" api --paginate "repos/$slug/commits/$extra/check-runs?per_page=100" --jq "$q"; then
      fleet_master_obs_json '판정 불가' '' '' '' ''; return 0
    fi
    cat "$d/runs.extra" >> "$d/runs"
  fi
  # One awk reads every check run, so a check costs the same however many there
  # are. It prints each field on a line of its own behind a letter, so an empty
  # one does not shift the ones after it: `N` the name of every run, then `I` the
  # id, `A` the app and `U` the URL of one that failed, and last `S` with 1 when
  # there are runs and all of them are completed.
  rows=$(LC_ALL=C awk -F'\t' '
    $0 == "" { next }
    { n++; if ($3 != "completed") open = 1; print "N" $2 }
    $4 != "" && $4 != "success" && $4 != "neutral" && $4 != "skipped" { print "I" $1; print "A" $5; print "U" $6 }
    END { print "S" ((n && !open) ? 1 : 0) }' "$d/runs") || rows=""
  while IFS= read -r line; do
    case "$line" in
      N*) name="${line#N}"; names="$names
$name" ;;
      I*) fc="$fc
$name"; fr="$fr
${line#I}" ;;
      S*) st="${line#S}" ;;
    esac
  done <<EOF
$rows
EOF
  if [ "$st" != 1 ]; then fleet_master_obs_json '진행 중' '' '' '' '' "$names"; return 0; fi
  if [ -z "$fr" ]; then fleet_master_obs_json '초록' '' '' '' '' "$names"; return 0; fi
  if printf '%s' "$prev" | jq -e --arg t "$h" --arg f "$fr" '
       .tip == $t and .state == "빨강"
       and ((.failed_runs // []) == ($f | split("\n") | map(select(. != "")) | unique))' >/dev/null 2>&1; then
    printf '%s' "$prev" | jq -c --arg n "$names" '{state, precision, signatures, checks: (.checks // []),
      failed_runs, names: ($n | split("\n") | map(select(. != "")) | unique)}'
    return 0
  fi
  while IFS= read -r line <&3; do
    case "$line" in
      N*) name="${line#N}"; continue ;;
      I*) cid="${line#I}"; continue ;;
      A*) app="${line#A}"; continue ;;
      U*) durl="${line#U}" ;;
      *) continue ;;
    esac
    [ -z "$incomplete" ] || break
    fleet_master_in_budget "$dl" || { incomplete=1; continue; }
    if [ "$app" != "github-actions" ]; then incomplete=1; continue; fi
    job="$cid"
    if [[ "$durl" =~ .*/job/([0-9]+) ]]; then job="${BASH_REMATCH[1]}"; fi
    case "$job" in ''|*[!0-9]*) incomplete=1; continue ;; esac
    if ! fleet_master_gh "$d/steps" api "repos/$slug/actions/jobs/$job" \
           --jq '.steps[]? | select(.conclusion == "failure") | .name'; then
      incomplete=1; continue
    fi
    if ! fleet_master_gh "$d/log.full" api --allow-escape-sequences "repos/$slug/actions/jobs/$job/logs"; then
      incomplete=1; continue
    fi
    head -c "$FLEET_MASTER_LOG_MAX_BYTES" "$d/log.full" > "$d/log" 2>/dev/null || : > "$d/log"
    set --
    s=$(wc -c < "$d/log.full" 2>/dev/null | tr -d ' ')
    [ "${s:-0}" -le "$FLEET_MASTER_LOG_MAX_BYTES" ] || set -- --truncated
    while IFS= read -r s; do [ -z "$s" ] || set -- "$@" --step "$s"; done < "$d/steps"
    outp=$(bash "$FLEET_DIR/ci-signature.sh" extract --repo "$slug" --check "$name" "$@" < "$d/log" 2>/dev/null) \
      || { incomplete=1; continue; }
    p=$(printf '%s\n' "$outp" | sed -n '1s/^정밀도: //p')
    s=$(printf '%s\n' "$outp" | tail -n +2 | { grep -v '^$' || true; })
    if [ -z "$s" ]; then incomplete=1; continue; fi
    sigs=$(printf '%s\n%s' "$sigs" "$s")
    case "$p" in 단언) [ -n "$prec" ] || prec='단언' ;; *) prec='단계' ;; esac
  done 3<<EOF
$rows
EOF
  if [ -n "$incomplete" ]; then fleet_master_obs_json '판정 불가' '' '' '' '' "$names"; return 0; fi
  fleet_master_obs_json '빨강' "$prec" "$sigs" "$fc" "$fr" "$names"
}

fleet_master_bot_parent() {
  # fleet_master_bot_parent <slug> <sha> <deadline epoch> <tmp dir> — prints
  # the first parent when <sha> is a bot release commit, nothing when it is
  # not; rc 1 when the commit could not be read.
  #
  # A bot release commit is what .github/workflows/release.yml pushes: its
  # author is `github-actions[bot]`, its subject starts `chore(release): v`,
  # and every file it changed against its first parent is CHANGELOG.md,
  # plugins/cc-cmds/.claude-plugin/plugin.json or under changelog.d/. Anyone
  # can write the name and the subject, so the file list is what the rule
  # rests on: such a commit changes no code the checks test, and its first
  # parent's (the merge commit's) results are its code's results. The push
  # that made it goes through a deploy key and starts the master push lint run,
  # but gate has no push trigger, so without its first parent the tip would
  # carry that lint run alone and a red gate on the merge commit would read
  # green.
  local slug="$1" h="$2" dl="$3" d="$4" author subject parent f n=0
  fleet_master_in_budget "$dl" || return 1
  fleet_master_gh "$d/meta" api "repos/$slug/commits/$h" \
    --jq '.commit.author.name, (.commit.message | split("\n")[0]), (.parents[0].sha // ""), (.files[]? | .filename, (.previous_filename // empty))' \
    || return 1
  author=$(sed -n '1p' "$d/meta"); subject=$(sed -n '2p' "$d/meta"); parent=$(sed -n '3p' "$d/meta")
  [ "$author" = 'github-actions[bot]' ] || return 0
  case "$subject" in 'chore(release): v'*) ;; *) return 0 ;; esac
  printf '%s' "$parent" | grep -qE '^[0-9a-f]{40}$' || return 0
  while IFS= read -r f; do
    case "$f" in
      '') ;;
      CHANGELOG.md|plugins/cc-cmds/.claude-plugin/plugin.json|changelog.d/*) n=$(( n + 1 )) ;;
      *) return 0 ;;
    esac
  done <<EOF
$(tail -n +4 "$d/meta")
EOF
  [ "$n" -gt 0 ] || return 0
  printf '%s' "$parent"
}

fleet_master_event_id() {
  # fleet_master_event_id <first commit> <signatures, a line each> — the
  # event's id: the first 12 hex of the sha256 of the bytes `<first commit,
  # 40 hex>\n` followed by the signatures `LC_ALL=C sort -u`, each line ending
  # in `\n`. The same failure first seen on the same commit is the same event.
  { printf '%s\n' "$1"; printf '%s\n' "$2" | { grep -v '^$' || true; } | LC_ALL=C sort -u; } \
    | fleet_sha256_stdin | cut -c1-12
}
fleet_sha256_stdin() { shasum -a 256 2>/dev/null | cut -d' ' -f1; }

FLEET_MASTER_SLUG_RE='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
fleet_master_switch_lines() {
  # fleet_master_switch_lines <file> — the switch file's lines, trimmed, the
  # blank ones dropped. A file that cannot be read prints nothing, which reads
  # as the empty switch. The C locale keeps sed reading past bytes that are
  # not valid in the caller's locale, so such a line reaches the shape check
  # rather than ending the read early.
  LC_ALL=C sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1" 2>/dev/null | { LC_ALL=C grep -v '^$' || true; }
}
fleet_master_switch_off() {
  # fleet_master_switch_off <owner/name> — rc 0 when repair runs are off for
  # the repository. The switch closes on what it cannot read: a
  # `master-repair.off` that is present with no non-blank line, that cannot
  # be read, or that holds any line not shaped `owner/name` (a comment, a URL,
  # `*`) turns them off everywhere; otherwise a line holding the slug, compared
  # without case as GitHub compares it, turns that one off.
  local f="$PACE_ROOT/master-repair.off" lines
  [ -f "$f" ] || return 1
  lines=$(fleet_master_switch_lines "$f") || lines=""
  [ -n "$lines" ] || return 0
  if printf '%s\n' "$lines" | LC_ALL=C grep -qvE "$FLEET_MASTER_SLUG_RE"; then return 0; fi
  printf '%s\n' "$lines" | LC_ALL=C grep -qixF -- "$1"
}

fleet_master_record_of() {
  # fleet_master_record_of <event id> — the newest repair record of that
  # event, verbatim (the line a compare-and-swap needs), or nothing.
  local f="$PACE_ROOT/backlog.jsonl"
  [ -r "$f" ] || return 0
  jq -rR --arg s "$FLEET_BACKLOG_SCHEMA" --arg k "$FLEET_REPAIR_KIND" --arg e "$1" \
    '. as $l | (fromjson? // {}) | select(.schema == $s and .kind == $k and .event_id == $e) | $l' "$f" 2>/dev/null \
    | tail -n 1
}
fleet_master_repair_run_ids() {
  # The run ids of every repair record, one a line.
  local f="$PACE_ROOT/backlog.jsonl" m
  [ -r "$f" ] || return 0
  jq -rR --arg s "$FLEET_BACKLOG_SCHEMA" --arg k "$FLEET_REPAIR_KIND" \
    'fromjson? // {} | select(.schema == $s and .kind == $k) | .manifest_path // empty' "$f" 2>/dev/null \
    | while IFS= read -r m; do [ -r "$m" ] && fleet_manifest_field "$m" run-id; done
}
fleet_master_run_marker_live() {
  # fleet_master_run_marker_live <run id> — rc 0 while a live repair marker
  # carries that run id.
  local f
  for f in $(fleet_busy_repair_live); do
    [ "$(sed -n '3p' "$f" | tr -d '[:space:]')" = "$1" ] && return 0
  done
  return 1
}

fleet_master_fix_pr() {
  # fleet_master_fix_pr <slug> <base> <event json> <tmp dir> <deadline> — the
  # number of an open pull request into the base that looks like a person's
  # fix of the event, or nothing. A candidate is not a repair run's own branch,
  # contains the base (`ahead` or `identical`), has a settled reading of its
  # head in which every check the event failed in has run, and fails with
  # none of the event's signatures.
  local slug="$1" base="$2" ev="$3" d="$4" dl="$5" line num ref sha rid ids obs
  fleet_master_in_budget "$dl" || return 0
  fleet_master_gh "$d/pulls" api "repos/$slug/pulls?state=open&base=$base&per_page=100" \
    --jq '.[] | [(.number | tostring), .head.ref, .head.sha] | join("\t")' || return 0
  ids=$(fleet_master_repair_run_ids || true)
  while IFS= read -r line <&4; do
    [ -n "$line" ] || continue
    num=$(printf '%s' "$line" | cut -f1); ref=$(printf '%s' "$line" | cut -f2); sha=$(printf '%s' "$line" | cut -f3)
    case "$num" in ''|*[!0-9]*) continue ;; esac
    printf '%s' "$sha" | grep -qE '^[0-9a-f]{40}$' || continue
    case "$ref" in
      seg/*) rid=${ref#seg/}; rid=${rid%-*}
             if [ -n "$ids" ] && printf '%s\n' "$ids" | grep -qxF -- "$rid"; then continue; fi ;;
    esac
    fleet_master_in_budget "$dl" || return 0
    fleet_master_gh "$d/cmp" api "repos/$slug/compare/$base...$sha" --jq .status || continue
    case "$(tr -d '[:space:]' < "$d/cmp")" in ahead|identical) ;; *) continue ;; esac
    mkdir -p "$d/pr"
    obs=$(fleet_master_observe_sha "$slug" "$sha" "$dl" "$d/pr")
    if printf '%s' "$obs" | jq -e --argjson e "$ev" '
         def basename: sub(" \\([0-9]+\\)$"; "");
         . as $o
         | ($o.state == "초록" or $o.state == "빨강")
           and ([$o.names[] | basename] as $have | all(($e.checks // [])[] | basename; . as $c | any($have[]; . == $c)))
           and all($e.signatures[]; . as $s | (any(($o.signatures // [])[]; . == $s) | not))' >/dev/null 2>&1; then
      printf '%s' "$num"; return 0
    fi
  done 4< "$d/pulls"
  return 0
}

fleet_master_enqueue() {
  # fleet_master_enqueue <slug> <base> <worktree> <event json> <tmp dir> —
  # render the event's repair run and append its record, under `backlog.lock`
  # and only when no record of the event is there. Prints the run id (rc 0);
  # rc 3 the lock was not taken, 4 the render failed (its last line printed),
  # 5 the append failed, 6 a record of the event is already there.
  local slug="$1" base="$2" wt="$3" ev="$4" d="$5" id out rc=0 m rid at dl dsha bc rec
  id=$(printf '%s' "$ev" | jq -r .id)
  fleet_backlog_lock || return 3
  if [ -n "$(fleet_master_record_of "$id")" ]; then fleet_backlog_unlock; return 6; fi
  printf '%s' "$ev" | jq -r '.signatures[]' > "$d/sigs"
  out=$(bash "$FLEET_DIR/repair.sh" render --slug "$slug" --base "$base" --event "$id" --signatures "$d/sigs" \
          --first-commit "$(printf '%s' "$ev" | jq -r .first_commit)" --worktree "$wt" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    fleet_backlog_unlock
    printf '%s' "$(printf '%s\n' "$out" | { grep -v '^$' || true; } | tail -n 1)"
    return 4
  fi
  m=$(printf '%s\n' "$out" | sed -n 's/^manifest=//p' | sed -n '1p')
  rid=$(printf '%s\n' "$out" | sed -n 's/^run_id=//p' | sed -n '1p')
  at=$(printf '%s\n' "$out" | sed -n 's/^rendered_at=//p' | sed -n '1p')
  dl=$(printf '%s\n' "$out" | sed -n 's/^deadline=//p' | sed -n '1p')
  dsha=$(printf '%s\n' "$out" | sed -n 's/^doc_sha256=//p' | sed -n '1p')
  bc=$( (cd "$wt" && git rev-parse HEAD) 2>/dev/null || true)
  rec=$(jq -cn --arg schema "$FLEET_BACKLOG_SCHEMA" --arg k "$FLEET_REPAIR_KIND" --arg e "$id" --arg slug "$slug" \
          --arg base "$base" --arg at "$at" --arg dl "$dl" --arg bc "$bc" --arg dsha "$dsha" --arg m "$m" '
          {schema: $schema, id: ("mr-" + $e), kind: $k, event_id: $e, slug: $slug, base: $base,
           status: "pending", enqueued_at: $at, authorized_at: $at, deadline: $dl, base_commit: $bc,
           doc_sha256: $dsha, manifest_path: $m, lane: ""}')
  if [ -z "$m" ] || [ -z "$rid" ] || ! printf '%s\n' "$rec" >> "$PACE_ROOT/backlog.jsonl"; then
    fleet_backlog_unlock; return 5
  fi
  fleet_backlog_unlock
  printf '%s' "$rid"
}

fleet_master_end_token() {
  # fleet_master_end_token <ledger> — the `재킥 원인` of the run's earliest end
  # row, or `-`.
  local t
  t=$(grep -E '^- `자율 승인`' "$1" 2>/dev/null | grep -F '결정=종료' | sed -n '1p' \
        | sed -n 's/.*재킥 원인=\([^ |]*\).*/\1/p' || true)
  printf '%s' "${t:--}"
}

fleet_master_event_repair() {
  # fleet_master_event_repair <slug> <base> <worktree> <event json> <settled
  # 1|0> <round epoch> <tmp dir> <deadline> — the event with its `repair`
  # recomputed, as one JSON line.
  local slug="$1" base="$2" wt="$3" ev="$4" settled="$5" round="$6" d="$7" dl="$8"
  local id rec st reason pr="" runid="" status m now hold he out rc rd ledger n done_e e_auth e_dl
  id=$(printf '%s' "$ev" | jq -r .id)
  now=$(fleet_now)
  rec=$(fleet_master_record_of "$id")
  st=""; reason=""
  if [ -z "$rec" ]; then
    local pst preason
    pst=$(printf '%s' "$ev" | jq -r '.repair.state // "대기"')
    preason=$(printf '%s' "$ev" | jq -r '.repair.reason // ""')
    if [ "$pst" = "띄울 수 없음" ] && [ "${preason#렌더 실패}" != "$preason" ]; then
      printf '%s' "$ev"; return 0
    fi
    if fleet_master_switch_off "$slug"; then
      st="띄울 수 없음"; reason="끄는 스위치"
    elif [ "$settled" != 1 ]; then
      # Nothing new starts on a reading that is not settled.
      case "$pst" in 보류) st="보류"; pr=$(printf '%s' "$ev" | jq -r '.repair.pr // ""') ;; *) st="대기" ;; esac
    else
      hold=$(printf '%s' "$ev" | jq -r '.hold_started_at // ""')
      he=""; [ -z "$hold" ] || he=$(fleet_iso_epoch "$hold")
      if [ -z "$he" ] || [ $(( now - he )) -lt "$FLEET_MASTER_FIX_PR_HOLD_SECONDS" ]; then
        pr=$(fleet_master_fix_pr "$slug" "$base" "$ev" "$d" "$dl")
      fi
      if [ -n "$pr" ]; then
        st="보류"
        [ -n "$hold" ] || ev=$(printf '%s' "$ev" | jq -c --arg at "$(fleet_iso "$now")" '.hold_started_at = $at')
      else
        rc=0; out=$(fleet_master_enqueue "$slug" "$base" "$wt" "$ev" "$d") || rc=$?
        case "$rc" in
          0) st="띄움"; runid="$out" ;;
          4) st="띄울 수 없음"; reason="렌더 실패 — $out" ;;
          5) st="띄울 수 없음"; reason="백로그 적재 실패" ;;
          *) st="대기" ;;
        esac
      fi
    fi
  else
    status=$(printf '%s' "$rec" | jq -r '.status // ""')
    m=$(printf '%s' "$rec" | jq -r '.manifest_path // ""')
    runid=$( [ -r "$m" ] && fleet_manifest_field "$m" run-id || true)
    case "$status" in
      pending)
        e_dl=$(fleet_iso_epoch "$(printf '%s' "$rec" | jq -r '.deadline // ""')")
        # The admission refuses a record whose repository the switch turns
        # off and leaves it pending, so the event says why it does not start.
        if [ -z "$e_dl" ] || [ "$e_dl" -lt "$now" ]; then st="띄울 수 없음"; reason="마감 지난 레코드"
        elif fleet_master_switch_off "$slug"; then st="띄울 수 없음"; reason="끄는 스위치"
        else st="띄움"; fi ;;
      parked)
        st="띄울 수 없음"; reason="park $(printf '%s' "$rec" | jq -r '.park_reason // "?"')" ;;
      dispatched|done)
        rd="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$runid"
        if [ "$status" = dispatched ] && [ ! -d "$rd" ] && ! fleet_master_run_marker_live "$runid"; then
          # A claim whose run never opened and whose claimant is gone: the
          # record goes back to pending, by compare-and-swap.
          if fleet_backlog_lock; then
            fleet_backlog_rewrite "$rec" "$(printf '%s' "$rec" | jq -c '.status = "pending" | del(.dispatched_lane, .dispatched_at)')" \
              || fleet_log "master: $id 의 pending 되돌림이 원본 줄을 찾지 못했다"
            fleet_backlog_unlock
          fi
          st="띄움"
        else
          ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null || true)
          n=0
          if [ -n "$ledger" ] && [ -d "$rd/halt" ]; then n=$(cc_unanswered_halts "$rd" "$ledger" 2>/dev/null || printf 0); fi
          done_e=""
          if [ -e "$rd/done" ]; then done_e=$(fleet_mtime "$rd/done"); elif [ "$status" = done ]; then done_e=0; fi
          e_auth=$(fleet_iso_epoch "$(printf '%s' "$rec" | jq -r '.authorized_at // ""')")
          if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
            st="정지"
          elif [ -n "$done_e" ]; then
            if [ "$settled" = 1 ] && [ "$round" -gt "${done_e:-0}" ]; then
              st="띄울 수 없음"
              n=$(printf '%s' "$rec" | jq -r '.start_failed_rc // empty')
              if [ -n "$n" ]; then reason="수리 런이 교대를 시작하지 못함 (rc=$n)"
              else reason="수리 런이 해소 없이 끝남 ($(fleet_master_end_token "$ledger"))"; fi
            else
              st="띄움"
            fi
          elif ! fleet_master_run_marker_live "$runid" && [ -n "$e_auth" ] \
               && [ "$now" -gt $(( e_auth + FLEET_REPAIR_WAIT_MAX_SECONDS )) ]; then
            st="띄울 수 없음"; reason="수리 런이 대기 상한 안에 끝나지 않음"
          else
            st="띄움"
          fi
        fi ;;
      *) st="대기" ;;
    esac
  fi
  printf '%s' "$ev" | jq -c --arg st "$st" --arg r "$reason" --arg pr "$pr" --arg run "$runid" '
    def cut160: if (. | utf8bytelength) <= 160 then . else .[0:length - 1] | cut160 end;
    .repair = {state: $st,
               pr: (if $pr == "" then null else ($pr | tonumber) end),
               run_id: (if $run == "" then null else $run end),
               reason: (if $r == "" then null else ($r | gsub("[\\n\\r\\t]"; " ") | cut160) end)}'
}

fleet_master_pairs() {
  # The watched pairs, `<slug>\t<base>\t<main worktree>` once each, the first
  # worktree seen for a pair kept: every target row of the manifest of a
  # pending record, of a dispatched record whose run has not ended, and of a
  # run directory that has not ended and moved within FLEET_LANE_HORIZON_SECONDS.
  #
  # What it starts does not grow with the records or the run directories: one jq
  # over the backlog, one stat over the directories, one awk over the manifests
  # and one git per distinct branch.
  local f="$PACE_ROOT/backlog.jsonl" state="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run"
  local tab=$'\t' nl=$'\n' list="" rows out line m rd mt now k s b w seen good="" bad=""
  local dirs=()
  now=$(fleet_master_real_now)
  if [ -r "$f" ]; then
    rows=$(jq -rR --arg v1 "$FLEET_BACKLOG_SCHEMA" --arg v2 "$FLEET_BACKLOG_SCHEMA_V2" 'fromjson? // {} | select((.schema == $v1 or .schema == $v2) and (.status == "pending" or .status == "dispatched")) | .manifest_path // empty' "$f" 2>/dev/null || true)
    while IFS= read -r m; do
      if [ -n "$m" ] && [ -r "$m" ] && [ ! -d "$m" ]; then list="${list}B$m$nl"; fi
    done <<EOF
$rows
EOF
  fi
  for rd in "$state"/*; do
    if [ -d "$rd" ] && [ ! -e "$rd/done" ]; then dirs+=("$rd"); fi
  done
  if [ "${#dirs[@]}" -gt 0 ]; then
    # BSD stat, else GNU stat, whose `-f` prints something else.
    out=$(stat -f '%m %N' "${dirs[@]}" 2>/dev/null || true)   # lint-bash-portability: disable=stat -f
    case "$out" in [0-9]*' /'*) ;; *) out=$(stat -c '%Y %n' "${dirs[@]}" 2>/dev/null || true) ;; esac   # lint-bash-portability: disable=stat -c
    while IFS= read -r line; do
      mt="${line%% *}"; rd="${line#* }"
      case "$mt" in ''|*[!0-9]*) continue ;; esac
      if [ $(( now - mt )) -gt "$FLEET_LANE_HORIZON_SECONDS" ] || [ ! -r "$rd/seat-call" ]; then continue; fi
      m=""
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in manifest=*) m="${line#manifest=}"; break ;; esac
      done < "$rd/seat-call"
      if [ -n "$m" ] && [ -r "$m" ] && [ ! -d "$m" ]; then list="${list}R$m$nl"; fi
    done <<EOF
$out
EOF
  fi
  [ -n "$list" ] || return 0
  # Each manifest is read once however often it is named: its target rows come
  # out as `<source><run id>`, slug, base and worktree. The run id is the one
  # fleet_manifest_field reads.
  rows=$(LC_ALL=C awk -F' [|] ' '
    $0 == "" || seen[$0]++ { next }
    {
      src = substr($0, 1, 1); file = substr($0, 2); id = ""; got = 0; n = 0
      while ((getline < file) > 0) {
        if (!got) {
          v = $0; hit = 0
          while (match(v, /[ \t\r\f\v;]run-id=/)) { v = substr(v, RSTART + RLENGTH); hit = 1 }
          if (hit) { got = 1; sub(/;.*/, "", v); sub(/[ \t\r\f\v]+$/, "", v); gsub(/\t/, "?", v); id = v }
        }
        if (index($0, "- `target` ") != 1) continue
        s = ""; b = ""; w = ""
        for (i = 2; i <= NF; i++) {
          v = $i
          if (sub(/^원격 슬러그=/, "", v)) s = v
          else if (sub(/^베이스 브랜치=/, "", v)) b = v
          else if (sub(/^메인 워크트리=/, "", v)) w = v
        }
        if (b != "" && s ~ /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/) row[++n] = s "\t" b "\t" w
      }
      close(file)
      for (i = 1; i <= n; i++) print src id "\t" row[i]
    }' <<< "$list" 2>/dev/null) || true
  seen="$nl"
  while IFS="$tab" read -r k s b w; do
    [ -n "$b" ] || continue
    case "$k" in B?*) [ ! -e "$state/${k#B}/done" ] || continue ;; esac
    case "$seen" in *"$nl$s$tab$b$nl"*) continue ;; esac
    case "$bad" in *"$nl$b$nl"*) continue ;; esac
    case "$good" in
      *"$nl$b$nl"*) ;;
      *) if git check-ref-format --branch "$b" >/dev/null 2>&1; then good="$good$nl$b$nl"
         else bad="$bad$nl$b$nl"; continue; fi ;;
    esac
    seen="$seen$s$tab$b$nl"
    printf '%s\t%s\t%s\n' "$s" "$b" "$w"
  done <<EOF
$rows
EOF
}

fleet_master_pair() {
  # fleet_master_pair <slug> <base> <worktree> <round epoch> <deadline epoch> —
  # observe one pair and rewrite its reading.
  local slug="$1" base="$2" wt="$3" round="$4" dl="$5" f sf prev d tip="" obs st settled=0 last mt
  local newsigs ev=null eid json parent first=""
  f=$(fleet_master_file "$slug" "$base"); sf="$f.settled"
  mkdir -p "$(fleet_master_dir)"
  mt=$(fleet_mtime "$f")
  if [ -n "$mt" ] && [ $(( $(fleet_master_real_now) - mt )) -lt "$(fleet_master_skip)" ]; then return 0; fi
  prev=$(jq -c --arg s "$FLEET_MASTER_SCHEMA" 'select(.schema == $s)' "$f" 2>/dev/null || true)
  [ -n "$prev" ] || prev=null
  d=$(mktemp -d "${TMPDIR:-/tmp}/fleet-master.XXXXXX") || return 0
  if fleet_master_in_budget "$dl" && fleet_master_gh "$d/tip" api "repos/$slug/commits/$base" --jq .sha; then
    tip=$(tr -d '[:space:]' < "$d/tip")
  fi
  printf '%s' "$tip" | grep -qE '^[0-9a-f]{40}$' || tip=""
  # A bot release commit at the tip is read together with its first parent,
  # and an event it opens names that parent as its first commit: the merge
  # that brought the failure in, the same id the event got while the merge
  # commit was the tip.
  if [ -n "$tip" ]; then
    if parent=$(fleet_master_bot_parent "$slug" "$tip" "$dl" "$d"); then
      first="${parent:-$tip}"
      obs=$(fleet_master_observe_sha "$slug" "$tip" "$dl" "$d" "$prev" "$parent")
    else
      obs=$(fleet_master_obs_json '판정 불가' '' '' '' '')
    fi
  else obs=$(fleet_master_obs_json '판정 불가' '' '' '' ''); fi
  st=$(printf '%s' "$obs" | jq -r .state)
  # THE SETTLED CLOCK. A pair with no settled reading for
  # FLEET_MASTER_SETTLED_MAX_SECONDS stops being rewritten, so its file ages
  # into the gate's staleness rather than reading as fresh and undecided.
  case "$st" in 초록|빨강) settled=1; printf '%s\n' "$round" | fleet_write_atomic "$sf" ;; esac
  last=$(sed -n '1p' "$sf" 2>/dev/null | tr -d '[:space:]' || true)
  case "$last" in ''|*[!0-9]*) last="$round"; printf '%s\n' "$round" | fleet_write_atomic "$sf" ;; esac
  if [ $(( round - last )) -gt "$FLEET_MASTER_SETTLED_MAX_SECONDS" ]; then
    fleet_log "master: $slug $base — 결론 난 판독이 ${FLEET_MASTER_SETTLED_MAX_SECONDS}초 넘게 없다; 판독을 다시 쓰지 않는다"
    rm -rf "$d"; return 0
  fi
  if [ "$prev" = null ] && [ -z "$tip" ]; then rm -rf "$d"; return 0; fi
  case "$st" in
    초록|빨강)
      newsigs=$(jq -rn --argjson p "$prev" --argjson o "$obs" '
        [(($p // {}).events // [])[] | select(.resolved_at == null) | .signatures[]?] as $open
        | $o.signatures[] | select(. as $s | (any($open[]; . == $s) | not))')
      if [ -n "$newsigs" ]; then
        eid=$(fleet_master_event_id "$first" "$newsigs")
        ev=$(jq -cn --arg id "$eid" --arg t "$first" --arg s "$newsigs" --argjson o "$obs" '
          {id: $id, first_commit: $t, signatures: ($s | split("\n") | map(select(. != "")) | unique),
           checks: $o.checks, resolved_at: null, resolved_commit: null, hold_started_at: null,
           repair: {state: "대기", pr: null, run_id: null, reason: null}}')
      fi
      # A new event whose id a resolved event already carries is the same
      # failure back on the same first commit: that event opens again, its
      # resolution and hold cleared and its repair state recomputed below,
      # rather than being dropped as a duplicate of a closed event.
      json=$(jq -cn --argjson p "$prev" --argjson o "$obs" --argjson ev "$ev" --arg t "$tip" --arg iso "$(fleet_iso "$round")" '
        [(($p // {}).events // [])[]
          | if .resolved_at == null and all(.signatures[]?; . as $s | (any($o.signatures[]; . == $s) | not))
            then .resolved_at = $iso | .resolved_commit = $t | .repair.state = "해소" | .repair.reason = null
            else . end] as $evs
        | {tip: $t, state: $o.state, precision: $o.precision, signatures: $o.signatures,
           failed_runs: $o.failed_runs,
           events: (if $ev == null or any($evs[]; .id == $ev.id and .resolved_at == null) then $evs
                    elif any($evs[]; .id == $ev.id)
                    then [$evs[] | if .id == $ev.id
                                   then .resolved_at = null | .resolved_commit = null | .hold_started_at = null
                                        | .checks = $ev.checks | .repair = $ev.repair
                                   else . end]
                    else $evs + [$ev] end)}') ;;
    '진행 중')
      json=$(jq -cn --argjson p "$prev" --arg t "$tip" '
        {tip: $t, state: "진행 중", precision: (($p // {}).precision // "-"),
         signatures: (($p // {}).signatures // []), failed_runs: (($p // {}).failed_runs // []),
         events: (($p // {}).events // [])}') ;;
    *)
      json=$(jq -cn --argjson p "$prev" --arg t "$tip" '
        {tip: (($p // {}).tip // $t), state: "판정 불가", precision: (($p // {}).precision // "-"),
         signatures: (($p // {}).signatures // []), failed_runs: (($p // {}).failed_runs // []),
         events: (($p // {}).events // [])}') ;;
  esac
  # Every unresolved event's repair state, recomputed.
  local id e
  for id in $(printf '%s' "$json" | jq -r '.events[] | select(.resolved_at == null) | .id'); do
    e=$(printf '%s' "$json" | jq -c --arg id "$id" '[.events[] | select(.id == $id)][0]')
    e=$(fleet_master_event_repair "$slug" "$base" "$wt" "$e" "$settled" "$round" "$d" "$dl")
    json=$(printf '%s' "$json" | jq -c --argjson e "$e" '.events |= map(if .id == $e.id then $e else . end)')
  done
  # Every unresolved event and the newest ten resolved ones, the unresolved
  # last: the gate reads the tail of the list.
  printf '%s' "$json" | jq --arg schema "$FLEET_MASTER_SCHEMA" --arg iso "$(fleet_iso "$round")" --argjson ep "$round" '
    {schema: $schema, observed_at: $iso, observed_at_epoch: $ep} + .
    | .events = ((.events | map(select(.resolved_at != null)) | .[-10:]) + (.events | map(select(.resolved_at == null))))' \
    | fleet_write_atomic "$f" || fleet_log "master: $f 를 쓰지 못했다"
  rm -rf "$d"
}

fleet_master_stage() {
  # One round over every watched pair, under `master.lock`. Run it in a
  # subshell of its own: its EXIT trap releases what it holds, whichever way
  # it ends. A lock whose pid is gone, or older than
  # FLEET_MASTER_LOCK_STALE_SECONDS on the real clock, is broken; a live one
  # means another round is running and this one does nothing.
  local lockd holder mt round dl pairs slug base wt
  command -v jq >/dev/null 2>&1 || return 0
  mkdir -p "$PACE_ROOT"
  lockd="$PACE_ROOT/master.lock"
  # The EXIT trap is set before the lock is taken and removes it only once it is
  # this round's, so it never takes another round's. A signal while the lock is
  # being taken is kept until that is settled: the `mkdir` ignores it, and the
  # round ends right after. The removal ignores a second one.
  FLEET_MASTER_LOCKD=""; FLEET_MASTER_CUT=""
  trap 'trap "" TERM INT; fleet_backlog_unlock; [ -z "$FLEET_MASTER_LOCKD" ] || rm -rf "$FLEET_MASTER_LOCKD"' EXIT
  trap 'FLEET_MASTER_CUT=1' TERM INT
  if ! ( trap '' TERM INT; exec mkdir "$lockd" ) 2>/dev/null; then
    holder=$(sed -n '1p' "$lockd/pid" 2>/dev/null | tr -d '[:space:]' || true)
    mt=$(fleet_mtime "$lockd")
    if { [ -z "$holder" ] || cc_pid_exists "$holder"; } \
       && [ -n "$mt" ] && [ $(( $(fleet_master_real_now) - mt )) -le "$FLEET_MASTER_LOCK_STALE_SECONDS" ]; then
      return 0
    fi
    fleet_log "master: master.lock 을 깬다 (보유 pid ${holder:-?})"
    rm -rf "$lockd"
    ( trap '' TERM INT; exec mkdir "$lockd" ) 2>/dev/null || return 0
  fi
  FLEET_MASTER_LOCKD="$lockd"
  # A signal from here on ends the round through `exit`, so the EXIT trap runs.
  trap 'exit 143' TERM INT
  [ -z "$FLEET_MASTER_CUT" ] || exit 143
  FLEET_MASTER_ROUND_SHELL=$BASH_SUBSHELL
  printf '%s\n' "$$" > "$lockd/pid"
  round=$(fleet_now)
  dl=$(( $(fleet_master_real_now) + FLEET_MASTER_BUDGET_SECONDS ))
  pairs=$(fleet_master_pairs)
  # The credential is read once for the round, and not without a pair to read.
  [ -z "$pairs" ] || fleet_master_cred_read
  while IFS="$(printf '\t')" read -r slug base wt <&5; do
    [ -n "$slug" ] || continue
    fleet_master_pair "$slug" "$base" "$wt" "$round" "$dl" || fleet_log "master: $slug $base 관측이 실패했다"
  done 5<<EOF
$pairs
EOF
}

# ---------------------------------------------------------------------------
# REPAIR RUNS — the claim, the shared run function, the observer child and the
# job's wait.
# ---------------------------------------------------------------------------

fleet_repair_recognized() {
  # fleet_repair_recognized <record json> — rc 0 when the record's manifest
  # carries a `수리 사건` row whose fourth cell is the record's event id. A
  # record that only says `kind: master-repair` is not a repair run.
  local m e
  m=$(printf '%s' "$1" | jq -r '.manifest_path // empty')
  e=$(printf '%s' "$1" | jq -r '.event_id // empty')
  [ -n "$m" ] && [ -r "$m" ] && [ -n "$e" ] || return 1
  grep -E '^- `수리 사건` ' "$m" 2>/dev/null | awk -F'|' -v e="$e" '
    { v = $4; gsub(/^[ \t]+|[ \t]+$/, "", v); if (v == e) f = 1 } END { exit !f }'
}

FLEET_CLAIM_ID=""; FLEET_CLAIM_RUN_ID=""
fleet_repair_claim() {
  # fleet_repair_claim <lane> <job pid> <inventory json> <dirs json> <home> —
  # claim the oldest pending repair record for this lane under `backlog.lock`.
  # rc 0 with FLEET_CLAIM_* set and this process's repair marker written; rc 1
  # when nothing was claimed. THE REPAIR ADMISSION: the record is a repair run
  # by its manifest's row, passes the park checks, is not recorded on another
  # account, its repository's switch is not off, the memory pressure is not
  # critical (unless `admission.off` stands), fewer than FLEET_REPAIR_SEATS
  # repair runs are alive, and this account's 5h window does not read as over
  # its ceiling. A window that cannot be read refuses on a lending lane alone.
  # Lane occupancy is not asked: the repair run has its own seat.
  #
  # A REFUSAL THAT BELONGS TO ONE RECORD DOES NOT HOLD THE QUEUE. A record
  # whose repository the switch turns off, or whose run is recorded on
  # another account, is refused, left pending and passed over, and the next
  # oldest pending repair record is weighed in the same claim; the pressure,
  # seat and window refusals hold for every record alike and end the claim.
  local lane="$1" jpid="$2" inv="$3" dirs="$4" home="$5" head rec id park clause detail
  local manifest run_id run_dir rec_dir slug n lend=0 leases="" ctx res now iso line skip=""
  now=$(fleet_now); iso=$(fleet_iso "$now")
  # Read even when no repair record is pending yet: one can be added while the
  # lock is waited for.
  fleet_admit_signals
  fleet_backlog_lock || return 1
  while :; do
    park=""; clause=""; detail="-"; manifest=""; run_id=""
    head=$(fleet_backlog_head repair "$skip")
    if [ -z "$head" ]; then fleet_backlog_unlock; return 1; fi
    rec="$head"; id=$(printf '%s' "$rec" | jq -r '(.id // "?") | tostring')
    fleet_repair_recognized "$rec" || park=repair-unrecognized
    [ -n "$park" ] || park=$(fleet_dispatch_park_reason "$rec")
    if [ -z "$park" ]; then
      manifest=$(printf '%s' "$rec" | jq -r '.manifest_path')
      run_id=$(fleet_manifest_field "$manifest" run-id)
      [ -n "$run_id" ] || park=manifest-missing
    fi
    if [ -n "$park" ]; then
      line=$(printf '%s' "$rec" | jq -c --arg r "$park" '.status = "parked" | .park_reason = $r')
      fleet_backlog_rewrite "$head" "$line" || fleet_log "repair $lane: $id 의 park 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
      fleet_backlog_unlock
      fleet_log "repair $lane: $id park — $park"
      return 1
    fi
    run_dir="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$run_id"
    rec_dir=$(sed -n '1p' "$run_dir/config-dir" 2>/dev/null || true); rec_dir=${rec_dir%/}
    if [ -n "$rec_dir" ] && [ "$rec_dir" != "${home%/}" ]; then clause=lane; detail=lane-mismatch; fi
    slug=$(printf '%s' "$rec" | jq -r '.slug // ""')
    if [ -z "$clause" ] && fleet_master_switch_off "$slug"; then clause=switch; fi
    [ -n "$clause" ] || break
    line=$(printf '%s' "$rec" | jq -c --arg at "$iso" --arg c "$clause" \
            '.last_refusal_at = $at | .last_refusal_verdict = "-" | .last_refusal_clause = $c')
    fleet_backlog_rewrite "$head" "$line" || fleet_log "repair $lane: $id 의 거부 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$iso" "$lane" "$clause" "-" "$id" "$detail" >> "$PACE_ROOT/refusals.tsv"
    # A record the head selector cannot pass over by its id (an empty id, or
    # one already passed over) ends the claim here, as every refusal did
    # before records were passed over, so the loop always ends.
    if [ -z "$id" ] || printf '%s\n' "$skip" | grep -qxF -- "$id"; then
      fleet_backlog_unlock
      fleet_log "repair $lane: $id 거부 — 절 $clause/$detail"
      return 1
    fi
    fleet_log "repair $lane: $id 거부 — 절 $clause/$detail; 다음 수리 레코드를 본다"
    skip="${skip:+$skip
}$id"
  done
  if [ -z "$clause" ] && fleet_admit_critical && [ ! -e "$PACE_ROOT/admission.off" ]; then
    clause=admission; detail=메모리위급
  fi
  if [ -z "$clause" ]; then
    n=$(fleet_busy_repair_live | grep -c . || true)
    [ "${n:-0}" -lt "$FLEET_REPAIR_SEATS" ] || clause=repair-seat
  fi
  if [ -z "$clause" ]; then
    if fleet_lend_ids "$inv" | jq -e --arg l "$lane" 'any(.[]; . == $l)' >/dev/null 2>&1; then
      lend=1
      leases=$(fleet_lend_leases) || { clause=window; detail=lending-unrouted; }
    fi
    if [ -z "$clause" ]; then
      ctx=$(fleet_context "$now" "$inv" "$leases")
      res=$(fleet_cap_eval "$ctx" "$dirs" "$lane" | jq -r '.result') || res=""
      case "$res" in
        pass) ;;
        unknown-*|'') [ "$lend" = 0 ] || { clause=window; detail="${res:-unknown}"; } ;;
        *) clause=window; detail="$res" ;;
      esac
    fi
  fi
  if [ -n "$clause" ]; then
    line=$(printf '%s' "$rec" | jq -c --arg at "$iso" --arg c "$clause" \
            '.last_refusal_at = $at | .last_refusal_verdict = "-" | .last_refusal_clause = $c')
    fleet_backlog_rewrite "$head" "$line" || fleet_log "repair $lane: $id 의 거부 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_backlog_unlock
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$iso" "$lane" "$clause" "-" "$id" "$detail" >> "$PACE_ROOT/refusals.tsv"
    fleet_log "repair $lane: $id 거부 — 절 $clause/$detail"
    return 1
  fi
  line=$(printf '%s' "$rec" | jq -c --arg l "$lane" --arg at "$(fleet_iso "$(fleet_now)")" \
          '.status = "dispatched" | .dispatched_lane = $l | .dispatched_at = $at')
  if ! fleet_backlog_rewrite "$head" "$line"; then
    fleet_backlog_unlock
    fleet_log "repair $lane: $id 는 이미 다른 쪽이 집었다 — 기동하지 않는다"
    return 1
  fi
  # The repair run is counted among the runs alive like any other.
  { fleet_admit_measure "$run_id" && fleet_admit_row 면제허락 "$run_id" 무인 복구 복구자리; } \
    || fleet_log "repair $lane: $id 의 허락 행을 쓰지 못했다"
  fleet_busy_write "$lane" "$run_id" "$jpid" || fleet_log "repair $lane: 수리 표지를 쓰지 못했다"
  fleet_backlog_unlock
  FLEET_CLAIM_ID="$id"; FLEET_CLAIM_RUN_ID="$run_id"
  return 0
}

fleet_run_never_started() {
  # fleet_run_never_started <rc> <run dir> <ledger> — true when a returned
  # `run.sh` started no shift: it exited 1 to 128 (above that a signal ended
  # it), the run directory has no `done` of its own, and the ledger has neither
  # a `segment` row nor an end row. A ledger that is not there has no row.
  [ "$1" -ge 1 ] && [ "$1" -le 128 ] || return 1
  [ ! -s "$2/done" ] || return 1
  ! grep -qE '^- `segment` \||^- `자율 승인` .*결정=종료' "$3" 2>/dev/null
}

fleet_run_record() {
  # fleet_run_record <lane> <home> <original line> <dispatched line>
  # <manifest> <run id> <origin worktree> <lending 0|1> — the run of one
  # claimed record in its launcher, an unattended record's and a repair run's
  # alike: the report stub, the watchers, the lending pin, `run.sh` in the
  # foreground, and the `done` rewrite.
  #
  # THE FOUR PREPARATION STEPS, IN THIS ORDER: the report stub, then one
  # snapshot so the run directory exists, THEN the watcher — a watcher started
  # before the directory exists reads its absence as "the run went away" and
  # exits quietly — and THEN the CI poller, which reads the directory the same
  # way and so carries the same ordering debt. Then `run.sh` in the foreground,
  # and this process waits.
  # THE LEDGER IS WHERE `run.sh` WRITES IT: under the parent of the git common
  # dir measured from the origin worktree, not under the worktree itself. From
  # the main worktree the two are the same file; from a linked one they are
  # not, and the stub, the watcher and the poller then watched a file the run
  # never wrote — the watcher's silence arm fired on a healthy run. A path that
  # is not a git worktree keeps the worktree-relative ledger.
  local lane="$1" home="$2" orig="$3" line="$4" manifest="$5" run_id="$6" wt="$7" lend="$8"
  local run_dir lbase="" ledger rc=0 line2 id iso never=0
  # THE LAUNCH VALUES of this run alone, for the snapshot and for `run.sh`: a
  # backlog run is `무인` and waited since its record was authorized; a repair run
  # carries no launch record, so its deadline is the one its manifest names.
  local FLEET_LAUNCH_RUN_ID="$run_id" FLEET_LAUNCH_AT="" FLEET_LAUNCH_CLASS=무인
  if printf '%s' "$orig" | jq -e --arg k "$FLEET_REPAIR_KIND" '.kind == $k' >/dev/null 2>&1; then
    FLEET_LAUNCH_CLASS=없음
  else
    FLEET_LAUNCH_AT=$(printf '%s' "$orig" | jq -r '.authorized_at // empty' 2>/dev/null) || FLEET_LAUNCH_AT=""
  fi
  run_dir="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$run_id"
  id=$(printf '%s' "$orig" | jq -r '.id // "?"')
  iso=$(fleet_iso "$(fleet_now)")
  if [ -n "$wt" ]; then
    lbase=$( { cd "$wt" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null; } || true)
    [ -z "$lbase" ] || lbase=$(dirname "$lbase")
  fi
  ledger="${lbase:-$wt}/docs/pipeline-run/$run_id.md"
  if [ -n "$wt" ] && [ ! -e "$ledger" ]; then
    mkdir -p "$(dirname "$ledger")"
    printf '# 파이프라인 런 %s\n\n런 id: %s · 파견 레인: %s · 파견 시각: %s\n' "$run_id" "$run_id" "$lane" "$iso" > "$ledger"
  fi
  # THE RUN'S PROCESSES START IN ITS ORIGIN WORKTREE. launchd runs this job in
  # `/`, and both the snapshot's and `run.sh`'s manifest check refuse a current
  # directory outside the declared repositories. Each start moves in a subshell
  # of its own, so the launcher stays where it was. The watchers start even when
  # the move fails; `run.sh` does not, and that counts as a run that never
  # started.
  ( [ -z "$wt" ] || cd -- "$wt" 2>/dev/null || :
    fleet_start_watch "$home" "$FLEET_DIR" "$manifest" "$run_dir" "$ledger" )
  # `host-started` BEFORE `run.sh`: the follow-up judgment of a run this host
  # started never waits on a seat, even when the session that queued it is still
  # open. The run directory exists by now — `fleet_start_watch` made it.
  printf '1\n' | fleet_write_atomic "$run_dir/host-started" \
    || fleet_log "run $lane: $id 의 host-started 를 쓰지 못했다 — 후속 판정은 좌석 생존으로 본다"
  # THE LENDING PIN, HERE ONLY. The router reads it as the run's seat and
  # admits the run on the lending account alone. It is written here and not in
  # `fleet_start_watch`, which a boot-time re-entry also calls on a run a
  # person supervised. A run that cannot carry the pin is not started: the
  # record goes back to pending for a later tick.
  if [ "$lend" = 1 ] && ! printf '%s\n' "$lane" | fleet_write_atomic "$run_dir/fleet-lane"; then
    fleet_backlog_rewrite_locked "$line" "$orig" || fleet_log "run $lane: $id 의 pending 되돌림이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_log "run $lane: $id 의 대여 좌석 고정 기록을 쓰지 못했다 — 기동하지 않는다"
    return 0
  fi
  fleet_log "run $lane: $id 기동 — run $run_id (매니페스트 $manifest)"
  ( [ -z "$wt" ] || cd -- "$wt" || exit 1
    CC_RUN_LAUNCH_RUN_ID="$FLEET_LAUNCH_RUN_ID" CC_RUN_LAUNCH_AUTHORIZED_AT="$FLEET_LAUNCH_AT" CC_RUN_LAUNCH_CLASS="$FLEET_LAUNCH_CLASS" \
    CLAUDE_CONFIG_DIR="$home" bash "$FLEET_DIR/run.sh" --manifest "$manifest" ) || rc=$?
  # A RUN THAT NEVER STARTED A SHIFT leaves no end of its own, and the watchers
  # started above wait for one. So its `done` is written here, and the record
  # carries the exit code for the repair event's reason.
  if fleet_run_never_started "$rc" "$run_dir" "$ledger"; then
    never=1
    printf '%s 종단 — 교대를 시작하지 못함 (rc=%s)\n' "$(fleet_iso "$(fleet_now)")" "$rc" | fleet_write_atomic "$run_dir/done" \
      || fleet_log "run $lane: $id 의 done 표지를 쓰지 못했다 — 감시자가 남을 수 있다"
  fi
  line2=$(printf '%s' "$line" | jq -c --argjson rc "$rc" --argjson never "$never" \
            '.status = "done" | if $never == 1 then .start_failed_rc = $rc else . end')
  fleet_backlog_rewrite_locked "$line" "$line2" || fleet_log "run $lane: $id 의 done 재작성이 실패했다 (rc=$?) — 레코드는 dispatched 로 남는다"
  fleet_log "run $lane: $id 종료 rc=$rc"
  [ "$never" = 0 ] || fleet_log "run $lane: $id 는 교대를 시작하지 못했다 (rc=$rc)"
  return 0
}

FLEET_REPAIR_CHILD=""
fleet_master_repair_launch() {
  # fleet_master_repair_launch <lane> <job pid> <log> — THE ONE BACKGROUND
  # LAUNCH OF THIS FILE'S OWN SUBCOMMANDS besides the observer child. It lives
  # until the launcher of the run it claimed has taken over.
  bash "$FLEET_DIR/fleet.sh" repair-run "$1" "$2" > "$3" 2>&1 < /dev/null &
  FLEET_REPAIR_CHILD=$!
}

fleet_repair_waiting() {
  # fleet_repair_waiting <lane> — rc 0 when a repair record is pending, a repair
  # seat is free and the caller has a lane to start it on (`-` is none).
  [ "$1" != "-" ] && [ -n "$(fleet_backlog_head repair)" ] \
    && [ "$(fleet_busy_repair_live | grep -c . || true)" -lt "$FLEET_REPAIR_SEATS" ]
}

fleet_master_once() {
  # fleet_master_once <lane> [run] — one master round for the resident
  # observer. The call without `run` detaches the round and returns at once, so
  # the observer's time limit on a call never cuts a round short; it fails when
  # the round could not be detached. The round is the stage, then the claim and
  # the start of a repair run when one waits.
  local lane="$1" log pid="" rc=0
  case "$lane" in -) ;; ''|-*|*[!a-z0-9-]*|sensor) fleet_usage "master-once <id> — 레인 id 형식이 아니다: $lane" ;; esac
  case "${2:-}" in ''|run) ;; *) fleet_usage "master-once <id> — 모르는 인자: $2" ;; esac
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다"
  if [ "${2:-}" != run ]; then
    # A repair run started from here is no session's and no delegated pass's: the
    # observer's own pid, and the session and the pane it was first started from,
    # stay behind.
    unset CC_OBSERVER_PID CLAUDE_CODE_SESSION_ID TMUX TMUX_PANE
    mkdir -p "$PACE_ROOT/log"
    log="$PACE_ROOT/log/master-once.log"
    if [ -f "$log" ] && [ "$(wc -c < "$log" | tr -d ' ')" -gt "$FLEET_MASTER_ONCE_LOG_MAX_BYTES" ]; then : > "$log"; fi
    pid=$(
      cc_detach_exec "$log" "$log" bash "$FLEET_DIR/fleet.sh" master-once "$lane" run) || rc=$?
    case "$pid" in ''|*[!0-9]*) rc=1 ;; esac
    if [ "$rc" != 0 ]; then fleet_log "master-once $lane: 단계를 떼어 띄우지 못했다"; return 1; fi
    return 0
  fi
  ( fleet_master_stage ) || fleet_log "master-once $lane: master 단계가 실패했다 (rc=$?)"
  if fleet_repair_waiting "$lane"; then fleet_repair_run "$lane" "$$"; fi
}

FLEET_MW_DIR=""; FLEET_MW_CHILD=""
fleet_master_watch_exit() {
  # The stage releases master.lock in its own EXIT trap, so it is waited for:
  # a child that ended first would leave the lock behind it. The hand-over call
  # and the pause are ended the same way.
  if [ -n "$FLEET_MW_CHILD" ]; then
    fleet_master_kill_tree "$FLEET_MW_CHILD"
    wait "$FLEET_MW_CHILD" 2>/dev/null || true
  fi
  [ -z "$FLEET_MW_DIR" ] || rm -rf "$FLEET_MW_DIR"
}
fleet_master_watch_wait() {
  # Wait for the child just put in the background. `wait` returns at a signal,
  # so the TERM of the job's end is taken at once whatever the child is doing.
  local rc=0
  FLEET_MW_CHILD=$!
  wait "$FLEET_MW_CHILD" || rc=$?
  FLEET_MW_CHILD=""
  return "$rc"
}
fleet_master_watch() {
  # fleet_master_watch <lane> <job pid> <job fingerprint> [<run dir>] — the
  # observer child of a launcher or a re-entering tick. Every period it offers
  # the run to the resident observer first and ends when that took it. While it
  # is refused — no python3, no observer, the switch, an old copy — the child
  # goes on for as long as that process is alive: the master stage every period,
  # and a repair run when a pending repair record is there and a repair seat is
  # free. The lane `-` is no lane: the observer reads, and starts no repair run.
  # WHY A RUN IS REFUSED IS THE OBSERVER'S TO SAY; only the program and the file
  # are looked for here.
  local lane="$1" jpid="$2" jfp="$3" rd="${4:-}" d opid ofp mt rp="" rfp="" log py
  case "$lane" in -) ;; ''|-*|*[!a-z0-9-]*|sensor) fleet_usage "master-watch <id> <잡 pid> <잡 지문> — 레인 id 형식이 아니다: $lane" ;; esac
  case "$jpid" in ''|*[!0-9]*) fleet_usage "master-watch <id> <잡 pid> <잡 지문> — 잡 pid 가 숫자가 아니다: $jpid" ;; esac
  [ -n "$jfp" ] || fleet_usage "master-watch <id> <잡 pid> <잡 지문> — 지문이 비었다"
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다"
  mkdir -p "$(fleet_master_dir)"
  d="$(fleet_master_dir)/watch.$jpid"
  if ! mkdir "$d" 2>/dev/null; then
    opid=$(sed -n '1p' "$d/owner" 2>/dev/null | tr -d '[:space:]' || true); ofp=$(sed -n '2p' "$d/owner" 2>/dev/null || true)
    mt=$(fleet_mtime "$d")
    if { [ -n "$opid" ] && cc_holder_is_live "$opid" "$ofp"; } \
       || { [ -z "$opid" ] && [ -n "$mt" ] && [ $(( $(fleet_master_real_now) - mt )) -lt 10 ]; }; then
      fleet_log "master-watch $lane: 잡 $jpid 의 관측 자식이 이미 있다"
      return 0
    fi
    rm -rf "$d"
    mkdir "$d" 2>/dev/null || return 0
  fi
  FLEET_MW_DIR="$d"
  trap 'fleet_master_watch_exit' EXIT
  trap 'exit 143' TERM INT
  printf '%s\n%s\n' "$$" "$(cc_proc_fingerprint "$$")" | fleet_write_atomic "$d/owner"
  log="$(fleet_master_dir)/repair-run.$jpid.log"
  py=$(PATH="/usr/bin:/bin:$PATH" command -v python3 2>/dev/null || true)
  [ -f "$FLEET_DIR/observer.py" ] || py=""
  while cc_holder_is_live "$jpid" "$jfp"; do
    if [ -n "$py" ]; then
      "$py" "$FLEET_DIR/observer.py" adopt --run-dir "$rd" --job master -- "$lane" &
      if fleet_master_watch_wait; then
        fleet_log "master-watch $lane: 관측 데몬이 이 런을 맡았다 — 관측 자식을 끝낸다"
        return 0
      fi
    fi
    ( fleet_master_stage ) &
    fleet_master_watch_wait || true
    cc_holder_is_live "$jpid" "$jfp" || break
    if fleet_repair_waiting "$lane" && ! { [ -n "$rp" ] && cc_holder_is_live "$rp" "$rfp"; }; then
      fleet_master_repair_launch "$lane" "$jpid" "$log"
      rp="$FLEET_REPAIR_CHILD"; rfp=$(cc_proc_fingerprint "$rp")
      printf '%s\n%s\n' "$rp" "$rfp" | fleet_write_atomic "$d/launch"
    fi
    sleep "$(fleet_master_interval)" &
    fleet_master_watch_wait || true
  done
  return 0
}

fleet_master_watch_stop() {
  # fleet_master_watch_stop <job pid> — end that job's observer child, and give
  # a repair run it had just started the time to claim or give up: a claim
  # made after the job's last look must still be waited for.
  local d pid fp lp="" lfp="" n=0
  d="$(fleet_master_dir)/watch.$1"
  # Either file may be absent — a job whose tick started no observer child, or
  # a child that launched nothing — and an absent file reads as empty.
  pid=$(sed -n '1p' "$d/owner" 2>/dev/null | tr -d '[:space:]' || true); fp=$(sed -n '2p' "$d/owner" 2>/dev/null || true)
  lp=$(sed -n '1p' "$d/launch" 2>/dev/null | tr -d '[:space:]' || true); lfp=$(sed -n '2p' "$d/launch" 2>/dev/null || true)
  if [ -n "$pid" ] && cc_holder_is_live "$pid" "$fp"; then
    kill -TERM "$pid" 2>/dev/null || true
    while cc_pid_exists "$pid" && [ "$n" -lt 50 ]; do sleep 0.2; n=$(( n + 1 )); done
  fi
  n=0
  if [ -n "$lp" ]; then
    while cc_holder_is_live "$lp" "$lfp" && [ -z "$(fleet_busy_repair_live "$1")" ] \
          && [ "$n" -lt $(( (FLEET_BACKLOG_LOCK_WAIT_SECONDS + 20) * 5 )) ]; do
      sleep 0.2; n=$(( n + 1 ))
    done
  fi
  return 0
}

fleet_job_wait_repairs() {
  # For a process launchd tears down with its group and that has an observer
  # child in it — a tick that re-entered a run, or a launcher in a job's
  # foreground: wait while a repair marker naming this process is alive, then
  # stop the observer child, then look once more under the lock — a claim the
  # child made between the last look and its stop is waited for too. A detached
  # repair run leaves the group at its launch and is not waited for; what this
  # waits out is the hand-over to it. At most FLEET_REPAIR_WAIT_MAX_SECONDS in
  # all.
  local start live
  start=$(fleet_master_real_now)
  while :; do
    while [ -n "$(fleet_busy_repair_live "$$")" ]; do
      if [ $(( $(fleet_master_real_now) - start )) -ge "$FLEET_REPAIR_WAIT_MAX_SECONDS" ]; then
        fleet_log "job $$: 수리 런을 ${FLEET_REPAIR_WAIT_MAX_SECONDS}초 기다렸다 — 기다림을 끝낸다"
        fleet_master_watch_stop "$$"
        return 0
      fi
      sleep 1
    done
    fleet_master_watch_stop "$$"
    live=""
    if fleet_backlog_lock; then live=$(fleet_busy_repair_live "$$"); fleet_backlog_unlock; fi
    [ -n "$live" ] || return 0
  done
}

fleet_repair_run() {
  # fleet_repair_run <lane> <job pid> — claim one repair record for this lane
  # and start its launcher. Started by the observer child of the process
  # <job pid>; the run outlives both.
  local lane="$1" jpid="$2" inv dirs home
  case "$lane" in ''|-*|*[!a-z0-9-]*|sensor) fleet_usage "repair-run <id> <잡 pid> — 레인 id 형식이 아니다: $lane" ;; esac
  case "$jpid" in ''|*[!0-9]*) fleet_usage "repair-run <id> <잡 pid> — 잡 pid 가 숫자가 아니다: $jpid" ;; esac
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다"
  mkdir -p "$PACE_ROOT"
  inv=$(fleet_inventory_json)
  dirs=$(fleet_dirs_json "$inv")
  home=$(printf '%s' "$inv" | jq -r --arg i "$lane" '.accounts[] | select(.id == $i) | .config_dir')
  if [ -z "$home" ]; then fleet_log "repair-run $lane: 인벤토리에 그 레인이 없다"; return 0; fi
  trap 'fleet_backlog_unlock; fleet_busy_drop' EXIT
  fleet_repair_claim "$lane" "$jpid" "$inv" "$dirs" "$home" || return 0
  fleet_launch_spawn "$FLEET_CLAIM_ID" "$FLEET_CLAIM_RUN_ID" v1 "$PACE_ROOT/busy/$lane" 무인 복구
  fleet_busy_drop
}

# ---------------------------------------------------------------------------
# THE LAUNCHER — `fleet.sh launch-exec <record id>`, the process a started run
# belongs to.
#
# launchd ends a dispatch job's process group with the job, so a run in it would
# hold the job open for hours or die with it. The job therefore flips the record
# to `dispatched`, releases the lock and starts this subcommand cut off from its
# own lineage; what the job hands over is the one thing that says who starts
# the run — the `busy/` marker of an unattended record, the run's re-entry lock
# of a person's. The job ends once the launcher holds it.
#
# THE RECORD IS THE HAND-OVER'S ARGUMENT. The launcher reads everything it
# starts from the `dispatched` record of that id, so nothing it needs passes
# through a command line or the environment but the pid it takes over from.
# ---------------------------------------------------------------------------

fleet_launch_owner() { sed -n '1s/ .*//p' "$1/owner" 2>/dev/null || true; }

fleet_launch_handed() {
  # fleet_launch_handed <v1|v2> <marker stem or lock dir> <launcher pid> — rc 0
  # when the launcher holds what the job handed over.
  local o
  if [ "$1" = v1 ]; then [ -e "$2.$3" ]; return; fi
  o=$(fleet_launch_owner "$2")
  [ "$o" != "$$" ]
}

FLEET_LAUNCH_PASSED=""
fleet_launch_spawn() {
  # fleet_launch_spawn <record id> <run id> <v1|v2> <marker stem or lock dir>
  # <class> <origin> — start the launcher of a `dispatched` record and wait up
  # to FLEET_LAUNCH_MARKER_WAIT_SECONDS for it to take over. A launcher that
  # takes nothing over leaves the record and the lock where they are: a v2
  # record is put back by `fleet_dispatch_reclaim` once this process is gone.
  #
  # ON A HOST THAT CANNOT DETACH the launcher runs in this process's foreground,
  # which is said in the admission rows. The run is then tied to the job, but it
  # starts.
  local id="$1" run="$2" kind="$3" what="$4" class="$5" origin="$6" pid="" rc=0 n=0
  FLEET_LAUNCH_PASSED=1
  mkdir -p "$PACE_ROOT/log"
  pid=$(export FLEET_LAUNCH_FROM="$$"
        cc_detach_exec "$PACE_ROOT/log/launch-$run.out" "$PACE_ROOT/log/launch-$run.err" \
          bash "$FLEET_DIR/fleet.sh" launch-exec "$id") || rc=$?
  case "$pid" in ''|*[!0-9]*) rc=1 ;; esac
  if [ "$rc" != 0 ]; then
    fleet_log "launch: $id 의 실행기를 떼어 띄우지 못했다 — 이 작업의 전경에서 돌린다"
    if fleet_backlog_lock; then
      { fleet_admit_measure "$run" && fleet_admit_row 허락 "$run" "$class" "$origin" 전경기동; } \
        || fleet_log "launch: $id 의 전경기동 행을 쓰지 못했다"
      fleet_backlog_unlock
    fi
    FLEET_LAUNCH_FROM="$$" FLEET_LAUNCH_ATTACHED=1 bash "$FLEET_DIR/fleet.sh" launch-exec "$id" \
      || fleet_log "launch: $id 의 전경 실행기가 실패했다 (rc=$?)"
    return 0
  fi
  while ! fleet_launch_handed "$kind" "$what" "$pid" && cc_pid_exists "$pid" \
        && [ "$n" -lt $(( FLEET_LAUNCH_MARKER_WAIT_SECONDS * 5 )) ]; do
    sleep 0.2; n=$(( n + 1 ))
  done
  fleet_log "launch: $id 의 실행기 pid $pid — 로그 $PACE_ROOT/log/launch-$run.err"
}

fleet_launch_record() {
  # fleet_launch_record <record id> — the `dispatched` record of that id,
  # verbatim; the latest dispatched when there are several. No size limit: the
  # record was in it when it was claimed, and the claim's own fields may have
  # put it over.
  local f="$PACE_ROOT/backlog.jsonl"
  [ -r "$f" ] || return 0
  jq -nrR --arg v1 "$FLEET_BACKLOG_SCHEMA" --arg v2 "$FLEET_BACKLOG_SCHEMA_V2" --arg id "$1" '
    [inputs | . as $line | (fromjson? // null)
     | select(type == "object" and (.schema == $v1 or .schema == $v2) and .status == "dispatched"
              and ((.id // "?") | tostring) == $id)
     | {line: $line, at: ((.dispatched_at // "") | tostring)}]
    | sort_by(.at) | .[-1].line // empty' "$f" 2>/dev/null || true
}

fleet_launch_exec() {
  # fleet_launch_exec <record id> — FLEET_LAUNCH_FROM is the pid that hands the
  # run over, FLEET_LAUNCH_ATTACHED is set when that process waits for this one.
  local id="$1" from="${FLEET_LAUNCH_FROM:-}" attached="${FLEET_LAUNCH_ATTACHED:-}" line
  unset FLEET_LAUNCH_FROM FLEET_LAUNCH_ATTACHED
  [ -n "$id" ] || fleet_usage "launch-exec <기록 id>"
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다"
  line=$(fleet_launch_record "$id")
  if [ -z "$line" ]; then fleet_log "launch-exec: $id 의 dispatched 기록이 없다 — 기동하지 않는다"; return 0; fi
  # The lane the master observer child starts repair runs for; `-` is none.
  FLEET_LANE=$(printf '%s' "$line" | jq -r '.dispatched_lane // "-" | tostring | if . == "" then "-" else . end')
  if [ "$(printf '%s' "$line" | jq -r '.schema')" = "$FLEET_BACKLOG_SCHEMA_V2" ]; then
    fleet_launch_router "$line" "$from"
  else
    fleet_launch_fixed "$line" "$attached"
  fi
}

fleet_launch_fixed() {
  # fleet_launch_fixed <dispatched line> <attached> — an unattended record or a
  # repair record: this process's marker, then the run through `run.sh`.
  local line="$1" attached="$2" lane="$FLEET_LANE" orig manifest run_id wt inv home lend=0 kind=""
  orig=$(printf '%s' "$line" | jq -c '.status = "pending" | del(.dispatched_lane, .dispatched_at)')
  manifest=$(printf '%s' "$line" | jq -r '.manifest_path // empty')
  run_id=""; wt=""
  if [ -r "$manifest" ]; then
    run_id=$(fleet_manifest_field "$manifest" run-id)
    wt=$(fleet_manifest_field "$manifest" origin-worktree)
  fi
  inv=$(fleet_inventory_json)
  home=$(printf '%s' "$inv" | jq -r --arg i "$lane" '.accounts[]? | select(.id == $i) | .config_dir' 2>/dev/null || true)
  trap 'fleet_backlog_unlock; fleet_busy_drop' EXIT
  if [ -z "$home" ] || [ -z "$run_id" ]; then
    fleet_backlog_rewrite_locked "$line" "$orig" || fleet_log "launch-exec $lane: pending 되돌림이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_log "launch-exec $lane: 레인의 계정이나 매니페스트를 읽지 못했다 — 기동하지 않는다"
    return 0
  fi
  if fleet_lend_ids "$inv" | jq -e --arg l "$lane" 'any(.[]; . == $l)' >/dev/null 2>&1; then lend=1; fi
  kind=$(printf '%s' "$line" | jq -r '.kind // empty')
  if [ "$kind" = "$FLEET_REPAIR_KIND" ]; then
    fleet_busy_write "$lane" "$run_id" "$$" || fleet_log "launch-exec $lane: 수리 표지를 쓰지 못했다"
  else
    fleet_busy_write "$lane" "$run_id" || fleet_log "launch-exec $lane: 실행 표지를 쓰지 못했다"
  fi
  fleet_run_record "$lane" "$home" "$orig" "$line" "$manifest" "$run_id" "$wt" "$lend"
  fleet_busy_drop
  # In a job's foreground the observer child's repair runs are in the job's
  # process group and end with it, so they are waited for.
  [ -z "$attached" ] || fleet_job_wait_repairs
  return 0
}

fleet_launch_take_lock() {
  # fleet_launch_take_lock <lock dir> <pid it comes from> — the run's re-entry
  # lock, from the job that handed it over or, when that job is gone, as any
  # other claimer takes it.
  if [ -n "$2" ] && [ "$(fleet_launch_owner "$1")" = "$2" ]; then
    printf '%s %s\n' "$$" "$(cc_proc_fingerprint "$$")" | fleet_write_atomic "$1/owner" 2>/dev/null || return 1
    [ "$(fleet_launch_owner "$1")" = "$$" ]
    return
  fi
  fleet_reentry_lock "$1"
}
fleet_launch_drop_lock() {
  # fleet_launch_drop_lock <lock dir> — release it only while it is this
  # process's.
  [ "$(fleet_launch_owner "$1")" != "$$" ] || fleet_reentry_unlock "$1"
}

fleet_run_ledger() {
  # fleet_run_ledger <manifest> <run id> — where that run's ledger is: beside
  # the main worktree of the manifest's `origin-worktree`, else in that
  # worktree, else beside the manifest.
  local wt lb=""
  wt=$(fleet_manifest_field "$1" origin-worktree)
  if [ -n "$wt" ]; then
    lb=$( { cd "$wt" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null; } || true)
    [ -z "$lb" ] || lb=$(dirname "$lb")
  fi
  printf '%s/docs/pipeline-run/%s.md' "${lb:-${wt:-${1%/docs/pipeline-run/*}}}" "$2"
}

fleet_launch_stood() {
  # fleet_launch_stood <run dir> <ledger> — rc 0 when that start is over and is
  # not to be made again: a shift was launched, the run ended, or the first
  # shift stopped on an account-failover wait, which the re-entry resumes.
  local n
  n=$(fleet_reentry_launches "$2")
  [ "${n:-0}" -gt 0 ] || [ -e "$1/done" ] || cc_failover_waiting_now "$2"
}

fleet_launch_failed_line() {
  # fleet_launch_failed_line <dispatched line> — that record after a failed
  # start: back in the queue once, parked `launch-failed` the second time.
  printf '%s' "$1" | jq -c '
    .launch_attempts = ((.launch_attempts | if type == "number" then . else 0 end) + 1)
    | del(.dispatched_lane, .dispatched_at)
    | if .launch_attempts >= 2 then .status = "parked" | .park_reason = "launch-failed" else .status = "pending" end'
}

fleet_launch_router() {
  # fleet_launch_router <dispatched line> <pid it comes from> — a person's
  # record: the run a seat would start, through the same `router-shift` chain.
  # IN THIS ORDER, under the run's re-entry lock to the end of the chain:
  #
  #   1. the ledger stub and one snapshot with the launch values, which makes
  #      the run directory. A snapshot that fails or leaves no `ledger-path` is
  #      a manifest the gate refuses: the first shift would be refused too;
  #   2. `seat-session`, the session that opened the kickoff, which the approval
  #      banner names;
  #   3. `host-started`, `ends-on-done` and `seat-call`, because the gate writes
  #      neither of the last two on a call that carries the re-entry marker;
  #   4. the watcher and the poller, then the chain with first reason `상한`.
  #
  # THE RE-ENTRY MARKER GOES ON THE GATE CALLS ALONE AND IS NEVER EXPORTED: a
  # watcher that inherited it would put no approval on the waiting list, and
  # the approval banner would not appear.
  #
  # A start that launched no shift takes back what it made, so that no boot-time
  # re-entry picks up a run the queue is about to start again.
  local line="$1" id lk ledger base rc=0 new seat class auth tr tab pdir ok=0
  local S_RD S_FRESH=0 S_LP="" S_STUB=""
  local R_HOME R_GATE R_MAN R_WT R_MARK R_TGT R_CP R_SF
  tab=$(printf '\t')
  id=$(printf '%s' "$line" | jq -r '.id')
  R_MAN=$(printf '%s' "$line" | jq -r '.manifest_path')
  R_HOME=$(printf '%s' "$line" | jq -r '.home'); R_HOME=${R_HOME%/}
  auth=$(printf '%s' "$line" | jq -r '.authorized_at // empty')
  class=$(printf '%s' "$line" | jq -r '.class // empty')
  seat=$(printf '%s' "$line" | jq -r '.seat_session // "-"')
  R_MARK="$id@admitted"
  [ "$(printf '%s' "$line" | jq -r '.origin // empty')" != "후속" ] || R_MARK="$id@successor"
  lk="$(fleet_reentry_dir)/$id.lock"
  mkdir -p "$(fleet_reentry_dir)"
  if ! fleet_launch_take_lock "$lk" "$2"; then
    fleet_log "launch-exec: $id 의 재진입 잠금을 넘겨받지 못했다 — 기동하지 않는다"
    return 0
  fi
  FLEET_LAUNCH_LOCK="$lk"
  trap 'fleet_backlog_unlock; fleet_launch_drop_lock "$FLEET_LAUNCH_LOCK"' EXIT
  if ! grep -qxF -- "$line" "$PACE_ROOT/backlog.jsonl" 2>/dev/null; then
    fleet_log "launch-exec: $id 의 기록이 더는 dispatched 가 아니다 — 기동하지 않는다"
    return 0
  fi
  S_RD="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$id"
  base=${R_MAN%/docs/pipeline-run/*}
  R_WT=$(fleet_manifest_field "$R_MAN" origin-worktree)
  ledger=$(fleet_run_ledger "$R_MAN" "$id")
  if [ -z "$R_WT" ] || [ -d "$R_WT" ]; then
    R_WT="${R_WT:-$base}"
    if fleet_launch_router_prepare; then ok=1; fi
  else
    fleet_log "launch-exec: $id 매니페스트의 origin-worktree 가 없다"
  fi
  if [ "$ok" = 1 ]; then
    fleet_log "launch-exec: $id 기동 — 사유 상한 로 교대를 부른다 (레인 $R_HOME)"
    fleet_shift_chain "$FLEET_LANE" "$S_RD" "$ledger" "$pdir" 상한 || rc=$?
    fleet_log "launch-exec: $id 사슬 종료 — 마지막 rc=$rc, 최신 handoff $(fleet_reentry_latest_handoff "$ledger" || true)"
    # 5: the chain ended on an approval a person gives.
    if [ "$rc" = 5 ] || fleet_launch_stood "$S_RD" "$ledger"; then
      new=$(printf '%s' "$line" | jq -c '.status = "done"')
      fleet_backlog_rewrite_locked "$line" "$new" || fleet_log "launch-exec: $id 의 done 재작성이 실패했다 (rc=$?)"
      return 0
    fi
  fi
  fleet_successor_undo
  new=$(fleet_launch_failed_line "$line")
  fleet_backlog_rewrite_locked "$line" "$new" || fleet_log "launch-exec: $id 의 기동 실패 재작성이 실패했다 (rc=$?)"
  fleet_log "launch-exec: $id 의 교대가 뜨지 않았다 — 기록 상태 $(printf '%s' "$new" | jq -r '.status')"
}

fleet_launch_router_prepare() {
  # Steps 1 to 4 of fleet_launch_router up to the chain, on its variables. rc 1
  # when the run cannot be started; what was made is the caller's to take back.
  local rc=0
  if [ ! -e "$ledger" ]; then
    S_STUB="$ledger"
    mkdir -p "$(dirname "$ledger")" || return 1
    printf '# 파이프라인 런 %s\n\n런 id: %s · 파견 레인: %s · 파견 시각: %s\n' "$id" "$id" "$FLEET_LANE" "$(fleet_iso "$(fleet_now)")" > "$ledger" || return 1
  fi
  [ -e "$S_RD/ledger-path" ] || S_LP="$S_RD/ledger-path"
  ( cd "$R_WT" 2>/dev/null || cd "$base" || exit 1
    CC_RUN_LAUNCH_RUN_ID="$id" CC_RUN_LAUNCH_AUTHORIZED_AT="$auth" CC_RUN_LAUNCH_CLASS="$class" \
    CLAUDE_CONFIG_DIR="$R_HOME" CC_PIPELINE_REENTRY="$R_MARK" \
      bash "$FLEET_DIR/gate.sh" snapshot --manifest "$R_MAN" ) >/dev/null < /dev/null || rc=$?
  if [ "$rc" != 0 ] || [ ! -s "$S_RD/ledger-path" ]; then
    fleet_log "launch-exec: $id 의 스냅샷이 런 디렉터리를 만들지 못했다 (rc=$rc)"
    return 1
  fi
  if [ -n "$seat" ] && [ "$seat" != "-" ]; then
    printf '%s\n' "$seat" | fleet_write_atomic "$S_RD/seat-session" \
      || fleet_log "launch-exec: $id 의 seat-session 을 쓰지 못했다 — 승인 배너가 좌석 세션을 적지 못한다"
  fi
  if [ ! -f "$S_RD/seat-call" ]; then
    S_FRESH=1
    # The copy the run runs now, asked of the pin's own reader: the call that
    # opened the run may already have moved it to a newer release. A run with no
    # copy of its own is called through this one.
    # shellcheck source=/dev/null
    R_GATE=$( . "$FLEET_DIR/pin.sh" 2>/dev/null && pin_hop_target "$S_RD" "$FLEET_DIR" ) || R_GATE="$FLEET_DIR"
    R_GATE="$R_GATE/gate.sh"
    tr=$(fleet_successor_target_row "$R_MAN")
    R_TGT=${tr%%"$tab"*}; R_CP=${tr#*"$tab"}
    [ -n "$R_CP" ] && [ "$R_CP" != "$tr" ] || R_CP=머지
    if [ -z "$R_TGT" ]; then
      fleet_log "launch-exec: $id 매니페스트에 대상 행이 없다"
      return 1
    fi
    if ! { printf '1\n' | fleet_write_atomic "$S_RD/host-started" \
        && printf '1\n' | fleet_write_atomic "$S_RD/ends-on-done" \
        && printf 'manifest=%s\ntarget=%s\ngate=%s\ncutpoint=%s\nsurface=%s\n' \
             "$R_MAN" "$R_TGT" "$R_GATE" "$R_CP" 워크트리쓰기 | fleet_write_atomic "$S_RD/seat-call"; }; then
      fleet_log "launch-exec: $id 의 좌석 표지를 쓰지 못했다"
      return 1
    fi
  fi
  R_GATE=$(sed -n 's/^gate=//p' "$S_RD/seat-call" | tail -1)
  R_TGT=$(sed -n 's/^target=//p' "$S_RD/seat-call" | tail -1)
  R_CP=$(sed -n 's/^cutpoint=//p' "$S_RD/seat-call" | tail -1)
  R_SF=$(sed -n 's/^surface=//p' "$S_RD/seat-call" | tail -1)
  pdir=$(dirname "$R_GATE")
  fleet_reentry_watchers "$pdir" "$S_RD" "$ledger"
}

# ---------------------------------------------------------------------------
# A PERSON'S RECORD IN THE DISPATCH TICK
# ---------------------------------------------------------------------------

fleet_backlog_park() {
  # fleet_backlog_park <lane> <id> <line> <reason> — park that record. Under the
  # lock.
  local new
  new=$(printf '%s' "$3" | jq -c --arg r "$4" '.status = "parked" | .park_reason = $r | del(.dispatched_lane, .dispatched_at)')
  fleet_backlog_rewrite "$3" "$new" || fleet_log "dispatch $1: $2 의 park 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
  fleet_log "dispatch $1: $2 park — $4"
}

fleet_dispatch_reclaim() {
  # fleet_dispatch_reclaim <lane> — settle the v2 records whose launcher died:
  # `dispatched` for longer than FLEET_ADMIT_HOLD_SECONDS and the run's re-entry
  # lock held by nobody alive. The run's own files say how far it got. Under
  # the lock.
  local lane="$1" lines line id man rd ledger lk new
  local S_RD S_FRESH S_LP S_STUB
  lines=$(fleet_backlog_jq '
    fl_records[] | select(.r.schema == $v2 and .r.status == "dispatched"
      and (([(.r.dispatched_at | tostring | fl_iso_epoch)?] | .[0] // 0) + $hold) < $now) | .line' \
    --argjson now "$(fleet_now)" --argjson hold "$FLEET_ADMIT_HOLD_SECONDS" || true)
  [ -n "$lines" ] || return 0
  mkdir -p "$(fleet_reentry_dir)"
  while IFS= read -r line <&4; do
    id=$(printf '%s' "$line" | jq -r '.id | tostring')
    [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
    lk="$(fleet_reentry_dir)/$id.lock"
    fleet_reentry_lock "$lk" || continue
    man=$(printf '%s' "$line" | jq -r '.manifest_path // empty')
    rd="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$id"
    ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null || true)
    if [ -z "$ledger" ] && [ -r "$man" ]; then ledger=$(fleet_run_ledger "$man" "$id"); fi
    if fleet_launch_stood "$rd" "$ledger"; then
      new=$(printf '%s' "$line" | jq -c '.status = "done"')
    else
      S_RD="$rd"; S_FRESH=1; S_LP="$rd/ledger-path"; S_STUB="$ledger"
      fleet_successor_undo
      new=$(fleet_launch_failed_line "$line")
    fi
    fleet_backlog_rewrite "$line" "$new" || fleet_log "dispatch $lane: $id 의 정리 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_reentry_unlock "$lk"
    fleet_log "dispatch $lane: $id 의 실행기가 죽었다 — 기록 상태 $(printf '%s' "$new" | jq -r '.status')"
  done 4<<EOF
$lines
EOF
}

fleet_dispatch_router() {
  # fleet_dispatch_router <lane> <head line> — start the person's record at the
  # head of the queue, on whichever lane's tick finds it. Called with the
  # backlog lock held. rc 0 when the tick ends here, the lock released; rc 1
  # when this record cannot be started this tick for a reason of its own, the
  # lock still held, and the next head is looked at.
  #
  # THE RUN'S RE-ENTRY LOCK IS TAKEN HERE and handed to the launcher, so no
  # boot-time re-entry and no other tick starts the same run beside it.
  #
  # A FOLLOW-UP IS CLAIMED FROM ITS SOURCE'S RECORD before it starts, as the
  # host claims one it starts itself: `successor.sh started` once, and one line
  # in the source's `start.launches` for every start. A re-kickoff that took over
  # a source which had not ended has nothing to claim there, and goes straight
  # to the admission.
  #
  # `계정없음` IS A REASON OF THE RECORD'S OWN: which accounts count depends on
  # who started the run, so the next head may still start. The memory pressure
  # and an old copy hold for every head alike and end the tick.
  local lane="$1" head="$2" id man origin class kind park src sbase rec up="" lk line n rc=0
  id=$(printf '%s' "$head" | jq -r '.id | tostring')
  man=$(printf '%s' "$head" | jq -r '.manifest_path // empty')
  origin=$(printf '%s' "$head" | jq -r '.origin // empty')
  class=$(printf '%s' "$head" | jq -r '.class // empty')
  park=$(fleet_dispatch_park_reason "$head")
  if [ -z "$park" ]; then
    if ! [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "$(fleet_manifest_field "$man" run-id)" != "$id" ]; then
      park=manifest-missing
      fleet_log "dispatch $lane: 매니페스트의 run-id 가 기록 id $id 와 다르다: $man"
    fi
  fi
  if [ -n "$park" ]; then
    fleet_backlog_park "$lane" "$id" "$head" "$park"
    fleet_backlog_unlock
    return 0
  fi
  mkdir -p "$(fleet_reentry_dir)"
  lk="$(fleet_reentry_dir)/$id.lock"
  if ! fleet_reentry_lock "$lk"; then
    fleet_log "dispatch $lane: $id 는 다른 기동이나 재진입이 쥐고 있다 — 이번 틱은 넘긴다"
    return 1
  fi
  case "$origin" in
    후속|재킥)
      src=$(printf '%s' "$head" | jq -r '.source // empty')
      sbase=$(printf '%s' "$head" | jq -r '.successor_base // empty')
      rec="$PACE_ROOT/successor/$src/record.json"
      if [ "$origin" = "후속" ] && fleet_successor_off; then
        fleet_reentry_unlock "$lk"
        fleet_log "dispatch $lane: successor.off 가 있다 — 후속 $id 는 넘긴다"
        return 1
      fi
      if [ "$origin" = "재킥" ] && fleet_successor_unopened "$src"; then :
      elif [ "$(jq -r '[.["상태"] // "", .["후속"] // ""] | join("/")' "$rec" 2>/dev/null || true)" != "열었음/$id" ] \
        || ! fleet_successor_current "$src" "$id"; then
        fleet_backlog_park "$lane" "$id" "$head" successor-replaced
        fleet_reentry_unlock "$lk"; fleet_backlog_unlock
        return 0
      fi
      if fleet_successor_held "$src"; then
        fleet_reentry_unlock "$lk"
        fleet_log "dispatch $lane: $id 의 원천 $src 를 다른 주체가 쥐고 있다 — 이번 틱은 넘긴다"
        return 1
      fi
      up=$(jq -r '.["기동"] // empty' "$rec" 2>/dev/null || true) ;;
  esac
  fleet_admit_measure "$id"
  fleet_admit_kind_into kind "$origin"
  if ! fleet_launch_copy_ok; then FA_VERDICT="대기"; FA_REASON=옛사본
  else fleet_admit_decide 대기열 "$kind"; fi
  if [ "$FA_VERDICT" = "대기" ]; then
    fleet_admit_row 대기 "$id" "$class" 대기열 "$FA_REASON" || fleet_log "dispatch $lane: $id 의 판정 행을 쓰지 못했다"
    line=$(printf '%s' "$head" | jq -c --arg at "$(fleet_iso "$FA_NOW")" \
            '.last_refusal_at = $at | .last_refusal_verdict = "-" | .last_refusal_clause = "admission"')
    fleet_backlog_rewrite "$head" "$line" || fleet_log "dispatch $lane: $id 의 거부 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_reentry_unlock "$lk"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(fleet_iso "$FA_NOW")" "$lane" admission "-" "$id" "$FA_REASON" >> "$PACE_ROOT/refusals.tsv"
    fleet_log "dispatch $lane: $id 거부 — 절 admission/$FA_REASON"
    [ "$FA_REASON" != "계정없음" ] || return 1
    fleet_backlog_unlock
    return 0
  fi
  if [ -n "$up" ]; then
    n=$(fleet_successor_launches "$src" "$id")
    if [ "${n:-0}" -ge 2 ]; then
      fleet_backlog_park "$lane" "$id" "$head" launch-failed
      fleet_reentry_unlock "$lk"; fleet_backlog_unlock
      return 0
    fi
    if [ "$up" = "대기" ]; then
      fleet_successor_cmd "$sbase" started --source "$src" --successor "$id" --actor 호스트 >/dev/null 2>&1 || rc=$?
      if [ "$rc" = 3 ]; then
        fleet_backlog_park "$lane" "$id" "$head" successor-replaced
        fleet_reentry_unlock "$lk"; fleet_backlog_unlock
        return 0
      fi
    fi
    # Without this line nothing would stop the host's own restarts at two.
    if [ "$rc" != 0 ] \
      || ! printf '%s\t%s\n' "$(fleet_iso "$(fleet_now)")" "$id" >> "$PACE_ROOT/successor/$src/start.launches"; then
      fleet_reentry_unlock "$lk"
      fleet_log "dispatch $lane: $src 의 기동 표시를 쓰지 못했다 (rc=$rc) — $id 는 이번 틱에 넘긴다"
      return 1
    fi
  fi
  line=$(printf '%s' "$head" | jq -c --arg l "$lane" --arg at "$(fleet_iso "$(fleet_now)")" \
          '.status = "dispatched" | .dispatched_lane = $l | .dispatched_at = $at')
  if ! fleet_backlog_rewrite "$head" "$line"; then
    fleet_reentry_unlock "$lk"; fleet_backlog_unlock
    fleet_log "dispatch $lane: $id 의 원본 줄이 없다 — 기동하지 않는다"
    return 0
  fi
  fleet_admit_row 허락 "$id" "$class" 대기열 "$FA_REASON" \
    || fleet_log "dispatch $lane: $id 의 허락 행을 쓰지 못했다 — 인구 조사가 이 런을 볼 때까지 도는 런으로 세어지지 않는다"
  fleet_backlog_unlock
  fleet_launch_spawn "$id" "$id" v2 "$lk" "$class" 대기열
  return 0
}

fleet_dispatch_idle() {
  # rc 0 when a tick has nothing to do on ANY lane, so no account has to be read
  # to know it: no open record in the queue — an unattended one, a person's or a
  # repair — no follow-up that waits for a session or a start, and no person's
  # `dispatched` record whose launcher is dead, whatever its age. Anything that
  # cannot be read is something to do.
  local ids id lk pid fp
  ids=$(fleet_backlog_jq '
    fl_records as $all
    | if any($all[]; fl_open) then "-"
      else ($all[] | select(.r.schema == $v2 and .r.status == "dispatched") | .r.id | tostring) end') || return 1
  [ "$ids" != "-" ] || return 1
  while IFS= read -r id; do
    # The reclaim passes over an id of another form, and so does this.
    [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || continue
    # The rule of fleet_reentry_lock, without taking the lock: an owner line not
    # written yet is a claim being taken this instant.
    lk="$(fleet_reentry_dir)/$id.lock"
    [ -d "$lk" ] || return 1
    [ -f "$lk/owner" ] || continue
    pid=$(sed -n '1s/ .*//p' "$lk/owner" 2>/dev/null || true)
    fp=$(sed -n '1s/^[^ ]* //p' "$lk/owner" 2>/dev/null || true)
    { [ -n "$pid" ] && cc_holder_is_live "$pid" "$fp"; } || return 1
  done <<EOF
$ids
EOF
  fleet_successor_off || { ids=$(fleet_successor_due any) && [ -z "$ids" ]; }
}

fleet_dispatch() {
  local lane="$1" home state verdict head rec id line clause="" detail="-" park probe rc=0 occ
  local manifest run_id run_dir now iso inv dirs ctx why rec_dir other census res skip
  local lend_ids lend leases seen origin="" verdict_row="" reason=""
  command -v jq >/dev/null 2>&1 || fleet_die "jq 가 없습니다"
  # (1) THE ID. A malformed id is a usage error, not a lane: it can never have
  #     been rendered into a label.
  case "$lane" in
    ''|-*|*[!a-z0-9-]*|sensor) fleet_usage "레인 id 형식이 아니다: $lane — 소문자·숫자·하이픈, 첫 글자는 소문자나 숫자, sensor 제외" ;;
  esac
  mkdir -p "$PACE_ROOT"
  now=$(fleet_now); iso=$(fleet_iso "$now")
  # The lane `fleet_start_watch` starts this job's master observer child for.
  FLEET_LANE="$lane"
  # What a seat asking for admission reads to know that somebody serves the
  # queue, and the census the admissions of this tick are judged on.
  fleet_dispatch_mark_write
  fleet_census_refresh

  # (1b) BOOT-TIME RE-ENTRY, BEFORE ELIGIBILITY AND THE BACKLOG LOCK. The
  #      eligibility below is for a new run on this label's account, and a run
  #      this boot cut is re-entered on its own recorded lane whatever this
  #      label's state; the backlog lock and its EXIT trap must not wrap a call
  #      that runs for hours. A tick that re-entered a run starts no backlog
  #      head.
  if fleet_reentry_tick "$lane"; then
    fleet_log "dispatch $lane: 이번 틱은 재진입을 돌렸다 — 백로그는 다음 틱에 본다"
    fleet_job_wait_repairs
    return 0
  fi

  # (1c) THE MASTER STAGE, after the re-entry branch and before eligibility: a
  #      lane that may not start anything this tick still keeps the base-branch
  #      readings fresh. Its own subshell, so its lock and trap stay its own.
  ( fleet_master_stage ) || fleet_log "dispatch $lane: master 단계가 실패했다 (rc=$?)"

  # (1d) THE FOLLOW-UP SCAN, after the master stage and before eligibility. It
  #      calls no model, so a label that may not start anything this tick still
  #      records every judgment the rules settle.
  fleet_successor_scan "$lane" || true

  # (1e) NOTHING TO DO ON ANY LANE ends the tick here, before the inventory and
  #      the accounts are read. What becomes pending after this look is the next
  #      tick's. A tick that has something to do first settles the records of
  #      follow-ups that already ended, and looks again when it moved one; an
  #      idle tick spends nothing on that.
  if fleet_dispatch_idle || { fleet_successor_settle "$lane" && fleet_dispatch_idle; }; then
    fleet_log "dispatch $lane: 할 일이 없다"
    return 0
  fi

  # (2) ELIGIBILITY, BEFORE THE LOCK. A lane that may not work now takes no
  #     repair, no follow-up and no unattended record, and says so with one log
  #     line and no refusal row: that is "this lane is idle", not a verdict on
  #     the head record, and a row per tick would bury every real refusal. It
  #     still starts a person's record, which is bound to no lane.
  #     The router part is the router's own new-run predicate over a context
  #     this file builds. A lane enrolled for lending is judged over the real
  #     lease table, and does not start when that table cannot be read or the
  #     inventory cannot be routed: either way the router's lending checks
  #     cannot be made.
  inv=$(fleet_inventory_json)
  dirs=$(fleet_dirs_json "$inv")
  lend_ids=$(fleet_lend_ids "$inv")
  lend=0
  printf '%s' "$lend_ids" | jq -e --arg l "$lane" 'any(.[]; . == $l)' >/dev/null 2>&1 && lend=1
  leases=""; why=""
  if [ "$lend" = 1 ]; then leases=$(fleet_lend_leases) || why=lending-unrouted; fi
  if [ -z "$why" ]; then
    ctx=$(fleet_context "$now" "$inv" "$leases")
    why=$(fleet_reason_of "$ctx" "$dirs" "$lane")
    if [ "$why" = inventory-broken ] && fleet_lend_lane_raw "$lane"; then why=lending-unrouted; fi
  fi
  home=$(printf '%s' "$inv" | jq -r --arg i "$lane" '.accounts[]? | select(.id == $i) | .config_dir' 2>/dev/null || true)

  # The verdict, the capacity and the burn come from the sensor. Missing,
  # stale or foreign-schema state is no verdict, which is 유지. They are said in
  # the log and in a refusal row, and refuse nothing. The 5h window does NOT
  # come from here.
  state=$(fleet_state_read "$FLEET_STATE_STALE_SECONDS" || true)
  [ -n "$state" ] || state='null'
  verdict=$(printf '%s' "$state" | jq -r '.verdict // "유지"')

  # (3) THE CLAIM IS ONE CRITICAL SECTION: head selection, the park and
  # refusal rewrites, the admission, the run markers and the `dispatched` flip
  # all happen under `backlog.lock`, so no other process can pick the same
  # head between this lane's read and its flip.
  # Every exit from the section releases the lock, and the EXIT trap covers a
  # `fleet_die` inside it; the same trap removes this process's own marker,
  # whichever way the job ends. The lock is released before the launcher
  # starts: the claim is seconds and the run is hours.
  trap 'fleet_backlog_unlock; fleet_busy_drop' EXIT
  if [ -z "$why" ]; then
    # (2b) AN IDLE LANE TAKES A PENDING REPAIR RECORD FIRST, through the repair
    #      admission and not the backlog's: the repair run has its own seat.
    if fleet_repair_claim "$lane" "$$" "$inv" "$dirs" "$home"; then
      fleet_launch_spawn "$FLEET_CLAIM_ID" "$FLEET_CLAIM_RUN_ID" v1 "$PACE_ROOT/busy/$lane" 무인 복구
      fleet_busy_drop
      return 0
    fi
    # (2c) A FOLLOW-UP JUDGMENT SESSION OR START, when no repair record was
    #      there: only this label's backlog waits a tick for it.
    if fleet_successor_work "$lane" "$home"; then
      fleet_log "dispatch $lane: 이번 틱은 후속 판정을 돌렸다 — 백로그는 다음 틱에 본다"
      return 0
    fi
  fi
  # Read whatever the queue shows now: a record can become pending after this
  # point, put back by the reclaim below or added while the lock is waited for.
  fleet_admit_signals
  fleet_admit_context "$inv" "$dirs"
  if ! fleet_backlog_lock; then
    fleet_log "dispatch $lane: backlog.lock 을 ${FLEET_BACKLOG_LOCK_WAIT_SECONDS}초 안에 잡지 못했다 — 다른 레인이 집는 중이므로 이번 틱은 시작하지 않는다"
    return 0
  fi
  fleet_dispatch_reclaim "$lane"
  # THE HEAD. A person's record is started here whatever this lane's state; one
  # that cannot be started this tick for a reason of its own is passed over. An
  # unattended head goes on below, on a lane that may take it.
  skip=""
  while :; do
    head=$(fleet_backlog_head "" "$skip")
    [ -n "$head" ] || break
    id=$(printf '%s' "$head" | jq -r '(.id // "?") | tostring')
    [ "$(printf '%s' "$head" | jq -r '.schema')" = "$FLEET_BACKLOG_SCHEMA_V2" ] || break
    rc=0
    fleet_dispatch_router "$lane" "$head" || rc=$?
    [ "$rc" = 1 ] || return 0
    skip="${skip:+$skip
}$id"
  done
  rc=0
  if [ -n "$why" ]; then
    fleet_backlog_unlock
    fleet_log "dispatch $lane: 부적격 — $why (아무것도 띄우지 않는다)"
    return 0
  fi
  if [ -z "$head" ]; then fleet_backlog_unlock; fleet_log "dispatch $lane: 백로그에 pending 레코드가 없다"; return 0; fi
  rec="$head"

  park=$(fleet_dispatch_park_reason "$rec")
  # The manifest is read here, inside the lock and before the flip, because the
  # lane-record test below needs the run directory. A manifest with no run id
  # cannot name one; it is parked as an unusable manifest rather than left
  # pending for every lane to trip on every tick.
  if [ -z "$park" ]; then
    manifest=$(printf '%s' "$rec" | jq -r '.manifest_path')
    run_id=$(fleet_manifest_field "$manifest" run-id)
    if [ -z "$run_id" ]; then
      park=manifest-missing
      fleet_log "dispatch $lane: 매니페스트에 run-id 가 없다: $manifest"
    fi
  fi
  if [ -z "$park" ]; then
    run_dir="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$run_id"
    # (4) A RUN ALREADY RECORDED ON ANOTHER ACCOUNT. The driver adopts an
    #     existing `config-dir` record without checking it against its
    #     environment, so starting this run here would split it across two
    #     accounts. Another labelled lane's home: refuse, and the head waits for
    #     its lane — eligibility moves tick by tick, parking is forever. A home
    #     no label holds, including an account that has left the label set since
    #     install (draining, disabled, config dir gone): park, because no lane
    #     would ever take it. The record is never rewritten here.
    #     A RUN RECORDED ON A LENDING HOME WITHOUT A LENDING PIN is a run a
    #     person supervised on that seat. It does not carry on as a lent run,
    #     so it parks on every lane, the lending lane included; a run this file
    #     started on the lending lane carries the pin and goes by the rule
    #     above. A head with neither record is a new run any lane may take.
    rec_dir=$(sed -n '1p' "$run_dir/config-dir" 2>/dev/null || true)
    rec_dir=${rec_dir%/}
    if [ -n "$rec_dir" ] && [ -z "$(sed -n '1p' "$run_dir/fleet-lane" 2>/dev/null || true)" ] \
       && fleet_lend_home "$inv" "$rec_dir"; then
      park=lane-record
    elif [ -n "$rec_dir" ] && [ "$rec_dir" != "${home%/}" ]; then
      other=$(fleet_label_homes_json "$inv" "$dirs" | jq -r --arg d "$rec_dir" '[.[] | select(.home == $d) | .id] | .[0] // empty')
      if [ -n "$other" ]; then clause=lane; detail=lane-mismatch
      else park=lane-record; fi
    fi
  fi
  if [ -n "$park" ]; then
    line=$(printf '%s' "$rec" | jq -c --arg r "$park" '.status = "parked" | .park_reason = $r')
    fleet_backlog_rewrite "$head" "$line" || fleet_log "dispatch $lane: $id 의 park 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_backlog_unlock
    fleet_log "dispatch $lane: $id park — $park"
    return 0
  fi

  # THE CLAUSES OF AN UNATTENDED RECORD, then the admission every new run
  # passes. On a lending lane occupancy and the 5h window fail closed, because
  # what is spent there is a person's; on every other lane a reading that cannot
  # be taken refuses nothing.
  # (5) what the sensor says, for the log: its brake with the host reading, and
  #     a capacity below the burn with no candidate left.
  if [ -z "$clause" ]; then
    seen=$(printf '%s' "$state" | jq -r '
      [(if .verdict == "제동" then "제동 \(.verdict_reason // "-") ratio=\(.host.ratio_permille // "-") ncpu=\(.host.ncpu // "-")" else empty end),
       (if .fleet_capacity != null and .burn_4h != null and .fleet_capacity < .burn_4h and .candidates_empty == true
        then "용량 \(.fleet_capacity) < 소진 \(.burn_4h)" else empty end)] | join(", ")' 2>/dev/null) || seen=""
    [ -z "$seen" ] || fleet_log "dispatch $lane: $id 는 센서 판독으로 막지 않는다 — $seen"
  fi
  if [ -z "$clause" ]; then
    # (6) ONE probe for this dispatch. The markers of dead launchers are removed
    #     on its output, and only then: an enumeration that failed names nobody
    #     dead. It closes a lending lane.
    probe=$(LANE_PROBE_HORIZON_SECONDS="$FLEET_LANE_HORIZON_SECONDS" bash "$LANE_PROBE" 2>/dev/null) || rc=$?
    if [ "$rc" != "0" ]; then
      if [ "$lend" = 1 ]; then clause=lane; detail=probe-failed
      else fleet_log "dispatch $lane: 레인 탐침이 실패했다 (rc=$rc) — 실행 표지 정리만 건너뛴다"; fi
      rc=0
    else
      census=$(printf '%s\n' "$probe" | fleet_census_parse "$inv")
      [ -n "$census" ] || census='[]'
      fleet_busy_sweep "$census"
      # (7) the same probe output, for a lending lane: its own rows, plus every
      #     row no account can be attributed to.
      if [ "$lend" = 1 ]; then
        occ=$(printf '%s' "$census" \
              | jq --arg l "$lane" 'map(select((.status == "도는중" or .status == "판정 불가") and (.lane == $l or .lane == "unknown"))) | length')
        [ "${occ:-0}" -lt "$FLEET_LANE_OCCUPANCY_MAX" ] || { clause=lane; detail=occupied; }
      fi
    fi
  fi
  if [ -z "$clause" ]; then
    # (8) the 5h window of this account's group, judged now from usage.json.
    #     Over the ceiling refuses this lane and leaves the head to another.
    #     Absent, stale or unreadable input blocks a lending lane alone. A
    #     mismatch or a bad login here means the file was republished since
    #     step 2: the same answer as an ineligible lane, reached inside the
    #     lock. A lending lane reads the lease table again here, and then asks
    #     the router's lending admission once more with the run's driver
    #     reservation counted: a refusal there is the same answer as an
    #     ineligible lane too.
    if [ "$lend" = 1 ] && ! leases=$(fleet_lend_leases); then
      fleet_backlog_unlock
      fleet_log "dispatch $lane: 부적격 — lending-unrouted (임대 표를 읽을 수 없다; 아무것도 띄우지 않는다)"
      return 0
    fi
    ctx=$(fleet_context "$(fleet_now)" "$inv" "$leases")
    res=$(fleet_cap_eval "$ctx" "$dirs" "$lane" | jq -r '.result') || res=""
    case "$res" in
      pass) ;;
      mismatch|login)
        fleet_backlog_unlock
        fleet_log "dispatch $lane: 부적격 — $res (사용량 파일이 다시 발행됐다; 아무것도 띄우지 않는다)"
        return 0 ;;
      unknown-*|'')
        if [ "$lend" = 1 ]; then clause=window; detail="${res:-unknown}"
        else fleet_log "dispatch $lane: 5시간 창을 읽지 못했다 (${res:-unknown}) — $id 를 막지 않는다"; fi ;;
      *) clause=window; detail="$res" ;;
    esac
    if [ -z "$clause" ] && [ "$lend" = 1 ]; then
      why=lending-closed
      if ctx=$(fleet_lend_driver_ctx "$ctx" "$dirs" "$lane"); then
        why=$(fleet_reason_of "$ctx" "$dirs" "$lane") || why=lending-closed
      fi
      if [ -n "$why" ]; then
        fleet_backlog_unlock
        fleet_log "dispatch $lane: 부적격 — $why (드라이버 예약을 센 대여 입장; 아무것도 띄우지 않는다)"
        return 0
      fi
    fi
  fi
  if [ -z "$clause" ]; then
    # (9) THE ADMISSION, LAST. A head another clause refused is not judged and
    # writes no admission row. A lending lane is asked for the memory pressure
    # and nothing else: its occupancy above holds it to one run, and what it
    # may spend is bounded by the router's lending checks.
    origin=대기열; [ "$lend" != 1 ] || origin=대여
    fleet_admit_measure "$run_id"
    if ! fleet_launch_copy_ok; then
      FA_VERDICT="대기" FA_REASON=옛사본
    elif [ "$lend" != 1 ]; then
      fleet_admit_decide 대기열 무인
    elif [ "$FA_SWITCH" != "꺼짐" ] && fleet_admit_critical; then
      FA_VERDICT="대기" FA_REASON="메모리위급"
    else
      FA_VERDICT=면제허락 FA_REASON=대여면제
    fi
    verdict_row="$FA_VERDICT"; reason="$FA_REASON"
    if [ "$FA_VERDICT" = "대기" ]; then
      clause=admission; detail="$FA_REASON"
      fleet_admit_row 대기 "$run_id" 무인 "$origin" "$FA_REASON" || fleet_log "dispatch $lane: $id 의 판정 행을 쓰지 못했다"
    fi
  fi
  if [ -n "$clause" ]; then
    line=$(printf '%s' "$rec" | jq -c --arg at "$iso" --arg v "$verdict" --arg c "$clause" \
            '.last_refusal_at = $at | .last_refusal_verdict = $v | .last_refusal_clause = $c')
    fleet_backlog_rewrite "$head" "$line" || fleet_log "dispatch $lane: $id 의 거부 재작성이 원본 줄을 찾지 못했다 (rc=$?)"
    fleet_backlog_unlock
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$iso" "$lane" "$clause" "$verdict" "$id" "$detail" >> "$PACE_ROOT/refusals.tsv"
    fleet_log "dispatch $lane: $id 거부 — 절 $clause/$detail (판정 $verdict)"
    return 0
  fi

  # (10) THE FLIP IS THE CLAIM. The record says which lane took it and when,
  # so a `dispatched` record can be told apart from another lane's, and a
  # failed swap means the head was taken between this lane's read and now —
  # nothing is started on it. The marker goes down before the lock is released,
  # so from the claim on some marker names a live process.
  line=$(printf '%s' "$rec" | jq -c --arg l "$lane" --arg at "$(fleet_iso "$(fleet_now)")" \
          '.status = "dispatched" | .dispatched_lane = $l | .dispatched_at = $at')
  if ! fleet_backlog_rewrite "$head" "$line"; then
    fleet_backlog_unlock
    fleet_log "dispatch $lane: $id 는 이미 다른 레인이 집었다 (원본 줄이 없다) — 기동하지 않는다"
    return 0
  fi
  fleet_admit_row "$verdict_row" "$run_id" 무인 "$origin" "$reason" \
    || fleet_log "dispatch $lane: $id 의 허락 행을 쓰지 못했다 — 인구 조사가 이 런을 볼 때까지 도는 런으로 세어지지 않는다"
  fleet_busy_write "$lane" "$run_id" || fleet_log "dispatch $lane: 실행 표지를 쓰지 못했다"
  fleet_backlog_unlock

  # (11) THE RUN, in a detached launcher a repair run uses too. This job drops
  # its own marker once the launcher's is there, and ends.
  fleet_launch_spawn "$id" "$run_id" v1 "$PACE_ROOT/busy/$lane" 무인 "$origin"
  fleet_busy_drop
  return 0
}

# ===========================================================================
# AGENT — launchd registration
# ===========================================================================

fleet_labels() {
  # fleet_labels <inventory-json> — sensor first, then the closing job, then one
  # dispatch label per account in the label set, in inventory order.
  local inv="$1" id
  printf '%s.sensor\n' "$FLEET_LABEL_PREFIX"
  printf '%s.close\n' "$FLEET_LABEL_PREFIX"
  fleet_label_ids "$inv" "$(fleet_dirs_json "$inv")" | while IFS= read -r id; do
    printf '%s.dispatch.%s\n' "$FLEET_LABEL_PREFIX" "$id"
  done
}
fleet_glob_ids() {
  # The ids of every dispatch plist on disk, one per line, whatever installed
  # them. A name that is not a well-formed id is reported once on stderr and
  # never handed to launchctl.
  local f id
  for f in "$LAUNCH_AGENTS_DIR/$FLEET_LABEL_PREFIX".dispatch.*.plist; do
    [ -e "$f" ] || continue
    id=${f##*/}; id=${id#"$FLEET_LABEL_PREFIX".dispatch.}; id=${id%.plist}
    case "$id" in
      ''|-*|*[!a-z0-9-]*|sensor) fleet_log "형식이 맞지 않는 파견 plist 이름은 건드리지 않는다: $f" ;;
      *) printf '%s\n' "$id" ;;
    esac
  done
}
fleet_orphan_ids() {
  # fleet_orphan_ids <inventory-json> — dispatch plists on disk whose id is not
  # in the current label set.
  local inv="$1" set id
  set=$(fleet_labels "$inv")
  fleet_glob_ids | while IFS= read -r id; do
    printf '%s\n' "$set" | grep -qxF "$FLEET_LABEL_PREFIX.dispatch.$id" || printf '%s\n' "$id"
  done
}
fleet_label_universe() {
  # fleet_label_universe <inventory-json> — the sensor, the closing job, the
  # current label set and every dispatch plist on disk, without repeats.
  # Uninstall acts on this:
  # an account dropped from the inventory still has a plist that wakes.
  local inv="$1" id
  {
    fleet_labels "$inv"
    fleet_glob_ids | while IFS= read -r id; do printf '%s.dispatch.%s\n' "$FLEET_LABEL_PREFIX" "$id"; done
  } | awk '!seen[$0]++'
}
fleet_label_loaded() { "$LAUNCHCTL" print "gui/$(id -u)/$1" >/dev/null 2>&1; }
fleet_label_running() {
  # Counted rather than `grep -q`: an early-exiting reader kills the writer with
  # SIGPIPE and under `pipefail` a found match would then read as "not running".
  local n
  n=$("$LAUNCHCTL" print "gui/$(id -u)/$1" 2>/dev/null | LC_ALL=C grep -c 'state = running' || true)
  [ "${n:-0}" -gt 0 ] 2>/dev/null
}
fleet_render_plist() {
  # fleet_render_plist <label> <subcommand> <lane|""> <config-dir|""> <interval> <dst>
  local label="$1" sub="$2" lane="$3" cfg="$4" interval="$5" dst="$6" tpl="$FLEET_DIR/fleet-agent.plist.in"
  [ -r "$tpl" ] || fleet_die "템플릿이 없다: $tpl"
  mkdir -p "$PACE_ROOT/log"
  {
    sed -e "s|@LABEL@|$label|g" -e "s|@FLEET_SH@|$FLEET_DIR/fleet.sh|g" -e "s|@SUBCOMMAND@|$sub|g" \
        -e "s|@START_INTERVAL@|$interval|g" -e "s|@LOG_DIR@|$PACE_ROOT/log|g" -e "s|@PATH@|$PATH|g" "$tpl" \
    | if [ -n "$lane" ]; then sed -e "s|@LANE@|$lane|g" -e "s|@CLAUDE_CONFIG_DIR@|$cfg|g"
      else sed -e '/@LANE@/d' -e '/@CLAUDE_CONFIG_DIR@/d'; fi
  } | fleet_write_atomic "$dst"
  if [ -n "$PLUTIL" ]; then "$PLUTIL" -lint -s "$dst" >/dev/null || fleet_die "렌더된 plist 가 lint 를 통과하지 못했다: $dst"; fi
}
fleet_agent_install() {
  local label n_files=0 n_loaded=0 n=0 h lane dst inv bad orphans labels close_file close_loaded
  [ -n "$LAUNCHCTL" ] || fleet_die "launchctl 을 찾을 수 없다 (FLEET_LAUNCHCTL 로 지정할 수 있다)"
  inv=$(fleet_inventory_json)
  [ "$(printf '%s' "$inv" | jq -r '.state')" = "valid" ] \
    || fleet_die "cc-lane 인벤토리가 없거나 깨졌다 ($(fleet_inventory_path 2>/dev/null || printf '경로 유도 실패')) — 레이블 집합이 비어 install 을 거부한다"
  # Every refusal below comes before the first plist is written, so a refused
  # install leaves none behind.
  bad=$(fleet_label_violations "$inv")
  if [ -n "$bad" ]; then
    fleet_die "레이블이 될 계정이 형식을 어긴다 — install 을 거부한다: $(printf '%s' "$bad" | tr '\n' ';')"
  fi
  labels=$(fleet_labels "$inv")
  [ "$(printf '%s\n' "$labels" | grep -c '\.dispatch\.' || true)" -gt 0 ] \
    || fleet_die "레이블 집합이 비었다 (무인 허용·대화형 예약 아님·디렉터리 있음인 계정이 없다) — install 을 거부한다"
  orphans=$(fleet_orphan_ids "$inv")
  if [ -n "$orphans" ]; then
    fleet_die "레이블 집합에 없는 파견 plist 가 있다: $(printf '%s' "$orphans" | tr '\n' ' ') — fleet.sh agent uninstall 로 지운 뒤 다시 설치한다"
  fi
  # The closing job's label is judged on its own: an installation made before
  # that job existed has neither its plist nor its registration, and it is
  # upgraded by this command rather than refused as half-installed.
  close_file=없음; close_loaded=없음
  for label in $labels; do
    if [ "$label" = "$FLEET_LABEL_PREFIX.close" ]; then
      [ -e "$LAUNCH_AGENTS_DIR/$label.plist" ] && close_file=있음
      fleet_label_loaded "$label" && close_loaded=있음
      continue
    fi
    n=$(( n + 1 ))
    [ -e "$LAUNCH_AGENTS_DIR/$label.plist" ] && n_files=$(( n_files + 1 ))
    fleet_label_loaded "$label" && n_loaded=$(( n_loaded + 1 ))
    case "$label" in
      *.dispatch.*) fleet_label_running "$label" && fleet_die "파견 레이블 $label 이 도는 중이다 — 그 잡이 앞단으로 돌리는 run.sh 를 끊게 되므로 install 을 거부한다" ;;
    esac
  done
  # Half-installed is refused rather than repaired: it looks installed and is
  # not, and `install` silently completing it would hide which half failed.
  if { [ "$n_files" -ne 0 ] && [ "$n_files" -ne "$n" ]; } || { [ "$n_loaded" -ne 0 ] && [ "$n_loaded" -ne "$n" ]; } \
     || { [ "$n_files" -eq "$n" ] && [ "$n_loaded" -eq 0 ]; } || { [ "$n_loaded" -eq "$n" ] && [ "$n_files" -eq 0 ]; }; then
    fleet_die "반쯤 설치된 상태다 (plist $n_files/$n, 등록 $n_loaded/$n) — fleet.sh agent uninstall 로 지운 뒤 다시 설치한다"
  fi
  if [ "$close_file" != "$close_loaded" ]; then
    fleet_die "반쯤 설치된 상태다 (닫기 레이블 plist $close_file, 등록 $close_loaded) — fleet.sh agent uninstall 로 지운 뒤 다시 설치한다"
  fi
  mkdir -p "$LAUNCH_AGENTS_DIR"
  for label in $labels; do
    dst="$LAUNCH_AGENTS_DIR/$label.plist"
    fleet_label_loaded "$label" && { "$LAUNCHCTL" bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true; }
    # One render call per subcommand, whatever the number of labels: the pin
    # lint counts these three call sites. An account may be called `close`, so
    # its dispatch label is matched before the closing job's.
    case "$label" in
      *.sensor) fleet_render_plist "$label" sensor "" "" "$FLEET_START_INTERVAL" "$dst" ;;
      *.dispatch.*)
        lane=${label##*.dispatch.}
        h=$(printf '%s' "$inv" | jq -r --arg i "$lane" '.accounts[] | select(.id == $i) | .config_dir')
        fleet_render_plist "$label" dispatch "$lane" "$h" "$FLEET_DISPATCH_START_INTERVAL" "$dst" ;;
      *.close) fleet_render_plist "$label" close "" "" "$FLEET_CLOSE_START_INTERVAL" "$dst" ;;
    esac
    "$LAUNCHCTL" bootstrap "gui/$(id -u)" "$dst" || fleet_die "등록 실패: $label"
    fleet_log "등록 $label"
  done
  # Zero eligible lanes this tick is not a reason to refuse — eligibility moves
  # with group bindings and needs no reinstall — but it is said.
  if [ "$(fleet_state_read | jq -r '[(.seats // [])[] | select(.eligible == true)] | length' 2>/dev/null || printf '?')" = "0" ]; then
    fleet_log "경고: 마지막 센서 틱 기준으로 적격 레인이 없다 — fleet.sh agent status 로 사유를 본다"
  fi
}
fleet_agent_uninstall() {
  local label inv universe
  [ -n "$LAUNCHCTL" ] || fleet_die "launchctl 을 찾을 수 없다 (FLEET_LAUNCHCTL 로 지정할 수 있다)"
  inv=$(fleet_inventory_json)
  universe=$(fleet_label_universe "$inv")
  for label in $universe; do
    fleet_label_running "$label" && fleet_die "레이블 $label 이 도는 중이다 — uninstall 을 거부한다"
  done
  for label in $universe; do
    fleet_label_loaded "$label" && { "$LAUNCHCTL" bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true; }
    rm -f "$LAUNCH_AGENTS_DIR/$label.plist"
    fleet_log "해제 $label"
  done
}
fleet_agent_status() {
  local label now hb st age inv orphans f n_live=0 id lend_ids n_lend
  now=$(fleet_now)
  hb=$(fleet_iso_epoch "$(sed -n '1p' "$PACE_ROOT/sensor.heartbeat" 2>/dev/null || true)")
  if [ -n "$hb" ]; then printf '하트비트  : %s초 전\n' "$(( now - hb ))"; else printf '하트비트  : 없음\n'; fi
  st=$(fleet_state_read || true)
  if [ -n "$st" ]; then
    age=$(printf '%s' "$st" | jq --argjson now "$now" '$now - .computed_at_epoch')
    printf 'state.json: tick %s, %s초 전, 판정 %s\n' "$(printf '%s' "$st" | jq -r .tick_seq)" "$age" "$(printf '%s' "$st" | jq -r .verdict)"
  else
    printf 'state.json: 없음 또는 판본 불일치\n'
  fi
  # Registration per label, then the lane's eligibility as the sensor last
  # published it — the reason is printed, never recomputed here.
  inv=$(fleet_inventory_json)
  orphans=$(fleet_orphan_ids "$inv")
  for label in $(fleet_label_universe "$inv"); do
    if [ -n "$LAUNCHCTL" ] && fleet_label_loaded "$label"; then
      if fleet_label_running "$label"; then printf '%s: 등록됨 (running)' "$label"; else printf '%s: 등록됨' "$label"; fi
    else
      printf '%s: 미등록' "$label"
    fi
    case "$label" in
      *.dispatch.*)
        id=${label##*.dispatch.}
        if printf '%s\n' "$orphans" | grep -qxF "$id"; then
          printf ' — 고아 (레이블 집합에 없다; uninstall 로 지운다)'
        elif [ -n "$st" ]; then
          printf '%s' "$st" | jq -r --arg i "$id" '
            ([.seats[]? | select(.id == $i)] | .[0]) as $s
            | if $s == null then " — 적격성: 센서 기록 없음"
              elif $s.eligible == true then " — 적격"
              else " — 부적격: \($s.reason // "?")" end' | tr -d '\n'
        else
          printf ' — 적격성: 센서 기록 없음'
        fi ;;
    esac
    printf '\n'
  done
  if [ -n "$st" ] && [ "$(printf '%s' "$st" | jq -r '[(.seats // [])[] | select(.eligible == true)] | length')" = "0" ]; then
    printf '경고: 적격 레인이 없다 — 이 틱에는 아무 레인도 띄우지 않는다\n'
  fi
  # The markers beside the number the sensor's lane rung aims for. A lane
  # enrolled for lending is bounded by its occupancy and gets its own line.
  lend_ids=$(fleet_lend_ids "$inv")
  for f in "$PACE_ROOT/busy"/*; do
    [ -f "$f" ] || continue
    fleet_busy_is_repair "$f" && continue
    if fleet_busy_live "$f" '[]'; then
      id=${f##*/}; id=${id%.*}
      printf '%s' "$lend_ids" | jq -e --arg l "$id" 'any(.[]; . == $l)' >/dev/null 2>&1 || n_live=$(( n_live + 1 ))
      printf '실행 표지: %s (런 %s)\n' "${f##*/}" "$(sed -n '3p' "$f")"
    fi
  done
  printf '살아 있는 실행 표지: %s / 센서 목표 %s\n' "$n_live" "$FLEET_TARGET_CONCURRENCY"
  for id in $(printf '%s' "$lend_ids" | jq -r '.[]'); do
    n_lend=0
    for f in "$PACE_ROOT/busy/$id".*; do
      [ -f "$f" ] || continue
      fleet_busy_is_repair "$f" && continue
      fleet_busy_live "$f" '[]' && n_lend=$(( n_lend + 1 ))
    done
    printf '%s 레인 살아 있는 실행 표지: %s / 점유 상한 %s\n' "$id" "$n_lend" "$FLEET_LANE_OCCUPANCY_MAX"
  done
  # The repair switch and the repair seat, in one line.
  # It reads the file the way fleet_master_switch_off does, so what it shows
  # off is what the admission keeps off.
  local sw="꺼짐 없음" n_rep sw_lines sw_bad
  if [ -f "$PACE_ROOT/master-repair.off" ]; then
    sw_lines=$(fleet_master_switch_lines "$PACE_ROOT/master-repair.off") || sw_lines=""
    sw_bad=$(printf '%s\n' "$sw_lines" | { LC_ALL=C grep -vE "$FLEET_MASTER_SLUG_RE" || true; } | { grep -v '^$' || true; })
    if [ -z "$sw_lines" ]; then
      sw="모든 저장소 꺼짐"
    elif [ -n "$sw_bad" ]; then
      sw="모든 저장소 꺼짐 — owner/name 모양이 아닌 줄: $(printf '%s\n' "$sw_bad" | tr '\n' ' ' | sed 's/ $//')"
    else
      sw="꺼짐: $(printf '%s\n' "$sw_lines" | tr '\n' ' ' | sed 's/ $//')"
    fi
  fi
  n_rep=$(fleet_busy_repair_live | grep -c . || true)
  printf '수리 런: 스위치 %s · 살아 있는 수리 표지 %s / 자리 %s\n' "$sw" "${n_rep:-0}" "$FLEET_REPAIR_SEATS"
}

main() {
  case "${1:-}" in
    sensor)   fleet_sensor ;;
    dispatch) [ -n "${2:-}" ] || fleet_usage "dispatch <id> — 레인(인벤토리 id)이 필요하다"; fleet_dispatch "$2" ;;
    master-watch) fleet_master_watch "${2:-}" "${3:-}" "${4:-}" "${5:-}" ;;
    master-once)  fleet_master_once "${2:-}" "${3:-}" ;;
    repair-run)   fleet_repair_run "${2:-}" "${3:-}" ;;
    admit)        shift; fleet_admit "$@" ;;
    launch-exec)  fleet_launch_exec "${2:-}" ;;
    throughput)   shift; fleet_throughput "$@" ;;
    close)    "$FLEET_DIR/fleet-close.sh" --pace-root "$PACE_ROOT" ;;
    agent)
      case "${2:-}" in
        install)   fleet_agent_install ;;
        uninstall) fleet_agent_uninstall ;;
        status)    fleet_agent_status ;;
        *) fleet_usage "agent install|uninstall|status" ;;
      esac ;;
    *) fleet_usage "sensor | dispatch <id> | admit --origin <출처> --class <등급> --run-id <런 id> … | launch-exec <기록 id> | throughput --since <epoch> --until <epoch> | master-watch <id> <잡 pid> <잡 지문> [<런 디렉터리>] | master-once <id> | repair-run <id> <잡 pid> | close | agent install|uninstall|status" ;;
  esac
}

main "$@"
