#!/usr/bin/env bash
#
# checks.sh — the run's CI poller. Asks GitHub what the checks on each segment's
# PR are doing and appends ONE LINE per state TRANSITION to
# `$RUN_DIR/checks.observed`. The gate's `gate_drain_checks()` is what turns
# those lines into `checks` rows.
#
# WHY THIS IS A SEPARATE PROCESS, AND THE REASON IS NOT THE GRADE. The first
# reason used to be grading — `pr checks --watch` was an external-state act, so
# an unattended stage waiting on it sat in an approval queue. The axis-2 table
# has since demoted that family to a read, and THAT REASON ALONE CANNOT ANSWER
# "why not just wait inside the stage". The second reason answers it, and it does
# not go away: A HEADLESS STAGE HAS NO PATH BACK TO WAKEFULNESS. A `claude -p`
# process ends the moment the model yields the turn, so a wait launched in its
# background finishes with no session left to consume the result. The background
# process does not die — THE RESULT REACHES NOBODY. So the waiting has to happen
# outside whatever process holds the turn, which is this one.
#
# THE LEDGER HAS ONE WRITER AND IT IS NOT THIS PROCESS. This is the same
# arrangement `watch.sh` already has for stalls: the observer appends to a file
# in the run directory, and the gate — which holds the lock and the hash chain —
# transcribes. Writing rows from here would break the chain from that row on.
#
# THE GATE'S ENFORCEMENT DOES NOT REACH THIS FILE, AND THAT IS DELIBERATE. That
# enforcement is a `PreToolUse` hook whose matcher is tool calls; a command run
# inside a detached `bash checks.sh &` is not a tool call, so the hook does not
# fire and axis-2 grades are never consulted. This is not a bypass — the grade is
# simply not asked for. It also makes this the FIRST detached run-scope process
# that calls the network at all, and a single `pr merge` added here would merge
# on an unattended night with neither a record nor an approval. So the fence is
# an ALLOWLIST OF SPELLINGS and `scripts/test-meta-invariants.sh` holds it: every
# `pr` call below is `gh -R "$slug" pr <verb> …` with the verb set exactly
# {list, view, checks}, and the two other calls are read-only GETs: the rule read
# `gh api "repos/$slug/rules/branches/$base"`, and the branch read
# `gh api "repos/$slug/branches/$base"` made only when the rule read answered
# with the plan-limit 403. Each is spelled exactly that way with no argument
# after it — a method, a field or an input added to either is a write, and
# the fence counts any such spelling as one it cannot parse. A denylist would let
# a fourth verb through in silence, which is precisely what this fence exists to
# stop. Keeping the calls in those shapes is what lets the assertion extract them
# at all.
#
# THE BASE BRANCH'S REQUIRED CONTEXTS ARE READ LIVE, EVERY PASS. A `통과` or a
# `미등록` is held back as `대기` while a context the branch rules require has not
# been reported on the PR, and a rule read that fails reads as `대기` too — the
# gate lets a `미등록` merge after a grace period, so a required aggregate check
# that has not been reported yet would otherwise merge unjudged. The read stays in
# this process rather than moving to the gate or the router because a pass has to
# see a ruleset the moment it is switched on or off; a value read once and kept
# would go on judging by a ruleset that no longer stands. It is read once per
# (slug, base) pair per pass, the snapshot pass included: the observer's snapshot
# carries the checks but not the rules. The observer runs a snapshot pass only
# when the run's share of the snapshot or its ledger moved, when the last pass
# ended non-zero, or once a day — so a snapshot pass whose `대기` came from a base
# it could not read or a rule read that failed ends with exit 5, and the observer
# judges the run again on its next cycle instead of leaving that `대기` standing
# until the CI wait cap. A ruleset switched on or off while nothing else moves is
# seen at the next pass the observer runs, not at the next minute.
#
# A PRIVATE REPOSITORY ON A FREE PLAN CANNOT READ ITS RULES, AND THAT IS NOT A
# FAILED READ WHEN THE BASE IS UNPROTECTED. There the rule API ends non-zero
# with a 403 whose body — which `gh` prints on standard output even on an HTTP
# error — is a JSON object carrying `"status":"403"` and the phrase `Upgrade to
# GitHub Pro or make this repository public`. That answer, and only that one, is
# followed by one read of the base branch itself: when it ends zero with an
# object whose `"protected"` is `false`, no rule can require a context, so the
# required set is empty and one line on standard error says so. A branch read
# that fails, an answer that is not an object, or a protected base leaves the
# rule read failed, exactly as any other failure — a 403 without that phrase, a
# 404, the network — and the PR stays `대기`. The branch read is memoised with
# the rule read, once per pair per pass.
#
# THE BASE NAME IS READ TO ITS CLOSING QUOTE AND ENCODED FOR THE PATH. Git allows
# far more bytes in a branch name than a URL path does, so the name is taken whole
# from the JSON string (`json_string_into`) and every byte outside
# `[A-Za-z0-9._~/+-]` and `_` is percent-encoded before it goes into the rule
# read's path (`url_path_encode_into`); a `#`, `?` or `%` never reaches the path
# raw. A name whose JSON string carries an escape other than `\u00XX` for a
# printable ASCII byte reads as a base that could not be read.
#
# THE BANNER FENCE, INHERITED FROM `feed.sh` WORD FOR WORD. This file does NOT
# source `notify-run.sh` and names neither of that file's two emitter functions
# anywhere, so the check holding the fence is an exact count of zero rather than
# a judgement about context. CI results are an input for the router, not news for
# a person; a third banner seat would spend one of eight stacking slots on
# something nobody has to answer. `liveness.sh` IS sourced — it holds the run
# state predicate and no notification path at all.
#
# NO NEW THRESHOLDS. `--interval` is the watcher's pinned `--interval 60`, and
# rule 4 of `scripts/lint-watch-threshold-pins.sh` sweeps the consuming document
# for that spelling and compares it against the watcher's own declaration. THIS
# IS A PERMANENT COUPLING AND IT IS CHOSEN RATHER THAN INCIDENTAL: the expected
# value comes from `watch.sh`, so re-tuning the watcher's interval later breaks
# the kickoff line of this unrelated script until it is moved in step. The
# in-script default below is NOT pinned by anything — rule 1's source of truth is
# hardcoded to the watcher, so a new script is structurally invisible to it, and
# this file does not pretend otherwise.
#
# AND THE POLLER'S BUDGET IS NOT A NUMBER OF SECONDS OF ITS OWN. It is the run's
# four exits — `done`, the directory going away, the shared terminal predicate,
# and the shared idle predicate. The idle predicate does read a number of
# seconds, but that number is `CC_RUN_IDLE_EXIT_SECONDS` in `liveness.sh`, the
# one the watcher reads too and the pinning lint holds; a value declared here
# would be a threshold that lint cannot see.
#
# THE REQUIRED-SET RULE IS DUPLICATED FROM THE DRIVER, AND THE REAL REASON IS NOT
# "IT CANNOT BE SOURCED". `run.sh` has a source-only seam and other scripts in
# this repository use it. What forces the copy is that the rule is INLINE inside
# `merge_gate` with no surface to call. The distinction decides the repair: if
# sourcing were impossible there would be no answer, but "there is no surface"
# means lifting the rule into a function is the answer, some day. The copy also
# inherits the trap that comes with it — `grep -c` PRINTS THE COUNT AND THEN
# EXITS NON-ZERO ON ZERO, so it has to be taken with `|| true`; `|| printf '0'`
# is wrong because the count is then printed twice. The `판정 불가` path below
# reaches the zero case more often than the driver does, so the trap fires more
# readily here.
#
# THE RESIDENT OBSERVER CAN TAKE THE LOOP OVER, AND THREE FORMS SERVE IT. Started
# by the unchanged kickoff line from a pinned copy that carries the
# `observer-protocol` mark, this script hands its own arguments to `observer.py
# adopt --job checks` and ends when that answers 0; the observer's `checks`
# module (`observer_checks.py`) then asks GitHub about every adopted run in one
# GraphQL query a minute. The module learns what to ask from `--spec`, which
# prints the discovery result and nothing else, and hands each run its share of
# the answer through `--once --from-snapshot`, which runs one pass of the very
# interpretation below against that file instead of `gh`. The verb fence above is
# unchanged: neither form calls `gh` at all. A run whose pinned copy has no mark,
# or that the module gave back with `checks.fallback`, runs the loop as before.
#
# Usage:
#   checks.sh --run-dir <dir> --ledger <path> --manifest <path>
#             [--interval <sec>] [--once] [--started <epoch>]
#   checks.sh --spec --run-dir <dir> --ledger <path> --manifest <path>
#   checks.sh --once --from-snapshot <file> --run-dir <dir> --ledger <path>
#             --manifest <path> [--interval <sec>] [--started <epoch>]
#
#   --spec           print `<slug>\t<segment>\t<head branch>` per segment to ask
#                    about and end; calls no `gh`, writes no file
#   --from-snapshot  one pass that reads the PR and its check contexts from the
#                    snapshot file instead of `gh`; prints `quiet=<0|1>` last
#   --started        the epoch the idle exit counts from (default: now)
#   CC_OBSERVER_PID  in a `--once` pass, the pid written to `checks.pid` instead
#                    of this process's, and the file is left in place at exit
#
# Exit codes:
#   0 — ran to one of the run's four exits, or handed the loop to the observer
#   2 — bad arguments
#   3 — `--from-snapshot`: the pass found the run over (the loop would break)
#   4 — `--from-snapshot`: the snapshot is missing or its head line is wrong
#   5 — `--from-snapshot`: the pass wrote what it observed, but a `대기` came
#       from a base it could not read or a rule read that failed; judge again
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`.

set -uo pipefail

checks_src=$0
case "$checks_src" in
  */*) checks_src=${checks_src%/*}; [ -n "$checks_src" ] || checks_src=/ ;;
  *) checks_src=. ;;
esac
CHECKS_DIR=$(cd "$checks_src" && pwd)
# shellcheck source=/dev/null
. "$CHECKS_DIR/liveness.sh"
# The run's version pin, for the same hop the gate, the watcher and the feed take.
# shellcheck source=/dev/null
. "$CHECKS_DIR/pin.sh"

CHECKS_ARGV=("$@")

RUN_DIR=""; LEDGER=""; MANIFEST=""; INTERVAL=60; ONCE=0; SPEC=0; SNAPSHOT=""; STARTED_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --run-dir)  RUN_DIR="$2"; shift 2 ;;
    --ledger)   LEDGER="$2"; shift 2 ;;
    --manifest) MANIFEST="$2"; shift 2 ;;
    --interval) INTERVAL="$2"; shift 2 ;;
    --once)     ONCE=1; shift ;;
    --spec)     SPEC=1; shift ;;
    --from-snapshot) [ $# -ge 2 ] || { printf 'checks: --from-snapshot 에 파일이 없습니다\n' >&2; exit 2; }
                SNAPSHOT="$2"; shift 2 ;;
    --started)  [ $# -ge 2 ] || { printf 'checks: --started 에 값이 없습니다\n' >&2; exit 2; }
                STARTED_ARG="$2"; shift 2 ;;
    *) printf 'checks: 알 수 없는 인자: %s\n' "$1" >&2; exit 2 ;;
  esac
done
case "$STARTED_ARG" in
  ''|*[!0-9]*) [ -z "$STARTED_ARG" ] || { printf 'checks: --started 는 epoch 초입니다: %s\n' "$STARTED_ARG" >&2; exit 2; } ;;
esac
# A snapshot pass is one pass by definition, so `--from-snapshot` without
# `--once` is refused rather than read as a loop that never asks anybody.
if [ -n "$SNAPSHOT" ] && [ "$ONCE" != 1 ]; then
  printf 'checks: --from-snapshot 는 --once 와 함께만 씁니다\n' >&2; exit 2
fi
[ -n "$RUN_DIR" ]  || { printf 'checks: --run-dir 는 필수입니다\n' >&2; exit 2; }
[ -n "$LEDGER" ]   || { printf 'checks: --ledger 는 필수입니다\n' >&2; exit 2; }
# REQUIRED, because the slug fallback has nowhere else to go. `$RUN_DIR/plan.tsv`
# is written by the driver alone, so on a router run it does not exist; the
# manifest is the one file both paths have.
[ -n "$MANIFEST" ] || { printf 'checks: --manifest 는 필수입니다\n' >&2; exit 2; }

# THE HOP, ahead of the pid record and every other write — the same ordering rule
# the gate, the watcher and the feed follow, and for the same reason: `exec`
# keeps the pid but drops EXIT traps, so a record written before it would be left
# behind by a process nothing can trap.
#
# checks_exec <checks.sh> — carry on as <checks.sh> with the same startup
# arguments, in the bash running now. The hop below and the loop's move to
# another copy both come here, so this script has one exec site by absolute
# path, the one the spawn count's baseline holds.
checks_exec() { exec "${BASH:-/bin/bash}" "$1" ${CHECKS_ARGV[@]+"${CHECKS_ARGV[@]}"}; }
checks_hop_t=""; checks_hop_rc=0
checks_hop_t=$(pin_hop_target "$RUN_DIR" "$CHECKS_DIR") || checks_hop_rc=$?
case "$checks_hop_rc" in
  0) checks_exec "$checks_hop_t/checks.sh" ;;
  2|3) printf '%s\n' "$(pin_hop_refusal "$RUN_DIR" "$checks_hop_rc" checks)" >&2 ;;
esac

# THE HAND-OVER TO THE OBSERVER, after the hop and ahead of the pid record. Only
# the loop is handed over: a `--once` or `--spec` call is the observer's own, or
# a person's single look. A copy without the `observer-protocol` mark, a run the
# module gave back (`checks.fallback`), the off switch, CI and a host without
# python3 all keep the loop here. `adopt` checks the run directory and the mark
# before it starts the observer, so a run outside the run root never starts one;
# any answer but 0 is the observer declining, and the loop below runs as before.
if [ "$ONCE" != 1 ] && [ "$SPEC" != 1 ] \
   && [ -f "$CHECKS_DIR/observer-protocol" ] && [ ! -e "$RUN_DIR/checks.fallback" ] \
   && [ "${CC_CMDS_OBSERVER:-}" != off ] && [ -z "${CI:-}" ] \
   && command -v python3 >/dev/null 2>&1; then
  if python3 "$CHECKS_DIR/observer.py" adopt --run-dir "$RUN_DIR" --job checks -- ${CHECKS_ARGV[@]+"${CHECKS_ARGV[@]}"}; then
    printf 'checks: 이 런의 폴링을 관측기(observer.py)가 맡았습니다 — %s\n' "$RUN_DIR" >&2
    exit 0
  fi
fi

OBSERVED="$RUN_DIR/checks.observed"
PIDF="$RUN_DIR/checks.pid"
# The stderr capture of the two `gh pr checks` calls: one file for the life of
# this process, overwritten by each call and removed with the pid record, so a
# poll makes no temporary of its own. The two forms that call no `gh` make none.
CHECKS_ERR=""
if [ "$SPEC" != 1 ] && [ -z "$SNAPSHOT" ]; then
  CHECKS_ERR=$(mktemp 2>/dev/null || true)
fi
# When this poller started watching. The idle exit counts from no earlier than
# this, so a poller started on a run that has been quiet for a day does not
# leave on its first pass. It is also the anchor of the memory clock
# (`cc_clock_start`) the observed lines are stamped from. A pass the observer
# runs is a fresh process every minute, so the observer hands over the moment it
# adopted the run as `--started`, and the idle exit keeps counting from there.
cc_clock_start
CHECKS_STARTED=${STARTED_ARG:-$CC_CLOCK_EPOCH0}
# THE PID THIS PROCESS WRITES TO `checks.pid`. While the observer holds the job
# that file names the observer, so the relay's poller-liveness check keeps
# reading "a poller is alive" between passes; the observer's `--once` pass
# therefore writes the pid it was handed and leaves the file for the observer to
# remove when it lets the job go.
CHECKS_SELF_PID=$$
CHECKS_KEEP_PID=0
if [ "$ONCE" = 1 ]; then
  case "${CC_OBSERVER_PID:-}" in
    ''|*[!0-9]*) : ;;
    *) CHECKS_SELF_PID=$CC_OBSERVER_PID; CHECKS_KEEP_PID=1 ;;
  esac
fi

# The clip ceilings, spelled here because the poller is the one that cuts. The
# drain re-applies `gate_row_safe` at the same widths, and that is a second line
# of defence rather than a second clip.
REQ_MAX=200
FAIL_MAX=300

TAB=$'\t'

now_iso() {
  local now s
  cc_clock_now_into now
  cc_epoch_to_iso_into s "$now"
  printf '%s\n' "$s"
}

clip_bytes() {
  # clip_bytes <text> <max-bytes> — BYTES, and never mid-character.
  #
  # The same property `gate_clip` has, and for the same measured reason: `cut -c`
  # counts characters on the BSD side, so a byte budget applied with it returned
  # up to three times its own size over Korean; GNU implements `-c` as `-b` and
  # lands inside a UTF-8 sequence instead, writing invalid bytes. The trailing
  # partial sequence is dropped by reading the last lead byte's announced length.
  local s="$1" n="$2" len
  len=$(printf '%s' "$s" | wc -c | tr -d ' ')
  if [ "${len:-0}" -le "$n" ]; then printf '%s' "$s"; return 0; fi
  printf '%s' "$s" | LC_ALL=C awk -v n="$n" '
    BEGIN { marker = "…(잘림)"; keep = n - length(marker); if (keep < 0) keep = 0 }
    {
      t = substr($0, 1, keep); m = length(t)
      for (i = 0; i < 4 && m - i >= 1; i++) {
        c = substr(t, m - i, 1)
        if (c < "\200") break
        if (c >= "\300") {
          k = (c < "\340") ? 2 : ((c < "\360") ? 3 : 4)
          if (i + 1 != k) t = substr(t, 1, m - i - 1)
          break
        }
      }
      printf "%s%s", t, marker
    }
  '
}

field_safe() {
  # field_safe <text> <max-bytes> — one column of `checks.observed`.
  #
  # THE TAB IS REMOVED HERE AND NOWHERE ELSE. `gate_row_safe` handles `|` and
  # newlines only, so a tab inside a check name survives it — and this file is
  # tab-separated, so one tab shifts every column after it and the ledger row's
  # `상태` position ends up holding some other value entirely.
  clip_bytes "$(printf '%s' "$1" | tr '\t' ' ' | tr '|' '/' | tr '\n\r' '  ' | tr -s ' ')" "$2"
}

row_series_into() {
  # row_series_into <var> <row> — the series name between the row's leading
  # "- `" and the next backtick, or empty when the row has no such pair. The
  # backtick sits in a variable so no quoted backtick appears inside a
  # double-quoted expansion, which the static spawn count reads as a command
  # substitution.
  local __r="$2" __bt='`'
  printf -v "$1" '%s' ""
  case "$__r" in "- $__bt"*) __r=${__r#"- $__bt"} ;; *) return 0 ;; esac
  case "$__r" in *"$__bt"*) printf -v "$1" '%s' "${__r%%"$__bt"*}" ;; esac
}

row_field_into() {
  # row_field_into <var> <row> <key> — the row grammar guarantees no field value
  # carries a `|` or a newline, so splitting on `|` and taking the first match is
  # exact. The first `|`-separated piece that, past its leading spaces, starts
  # with `<key>=` gives the value, its trailing whitespace taken off; <var> is
  # set empty when no piece does. Builtins only, so a row read field by field
  # forks for none of them.
  local __rest="$2" __p __v
  printf -v "$1" '%s' ""
  while :; do
    __p=${__rest%%|*}
    __p=${__p#"${__p%%[! ]*}"}
    case "$__p" in
      "$3="*)
        __v=${__p#"$3="}
        __v=${__v%"${__v##*[![:space:]]}"}
        printf -v "$1" '%s' "$__v"
        return 0 ;;
    esac
    case "$__rest" in *'|'*) __rest=${__rest#*|} ;; *) return 0 ;; esac
  done
}

row_field() {
  # row_field <row> <key> — `row_field_into`, printed.
  local v
  row_field_into v "$1" "$2"
  printf '%s' "$v"
}

# ---------------------------------------------------------------------------
# The memory table: `<PR>\t<head sha>\t<재실행 회차>\t<state>`, one key per
# line, last wins. The state is `<상태>/<1 when checks are still running, else 0>`.
#
# WHY TRANSITIONS ARE JUDGED HERE AND NOT IN THE DRAIN. A transition is a
# property of two CONSECUTIVE observations, and the drain does not observe — it
# runs on gate acts, which are rare and irregular. Judging there would mean a
# reverse scan of the whole ledger for the last row of this key on every act
# path. The loop already holds the previous state in memory, so here it is O(1).
# Writing every poll instead would leave forty identical `대기` rows for one
# forty-minute wait, which is the churn the design's exclusion list names.
#
# THE ROUND IS PART OF THE KEY, AND IT IS READ FROM THE LEDGER EVERY PASS. The
# table is seeded once at startup, so a `실패` after a rerun is the same `(PR,
# sha)` state as the `실패` before it and was never written: the re-failure that
# sends a segment back to implementation stayed invisible. The rerun round of a
# `(segment, sha)` comes from `cc_ci_round`, and it rises only once a rerun was
# ACCEPTED — so the pass between the gate's `요청` row and its `수락` row still
# keys the earlier round and writes nothing new for the unchanged old failure. A
# new round's key is made by the pass that first reads the risen round, and it
# inherits no `prev` from the round before it: its first observation is always
# a line. `진행 중` is in the state because `gh pr checks` ends in failure when a
# failed check and a pending one are mixed, so `실패` with checks still running
# and the settled `실패` that follows it are two states.
# ---------------------------------------------------------------------------
STATE_TBL=""
SEEDED=0

tbl_get_into() {
  # tbl_get_into <var> <pr> <sha> <g> — the last recorded state for that key, or
  # empty. The key is matched as a literal prefix of the line, with builtins.
  local __k="$2$TAB$3$TAB$4$TAB" __l __v=""
  while IFS= read -r __l; do
    case "$__l" in "$__k"*) __v=${__l#"$__k"} ;; esac
  done <<EOF
$STATE_TBL
EOF
  printf -v "$1" '%s' "$__v"
}

tbl_get() {
  # tbl_get <pr> <sha> <g> — `tbl_get_into`, printed.
  local v
  tbl_get_into v "$1" "$2" "$3"
  printf '%s' "$v"
}

tbl_put() {
  # tbl_put <pr> <sha> <g> <state> — append; `tbl_get` takes the last line, so an
  # append is an update and the table never has to be rewritten.
  STATE_TBL="${STATE_TBL}$1$TAB$2$TAB$3$TAB$4
"
}

tbl_state() {
  # tbl_state <상태> <진행 중> — the transition value of one observation:
  # `<상태>/<진행 중>`, a count that is not a number reading as 0. The count is
  # part of the key, so a pending CI whose running checks end one by one writes
  # one line per change — the progress the CI wait's stall clock reads.
  case "$2" in
    ''|*[!0-9]*) printf '%s/0' "$1" ;;
    *) printf '%s/%s' "$1" "$((10#$2))" ;;
  esac
}

num_or_zero() {
  case "$1" in ''|*[!0-9]*) printf '0' ;; *) printf '%s' "$1" ;; esac
}

tbl_state_into() {
  # tbl_state_into <var> <상태> <진행 중> — `tbl_state`, set into <var>.
  case "$3" in
    ''|*[!0-9]*) printf -v "$1" '%s/0' "$2" ;;
    *) printf -v "$1" '%s/%s' "$2" "$((10#$3))" ;;
  esac
}

num_or_zero_into() {
  # num_or_zero_into <var> <value> — `num_or_zero`, set into <var>.
  case "$2" in ''|*[!0-9]*) printf -v "$1" '0' ;; *) printf -v "$1" '%s' "$2" ;; esac
}

obs_line_has_round() {
  # obs_line_has_round <line> — succeeds when the observed line has at least
  # nine tab-separated fields and its sixth and seventh are digits, the shape
  # that carries the round columns.
  local t r f6 f7
  t=${1//[!$TAB]/}
  [ "${#t}" -ge 8 ] || return 1
  r=${1#*"$TAB"*"$TAB"*"$TAB"*"$TAB"*"$TAB"}
  f6=${r%%"$TAB"*}
  r=${r#*"$TAB"}
  f7=${r%%"$TAB"*}
  case "$f6" in ''|*[!0-9]*) return 1 ;; esac
  case "$f7" in ''|*[!0-9]*) return 1 ;; esac
  return 0
}

seed_table() {
  # ONCE AT STARTUP, NOT ONCE A PASS. A restarted poller that skipped this would
  # re-emit the current state of every pair as if it were a transition, and the
  # ledger would carry a duplicate row per pair per restart.
  #
  # THREE SOURCES, OLDEST FIRST — and the order is the point, not a tidiness.
  # The ledger holds what the gate has already transcribed; a
  # `checks.observed.draining.*` file holds what a drain renamed aside and has
  # not finished reading; and `checks.observed` holds what has not been drained
  # at all, which is the newest of the three. `tbl_get` takes the LAST value put,
  # so reading them out of age order seeds a stale state over a fresh one and the
  # poller then judges its next transition against a state that was already
  # superseded. The loop below used to read `checks.observed` before the
  # temporaries, against what this very comment said.
  #
  # Omitting the last two would make the observations in flight invisible and
  # re-emit them. Seeding from them is NOT what keeps a dead drain's lines from
  # being lost — the gate's own sweep of those files is what does that, and it
  # has to, because seeding here is precisely what stops this poller from
  # re-emitting them.
  #
  # A ROW OR LINE WITHOUT THE ROUND COLUMNS seeds round 0 with nothing running:
  # it was written before the round existed, and round 0 is what it observed.
  local row f line ts seg pr sha st req fail g pend series v cur
  [ "$SEEDED" = "0" ] || return 0
  SEEDED=1
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    row_series_into series "$row"
    [ "$series" = "checks" ] || continue
    row_field_into pr "$row" 'PR'
    row_field_into sha "$row" 'head sha'
    row_field_into st "$row" '상태'
    row_field_into v "$row" '재실행 회차'; num_or_zero_into g "$v"
    row_field_into v "$row" '진행 중'; num_or_zero_into pend "$v"
    [ -n "$pr" ] && [ -n "$sha" ] && [ -n "$st" ] || continue
    tbl_state_into cur "$st" "$pend"
    tbl_put "$pr" "$sha" "$g" "$cur"
  done <<EOF
$CHECKS_ROWS
EOF
  # `ls -tr` orders the temporaries by mtime, which `mv` carried across from the
  # file each was renamed from — so it is the order the lines were observed in.
  # With no temporary on disk there is nothing to order and `ls` is not run.
  local drains=""
  for f in "$RUN_DIR"/checks.observed.draining.*; do
    [ -e "$f" ] || continue
    drains=$( { ls -tr "$RUN_DIR"/checks.observed.draining.* 2>/dev/null || true; } )
    break
  done
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -f "$f" ] || continue
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      g=0; pend=0
      if obs_line_has_round "$line"; then
        IFS="$TAB" read -r ts seg pr sha st g pend req fail <<LINE
$line
LINE
      else
        IFS="$TAB" read -r ts seg pr sha st req fail <<LINE
$line
LINE
      fi
      [ -n "$pr" ] && [ -n "$sha" ] && [ -n "$st" ] || continue
      tbl_state_into cur "$st" "$pend"
      tbl_put "$pr" "$sha" "$g" "$cur"
    done < "$f"
  done <<EOF
$drains
$OBSERVED
EOF
}

# ---------------------------------------------------------------------------
# Discovery. The handle is the WORKTREE, and the branch comes from the row when
# the row has one.
#
# `segment.PR` is not the handle and that candidate was refuted: the only writer
# of that field writes it on a `상태=머지됨` row, so it does not exist during the
# very window CI has to be waited on. `브랜치` is written by the driver but is
# absent from a large share of router rows, while `워크트리` is on every segment
# row there is — so the poller reads the row's branch when it is there and
# derives it from the worktree when it is not, and serves both paths.
# ---------------------------------------------------------------------------
# The ledger's `segment` rows, read ONCE A PASS into `SEG_ROWS` by `pass_once`,
# so the id list and each segment's last row come from one read rather than a
# pipeline per segment.
SEG_ROWS=""
# The ledger's `checks` rows, read beside `SEG_ROWS` and seeded from by
# `seed_table`.
CHECKS_ROWS=""

ledger_rows_read() {
  # One `grep` for both row kinds, split here by their head mark.
  local rows l nl=$'\n'
  SEG_ROWS=""; CHECKS_ROWS=""
  rows=$( { grep -E '^- `(segment|checks)`' "$LEDGER" 2>/dev/null || true; } )
  while IFS= read -r l; do
    case "$l" in
      '- `segment`'*) SEG_ROWS="${SEG_ROWS:+$SEG_ROWS$nl}$l" ;;
      '- `checks`'*) CHECKS_ROWS="${CHECKS_ROWS:+$CHECKS_ROWS$nl}$l" ;;
    esac
  done <<EOF
$rows
EOF
}

segment_ids() {
  # The id after the LAST `|` whose piece starts, past its spaces, with `id=`, up
  # to the next `|`, trailing whitespace off, first occurrence order — what the
  # greedy `s/^- `segment` .*| *id=\([^|]*\).*/\1/p` and `awk '!seen[$0]++'`
  # pipeline gave.
  local ids
  segment_ids_into ids
  printf '%s' "$ids"
}

segment_ids_into() {
  # segment_ids_into <var> — `segment_ids`, one id a line, set into <var>.
  local l s t v got seen=$'\n' out=""
  printf -v "$1" '%s' ""
  [ -n "$SEG_ROWS" ] || return 0
  while IFS= read -r l; do
    case "$l" in '- `segment` '*) ;; *) continue ;; esac
    s=${l#'- `segment` '}
    got=0
    while :; do
      case "$s" in *'|'*) ;; *) break ;; esac
      t=${s##*|}; s=${s%|*}
      t=${t#"${t%%[! ]*}"}
      case "$t" in id=*) v=${t#id=}; got=1; break ;; esac
    done
    [ "$got" = 1 ] || continue
    v=${v%"${v##*[![:space:]]}"}
    case "$seen" in *$'\n'"$v"$'\n'*) continue ;; esac
    seen="$seen$v"$'\n'
    out="$out$v"$'\n'
  done <<EOF
$SEG_ROWS
EOF
  printf -v "$1" '%s' "$out"
}

segment_last_row_into() {
  # segment_last_row_into <var> <seg> — the last `segment` row whose text
  # contains `id=<seg> `, the substring `grep -F` matched, read from `SEG_ROWS`
  # with builtins; <var> is set empty when no row does.
  local __l __r=""
  while IFS= read -r __l; do
    case "$__l" in *"id=$2 "*) __r=$__l ;; esac
  done <<EOF
$SEG_ROWS
EOF
  printf -v "$1" '%s' "$__r"
}

json_first_into() {
  # json_first_into <var> <text> <prefix> <chars> <terminator> — what
  # `sed -n 's/.*<prefix>\([<chars>]*\)<terminator>.*/\1/p' | head -1` prints:
  # on the first line where the pattern matches, the run of <chars> after the
  # LAST <prefix> that the run and <terminator> follow (the greedy `.*` takes the
  # rightmost one that fits). An empty <terminator> matches anything. <var> is
  # set empty when no line matches.
  local __l __s __a __h
  printf -v "$1" '%s' ""
  while IFS= read -r __l; do
    __s=$__l
    while :; do
      case "$__s" in *"$3"*) ;; *) break ;; esac
      __a=${__s##*"$3"}
      __h=${__a%%[!$4]*}
      if [ -z "$5" ] || [ "${__a:${#__h}:${#5}}" = "$5" ]; then
        printf -v "$1" '%s' "$__h"
        return 0
      fi
      __s=${__s%"$3"*}
    done
  done <<EOF
$2
EOF
  return 0
}

json_string_into() {
  # json_string_into <var> <text> <key> — the string value of `"<key>":"…"`,
  # read to its closing quote: on the first line that carries the key, after the
  # LAST occurrence of it, as `json_first_into` takes the number and the sha of
  # the same list answer. A `\u00XX` escape of a printable ASCII byte is decoded
  # (an HTML-escaping encoder writes `&`, `<` and `>` that way); any other
  # escape, `\"` included, sets <var> empty, as does a line with no such key.
  local __l __a __v __o="" __c
  printf -v "$1" '%s' ""
  while IFS= read -r __l; do
    case "$__l" in *"\"$3\":\""*) ;; *) continue ;; esac
    __a=${__l##*"\"$3\":\""}
    case "$__a" in *'"'*) ;; *) return 0 ;; esac
    __v=${__a%%'"'*}
    while :; do
      case "$__v" in *'\'*) ;; *) break ;; esac
      __o=$__o${__v%%'\'*}
      __v=${__v#*'\'}
      case "$__v" in
        u00[2-7][0-9A-Fa-f]*) printf -v __c "\\x${__v:3:2}"; __o=$__o$__c; __v=${__v:5} ;;
        *) return 0 ;;
      esac
    done
    printf -v "$1" '%s' "$__o$__v"
    return 0
  done <<EOF
$2
EOF
  return 0
}

url_path_encode_into() {
  # url_path_encode_into <var> <text> — <text> with every byte outside
  # `[A-Za-z0-9._~/+-]` and `_` written as `%xx`. A text of those bytes alone
  # is copied with no child process; only another byte costs one `od`. The
  # here-document's closing newline is the one `0a` byte dropped: a branch name
  # carries no newline, and `json_string_into` decodes no control byte.
  local __s=$2 __o="" __h __c
  case "$__s" in
    *[!A-Za-z0-9._~/+_-]*) ;;
    *) printf -v "$1" '%s' "$__s"; return 0 ;;
  esac
  for __h in $(LC_ALL=C od -An -v -tx1 <<EOF
$__s
EOF
); do
    case "$__h" in
      0a) ;;
      2b|2d|2e|2f|3[0-9]|4[1-9a-f]|5[0-9a]|5f|6[1-9a-f]|7[0-9a]|7e)
        printf -v __c "\\x$__h"; __o=$__o$__c ;;
      *) __o="$__o%$__h" ;;
    esac
  done
  printf -v "$1" '%s' "$__o"
}

manifest_home_slug_into() {
  # The `홈=예` target row of the MANIFEST. `홈=` is a manifest field; the
  # ledger's nearest series is `대상 추가` and it has no such field at all —
  # reading the ledger for it lands on a row that does not exist.
  #
  # Read once a pass: `pass_once` empties `HOME_SLUG_READ` and the first segment
  # that needs it fills `HOME_SLUG`.
  #
  # manifest_home_slug_into <var>. Read once a pass: `pass_once` sets
  # `HOME_SLUG_READ=0` and the first segment that needs the slug fills
  # `HOME_SLUG`.
  #
  # The same read fills `HOME_MAIN_WT`, the row's `메인 워크트리`, which
  # `home_has_origin` measures.
  local l r=""
  if [ "${HOME_SLUG_READ:-0}" != 1 ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      case "$l" in '- `target`'*'홈=예'*) r=$l ;; esac
    done 2>/dev/null < "$MANIFEST"
    HOME_SLUG=""
    HOME_MAIN_WT=""
    if [ -n "$r" ]; then
      row_field_into HOME_SLUG "$r" '원격 슬러그'
      row_field_into HOME_MAIN_WT "$r" '메인 워크트리'
    fi
    HOME_SLUG_READ=1
  fi
  printf -v "$1" '%s' "$HOME_SLUG"
}

wt_has_origin() {
  # wt_has_origin <worktree> — true when the repository of the worktree has a
  # remote named `origin`, the one judgement the driver and the gate make for
  # a target with no remote.
  ( cd "$1" 2>/dev/null && git remote get-url origin >/dev/null 2>&1 )
}

home_has_origin() {
  # Whether the manifest's home target has `origin`, measured once a pass in its
  # main worktree: `pass_once` empties `HOME_ORIGIN`. A home row that names no
  # main worktree, or one that is not a directory, reads as having a remote —
  # the slug the poller borrowed before this judgement existed is what such a
  # target keeps.
  local s
  if [ -z "${HOME_ORIGIN:-}" ]; then
    manifest_home_slug_into s
    if [ -n "${HOME_MAIN_WT:-}" ] && [ -d "$HOME_MAIN_WT" ] && ! wt_has_origin "$HOME_MAIN_WT"; then
      HOME_ORIGIN=없음
    else
      HOME_ORIGIN=있음
    fi
  fi
  [ "$HOME_ORIGIN" = 있음 ]
}

branch_of() {
  # branch_of <worktree> — the checked-out branch, or empty.
  #
  # DETACHED HEAD PRINTS THE STRING `HEAD` AND EXITS 0, so a `|| printf '미상'`
  # fallback never fires. That value is not a branch, so it is treated as no
  # handle at all and the segment is skipped; without this a segment is polled
  # for a branch literally named `HEAD`.
  local out
  out=$( { cd "$1" 2>/dev/null && git rev-parse --abbrev-ref HEAD 2>/dev/null; } || true)
  [ "$out" = "HEAD" ] && return 0
  printf '%s' "$out"
}

slug_of() {
  # slug_of <worktree> — `<owner>/<name>`, the form `gh -R` takes and the form a
  # manifest target row declares.
  #
  # THE SUFFIX IS STRIPPED BEFORE THE SPLIT, AND A ONE-PASS SPELLING CANNOT DO IT.
  # The obvious single expression — `s#.*[:/]\([^/]*/[^/]*\)\(\.git\)\{0,1\}$#\1#`
  # — never removes anything: the greedy `[^/]*` eats `.git` itself and the
  # optional group is then satisfied by the empty string. Measured: a remote of
  # `https://github.com/Nharu/cc-cmds.git` came out as `Nharu/cc-cmds.git`, so the
  # PR handle read `Nharu/cc-cmds.git#7` — which matches neither the slug the
  # manifest declares nor anything `gh -R` accepts, and the poller's whole output
  # was addressed to a repository that does not exist.
  local out
  out=$( { cd "$1" 2>/dev/null && git config --get remote.origin.url 2>/dev/null; } || true)
  [ -n "$out" ] || return 0
  out="${out%.git}"
  printf '%s' "$out" | sed 's#.*[:/]\([^/]*/[^/]*\)$#\1#'
}

# A worktree's branch and slug, MEMOISED FOR THE LIFE OF THIS PROCESS: one line
# `<kind>\t<worktree>\t<value>` per answer, the first answer kept. Only an
# answer that is not empty is kept, so a worktree that has no branch or remote
# yet is asked again on the next pass.
WT_MEMO=""

wt_memo_into() {
  # wt_memo_into <var> <branch|slug> <worktree> — `branch_of`/`slug_of` of the
  # worktree, from the memo when it holds one.
  local k="$2$TAB$3$TAB" l v=""
  while IFS= read -r l; do
    case "$l" in "$k"*) v=${l#"$k"}; break ;; esac
  done <<EOF
$WT_MEMO
EOF
  if [ -z "$v" ]; then
    case "$2" in
      branch) v=$(branch_of "$3") ;;
      slug) v=$(slug_of "$3") ;;
    esac
    if [ -n "$v" ]; then WT_MEMO="${WT_MEMO}$k$v
"; fi
  fi
  printf -v "$1" '%s' "$v"
}

# ---------------------------------------------------------------------------
# The two questions, and the fifth status value that keeps them honest.
#
# `판정 불가` exists because the dangerous pair recurs one level up. A broken
# call — auth, network, rate limit — would otherwise fall to `미등록`, and
# `미등록` is the value a consumer reads as "this repository has no checks". The
# place where "the question broke" is told apart from "the question was answered
# and there are none" is this token, and it sits on both `상태` and `필수 집합`.
# ---------------------------------------------------------------------------
names_of() {
  # The first column of every non-empty output row, joined with `, `.
  printf '%s' "$1" | awk -F'\t' 'NF > 0 && $1 != "" { printf "%s%s", sep, $1; sep = ", " }'
}

no_checks_reply() {
  # The "there is nothing to report" answer, told apart from a broken call by
  # what the message says rather than by the exit code — this repository answers
  # rc=1 for it, so the code alone cannot carry the distinction.
  case "$1" in *"no checks reported"*|*"no required checks reported"*) return 0 ;; esac
  return 1
}

# ---------------------------------------------------------------------------
# The snapshot: what the observer's `checks` module asked GitHub for this run,
# in one file. Head line `checks-snapshot 1`, then tab-separated lines:
#
#   pr   <slug> <branch> <number | 없음 | 실패> <head sha>
#   ctx  <slug> <branch> <CheckRun | StatusContext> <name or context>
#        <workflow name> <event> <status> <conclusion or state> <startedAt>
#        <required 0|1>
#
# A `pr` line stands for `gh pr list --head`, the `ctx` lines of that pair for
# the check contexts `gh pr checks` reads. `없음` is the empty list and `실패` a
# question that broke, and both skip the segment exactly as the two `gh` answers
# do. The contexts are turned into the very rows and exit code `gh pr checks`
# prints, so the interpretation below is the one code path for both sources.
# ---------------------------------------------------------------------------
SNAP_TEXT=""

snapshot_load() {
  # 0 when the snapshot reads and its head line is the format's.
  [ -f "$SNAPSHOT" ] || return 1
  cc__file_bytes SNAP_TEXT "$SNAPSHOT"
  [ "${SNAP_TEXT%%$'\n'*}" = "checks-snapshot 1" ]
}

snapshot_pr_into() {
  # snapshot_pr_into <n-var> <sha-var> <slug> <branch> — the PR number and head
  # sha of the pair's `pr` line; returns 1, both empty, when there is no line or
  # it carries no number.
  local __k="pr$TAB$3$TAB$4$TAB" __l __v=""
  while IFS= read -r __l; do
    case "$__l" in "$__k"*) __v=${__l#"$__k"} ;; esac
  done <<EOF
$SNAP_TEXT
EOF
  printf -v "$1" '%s' ""
  printf -v "$2" '%s' ""
  case "${__v%%"$TAB"*}" in ''|*[!0-9]*) return 1 ;; esac
  printf -v "$1" '%s' "${__v%%"$TAB"*}"
  case "$__v" in *"$TAB"*) printf -v "$2" '%s' "${__v#*"$TAB"}" ;; esac
  return 0
}

snapshot_answer() {
  # snapshot_answer <slug> <branch> <required 0|1> — sets `CK_OUT`, `CK_RC` and
  # `CK_ERR` to what `gh pr checks` prints, exits with and says on stderr for the
  # pair's contexts. gh's own rules, in its order: the newest of each duplicate
  # (by start time; a status context is keyed by its context, a check run by
  # name, workflow and event) is kept, `--required` then drops what is not
  # required, the state is the status context's `state` or the check run's
  # conclusion once COMPLETED and its status before, and the bucket follows from
  # it. A failure answers 1, a pending check 8, anything else 0; no context at
  # all answers 1 with `no checks reported`, and no required one with `no
  # required checks reported`. A cancelled check is printed as a `fail` row, as
  # gh's non-terminal output prints it, without counting toward the exit code.
  # Rows come out failing first by name, then the cancelled ones by name — the
  # order the failing names are joined in — then the rest, whose order nothing
  # reads.
  local res
  res=$(LC_ALL=C awk -F'\t' -v s="$1" -v b="$2" -v req="$3" '
    $1 == "ctx" && $2 == s && $3 == b {
      n++; ty[n] = $4; nm[n] = $5; wf[n] = $6; ev[n] = $7
      su[n] = $8; co[n] = $9; at[n] = $10; rq[n] = $11
    }
    END {
      if (n == 0) { printf "1\tno checks reported on the '\''%s'\'' branch\n", b; exit }
      for (i = 1; i <= n; i++) o[i] = i
      for (i = 2; i <= n; i++) {
        k = o[i]
        for (j = i - 1; j >= 1 && at[o[j]] < at[k]; j--) o[j + 1] = o[j]
        o[j + 1] = k
      }
      m = 0; fl = 0; pe = 0
      for (i = 1; i <= n; i++) {
        k = o[i]
        key = (ty[k] == "StatusContext") ? ("C\t" nm[k]) : ("R\t" nm[k] "/" wf[k] "/" ev[k])
        if (key in seen) continue
        seen[key] = 1
        if (req == "1" && rq[k] != "1") continue
        if (ty[k] == "StatusContext") st = co[k]
        else st = (su[k] == "COMPLETED") ? co[k] : su[k]
        if (st == "SUCCESS") bu = "pass"
        else if (st == "SKIPPED" || st == "NEUTRAL") bu = "skipping"
        else if (st == "ERROR" || st == "FAILURE" || st == "TIMED_OUT" || st == "ACTION_REQUIRED") { bu = "fail"; fl++ }
        else if (st == "CANCELLED") bu = "cancel"
        else { bu = "pending"; pe++ }
        m++; rn[m] = nm[k]; rb[m] = (bu == "cancel") ? "fail" : bu
        rk[m] = (bu == "fail") ? 0 : ((bu == "cancel") ? 1 : ((bu == "pending") ? 2 : 3))
      }
      if (m == 0) { printf "1\tno required checks reported on the '\''%s'\'' branch\n", b; exit }
      for (i = 1; i <= m; i++) p[i] = i
      for (i = 2; i <= m; i++) {
        k = p[i]
        for (j = i - 1; j >= 1 && (rk[p[j]] > rk[k] || (rk[p[j]] == rk[k] && rn[p[j]] > rn[k])); j--) p[j + 1] = p[j]
        p[j + 1] = k
      }
      printf "%d\t\n", (fl > 0) ? 1 : ((pe > 0) ? 8 : 0)
      for (i = 1; i <= m; i++) printf "%s\t%s\n", rn[p[i]], rb[p[i]]
    }' <<EOF
$SNAP_TEXT
EOF
)
  local head=${res%%$'\n'*}
  CK_RC=${head%%"$TAB"*}
  CK_ERR=${head#*"$TAB"}
  CK_OUT=""
  case "$res" in *$'\n'*) CK_OUT=${res#*$'\n'} ;; esac
}

checks_answer() {
  # checks_answer <slug> <pr-number> <branch> <required 0|1> — sets `CK_OUT`,
  # `CK_RC` and `CK_ERR` to the output, exit code and stderr of the checks
  # question: from the snapshot on a `--from-snapshot` pass, from `gh` on every
  # other. The stderr goes to `CHECKS_ERR`, the process's one capture file, and
  # is read back with a builtin.
  local slug="$1" n="$2" err="${CHECKS_ERR:-/dev/null}"
  if [ -n "$SNAPSHOT" ]; then
    snapshot_answer "$slug" "$3" "$4"
    return 0
  fi
  if [ "$4" = 1 ]; then
    CK_OUT=$(gh -R "$slug" pr checks "$n" --required 2>"$err"); CK_RC=$?
  else
    CK_OUT=$(gh -R "$slug" pr checks "$n" 2>"$err"); CK_RC=$?
  fi
  cc__file_bytes CK_ERR "$err"
}

poll_status_into() {
  # poll_status_into <var> <slug> <pr-number> <branch> — sets <var> to
  # `<상태>\t<진행 중>\t<실패 체크>`. Run in the caller's shell, not in a command
  # substitution, so `CK_OUT` — the checks output the required-context
  # comparison reads the observed names from — is still there when it returns.
  #
  # `진행 중` IS COUNTED ON THE FAILURE ANSWER AND ON THE PENDING ANSWER — the
  # output's lines whose second column is the `pending` bucket. `gh pr checks`
  # ends in failure as soon as one check failed, whatever else is still pending,
  # so a quickly failing shard beside running ones answers rc=1 like a settled
  # failure; the `pending` count is what tells the two apart. On the pending
  # answer (rc=8) the count is the CI's progress: every check that ends, or
  # registers, changes it, and the transition key below writes a line each
  # time, which is what the CI wait's stall clock reads from the ledger.
  # `통과`, `미등록` and `판정 불가` carry 0.
  local out rc fails pend msg bucket
  checks_answer "$2" "$3" "$4" 0
  out=$CK_OUT; rc=$CK_RC
  case "$rc" in
    0) printf -v "$1" '통과\t0\t-'; return 0 ;;
    8)
      # Counted in this shell: the pending answer comes on every pass of the
      # CI wait, and a pipeline here would be a fork the spawn count misses.
      pend=0
      while IFS=$'\t' read -r _ bucket _; do
        case "$bucket" in pending) pend=$((pend + 1)) ;; esac
      done <<<"$out"
      printf -v "$1" '대기\t%s\t-' "$pend"; return 0 ;;
  esac
  if [ "$rc" = "1" ]; then
    fails=$(printf '%s' "$out" | awk -F'\t' '$2 == "fail" { printf "%s%s", sep, $1; sep = ", " }')
    if [ -n "$fails" ]; then
      pend=$(printf '%s\n' "$out" | awk -F'\t' '$2 == "pending" { c++ } END { print c + 0 }')
      printf -v "$1" '실패\t%s\t%s' "${pend:-0}" "$fails"; return 0
    fi
    msg=$CK_ERR
    if no_checks_reply "$msg"; then
      printf -v "$1" '미등록\t0\t-'; return 0
    fi
  fi
  printf -v "$1" '판정 불가\t0\t-'
  return 0
}

# ---------------------------------------------------------------------------
# The base branch's required contexts.
#
# The rules memo: one line `<slug>\t<base>\t<ok|fail>[\t<context>…]` per pair
# read this pass, emptied at the head of every pass, so a second segment on the
# same slug and base costs no second read and the next pass reads again.
# ---------------------------------------------------------------------------
RULES_MEMO=""

rules_contexts_into() {
  # rules_contexts_into <var> <answer> — every `"context" : "<value>"` of the
  # answer, the spaces around the colon spaces or tabs and the value holding no
  # quote and no line break, as `\t<value>` each, an empty value left out and a
  # repeated one kept at its first place.
  local __s="$2" __t __m __out="" __sp=$' \t'
  while :; do
    case "$__s" in *'"context"'*) ;; *) break ;; esac
    __s=${__s#*'"context"'}
    __t=${__s#"${__s%%[!$__sp]*}"}
    case "$__t" in :*) ;; *) continue ;; esac
    __t=${__t#:}
    __t=${__t#"${__t%%[!$__sp]*}"}
    case "$__t" in '"'*) ;; *) continue ;; esac
    __t=${__t#'"'}
    case "$__t" in *'"'*) ;; *) continue ;; esac
    __m=${__t%%'"'*}
    case "$__m" in *$'\n'*) continue ;; esac
    __s=${__t#*'"'}
    [ -n "$__m" ] || continue
    case "$__out$TAB" in *"$TAB$__m$TAB"*) continue ;; esac
    __out="$__out$TAB$__m"
  done
  printf -v "$1" '%s' "$__out"
}

json_key_is() {
  # json_key_is <answer> <key> <value> — true when some `"<key>"` of the answer
  # is followed by a colon and then <value>, spaces or tabs allowed around the
  # colon, and the byte after <value> is not a letter, a digit or `_`. A key
  # spelled inside a longer one (`"protected"` against `"protection"`) does not
  # match, because the quotes are part of what is searched for.
  local __s="$1" __t __sp=$' \t'
  while :; do
    case "$__s" in *"\"$2\""*) ;; *) return 1 ;; esac
    __s=${__s#*"\"$2\""}
    __t=${__s#"${__s%%[!$__sp]*}"}
    case "$__t" in :*) ;; *) continue ;; esac
    __t=${__t#:}
    __t=${__t#"${__t%%[!$__sp]*}"}
    case "$__t" in "$3"*) ;; *) continue ;; esac
    __t=${__t#"$3"}
    case "$__t" in [A-Za-z0-9_]*) continue ;; esac
    return 0
  done
}

rules_plan_limited() {
  # rules_plan_limited <exit code> <answer> — true when a rule read is the plan
  # limit's 403: a non-zero exit, an answer that is a JSON object, its
  # `"status"` the string `"403"`, and the upgrade phrase in it.
  local __first=${2#"${2%%[![:space:]]*}"}
  [ "$1" != 0 ] || return 1
  [ "${__first:0:1}" = "{" ] || return 1
  json_key_is "$2" status '"403"' || return 1
  case "$2" in *'Upgrade to GitHub Pro or make this repository public'*) return 0 ;; esac
  return 1
}

rules_read_into() {
  # rules_read_into <var> <slug> <base> — sets <var> to `ok[\t<context>…]` or
  # `fail`, reading `gh api` once per pair per pass (twice when the rule read is
  # the plan limit's 403 and the branch read follows it).
  #
  # THE PLAN LIMIT'S 403 IS AN EMPTY SET ONLY ON AN UNPROTECTED BASE. When
  # `rules_plan_limited` holds, the base branch is read once; an answer that ends
  # zero, is a JSON object and carries `"protected"` as `false` reads as `ok`
  # with no context, and one line on standard error names the slug and base.
  # Anything else there is `fail`, as is any other failed rule read.
  #
  # THE CONTEXTS ARE EVERY `"context"` VALUE OF THE ANSWER. In the REST rule
  # schema the `context` key appears only inside a `required_status_checks`
  # rule's `parameters.required_status_checks[]` entries — no other rule type
  # carries it — so taking every `"context":"…"` string of the answer is the
  # set of required contexts without parsing the JSON. An answer that is not a
  # JSON array, or a call that ends non-zero, is a failed read.
  # `slug` and `base` are the names the fence's two accepted spellings carry;
  # `base` is the branch name encoded for the path, the memo keeps it raw.
  local slug="$2" base
  local __k="$2$TAB$3$TAB" __l __v="" __out __rc __first
  url_path_encode_into base "$3"
  while IFS= read -r __l; do
    case "$__l" in "$__k"*) __v=${__l#"$__k"}; break ;; esac
  done <<EOF
$RULES_MEMO
EOF
  if [ -z "$__v" ]; then
    __out=$(gh api "repos/$slug/rules/branches/$base" 2>/dev/null); __rc=$?
    __first=${__out#"${__out%%[![:space:]]*}"}
    if [ "$__rc" = 0 ] && [ "${__first:0:1}" = "[" ]; then
      rules_contexts_into __v "$__out"
      __v=ok$__v
    elif rules_plan_limited "$__rc" "$__out"; then
      __out=$(gh api "repos/$slug/branches/$base" 2>/dev/null); __rc=$?
      __first=${__out#"${__out%%[![:space:]]*}"}
      if [ "$__rc" = 0 ] && [ "${__first:0:1}" = "{" ] \
         && json_key_is "$__out" protected false; then
        __v=ok
        printf 'checks: %s 의 규칙 API 가 요금제 제한으로 닫혀 있고 베이스 브랜치 %s 가 보호되지 않아 필수 집합을 비웁니다\n' "$slug" "$3" >&2
      else
        __v=fail
      fi
    else
      __v=fail
    fi
    RULES_MEMO="${RULES_MEMO}$__k$__v
"
  fi
  printf -v "$1" '%s' "$__v"
}

snapshot_base_into() {
  # snapshot_base_into <var> <slug> <pr-number> — the PR's base branch, asked of
  # `gh` live: the snapshot's `pr` line carries no base and its shape does not
  # change. <var> is set empty when the question breaks.
  local slug="$2" __out
  printf -v "$1" '%s' ""
  __out=$(gh -R "$slug" pr view "$3" --json baseRefName 2>/dev/null) || return 0
  json_string_into "$1" "$__out" baseRefName
}

# Set by `required_gate_into` when a `대기` came from a base that could not be
# read or a rule read that failed; a snapshot pass then ends with exit 5.
CHECKS_UNREAD=0

required_gate_into() {
  # required_gate_into <var> <slug> <pr-number> <base> — called only when the
  # status answer is `통과` or `미등록`. Sets <var> to `대기` when the base is not
  # known, the rule read failed, or a required context is not among the check
  # rows `CK_OUT` holds (the names `names_of` reads); leaves it unset otherwise.
  # An empty required set changes nothing.
  local __base="$4" __r __ctx __l __seen __missing=""
  printf -v "$1" '%s' ""
  if [ -z "$__base" ] && [ -n "$SNAPSHOT" ]; then
    snapshot_base_into __base "$2" "$3"
  fi
  if [ -z "$__base" ]; then
    printf 'checks: %s 의 베이스 브랜치를 읽지 못해 대기로 씁니다\n' "$2#$3" >&2
    CHECKS_UNREAD=1
    printf -v "$1" '대기'; return 0
  fi
  rules_read_into __r "$2" "$__base"
  if [ "$__r" = fail ]; then
    printf 'checks: %s 의 베이스 브랜치 %s 규칙 읽기가 실패해 대기로 씁니다\n' "$2" "$__base" >&2
    CHECKS_UNREAD=1
    printf -v "$1" '대기'; return 0
  fi
  __r=${__r#ok}
  while [ -n "$__r" ]; do
    __r=${__r#"$TAB"}
    __ctx=${__r%%"$TAB"*}
    case "$__r" in *"$TAB"*) __r=${__r#*"$TAB"} ;; *) __r="" ;; esac
    [ -n "$__ctx" ] || continue
    __seen=0
    while IFS= read -r __l; do
      [ "${__l%%"$TAB"*}" = "$__ctx" ] && { __seen=1; break; }
    done <<EOF
$CK_OUT
EOF
    [ "$__seen" = 1 ] || __missing="$__missing${__missing:+, }$__ctx"
  done
  if [ -n "$__missing" ]; then
    printf -v "$1" '대기'
  fi
  return 0
}

poll_required() {
  # poll_required <slug> <pr-number> <branch> — prints the `필수 집합` value.
  #
  # The same rule the driver applies inline, projected onto names instead of a
  # row count. What the field buys is that the answer SURVIVES: the driver's
  # count is a local variable that is gone the moment the merge returns, and by
  # morning only the ledger is left to tell "nothing was required" from "a
  # required check broke".
  local out rc names msg
  checks_answer "$1" "$2" "$3" 1
  out=$CK_OUT; rc=$CK_RC
  names=$(names_of "$out")
  if [ -n "$names" ]; then
    printf '%s' "$names"; return 0
  fi
  msg=$CK_ERR
  if no_checks_reply "$msg"; then
    printf '없음'; return 0
  fi
  case "$rc" in
    0|8) printf '없음' ;;
    *)   printf '판정 불가' ;;
  esac
  return 0
}

# The segments a pass asks about, set by `discover_targets`: one line
# `<slug>\t<segment>\t<head branch>` each. A variable rather than a printed list,
# so the worktree memo the discovery fills survives the pass.
TARGETS=""

discover_targets() {
  # Which segments are asked about, and under which slug and branch. The one
  # place that decides it, so `--spec` names exactly the pairs a pass would ask.
  local seg row st wt branch slug ids
  TARGETS=""
  [ -f "$LEDGER" ] || return 0
  ledger_rows_read
  HOME_SLUG_READ=0
  HOME_ORIGIN=""

  segment_ids_into ids
  for seg in $ids; do
    segment_last_row_into row "$seg"
    [ -n "$row" ] || continue
    row_field_into st "$row" '상태'
    case "$st" in 머지됨|완료|park) continue ;; esac

    row_field_into branch "$row" '브랜치'
    row_field_into wt "$row" '워크트리'
    if [ -z "$branch" ] || [ "$branch" = "-" ] || [ "$branch" = "없음" ]; then
      [ -n "$wt" ] && [ -d "$wt" ] || continue
      wt_memo_into branch branch "$wt"
    fi
    [ -n "$branch" ] || continue

    # A SEGMENT WITH NO `origin` IS NOT ASKED ABOUT AT ALL. Its slug is a local
    # identifier (`local/<name>`) that names nothing on GitHub, and borrowing it
    # sent a made-up repository name to `gh` on every pass. The segment's own
    # worktree is measured when it exists, the home target's main worktree when
    # it does not.
    slug=""
    if [ -n "$wt" ] && [ -d "$wt" ]; then
      wt_memo_into slug slug "$wt"
      [ -n "$slug" ] || wt_has_origin "$wt" || continue
    else
      home_has_origin || continue
    fi
    [ -n "$slug" ] || manifest_home_slug_into slug
    [ -n "$slug" ] || continue
    TARGETS="${TARGETS}$slug$TAB$seg$TAB$branch
"
  done
  return 0
}

pass_once() {
  local seg branch slug listed n sha status fails req prev line g pend cur base held round
  # The poller's own pid, so a person can tell a live poller from a finished
  # run's. NO `.start`/`.pgid` SIBLING IS WRITTEN, and that is what exempts this
  # file from the live-stage census structurally — that predicate requires the
  # sibling. The orphan detector cannot be exempted that way because it asks only
  # "is this pid still here", so it carries the name `checks` explicitly.
  [ -d "$RUN_DIR" ] && printf '%s' "$CHECKS_SELF_PID" > "$PIDF"
  [ -f "$LEDGER" ] || return 0
  # The discovery reads the ledger's `segment` and `checks` rows in one read,
  # so it goes first and the seeding takes the `checks` rows from it.
  discover_targets
  seed_table
  RULES_MEMO=""

  # The list is read on fd 3, so nothing a question runs reads it as its stdin.
  while IFS="$TAB" read -r -u 3 slug seg branch; do
    [ -n "$slug" ] && [ -n "$branch" ] || continue

    # ONE CALL FOR ALL THREE: THE IDENTITY AND THE BASE. An empty result is NOT
    # an error — at kickoff no segment has a PR yet, and the healthy state then
    # is "zero poll targets and not one line written". `미등록` is only ever
    # written when a PR EXISTS and carries no checks. A snapshot pass leaves the
    # base empty and `required_gate_into` asks for it only when it is needed.
    base=""
    if [ -n "$SNAPSHOT" ]; then
      snapshot_pr_into n sha "$slug" "$branch" || continue
    else
      listed=$(gh -R "$slug" pr list --head "$branch" --json number,headRefOid,baseRefName 2>/dev/null) || continue
      json_first_into n "$listed" '"number":' '0123456789' ''
      [ -n "$n" ] || continue
      json_first_into sha "$listed" '"headRefOid":"' '0123456789abcdef' '"'
      json_string_into base "$listed" baseRefName
    fi
    case "$sha" in
      ????????????????????????????????????????) : ;;
      *) sha="미상" ;;
    esac

    # The round is read again on every pass, and BEFORE the checks: the gate
    # writes the `수락` row at any moment, so the first observation under a new
    # key must be a `gh pr checks` answer asked after that row was read. Read
    # the other way round, a pass straddling the row files the screen from
    # before the rerun — its `실패` — as round g's first line.
    round=$(cc_ci_round "$LEDGER" "$seg" "$sha")
    cc_ci_round_get_into g "$round" g
    num_or_zero_into g "$g"
    poll_status_into line "$slug" "$n" "$branch"
    status=${line%%"$TAB"*}
    line=${line#*"$TAB"}
    num_or_zero_into pend "${line%%"$TAB"*}"
    fails=${line#*"$TAB"}
    # A `통과` or `미등록` is held as `대기` while a required context of the base
    # branch has not been reported. `실패`, `대기` and `판정 불가` stand as they
    # are: a failed required context is already `실패`.
    case "$status" in
      통과|미등록)
        required_gate_into held "$slug" "$n" "$base"
        if [ -n "$held" ]; then status=$held; pend=0; fails=-; fi ;;
    esac

    tbl_state_into cur "$status" "$pend"
    tbl_get_into prev "$slug#$n" "$sha" "$g"
    [ "$prev" = "$cur" ] && continue
    # `필수 집합` is asked only for an observation that is a transition: the
    # columns of an unchanged state are never written, so asking for them on
    # every pass was a `gh` call whose answer nothing read.
    req=$(poll_required "$slug" "$n" "$branch")
    # A `실패` IS COMMITTED ONLY WITH A SETTLED `필수 집합`. The two columns come
    # from two different `gh` calls, and the transition key is `상태` alone — so a
    # `실패` whose second call broke once was written as `필수 집합=판정 불가`,
    # every later pass then matched `prev` and skipped, and a restart re-seeded
    # the same `실패` from the ledger. The gate reads that pair as "no answer" and
    # does not refuse, which is right for a question that broke at the moment it
    # was asked and wrong for one that is never asked again: the refusal stayed off
    # for the rest of that head's life, with no row saying so.
    #
    # So the pair is left unrecorded and the next pass asks both questions again.
    # The retry spacing is the pass itself, which is why no count or delay of this
    # script's own appears here. Until it settles the ledger keeps the previous
    # state, and the gate does with that exactly what it did with the broken pair
    # — nothing — so the deferral opens no window the old row had closed. Only
    # `실패` waits: it is the one state whose verdict reads `필수 집합`.
    # A `--required` that never answers defers the pair for good, and that is
    # accepted: the verdict table answers a `실패` with `필수 집합=판정 불가`
    # exactly as it answers the earlier state — no refusal — so writing the pair
    # would change nothing but the morning's reading, while this stderr line
    # repeats every pass and says so.
    if [ "$status" = "실패" ] && [ "$req" = "판정 불가" ]; then
      printf 'checks: %s 의 필수 집합 조회가 깨져 실패 전이를 다음 패스로 미룹니다\n' "$slug#$n" >&2
      continue
    fi
    tbl_put "$slug#$n" "$sha" "$g" "$cur"
    # ONE LINE, ONE `>>`. The free-text columns go last and the longer of the two
    # goes last of all, because `read -r a b c` piles every remaining tab into
    # the final variable — the same property `stall` relies on. The two number
    # columns sit before them for the same reason.
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$(now_iso)" "${seg:--}" "$slug#$n" "$sha" "$status" "$g" "$pend" \
      "$(field_safe "$req" "$REQ_MAX")" "$(field_safe "$fails" "$FAIL_MAX")" >> "$OBSERVED"
  done 3<<EOF
$TARGETS
EOF
  return 0
}

release_pid() {
  # A pass the observer ran leaves `checks.pid` holding the observer's pid: the
  # observer removes it when it lets the job go.
  if [ "$CHECKS_KEEP_PID" = 1 ]; then
    [ -z "$CHECKS_ERR" ] || rm -f "$CHECKS_ERR" 2>/dev/null || true
    return 0
  fi
  rm -f "$PIDF" ${CHECKS_ERR:+"$CHECKS_ERR"} 2>/dev/null || true
}

run_is_over() {
  # THE FOUR EXITS. `feed.sh` has two and gets away with it because `Monitor`
  # owns its lifetime and `feed.lock.d` reclaims duplicates; this process has
  # neither, so it inherits the watcher's exposure and the exits past the first
  # two are not optional.
  [ -f "$RUN_DIR/done" ] && return 0
  # "NOT YET CREATED" IS NOT "WENT AWAY". The kickoff starts this before the
  # router's first gate call, and that call is what creates the run directory —
  # so absence only ends the loop once the directory has been seen at least once.
  # Until then it is a bounded wait, so a poller pointed at a path that never
  # appears does not linger forever.
  if [ -d "$RUN_DIR" ]; then
    RUN_DIR_SEEN=1
  elif [ "${RUN_DIR_SEEN:-0}" = "1" ]; then
    return 0
  else
    STARTUP_WAIT=$(( ${STARTUP_WAIT:-0} + 1 ))
    if [ "$STARTUP_WAIT" -gt "${STARTUP_MAX:-60}" ]; then
      printf 'checks: 런 디렉터리가 끝내 생기지 않았습니다: %s\n' "$RUN_DIR" >&2
      return 0
    fi
    return 1
  fi
  # THE SHARED PREDICATE, called with its own declared default for the stall
  # threshold rather than a value of this script's own — the terminal branch does
  # not read that argument at all, and declaring one here would be the twelfth
  # unpinned threshold in this tree.
  [ "$(cc_run_state "$RUN_DIR" "$LEDGER")" = "종단" ] && return 0
  # A RUN THAT WAITS FOR NOBODY, judged by the predicate and the threshold the
  # watcher uses, so the two processes of one run leave at the same moment.
  # The run stays open; no `done` is written here.
  if cc_run_idle_exit "$RUN_DIR" "" "$LEDGER" "${CHECKS_STARTED:-}"; then
    printf 'checks: 유휴 %s초 — 살아 있는 교대·스테이지도, 열린 승인도, 답 없는 정지 기록도 없어 멈춥니다. 런은 열린 채 남습니다\n' \
      "$CC_RUN_IDLE_EXIT_SECONDS" >&2
    return 0
  fi
  return 1
}

# THE SPEC FORM ANSWERS BEFORE ANYTHING IS RECORDED: it prints what a pass would
# ask about and ends, so it writes neither the pid record nor `checks.observed`.
if [ "$SPEC" = 1 ]; then
  discover_targets
  printf '%s' "$TARGETS"
  exit 0
fi

# A snapshot that cannot be read leaves the pass without an answer to give, so
# it writes nothing at all — the same as a poll whose `gh` call broke.
if [ -n "$SNAPSHOT" ] && ! snapshot_load; then
  printf 'checks: 스냅숏이 없거나 머리 줄이 맞지 않습니다: %s\n' "$SNAPSHOT" >&2
  exit 4
fi

# The trap goes up before the pid record does, and `HUP` is on it — a terminal
# going away is one of the ordinary ways a detached process ends.
#
# A SIGNAL TRAP ONLY EXITS, AND THE EXIT TRAP ALONE RELEASES. A handler that
# returned would hand control back to the loop, and the poller would go on with
# its pid record written again. The sleep runs as a child the shell waits on,
# because bash defers a trap until a foreground child returns, and the EXIT trap
# kills that child. `sp` is set before the traps: the EXIT trap reads it on the
# paths that never sleep.
sp=""
trap '[ -z "$sp" ] || kill "$sp" 2>/dev/null; release_pid' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

# QUIET RUNS ARE POLLED EVERY `CC_QUIET_PASS_EVERY` CYCLES. While the watcher
# reports the run quiet (`cc_watch_mode_quiet`), nothing on the ledger is moving and a PR's checks are
# asked about once every few cycles instead of every one; a ledger written since
# the last poll (`.checks.pollmark`) is polled at once. The first cycle always
# polls. A cycle that does not poll still rewrites the pid record and still
# leaves on `done` or a vanished run directory at once; the rest of the exits are
# judged on polling cycles.
checks_since_poll=0
checks_cycle=0
checks_follow_warned=""
while :; do
  # THE RUN MOVED TO ANOTHER COPY: carry on from that copy's poller with the
  # same startup arguments. The EXIT trap does not survive `exec`, so the pid
  # record is released here and the new process writes it again.
  checks_follow_t=""; checks_follow_rc=0
  pin_loop_target "$RUN_DIR" "$CHECKS_DIR" checks.sh || checks_follow_rc=$?
  checks_follow_t="$PIN_LOOP_TARGET"
  case "$checks_follow_rc" in
    0) release_pid
       trap - EXIT HUP INT TERM
       checks_exec "$checks_follow_t" ;;
    2) if [ -z "$checks_follow_warned" ]; then
         printf 'checks: 런이 옮겨 간 사본의 checks.sh 를 읽을 수 없어 지금 사본으로 계속합니다: %s\n' "$RUN_DIR" >&2
         checks_follow_warned=1
       fi ;;
  esac
  checks_poll=1
  if [ "$checks_cycle" -gt 0 ] && [ -d "$RUN_DIR" ] && cc_watch_mode_quiet "$RUN_DIR" "$INTERVAL" \
     && [ "$checks_since_poll" -lt $(( ${CC_QUIET_PASS_EVERY:-4} - 1 )) ] \
     && ! [ "$LEDGER" -nt "$RUN_DIR/.checks.pollmark" ]; then
    checks_poll=0
  fi
  checks_cycle=$((checks_cycle + 1))
  if [ "$checks_poll" = "1" ]; then
    checks_since_poll=0
    [ -d "$RUN_DIR" ] && { : > "$RUN_DIR/.checks.pollmark"; } 2>/dev/null
    pass_once
    [ "$ONCE" = "1" ] && break
    run_is_over && break
  else
    checks_since_poll=$((checks_since_poll + 1))
    printf '%s' "$CHECKS_SELF_PID" > "$PIDF"
    [ -f "$RUN_DIR/done" ] && break
    [ -d "$RUN_DIR" ] || { run_is_over && break; }
  fi
  sleep "$INTERVAL" & sp=$!; wait "$sp"; sp=""
done
# THE SNAPSHOT PASS REPORTS WHAT THE LOOP WOULD HAVE DONE NEXT. The observer
# keeps the cadence, so it is told whether the run reads quiet — the loop's own
# `cc_watch_mode_quiet` judgment — and whether the loop would have left here,
# which it answers by letting the job go.
if [ -n "$SNAPSHOT" ]; then
  checks_quiet=0
  [ -d "$RUN_DIR" ] && cc_watch_mode_quiet "$RUN_DIR" "$INTERVAL" && checks_quiet=1
  printf 'quiet=%s\n' "$checks_quiet"
  run_is_over && exit 3
  # A `대기` the pass could not judge is not a settled answer: the observer runs
  # the next pass only on a moved snapshot or ledger, or on a non-zero end.
  [ "$CHECKS_UNREAD" = 1 ] && exit 5
fi
exit 0
